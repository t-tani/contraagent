"""The task graph a flow builds, and `Pending`: a reference to a task's future output.

Calling a task inside a flow does not run it; it adds a node and returns a
`Pending`. A task is given values, never a `Pending`: an async flow awaits a
`Pending` (`await triage(...)`, or several at once with `asyncio.gather`) and
receives the checked output at the `await` (`FlowDriver.wait`, with this graph's
`waits_for` and `answer` as its callbacks), and passes that value on. A `Pending`
among the params of a task call, at any depth, raises `TypeError` there, which says
how to write it: await it and pass the value, or give it in `.options(after=[...])`
for an order with no output passed on. The task reaches the queue when it is
called, whether or not anything awaits it.

The params of a task call are copied as JSON at the call (`Node.params`): an agent
task's instance of its params model as the JSON of its fields, checked again under the
model, a Python task's arguments as given. A value
that is not JSON (one pydantic cannot turn into JSON, a NaN) raises `TypeError` at the
call. What the flow does with a value afterwards does not reach the task: the call file
of an agent task holds the copy, and a Python task's function is given it, each
argument converted to its parameter's annotation.

Every node records where it was created (`Origin`, see `origin.py`) and how it
is numbered:

* its key is `<kind>-<unit>` (`python:` first for a Python task), or the `key` of
  its call options (`.options(key=)`). A key of the call options names one task in an
  invocation: the first call with it creates the task under the key itself, and a later
  call with it, in any flow call, gives that task's `Pending` for the same call (the same
  declaration, unit, params, by the JSON its fingerprint holds, and call options; `_again`)
  and raises `ValueError`, which names what differs, for another, and it creates no task.
  Without one, the n-th task a flow call creates under `<kind>-<unit>` is
  `<kind>-<unit>~n` (n >= 2), and its output file `<stem>~n<suffix>`; such a key used by
  two flow calls raises `ValueError` at the second: `.options(key=)` tells them apart.
  The output file is its kind's `output_name`
  under `<out>`, filled in (default `<out>/<kind>/<unit>.json`, `.md` for a text
  output), `{unit}` being the key when its call options give one, so tasks of one kind
  and unit with different keys never write one file;
* one output file, one writer: two kinds whose `output_name` templates name one
  file, or a task given a file another task writes (but by `output_of`), raise
  `ValueError` when the flow reaches the second (`layout`, `add`). A task that fills
  in a file (`output_of`) waits for the latest task that writes or fills it, so the
  tasks of one file run one after the other; a task given a file that a task created
  before it already fills in raises too, since nothing would order the two;
* each frame of its flow path carries the loops around its call site with
  their passes (`loops.py`); a pass of a `while` loop past its bound (its
  function's `@max_passes(n)`, else the run's `max_passes`) raises
  `TooManyPasses` at the task call, and at the creation of a child flow call (a
  `for` loop ends with its iterable and has no limit);
* it is given from (`Origin.given_from`) the tasks whose outputs had reached the flow
  call that created it (`FlowDriver.received`: its causal past) and are among its params,
  at any depth: a value whose JSON
  is that of a whole output, or of one whole item of an output that is a list (a Rows).
  So a copy of an output counts as the output, and a field taken out of it does not.
  It is shown only, never part of the fingerprint;
* its fingerprint is a digest of its kind, unit, key, the JSON of its params (with a
  Python task's defaults filled in), and its definition (`AgentTask.digest`,
  `PythonTask.digest`). An output it was given is part of its params, by its content,
  so an upstream task that runs again and writes the same output leaves the
  fingerprint as it was, and one that writes another output changes it. A task it
  waits for with `after=` is not part of it: a task that reads what another task
  changed declares `outside_state`. The file an `output_of` task fills in stands for
  its content as the task is about to start, not for the task that wrote it last. The
  digest of each part is kept beside the fingerprint (`Task.fingerprint_parts`), so a
  resume names the parts that changed;
* a task whose declaration gives `outside_state` or `output_of` has a fingerprint that
  is complete only when it is about to start (`Task.fingerprint_at_start`): `starting`
  works it out again then. For `outside_state`, `starting` calls the function with the
  task's unit and params; the SHA-256 of the JSON of what it returned is part of the
  fingerprint. A task whose function raised or returned what is not JSON is refused
  (`refusal`);
* an input file among its params (`InputFile`, at any depth) is hashed at the task call
  (`bind`), which refuses one outside the working directory and the input roots (`roots`,
  the run's `out/` among them); its params hold the file's root, path and hash. A task whose input file no longer has that
  content when it is about to start is refused (`refusal`);
* a resume skips a task whose journal row matches its fingerprint only when its output
  file still reads under its output schema (`output_reads`); else the task runs again.
"""

from __future__ import annotations

import asyncio
import contextlib
import copy
import dataclasses
import glob
import hashlib
import inspect
import json
import logging
import math
import os
import re
import string
from collections.abc import AsyncIterator, Callable, Generator, Iterable, Iterator, Mapping, Sequence
from contextvars import ContextVar
from dataclasses import dataclass, field, replace
from pathlib import Path
from typing import TYPE_CHECKING, Any, TypeVar

from pydantic import BaseModel, RootModel, ValidationError
from pydantic_core import PydanticSerializationError, to_jsonable_python

from contraagent._internal.backends.launch import Confinement, fill_confinement
from contraagent._internal.contracts.contract import OutputContract, check_file
from contraagent._internal.contracts.input_file import BINDINGS, OUT, Bound, InputFile, bind, changed
from contraagent._internal.contracts.rows import RowsFile, is_rows, row_of, rows_text
from contraagent._internal.dispatch import steps
from contraagent._internal.dispatch.flow import SentNotice, TaskFailed, result_or_raise
from contraagent._internal.dispatch.flowloop import not_flow_code
from contraagent._internal.dispatch.python_task import PythonTaskPayload
from contraagent._internal.dispatch.records import Frame
from contraagent._internal.dispatch.task import (
    PYTHON_KEY_PREFIX,
    STOP_DUPLICATE_KEY,
    STOP_INVALID_OUTPUT,
    OnResume,
    Origin,
    Partial,
    Task,
    TaskResult,
    fingerprint_of,
)
from contraagent._internal.dispatch.templates import PARAM_FIELD
from contraagent._internal.errors import ContraagentError
from contraagent._internal.execution.changes import overlap
from contraagent._internal.pipeline import origin as origins
from contraagent._internal.pipeline.loops import LoopCounter, bound, counting, is_while
from contraagent._internal.remote.confine import names_git
from contraagent._internal.routing.config import MAX_PASSES

if TYPE_CHECKING:
    from contraagent._internal.dispatch.flow import FlowCall, FlowDriver

Out = TypeVar("Out")

_logger = logging.getLogger(__name__)

_current: ContextVar[Graph | None] = ContextVar("contraagent_graph", default=None)


class TooManyPasses(ContraagentError):
    """A `while` loop of flow code went past its bound (its function's `@max_passes(n)`, else the
    run's `max_passes`): it created a task, or a child flow call, in a later pass."""


def current_graph() -> Graph:
    graph = _current.get()
    if graph is None:
        raise RuntimeError("a task is called inside a flow: pass the function that calls it to Pipeline.run(flow, ...)")
    return graph


