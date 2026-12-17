"""`Pipeline.check`: everything about a flow that can be found wrong without launching anything.

The `Pipeline.check` docstring lists the checks; `reach.py` finds the reachable kinds.
"""

from __future__ import annotations

import asyncio
import concurrent.futures
import contextlib
import contextvars
import fnmatch
import inspect
import json
import logging
import re
import shutil
import subprocess
import sys
import sysconfig
import tempfile
import traceback
from collections.abc import Callable, Generator, Mapping
from dataclasses import dataclass, field
from pathlib import Path
from types import GeneratorType
from typing import TYPE_CHECKING, Any

from pydantic import TypeAdapter, ValidationError

from contraagent._internal.backends.base import is_metered, temp_root
from contraagent._internal.backends.credentials import Credential, OAuthToken, Pool, Subscription
from contraagent._internal.contracts.calls import schema_ref_of
from contraagent._internal.contracts.contract import example
from contraagent._internal.contracts.input_file import missing_roots
from contraagent._internal.contracts.rows import is_rows, row_of
from contraagent._internal.contracts.validators import CommandValidator
from contraagent._internal.dispatch.flow import FlowDriver, generator_flow_error, never_awaited
from contraagent._internal.dispatch.queue import claim_entry
from contraagent._internal.dispatch.task import kind_name
from contraagent._internal.errors import ContraagentError, did_you_mean
from contraagent._internal.execution.changes import overlap
from contraagent._internal.execution.pipeline_files import writing_into
from contraagent._internal.execution.services import env_clashes
from contraagent._internal.pipeline.adapter import SpecAdapter
from contraagent._internal.pipeline.graph import Graph, Node, called_as, kind_clash, pending_guidance, unfilled
from contraagent._internal.pipeline.reach import walk
from contraagent._internal.pipeline.reads import WHAT, Read, flow_reads
from contraagent._internal.pipeline.spec import role_tools_problem
from contraagent._internal.platform import envvars
from contraagent._internal.remote.confine import confined_workers
from contraagent._internal.remote.refusals import add_on_notes, check_messages, git_messages, kind_specs, unnamed_messages
from contraagent._internal.routing.plan import RoutingError, RoutingPlan, check_task_tables
from contraagent._internal.routing.router import Route

if TYPE_CHECKING:
    from contraagent._internal.pipeline.pipeline import Pipeline

_PACKAGE = Path(__file__).resolve().parents[2]
#: Code that is not the caller's: contraagent, the standard library, installed packages.
_NOT_OWN = tuple(
    {_PACKAGE, *(Path(p).resolve() for name in ("stdlib", "platstdlib", "purelib", "platlib") if (p := sysconfig.get_paths().get(name)))}
)
_LOG_TAG = re.compile(r"^\[\w+\] ")  # a log line's `[task]`, not part of the warning
#: The one form of a message's pointer to the topic that explains it, and its section:
#: `(contraagent docs <topic>, <section>)`, or `(contraagent docs <topic>)` for a whole topic.
POINTER = re.compile(r"\(contraagent docs ([a-z][a-z-]*)(?:, ([^()]+))?\)")


def _count(n: int, noun: str) -> str:
    """`1 task`, `2 tasks`."""
    return f"{n} {noun}{'' if n == 1 else 's'}"


@dataclass
class CheckReport:
    """What `Pipeline.check` found. `ok` when there is no error; warnings do not fail it."""

    errors: list[str] = field(default_factory=list)
    warnings: list[str] = field(default_factory=list)
    #: Task count by kind, in the order the flow first called each kind.
    kinds: dict[str, int] = field(default_factory=dict)
    #: The documentation topics that explain the errors (`contraagent docs <topic>`): the
    #: topic an error's own pointer names, else the topic of the check that found it.
    topics: list[str] = field(default_factory=list)
    #: False when the flow raised before its tasks could be added.
    built: bool = True
    #: How each kind will run: agent/model, effort, budget, failover hops.
    routes: dict[str, str] = field(default_factory=dict)
    #: An async flow's reachable kinds that its first step did not create, in the order found.
    later_kinds: list[str] = field(default_factory=list)
    #: The workers that the kinds name, each once: those that `contraagent check --workers`
    #: starts to read their hello, which says the user each runs as.
    workers: list[str] = field(default_factory=list)
    #: The workers among them that a kind with a confinement names: those whose canary
    #: `contraagent check --workers` reads, and which must confine.
    confined_workers: list[str] = field(default_factory=list)
    #: The pointer of each error, once: its own (`POINTER`), else its check's topic.
    _pointers: list[str] = field(default_factory=list, init=False, repr=False, compare=False)

    @property
    def ok(self) -> bool:
        return not self.errors

    def add(self, topic: str, errors: list[str]) -> None:
        """Errors, and the documentation topic that explains them: `topic`, for an error
        with no pointer of its own (`POINTER`)."""
        self.errors += errors
        for error in errors:
            own = list(POINTER.finditer(error))
            pointer = own[-1].group(0) if own else f"(contraagent docs {topic})"
            named = own[-1].group(1) if own else topic
            if named not in self.topics:
                self.topics.append(named)
            if pointer not in self._pointers:
                self._pointers.append(pointer)

    def __str__(self) -> str:
        tasks = sum(self.kinds.values())
        counts = ", ".join(f"{k} {n}" for k, n in self.kinds.items())
        later = f"; later kinds: {', '.join(self.later_kinds)}" if self.later_kinds else ""
        mark = "✓" if self.ok else "✗"
        if self.kinds:
            head = f"{mark} {_count(tasks, 'task')}, {_count(len(self.kinds), 'kind')}: {counts}{later}"
        elif later:
            head = f"{mark} 0 tasks{later}"
        else:
            head = "✗ the flow raised" if not self.built else "✗ the flow added no task"
        lines = [head]
        lines += [f"  {kind}: {route}" for kind, route in self.routes.items()]
        lines += [f"  error: {e}" for e in self.errors]
        lines += [f"  warning: {w}" for w in self.warnings]
        lines += [f"  read: {' '.join(self._pointers)}"] if self._pointers else []
        return "\n".join(lines)


