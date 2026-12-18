"""A pipeline's own files in its run, `contraagent.log` and `contraagent.save`, and its
own tables in the config the run was started with, `contraagent.pipeline_table`; in a Python
task, the rows it emits, `contraagent.emit`, and the notices it reads, `contraagent.notices`.

Flow code and Python tasks write what the pipeline itself wants to keep of a run into
the run's `pipeline/` folder (`layout.PIPELINE`): a pipeline log, `<name>.jsonl`, one
JSON line per `log(name, row)`, and a pipeline document, `<name>.json`, the whole value
of the last `save(name, value)`. A relay ships them to a hub with the rest of the run,
and a panel reads them back wherever the monitor reads runs (`RunRecords.log`,
`RunRecords.document`).

They act on the current run: the one a `Run` opened (`Pipeline.run` opens it around
the flow), and, in a Python task, the run its `PythonTaskRunner` runs it for, on
whichever thread the queue runs it. A check (`Pipeline.check`, `contraagent check`) makes
its own temporary directory the current run while it builds the flow, with the config it
is given: `pipeline_table` reads the table a run would, and what `log` and `save` write
there is removed with it. Called outside a run, they raise `NoCurrentRun`.
An agent task cannot call them: its coding agent runs in another process, which has no
current run.

`capturing()` keeps, beside the files, what `log` and `save` write in its context (a
recording keeps a Python task attempt's writes with it), and `write_captured` writes them
into a run again (a replay plays them back), as `log` and `save` write.

A Python task of a run has a context of its own beside the run (`TaskContext`): its key, the
session of its attempt, the attempt, and the model of the rows its kind emits
(`@python_task(emits=)`). `emit(row)` checks a row against that model and appends it to the
task's emitted rows log (`runs.emitted.EmittedLog.emit`), as the row of the attempt and its
session, under the kind's cap; the run's queue polls the log and gives each row to the flow
while the task runs. The attempt keeps the log by its place, so each `emit` reads only what
was appended since the one before. `emitted()` reads back the rows of the task's current life
(`EmittedLog.told`), those of its earlier attempts too, so that a retried attempt does not
emit them again. `notices()`
iterates the notices sent to the task (`runs.notices.ask`, the attempt being the session),
asking again after a short wait (`ASK_S`) while none waits, and ends once the task's current
life of its notices ended: the run closes it when the task is cancelled while it runs, and
when the run is stopped (a signal). Called outside a Python task of a run, in flow code too,
the three raise `NoCurrentRun`.
"""

from __future__ import annotations

import contextlib
import json
import time
from collections.abc import Callable, Generator, Iterator, Mapping
from contextvars import ContextVar
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, NamedTuple

from pydantic import BaseModel

from contraagent._internal.dispatch import steps
from contraagent._internal.errors import ContraagentError
from contraagent._internal.routing.config import PipelineConfig
from contraagent._internal.runs import emitted as emitted_log
from contraagent._internal.runs import layout
from contraagent._internal.runs import notices as notices_log
from contraagent._internal.runs import remembered as remembered_log
from contraagent._internal.runs.emitted import Refusal
from contraagent._internal.runs.files import append_lines, write_document

#: How long `notices()` waits before it asks again when no notice waits, in seconds.
ASK_S = 0.25


@dataclass(frozen=True)
class TaskContext:
    """The Python task whose function runs, for `emit`, `notices`, `milestone` and `remember`:
    its key, the attempt (from 0, as `Task.attempt`), the session of the attempt
    (`<attempt>.<hex>`, as an agent task's sessions are named), its fingerprint
    (`Task.fingerprint`), the model of the rows its kind emits (None: it emits none), the most
    rows a life of it may hold (None: no cap) and whether the run ended the task's current life
    of notices in memory, its `closed` row not written (`Run._notices_ended`)."""

    key: str
    attempt: int
    session: str
    fingerprint: str = ""
    emits: type[BaseModel] | None = None
    max_emitted: int | None = None
    notices_ended: Callable[[], bool] = lambda: False


class _Current(NamedTuple):
    """The current run: its directory, the config it was started with (None: no file), the
    Python task whose function runs in it (None in flow code and a check) and that task's
    emitted rows log, kept by its place while the function runs, so that each `emit` reads only
    what was appended since the one before (`runs.emitted.EmittedLog`)."""

    dir: Path
    config: PipelineConfig | None
    task: TaskContext | None = None
    emitted: emitted_log.EmittedLog | None = None


_current: ContextVar[_Current | None] = ContextVar("contraagent_current_run", default=None)