class Pending[Out]:
    """A task's future output. Await it in an async flow (its checked output, or
    `TaskFailed` / `TaskDeferred`) and pass the value on, give it in another task's
    `.options(after=[...])` for an order with no output passed on, or read `.output` after
    the run. A task is never given a `Pending` among its params: at any depth (in a list, a
    dict or a model) that raises TypeError at the task call, which says how to write it, and a
    field of a params model whose type is not `Any` refuses one as the model is built, with
    pydantic's `ValidationError`, to which `contraagent run` and `contraagent check` add the
    same advice. A task is given values: its params are copied as JSON at the call, so what the
    flow does with a value afterwards does not reach the task. A task called and never awaited,
    given in no `after=` and never returned runs all the same (an unawaited task: information,
    never an error).

    While the task runs, an async flow reads the rows it emits and the questions it asks with
    `async for item in pending` (for a kind that declares `emits=` or `asks=`), answers each
    question (`Ask.answer`), sends it notices (`notify`) and cancels it (`cancel`)."""

    _node: Node
    _graph: Graph
    _value: Any

    def __init__(self) -> None:
        raise TypeError("a Pending is what calling a task in a flow returns; it is not built by hand")

    @classmethod
    def _of(cls, node: Node, graph: Graph) -> Pending[Out]:
        pending = object.__new__(cls)
        pending._node, pending._graph, pending._value = node, graph, _UNSET
        return pending

    @property
    def key(self) -> str:
        return self._node.key

    @property
    def unit(self) -> str:
        return self._node.unit

    @property
    def path(self) -> Path | None:
        """The output file, or None for a task with no output."""
        return self._node.output_path

    def input_file(self) -> InputFile:
        """The task's output file as an input file, to give another task: a long text
        output by its path and hash instead of its text, a file of the input root `out`
        (`InputFile(<path under out/>, root="out")`). Its task call hashes the file, so
        the flow awaits this task first. ValueError for a task with no output file, one that
        has not finished, or one that did not succeed."""
        path = self._node.output_path
        if path is None:
            raise ValueError(f"{self.key} has no output file to give as an input file")
        result = self.result
        if result is None:
            raise ValueError(f"{self.key} has not finished: await it before you give its output file as an input file")
        if not result.ok:
            raise ValueError(f"{self.key} ended {result.stop}: its output file is not given as an input file")
        return InputFile(path.relative_to(self._graph.out_dir).as_posix(), root=OUT)

    @property
    def origin(self) -> Origin | None:
        """Where the flow created the task."""
        return self._node.origin

    @property
    def result(self) -> TaskResult | None:
        """The task's final `TaskResult`, once it has finished."""
        return self._graph.results.get(self.key)

    @property
    def ok(self) -> bool:
        return self.result is not None and self.result.ok

    def _failure(self) -> str:
        """The stop of the task when it finished and did not succeed, else ''."""
        result = self.result
        return result.stop if result is not None and not result.ok else ""

    @property
    def output(self) -> Out:
        """The checked output: the schema instance, the text, the rows (a `Rows`, a list), or
        the Python task's return value. ValueError for a task with no output, one that finished
        and did not succeed (a cancelled one too, whatever its last attempt ended with), and one
        whose output does not pass its checks."""
        failure = self._failure()
        if failure:
            raise ValueError(f"{self.key} has no output: it ended {failure}")
        if self._value is _UNSET:
            node = self._node
            if node.output_path is None:
                raise ValueError(f"{self.key} has no output")
            chk = check_file(node.output_path, node.output_schema)
            if not chk.ok:
                raise ValueError(f"{self.key}: no valid output: {'; '.join(chk.errors)}")
            value = chk.value.root if isinstance(chk.value, RootModel) else chk.value
            self._value = value
        return self._value

    def __aiter__(self) -> AsyncIterator[Any]:
        """The rows the task emits and the questions it asks while it runs, for flow code to read
        as they come: `async for item in pending` gives each once, in the order the task sent
        them, from the first, and ends once the task's result is given, whatever the task ended
        with; `await pending` then gives its output, or raises `TaskFailed` / `TaskDeferred`. A
        row is an instance of the model its kind emits (`agent_task(emits=)`,
        `@python_task(emits=)`); a question is an `Ask`, whose `question` is an instance of the
        model its kind asks with (`agent_task(asks=)`) and whose `answer(...)` sends the answer.
        The rows a task emitted before it failed stay emitted, and flow code may use them. Each
        `async for` is a new reader, which reads every item from the first, whatever another one
        read; it queues the task, as an await does. Read it in the flow call that began it.

        A reader is open until it ended or its flow call ended; a `break` leaves it open. While
        one is open, the task's questions wait for an answer, and it is a wait for the task (a task
        called with `.options(cancel_unawaited=True)` is not cancelled). A question that comes
        while no reader of its task is open, nor an `Arrivals` with the task as a source, is
        answered at once with no value. When every flow call waits and every task the flow created
        that has not given its result yet, queued or running, has a question with no answer, the
        run answers every question with no answer with no value. To stop reading early, read it
        through `async with contraagent.arrivals(pending)`, whose end cancels a task called with
        `.options(cancel_unawaited=True)` that no flow call waits for any more; any task stops at
        `pending.cancel(reason)`. On a resume, a task that is skipped gives the rows and questions
        of its recorded run, in their order, before its result; a task that runs again sends them
        anew. `contraagent docs tasks` says more.

        The run's queue looks for new rows and questions at each pass of its loop, once a second
        at least while the task runs, and gives them to flow code before the results that came
        with them. A task that waits for its retry does not run, so its rows come once it runs
        again, or with its result. A row or a question reaches the flow call that reads it as a
        result does: what the flow call creates after it is created from the task's key. An
        emitted rows log that the queue cannot read is a warning line and a count in
        `RunReport.summary["record_failures"]`, and the queue reads it again at its next pass.

        TypeError for a task whose kind declares neither `emits` nor `asks` (await it);
        RuntimeError outside the code of an async flow that a run drives."""
        spec = self._node.spec
        if getattr(spec, "emits", None) is None and getattr(spec, "asks", None) is None:
            raise TypeError(
                f"{self.key}: its kind {spec.kind!r} emits no rows and asks no questions, so there is nothing to read with "
                "async for; await it for its output"
            )
        driver = self._graph.driver
        if driver is None:
            raise RuntimeError(f"{self.key}: rows and questions can be read only in an async flow that Pipeline.run runs")
        return driver.read(self)

    def notify(self, text: str, *, id: str | None = None) -> SentNotice:
        """Send the task a notice from flow code: `text`, which each session of its coding agent is
        handed at its next turn (`contraagent docs concepts`, notice), or its Python function when
        it next asks (`contraagent.notices()`). It returns at once a `SentNotice`, and `await sent`
        gives what became of the notice: `handed` once a session took it, `untaken` once the
        task's life ended before any session took it, or the refusal it got as it was sent,
        `ended`, `full`, `long` or `reused` (`SentNotice`). The outcome is decided once, and stays;
        flow code that awaits it waits for the task, as an await of the task does, and may add the
        `SentNotice` to an `Arrivals` to read it in the order things arrive.

        A notice sent before the task started in the run's invocation is held, and written as it
        starts, in the order sent; a task that ends before it starts (skipped by a resume,
        cancelled while queued, deferred) refuses it `ended`. A notice is under its kind's caps,
        the config keys `max_notices` (the notices of one life of the task, of flow code and of a
        person together; 100 by default) and `max_notice_length` (the characters of one notice;
        4000 by default), in `[defaults]` or the kind's task table. The task's notices log records
        each notice, and a refused one with why and its first `max_notice_length` characters. A
        refusal raises nothing.

        Every notice has an id, which takes effect once in a life of the task: by default its
        position, the flow call that sends it and its number among that flow call's notices to the
        task; `id` gives it a name in its place. A second notice of the same id and text adds
        nothing and gives the first's outcome, and one of the same id with another text is refused
        `reused`. On a resume, flow code that runs again sends its notices again, each with the
        same position: to a task the resume skips, a notice whose id its recorded life holds, of
        the same text, gives the outcome that life gave it, any other is refused `ended`; to a task
        that runs again, it is a new notice of the new life. A notice of flow code is handed only
        in the run's invocation that sent it.

        Each session of the task's coding agent is handed every notice once, in the order sent. A
        session is the first round of a hop with the rounds that resume it; a fresh hop or attempt
        is a new session, handed the notices sent so far after its prompt, and a later round of a
        session is handed those it was not handed yet before its prompt. A notice sent while the
        agent works reaches its model at the model's next call: after the tool calls of the turn,
        or, when the agent was about to stop, before it stops, and the agent goes on working; a
        tool call that runs long holds it back until the call ends. A light launch (`tools=()`)
        loads no hook, so it is handed only the notices sent before it starts. The prompt of each
        session says that notices may come and which line begins one, a line with a mark of the
        session's own that no file or tool output can know; a notice is never put in a tool's
        output. A notice counts as handed once a hook of the coding agent took it, in another
        process, so the run learns of it as its queue reads the notices log; whether the model
        followed it, the records do not say. A notice is no correction: it does not count against
        `max_corrections`.

        TypeError for a text that is not a string or is empty, and for an id that is not a
        non-empty string; OSError when the notice could not be written (a full disk): no notice
        was sent, and flow code may send it again; RuntimeError outside a flow a run drives."""
        if not isinstance(text, str) or not text.strip():
            raise TypeError(f"{self.key}: a notice is a text with something in it, not {text!r}")
        if id is not None and (not isinstance(id, str) or not id):
            raise TypeError(f"{self.key}: a notice's id is a string with something in it, not {id!r}")
        driver = self._graph.driver
        if driver is None:
            raise RuntimeError(f"{self.key}: notices can be sent only in a flow that Pipeline.run runs")
        return driver.notify(self._graph.task_of(self._node), text, id)

    def cancel(self, reason: str) -> bool:
        """Cancel the task for `reason`, a line of text that says why: the run records the cancel
        in its cancels log (`cancels.jsonl`), on disk, before it stops the task. A task that is
        queued leaves the queue and never starts. A running agent task is stopped, every process
        of its launch, before its result comes; a running Python task runs to its end, for its
        function runs on a thread that nothing can stop, and its notices close, so that its
        reading of them (`contraagent.notices()`) ends. `await pending` then raises `TaskFailed`
        with stop `cancelled`, and `pending.result.reason` is `reason`, whatever the task's last
        attempt ended with: an attempt that ended ok as the cancel came is journaled as it ended,
        and its output never reaches flow code (`pending.output` raises, as for any task that
        failed). A running agent task stops within a second, and no other hop, correction round
        or attempt of it launches; a backend that does not run its process through contraagent's
        `run_process` cannot be stopped, and its result is kept when it returns. A task that waits
        for an answer ends its attempt with no launch. The journal row of an attempt that ended
        `cancelled` holds the reason, and the files a cancelled task created under its `changes`
        are removed, as those of a failed attempt are.

        A resume follows one rule (`contraagent docs tasks`, "What a resume does"): a cancel that
        the flow call made after it had received a result that a resume redoes, a deferred, failed
        or partial one among them, holds in this invocation only, and a resume runs the task again
        (cause `redone` in the log); every other cancel holds in every later invocation, and flow
        code that awaits the task there gets the same cancel with the recorded reason (cause
        `flow`). A resume does not start a task whose cancel holds again: it gives flow code the
        rows the task emitted before the cancel, in their order, through `async for` or an
        `Arrivals`, then the cancel. When the run ended while a cancelled task still ran, as a
        Python task does to its end, the resume first records that attempt in the journal as the
        cancel and ends the life of the rows it emitted; when it cannot write them (a full disk),
        it stops with an error before it starts any task or runs flow code. What the end of a run
        stops is no cancel: a task no flow call waits for as the run ends is not cancelled, and a
        resume runs it.

        True when the cancel holds, recorded now or by an earlier cancel of the task in force,
        whose reason and cause stay: a second cancel records nothing, and a cancel of a task the
        run recorded a cancel of answers True in every invocation in which that cancel holds; one
        of cause `redone` is in force in its invocation only, and a cancel of the task in a later
        invocation is recorded anew. False when it changes nothing: the task's result came first,
        as it does on a resume for a task the resume skips because it finished, or the run is
        stopping (an interrupt, or the end of the run), which records no cancel, so a resume runs
        the task again. The task need not be called with `.options(cancel_unawaited=True)`, which
        is the cancel the run makes by itself, for the reason `unawaited`, of a task no flow call
        waits for any more, by the same rule.

        TypeError for a reason that is not a string or is empty; OSError when the cancel could not
        be recorded (a full disk): nothing was cancelled, the task goes on, and flow code may
        cancel it again; RuntimeError outside a flow a run drives."""
        if not isinstance(reason, str) or not reason.strip():
            raise TypeError(f"{self.key}: a cancel's reason is a text with something in it, not {reason!r}")
        driver = self._graph.driver
        if driver is None:
            raise RuntimeError(f"{self.key}: a task can be cancelled only in a flow that Pipeline.run runs")
        return driver.cancel(self.key, reason)

    def __await__(self) -> Generator[Any, None, Out]:
        """Wait for the task in an async flow: its checked output (`Graph.answer`)."""
        driver = self._graph.driver
        if driver is None:
            raise RuntimeError(f"{self.key}: a Pending can be awaited only in an async flow that Pipeline.run runs")
        return driver.wait(self).__await__()

    def __repr__(self) -> str:
        state = "pending" if self.result is None else self.result.stop
        return f"Pending({self.key!r}, {state})"


