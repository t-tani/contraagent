"""`FlowDriver`: runs async flows over a `WorkQueue`, one flow call per asyncio Task of flow code.

A flow that waits for outputs is an `async def` function (an async flow). It waits
with `await`; at this level it waits for a `Task` through `driver.wait`:

    async def flow():
        res = await driver.wait(Task("survey", unit="a"))      # one task: its answer
        found = await asyncio.gather(*[driver.wait(Task("scan", unit=u)) for u in units])
        merged = await asyncio.gather(*[per_unit(u) for u in units])  # flow calls, concurrently
        rest = await helper(res)                                  # the same flow call
        async with time_box(600):                                 # tasks created here: a deadline of their own
            part = await per_unit(u)

Flow code runs on an event loop of the driver's own, its `FlowLoop` (`flowloop.py`):
a queue of ready callbacks with no clock, no threads and no I/O. A flow call is one
asyncio Task on it: the top flow passed to `start()` (ids `"0"`, `"1"`, ... in start
order), or a Task created while a flow call's code runs (`asyncio.gather`,
`asyncio.create_task`, `asyncio.TaskGroup.create_task`), whose id is
`"<parent>.<n>"`, numbered from 1 in creation order within the parent. Every Task
takes a number, the one asyncio makes around a task call that `gather` is given too
(`ensure_future` wraps an awaitable that is no coroutine in one); since the flow loop
runs its callbacks in the order they come, the same flow code gives the same ids in
every run, whatever order its tasks finish in. `await helper()` runs in the same flow
call. The flow call whose code runs is a context variable (`current`).

A flow call is on record only once it does something a run shows: it creates a task
(`add`, a task call), a flow call or an `Arrivals`, or it ends with an error of its own (one that is
not what `answer` raised at an await of a task, passing through unchanged: that task's
own record says it) or the error the driver closed it with; a top flow call is on
record from its start. So a Task that only awaits a task already created
(asyncio's around `gather(task_call)`, or a helper that awaits its parent's task call)
and ends otherwise leaves no record, and the ids on record may skip numbers. Each flow
call is reported through `on_flow_call(event, call)`: `"create"` when its Task is
created, `"start"` when it is put on record (its `started_at` is still its creation),
`"time_box"` when its code enters a time box, and `"end"` when it ends (`call.recorded`
says whether it is on record). Its `state` is
`running` until it `returned`, `raised` or was `closed` (cancelled). Its frontier
reaches the flow call that awaits it when it ends, on record or not.

Why every Task counts: `asyncio.ensure_future`, which `gather` calls on each item,
wraps an awaitable that is neither a future nor a coroutine (a task call) in a Task of
a coroutine of asyncio's own. Telling that Task from a flow call's would take asyncio's
internal names or a look at frames, and making a task call pass for a coroutine or a
future would make it claim a protocol it does not keep. So the driver tells no Task
apart: the numbers stay deterministic, and the record shows what a flow call did.
`wait()` returns a coroutine that keeps the protocol (`send`, `throw`, `close`), used
once, so `gather` hands it to the loop as any coroutine.

Flow code runs only when the driver drains the flow loop (`settle`, `finish`): from a
plain callback of the event loop that `driving()` runs on, never inside one of its Task
steps, or on a thread where no event loop runs (`settle_here`, `finish_here`, for
`contraagent check`). When the drain ends, no callback is ready: every flow call waits
for a task's result, which only the driver gives, or for a flow call that waits in
turn. That is the flows' quiescence, exact by construction. `follow_up` only keeps a
result, and `emitted` a row. The drain gives the kept results to the flow code one at a
time, in the order they came, and after each one lets the flow calls run until every
one waits again. So the steps of the flow calls run in the order the results are given,
whatever thread or callback of the event loop ran meanwhile, and every step follows
from one result; the same holds of rows, which the drain gives before results. On
a resume (`replay`), the results of skipped tasks are given before the results of tasks
that ran, and of those that have come, the one the journal of the run's earlier attempts
recorded first is given first. A task that runs again on the resume finishes in its own
time, so flow code that decides by the order its tasks finish in (`as_completed`, a list
it appends to as each await returns) may take another path on a resume; it decides
through an `Arrivals` instead, whose order the run records and a resume gives again while
the items come from tasks it skips. A
clock, a thread or I/O that flow code asks the flow loop for raises TypeError at its
`await`; a future of another event loop raises asyncio's RuntimeError there.

The event loop of `driving()` keeps nothing of the driver: no task factory. One driver
drives the flows of one event loop at a time: a second raises RuntimeError.

What a wait means is set by callbacks, so a typed layer plugs in without changing
the driver:

* `waits_for(item) -> Task`: the task `wait(item)` waits for. Default: the item
  itself, which must be a `Task`.
* `answer(item, result) -> value`: what `await wait(item)` gives for a finished task;
  an exception it raises is raised at the `await`. Default: the `TaskResult` itself.
  `result_or_raise` raises `TaskFailed` / `TaskDeferred` instead of answering a result
  that is not ok.
* `on_flow_call(event, call)`: a flow call started or ended. An exception it raises
  at a child's start fails the child before its code runs: the child ends `raised`
  with it, and the parent receives it where it awaits the child.
* `holds(value) -> keys`: the keys of the tasks whose results `value`, what a flow call
  returned, holds (a typed layer's references to tasks). Default: none.

What the driver needs of the run it drives the flow code in is one `FlowRun`, given by
`_in_run`: the values of rows and questions, the answers, notices and cancels it sends, and
its records of arrivals and deadlines, with the wall clock. A driver used without a run has
`NoRun`. The run tells the driver what its tasks did through the driver's private methods
(`_started`, `_emitted`, `_asked`, `_closed`, `_decided`, `_follow_up`).

Rules:

* A task reaches the queue when it is created (`add`) or first waited for (`wait`),
  whether or not anything awaits it.
* `done[key]` holds every result the driver has seen: a task whose key is done is
  answered at once, without queueing it again; tasks with the same key wait for one
  result. Each `await` waits on a future of its own, so cancelling one flow call that
  waits for a key leaves the others waiting for it.
* A deferred task (`TaskResult.stop == "deferred"`) is answered like any other result,
  past the run's grace window too: the result closes no flow call, and the flow code that
  waits for it decides what follows (`answer` makes the exception it receives).
* The tasks a flow call created run to their end, as a task nothing awaits does, but a
  `Task.cancel_unawaited` one: once the flow call that created it returned or was closed
  (`_LETS_GO`), and no flow call waits for it (each `await` waits on a future of its own, which
  the end of its flow call ends, and no `EmittedRows` of it is open), the driver cancels it
  (`WorkQueue.cancel`; before `attach`, as it attaches), for the reason `unawaited`
  (`runs.cancels.UNAWAITED`). It decides so as a flow call that created the task or waited for it
  returns or is closed. A flow call that raises cancels nothing it created: its error may be one
  of flow code that a resume, the code mended, goes past, and that resume then uses the results
  of those tasks.
* The cause of a cancel (`runs.cancels.CAUSES`) follows one rule of a resume: it is `redone`
  when the flow call that made the cancel had received a result that a resume redoes (its
  causal past, `received`; `_cause`), else `flow`. A resume redoes a deferred, failed or partial
  result, the result of a task declared `on_resume="run_again"` and a cancel of cause `redone`
  (`_redone`). The flow call that makes a cancel of flow code's (`cancel(key, reason)`, what
  `Pending.cancel` calls) is the one whose code calls it; the flow calls that make an
  `unawaited` cancel are those that created the task or waited for it. So a time box that
  deferred a task, or a task that failed, and a cancel that followed in the flow call that got the
  exception, or in the flow calls an `asyncio.TaskGroup` then closed, make cancels of cause
  `redone`. Such a cancel holds in its invocation only, and a resume runs the task again: what led
  to it may not come again. A cancel of cause `flow` holds in every later invocation
  (`_cancel_kept(key)`).
* Every cancel goes through
  `FlowRun.cancel(key, reason, cause)`, the run's record of it, before the queue is told; one it
  does not record (late, or the run stops) tells the queue nothing. A task whose cancel the run
  holds in force (`FlowRun.cancel_of(key)`) is cancelled in the call that queues it, before the
  queue's next pass, so it never starts.
  The driver keeps the result the queue gave of such a task, and flow code that waits for it
  gets the cancel in its place (`as_cancelled`), with the recorded reason.
* A task may emit rows while it runs, each final once emitted (**emitted rows**). The
  queue's poll gives the driver each new row of a running task (`_emitted(key)`), and a
  result counts the rows its task's life emitted in all (`_follow_up(result, emitted=n)`;
  for a task skipped on a resume, those its recorded life had). Flow code reads a task's
  rows through an `EmittedRows` (`iterate(item)`, what `Pending.emitted()` returns), which
  queues the task as a wait does: `async for row in rows` gives each row once, in the
  order the task emitted them, from the first, whatever another `EmittedRows` read, and
  ends once the task's result is given, whatever the task ended with. The driver gives
  rows as it gives results, one at a time and letting the flow calls run after each: a
  row that came before any result, and a result only after every row it counts, so the
  rows of a task skipped on a resume come right before its result, in the order of
  `replay`. A row reaches the flow call that reads it as its task's result would (its
  frontier, what it received). The driver decides only how many rows there are and in
  which order they come; the value of each is `FlowRun.row_value(key, number)`, the row's
  number by default. An `EmittedRows` is read in the flow call that created it: each
  flow call that reads a task's rows makes its own (RuntimeError in another).
* Closing an `EmittedRows` before its end (`await rows.aclose()`, or the end of
  `async with rows:`) tells the driver that its flow call stopped reading: a
  `Task.cancel_unawaited` task that a flow call created and whose result was not given is
  cancelled when no flow call waits for it any more (no await of it goes on and no other
  `EmittedRows` of it is open), whether or not the flow call that created it ended.
  One left open (a `break` out of `async for`) closes as its flow call ends, which cancels
  nothing by itself: the end of the flow call cancels such a task, when it returned or was
  closed.
* Flow code reads the items of several sources in the order they arrive through an
  `Arrivals` (`arrivals(*sources)`, `contraagent.arrivals`): a source is an `EmittedRows`, which
  the `Arrivals` reads in its place (an item is a row), or what a wait waits for (its item is
  the task's result). The driver records every row and result it gives the flow code, in the
  order it gives them (`gave`), and an `Arrivals` takes that order as the order its items
  arrive. As it is created, it is given the record of the order in which the `Arrivals` of the
  same flow call and number gave its items in an earlier invocation (`FlowRun.recorded`, by the flow
  call's id and the `Arrivals`'s number among those the flow call created, from 0), each item
  with the mark of the attempt it is of. It follows the record while the item the record names at
  its place is available from it: given to the flow code, of a task whose result is a skipped
  one, and of the attempt the record marks (`FlowRun.mark_of`), so that its content is what the record's
  invocation gave; or a row the run carried (`FlowRun.carried_of`) from the life the record marks, a copy
  of the row of that number of that life; it waits for that item while its task may still give
  it so. It stops following the record at an item that is not the next of one of its sources, or
  that can no longer be available from the record: a row the run carried, once it or its task's
  result was given otherwise; any other, once its task started in this invocation (`_started`), or
  its result was given otherwise. From then on, and past the record's end, it gives the first item
  the driver gave that it did not give, each recorded at its place (`FlowRun.arrival`) before it
  reaches the flow code. A give of an item wakes each `Arrivals` that waits with a source of its
  task, and its flow code asks it again. Closing an `Arrivals` before its end (`aclose`, the end
  of `async with`) closes the `EmittedRows` it reads, and a `Task.cancel_unawaited` task with a
  creator of a source it still waited on is cancelled when no flow call waits for it any more,
  as closing an `EmittedRows` does; one left open closes as its flow call ends, which cancels
  nothing by itself. `lean/Contraagent/Dispatch/Flow.lean` describes the rules.
* Flow code sends a task a notice (`FlowRun.notify`, `Pending.notify`), which gives a `SentNotice`, and
  awaits what became of it (`SentNotice.outcome`): at once when the run knows the outcome
  (`FlowRun.outcome_of`), else once the run tells the driver that it knows it (`_decided`, with the
  handles of every notice whose outcome it knows). A cancel of the flow call ends the wait, as it
  ends a wait for a result. A `SentNotice` is a source of an `Arrivals` too: its item is the
  outcome, named by the task's key and the notice's place among the notices flow code sent the
  task (`ArrivalItem.notice`), which the driver gives as the run tells it that it knows the
  outcome, and which wakes each `Arrivals` that waits with it as a source. It is no wait for the
  task: it queues nothing, and closing the `Arrivals` cancels nothing for it. An `Arrivals` that
  follows its record gives an outcome from the record once the driver gave it and the run marks
  the notice with the ticket the record marks (`FlowRun.mark_of`): the same number, for the run's
  notices log decides one outcome of a notice, final once decided, or the same refusal, which is
  the outcome; a refused notice's outcome is known once it is refused, so it is given then.
  `lean/Contraagent/Dispatch/Flow/Outcomes.lean` proves the laws of the wait.
* A task whose kind declares questions asks them while it runs: the queue's poll finds a new
  one (`asked`), and the driver gives it to the flow code at once, numbered from 0 among the
  questions of the task, so the questions a result counts (`_follow_up(asked=)`, those a
  skipped task's recorded life asked on a resume) that were not given yet are given as the
  result comes, before it is given. Flow code reads them through an `Asks` (`iterate_asks`,
  `Pending.asks()`): `async for ask in asks` gives each question once, in their order, from
  the first, and ends once the task's result was given. Reading the questions waits for no
  task: it queues nothing and closing an `Asks` cancels nothing. An `Asks` is read in the flow
  call that created it (RuntimeError in another), and closes as that flow call ends. Flow code
  answers a question it was given once (`Ask.answer`): the run sends the answer (`FlowRun.answer`),
  and only once that returned does the driver note the question answered, so an answer the run
  could not send leaves it unanswered; a second answer raises RuntimeError. A question that
  comes while no flow call has an open `Asks` of its task is answered at once by the run, with no
  value (`asked` says so). A task that waits for an answer is queued again (`WorkQueue`), so it
  is still to give its result, and no flow call is closed while it waits. When the flows are
  quiescent and no result or row is kept, only a task may answer a flow call
  (`_waits_for_tasks`); the run then answers with no value the question each waiting task waits
  for, when nothing else may let a queued task start, and notes each answered (`closed`).
* The questions of a task are a source of an `Arrivals` too, through an `Asks` of it, which the
  `Arrivals` reads in its place: each question is an item (`ArrivalItem.ask`), given as the
  driver gives the question to the flow code, and the source ends once the task's result was
  given and the `Arrivals` gave every question given. While an open `Arrivals` reads them, the
  run does not answer a question with no value as no flow call reads it. As for a wait, the task
  is queued when it is not; closing the `Arrivals` cancels nothing for the questions.
* A **time box** (`TimeBox`, `contraagent.time_box(seconds)`) is entered by `async with` in the
  code of a flow call (`_enter`), as the next box of that flow call, numbered from 0. Entering it
  fixes its deadline, an instant by the wall clock: the one the record of an earlier invocation
  holds for the flow call's id and the box's number (`FlowRun.deadline_time`, which holds one only
  when `[run] deadline_from` keeps it); else the clock's reading and the seconds, which the run
  records (`FlowRun.deadline`) before the box exists: when that raises, the `async with` raises it
  and no box is made. Either way the deadline is no later than that of the box the code is in,
  the run's at the top level (`FlowRun.run_deadline`); a shield box's (`shield=True`) is no later
  than the end of the run's grace window (`FlowRun.grace_end`), whatever box the code is in. Until
  its block ends, the box is the innermost of the boxes the code is in (a context variable,
  `_boxes`, which a flow call started in the block copies): every task the block creates, or a
  flow call started in it creates, carries those boxes (`Task.time_boxes`, outermost first), and
  the queue holds the task to each of them as to the run's own deadline (`WorkQueue`); a task of a
  shield box only to that box, the boxes inside it and the run's grace window. A task a box defers
  is answered at its `await` like any other deferral (`TaskDeferred`, whose cause names the box).
  The box catches the `TaskDeferred` of a task it deferred, as its block ends with it (`_leave`,
  `_catches`): the block ends with no exception, the box is `expired`, and the run is told
  (`on_flow_call("time_box")`). Every other exception passes the box. With no seconds,
  `contraagent.time_box()` gives the box the code is in, and at the top level the run's box: a box
  of the flow call too, made once as its next number (`time_box`), whose deadline is the run's in
  this invocation, of which the run records nothing; in a run with no deadline it has none.
* A box with a deadline is a source of an `Arrivals` whose one item (`ArrivalItem.deadline`) the
  driver gives once its deadline passes, by the wall clock. The driver reads the clock as it lets
  the flow code run (`_tick`), and gives each box whose deadline passed that it did not give; the
  record of an `Arrivals` that follows its record gives the box it names at its place with its
  mark, without the clock (`_due_recorded`). Each give wakes each `Arrivals` that waits with the
  box as a source. A box is of no task: it queues nothing, and closing the `Arrivals` cancels
  nothing for it. While an open `Arrivals` has a box as a source that was not given, the driver
  closes no flow call as stuck and the flow is not quiescent (`_waits_for_tasks`): the clock will
  give it. `lean/Contraagent/Dispatch/Flow/Deadlines.lean` proves the laws of the clock.
* A flow call's `frontier`, the created from of each task it creates, is the keys of the
  results that reached the flow call since its previous resume, up to its last one. A
  result reaches a flow call when a callback of the flow loop runs for it in that flow
  call: the step that resumes it after a task it awaits, a done callback of a `gather`
  or `TaskGroup` it awaits, or the step that resumes it when a flow call it awaits
  ends, which brings that flow call's frontier. An await of a result given before
  resumes it at once, by that key. So a `gather` gives the union of its items, an
  awaited child flow call its frontier when it ended, a child starts with its parent's,
  and the results of a task or a flow call that nothing awaits reach no one. Awaiting a
  flow call that has already ended does not suspend; it resumes the flow call at once,
  by that flow call's frontier, as an await of a result given before does: its Task, a
  `FlowTask`, tells the driver when flow code gets its value (`await`, and `result()`,
  which `gather` calls on an item that has ended). The keys are
  listed by the flow call that queued each (by id), then in the order it queued them:
  so a flow whose code does not depend on the order its tasks finish in gives the same
  frontiers in every order. How the driver finds them: each callback of the flow loop
  carries the keys that led to it (`FlowLoop`'s cause); a step of a flow call is a
  callback in the context its Task runs every step in (`Task.get_context()`), and every
  other callback in a flow call runs in a copy of that context.
* The queue does not end while a flow call runs (`settle`, its `between_passes`): it
  waits for the tasks the flow calls create, within the run's deadline.
* A failure stops only the code that needed it (keep going). A task that did not
  succeed raises at the `await` of each flow call that waits for it; the exception
  ends that flow call unless its code catches it, and is raised again where a parent
  awaits the flow call (`asyncio.gather` without `return_exceptions`, `await task`),
  and so on up. Nothing else is cancelled: `gather` leaves its other items running,
  and the tasks already queued or running finish. A parent that ends, returned or
  raised, does not close its children: they go on, and the run waits for every flow
  call. Only an `asyncio.TaskGroup` cancels its other flow calls at a failure (they
  end `closed`); the tasks they created still run to their end. A flow call that
  `raised` records where (`FlowCall.raised_at`) and because of which failed task
  (`FlowCall.raised_by`). An exception of flow code's own (not a task's outcome) is a
  flow error wherever a parent catches it (`flow_errors()`).
* A flow call that still waits once the flows are quiescent, while no task the driver
  queued is still to give its result and no row is kept, waits for what nothing will
  answer (an `asyncio.Event` nobody sets, a `Queue` nobody fills): `settle` closes it,
  its `error` a RuntimeError that names where it waits. Its code is cancelled
  (CancelledError). Code that catches the cancellation and waits again for what nothing
  will answer does not keep the run from ending: the flow call is recorded `closed` all
  the same, and its code does not run again. One that waits for a row of a task waits
  for a task the driver queued, which is still to give its result: it is never closed so.
* `finish()` cancels every flow call still running once the queue has run (recorded
  `closed`), in the order of their creation, and every other Task on the flow loop.
* An unawaited task is one the flow code created and never used: no flow call awaited
  it (`wait`), no task waits for it (`Task.after`), and no flow call returned it
  (`holds`). It runs all the same: this is information, never an error. A top flow
  call lists the unawaited tasks created in it or in the flow calls it started
  (`FlowCall.unawaited`), once every one of them has ended: so its `"end"` comes
  through `on_flow_call` when the last flow call it started ended, if that is after
  it (its `ended_at` says when it ended itself). For a flow that does not wait,
  `unawaited(value)` lists them.

Flow code runs on the thread of the event loop that drives it; a callback of the flow
loop longer than `slow_step_s` (a step of one flow call between two waits) is logged,
and so is a drain that runs that long in all; contraagent's own work in the step (a task
call, a flow call's creation) is not counted (`FlowLoop`, `not_flow_code`). Nothing here knows what a task does or
what its output is: that is `answer`'s business.
"""

