"""`Pipeline`: run a flow function — the tasks it calls, in the order their outputs allow.

    pipeline = Pipeline("pipeline.toml")
    report = pipeline.run(docs, units=["alpha", "beta"])

A flow that does not wait (a plain `def`) builds the whole task graph before
anything runs. An async flow (an `async def` function, or a function that returns
its coroutine) is driven by a `FlowDriver` on the event loop: each `await` waits
for the tasks or flow calls it names, and the flow creates further tasks from
their outputs. Its reachable kinds (`reach.py`) are routed,
and probed by the preflight, before the first launch, with the kinds of its
first step; a kind its code does not reach (declared while the flow runs) is
routed when it is created, so a config problem raises at that task call. Its
code may reach two declarations of one kind (a default argument the caller
replaces): the first one reached is routed, the one whose tasks are created is
the kind's, and when its `config` or `requires` differ it is routed again as
its first task is created (`Graph.declare`).

Under it is the engine (`execution`, `routing`, `dispatch`): a `Run` directory
with its journal and lock, a `RoutingPlan` from the config file and each
task's declared defaults, an `AgentRunner` with failover and retry, and a
`WorkQueue`. Use those directly for anything this does not cover.

While a task runs, it and the flow cooperate through two logs of the run (`_Wiring`): the
rows the task emits (`runs.emitted`), which the queue's loop polls at each pass and gives
the flow driver, and the notices flow code sends it (`Pending.notify`, `runs.notices`). The
order in which each `Arrivals` of the flow code gives its items goes to a third, the arrivals
log (`runs.arrivals`), which a resume reads to give each `Arrivals` its record, and each cancel
of a task to a fourth, the cancels log (`runs.cancels`), before the queue is told.
`lean/Contraagent/Pipeline/Pipeline.lean` describes how the run joins the queue, the
driver, the graph, those logs and the journal; the `Run` begins and ends the lives of the
logs as the queue reports each task (`Run._on_event`).
"""

from __future__ import annotations

import copy
import functools
import inspect
import json
import os
import time
from collections.abc import Callable, Collection, Mapping, Sequence
from dataclasses import dataclass, field
from datetime import UTC, datetime
from pathlib import Path
from types import GeneratorType
from typing import Any

from pydantic import ValidationError

from contraagent._internal.backends import Backend, create_backend, known_agents
from contraagent._internal.contracts.input_file import checked_roots, missing_roots
from contraagent._internal.dispatch import steps
from contraagent._internal.dispatch.entry import run_sync
from contraagent._internal.dispatch.flow import (
    SECOND_RUN,
    FlowCall,
    FlowDriver,
    as_cancelled,
    driven_here,
    generator_flow_error,
    never_awaited,
)
from contraagent._internal.dispatch.interceptors import ResultEnricher, TaskScope
from contraagent._internal.dispatch.queue import WorkQueue, summary_counts
from contraagent._internal.dispatch.task import (
    STOP_CANCELLED,
    STOP_DEFERRED,
    STOP_DUPLICATE_KEY,
    STOP_INVALID_INPUT,
    STOP_PARTIAL,
    STOP_SKIPPED,
    Deferral,
    Task,
    TaskResult,
)
from contraagent._internal.errors import ContraagentError
from contraagent._internal.execution import teardown as _teardown
from contraagent._internal.execution.adapter import McpServers
from contraagent._internal.execution.changes import EXCLUDE
from contraagent._internal.execution.python_tasks import recording
from contraagent._internal.execution.recording import MAX_FILE_MB, UNDECLARED, Recorder, Replay, undeclared_warnings
from contraagent._internal.execution.resume_from import EarlierRun, resumed_from, take_records, untaken
from contraagent._internal.execution.run import (
    AsksAfter,
    EmittedCount,
    Run,
    asks_after,
    emitted_counts,
    named_life,
    resume_skip,
    skipped_asks,
    skipped_emitted,
)
from contraagent._internal.execution.runner import AgentRunner, RetryingRunner
from contraagent._internal.execution.services import Service, Services
from contraagent._internal.pipeline.adapter import SpecAdapter
from contraagent._internal.pipeline.check import CheckReport, check_flow
from contraagent._internal.pipeline.graph import Graph, called_as, unfilled
from contraagent._internal.pipeline.reach import reachable
from contraagent._internal.remote.confine import hello_row
from contraagent._internal.remote.refusals import start_messages
from contraagent._internal.remote.workers import Workers
from contraagent._internal.routing.config import PipelineConfig
from contraagent._internal.routing.plan import (
    Overrides,
    RoutingError,
    RoutingPlan,
    call_credential_problems,
    check_task_tables,
    notice_caps,
)
from contraagent._internal.routing.preflight import PreflightPolicy, PreflightStopped
from contraagent._internal.routing.quota import QuotaRule
from contraagent._internal.runs import arrivals, cancels, emitted, files, layout, notices, times
from contraagent._internal.runs.arrivals import ArrivalItem, ArrivalRow, DeadlineMark, DeadlineRow, NoticeMark, RecordedArrival
from contraagent._internal.runs.emitted import Emitted
from contraagent._internal.runs.names import check_portable, portable
from contraagent._internal.runs.spend import CostTotal, add_estimates, estimate_of
from contraagent._internal.runs.times import now_iso


@dataclass
class RunReport:
    """What a `Pipeline.run` did. The flow's `Pending` values read their outputs from it too.

    `run_id` and `run_dir`: the run and its directory. `results`: each task's final
    `TaskResult`, by key. `value`: what the flow returned, as it returned it: an async
    flow's return value, or, for a flow that does not wait, its return value, a task
    call's `Pending` included (its output is `value.output`); None when the flow raised.
    `flow_errors`: the top flow calls that raised after their first task was queued, or
    that were closed because they waited for what nothing would answer or because the run's
    grace window ended before they returned, and every flow
    call that raised an exception of flow code's own (a bug, `TooManyPasses`; not a task's
    `TaskFailed` or `TaskDeferred` passing through), the first to raise it, even when a
    parent caught it (`asyncio.gather(..., return_exceptions=True)`); `.raised_at` says
    where one stopped and `.raised_by` which failed task stopped it.

    The run keeps going past a failure: a failed task stops only the code that awaits its
    output, and the flow calls that await that code, from their `await` on. Every other
    flow call goes on, the tasks queued and running finish, and the run ends when no task
    is left and every flow call has ended. A resume then runs the failed tasks and what
    waits for them again.

    `summary` is the queue's (`wall_s`, `finished`, `ok`, `by_stop`, `by_kind`,
    `cancelled`, `deferred`), counted from what flow code got of each
    task, so a task whose cancel came as its attempt ended ok counts as cancelled, never as ok,
    plus the attempts this call journaled (`attempt_totals`: their cost, and apart
    from it the list-price estimate of their launches on flat-rate logins), what every launch of
    the run spent, the earlier invocations' and the runs it resumes from included, as its spend
    log counts it (`run_spent_usd`, a launch an earlier invocation's end cut counted at what it reserved),
    and the run spend cap (`max_run_spend_usd`, None for none), and
    `record_failures` when a record of the run could not be written, or an emitted rows log
    could not be read as the run looked for new rows: the count by file name, or by folder
    for a record kept one file per task or kind (`streams`, `inflight`, `emitted`;
    `Pipeline.run` says which records). A `partial` result is ok, so `ok` holds
    with one; `partial` lists them (`by_stop` counts them).

    A deferred task (stop `deferred`: its last attempt launched nothing and spent nothing; an
    attempt before it that failed and was retried may have) is not a failure: it is
    in `deferred`, never in `failed`; nor is a cancelled one (stop `cancelled`: flow code cancelled
    it, `Pending.cancel`, or it was called with `.options(cancel_unawaited=True)` and waited for by no
    flow call any longer), in `cancelled`: a cancel is the flow's own decision, and never succeeded.
    `ok` is True when no task failed and there is no flow
    error: no top flow call raised, and no flow call raised an exception of its own. A
    flow that catches `TaskDeferred` and returns is ok; a `TaskDeferred` the flow does not
    catch ends the flow without its value, so it is in `flow_errors` and the run is not ok.
    So a run whose flow cancelled tasks on purpose (the losers of a race, the probes a finding
    made needless) is ok; one whose flow awaits a cancelled task and lets the `TaskFailed` of
    the await pass out of its top flow call is not."""

    run_id: str
    run_dir: Path
    results: dict[str, TaskResult]
    summary: dict[str, Any] = field(default_factory=dict)
    #: What the flow returned, as it returned it: a `Pending` in it reads its task's checked
    #: output (`.output`).
    value: Any = None
    #: The flow errors: the top flow calls that raised after their first task was queued, or
    #: that were closed because they waited for what nothing would answer or because the
    #: run's grace window ended before they returned, and each flow call
    #: that raised an exception of flow code's own, caught by a parent or not; `.error` is
    #: the exception, `.raised_at` and `.raised_by` where and why it stopped (recorded in
    #: `flow_calls.jsonl` too).
    flow_errors: list[FlowCall] = field(default_factory=list)

    @property
    def ok(self) -> bool:
        """No task failed and there is no flow error (`flow_errors`); deferred and cancelled
        tasks do not count."""
        return not self.failed and not self.flow_errors

    @property
    def failed(self) -> list[TaskResult]:
        """The results that are not ok, but for the deferred and the cancelled ones."""
        return [r for r in self.results.values() if not r.ok and r.stop not in (STOP_DEFERRED, STOP_CANCELLED)]

    @property
    def deferred(self) -> list[TaskResult]:
        """The deferred tasks' results: their last attempt not launched, each with its `reason` and
        `cause` (a `DeferralCause`)."""
        return [r for r in self.results.values() if r.stop == STOP_DEFERRED]

    @property
    def cancelled(self) -> list[TaskResult]:
        """The cancelled tasks' results (stop `cancelled`, the cancel's reason as `reason`): flow code
        cancelled them (`Pending.cancel`), or they were called with `.options(cancel_unawaited=True)` and
        waited for by no flow call any longer (`unawaited`); not launched, or their launch stopped."""
        return [r for r in self.results.values() if r.stop == STOP_CANCELLED]

    @property
    def partial(self) -> list[TaskResult]:
        """The results with stop `partial`: ok, their outputs placeholders a resume makes again."""
        return [r for r in self.results.values() if r.stop == STOP_PARTIAL]


class _AsStarting:
    """The queue's runner: `runner`, but a task whose fingerprint is complete only when it
    starts is given as it starts by the graph (`Graph.starting`), and one whose outside
    state could not be worked out then is refused (`invalid_input`), which the queue journals
    as any result. Which tasks may not run at once is the graph's to say (`Graph.conflicts`)."""

    def __init__(self, graph: Graph, runner: Any) -> None:
        self._graph, self._runner = graph, runner

    def config(self, task: Task) -> Any:
        return self._runner.config(task)

    def deferral(self, task: Task) -> Deferral | None:
        return self._runner.deferral(task)

    def starting(self, task: Task) -> Task:
        return self._graph.starting(task)

    def conflicts(self, task: Task, other: Task) -> bool:
        return self._graph.conflicts(task, other)

    def cancel(self, task: Task) -> None:
        ask = getattr(self._runner, "cancel", None)
        if ask is not None:
            ask(task)

    def end_asked(self, task: Task, asked: TaskResult) -> TaskResult:
        ask = getattr(self._runner, "end_asked", None)
        return ask(task, asked) if ask is not None else TaskResult.cancelled(task)

    def run(self, task: Task) -> TaskResult:
        why = self._graph.refusal(task)
        if why:
            return TaskResult(task=task, ok=False, stop=STOP_INVALID_INPUT, reason=why[:300], rounds=0)
        return self._runner.run(task)


