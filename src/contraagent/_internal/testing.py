"""The stub coding agent: `contraagent.testing` publishes it, and its module docstring is
the reference (the replies, the script keys, a stub run).
"""

from __future__ import annotations

import copy
import dataclasses
import json
import os
import subprocess
import threading
import time
from collections.abc import Callable, Iterable, Mapping
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

from pydantic import BaseModel

from contraagent._internal.backends import Backend, backend_class, known_agents, notice_hooks, plugin_files
from contraagent._internal.backends.base import is_metered
from contraagent._internal.backends.credentials import Credential, CredentialBinding
from contraagent._internal.backends.launch import CallUsage, Launch, LaunchResult, Needs, QuotaRefusal, Stop, Usage
from contraagent._internal.backends.streams import resolve_format
from contraagent._internal.backends.transcript import Transcript
from contraagent._internal.backends.wire import feedback_errors
from contraagent._internal.contracts import mcp_server
from contraagent._internal.contracts.calls import CallFile
from contraagent._internal.contracts.contract import DEFAULT_MAX_CORRECTIONS, example
from contraagent._internal.contracts.rows import rows_text
from contraagent._internal.dispatch.records import QuotaReading, SafetyStop
from contraagent._internal.dispatch.task import kind_matches
from contraagent._internal.dispatch.templates import fill_example
from contraagent._internal.platform import envvars
from contraagent._internal.platform.commands import commands
from contraagent._internal.platform.groups import groups
from contraagent._internal.routing.preflight import PROBE_PROMPT
from contraagent._internal.runs import emitted, notices
from contraagent._internal.runs.times import now_iso

_UNSET: Any = object()


@dataclass(frozen=True)
class Reply:
    """What the stub does on one launch. Build one with `writes`, `writes_nothing`, `fails`, `rate_limited`, `asks`."""

    output: Any = _UNSET
    stop: Stop = Stop.COMPLETED
    reason: str = ""
    #: The quota reading the launch reports.
    quota: QuotaReading | None = None
    #: Set when the launch is refused for its quota (`rate_limited`).
    quota_refusal: QuotaRefusal | None = None
    cost_usd: float | None = None
    peak_context: int | None = None
    context_window: int | None = None
    #: The safety stops the launch reports.
    safety_stops: tuple[SafetyStop, ...] = ()
    #: The rows the launch emits, in order, before it writes its output (`writes(emits=)`).
    emits: tuple[Any, ...] = ()
    #: The question the launch asks flow code before it goes on (`asks`), and what it does with
    #: the answer; None: it asks none.
    question: Any = None
    then: Callable[[Any], Any] | None = None


def writes(
    value: Any,
    *,
    stop: Stop = Stop.COMPLETED,
    cost_usd: float | None = None,
    quota: QuotaReading | None = None,
    peak_context: int | None = None,
    context_window: int | None = None,
    safety_stops: Iterable[SafetyStop] = (),
    emits: Iterable[Any] = (),
) -> Reply:
    """Write `value` to the call's output file: a pydantic model or any JSON value as JSON, a `str` as is;
    for rows (`Rows[Row]`), a list of models or dicts as one JSON object per line.
    `stop`: how the launch ends after it wrote the file; `Stop.TIMEOUT` or `Stop.STALLED` plays a
    launch the runner stopped after it wrote what it had (`agent_task(partial_on=)`).
    `cost_usd` is what this launch cost; under the name of a coding agent that reports a resumed
    session's cost so far (Claude Code, `Backend.cost_is_session_total`), the stub reports that
    running total, as the agent does. On a flat-rate login (a `subscription` credential, or one
    whose `billing` is `"flat-rate"`) it is the launch's list-price estimate, and the launch
    costs 0. `quota`: the quota reading the launch reports (`five_hour_pct`, `seven_day_pct`,
    ...; received now when it names no `observed_at`), which quota caps and `quota_rule` judge.
    `peak_context`: the launch reports one API call of this many input tokens, its peak
    context (`LaunchResult.peak_context`), which `context_warn_pct` judges; without it the
    launch reports no API call. `context_window`: the context window the launch reports for
    its model (`LaunchResult.context_window`); without it the launch reports none.
    `safety_stops`: the safety stops the launch reports (`SafetyStop`): it still ends on
    `stop` with the file written, which `safety_stop_failover` judges.
    `emits`: the rows the launch emits before it writes the output, in order, each a pydantic
    model or its JSON (a dict), for a task whose kind emits rows (`agent_task(emits=)`). The
    stub emits each one as the coding agent does, through the `emit` tool of the launch's
    contraagent MCP server, with that server's session and attempt: the tool checks it and
    appends it to the task's emitted rows log, or refuses it, and the transcript shows each
    call and its answer. A refused row is not emitted again; a launch with no such server
    (its kind emits no rows) fails and says so."""
    return Reply(
        output=value,
        stop=stop,
        cost_usd=cost_usd,
        quota=quota,
        peak_context=peak_context,
        context_window=context_window,
        safety_stops=tuple(safety_stops),
        emits=tuple(emits),
    )