def check_flow(pipeline: Pipeline, flow: Callable[..., Any], args: tuple, kwargs: dict[str, Any]) -> CheckReport:
    report = CheckReport()
    report.add("tasks", [f"Pipeline(input_roots=): {problem}" for problem in missing_roots(pipeline.input_roots)])
    with tempfile.TemporaryDirectory(prefix="check-", dir=temp_root()) as tmp:
        graph = Graph(Path(tmp) / "out", max_passes=pipeline.max_passes, cwd=pipeline.cwd, input_roots=pipeline.input_roots)
        driver = FlowDriver(waits_for=graph.waits_for, answer=graph.answer, on_flow_call=graph.on_flow_call)
        graph.driver = driver
        name = f"{getattr(flow, '__module__', '')}.{getattr(flow, '__qualname__', repr(flow))}"
        if inspect.isgeneratorfunction(flow):
            report.built = False
            report.add("tasks", [f"flow: {generator_flow_error(name)}"])
            return report
        # The check's directory is the flow's current run: `pipeline_table` reads the config the
        # check is given, as a run's flow reads the one it was started with, and `log` and
        # `save` write into the directory, which goes with the check.
        with writing_into(tmp, pipeline.config), graph.building(), never_awaited() as forgotten:
            try:
                driven = _first_steps(flow, args, kwargs, driver)
            except Exception as exc:
                report.built = False
                report.add("tasks", [f"flow: {where(exc)}{type(exc).__name__}: {exc}{pending_guidance(exc)}"])
                return report
    report.add("tasks", [f"flow: {line}" for line in forgotten])
    # An error a flow call raised reaches the flow calls that await it: it is reported once,
    # for the flow call that raised it first (created last of them).
    raised: dict[int, Any] = {}
    for call in reversed(driver.calls.values()):
        if call.error is not None:
            raised.setdefault(id(call.error), call)
    for call in driver.calls.values():
        if call.error is not None and raised[id(call.error)] is call:
            error = f"{type(call.error).__name__}: {call.error}{pending_guidance(call.error)}"
            report.add("tasks", [f"flow call {call.id} ({call.function}): {where(call.error)}{error}"])
    top = driver.calls.get("0")
    report.built = bool(graph.nodes) or top is None or top.state != "raised"
    for node in graph.nodes:
        report.kinds[node.spec.kind] = report.kinds.get(node.spec.kind, 0) + 1
    specs = {node.spec.kind: node.spec for node in graph.nodes}
    reached, functions = walk(flow, *args, *kwargs.values())
    found = reached if driven else []
    reads = [read for read in flow_reads(functions) if not read.allowed]
    report.add("tasks", [_read_message(read) for read in reads if not read.by_name])
    report.warnings += [_read_message(read) for read in reads if read.by_name]
    report.add("tasks", _kind_clashes([*dict.fromkeys(node.spec for node in graph.nodes), *found]))
    if driven:
        _add_reachable(specs, found, report)
        report.add("tasks", _layout_errors(graph, found))
    keys = {n.key for n in graph.nodes}
    report.add("tasks", [f"{n.key}: after={dep!r} names no task of this run" for n in graph.nodes for dep in n.after if dep not in keys])
    agent_specs = {kind: spec for kind, spec in specs.items() if spec.executor == "agent"}
    report.add("tasks", _outside_state_errors(graph))
    contracts = _schema_errors(agent_specs) + _emits_errors(agent_specs) + _example_errors(specs)
    report.add("contracts", contracts + _validator_errors(list(specs.values())))
    report.add("plugins", _plugin_errors(agent_specs) + _mcp_errors(pipeline, graph, Path(tmp)))
    _check_services(pipeline.services, graph, [*specs.values(), *found], report)
    _check_task_tables(pipeline, specs, report)
    _check_routing(pipeline, agent_specs, report, graph.nodes)
    return report