from __future__ import annotations

import asyncio
import collections
import collections.abc
import contextlib
import contextvars
import heapq
import inspect
import itertools
import logging
import math
import re
import sys
import time
import warnings
from collections.abc import Callable, Coroutine, Generator, Iterable, Mapping, Sequence
from dataclasses import dataclass, field, replace
from datetime import datetime, timedelta
from types import CodeType, FrameType, GeneratorType, TracebackType
from typing import Any, Literal, NoReturn, Protocol

from contraagent._internal.dispatch import steps
from contraagent._internal.dispatch.code import contraagent_file, flow_code
from contraagent._internal.dispatch.entry import run_sync
from contraagent._internal.dispatch.flowloop import DRAIN_CODE, Cause, FlowLoop, FlowTask, not_flow_code
from contraagent._internal.dispatch.queue import SLACK_SHARE, WorkQueue
from contraagent._internal.dispatch.records import Frame
from contraagent._internal.dispatch.task import (
    STOP_CANCELLED,
    STOP_DEFERRED,
    STOP_DUPLICATE_KEY,
    STOP_PARTIAL,
    STOP_SKIPPED,
    Task,
    TaskResult,
    TimeBox,
)
from contraagent._internal.runs import times
from contraagent._internal.runs.arrivals import ArrivalItem, ArrivalRow, DeadlineMark, NoticeMark, RecordedArrival, same_mark
from contraagent._internal.runs.cancels import FLOW, REDONE, UNAWAITED, CancelCause
from contraagent._internal.runs.notices import Outcome

_logger = logging.getLogger(__name__)

FlowState = Literal["running", "returned", "raised", "closed"]
#: How a flow call ends when it lets go of the `cancel_unawaited` tasks it created: it returned, or
#: was closed. The driver cancels each that no flow call waits for any more. One that raised keeps
#: them (`lean/Contraagent/Dispatch/Flow.lean`'s `FlowCallState.letsGo`).
_LETS_GO: frozenset[FlowState] = frozenset({"returned", "closed"})

_TOPIC = "(contraagent docs tasks)"


class WaitsFor(Protocol):
    """`waits_for(item)`: the task a flow waits for when it awaits `wait(item)`; by default
    the item is the task."""

    def __call__(self, item: Any, /) -> Task: ...


class Answer(Protocol):
    """`answer(item, result)`: what the flow receives at `await wait(item)` once its task
    finished with `result`; by default the result itself."""

    def __call__(self, item: Any, result: TaskResult, /) -> Any: ...


class Holds(Protocol):
    """`holds(value)`: the keys of the tasks whose results `value`, what a flow call
    returned, holds; by default none."""

    def __call__(self, value: Any, /) -> Iterable[str]: ...


#: What an item of an `Arrivals` is of, as the run knows it (`FlowRun.mark_of`).
Mark = str | int | NoticeMark | DeadlineMark | None


class FlowRun(Protocol):
    """The run a `FlowDriver` drives flow code in, as the driver asks it (`FlowDriver._in_run`):
    the run's records of what flow code was given and did, which it writes before flow code goes
    on and which a resume reads back, and what flow code sends to the run's tasks. `NoRun` is a
    driver's own, used without a run. What a method raises reaches the flow code that caused the
    call, and nothing of it took effect.

    * `row_value(key, number)`: what an `EmittedRows` gives for the row of that number (from 0)
      that the task of `key` emitted. `question_value(key, number)`: the question of that number
      of the task of `key`, as flow code reads it (`Ask.question`).
    * `answer(key, number, answer)`: send flow code's `answer` to the question of that number of
      the task of `key` (`Ask.answer`).
    * `notify(task, text, id)`: send `task` the notice of flow code `text` with the id `id` (None
      for a notice with none); its handle, its place among the notices flow code sent in the
      invocation, from 0. `outcome_of(handle)`: the outcome of that notice as the run knows it,
      None while it knows none; once it knows one, it gives that one ever after.
    * `cancel(key, reason, cause)`: record the cancel of the task of `key` for `reason`, of
      `cause` (`runs.cancels.CAUSES`), on disk, before the queue is told of it. Whether the queue
      is to be told: True when the cancel holds, recorded now or before; False when it is late
      (the task's result came) or the run is stopping, and nothing was recorded.
      `cancel_of(key)`: the reason of the cancel in force of the task of `key`: one the run
      recorded in this invocation, or of cause `flow` in an earlier one; None when none.
    * `recorded(call, number)`: the items, each with its mark, that the `Arrivals` the flow call
      of id `call` created as its `number`-th (from 0) gave in an earlier invocation; empty when
      none. `arrival(row)`: an `Arrivals` that does not follow its record gives the flow code an
      item, which `row` records at its place, before the item reaches the flow code.
      `mark_of(item)`: what an item is of: of the result of a task, the `attempt_id` of its
      journal row; of a row it emitted or a question it asked, the life it is in; of the outcome
      of a notice, its ticket: its number in the task's notices log or the refusal it got as it
      was sent (`NoticeMark`); of a time box's deadline, the box's number (`DeadlineMark`); None when the run knows
      none. `carried_of(key)`: how
      many rows the run carried into the life of the emitted rows of the task of `key` that began
      in this invocation, from the life before it: its rows 0 to that count less 1, which the run
      marks by the life they came from; 0 when it carried none.
    * `deadline_time(call, number)`: the deadline the `number`-th time box (from 0) of the flow
      call of id `call` got in an earlier invocation, when `[run] deadline_from` keeps it; None
      when none. `deadline(call, number, time)`: record that the flow call enters its
      `number`-th box, whose deadline no earlier invocation kept, with the deadline `time`,
      before the box exists. `now()`: the wall clock, which the driver reads to fix deadlines and
      to give those that passed. `run_deadline()`: the run's deadline in this invocation, by the
      wall clock; None when the run has none. `grace_end()`: the end of the run's grace window in
      this invocation (`[run] grace_s` after the later of the run's deadline and the invocation's
      start), by the wall clock; None when the run has no deadline.
    """

    def row_value(self, key: str, number: int, /) -> Any: ...
    def question_value(self, key: str, number: int, /) -> Any: ...
    def answer(self, key: str, number: int, answer: Any, /) -> None: ...
    def notify(self, task: Task, text: str, id: str | None, /) -> int: ...
    def outcome_of(self, handle: int, /) -> Outcome | None: ...
    def cancel(self, key: str, reason: str, cause: CancelCause, /) -> bool: ...
    def cancel_of(self, key: str, /) -> str | None: ...
    def recorded(self, call: str, number: int, /) -> Sequence[RecordedArrival]: ...
    def arrival(self, row: ArrivalRow, /) -> None: ...
    def mark_of(self, item: ArrivalItem, /) -> Mark: ...
    def carried_of(self, key: str, /) -> int: ...
    def deadline_time(self, call: str, number: int, /) -> datetime | None: ...
    def deadline(self, call: str, number: int, time: datetime, /) -> None: ...
    def now(self) -> datetime: ...
    def run_deadline(self) -> datetime | None: ...
    def grace_end(self) -> datetime | None: ...


class NoRun:
    """The `FlowRun` of a driver used without a run: rows and questions are their numbers, no
    task emits or asks any, an answer and a notice go nowhere and no outcome is ever known, a
    cancel always holds, nothing is recorded and no record is read, the clock is the run's
    (`runs.times.now`), and there is no run deadline."""

    def __init__(self) -> None:
        self._sent = 0

    def row_value(self, key: str, number: int, /) -> Any:
        return number

    def question_value(self, key: str, number: int, /) -> Any:
        return number

    def answer(self, key: str, number: int, answer: Any, /) -> None:
        return None

    def notify(self, task: Task, text: str, id: str | None, /) -> int:
        handle, self._sent = self._sent, self._sent + 1
        return handle

    def outcome_of(self, handle: int, /) -> Outcome | None:
        return None

    def cancel(self, key: str, reason: str, cause: CancelCause, /) -> bool:
        return True

    def cancel_of(self, key: str, /) -> str | None:
        return None

    def recorded(self, call: str, number: int, /) -> Sequence[RecordedArrival]:
        return ()

    def arrival(self, row: ArrivalRow, /) -> None:
        return None

    def mark_of(self, item: ArrivalItem, /) -> Mark:
        return None

    def carried_of(self, key: str, /) -> int:
        return 0

    def deadline_time(self, call: str, number: int, /) -> datetime | None:
        return None

    def deadline(self, call: str, number: int, time: datetime, /) -> None:
        return None

    def now(self) -> datetime:
        return times.now()

    def run_deadline(self) -> datetime | None:
        return None

    def grace_end(self) -> datetime | None:
        return None


class OnFlowCall(Protocol):
    """`on_flow_call(event, call)`: a flow call was created (`event` `"create"`, before its
    code runs), was put on record (`"start"`, at the first thing it does that a run shows),
    entered a time box (`"time_box"`, after its `"start"`; the box is the last of its
    `time_boxes`), one of its time boxes caught a deferral that box caused
    (`"time_box"` again; the box's `expired` is now true), or ended (`"end"`, its `state` and
    `value` or `error` set; `call.recorded` says whether a `"start"` came)."""

    def __call__(self, event: str, call: FlowCall, /) -> None: ...


#: The error of a top flow call that still runs as its queue ends past its grace window
#: (`FlowDriver.finish`). The queue waits for flow code that waits for something other than a
#: task, such as a deadline, only until the grace window ends.
PAST_GRACE = (
    "the run's grace window ([run] deadline_s and grace_s) ended before this flow call returned: it waited "
    "for something other than a task, such as a deadline, and the run waits for that only until its grace window ends"
)


class TaskFailed(Exception):
    """A task a flow waited for did not succeed: it failed, or was refused as a
    duplicate key. `item` is what the flow awaited, `result` the task's
    `TaskResult`; `stop` and `key` are the result's."""

    def __init__(self, result: TaskResult, item: Any = None) -> None:
        self.result = result
        self.item = item
        self.stop: str = result.stop
        self.key: str = result.task.key
        detail = f": {result.reason}" if result.reason else ""
        super().__init__(f"task {self.key} {self.stop}{detail}")


class TaskDeferred(TaskFailed):
    """A task a flow waited for was not launched: past a deadline, its remaining work too long
    to finish before it, or with no way to launch. Its `result.cause` says why, and names the time
    box whose deadline deferred it; that box catches it (`TimeBox`). Clean-up that must run
    past a deadline goes in a shield box (`contraagent.time_box(seconds, shield=True)`)."""


def result_or_raise(item: Any, result: TaskResult) -> TaskResult:
    """An `answer`: the result when it is ok; `TaskDeferred` for a deferred task,
    `TaskFailed` for any other."""
    if result.ok:
        return result
    if result.stop == STOP_DEFERRED:
        raise TaskDeferred(result, item)
    raise TaskFailed(result, item)


def as_cancelled(result: TaskResult, reason: str) -> TaskResult:
    """The cancel of `result`'s task for `reason`, as flow code gets it in place of `result`:
    stop `cancelled`, not ok, with `reason`, whatever `result` ended with."""
    return replace(result, ok=False, stop=STOP_CANCELLED, reason=reason, retryable=False, cause=None, question=None)


def generator_flow_error(name: str) -> TypeError:
    """The TypeError for a generator flow: what to write instead."""
    return TypeError(
        f"{name} is a generator flow; a flow that waits for outputs is an `async def` function that waits with `await`. "
        "Rewrite it: `def` -> `async def`; `yield x` -> `await x`; `yield [a, b]` -> `await asyncio.gather(a, b)`; "
        f"`yield from sub()` -> `await sub()`; `yield time_box(g, ...)` -> `async with time_box(seconds): await sub()` {_TOPIC}"
    )


@dataclass(frozen=True, eq=False)
class _Kept:
    """A result as the driver keeps it until it gives it: the result, and how many rows its
    task's life emitted in all, each of which the flow code is given before it."""

    result: TaskResult
    emitted: int = 0


@dataclass(frozen=True, eq=False)
class _Next:
    """The coroutine the next Task created is for, and whether it is a top flow call."""

    coro: Any
    top: bool = False


def time_box(seconds: float | None = None, *, shield: bool = False) -> TimeBox:
    """A time box of `seconds`, which `async with` enters in the code of an async flow, and which
    fixes its deadline as it is entered (see `TimeBox`):

        async with contraagent.time_box(30 * 60) as box:
            ...  # every task created here launches only before box.deadline
        if box.expired:  # a task the box deferred ended the block
            ...

    `shield=True` makes a box for clean-up: its tasks launch past the deadlines of the boxes
    outside it, the run's included, until its own deadline, never later than the end of the run's
    grace window (`[run] grace_s`). With no seconds, the box the code is in: the innermost box it
    entered, or, at the top level, the run's box (`[run] deadline_s`), which is a source of an
    `Arrivals` too. Call it in the code of an async flow that a run drives (RuntimeError
    elsewhere); ValueError for seconds that are no finite number at least 0."""
    driver = _driver_here()
    if driver is None or _call.get() is None:
        raise RuntimeError("contraagent.time_box() can be called only in the code of an async flow that a run drives")
    if not isinstance(shield, bool):
        raise TypeError(f"contraagent.time_box(): shield is True or False, not {shield!r}")
    if seconds is None:
        if shield:
            raise TypeError("contraagent.time_box() with no seconds is the box the code is in: give the seconds of a shield box")
        return driver.time_box()
    if isinstance(seconds, bool) or not isinstance(seconds, int | float) or not math.isfinite(seconds) or seconds < 0:
        raise ValueError(f"contraagent.time_box() takes the seconds until its deadline, a finite number at least 0, not {seconds!r}")
    return TimeBox._of(
        deadline=None, deadline_s=float(seconds), deadline_at=math.inf, slack_s=SLACK_SHARE * seconds, shield=shield, driver=driver
    )