_UNSET = object()


@dataclass(eq=False)
class Node:
    spec: Any  # AgentTask or PythonTask
    key: str
    unit: str
    #: Its params, copied as JSON at the task call.
    params: dict[str, Any]
    after: tuple[str, ...]
    output_path: Path | None
    #: Its `changes` patterns, with `{unit}`, `{key}` and `{kind}` filled in.
    changes: tuple[str, ...] = ()
    #: The values of `{unit}` (its unit, else its key's base), `{key}` (its key's base) and
    #: `{kind}` that its `changes` and its kind's confinement name.
    fields: dict[str, str] = field(default_factory=dict)
    #: The names it claims: its kind's `claims` with `{unit}`, `{key}`, `{kind}` and
    #: `{params.<name>}` filled in.
    claims: tuple[str, ...] = ()
    #: Its call options' `priority`: a tie-breaker in the queue, not part of its fingerprint.
    priority: float = 0.0
    #: Its call options' `credential`; empty: its kind's. Not part of its fingerprint.
    credential: str = ""
    #: Its call options' `cancel_unawaited` (`Task.cancel_unawaited`). Not part of its fingerprint.
    cancel_unawaited: bool = False
    #: An agent task's working directory, absolute, when its call options name one; None: the
    #: run's (`Graph.cwd`). Not part of its fingerprint.
    cwd: Path | None = None
    origin: Origin | None = None
    fingerprint: str = ""
    #: The JSON of its params with a Python task's defaults filled in, as its fingerprint holds them.
    fingerprinted: str = ""
    #: Its fingerprint is complete only when it is about to start (`Task.fingerprint_at_start`).
    at_start: bool = False
    #: The SHA-256 of its outside state when it last started; empty before, or when it declares none.
    outside: str = ""
    #: For a task that fills in another task's file (`output_of`): the digest of the file as it
    #: was when the task last started (empty before, or when the file was missing).
    filled: str = ""
    #: The digest of each part of its fingerprint (`Task.fingerprint_parts`).
    parts: dict[str, str] = field(default_factory=dict)
    #: Why its outside state could not be worked out when it last started; empty when it could.
    outside_error: str = ""
    #: The input files among its params, as its task call hashed them.
    input_files: tuple[Bound, ...] = ()
    #: The keys its call named in `after` (`_again` compares them; `after` adds the task it fills in after).
    call_after: tuple[str, ...] = ()
    #: Its call options gave its key (`.options(key=)`): a later call of the key gives its task (`_again`).
    keyed: bool = False
    task: Task | None = field(default=None, repr=False)
    #: What its task call returned, which a later call of the key of its call options returns again (`_again`).
    pending: Pending[Any] | None = field(default=None, repr=False)

    @property
    def output_schema(self) -> type[BaseModel] | None:
        return self.spec.output_schema

    def output_contracts(self, params: Callable[[], dict[str, Any]] | None = None, call: Path | None = None) -> list[OutputContract]:
        """Its output contract; `params` and `call` reach the validators that take them."""
        if self.output_path is None:
            return []
        from_message = getattr(self.spec, "output_from", "file") == "message"
        return [
            OutputContract(
                self.output_path,
                self.output_schema,
                validators=self.spec.validators,
                params=params,
                call=call,
                from_message=from_message,
                unwrap=getattr(self.spec, "unwrap", False),
                preserve=getattr(self.spec, "preserve", ()),
            )
        ]


#: The `~n` after a file's stem: the file of the n-th task under one key.
_NUMBERED = re.compile(r"~[0-9]+$")


def _stem_and_suffix(name: str) -> tuple[str, str]:
    """A file name as its stem and its suffix: the suffix is the name from its last dot on,
    and a name whose only such dot is its first or its last character has none. `pathlib`
    reads a name that starts with dots (the file of a unit `..`) in another way from Python
    3.14 on, and a task's output file is the same file under every Python."""
    dot = name.rfind(".")
    return (name[:dot], name[dot:]) if 0 < dot < len(name) - 1 else (name, "")


def _unnumbered(name: str) -> str:
    """An output file's name without the `~n` of the n-th task under one key."""
    stem, suffix = _stem_and_suffix(name)
    return _NUMBERED.sub("", stem) + suffix


def on_resume_of(spec: Any) -> OnResume:
    """What a resume does with a task of the declaration `spec` (`Task.on_resume`): its
    `on_resume`, but `start_over` for an agent task with `changes` that declares `keep`, as the
    rows its cut attempt emitted may rest on files that attempt left."""
    declared: OnResume = getattr(spec, "on_resume", "keep")
    return "start_over" if declared == "keep" and getattr(spec, "changes", ()) else declared


def _writes_output(spec: Any) -> bool:
    """An agent task with an output, or a Python task that returns one: a task with an output file."""
    return spec.output_format is not None and (spec.executor == "agent" or spec.output_schema is not None)