def _first_steps(flow: Callable[..., Any], args: tuple, kwargs: dict[str, Any], driver: FlowDriver) -> bool:
    """Call the flow; for an async flow, run every flow call it starts to its first wait for
    a task, with no task's output given: the driver drains its flow loop on this thread,
    where no event loop runs (`FlowDriver.settle_here`). Whether the flow is an async flow.
    A generator flow raises TypeError."""

    def steps() -> bool:
        with driver.driving():
            value = flow(*args, **kwargs)
            if isinstance(value, GeneratorType):
                value.close()
                raise generator_flow_error(f"{getattr(flow, '__module__', '')}.{getattr(flow, '__qualname__', repr(flow))}")
            if not inspect.iscoroutine(value):
                return False
            try:
                driver.start(value)
                driver.settle_here()
            finally:
                driver.finish_here()
            return True

    try:
        asyncio.get_running_loop()
    except RuntimeError:
        return steps()
    # This thread's event loop runs: the check's own steps run on another thread, in this
    # context (a drain inside a step of this loop's Task would raise from Python 3.14).
    context = contextvars.copy_context()
    with concurrent.futures.ThreadPoolExecutor(1) as pool:
        return pool.submit(context.run, steps).result()


def _check_services(services: dict[str, Any], graph: Graph, declarations: list[Any], report: CheckReport) -> None:
    """A task that claims two services whose names share one environment variable (an
    error), and a service no task of the run claims: neither a created task's claim nor a
    reachable kind's claim template (a warning; `{...}` in a template matches any name)."""
    if not services:
        return
    errors: list[str] = []
    for node in graph.nodes:
        names = [n for n in dict.fromkeys(node.claims) if claim_entry(services, n) is not None]
        errors += [
            f"{node.key}: services {a!r} and {b!r} share the variable {envvars.service(a)}; claim one of them"
            for a, b in env_clashes(names)
        ]
    report.add("tasks", errors)
    names = {n for node in graph.nodes for n in node.claims}
    templates = {re.sub(r"\{[^}]*\}", "*", t) for spec in declarations for t in getattr(spec, "claims", ())}

    def claimed(key: str) -> bool:
        if any(fnmatch.fnmatchcase(n, key) for n in names):
            return True
        return any(fnmatch.fnmatchcase(t, key) or fnmatch.fnmatchcase(key, t) for t in templates)

    report.warnings += [
        f"services: {key!r} is claimed by no task of the run, so it never starts (contraagent docs tasks, Services)"
        for key in services
        if not claimed(key)
    ]


def _check_task_tables(pipeline: Pipeline, specs: dict[str, Any], report: CheckReport) -> None:
    """The task tables against the run's kinds, created and reachable (a warning each, as a
    run logs them): one naming no kind, one naming a Python task kind, whose
    `max_concurrent` would bound nothing, one whose `max_emitted` caps, or whose `carry_emitted`
    carries the rows of, a kind that emits no rows, and one whose `max_asks` caps a kind that asks
    no questions."""
    python = {kind for kind, spec in specs.items() if spec.executor == "python"}
    agents = {kind: spec for kind, spec in specs.items() if spec.executor == "agent"}
    tables = pipeline.config.task_tables([])
    with _warnings_of("contraagent") as warnings:
        check_task_tables(tables, agents, {kind: spec.base_kind for kind, spec in agents.items()}, python=python)
    report.warnings += ["routing: " + _LOG_TAG.sub("", w) for w in warnings]
    report.warnings += [
        f"routing: [tasks.{name}] max_emitted caps the rows a task emits, and kind {kind} declares none (agent_task(emits=)); ignored"
        for kind, spec in agents.items()
        if spec.emits is None
        for name in dict.fromkeys((kind, spec.base_kind))
        if name and "max_emitted" in tables.get(name, {})
    ]
    report.warnings += [
        f"routing: [tasks.{name}] carry_emitted carries the rows a task emits, and kind {kind} declares none (agent_task(emits=)); ignored"
        for kind, spec in agents.items()
        if spec.emits is None
        for name in dict.fromkeys((kind, spec.base_kind))
        if name and "carry_emitted" in tables.get(name, {})
    ]
    report.warnings += [
        f"routing: [tasks.{name}] max_asks caps the questions a task asks, and kind {kind} declares none (agent_task(asks=)); ignored"
        for kind, spec in agents.items()
        if spec.asks is None
        for name in dict.fromkeys((kind, spec.base_kind))
        if name and "max_asks" in tables.get(name, {})
    ]


#: What a read of flow code does, by what it reads (`reads.WHAT`).
_READS = {
    "clock": "reads the clock",
    "file": "reads a file",
    "environment": "reads the environment",
    "randomness": "draws a random value",
    "sleep": "sleeps",
    "thread": "starts a thread",
}