@dataclass(eq=False)
class FlowCall:
    """One flow call: an asyncio Task the driver runs.

    `id`: `"0"` for the first top flow, `"<parent>.<n>"` for a child.
    `function`: `module.qualname` of its async def function. `site`: the
    parent's `(file, line)` where it created the Task; None for a top flow.
    `frontier`: the keys of the results that resumed it last (see the module docstring).
    `value`: what it returned; `error`: what it raised (or what cancelling it
    raised, or, for one closed because it waited for what nothing would answer,
    the RuntimeError that says where it waited). For one that `raised`, `raised_at` is
    where the exception left its own code (the innermost frame of its own coroutine and
    the coroutines of flow code it awaited: mostly the line of the `await` that failed;
    for an exception raised in a function it called, a helper or a library, the line of
    that call), and `raised_by` the key of the failed task the exception is (`TaskFailed.key`,
    the first one in an exception group), the same key in every flow call it passes
    through; None for an exception of flow code's own. `time_boxes`: the time boxes its
    code entered, in that order; `started_at` (`time.time()`): when it
    started. `recorded`: whether it is on record (`on_flow_call("start")` came:
    see the module docstring). `task`: its asyncio Task. `ended_at` (`time.time()`): when
    it ended, None while it runs. `unawaited`: for a top flow call whose flow calls have
    all ended, the keys of the unawaited tasks created in it or in the flow calls it
    started, in the order they were created (see the module docstring)."""

    id: str
    parent: FlowCall | None = field(default=None, repr=False)
    function: str = ""
    site: tuple[str, int] | None = None
    state: FlowState = "running"
    frontier: tuple[str, ...] = ()
    value: Any = field(default=None, repr=False)
    error: BaseException | None = None
    time_boxes: list[TimeBox] = field(default_factory=list[TimeBox])
    started_at: float = field(default_factory=time.time)
    task: asyncio.Task[Any] | None = field(default=None, repr=False)
    #: Its coroutine (the flow code the Task runs).
    coro: Any = field(default=None, repr=False)
    raised_at: Frame | None = None
    raised_by: str | None = None
    ended_at: float | None = None
    unawaited: tuple[str, ...] = ()
    recorded: bool = False
    _children: itertools.count = field(default_factory=lambda: itertools.count(1), init=False, repr=False)
    # Its children that ended `raised`, in the order they ended: where an exception it ends
    # with came from (`FlowDriver._raised_at`).
    _raised_children: list[FlowCall] = field(default_factory=list, init=False, repr=False)
    # The length of the traceback of the exception it ended `raised` with, then.
    _traceback_len: int = field(default=0, init=False, repr=False)
    # It ended `raised` with an exception of flow code's own, the first flow call to end with
    # it: a flow error (`FlowDriver.flow_errors`).
    _own_error: bool = field(default=False, init=False, repr=False)
    # How many tasks it queued.
    _queued: itertools.count = field(default_factory=itertools.count, init=False, repr=False)
    # The context its Task runs every step in.
    _context: contextvars.Context | None = field(default=None, init=False, repr=False)
    # The keys of the results that reached it since it last resumed, in the order they came.
    _reached: dict[str, None] = field(default_factory=dict[str, None], init=False, repr=False)
    # The keys of every result that reached it, its parent's when it was created, and what the
    # flow calls whose end it awaited had received (`FlowDriver.received`).
    _received: set[str] = field(default_factory=set[str], init=False, repr=False)
    # It is being cancelled by the driver: it ends `closed`, whatever it ends with.
    _closing: bool = field(default=False, init=False, repr=False)
    # Why the driver closes it, when it waits for what nothing answers: its `error` then.
    _stopped: BaseException | None = field(default=None, init=False, repr=False)
    # The keys of the `cancel_unawaited` tasks it created or waited for (`Task.cancel_unawaited`).
    _cancel_unawaited_keys: set[str] = field(default_factory=set, init=False, repr=False)
    # The `EmittedRows` its code created, in that order: they close as it ends.
    _rows: list[EmittedRows[Any]] = field(default_factory=list, init=False, repr=False)
    # The `Arrivals` its code created, in that order (the number of each is its place here):
    # they close as it ends.
    _arrivals: list[Arrivals] = field(default_factory=list, init=False, repr=False)
    # The `Asks` its code created, in that order: they close as it ends.
    _asks: list[Asks[Any]] = field(default_factory=list, init=False, repr=False)
    # Its time boxes, the run's as its code took it and those its code entered, in that order (the
    # number of each is its place here).
    _deadlines: list[TimeBox] = field(default_factory=list, init=False, repr=False)
    # The run's box as its code took it (`FlowDriver.time_box`); None before.
    _run_box: TimeBox | None = field(default=None, init=False, repr=False)
    # The top flow call it was started in (itself for a top flow call).
    _top: FlowCall | None = field(default=None, init=False, repr=False)
    # For a top flow call: how many of the flow calls started in it (itself included) run.
    _tree: int = field(default=0, init=False, repr=False)


#: The flow call whose code runs.
_call: contextvars.ContextVar[FlowCall | None] = contextvars.ContextVar("contraagent_flow_call", default=None)

#: The time boxes the code that runs is in, outermost first: those it entered, and those of the
#: code that started its flow call (a new flow call's context is a copy of its creator's).
_boxes: contextvars.ContextVar[tuple[TimeBox, ...]] = contextvars.ContextVar("contraagent_time_boxes", default=())

#: The driver of each event loop it drives: the event loop of `driving()`, and its flow loop.
_drivers: dict[asyncio.AbstractEventLoop, FlowDriver] = {}


def _driver_here() -> FlowDriver | None:
    try:
        loop = asyncio.get_running_loop()
    except RuntimeError:
        return None
    return _drivers.get(loop)