#: The output of `writes_example()`: built from the output's schema when it is played.
_EXAMPLE: Any = object()


def writes_example() -> Reply:
    """Write the output's example: at every part of its schema, the first of its
    `examples` (the model's own, a field's), else the smallest value that part accepts
    (required fields only, the shortest lists and strings, numbers nearest zero). A text
    output is the first of the `examples` of its `Annotated[str, Field(examples=[...])]`,
    else `stub`. Rows (`Rows[Row]`) are one row, the example of `Row`. In each string of it,
    `{unit}`, `{key}`, `{kind}` and `{params.<name>}` are the task call's, as in a claim (`claims=`), when the value is a string or a
    number; any other field stays as written. A schema rule it cannot build where there is no example (`pattern`)
    fails the reply and names it. As a task's only reply (not in a list, not from a
    callable), a value its validators reject ends the task `invalid_output` after one
    round, with no correction round and no retry. For a kind that emits rows
    (`agent_task(emits=)`), the launch first emits one row, the example of the row's model
    built the same way, as `writes(emits=)` does, unless the task emitted a row already."""
    return Reply(output=_EXAMPLE)


def writes_nothing(*, emits: Iterable[Any] = ()) -> Reply:
    """Complete without writing the output file; `emits`: the rows it emits first, as `writes(emits=)`."""
    return Reply(emits=tuple(emits))


def fails(stop: Stop = Stop.ERROR, reason: str = "stub: scripted failure", *, emits: Iterable[Any] = ()) -> Reply:
    """End the launch on `stop` without writing anything; `emits`: the rows it emits before
    it ends, as `writes(emits=)`: they stay emitted whatever the task's end."""
    return Reply(stop=stop, reason=reason, emits=tuple(emits))


def asks(question: Any, then: Callable[[Any], Any]) -> Reply:
    """Ask flow code `question`, a pydantic model or its JSON (a dict), for a task whose kind asks
    questions (`agent_task(asks=)`): the question is checked against the kind's model and
    appended to the task's emitted rows log as a question of the launch's session, or refused, and
    the transcript shows the call. When the task's notices log holds the answer, the launch goes
    on with what `then(answer)` returns, a reply (another `asks(...)` asks the next question) or a
    value to write: `answer` is the answer's JSON (a dict), or None when the run answered with no
    value (no flow call read the task's questions, or nothing else could answer it) or refused
    the question. Else the launch ends its turn there, writing nothing: the task stops with the
    stop `asked` and waits, queued, for the answer. Once the answer came, its attempt goes on with
    the next reply of its script (a list's next reply, or a callable's next call): `asks` with the
    same question finds it, a question equal to one the task's life asked before being that one,
    and reads the answer. It fails when its kind asks no questions."""
    return Reply(question=question, then=then)


def rate_limited(retry_after_s: float | None = None) -> Reply:
    """A 429, a quota refusal with the cool-off `retry_after_s`: the task moves to its next
    failover hop, if it has one."""
    return Reply(stop=Stop.RATE_LIMITED, reason="stub: 429 Too Many Requests", quota_refusal=QuotaRefusal(retry_after_s=retry_after_s))