def _read_message(read: Read) -> str:
    """What `check` says of a read of flow code that no comment allows (`reads.flow_reads`): a
    resume may find it otherwise, so it may take another path than the run took. An error for a
    read resolved to the call it makes; a warning for one matched by a method's name alone, on a
    value whose type the check cannot tell."""
    comment = f"; the comment there does not allow it: {read.malformed}" if read.malformed else ""
    allow = f"'# contraagent: allow {read.what}: <reason>' on its line{comment} (contraagent docs tasks, What flow code keeps to)"
    if read.by_name:
        return (
            f"flow: {read.file}:{read.line}: {read.function} calls {read.name} on a value whose type the check cannot "
            f"tell, matched by its name as a method of pathlib.Path that {_READS[read.what]}, which a resume may find "
            f"otherwise and so take another path: {WHAT[read.what]}; when it is no path, give it as a parameter annotated "
            f"with its type, or allow it with {allow}"
        )
    return (
        f"flow: {read.file}:{read.line}: {read.function} {_READS[read.what]} ({read.name}), which a resume may find "
        f"otherwise and so take another path: {WHAT[read.what]}; when the path does not depend on it, allow it with {allow}"
    )


def _kind_clashes(declarations: list[Any]) -> list[str]:
    """Every pair of declarations whose kinds cannot be in one run (`kind_clash`), once."""
    out: list[str] = []
    seen: list[Any] = []
    for spec in declarations:
        if any(spec is s for s in seen):
            continue
        out += [f"flow: {m}" for s in seen if (m := kind_clash(s, spec)) and f"flow: {m}" not in out]
        seen.append(spec)
    return out


def _add_reachable(specs: dict[str, Any], found: list[Any], report: CheckReport) -> None:
    """Add the reachable kinds to `specs` (and to `report.later_kinds` when no task of
    theirs was created yet). Two reachable agent task declarations of one kind that differ
    are a warning, not an error: the code may create only one of them (a default argument
    the caller replaces), and a run raises only when it creates tasks of both."""
    differ: dict[str, list[str]] = {}
    for spec in found:
        seen = specs.get(spec.kind)
        if seen is None:
            specs[spec.kind] = spec
            report.later_kinds.append(spec.kind)
        elif spec.executor == "agent" and seen.executor == "agent" and (parts := seen.differences(spec)):
            differ.setdefault(spec.kind, [])
            differ[spec.kind] += [p for p in parts if p not in differ[spec.kind]]
    report.warnings += [
        f"flow: kind {kind!r} has agent_task declarations with different {', '.join(parts)}; "
        f"a run raises if it creates tasks of two of them; checked as the first one found"
        for kind, parts in differ.items()
    ]


def _layout_errors(graph: Graph, found: list[Any]) -> list[str]:
    """Reachable kinds whose output file template names the file of another kind's
    (`Graph.layout`), each once."""
    errors: list[str] = []
    for spec in found:
        try:
            graph.layout(spec)
        except ValueError as exc:
            if f"flow: {exc}" not in errors:
                errors.append(f"flow: {exc}")
    return errors


def where(exc: BaseException) -> str:
    """`file:line: ` of the innermost frame in the caller's own code: not contraagent, the
    standard library or an installed package (a `FileNotFoundError` names the flow's line,
    not pathlib's)."""
    frames = [f for f in traceback.extract_tb(exc.__traceback__) if _own_code(f.filename)]
    return f"{frames[-1].filename}:{frames[-1].lineno}: " if frames else ""


def _own_code(filename: str) -> bool:
    path = Path(filename).resolve()
    return not filename.startswith("<") and not any(path.is_relative_to(p) for p in _NOT_OWN)


def _outside_state_errors(graph: Graph) -> list[str]:
    """Each created task's `outside_state`, called as the run will call it when the task
    starts: what it raises, or a value that is not JSON (`Graph.starting`)."""
    errs: list[str] = []
    for node in graph.nodes:
        if getattr(node.spec, "outside_state", None) is None:
            continue
        task = graph.starting(graph.task_of(node))
        if why := graph.refusal(task):
            errs.append(f"{node.key}: {why}")
    return errs


def _mcp_errors(pipeline: Pipeline, graph: Graph, run_dir: Path) -> list[str]:
    """`Pipeline(mcp_servers=)` called for each agent task created: what it raises, or a
    value that is no table of servers."""
    if pipeline.mcp_servers is None:
        return []
    adapter = SpecAdapter("check", run_dir, pipeline.cwd, mcp_servers=pipeline.mcp_servers, input_roots=pipeline.input_roots)
    errs: list[str] = []
    for node in graph.nodes:
        if node.spec.executor != "agent" or node.spec.light:
            continue
        try:
            adapter.mcp_servers_of(graph.task_of(node))
        except Exception as exc:
            errs.append(f"{node.key}: mcp_servers: {where(exc)}{type(exc).__name__}: {exc}")
    return errs


#: Who imports a model of an agent task in a process of its own, by the part it is the model of.
_IMPORTER = {
    "output": "the in-session hook",
    "emits": "contraagent's MCP server",
    "asks": "contraagent's MCP server",
    "answers": "flow code's answers",
}
#: Between a kind and the part in the name of a model the import probe is given (`<kind>\t<part>`).
_PART = "\t"