class FlowDriver:
    """Drives flow calls on its flow loop over one `WorkQueue` (see the module docstring).

    `run(queue, *flows)` (or `await run_async(queue, *flows)`) is the whole cycle. Wired
    by hand, on the event loop: `with driver.driving():`, `driver.start(flow)` for each
    top flow (a coroutine), `driver.attach(queue)` with `follow_up=driver.follow_up` on
    the queue, `await queue.run_async()`, then `await driver.finish()`. Where no event
    loop runs, `settle_here()` and `finish_here()` drive the flows on the calling thread.

    `replay`, on a resume: each task key's place in the journal of the run's earlier
    attempts (the index of its last journal row); the results of skipped tasks are given
    to the flow code in that order (see the module docstring). `on_give(result)` is called
    with each result as the flow code is given it, in that order.

    A driver that a program makes drives its flows without a run: no task emits rows or asks
    questions that the flow code reads, a notice flow code sends goes nowhere and its outcome
    stays unknown, a cancel always holds, and nothing is recorded for a resume. The driver of
    `Pipeline.run` has the run, which does each of these.
    """

    def __init__(
        self,
        *,
        waits_for: WaitsFor | None = None,
        answer: Answer | None = None,
        on_flow_call: OnFlowCall | None = None,
        holds: Holds | None = None,
        slow_step_s: float = 1.0,
        replay: Mapping[str, int] | None = None,
        on_give: Callable[[TaskResult], None] | None = None,
    ) -> None:
        self._waits_for = waits_for or _task_itself
        self._on_give = on_give
        self._answer = answer or (lambda item, result: result)
        self._on_flow_call = on_flow_call or (lambda event, call: None)
        self._holds: Holds = holds or (lambda value: ())
        # The run the flow code runs in (`_in_run`); `NoRun` until one is given.
        self._run: FlowRun = NoRun()
        self.slow_step_s = slow_step_s
        # Each key's place in the journal of the run's earlier attempts: the order in which the
        # results of skipped tasks are given (see the module docstring).
        self._replay: Mapping[str, int] = replay or {}
        #: Every flow call, by id, in start order.
        self.calls: dict[str, FlowCall] = {}
        #: Every result seen, by task key.
        self.done: dict[str, TaskResult] = {}
        # The event loop flow code runs on.
        self._loop = FlowLoop(make_task=self._make_task, on_run=self._on_run, on_slow=self._slow, slow_s=slow_step_s)
        self._tops = itertools.count()
        self._running = 0
        self._waiters: dict[str, list[asyncio.Future[TaskResult]]] = {}  # by task key, one per await
        # Each key the driver queued: its place, the id of the flow call that queued it (as
        # numbers) and how many that flow call had queued before, the same in every run.
        self._queued_keys: dict[str, tuple[tuple[int, ...], int]] = {}
        self._open: set[str] = set()  # keys queued whose result has not come
        # The `cancel_unawaited` tasks whose result has not come, by key: the flow call that created each.
        self._creators: dict[str, FlowCall] = {}
        # The keys to cancel as the queue is attached: closed before it was.
        self._to_cancel: list[str] = []
        # The keys whose cancel the run recorded in this invocation of cause `redone` (`_cause`).
        self._redone_cancels: set[str] = set()
        #: The flow calls the latest `_close_stuck` cancelled, for `_end_stuck`.
        self._stuck: list[FlowCall] = []
        # What `answer` raised at an await, by id (kept alive): a task's outcome, not a flow call's own.
        self._outcomes: dict[int, BaseException] = {}
        # The flow calls that ended `raised` with an exception of flow code's own, the first
        # to end with it, in the order they ended.
        self._own_errors: list[FlowCall] = []
        self._outbox: list[Task] = []
        # The results not yet given to the flow code, in the order they came.
        self._results: collections.deque[_Kept] = collections.deque()
        # The results of skipped tasks not yet given, by their key's place in `replay`.
        self._replayed: list[tuple[int, int, _Kept]] = []
        self._arrived = itertools.count()
        # The rows of running tasks that came and were not given yet, the key of each, in the
        # order they came.
        self._kept: collections.deque[str] = collections.deque()
        # For each key, how many of its rows were given to the flow code.
        self._rows_given: dict[str, int] = {}
        # Every `EmittedRows` flow code created, in that order (the `id` of each is its place
        # here), and the same by the key of the task whose rows each reads.
        self._emitted_rows: list[EmittedRows[Any]] = []
        self._rows_of: dict[str, list[EmittedRows[Any]]] = {}
        # Each item given to the flow code, a row or a result, by its place in the order the
        # driver gave them (`gave`): the order in which the items of an `Arrivals` arrive.
        self._gave: dict[ArrivalItem, int] = {}
        # The keys the queue started in this invocation (`_started`).
        self._started_keys: set[str] = set()
        # Every `Arrivals` flow code created, in that order (the `id` of each is its place here),
        # and the same by the key of each task it has a source of.
        self._arrivals: list[Arrivals] = []
        self._arrivals_of: dict[str, list[Arrivals]] = {}
        # For each key, how many of its questions were given to the flow code; every `Asks` flow
        # code created, in that order (the `id` of each is its place here), and the same by key;
        # each question that got an answer, by its key and number, in the order they got it.
        self._asks_given: dict[str, int] = {}
        self._asks: list[Asks[Any]] = []
        self._asks_of: dict[str, list[Asks[Any]]] = {}
        self._answered: dict[tuple[str, int], None] = {}
        # Every notice flow code sent, by its handle, and the count sent to each key (its place).
        self._notices: list[SentNotice] = []
        self._noticed: dict[str, int] = {}
        # The waits for the outcome of a notice that go on, by its handle (`awaitOutcome`).
        self._outcome_waiters: dict[int, list[tuple[asyncio.Future[None], FlowCall]]] = {}
        # Every deadline flow code made, in that order; the timer that wakes the queue as the
        # first deadline not given passes.
        self._deadlines: list[TimeBox] = []
        self._timer: asyncio.TimerHandle | None = None
        self._queue: WorkQueue | None = None
        self._main: asyncio.AbstractEventLoop | None = None
        self._driving = False
        self._wake_due = False
        self._next: _Next | None = None
        self._made: FlowCall | None = None
        # The flow call whose step the flow loop runs now (a callback in its own context).
        self._step: FlowCall | None = None
        # The keys of the tasks created under each top flow call (by id; "" for a flow that
        # does not wait), in creation order, and the keys of those used (see `unawaited`).
        self._created: dict[str, dict[str, None]] = {}
        self._used: set[str] = set()

    # --- the cycle -----------------------------------------------------------

    def run(self, queue: WorkQueue, *flows: Coroutine[Any, Any, Any]) -> dict[str, Any]:
        """Run `run_async` on a new event loop; the queue's summary. From a thread whose
        event loop is running it raises RuntimeError: await `run_async` there instead."""
        return run_sync(lambda: self.run_async(queue, *flows), called="FlowDriver.run()", instead="await driver.run_async(...)")

    async def run_async(self, queue: WorkQueue, *flows: Coroutine[Any, Any, Any]) -> dict[str, Any]:
        """Start every flow, run `queue` on the running event loop until no task is queued or
        running and no flow call runs, cancel what is left; the queue's summary. Sets the
        queue's `follow_up`."""
        with self.driving():
            queue.follow_up = self.follow_up
            try:
                for flow in flows:
                    self.start(flow)
                self.attach(queue)
                return await queue.run_async()
            finally:
                await self.finish()

    @contextlib.contextmanager
    def driving(self) -> Generator[FlowDriver]:
        """Drive flows until the block ends: from the running event loop (`settle`,
        `finish`), or, where none runs, from this thread (`settle_here`, `finish_here`).
        RuntimeError when another driver drives the running event loop's flows (one run
        per event loop at a time), or when flow code calls it."""
        try:
            main: asyncio.AbstractEventLoop | None = asyncio.get_running_loop()
        except RuntimeError:
            main = None
        if (main is not None and main in _drivers) or self._driving:
            raise RuntimeError(SECOND_RUN)
        self._main, self._driving = main, True
        self._loop.slow_s = self.slow_step_s
        _drivers[self._loop] = self
        if main is not None:
            _drivers[main] = self
        try:
            yield self
        finally:
            if main is not None:
                del _drivers[main]
            del _drivers[self._loop]
            self._main, self._driving = None, False

    def start(self, flow: Coroutine[Any, Any, Any]) -> FlowCall:
        """Start a top flow call: a coroutine of flow code, run as an asyncio Task of the flow
        loop (its code runs at the next drain). Inside `driving()`."""
        if isinstance(flow, GeneratorType):
            raise generator_flow_error(flow.__qualname__)
        if not inspect.iscoroutine(flow):
            raise TypeError(f"a flow call is a coroutine (a call of an async def function), not {type(flow).__name__}")
        if not self._driving:
            flow.close()
            raise RuntimeError("FlowDriver.start() runs inside driving()")
        self._create(_Next(flow, top=True))
        assert self._made is not None
        return self._made

    def _in_run(self, run: FlowRun) -> FlowDriver:
        """Drive the flow code in `run` (`FlowRun`), given before the first flow starts; the
        driver itself."""
        self._run = run
        return self

    def _now(self) -> datetime:
        """The wall clock, as the run reads it (`FlowRun.now`)."""
        return self._run.now()

    def attach(self, queue: WorkQueue) -> None:
        """Queue on `queue` from now on: the tasks created so far go to it, and it does not
        end while a flow call runs (its `between_passes` is `settle`)."""
        self._queue = queue
        queue.between_passes = self.settle
        out, self._outbox = self._outbox, []
        queue.extend(out)
        for task in out:
            self._cancel_recorded(task.key)
        doomed, self._to_cancel = self._to_cancel, []
        for key in doomed:
            queue.cancel(key)

    def follow_up(self, result: TaskResult) -> list[Task]:
        """`WorkQueue`'s `follow_up`: keep the result for the flow code, which receives it once
        the queue next lets the flow calls run (one result at a time, in the order they came; on
        a resume, a skipped task's in the order of `replay`). Queues nothing itself: an empty
        list."""
        return self._follow_up(result)

    def _follow_up(self, result: TaskResult, emitted: int = 0, asked: int = 0) -> list[Task]:
        """`follow_up`, as the run calls it: `emitted`, how many rows the task's life emitted in
        all (for a task skipped on a resume, those its recorded life had); the flow code is given
        each of them before the result. `asked`: how many questions it asked, counted as
        `emitted` is; those not given yet are given now (`_raise_asks`)."""
        key = result.task.key
        place = self._replay.get(key) if result.stop == STOP_SKIPPED else None
        kept = _Kept(result, emitted)
        if place is not None:
            heapq.heappush(self._replayed, (place, next(self._arrived), kept))
        else:
            self._results.append(kept)
        if self._raise_asks(key, asked):
            self._wake_soon()
        self._wake_for(key)
        return []

    def _started(self, key: str) -> None:
        """The queue started the task of `key` in this invocation: what it gives is new, so no
        `Arrivals` takes an item of it from its record. Each `Arrivals` that waits with a source of
        the task is woken, its flow call's frontier as it was, and its flow code asks it again at
        the next drain, which comes soon: a wait of the queue that has begun ends."""
        self._started_keys.add(key)
        if self._wake(key):
            self._wake_soon()

    def _emitted(self, key: str) -> None:
        """The queue's poll found a new row that the running task of `key` emitted: keep it
        for the flow code, which receives it at the next drain, before any result. A row of a
        key whose result was given is not kept."""
        if key in self.done:
            return
        self._kept.append(key)
        self._wake_for(key)

    def _asks_given_of(self, key: str) -> int:
        """How many questions of the task of `key` were given to the flow code."""
        return self._asks_given.get(key, 0)

    def _asked(self, key: str) -> bool:
        """The queue's poll found a new question that the running task of `key` asked: it is
        given to the flow code at once, numbered by the questions of the key given before, and
        each `Asks` of the key that waits gets it. A question of a key whose result was given is
        not given. Whether nothing reads it, no flow call having an open `Asks` of the key, nor an
        open `Arrivals` that reads its questions: then it is noted answered, and the run answers it
        at once with no value."""
        if key in self.done:
            return False
        number = self._asks_given_of(key)
        unread = not self._reads_asks(key)
        self._raise_asks(key, number + 1)
        if unread:
            self._answered[(key, number)] = None
        return unread

    def _reads_asks(self, key: str) -> bool:
        """Whether a flow call reads the questions of `key`: an `Asks` of it is open, or an open
        `Arrivals` reads one."""
        return any(asks._state == "open" for asks in self._asks_of.get(key, ())) or any(
            made._state == "open" and any(source.asks for source in made._sources if source.key == key)
            for made in self._arrivals_of.get(key, ())
        )

    def _raise_asks(self, key: str, count: int) -> bool:
        """The questions of `key` given to the flow code are at least `count`: when fewer were,
        they are `count`, each is given as an item too, in its order (`gave`), each open `Asks` of
        the key that waits gets the next, its callback caused by the key, and each `Arrivals` that
        waits with a source of the task is woken (`_wake`). Whether one got it or woke. Each
        question given is a step of the run (`steps`, `give`)."""
        given = self._asks_given_of(key)
        if count <= given:
            return False
        for number in range(given, count):
            with steps.noted("give", driver=self, key=key, row=None, result=None, question=number):
                self._asks_given[key] = number + 1
                self._gave.setdefault(ArrivalItem(key, ask=number), len(self._gave))
        fed = False
        with self._loop.caused_by(_Led((key,), frozenset((key,)))):
            for asks in self._asks_of.get(key, ()):
                if asks._state == "open" and asks._waits() and asks._taken == given:
                    asks._answer(asks._take())
                    fed = True
        return self._wake(key) or fed

    def _closed(self, key: str, number: int) -> None:
        """The run answered question `number` of the task of `key` with no value (`no_answer`), as it
        closed the questions the waiting tasks wait for once nothing else could answer them: noted
        answered, as flow code's answer is, when the flow code was given it and it has no answer yet."""
        if number < self._asks_given_of(key):
            self._answered[(key, number)] = None

    def _waits_for_tasks(self) -> bool:
        """Whether the flow is quiescent and only a task may answer a flow call
        (`_waits_for_tasks`): no callback of the flow loop is ready, no result, replayed result or
        row is kept to give, and no open `Arrivals` has a deadline as a source that the clock is
        still to give (`_deadline_pending`)."""
        return not (self._loop.ready() or self._results or self._replayed or self._kept or self._deadline_pending())

    def _wake_for(self, key: str) -> None:
        """A result or a row of `key` came: when a flow call waits for it, a wait of the queue
        that has begun ends, so that the next pass settles."""
        if (
            any(not fut.done() for fut in self._waiters.get(key, ()))
            or any(rows._waits() for rows in self._rows_of.get(key, ()))
            or any(made._waits() for made in self._arrivals_of.get(key, ()))
            or any(asks._waits() for asks in self._asks_of.get(key, ()))
        ):
            self._wake_soon()

    def _wake_soon(self) -> None:
        """End a wait of the queue that has begun, once the callback that runs now returns (the
        queue's pass, which begins its wait before it yields), so that the next pass settles."""
        if self._queue is None or self._main is None or self._wake_due:
            return
        self._wake_due = True
        self._main.call_soon(self._wake_queue)

    def _give(self, result: TaskResult) -> None:
        """Give one result to the flow code: record it and complete the futures that wait for
        it, their callbacks caused by its key; an `EmittedRows` of the key that waits for a
        row ends."""
        key = result.task.key
        if self._on_give is not None:
            self._on_give(result)
        own = result.stop != STOP_DUPLICATE_KEY  # else the key's own result is still to come
        if own:
            self.done[key] = result
            self._open.discard(key)
            self._creators.pop(key, None)
            self._gave.setdefault(ArrivalItem(key), len(self._gave))
        with self._loop.caused_by(_Led((key,), frozenset((key,)))):
            for fut in self._waiters.pop(key, ()):
                if not fut.done():  # one whose flow call was cancelled is done
                    fut.set_result(result)
            for rows in self._rows_of.get(key, ()) if own else ():
                if rows._state == "open" and rows._waits():
                    rows._state = "ended"
                    rows._answer(None)
            for asks in self._asks_of.get(key, ()) if own else ():
                if asks._state == "open" and asks._waits():
                    asks._state = "ended"
                    asks._answer(None)
        if own:
            self._wake(key)

    def _give_row(self, key: str) -> None:
        """Give the flow code the next row of `key`: each open `EmittedRows` of the key that
        waits for that row gets it, its callback caused by the key."""
        number = self._rows_given.get(key, 0)
        self._rows_given[key] = number + 1
        self._gave.setdefault(ArrivalItem(key, number), len(self._gave))
        with self._loop.caused_by(_Led((key,), frozenset((key,)))):
            for rows in self._rows_of.get(key, ()):
                if rows._state == "open" and rows._waits() and rows._taken == number:
                    rows._answer(rows._take())
        self._wake(key)

    def _wake(self, key: str) -> bool:
        """Each `Arrivals` that waits with a source of the task of `key` no longer waits: its flow
        code asks it again, as an item of that task was given or the task started. The flow call
        resumes with its frontier and what it received as they were: it receives an item only
        as it takes it (`_take`), and the item it takes may be of another task. Whether any woke."""
        woken = False
        for made in self._arrivals_of.get(key, ()):
            if made._waits():
                call = made._call
                with self._loop.caused_by(_Led(call.frontier, frozenset(call._received))):
                    made._answer()
                woken = True
        return woken

    def _give_next(self) -> None:
        """Give the flow code the next row or result: a row that came, the first first; with
        none, the next result, after each row its task emitted: while the result's key has
        rows the flow code was not given, and its result was not given before, a row of the
        key in its place, the result kept. A step of the run (`steps`, `give`)."""
        if self._kept:
            key = self._kept[0]
            with steps.noted("give", driver=self, key=key, row=self._rows_given.get(key, 0), result=None):
                self._give_row(self._kept.popleft())
            return
        kept = self._replayed[0][2] if self._replayed else self._results[0]
        key = kept.result.task.key
        if key not in self.done and self._rows_given.get(key, 0) < kept.emitted:
            with steps.noted("give", driver=self, key=key, row=self._rows_given.get(key, 0), result=None):
                self._give_row(key)
            return
        with steps.noted("give", driver=self, key=key, row=None, result=kept.result):
            if self._replayed:
                heapq.heappop(self._replayed)
            else:
                self._results.popleft()
            self._give(kept.result)

    def _run_flows(self) -> None:
        """Let the flow code run until it waits, then give it the rows and results that came,
        one at a time, letting it run until it waits again after each; then the deadlines that
        are due (`_give_due`), and again, until none is."""
        self._loop.drain()
        while True:
            while self._kept or self._replayed or self._results:
                self._give_next()
                self._loop.drain()
            if not self._give_due():
                return
            self._loop.drain()

    async def settle(self) -> bool:
        """Let the flow calls run until each waits (until the flow loop has no callback
        ready), from a callback of the running event loop; close a flow call that waits for
        what nothing will answer (see the module docstring). Whether a flow call still runs.
        While a deadline is still to be given, the queue is woken once the first of them passes."""
        await self._drained()
        if self._close_stuck():
            await self._drained()
            self._end_stuck()
        self._arm()
        return self._running > 0

    def settle_here(self) -> bool:
        """`settle` on this thread, where no event loop runs (`contraagent check`)."""
        self._no_loop_here("settle_here")
        self._run_flows()
        if self._close_stuck():
            self._run_flows()
            self._end_stuck()
        return self._running > 0

    def alive(self) -> bool:
        """Whether a flow call still runs."""
        return self._running > 0

    async def finish(self) -> None:
        """Cancel every flow call still running and let it end (recorded `closed`), and every
        other Task of the flow loop. The tasks they created are not cancelled. A queue ends while
        a flow call runs only once it is past its grace window (`WorkQueue.past_hard_stop`): each
        top flow call still running then did not return, and ends `closed` with a RuntimeError
        that says so (`PAST_GRACE`), a flow error (`flow_errors`)."""
        if self._timer is not None:
            self._timer.cancel()
            self._timer = None
        if self._queue is not None and self._queue.past_hard_stop():
            for call in self.calls.values():
                if call.parent is None and call.state == "running":
                    call._stopped = RuntimeError(PAST_GRACE)
        self._cancel_rest()
        await self._drained()
        self._close_rest()

    def finish_here(self) -> None:
        """`finish` on this thread, where no event loop runs (`contraagent check`)."""
        self._no_loop_here("finish_here")
        self._cancel_rest()
        self._run_flows()
        self._close_rest()

    def unawaited(self, value: Any = None) -> tuple[str, ...]:
        """For a flow that does not wait (it ran in no flow call) and returned `value`: the
        keys of the tasks it created that no task waits for (`Task.after`) and `value` does
        not hold (`holds`), in the order it created them."""
        self._used.update(self._holds(value))
        return self._unused("")

    def _unused(self, top: str) -> tuple[str, ...]:
        return tuple(key for key in self._created.get(top, {}) if key not in self._used)

    def received(self, call: FlowCall | None) -> frozenset[str]:
        """The keys of the results that reached `call` (its causal past): every result that
        resumed it or reached it in a callback (as for its frontier, but from its start, not
        only its last resume), what its parent had received when it created `call`, and what
        each flow call whose end `call` observed (awaited directly, through `gather` or a
        `TaskGroup`, or in a done callback in its context) had received, whether it was
        still running or had already ended when `call` got its value (`FlowTask`). A flow
        call it started and never awaited gives it nothing. With no flow call (a flow that does not
        wait), every result given so far."""
        if call is None:
            return frozenset(self.done)
        return frozenset(call._received)

    @property
    def current(self) -> FlowCall | None:
        """The flow call whose code runs (a context variable); None outside one."""
        return _call.get()

    async def _drained(self) -> None:
        """Run the flows (`_run_flows`) from a plain callback of the running event loop (from
        Python 3.14 a drain inside a Task step raises), and wait for it to end."""
        if not self._loop.ready() and not self._results and not self._replayed and not self._kept and not self._undue():
            return
        main = asyncio.get_running_loop()
        ended: asyncio.Future[None] = main.create_future()

        def drain() -> None:
            try:
                self._run_flows()
            finally:
                if not ended.done():
                    ended.set_result(None)

        main.call_soon(drain)
        await ended

    def _no_loop_here(self, name: str) -> None:
        try:
            asyncio.get_running_loop()
        except RuntimeError:
            return
        raise RuntimeError(f"FlowDriver.{name}() runs where no event loop runs; await {name.removesuffix('_here')}() there")

    def _wake_queue(self) -> None:
        self._wake_due = False
        if self._queue is not None:
            self._queue.wake()

    def _answerable(self) -> bool:
        """Whether something may still answer a flow call: a callback of the flow loop is
        ready, a result or a row is kept, or a task queued here is still to give its result."""
        return bool(self._loop.ready() or self._results or self._replayed or self._open or self._kept)

    def _close_stuck(self) -> bool:
        """When the flows are quiescent, no row is kept and no task queued here is still to
        give its result, close every flow call still running: nothing will answer any of
        them; not while an open `Arrivals` waits for a deadline the clock is still to give
        (`_deadline_pending`), which the clock will wake. Whether it did."""
        if not self._running or self._answerable() or self._deadline_pending():
            return False
        self._stuck = []
        for call in self.calls.values():
            if call.state == "running" and call.task is not None and not call.task.done():
                call._closing = True
                call._stopped = RuntimeError(_waits_forever(call))
                self._stuck.append(call)
        # Their reads of rows, items and questions wait no more, before any of them is cancelled.
        for call in self._stuck:
            for reading in (*call._rows, *call._arrivals, *call._asks):
                if reading._waiter is not None and not reading._waiter.done():
                    reading._waiter.cancel()
        for call in self._stuck:
            assert call.task is not None
            call.task.cancel()
        self._unwait_outcomes(lambda call: call in self._stuck)
        return True

    def _end_stuck(self) -> None:
        """End the flow calls that `_close_stuck` cancelled and that still run, once the
        flows are quiescent again and still nothing will answer them: their code went on
        after the cancellation, and waits again. They end `closed` here, whatever their code
        does, so that a run ends. One whose code went on to create a task is not ended:
        the task will answer it."""
        stuck, self._stuck = self._stuck, []
        if self._answerable():
            return
        for call in stuck:
            if call.state == "running":
                self._end(call, "closed", error=call._stopped)

    def _unwait_outcomes(self, cancelled: Callable[[FlowCall], bool]) -> None:
        """The waits for an outcome of the flow calls `cancelled` says, which their cancel ends,
        go."""
        for handle, waiters in list(self._outcome_waiters.items()):
            kept = [(fut, call) for fut, call in waiters if not cancelled(call)]
            if kept:
                self._outcome_waiters[handle] = kept
            else:
                del self._outcome_waiters[handle]

    def _cancel_rest(self) -> None:
        self._outcome_waiters.clear()
        for call in self.calls.values():
            if call.state == "running":
                call._closing = True
        # The flow calls in the order of their creation, so that a run closes them in the same
        # order each time; then any Task left, in the order of the event loop's set.
        for call in list(self.calls.values()):
            if call.task is not None and not call.task.done():
                call.task.cancel()
        for task in asyncio.all_tasks(self._loop):
            task.cancel()
        self._loop.close_asyncgens()

    def _close_rest(self) -> None:
        for call in self.calls.values():
            if call.state == "running":  # it would not end
                self._end(call, "closed", error=call._stopped)

    # --- tasks -----------------------------------------------------------------

    def add(self, task: Task) -> None:
        """Queue a task the flow code created, held to the time boxes of the flow call that
        created it (before `attach`, it waits for the queue)."""
        call = _call.get()
        if call is not None:
            self._record(call)
            if task.cancel_unawaited and task.key not in self.done and task.key not in self._creators:
                self._creators[task.key] = call
                call._cancel_unawaited_keys.add(task.key)
        top = call._top.id if call is not None and call._top is not None else ""
        self._created.setdefault(top, {})[task.key] = None
        self._used.update(task.after)
        self._enqueue(task, call)

    def wait(self, item: Any) -> Coroutine[Any, Any, Any]:
        """A coroutine that waits for the task `waits_for(item)` gives (queued when it is not
        yet) and returns `answer(item, result)` once it finished; awaited once, as any
        coroutine."""
        return _Wait(self._waiting(item))

    def _waiting(self, item: Any) -> Generator[Any, None, Any]:
        task = self._waits_for(item)
        call = _call.get()
        key = task.key
        self._used.add(key)
        result = self.done.get(key)
        if call is not None and key in self._creators:
            call._cancel_unawaited_keys.add(key)
        if result is not None and call is not None:  # given before: a resume by its key, at once
            call.frontier, call._reached = (key,), {}
            call._received.add(key)
            self._loop.set_cause(_Led(call.frontier, frozenset(call._received)))
        if result is None:
            fut: asyncio.Future[TaskResult] = self._loop.create_future()
            self._waiters.setdefault(key, []).append(fut)
            self._enqueue(task, call)  # a key the queue refuses answers `fut` at once
            result = yield from fut.__await__()
        if (reason := self._run.cancel_of(key)) is not None and result.stop != STOP_DUPLICATE_KEY:
            result = as_cancelled(result, reason)  # the cancel, in place of what the queue gave
        try:
            return self._answer(item, result)
        except BaseException as exc:
            self._outcomes[id(exc)] = exc
            raise

    def iterate(self, item: Any) -> EmittedRows[Any]:
        """A new `EmittedRows` over the rows of the task that `waits_for(item)` gives (queued
        when it is not yet), from its first row. Called in the code of a flow call, which
        reads it (see the module docstring); RuntimeError elsewhere."""
        task = self._waits_for(item)
        call = _call.get()
        if call is None or self.calls.get(call.id) is not call:
            raise RuntimeError("emitted rows can be read only in the code of an async flow that a run drives")
        key = task.key
        self._used.add(key)
        if key in self._creators:
            call._cancel_unawaited_keys.add(key)
        rows: EmittedRows[Any] = EmittedRows._of(self, len(self._emitted_rows), key, call)
        self._emitted_rows.append(rows)
        self._rows_of.setdefault(key, []).append(rows)
        call._rows.append(rows)
        self._enqueue(task, call)
        return rows

    def _next_row(self, rows: EmittedRows[Any]) -> int | asyncio.Future[int | None] | None:
        """Flow code asks `rows` for its next row: the number of the row it gets at once, the
        future of the row it waits for, or None at the end of its rows. While a row it did
        not get was given, it gets the first of those; with none, it ends once the result
        was given, and waits for a row before that. One that is not open ends, as it is. A
        row got at once, or an end because the result was given, resumes the flow call by
        the task's key, as an await of a result given before does."""
        call = _call.get()
        if call is not rows._call:
            raise RuntimeError(
                f"the EmittedRows of {rows.key} is read in the flow call that created it ({rows._call.id}): "
                "make a new one in the flow call that reads the rows; each EmittedRows reads every row from the first"
            )
        if rows._read_by is not None and rows._read_by._state == "open":
            raise RuntimeError(
                f"the EmittedRows of {rows.key} is read by the Arrivals it is a source of: read the rows through the Arrivals, "
                "or make a new EmittedRows, which reads every row from the first"
            )
        if rows._state != "open":
            return None
        if rows._taken < self._rows_given.get(rows.key, 0):
            number = rows._take()
        elif rows.key in self.done:
            rows._state = "ended"
            number = None
        else:
            rows._waiter = self._loop.create_future()
            return rows._waiter
        call.frontier, call._reached = (rows.key,), {}
        call._received.add(rows.key)
        self._loop.set_cause(_Led(call.frontier, frozenset(call._received)))
        return number

    def _close_rows(self, rows: EmittedRows[Any]) -> None:
        """Flow code closes `rows`: one that is open is closed, and a read that waits for its
        next row ends. A `cancel_unawaited` task with a creator that no flow call waits for any more
        is cancelled: the flow code stopped reading its rows before their end. One that an open
        `Arrivals` reads is closed through the `Arrivals` alone (RuntimeError); once that
        `Arrivals` ended or was closed, so is the `EmittedRows`, and closing it changes nothing."""
        if rows._read_by is not None and rows._read_by._state == "open":
            raise RuntimeError(
                f"the EmittedRows of {rows.key} is read by the Arrivals it is a source of, and closed through the Arrivals: "
                "close the Arrivals (aclose, the end of async with)"
            )
        if rows._state != "open":
            return
        rows._state = "closed"
        if rows._waits():
            rows._answer(None)
        if rows.key in self._creators and not self._waited_for(rows.key):
            self._cancel_task(rows.key)

    def _waited_for(self, key: str) -> bool:
        """Whether a flow call waits for the task of `key`: an await of it goes on, an
        `EmittedRows` of it is open, or an open `Arrivals` waits for its result."""
        return (
            any(not fut.done() for fut in self._waiters.get(key, ()))
            or any(rows._state == "open" for rows in self._rows_of.get(key, ()))
            or any(made._awaits(key) for made in self._arrivals_of.get(key, ()))
        )

    # --- questions ---------------------------------------------------------------

    def iterate_asks(self, item: Any) -> Asks[Any]:
        """A new `Asks` over the questions of the task that `waits_for(item)` gives, from its
        first question. It waits for no task: it queues nothing and cancels nothing. Called in
        the code of a flow call, which reads it (see the module docstring); RuntimeError
        elsewhere."""
        task = self._waits_for(item)
        key = task.key
        call = _call.get()
        if call is None or self.calls.get(call.id) is not call:
            raise RuntimeError("questions can be read only in the code of an async flow that a run drives")
        asks: Asks[Any] = Asks._of(self, len(self._asks), key, call, task)
        self._asks.append(asks)
        self._asks_of.setdefault(key, []).append(asks)
        call._asks.append(asks)
        return asks

    def _next_ask(self, asks: Asks[Any]) -> int | asyncio.Future[int | None] | None:
        """Flow code asks `asks` for its next question, as `_next_row` asks an `EmittedRows`
        for its next row: the number of the question it gets at once, the future of the one it
        waits for, or None at the end of its questions."""
        call = _call.get()
        if call is not asks._call:
            raise RuntimeError(
                f"the Asks of {asks.key} is read in the flow call that created it ({asks._call.id}): "
                "make a new one in the flow call that reads the questions; each Asks reads every question from the first"
            )
        if asks._state != "open":
            return None
        if asks._taken < self._asks_given_of(asks.key):
            number = asks._take()
        elif asks.key in self.done:
            asks._state = "ended"
            number = None
        else:
            asks._waiter = self._loop.create_future()
            return asks._waiter
        call.frontier, call._reached = (asks.key,), {}
        call._received.add(asks.key)
        self._loop.set_cause(_Led(call.frontier, frozenset(call._received)))
        return number

    def _close_asks(self, asks: Asks[Any]) -> None:
        """Flow code closes `asks`: one that is open is closed, and a read that waits for its
        next question ends. It cancels no task: reading a task's questions is not waiting for
        it."""
        if asks._state != "open":
            return
        asks._state = "closed"
        if asks._waits():
            asks._answer(None)

    def _answer_question(self, key: str, number: int, answer: Any) -> None:
        """Flow code answers the question of `number` of the task of `key` (`Ask.answer`), once:
        the run sends the answer (`FlowRun.answer`), and once it returned the question is noted
        answered. What sending it raises reaches flow code, and the question stays unanswered.
        RuntimeError for a second answer, or one to a question the flow code was not given. A step
        of the run (`steps`, `answer`)."""
        with steps.noted("answer", driver=self, key=key, number=number, value=answer):
            if (key, number) in self._answered:
                raise RuntimeError(f"{key}: question {number} has an answer already; a question is answered once")
            if number >= self._asks_given_of(key):
                raise RuntimeError(f"{key}: question {number} was not given to the flow code; answer the questions an Asks gives")
            with not_flow_code():  # contraagent's own work, not the flow step's (`FlowLoop.slow_s`)
                self._run.answer(key, number, answer)
            self._answered[(key, number)] = None

    # --- arrivals ----------------------------------------------------------------

    # --- notices -----------------------------------------------------------------

    def notify(self, task: Task, text: str, id: str | None = None) -> SentNotice:
        """Send `task` the notice of flow code `text` with the id `id` (`Pending.notify`): the run
        sends it, and flow code gets a `SentNotice` of it, which knows its task's key and its
        place among the notices flow code sent the task. When the run cannot send it, the error
        reaches flow code and no notice was sent."""
        with not_flow_code():  # contraagent's own work, not the flow step's (`FlowLoop.slow_s`)
            handle = self._run.notify(task, text, id)
        place = self._noticed.get(task.key, 0)
        self._noticed[task.key] = place + 1
        sent = SentNotice._of(self, handle, task.key, place, id, text)
        self._notices.append(sent)
        return sent

    def _await_outcome(self, sent: SentNotice) -> Generator[Any, None, Outcome]:
        """Flow code awaits the outcome of `sent` (`awaitOutcome`): at once when the run knows it
        (`FlowRun.outcome_of`); else, in a flow call, once the run tells the driver that it knows
        it (`_decided`), or never, when the flow call is cancelled first. Outside any flow call
        nothing waits: RuntimeError."""
        known = self._run.outcome_of(sent._handle)
        if known is not None:
            return known
        call = _call.get()
        if call is None:
            raise RuntimeError(f"{sent.key}: the outcome of a notice can be awaited only in an async flow that Pipeline.run runs")
        while known is None:  # the flow call resumes with its frontier as it was: an outcome is no result
            fut: asyncio.Future[None] = self._loop.create_future()
            self._outcome_waiters.setdefault(sent._handle, []).append((fut, call))
            yield from fut.__await__()
            known = self._run.outcome_of(sent._handle)
        return known

    def _decided(self, handles: Iterable[int], known: Iterable[tuple[str, int]]) -> None:
        """The run knows the outcome of the notice of each handle of `handles` (`decided`), each
        also named in `known` by its task's key and its place among the notices flow code sent the
        task: every wait for one of them ends, and its flow code reads the outcome; each outcome
        the driver did not give is given to the flow code (`gave`), in that order; and each
        `Arrivals` that waits with one of them as a source is woken, so that its flow code asks it
        again."""
        woken = False
        for handle in handles:
            for fut, call in self._outcome_waiters.pop(handle, ()):
                if not fut.done():  # one whose flow call was cancelled is done
                    with self._loop.led_by(_Led(call.frontier, frozenset(call._received))):
                        fut.set_result(None)
                    woken = True
        items = [ArrivalItem(key, notice=place) for key, place in known]
        for item in items:
            self._gave.setdefault(item, len(self._gave))
        sources = set(items)
        for made in self._arrivals:
            if made._waits() and any(source.item() in sources for source in made._sources if source.notice is not None):
                call = made._call
                with self._loop.led_by(_Led(call.frontier, frozenset(call._received))):
                    made._answer()
                woken = True
        if woken:
            self._wake_soon()

    def arrivals(self, *sources: Any) -> Arrivals:
        """A new `Arrivals` over `sources` (`contraagent.arrivals`): each source joins it as
        `Arrivals.add` adds one. On a resume it gives its items in the order the `Arrivals` that
        the same flow call created as its same number gave them in an earlier invocation, while
        they can come so. Called in the code of a flow call, which reads it; RuntimeError
        elsewhere. A value that
        is neither an `EmittedRows`, a `SentNotice`, an `Asks`, a `TimeBox` nor what a wait waits
        for raises TypeError (`waits_for`'s) before anything changes; a source it cannot take
        raises ValueError once every other source joined it."""
        call = _call.get()
        if call is None or self.calls.get(call.id) is not call:
            raise RuntimeError("contraagent.arrivals() can be called only in the code of an async flow that a run drives")
        for source in sources:  # a value that is no source at all: nothing changes
            if not isinstance(source, EmittedRows | SentNotice | Asks | TimeBox):
                self._waits_for(source)
        self._record(call)  # the monitor shows the order each `Arrivals` gave its items in
        number = len(call._arrivals)
        made = Arrivals._of(self, len(self._arrivals), call, number, tuple(self._run.recorded(call.id, number)))
        self._arrivals.append(made)
        call._arrivals.append(made)
        refused: list[str] = []
        for source in sources:
            try:
                self._join(made, source)
            except ValueError as exc:
                refused.append(str(exc))
        if refused:
            raise ValueError("; ".join(refused))
        return made

    def _add_source(self, made: Arrivals, source: Any) -> None:
        """Flow code adds `source` to `made` (`Arrivals.add`): to one that is open, as `_join`
        says; RuntimeError for one that is not."""
        if made._state != "open":
            raise RuntimeError(f"an Arrivals that is {made._state} takes no source: make a new one with contraagent.arrivals()")
        self._join(made, source)
        made._answer()  # an item of the new source may be given already: its flow code asks again

    def _join(self, made: Arrivals, source: Any) -> None:
        """`source` joins `made`: an `EmittedRows` that the flow call of `made` created, that no
        `Arrivals` reads, on which no read waits, and of a task of which `made` reads no other
        rows; a `SentNotice` of this driver whose outcome `made` does not have; an `Asks` of this
        driver, of a task whose questions `made` does not read; a `TimeBox` of this driver that
        `made` does not have, which joins it only with a deadline; or what a wait waits for (`waits_for`), whose result `made` does not
        have. Any other raises ValueError, and nothing changes. As a wait does, the task of an
        `EmittedRows`, of an `Asks` or of a result is counted among the own of the flow call of
        `made` (a `cancel_unawaited` one with a creator), and queued when it is not; a `SentNotice` is no
        wait for its task, and a `TimeBox` is of no task."""
        call = made._call
        if isinstance(source, EmittedRows):
            rows: EmittedRows[Any] = source
            key, task = rows.key, None
            if rows._driver is not self:
                raise ValueError(f"the EmittedRows of {key} is of another run")
            if rows._call is not call:
                raise ValueError(
                    f"the EmittedRows of {key} was made in flow call {rows._call.id}, not in {call.id}, which reads the Arrivals: "
                    "make the EmittedRows in the flow call that reads it"
                )
            if rows._read_by is not None:
                raise ValueError(f"the EmittedRows of {key} is a source of an Arrivals already: one Arrivals reads it")
            if rows._waits():
                raise ValueError(f"a read of the EmittedRows of {key} waits for its next row: an Arrivals reads it in its place")
            if any(other._rows is not None and other.key == key for other in made._sources):
                raise ValueError(f"the Arrivals reads the rows of {key} already, through another EmittedRows")
            rows._read_by = made
            made._sources.append(_Source(key, source, rows))
        elif isinstance(source, SentNotice):
            notice: SentNotice = source
            key, task = notice.key, None
            if notice._driver is not self:
                raise ValueError(f"the SentNotice to {key} is of another run")
            if any(other.notice == notice._place and other.key == key for other in made._sources):
                raise ValueError(f"the Arrivals has the outcome of notice {notice._place} to {key} as a source already")
            made._sources.append(_Source(key, source, notice=notice._place))
        elif isinstance(source, Asks):
            asks: Asks[Any] = source
            key, task = asks.key, asks._task
            if asks._driver is not self:
                raise ValueError(f"the Asks of {key} is of another run")
            if any(other.asks and other.key == key for other in made._sources):
                raise ValueError(f"the Arrivals reads the questions of {key} already")
            made._sources.append(_Source(key, source, asks=True))
        elif isinstance(source, TimeBox):
            if source._driver is not self:
                raise ValueError(f"the time box {source.name or 'of the run'} is of another run")
            if source._item is None:
                if source.deadline is None and source._entered:
                    return  # the run's box in a run with no deadline: it gives nothing
                raise ValueError("a time box is a source once `async with` entered it")
            if any(other.deadline is source for other in made._sources):
                raise ValueError(f"the Arrivals has the time box {source.name or 'of the run'} as a source already")
            made._sources.append(_Source("", source, deadline=source))
            return  # of no task: it queues nothing
        else:
            task = self._waits_for(source)
            key = task.key
            if any(other.result and other.key == key for other in made._sources):
                raise ValueError(f"the Arrivals has the result of {key} as a source already")
            made._sources.append(_Source(key, source))
        if isinstance(source, SentNotice):  # no wait for its task: it queues nothing
            return
        self._used.add(key)
        if made not in self._arrivals_of.setdefault(key, []):
            self._arrivals_of[key].append(made)
        if key in self._creators:
            call._cancel_unawaited_keys.add(key)
        if task is not None:
            self._enqueue(task, call)

    def _next_arrival(self, made: Arrivals) -> _Source | asyncio.Future[None] | None:
        """Flow code asks `made` for its next item: the source of the item it gets at once (the
        item is its last, `Arrivals._taken`), a future that ends once flow code is to ask again,
        or None at its end. It is read in the flow call that created it (RuntimeError in another).
        One that is not open ends, as it is. While it follows its record and the record names an
        item at its place: it gives that item when the item is the next of one of its sources and
        available from the record (`_from_record`); it stops following the record when the item
        is not the next of one of its sources or can no longer be available from it (`_lost`), and
        goes on as one that does not; else it waits. One that does not follow its record, or is
        past its end, gives its next item in the order its items arrived (`_live_next`). A step of
        the run (`steps`, `arrival`)."""
        with steps.noted("arrival", driver=self, made=made) as note:
            note.answer = self._arrival_of(made)
            return note.answer

    def _arrival_of(self, made: Arrivals) -> _Source | asyncio.Future[None] | None:
        """`_next_arrival`, within its step."""
        call = _call.get()
        if call is not made._call:
            raise RuntimeError(
                f"an Arrivals is read in the flow call that created it ({made._call.id}): "
                "make it with contraagent.arrivals() in the flow call that reads it"
            )
        if made._state != "open":
            return None
        if not made._follows:
            return self._live_next(made, False)
        place = len(made._taken)
        if place >= len(made._record):
            return self._live_next(made, True)
        item, mark = made._record[place]
        offers = self._offers(made, item)
        if offers and self._from_record(item, mark):
            return self._take(made, item, True)
        if not offers or self._lost(item, mark):
            return self._live_next(made, False)
        return made._wait(self._loop)

    def _live_next(self, made: Arrivals, follows: bool) -> _Source | asyncio.Future[None] | None:
        """The next item of `made` in the order its items arrived: the first item the driver gave
        that is the next item of a source of `made`, which it gives as one that does not follow
        its record; with none, its end once every source ended, and a wait before that.
        `follows`: whether `made` still follows its record, past the record's end, as long as it
        gives no item of its own."""
        first: tuple[int, ArrivalItem] | None = None
        for source in made._sources:
            item = self._next_of(made, source)
            place = self._gave.get(item) if item is not None else None
            if item is not None and place is not None and (first is None or place < first[0]):
                first = (place, item)
        if first is not None:
            return self._take(made, first[1], False)
        made._follows = follows
        if all(self._over(made, source) for source in made._sources):
            made._state = "ended"
            for source in made._sources:
                if source._rows is not None and source._rows._state == "open":
                    source._rows._state = "ended"
            return None
        return made._wait(self._loop)

    def _take(self, made: Arrivals, item: ArrivalItem, follows: bool) -> _Source:
        """`made` gives `item` at its place: a row is taken from the `EmittedRows` it reads of the
        item's task. One it gives while it does not follow its record is recorded at its place
        (`FlowRun.arrival`). The item resumes the flow call by its task's key, as a row given before
        does."""
        place = len(made._taken)
        source = self._source_of(made, item)
        assert source is not None
        if source._rows is not None:
            source._rows._take()
        made._taken.append(item)
        made._follows = follows
        if not follows:
            with not_flow_code():  # contraagent's own work: the record on disk
                self._run.arrival(ArrivalRow(made._call.id, made._number, place, item, self._run.mark_of(item)))
        if item.notice is not None or item.deadline is not None:  # no item of a task: the frontier stays
            return source
        call = made._call
        call.frontier, call._reached = (item.key,), {}
        call._received.add(item.key)
        self._loop.set_cause(_Led(call.frontier, frozenset(call._received)))
        return source

    def _next_of(self, made: Arrivals, source: _Source) -> ArrivalItem | None:
        """The next item of `source`, a source of `made`: the next row of an open `EmittedRows`;
        of the questions of a task, the first `made` did not give, once it was given to the flow
        code; a result, an outcome or a deadline `made` did not give; None when it has none."""
        if source._rows is not None:
            return ArrivalItem(source.key, source._rows._taken) if source._rows._state == "open" else None
        if source.asks:
            taken = {item.ask for item in made._taken if item.ask is not None and item.key == source.key}
            number = next(n for n in itertools.count() if n not in taken)
            return ArrivalItem(source.key, ask=number) if number < self._asks_given_of(source.key) else None
        item = source.item()
        return None if item in made._taken else item

    def _source_of(self, made: Arrivals, item: ArrivalItem) -> _Source | None:
        """The source of `made` that `item` is of: the `EmittedRows` of the task of a row, the
        outcome of its notice, its deadline, the questions of its task, or its task's result."""
        for source in made._sources:
            if item.row is not None and item.notice is None and item.ask is None and item.deadline is None:
                if source._rows is not None and source.key == item.key:
                    return source
            elif item.notice is not None:
                if source.notice == item.notice and source.key == item.key:
                    return source
            elif item.deadline is not None:
                if source.deadline is not None and source.deadline._item == item:
                    return source
            elif item.ask is not None:
                if source.asks and source.key == item.key:
                    return source
            elif source.result and source.key == item.key:
                return source
        return None

    def _offers(self, made: Arrivals, item: ArrivalItem) -> bool:
        """Whether `item` is the next item of a source of `made`: of a shape the driver gives
        (`ArrivalItem.well_formed`); a row, the next row of an open `EmittedRows` that `made`
        reads; a result, an outcome, a question or a deadline, of a source of `made`, that `made`
        did not give."""
        if not item.well_formed():
            return False
        if item.row is not None:
            return any(
                s._rows is not None and s.key == item.key and s._rows._state == "open" and s._rows._taken == item.row for s in made._sources
            )
        return self._source_of(made, item) is not None and item not in made._taken

    def _over(self, made: Arrivals, source: _Source) -> bool:
        """Whether `source`, a source of `made`, gives no more items: an `EmittedRows` that is not
        open, or that got every row given once its task's result was given; the questions of a task
        whose result was given, each question given to the flow code given by `made`; a result, an
        outcome or a deadline `made` gave."""
        rows = source._rows
        if rows is not None:
            return rows._state != "open" or (rows._taken >= self._rows_given.get(rows.key, 0) and rows.key in self.done)
        if source.asks:
            key = source.key
            return key in self.done and all(ArrivalItem(key, ask=n) in made._taken for n in range(self._asks_given_of(key)))
        return source.item() in made._taken

    def _given_item(self, item: ArrivalItem) -> bool:
        """Whether `item` was given to the flow code: a row, once that many rows of its task were;
        a result, once it was; an outcome, a question or a deadline, once the driver gave it."""
        if item.notice is not None or item.ask is not None or item.deadline is not None:
            return item in self._gave
        return item.row < self._rows_given.get(item.key, 0) if item.row is not None else item.key in self.done

    def _carried_row(self, item: ArrivalItem) -> bool:
        """Whether `item` is a row the run carried into the life of its task's emitted rows that
        began in this invocation (`ArrivalsEnv.carriedRow`): numbered below the count
        `FlowRun.carried_of` gives of its key."""
        return item.row is not None and item.row < self._run.carried_of(item.key)

    def _from_record(self, item: ArrivalItem, mark: str | int | NoticeMark | DeadlineMark | None) -> bool:
        """Whether `item`, which the record marks with `mark`, is available from the record: it was
        given to the flow code, and its content is what the record's invocation gave. Of a result,
        a row or a question: its task's result is that of a task a resume skipped, or it is a row
        the run carried (`_carried_row`), and the attempt or the life the skipped task gives, or
        the life the run carried the row from (`FlowRun.mark_of`), is the one the record marks: a row is
        final once emitted, and a carried row is a copy of the row of that number of the life it
        came from. Of an outcome: the ticket of the notice it is of, as the run marks it, is the
        one the record marks: the number of the same notice, whose outcome is final once decided,
        or the same refusal, which is the outcome. Of a deadline: the run marks it as the record
        does."""
        special = item.notice is not None or item.deadline is not None or self._skipped_of(item.key) or self._carried_row(item)
        return self._given_item(item) and special and mark is not None and same_mark(self._run.mark_of(item), mark)

    def _skipped_of(self, key: str) -> bool:
        """Whether the result of `key` that the driver keeps or gave is that of a task a resume
        skipped (`skippedOf`): a result it keeps, or the last it gave. Once a later task of the
        key gave its own result, as one flow code created again and cancelled, the key's result is
        no longer the skipped one, and what the flow code reads of it is not what the record's
        invocation gave."""
        kept = itertools.chain((entry[2] for entry in self._replayed), self._results)
        if any(k.result.task.key == key and k.result.stop == STOP_SKIPPED for k in kept):
            return True
        given = self.done.get(key)
        return given is not None and given.stop == STOP_SKIPPED

    def _lost(self, item: ArrivalItem, mark: str | int | NoticeMark | DeadlineMark | None) -> bool:
        """Whether `item`, which the record marks with `mark`, can no longer be available from the
        record: of a row the run carried, it or its task's result was given, and it is not; of any
        other result, row or question, its task started in this invocation, so what it gives is
        new, or its result was given and the item is not; of an outcome or a deadline, it was
        given and is not."""
        if item.notice is not None or item.deadline is not None:
            return self._given_item(item) and not self._from_record(item, mark)
        if self._carried_row(item):
            return (self._given_item(item) or item.key in self.done) and not self._from_record(item, mark)
        return item.key in self._started_keys or (item.key in self.done and not self._from_record(item, mark))

    def _close_arrivals(self, made: Arrivals) -> None:
        """Flow code closes `made`, in any flow call: one that is open is closed, and so is each
        open `EmittedRows` it reads; a read of it that waits ends. Then the task of each source on
        which it still waited, an open `EmittedRows` or a result it did not give, in the order of
        its sources, is cancelled when it is `cancel_unawaited`, has a creator and no flow call waits for
        it any more, as closing an `EmittedRows` cancels one."""
        if made._state != "open":
            return
        pending = [
            source.key
            for source in made._sources
            if (source.result or source._rows is not None) and self._next_of(made, source) is not None
        ]
        made._state = "closed"
        made._answer()
        for source in made._sources:
            if source._rows is not None and source._rows._state == "open":
                source._rows._state = "closed"
        for key in pending:
            if key in self._creators and not self._waited_for(key):
                self._cancel_task(key)

    # --- time boxes ----------------------------------------------------------------

    def time_box(self) -> TimeBox:
        """The time box the code of the flow call whose code runs is in (`contraagent.time_box()`):
        the innermost box it entered, in its own code or in the code that started it; at the top
        level, the run's box. The run's box is a box of that flow call, made once, as its next
        number, at the run's deadline in this invocation (`FlowRun.run_deadline`), of which the run
        records nothing; in a run with no deadline its deadline is None, and it gives nothing as a
        source. RuntimeError outside the code of a flow call. Taking the run's box is a step of the
        run (`steps`, `deadline`, with no seconds)."""
        call = _call.get()
        if call is None or self.calls.get(call.id) is not call:
            raise RuntimeError("contraagent.time_box() can be called only in the code of an async flow that a run drives")
        inside = _boxes.get()
        if inside:
            return inside[-1]
        if call._run_box is None:
            with steps.noted("deadline", driver=self, seconds=None, within=None) as note:
                call._run_box = self._run_box(call)
                note.answer = call._run_box
        return call._run_box

    def _run_box(self, call: FlowCall) -> TimeBox:
        """The run's box as the flow call `call` takes it (`time_box`), within its step."""
        when = self._run.run_deadline()
        box = TimeBox._of(deadline=when, deadline_s=None, deadline_at=math.inf, driver=self)
        box._entered = True
        if when is not None:
            box.deadline_at = time.monotonic() + (when - self._now()).total_seconds()
            self._made_box(box, call)
        return box

    def _made_box(self, box: TimeBox, call: FlowCall) -> None:
        """`box` is the next box of `call`, with its deadline: a source of an `Arrivals` from now on."""
        number = len(call._deadlines)
        box._call_id, box._number = call.id, number
        box._item = ArrivalItem("", deadline=(call.id, number))
        call._deadlines.append(box)
        self._deadlines.append(box)

    def _enter(self, box: TimeBox) -> None:
        """`async with box`: the flow call whose code runs enters `box`, which fixes its deadline
        (see `TimeBox`), as its next box. On a resume, a box the same flow call entered as its same
        number in an earlier invocation keeps the deadline recorded then, when `[run] deadline_from`
        keeps it (`FlowRun.deadline_time`); the run records the deadline of a new one before the box
        exists, and when it cannot, the error reaches the flow code and no box is made. The deadline
        is never later than that of the box the code is in, the run's at the top level, nor, for a
        shield box, than the end of the run's grace window, whatever box the code is in (`within`).
        The tasks the block creates, and the flow calls it starts, are held to it (`_enqueue`).
        RuntimeError outside the code of a flow call, and for a box entered before. A step of the run
        (`steps`, `deadline`)."""
        call = _call.get()
        if call is None or self.calls.get(call.id) is not call:
            raise RuntimeError("`async with contraagent.time_box(...)` can be entered only in the code of an async flow that a run drives")
        if box._entered:
            raise RuntimeError(f"the time box {box.name or 'of the run'} was entered already: a box is entered once")
        inside = _boxes.get()
        if box.shield:
            within, bound = self._run.grace_end(), self._queue.hard_stop_at if self._queue is not None else None
        elif inside:
            within, bound = inside[-1].deadline, inside[-1].deadline_at
        else:
            run = self._queue.time_box if self._queue is not None else None
            within, bound = self._run.run_deadline(), run.deadline_at if run is not None else None
        with steps.noted("deadline", driver=self, seconds=box.deadline_s, within=within) as note:
            self._fix(box, call, within, math.inf if bound is None else bound)
            note.answer = box
        self._record(call)
        box._token = _boxes.set((*inside, box))
        try:
            self._on_flow_call("time_box", call)
        except Exception:
            _logger.exception("on_flow_call('time_box') of flow call %s raised", call.id)

    def _fix(self, box: TimeBox, call: FlowCall, within: datetime | None, bound: float) -> None:
        """`_enter`, within its step: fix the deadline of `box`, entered in `call`, no later than
        `within`, which is `bound` on the queue's clock (`time.monotonic()`): a box capped there is
        held to that very instant, so the box it is in, which comes first, names a deferral then."""
        assert box.deadline_s is not None
        number = len(call._deadlines)
        now = self._now()
        recorded = self._run.deadline_time(call.id, number)
        own = recorded if recorded is not None else now + timedelta(seconds=box.deadline_s)
        when = min(own, within) if within is not None else own
        if recorded is None:
            with not_flow_code():  # contraagent's own work: the record on disk
                self._run.deadline(call.id, number, when)
        box.deadline, box.name, box._entered = when, f"{call.id}#{number}", True
        capped = within is not None and own >= within and math.isfinite(bound)
        box.deadline_at = bound if capped else min(time.monotonic() + (when - now).total_seconds(), bound)
        self._made_box(box, call)
        call.time_boxes.append(box)

    def _leave(self, box: TimeBox, error: BaseException | None) -> bool:
        """The block of `async with box` ended, with `error` or none: the code after it is in the box
        it was in before. Whether the box catches `error` (`_catches`): then the box is
        `expired`, and the run is told (`on_flow_call("time_box")`)."""
        token, box._token = box._token, None
        if token is not None:
            try:
                _boxes.reset(token)
            except ValueError:  # left in another context than it was entered in: that context ends with it
                pass
        if error is None or not self._catches(box, error):
            return False
        box.expired = True
        call = self.calls.get(box._call_id)
        if call is not None:
            try:
                self._on_flow_call("time_box", call)
            except Exception:
                _logger.exception("on_flow_call('time_box') of flow call %s raised", call.id)
        return True

    @staticmethod
    def _catches(box: TimeBox, error: BaseException) -> bool:
        """Whether `box` catches `error` (`Task.lean`'s `TimeBox.catches`): a
        `TaskDeferred` whose cause names `box`, or a group of exceptions each of which is one. A
        deferral by another box, by the run's deadline or its grace window, for a resting credential
        or for the run spend cap names no box or another one."""

        def own(exc: BaseException) -> bool:
            cause = exc.result.cause if isinstance(exc, TaskDeferred) else None
            return box.name is not None and cause is not None and cause.time_box == box.name

        if isinstance(error, BaseExceptionGroup):
            return error.split(own)[1] is None
        return own(error)

    def _fresh(self, deadlines: Iterable[TimeBox]) -> list[TimeBox]:
        """The deadlines of `deadlines` that were not given, each once."""
        seen: set[ArrivalItem] = set()
        out: list[TimeBox] = []
        for made in deadlines:
            if made._item not in self._gave and made._item not in seen:
                seen.add(made._item)
                out.append(made)
        return out

    def _due(self, due: list[TimeBox]) -> bool:
        """Give the flow code the deadlines `due`, each as its item, in their order (`gave`), and
        wake each `Arrivals` that waits with one of them as a source: its flow code asks it again,
        its flow call's frontier as it was. Whether any was given."""
        for made in due:
            self._gave.setdefault(made._item, len(self._gave))
        for arrived in self._arrivals:
            if arrived._waits() and any(source.deadline in due for source in arrived._sources):
                call = arrived._call
                with self._loop.caused_by(_Led(call.frontier, frozenset(call._received))):
                    arrived._answer()
        return bool(due)

    def _tick(self) -> bool:
        """Read the clock: each deadline whose time passed by the reading and that was not given
        is given (`_due`). Whether any was."""
        now = self._now()
        return self._due(self._fresh(made for made in self._deadlines if made.deadline is not None and made.deadline <= now))

    def _due_recorded(self) -> bool:
        """Let the records of the `Arrivals` give the deadlines they name, without the clock: each
        deadline not given that an open `Arrivals` that follows its record waits for at its place,
        the record naming its item there with its mark, the item the next of one of its sources
        (`_offers`), is given (`_due`). Whether any was."""

        def recalled(made: TimeBox) -> bool:
            for arrived in self._arrivals:
                place = len(arrived._taken)
                if arrived._state != "open" or not arrived._follows or place >= len(arrived._record):
                    continue
                item, mark = arrived._record[place]
                if item == made._item and same_mark(mark, DeadlineMark(made._number)) and self._offers(arrived, item):
                    return True
            return False

        return self._due(self._fresh(made for made in self._deadlines if recalled(made)))

    def _undue(self) -> bool:
        """Whether a deadline flow code made was not given yet."""
        return any(made._item not in self._gave for made in self._deadlines)

    def _give_due(self) -> bool:
        """Give the deadlines that are due, while one was not given (`_undue`): those the records
        name (`_due_recorded`), then those whose time passed (`_tick`). Whether any was."""
        if not self._undue():
            return False
        recorded = self._due_recorded()
        return self._tick() or recorded

    def _deadline_pending(self) -> bool:
        """Whether an open `Arrivals` has a deadline as a source that was not given: the clock gives
        it once its time passes, and so may answer the flow call that reads the `Arrivals`."""
        return any(
            arrived._state == "open" and any(s.deadline is not None and s.deadline._item not in self._gave for s in arrived._sources)
            for arrived in self._arrivals
        )

    def _arm(self) -> None:
        """Wake the queue as the first deadline that was not given passes (`_wake_soon`), by a
        timer of the event loop in place of the one before, so that its next pass reads the clock
        then."""
        if self._timer is not None:
            self._timer.cancel()
            self._timer = None
        left = [made.deadline for made in self._deadlines if made.deadline is not None and made._item not in self._gave]
        if left and self._main is not None:
            delay = (min(left) - self._now()).total_seconds()
            self._timer = self._main.call_later(max(0.0, delay), self._wake_soon)

    def _enqueue(self, task: Task, call: FlowCall | None) -> None:
        if task.key in self._queued_keys or task.key in self.done:
            return
        boxes = _boxes.get() if call is not None else ()
        if boxes and not task.time_boxes:
            task = replace(task, time_boxes=boxes)
        self._queued_keys[task.key] = (
            (tuple(int(n) for n in call.id.split(".")), next(call._queued)) if call is not None else ((), len(self._queued_keys))
        )
        self._open.add(task.key)
        if self._queue is not None:
            self._queue.extend([task])
            self._cancel_recorded(task.key)
        else:
            self._outbox.append(task)

    def _on_run(self, context: contextvars.Context, cause: Cause) -> Cause:
        """`FlowLoop`'s `on_run`: what led to the callback (a `_Led`) reaches the flow call the
        callback runs in: its keys reach its frontier, its past what the flow call received. A
        callback in the flow call's own context is a step of it: it resumes, its frontier
        becomes what reached it, and what the step schedules is led by its frontier and all it
        received."""
        call = context.get(_call)
        self._step = call if call is not None and context is call._context else None
        if call is None:
            return cause
        led = cause if isinstance(cause, _Led) else _Led()
        call._reached.update(dict.fromkeys(led.keys))
        call._received |= led.past
        if context is call._context:  # its Task runs every step in this context, and nothing else does
            last = ((sys.maxsize,), 0)  # a key queued elsewhere: after, in the order it came
            call.frontier = tuple(sorted(call._reached, key=lambda key: self._queued_keys.get(key, last)))
            call._reached = {}
            return _Led(call.frontier, frozenset(call._received))
        return cause

    def _slow(self, context: contextvars.Context | None, elapsed: float) -> None:
        """A callback of the flow loop ran for `elapsed` seconds (past `slow_step_s`): a step
        of the flow call of its context; with no context, a whole drain."""
        call = context.get(_call) if context is not None else None
        if call is not None:
            _logger.warning(
                "flow call %s (%s) ran %.1fs between two waits on the event loop's thread; heavy work belongs in a Python task",
                call.id,
                call.function,
                elapsed,
            )
        else:
            _logger.warning(
                "flow code has run %.1fs on the event loop's thread without waiting for a task; heavy work belongs in a Python task",
                elapsed,
            )

    # --- flow calls ------------------------------------------------------------

    def _create(self, nxt: _Next) -> asyncio.Task[Any]:
        """Create the Task of `nxt.coro` on the flow loop, as the flow call `nxt` says."""
        self._next = nxt
        try:
            return self._loop.create_task(nxt.coro)
        finally:
            self._next = None

    def _make_task(self, coro: Any, *, name: str | None = None, context: contextvars.Context | None = None) -> asyncio.Task[Any]:
        """`FlowLoop.create_task`: every Task is a new flow call, numbered in its parent (the
        flow call whose code creates it), which creating it puts on record (`_record`)."""
        nxt = self._next if self._next is not None and self._next.coro is coro else None
        self._next = None
        parent = _call.get()
        if nxt is not None and nxt.top:
            parent = None
        if parent is not None and self.calls.get(parent.id) is not parent:
            parent = None  # a flow call of another driver is no parent here: a top flow call
        if parent is not None:
            self._record(parent)
        code = _code(coro)
        call_id = f"{parent.id}.{next(parent._children)}" if parent is not None else str(next(self._tops))
        call = FlowCall(
            id=call_id,
            parent=parent,
            function=_function(coro, code),
            site=_site(parent) if parent is not None else None,
            frontier=parent.frontier if parent is not None else (),
        )
        if parent is not None:  # what its parent had received is what it can be given
            call._received = set(parent._received)
        context = context.copy() if context is not None else contextvars.copy_context()
        context.run(_call.set, call)
        self.calls[call.id] = call
        self._running += 1
        call._top = parent._top if parent is not None else call
        if call._top is not None:
            call._top._tree += 1
        self._made = call
        try:
            self._on_flow_call("create", call)
        except Exception as error:  # the child does not run; the parent receives the error
            coro.close()
            coro = _raise(error)
        if parent is None:  # a top flow call is always on record
            self._record(call)
        call.coro = coro
        call._context = context
        task = FlowTask(
            coro, loop=self._loop, name=name, context=context, observed=lambda t, at_once, call=call: self._observe(call, at_once)
        )
        call.task = task
        # In an empty context: the driver's own callback reaches no flow call.
        task.add_done_callback(lambda t, call=call: self._task_done(call, t), context=contextvars.Context())
        return task

    def _shows(self, call: FlowCall, state: FlowState, error: BaseException | None) -> bool:
        """Whether the end of `call` is something to see: an error of its own, or the error
        the driver closed it with. A task's outcome that `answer` raised at an await and that
        passed through unchanged is not: the task's own record says it."""
        return error is not None and self._outcomes.get(id(error)) is not error

    def _raised_at(self, call: FlowCall, error: BaseException) -> Frame | None:
        """Where `error` left the code of `call`, which ends with it: the innermost frame
        in its traceback of a coroutine of flow code (`CO_COROUTINE`: its own coroutine and
        the coroutines it awaited), above contraagent's own code (a task call's `await`, the
        driver) and before the frames of the child flow call it came from. A function that
        is not a coroutine (a helper, a library's) is passed over, so an exception raised in
        it is at the line of the coroutine that called it.

        An exception that passes from a child flow call to its parent keeps the child's
        traceback after the parent's own frames (a Task's exception is raised again at its
        `await` with the traceback it ended with). So each flow call that ends `raised`
        keeps the length of that traceback on its own record (`_traceback_len`), and its
        parent, which ends with the same exception object, leaves out that many frames from
        the end. The child is found among the parent's own children that ended `raised`
        (`_raised_children`), not through a map from exceptions: the records hold what they
        are about, and nothing is keyed by an object's identity. An exception that came from
        a flow call that is not a child (a Task its sibling created) is read whole."""
        entries: list[TracebackType] = []
        tb = error.__traceback__
        while tb is not None:
            entries.append(tb)
            tb = tb.tb_next
        call._traceback_len = len(entries)
        own = entries
        child = next((c for c in reversed(call._raised_children) if c.error is error), None)
        if child is not None and child._traceback_len < len(entries):
            own = entries[: len(entries) - child._traceback_len]
        found = None
        for tb in own:
            code = tb.tb_frame.f_code
            if contraagent_file(code.co_filename):  # a task call's await, the driver: below flow code
                break
            if code.co_flags & inspect.CO_COROUTINE and flow_code(code.co_filename):
                module = tb.tb_frame.f_globals.get("__name__", "")
                function = f"{module}.{code.co_qualname}" if module else code.co_qualname
                found = Frame(function=function, file=code.co_filename, line=tb.tb_lineno or code.co_firstlineno)
        return found

    def _own(self, error: BaseException) -> bool:
        """Whether `error` is an exception of flow code's own: not what `answer` raised at an
        await of a task (a `TaskFailed`, a `TaskDeferred`); an exception group is when any
        exception in it is."""
        if isinstance(error, BaseExceptionGroup):
            return any(self._own(inner) for inner in error.exceptions)
        return self._outcomes.get(id(error)) is not error

    def flow_errors(self) -> list[FlowCall]:
        """The flow errors, one per exception, in creation order: each flow call that raised
        an exception of flow code's own (not a task's `TaskFailed` or `TaskDeferred` passing
        through), the first to end with it, whether or not a parent caught it
        (`asyncio.gather(..., return_exceptions=True)`); and each top flow call that raised
        any other exception, or was closed with an error (it waited for what nothing would
        answer, or the run ended past its grace window before it returned, `finish`). An
        exception of flow code's own is a bug or a broken rule (`TooManyPasses`), never an
        outcome to tolerate. One that reached a top flow call is listed once, for the flow
        call it started in, whose `raised_at` is where."""
        return [
            c
            for c in self.calls.values()
            if c._own_error
            or (
                c.parent is None
                and c.error is not None
                and c.state != "returned"
                and not any(own.error is c.error for own in self._own_errors)
            )
        ]

    def _record(self, call: FlowCall) -> None:
        """Put `call` on record (`on_flow_call("start", call)`), once: at the first thing it
        does that a run shows. Its parent is on record already: creating it put it there."""
        if call.recorded:
            return
        call.recorded = True
        try:
            self._on_flow_call("start", call)
        except Exception:
            _logger.exception("on_flow_call('start') of flow call %s raised", call.id)

    def _task_done(self, call: FlowCall, task: asyncio.Task[Any]) -> None:
        if call.state != "running":
            return
        if task.cancelled():
            self._end(call, "closed", error=call._stopped)
            return
        error = task.exception()
        if error is not None:
            self._end(call, "closed" if call._closing else "raised", error=error)
        else:
            self._end(call, "closed" if call._closing else "returned", value=task.result())

    def _end(self, call: FlowCall, state: FlowState, *, value: Any = None, error: BaseException | None = None) -> None:
        call.state = state
        call.value = value
        call.error = error
        call.ended_at = time.time()
        if state == "returned":
            try:
                self._used.update(self._holds(value))
            except Exception:
                _logger.exception("holds() of what flow call %s returned raised", call.id)
        if state == "raised" and error is not None:
            call.raised_at = self._raised_at(call, error)
            call.raised_by = failed_key(error)
            if call.parent is not None:
                call.parent._raised_children.append(call)
            if self._own(error) and not any(c.error is error for c in self._own_errors):
                call._own_error = True
                self._own_errors.append(call)
        self._running -= 1
        for rows in call._rows:  # closed as their flow call ends, which cancels nothing by itself
            if rows._state == "open":
                rows._state = "closed"
                rows._waiter = None  # its code does not run again: the read that waits stays as it is
        for made in call._arrivals:  # the same
            if made._state == "open":
                made._state = "closed"
                made._waiter = None
        for asks in call._asks:  # the same
            if asks._state == "open":
                asks._state = "closed"
                asks._waiter = None
        if self._shows(call, state, error):
            self._record(call)
        top = call._top
        if top is not None:
            top._tree -= 1
        if call is not top:
            self._ended(call)
        if top is not None and top._tree == 0 and top.state != "running":
            top.unawaited = self._unused(top.id)
            self._ended(top)
        if state in _LETS_GO:
            for key in sorted(call._cancel_unawaited_keys):
                self._cancel_unwaited(key)

    def _observe(self, child: FlowCall, at_once: bool) -> None:
        """Flow code got the value of `child`, a flow call that ended (`FlowTask`): what
        `child` had received reaches the flow call whose code runs, and so does its frontier
        when nothing else brings it. An `await` of a child that had ended before it does not
        resume the flow call: as an await of a result given before, it resumes it at once,
        by the child's frontier. `gather` collecting the child's value in a done callback
        brings its frontier to the next resume; `gather` of items that had all ended collects
        them in the step that calls it, and their frontiers join the flow call's at once. In
        a step that a callback of the child resumed, the cause already brought both."""
        call = _call.get()
        if call is None or call is child:
            return
        call._received |= child._received
        if self._step is not call:  # a callback in its context: the next resume brings it
            call._reached.update(dict.fromkeys(child.frontier))
            return
        if at_once:  # an await that did not suspend: a resume by the child's end, at once
            call.frontier, call._reached = child.frontier, {}
        else:  # got in a step without a resume (`gather` of items that had all ended), or one that brought it
            last = ((sys.maxsize,), 0)
            call.frontier = tuple(sorted({*call.frontier, *child.frontier}, key=lambda key: self._queued_keys.get(key, last)))
        self._loop.set_cause(_Led(call.frontier, frozenset(call._received)))

    def _ended(self, call: FlowCall) -> None:
        try:
            self._on_flow_call("end", call)
        except Exception:
            _logger.exception("on_flow_call('end') of flow call %s raised", call.id)

    def _cancel_unwaited(self, key: str) -> None:
        """Cancel the `cancel_unawaited` task of `key` when the flow call that created it returned
        or was closed (`_LETS_GO`) and no flow call waits for it: no await of it goes on, no
        `EmittedRows` of it is open and no open `Arrivals` waits for its result."""
        creator = self._creators.get(key)
        if creator is None or creator.state not in _LETS_GO or key in self.done:
            return
        if self._waited_for(key):
            return
        self._cancel_task(key)

    def _cancel_task(self, key: str) -> None:
        """Cancel the `cancel_unawaited` task of `key` for the reason `unawaited`: it has no creator any
        more. The flow calls that make the cancel are those that created the task or waited for it
        (`_cause`). What recording the cancel raises is logged, and the task runs on."""
        del self._creators[key]
        cause = self._cause(call for call in self.calls.values() if key in call._cancel_unawaited_keys)
        try:
            self._tell_cancel(key, UNAWAITED, cause)
        except Exception as exc:  # no flow code asked: the task runs on, and its result is given
            _logger.warning("[flow] the cancel of %s could not be recorded (%s: %s); it runs on", key, type(exc).__name__, exc)

    def _cause(self, calls: Iterable[FlowCall]) -> CancelCause:
        """The cause of a cancel that `calls` make, by the rule of a resume: `redone` when a result
        that a resume redoes (`_redone`) had reached one of them (`received`), else `flow`. The
        causal past holds whatever led to a flow call's close or to its code's close of a reader, so
        a cancel that what the invocation met (its time, a failure) decided is never taken for one
        that holds in every later invocation; one that flow code would have made all the same, after
        an unrelated failure or deferral reached the flow call, is taken for one a resume redoes,
        and a resume runs its task again."""
        return REDONE if any(self._redone(k) for call in calls for k in call._received) else FLOW

    def _redone(self, key: str) -> bool:
        """Whether a resume redoes the result of `key` given to the flow code, for it runs the task
        again, so that the result may differ: a cancel of cause `redone`; not another cancel in
        force (`FlowRun.cancel_of`), which a resume keeps, whatever the attempt ended with; else a
        result that is not ok (deferred, failed), a partial one, or one of a task declared
        `on_resume="run_again"`. An ok result a resume skips, and keeps."""
        result = self.done.get(key)
        if result is None:
            return False
        if key in self._redone_cancels:
            return True
        if self._run.cancel_of(key) is not None:
            return False
        return not result.ok or result.stop == STOP_PARTIAL or result.task.on_resume == "run_again"

    def _cancel_recorded(self, key: str) -> None:
        """Cancel on the queue the task of `key`, which the driver just queued, when the run
        holds a cancel of it (`FlowRun.cancel_of`): it leaves the queue before any pass may start it."""
        if self._run.cancel_of(key) is not None:
            self._tell_cancel(key, UNAWAITED, FLOW)

    def _tell_cancel(self, key: str, reason: str, cause: CancelCause) -> bool:
        """Cancel the task of `key` for `reason`, of `cause`: the run records it (`FlowRun.cancel`),
        then the queue is told (`WorkQueue.cancel`; before `attach`, as it attaches). Whether the
        cancel holds; what recording it raises, and nothing was cancelled. A cancel in force keeps
        its reason and its cause: the run records nothing then."""
        fresh = self._run.cancel_of(key) is None
        with not_flow_code():  # contraagent's own work, not the flow step's (`FlowLoop.slow_s`)
            if not self._run.cancel(key, reason, cause):
                return False
        if fresh and cause == REDONE:
            self._redone_cancels.add(key)
        if self._queue is not None:
            self._queue.cancel(key)
        else:
            self._to_cancel.append(key)
        return True

    def cancel(self, key: str, reason: str) -> bool:
        """Cancel the task of `key` for `reason`, flow code's (`Pending.cancel`): the run records the
        cancel before the queue is told, and the result the flow code gets of the task is the
        cancel. Its cause follows the rule of a resume (`_cause`): `redone` when the flow call whose
        code cancels had received a result that a resume redoes, else `flow`. Whether the cancel
        holds: False when it is late, the task's result having come, or the run is stopping, and
        nothing changed. What recording it raises reaches flow code, and nothing was cancelled. A
        step of the run (`steps`, `cancel`)."""
        call = _call.get()
        cause = self._cause(() if call is None else (call,))
        with steps.noted("cancel", driver=self, key=key, reason=reason) as note:
            note.answer = self._tell_cancel(key, reason, cause)
            return note.answer

    def _cancel_kept(self, key: str) -> bool:
        """Whether the run holds a cancel of the task of `key` that holds in every later invocation:
        one of cause `flow`, of this invocation or of an earlier one. False for one of cause
        `redone`, which holds in this invocation only, and when the run holds none."""
        return self._run.cancel_of(key) is not None and key not in self._redone_cancels