@dataclass(frozen=True)
class StubLaunch:
    """One launch the stub received: what a reply callable is given, and what `StubAgent.launches` records."""

    run: str
    key: str
    kind: str
    unit: str
    params: dict[str, Any]
    #: The launch's LLM (the route's model on a failover hop).
    model: str
    role: str | None
    #: 1-based count of this task's replies in this run: correction rounds, retries, hops and replies within a launch all count.
    n: int
    #: True for a resumed round: a correction round, sent the failed checks, a continuation round,
    #: or an answer round, sent that flow code answered its question.
    resumed: bool
    #: The launch's prompt, or for a reply within the launch what the stop hook said.
    prompt: str
    call: CallFile = field(repr=False)
    #: The `Launch` itself: its budget (`limits`), `env`, `plugin_dirs`, credential, working
    #: directory (`cwd`) and MCP servers file (`mcp_config`, there while the launch runs).
    launch: Launch = field(repr=False)
    #: True for a reply within the round, after a stop hook sent the output back.
    in_round: bool = False


@dataclass(frozen=True)
class StubTask:
    """One Python task a stub run played: what a reply callable is given, and what
    `StubAgent.played` records."""

    run: str
    key: str
    kind: str
    unit: str
    #: The function's arguments, upstream outputs resolved.
    params: dict[str, Any] = field(repr=False)
    #: 1-based count of this task's replies in this run.
    n: int