class Graph:
    """The nodes a flow added, in call order, and their results.

    `driver`: the `FlowDriver` of the run: each task created goes to it to be queued,
    and its current flow call is what creates a node (none: flow call "0", the flow
    itself). `new_kind(spec)`: called to route an agent task's kind, when it is
    reached (`reached`) or first created (`declare`), before its node is added;
    what it raises, the task call raises.
    `tail(task)`: each task's `tail_s`, the expected wall time of the work its
    flow creates after it (`JournalEstimates.tail`); None leaves it unset.
    `stub`: in a stub run, the stub agent that plays its Python tasks (`StubAgent.play_python`)
    but the kinds it executes (`StubAgent.plays`); None runs every function.
    `run_id`: the run's id, for the stub's record of what it played.
    `cwd`: the run's working directory (`Pipeline(cwd=)`): the working directory of a task
    whose call options name none, and what a relative `cwd` of a task call's options is
    under; default: this process's.
    `input_roots`: the run's input roots by name (`Pipeline(input_roots=)`), each directory
    absolute; `roots` holds them and `out`, the run's `out/`.
    """

    def __init__(
        self, out_dir: Path, *, max_passes: int = MAX_PASSES, cwd: Path | None = None, input_roots: Mapping[str, Path] | None = None
    ) -> None:
        self.out_dir = Path(out_dir)
        self.cwd = Path(os.path.abspath(cwd)) if cwd is not None else Path.cwd()
        #: The directories of the input roots by name, `out` among them.
        self.roots: dict[str, Path] = {**(input_roots or {}), OUT: Path(os.path.abspath(self.out_dir))}
        self.max_passes = max_passes
        self.nodes: list[Node] = []
        self.results: dict[str, TaskResult] = {}
        self.driver: FlowDriver | None = None
        self.new_kind: Callable[[Any], None] | None = None
        #: Why a task of a kind cannot run as the credential its task call names, in the
        #: working directory it names (None: the run's), empty: it can; None while the kinds
        #: are not routed yet.
        self.check_credential: Callable[[str, str, Path | None], list[str]] | None = None
        #: The confinement of a kind as its config gives it (None: none); a task call whose values
        #: cannot fill its paths in raises.
        self.confinement_of: Callable[[str], Confinement | None] | None = None
        #: The run-wide override's credential (`Overrides.credential`): it outranks a task call's.
        self.credential_override = ""
        #: The config file's task tables by kind (`[tasks.<kind>]`), and `[defaults]`, under each
        #: of them, of which a Python task's kind reads `max_emitted`, the cap of its rows
        #: (`python_max_emitted`).
        self.task_tables: Mapping[str, Mapping[str, Any]] = {}
        self.default_table: Mapping[str, Any] = {}
        self.tail: Callable[[Task], float | None] | None = None
        self.stub: Any = None
        self.run_id = ""
        self._by_key: dict[str, Node] = {}
        self._conflicting: dict[tuple[str, str], bool] = {}  # (key, key) -> `conflicts`, as a key's node does not change
        self._bases: dict[str, tuple[str, int]] = {}  # key before numbering -> (flow call id, tasks so far)
        #: The passes of the loops of flow code while the flow runs (`loops.py`).
        self.loops = LoopCounter(current=lambda: self.driver.current if self.driver is not None else None)
        self._digests: dict[int, str] = {}  # id(spec) -> its definition's digest
        self._specs: dict[str, Any] = {}  # agent kind -> the declaration its tasks were created by
        self._reached: dict[str, Any] = {}  # agent kind with no task yet -> the reachable declaration routed
        self._named: dict[int, Any] = {}  # id(spec) -> every declaration reached or created, for `kind_clash`
        self._prefix: dict[str, tuple[Frame, ...]] = {}  # flow call id -> the frames before its own
        # The digest of each output the flow received -> the keys of the tasks whose output it
        # is, and of each item of an output that is a list (a Rows) -> the keys of the tasks
        # whose output holds it (`given_from`).
        self._outputs: dict[str, set[str]] = {}
        self._items: dict[str, set[str]] = {}
        self._layouts: dict[str, str] = {}  # output_name with its kind filled in -> the kind
        self._writers: dict[Path, str] = {}  # output file -> the key of the task it is given to
        self._fillers: dict[Path, str] = {}  # output file -> the key of the first task that fills it in (output_of)

    @contextlib.contextmanager
    def building(self) -> Generator[Graph]:
        token = _current.set(self)
        try:
            with counting(self.loops):
                yield self
        finally:
            _current.reset(token)

    def _output_of(self, other: Any, name: str, base: str) -> tuple[Path, str | None]:
        """The output file of an `agent_task(output_of=other)` task named `name` (its unit, or
        its key), and the key of the task to wait for. The file is that of the latest task of
        `other`'s kind so far whose file, its `~n` aside, is `other`'s template filled in for
        this name; with none, the template's file itself. The task to wait for is the latest
        so far that writes the file, of any kind: two tasks never write it at once."""
        path = self._filled(other, name, base)
        for node in reversed(self.nodes):
            p = node.output_path
            if node.spec.kind == other.kind and p is not None and p.with_name(_unnumbered(p.name)) == path:
                path = p
                break
        writer = next((node.key for node in reversed(self.nodes) if node.output_path == path), None)
        return path, writer

    def _filled(self, spec: Any, name: str, base: str) -> Path:
        """`spec`'s `output_name` filled in for a task named `name` (its unit, or its key)
        under `out_dir`. A key that would take it outside raises."""
        rel = spec.output_name.format(unit=name, key=base, kind=spec.kind)
        segments = rel.replace(os.sep, "/").split("/")  # a backslash parts a path on Windows too
        if rel.startswith("/") or Path(rel).anchor or any(seg in ("", ".", "..") for seg in segments):
            raise ValueError(f"{spec.kind}: output_name {spec.output_name!r} filled in for key {base!r} is {rel!r}, not a path inside out/")
        return self.out_dir / rel

    def layout(self, spec: Any) -> None:
        """Make `spec`'s output file template one of the run's. A second kind whose
        `output_name`, its `{kind}` filled in, is the same text raises `ValueError`: both
        would write one file for each unit. A kind that writes another's file (`output_of`)
        has no template of its own."""
        if not _writes_output(spec) or getattr(spec, "output_of", None) is not None:
            return
        template = spec.output_name.replace("{kind}", spec.kind)
        owner = self._layouts.setdefault(template, spec.kind)
        if owner != spec.kind:
            raise ValueError(
                f"kinds {owner!r} and {spec.kind!r} both write out/{template}: give one of them another output_name, "
                f"or declare {spec.kind!r} with output_of= to fill in the other's file"
            )

    def add(
        self,
        spec: Any,
        *,
        unit: str,
        key: str | None,
        after: Sequence[Pending[Any] | str],
        params: dict[str, Any] | BaseModel,
        priority: float = 0.0,
        credential: str = "",
        cancel_unawaited: bool = False,
        cwd: str | None = None,
    ) -> Pending[Any]:
        """A task call of flow code, a step of the run (`steps`, `call`): the task it creates, the
        `Pending` flow code gets of it (`_add`)."""
        with steps.noted("call", graph=self, spec=spec, unit=unit, key=key, after=after) as note:
            note.answer = self._add(
                spec,
                unit=unit,
                key=key,
                after=after,
                params=params,
                priority=priority,
                credential=credential,
                cancel_unawaited=cancel_unawaited,
                cwd=cwd,
            )
            return note.answer

    def _add(
        self,
        spec: Any,
        *,
        unit: str,
        key: str | None,
        after: Sequence[Pending[Any] | str],
        params: dict[str, Any] | BaseModel,
        priority: float,
        credential: str,
        cancel_unawaited: bool,
        cwd: str | None,
    ) -> Pending[Any]:
        with not_flow_code():  # contraagent's own work, not the flow step's (`FlowLoop.slow_s`)
            call = self.driver.current if self.driver is not None else None
            call_id = call.id if call is not None else "0"
            stem: str = f"{spec.kind}-{unit}" if unit else spec.kind
            given = key  # the key of its call options, when they give one
            base = key or (f"{PYTHON_KEY_PREFIX}{stem}" if spec.executor == "python" else stem)
            if given and (found := self._by_key.get(base)) is not None:
                return self._again(
                    found, spec, unit, after, params, priority=priority, credential=credential, cancel_unawaited=cancel_unawaited, cwd=cwd
                )
            owner, n = self._bases.get(base, (call_id, 0))
            if owner != call_id:
                raise ValueError(
                    f"task key {base!r} is created by flow calls {owner} and {call_id}; "
                    "give one of them another key with .options(key=) to tell them apart"
                )
            n += 1
            key = base if n == 1 else f"{base}~{n}"
            if key in self._by_key:
                raise ValueError(f"task key {key!r} is used twice; give one of them another key with .options(key=) to tell them apart")
            frames = self._prefix.get(call_id, ()) + origins.frames_here(inspect.currentframe(), self.loops.loops)
            self.check_passes(frames, base, call_id)
            self.declare(spec)
            self.layout(spec)
            # Relative to the run's working directory; links not followed, as `Pipeline(cwd=)`.
            own = Path(os.path.abspath(self.cwd / cwd)) if cwd is not None else None
            if (credential or own is not None) and self.check_credential is not None:
                # An agent reads files of its working directory (omp's `.env`): a call's own
                # directory is checked as a call's own credential is.
                problems = self.check_credential(spec.kind, credential, own)
                if problems:
                    raise ValueError(f"{key}: {called_as(credential, own)}: {'; '.join(problems)}")
            base_dir = own or self.cwd
            params, fingerprinted, files = _params_json(spec, unit, params, lambda file: bind(file, base_dir, self.roots))
            claims = _expand_claims(spec, unit, key, params)  # before the key is taken: a raise leaves no gap in ~n
            fields = {"unit": unit or base, "key": base, "kind": spec.kind}
            if self.confinement_of is not None and spec.executor == "agent":
                if why := fill_refusal(self.confinement_of(spec.kind), fields, key, unit):
                    raise ValueError(f"{key}: {why}")
            out, writer = None, None
            if _writes_output(spec):
                # A task given a key writes a file of its own: two keys on one unit never share one.
                name = (given or unit or base.removeprefix(PYTHON_KEY_PREFIX)).replace("/", "_").replace(os.sep, "_").replace(":", "_")
                other = getattr(spec, "output_of", None)
                if other is not None:
                    out, writer = self._output_of(other, name, base)
                else:
                    out = self._filled(spec, name, base)
                    if n > 1:
                        stem, suffix = _stem_and_suffix(out.name)
                        out = out.with_name(f"{stem}~{n}{suffix}")
                    if (taken := self._writers.get(out)) is not None:
                        raise ValueError(
                            f"tasks {taken!r} and {key!r} would both write {out.relative_to(self.out_dir.parent).as_posix()}: "
                            "put {unit} or {key} in output_name, or give one of them output_of="
                        )
                    if (filler := self._fillers.get(out)) is not None:
                        # No order between the two: the filler came first, so it does not wait for this task.
                        raise ValueError(
                            f"task {key!r} would write {out.relative_to(self.out_dir.parent).as_posix()}, which task {filler!r} "
                            "already fills in (output_of): call the task that writes a file before the tasks that fill it in"
                        )
            self._bases[base] = (call_id, n)
            deps = [(a.key if isinstance(a, Pending) else str(a)) for a in after]
            called_after = tuple(dict.fromkeys(deps))
            if writer is not None and writer not in deps:
                deps.append(writer)
            origin = Origin(
                flow=frames,
                created_from=call.frontier if call is not None else (),
                flow_call=call_id,
                given_from=self._given_from(params, self.driver.received(call) if self.driver is not None else frozenset(), files),
            )
            filled = {"unit": glob.escape(unit or base), "key": glob.escape(base), "kind": spec.kind}
            node = Node(
                spec=spec,
                key=key,
                unit=unit,
                params=params,
                after=tuple(dict.fromkeys(deps)),
                output_path=out,
                origin=origin,
                changes=tuple(p.format(**filled) for p in getattr(spec, "changes", ())),
                fields=fields,
                claims=claims,
                priority=priority,
                credential=credential,
                cancel_unawaited=cancel_unawaited,
                cwd=own,
                fingerprinted=fingerprinted,
                input_files=files,
                call_after=called_after,
                keyed=bool(given),
            )
            node.at_start = getattr(spec, "outside_state", None) is not None or getattr(spec, "output_of", None) is not None
            node.fingerprint = self._fingerprint(node)
            self.nodes.append(node)
            self._by_key[key] = node
            if out is not None and getattr(spec, "output_of", None) is None:
                self._writers[out] = key
            elif out is not None:
                self._fillers.setdefault(out, key)
            if self.driver is not None:
                self.driver.add(self.task_of(node))
            node.pending = Pending._of(node, self)
            return node.pending

    def _again(
        self,
        found: Node,
        spec: Any,
        unit: str,
        after: Sequence[Pending[Any] | str],
        params: dict[str, Any] | BaseModel,
        *,
        priority: float,
        credential: str,
        cancel_unawaited: bool,
        cwd: str | None,
    ) -> Pending[Any]:
        """A call whose options give the key of `found`, a task the flow created already: its
        `Pending` when the call is the one that created it, the same declaration, unit, params
        (the JSON its fingerprint holds, the hash of each input file included), keys in `after`
        and call options, its key among them; else `ValueError`, which names what differs. It
        creates no task."""
        own = Path(os.path.abspath(self.cwd / cwd)) if cwd is not None else None
        _, fingerprinted, _ = _params_json(spec, unit, params, lambda file: bind(file, own or self.cwd, self.roots))
        keys = tuple(dict.fromkeys((a.key if isinstance(a, Pending) else str(a)) for a in after))
        same = (
            ("key option", found.keyed),
            ("declaration", found.spec is spec or (found.spec.kind == spec.kind and self._digest(found.spec) == self._digest(spec))),
            ("unit", found.unit == unit),
            ("params", found.fingerprinted == fingerprinted),
            ("after", found.call_after == keys),
            ("priority", found.priority == priority),
            ("credential", found.credential == credential),
            ("cancel_unawaited", found.cancel_unawaited == cancel_unawaited),
            ("cwd", found.cwd == own),
        )
        if differs := [name for name, equal in same if not equal]:
            raise ValueError(
                f"task key {found.key!r} is called again with other {', '.join(differs)} than the call that created its task; "
                "a key names one task in an invocation: give this call another key"
            )
        return found.pending if found.pending is not None else Pending._of(found, self)

    def _digest(self, spec: Any) -> str:
        """The digest of `spec`'s definition, worked out once for each declaration."""
        if id(spec) not in self._digests:
            self._digests[id(spec)] = spec.digest()
        return self._digests[id(spec)]

    def agent_specs(self) -> dict[str, Any]:
        """kind -> AgentTask, for every agent kind created or reached so far: the declaration
        its tasks were created by, else the first one reached."""
        return {**self._specs, **self._reached}

    def tasks(self) -> list[Task]:
        return [self.task_of(n) for n in self.nodes]

    def starting(self, task: Task) -> Task:
        """`task` as it is about to start, the tasks it waits for finished: for one whose
        fingerprint is complete only then (`Task.fingerprint_at_start`), its outside state
        worked out now and its fingerprint again, with the content of the file it fills in
        (`output_of`) now. Any other task as it is. The queue asks it once a task's
        dependencies are done, for a resume's `skip`, and as the task's first attempt in the
        invocation starts; a retry runs with the task that first start made, so every attempt
        of the task in the invocation has the fingerprint its life of emitted rows began with."""
        node = self._by_key.get(task.key)
        if node is None or not node.at_start:
            return task
        node.outside, node.outside_error = "", ""
        fn = getattr(node.spec, "outside_state", None)
        if fn is not None:
            node.outside, node.outside_error = _outside_digest(node.spec.kind, fn, node.unit, copy.deepcopy(node.params))
        if getattr(node.spec, "output_of", None) is not None and node.output_path is not None:
            node.filled = _file_digest(node.output_path)
        node.fingerprint = self._fingerprint(node)
        new = replace(task, fingerprint=node.fingerprint, outside=node.outside, fingerprint_parts=dict(node.parts))
        node.task = new
        return new

    def conflicts(self, task: Task, other: Task) -> bool:
        """Whether `task` may not start while `other` runs (`WorkQueue`'s `conflicts`): their
        `changes` patterns, each relative to its working directory (its call options' `cwd`,
        else the run's), may cover the same files (`overlap`). Were they to run at
        once, a failed attempt of one would remove the files the other created meanwhile,
        and neither's changes could be told apart. Read by key, as the queue holds a task."""
        pair = (task.key, other.key)
        known = self._conflicting.get(pair)
        if known is None:
            a, b = self._by_key.get(task.key), self._by_key.get(other.key)
            known = (
                a is not None
                and b is not None
                and bool(a.changes and b.changes)
                and overlap(a.cwd or self.cwd, a.changes, b.cwd or self.cwd, b.changes) is not None
            )
            self._conflicting[pair] = known
        return known

    def filled_after(self, task: Task) -> str:
        """For a task that fills in another task's file (`output_of`): the digest of the file
        as it is now, after an attempt (journal `output_of_after`); empty for any other task."""
        node = self._by_key.get(task.key)
        if node is None or node.output_path is None or getattr(node.spec, "output_of", None) is None:
            return ""
        return _file_digest(node.output_path)

    def filled_file(self, task: Task) -> str:
        """For a task that fills in another task's file (`output_of`): that file, as its path
        under the run directory (journal `output_of_file`); empty for any other task."""
        node = self._by_key.get(task.key)
        if node is None or node.output_path is None or getattr(node.spec, "output_of", None) is None:
            return ""
        return node.output_path.relative_to(self.out_dir.parent).as_posix()

    def refusal(self, task: Task) -> str:
        """Why `task` cannot run, as it is about to: its outside state could not be worked
        out (`starting`), or an input file among its params no longer has the content its
        task call hashed; empty when it can run."""
        node = self._by_key.get(task.key)
        if node is None:
            return ""
        if node.outside_error:
            return node.outside_error
        return next((why for bound in node.input_files if (why := changed(bound))), "")

    def output_file(self, task: Task) -> Path | None:
        """The file that holds `task`'s output; None for a task that has none."""
        node = self._by_key.get(task.key)
        return node.output_path if node is not None else None

    def emits(self, task: Task) -> bool:
        """Whether `task`'s kind declares emitted rows (`agent_task(emits=)`, `@python_task(emits=)`)
        or questions (`agent_task(asks=)`), which its emitted rows log holds too: a life of them
        begins as it first starts in an invocation, named by the task's life (journal `life`)."""
        return self.emits_model(task.key) is not None or self.asks_model(task.key) is not None

    def max_emitted_of(self, task: Task, kind_config: Callable[[Task], Any]) -> int | None:
        """The most rows a life of the emitted rows of `task` may hold (`max_emitted`, as
        `kind_config` resolves it for an agent task; None: no cap), which a carry copies under as
        the task begins its life. None for a key of no task of the graph, and for a kind that
        emits no rows."""
        node = self._by_key.get(task.key)
        if node is None or getattr(node.spec, "emits", None) is None:
            return None
        if node.spec.executor == "python":
            return self.python_max_emitted(node.spec.kind)
        return kind_config(task).max_emitted

    def python_max_emitted(self, kind: str) -> int | None:
        """The most rows a task of the Python kind `kind` may emit in one life: its task table's
        `max_emitted` (`task_tables`), else `[defaults]`'s; None: no cap."""
        cap = self.task_tables.get(kind, {}).get("max_emitted", self.default_table.get("max_emitted"))
        return cap if isinstance(cap, int) else None

    def spec_of(self, key: str) -> Any:
        """The declaration of the task of `key` (an `AgentTask` or a `PythonTask`); None for a
        key of no task of the graph."""
        node = self._by_key.get(key)
        return node.spec if node is not None else None

    def emits_model(self, key: str) -> type[BaseModel] | None:
        """The model of the rows the task of `key` emits; None for a kind that emits none, or a
        key of no task of the graph."""
        node = self._by_key.get(key)
        return getattr(node.spec, "emits", None) if node is not None else None

    def asks_model(self, key: str) -> type[BaseModel] | None:
        """The model of the questions the task of `key` asks; None for a kind that asks none, or
        a key of no task of the graph."""
        node = self._by_key.get(key)
        return getattr(node.spec, "asks", None) if node is not None else None

    def answers_model(self, key: str) -> type[BaseModel] | None:
        """The model of the answers to the questions the task of `key` asks; None for a kind
        that asks none, or a key of no task of the graph."""
        node = self._by_key.get(key)
        return getattr(node.spec, "answers", None) if node is not None else None

    def output_reads(self, task: Task) -> bool:
        """Whether `task`'s output file reads under its current output schema, as the flow
        would receive it (`Pending.output`): what a resume asks before it skips the task. A
        task with no output file reads."""
        node = self._by_key.get(task.key)
        if node is None or node.output_path is None:
            return True
        return check_file(node.output_path, node.output_schema).ok

    def record(self, result: TaskResult) -> None:
        """Remember a task's final result (a refused duplicate never replaces its key's own)."""
        if result.stop != STOP_DUPLICATE_KEY or result.task.key not in self.results:
            self.results[result.task.key] = result

    # --- FlowDriver callbacks --------------------------------------------------

    def waits_for(self, item: Any) -> Task:
        """What an awaited `Pending` waits for: its task."""
        if isinstance(item, Pending) and item._graph is self:
            return self.task_of(item._node)
        if isinstance(item, Pending):
            raise TypeError(f"{item.key} was created by another run")
        raise TypeError(f"a flow awaits what a task call returns, not {type(item).__name__}")

    def answer(self, item: Pending[Any], result: TaskResult) -> Any:
        """What a flow receives for a finished task: its checked output (None for a task
        with no output). `TaskFailed` / `TaskDeferred` for one that did not succeed, and
        `TaskFailed` (`invalid_output`) for an output that no longer passes its checks. The
        output's content, and each part of it, is remembered for the tasks given it
        (`given_from`)."""
        result_or_raise(item, result)
        if item.path is None:
            return None
        try:
            value = item.output
        except ValueError as exc:
            raise TaskFailed(dataclasses.replace(result, ok=False, stop=STOP_INVALID_OUTPUT, reason=str(exc)), item) from None
        try:
            received = to_jsonable_python(value)
        except PydanticSerializationError:  # a Python task's value that is not JSON: no task is given it
            return value
        whole = _digest(received)
        if whole is not None:
            self._outputs.setdefault(whole, set()).add(item.key)
        for row in received if isinstance(received, list) else ():
            if (digest := _digest(row)) is not None:
                self._items.setdefault(digest, set()).add(item.key)
        return value

    def holds(self, value: Any) -> list[str]:
        """The keys of the tasks whose `Pending`s of this graph `value` holds, at any depth (a
        list, a tuple, a set, a dict's keys and values, a pydantic model's fields, a
        dataclass's fields): what a flow returned, for the driver (`FlowDriver`'s `holds`)."""
        return [p.key for _, p in _pendings(value) if p._graph is self]

    def flow_call_created(self, call: FlowCall) -> tuple[Frame, ...]:
        """The flow path where a child flow call was created: its parent's frames where its
        code created the Task, with their loops' passes (empty for a top flow call). The
        child's tasks' flow paths start with it (`flow_path`)."""
        parent = call.parent
        if parent is None:
            return ()
        if parent.task is not None and asyncio.current_task() is parent.task:  # the parent's code runs
            here = origins.frames_here(inspect.currentframe(), self.loops.loops)
        else:
            here = origins.suspended_frames(parent.coro, self.loops.loops)
        frames = self._prefix.get(parent.id, ()) + here
        self._prefix[call.id] = frames
        return frames

    def flow_path(self, call: FlowCall) -> tuple[Frame, ...]:
        """The flow path where `call` was created (`flow_call_created`)."""
        return self._prefix.get(call.id, ())

    def flow_call_ended(self, call: FlowCall) -> None:
        """Forget the passes counted in a flow call's frames."""
        self.loops.drop(call)

    def on_flow_call(self, event: str, call: FlowCall) -> None:
        """A `FlowDriver` `on_flow_call`: the flow path of a child flow call as it is created,
        checked against `max_passes` (`TooManyPasses` fails the child, and its parent
        receives it where it awaits the child)."""
        if event == "create":
            self.check_passes(self.flow_call_created(call), f"flow call {call.id} ({call.function})", call.id)
        elif event == "end":
            self.flow_call_ended(call)

    def check_passes(self, frames: tuple[Frame, ...], what: str, call_id: str) -> None:
        """`TooManyPasses` when a `while` loop of `frames` is past its bound: its function's
        `@max_passes(n)`, else the run's `max_passes`. A `for` loop ends with its iterable
        and has no limit."""
        for frame in frames:
            for loop in frame.loops:
                if loop.pass_ is None or not is_while(frame.file, loop.line):
                    continue
                own = bound(frame.file, loop.line)
                limit = own if own is not None else self.max_passes
                if loop.pass_ > limit:
                    whose = f"max_passes={limit} of {frame.function}" if own is not None else f"max_passes={limit}"
                    further = (
                        f"a larger @max_passes(n) on {frame.function}"
                        if own is not None
                        else f"@max_passes(n) on {frame.function}, or [run] max_passes"
                    )
                    raise TooManyPasses(
                        f"{what}: pass {loop.pass_} of the loop at {frame.file}:{loop.line} is more than {whose} "
                        f"(flow call {call_id}); a `while` loop meant to go further takes {further}"
                    )

    # --- internals ---------------------------------------------------------------

    def task_of(self, node: Node) -> Task:
        if node.task is None:
            node.task = self._task(node)
        return node.task

    def task_of_key(self, key: str) -> Task | None:
        """The task of the node of `key` (`task_of`); None for a key the graph holds no node of."""
        node = self._by_key.get(key)
        return self.task_of(node) if node is not None else None

    def reached(self, spec: Any) -> None:
        """Make a reachable agent kind one of the run's (`agent_specs`) before any task of it
        is created: `new_kind` is called for a kind not seen yet. The flow's code may reach
        other declarations of a kind too (a default argument the caller replaces); which one
        it creates is known only when it does (`declare`). A kind that clashes with another
        declaration's (`kind_clash`) raises, and its output file template is checked against
        the others' (`layout`), whatever its executor."""
        self._name(spec)
        self.layout(spec)
        if spec.executor != "agent" or spec.kind in self._specs or spec.kind in self._reached:
            return
        if self.new_kind is not None:
            self.new_kind(spec)
        self._reached[spec.kind] = spec

    def declare(self, spec: Any) -> None:
        """Make an agent task's kind one of the run's as a task of it is added. One kind, one
        declaration: a second declaration of the kind that differs from the first one created
        (`AgentTask.differences`) raises. `new_kind` is called the first time, unless the
        kind was reached with the same `config`, `requires` and `tools` (its routing). A kind
        that clashes with another declaration's (`kind_clash`) raises."""
        self._name(spec)
        if spec.executor != "agent":
            return
        seen = self._specs.get(spec.kind)
        if seen is not None:
            if seen is not spec and (parts := seen.differences(spec)):
                raise ValueError(
                    f"kind {spec.kind!r} is declared by two agent_task calls with different {', '.join(parts)}: "
                    f"one kind is one definition and one [tasks.{spec.kind}] table; give one of them another kind"
                )
            return
        routed = self._reached.pop(spec.kind, None)
        routing = (spec.config, spec.requires, spec.tools)
        if self.new_kind is not None and (routed is None or (routed.config, routed.requires, routed.tools) != routing):
            self.new_kind(spec)
        self._specs[spec.kind] = spec

    def _name(self, spec: Any) -> None:
        """Remember `spec` among the run's declarations; raise when its kind clashes with one's."""
        if id(spec) in self._named:
            return
        for other in self._named.values():
            if message := kind_clash(other, spec):
                raise ValueError(message)
        self._named[id(spec)] = spec

    def _given_from(self, params: dict[str, Any], past: frozenset[str], files: Sequence[Bound] = ()) -> tuple[str, ...]:
        """The keys of the tasks whose outputs are among `params` (the JSON of a task call's
        params), of those in `past`, the results that had reached the creating flow call
        (`FlowDriver.received`), in the order the tasks were created; several whose outputs
        are equal are all named. A value of the params, at any depth, counts when its JSON
        is that of a whole output, or of one whole item of an output that is a list (a Rows);
        a value that counts is not looked into further. A field or a text taken out of an
        output, or a value built from it, counts for nothing. An input file among `files`
        that is a task's output file counts for that task, under the same rule: only when
        that task's result is in `past`."""
        keys: set[str] = {key for bound in files if (key := self._writers.get(bound.real)) is not None and key in past}
        todo = list(params.values())
        while todo:
            value = todo.pop()
            digest = _digest(value)
            found = (self._outputs.get(digest, set()) | self._items.get(digest, set())) & past if digest is not None else set()
            if found:
                keys |= found
            elif isinstance(value, dict):
                todo += value.values()
            elif isinstance(value, list):
                todo += value
        order = {key: i for i, key in enumerate(self._by_key)}
        return tuple(sorted(keys, key=lambda key: order.get(key, len(order))))

    def _fingerprint(self, node: Node) -> str:
        """See the module docstring: the digest of each part of the task's work (`Node.parts`,
        named as `Task.fingerprint_parts`), and the fingerprint of them. `definition`: its
        declaration's digest; `params`: the JSON of its params, a Python task's defaults
        filled in; `input_files`: the input root, the path and the hash of each input file
        among its params (the path and the hash of a file of the working directory),
        which the params hold too, so a resume tells a changed file from a divergence;
        `outside`: its outside state, for a task that declares one, once it is
        worked out (`starting`; before, and when it could not be, empty); `output_of`: the
        file it fills in, for an `output_of` task, as it was when the task was about to start
        (before, empty), which stands for the task that wrote it last."""
        spec = node.spec
        parts = {"definition": self._digest(spec), "params": hashlib.sha256(node.fingerprinted.encode()).hexdigest()}
        if node.input_files:
            files = sorted([*([bound.root] if bound.root is not None else []), bound.shown, bound.sha256] for bound in node.input_files)
            parts["input_files"] = hashlib.sha256(_canonical(files).encode()).hexdigest()
        if getattr(spec, "outside_state", None) is not None:
            parts["outside"] = node.outside
        if getattr(spec, "output_of", None) is not None:
            parts["output_of"] = node.filled
        node.parts = parts
        return fingerprint_of(spec.kind, node.unit or node.key, node.key, parts)

    def _credential_of(self, node: Node) -> str:
        """The credential the task call's tasks run as: its own, unless the run-wide override
        outranks it (logged)."""
        if node.credential and self.credential_override:
            if node.credential != self.credential_override:
                _logger.warning(
                    f"[route] {node.key}: runs as {self.credential_override}, the override's credential, "
                    f"not {node.credential}, its task call's"
                )
            return ""
        return node.credential

    def _task(self, node: Node) -> Task:
        task = Task(
            kind=node.spec.kind,
            unit=node.unit or node.key,
            key=node.key,
            after=node.after,
            params={k: v for k, v in node.params.items() if isinstance(v, (str, int, float, bool))},
            origin=node.origin,
            fingerprint=node.fingerprint,
            fingerprint_at_start=node.at_start,
            outside=node.outside,
            fingerprint_parts=dict(node.parts),
            claims=node.claims,
            priority=node.priority,
            credential=self._credential_of(node),
            cancel_unawaited=node.cancel_unawaited,
            cwd=node.cwd,
            on_resume=on_resume_of(node.spec),
            base_kind=getattr(node.spec, "base_kind", ""),
            payload=node,
        )
        if self.tail is not None:
            task = replace(task, tail_s=self.tail(task))
        if node.spec.executor == "agent":
            return task

        def call(node: Node = node) -> Partial[Any] | None:
            """Run the function and write its output; a `Partial` it returned, for the runner."""
            schema = node.output_schema
            partial = None
            if self.stub is not None and self.stub.plays(node.spec.kind):
                params = copy.deepcopy(node.params)
                node.spec.arguments(node.unit, params, cwd=self.cwd, roots=self.roots)  # a stub run refuses what a run refuses
                rows = is_rows(schema)
                json_schema = row_of(schema).model_json_schema() if node.output_path is not None and schema is not None else None
                has_output, value = self.stub.play_python(self.run_id, node.key, node.spec.kind, node.unit, params, json_schema, rows=rows)
                if not has_output:
                    return None
            else:
                value = node.spec.invoke(node.unit, copy.deepcopy(node.params), cwd=self.cwd, roots=self.roots)
                if isinstance(value, Partial):
                    partial, value = value, value.value
            # A Python task is given an output path only when it declares an output schema.
            if node.output_path is None or schema is None:
                return partial
            doc = value if isinstance(value, schema) else schema.model_validate(value)
            node.output_path.parent.mkdir(parents=True, exist_ok=True)
            text = rows_text(doc.root) if isinstance(doc, RowsFile) else doc.model_dump_json(indent=2)
            node.output_path.write_text(text, encoding="utf-8", newline="\n")
            return partial

        return dataclasses.replace(
            task,
            fn=call,
            payload=PythonTaskPayload(
                output_contracts=tuple(node.output_contracts(params=lambda: copy.deepcopy(node.params))),
                definition=node.spec.definition(),
                retries=node.spec.retries,
                retry_on=node.spec.retry_on,
                params=copy.deepcopy(node.params),
                emits=node.spec.emits,
                max_emitted=self.python_max_emitted(node.spec.kind),
            ),
        )


