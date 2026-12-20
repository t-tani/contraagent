"""Declaring tasks: what a pipeline's flow function calls.

* `agent_task(...)` declares an agent task's *interface*: its params model and its
  output, and its kind's defaults for where it runs and what it may spend (`table=`). Its
  implementation is a plugin (`contraagent.plugins`).
* `@python_task` turns a Python function into a Python task.

Both are called inside a flow run by `Pipeline.run`: an agent task with its unit and an
instance of its params model (`summarize(unit, SummarizeParams(...))`), a Python task as
its function. A call queues a task and returns a `Pending` reference to its future
output, which an async flow awaits for the output. A task's call options (`key`,
`after`, `priority`, an agent task's `credential` and `cwd`, `cancel_unawaited`) are not
arguments of the call: `task.options(...)` returns the same task with them, and calling
that is the task call.
"""

from __future__ import annotations

import copy
import dataclasses
import enum
import hashlib
import inspect
import json
import math
import os
import re
import string
import types
import typing
from collections.abc import Callable, Iterable, Iterator, Mapping, Sequence
from dataclasses import dataclass
from pathlib import Path, PureWindowsPath
from typing import Any, Literal, ParamSpec, Protocol, Self, overload

from pydantic import BaseModel, RootModel, TypeAdapter, ValidationError
from typing_extensions import TypeVar  # a default (PEP 696) before Python 3.13

from contraagent._internal.backends.launch import Confinement, field_problem
from contraagent._internal.contracts.input_file import ROOTS
from contraagent._internal.contracts.mcp_server import ASK_TOOL, EMIT_TOOL
from contraagent._internal.contracts.mcp_server import SERVER as MCP_SERVER
from contraagent._internal.contracts.pointers import schema_error, syntax_error
from contraagent._internal.contracts.rows import is_rows, rows_file, rows_model
from contraagent._internal.contracts.validators import Validator
from contraagent._internal.dispatch.code import flow_code
from contraagent._internal.dispatch.identity import function_name
from contraagent._internal.dispatch.python_task import InvalidInput, checked_retries
from contraagent._internal.dispatch.task import GLOB_CHARACTERS, OnResume, Partial
from contraagent._internal.dispatch.templates import PARAM_FIELD
from contraagent._internal.errors import did_you_mean
from contraagent._internal.pipeline.digests import code_identity, function_identity
from contraagent._internal.pipeline.graph import Pending, current_graph
from contraagent._internal.plugins import Plugin, PluginError
from contraagent._internal.plugins.plugin import body
from contraagent._internal.routing.config import TASK_KEYS, ConfigError, PipelineConfig, TaskTable
from contraagent._internal.routing.kind_config import PARTIAL_STOPS

#: An agent task's params model, None when `agent_task` is given none.
ParamsT = TypeVar("ParamsT", bound=BaseModel | None, default=None)
#: An agent task's output, None when `agent_task` is given none.
OutT = TypeVar("OutT", default=None)
#: A Python task's parameters and output, in `@python_task(...)`'s decorator.
_P = ParamSpec("_P")
_Out = TypeVar("_Out")


class OutsideState(Protocol):
    """A function that returns a task's outside state: what its work depends on beside its
    params and its definition (`agent_task(outside_state=)`, `@python_task(outside_state=)`),
    such as what a task it waits for with `after=` changed in the working tree.
    `outside_state(unit, params)` is given the task's unit (empty for a task with none) and
    its params as JSON (the call file's `params`), and returns any JSON value: a digest of
    the files the task reads, a version, a list or a dict of them, a pydantic model. The
    task's fingerprint covers the value, so a resume runs the task again when it returns
    another. It is called when the task is about to start, once
    every task it waits for finished, so it sees what they wrote; a relative path is relative
    to the pipeline's process, as in the task itself. One that raises, or returns what is not
    JSON, refuses the task (`invalid_input`, its reason the exception), and the tasks that wait
    for it do not start.

    A digest stands for a file of any size (`hashlib.file_digest` reads it in blocks). A file
    that is missing is a state too: return a value for it (an empty string), so the task runs
    again once the file appears. A file the task itself writes is no outside state, as its
    digest changes with every run; so `on_resume="run_again"` and `outside_state` do not go
    together, and the declaration raises. A task given the output of a task with outside
    state runs again when that output changed, as for any output; one that only waits for it
    (`after=`) does not, unless it declares outside state of its own. A recording keeps the
    digest, not the state: a replay calls the function in its own working directory, and plays
    a recording made with another outside state all the same, its result's reason saying
    so."""

    def __call__(self, unit: str, params: dict[str, Any], /) -> Any: ...


#: Where a task's JSON output file goes, relative to `<run>/out/` (`.md` for a text output,
#: `.jsonl` for rows).
DEFAULT_OUTPUT_NAME = "{kind}/{unit}.json"


def default_output_name(output: Any) -> str:
    """Where an output declared `output` goes by default: `{kind}/{unit}.json`, `.md` for a
    text output, `.jsonl` for rows (`Rows[Row]`)."""
    if is_text(output):
        return "{kind}/{unit}.md"
    if rows_model(output) is not None:
        return "{kind}/{unit}.jsonl"
    return DEFAULT_OUTPUT_NAME


def output_format_of(output: Any) -> str:
    """`text`, `jsonl` (rows) or `json`: what an output's file holds, as the call file says."""
    if is_text(output):
        return "text"
    return "jsonl" if rows_model(output) is not None else "json"


class _Keep(enum.Enum):
    """The default of each argument of `options`: an option not given keeps the value it
    had. A one-member enum, so a type checker knows `Literal[_Keep.KEEP]` and narrows it
    away with `is`."""

    KEEP = "keep"

    def __repr__(self) -> str:
        return "KEEP"


@dataclass(frozen=True)
class _CallOptions:
    """A task's call options as `options` gave them: what the graph is given beside the
    params at each call of the task."""

    key: str | None = None
    after: tuple[Pending[Any] | str, ...] = ()
    priority: float = 0.0
    #: An agent task's credential; empty: its kind's.
    credential: str = ""
    cancel_unawaited: bool = False
    #: An agent task's working directory, as given (relative to the run's or absolute); None: the run's.
    cwd: str | None = None

    def given(
        self,
        where: str,
        *,
        key: str | None | Literal[_Keep.KEEP],
        after: Sequence[Pending[Any] | str] | Literal[_Keep.KEEP],
        priority: float | Literal[_Keep.KEEP],
        credential: str | None | Literal[_Keep.KEEP],
        cancel_unawaited: bool | Literal[_Keep.KEEP],
        cwd: str | os.PathLike[str] | None | Literal[_Keep.KEEP] = _Keep.KEEP,
    ) -> _CallOptions:
        """These options with each one given (not `_Keep.KEEP`) replaced, checked; `where` names
        the call in an error."""
        if cancel_unawaited is not _Keep.KEEP and not isinstance(cancel_unawaited, bool):
            raise TypeError(f"{where}(...): cancel_unawaited must be True or False, not {cancel_unawaited!r}")
        return _CallOptions(
            key=self.key if key is _Keep.KEEP else _checked_key(where, key),
            after=self.after if after is _Keep.KEEP else _checked_after(where, after),
            priority=self.priority if priority is _Keep.KEEP else _checked_priority(where, priority),
            credential=self.credential if credential is _Keep.KEEP else _checked_credential(where, credential),
            cancel_unawaited=self.cancel_unawaited if cancel_unawaited is _Keep.KEEP else cancel_unawaited,
            cwd=self.cwd if cwd is _Keep.KEEP else _checked_cwd(where, cwd),
        )


_NO_OPTIONS = _CallOptions()