@dataclass
class Written:
    """What `log` and `save` wrote in a `capturing()` context: each log's lines (JSON text,
    one row each, in order) and each document's last text, by name."""

    logs: dict[str, list[str]] = field(default_factory=dict)
    documents: dict[str, str] = field(default_factory=dict)


_capture: ContextVar[Written | None] = ContextVar("contraagent_capture", default=None)


@contextlib.contextmanager
def capturing() -> Generator[Written]:
    """Keep what `log` and `save` write in this context (they still write their files)."""
    written = Written()
    token = _capture.set(written)
    try:
        yield written
    finally:
        _capture.reset(token)


def write_captured(run_dir: str | Path, written: Written) -> None:
    """Write what `capturing()` kept into the run `run_dir`: each log's lines appended,
    each document replaced, as `log` and `save` write them."""
    for name, lines in written.logs.items():
        _append_log(Path(run_dir), name, lines)
    for name, text in written.documents.items():
        _save_document(Path(run_dir), name, text)


def _append_log(run_dir: Path, name: str, lines: list[str]) -> None:
    path = run_dir / layout.pipeline_log(name)
    path.parent.mkdir(exist_ok=True)
    append_lines(path, lines)


def _save_document(run_dir: Path, name: str, text: str) -> None:
    path = run_dir / layout.pipeline_document(name)
    path.parent.mkdir(exist_ok=True)
    write_document(path, text)


class NoCurrentRun(ContraagentError):
    """`contraagent.log`, `contraagent.save` or `contraagent.pipeline_table` was called
    outside a run: not in flow code `Pipeline.run` is running or `Pipeline.check` is checking,
    nor in a Python task of a run; or `contraagent.emit`, `contraagent.emitted` or
    `contraagent.notices` was called outside a Python task of a run, flow code included."""


class EmitRefused(ContraagentError):
    """`contraagent.emit` was refused by the task's emitted rows log, and wrote nothing.
    `reason`: `not_begun` (no life of the task's rows began: the run takes none from it now),
    `ended` (the run ended the task's current life of them: the task ended or was deferred), or
    `full` (the life holds the most rows the kind allows, its task table's `max_emitted`)."""

    def __init__(self, key: str, reason: Refusal, max_emitted: int | None) -> None:
        self.key: str = key
        self.reason: Refusal = reason
        why = {
            "not_begun": "the run takes no rows from it now (no life of its rows began)",
            "ended": "the run ended its current life of rows: the task ended or was deferred",
            "full": f"it emitted {max_emitted} rows, the most its kind allows (max_emitted)",
        }[reason]
        super().__init__(f"{key}: the row was not emitted ({reason}): {why}")


@contextlib.contextmanager
def writing_into(run_dir: str | Path, config: PipelineConfig | None = None, *, task: TaskContext | None = None) -> Generator[Path]:
    """Make `run_dir`, started with `config`, the current run of `log`, `save` and
    `pipeline_table` in this context, until it exits; with `task`, the Python task whose
    function runs in it, for `emit` and `notices`."""
    path = Path(run_dir)
    rows = emitted_log.EmittedLog(emitted_log.path_of(path, task.key)) if task is not None else None
    token = _current.set(_Current(path, config, task, rows))
    try:
        yield path
    finally:
        _current.reset(token)


def _current_run(call: str) -> _Current:
    current = _current.get()
    if current is None:
        raise NoCurrentRun(
            f"contraagent.{call} is called outside a run: call it from the flow given to Pipeline.run "
            "(or to Pipeline.check), or from a Python task of a run"
        )
    return current


def _run_dir(call: str) -> Path:
    return _current_run(call).dir


def pipeline_table(name: str) -> dict[str, Any]:
    """`[pipeline.<name>]` of the config the current run was started with: a pipeline
    table, the pipeline's own settings, as parsed (`PipelineConfig.table`). Empty when the
    file has none, or the run has no config file. In flow code a check builds
    (`Pipeline.check`, `contraagent check`), the table of the config the check is given,
    as the run would read it. NoCurrentRun outside a run and a check."""
    config = _current_run("pipeline_table").config
    return config.table(name) if config is not None else {}


def _json(value: Any, what: str) -> str:
    if isinstance(value, BaseModel):
        return value.model_dump_json()
    try:
        return json.dumps(value, ensure_ascii=False, separators=(",", ":"), allow_nan=False)
    except (TypeError, ValueError) as exc:
        raise TypeError(f"{what}: not a JSON value ({exc})") from exc