class StubAgent(Backend):
    """A coding agent that reads its call file and plays the reply scripted for the task.

    `script`: task key or kind -> reply (the kinds of reply: `contraagent.testing`'s module docstring). `default`: the
    reply of a task with none scripted (`writes_example()` in `contraagent run --stub`).
    `execute`: in a stub run, the Python task kinds whose functions run instead of
    being played, by name or `fnmatch` pattern (`("*",)`: every Python task's, and the stub
    agent plays the agent tasks only). `delay_s`: a pause per launch, for watching a stub run in the monitor.
    """

    name = "stub"
    binary = ""
    # It plays a launch with no tools as well as any other; under a coding agent's name it
    # can do what that agent can (`_named`), so routing refuses there what it refuses for real.
    light_launch = True

    @classmethod
    def tool_deny_problem(cls, denied: tuple[str, ...]) -> str | None:
        """It denies what it is told to: it calls no tool."""
        return None

    def __init__(
        self,
        script: Mapping[str, Any] | None = None,
        *,
        default: Any = _UNSET,
        execute: Iterable[str] = (),
        delay_s: float = 0.0,
    ) -> None:
        super().__init__(base_env={})
        self.script: dict[str, Any] = dict(script or {})
        self.default = default
        self.execute: frozenset[str] = frozenset(execute)
        self.delay_s = delay_s
        #: Every launch, in the order they arrived.
        self.launches: list[StubLaunch] = []
        #: Every Python task a stub run played, in the order they ran.
        self.played: list[StubTask] = []
        self._counts: dict[tuple[str, str], int] = {}
        #: Each session's cost so far, for a name whose coding agent reports that on a resume.
        self._session_costs: dict[str, float] = {}
        #: The sessions whose output is the example, written for a reply that is the same on
        #: every launch: the stub cannot answer a correction round or a retry with anything else.
        self._example_sessions: set[str] = set()
        #: How many questions the stub asked for each task key.
        self._asks: dict[str, int] = {}
        self._lock = threading.Lock()

    def backends(self, names: Iterable[str] | None = None) -> dict[str, StubAgent]:
        """This stub under every coding-agent name (default: every registered one, and `stub`),
        for `Pipeline(backends=...)`: a config's routes and failover hops all land on it.
        Each answers to its own name (the journal's `agent`) and shares this one's
        script and record of launches."""
        return {n: self._named(n) for n in (*(names if names is not None else known_agents()), self.name)}

    def _named(self, name: str) -> StubAgent:
        view = copy.copy(self)  # shallow: the script, the launches and the lock stay shared
        view.name = name
        cls = backend_class(name)
        if cls is not None:
            view.light_launch = cls.light_launch
            view.cost_is_session_total = cls.cost_is_session_total
            view.tool_deny_problem = cls.tool_deny_problem
            view.reports_cost = cls.reports_cost
        return view

    def launches_of(self, key: str, run: str | None = None) -> list[StubLaunch]:
        """The launches of task `key`, of every run or of `run`."""
        return [launch for launch in self.launches if launch.key == key and run in (None, launch.run)]

    # --- Backend -----------------------------------------------------------

    def argv(self, launch: Launch) -> list[str]:
        return ["stub", "--model", launch.model or "-", "--agent", launch.role or "-"]

    def env(self, launch: Launch) -> dict[str, str]:
        return {}

    def bind_credential(
        self, credential: Credential, model: str = "", *, env: dict[str, str] | None = None, label: str = ""
    ) -> CredentialBinding:
        """Any credential: the stub makes no API call, so none is used in place of another."""
        return CredentialBinding(isolated=True, isolation="stub: no API calls")

    def confined(self, launch: Launch) -> Needs | None:
        """Nothing to add under its own name: it starts no process and calls no API, so it runs
        confined anywhere. Under a coding agent's name, None when that agent cannot run confined,
        so routing refuses there what it refuses for real."""
        cls = backend_class(self.name)
        if cls is not None and cls.confined is Backend.confined:
            return None
        return Needs()

    def resumable(self, launch: Launch) -> Launch:
        return launch  # the session id in each result is enough to resume

    def resumed(self, launch: Launch, prior: LaunchResult, prompt: str) -> Launch | None:
        """None after the example of a reply that is the same on every launch: it
        would write that value again, so the output's checks end the task (`invalid_output`)."""
        with self._lock:
            if prior.session_id in self._example_sessions:
                return None
        return super().resumed(launch, prior, prompt)

    def run(self, launch: Launch) -> LaunchResult:
        started = time.monotonic()
        call_path = CallFile.path_of(launch)
        if call_path is None and launch.prompt == PROBE_PROMPT:
            return self._result(launch, started, writes_nothing())  # a preflight's probe answers
        if call_path is None:
            return self._result(launch, started, fails(reason="stub: no call file (an agent task without a call file)"))
        call = CallFile.read(call_path)
        self.mark_launch(launch)
        self._tool(launch, f"{call.key}-read", "Read", str(call_path), json.dumps(call.params, ensure_ascii=False)[:2000])
        record = self._record(launch, call, prompt=launch.prompt, in_round=False)
        message: list[str] = []  # the final message, for an output taken from it
        reply = self._play(launch, call, record, message)
        fixed = self._fixed_example(record) and reply.stop is Stop.COMPLETED and call.output is not None
        objections: list[list[str]] = []
        left = _corrections_left(launch)
        waits = reply.then is not None  # the turn ended on a question with no answer: no stop hook objects
        # A stop hook's objection to the example would get the same value back.
        while reply.stop is Stop.COMPLETED and not fixed and not waits and self._continues_on_stop_hook():
            try:
                said = self._stop_hooks(launch, active=bool(objections), deadline=started + launch.limits.timeout_s)
            except _PastTimeout:
                reply = dataclasses.replace(reply, stop=Stop.TIMEOUT, reason="stub: a Stop hook was running")
                break
            if said is None or len(objections) >= left:  # a hook that ignores both is held to the budget
                break
            objections.append(feedback_errors(said))
            self._text(launch, f"stop hook: {said}")
            reply = self._play(launch, call, self._record(launch, call, prompt=said, in_round=True), message)
        self._text(launch, message[-1] if message else f"stub: {_describe(reply)}")
        result = self._result(launch, started, reply)
        result.hook_errors = objections
        result.result_text = message[-1] if message else ""
        if fixed:
            result.retryable = False  # another attempt writes the same value
            with self._lock:
                self._example_sessions.add(result.session_id)
        return result

    def _record(self, launch: Launch, call: CallFile, *, prompt: str, in_round: bool) -> StubLaunch:
        with self._lock:
            n = self._counts[call.run, call.key] = self._counts.get((call.run, call.key), 0) + 1
            record = StubLaunch(
                run=call.run,
                key=call.key,
                kind=call.kind,
                unit=call.unit,
                params=call.params,
                model=launch.model,
                role=launch.role,
                n=n,
                resumed=bool(launch.resume) and not in_round,
                prompt=prompt,
                call=call,
                launch=launch,
                in_round=in_round,
            )
            self.launches.append(record)
        return record

    def _play(self, launch: Launch, call: CallFile, record: StubLaunch, message: list[str]) -> Reply:
        """The scripted reply to `record`, its output written: to the output file, or, for an
        output taken from the final message, to `message`."""
        reply = self._reply(record)
        if self.delay_s:
            time.sleep(self.delay_s)
        refused = self._emit_rows(launch, call, record, reply)
        if refused is not None:
            return refused
        while reply.then is not None:
            answered = self._ask(launch, call, record, reply)
            if isinstance(answered, Reply):
                return answered  # a failure, or `reply` itself: the turn ends on its question
            got = reply.then(answered[0])
            reply = got if isinstance(got, Reply) else writes(got)
            refused = self._emit_rows(launch, call, record, reply)
            if refused is not None:
                return refused
        # A reply that writes and then stops (`writes(value, stop=...)`) writes a file, never a final message.
        writing = reply.stop is Stop.COMPLETED or (call.output is not None and call.output.from_ == "file")
        if reply.output is not _UNSET and writing:
            if call.output is None:
                if reply.output is _EXAMPLE:
                    return writes_nothing()  # the example of a task with no output
                return fails(reason=f"stub: {call.key} declares no output, but its reply writes one")
            if reply.output is _EXAMPLE:
                if record.resumed or record.in_round:
                    # The same value again cannot pass: the checks that refused it are not the schema's.
                    return fails(reason=f"stub: the example of {call.key} fails its checks; script a reply for it")
                schema = call.output.json_schema
                text = call.output.format == "text" and not schema.get("examples")
                value, problems = ("stub", []) if text else example(schema)
                if problems:
                    return fails(reason=f"stub: no example for {call.key}: {'; '.join(problems)}")
                value = fill_example(value, unit=call.unit, key=call.key, kind=call.kind, params=call.params)
                if call.output.format == "jsonl":
                    value = [value]  # one row
                reply = writes(value, cost_usd=reply.cost_usd)
            text = _text_of(reply.output, call.output.format)
            if call.output.from_ == "message":
                message.append(text)
                return reply
            path = Path(call.output.path)
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text, encoding="utf-8", newline="\n")
            self._tool(launch, f"{call.key}-{record.n}-write", "Write", call.output.path, "ok")
        return reply

    def _emit_rows(self, launch: Launch, call: CallFile, record: StubLaunch, reply: Reply) -> Reply | None:
        """Emit the rows of `reply` (`writes(emits=)`) through the `emit` tool of the launch's
        contraagent MCP server, as the coding agent would call it, each call and its answer in
        the transcript; for `writes_example()` of a kind that emits rows, the example of a row,
        unless the task emitted one already. None when the rows were played; a failing reply
        when the launch has no such server."""
        rows: list[Any] = list(reply.emits)
        first = not (record.resumed or record.in_round)
        if not rows and reply.output is _EXAMPLE and call.emits is not None and first and not emitted.told(call.emits.log):
            value, problems = example(call.emits.json_schema)
            if problems:
                return fails(reason=f"stub: no example of a row for {call.key}: {'; '.join(problems)}")
            rows = [fill_example(value, unit=call.unit, key=call.key, kind=call.kind, params=call.params)]
        if not rows:
            return None
        table = plugin_files.mcp_servers(launch.mcp_config).get(mcp_server.SERVER) if launch.mcp_config else None
        if table is None:
            return fails(reason=f"stub: the reply of {call.key} emits rows, and its launch has no emit tool (agent_task(emits=))")
        try:
            emitter = mcp_server.Emitter.from_env(table.get("env") or {})
        except (OSError, ValueError) as exc:
            return fails(reason=f"stub: the emit tool of {call.key} cannot start: {exc}")
        for i, row in enumerate(rows):
            arguments = row.model_dump(mode="json", by_alias=True) if isinstance(row, BaseModel) else row
            answer = emitter.emit(arguments)
            self._tool_call(launch, f"{call.key}-{record.n}-emit-{i}", mcp_server.EMIT_TOOL, arguments, answer.text, answer.error)
        return None

    def _ask(self, launch: Launch, call: CallFile, record: StubLaunch, reply: Reply) -> Reply | tuple[Any]:
        """Ask the question of `reply` (`asks`) through the code of the `ask` tool
        (`mcp_server.Asker`), as the launch's session (its `CONTRAAGENT_SESSION`, whose id begins
        with its attempt), and read the answer in the task's notices log as the tool does: the
        answer's JSON, or None for an answer with no value or a refused question, in a tuple;
        `reply` itself when there is no answer yet, the launch then ending its turn on it. A
        failing reply when the task's kind asks no questions (its call file has no `asks`)."""
        session = launch.env.get(envvars.SESSION, "")
        attempt = session.partition(".")[0]
        if call.asks is None or not attempt.isdigit():
            return fails(reason=f"stub: the reply of {call.key} asks a question, and its kind asks none (agent_task(asks=))")
        asker = mcp_server.Asker(call, session=session, attempt=int(attempt))
        question = reply.question
        arguments = question.model_dump(mode="json", by_alias=True) if isinstance(question, BaseModel) else question
        with self._lock:  # each call named apart in the transcript
            asked_before = self._asks[call.key] = self._asks.get(call.key, 0) + 1
        cid = f"{call.key}-{record.n}-ask-{asked_before}"
        asked = asker.ask(arguments)
        self._tool_call(launch, cid, mcp_server.ASK_TOOL, arguments, asked.text, asked.error)
        if asked.error:
            return (None,)
        if asked.handed is None:  # no answer yet: the turn ends on the question
            return reply
        return (None if asked.handed in (notices.NO_READER, notices.NO_ANSWER) else json.loads(asked.handed),)

    def _stop_hooks_file(self) -> str | None:
        """The rendered hooks file whose Stop hooks the coding agent this stub plays runs,
        going on with the launch when one objects (`Backend.stop_hooks_file`); None when it does not."""
        cls = backend_class(self.name)
        return cls.stop_hooks_file if cls is not None else None

    def _continues_on_stop_hook(self) -> bool:
        """Whether the coding agent this stub plays goes on with the launch when a stop hook objects."""
        return self._stop_hooks_file() is not None

    def _stop_hooks(self, launch: Launch, *, active: bool, deadline: float) -> str | None:
        """Run the launch's plugins' Stop hooks as the coding agent does; what the first one
        that objects (exit 2) says, or None when they all let the agent stop. A hook still
        running at `deadline` (`time.monotonic()`, the end of the launch's `timeout_s`) is
        stopped with its process group, and `_PastTimeout` is raised."""
        payload = json.dumps({"hook_event_name": "Stop", "stop_hook_active": active, "session_id": launch.label})
        # contraagent's own notice hooks are not played: a stub makes no turn, and a notice
        # reaches its launches as a session starts or resumes.
        for plugin_dir in (d for d in launch.plugin_dirs if Path(d) != notice_hooks.PLUGIN):
            rendered = Path(plugin_dir) / (self._stop_hooks_file() or "")
            try:
                declared = json.loads(rendered.read_text(encoding="utf-8")).get("hooks", {}).get("Stop", [])
            except (OSError, ValueError):
                continue
            env = {**os.environ, **launch.env, "CLAUDE_PLUGIN_ROOT": str(plugin_dir)}
            for command in (h.get("command", "") for group in declared for h in group.get("hooks", [])):
                returncode, stderr = _run_hook([commands.bash(env) or "bash", "-c", command], payload, launch.cwd, env, deadline)
                if returncode == 2:
                    return stderr.strip() or "the stop hook objected"
        return None

    # --- a stub run's Python tasks --------------------------------------------

    def plays(self, kind: str) -> bool:
        """Whether a stub run plays a Python task of `kind` (rather than running its function)."""
        return not kind_matches(kind, self.execute)

    def play_python(
        self,
        run: str,
        key: str,
        kind: str,
        unit: str,
        params: dict[str, Any],
        json_schema: dict[str, Any] | None,
        *,
        rows: bool = False,
    ) -> tuple[bool, Any]:
        """A stub run's Python task: (whether it returns an output, the output). `json_schema`
        is its output's schema, None for a task with no output; with `rows`, the schema of one
        row, and the example is one row. A failure raises, as the function would."""
        with self._lock:
            n = self._counts[run, key] = self._counts.get((run, key), 0) + 1
            task = StubTask(run=run, key=key, kind=kind, unit=unit, params=params, n=n)
            self.played.append(task)
        reply = self._reply(task)
        if reply.stop is not Stop.COMPLETED:
            raise RuntimeError(reply.reason or f"stub: {reply.stop.value}")
        if reply.output is _UNSET:
            return False, None
        if reply.output is _EXAMPLE:
            if json_schema is None:
                return False, None
            value, problems = example(json_schema)
            if problems:
                raise RuntimeError(f"stub: no example for {key}: {'; '.join(problems)}")
            value = fill_example(value, unit=unit, key=key, kind=kind, params=params)
            return True, [value] if rows else value
        return True, reply.output

    # --- internals ---------------------------------------------------------

    def _entry(self, launch: StubLaunch | StubTask) -> Any:
        return self.script.get(launch.key, self.script.get(launch.kind, self.default))

    def _fixed_example(self, launch: StubLaunch) -> bool:
        """Whether `launch`'s reply is `writes_example()` on every launch of its task (not a
        list of replies, not a callable)."""
        entry = self._entry(launch)
        return isinstance(entry, Reply) and entry.output is _EXAMPLE

    def _reply(self, launch: StubLaunch | StubTask) -> Reply:
        entry = self._entry(launch)
        if entry is _UNSET:
            scripted = ", ".join(sorted(self.script)) or "nothing"
            return fails(reason=f"stub: no reply scripted for {launch.key} (kind {launch.kind}); scripted: {scripted}")
        if isinstance(entry, (list, tuple)):
            if not entry:
                return fails(reason=f"stub: the reply list for {launch.key} is empty")
            entry = entry[min(launch.n, len(entry)) - 1]
        if callable(entry) and not isinstance(entry, type):
            entry = entry(launch)
        return entry if isinstance(entry, Reply) else writes(entry)

    # The transcript, in the stream format the monitor reads for this name (`claude`'s or `omp`'s).

    def _text(self, launch: Launch, text: str) -> None:
        if resolve_format(self.name) == "claude":
            self._emit(launch, {"type": "assistant", "message": {"content": [{"type": "text", "text": text}]}})
        else:
            self._emit(launch, {"type": "message_update", "assistantMessageEvent": {"type": "text_delta", "delta": text + "\n"}})

    def _tool(self, launch: Launch, cid: str, name: str, path: str, output: str) -> None:
        if resolve_format(self.name) == "claude":
            self._emit(
                launch,
                {
                    "type": "assistant",
                    "message": {"content": [{"type": "tool_use", "id": cid, "name": name, "input": {"file_path": path}}]},
                },
            )
            self._emit(launch, {"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": cid, "content": output}]}})
        else:
            self._emit(launch, {"type": "tool_execution_start", "toolCallId": cid, "toolName": name.lower(), "args": {"path": path}})
            done = {"type": "tool_execution_end", "toolCallId": cid, "toolName": name.lower(), "isError": False}
            self._emit(launch, {**done, "result": {"content": [{"type": "text", "text": output}]}})

    def _tool_call(self, launch: Launch, cid: str, name: str, arguments: Any, output: str, error: bool) -> None:
        """One call of an MCP tool, with its arguments and its answer, in the transcript."""
        if resolve_format(self.name) == "claude":
            use = {"type": "tool_use", "id": cid, "name": name, "input": arguments}
            self._emit(launch, {"type": "assistant", "message": {"content": [use]}})
            result = {"type": "tool_result", "tool_use_id": cid, "content": output, "is_error": error}
            self._emit(launch, {"type": "user", "message": {"content": [result]}})
        else:
            self._emit(launch, {"type": "tool_execution_start", "toolCallId": cid, "toolName": name, "args": arguments})
            done = {"type": "tool_execution_end", "toolCallId": cid, "toolName": name, "isError": error}
            self._emit(launch, {**done, "result": {"content": [{"type": "text", "text": output}]}})

    def _emit(self, launch: Launch, event: dict[str, Any]) -> None:
        if launch.stream_path is None:
            return
        transcript = Transcript(launch)
        transcript.write((json.dumps(event, ensure_ascii=False) + "\n").encode("utf-8"))
        transcript.close()

    def _result(self, launch: Launch, started: float, reply: Reply) -> LaunchResult:
        session = launch.resume or f"stub-{launch.label}-{time.monotonic_ns()}"
        cost = reply.cost_usd
        if cost is not None and self.cost_is_session_total:
            # As the coding agent it plays reports it: a resumed session's cost so far.
            with self._lock:
                cost = self._session_costs[session] = self._session_costs.get(session, 0.0) + cost
        result = LaunchResult(
            label=launch.label,
            agent=self.name,
            stop=reply.stop,
            ok=reply.stop is Stop.COMPLETED,
            model=launch.model,
            credential=launch.credential.label,
            wall_s=round(time.monotonic() - started, 3),
            session_id=session,
            cost_usd=cost,
            quota=[_observed(reply.quota)] if reply.quota is not None else [],
            quota_refusal=reply.quota_refusal,
            stderr_tail=reply.reason,
            usage=Usage(calls=[CallUsage(launch.model, reply.peak_context, 0, 0, 0)]) if reply.peak_context is not None else Usage(),
            context_window=reply.context_window,
            safety_stops=list(reply.safety_stops),
        )
        # As the coding agent's own run does: on a flat-rate login no money spent.
        result.bill(is_metered(self, launch.credential, launch.model), declared=launch.credential.billing is not None)
        return result