@dataclass(frozen=True, eq=False)
class AgentTask[ParamsT: BaseModel | None, Out]:
    """An agent task's interface. Build one with `agent_task`. `ParamsT` is its params
    model (None for a task declared without one), `Out` its output (None for none).

    A task call is typed: `task(unit, params)` takes a `ParamsT` and returns `Pending[Out]`,
    whose `await` gives an `Out`. So mypy and pyright find a misspelled field, a value of
    another type, a required field left out and the model of another task before anything
    runs, and a function that takes any task with its params
    (`async def attempt[P: BaseModel, Out](task: AgentTask[P, Out], unit: str, params: P) -> Out`)
    keeps both types. ty finds the same, except where it reads the model as pydantic's lax
    mode does: a `str` for an `int` field passes, and so does any value for a field whose type
    is a class, such as `InputFile`."""

    kind: str
    output: type | None
    #: Its params model (`agent_task(params=)`); None for a task that takes no params.
    params: type[BaseModel] | None
    plugin: Plugin | None
    role: str | None
    instructions: str | None
    #: Its kind's settings as declared (`RoutingPlan.build(declared=)`): its task table
    #: (`agent_task(table=)`), and its `partial_on` and `keep_failed_changes` when given.
    config: dict[str, Any]
    validators: tuple[Validator, ...]
    output_name: str
    requires: tuple[str, ...] = ()
    claims: tuple[str, ...] = ()
    #: Plugins whose skills the task loads too, after its own plugin (`agent_task(skills_from=)`).
    skills_from: tuple[Plugin, ...] = ()
    changes: tuple[str, ...] = ()
    #: Where the output arrives: `file` (the agent writes it) or `message` (its final message is it).
    output_from: str = "file"
    #: The final message may wrap the JSON output: it is taken out of the message (`unwrap_json`).
    unwrap: bool = False
    #: The agent's tools: None, those its role and settings allow; `()`, none (a light launch).
    tools: tuple[str, ...] | None = None
    #: What a resume does with its tasks (`agent_task(on_resume=)`).
    on_resume: OnResume = "keep"
    #: JSON pointers to the parts of the output file a launch must keep (`agent_task(preserve=)`).
    preserve: tuple[str, ...] = ()
    #: The task declaration whose output file this kind writes (`agent_task(output_of=)`).
    output_of: AgentTask[Any, Any] | PythonTask[..., Any] | None = None
    #: The base kind of an implementation kind (`agent_task(implementations=)`); empty for any other.
    base_kind: str = ""
    #: The function that returns its outside state, which its fingerprint covers (`agent_task(outside_state=)`).
    outside_state: OutsideState | None = None
    #: The model of the rows it emits while it runs (`agent_task(emits=)`); None: it emits none.
    emits: type[BaseModel] | None = None
    #: The model of the questions its coding agent asks flow code (`agent_task(asks=)`), and that
    #: of their answers (`agent_task(answers=)`); None: it asks none.
    asks: type[BaseModel] | None = None
    answers: type[BaseModel] | None = None
    #: Its call options (`options`); none for a declaration.
    _options: _CallOptions = dataclasses.field(default=_NO_OPTIONS, init=False, repr=False)
    #: The declaration `options` made it from; None for a declaration itself.
    _declaration: Self | None = dataclasses.field(default=None, init=False, repr=False)

    #: Who executes it (`Task.executor`): a coding agent.
    executor = "agent"

    def _declared(self) -> Self:
        """The declaration it is: itself, or the one `options` made it from."""
        return self._declaration if self._declaration is not None else self

    @property
    def output_schema(self) -> type[BaseModel] | None:
        """The schema the output file is checked against: the model; for rows (`Rows[Row]`)
        the file of them (`RowsFile[Row]`); None for a text output."""
        row = rows_model(self.output)
        if row is not None:
            return rows_file(row)
        return self.output if isinstance(self.output, type) and issubclass(self.output, BaseModel) else None

    @property
    def output_format(self) -> str | None:
        """`json`, `text` or `jsonl` (rows); None for a task with no output."""
        if self.output is None:
            return None
        return output_format_of(self.output)

    @property
    def output_json_schema(self) -> dict[str, Any]:
        """The output's JSON Schema, as the call file carries it: the model's; for rows, the
        row model's, which each line meets; for a text output `Annotated[str, Field(examples=[...])]`,
        the string's with its examples; else empty."""
        row = rows_model(self.output)
        if row is not None:
            return row.model_json_schema()
        if self.output_schema is not None:
            return self.output_schema.model_json_schema()
        if self.output is not None and self.output is not str:
            return TypeAdapter(self.output).json_schema()
        return {}

    @property
    def params_json_schema(self) -> dict[str, Any]:
        """The JSON Schema of its params, as the call file carries it (`params_json_schema`):
        its params model's, with each field's description and constraints; for a task that
        takes no params, an object with no properties."""
        if self.params is None:
            return {"type": "object", "properties": {}}
        return self.params.model_json_schema()

    @property
    def light(self) -> bool:
        """A light launch (`tools=()`): no tools, the role as the system prompt, the call in the prompt."""
        return self.tools == ()

    def system_prompt(self, instructions: str | None = None) -> str | None:
        """The system prompt of a light launch: the role's text without its frontmatter, else
        `instructions` (the task's own, filled in). None for any other launch."""
        if not self.light:
            return None
        if self.plugin is not None and self.role is not None:
            return body(self.plugin.role_file(self.role).read_text(encoding="utf-8")).strip()
        return (instructions if instructions is not None else self.instructions or "").strip()

    @property
    def plugins(self) -> tuple[Plugin, ...]:
        """Every plugin the task loads: its own first, then those of `skills_from`."""
        return ((self.plugin,) if self.plugin is not None else ()) + self.skills_from

    def digest(self) -> str:
        """A digest of what defines this kind of task, part of each task's fingerprint: its
        instructions, its role file's content, the skills of its plugins, its output schema,
        its validators, its params schema, its `changes` patterns, where its output arrives,
        whose output file it writes (`output_of`), the parts of it to keep (`preserve`), its
        `outside_state` function, the schema of the rows it emits (`emits`), those of its
        questions and their answers (`asks`, `answers`) and, for a light launch, that it has no
        tools. A function among them (a validator, `outside_state`) counts by its
        `module.qualname` alone when its module gives it back by that name; else by that name
        and what the name does not determine: a `functools.partial`'s function and arguments; a
        closure's or a lambda's bytecode, constants, the names it uses, what it holds and its
        defaults; a bound method's object; a callable object's attributes."""
        return _digest(self._defined())

    def differences(self, other: AgentTask[Any, Any]) -> list[str]:
        """What `other`, a declaration of the same kind, declares otherwise: the parts of the
        digest, the plugin, `skills_from`, `config`, `requires`, `claims`, `output_name`,
        `on_resume` and `base_kind`. None:
        one kind, declared twice the same way."""
        if other is self:
            return []
        mine, theirs = self._defined(), other._defined()
        parts = [name for name in dict.fromkeys([*mine, *theirs]) if mine.get(name) != theirs.get(name)]
        if (self.plugin and self.plugin.root) != (other.plugin and other.plugin.root):
            parts.append("plugin")
        if [p.root for p in self.skills_from] != [p.root for p in other.skills_from]:
            parts.append("skills_from")
        return parts + [
            name
            for name in ("config", "requires", "claims", "output_name", "on_resume", "base_kind")
            if getattr(self, name) != getattr(other, name)
        ]

    def _defined(self) -> dict[str, Any]:
        role = ""
        if self.plugin is not None and self.role is not None:
            try:
                role = self.plugin.role_file(self.role).read_text(encoding="utf-8")
            except OSError:
                pass
        return {
            "instructions": self.instructions,
            "role": role,
            "skills": {f"{p.name}/{rel}": text for p in self.plugins for rel, text in p.skill_files()},
            "output": _schema(self.output_schema) if self.output_schema is not None else self.output_format,
            "validators": [_validator_identity(v) for v in self.validators],
            "params": _schema(self.params) if self.params is not None else None,
            "changes": list(self.changes),
            "output_from": self.output_from,
            **({"unwrap": True} if self.unwrap else {}),
            **({"preserve": list(self.preserve)} if self.preserve else {}),
            **({"output_of": self.output_of.kind} if self.output_of is not None else {}),
            **({"tools": list(self.tools)} if self.tools is not None else {}),
            **({"outside_state": function_identity(self.outside_state)} if self.outside_state is not None else {}),
            **({"emits": _schema(self.emits)} if self.emits is not None else {}),
            **({"asks": _schema(self.asks)} if self.asks is not None else {}),
            **({"answers": _schema(self.answers)} if self.answers is not None else {}),
        }

    @overload
    def __call__(self: AgentTask[None, Out], unit: str = "", /) -> Pending[Out]: ...
    @overload
    def __call__(self, params: ParamsT, /) -> Pending[Out]: ...
    @overload
    def __call__(self, unit: str, params: ParamsT, /) -> Pending[Out]: ...
    def __call__(self, *args: Any, **keywords: Any) -> Pending[Out]:
        """Queue this task, with its call options (`options`): `task(unit, params)`, or
        `task(params)` for a task with no unit; a task declared without a params model is
        called `task(unit)` or `task()`. The unit is a string, empty when left out. `params`
        is an instance of the task's params model itself (`agent_task(params=)`), not of a
        subclass, whose fields the model's JSON Schema does not describe. It is copied as
        JSON here and checked again under the model, so a value set on it after it was
        made is checked too; a `Pending` in it, at any depth, a value that is not JSON, or
        a value the model does not take raise TypeError. So does a call that gives params
        to a task without a model, leaves them out of a task with one, or gives keywords:
        a params model holds the params, `options` the call options. To give a task
        another task's output, await that task in an async def flow and pass the value."""
        unit, params = self._called(args, keywords)
        o = self._options
        return current_graph().add(
            declaration_of(self),
            unit=unit,
            params=params if params is not None else {},
            key=o.key,
            after=o.after,
            priority=o.priority,
            credential=o.credential,
            cancel_unawaited=o.cancel_unawaited,
            cwd=o.cwd,
        )

    def _called(self, args: tuple[Any, ...], keywords: dict[str, Any]) -> tuple[str, BaseModel | None]:
        """The unit and the params of a call `task(*args, **keywords)`; TypeError, saying
        how to write it, for a call this task does not take."""
        model = self.params
        shape = f"{self.kind}(unit, {model.__name__}(...))" if model is not None else f"{self.kind}(unit)"
        if keywords:
            _refuse_call_options(self.kind, keywords, set(), python=False)
            names = ", ".join(f"{k}=" for k in keywords)
            if model is None:
                raise TypeError(
                    f"{self.kind}(...): {names}: this task declares no params model, so it takes no params; declare one "
                    f"(agent_task({self.kind!r}, params=..., ...)) and pass an instance of it (contraagent docs tasks)"
                )
            raise TypeError(
                f"{self.kind}(...): {names}: an agent task takes its params as one instance of its params model, "
                f"not as keywords: {shape} (contraagent docs tasks)"
            )
        if len(args) > 2:
            raise TypeError(f"{self.kind}(...) takes a unit and its params, not {len(args)} arguments: {shape}")
        unit: Any = ""
        params: Any = None
        if len(args) == 2:
            unit, params = args
        elif len(args) == 1 and (isinstance(args[0], str) or (model is None and not isinstance(args[0], BaseModel))):
            unit = args[0]
        elif len(args) == 1:
            params = args[0]
        if not isinstance(unit, str):
            raise TypeError(f"{self.kind}(...): the unit is a string, not {unit!r}: {shape}")
        if model is None:
            if params is not None:
                raise TypeError(
                    f"{self.kind}(...): this task declares no params model, so it takes no params; declare one "
                    f"(agent_task({self.kind!r}, params=..., ...)) and pass an instance of it (contraagent docs tasks)"
                )
            return unit, None
        if params is None:
            raise TypeError(f"{self.kind}(...) takes its params, an instance of {model.__name__}: {shape}")
        if type(params) is not model:
            if isinstance(params, model):
                raise TypeError(
                    f"{self.kind}(...): params is a {type(params).__name__}, a subclass of {model.__name__}; give a "
                    f"{model.__name__} itself: the task's JSON Schema describes the fields of {model.__name__} only"
                )
            raise TypeError(f"{self.kind}(...): params is {type(params).__name__}, and this task takes a {model.__name__}: {shape}")
        return unit, params

    def options(
        self,
        *,
        key: str | None | Literal[_Keep.KEEP] = _Keep.KEEP,
        after: Sequence[Pending[Any] | str] | Literal[_Keep.KEEP] = _Keep.KEEP,
        priority: float | Literal[_Keep.KEEP] = _Keep.KEEP,
        credential: str | None | Literal[_Keep.KEEP] = _Keep.KEEP,
        cancel_unawaited: bool | Literal[_Keep.KEEP] = _Keep.KEEP,
        cwd: str | os.PathLike[str] | None | Literal[_Keep.KEEP] = _Keep.KEEP,
    ) -> Self:
        """This task with call options: calling what it returns is a task call of this task,
        its declaration the same (one kind, one digest), so `summarize.options(key="k")(unit)`
        is `summarize(unit)` under key `k`. An option not given keeps the value it had
        (none at first); the task itself is not changed, and the type is the task's own
        (`AgentTask[P, Out]`), so a function that takes a task and calls it with a key keeps
        both types. Each option is checked here, and one that is wrong raises TypeError. A
        call option given as a keyword of the task call raises TypeError that names `options`;
        a params field named as an option (`key`, `priority`) is a param like any other.

        `key`: the task's key in place of `<kind>-<unit>`; it names its output file in place of
        the unit too (`{unit}` of `output_name`), so two keys on one unit write two files. A key
        names one task in an invocation: the first call with it creates the task under the key
        itself, and a later call with it, from any flow call, gives that task's `Pending` when
        it is the same call (the same declaration and unit, the same params compared as the JSON
        the fingerprint holds, so a Python task's default given or left out is the same, and the
        same call options) and creates no task, else raises `ValueError`, which names what
        differs; so does a call whose key is that of a task a call with no key created. A
        resume runs the flow from its start, so the first call of the key in it creates the
        task again, which the resume skips when it finished. None clears it: the key is
        `<kind>-<unit>` again, and the n-th task a flow call creates under it is
        `<kind>-<unit>~n`; two flow calls that create one such key raise `ValueError` at the
        second.
        `after`: tasks this one starts after, each a task call's `Pending` or a task's key,
        for an order with no output passed on. `priority`: breaks ties in the queue, higher
        first (`WorkQueue`). `credential` names a `[credentials.<name>]` this task runs as on
        every route of its kind, failover hops included, in place of the kind's; it outranks
        the kind's `[tasks.<kind>]` table and its declaration; a run-wide override
        (`Overrides(credential=)`) outranks it; None clears it, so the kind's credential is
        used. A credential that does not exist or does not carry the traits the task
        `requires` is refused before the task launches. `cancel_unawaited`: True cancels the task (stop `cancelled`) once the flow call that
        created it returned or was closed and no flow call waits for it: a queued one is not
        launched, a running one's launch is stopped. A flow call that raised cancels nothing it
        created. A resume runs it again when the flow call that made the cancel had received a
        result that a resume redoes, such as a deferral or a failure (`cancels.jsonl` cause
        `redone`). False, the
        default: it runs to its end whatever happens to its flow calls. `cwd`: the task's
        working directory in place of the run's (`Pipeline(cwd=)`), relative to the run's or
        absolute: the coding agent runs in it, and its call file's `cwd`, its validators'
        `cwd`, its `changes` patterns and the relative paths of its input files are of it; an
        input file is a file of it or of the run's `out/`. It need not exist at the task call,
        and the plan records its absolute path (`plan.jsonl` `cwd`); it must be a directory when
        the task starts, or the task is refused (`invalid_input`); None clears it. A coding agent
        that writes only in its working directory may write in the run's `out/` too when that is
        outside it (Codex, Claude Code and agy through an added directory, opencode through
        `external_directory`). None of them is part of the task's fingerprint but `key`."""
        made = self._options.given(
            f"{self.kind}.options",
            key=key,
            after=after,
            priority=priority,
            credential=credential,
            cancel_unawaited=cancel_unawaited,
            cwd=cwd,
        )
        return _with_options(self, made)