@dataclass(frozen=True)
class _Led:
    """What led to a callback of the flow loop (its `Cause`): `keys`, the results that reached
    it, which make the frontier of the flow call it resumes; `past`, every result that had
    reached the flow call whose step scheduled it (`FlowDriver.received`)."""

    keys: tuple[str, ...] = ()
    past: frozenset[str] = frozenset()


class _Wait(collections.abc.Coroutine[Any, Any, Any]):
    """What `FlowDriver.wait` returns: a coroutine over the generator of
    `FlowDriver._waiting`, run once, by `await` or by a Task's `send` and `throw`."""

    __slots__ = ("_steps", "_used")

    def __init__(self, steps: Generator[Any, Any, Any]) -> None:
        self._steps = steps
        self._used = False

    def __await__(self) -> Generator[Any, Any, Any]:
        if self._used:
            raise RuntimeError("cannot reuse an awaited FlowDriver.wait(): call wait() again")
        self._used = True
        return self._steps

    def send(self, value: Any) -> Any:
        self._used = True
        return self._steps.send(value)

    def throw(self, typ: Any, val: Any = None, tb: Any = None) -> Any:
        self._used = True
        if val is None and tb is None:
            return self._steps.throw(typ)
        return self._steps.throw(typ, val, tb)

    def close(self) -> None:
        self._steps.close()