def fill_refusal(confinement: Confinement | None, fields: Mapping[str, str], key: str, unit: str) -> str:
    """Why a task call's values (`fields`: its unit, else its key's base, its key's base and its
    kind) cannot fill in its kind's confinement (`fill_confinement`): a value that does not fit, a
    filled path that names a git directory (`names_git`), or, for the n-th task under one key
    (`key`, `~n` included), paths that its task's own unit and key (`TaskAdapter.confinement`)
    would fill in otherwise than its key's base; '' when they can, or the kind has none."""
    if confinement is None:
        return ""
    try:
        filled = fill_confinement(confinement, unit=fields["unit"], key=fields["key"], kind=fields["kind"])
        own = fill_confinement(confinement, unit=unit or key, key=key, kind=fields["kind"])
    except ValueError as exc:
        return str(exc)
    if (git := names_git(filled)) is not None:
        return (
            f"its kind's confinement, filled in, names a git directory in {git!r}: a launch never sees or writes one, as its"
            " hooks and config would run outside the confinement"
        )
    if own != filled:
        return (
            f"its kind's confinement names its key, which for the task {key} is not the key {fields['key']} that its "
            "changes name: give it a key of its own with .options(key=)"
        )
    return ""


def unfilled(nodes: Iterable[Node], confinement_of: Callable[[str], Confinement | None]) -> list[str]:
    """Each agent task call of `nodes` whose values cannot fill in its kind's confinement
    (`confinement_of`, `fill_refusal`), as the call would raise it."""
    return [
        f"{node.key}: {why}"
        for node in nodes
        if node.spec.executor == "agent" and (why := fill_refusal(confinement_of(node.spec.kind), node.fields, node.key, node.unit))
    ]