def _schema_errors(specs: dict[str, Any]) -> list[str]:
    """Output schemas, and schemas of the rows a task emits (`emits`) and of its questions and
    answers (`asks`, `answers`), that the call file cannot carry, or that the in-session hook or
    contraagent's MCP server cannot import."""
    errs: list[str] = []
    refs: dict[str, dict[str, Any]] = {}
    for kind, spec in specs.items():
        parts = ("emits", "asks", "answers")
        for part, schema in (("output", spec.output_schema), *((part, getattr(spec, part, None)) for part in parts)):
            if schema is None:
                continue
            try:
                schema.model_json_schema()
            except Exception as exc:
                errs.append(f"{kind}: {part} {schema.__name__} has no JSON Schema: {exc}")
                continue
            ref = schema_ref_of(schema)
            if ref is None:
                model = row_of(schema)  # a rows output is imported by its row
                errs.append(
                    f"{kind}: {part} {model.__qualname__} is defined in {model.__module__}, where {_IMPORTER[part]} "
                    "cannot import it; define it at the top level of an importable module"
                )
            else:
                refs[f"{kind}{_PART}{part}"] = ref.model_dump()
    if refs:
        errs += [f"{name.partition(_PART)[0]}: {msg}" for name, msg in _import_in_fresh_interpreter(refs).items()]
    return errs


def _emits_errors(specs: dict[str, Any]) -> list[str]:
    """Kinds that emit rows (`emits`) or ask questions (`asks`) on a launch that cannot: a light
    launch, which has no MCP server, or a role that names its tools without the `emit` or the
    `ask` tool."""
    errs: list[str] = []
    for kind, spec in specs.items():
        emits, asks = getattr(spec, "emits", None) is not None, getattr(spec, "asks", None) is not None
        if not (emits or asks):
            continue
        if spec.light and emits:
            errs.append(f"{kind}: emits rows, and tools=() (a light launch) has no MCP server to emit them through")
        elif spec.plugin is not None and spec.role is not None:
            if problem := role_tools_problem(spec.plugin, spec.role, emits=emits, asks=asks):
                errs.append(f"{kind}: {problem}")
    return errs


def _example_errors(specs: dict[str, Any]) -> list[str]:
    """Outputs whose example (`examples` in their JSON Schema, the model's own or a field's)
    does not pass their own schema: the value a stub run writes (`contraagent.testing.writes_example`).
    The example of rows is one row, its model's."""
    errs: list[str] = []
    for kind, spec in specs.items():
        model = spec.output_schema
        target = model if model is not None else spec.output if spec.executor == "agent" and spec.output is not str else None
        if target is None:
            continue
        if model is not None and is_rows(model):
            target = model = row_of(model)
        try:
            adapter = TypeAdapter(target)
            schema = adapter.json_schema()
        except Exception:  # no JSON Schema: `_schema_errors` says so
            continue
        if not _has_examples(schema):
            continue
        value, _ = example(schema)
        name = model.__name__ if model is not None else "text"
        try:
            adapter.validate_json(json.dumps(value))
        except ValidationError as exc:
            errs += [
                f"{kind}: output {name}: its example does not pass its own schema: {'.'.join(map(str, e['loc'])) or '<root>'}: {e['msg']}"
                for e in exc.errors()[:3]
            ]
    return errs


def _has_examples(node: Any) -> bool:
    """Whether a JSON Schema declares `examples` (a list) anywhere."""
    if isinstance(node, dict):
        return isinstance(node.get("examples"), list) or any(_has_examples(v) for v in node.values())
    return isinstance(node, list) and any(_has_examples(v) for v in node)


_IMPORT_PROBE = """
import json, sys
from pathlib import Path
from contraagent._internal.contracts.calls import SchemaRef, import_schema
importer = {"output": "the in-session hook", "emits": "contraagent's MCP server"}
out = {}
for name, ref in json.loads(sys.stdin.read()).items():
    if import_schema(SchemaRef(**ref)) is None:
        part = name.partition("\\t")[2]
        out[name] = f"{part} {ref['module']}.{ref['qualname']} cannot be imported from {ref['search_path']} by {importer[part]}"
Path(sys.argv[1]).write_text(json.dumps(out), encoding="utf-8")
"""


def _import_in_fresh_interpreter(refs: dict[str, dict[str, Any]]) -> dict[str, str]:
    """What the hook (`contraagent call validate`) and contraagent's MCP server (`contraagent
    call serve`), each in the same interpreter, would fail to import: one probe for all
    `refs`, each named `<kind>\t<part>` (`output`, `emits`). It has no time limit, as the
    hook has none: a module that blocks at import blocks the hook too, and the caller of
    `contraagent check` stops it. The probe writes its answer to a file, since a module it
    imports may print."""
    try:
        with tempfile.TemporaryDirectory(prefix="probe-", dir=temp_root()) as tmp:
            answer = Path(tmp) / "answer.json"
            done = subprocess.run(
                [sys.executable, "-c", _IMPORT_PROBE, str(answer)],
                input=json.dumps(refs),
                capture_output=True,
                text=True,
                encoding="utf-8",
                errors="replace",
            )
            if done.returncode != 0:
                lines = done.stderr.strip().splitlines()
                cause = lines[-1] if lines else f"exit status {done.returncode}"
                return {name: f"{name.partition(_PART)[2]} import not checked: the probe failed: {cause}" for name in refs}
            return json.loads(answer.read_text(encoding="utf-8"))
    except (ValueError, OSError) as exc:
        return {name: f"{name.partition(_PART)[2]} import not checked: {exc}" for name in refs}