@overload
def agent_task(
    kind: str,
    *,
    output: type[OutT] | None = None,
    params: type[ParamsT] | None = None,
    emits: type[BaseModel] | None = None,
    asks: type[BaseModel] | None = None,
    answers: type[BaseModel] | None = None,
    plugin: str | Path | None = None,
    skills_from: Sequence[str | Path] = (),
    role: str | None = None,
    instructions: str | None = None,
    validators: Sequence[Validator] = (),
    output_name: str | None = None,
    output_from: Literal["file", "message"] = "file",
    unwrap: bool = False,
    requires: Sequence[str] = (),
    claims: Sequence[str] = (),
    changes: Sequence[str] = (),
    tools: Sequence[str] | None = None,
    on_resume: Literal["keep", "start_over", "run_again"] = "keep",
    preserve: Sequence[str] = (),
    output_of: AgentTask[Any, Any] | PythonTask[..., Any] | None = None,
    implementations: None = None,
    outside_state: OutsideState | None = None,
    partial_on: Sequence[Literal["timeout", "stalled"]] = (),
    keep_failed_changes: bool = False,
    table: TaskTable | None = None,
) -> AgentTask[ParamsT, OutT]: ...


@overload
def agent_task(
    kind: str,
    *,
    output: Any,  # a text output, `Annotated[str, Field(examples=[...])]`, is not a type
    params: type[ParamsT] | None = None,
    emits: type[BaseModel] | None = None,
    asks: type[BaseModel] | None = None,
    answers: type[BaseModel] | None = None,
    plugin: str | Path | None = None,
    skills_from: Sequence[str | Path] = (),
    role: str | None = None,
    instructions: str | None = None,
    validators: Sequence[Validator] = (),
    output_name: str | None = None,
    output_from: Literal["file", "message"] = "file",
    unwrap: bool = False,
    requires: Sequence[str] = (),
    claims: Sequence[str] = (),
    changes: Sequence[str] = (),
    tools: Sequence[str] | None = None,
    on_resume: Literal["keep", "start_over", "run_again"] = "keep",
    preserve: Sequence[str] = (),
    output_of: AgentTask[Any, Any] | PythonTask[..., Any] | None = None,
    implementations: None = None,
    outside_state: OutsideState | None = None,
    partial_on: Sequence[Literal["timeout", "stalled"]] = (),
    keep_failed_changes: bool = False,
    table: TaskTable | None = None,
) -> AgentTask[ParamsT, str]: ...


@overload
def agent_task(
    kind: str,
    *,
    output: type[OutT] | None = None,
    params: type[ParamsT] | None = None,
    emits: type[BaseModel] | None = None,
    asks: type[BaseModel] | None = None,
    answers: type[BaseModel] | None = None,
    plugin: str | Path | None = None,
    skills_from: Sequence[str | Path] = (),
    role: str | None = None,
    instructions: str | None = None,
    validators: Sequence[Validator] = (),
    output_name: str | None = None,
    output_from: Literal["file", "message"] = "file",
    unwrap: bool = False,
    requires: Sequence[str] = (),
    claims: Sequence[str] = (),
    changes: Sequence[str] = (),
    tools: Sequence[str] | None = None,
    on_resume: Literal["keep", "start_over", "run_again"] = "keep",
    preserve: Sequence[str] = (),
    output_of: AgentTask[Any, Any] | PythonTask[..., Any] | None = None,
    implementations: Mapping[str, str | Path],
    outside_state: OutsideState | None = None,
    partial_on: Sequence[Literal["timeout", "stalled"]] = (),
    keep_failed_changes: bool = False,
    table: TaskTable | None = None,
) -> Implementations[ParamsT, OutT]: ...


@overload
def agent_task(
    kind: str,
    *,
    output: Any,  # a text output, `Annotated[str, Field(examples=[...])]`, is not a type
    params: type[ParamsT] | None = None,
    emits: type[BaseModel] | None = None,
    asks: type[BaseModel] | None = None,
    answers: type[BaseModel] | None = None,
    plugin: str | Path | None = None,
    skills_from: Sequence[str | Path] = (),
    role: str | None = None,
    instructions: str | None = None,
    validators: Sequence[Validator] = (),
    output_name: str | None = None,
    output_from: Literal["file", "message"] = "file",
    unwrap: bool = False,
    requires: Sequence[str] = (),
    claims: Sequence[str] = (),
    changes: Sequence[str] = (),
    tools: Sequence[str] | None = None,
    on_resume: Literal["keep", "start_over", "run_again"] = "keep",
    preserve: Sequence[str] = (),
    output_of: AgentTask[Any, Any] | PythonTask[..., Any] | None = None,
    implementations: Mapping[str, str | Path],
    outside_state: OutsideState | None = None,
    partial_on: Sequence[Literal["timeout", "stalled"]] = (),
    keep_failed_changes: bool = False,
    table: TaskTable | None = None,
) -> Implementations[ParamsT, str]: ...