def called_as(credential: str, cwd: Path | None) -> str:
    """What a task call names that its credential check is about: its credential
    (`credential='name'`), else its working directory (`cwd=/path`)."""
    return f"credential={credential!r}" if credential else f"cwd={cwd.as_posix() if cwd is not None else ''}"


def kind_clash(a: Any, b: Any) -> str | None:
    """Why two task declarations cannot be in one run, or None: the kind of one is the base
    kind of the other (`agent_task(implementations=)`), or both have one kind and are not
    implementations of one base kind. Two declarations of one kind otherwise are judged by
    `AgentTask.differences`."""
    for one, two in ((a, b), (b, a)):
        base = getattr(two, "base_kind", "")
        if base and one.kind == base:
            return (
                f"kind {base!r} of {_declaration(one)} is also the base kind of {_declaration(two, base_only=True)}, "
                f"whose implementation kinds take its [tasks.{base}] table and its group; give one of them another name"
            )
    if a.kind == b.kind and getattr(a, "base_kind", "") != getattr(b, "base_kind", ""):
        first, second = (a, b) if getattr(a, "base_kind", "") else (b, a)  # the implementation first
        return f"kind {a.kind!r} is declared by {_declaration(first)} and by {_declaration(second)}; give one of them another name"
    return None


def _declaration(spec: Any, *, base_only: bool = False) -> str:
    """A task declaration as its code wrote it."""
    if spec.executor == "python":
        return f"@python_task {spec.kind}"
    base = getattr(spec, "base_kind", "")
    if not base:
        return f"agent_task({spec.kind!r})"
    if base_only:
        return f"agent_task({base!r}, implementations=...)"
    return f"agent_task({base!r}, implementations=...) (implementation {spec.kind[len(base) + 1 :]!r})"