class _Wiring:
    """What `Pipeline.run_async` joins beside the queue's own callbacks, as
    `lean/Contraagent/Pipeline/Pipeline.lean` says, for the emitted rows and the notices of the
    run's tasks; the `Run` begins and ends their lives as the queue reports each task. It is the
    driver's run (`dispatch.flow.FlowRun`).

    * The poll (`poll`, at each pass of the queue's loop, before the driver settles): each new
      row and question of the current life of a task that the queue holds as running, or queued
      with an attempt that goes on once the answer it waits for came (`goesOn`), and whose life
      began in this invocation (`Run._lives`) goes to the driver, in the order of the log
      (`_feed`: rows up to each question's `Asked.after`, then the question;
      `FlowDriver._emitted`, `FlowDriver._asked`). A task that
      waits for its retry is not polled: its rows go to the driver once the retry runs, or with
      its result. Each log is kept by its place (`runs.emitted.EmittedLog`), so a pass reads only
      the rows appended since the one before.
    * The count (`rows_of`) a result gives the driver (`FlowDriver._follow_up`): of a task a
      resume skipped, the rows of the life its last journal row names (`skipped_emitted`); of a
      task whose life began in this invocation, the rows of its current life, which ended; else
      none, as of a task cancelled or deferred before it started.
    * The value of a row (`row_value`): the row, read from the task's log (the current life of a
      task that ran, the recorded life of one a resume skipped), as an instance of the model its
      kind emits.
    * The questions (`Pipeline.lean`'s `pollAsk`, `answer`, `closeAsked`): the poll gives the
      driver each question of the same lives that it did not take (`FlowDriver._asked`), and
      answers at once, with no value (`runs.notices.NO_READER`), one that no flow call reads. Where
      the questions a result counts came among its rows (`asks_of`) is taken of the life its rows
      are counted of, each question's `Asked.after`. The
      value of a question (`question_value`) is read as a row's is, under the model its kind asks
      with. Flow code's answer (`answer`, `Ask.answer`) is appended to the task's notices log
      (`runs.notices.send_answer`) before the driver notes the question answered: to the life
      that asked, when that life began in this invocation, goes on and holds the question
      (`live`), refused and recorded otherwise; the answer names the question by the life it was
      asked in (`question_life`) and its number. The append of an answer
      tells the queue (`WorkQueue.answered`), which wakes the task that waits for it; so does the
      `asked` end of a task whose answer the log already holds (`wake_answered`). After the driver
      settles, when the flow is quiescent and only a task may answer a flow call
      (`FlowDriver._waits_for_tasks`), no task runs, no retry is waited for, every queued task
      waits for an answer, or for a task it comes after, or is kept from beginning an attempt
      only by what the waiting tasks hold, or by the starvation guard for such a task, one of
      them for an answer (`WorkQueue._waits_for_answers`), and the poll gave the
      driver every row and question of each task that runs or waits (`polled_all`), the question
      each waiting task waits for is answered with no value (`runs.notices.NO_ANSWER`), in the
      order of the queue (`close_asked`). An answer with
      no value that cannot be written changes nothing: its task still waits, and a later close
      answers it.
    * A notice of flow code (`notify`, `Pending.notify`), with its id, a name or its position, under its kind's
      caps (`notice_caps`): the run keeps it, by its handle, its place among the notices flow code
      sent in the invocation, with its ticket (`runs.notices.Ticket`). While the queue reported no
      start and no end of its task in the invocation, or the run still holds a notice of the key
      whose append failed, the run holds it, with no ticket (`holds`); else it writes it
      (`runs.notices.notify`), its id taking effect in the current life of the task's log, or, of
      a task a resume skipped, in the life of its record (`_life_of`, journal `life`).
      A notice whose append fails raises to flow code, and the run keeps nothing of it. The run
      writes the notices it holds for a task in one append, in the order sent (`place`): as the
      queue reports its start (`started`), and as it reports its end or its deferral, after the
      log closed (`ended`), so that each is refused `ended`, or gets the ticket of the notice of
      its id in the life of the task's record. When that append fails, at a start the notices stay
      held, and every later notice of the key with them; at an end the run decides each in memory,
      alone, against the log as it is (`runs.notices.decide`). An invocation that ends before it writes
      them loses them, and flow code that runs again sends them again.
    * The outcome of a notice (`outcome_of`, `await` of a `SentNotice`) is that of its ticket in the
      rows of the task's notices log that the run read (`Pipeline.lean`'s `knownOutcome`): a
      hook of the task hands it in another process, so the run knows a handing once it reads the
      log. The run reads a key's log to its end (`read_notices`) as it writes the notices it holds,
      as it sends a notice, as a cancel closes the log of a running task, and at each poll, the
      log of each key with a notice whose outcome it does not know yet (`poll`); each read tells the
      driver of every outcome it knows (`FlowDriver._decided`).
    * An item an `Arrivals` gives while it does not follow its record (`arrival`,
      `Pipeline.lean`'s `withDriver`): its row is appended to the arrivals log, on disk, before
      the item reaches the flow code; once a row of an `Arrivals` cannot be written, no later row
      of it is (`arrivalsLost`). The mark of the attempt an item is of (`mark_of`,
      `Pipeline.lean`'s `markOf`). The driver is told of each task the queue starts
      (`FlowDriver._started`, `Pipeline.lean`'s `started`), after the run wrote the notices it
      held for it.

    * A cancel (`cancel`, `Pipeline.lean`'s `cancelTask`), flow code's (`Pending.cancel`) or the
      driver's of a `cancel_unawaited` task no flow call waits for any more (`runs.cancels.UNAWAITED`),
      of the cause the driver gives it by the rule of a resume (`runs.cancels.CAUSES`): late, and
      nothing, once the driver was given the task's result; else the run appends its row to the
      cancels log (`runs.cancels`), on disk, before the driver tells the queue, and none for a key
      whose cancel is in force: one the log records of this invocation, or of cause `flow` of an
      earlier one (`cancel_of`). A cancel of cause `redone`, which a flow call made after it had
      received a result that a resume redoes, holds in its invocation only. An append that fails leaves the
      log as it was and raises: nothing is cancelled. From the stop of the run (`stop`: a
      signal's teardown, or the end of the queue's run, before the driver ends its flow calls) to
      the end of the invocation, it records no cancel, so what the teardown stops is no cancel,
      and a resume runs it again. Flow code gets the cancel in force of a key, with its reason,
      in place of whatever the queue reported (`Pipeline.lean`'s `withCancel`): the driver keeps
      the queue's result and gives the cancel (`dispatch.flow.as_cancelled`), and the graph
      records the cancel (`with_cancel`), which `Pending.result` and the report read; the journal
      row records the attempt as it ended. A task the driver queues whose cancel is in force is
      cancelled as it is queued (`FlowDriver`), so it never starts.

    `last`: each key's last journal row as the invocation began, which the resume's skip reads
    (empty for a run that does not resume); `emitted_count` and `asks_after`: what the resume
    reads of the emitted rows logs (`emitted_counts`, `asks_after`); `cancelled`: the reason of
    each cancel in force as the invocation began, of cause `flow`, by key (`Run._cancel_reasons`)."""

    def __init__(
        self,
        run: Run,
        graph: Graph,
        config: PipelineConfig,
        last: Mapping[str, Mapping[str, Any]],
        emitted_count: EmittedCount,
        asks_after: AsksAfter,
        cancelled: Mapping[str, str],
        records: Mapping[tuple[str, int], Sequence[RecordedArrival]] | None = None,
        deadlines: Mapping[tuple[str, int], datetime] | None = None,
        run_deadline: datetime | None = None,
        grace_end: datetime | None = None,
        deadline_from: str = "invocation",
    ) -> None:
        self._run, self._graph, self._config = run, graph, config
        # The run's deadline in this invocation and the end of its grace window, by the wall clock;
        # None when it has no deadline.
        self._run_deadline, self._grace_end = run_deadline, grace_end
        #: How the deadlines are fixed (`[run] deadline_from`): on each invocation, no time box
        #: keeps the deadline an earlier invocation recorded.
        self.deadline_from = deadline_from
        # On a resume, the record of each `Arrivals` and the deadline of each time box of an
        # earlier invocation, by the id of its flow call and its number there, read once.
        self._records: Mapping[tuple[str, int], Sequence[RecordedArrival]] = records or {}
        self._deadline_times: Mapping[tuple[str, int], datetime] = deadlines if deadlines and deadline_from != "invocation" else {}
        # The reason of each cancel in force, by key: of cause `flow` as the invocation began, and
        # every one of this invocation; the keys of the first; whether the run stops.
        self._cancels: dict[str, str] = dict(cancelled)
        self._earlier = frozenset(cancelled)
        self._stopping = False
        #: The keys of the tasks an attempt of which the end of an earlier invocation cut, which a
        #: resume does not give from their record (`replays`).
        self.unfinished: Collection[str] = ()
        #: On a resume, the skip the queue will apply as it is given each task (`resume_skip`, with
        #: nothing noted of reruns), which `late` asks before the attach; None for a fresh run.
        self.skips: Callable[[Task], bool] | None = None
        self._last, self._emitted_count, self._asks_after = last, emitted_count, asks_after
        # The `Arrivals` a row of which could not be written, by flow call id and number.
        self._lost: set[tuple[str, int]] = set()
        self.driver: FlowDriver | None = None
        # By key whose life began in this invocation: how many of its rows the poll gave the driver,
        # and how many rows came before each question it gave (`Asked.after`).
        self._polled: dict[str, int] = {}
        self._after: dict[str, list[int]] = {}
        # The keys whose result the driver was given, and those a resume skipped (as the queue
        # reported the skip).
        self._finished: set[str] = set()
        self._skipped: set[str] = set()
        # Each key's rows as last read, by number (`_read`).
        self._rows: dict[str, Sequence[Emitted]] = {}
        # Each key's emitted rows log, read by its place: each read reads what was appended since.
        self._logs: dict[str, emitted.EmittedLog] = {}
        # The notices flow code sent in this invocation, by handle (`notify`); the keys whose start,
        # and those whose end or deferral, the queue reported; the rows of each key's notices log
        # as the run last read them (`read_notices`), parsed.
        self._notes: list[_Note] = []
        self._started: set[str] = set()
        self._ended: set[str] = set()
        self._known: dict[str, tuple[list[dict], notices.NoticeLog]] = {}
        self._queue: WorkQueue | None = None
        # The keys whose log the poll could not read at its last pass.
        self._unread: set[str] = set()

    def attach(self, driver: FlowDriver, queue: WorkQueue) -> None:
        """Attach `driver` to `queue` (`FlowDriver.attach`, `Pipeline.lean`'s `attach`): the queue
        takes the tasks flow code created so far, and of a task a resume skips the run writes the
        notices it held as the queue reports its end; then poll at each pass of the queue's loop,
        before the driver settles."""
        self._queue = queue
        driver.attach(queue)
        queue.between_passes = self._between_passes

    async def _between_passes(self) -> bool:
        assert self.driver is not None
        self.poll()
        running = await self.driver.settle()
        self.close_asked()
        return running

    def _log(self, key: str) -> emitted.EmittedLog:
        """The emitted rows log of `key`, kept: each pass reads only what was appended to it."""
        log = self._logs.get(key)
        if log is None:
            log = self._logs[key] = emitted.EmittedLog(emitted.path_of(self._run.dir, key))
        return log

    def _read(self, key: str) -> Sequence[Emitted]:
        """The rows of `key`'s life the flow is given, as the log holds them now: the life the
        last journal row names of a task a resume skipped, else the current life."""
        if key in self._skipped:
            row = self._last.get(key)
            life = named_life(row) if row is not None else None
            rows = self._log(key).rows_of(life) if life is not None else ()
        else:
            rows = self._log(key).told()
        self._rows[key] = rows
        return rows

    def _polled_keys(self) -> set[str]:
        """The keys of the tasks the poll reads: those the queue holds as running, and those it
        holds queued with an attempt that goes on once its answer came (`goesOn`)."""
        if self._queue is None:
            return set()
        return {task.key for task in self._queue._running.values()} | self._queue._going_on()

    def poll(self) -> None:
        """Give the driver each row of a task that runs, or whose attempt goes on once its answer
        came, that it was not given yet (`Pipeline.lean`'s `poll`); not of one that waits for its
        retry. A log that cannot be read now is said and counted once (`Run._record_failed`), and
        read again at the next pass. Then read the notices log of each key with a notice of flow
        code whose outcome the run does not know yet (`read_notices`)."""
        assert self.driver is not None
        running = self._polled_keys()
        for key in list(self._run._lives):
            if key in self._finished or key not in running:
                continue
            try:
                held, asked = len(self._read(key)), self._log(key).told_asks()
            except OSError as exc:
                if key not in self._unread:  # said once until it reads again
                    self._unread.add(key)
                    self._run._record_failed(layout.EMITTED, exc, key, self._log(key).path, done="read")
                continue
            self._unread.discard(key)
            self._feed(key, held, [question.after for question in asked])
        for key in self._undecided():
            self.read_notices(key)

    def _feed(self, key: str, held: int, after: Sequence[int]) -> None:
        """Give the driver the rows and questions of the current life of `key` it was not given
        yet, in the order of the log: of its `held` rows and its questions, each of which `after`
        rows came before (`Asked.after`), question `n` once `after[n]` rows were given, rows up to
        it before it (`Pipeline.lean`'s `poll`, `pollAsk`). Each question that no flow call reads is
        answered at once with no value (`runs.notices.NO_READER`)."""
        assert self.driver is not None
        rows = self._polled.get(key, 0)
        while True:
            number = self.driver._asks_taken_of(key)
            if number < len(after) and after[number] <= rows:
                if not self.poll_ask(key):  # the driver takes no question of a key it gave the result of
                    break
                self._after.setdefault(key, []).append(after[number])
            elif rows < held:
                self.driver._emitted(key)
                rows += 1
            else:
                break
        self._polled[key] = rows

    def poll_ask(self, key: str) -> bool:
        """Give the driver the next question of `key` (`Pipeline.lean`'s `pollAsk`), answered at
        once with no value when no flow call reads it. Whether the driver took it."""
        assert self.driver is not None
        number = self.driver._asks_taken_of(key)
        if self.driver._asked(key):
            self._send_mark(key, number, notices.NO_READER)
        return self.driver._asks_taken_of(key) > number

    def rows_of(self, result: TaskResult) -> int:
        """How many rows `result` counts (`Pipeline.lean`'s `resultOf`)."""
        key = result.task.key
        if result.stop == STOP_DUPLICATE_KEY:
            return 0
        self._finished.add(key)
        if result.stop == STOP_SKIPPED:
            self._skipped.add(key)
            return skipped_emitted(self._last, key, self._emitted_count)
        if key not in self._run._lives:
            return 0
        try:
            return len(self._read(key))
        except OSError:  # its rows are those the poll found
            return self._polled.get(key, 0)

    def asks_of(self, result: TaskResult) -> list[int]:
        """Where the questions `result` counts came among its rows (`Pipeline.lean`'s
        `resultOf`): for each, in order, how many rows came before it, of the life `rows_of`
        counts the rows of; called after `rows_of`, which notes the result."""
        assert self.driver is not None
        key = result.task.key
        if result.stop == STOP_DUPLICATE_KEY:
            return []
        if result.stop == STOP_SKIPPED:
            return skipped_asks(self._last, key, self._asks_after)
        life = self._run._lives.get(key)
        if life is None:
            return []
        try:
            return [question.after for question in self._log(key).asks_of(life)]
        except OSError:  # its questions are those the poll gave, where it gave them
            return list(self._after.get(key, ()))

    def question_value(self, key: str, number: int) -> Any:
        """The question of `number` of the task of `key`, as an instance of its kind's `asks`
        model, read from the JSON its log holds as JSON (`model_validate_json`), as `row_value`
        reads a row: of the life that began in this invocation, or of the recorded life of a task
        a resume skipped. ContraagentError when the log no longer holds it or it does not read
        under the model."""
        log = self._log(key)
        life = named_life(self._last.get(key) or {}) if key in self._skipped else self._run._lives.get(key)
        try:
            question = (log.asks_of(life) if life is not None else ())[number]
        except (OSError, IndexError) as exc:
            raise ContraagentError(f"{key}: question {number} cannot be read from {log.path.as_posix()}: {exc}") from exc
        model = self._graph.asks_model(key)
        if model is None:
            return question.question
        try:
            return model.model_validate_json(json.dumps(question.question, ensure_ascii=False))
        except ValidationError as exc:
            raise ContraagentError(f"{key}: question {number} does not read as {model.__name__}: {exc}") from exc

    def live(self, key: str, number: int) -> bool:
        """Whether question `number` of the task of `key` is one an answer reaches (`Pipeline.lean`'s
        `questionLive`): of the task's life that began in its emitted rows log in this invocation,
        which goes on and holds the question. An answer to any other is refused and recorded, as of a life that
        ended: of a task a resume skipped, or of a task that ended. OSError when the log cannot be
        read."""
        life = self._run._lives.get(key)
        if life is None:
            return False
        log = self._log(key)
        return not log.complete(life) and number < len(log.asks_of(life))

    def question_life(self, key: str) -> int:
        """The life of `key` whose questions the driver gives (`Pipeline.lean`'s `questionLife`):
        the one that began in its emitted rows log in this invocation; else, of a task a resume
        skipped, the one its last journal row names (`life`); else 0."""
        life = self._run._lives.get(key)
        if life is None:
            life = named_life(self._last.get(key) or {})
        return life if life is not None else 0

    def _send_answer(self, key: str, number: int, text: str) -> None:
        """Send the answer `text` to question `number` of the task of `key` (`Pipeline.lean`'s
        `sendAnswer`): to the task's notices log, naming the question by its life
        (`question_life`) and its number, refused and recorded when no life waits for it
        (`live`). Once it is appended, the queue is told (`WorkQueue.answered`, `wakeAnswered`),
        so a task that waits for it may run again. OSError when it cannot be written."""
        log = notices.path_of(self._run.dir, key)
        live = self.live(key, number) and not self._run._notices_ended(key)
        notices.send_answer(log, self.question_life(key), number, text, ended=not live)
        if live and self._queue is not None:
            self._queue.answered(key, number)

    def _send_mark(self, key: str, number: int, text: str) -> bool:
        """Send an answer with no value, `NO_READER` or `NO_ANSWER`. One that cannot be written
        the run says and counts, and nothing changes: a task that waits for it still waits, and a
        later close answers it. Whether it was written."""
        try:
            self._send_answer(key, number, text)
        except OSError as exc:
            self._run._record_failed(layout.NOTICES, exc, key, notices.path_of(self._run.dir, key))
            return False
        return True

    def wake_answered(self, key: str, number: int) -> None:
        """A run of the task of `key` ended with the stop `asked`, waiting for the answer to
        question `number` (`Pipeline.lean`'s `handle`): when the task's notices log holds that
        answer already, as flow code may have sent it while the run ended, the queue is told at
        once (`WorkQueue.answered`). A log that cannot be read is said and counted; the task then
        waits, and the run's close answers it."""
        if self._queue is None:
            return
        log = notices.path_of(self._run.dir, key)
        try:
            held = notices.read(log)
        except OSError as exc:
            self._run._record_failed(layout.NOTICES, exc, key, log, done="read")
            return
        if held.answer_of(self.question_life(key), number) is not None:
            self._queue.answered(key, number)

    def answer(self, key: str, number: int, value: Any) -> None:
        """Send flow code's answer `value` to question `number` of the task of `key` (`Ask.answer`,
        `Pipeline.lean`'s `answer`): its JSON, by alias as the agent is given its schema, appended
        to the task's notices log, on disk, before the driver notes the question answered. TypeError for a value that is not an instance of
        the kind's `answers` model; OSError when the log cannot be written (a full disk), and the
        question stays unanswered."""
        model = self._graph.answers_model(key)
        if model is None or not isinstance(value, model):
            name = model.__name__ if model is not None else "the model of its kind's answers= "
            raise TypeError(f"{key}: an answer to its questions is an instance of {name}, not {value!r}")
        self._send_answer(key, number, value.model_dump_json(by_alias=True))

    def polled_all(self) -> bool:
        """Whether the poll gave the driver every row and every question of each task that runs or
        whose attempt goes on (`_polled_keys`) whose life began in this invocation
        (`Pipeline.lean`'s `polledAll`), as the logs are now. A log that cannot be read is not
        known to be."""
        assert self.driver is not None
        for key in self._polled_keys():
            if key not in self._run._lives:
                continue
            try:
                rows, asked = len(self._log(key).told()), len(self._log(key).told_asks())
            except OSError:
                return False
            if rows != self._polled.get(key, 0) or asked > self.driver._asks_taken_of(key):
                return False
        return True

    def closes(self) -> bool:
        """Whether the run closes the questions the queued tasks wait for (`Pipeline.lean`'s
        `closes`): the flow is quiescent and only a task may answer a flow call
        (`FlowDriver._waits_for_tasks`), no task runs, no retry is waited for, only answers may let
        a queued task start (`WorkQueue._waits_for_answers`, which asks the queue's runner of
        caps, claims and conflicts), and the poll gave the driver every row and every question of
        each task that runs or waits (`polled_all`)."""
        assert self.driver is not None
        queue = self._queue
        if queue is None or queue._running or queue._retry_due() or not queue._waits_for_answers():
            return False
        return self.driver._waits_for_tasks() and self.polled_all()

    def close_asked(self) -> None:
        """Answer with no value the question each waiting task waits for (`Pipeline.lean`'s
        `closeAsked`), when nothing else will (`closes`), in the order of the queue: the driver
        notes it answered (`FlowDriver._closed`), and the answer (`runs.notices.NO_ANSWER`) is
        appended to the task's notices log, which wakes the task. One whose append fails changes
        nothing: its task still waits, and a later close answers it."""
        assert self.driver is not None
        if not self.closes() or self._queue is None:
            return
        for key, number in self._queue._awaited():
            if self._send_mark(key, number, notices.NO_ANSWER):
                self.driver._closed(key, number)

    def row_value(self, key: str, number: int) -> Any:
        """The row of `number` of the task of `key`, as an instance of its kind's model, read
        from the JSON its log holds as JSON (`model_validate_json`), as the `emit` tool checks an
        agent's row: a strict model takes a date from its JSON text, never from a Python string.
        ContraagentError when the log no longer holds it or it does not read under the model."""
        rows = self._rows.get(key)
        try:
            if rows is None or number >= len(rows):
                rows = self._read(key)
            row = rows[number]
        except (OSError, IndexError) as exc:
            where = self._log(key).path.as_posix()
            raise ContraagentError(f"{key}: row {number} of its emitted rows cannot be read from {where}: {exc}") from exc
        model = self._graph.emits_model(key)
        if model is None:
            return row.row
        try:
            return model.model_validate_json(json.dumps(row.row, ensure_ascii=False))
        except ValidationError as exc:
            raise ContraagentError(f"{key}: row {number} of its emitted rows does not read as {model.__name__}: {exc}") from exc

    def arrival(self, row: ArrivalRow) -> None:
        """Record an item an `Arrivals` gives while it does not follow its record, before the
        item reaches the flow code. A row that cannot be written the run says and counts
        (`record_failures`), and the item is given all the same; the run writes no later row of
        that `Arrivals` in the invocation, so the record a later resume reads gives, up to that
        place, the items this invocation gave."""
        if (row.call, row.arrivals) in self._lost:  # its record ends at the row that was lost
            return
        log = arrivals.path_of(self._run.dir)
        try:
            arrivals.append(log, row)
        except OSError as exc:
            self._lost.add((row.call, row.arrivals))
            self._run._record_failed(layout.ARRIVALS, exc, f"flow call {row.call}", log)

    def mark_of(self, item: ArrivalItem) -> str | int | NoticeMark | DeadlineMark | None:
        """What an item of an `Arrivals` is of (`Pipeline.lean`'s `markOf`): of an outcome, the
        ticket of its notice, its number in the task's notices log or the refusal it got as it was
        sent, none while the run holds it (`noticeMark`); of a deadline, its number (`DeadlineMark`); of a task a resume
        skipped, the `attempt_id` of its last journal row as the invocation began, for its result,
        and the life that row names, for its rows and its questions; of any other, the `attempt_id`
        of the journal row this invocation made of it (`Journal.attempt_of`), written or not, for
        its result; the life the run carried a row from, for a row it carried into the life that
        began in this invocation (`carried_of`); and the life of its emitted rows that began in
        this invocation, for its other rows and its questions. A row a carry copied is named by the
        life it was first emitted in (`runs.emitted.EmittedLog.first_life`), each copy followed back
        to the row it copied: so every invocation names a row by one life, the one that carried it,
        a later one that carries it again, and one that skips the task."""
        key = item.key
        if item.notice is not None:
            to = [note for note in self._notes if note.key == key]
            ticket = to[item.notice].ticket if item.notice < len(to) else None
            return NoticeMark(ticket) if ticket is not None else None
        if item.deadline is not None:
            return DeadlineMark(item.deadline[1])
        result = item.row is None and item.ask is None
        if key in self._skipped:
            last = self._last.get(key)
            if last is None:
                return None
            if result:
                return str(last.get("attempt_id") or "") or None
            life = named_life(last)
            return self._log(key).first_life(life, item.row) if life is not None and item.row is not None else life
        if result:
            return self._run.journal.attempt_of(key)
        carried = self._run._carried.get(key)
        if carried is not None and carried.source is not None and item.row is not None and item.row < carried.copied:
            return self._log(key).first_life(carried.source, item.row)
        return self._run._lives.get(key)

    def carried_of(self, key: str) -> int:
        """How many rows the run carried into the life of the emitted rows of `key` that began in
        this invocation (`Pipeline.lean`'s `carriedOf`): 0 when it carried none."""
        carried = self._run._carried.get(key)
        return carried.copied if carried is not None else 0

    def recorded(self, call: str, number: int) -> Sequence[RecordedArrival]:
        """The record of the `number`-th `Arrivals` of the flow call `call` that an earlier
        invocation wrote, read as the invocation began; empty when none."""
        return self._records.get((call, number), ())

    def deadline_time(self, call: str, number: int) -> datetime | None:
        """The deadline of the `number`-th time box of the flow call `call` that an earlier
        invocation recorded, read as the invocation began; None when none, and always when
        `deadline_from` fixes the deadlines on each invocation."""
        return self._deadline_times.get((call, number))

    def now(self) -> datetime:
        """The wall clock (`runs.times.now`)."""
        return times.now()

    def run_deadline(self) -> datetime | None:
        """The run's deadline in this invocation (`Pipeline.lean`'s `runDeadline`): `deadline_s` after
        the start `deadline_from` names; None for a run with no deadline."""
        return self._run_deadline

    def grace_end(self) -> datetime | None:
        """The end of the run's grace window in this invocation, which no shield box's deadline
        passes: `grace_s` after the later of the run's deadline and the invocation's start, as the
        queue holds it (`hard_stop_at`); None for a run with no deadline."""
        return self._grace_end

    def deadline(self, call: str, number: int, time: datetime) -> None:
        """Record the deadline of the `number`-th time box of the flow call `call`, which no
        earlier invocation kept (`FlowRun.deadline`, `Pipeline.lean`'s `deadline`): its row is
        appended to the deadlines log, on disk, before the box exists. `OSError` when it cannot
        be written: the log is as it was, and flow code gets the error and no box."""
        arrivals.append_deadline(arrivals.deadlines_path_of(self._run.dir), DeadlineRow(call, number, time))

    def notify(self, task: Task, text: str, id: notices.NoticeId) -> int:
        """Send `task` the notice of flow code `text` with the id `id` (`Pipeline.lean`'s `notify`):
        held while the run `holds` its key, else written (`runs.notices.notify`); its handle. Then
        the run reads the key's log (`read_notices`), so flow code knows at once an outcome the
        send decided. `OSError` when the notice cannot be written, said and counted
        (`Run._record_failed`): the run keeps nothing of it (`notifyFailed`). A step of the run
        (`steps`, `notify`)."""
        with steps.noted("notify", wiring=self, task=task, text=text, id=id) as note:
            note.answer = self._notify(task, text, id)
            return note.answer

    def _notify(self, task: Task, text: str, id: notices.NoticeId) -> int:
        """`notify`, within its step."""
        key = task.key
        if self.holds(key):
            self._notes.append(_Note(key, id, text))
        else:
            log = notices.path_of(self._run.dir, key)
            try:
                known = self._run._known_notices(key)
                ticket = notices.notify(log, [(id, text)], life=self._life_of(key), known=known, **self._caps(task))[0]
            except OSError as exc:
                self._run._record_failed(layout.NOTICES, exc, key, log)
                raise
            self._notes.append(_Note(key, id, text, ticket))
        self.read_notices(key)
        return len(self._notes) - 1

    def cancel(self, key: str, reason: str, cause: cancels.CancelCause) -> bool:
        """The run's record of the cancel of the task of `key` for `reason`, of `cause`
        (`FlowRun.cancel`, `Pipeline.lean`'s `cancelTask`): whether the queue is to be told. True for
        a key whose cancel is in force (`cancel_of`), with no row appended, whatever else holds, so
        the reply is the same in every invocation in which it holds; else False, and nothing
        recorded, when the cancel is late (`late`) or the run is stopping; else True once the
        cancel's row is on disk. `OSError` when it cannot be written: the log is as it was, and
        nothing is cancelled."""
        if key in self._cancels:
            return True
        if self.late(key):
            return False
        if self._stopping:
            return False
        cancels.append(cancels.path_of(self._run.dir), cancels.CancelRow(key, reason, cause))
        self._cancels[key] = reason
        return True

    def replays(self, task: Task) -> bool:
        """Whether a resume gives `task` from its record as cancelled (`Pipeline.lean`'s
        `cancelReplays`): the cancels log recorded its cancel as the invocation began, no attempt of
        it that the end of an earlier invocation cut came after its last journal row, and that row
        records an attempt that ended ok or `cancelled`, and of a kind that emits rows or asks
        questions names no life or one whose `ended` row its emitted rows log holds. (A life the log
        never began, of a task cancelled before it started, has no end: the task is queued again,
        and the cancel in force cancels it before it starts.) The queue skips such a task as it
        skips one that finished before (`resume_skip`), so it does not start and no row is
        journaled: the driver gets the result a resume gives a task it skips, the rows of the life
        the row names, in their order, and flow code gets the cancel with its recorded reason
        (`with_cancel`, `FlowDriver`)."""
        key = task.key
        row = self._last.get(key)
        if key not in self._earlier or key in self.unfinished or row is None:
            return False
        if not (row.get("ok") or row.get("stop") == STOP_CANCELLED):
            return False
        life = named_life(row)
        return life is None or not self._graph.emits(task) or self._emitted_count(key, life) is not None

    def late(self, key: str) -> bool:
        """Whether a cancel of the task of `key` is late (`cancel`, `Pipeline.lean`'s `late`): the
        driver was given its result, or will be as the queue is attached. Before the attach the
        driver holds the tasks flow code created, and holds each cancel for the queue until it
        attaches (`FlowDriver.attach`); the queue skips, as it is given them, the tasks a resume
        skips (`skips`, the rule the queue applies, asked of the task the graph made of the key),
        and the driver then holds their result (`Pipeline.lean`'s `skipsAtAttach`), so a cancel of
        such a task is late, and records nothing."""
        if key in self._finished:
            return True
        if self._queue is not None or self.skips is None:
            return False
        task = self._graph.task_of_key(key)
        return task is not None and not task.fingerprint_at_start and self.skips(task)

    def cancel_of(self, key: str) -> str | None:
        """The reason of the cancel in force of the task of `key` (`Pipeline.lean`'s `cancelOf`):
        one the cancels log records of this invocation, or of cause `flow` of an earlier one
        (`runs.cancels.kept`); None when it records none. A cancel of cause `redone` of an earlier
        invocation is none: the task runs again."""
        return self._cancels.get(key)

    def with_cancel(self, result: TaskResult) -> TaskResult:
        """The result flow code gets of a task that finished (`Pipeline.lean`'s `withCancel`): of a
        key whose cancel is in force (`cancel_of`), the cancel, `cancelled` with the recorded
        reason, whatever the queue reported; of any other key, `result`."""
        reason = self._cancels.get(result.task.key)
        return as_cancelled(result, reason) if reason is not None else result

    def stop(self) -> None:
        """The run begins to stop (`Pipeline.lean`'s `stop`): a signal's teardown, or the end of the
        queue's run. It records no cancel from now on to the end of the invocation. The first is a
        step of the run (`steps`, `stop`)."""
        if self._stopping:
            return
        with steps.noted("stop", wiring=self):
            self._stopping = True

    def holds(self, key: str) -> bool:
        """Whether the run holds a notice of flow code to the task of `key` rather than write it
        (`Pipeline.lean`'s `holds`): the queue reported no end of the task in this invocation, and
        no start, or the run holds a notice of the key still, whose append as the task started
        failed; so the run writes the notices of a key in the order flow code sent them."""
        if key in self._ended:
            return False
        return key not in self._started or any(note.key == key and note.ticket is None for note in self._notes)

    def _life_of(self, key: str) -> notices.LifeOf:
        """The life of the notices log of `key` in which the id of a notice of flow code takes
        effect (`Pipeline.lean`'s `noticeLife`): of a task a resume skipped whose log is closed,
        the life its last journal row as the invocation began names (`life`), whose result flow
        code gets, None for a row that names none; else the current life."""
        if key not in self._skipped:
            return notices.current_life
        row = self._last.get(key)
        recorded = named_life(row) if row is not None else None
        return lambda log: recorded if log.closed else log.life

    def _caps(self, task: Task) -> dict[str, int | None]:
        """The caps of the notices of flow code to `task` (`notice_caps`): its kind's."""
        spec = self._graph.spec_of(task.key)
        if spec is not None and spec.executor == "agent":
            count, length = notice_caps(self._config, spec.kind, spec.config, spec.base_kind)
        else:
            count, length = notice_caps(self._config, task.kind)
        return {"max_notices": count, "max_length": length}

    def started(self, task: Task) -> None:
        """The queue started `task` in this invocation: the run writes the notices it holds for it
        into the life its `queued` event began (`place`), then tells the driver
        (`FlowDriver._started`)."""
        assert self.driver is not None
        self._started.add(task.key)
        self.place(task, ended=False)
        self.driver._started(task.key)

    def ended(self, task: Task, stop: str) -> None:
        """The queue ended or deferred `task`, and its notices log closed: the run writes the
        notices it held for it (`place`), each refused `ended`, or, of a task a resume skipped
        (`stop` `skipped`), given the ticket of the notice of its id in the life of its record."""
        self._ended.add(task.key)
        if stop == STOP_SKIPPED:
            self._skipped.add(task.key)
        self.place(task, ended=True)

    def place(self, task: Task, *, ended: bool) -> None:
        """Write the notices the run holds for `task` into its notices log, in the order sent, as
        one append, and give each its ticket (`Pipeline.lean`'s `place`). When the append fails,
        said and counted: at a start the run holds them still; at an end (`ended`), when nothing
        can reach a session of the life, it decides each in memory against the log as it is
        (`_decided`). Then it reads the log (`read_notices`)."""
        key = task.key
        held = [note for note in self._notes if note.key == key and note.ticket is None]
        if held:
            log, life, caps = notices.path_of(self._run.dir, key), self._life_of(key), self._caps(task)
            sent = [(note.id, note.text) for note in held]
            tickets: list[notices.Ticket] | None
            try:
                tickets = notices.notify(log, sent, life=life, known=self._run._known_notices(key), **caps)
            except OSError as exc:
                self._run._record_failed(layout.NOTICES, exc, key, log)
                tickets = self._decided(key, sent, life, caps) if ended else None
            for note, ticket in zip(held, tickets or (), strict=False):
                note.ticket = ticket
        self.read_notices(key)

    def _decided(self, key: str, sent: list[notices.Note], life: notices.LifeOf, caps: dict[str, int | None]) -> list[notices.Ticket]:
        """The ticket of each notice of `sent` to the task of `key` whose append failed once its
        life ended (`Pipeline.lean`'s `decideAll`): decided as `runs.notices.notify` decides
        them, with nothing appended: in the order sent, each against the log as it is and the
        rows the ones before it would have appended, so of two notices with one id and two
        texts the second is refused `reused`."""
        return notices.decide(self._notice_rows(key), sent, life=life, **caps)[1]

    def _notice_rows(self, key: str) -> list[dict]:
        """The rows of the notices log of `key` as the run knows them (`Run._known_notices`); those
        the run last read when the log cannot be read."""
        try:
            return self._known_rows(key, files.read_rows(notices.path_of(self._run.dir, key)))
        except OSError:
            return self._known[key][0] if key in self._known else []

    def _known_rows(self, key: str, rows: list[dict]) -> list[dict]:
        """The rows of the file of the notices log of `key` as the run knows them: with the `closed`
        row of a life the run ended and could not write (`Run._known_notices`)."""
        known = self._run._known_notices(key)
        return known(rows) if known is not None else rows

    def read_notices(self, key: str) -> None:
        """Read the notices log of `key` to its end (`Pipeline.lean`'s `readNotices`), and tell the
        driver of every notice whose outcome the run knows then (`FlowDriver._decided`), each by its
        handle and by its task's key and place among the notices flow code sent the task. A log
        that cannot be read is read again later."""
        assert self.driver is not None
        try:
            rows = self._known_rows(key, files.read_rows(notices.path_of(self._run.dir, key)))
        except OSError:
            return
        self._known[key] = (rows, notices.parse(rows))
        handles: list[int] = []
        known: list[tuple[str, int]] = []
        places: dict[str, int] = {}
        for handle, note in enumerate(self._notes):
            place = places.get(note.key, 0)
            places[note.key] = place + 1
            if self.outcome_of(handle) is not None:
                handles.append(handle)
                known.append((note.key, place))
        self.driver._decided(handles, known)

    def outcome_of(self, handle: int) -> notices.Outcome | None:
        """The outcome of the notice of `handle` as the run knows it (`Pipeline.lean`'s
        `knownOutcome`): of its ticket in the rows of its key's log that the run read; None while
        the run holds the notice, and while those rows decide none."""
        note = self._notes[handle] if 0 <= handle < len(self._notes) else None
        if note is None or note.ticket is None:
            return None
        if isinstance(note.ticket, str):
            return note.ticket
        known = self._known.get(note.key)
        return known[1].outcome(note.ticket) if known is not None else None

    def _undecided(self) -> list[str]:
        """The keys of the notices of flow code the run wrote whose outcome it does not know yet,
        in the order sent: those whose log the poll reads."""
        keys = (note.key for handle, note in enumerate(self._notes) if note.ticket is not None and self.outcome_of(handle) is None)
        return list(dict.fromkeys(keys))