def _corrections_left(launch: Launch) -> int:
    """The corrections the launch may still make (`CONTRAAGENT_CORRECTIONS_LEFT`, which the
    runner sets on each round of a task with an output); `max_corrections`' default when unset."""
    try:
        return max(int(launch.env.get(envvars.CORRECTIONS_LEFT, DEFAULT_MAX_CORRECTIONS)), 0)
    except ValueError:
        return DEFAULT_MAX_CORRECTIONS


#: How often the stub reads the notices log for the answer it waits for.


class _PastTimeout(Exception):
    """A Stop hook was still running at the end of the launch's `timeout_s`."""


def _run_hook(argv: list[str], payload: str, cwd: Path, env: dict[str, str], deadline: float) -> tuple[int, str]:
    """Run one hook command in a process group of its own, `payload` on its stdin: its exit
    code and stderr. At `deadline` the whole group is ended and `_PastTimeout` is raised."""
    proc = subprocess.Popen(
        argv,
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        cwd=cwd,
        env=env,
        text=True,
        encoding="utf-8",
        errors="replace",
        **groups.popen_options(),
    )
    groups.adopt(proc)
    try:
        try:
            _, stderr = proc.communicate(payload, timeout=max(0.0, deadline - time.monotonic()))
        except subprocess.TimeoutExpired:
            groups.kill(proc)
            proc.kill()
            proc.communicate()
            raise _PastTimeout from None
        return proc.returncode, stderr
    finally:
        groups.release(proc)


def _observed(reading: QuotaReading) -> QuotaReading:
    """The reading with the time it arrived, now when the script gives none."""
    if reading.observed_at:
        return reading
    return reading.model_copy(update={"observed_at": now_iso()})


def _text_of(value: Any, format: str = "json") -> str:
    """An output as its file holds it: a model or a JSON value as JSON, a `str` as is; rows
    (`format` `jsonl`): a list as one JSON object per line, one model or dict as one line."""
    if format == "jsonl" and not isinstance(value, str):
        return rows_text(value if isinstance(value, (list, tuple)) else [value])
    if isinstance(value, BaseModel):
        return value.model_dump_json(indent=2)
    if isinstance(value, str):
        return value
    return json.dumps(value, ensure_ascii=False, indent=2)


def _describe(reply: Reply) -> str:
    if reply.then is not None:
        return "ended its turn to wait for the answer to its question"
    if reply.stop is not Stop.COMPLETED:
        return f"{reply.stop.value}: {reply.reason}"
    return "wrote the output" if reply.output is not _UNSET else "wrote nothing"


__all__ = [
    "Reply",
    "StubAgent",
    "StubLaunch",
    "StubTask",
    "fails",
    "rate_limited",
    "writes",
    "writes_nothing",
    "writes_example",
]