def _expand_claims(spec: Any, unit: str, key: str, params: dict[str, Any]) -> tuple[str, ...]:
    """The names a task claims: each of its kind's templates filled in. `{params.<name>}` is
    a parameter of the call: a list gives one name per element (several lists, every
    combination). In order and once each. Raises at the task call for a `{unit}` of a task
    with no unit, a missing parameter, or a value that is not a string or a number, or a
    list with no element (the claim would hold nothing)."""
    out: list[str] = []
    for template in getattr(spec, "claims", ()):
        names = [""]
        for literal, field_name, _, _ in string.Formatter().parse(template):
            names = [n + literal for n in names]
            if field_name is not None:
                values = _claim_values(spec.kind, template, field_name, unit, key, params)
                names = [n + v for n in names for v in values]
        out += names
    return tuple(dict.fromkeys(out))


def _claim_values(kind: str, template: str, field_name: str, unit: str, key: str, params: dict[str, Any]) -> list[str]:
    if field_name == "unit":
        if not unit:
            raise ValueError(f"{kind}(): claim {template!r} names {{unit}}, and the task has no unit")
        return [unit]
    if field_name in ("key", "kind"):
        return [key if field_name == "key" else kind]
    m = PARAM_FIELD.fullmatch(field_name)
    if m is None:  # the declaration admits no other field (`spec._checked_claims`)
        raise ValueError(f"{kind}(): claim {template!r} names {field_name}; it may name unit, key, kind and params.<name>")
    name = m.group(1)
    if name not in params:
        raise ValueError(f"{kind}(): claim {template!r} names params.{name}, and the call gives no {name}")
    value = params[name]
    items = list(value) if isinstance(value, (list, tuple)) else [value]
    if not items:
        raise ValueError(f"{kind}(): claim {template!r} names params.{name}, an empty list; the task would claim nothing")
    for v in items:
        if isinstance(v, bool) or not isinstance(v, (str, int, float)):
            raise TypeError(f"{kind}(): claim {template!r} names params.{name}, which holds {v!r}; a claim takes strings and numbers")
    return [str(v) for v in items]


def _outside_digest(kind: str, fn: Callable[..., Any], unit: str, params: dict[str, Any]) -> tuple[str, str]:
    """(the SHA-256 of the JSON of what `fn(unit, params)` returns, why it could not be worked
    out): one of the two is empty."""
    try:
        value = fn(unit, params)
    except Exception as exc:
        return "", f"{kind}: outside_state raised {type(exc).__name__}: {exc}"
    try:
        text = json.dumps(to_jsonable_python(value), sort_keys=True, ensure_ascii=False, separators=(",", ":"))
    except Exception:
        return "", (
            f"{kind}: outside_state returned {type(value).__name__}, which is not JSON; "
            "return a string, a number, a list or a dict of them, or a pydantic model"
        )
    return hashlib.sha256(text.encode()).hexdigest(), ""


def _file_digest(path: Path) -> str:
    try:
        return "file:" + hashlib.sha256(path.read_bytes()).hexdigest()
    except OSError:
        return ""


def _canonical(value: Any) -> str:
    """The JSON text a fingerprint and a content match take: keys sorted, no spaces."""
    return json.dumps(value, sort_keys=True, ensure_ascii=False, separators=(",", ":"), allow_nan=False)