def agent_task(
    kind: str,
    *,
    output: Any = None,  # a type, or `Annotated[str, Field(examples=[...])]`, which is not one
    params: Any = None,  # a pydantic model, checked here
    emits: Any = None,  # a pydantic model, checked here
    asks: Any = None,  # a pydantic model, checked here
    answers: Any = None,  # a pydantic model, checked here
    plugin: str | Path | None = None,
    skills_from: Sequence[str | Path] = (),
    role: str | None = None,
    instructions: str | None = None,
    validators: Sequence[Validator] = (),
    output_name: str | None = None,
    output_from: Literal["file", "message"] = "file",
    unwrap: bool = False,
    requires: Sequence[str] = (),
    claims: Sequence[str] = (),
    changes: Sequence[str] = (),
    tools: Sequence[str] | None = None,
    on_resume: Literal["keep", "start_over", "run_again"] = "keep",
    preserve: Sequence[str] = (),
    output_of: AgentTask[Any, Any] | PythonTask[..., Any] | None = None,
    implementations: Mapping[str, str | Path] | None = None,
    outside_state: OutsideState | None = None,
    partial_on: Sequence[Literal["timeout", "stalled"]] = (),
    keep_failed_changes: bool = False,
    table: TaskTable | None = None,
) -> AgentTask[Any, Any] | Implementations[Any, Any]:
    """Declare an agent task.

    `kind`: the name of its class of work; it holds no `*`, `?` or `[`, which a pattern of
    kinds uses (`contraagent run --stub --execute PATTERN`).
    `plugin`: the directory that implements it (`contraagent plugin new`), relative
    to the file that declares the task. Its role (`agents/<role>.md`) is the
    procedure; `role` picks one when the plugin has several.
    `skills_from`: plugin directories (relative the same way) whose skills the task
    loads too, after its own plugin's: skills several tasks share. Such a plugin holds
    skills only; its agents, settings, tools and hooks would act on every task that
    loads it, so a plugin with any of them is refused here.
    `params`: the task's params model, a pydantic model: a task call passes an instance of
    it (`task(unit, Params(...))`), and the agent gets its fields as JSON in its call file
    (`params`), with the model's JSON Schema (`params_json_schema`) beside them, so each
    field's `Field(description=...)` tells the agent what it is; never in the prompt. A
    large input is a field typed `InputFile`: the agent gets the file's path and hash, and
    reads the file. Without it the task takes no params (`task(unit)`), and is typed `AgentTask[None, Out]`.
    `output`: a pydantic model (a JSON file checked against it), `str` (a text
    document) or `Rows[Row]` (rows: a JSON Lines file, each line one `Row`, which the agent
    may write one row at a time; the flow receives a `Rows`, a list of `Row`);
    `Annotated[str, Field(examples=[...])]` is a text document with an example
    (the model's own example: `model_config = ConfigDict(json_schema_extra={"examples": [...]})`),
    typed as `str`; any other `Annotated` output raises here. A stub run writes the example
    (`contraagent.testing.writes_example`). `validators` add checks the file must pass beyond its schema
    (`contraagent.Validator`: a Python function, `CommandValidator(["textlint", ...])`); a
    Python validator of rows is given the `Rows`.
    `emits`: a pydantic model, that of a row the task emits while it runs, before its output
    is done, so the flow has each row as soon as it is emitted. The agent emits each row
    through the `emit` tool of contraagent's own MCP server, which every launch of the kind
    has (`contraagent docs agents`), with the row's fields as the tool's arguments; the tool
    checks the row against the model and refuses one that does not pass, saying what is wrong.
    A row is final once emitted. Define the model at the top level of an importable module, as
    an output model (`contraagent check` says when it is not). A role that names its tools
    (`tools:`) names `mcp__contraagent__emit` among them, or this raises; a light launch
    (`tools=()`) has no MCP server, so it cannot emit rows. The model's schema is part of the
    kind's digest. A fresh hop or attempt is a new session, told after its prompt the rows its
    life emitted before it, so that it does not emit them again: the latest rows that fit in
    16,000 characters, and, when some do not fit, how many the life holds and that the log the
    call file names (`emits.log`) holds them all.
    `asks`, `answers`: pydantic models, those of a question the task asks the flow while it runs
    and of the flow's answer to it, given together. The coding agent asks through the `ask` tool
    of contraagent's own MCP server, which returns at once; when the answer has not come, the
    agent ends its turn, the task waits for the answer, which flow code sends (`async for` over the
    task's `Pending`, `Ask.answer`), and then its session resumes in an answer round (`contraagent docs tasks`,
    questions); the stub agent asks with `contraagent.testing.asks`. Define the models at the
    top level of an importable module, as an output model. A role that names its tools
    (`tools:`) names `mcp__contraagent__ask` among them, or this raises; a light launch
    (`tools=()`) cannot ask. Their schemas are part of the kind's digest. A stop hook that checks
    the output lets the agent end its turn while its life holds a question no session was handed
    the answer to: the output is checked once a session ends its work. A resumed session reads
    its whole conversation again, so each answer round costs the input tokens of the
    conversation so far; an agent that asks every question it has before it ends its turn pays
    that once.
    `requires`: traits the credential it runs under must carry (`["zdr"]` for a
    task whose data may only go to a zero-data-retention organization). Which
    credential that is, is the config's to say; a route that does not satisfy
    it, failover hops included, is refused before anything launches.
    `claims`: the names each of its tasks holds while it runs; one task holds a name at
    a time, unless the run table's `claim_capacity` (`[run.claim_capacity]`)
    allows more. A claim is a template: `{unit}`, `{kind}`, `{key}` (the task's key, `~n`
    included) and `{params.<name>}`, a field of the params model, which raises here when
    the model has no such field (a list gives one name per element; an empty list raises at
    the call, and so do `{unit}` on a task with no unit and a parameter the call does not give).
    Claims are not part of the fingerprint. So
    `["topic:{unit}"]` runs one task at a time on each topic, whatever its kind, and
    `["topic:{params.topics}"]` holds every topic a task names. A task that claims nothing
    runs beside any other.
    `changes`: `Path.glob` patterns, relative to the working directory, of the files its
    tasks may change beside their output (`["topics/{unit}/**"]`; `{unit}`, `{key}` and
    `{kind}` as in `output_name`; a pattern that matches a directory covers everything
    under it; one that starts with `!` leaves out what it matches and everything under it,
    `["**", "!.git/**"]`). Each attempt's changes under them are recorded in its journal row, and
    the files a failed attempt created are removed (but with `keep_failed_changes`, below), with
    the directories it created for them (`removed`); a file it modified is not restored. A file
    is the change of the attempt that ran when it changed, so two tasks whose patterns may cover
    one file conflict and never run at once (`contraagent docs concepts`, conflict;
    `contraagent check` warns of the tasks that run one at a time for it): put `{unit}` in the
    pattern. The scan does not enter a directory a `!` pattern leaves out, so a large one costs
    nothing; `!` patterns alone cover nothing and raise here. `.gitignore` is not read: the
    files a task writes are often ones it lists. A file that two patterns reach by two names (a
    symbolic link inside the working directory) is seen as two: keep the patterns to one name of
    each directory.
    `instructions`: a text put before the call protocol, for a task with no plugin. Such a
    task runs with the permissions of the plugin template's `settings.json` (Claude Code).
    `output_name`: the output file's path relative to `<run>/out/`, a template:
    `{unit}` is the unit, or the key when the task's call options give one (or no unit);
    `{key}` and `{kind}`. Default `{kind}/{unit}.json` (`{kind}/{unit}.md` for a text
    output, `{kind}/{unit}.jsonl` for rows); `"reports/{unit}.json"` writes `out/reports/alpha.json`. An absolute path, a
    `..`, `.` or empty segment, or another field raises here. Two kinds whose templates name
    one file, or two tasks given one file, raise when the flow reaches the second
    (`Pipeline.check` reports it before a run).
    `output_from`: `"file"` (default), the agent writes the output file; `"message"`, its
    final message is the output: the runner writes it to the output file and checks it
    there, and a message that fails its checks goes back to the same session. For a task
    that needs no tool (a classification in one turn), it saves the turn the `Write` takes.
    `unwrap`: with `output_from="message"` and a JSON output, the message may wrap the
    document (a sentence before it, a fenced block): the runner takes the document out of it
    (the last fenced block that parses, else the longest JSON value) and keeps the whole message beside the output file
    (`<output>.message.txt`). By default the whole message must be the document.
    `tools`: None (default), the tools its role and settings allow; `()`, none: a **light
    launch**, for a judgement in one turn. The role's text (without its frontmatter), or for a
    task with no plugin `instructions`, replaces the coding agent's own system prompt; the
    params and the output's JSON Schema are in the prompt (the agent cannot read a call file);
    no plugin, settings, skill, hook or MCP server is loaded. It needs `output_from="message"`.
    Tool names are each coding agent's own, so a list of them is not taken here: a role names
    its tools in its frontmatter, a plugin's `settings.json` what they may do.
    `preserve`: JSON pointers (RFC 6901, and a segment `*` for every member of an array or
    object: `["/items/*/id", "/source"]`) to the parts of the output file the agent must keep,
    for a task that fills in a file that holds values already (`output_of`). Each value they
    select in the file as it was before the launch must be in the file after it, equal; one
    that changed or was removed goes back to the agent as a check error (`/items/3/id
    changed`), and an attempt that does not pass leaves the file as it was. A file that is
    missing before the launch keeps nothing. It takes a JSON output (a pydantic model) the
    agent writes, and each pointer must name a part of its schema.
    `output_of`: another task declaration (`agent_task` or `@python_task`) whose output file
    this kind writes, for a task that fills in that file: the file of the latest task of that
    kind created so far for the same unit (or key=), else the file its `output_name` names for
    it (a `~n` of this task's own key does not change it). A task waits for the latest task
    created so far that writes that file, of any kind, so two never write it at once; one
    created later is not waited for. `output` is the schema of the whole file after this
    task, JSON or text as the other kind's; `output_name` is not taken with it.
    `on_resume`: what a resume (`Pipeline.run(resume=True)`) does with its tasks. `"keep"`
    (default): a task that an earlier attempt of the run finished is skipped, and a task that the
    run's end cut goes on from the rows it emitted (`emits`) when it starts again with the same
    fingerprint: its new life begins with copies of them, under `max_emitted`, which its sessions
    are told and the flow is given again. A kind with `changes` starts such a task over, as its
    rows may rest on files the cut attempt left. `"start_over"`: a finished task is skipped as
    with `"keep"`, and a cut task starts over, so the flow gets none of the rows of the cut life:
    for a kind whose later rows correct or rank its earlier ones. It takes `emits`. `"run_again"`:
    a resume runs its tasks again even when an earlier attempt finished them, for a final step
    that reports or publishes the state of the work. A task that takes the output of a task that
    ran again already runs again, through its fingerprint.
    `outside_state`: a function of the task's unit and params (`OutsideState`) that returns
    what its work depends on beside its params and inputs, as a JSON value: a digest of a file
    its instructions or role tell the agent to read, a version of a state another process
    keeps. Its fingerprint covers the value, so a resume runs the task again when it returns
    another. It is called when the task is about to start, so it sees what the tasks it waits
    for wrote; `OutsideState` gives its rules.
    `implementations`: one step done in several ways, by name: `{"python": "plugins/review-python",
    "go": "plugins/review-go"}` (plugin directories, relative as `plugin` is; it takes the place
    of `plugin`). Each is a kind of its own, `<kind>-<name>` (`review-go`), with that plugin
    and every other argument given here; `kind` is their **base kind**. A name is letters,
    digits and `_`. It returns the agent tasks by name (`Implementations`): `review["go"](unit, params)`.
    Each implementation kind takes the `[tasks.<kind>]` table of the base kind, then its own
    `[tasks.<kind>-<name>]` table key by key (its `fallbacks` replace the base kind's); the
    monitor draws its tasks in the base kind's group, unless `Monitor(groups=)` lists the kind.
    `partial_on`: stops of a launch (`"timeout"`, `"stalled"`: the runner ended it for its
    `timeout_s` or its `stall_s`) after which the output the agent wrote is kept: when it
    exists, was written by this attempt and passes every check, the task finishes ok with
    stop `partial` and the stop as its reason, as a Python task that returns `Partial` does;
    its output is what the flow receives, and a resume runs it again. Rows keep the rows
    written so far (an unfinished last line is removed). Without it such a launch fails as
    any other. It takes an output the agent writes to a file.
    `keep_failed_changes`: leave the files a failed attempt created under `changes` in place,
    as the evidence of why it failed, instead of removing them; its journal row lists them
    as `changes.kept`. The next attempt, and a resume, start from the tree with them in it, so
    what it writes over them is `modified`. Nothing tells the agent about them: a role that must
    start from a clean directory removes them itself. It takes `changes` patterns, or this
    raises; a task table refuses it as a key, since it changes the tree the next attempt starts
    from.
    `table`: the kind's defaults for its task table (`TaskTable`): its routing, its budgets and
    its caps, under the keys of a `[tasks.<kind>]` table of the config file, which outranks it
    key by key (`{"max_turns": 3, "timeout_s": 300, "max_corrections": 1}`). Without it, or
    for a key it leaves out, the config file says. A kind that neither gives a `max_turns` or a
    `timeout_s` runs on the default, 50 turns and 600 seconds a launch, and `contraagent
    check` names it. `contraagent docs routing` tells more.
    """
    _check_kind(f"agent_task({kind!r})", kind)
    settings = _checked_table(kind, table)
    base = _caller_dir()
    if implementations is not None:
        plugins = _checked_implementations(kind, implementations, plugin, instructions)
        shared_dirs = [_relative_to(base, p) for p in ([skills_from] if isinstance(skills_from, (str, Path)) else skills_from)]
        return Implementations(
            kind,
            {
                name: dataclasses.replace(
                    agent_task(
                        f"{kind}-{name}",
                        output=output,
                        params=params,
                        emits=emits,
                        asks=asks,
                        answers=answers,
                        plugin=_relative_to(base, path),
                        skills_from=shared_dirs,
                        role=role,
                        validators=validators,
                        output_name=output_name,
                        output_from=output_from,
                        unwrap=unwrap,
                        requires=requires,
                        claims=claims,
                        changes=changes,
                        tools=tools,
                        on_resume=on_resume,
                        preserve=preserve,
                        output_of=output_of,
                        outside_state=outside_state,
                        partial_on=partial_on,
                        keep_failed_changes=keep_failed_changes,
                        table=table,
                    ),
                    base_kind=kind,
                )
                for name, path in plugins.items()
            },
        )
    if plugin is None and instructions is None:
        raise TypeError(f"agent_task({kind!r}): give plugin= (its implementation) or, for a task without one, instructions=")
    try:
        rows = rows_model(output)
    except TypeError as exc:
        raise TypeError(f"agent_task({kind!r}): output {exc}") from None
    if typing.get_origin(output) is typing.Annotated and not is_text(output):
        raise TypeError(
            f"agent_task({kind!r}): an Annotated output is a text output with an example, Annotated[str, Field(examples=[...])], "
            f"not {output!r}; a model's example is the model's own (model_config = ConfigDict(json_schema_extra=...))"
        )
    if output is not None and rows is None and not is_text(output) and not (isinstance(output, type) and issubclass(output, BaseModel)):
        raise TypeError(f"agent_task({kind!r}): output must be a pydantic model, str or Rows[Model], not {output!r}")
    if params is not None and not (isinstance(params, type) and issubclass(params, BaseModel)):
        raise TypeError(f"agent_task({kind!r}): params must be a pydantic model, not {params!r}")
    if output_from not in ("file", "message"):
        raise TypeError(f'agent_task({kind!r}): output_from must be "file" or "message", not {output_from!r}')
    if output_from == "message" and output is None:
        raise TypeError(f'agent_task({kind!r}): output_from="message" needs an output (a pydantic model or str)')
    if unwrap and (output_from != "message" or is_text(output) or rows is not None):
        raise TypeError(
            f'agent_task({kind!r}): unwrap takes a JSON output out of the final message: give output_from="message" and a pydantic model'
        )
    stops = _checked_partial_on(kind, partial_on)
    if stops and (output is None or output_from != "file"):
        raise TypeError(
            f"agent_task({kind!r}): partial_on keeps the output file a stopped launch wrote; "
            'give an output the agent writes (output_from="file")'
        )
    checked_preserve = _checked_preserve(kind, preserve, output, output_from)
    _check_output_of(kind, output_of, output, output_name)
    if output_name is not None:
        _check_output_name(f"agent_task({kind!r})", output_name)
    checked_tools = _checked_tools(kind, tools)
    if checked_tools == () and output_from != "message":
        raise TypeError(f'agent_task({kind!r}): tools=() (a light launch) writes no file: give output_from="message" and an output')
    if checked_tools == () and skills_from:
        raise TypeError(f"agent_task({kind!r}): tools=() loads no skill: drop skills_from, or the tools=()")
    _check_emits(f"agent_task({kind!r})", emits, checked_tools, settings.get("max_emitted") if asks is None else None)
    _check_asks(f"agent_task({kind!r})", asks, answers, checked_tools)
    if not isinstance(keep_failed_changes, bool):
        raise TypeError(f"agent_task({kind!r}): keep_failed_changes must be True or False, not {keep_failed_changes!r}")
    changes = tuple(changes)
    for pattern in changes:
        _check_changes_pattern(kind, pattern)
    if changes and all(p.startswith("!") for p in changes):
        raise TypeError(f"agent_task({kind!r}): changes holds only patterns that leave paths out (`!`); give one that covers paths")
    if keep_failed_changes and not changes:
        raise TypeError(f"agent_task({kind!r}): keep_failed_changes keeps the files under changes=; give the patterns, or drop it")
    _check_on_resume(f"agent_task({kind!r})", on_resume, emits)
    # Its settings as declared: the table, then what only the declaration gives.
    if stops:
        settings["partial_on"] = list(stops)
    if keep_failed_changes:
        settings["keep_failed_changes"] = True
    checked_claims = _checked_claims(f"agent_task({kind!r})", claims, _model_fields(params))
    _check_outside_state(f"agent_task({kind!r})", outside_state, on_resume)
    loaded = Plugin.load(_relative_to(base, plugin)) if plugin is not None else None
    shared = tuple(Plugin.load(_relative_to(base, p)) for p in ([skills_from] if isinstance(skills_from, (str, Path)) else skills_from))
    for p in shared:
        if others := p.besides_skills():
            why = "written by `contraagent plugin render`; remove them" if p.render_leftovers() else "a plugin it names holds skills only"
            raise PluginError(f"agent_task({kind!r}): skills_from {p.root} holds {', '.join(others)}; {why}")
    resolved_role = loaded.resolve_role(role) if loaded is not None else role
    if checked_tools == () and loaded is not None and resolved_role is None:
        raise TypeError(f"agent_task({kind!r}): tools=() takes its system prompt from the role, and {loaded.root} defines none")
    if loaded is not None and resolved_role is not None:
        problem = role_tools_problem(loaded, resolved_role, emits=emits is not None, asks=asks is not None)
        if problem:
            raise PluginError(f"agent_task({kind!r}): {problem}")
    return AgentTask(
        kind=kind,
        output=output,
        params=params,
        plugin=loaded,
        role=resolved_role,
        instructions=instructions,
        config=settings,
        validators=tuple(validators),
        requires=tuple(requires),
        claims=checked_claims,
        skills_from=shared,
        changes=changes,
        output_name=output_name or default_output_name(output),
        output_from=output_from,
        unwrap=bool(unwrap),
        tools=checked_tools,
        on_resume=on_resume,
        preserve=checked_preserve,
        output_of=output_of,
        outside_state=outside_state,
        emits=emits,
        asks=asks,
        answers=answers,
    )