EmittedState = Literal["open", "ended", "closed"]


class EmittedRows[Row]:
    """The rows one task emits while it runs, as flow code reads them: `async for row in
    rows` gives each row once, in the order the task emitted them, from the first, and ends
    once the task's result is given, whatever the task ended with; the result, or the
    failure, comes through `await` of the task. Every `EmittedRows` of a task reads all of
    its rows. It is read in the flow call that created it: RuntimeError in another.

    `async with rows:` closes it as the block ends, `await rows.aclose()` at once: closing
    it before its end cancels a task called with `.options(cancel_unawaited=True)` that no
    flow call waits for any more. One left open, as a `break` leaves it, closes as its
    flow call ends, and the end of the flow call, returned or closed, cancels such a task.
    Given to an `Arrivals` (`contraagent.arrivals`), it is
    read through the `Arrivals` alone, and closed through it while it is open: a read of it, or
    closing it then, raises RuntimeError.

    `key`: the task's. `state`: `open`; `ended`, once it gave every row and the task's
    result was given; or `closed` before that. `taken`: how many rows it gave. `numbers`:
    the number of each row it gave, in that order, from 0. `id`: its number in the run, in
    the order flow code created them."""

    _driver: FlowDriver
    _id: int
    _key: str
    _call: FlowCall
    _taken: int
    _numbers: list[int]
    _state: EmittedState
    # The future of the row its flow code waits for; None when it does not wait.
    _waiter: asyncio.Future[int | None] | None
    # The `Arrivals` it is a source of, which reads it in its place; None when it has none.
    _read_by: Arrivals | None

    def __init__(self) -> None:
        raise TypeError("an EmittedRows is what reading a task's emitted rows returns; it is not built by hand")

    @classmethod
    def _of(cls, driver: FlowDriver, number: int, key: str, call: FlowCall) -> EmittedRows[Row]:
        rows = object.__new__(cls)
        rows._driver, rows._id, rows._key, rows._call = driver, number, key, call
        rows._taken, rows._numbers, rows._state, rows._waiter, rows._read_by = 0, [], "open", None, None
        return rows

    @property
    def id(self) -> int:
        return self._id

    @property
    def key(self) -> str:
        return self._key

    @property
    def state(self) -> EmittedState:
        return self._state

    @property
    def taken(self) -> int:
        return self._taken

    @property
    def numbers(self) -> tuple[int, ...]:
        return tuple(self._numbers)

    def __repr__(self) -> str:
        return f"EmittedRows({self._key!r}, {self._state}, taken={self._taken})"

    def __aiter__(self) -> EmittedRows[Row]:
        return self

    async def __anext__(self) -> Row:
        got = self._driver._next_row(self)
        if isinstance(got, asyncio.Future):
            try:
                number = await got
            finally:
                if self._waiter is got:
                    self._waiter = None
        else:
            number = got
        if number is None:
            raise StopAsyncIteration
        return self._driver._run.row_value(self._key, number)

    async def aclose(self) -> None:
        """Stop reading the rows (see the class docstring); a read that waits for the next row ends."""
        self._driver._close_rows(self)

    async def __aenter__(self) -> EmittedRows[Row]:
        return self

    async def __aexit__(self, typ: type[BaseException] | None, value: BaseException | None, tb: TracebackType | None) -> None:
        await self.aclose()

    def _waits(self) -> bool:
        """Whether its flow code waits for its next row."""
        return self._waiter is not None and not self._waiter.done()

    def _take(self) -> int:
        """Take the next row: its number."""
        number = self._taken
        self._taken += 1
        self._numbers.append(number)
        return number

    def _answer(self, number: int | None) -> None:
        """Give the read that waits the row of `number`, or the end of the rows (None)."""
        waiter, self._waiter = self._waiter, None
        if waiter is not None and not waiter.done():
            waiter.set_result(number)