def _digest(value: Any) -> str | None:
    """The digest of `value`, a JSON value, as `given_from` matches it: of a dict, a list or a
    text that is not empty; None for any other (a number, a bool or null matches nothing)."""
    if isinstance(value, (dict, list, str)) and value:
        return hashlib.sha256(_canonical(value).encode()).hexdigest()
    return None


def _inside(value: Any) -> Iterator[tuple[str, Any]]:
    """The values `value` holds, one level down, each with where (appended to a name): a
    list's, a tuple's and a set's items, a dict's keys and values, a pydantic model's fields
    and extra fields, a dataclass's fields."""
    if isinstance(value, dict):
        for k, v in value.items():
            yield " (a key)", k
            yield f"[{k!r}]", v
    elif isinstance(value, (list, tuple)):
        for i, v in enumerate(value):
            yield f"[{i}]", v
    elif isinstance(value, (set, frozenset)):
        for v in value:
            yield " (an item)", v
    elif isinstance(value, BaseModel):
        for name in type(value).model_fields:
            yield f".{name}", getattr(value, name, None)
        for name, v in (value.model_extra or {}).items():
            yield f".{name}", v
    elif dataclasses.is_dataclass(value) and not isinstance(value, type):
        for f in dataclasses.fields(value):
            yield f".{f.name}", getattr(value, f.name, None)


def _pendings(value: Any, where: str = "", seen: set[int] | None = None) -> Iterator[tuple[str, Pending[Any]]]:
    """Each `Pending` in `value`, at any depth (`_inside`), with where it is (appended to
    `where`). A value that holds itself is walked once."""
    if isinstance(value, Pending):
        yield where, value
        return
    if isinstance(value, (str, bytes, int, float, type(None))):
        return
    seen = set() if seen is None else seen
    if id(value) in seen:
        return
    seen.add(id(value))
    for step, inner in _inside(value):
        yield from _pendings(inner, where + step, seen)


def _non_finite(value: Any, where: str, seen: set[int] | None = None) -> str | None:
    """Where in `value` (appended to `where`) a float is a NaN or an infinity, at any depth
    (`_inside`); None when no float is."""
    if isinstance(value, float):
        return None if math.isfinite(value) else where
    if isinstance(value, (str, bytes, int, type(None))):
        return None
    seen = set() if seen is None else seen
    if id(value) in seen:
        return None
    seen.add(id(value))
    for step, inner in _inside(value):
        if (found := _non_finite(inner, where + step, seen)) is not None:
            return found
    return None


def _refuse_pendings(kind: str, params: dict[str, Any]) -> None:
    """TypeError when a `Pending` is among `params`, at any depth: a task is given values.
    It says where, and how to write the call."""
    for name, value in params.items():
        for where, pending in _pendings(value, name):
            raise TypeError(f"{kind}(): {_given_a_pending(where, pending, name)}")


def _given_a_pending(where: str, pending: Pending[Any], name: str) -> str:
    """That `where` (in the field or param `name`) is `pending`, and how to write it instead."""
    return (
        f"{where} is the Pending of {pending.key}, the future output of a task call; a task is "
        f"given values. In an async def flow, await the task call and pass its output ({name}=await ...); "
        f"for an order with no output passed on, give the task call in .options(after=[...]) "
        f"(contraagent docs tasks)"
    )


def pending_guidance(error: BaseException | None) -> str:
    """For a pydantic `ValidationError` that refused a `Pending` as a field's value (a params
    model built with a task call's `Pending`, before contraagent sees it), what a task call
    says of a `Pending` among its params: where, and how to write it. One line per such
    field, each after a newline; empty for any other exception. `error` is left as it is."""
    if not isinstance(error, ValidationError):
        return ""
    lines: list[str] = []
    for item in error.errors():
        pending, loc = item.get("input"), item.get("loc", ())
        if not isinstance(pending, Pending) or not loc:
            continue
        where = error.title + "".join(f"[{part}]" if isinstance(part, int) else f".{part}" for part in loc)
        lines.append(f"\n{_given_a_pending(where, pending, str(loc[0]))}")
    return "".join(dict.fromkeys(lines))


def _input_files(value: Any, seen: set[int] | None = None) -> Iterator[InputFile]:
    """Each `InputFile` in `value`, at any depth (`_inside`)."""
    if isinstance(value, InputFile):
        yield value
        return
    if isinstance(value, (str, bytes, int, float, type(None))):
        return
    seen = set() if seen is None else seen
    if id(value) in seen:
        return
    seen.add(id(value))
    for _, inner in _inside(value):
        yield from _input_files(inner, seen)


def _bound_files(kind: str, params: dict[str, Any], hashed: Callable[[InputFile], Bound]) -> dict[tuple[str | None, Path], Bound]:
    """The input files among `params`, by the root and the path each holds, hashed (`bind`).
    ValueError, naming the task, for one outside the working directory and its root, or that
    names no file."""
    out: dict[tuple[str | None, Path], Bound] = {}
    for file in _input_files(params):
        if (file.root, file.path) not in out:
            try:
                out[file.root, file.path] = hashed(file)
            except ValueError as exc:
                raise ValueError(f"{kind}(): {exc}") from None
    return out


def _input_file_json(bindings: dict[tuple[str | None, Path], Bound]) -> Callable[[Any], Any]:
    """`to_jsonable_python`'s fallback: an input file as its task call hashed it; any other
    value it has no JSON for is refused as before."""

    def fallback(value: Any) -> Any:
        if isinstance(value, InputFile) and (value.root, value.path) in bindings:
            return bindings[value.root, value.path].json()
        raise PydanticSerializationError(f"Unable to serialize unknown type: {type(value)}")

    return fallback


def _params_json(
    spec: Any, unit: str, params: dict[str, Any] | BaseModel, hashed: Callable[[InputFile], Bound]
) -> tuple[dict[str, Any], str, tuple[Bound, ...]]:
    """The params of a task call as JSON, the text of the JSON its fingerprint holds, and
    the input files among them: an agent task's instance of its params model as the JSON
    of its fields, checked again under the model, so a value set on the instance after it
    was made is checked too; a Python task's arguments as given, and for its fingerprint
    with the defaults of the function's parameters filled in. Each input file is hashed
    here (`hashed`) and is its path and hash in the JSON. TypeError for a `Pending` among
    them, a value that is not JSON, or an instance whose JSON does not validate under its
    model; ValueError for an input file outside the working directory."""
    kind = spec.kind
    fields = dict(params) if isinstance(params, BaseModel) else params
    _refuse_pendings(kind, fields)
    bindings = _bound_files(kind, fields, hashed)
    context = {BINDINGS: bindings}
    if isinstance(params, BaseModel):
        model = type(params)
        for name, value in fields.items():  # JSON mode would write a NaN or an infinity as null
            if (where := _non_finite(value, name)) is not None:
                raise TypeError(f"{kind}(): params hold a value that is not JSON: {where} is not a finite number")
        try:
            dumped = params.model_dump(mode="json", by_alias=False, warnings="error", context=context)
        except PydanticSerializationError as exc:
            raise TypeError(f"{kind}(): params hold a value that is not JSON or not of its field's type: {exc}") from None
        try:
            given = model.model_validate(dumped, by_alias=False, by_name=True).model_dump(mode="json")
        except ValidationError as exc:
            raise TypeError(f"{kind}(): params do not validate under {model.__name__}: {_errors(exc)}") from None
    else:
        given = {}
        for name, value in params.items():
            try:
                given[name] = to_jsonable_python(value, context=context, fallback=_input_file_json(bindings))
            except PydanticSerializationError:
                raise TypeError(
                    f"{kind}(): {name} is a {type(value).__name__}, which is not JSON; a task is given JSON values "
                    "(a string, a number, a bool, None, a list or a dict of them, a pydantic model)"
                ) from None
    try:
        text = _canonical(given)
    except ValueError as exc:  # NaN, infinity
        raise TypeError(f"{kind}(): params hold a value that is not JSON: {exc}") from None
    if spec.executor == "python":
        defaults = _defaults(spec, params if isinstance(params, dict) else {})
        if defaults:
            text = _canonical({**defaults, **given})
    return given, text, tuple(bindings.values())


def _defaults(spec: Any, params: dict[str, Any]) -> dict[str, Any]:
    """The defaults, as JSON, of a Python task's parameters that a call leaves out (its
    `unit` parameter aside). TypeError for one that is not JSON."""
    try:
        signature = inspect.signature(spec.fn)
    except (TypeError, ValueError):  # a callable with no signature to read
        return {}
    out: dict[str, Any] = {}
    for name, parameter in signature.parameters.items():
        if name in params or name == "unit" or parameter.default is inspect.Parameter.empty:
            continue
        try:
            out[name] = to_jsonable_python(parameter.default)
            _canonical(out[name])
        except (PydanticSerializationError, ValueError):
            raise TypeError(
                f"{spec.kind}(): the default of {name} is a {type(parameter.default).__name__}, which is not JSON; "
                "a task is given JSON values, its defaults too"
            ) from None
    return out


def _errors(exc: ValidationError) -> str:
    """A pydantic validation error in one line: each error's place and message, three at most."""
    errors = [f"{'.'.join(str(p) for p in e['loc']) or 'params'}: {e['msg']}" for e in exc.errors()]
    return "; ".join(errors[:3] + ([f"{len(errors) - 3} more errors"] if len(errors) > 3 else []))