def _check_emits(where: str, emits: Any, tools: tuple[str, ...] | None, max_emitted: int | None) -> None:
    """`emits` as the declaration `where` gives it: a pydantic model whose JSON Schema is an
    object (a row is one JSON object: an agent task's, the `emit` tool's arguments), on a launch
    with tools (a light launch has no MCP server); `max_emitted` only with it, or with questions
    (the caller passes None for a kind that asks them)."""
    if emits is None:
        if max_emitted is not None:
            raise TypeError(f"{where}: max_emitted caps the rows and questions a task sends: give emits= or asks=, or drop max_emitted")
        return
    if not (isinstance(emits, type) and issubclass(emits, BaseModel)) or issubclass(emits, RootModel):
        raise TypeError(f"{where}: emits must be a pydantic model with fields (each row is one JSON object), not {emits!r}")
    if tools == ():
        raise TypeError(
            f"{where}: tools=() (a light launch) has no MCP server, so it has no emit tool to emit rows through: "
            "drop emits, or the tools=()"
        )


def _check_on_resume(where: str, on_resume: Any, emits: Any) -> None:
    """`on_resume`: one of `OnResume`; `start_over` only with `emits`, as it drops the rows a cut
    task emitted, and a task that emits none starts over anyway."""
    if on_resume not in typing.get_args(OnResume):
        raise TypeError(f'{where}: on_resume must be "keep", "start_over" or "run_again", not {on_resume!r}')
    if on_resume == "start_over" and emits is None:
        raise TypeError(
            f'{where}: on_resume="start_over" drops the rows a cut task emitted, and the kind emits none (emits=), so a '
            'resume starts a cut task over anyway; drop on_resume, or give on_resume="run_again" to run a finished task again'
        )


def _check_asks(where: str, asks: Any, answers: Any, tools: tuple[str, ...] | None) -> None:
    """`asks` and `answers` as the declaration `where` gives them: both or neither, each a
    pydantic model whose JSON Schema is an object (a question and an answer are each one JSON
    object), on a launch with tools (a light launch has no MCP server)."""
    if asks is None and answers is None:
        return
    if asks is None or answers is None:
        given, missing = ("asks", "answers") if answers is None else ("answers", "asks")
        raise TypeError(f"{where}: {given}= is given without {missing}=: a kind that asks questions declares both models")
    for name, model in (("asks", asks), ("answers", answers)):
        if not (isinstance(model, type) and issubclass(model, BaseModel)) or issubclass(model, RootModel):
            raise TypeError(f"{where}: {name} must be a pydantic model with fields (each is one JSON object), not {model!r}")
    if tools == ():
        raise TypeError(
            f"{where}: tools=() (a light launch) has no MCP server, so it cannot ask questions: drop asks and answers, or the tools=()"
        )


#: The names in a role's `tools:` that allow every tool of contraagent's MCP server: the
#: server, and a pattern of all its tools. A role that names neither names each tool it uses.
SERVER_ALLOWED = (f"mcp__{MCP_SERVER}", f"mcp__{MCP_SERVER}__*")


def role_tools(text: str) -> list[str] | None:
    """The tools that the frontmatter of the role file `text` names (`tools:`), on one line
    (`tools: Read, Write`, `tools: [Read, Write]`) or as a YAML block list, one `- Read` line
    under `tools:` for each; None when it names none."""
    m = re.match(r"^---\n(.*?)\n---", text, re.S)
    lines = m.group(1).splitlines() if m else []
    for at, line in enumerate(lines):
        key, colon, value = line.partition(":")
        if not colon or key.rstrip() != "tools":
            continue
        if value.strip():
            return [t.strip().strip("\"'") for t in value.strip().strip("\"'").strip("[]").split(",") if t.strip().strip("\"'")]
        items: list[str] = []
        for item in lines[at + 1 :]:
            listed = item.strip()
            if listed.startswith("-"):
                items.append(listed[1:].strip().strip("\"'"))
            elif listed and not listed.startswith("#"):
                break
        return [t for t in items if t] or None
    return None


def role_tools_problem(plugin: Plugin, role: str, *, emits: bool, asks: bool) -> str:
    """Why the role `role` of `plugin` cannot use the tools of contraagent's MCP server its kind
    needs, the `emit` tool when it emits rows (`emits`) and the `ask` tool when it asks
    questions (`asks`), or ''. A role whose frontmatter names its tools (`role_tools`) has those
    alone on Claude Code (opencode allows the server's tools itself), so it names each such
    tool too, or a name that allows them all (`SERVER_ALLOWED`)."""
    needed = [(tool, what) for tool, what, wanted in ((EMIT_TOOL, "emits rows", emits), (ASK_TOOL, "asks questions", asks)) if wanted]
    if not needed:
        return ""
    try:
        tools = role_tools(plugin.role_file(role).read_text(encoding="utf-8"))
    except OSError:
        return ""
    if not tools or any(t in SERVER_ALLOWED for t in tools):
        return ""
    missing = [(tool, what) for tool, what in needed if tool not in tools]
    if not missing:
        return ""
    through = " and ".join(f"{what} through the tool {tool}" for tool, what in missing)
    names = ", ".join(tool for tool, _ in missing)
    return (
        f"{through}, and its role {plugin.role_file(role).as_posix()} names its tools "
        f"without {'it' if len(missing) == 1 else 'them'} (tools: {', '.join(tools)}): add {names} to that list"
    )


#: The keys `agent_task(table=)` takes: those of a `[tasks.<kind>]` table but the ones that are
#: an argument of `agent_task` itself.
_TABLE_KEYS = tuple(key for key in TASK_KEYS if key in TaskTable.__optional_keys__)


def _checked_table(kind: str, table: Any) -> dict[str, Any]:
    """`agent_task(table=)` as a task table holds it (`_table_value`), checked as the config
    file's `[tasks.<kind>]` is, so a wrong value is an error here too; empty for None. A key
    that is an argument of `agent_task`, or no key of a task table, raises TypeError."""
    where = f"agent_task({kind!r})"
    if table is None:
        return {}
    if not isinstance(table, Mapping):
        raise TypeError(f"{where}: table must be a mapping of [tasks.<kind>] keys to values (TaskTable), not {table!r}")
    for key in table:
        if key not in _TABLE_KEYS:
            hint = (
                f"; give it as agent_task({kind!r}, {key}=...)"
                if key in ("partial_on", "keep_failed_changes")
                else did_you_mean(str(key), _TABLE_KEYS)
            )
            raise TypeError(f"{where}: table takes the keys of a [tasks.<kind>] table, and {key!r} is not one{hint}")
    given = {key: _table_value(value) for key, value in table.items() if value is not None}
    try:
        PipelineConfig({"tasks": {kind: dict(given)}}).task_tables()
    except ConfigError as exc:
        raise ConfigError(str(exc).replace("<config>: [tasks.", "agent_task: [", 1)) from None
    return given


def _checked_partial_on(kind: str, partial_on: Any) -> tuple[str, ...]:
    """`agent_task(partial_on=)` as declared: some of `PARTIAL_STOPS`, each once."""
    stops = [partial_on] if isinstance(partial_on, str) or not isinstance(partial_on, Sequence) else list(partial_on)
    if bad := [p for p in stops if p not in PARTIAL_STOPS]:
        raise TypeError(
            f"agent_task({kind!r}): partial_on takes {' and '.join(repr(p) for p in PARTIAL_STOPS)}, not {', '.join(repr(b) for b in bad)}"
        )
    return tuple(dict.fromkeys(stops))


def _table_value(value: Any) -> Any:
    """An argument as a task table holds it: a list for a sequence (`fallbacks` a list of
    tables), a table for a `Confinement`. A string stays a string, so the table's check refuses it."""
    if isinstance(value, Confinement):
        lists = {key: list(getattr(value, key)) for key in ("read", "write", "network", "hide")}
        return {**lists, "mount": dict(value.mount), "add_ons": value.add_ons}
    if isinstance(value, Sequence) and not isinstance(value, str):
        return [dict(v) if isinstance(v, Mapping) else v for v in value]
    return value


#: An implementation's name: what follows its base kind in its kind (`review-go`).
_IMPLEMENTATION_NAME = re.compile(r"[A-Za-z0-9_]+")


def _checked_implementations(kind: str, implementations: Any, plugin: Any, instructions: Any) -> dict[str, str | Path]:
    """`implementations` as declared: a non-empty mapping of names to plugin directories."""
    where = f"agent_task({kind!r})"
    if plugin is not None:
        raise TypeError(f"{where}: implementations names each implementation's plugin; drop plugin=")
    if instructions is not None:
        raise TypeError(f"{where}: implementations takes plugins, and instructions= is for a task without one; drop instructions=")
    if not isinstance(implementations, Mapping) or not implementations:
        raise TypeError(
            f'{where}: implementations takes a dict of names to plugin directories ({{"go": "plugins/{kind}-go"}}), not {implementations!r}'
        )
    for name, path in implementations.items():
        if not isinstance(name, str) or not _IMPLEMENTATION_NAME.fullmatch(name):
            raise TypeError(f"{where}: implementation name {name!r} is not letters, digits and _ (its kind is {kind}-<name>)")
        if not isinstance(path, (str, Path)):
            raise TypeError(f"{where}: implementation {name!r} takes a plugin directory, not {path!r}")
    return dict(implementations)


class Implementations[ParamsT: BaseModel | None, Out](Mapping[str, AgentTask[ParamsT, Out]]):
    """One step declared with several implementations (`agent_task(implementations=)`): an
    agent task per implementation, by name, each typed as the step (`AgentTask[ParamsT, Out]`).
    `review["go"]` is the kind `review-go`; call it as any agent task
    (`await review["go"](unit, params)`). `kind` is their base kind."""

    def __init__(self, kind: str, tasks: Mapping[str, AgentTask[ParamsT, Out]]) -> None:
        self.kind = kind
        self._tasks = dict(tasks)

    @property
    def kinds(self) -> list[str]:
        """The implementation kinds, in the order declared (`review-python`, `review-go`)."""
        return [t.kind for t in self._tasks.values()]

    def __getitem__(self, name: str) -> AgentTask[ParamsT, Out]:
        try:
            return self._tasks[name]
        except KeyError:
            raise KeyError(f"{self.kind} has no implementation {name!r}; its implementations: {', '.join(self._tasks)}") from None

    def __iter__(self) -> Iterator[str]:
        return iter(self._tasks)

    def __len__(self) -> int:
        return len(self._tasks)

    def __repr__(self) -> str:
        return f"Implementations({self.kind!r}, {', '.join(self.kinds)})"


def is_text(output: Any) -> bool:
    """Whether `output` declares a text output: `str`, or `Annotated[str, ...]` (its
    `Field(examples=[...])` the example a stub run writes)."""
    return output is str or (typing.get_origin(output) is typing.Annotated and typing.get_args(output)[0] is str)


def _check_output_of(kind: str, other: Any, output: Any, output_name: str | None) -> None:
    """`output_of`: a task declaration that writes an output file of the same format as `output`."""
    if other is None:
        return
    if not isinstance(other, (AgentTask, PythonTask)):
        raise TypeError(f"agent_task({kind!r}): output_of takes a task declaration (agent_task, @python_task), not {other!r}")
    if output_name is not None:
        raise TypeError(f"agent_task({kind!r}): output_of names the output file; drop output_name")
    if output is None:
        raise TypeError(f"agent_task({kind!r}): output_of needs output=, the schema of the whole file after this task")
    if other.kind == kind:
        raise TypeError(f"agent_task({kind!r}): output_of names this kind itself")
    if other.output_format is None or (other.executor == "python" and other.output_schema is None):
        raise TypeError(f"agent_task({kind!r}): output_of {other.kind!r} writes no output file")
    mine = output_format_of(output)
    if other.output_format != mine:
        raise TypeError(f"agent_task({kind!r}): output_of {other.kind!r} writes a {other.output_format} file, and this output is {mine}")