def log(name: str, row: Mapping[str, Any] | BaseModel) -> None:
    """Append `row`, a JSON object (a dict, or a pydantic model), as one line to the
    pipeline log `name` of the current run, `runs/<id>/pipeline/<name>.jsonl`.

    `name` is a plain name without a suffix (`"notes"`; ValueError otherwise). Lines are
    never rewritten; a resumed run appends to the same log. In flow code a check builds,
    the log goes into the check's temporary directory, which the check removes.
    NoCurrentRun outside a run and a check, TypeError for a row that is not a JSON
    object."""
    run_dir = _run_dir("log")
    layout.pipeline_log(name)
    if not isinstance(row, (Mapping, BaseModel)):
        raise TypeError(f"pipeline log {name!r}: a row is a JSON object (a dict or a pydantic model), not {type(row).__name__}")
    line = _json(row if isinstance(row, BaseModel) else dict(row), f"pipeline log {name!r}") + "\n"
    _append_log(run_dir, name, [line])
    captured = _capture.get()
    if captured is not None:
        captured.logs.setdefault(name, []).append(line)


def save(name: str, value: Any) -> None:
    """Write `value` (any JSON value, or a pydantic model) whole as the pipeline document
    `name` of the current run, `runs/<id>/pipeline/<name>.json`, replacing what it held
    (atomically: a reader sees the old document or the new one).

    `name` is a plain name without a suffix (`"summary"`; ValueError otherwise). In flow
    code a check builds, the document goes into the check's temporary directory, which
    the check removes. NoCurrentRun outside a run and a check, TypeError for a value that
    is not JSON."""
    run_dir = _run_dir("save")
    layout.pipeline_document(name)
    text = _json(value, f"pipeline document {name!r}")
    _save_document(run_dir, name, text)
    captured = _capture.get()
    if captured is not None:
        captured.documents[name] = text


def _current_task(call: str) -> tuple[Path, TaskContext, emitted_log.EmittedLog]:
    """The current run's directory, the Python task whose function runs in it and the task's
    emitted rows log; NoCurrentRun outside a Python task of a run."""
    current = _current.get()
    if current is None or current.task is None or current.emitted is None:
        raise NoCurrentRun(
            f"contraagent.{call} is called outside a Python task of a run: call it in the function of a "
            "@python_task that a run runs (flow code reads a task's rows with Pending.emitted() and sends it "
            "notices with Pending.notify())"
        )
    return current.dir, current.task, current.emitted


def emit(row: BaseModel | Mapping[str, Any]) -> int:
    """Emit `row`, a row of the Python task whose function runs, while it runs: an instance of
    the model its kind declares (`@python_task(emits=Model)`), or a dict of its fields, checked
    against the model (pydantic's `ValidationError` when it does not pass, and nothing is
    written). The row goes to the task's emitted rows log, on disk when this returns, and the
    flow receives it while the task runs (`Pending.emitted()`); it is final once emitted. Its
    number in the task's current life, from 0.

    `EmitRefused` when the log refuses it (`reason`: `not_begun`, `ended`, `full`, the last
    once the task emitted `max_emitted` rows). TypeError when the task's kind declares no
    emitted rows, NoCurrentRun outside a Python task of a run (flow code included)."""
    _, task, log = _current_task("emit")
    if task.emits is None:
        raise TypeError(f"{task.key}: contraagent.emit: its kind declares no rows to emit; declare them: @python_task(emits=Model)")
    model = task.emits
    checked = row if type(row) is model else model.model_validate(row.model_dump() if isinstance(row, BaseModel) else row)
    got = log.emit(
        checked.model_dump(mode="json", by_alias=True),
        max_emitted=task.max_emitted,
        attempt=task.attempt,
        session=task.session,
    )
    if isinstance(got, str):
        raise EmitRefused(task.key, got, task.max_emitted)
    return got


def emitted() -> list[Any]:
    """The rows the Python task whose function runs has emitted so far in its current life, in
    the order emitted, each an instance of the model its kind declares (`@python_task(emits=)`):
    those of its earlier attempts in this invocation of the run too, which stay emitted. So an
    attempt that `retry_on` gave the task goes on from them instead of emitting them again; on a
    resume that runs the task again, its life is new and holds none. Each row is read from the
    JSON its log holds, as the flow reads it (`model_validate_json`). TypeError when the task's
    kind declares no emitted rows, NoCurrentRun outside a Python task of a run (flow code
    included)."""
    _, task, log = _current_task("emitted")
    if task.emits is None:
        raise TypeError(f"{task.key}: contraagent.emitted: its kind declares no rows to emit; declare them: @python_task(emits=Model)")
    model = task.emits
    told = log.told()
    return [model.model_validate_json(json.dumps(row.row, ensure_ascii=False)) for row in told]