def _validator_errors(specs: list[Any]) -> list[str]:
    errs: dict[str, str] = {}
    for spec in specs:
        for v in spec.validators:
            if not isinstance(v, CommandValidator) or not v.argv:
                continue
            if shutil.which(v.argv[0]) is None:
                errs.setdefault(v.argv[0], f"{spec.kind}: validator {v.name}: {v.argv[0]} is not on PATH")
            if v.needs_call and spec.executor == "python":
                message = f"{spec.kind}: validator {v.name} uses {{call}}; a Python task has no call file"
                errs.setdefault(f"call:{spec.kind}", message)
    return list(errs.values())


def _plugin_errors(specs: dict[str, Any]) -> list[str]:
    errs: list[str] = []
    seen: set[Path] = set()
    for spec in specs.values():
        for plugin in spec.plugins:  # its own plugin, then the skill plugins of skills_from
            if plugin.root in seen:
                continue
            seen.add(plugin.root)
            errs += [f"plugin {plugin.root}: {e}" for e in plugin.lint()]
    return errs


def _check_routing(pipeline: Pipeline, specs: dict[str, Any], report: CheckReport, nodes: list[Node]) -> None:
    """The routing plan of `specs`, and the credential and the working directory each task
    call of `nodes` names (the `credential` and `cwd` of its call options): a credential
    that does not exist, or a route of its kind that cannot carry the call in its
    directory; and each task call whose values cannot fill in its kind's confinement. With the
    plan's kinds, the tasks whose changes may overlap (`_changes_warnings`)."""
    calls = [n for n in nodes if n.credential or n.cwd is not None]
    if not specs:
        return
    with _warnings_of("contraagent") as warnings:
        try:
            plan = RoutingPlan._build(
                pipeline.config,
                list(specs),
                pipeline.backends,
                pipeline.overrides,
                declared={kind: spec.config for kind, spec in specs.items()},
                bases={kind: spec.base_kind for kind, spec in specs.items() if spec.base_kind},
                requirements={kind: spec.requires for kind, spec in specs.items()},
                light=[kind for kind, spec in specs.items() if spec.light],
                all_kinds=False,  # the task tables: `_check_task_tables`
                cwd=pipeline.cwd,
                max_run_spend_usd=pipeline.max_run_spend_usd,
            )
        except RoutingError as exc:
            report.add("routing", [f"routing: {e}" for e in exc.errors])
            plan = None
        except (ContraagentError, ValueError) as exc:  # a malformed [credentials] or [defaults] table
            report.add("routing", [f"routing: {exc}"])
            plan = None
    report.warnings += ["routing: " + _LOG_TAG.sub("", w) for w in warnings]
    if plan is None:
        return
    report.routes = plan.routes()
    billing, guessed = _billing(plan, pipeline.max_run_spend_usd)
    for kind, said in billing.items():
        report.routes[kind] += f"; billing: {said}"
    report.warnings += guessed
    if not pipeline.overrides.credential:  # an override outranks every call's credential
        for kind, keys in _call_credentials(calls).items():
            report.routes[kind] += "".join(f"; credential={c} for {', '.join(ks)}, by their task calls" for c, ks in keys.items())
    refused = [
        f"routing: {n.key}: {called_as(n.credential, n.cwd)}: {p}"
        for n in calls
        for p in plan._call_problems(n.spec.kind, n.credential, n.cwd)
    ]
    report.add("routing", refused)
    report.add("workers", unfilled(nodes, lambda kind: plan.configs[kind].confinement if kind in plan.configs else None))
    report.add("contracts", _partial_errors(specs, plan))
    changes = {kind: spec.changes for kind, spec in specs.items()}
    report.add("workers", check_messages(plan, changes, pipeline.cwd))
    report.warnings += unnamed_messages(plan) + git_messages(plan)
    for kind, shown in add_on_notes(plan).items():
        report.routes[kind] = report.routes.get(kind, "") + f"; add-ons shown: {', '.join(shown)}"
    kinds = kind_specs(plan, changes, pipeline.cwd)
    report.workers = list(dict.fromkeys(k.worker for k in kinds if k.worker is not None))
    report.confined_workers = confined_workers(kinds)
    tables = pipeline.config.task_tables([])
    report.add(
        "tasks",
        [
            f"{kind}: keep_failed_changes keeps the files under changes=, and agent_task({kind!r}) declares no changes"
            for kind, rc in plan.configs.items()
            if rc.keep_failed_changes and kind in specs and not specs[kind].changes
        ]
        + [
            f"{kind}: [tasks.{name}] carry_emitted = true, and agent_task({kind!r}) declares {why}, so its tasks start over on a "
            "resume; drop carry_emitted"
            for kind, spec in specs.items()
            if spec.executor == "agent"
            for why in (["changes="] if spec.changes else []) + (["rerun_on_resume=True"] if spec.rerun_on_resume else [])
            for name in dict.fromkeys((kind, spec.base_kind))
            if name and tables.get(name, {}).get("carry_emitted") is True
        ],
    )
    report.warnings += _changes_warnings(pipeline, nodes, plan.configs)
    report.warnings += [
        f"routing: {kind}: safety_stop_failover = {list(rc.safety_stop_failover)} moves a launch to its next hop, "
        f"and the kind has no failover chain; give it [[tasks.{kind}.fallbacks]]"
        for kind, rc in plan.configs.items()
        if rc.safety_stop_failover and kind in specs and (kind not in plan.routers or len(plan.routers[kind].routes) < 2)
    ]
    agents = {rc.agent for rc in plan.configs.values()} | {r.agent for router in plan.routers.values() for r in router.routes}
    for agent in sorted(agents):
        backend = pipeline.backends.get(agent)
        if backend is not None and backend.binary and shutil.which(backend.binary, path=backend.base_path()) is None:
            report.warnings.append(f"routing: {agent}: {backend.binary} is not on PATH; its launches would fail")
    _check_models(pipeline, plan, report)