def _or_replayed(replays: Callable[[Task], bool], skip: Callable[[Task], bool]) -> Callable[[Task], bool]:
    """The queue's skip on a resume (`Pipeline.lean`'s `queueEnv`): a task the resume gives from its
    record as cancelled (`_Wiring.replays`), and one it skips as finished before (`resume_skip`),
    which is not asked of the first."""
    return lambda task: replays(task) or skip(task)


@dataclass
class _Note:
    """A notice flow code sent in this invocation, as the run keeps it for flow code to await
    (`Pipeline.lean`'s `FlowNotice`): its task's key, its id and its text, and its ticket, its
    number in the key's notices log or its refusal; None while the run holds it."""

    key: str
    id: notices.NoticeId
    text: str
    ticket: notices.Ticket | None = None


def attempt_totals(rows: list[dict[str, Any]]) -> dict[str, Any]:
    """Over journal rows: `attempts`, `cost_usd` (the costs reported, summed; None when no row
    reports a cost), `cost_unknown` (the launch rounds that reported no cost: with any,
    `cost_usd` is a lower bound), `list_price_usd` (the list-price estimates of launches on
    flat-rate logins, summed apart: no cost; None when no row holds one) and `corrections` (the
    resumes, rounds after the first, plus each objection of a stop hook: what `max_corrections`
    bounds)."""
    estimate: float | None = None
    for r in rows:
        estimate = add_estimates(estimate, estimate_of(r))
    return {
        "attempts": len(rows),
        **CostTotal.sum(CostTotal.read(r) for r in rows).fields(),
        "list_price_usd": estimate,
        "corrections": sum(max((r.get("rounds") or 1) - 1, 0) + len(r.get("hook_errors") or []) for r in rows),
    }