def remember[T](name: str, fn: Callable[[], T]) -> T:
    """The value of `name` for the Python task whose function runs: what `fn()` returned the first
    time a run of the task with its fingerprint called it. `fn` returns a JSON value (a dict with
    string keys, a list, a string, a number, a bool or None, at any depth), which reads back from
    its JSON equal to itself. The first call calls `fn` and keeps its value in the task's
    remembered values log (`remembered/<key>.jsonl`, on disk when this returns); every later call
    of the name, by this attempt, a fresh attempt (`retry_on`), a resume that runs the task again
    after the run was cut, failed or killed, or a run that resumes from the run, returns that value
    and does not call `fn`, as long as the task's fingerprint (`Task.fingerprint`: its params, its
    definition, its outside state) is the one it had. A run with another fingerprint calls `fn`
    again and keeps its own. So a piece of work, or a value such as a time or an id, is done or
    drawn once, whatever runs the function again.

    What `fn` raises reaches the caller and nothing is kept: the next call calls `fn` again. When
    another thread of the task kept a value of the name while `fn` ran, the value kept first is
    returned. The values are the task's own: flow code never reads them, they are no emitted rows,
    and no cap or carry of the kind applies to them. A replay or a stub run that plays the task
    does not run its function. ValueError for an empty name, TypeError for a value that is not JSON
    or reads back as another value (a tuple, a model: nothing is kept), OSError when the log cannot
    be written (nothing is kept), NoCurrentRun outside a Python task of a run (flow code included)."""
    run_dir, task, _ = _current_task("remember")
    if not isinstance(name, str) or not name:
        raise ValueError(f"{task.key}: contraagent.remember: a remembered value has a name, not {name!r}")
    log = remembered_log.path_of(run_dir, task.key)
    return remembered_log.remember(log, name, task.fingerprint, fn, attempt=task.attempt, session=task.session)


def milestone(name: str, facts: Mapping[str, Any] | None = None) -> None:
    """Mark that the Python task whose function runs reached the milestone `name`, a point of its
    work, with `facts`, a JSON object (a dict) of what it holds there. It writes nothing to the
    run: `contraagent.testing.RunSteps` notes it as a run step (`milestone`) among the run's other
    steps, in the order they came, with the task's key and attempt and, of a kind that emits rows,
    how many rows the task's current life held as it was reached, so that a test can align a model
    of the task's work with what the run did. Each attempt reaches its own milestones: a fresh
    attempt (`retry_on`) reaches them again under its number, and so does the task's attempt in a
    resume that runs it again, from attempt 0; a task that a resume skips, or that a replay or a
    stub run plays, reaches none. ValueError for an empty name, TypeError for facts that are not a
    JSON object, NoCurrentRun outside a Python task of a run (flow code included)."""
    run_dir, task, log = _current_task("milestone")
    if not isinstance(name, str) or not name:
        raise ValueError(f"{task.key}: contraagent.milestone: a milestone has a name, not {name!r}")
    if facts is not None and not isinstance(facts, Mapping):
        raise TypeError(f"{task.key}: contraagent.milestone({name!r}): its facts are a JSON object (a dict), not {type(facts).__name__}")
    held = json.loads(_json(dict(facts or {}), f"{task.key}: contraagent.milestone({name!r}): its facts"))
    try:
        count = len(log.told()) if task.emits is not None else None
    except OSError:  # the rows it emitted cannot be read: its place among them is not known
        count = None
    with steps.noted("milestone", run_dir=run_dir, task=task, name=name, facts=held, emitted=count):
        pass


def notices() -> Iterator[str]:
    """The notices sent to the Python task whose function runs, each one's text once, in the
    order sent: those sent before it asks first, then each one as it is sent (`contraagent
    notice send RUN_DIR KEY TEXT` by a person, `Pending.notify(text)` by flow code). It asks the
    task's notices log again every `ASK_S` seconds while none waits, and ends once the task's
    current life of its notices ended: when the task is cancelled while it runs
    (`.options(cancel_unawaited=True)`, and the flow stopped reading its rows), or when the run is
    stopped. Of an earlier life, it is handed a person's notices, not flow code's: on a resume
    that runs the task again it reads them again from the first, so it can emit the same rows
    in the same order. The run waits for the task while it reads its notices: a flow that
    does not stop it keeps the run going. NoCurrentRun outside a Python task of a run."""
    run_dir, task, _ = _current_task("notices")
    log = notices_log.path_of(run_dir, task.key)
    while not task.notices_ended():  # the run ended the life, and its log could not say so
        handed, ended = notices_log.ask(log, task.session)
        for notice in handed:
            yield notice.text
        if ended:
            return
        if not handed:
            time.sleep(ASK_S)