def _billing(plan: RoutingPlan, run_cap: float | None) -> tuple[dict[str, str], list[str]]:
    """How the chain of each kind is billed, by kind name: of each route and each credential it
    launches with (a pool's members), metered or flat-rate, and why: as the credential's table
    declares (`billing`), else as the route's coding agent tells from the host
    (`Backend.metered`); one word for the chain when every hop is billed alike for one reason.
    And one warning for each credential that a coding agent takes for a flat-rate login from
    what it found, where no table declares it, however many kinds and routes use it: a
    `subscription` and an `oauth_token` are logins by their type, but an `ambient` credential or
    a key that the agent takes for a login records a cost of 0 for every launch, and under a cap
    of money no cap bounds what it is charged."""
    said: dict[str, str] = {}
    guessed: dict[str, tuple[Credential, list[str], bool]] = {}  # by credential: it, the agents, whether a cap of money is over it
    for kind, rc in plan.configs.items():
        capped = rc.max_spend_usd is not None or rc.max_budget_usd is not None or run_cap is not None
        router = plan.routers.get(kind)
        routes = router.routes if router is not None else [Route(rc.agent, rc.model, rc.credential)]
        parts: dict[str, tuple[str, str]] = {}
        for route in routes:
            backend = plan.backends.get(route.agent)
            credential = plan.credentials.get(route.credential or rc.credential)
            if backend is None or credential is None:
                continue  # refused, or a backend of no route: the routing check says so
            members = [plan.credentials[m] for m in credential.members] if isinstance(credential, Pool) else [credential]
            for member in members:
                hop = str(Route(route.agent, route.model, member.label))
                metered = is_metered(backend, member, route.model)
                why = "declared" if member.billing is not None else f"as {route.agent} tells"
                parts[hop] = ("metered" if metered else "flat-rate", why)
                if not metered and member.billing is None and not isinstance(member, (Subscription, OAuthToken)):
                    _, agents, before = guessed.get(member.label, (member, [], False))
                    guessed[member.label] = (member, [*agents, route.agent] if route.agent not in agents else agents, before or capped)
        if len(set(parts.values())) == 1:
            billing, why = next(iter(parts.values()))
            said[kind_name(kind)] = f"{billing} ({why})"
        elif parts:
            said[kind_name(kind)] = ", ".join(f"{hop} {billing} ({why})" for hop, (billing, why) in parts.items())
    return said, [_guessed_flat_rate(member, agents, capped) for member, agents, capped in guessed.values()]


def _guessed_flat_rate(member: Credential, agents: list[str], capped: bool) -> str:
    """The one warning of a credential that `agents` take for a flat-rate login from what they
    found on this host, where no table declares its billing (`_billing`): with the table that
    declares it."""
    who = " and ".join(agents)
    bounds = ", and no cap of money bounds it" if capped else ""
    if member.type == "ambient" and member.label == "ambient":
        declare = 'add [credentials.host] with type = "ambient" and billing = "flat-rate", and set [defaults] credential = "host"'
    else:
        declare = f'add billing = "flat-rate" to [credentials.{member.label}]'
    return (
        f"routing: credential {member.label}: {who} {'take' if len(agents) > 1 else 'takes'} it for a flat-rate login on "
        f"this host, so each launch records a cost of 0{bounds}; to declare it, {declare} (contraagent docs routing, Budgets)"
    )