#: The keys of the run table that the run's `WorkQueue` takes as they are (`PipelineConfig.run_table`).
_QUEUE_KEYS = ("deadline_s", "grace_s", "slack_s", "overdue_s", "retry_wait_s", "throttle_s")


class Pipeline:
    """Runs flow functions: plain Python that calls `agent_task`s and `python_task`s."""

    def __init__(
        self,
        config: PipelineConfig | Mapping[str, Any] | str | Path | None = None,
        *,
        runs_dir: str | Path = "runs",
        backends: Mapping[str, Backend] | None = None,
        overrides: Overrides = Overrides(),
        cwd: str | Path | None = None,
        input_roots: Mapping[str, str | os.PathLike[str]] | None = None,
        env: Mapping[str, str] | None = None,
        progress: Callable[[str], None] | None = None,
        quota_rule: QuotaRule | None = None,
        scopes: Sequence[TaskScope] = (),
        enrichers: Sequence[ResultEnricher] = (),
        row_extras: Callable[[TaskResult], dict[str, Any]] | None = None,
        mcp_servers: McpServers | None = None,
        services: Mapping[str, Service] | None = None,
        stub: Any = None,
        record: str | Path | None = None,
        replay: str | Path | None = None,
        execute: Sequence[str] = (),
        record_missing: bool = False,
        record_max_file_mb: float | None = None,
        record_exclude: Sequence[str] = (),
    ) -> None:
        """`config`: the TOML file (`[run]`, `[defaults]`, `[tasks.<kind>]`,
        `[[defaults.fallbacks]]`, `[credentials.<name>]`), a `PipelineConfig`, or a mapping of the
        file's shape (`{"run": {"max_concurrent": 2}}`); None runs on each task's declared
        defaults. Its run table, `[run]`, holds the settings of the whole run
        (`PipelineConfig.run_table`): the tasks running at once, the passes of a `while` loop, the
        run spend cap, the run's deadline and how the queue orders for it, the claim capacities,
        the preflight and whether launches keep their transcripts. A malformed one is refused
        with every other problem of the config, as the run starts (`RoutingError`).
        `runs_dir`: where each run's directory (`<runs_dir>/<run_id>/`) is written.
        `backends`: coding agent name -> `Backend`; default, every registered one
        (`contraagent.testing.StubAgent().backends()` in a test).
        `overrides`: choices that outrank the config (agent, model, effort, credential).
        `cwd`: where the agents run (default: this process's directory).
        `input_roots`: the directories, by name, whose files a task is given as input files
        of an input root (`InputFile(path, root=name)`): the params and the fingerprint hold
        the name and the path relative to the directory, so the directory can move between a
        run and its resume or replay. A relative directory is under `cwd`. A name is lowercase
        letters, digits, `_` and `-`, starting with a letter, and not `out`, the run's own
        `out/` (ValueError); each directory must be one when a run starts (ValueError, before
        anything is written). `run.json` records them (`input_roots`), and every coding agent
        is allowed to read them.
        `env`: extra variables for every launch (a tool's own API key: a chosen
        credential removes every other secret-looking variable from the child).
        `progress`: a function given each progress line instead of the `logging` module.
        `quota_rule(credential, reading)`: a reason the credential rests now, or None, given its
        latest quota reading (`QuotaReading`), or the reason and when the rest ends
        (`(reason, datetime)`); beside the config's own caps
        (`max_five_hour_pct`, `max_seven_day_pct`). A resting credential is not launched
        on: its tasks take the next hop of their failover chain, or are deferred.
        `scopes`: context managers around each attempt of a task, agent or Python
        (`TaskScope`: entered before an agent task's first hop, exited after its last, a
        timeout included; around a Python task's call and its contract checks); `enrichers`
        see the task before and its result after (`ResultEnricher`, which may set
        `TaskResult.payload`, `.ok` and `.stop`). Both run once per attempt; one that cares
        about some tasks only tests `task.kind` or `task.executor`.
        `row_extras(result)` adds a domain's own columns to each journal row (`Run`): it is
        called once per attempt and returns a dict of columns, `{}` for none. A result carries no
        output, so a column made from a task's output reads the task's file under the run's
        `out/`. The monitor shows each column under its own name (`RunSummary.row_extras`).
        `mcp_servers(task, params, servers)`: the MCP servers an agent task's coding agent gets,
        built from the task, its params and its plugin's servers (`McpServers`); None keeps
        the plugin's. The user's and the project's MCP servers stay out either way.
        `stub`: a stub agent (`contraagent.testing.StubAgent`) makes each run a stub run: it
        plays every agent task, under every coding agent's name, and every Python task but
        the kinds it executes (`StubAgent(execute=)`), so no model is called and no
        function runs that was not named. The run id defaults to `<flow>-stub`, and
        `run.json` says `stub: true`. Flow code runs as in any run. Not with `backends`.
        `record`: a directory each task attempt's recording is written to
        (`<record>/<kind>/<key>.json` and its files; `contraagent docs testing` has the layout): its outputs,
        the files its `changes=` patterns saw change, its transcript and its result; for a
        Python task, how its call ended and its output.
        `replay`: a directory of recordings, played in place of every agent task's launch and
        every Python task's function, attempt by attempt; nothing is spent. A task with no
        recording ends `error`. A replay is a stub run (`run.json` `stub: true`, and `replay`,
        the directory); its run id defaults to `<flow>-replay`. Not with `record`, `stub`,
        `backends` or `preflight`.
        `execute`: with `replay`, the Python task kinds whose functions run instead of being
        played, by name or `fnmatch` pattern (`("*",)`: every one's, and only the agent tasks
        are played), as `StubAgent(execute=)` in a stub run.
        `record_missing`: with `replay`, a task with no recording launches on the coding agents
        (`backends`, default every registered one) through the config's routing, or runs its
        function, and its recording is written into the `replay` directory (which may be empty);
        the tasks with one are played. It can spend tokens, so the run is no stub run
        (`run.json` `stub: false`, `replay` the directory); each played attempt's journal row
        says `replayed`. With it, `backends` and `preflight` are allowed; `record` and `stub`
        are not.
        `record_max_file_mb`: with `record` or `record_missing`, the size in MB (MiB) above
        which a recorded output or changed file is kept by its SHA-256 and size only, and a
        warning names it (default 4); such a recording cannot be played. The run ends with
        one line on what it recorded (files, size, files kept by hash, tasks that cannot be
        replayed). A recording run also compares the working directory at its start and its
        end (but `.git`, `__pycache__`, the recordings, the run's own files and
        `record_exclude`): each path created, modified or deleted that no task's outputs or
        `changes=` cover is an undeclared change, written to `<recordings>/undeclared.json`
        and named in a warning, one line per path, but one line for a directory of the
        working directory's top level with more than 20.
        `record_exclude`: with `record` or `record_missing`, `Path.glob` patterns, relative to
        `cwd` as `changes=` patterns are, of what that comparison leaves out (`.venv`,
        `**/node_modules`); one that matches a directory leaves out everything under it, and
        the comparison does not enter it. A pattern cannot start with `!`: each one leaves
        paths out. A task's outputs and `changes=` are recorded all the same.

        `services`: the service each claim name stands for (`Service`: a function of the
        name that returns a context manager), by the name or an `fnmatch` pattern, as
        the run table's `claim_capacity` takes them. The first task that claims the name starts it, before
        its first attempt; every task that claims it shares it while it runs, as many at
        once as the name's claim capacity lets (`[run.claim_capacity]`); and it runs until the run ends, a run
        that raises or is interrupted included, in this process, not in a launch. A Python
        task restarts it with `contraagent.restart_service(name)`. A task reaches it by its address: an agent
        task in its environment (`CONTRAAGENT_SERVICE_<NAME>`, the name in capitals with each
        character but a letter or a digit turned into `_`: `db:alpha` gives
        `CONTRAAGENT_SERVICE_DB_ALPHA`; the call file does not name it, so the role or the
        instructions do, and for a service under a pattern the flow may pass the variable's
        name in the task's params), a Python task by `contraagent.service_address(name)`. A start that
        raises fails each task that claims the name, with stop `launch_failed` and the start's
        exception as the reason, for the rest of the run, or, with the run table's
        `service_cooloff_s`, until that many seconds have passed since it failed: the first task
        that claims the name after them tries the start again. Such a task gets its one retry of a
        `launch_failed` after `retry_wait_s`, so a cool-off shorter than that lets some retries
        find the service started again. A resume starts a service again for the tasks that run
        again; a task it skips starts nothing. `services.jsonl` records each start (the task that
        started it, its address, how long it took, or the exception) and each stop, with its
        cause (`run_end`, `interrupted` or `restart`); the monitor shows them (`Plan.services`). A
        stub run or a replay starts none for a task it plays: only a Python task whose function
        runs, or an agent task that launches a coding agent, holds its services, so a stub's
        reply finds no `CONTRAAGENT_SERVICE_<NAME>`. `contraagent check` and `contraagent run`
        know no service: a pipeline with services is checked and run from a program.
        `Pipeline.check` warns about a service no task of the run claims, and fails a task that
        claims two services whose names give one variable."""
        if config is None:
            config = PipelineConfig()
        elif isinstance(config, Mapping):
            config = PipelineConfig(dict(config))
        elif not isinstance(config, PipelineConfig):
            config = PipelineConfig.load(config)
        self.config = config
        # A malformed run table is reported by the routing plan, with the rest of the config.
        self._run: dict[str, Any] = config.run_table([])
        # A replay that records nothing launches nothing, so it probes no route.
        self._preflight: PreflightPolicy = "off" if replay is not None and not record_missing else self._run["preflight"]
        self.runs_dir: Path = Path(runs_dir)
        if stub is not None and backends is not None:
            raise TypeError("Pipeline: give stub= or backends=, not both (a stub run's coding agents are the stub's)")
        if record_max_file_mb is not None and record is None and not record_missing:
            raise TypeError("Pipeline: record_max_file_mb= caps a recording's files; give record= (or replay= with record_missing=True)")
        if record_max_file_mb is not None and not record_max_file_mb > 0:
            raise ValueError(f"Pipeline: record_max_file_mb={record_max_file_mb!r} is not a positive number of MB")
        self.record_max_file_mb: float = record_max_file_mb if record_max_file_mb is not None else MAX_FILE_MB
        if record_exclude and record is None and not record_missing:
            raise TypeError(
                "Pipeline: record_exclude= narrows a recording run's comparison; give record= (or replay= with record_missing=True)"
            )
        if isinstance(record_exclude, str):
            raise TypeError(f"Pipeline: record_exclude={record_exclude!r} is one string; give a list of patterns")
        if negated := [p for p in record_exclude if p.startswith(EXCLUDE)]:
            raise ValueError(
                f"Pipeline: record_exclude={negated!r}: a pattern there leaves paths out already; write it without {EXCLUDE!r}"
            )
        self.record_exclude: tuple[str, ...] = tuple(record_exclude)
        if record_missing and replay is None:
            raise TypeError("Pipeline: record_missing= fills in a replay's recordings; give replay= the recordings directory")
        if replay is not None:
            given = [name for name, value in (("record", record), ("stub", stub)) if value is not None]
            if not record_missing:  # with nothing to launch, a coding agent has no use
                given += ["backends"] if backends is not None else []
            if given:
                fills = " (record_missing records into the replay directory)" if record_missing else ""
                raise TypeError(f"Pipeline: replay= plays recordings in place of the coding agents; not with {', '.join(given)}={fills}")
        if execute and replay is None:
            where = "give it to the stub agent: StubAgent(execute=)" if stub is not None else "it names what a replay does not play"
            raise TypeError(f"Pipeline: execute= is for a replay ({where})")
        self.stub = stub
        self.record: Path | None = Path(record) if record is not None else None
        #: The recordings a replay plays (`execution.recording.Replay`); None when this is no replay.
        self.replay: Replay | None = Replay(replay, execute=execute, record_missing=record_missing) if replay is not None else None
        if stub is not None:
            backends = stub.backends()
        elif self.replay is not None and record_missing:
            real = dict(backends) if backends is not None else {n: create_backend(n) for n in known_agents()}
            backends = self.replay.backends(real=real)
        elif self.replay is not None:
            backends = self.replay.backends()
        self.backends: dict[str, Backend] = dict(backends) if backends is not None else {n: create_backend(n) for n in known_agents()}
        self.overrides = overrides
        self.cwd: Path = Path(cwd) if cwd else Path.cwd()
        #: The input roots by name, each directory absolute (`input_roots`).
        self.input_roots: dict[str, Path] = checked_roots(input_roots, self.cwd, "Pipeline")
        self.progress = progress
        self.env: dict[str, str] = dict(env or {})
        self.quota_rule = quota_rule
        self.scopes: tuple[TaskScope, ...] = tuple(scopes)
        self.enrichers: tuple[ResultEnricher, ...] = tuple(enrichers)
        self.row_extras = row_extras
        self.mcp_servers: McpServers | None = mcp_servers
        #: The service each claim name or pattern stands for (`Service`).
        self.services: dict[str, Service] = _checked_services(services)

    def check(self, flow: Callable[..., Any], /, *args: Any, **kwargs: Any) -> CheckReport:
        """Build the task graph `run` would, and check everything that needs no launch.

        * the flow: it builds; every task its call options' `after` names is a task of the run. An async flow is
          run to its first wait (every flow call it starts, up to the first `await` that
          waits for a task; no task's output is given), and an exception in any of them
          is reported, as is a coroutine that was never awaited (a call of an async def
          function with no `await`). A generator flow is refused: the error says how to
          write it as an async flow;
        * the kinds of the run: those of the tasks the flow created, and for an async
          flow also its reachable kinds (`contraagent docs concepts`, "reachable kind"),
          since it creates the rest as it runs. Two reachable declarations of one kind
          that differ (a default argument the caller replaces) are a warning, and the
          kind is checked as the first one found;
        * flow code: no call in the flow, or in code of flow code it calls, reads the clock, a
          file, the environment or randomness, waits for a time or starts a thread, unless a
          comment `# contraagent: allow <what>: <reason>` on its line allows it
          (`contraagent docs tasks`, "What flow code keeps to"): a resume may read it
          otherwise and so take another path. A call resolved to such a read is an error; a
          method of `pathlib.Path` matched by its name alone, on a value whose type the check
          cannot tell, and a read in code reached only by a method's name or by syntax, are
          warnings that say so (below, the calls it knows and the code it looks at);
        * each task created: its parameters fit its `params` model;
        * the output files: no two kinds, reachable ones included, whose `output_name`
          templates name one file;
        * each kind: an agent task's output schema has a JSON Schema and can be imported
          by the in-session hook (in a fresh interpreter, as the hook does); the model of
          the rows it emits (`emits`) the same, by contraagent's MCP server, on a launch
          with tools whose role, when it names its tools, names `mcp__contraagent__emit`;
          its command validators' programs are on PATH;
        * each plugin a task loads, its own and those of `skills_from`: `plugin lint`;
        * `mcp_servers`, called for each agent task created whose params are known (none
          waits for another task's output): it raises nothing and returns servers;
        * `outside_state`, called for each task created whose params are known, as a run
          calls it when the task starts: it raises nothing and returns a JSON value;
        * routing: the config against those kinds (budgets, efforts, failover chains,
          credentials and the traits tasks require; the credential each task created
          names in its call options, `.options(credential=)`; under a run spend cap, each kind's
          cost cap and coding agents that report a cost), the coding agents' programs on
          PATH, and each model against the list its coding agent keeps locally
          (`Backend.catalogue`, e.g. `omp models --json`);
        * billing: how each kind's routes are billed, metered or flat-rate, as a credential's
          table declares or as the coding agent tells from this host (shown on the kind's
          line), and a warning for a credential that a coding agent takes for a flat-rate login
          from what it found, `ambient` or a key, with no table that declares it: each of its
          launches records a cost of 0;
        * defaults: each kind whose task table gives no `max_turns` or `timeout_s`, so that it
          runs on the default (`CheckReport.defaults`), with how to give it its own.

        While the flow builds, `contraagent.pipeline_table` reads this pipeline's config
        as a run does; `contraagent.log` and `save` write into a temporary directory the
        check removes. Nothing is launched, no run directory is written and no token is spent. The one
        check left to a run is the preflight (`[run] preflight = "stop"`), which probes
        each route of the same kinds. The `CheckReport` holds every problem found.

        The check of flow code knows these calls of the standard library, by what they read:
        `clock`, `time.time`, `time.monotonic`, `time.perf_counter` and the other clocks of
        `time`, `time.localtime`, `time.gmtime`, `time.ctime`, `datetime.datetime.now`, `utcnow`
        and `today`, `datetime.date.today`; `file`, `open`, `io.open`, `os.open`, `os.listdir`,
        `os.scandir`, `os.walk`, `os.stat`, `os.lstat`, `os.access`, `os.readlink`, the tests,
        sizes and times of `os.path`, `glob.glob`, `glob.iglob`, and the methods of
        `pathlib.Path` that read (`read_text`, `read_bytes`, `open`, `exists`, `is_file`,
        `is_dir`, `iterdir`, `glob`, `rglob`, `stat`); `environment`, `os.environ`,
        `os.environb`, `os.getenv`, `os.getenvb`; `randomness`, the functions of `random`,
        `random.SystemRandom`, `secrets`, `os.urandom`, `os.getrandom`, `uuid.uuid1`,
        `uuid.uuid4`; `sleep`, `asyncio.sleep` (but `asyncio.sleep(0)`), `time.sleep`,
        `asyncio.wait_for` and `asyncio.timeout` (but with the timeout `None`), `asyncio.timeout_at`,
        `asyncio.wait` and `asyncio.as_completed` with a timeout, and an event loop's `call_later` and
        `call_at`; `thread`, `threading.Thread`, `threading.Timer`,
        `concurrent.futures.ThreadPoolExecutor` and `ProcessPoolExecutor`, `asyncio.to_thread`, and
        an event loop's `run_in_executor` and `call_soon_threadsafe`. A write is none of these: it
        gives the flow nothing to decide by.

        It looks at the code that runs when the flow runs, and follows a function only where
        that code calls it or names it as a value. From the flow and its arguments it follows
        each function the code names (a global, a name it imports, even inside a function, an
        attribute of a module, a value of its closure, a default argument, the function a
        decorator or a `functools.partial` wraps), and the code nested in each (lambdas,
        comprehensions, inner functions). A method is followed where the code calls it on a
        value whose class the check knows, and so is the method of the same name of each class
        the flow reaches that derives from that class; a call of a class follows its `__init__`,
        `__new__` and `__post_init__`, and `super().name` the base's. A method called on a value
        whose class the check cannot tell is followed by its name, in each class of flow code
        the flow reaches, and so are the special methods (`__enter__`, `__iter__`, ...) of a
        class whose values the code holds, which Python calls by syntax: a read found only that
        way is a warning that names the call or the method it was reached through, as it may be
        another class's that runs. A method of a class the flow only defines or stores, which
        no code calls, is not looked at, and an attribute (`h.review`) is never taken for a
        global or for an attribute of a module of the same name. It resolves each name as the
        code sees it when the check runs, so `from time import monotonic as now` is
        `time.monotonic`: a global, a builtin, a value of the closure, a name the function
        imports itself, or a local name, which holds what the code last bound to it in the
        order of its lines; a call of a `functools.partial` is a call of the function it wraps.
        It knows the class of a value that exists as the check runs, of a parameter whose
        annotation names one class (`path: Path`; string annotations and names an
        `if TYPE_CHECKING:` block imports evaluate; `Path | None` is a `Path`), of `self` and
        `cls` in a method of a class of flow code, of a field or class attribute a class
        annotates, of what a call of a class of flow code makes, and of the event loop
        `asyncio.get_running_loop()` gives, and resolves a method on that class. A read through
        contraagent's own types is none: an `InputFile` reads the content its hash pins. Of a
        value whose type it cannot tell (a computed value, an attribute no class annotates, an
        annotation of two classes or more), a call of one of the methods of `pathlib.Path` above
        is matched by the method's name alone, a warning. It does not look at code that runs as
        part of a task: a Python task's own function, a task's `outside_state` and
        `validators`, an inner function decorated with `@python_task`, a function or lambda
        given as `outside_state=`, and what only these call; nor at code of contraagent, of the
        standard library or of an installed package; at a function the flow takes from a value
        it computes; at a method a library calls on its own (a pydantic validator); at a name a
        module gives only through its `__getattr__`; or at what another library reads for the
        flow (`pandas.read_csv`).

        A comment on the line of a read, or on the comment lines right above it, allows it:
        `# contraagent: allow clock: the time goes only into a log line`. It names one or more
        of `clock`, `file`, `environment`, `randomness`, `sleep` and `thread`, separated by
        commas, and gives the reason after the colon; one with another name, or with no
        reason, allows nothing, and the check says why."""
        return check_flow(self, flow, args, kwargs)

    def run(
        self,
        flow: Callable[..., Any],
        /,
        *args: Any,
        run_id: str | None = None,
        resume: bool = False,
        resume_from: str | None = None,
        **kwargs: Any,
    ) -> RunReport:
        """Call `flow(*args, **kwargs)` and run the tasks it creates to the end.

        A flow that does not wait builds the whole task graph first. An async flow
        (an `async def` function, or a function that returns its coroutine) is driven:
        each `await` receives the outputs it waited for, and what it creates runs as it
        is created. An exception in a flow before its first task is queued is raised;
        after, it is recorded in `RunReport.flow_errors` (and `flow_calls.jsonl`) and
        the run goes on with the tasks already queued. A generator flow raises
        TypeError, which says how to write it as an async flow. A coroutine that was
        never awaited (a call of an async def function with no `await`) is logged as a
        warning.

        Every kind the flow's code reaches is routed, and probed by the preflight, before the
        first launch: a config problem refuses the run. A kind declared inside the flow's body
        is routed when its first task is created, and a config problem raises at that task call.
        A kind is one declaration: when the flow's code reaches two of one kind (a default
        argument that its caller replaces), the one whose tasks are created is the kind's, and
        creating tasks of two that differ (`AgentTask.differences`) raises ValueError at the
        second task call.

        Flow code runs on an event loop of contraagent's own, on the thread that schedules every
        task. That loop has no clock, no threads and no I/O, so an `await` that needs one of them
        raises TypeError at its line, which says what to write instead: `asyncio.sleep(5)`,
        `asyncio.wait_for(..., timeout=5)` and `asyncio.timeout(5)` need a clock;
        `asyncio.to_thread` and `run_in_executor` a thread; a socket, a subprocess and the async
        API of another library I/O. `asyncio.sleep(0)` and `asyncio.timeout(None)` work. A future
        of another event loop raises asyncio's RuntimeError, and `Pipeline.run` and
        `asyncio.run` raise inside a flow. A step of flow code between two `await`s that takes
        more than a second, of flow code's own time, is logged. When a flow call waits while no
        task is queued or running and every other flow call waits too, what it waits for can
        never come: the run closes it at once (`flow_calls.jsonl` `closed`), its error names the
        line where it waits, and a top flow call closed so is in `RunReport.flow_errors`. A task
        that waits for an answer is still queued, so no flow call is closed while it waits. A
        flow call that is cancelled (by a failure in its `asyncio.TaskGroup`, or as the run ends)
        is recorded `closed`; the tasks it created run to their end, but those called with
        `cancel_unawaited=True`.

        `run_id` defaults to the flow's name (`<flow>-stub` in a stub run), with each character a
        file name cannot hold on every operating system turned into `_` (`<lambda>` runs as
        `_lambda_`). A `run_id` given that is not such a name (`a:b`, `CON`, a trailing `.`) is
        refused with ValueError, on every system alike. A run id that already holds a run is
        refused (`RunExists`, before anything is written) unless `resume=True`, which runs the flow again from the
        start and skips every task whose key's last journal row is ok with the same
        fingerprint, reading its output from the run directory (a task declared
        `on_resume="run_again"` runs again, and so does a task whose last result was `partial`,
        with the tasks that wait for it, and a task whose output no longer reads under its
        output schema). A task whose attempt the end of an invocation cut runs again too, also
        when an earlier attempt finished it: its in-flight marker, which stays until an attempt
        of the task finishes and names its task even when it does not read, says so. A task that
        runs again although an earlier attempt finished it says why in its journal row's `rerun`
        (`contraagent docs concepts`, rerun and divergence). A resume gives the flow the results
        of the tasks it skips one at a time, in the order the journal recorded them, so flow
        code that depends on that order takes the path it took; a task that runs again finishes
        when it finishes, after them.

        `resume_from` names another run of the runs directory, which a new run id
        resumes from: it skips, by the same rule, every task that run finished, and runs
        the rest; it starts from a copy of that run's records (`contraagent docs
        concepts`, resumed from; `contraagent docs compatibility` lists each), its spend
        log among them, so one run spend cap covers the chain of runs, and each task it
        skips gets a journal row naming that run (`resumed_from`). The working directory
        is not copied, and the earlier run is only read. The other run may be of an
        earlier run format: the new run writes this release's, under whose names it
        copies the files of each task. A run that does not exist, that another process
        drives, or whose files of two tasks share one name in its run format, is refused
        (`EarlierRunError`), and so is `resume_from` with `resume=True` or with a
        replay, or naming `run_id` itself (ValueError).

        A record that only the monitor reads (the plan, a transcript, a running marker, ...)
        and that cannot be written is said in a warning line of the run's log and counted in
        `RunReport.summary["record_failures"]`; the run and its tasks go on. So is an emitted
        rows log that the run cannot read as it looks for new rows; it reads it again at its
        next pass. So is a row of the arrivals log (`contraagent.arrivals`) that cannot be
        written: the item is given all the same, the run writes no later row of that
        `Arrivals`, and the next resume follows the record up to that place and chooses anew
        from there. A journal row
        is different, since a resume reads the journal: the run goes on to its end, then
        raises `ContraagentError`, which names the journal and the first error, and leaves
        the run unfinished for a resume. A journal or a `run.json` that cannot be read, and
        a `run.json` that does not read, raise `ContraagentError` too, and are never taken
        for empty: before the run starts, nothing runs and neither is replaced. So does a spend
        log (`spend.jsonl`) that cannot be read, or to which a resume cannot append the charges
        of the launches that the end of an earlier invocation cut: no task runs, and the next
        resume charges them. A journal line that does not read is a warning line, and a resume
        runs again the task whose last row it was. A line cut short as it was written (a full
        disk, a killed process) costs that line only: a run ends the cut last line of each log
        before it reads it, and a line cut while it runs is ended by the next append.
        A task whose in-flight marker cannot be written does not start, nor does one whose life
        cannot begin in its emitted rows log: it ends with stop `launch_failed`, which the queue
        retries once by default. A launch round whose reservation of the run spend cap cannot be
        written does not launch: a first round ends its attempt with stop `launch_failed`, and a
        later round ends the launch on what the rounds before it gave. A charge that cannot be
        written is a warning line and a count in `record_failures`; a resume counts that round
        at what it reserved.

        On the main thread, SIGTERM and SIGINT (Ctrl-C) stop the run's agents while it
        runs, then end the process as they would have; the handlers in place before are
        put back when it returns. An agent of a process killed outright (SIGKILL) is
        stopped by a watchdog process: no agent outlives its run. A resume, and a run resumed
        from another, first stop the agents that the in-flight markers name and wait until none
        is left; a launch on a worker that lost its connection starts again only once that
        worker has stopped it.

        The run's tasks are scheduled on a new asyncio event loop, as `run_async` runs
        them. From a thread whose event loop is running (an `async def` function, a
        notebook), `run` raises RuntimeError: `await pipeline.run_async(...)` there instead.
        """
        return run_sync(
            lambda: self.run_async(flow, *args, run_id=run_id, resume=resume, resume_from=resume_from, **kwargs),
            called="Pipeline.run()",
            instead="await pipeline.run_async(...)",
        )

    async def run_async(
        self,
        flow: Callable[..., Any],
        /,
        *args: Any,
        run_id: str | None = None,
        resume: bool = False,
        resume_from: str | None = None,
        **kwargs: Any,
    ) -> RunReport:
        """Run the flow as `run` does, on the running event loop, and return the same
        `RunReport`: the parameters, the run directory and the signal handling are
        those of `run`. Use it from an `async def` function, where `run` raises.

        The flow's code and every callback run on the event loop's thread, the flow's code
        on an event loop of contraagent's own with no clock, no threads and no I/O
        (`Pipeline.run`); the agents
        and the Python tasks' functions run on threads of the run's own pool, so the
        event loop stays free while tasks run. One event loop runs one run at a time: a
        second `run_async` while one runs on the same event loop raises RuntimeError.
        """
        with steps.noted("invocation", pipeline=self):
            return await self._invocation(flow, args, kwargs, run_id=run_id, resume=resume, resume_from=resume_from)

    async def _invocation(
        self,
        flow: Callable[..., Any],
        args: tuple[Any, ...],
        kwargs: dict[str, Any],
        *,
        run_id: str | None,
        resume: bool,
        resume_from: str | None,
    ) -> RunReport:
        """`run_async`, within its step (`steps`, `invocation`)."""
        if driven_here():
            raise RuntimeError(f"Pipeline.run_async(): {SECOND_RUN}")
        if inspect.isgeneratorfunction(flow):
            raise generator_flow_error(_name(flow))
        suffix = "-stub" if self.stub is not None else "-replay" if self.replay is not None else ""
        run_id = run_id or f"{portable(_flow_name(flow))}{suffix}"
        if missing := missing_roots(self.input_roots):
            raise ValueError(f"Pipeline: {'; '.join(missing)}; an input root is a directory when the run starts")
        earlier = self._earlier(resume_from, run_id, resume)
        try:
            run = Run(
                run_id,
                self.runs_dir,
                fresh=not resume,
                progress=self.progress,
                cwd=self.cwd,
                row_extras=self.row_extras,
                config=self.config,
                resumed_from=earlier.info if earlier is not None else None,
                chain_started_at=earlier.chain_started_at if earlier is not None else None,
            )
        except BaseException:
            if earlier is not None:
                earlier.release()
            raise
        with run:
            if earlier is not None:
                # what a resume finds in its own run directory
                earlier.copy_into(run.dir, deadlines=self._run["deadline_from"] == "chain")
                run.journal.recount()  # the copied journal's rows come before the run's own
                run._unfinished = earlier.unfinished  # their copied markers stay as a resume's would
                run._open_spend()  # the copied spend log: what the runs it resumes from spent
                for line in earlier.warnings:
                    run.progress(line, warning=True)
            run.stop_on_signals()  # SIGTERM or Ctrl-C stops the agents too (on the main thread)
            run.update_info(flow=_name(flow))  # the runs of one flow: the monitor's forecast
            run_spend = run._cap_spend(self._run["max_run_spend_usd"])  # every launch of every invocation together
            services = Services(
                self.services,
                run.dir,
                progress=lambda line, warning: run.progress(line, warning=warning),
                plays=self._plays,
                cooloff_s=self._run["service_cooloff_s"],
                on_record_failed=run._record_failed,
            )
            run.on_teardown(services.interrupted)  # SIGTERM or Ctrl-C stops them too
            workers = Workers(
                self.config.workers() if self.config is not None else {},
                run.uid,
                run.note_remote,
                lambda name, connection, hello: run.note_worker(hello_row(name, connection, hello, now_iso())),
                run._note_lost,
                (self.runs_dir, *((self.config.path,) if self.config is not None and self.config.path else ())),
            )
            run.on_teardown(workers.close)  # SIGTERM or Ctrl-C ends their connections too
            if self.input_roots:
                run.update_info(input_roots={name: d.as_posix() for name, d in self.input_roots.items()})
            if self.stub is not None:
                run.update_info(stub=True)
            if self.replay is not None:
                run.update_info(stub=not self.replay.record_missing, replay=str(self.replay.directory.resolve()))
            run_dir = run.dir.resolve()  # call files and outputs are read from the agent's cwd
            graph = Graph(run_dir / layout.OUT, max_passes=self._run["max_passes"], cwd=self.cwd, input_roots=self.input_roots)
            graph.tail = run.estimator().tail
            graph.stub, graph.run_id = self.stub, run.run_id
            graph.credential_override = self.overrides.credential
            graph.task_tables = self.config.task_tables([])  # a malformed table: the routing plan says
            graph.default_table = self.config.defaults([])
            adapter = SpecAdapter(run.run_id, run_dir, self.cwd, mcp_servers=self.mcp_servers, input_roots=self.input_roots)
            recorder = None
            into = self.record or (self.replay.directory if self.replay is not None and self.replay.record_missing else None)
            if into is not None:
                recorder = Recorder(
                    into,
                    adapter.output_contracts,
                    cwd=self.cwd,
                    run_dir=run_dir,
                    run_id=run.run_id,
                    max_file_mb=self.record_max_file_mb,
                    progress=lambda line: run.progress(line, warning=True),
                    patterns=adapter.changes,
                    exclude=self.record_exclude,
                )
                recorder.start()  # before the flow runs: its own side effects count too

            # Whether the row of each time box, by its flow call's id and its number, says it expired.
            boxes_recorded: dict[tuple[str, int], bool] = {}

            def on_flow_call(event: str, call: FlowCall) -> None:
                if event == "create":  # its flow path is where its parent's code is now
                    graph.check_passes(graph.flow_call_created(call), f"flow call {call.id} ({call.function})", call.id)
                elif event == "start":  # on record: it did something the run shows
                    parent = call.parent.id if call.parent is not None else None
                    try:
                        run.record_flow_call(
                            "start", call.id, parent=parent, function=call.function, flow=graph.flow_path(call), started_at=call.started_at
                        )
                    except Exception as exc:  # the monitor's record only: the flow goes on
                        run._record_failed(layout.FLOW_CALLS, exc, f"flow call {call.id}")
                elif event == "time_box":  # its code entered a time box, or one of them caught a deferral
                    for box in call.time_boxes:
                        if boxes_recorded.get((call.id, box._number)) == box.expired:
                            continue
                        boxes_recorded[call.id, box._number] = box.expired
                        try:
                            run.record_flow_call("time_box", call.id, time_box=box)
                        except Exception as exc:  # the monitor's record only: the flow goes on
                            run._record_failed(layout.FLOW_CALLS, exc, f"flow call {call.id}")
                else:
                    graph.flow_call_ended(call)
                    if not call.recorded:
                        return
                    try:
                        run.record_flow_call(
                            "end",
                            call.id,
                            state=call.state,
                            error=call.error,
                            raised_at=call.raised_at,
                            raised_by=call.raised_by,
                            unawaited=call.unawaited,
                            ended_at=call.ended_at,
                        )
                    except Exception as exc:  # the monitor's record only: the flow goes on
                        run._record_failed(layout.FLOW_CALLS, exc, f"flow call {call.id}")

            # A resume gives the flow the results of the tasks it skips in the order the journal
            # recorded them, so the flow's code takes the path it took. Of the run it resumes from,
            # the tasks this one may take over, each with its last row there: as it starts, each
            # one; on a resume, each it neither ran nor took over yet.
            taken_from = earlier.run_id if earlier is not None else resumed_from(run.dir) if resume else ""
            taking = dict(earlier.last_rows) if earlier is not None else untaken(run.dir) if taken_from else {}

            def take_over(result: TaskResult) -> None:
                """Journal a task skipped as the run it resumes from finished it, with its records."""
                if result.stop != STOP_SKIPPED or (row := taking.pop(result.task.key, None)) is None:
                    return
                try:
                    take_records(self.runs_dir / taken_from, result.task.key, run_dir)
                except Exception as exc:  # the monitor's records only: the journal row is written still
                    run._record_failed(layout.CONTRACTS, exc, result.task.key)
                run.record_taken_over(result, row, taken_from)

            # Each key's last journal row as the invocation begins, which the resume's skip and the
            # count of a skipped task's rows read; the emitted rows logs of the run, the earlier
            # run's copied into it.
            last = earlier.last_rows if earlier is not None else run.journal.last_rows() if resume else {}
            counts = emitted_counts(run.dir)
            # The record of each `Arrivals` and the deadline of each time box of an earlier
            # invocation (the earlier run's, copied into this one), which a box takes again unless
            # `deadline_from` fixes the deadlines on each invocation.
            resumes = resume or earlier is not None
            # The start the run's deadline counts from (`deadline_from`), and the deadline then, by
            # the wall clock: the queue's and the run's box flow code takes (`contraagent.time_box()`).
            starts = {"invocation": run._started, "run": run._first_started, "chain": run._chain_started}
            counts_from = starts[self._run["deadline_from"]]
            deadline_s = self._run["deadline_s"]
            # The end of its grace window: `grace_s` after the later of the deadline and now, as
            # the queue made below holds it (`WorkQueue.hard_stop_at`).
            grace_end = max(counts_from + deadline_s, time.time()) + self._run["grace_s"] if deadline_s else None
            wiring = _Wiring(
                run,
                graph,
                self.config,
                last,
                counts,
                asks_after(run.dir),
                run._cancel_reasons(),
                records=run._arrival_records() if resumes else None,
                deadlines=run._deadline_times() if resumes and self._run["deadline_from"] != "invocation" else None,
                run_deadline=datetime.fromtimestamp(counts_from + deadline_s, tz=UTC) if deadline_s else None,
                grace_end=datetime.fromtimestamp(grace_end, tz=UTC) if grace_end is not None else None,
                deadline_from=self._run["deadline_from"],
            )
            driver = FlowDriver(
                waits_for=graph.waits_for,
                answer=graph.answer,
                on_flow_call=on_flow_call,
                holds=graph.holds,
                replay=earlier.places if earlier is not None else run.journal.places() if resume else None,
                on_give=take_over if taking else None,
            )._in_run(wiring)
            run._on_start = wiring.started
            run._on_end = wiring.ended
            run._on_closed = wiring.read_notices
            run._on_stop = wiring.stop
            run._cancel_of = wiring.cancel_of  # the journal row of a cancelled attempt holds its reason
            if resume or earlier is not None:  # what the queue will skip, which a cancel before the attach asks
                wiring.unfinished = earlier.unfinished if earlier is not None else run._unfinished
                peek = resume_skip(last, None, graph.output_reads, unfinished=wiring.unfinished, emitted_count=counts, emits=graph.emits)
                wiring.skips = lambda task: wiring.replays(task) or peek(task)
            run._on_asked = wiring.wake_answered
            wiring.driver = driver
            graph.driver = driver
            run.journal.filled_after = graph.filled_after
            run.journal.filled_file = graph.filled_file
            run.journal.output_file = graph.output_file
            run.journal.emits = graph.emits

            def follow_up(result: TaskResult) -> list[Task]:
                graph.record(wiring.with_cancel(result))  # the journal row is the attempt's; flow code gets the cancel
                return driver._follow_up(result, wiring.rows_of(result), wiring.asks_of(result))

            with graph.building(), driver.driving(), never_awaited() as forgotten:
                try:
                    value, driven = await _start(flow, args, kwargs, graph, driver, run)
                    if driven:  # route every kind its code can reach before the first launch
                        for spec in reachable(flow, *args, *kwargs.values()):
                            graph.reached(spec)
                    specs = graph.agent_specs()
                    if not driven:  # an async flow's kinds are known at its end (below)
                        _check_tables(self.config, specs, graph)
                    plan = RoutingPlan._build(
                        self.config,
                        list(specs),
                        self.backends,
                        self.overrides,
                        declared={kind: spec.config for kind, spec in specs.items()},
                        bases={kind: spec.base_kind for kind, spec in specs.items() if spec.base_kind},
                        requirements={kind: spec.requires for kind, spec in specs.items()},
                        light=[kind for kind, spec in specs.items() if spec.light],
                        all_kinds=False,
                        cwd=self.cwd,
                    )
                    # The task calls so far that name a credential or a working directory, refused
                    # before anything launches.
                    refused = [
                        f"{node.key}: {called_as(node.credential, node.cwd)}: {problem}"
                        for node in graph.nodes
                        if node.credential or node.cwd is not None
                        for problem in plan._call_problems(node.spec.kind, node.credential, node.cwd)
                    ]
                    refused += unfilled(graph.nodes, lambda kind: plan.configs[kind].confinement if kind in plan.configs else None)
                    if refused:
                        raise RoutingError(*refused)
                    # A kind with a confinement runs only on a worker that confines: the workers they name start now.
                    if confined := start_messages(plan, {kind: spec.changes for kind, spec in specs.items()}, self.cwd, workers.hello):
                        raise RoutingError(*confined)
                    try:
                        preflight = plan.preflight(self._preflight)
                    except PreflightStopped as exc:
                        run.update_info(preflight=exc.record.model_dump(mode="json"))
                        raise
                    run.update_info(preflight=preflight.model_dump(mode="json"))
                    plan.log()
                    rests = run.credential_rests(plan.credentials, self.quota_rule)
                    enrichers = list(self.enrichers)
                    if self.replay is not None:
                        self.replay.start(adapter.output_contracts, self.cwd)
                        enrichers.insert(0, self.replay)
                    if recorder is not None:  # last: it records the result the enrichers leave
                        enrichers.append(recorder)
                    # A pure replay plays each attempt's last launch: it walks no failover hop.
                    pure = self.replay is not None and not self.replay.record_missing
                    runner = run.agent_runner(
                        self.backends,
                        plan.configs,
                        routers=plan.routers if not pure else {},
                        credentials=plan.credentials,
                        adapter=adapter,
                        keep_transcripts=self._run["keep_transcripts"],
                        cwd=self.cwd,
                        input_roots=self.input_roots,
                        env=self.env,
                        rests=rests,
                        scopes=self.scopes,
                        enrichers=enrichers,
                        on_worker=workers.on,
                    )
                    graph.new_kind = lambda spec: self._route(spec, runner, workers)
                    adapter.kind_config = runner.config  # a call file's max_emitted is its kind's, as routed
                    run._max_emitted_of = lambda task: graph.max_emitted_of(task, runner.config)
                    graph.confinement_of = lambda kind: runner.configs[kind].confinement if kind in runner.configs else None
                    graph.check_credential = lambda kind, credential, cwd: call_credential_problems(
                        runner.configs[kind],
                        runner.routers.get(kind),
                        credential,
                        plan.credentials,
                        self.backends,
                        self.overrides,
                        cwd or self.cwd,
                    )
                    queue = run.queue(  # it journals the result of each task it ends
                        _AsStarting(
                            graph,
                            services.wrap(
                                recording(
                                    run.python_runner(
                                        RetryingRunner(runner, on_attempt=run.record_attempt),
                                        cwd=self.cwd,
                                        scopes=self.scopes,
                                        enrichers=self.enrichers,
                                    ),
                                    recorder,
                                    self.replay,
                                ),
                            ),
                        ),
                        follow_up=follow_up,
                        resume=resume,
                        skip=_or_replayed(
                            wiring.replays,
                            resume_skip(
                                last,
                                run.journal.reruns,
                                graph.output_reads,
                                warn=lambda line: run.progress(line, warning=True),
                                unfinished=wiring.unfinished,
                                emitted_count=counts,
                                emits=graph.emits,
                            ),
                        )
                        if resume or earlier is not None
                        else None,
                        max_concurrent=self._run["max_concurrent"],
                        started_at=counts_from,
                        **{key: self._run[key] for key in _QUEUE_KEYS},
                        claim_capacity=self._run["claim_capacity"] or None,
                    )
                    journaled = len(run.rows())
                    wiring.attach(driver, queue)  # the tasks created so far are queued
                    summary = await queue.run_async()
                finally:
                    wiring.stop()  # what the end of the run stops is no cancel
                    try:
                        _teardown.settle()  # a signal's teardown stops the services first, as `interrupted`
                        services.close()
                        workers.close()
                    finally:
                        await driver.finish()
            for line in forgotten:
                run.progress(f"[flow] {line}", warning=True)
            if driven:
                specs = graph.agent_specs()
                _check_tables(self.config, specs, graph)
                top = driver.calls.get("0")
                value = top.value if top is not None and top.state == "returned" else None
            # What flow code got of each task: the cancel, in place of an attempt that ended as it came.
            summary.update(summary_counts(r if r.stop == STOP_DUPLICATE_KEY else wiring.with_cancel(r) for r in queue.results))
            summary.update(attempt_totals(run.rows()[journaled:]))
            summary.update(run_spent_usd=round(run_spend.spent, 6), max_run_spend_usd=run_spend.cap)
            if failures := run._record_failures():
                summary["record_failures"] = failures
            if recorder is not None:
                for line in undeclared_warnings(recorder.finish(), (recorder.directory / UNDECLARED).as_posix()):
                    run.progress(line, warning=True)
                run.progress(recorder.summary())
            if (lost := run._journal_failure()) is not None:  # not finished: a resume runs those tasks again
                raise lost
            run.finish()
            return RunReport(
                run_id=run.run_id,
                run_dir=run.dir,
                results=dict(graph.results),
                summary=summary,
                value=value,
                flow_errors=driver.flow_errors(),
            )

    def _earlier(self, resume_from: str | None, run_id: str, resume: bool) -> EarlierRun | None:
        """The run `resume_from` names, read with its lock held (`EarlierRun`); None without one."""
        if resume_from is None:
            return None
        if resume:
            raise ValueError("Pipeline.run(): resume=True continues run_id itself, resume_from= starts it from another run: give one")
        if self.replay is not None:
            raise ValueError("Pipeline.run(): a replay plays its recordings; it does not resume from another run")
        if check_portable(resume_from, "run id") == run_id:
            raise ValueError(f"Pipeline.run(): run {run_id!r} cannot resume from itself: resume it with resume=True")
        return EarlierRun(self.runs_dir, resume_from)

    def _plays(self, task: Task) -> bool:
        """Whether this run plays `task` (a stub run, a replay): no function of its runs and
        no coding agent launches for it, so it holds no service."""
        if self.stub is not None:
            return task.fn is None or self.stub.plays(task.kind)
        return self.replay is not None and self.replay.plays_task(task)

    def _route(self, spec: Any, runner: AgentRunner, workers: Workers) -> None:
        """Route a kind while the run runs: one first created then, or one created by another
        declaration than the reachable one routed before the first launch. A config problem
        raises at its task call, and so does a confinement the run's start would refuse, beside
        the kinds routed before (`workers`: the run's, whose hellos say whether they confine)."""
        plan = RoutingPlan._build(
            self.config,
            [spec.kind],
            self.backends,
            self.overrides,
            declared={spec.kind: spec.config},
            bases={spec.kind: spec.base_kind} if spec.base_kind else {},
            requirements={spec.kind: spec.requires},
            light=[spec.kind] if spec.light else [],
            all_kinds=False,
            cwd=self.cwd,
        )
        routed = copy.copy(plan)  # the new kind, and those routed before: they may share a worker
        routed.configs = {**{kind: rc for kind, rc in runner.configs.items() if kind not in plan.configs}, **plan.configs}
        confined = start_messages(routed, {spec.kind: spec.changes}, self.cwd, workers.hello)
        if confined:
            raise RoutingError(*confined)
        plan.log()
        runner.configs = {**runner.configs, **plan.configs}
        if self.replay is None or self.replay.record_missing:
            runner.routers.update(plan.routers)


