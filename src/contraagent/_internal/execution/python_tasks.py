"""Python tasks, run with the same input/output contracts as agent tasks.

A Python task is `Task.fn`, a function the queue runs in-process. Its exit
says nothing about the file it was meant to produce, for the same reason an
agent's does not: a function can return cleanly having written nothing, or a
document with a field renamed, and the task that reads it next fails far
from the cause. `PythonTaskRunner` checks, around each Python task:

* before: every input contract the task declares (a missing required file, or
  one off-contract, refuses the task: `invalid_input`, nothing runs);
* after: every output contract (`invalid_output`, not ok), including the
  freshness check, so a stale file from an earlier run does not pass.

A function that returns a `Partial` (a server it needs was unavailable) finishes ok
with stop `partial`: its output is checked like any other, and a resume runs it again.

There is no resume: a Python task is deterministic, so running it again with
the same inputs would write the same file. The failure is the result, except
for an exception the task names in `retry_on` (`@python_task(retries=, retry_on=)`):
a call that raised one gets a fresh attempt, up to `retries` of them, after
`RetryingRunner`'s backoff. Each attempt is its own journal row.

With a recorder (`execution.recording.Recorder`), each call is recorded: how it ended (a
`Partial`'s stop and reason included) and its output files. With a replay
(`execution.recording.Replay`), a call is played from its recording instead, and the
function does not run (but for the kinds the replay executes). A played call is an attempt
like any other: inside the scopes, seen by the enrichers, its outputs checked.

Contracts come from the task itself (`make_python_task(..., input_contracts=, output_contracts=)`)
and, when given, from a `TaskAdapter`, exactly as for agent tasks.
"""

from __future__ import annotations

import contextlib
import functools
import json
import logging
import secrets
import time
import traceback
from collections.abc import Callable, Sequence
from dataclasses import dataclass, replace
from pathlib import Path
from typing import Any

from contraagent._internal.backends import live_processes
from contraagent._internal.contracts.contract import check_input, record_contracts
from contraagent._internal.dispatch.interceptors import ResultEnricher, TaskScope, enriched
from contraagent._internal.dispatch.python_task import InvalidInput
from contraagent._internal.dispatch.queue import RunnerConfig, TaskRunner
from contraagent._internal.dispatch.records import Raised
from contraagent._internal.dispatch.task import (
    STOP_COMPLETED,
    STOP_ERROR,
    STOP_INVALID_INPUT,
    STOP_INVALID_OUTPUT,
    STOP_PARTIAL,
    Deferral,
    Partial,
    Task,
    TaskResult,
)
from contraagent._internal.execution.adapter import TaskAdapter
from contraagent._internal.execution.pipeline_files import TaskContext, Written, capturing, writing_into
from contraagent._internal.execution.recording import Recorder, Replay
from contraagent._internal.execution.runner import RetryingRunner
from contraagent._internal.routing.config import PipelineConfig
from contraagent._internal.routing.kind_config import KindConfig
from contraagent._internal.runs import failures, layout
from contraagent._internal.runs.files import write_document

_logger = logging.getLogger(__name__)

#: The implementation's source: the frames of a Python task's call before its function's own.
_INTERNAL = Path(__file__).resolve().parents[1]


def raised(exc: BaseException) -> Raised:
    """What a Python task's function raised (`Raised`): the exception's class and message, and
    the last line of the function's body the exception passed through. The function's frame
    is the first of the traceback outside the implementation, whose call runs it; its file is shown
    as the kind's definition shows it: relative to the working directory when under it."""
    frames = [(frame.f_code, line) for frame, line in traceback.walk_tb(exc.__traceback__)]
    own = next((code for code, _ in frames if not Path(code.co_filename).resolve().is_relative_to(_INTERNAL)), None)
    cls = type(exc)
    name = cls.__qualname__ if cls.__module__ == "builtins" else f"{cls.__module__}.{cls.__qualname__}"
    if own is None:
        return Raised(type=name, message=str(exc)[:300])
    file = Path(own.co_filename).resolve()
    with contextlib.suppress(ValueError):
        file = file.relative_to(Path.cwd().resolve())
    line = [line for code, line in frames if code is own][-1]
    return Raised(type=name, message=str(exc)[:300], file=file.as_posix(), line=line)