def _changes_warnings(pipeline: Pipeline, nodes: list[Node], configs: Mapping[str, Any]) -> list[str]:
    """The tasks whose `changes` patterns may cover the same files (`overlap`, each relative
    to its working directory) and that would otherwise run at once: neither after the
    other, with no claim they share that one task holds at a time, and not of one kind that
    runs one task at a time. The queue runs them one at a time (`Graph.conflicts`). One line
    for each pair of kinds, with the first two such tasks and their patterns."""
    by_key = {n.key: n for n in nodes}
    cwd = Path(pipeline.cwd) if pipeline.cwd is not None else Path.cwd()
    capacity = pipeline.queue_options.get("claim_capacity") or {}
    earlier: dict[str, set[str]] = {}

    def before(key: str) -> set[str]:
        """Every key the task of `key` comes after, directly or through other tasks."""
        if key not in earlier:
            earlier[key] = found = set()
            todo = list(by_key[key].after) if key in by_key else []
            while todo:
                dep = todo.pop()
                if dep not in found:
                    found.add(dep)
                    todo += by_key[dep].after if dep in by_key else ()
        return earlier[key]

    def apart(a: Node, b: Node) -> bool:
        if a.key in before(b.key) or b.key in before(a.key):
            return True
        if a.spec.kind == b.spec.kind and getattr(configs.get(a.spec.kind), "max_concurrent", None) == 1:
            return True
        shared = set(a.claims) & set(b.claims)
        return any((entry := claim_entry(capacity, name)) is None or entry == 1 for name in shared)

    found: dict[frozenset[str], list[tuple[str, str, str, str]]] = {}
    changing = [n for n in nodes if n.changes]
    for i, a in enumerate(changing):
        for b in changing[i + 1 :]:
            if apart(a, b):
                continue
            both = overlap(a.cwd or cwd, a.changes, b.cwd or cwd, b.changes)
            if both is not None:
                found.setdefault(frozenset((a.spec.kind, b.spec.kind)), []).append((a.key, b.key, *both))
    return [
        f"{one} and {other}{f' (and {len(pairs) - 1} more such pairs)' if len(pairs) > 1 else ''} run one at a time: "
        f"their changes patterns {pa!r} and {pb!r} may cover the same files, and a failed attempt of one would remove the "
        "files the other created meanwhile. Put {unit} in the patterns to let them run together "
        "(contraagent docs tasks, Files a task changes)"
        for pairs in found.values()
        for one, other, pa, pb in pairs[:1]
    ]


def _call_credentials(calls: list[Node]) -> dict[str, dict[str, list[str]]]:
    """The task keys of the `calls` that name a credential, by kind name and that credential."""
    out: dict[str, dict[str, list[str]]] = {}
    for node in (n for n in calls if n.credential):
        out.setdefault(kind_name(node.spec.kind), {}).setdefault(node.credential, []).append(node.key)
    return out


def _partial_errors(specs: dict[str, Any], plan: RoutingPlan) -> list[str]:
    """Kinds whose `partial_on` (given in code or in `[tasks.<kind>]`) can keep nothing: no
    output, or an output in the final message, which a stopped launch never gives."""
    errs: list[str] = []
    for kind, spec in specs.items():
        rc = plan.configs.get(kind)
        if rc is None or not rc.partial_on:
            continue
        if spec.output is None or spec.output_from != "file":
            what = "has no output" if spec.output is None else 'gives its output in its final message (output_from="message")'
            errs.append(
                f"{kind}: partial_on = {list(rc.partial_on)} keeps the output file a stopped launch wrote, and the task {what}; "
                f"drop partial_on from agent_task({kind!r}) or [tasks.{kind}]"
            )
    return errs


def _check_models(pipeline: Pipeline, plan: RoutingPlan, report: CheckReport) -> None:
    """Each route's model against its coding agent's own list. A provider-qualified id
    (`provider/model`) the list lacks is an error; a bare name the list lacks is a
    warning, since an agent may resolve it another way (omp: a role alias, a fuzzy match)."""
    routes: dict[tuple[str, str], list[str]] = {}  # (agent, model) -> kinds
    for kind, rc in plan.configs.items():
        router = plan.routers.get(kind)
        pairs = [(r.agent, r.model) for r in router.routes] if router is not None else [(rc.agent, rc.model)]
        for pair in pairs:
            if pair[1] and kind_name(kind) not in routes.setdefault(pair, []):
                routes[pair].append(kind_name(kind))
    catalogues: dict[str, set[str] | None] = {}
    for (agent, model), kinds in routes.items():
        backend = pipeline.backends.get(agent)
        if backend is None:
            continue
        if agent not in catalogues:
            catalogues[agent] = backend._catalogue_in(pipeline.cwd)  # where the run's launches run
        listed = catalogues[agent]
        if listed is None or _listed(model, listed):
            continue
        which = f"{', '.join(kinds)}: model {model!r} is not in the {agent} model list{did_you_mean(model, listed)}"
        if "/" in model:
            report.add("routing", [f"routing: {which}"])
        else:
            report.warnings.append(f"routing: {which}; {agent} may still resolve it")


def _listed(model: str, listed: set[str]) -> bool:
    """`model` names a listed id: exactly, with a `:<effort>` suffix, or without its provider."""
    base = model.rpartition(":")[0]
    if model in listed or base in listed:
        return True
    if "/" in model:
        return False
    bare = {m.partition("/")[2] for m in listed}
    return model in bare or base in bare


@contextlib.contextmanager
def _warnings_of(logger_name: str) -> Generator[list[str]]:
    """The warnings `logger_name` (and its children) log inside the block."""
    caught: list[str] = []

    class Catch(logging.Handler):
        def emit(self, record: logging.LogRecord) -> None:
            caught.append(record.getMessage())

    handler = Catch(logging.WARNING)
    logger = logging.getLogger(logger_name)
    logger.addHandler(handler)
    try:
        yield caught
    finally:
        logger.removeHandler(handler)