def _check_tables(config: PipelineConfig, specs: Mapping[str, Any], graph: Graph) -> None:
    """Log each `[tasks.<name>]` table that names no agent kind of the run (`check_task_tables`),
    one that names a Python task kind of the run as such."""
    python = {node.spec.kind for node in graph.nodes if node.spec.executor == "python"}
    check_task_tables(config.task_tables([]), specs, {kind: spec.base_kind for kind, spec in specs.items()}, python=python)


def _checked_services(services: Mapping[str, Service] | None) -> dict[str, Service]:
    """`Pipeline(services=)` checked: each key a claim name or pattern, each value callable."""
    out: dict[str, Service] = {}
    for name, service in (services or {}).items():
        if not isinstance(name, str) or not name.strip():
            raise ValueError(f"Pipeline(services=): {name!r} is not a claim name")
        if not callable(service):
            raise TypeError(
                f"Pipeline(services=) {name!r} = {service!r} is not a Service: give a function of the claim name "
                "that returns a context manager (a generator function decorated with contextlib.contextmanager)"
            )
        out[name] = service
    return out


def _name(flow: Callable[..., Any]) -> str:
    return f"{getattr(flow, '__module__', '')}.{getattr(flow, '__qualname__', repr(flow))}"


def _flow_name(flow: Callable[..., Any]) -> str:
    """A function's name; for a `functools.partial`, its function's; for another callable
    object, its class's."""
    while isinstance(flow, functools.partial):
        flow = flow.func
    return getattr(flow, "__name__", None) or type(flow).__name__


async def _start(
    flow: Callable[..., Any], args: tuple, kwargs: dict[str, Any], graph: Graph, driver: FlowDriver, run: Run
) -> tuple[Any, bool]:
    """Call the flow: (its value, whether it is driven). An async flow runs to its first
    wait (every flow call it starts, until each waits for a task).

    A flow that raises before a task is queued raises here: the static part of
    any flow, or the first step of an async flow that created no task."""
    function = _name(flow)
    try:
        value = flow(*args, **kwargs)
    except Exception as exc:
        run.record_flow_call("start", "0", function=function)
        run.record_flow_call("end", "0", state="raised", error=exc)
        raise
    if isinstance(value, GeneratorType):
        value.close()
        raise generator_flow_error(function)
    if not inspect.iscoroutine(value):
        run.record_flow_call("start", "0", function=function)
        run.record_flow_call("end", "0", state="returned", unawaited=driver.unawaited(value))
        return value, False
    top = driver.start(value)
    await driver.settle()
    if top.state == "raised" and not graph.nodes and top.error is not None:
        raise top.error
    return None, True