def _checked_preserve(kind: str, preserve: Sequence[str], output: Any, output_from: str) -> tuple[str, ...]:
    """`preserve` as declared, each pointer checked against its syntax and the output's schema."""
    if isinstance(preserve, str):
        raise TypeError(f"agent_task({kind!r}): preserve takes a list of JSON pointers, not one string: [{preserve!r}]")
    pointers = tuple(dict.fromkeys(preserve))
    if not pointers:
        return ()
    if not (isinstance(output, type) and issubclass(output, BaseModel)):
        raise TypeError(f"agent_task({kind!r}): preserve keeps parts of a JSON document: give output= a pydantic model (not str or Rows)")
    if output_from != "file":
        raise TypeError(f'agent_task({kind!r}): preserve keeps parts of a file the agent writes, not of output_from="message"')
    json_schema = output.model_json_schema()
    for pointer in pointers:
        error = syntax_error(pointer) or schema_error(pointer, json_schema)
        if error:
            raise TypeError(f"agent_task({kind!r}): preserve {error}")
    return pointers


def _checked_tools(kind: str, tools: Sequence[str] | None) -> tuple[str, ...] | None:
    """`tools` as declared: None, or `()`. A list of tool names is refused: they are each
    coding agent's own (`Read` for Claude Code, `read` for omp), so a role names them."""
    if tools is None:
        return None
    if isinstance(tools, str) or not isinstance(tools, Sequence):
        raise TypeError(f"agent_task({kind!r}): tools must be () (no tools) or None, not {tools!r}")
    if tools:
        raise TypeError(
            f"agent_task({kind!r}): tools takes () (no tools) or None; the tools a task may use are its role's "
            "(`tools:` in agents/<role>.md) and its plugin's settings.json, in each coding agent's own names"
        )
    return ()


@dataclass(frozen=True, eq=False)
class PythonTask[**P, Out]:
    """A Python function as a task. Build one with `@python_task`. It is called as its
    function is (`P`, its parameters), and its output is `Out`."""

    fn: Callable[P, Any]
    #: Its kind: the function's name, unless `python_task(kind=)` names another.
    kind: str
    output_schema: type[BaseModel] | None
    validators: tuple[Validator, ...]
    claims: tuple[str, ...] = ()
    #: What a resume does with its tasks (`python_task(on_resume=)`).
    on_resume: OnResume = "keep"
    #: Fresh attempts after the first, each after an exception of `retry_on`.
    retries: int = 0
    #: The exception classes that give an attempt a fresh one; any other fails the task.
    retry_on: tuple[type[Exception], ...] = ()
    #: The output file's path relative to `<run>/out/`, a template (`python_task(output_name=)`).
    output_name: str = DEFAULT_OUTPUT_NAME
    #: The function that returns its outside state, which its fingerprint covers (`python_task(outside_state=)`).
    outside_state: OutsideState | None = None
    #: The model of the rows its function emits while it runs (`python_task(emits=)`); None: it emits none.
    emits: type[BaseModel] | None = None
    #: What checks and converts its arguments against the function's annotations.
    _param_types: _ParamTypes = dataclasses.field(init=False, repr=False)
    #: Its call options (`options`); none for a declaration.
    _options: _CallOptions = dataclasses.field(default=_NO_OPTIONS, init=False, repr=False)
    #: The declaration `options` made it from; None for a declaration itself.
    _declaration: Self | None = dataclasses.field(default=None, init=False, repr=False)

    #: Who executes it (`Task.executor`): this process, in Python.
    executor = "python"
    #: What its output file holds: `json`, or `jsonl` for a task that returns `Rows`.
    output_format = "json"

    def __post_init__(self) -> None:
        object.__setattr__(self, "_param_types", _ParamTypes(self.kind, self.fn))  # once, at declaration
        if is_rows(self.output_schema):
            object.__setattr__(self, "output_format", "jsonl")

    def _declared(self) -> Self:
        """The declaration it is: itself, or the one `options` made it from."""
        return self._declaration if self._declaration is not None else self

    def __call__(self, *args: P.args, **kwargs: P.kwargs) -> Pending[Out]:
        """Queue this Python task, with its call options (`options`). It is called as its
        function is: the arguments are bound to the function's parameters, and the one named
        `unit`, a string, is the task's unit (a function without it makes tasks with no
        unit). The rest are its params, copied as JSON here (a `Pending` among them, at any
        depth, or a value that is not JSON raises TypeError) and converted to their
        parameters' annotations when the task runs. A call the function could not take (a
        keyword it has no parameter for, a required parameter left out) raises TypeError
        here, and so does a call option given as a keyword (`key=`) that the function has
        no parameter for: `options` gives it."""
        unit, params = self._bound(args, kwargs)
        o = self._options
        return current_graph().add(
            declaration_of(self),
            unit=unit,
            params=params,
            key=o.key,
            after=o.after,
            priority=o.priority,
            cancel_unawaited=o.cancel_unawaited,
        )

    def options(
        self,
        *,
        key: str | None | Literal[_Keep.KEEP] = _Keep.KEEP,
        after: Sequence[Pending[Any] | str] | Literal[_Keep.KEEP] = _Keep.KEEP,
        priority: float | Literal[_Keep.KEEP] = _Keep.KEEP,
        cancel_unawaited: bool | Literal[_Keep.KEEP] = _Keep.KEEP,
    ) -> Self:
        """This task with call options, as `AgentTask.options`: `key`, `after`, `priority` and
        `cancel_unawaited`. A Python task runs no coding agent, so it has no credential; it
        runs in this process, whose current directory every task shares, so it has no `cwd`:
        a function that works in a directory takes it as a parameter. A
        cancelled Python task that is running runs to its end, as a thread cannot be stopped;
        its notices close, so its reading of them (`contraagent.notices()`) ends."""
        made = self._options.given(
            f"{self.kind}.options",
            key=key,
            after=after,
            priority=priority,
            credential=_Keep.KEEP,
            cancel_unawaited=cancel_unawaited,
        )
        return _with_options(self, made)

    def _bound(self, args: tuple[Any, ...], kwargs: dict[str, Any]) -> tuple[str, dict[str, Any]]:
        """The unit and the params of a call `task(*args, **kwargs)`: the arguments bound to
        the function's parameters, the one named `unit` taken out. TypeError when the function
        could not be called so, and, at the first call, when its annotations do not resolve."""
        signature = inspect.signature(self.fn)  # read at declaration (`_checked_signature`), so it reads
        _refuse_call_options(self.kind, kwargs, set(signature.parameters), python=True)
        try:
            bound = signature.bind(*args, **kwargs)
        except TypeError as exc:
            hint = ""
            if "unit" not in signature.parameters and args and isinstance(args[0], str):
                hint = "; a Python task is given its unit through a parameter named unit (def f(unit: str, ...))"
            raise TypeError(
                f"{self.kind}(...): the function cannot take this call: {exc}{hint} (contraagent docs tasks, Python tasks)"
            ) from None
        params = dict(bound.arguments)
        unit: Any = ""
        if "unit" in signature.parameters:
            default = signature.parameters["unit"].default
            unit = params.pop("unit") if "unit" in params else (default if default is not inspect.Parameter.empty else "")
            if not isinstance(unit, str):
                raise TypeError(f"{self.kind}(...): unit is the task's unit, a string, not {unit!r}")
        self._param_types.adapters()
        return unit, params

    def digest(self) -> str:
        """A digest of what defines this kind of task, part of each task's fingerprint: the
        function's source (when it has none, its bytecode, constants, the names it uses and its
        parameters), its output schema, its validators, its `outside_state` function and the
        schema of the rows it emits (`emits`). A validator and `outside_state` count as
        `AgentTask.digest` says."""
        fn = inspect.unwrap(self.fn)
        try:
            source = inspect.getsource(fn)
        except (OSError, TypeError):
            source = code_identity(fn)
        return _digest(
            {
                "source": source,
                "output": _schema(self.output_schema) if self.output_schema is not None else None,
                "validators": [_validator_identity(v) for v in self.validators],
                **({"outside_state": function_identity(self.outside_state)} if self.outside_state is not None else {}),
                **({"emits": _schema(self.emits)} if self.emits is not None else {}),
            }
        )

    def definition(self, cwd: Path | None = None) -> dict[str, Any]:
        """What defines this kind of task, for the monitor (`definitions/<kind>.json`):
        where the function is, what it takes and returns, its docstring and source."""
        fn = inspect.unwrap(self.fn)
        body: dict[str, Any] = {
            "executor": "python",
            "function": f"{fn.__module__}.{fn.__qualname__}",
            "output": _type_name(self.output_schema) if self.output_schema is not None else "none",
            "validators": [getattr(v, "name", None) or getattr(v, "__name__", type(v).__name__) for v in self.validators],
        }
        if self.retries:
            body["retries"] = self.retries
            body["retry_on"] = [_class_name(c) for c in self.retry_on]
        if self.outside_state is not None:
            body["outside_state"] = function_name(self.outside_state)
        if self.on_resume != "keep":
            body["on_resume"] = self.on_resume
        if self.emits is not None:
            body["emits"] = _type_name(self.emits)
        try:
            try:  # annotations as written (`str`, not `'str'` under `from __future__ import annotations`)
                sig = inspect.signature(fn, eval_str=True)
            except Exception:
                sig = inspect.signature(fn)
            body["signature"] = f"{fn.__name__}{sig}"
            body["params"] = ", ".join(sig.parameters) or "none"
        except (TypeError, ValueError):
            pass
        if doc := inspect.getdoc(fn):
            body["doc"] = doc
        try:
            lines, start = inspect.getsourcelines(fn)
            file = Path(inspect.getsourcefile(fn) or "")
            try:
                shown = file.resolve().relative_to((cwd or Path.cwd()).resolve())
            except ValueError:
                shown = file
            body["file"], body["line"] = shown.as_posix(), start
            body["files"] = [{"path": shown.as_posix(), "part": "source", "text": "".join(lines)[:20_000]}]
        except (OSError, TypeError):
            pass  # a function without source (built-in, REPL): the facts above still say what it is
        return body

    def arguments(
        self, unit: str, kwargs: dict[str, Any], *, cwd: Path | None = None, roots: Mapping[str, Path] | None = None
    ) -> dict[str, Any]:
        """The function's arguments: `kwargs` and the unit for a `unit` parameter, each
        checked and converted against its parameter's annotation; an input
        file's relative path is made absolute under `cwd`, the working directory, or, for a
        file of an input root, under the root's directory in `roots` (by name, `out` among
        them). `InvalidInput` when one does not match, or names a root not in `roots`."""
        if "unit" in inspect.signature(self.fn).parameters:
            kwargs = {**kwargs, "unit": unit}
        return self._param_types.convert(kwargs, cwd, roots)

    def invoke(self, unit: str, kwargs: dict[str, Any], *, cwd: Path | None = None, roots: Mapping[str, Path] | None = None) -> Any:
        """Call the function with its `arguments`; `InvalidInput` before the call when one
        does not match its annotation."""
        fn: Callable[..., Any] = self.fn  # its arguments are bound by name (`arguments`)
        return fn(**self.arguments(unit, kwargs, cwd=cwd, roots=roots))