class SentNotice:
    """A notice flow code sent a task (`Pending.notify(text, id=...)`): `key`, the task's key;
    `id`, the id flow code gave it (None for none); `text`.

    `await sent.outcome()` gives what became of it, one of `handed` (a session of the task took
    it), `untaken` (its life ended before any session took it), or the refusal it got as it was
    sent: `ended` (the task ended), `full` (its life holds `max_notices` notices), `long` (longer
    than `max_notice_length`), `reused` (its id took effect in the life with another text). The
    outcome is decided once and stays: at once for a refusal, as a session takes the notice, and
    as the task ends at the latest, so a wait for it waits for the task as an await of the task
    does, and queues nothing. Each call returns a new awaitable, awaited once.

    It is a source of an `Arrivals` too (`contraagent.arrivals(sent, ...)`, `Arrivals.add`): its one
    item is the outcome, given as the run knows it, and `item` is the `SentNotice` itself, whose
    `outcome()` then answers at once. A resume that follows the record gives an outcome from it
    while the notice is the one the record marks (`contraagent docs tasks`, notices)."""

    _driver: FlowDriver
    _handle: int
    _key: str
    _place: int
    _id: str | None
    _text: str

    def __init__(self) -> None:
        raise TypeError("a SentNotice is what Pending.notify() returns; it is not built by hand")

    @classmethod
    def _of(cls, driver: FlowDriver, handle: int, key: str, place: int, id: str | None, text: str) -> SentNotice:
        sent = object.__new__(cls)
        sent._driver, sent._handle, sent._key, sent._place, sent._id, sent._text = driver, handle, key, place, id, text
        return sent

    @property
    def key(self) -> str:
        return self._key

    @property
    def id(self) -> str | None:
        return self._id

    @property
    def text(self) -> str:
        return self._text

    def __repr__(self) -> str:
        named = f", id={self._id!r}" if self._id is not None else ""
        return f"SentNotice({self._key}#{self._place}{named})"

    def outcome(self) -> Coroutine[Any, Any, Outcome]:
        """What became of the notice (see the class docstring): awaited in an async flow that a
        run drives, at once when the run knows it. RuntimeError, as it is awaited, outside a flow
        call while the run knows none."""
        return _Wait(self._driver._await_outcome(self))