@dataclass(frozen=True)
class _PythonTaskConfig:
    """A Python task has no per-kind launch budget: no cap beyond the queue's own."""

    max_concurrent: int | None = None


class PythonTaskRunner:
    """Runs Python tasks (`Task.fn`) in-process, checking their declared input and
    output contracts; forwards every agent task to `inner` (`RetryingRunner(...)`).

    The queue's runner for a run that mixes Python tasks with agent tasks.
    Without `inner`, an agent task reaching it is a wiring mistake, and it says so.

    A Python task with `retries` (`PythonTaskPayload`) calls its function again after
    an exception of its `retry_on`. `on_failed_attempt` sees each attempt a fresh one
    follows (`Run.record_attempt` journals it); the last attempt is the task's result,
    which the queue records.

    `scopes` / `enrichers` wrap each attempt of a Python task as `AgentRunner`'s wrap each
    attempt of an agent task (`TaskScope`, `ResultEnricher`): the input check, the call and
    the output check. The function's exception is the attempt's result, so a scope exits
    without one.

    A pipeline that records or replays gives it its recorder or its replay (`recording`).
    """

    def __init__(
        self,
        inner: TaskRunner | None = None,
        *,
        adapter: TaskAdapter | None = None,
        run_dir: str | Path | None = None,
        cwd: str | Path | None = None,
        on_failed_attempt: Callable[[TaskResult], None] | None = None,
        scopes: Sequence[TaskScope] = (),
        enrichers: Sequence[ResultEnricher] = (),
        config: PipelineConfig | None = None,
    ) -> None:
        """`config`: the config file the run was started with, read by
        `contraagent.pipeline_table` in a Python task."""
        self._inner = inner
        self._scopes = tuple(scopes)
        self._enrichers = tuple(enrichers)
        self._config = config
        self._recorder: Recorder | None = None
        self._replay: Replay | None = None
        self._on_failed_attempt = on_failed_attempt
        self._adapter = adapter
        self._run_dir = Path(run_dir) if run_dir else None
        self._cwd = Path(cwd) if cwd else Path.cwd()
        self._defined: set[str] = set()
        #: Where a record that cannot be written is reported; the run that makes the runner sets it.
        self._report: failures.RecordFailed | None = None
        #: Whether the run ended a task's current life of notices in memory, by its key
        #: (`Run._notices_ended`); the run that makes the runner sets it.
        self._notices_ended: Callable[[str], bool] | None = None

    def config(self, task: Task) -> RunnerConfig:
        if task.fn is not None or self._inner is None:
            return _PythonTaskConfig()
        return self._inner.config(task)

    def deferral(self, task: Task) -> Deferral | None:
        """Why an agent task cannot launch now (`inner`'s). A Python task can, unless the run
        spent its run spend cap: then the queue starts no task, so that the run ends, and a
        resume with a higher cap runs what was deferred (`inner`'s `run_spent`)."""
        if task.fn is not None:
            spent = getattr(self._inner, "run_spent", None)
            return spent() if spent is not None else None
        ask = getattr(self._inner, "deferral", None)
        return ask(task) if ask is not None else None

    def cancel(self, task: Task) -> None:
        """Stop an agent task (`inner`'s `cancel`, when it has one); a Python task runs to its
        end: its function runs on a thread, which cannot be stopped. A run's queue closes the
        notices of a Python task it cancels (`Run.queue`), so its iteration of them
        (`contraagent.notices()`) ends."""
        ask = getattr(self._inner, "cancel", None) if task.fn is None else None
        if ask is not None:
            ask(task)

    def end_asked(self, task: Task, asked: TaskResult) -> TaskResult:
        """End the attempt of an agent task that stopped `asked` (`inner`'s `end_asked`, when it
        has one; else `cancelled`): a Python task asks no question."""
        ask = getattr(self._inner, "end_asked", None) if task.fn is None else None
        return ask(task, asked) if ask is not None else TaskResult.cancelled(task)

    def contracts(self, task: Task) -> tuple[list[Any], list[Any]]:
        """(outputs, inputs) declared for `task`, by the task and by the adapter."""
        payload = task.payload
        outs: list[Any] = list(getattr(payload, "output_contracts", ()) or ())
        ins: list[Any] = list(getattr(payload, "input_contracts", ()) or ())
        if self._adapter is not None:
            outs += list(self._adapter.output_contracts(task))
            ins += list(self._adapter.input_contracts(task))
        return outs, ins

    def run(self, task: Task) -> TaskResult:
        with failures.reported_to(self._report):
            if task.fn is None:
                if self._inner is None:
                    raise TypeError(f"{task.key}: an agent task, and no runner to launch it")
                return self._inner.run(task)
            self._record_definition(task)
            outs, ins = self.contracts(task)
            if self._run_dir is not None and (outs or ins):
                record_contracts(self._run_dir, task, outs, ins, self._cwd)
            return self._attempts(task, outs, ins)

    def _record_definition(self, task: Task) -> None:
        """`definitions/<kind>.json`, once per kind per run, as for agent tasks: what
        defines the kind (the function, its signature, docstring and source)."""
        definition = getattr(task.payload, "definition", None)
        if self._run_dir is None or not definition or task.kind in self._defined:
            return
        self._defined.add(task.kind)
        path = self._run_dir / layout.entry(layout.DEFINITIONS, layout.file_name(str(task.kind)))
        try:
            path.parent.mkdir(parents=True, exist_ok=True)
            write_document(path, json.dumps({"kind": task.kind, **definition}, default=str))
        except OSError as exc:  # a definition the monitor cannot show must not fail the task
            failures.reporter()(layout.DEFINITIONS, exc, str(task.kind), path)

    def _attempts(self, task: Task, outs: list[Any], ins: list[Any]) -> TaskResult:
        """Run an attempt, and another after an exception of the task's `retry_on`, up to
        `retries` more; the last attempt's result."""
        retries = getattr(task.payload, "retries", 0)
        retry_on = tuple(getattr(task.payload, "retry_on", ()))
        attempt = 0
        while True:
            task = replace(task, attempt=attempt)
            res, retry = self._attempt(task, outs, ins, retry_on)
            if not retry or attempt >= retries:
                return res
            if self._on_failed_attempt is not None:
                try:
                    self._on_failed_attempt(res)
                except Exception:  # a journal write must not fail the task
                    _logger.warning("[error] %s: on_failed_attempt raised; the attempt's result stands", task.key, exc_info=True)
            time.sleep(RetryingRunner.backoff(KindConfig.retry_backoff_base, attempt))
            attempt += 1

    def _attempt(self, task: Task, outs: list[Any], ins: list[Any], retry_on: tuple[type[Exception], ...]) -> tuple[TaskResult, bool]:
        """One attempt, as `AgentRunner.run` brackets one of an agent task: each enricher
        snapshots, every scope is entered in order, the attempt runs, the scopes exit in
        reverse, and each enricher enriches the result. A scope that raises fails the task
        the way it fails an agent task: the exception leaves `run`. With it, whether the
        attempt raised an exception of `retry_on`. Refused, as an agent's launch is, once a
        signal stops the run (`live_processes.launches_refused`)."""
        if live_processes.launches_refused():
            return TaskResult.launch_failed(task, live_processes.REFUSED), False
        snapshots = [(e, e.snapshot(task)) for e in self._enrichers]
        with contextlib.ExitStack() as stack:
            for scope in self._scopes:
                stack.enter_context(scope(task))
            res, retry = self._checked_call(task, outs, ins, retry_on)
        return enriched(snapshots, task, res), retry

    def _checked_call(self, task: Task, outs: list[Any], ins: list[Any], retry_on: tuple[type[Exception], ...]) -> tuple[TaskResult, bool]:
        """Check the inputs, call the function, check the outputs it wrote."""
        bad = [e for c in ins for e in check_input(c, self._cwd)]
        if bad:
            refused = TaskResult(
                task=task,
                ok=False,
                stop=STOP_INVALID_INPUT,
                reason=f"invalid input: {bad[0]}"[:240],
                rounds=0,
            )
            return refused, False
        before = {c.resolve(self._cwd): c.before(self._cwd) for c in outs}
        res, retry = self._call(task, outs, retry_on)
        if not res.ok or not outs:
            return res, retry  # the function itself failed; its own error is the story
        t0 = time.monotonic()
        errors: list[str] = []
        for c in outs:
            p = c.resolve(self._cwd)
            errors += c.check(self._cwd, before.get(p)).errors
        res = replace(res, wall_s=res.wall_s + time.monotonic() - t0, rounds=1)
        if errors:
            res = replace(res, ok=False, stop=STOP_INVALID_OUTPUT, reason="; ".join(errors)[:240], round_errors=(tuple(errors[:5]),))
        return res, retry

    def _call(self, task: Task, outs: list[Any], retry_on: tuple[type[Exception], ...]) -> tuple[TaskResult, bool]:
        """Call the function: its result, and whether it raised an exception of `retry_on`; a
        replay plays the call instead, when it can, and a recorder keeps it. An exception is the
        task's result, never a crash of the queue; a returned `Partial` is an ok result with
        stop `partial` and its `reason`. With a run directory, it is the current run of
        `contraagent.log`, `save` and `pipeline_table` while the function runs, on whichever thread the
        queue calls it, and the attempt is the task of `contraagent.emit` and `notices`, with a
        session of its own (`TaskContext`)."""
        assert task.fn is not None
        if self._recorder is not None:
            self._recorder.declare(outs)
        if self._replay is not None:
            played = self._replay.play_python(task, outs, self._cwd, self._run_dir)
            if played is not None:
                return played
        t0 = time.monotonic()
        reason = ""
        error: Exception | None = None
        how: Raised | None = None
        written = Written()
        payload = task.payload
        context = TaskContext(
            key=task.key,
            attempt=task.attempt,
            session=f"{task.attempt}.{secrets.token_hex(3)}",
            fingerprint=task.fingerprint,
            emits=getattr(payload, "emits", None),
            max_emitted=getattr(payload, "max_emitted", None),
            notices_ended=functools.partial(ended, task.key) if (ended := self._notices_ended) is not None else (lambda: False),
        )
        try:
            with (
                writing_into(self._run_dir.resolve(), self._config, task=context)
                if self._run_dir is not None
                else contextlib.nullcontext(),
                capturing() if self._recorder is not None else contextlib.nullcontext(written) as written,
            ):
                returned = task.fn()
            stop = STOP_COMPLETED
            if isinstance(returned, Partial):
                stop, reason = STOP_PARTIAL, " ".join(returned.reason.split())[:300]
        except InvalidInput as exc:  # an argument off its annotation, or an input file changed: no retry
            stop, reason = STOP_INVALID_INPUT, f"invalid input: {exc}"[:300]
        except Exception as exc:  # a Python task's failure is its result
            stop, error, how = STOP_ERROR, exc, raised(exc)
            reason = f"{type(exc).__name__}: {exc}"[:300]
        ok = stop in (STOP_COMPLETED, STOP_PARTIAL)
        refused = stop == STOP_INVALID_INPUT  # as for an input that fails its contract: no round
        result = TaskResult(
            task=task, ok=ok, stop=stop, wall_s=time.monotonic() - t0, reason=reason, rounds=0 if refused else None, raised=how
        )
        retry = error is not None and isinstance(error, retry_on)
        if self._recorder is not None:
            self._recorder.record_python(task, result, outs, retry, written)
        return result, retry


def recording(runner: PythonTaskRunner, recorder: Recorder | None, replay: Replay | None) -> PythonTaskRunner:
    """`runner`, with `recorder` (`Recorder.record_python`) keeping each call's recording
    and `replay` (`Replay.play_python`) playing a call from its recording in place of the
    function: what a pipeline that records or replays gives its Python task runner."""
    runner._recorder = recorder
    runner._replay = replay
    return runner