class _ParamTypes:
    """A Python task's parameters as types: one pydantic `TypeAdapter` per annotated
    parameter, built once. `convert` validates each argument in pydantic's lax mode and
    gives the converted value: a dict given to a model parameter becomes the model, a list
    of dicts given to `list[Model]` a list of models, `"3"` given to `int` 3. An
    unannotated parameter, or one annotated `Any`, takes its argument as it is. A Python
    task is given JSON, so an annotation pydantic has no JSON Schema for raises TypeError
    where the task is declared. Annotations that name a type defined after the function
    resolve at the first call instead; one that names what is not defined then (a type
    imported under `if TYPE_CHECKING:` only) raises TypeError at that call."""

    def __init__(self, kind: str, fn: Callable[..., Any]) -> None:
        self._kind = kind
        self._fn = fn
        self._adapters: dict[str, TypeAdapter[Any]] | None = None
        try:
            self._adapters = _param_adapters(kind, fn)
        except NameError:  # a type defined later in its module: resolved at the first call
            pass

    def adapters(self) -> dict[str, TypeAdapter[Any]]:
        """The adapters by parameter name. TypeError when an annotation does not resolve."""
        if self._adapters is None:
            try:
                self._adapters = _param_adapters(self._kind, self._fn)
            except NameError as exc:
                raise TypeError(
                    f"{self._kind}(...): an annotation of {function_name(self._fn)} names {exc.name}, which is not defined "
                    "when the task is called; import it where Python runs it, not under `if TYPE_CHECKING:` only"
                ) from None
        return self._adapters

    def convert(self, kwargs: dict[str, Any], cwd: Path | None = None, roots: Mapping[str, Path] | None = None) -> dict[str, Any]:
        """`kwargs` with each annotated argument validated and converted, an input file's
        relative path made absolute under `cwd`, or under its root's directory in `roots`;
        `InvalidInput` naming each parameter whose argument does not match."""
        adapters = self.adapters()
        context = {ROOTS: {**(roots or {}), "": cwd}} if cwd is not None else None
        out: dict[str, Any] = {}
        errors: list[str] = []
        for name, value in kwargs.items():
            adapter = adapters.get(name)
            if adapter is None:
                out[name] = value
                continue
            try:
                out[name] = adapter.validate_python(value, context=context)
            except ValidationError as exc:
                errors += _param_errors(name, exc)
        if errors:
            shown = errors[:3] + ([f"{len(errors) - 3} more errors"] if len(errors) > 3 else [])
            raise InvalidInput("; ".join(shown))
        return out


def _param_adapters(kind: str, fn: Callable[..., Any]) -> dict[str, TypeAdapter[Any]]:
    """A `TypeAdapter` per annotated parameter of `fn` (not `Any`). `NameError` when an
    annotation names a type not defined yet; TypeError for one pydantic has no JSON
    Schema for."""
    hints = typing.get_type_hints(fn, include_extras=True)
    adapters: dict[str, TypeAdapter[Any]] = {}
    for p in inspect.signature(fn).parameters.values():
        ann = hints.get(p.name, Any)
        if ann is Any:
            continue
        try:
            adapter: TypeAdapter[Any] = TypeAdapter(ann)
            adapter.json_schema()
        except Exception:
            raise TypeError(
                f"python_task({kind!r}): parameter {p.name} is annotated {ann!r}, which has no JSON Schema; a Python task "
                "is given JSON values: annotate it with a JSON type (str, int, a list, a dict) or a pydantic model"
            ) from None
        adapters[p.name] = adapter
    return adapters


def _checked_signature(owner: str, fn: Callable[..., Any]) -> inspect.Signature:
    """The signature of a Python task's function: named parameters only, since each one is
    a param by its name. TypeError for a positional-only parameter, `*args` or `**kwargs`."""
    try:
        signature = inspect.signature(fn)
    except (TypeError, ValueError):
        raise TypeError(f"{owner}: takes a function whose signature Python can read, not {fn!r}") from None
    for p in signature.parameters.values():
        if p.kind is inspect.Parameter.POSITIONAL_ONLY:
            raise TypeError(f"{owner}: parameter {p.name} is positional-only; a Python task's params are named: drop the /")
        if p.kind is inspect.Parameter.VAR_POSITIONAL:
            raise TypeError(f"{owner}: *{p.name}: a Python task's params are named; give each its own parameter, or take one list")
        if p.kind is inspect.Parameter.VAR_KEYWORD:
            raise TypeError(f"{owner}: **{p.name}: a Python task's params are named; give each its own parameter, or take one dict")
    return signature


def _param_errors(name: str, exc: ValidationError) -> list[str]:
    """Each error of a parameter's argument in one line: `parameter items[0].service: Field required`."""
    lines = []
    for err in exc.errors(include_url=False):
        where = name + "".join(f"[{part}]" if isinstance(part, int) else f".{part}" for part in err["loc"])
        lines.append(f"parameter {where}: {err['msg']}")
    return lines


# A function that may return `Partial(value, ...)` is annotated `-> Out | Partial[Out]`: its
# tasks' output, what a flow receives at `await` and what `Pending.output` reads, is the
# value, an `Out`. The first overload is for a function that always returns `Partial`.
@overload
def python_task[**P, Out](fn: Callable[P, Partial[Out]], /) -> PythonTask[P, Out]: ...
@overload
def python_task[**P, Out](fn: Callable[P, Out | Partial[Out]], /) -> PythonTask[P, Out]: ...
@overload
def python_task(
    *,
    kind: str | None = None,
    validators: Sequence[Validator] = (),
    claims: Sequence[str] = (),
    on_resume: Literal["keep", "start_over", "run_again"] = "keep",
    retries: int = 0,
    retry_on: tuple[type[Exception], ...] = (),
    output_name: str | None = None,
    outside_state: OutsideState | None = None,
    emits: type[BaseModel] | None = None,
) -> Callable[[Callable[_P, _Out | Partial[_Out]]], PythonTask[_P, _Out]]: ...


def python_task(
    fn: Callable[..., Any] | None = None,
    /,
    *,
    kind: str | None = None,
    validators: Sequence[Validator] = (),
    claims: Sequence[str] = (),
    on_resume: Literal["keep", "start_over", "run_again"] = "keep",
    retries: int = 0,
    retry_on: tuple[type[Exception], ...] = (),
    output_name: str | None = None,
    outside_state: OutsideState | None = None,
    emits: Any = None,  # a pydantic model, checked here
) -> PythonTask[..., Any] | Callable[[Callable[..., Any]], PythonTask[..., Any]]:
    """Turn a function into a Python task of kind `kind` (default: the function's
    name; no `*`, `?` or `[`, as for `agent_task`). A task call calls it as the function is
    called (`PythonTask[P, Out]` keeps its parameters' types): its parameters are named
    (no positional-only parameter, `*args` or `**kwargs`, which raise here), each a param
    but the one named `unit`, which takes the task's unit; each annotation is a type
    pydantic has a JSON Schema for, since a task is given JSON
    (`Annotated[T, Field(description=...)]` documents one); a parameter annotated
    `InputFile` is given a file by its path, checked against the hash its task call took.
    A function with no `unit` parameter makes tasks with no unit (key `python:<kind>`).
    Its arguments are JSON values, copied at the task call, and each is converted to its
    parameter's annotation before the function is called, as pydantic's lax mode does: a model
    given to a model parameter arrives as the model, a list of dicts given to `list[Model]` as
    a list of models, `"3"` given to `int` as 3. An argument that does not convert refuses the
    task (`invalid_input`, the parameter named in its reason), and the function is not
    called; an unannotated parameter takes the JSON as it is (a model as a dict, a tuple as a
    list).
    Its return annotation is its output: a pydantic model (the schema),
    any JSON-able type (kept as a JSON file), or None (no output). A function that could do
    only part of its work returns `Partial(value, reason=)` (annotated `-> Out | Partial[Out]`):
    `value` is its output as usual, checked and written to its output file, the task finishes
    ok with stop `partial` and `reason` as its result's reason (`RunReport.partial` lists such
    results), and a resume runs it again, with every task that waits for it, directly or
    through others, since their outputs were made from the placeholder.

    The function runs in this process, on a thread of the run, in the process's current
    directory: a relative path it opens resolves there, not against `Pipeline(cwd=)`. So a
    Python task has no `cwd` call option; a function that works in a directory of its own
    takes the directory as a parameter. It has no budget, as budgets cap coding-agent
    launches. `claims` (templates), as for
    `agent_task`: the names each of its tasks holds while it runs. `on_resume`, as for
    `agent_task`: what a resume does with its tasks (`"run_again"`, for a step that publishes the
    work's state).
    `output_name`, as for `agent_task`: the output file's path relative to `<run>/out/`
    (default `{kind}/{unit}.json`). `outside_state`, as for `agent_task`: a function that
    returns the state the function reads beside its arguments (a digest of a state file the
    pipeline keeps, of files another process wrote), which its fingerprint covers, so a
    resume runs the task again when it changed.

    `retries`: the fresh attempts a task may make after its first, each after an attempt
    that raised an instance of a class in `retry_on` (a tuple of exception classes,
    `(ConnectionError, TimeoutError)`); any other exception fails the task at once, and so
    do an off-contract input (`invalid_input`) and output (`invalid_output`). Each attempt is
    a journal row of its own. The two go together: `retries` above 0 with no `retry_on`, or
    `retry_on` with `retries=0`, raises here. Each attempt waits `RetryingRunner`'s backoff
    first. A function that needs a server restores it itself at its start, so a fresh attempt
    finds it running. `retries` and `retry_on` say how a task runs, not what it produces: they
    are not part of the kind's digest, so changing them runs no finished task again on a
    resume. A retry is not a partial result: to end with a placeholder once the attempts run
    out, catch the exception and return `Partial`.

    `emits`: a pydantic model, that of a row the function emits while it runs, before it
    returns, so the flow has each row as soon as it is emitted (`async for` over its `Pending`): the
    function calls `contraagent.emit(row)` for each one, which checks it against the model. A
    row is final once emitted. A task that a run's end cut goes on, on a resume, from the rows
    it emitted before the cut, which `contraagent.emitted()` then gives its function, unless its
    `on_resume` is `"start_over"` or `"run_again"`. The model's schema is part of the kind's digest. A
    Python task reads the notices sent to it with `contraagent.notices()`, whether or not it
    emits rows: a task that turns each notice into a row is how input from outside the run
    reaches the flow (`contraagent docs tasks`).

    The kind's task table in the config file, `[tasks.<kind>]`, caps its rows and its notices:
    `max_emitted`, the most rows a task may emit, its attempts in one invocation of the run
    together, past which `contraagent.emit` raises `EmitRefused` (none: no cap); `max_notices`
    and `max_notice_length`, as for an agent task. It reads no other key, as a Python task runs
    no coding agent, and `contraagent check` warns about a table of a Python task kind that
    gives one (`max_concurrent` among them): it would bound nothing."""

    def wrap(f: Callable[..., Any]) -> PythonTask[..., Any]:
        if not (inspect.isfunction(f) or inspect.ismethod(f)):  # its type hints are read
            raise TypeError(f"python_task: takes a function or a method, not {f!r}")
        named = kind or f.__name__
        owner = f"python_task({named!r})"
        _check_kind(owner, named)
        signature = _checked_signature(owner, f)
        checked = _checked_claims(owner, claims, set(signature.parameters) - {"unit"})
        tries, on = checked_retries(owner, retries, retry_on)
        _check_outside_state(owner, outside_state, on_resume)
        _check_emits(owner, emits, None, None)
        _check_on_resume(owner, on_resume, emits)
        if output_name is not None:
            _check_output_name(owner, output_name)
        schema = _output_schema_of(f)
        return PythonTask(
            fn=f,
            kind=named,
            output_schema=schema,
            validators=tuple(validators),
            claims=checked,
            on_resume=on_resume,
            retries=tries,
            retry_on=on,
            output_name=output_name or ("{kind}/{unit}.jsonl" if is_rows(schema) else DEFAULT_OUTPUT_NAME),
            outside_state=outside_state,
            emits=emits,
        )

    return wrap(fn) if fn is not None else wrap


def _class_name(cls: type) -> str:
    """`ConnectionError` for a built-in class; `module.qualname` for any other."""
    return cls.__qualname__ if cls.__module__ == "builtins" else f"{cls.__module__}.{cls.__qualname__}"


def _output_schema_of(fn: Callable[..., Any]) -> type[BaseModel] | None:
    ann: Any
    try:
        ann = typing.get_type_hints(fn).get("return", inspect.Signature.empty)
    except Exception:  # an unresolvable annotation reads as "any JSON"
        ann = Any
    if ann is inspect.Signature.empty:
        ann = Any
    ann = _without_partial(ann)
    if ann is None or ann is type(None):
        return None
    row = rows_model(ann)
    if row is not None:
        return rows_file(row)
    if isinstance(ann, type) and issubclass(ann, BaseModel):
        return ann
    return RootModel[ann]