class Ask[Question]:
    """One question a running task asked, as flow code reads it from an `Asks`: `question`, an
    instance of the model its kind asks with (`agent_task(asks=)`), and `answer(value)`, which
    sends the task the answer, an instance of the model its kind is answered with
    (`agent_task(answers=)`). `key`: the task's; `number`: the question's, from 0 in the order
    the task asked them."""

    _driver: FlowDriver
    _key: str
    _number: int
    _question: Question

    def __init__(self) -> None:
        raise TypeError("an Ask is what reading a task's questions gives; it is not built by hand")

    @classmethod
    def _of(cls, driver: FlowDriver, key: str, number: int, question: Question) -> Ask[Question]:
        ask = object.__new__(cls)
        ask._driver, ask._key, ask._number, ask._question = driver, key, number, question
        return ask

    @property
    def key(self) -> str:
        return self._key

    @property
    def number(self) -> int:
        return self._number

    @property
    def question(self) -> Question:
        return self._question

    def __repr__(self) -> str:
        return f"Ask({self._key!r}, {self._number})"

    def answer(self, value: Any) -> None:
        """Send the task `value`, the answer to this question: the task's notices log records it
        at once, as a notice of flow code that names the question, and the session that asked is
        handed it as it asks for the answer. It returns at once, and nothing. Once.
        RuntimeError for a second answer, or for one to a question the run answered with no value
        because no flow call read the task's questions as it came or nothing else could answer
        it; TypeError for a value that is not an instance of the kind's `answers` model; OSError
        when the notices log cannot be written (a full disk): the question then stays
        unanswered, and may be answered again."""
        self._driver._answer_question(self._key, self._number, value)


class Asks[Question]:
    """The questions one task's coding agent asks flow code while the task runs, as flow code
    reads them: `async for ask in asks` gives each question once, as an `Ask`, in the order the
    task asked them, from the first, and ends once the task's result is given, whatever the task
    ended with. Every `Asks` of a task reads all of its questions. It is read in the flow call
    that created it: RuntimeError in another. Reading the questions waits for no task: the task's
    result comes through `await` of the task.

    `async with asks:` closes it as the block ends, `await asks.aclose()` at once; closing it
    cancels nothing. One left open, as a `break` leaves it, closes as its flow call ends.

    `key`: the task's. `state`: `open`; `ended`, once it gave every question and the task's
    result was given; or `closed` before that. `taken`: how many questions it gave. `numbers`:
    the number of each question it gave, in that order, from 0. `id`: its number in the run, in
    the order flow code created them.

    It is a source of an `Arrivals` too (`contraagent.arrivals`), which reads it in its place: each
    question is an item, and while the `Arrivals` is open the run does not answer a question with
    no value as no flow call reads it."""

    _driver: FlowDriver
    _id: int
    _key: str
    _call: FlowCall
    # The task whose questions it reads, which an `Arrivals` that reads it queues.
    _task: Task
    _taken: int
    _numbers: list[int]
    _state: EmittedState
    # The future of the question its flow code waits for; None when it does not wait.
    _waiter: asyncio.Future[int | None] | None

    def __init__(self) -> None:
        raise TypeError("an Asks is what reading a task's questions returns; it is not built by hand")

    @classmethod
    def _of(cls, driver: FlowDriver, number: int, key: str, call: FlowCall, task: Task) -> Asks[Question]:
        asks = object.__new__(cls)
        asks._driver, asks._id, asks._key, asks._call, asks._task = driver, number, key, call, task
        asks._taken, asks._numbers, asks._state, asks._waiter = 0, [], "open", None
        return asks

    @property
    def id(self) -> int:
        return self._id

    @property
    def key(self) -> str:
        return self._key

    @property
    def state(self) -> EmittedState:
        return self._state

    @property
    def taken(self) -> int:
        return self._taken

    @property
    def numbers(self) -> tuple[int, ...]:
        return tuple(self._numbers)

    def __repr__(self) -> str:
        return f"Asks({self._key!r}, {self._state}, taken={self._taken})"

    def __aiter__(self) -> Asks[Question]:
        return self

    async def __anext__(self) -> Ask[Question]:
        got = self._driver._next_ask(self)
        if isinstance(got, asyncio.Future):
            try:
                number = await got
            finally:
                if self._waiter is got:
                    self._waiter = None
        else:
            number = got
        if number is None:
            raise StopAsyncIteration
        return Ask._of(self._driver, self._key, number, self._driver._run.question_value(self._key, number))

    async def aclose(self) -> None:
        """Stop reading the questions (see the class docstring); a read that waits for the next one ends."""
        self._driver._close_asks(self)

    async def __aenter__(self) -> Asks[Question]:
        return self

    async def __aexit__(self, typ: type[BaseException] | None, value: BaseException | None, tb: TracebackType | None) -> None:
        await self.aclose()

    def _waits(self) -> bool:
        """Whether its flow code waits for its next question."""
        return self._waiter is not None and not self._waiter.done()

    def _take(self) -> int:
        """Take the next question: its number."""
        number = self._taken
        self._taken += 1
        self._numbers.append(number)
        return number

    def _answer(self, number: int | None) -> None:
        """Give the read that waits the question of `number`, or the end of the questions (None)."""
        waiter, self._waiter = self._waiter, None
        if waiter is not None and not waiter.done():
            waiter.set_result(number)


ArrivalsState = Literal["open", "ended", "closed"]


@dataclass(eq=False)
class _Source:
    """A source of an `Arrivals`: the task of `key`, through `given`, what flow code gave
    (`Arrivals.add`): an `EmittedRows` (`rows`, its items the task's rows), a `SentNotice` (its
    item the notice's outcome; `notice`, the notice's place among those flow code sent the task),
    an `Asks` (`asks`, its items the task's questions), or what a wait waits for (its item the
    task's result); or a `TimeBox` (`deadline`, its item the box's deadline, with the empty key)."""

    key: str
    given: Any
    _rows: EmittedRows[Any] | None = None
    notice: int | None = None
    asks: bool = False
    deadline: TimeBox | None = None

    @property
    def result(self) -> bool:
        """Whether its item is its task's result."""
        return self._rows is None and self.notice is None and not self.asks and self.deadline is None

    def item(self) -> ArrivalItem | None:
        """The one item of a source that gives one: the outcome, the deadline, or the result."""
        if self._rows is not None or self.asks:
            return None
        return self.deadline._item if self.deadline is not None else ArrivalItem(self.key, notice=self.notice)


class Arrivals:
    """The rows, the results and the questions of several tasks, the outcomes of notices and
    deadlines, as flow code reads them in the order they arrive (`contraagent.arrivals(*sources)`):
    `async for source, item in arrived` gives each item of each source once. A source is an
    `EmittedRows` (`Pending.emitted()`), whose items are its task's rows, in their order, and
    `item` the row; a `Pending`, whose item is its task's result, once, and `item` the `Pending`
    itself, which `await` answers at once (its output, or `TaskFailed` / `TaskDeferred`); a
    `SentNotice` (`Pending.notify()`), whose item is the notice's outcome, once, and `item` the
    `SentNotice` itself, whose `outcome()` answers at once; an `Asks` (`Pending.asks()`), whose
    items are its task's questions, in their order, and `item` the `Ask`; or a `TimeBox`
    (`contraagent.time_box()`), whose item arrives once its deadline passed, once, and `item` the
    `TimeBox` itself. It ends once every source ended: each `EmittedRows` gave its last row and
    its task's result was given, each `Asks` gave every question and its task's result was given,
    and each `Pending`'s result, each `SentNotice`'s outcome and each `TimeBox`'s deadline was given.
    `add(source)` adds a source while it is open, as a row or a result suggests more work. It is
    read in the flow call that created it: RuntimeError in another.

    The run records the order it gave the items in, and a resume gives the same order while the
    items come from tasks the resume skips (`contraagent docs tasks`): flow code that is correct
    for any order of arrival takes on a resume the path it took.

    `async with contraagent.arrivals(...) as arrived:` closes it as the block ends, `await
    arrived.aclose()` at once: closing it before its end closes each `EmittedRows` it reads, and
    cancels the task of each source it still waited on, called with
    `.options(cancel_unawaited=True)`, that no flow call waits for any more; a `SentNotice` and an
    `Asks` are no wait for their task, and a `TimeBox` is of no task: they cancel nothing. One
    left open, as a `break` leaves it, closes as its flow call ends, and the end of the flow call,
    returned or closed, cancels such a task.

    `state`: `open`; `ended`, once every source ended and it gave every item; or `closed`
    before that."""

    _driver: FlowDriver
    _id: int
    _call: FlowCall
    _number: int
    _sources: list[_Source]
    _taken: list[ArrivalItem]
    _record: tuple[RecordedArrival, ...]
    _follows: bool
    _state: ArrivalsState
    # The future its flow code waits on; None when it does not wait.
    _waiter: asyncio.Future[None] | None

    def __init__(self) -> None:
        raise TypeError("an Arrivals is what contraagent.arrivals() returns; it is not built by hand")

    @classmethod
    def _of(cls, driver: FlowDriver, number: int, call: FlowCall, in_call: int, record: tuple[RecordedArrival, ...]) -> Arrivals:
        made = object.__new__(cls)
        made._driver, made._id, made._call, made._number, made._record = driver, number, call, in_call, record
        made._sources, made._taken, made._follows, made._state, made._waiter = [], [], True, "open", None
        return made

    @property
    def state(self) -> ArrivalsState:
        return self._state

    def __repr__(self) -> str:
        return f"Arrivals({self._call.id}#{self._number}, {self._state}, taken={len(self._taken)})"

    def add(self, source: Any) -> None:
        """Add `source`, an `EmittedRows`, a `Pending`, a `SentNotice`, an `Asks` or a `TimeBox`,
        to the sources: its items come from now on, in the order they arrive. ValueError for a
        source it cannot take: an `EmittedRows` made in another flow call, one that another
        `Arrivals` reads, one a read of which waits, a second `EmittedRows` of one task, a second
        `Pending` of one task, a second `SentNotice` of one notice, a second `Asks` of one task, a
        second `TimeBox` that is one, a box `async with` did not enter yet (a box with no
        deadline, the run's in a run with none, gives nothing and is passed over); RuntimeError
        once it is closed or ended. The task of an
        `EmittedRows`, a `Pending` or an `Asks` is queued when it is not, as an await queues it."""
        self._driver._add_source(self, source)

    def __aiter__(self) -> Arrivals:
        return self

    async def __anext__(self) -> tuple[Any, Any]:
        while True:
            got = self._driver._next_arrival(self)
            if got is None:
                raise StopAsyncIteration
            if not isinstance(got, asyncio.Future):
                break
            try:
                await got
            finally:
                if self._waiter is got:
                    self._waiter = None
        last = self._taken[-1]
        if got.asks:
            assert last.ask is not None
            return got.given, Ask._of(self._driver, got.key, last.ask, self._driver._run.question_value(got.key, last.ask))
        if got._rows is None:
            return got.given, got.given
        assert last.row is not None
        return got.given, self._driver._run.row_value(got.key, last.row)

    async def aclose(self) -> None:
        """Stop reading the sources (see the class docstring); a read that waits ends."""
        self._driver._close_arrivals(self)

    async def __aenter__(self) -> Arrivals:
        return self

    async def __aexit__(self, typ: type[BaseException] | None, value: BaseException | None, tb: TracebackType | None) -> None:
        await self.aclose()

    def _waits(self) -> bool:
        """Whether its flow code waits for its next item."""
        return self._waiter is not None and not self._waiter.done()

    def _awaits(self, key: str) -> bool:
        """Whether it is open and waits for the result of `key`, which it has as a source."""
        has = any(s.result and s.key == key for s in self._sources)
        return self._state == "open" and has and ArrivalItem(key) not in self._taken

    def _wait(self, loop: FlowLoop) -> asyncio.Future[None]:
        """Wait until flow code is to ask again: the future of that."""
        self._waiter = loop.create_future()
        return self._waiter

    def _answer(self) -> None:
        """Wake the read that waits: its flow code asks again."""
        waiter, self._waiter = self._waiter, None
        if waiter is not None and not waiter.done():
            waiter.set_result(None)


def arrivals(*sources: Any) -> Arrivals:
    """The rows, the results, the outcomes, the questions and the deadlines of `sources`, each an
    `EmittedRows` (`Pending.emitted()`), a `Pending`, a `SentNotice` (`Pending.notify()`), an
    `Asks` (`Pending.asks()`) or a `TimeBox` (`contraagent.time_box()`), as flow code reads them
    in the order they arrive: an `Arrivals` (see its docstring). Call it in the code of an
    async flow that a run drives (RuntimeError elsewhere), and read it in the same flow call.
    TypeError for a value that is none of them, before anything changes; ValueError for a source
    it cannot take (`Arrivals.add`), once the others joined it.

        async with contraagent.arrivals(fix_a, fix_b) as arrived:
            async for _, done in arrived:
                try:
                    return await done  # the first to end ok; leaving the block cancels the other
                except TaskFailed:
                    continue

    Flow code that decides by which item came first decides through it, never through
    `asyncio.wait` or `as_completed`: the run records the order it gave, and a resume gives the
    same order while the items come from tasks it skips, each of the attempt or the life the record
    names
    (`contraagent docs tasks`)."""
    driver = _driver_here()
    if driver is None or _call.get() is None:
        raise RuntimeError("contraagent.arrivals() can be called only in the code of an async flow that a run drives")
    return driver.arrivals(*sources)


def failed_key(error: BaseException) -> str | None:
    """The key of the failed task `error` is: a `TaskFailed`'s (a `TaskDeferred`'s too), or
    the first one's in an exception group (an `asyncio.TaskGroup`'s), depth first; None for
    any other exception."""
    if isinstance(error, TaskFailed):
        return error.key
    if isinstance(error, BaseExceptionGroup):
        for inner in error.exceptions:
            key = failed_key(inner)
            if key is not None:
                return key
    return None


async def _raise(error: BaseException) -> NoReturn:
    raise error


def _code(coro: Any) -> CodeType | None:
    return getattr(coro, "cr_code", None) or getattr(coro, "gi_code", None)


def _function(coro: Any, code: CodeType | None) -> str:
    frame = getattr(coro, "cr_frame", None) or getattr(coro, "gi_frame", None)
    module = frame.f_globals.get("__name__", "") if frame is not None else ""
    name = code.co_qualname if code is not None else getattr(coro, "__qualname__", type(coro).__name__)
    return f"{module}.{name}" if module else name


def _site(parent: FlowCall) -> tuple[str, int] | None:
    """Where `parent` creates a Task: the innermost frame of flow code on the stack when its
    own code runs (down to the flow loop's drain), else where its coroutine waits (its
    `cr_await` chain)."""
    frame: FrameType | None
    if parent.task is not None and asyncio.current_task() is parent.task:
        frame = inspect.currentframe()
        while frame is not None and frame.f_code is not DRAIN_CODE:
            if flow_code(frame.f_code.co_filename):
                return (frame.f_code.co_filename, frame.f_lineno or frame.f_code.co_firstlineno)
            frame = frame.f_back
        return None
    found = None
    for frame in suspended_frames(parent.coro):
        if flow_code(frame.f_code.co_filename):
            found = (frame.f_code.co_filename, frame.f_lineno or frame.f_code.co_firstlineno)
    return found


def _waits_forever(call: FlowCall) -> str:
    """Why a flow call is closed when nothing will answer what it waits for: where it waits."""
    where = ""
    for frame in suspended_frames(call.coro):
        if flow_code(frame.f_code.co_filename):
            line = frame.f_lineno or frame.f_code.co_firstlineno
            where = f" at {frame.f_code.co_filename}:{line} ({frame.f_code.co_qualname})"
    return (
        f"flow call {call.id} ({call.function}) waits{where} for what nothing will answer: no task is queued or "
        "running and every flow call waits. A flow waits for task calls and flow calls (await, asyncio.gather, "
        f"asyncio.TaskGroup); an asyncio.Event, Queue or future that no flow code completes never ends {_TOPIC}"
    )


def suspended_frames(coro: Any) -> list[FrameType]:
    """The frames of a suspended coroutine and of each coroutine it awaits (its `cr_await`
    chain), outermost first."""
    out: list[FrameType] = []
    seen = 0
    while coro is not None and seen < 1000:
        seen += 1
        frame = getattr(coro, "cr_frame", None) or getattr(coro, "gi_frame", None)
        if frame is None:
            break
        out.append(frame)
        coro = getattr(coro, "cr_await", None) if hasattr(coro, "cr_await") else getattr(coro, "gi_yieldfrom", None)
    return out


def _task_itself(item: Any) -> Task:
    if isinstance(item, Task):
        return item
    raise TypeError(f"FlowDriver.wait() waits for a Task, not {type(item).__name__}")


#: The text of the RuntimeWarning Python gives for a coroutine that was never awaited.
_NEVER_AWAITED = re.compile(r"coroutine '(.+)' was never awaited")


@contextlib.contextmanager
def never_awaited() -> Generator[list[str]]:
    """Collect, while the block runs, each coroutine that was never awaited (Python's
    RuntimeWarning "coroutine ... was never awaited", given when the coroutine is
    dropped): one line each, naming it and where it was dropped. Those warnings are
    not shown; any other warning is, as before: `warnings.catch_warnings` puts the
    filters and `warnings.showwarning` back after the block."""
    found: list[str] = []
    with warnings.catch_warnings():
        previous = warnings.showwarning

        def show(
            message: Warning | str, category: type[Warning], filename: str, lineno: int, file: Any = None, line: str | None = None
        ) -> None:
            m = _NEVER_AWAITED.search(str(message)) if issubclass(category, RuntimeWarning) else None
            if m is None:
                previous(message, category, filename, lineno, file, line)
                return
            found.append(
                f"coroutine {m.group(1)} was never awaited (dropped at {filename}:{lineno}): "
                f"a call of an async def function runs only when it is awaited; write `await {m.group(1).rpartition('.')[2]}(...)`"
            )

        warnings.filterwarnings("always", message=_NEVER_AWAITED.pattern, category=RuntimeWarning)
        # Python's way to replace it; ty refuses any function here, mypy and pyright do not.
        warnings.showwarning = show  # ty: ignore[invalid-assignment]
        yield found


def driven_here() -> bool:
    """Whether a driver drives the flows of the running event loop (a run runs on it), or
    the running event loop is a driver's flow loop (flow code runs)."""
    return _driver_here() is not None


#: Why a second run cannot start on an event loop that runs one.
SECOND_RUN = (
    "another run drives the flows of this event loop; one event loop runs one run at a time: "
    "await the first run's end, or start this one on an event loop of its own (in another thread)"
)