def _without_partial(ann: Any) -> Any:
    """A return annotation without its `Partial`: `Index | Partial[Index]` and
    `Partial[Index]` are `Index`, the output either way."""
    if ann is Partial or typing.get_origin(ann) is Partial:
        args = typing.get_args(ann)
        return args[0] if args else Any
    if typing.get_origin(ann) in (typing.Union, types.UnionType):
        members = typing.get_args(ann)
        kept = tuple(a for a in members if not (a is Partial or typing.get_origin(a) is Partial))
        if len(kept) != len(members):
            return typing.Union[kept] if kept else Any  # noqa: UP007 (a union built from a tuple)
    return ann


def _digest(body: dict[str, Any]) -> str:
    return hashlib.sha256(json.dumps(body, sort_keys=True, ensure_ascii=False, default=repr).encode()).hexdigest()


def _schema(model: type[BaseModel]) -> Any:
    try:
        return model.model_json_schema()
    except Exception:  # a type pydantic cannot describe: its name
        return f"{model.__module__}.{model.__qualname__}"


def _validator_identity(v: Validator) -> Any:
    """A command validator's command; a function's `function_identity`."""
    to_dict = getattr(v, "to_dict", None)
    if callable(to_dict):
        return to_dict()
    return function_identity(v)


def _type_name(t: type) -> str:
    """`Prepared`, or `str` for a `RootModel[str]`: the name a reader knows."""
    if issubclass(t, RootModel):
        inner = t.model_fields["root"].annotation
        return getattr(inner, "__name__", None) or str(inner)
    return t.__name__


#: The keywords a task call takes itself, so never a parameter of the task.
#: The call options (`options`): a task call given one of them as a keyword that is no
#: parameter of its task raises TypeError.
CALL_OPTIONS = ("key", "after", "priority", "credential", "cancel_unawaited", "cwd")


def declaration_of[T: AgentTask[Any, Any] | PythonTask[..., Any]](task: T) -> T:
    """The declaration of `task`: itself, or the one `options` made it from."""
    return task._declared()


def _with_options[T: AgentTask[Any, Any] | PythonTask[..., Any]](task: T, options: _CallOptions) -> T:
    """`task` with `options`: a shallow copy that refers to the same declaration, so nothing
    the declaration built (a Python task's parameter types) is built again."""
    made = copy.copy(task)
    object.__setattr__(made, "_options", options)  # a frozen dataclass: set as its __init__ sets
    object.__setattr__(made, "_declaration", declaration_of(task))
    return made


def _refuse_call_options(kind: str, given: Mapping[str, Any], params: set[str], *, python: bool) -> None:
    """TypeError when a task call gives a call option as a keyword that is no parameter of
    the task (`params`): `options` gives it."""
    words = [w for w in CALL_OPTIONS if w in given and w not in params]
    if not words:
        return
    if python and "credential" in words:
        raise TypeError(
            f"{kind}(...): credential= names the credential an agent task runs as, and a Python task runs no "
            "coding agent, so it has no credential: drop credential= (contraagent docs routing, A task call's credential)"
        )
    if python and "cwd" in words:
        raise TypeError(
            f"{kind}(...): cwd= names the working directory of an agent task, and a Python task runs in this "
            "process, whose current directory every task shares: give the directory as a parameter of the function "
            "(contraagent docs tasks, Python tasks)"
        )
    shown = ", ".join(f"{w}=" for w in words)
    example = ", ".join(f"{w}=..." for w in words)
    one = len(words) == 1
    raise TypeError(
        f"{kind}(...): {shown} {'is a call option' if one else 'are call options'}, not a parameter of the task: "
        f"give {'it' if one else 'them'} with options(): {kind}.options({example})(unit, ...) "
        "(contraagent docs tasks, Call options)"
    )


def _checked_key(where: str, key: Any) -> str | None:
    """A task's `key` option: a string; None or empty: the kind and unit make it."""
    if key is not None and not isinstance(key, str):
        raise TypeError(f"{where}(...): key must be a string or None, not {key!r}")
    return key or None


def _checked_after(where: str, after: Any) -> tuple[Pending[Any] | str, ...]:
    """A task's `after` option: a list of tasks, each a `Pending` or a task's key."""
    if isinstance(after, (str, bytes, Pending)) or not isinstance(after, Iterable):
        raise TypeError(f"{where}(...): after takes a list of tasks (each a task call's result or a task key), not {after!r}")
    items = tuple(after)
    odd = [a for a in items if not isinstance(a, Pending) and not (isinstance(a, str) and a)]
    if odd:
        raise TypeError(f"{where}(...): after takes a list of tasks (each a task call's result or a task key), not {odd[0]!r} in it")
    return items


def _checked_priority(where: str, priority: Any) -> float:
    """A task's `priority` option: a finite number."""
    if isinstance(priority, bool) or not isinstance(priority, (int, float)) or not math.isfinite(priority):
        raise TypeError(f"{where}(...): priority must be a finite number, not {priority!r}")
    return float(priority)


def _checked_credential(where: str, credential: Any) -> str:
    """An agent task's `credential` option: the name of a `[credentials.<name>]`; None, its
    kind's (empty)."""
    if credential is None:
        return ""
    if not isinstance(credential, str) or not credential.strip() or credential != credential.strip():
        raise TypeError(f"{where}(...): credential must name a [credentials.<name>] or be None, not {credential!r}")
    return credential


def _checked_cwd(where: str, cwd: Any) -> str | None:
    """An agent task's `cwd` option: a path, as text; None, the run's working directory."""
    if cwd is None:
        return None
    if isinstance(cwd, (str, os.PathLike)):
        text = os.fspath(cwd)
        if isinstance(text, str) and text:
            return text
    raise TypeError(f"{where}(...): cwd must be a directory's path (a str or a PathLike) or None, not {cwd!r}")


def _checked_claims(owner: str, claims: Sequence[str], params: set[str] | None) -> tuple[str, ...]:
    """`claims` as declared, checked: each a non-empty template naming only `{unit}`, `{key}`,
    `{kind}` and `{params.<name>}`, `<name>` one of `params` (the task's params by name; None
    for a task that takes none)."""
    if isinstance(claims, str):
        raise TypeError(f"{owner}: claims must be a list of names, not the string {claims!r}")
    out = tuple(claims)
    for claim in out:
        if not isinstance(claim, str) or not claim:
            raise TypeError(f"{owner}: claims holds {claim!r}; each claim is a non-empty string")
        try:
            parts = list(string.Formatter().parse(claim))
        except ValueError as exc:
            raise ValueError(f"{owner}: claim {claim!r}: {exc}") from None
        for _, field, spec, conversion in parts:
            if field is None:
                continue
            if spec or conversion:
                raise ValueError(f"{owner}: claim {claim!r}: {{{field}}} takes no format or conversion")
            if field not in ("unit", "key", "kind") and not PARAM_FIELD.fullmatch(field):
                raise ValueError(f"{owner}: claim {claim!r} names {field}; it may name unit, key, kind and params.<name>")
            name = field.removeprefix("params.")
            if field.startswith("params.") and name not in (params or set()):
                has = f"its params are {', '.join(sorted(params))}" if params else "it takes no params"
                raise ValueError(f"{owner}: claim {claim!r} names params.{name}, and {has}")
    return out


def _model_fields(model: type[BaseModel] | None) -> set[str] | None:
    """The names a params model's JSON gives its fields: each field's name, and its alias
    when it has one. None for no model."""
    if model is None:
        return None
    names = set(model.model_fields)
    for f in model.model_fields.values():
        names |= {a for a in (f.alias, f.serialization_alias) if a}
    return names


def _check_kind(owner: str, kind: object) -> None:
    """A kind name holds none of the characters of a pattern of kinds."""
    if isinstance(kind, str) and GLOB_CHARACTERS & set(kind):
        raise TypeError(f"{owner}: a kind holds no *, ? or [ (a pattern of kinds, as --execute takes, uses them)")


def _check_output_name(owner: str, template: Any) -> None:
    """`output_name`: a relative path under `<run>/out/` naming only `{unit}`, `{key}` and
    `{kind}`, with no `..`, `.` or empty segment."""
    if not isinstance(template, str) or not template:
        raise TypeError(f"{owner}: output_name must be a path relative to the run's out/, not {template!r}")
    try:
        parts = list(string.Formatter().parse(template))
    except ValueError as exc:
        raise ValueError(f"{owner}: output_name {template!r}: {exc}") from None
    for _, field, spec, conversion in parts:
        if field is None:
            continue
        if field not in ("unit", "key", "kind"):
            raise ValueError(f"{owner}: output_name {template!r} names {{{field}}}; it may name unit, key and kind")
        if spec or conversion:
            raise ValueError(f"{owner}: output_name {template!r}: {{{field}}} takes no format or conversion")
    if _rooted(template):
        raise ValueError(f"{owner}: output_name {template!r} is absolute; it is a path relative to the run's out/")
    if bad := [seg for seg in template.split("/") if seg in ("", ".", "..")]:
        segment = repr(bad[0]) if bad[0] else "empty"
        raise ValueError(f"{owner}: output_name {template!r} has a {segment} segment; it is a path inside the run's out/")


def _check_outside_state(owner: str, outside_state: Any, on_resume: Any) -> None:
    """`outside_state`: None, or a function; not beside `on_resume="run_again"`, which runs
    every task of the kind again on a resume whatever it returns."""
    if outside_state is None:
        return
    if not callable(outside_state):
        raise TypeError(f"{owner}: outside_state must be a function of (unit, params), not {outside_state!r}")
    if on_resume == "run_again":
        raise TypeError(
            f'{owner}: on_resume="run_again" runs every task of it again on a resume, so outside_state changes nothing; drop one of them'
        )


def _check_changes_pattern(kind: str, pattern: str) -> None:
    """A `changes` pattern: relative, inside the working directory, naming only `{unit}`,
    `{key}` and `{kind}`; after a leading `!` for one that leaves paths out."""
    if not isinstance(pattern, str) or not pattern.removeprefix("!"):
        raise TypeError(f"agent_task({kind!r}): changes holds {pattern!r}, not a pattern")
    pattern = pattern.removeprefix("!")  # one that leaves paths out follows the same rules
    if problem := field_problem(pattern):
        raise ValueError(f"agent_task({kind!r}): changes pattern {pattern!r}: {problem}")
    if _rooted(pattern) or ".." in PureWindowsPath(pattern).parts:
        raise ValueError(f"agent_task({kind!r}): changes pattern {pattern!r} is not inside the working directory")


def _caller_dir() -> Path | None:
    """The directory of the file that called `agent_task`: the module of the innermost
    frame of flow code on the stack (`code.flow_code`: neither contraagent's own code, its
    shipped examples excepted, nor the standard library), so a call that reaches
    `agent_task` through contraagent itself (`implementations=`) or through the standard
    library is placed by the user's file. None when that module has no file (a REPL,
    `exec`). A function of the user's own that calls `agent_task` for others is such a
    file: from another directory, a caller passes it an absolute path
    (`Path(__file__).parent / "plugins/x"`)."""
    frame = inspect.currentframe()
    caller = frame.f_back if frame is not None else None
    while caller is not None and not flow_code(caller.f_code.co_filename):
        caller = caller.f_back
    file = caller.f_globals.get("__file__") if caller is not None else None
    return Path(file).resolve().parent if file else None


def _rooted(path: str) -> bool:
    """Whether `path` starts at a root on some OS: `/`, `\\`, a drive (`C:`) or a share. Not a
    path inside the working directory on any of them, whichever OS reads it now."""
    return bool(PureWindowsPath(path).anchor)


def _relative_to(base: Path | None, path: str | Path) -> Path:
    """A relative plugin path is relative to the file that called `agent_task`."""
    p = Path(path)
    if p.is_absolute():
        return p
    return base / p if base is not None else p.resolve()
