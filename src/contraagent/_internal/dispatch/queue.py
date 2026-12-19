"""Task queue (`WorkQueue`): when, and how many, tasks launch at once.

One finished task wakes the ready tasks at the head of the queue. A task is
ready when:

* every `Task.after` key is done;
* every name it claims (`Task.claims`) has room: fewer tasks hold it than its
  capacity, a running task or one whose attempt goes on (below) (`claim_capacity`; 1 when no entry names it). A
  `claim_capacity` key is a name or an `fnmatch` pattern (`topic:*`); a pattern
  gives each name it matches a capacity of its own, not one shared among them.
  A name's own entry outranks a pattern, and the longest matching pattern
  outranks the others. A capacity is a number, or a `ClaimCapacity` worked out
  each time the queue tries to start a task that claims the name, given how
  many tasks hold it (a `PerTask` entry, sized by the host's memory and
  cores). It is told each time the queue begins to try to start tasks (`refresh`)
  and when each task that claims the name begins and ends an attempt. It may grow while tasks
  still run: the queue looks again each second while any task runs (`POLL_S`, the
  wait in `run_async`), not only when one finishes. A task's kind
  or unit locks nothing: tasks that claim nothing run together whatever they are;
* the kind's own cap (`runner.config(task).max_concurrent`) has room;
* no running task, nor one whose attempt goes on, conflicts with it
  (`runner.conflicts(task, other)`, when the runner has it): two tasks that conflict never
  run at once. A pipeline's tasks conflict when
  they work in one directory and their `changes` patterns may cover the same files.

The schedule is a greedy list schedule: whenever a slot is free, the first
task in the order that can start, starts. Its invariant: **no slot idles while a
task can start** (ready, as above, and not held back by the starvation guard,
below), whenever the queue waits. A pass that finishes a task without a launch
(a deferral) is followed by another at once, since a task after it can start
then. Graham's bound, within 2 - 1/m of the best makespan, holds for any order
that keeps it, and only for one that does. A deadline defers a task only when
other work takes the slot it would have had (below). The order:

* by bottom level, highest first: a task's estimate plus the longer of the
  path through the queued tasks after it and its `tail_s` (`_blevel`), so long
  remaining chains start first;
* tasks of equal bottom level by `Task.priority`, highest first, then by
  arrival. Priority only breaks ties: it never moves a task before one of a
  larger bottom level, an overdue task, or a task in a time box's endgame;
* a task that has waited longer than `overdue_s` since it became startable by
  its dependencies is **overdue**: overdue tasks come first, the longest
  waiting first (a task's wait is bounded however high the levels of later
  arrivals are);
* the **starvation guard**: when the first task in the order that cannot start
  is overdue, a later task may not take the last place it still needs: on a
  name it claims, or under its kind's cap (a task of its kind); a name or a cap
  with room for both is shared. Nor may a task start that the overdue one
  conflicts with. So a task that claims two names, or a name that a stream of
  tasks keeps busy, or a task that conflicts with a stream of others, starts
  once what holds it back ends.

A deadline is a **time box** (`TimeBox`): the run's own (`deadline_s` and `slack_s`; counted
from `started_at`, a reading of `time.time()`, or from when the queue is made without one), over
every task, and the boxes of flow code (`Task.time_boxes`), each over the tasks created in its
block. A task is held to every box it is in, outermost first: past the deadline of one of them it
is deferred, in the name of the outermost whose deadline passed (`deadline`). A task of a shield
box (`TimeBox.shield`) is held only to the innermost shield box it is in and the boxes inside it,
and to the run's **grace window**, which ends `grace_s` after the later of the run's deadline and
when the queue is made (`hard_stop_at`): past its end it is deferred (`grace_window`). So a task
of a shield box does a flow's clean-up past the deadlines of the boxes outside it, and no task
launches past the grace window. From a box's `deadline - slack_s` on, the
objective for its tasks is the work finished by the deadline, not the makespan:
they come before the others, the smallest bottom level first. A task of the box is
**late** when its **finish chance**, the chance that it and the work after it
end before the deadline, is below `FINISH_CHANCE`. The chance comes from the
`finish_chance` callback (`JournalEstimates.finish_chance`: the share of past
samples that fit in the time left), from the task's own `estimate_s` (1 or 0),
or from the `estimate` callback's point (1 or 0); a task with none of them is
never late. A late task goes to the end of the order, and starts when the pass
reaches it with a slot free. It is deferred (`cannot_finish`; a flow may answer
the deferral) only when the pass filled every slot with other tasks before it:
then its slot went to work more likely to finish. Each pass asks again, so the
chance follows the samples of the tasks that finish and the time that passes.
On top sit one retry for the stop values in
`retry_on`, for a result that is retryable (`TaskResult.retryable`), and throttling (two `throttle_on` results in a row halve the slots
for `throttle_s`).

Every `Task` carries two identities (`dispatch/task.py`): `.id`, fresh per
object and used only for this queue's bookkeeping, and `.key`, the stable
identity of the unit of work. `add()` refuses a task whose key is already in
flight (queued or running): that is the same work dispatched twice at once,
reported as `on_event("duplicate_key_refused", ...)`. A key that has *finished*
may be queued again (a re-dispatch after a no-progress attempt). `Task.after`
reads the cumulative done-by-key record, because a journal records keys and a
dependency means "this work is done", not "this particular launch finished".
`skip(task)` (resume) is asked once per queued task; a task it accepts finishes
as `skipped` without launching. A task whose fingerprint is complete only when it
starts (`Task.fingerprint_at_start`) is asked as soon as its dependencies are done (when
it is queued, or when the last of them finishes), with the task as the runner gives it
as it starts (`.starting(task)`, below): before it waits for a slot, a claim or a cap,
and before a deadline defers it, so a resume never waits for a slot, or defers, to skip
work. A task it does not skip is given again as it starts when its first attempt starts.

Every task the queue accepts finishes exactly once, through `follow_up`: with
its last attempt's result, as `skipped`, or as `deferred` (not launched by the
deadline or the grace window, or with no way to launch; `ok` False, not passed
to `on_result`). A task has no way to launch when nothing runs, no pass starts
it, and it names a dependency that was never queued, finds a capacity of 0, or
waits for tasks that wait for it; a task that only waits for such a task is
not deferred with it, and may start once that one is. A follow-up task `add()` refuses finishes as `duplicate_key`,
so whoever waits for it is answered. Finished results settle from one deque,
never recursively, so a long chain of skipped follow-ups costs no stack. The
run continues while follow-ups queue work, deferred results included: a
`follow_up` may answer a deferral with a task of a shield box.

A runner's result with stop `asked` ends no attempt: the task's agent ended its turn while the
task's life held a question whose answer no session was handed (`TaskResult.question`). The
queue queues the task again, first, as a retry, but marked as waiting for the answer to that
question: no pass starts it while the mark holds. Its attempt goes on: it keeps what makes a task exclusive, its claims
and its conflicts, which a start counts as a running task's (`_holding`), and gives up what only
bounds how much runs at once, its slot and its place under its kind's cap. The run tells the
queue as it appends an answer to that question to the task's notices (`answered(key,
question)`), which clears the mark and wakes the loop; a pass then starts the task again when a
slot is free and its kind's cap has room, and its attempt goes on (`continued`): the queue counts
no new attempt, asks neither `deferral` nor `starting`, defers it for no time box, and runs the
runner's `run(task)` with the `asked` result it goes on from in force (`going_on()`). A task
whose attempt goes on that `cancel` cancels, or whose run stopped `asked` after a cancel, ends
that attempt through the runner's `end_asked(task, asked)`, when it has one: the runner launches
nothing and gives the attempt's result, `cancelled`, with its launches; a runner without it gives
`cancelled` with none. When nothing runs, no retry is waited for, and every queued task waits for
an answer, or for a task it comes after, or is kept from beginning an attempt only by what the
waiting tasks hold (`_held_by_waiting`), or by the starvation guard for such a task, one of them
for an answer, nothing but an answer may let a task start (`_waits_for_answers`): the loop waits
for `answered` (or a task added) instead of deferring them, and never ends while a task waits.
It never gives up a task whose attempt goes on, nor one that only what the waiting tasks hold
keeps back.

The queue records nothing itself. It reports through callbacks:

* `on_event(event, task, **fields)` for `queued`, `start`, `retry`, `asked` (`question`),
  `continued` (as `start`), `throttle`, `deferred`, `end`, `duplicate_key_refused` and `note`
  (a callback that raised, or
  what a runner reports beside a result: `TaskResult.notes`);
* `on_result(result, attempt)` for every result, discarded retries included (an `asked`
  result is none: it ends no attempt);
* `follow_up(result) -> list[Task]` for the follow-up work (on the queue's event
  loop; an exception there is reported as a `note` and isolated to that item). Its
  tasks are queued with `extend()`;
* `between_passes()`, awaited before each pass: work outside the queue that adds tasks
  to it (`FlowDriver.settle`, the flows) runs until it waits, and says whether it may
  still add tasks. While it may, the queue does not end when no task is queued or
  running: it waits for a task to be added, until past the run's grace window
  (`past_hard_stop`).

The queue's loop is a coroutine (`run_async`) on an asyncio event loop; `run()` runs it
on a new one. Each runner call (`TaskRunner.run`, synchronous) runs on a thread of the
queue's own pool, at most `max_concurrent` at once. Every callback, and `add()`,
`extend()`, `cancel()` and `answered()`, run on the event loop's thread. A task added while the loop waits (by
another coroutine on the same event loop) wakes it: the task may start at once, not
when a running task finishes.

`runner` only needs to satisfy `TaskRunner` (`.config(task).max_concurrent`
and `.run(task)`); nothing here imports a concrete runner. A runner may also
say which tasks may not run at once (`.conflicts(task, other)`, true when `task`
may not start while `other` runs): the queue asks it of each running task as it
tries to start a task, so the answer reads what the queue holds a task by (its key,
its kind), not its fingerprint. A runner may also
say why a task cannot launch now (`.deferral(task)`, a `Deferral` or None): the
queue asks it just before it would start the task, and defers the task instead.
For a task with `fingerprint_at_start`, the queue then asks the runner for the task
as its first attempt starts (`.starting(task)`, the same task with its fingerprint
completed) and starts, or skips, the task with that fingerprint: of the task the runner
gives, it takes `fingerprint`, `outside` and `fingerprint_parts`, and nothing else. A
retry starts with the task that first start made, so every attempt of a task in one
invocation has one fingerprint, the one its life of emitted rows began with.
A runner that finds the same once the task has started returns a `deferred`
result, finished as a deferral too. A deferral is reported with its reason and its
cause as data (`on_event("deferred", task, reason=, cause=)`, a `DeferralCause`).

`cancel(key)` cancels a task (`FlowDriver` calls it for a `Task.cancel_unawaited` task no flow
call waits for any longer): one queued finishes `cancelled` at once, without launching,
its result given to `on_result` as attempt 0: the result is the queue's own, not an
attempt's; but one whose attempt goes on gives the result of that attempt (`end_asked`, above),
as its number. For one running, the
queue calls the runner's `cancel(task)` when it has one, as it asks `deferral` and
`starting`: the runner stops what it can (an agent task's launch) and returns its
result, `cancelled` or the one the task ended with first; the queue does not retry it.
"""

from __future__ import annotations

import asyncio
import contextlib
import contextvars
import fnmatch
import random
import time
from collections import deque
from collections.abc import Awaitable, Callable, Generator, Iterable, Mapping
from concurrent.futures import ThreadPoolExecutor
from dataclasses import replace
from datetime import UTC, datetime, timedelta
from typing import Any, Protocol

from contraagent._internal.dispatch.entry import run_sync
from contraagent._internal.dispatch.records import DeferralCause
from contraagent._internal.dispatch.task import (
    STOP_ASKED,
    STOP_CANCELLED,
    STOP_DEFERRED,
    STOP_DUPLICATE_KEY,
    Deferral,
    Task,
    TaskResult,
    TimeBox,
)

#: The queue's own deferrals with no deadline in them (`Deferral.cause` names each): of a
#: task that nothing can launch, when nothing runs and a pass started nothing (`_give_up`).
_NOT_QUEUED = Deferral("no launchable task (dependency never queued)", DeferralCause(cause="dependency_not_queued"))
_NO_CAPACITY = Deferral("no launchable task (a claim capacity or its kind's cap is 0)", DeferralCause(cause="no_capacity"))
_CYCLE = Deferral("no launchable task (its dependencies wait for each other)", DeferralCause(cause="dependency_cycle"))

#: Used when a task carries no estimate and the `estimate` callback has none: about one
#: coding-agent session, the usual task. Only an ordering default; a task with no known
#: estimate is never deferred for the deadline.
DEFAULT_ESTIMATE_S = 300.0

#: How long a startable task waits before it is overdue: about two agent sessions, so the
#: bottom level orders the ordinary waits and only a real starvation turns into first come.
OVERDUE_S = 600.0

#: The share of `deadline_s` before the deadline from which the queue orders for the
#: deadline, when `slack_s` is not given.
SLACK_SHARE = 0.25

#: Below this finish chance a task is late (the module docstring). Of 0.5 (the median of
#: its samples fits), 0.35 and 0.2, 0.35 finished the most work by the deadline in the
#: scheduling benchmark without more cost after it (`benchmarks/results/0.7.0.md`).
FINISH_CHANCE = 0.35

#: How long past the run's deadline the tasks of a shield box still launch, when `grace_s` is
#: not given.
GRACE_S = 900.0

#: Tasks running at once, when `max_concurrent` is not given.
MAX_CONCURRENT = 8

#: The wait before the one retry of a task whose stop is in `retry_on`.
RETRY_WAIT_S = 60.0

#: How long two `throttle_on` results in a row halve the slots.
THROTTLE_S = 300.0

#: The longest the loop waits while tasks run before it looks at the queue again
#: (a `ClaimCapacity` may have grown), when no task finishes and none is added.
POLL_S = 1.0


class OnEvent(Protocol):
    """`on_event(event, task, **fields)`: what a `WorkQueue` reports as it runs. `event`:
    `queued`, `start`, `retry`, `throttle`, `deferred`, `end`, `duplicate_key_refused` or
    `note`; `task`: the task it is about (None for a note about none); `fields`: the
    event's facts (`reason=`, `cause=` of a deferral, `result=` of an end ...)."""

    def __call__(self, event: str, task: Task | None, /, **fields: Any) -> None: ...


class FollowUp(Protocol):
    """`follow_up(result)`: the tasks to queue after a task finished with `result` (its last
    attempt's, or a skip or a deferral). Called on the queue's thread; an exception is
    reported as a `note` and queues nothing."""

    def __call__(self, result: TaskResult, /) -> list[Task]: ...


class BetweenPasses(Protocol):
    """`await between_passes()`: let the work outside the queue that adds tasks to it run
    until it waits; whether it may still add tasks."""

    def __call__(self) -> Awaitable[bool]: ...


class FinishChance(Protocol):
    """`finish_chance(task, within_s, after_s)`: the chance, from 0 to 1, that `task` and the
    work after it end within `within_s` seconds of its start, the work after it known to the
    queue being `after_s` long; None when nothing is known of it."""

    def __call__(self, task: Task, within_s: float, after_s: float, /) -> float | None: ...


class OnResult(Protocol):
    """`on_result(result, attempt)`: every attempt's result, a retried one included;
    `attempt` counts from 1. 0 marks a result that is no attempt's but the queue's own: that
    of a queued task it cancelled (`WorkQueue.cancel`), also one that waited for its retry
    after an attempt."""

    def __call__(self, result: TaskResult, attempt: int, /) -> None: ...


_going_on: contextvars.ContextVar[TaskResult | None] = contextvars.ContextVar("going_on", default=None)


def going_on() -> TaskResult | None:
    """In a runner's `run(task)` that goes on with an attempt (`continued`): the result with stop
    `asked` that the attempt returned before it waited for its answer (its `task`, `question`,
    `route`, `launch_result`). None in a run that begins a new attempt."""
    return _going_on.get()


@contextlib.contextmanager
def continuing(waited: TaskResult | None) -> Generator[None]:
    """Run what it holds with `waited` in force (`going_on`): the `asked` result of the attempt
    that goes on, or None for a new attempt."""
    token = _going_on.set(waited)
    try:
        yield
    finally:
        _going_on.reset(token)


def _run_going_on(runner: TaskRunner, task: Task, waited: TaskResult | None) -> TaskResult:
    """`runner.run(task)` on a thread of the queue's pool, with `waited` in force (`going_on`)."""
    with continuing(waited):
        return runner.run(task)


def _named(reason: str, box: TimeBox) -> str:
    """A deferral's reason, naming the time box (none: the run's)."""
    return f"{reason} (time box {box.name})" if box.name is not None else reason


class ClaimCapacity(Protocol):
    """A claim capacity worked out when the queue tries to start a task that claims the
    name, instead of a fixed number."""

    def allowed(self, held: int) -> int:
        """How many running tasks may hold the name, given that `held` hold it now."""
        ...

    def refresh(self) -> None:
        """The queue begins to try to start tasks: what the capacity reads of the host, it
        reads again for the questions that follow."""
        ...

    def started(self, key: str) -> None:
        """The task with `key`, which claims the name, has started."""
        ...

    def ended(self, key: str) -> None:
        """The task with `key`, which claims the name, has ended: one call for each `started`."""
        ...


def _is_pattern(name: str) -> bool:
    """A `claim_capacity` key with an `fnmatch` wildcard."""
    return any(ch in name for ch in "*?[")


def claim_entry[T](entries: Mapping[str, T], name: str) -> T | None:
    """The entry of claim name `name` in `entries`, keyed by a name or an `fnmatch` pattern
    (`claim_capacity`, `Pipeline(services=)`): its own, else that of the longest pattern
    that matches it (of two as long, the first given); None when none does."""
    if name in entries:
        return entries[name]
    patterns = sorted((k for k in entries if _is_pattern(k)), key=len, reverse=True)
    return next((entries[p] for p in patterns if fnmatch.fnmatchcase(name, p)), None)


class RunnerConfig(Protocol):
    """What `WorkQueue` reads of a task's config (`TaskRunner.config`): `max_concurrent`."""

    @property
    def max_concurrent(self) -> int | None: ...


class TaskRunner(Protocol):
    """The entire surface `WorkQueue` needs from a runner: a per-task
    concurrency cap, and a way to actually run one. `AgentRunner` satisfies this with no
    changes and no inheritance -- structural, not nominal."""

    def config(self, task: Task) -> RunnerConfig: ...

    def run(self, task: Task) -> TaskResult: ...


class WorkQueue:
    """Runs Tasks against one `TaskRunner`, enforcing the claim,
    ordering, concurrency-cap, retry, and throttle rules described in this
    module's docstring. Construct one per run; `add()` tasks, then `run()` (or
    `await run_async()` on an event loop) to drain the queue to completion.

    In short: it holds the claims and their capacities, the kinds' caps, the tasks its
    runner says conflict (`conflicts`), the retry and the throttle. Its order is a greedy
    schedule by bottom level (the longest work after a task first), then priority, with a
    task overdue past `overdue_s` first (the starvation guard); from `deadline_s - slack_s`
    on, the shortest remaining work first and late tasks last, a late task deferred only when
    other tasks take every slot. Every queued task finishes once through `follow_up`: run,
    skipped, refused or deferred.
    """

    def __init__(
        self,
        runner: TaskRunner,
        *,
        follow_up: FollowUp | None = None,
        between_passes: BetweenPasses | None = None,
        on_event: OnEvent | None = None,
        on_result: OnResult | None = None,
        max_concurrent: int = MAX_CONCURRENT,
        deadline_s: float | None = None,
        retry_wait_s: float = RETRY_WAIT_S,
        throttle_s: float = THROTTLE_S,
        skip: Callable[[Task], bool] | None = None,
        grace_s: float = GRACE_S,
        retry_on: frozenset[str] = frozenset(),
        throttle_on: frozenset[str] = frozenset(),
        claim_capacity: Mapping[str, int | ClaimCapacity] | None = None,
        estimate: Callable[[Task], float | None] | None = None,
        overdue_s: float = OVERDUE_S,
        slack_s: float | None = None,
        finish_chance: FinishChance | None = None,
        started_at: float | None = None,
    ):
        self.runner = runner
        self.follow_up: FollowUp = follow_up or (lambda result: [])
        self.between_passes: BetweenPasses | None = between_passes
        self.max_concurrent: int = max(1, int(max_concurrent))
        # The deadline on the monotonic clock, counted from `started_at` (the module docstring).
        since = max(0.0, time.time() - started_at) if started_at is not None else 0.0
        self.deadline_at: float | None = time.monotonic() - since + deadline_s if deadline_s else None
        # From `deadline - slack_s` on, the queue orders for the deadline (the module docstring).
        self.slack_s: float = slack_s if slack_s is not None else (SLACK_SHARE * deadline_s if deadline_s else 0.0)
        # The run's grace window: past the deadline the tasks of a shield box still launch, the
        # flow's clean-up. It ends `grace_s` after the later of the deadline and the queue's start,
        # so a queue made past its deadline (a resume) launches them for a whole `grace_s`
        # (`Queue.lean`'s `hardStop`).
        self.grace_s = grace_s
        window = grace_s + max(0.0, since - deadline_s) if deadline_s else grace_s
        self.hard_stop_at: float | None = (self.deadline_at + window) if self.deadline_at is not None else None
        #: The run's own time box, over every task; None without a deadline.
        self.time_box: TimeBox | None = (
            TimeBox._of(
                # The wall clock's deadline, for flow code (`TimeBox.deadline`); the queue holds
                # tasks to `deadline_at`, on its own clock.
                deadline=(
                    datetime.fromtimestamp(started_at + deadline_s, UTC)
                    if started_at is not None
                    else datetime.now(UTC) + timedelta(seconds=deadline_s)
                ),
                deadline_s=float(deadline_s),
                deadline_at=self.deadline_at,
                slack_s=self.slack_s,
            )
            if self.deadline_at is not None and deadline_s
            else None
        )
        self.claim_capacity: dict[str, int | ClaimCapacity] = dict(claim_capacity or {})
        # Patterns, the longest first: the first that matches a name no exact entry names wins.
        self._claim_patterns = sorted((k for k in self.claim_capacity if _is_pattern(k)), key=len, reverse=True)
        # A domain's own estimate per task (e.g. from past runs); used when a
        # task carries none. Asked again on every pass, so it may learn as the run goes.
        self._estimate_fn = estimate
        # A domain's chance that a task's work fits in the time left (the module docstring).
        self._finish_chance_fn = finish_chance
        self.overdue_s = overdue_s
        self._ready_since: dict[str, float] = {}  # by .id: when its dependencies were all done
        # Stop values worth one retry, and stop values that count toward a
        # throttle (two in a row halve the slots for `throttle_s`). The queue
        # attaches no meaning to either: the caller names them.
        self.retry_on: frozenset[str] = frozenset(retry_on)
        self.throttle_on: frozenset[str] = frozenset(throttle_on)
        self.retry_wait_s = retry_wait_s
        self.throttle_s = throttle_s
        self._skip = skip  # resume: whether a task's work is already done
        self.on_event: OnEvent = on_event or (lambda *a, **k: None)
        # Per-result callback, discarded retries included; `on_event("end")` fires
        # for the final attempt only.
        self._on_result = on_result

        self._queued: dict[str, Task] = {}  # by .id, in the order they arrived; a retry first
        self._known: set[str] = set()  # by .id: this exact dispatch
        # by .key: units of work currently queued or running. Not cumulative
        # (see `_finish`): a finished key may be dispatched again; what this
        # guards against is two *concurrent* dispatches of the same work.
        self._inflight_keys: set[str] = set()
        self._running: dict[asyncio.Future[TaskResult], Task] = {}
        self._cancelled: set[str] = set()  # by .id: running tasks `cancel` was called for
        # Per claimed name: how many tasks hold it (`_holding`: running, or whose attempt goes on).
        self._held: dict[str, int] = {}
        self._done: dict[str, TaskResult] = {}  # by .id
        self._done_keys: set[str] = set()  # by .key: what `after` checks
        self._attempt: dict[str, int] = {}
        self._asked: set[str] = set()  # by .id: the tasks `skip` was asked about before they started
        self._not_before: dict[str, float] = {}
        self._throttled_until = 0.0
        self._consec_throttled = 0
        self.results: list[TaskResult] = []
        self.deferred: list[Task] = []
        # Results waiting to finish (`_settle`), and whether a drain is under way.
        self._settling: deque[TaskResult] = deque()
        self._draining = False
        self._seq: dict[str, int] = {}  # by .id: arrival order
        # by .key: the queued tasks that name it in `after`, by .id. Only the queued ones: a
        # task that started or finished is no work still ahead of the key's (`_blevel`).
        self._successors: dict[str, dict[str, Task]] = {}
        # Results finished so far (`_finish`): a pass that finished any changed what can start.
        self._finished = 0
        # Set by `add()` and `wake()` while `run_async` runs: what wakes its wait.
        self._wake: asyncio.Event | None = None
        # by .id: of a task whose attempt stopped `asked`, from that end to its next end, the
        # result it stopped with (`TaskResult.question`: the question whose answer it waits for).
        self._waited: dict[str, TaskResult] = {}
        # by .id: the queued tasks of `_waited` that an answer to their question reached (`answered`).
        self._woken: set[str] = set()

    def wake(self) -> None:
        """End the loop's current wait now, as an added task does: something outside the
        queue changed (what `between_passes` answers)."""
        if self._wake is not None:
            self._wake.set()

    def answered(self, key: str, question: int) -> None:
        """The run appended an answer to question `question` of the task of `key` to the task's
        notices: a queued task of the key that waits for that answer waits no more, and a pass
        may start it, its attempt going on. Wakes the loop's wait. Nothing else changes."""
        for task in self._queued.values():
            waited = self._waited.get(task.id)
            if task.key == key and waited is not None and waited.question == question:
                self._woken.add(task.id)
        self.wake()

    def _waits(self, task: Task) -> bool:
        """Whether the queued `task` waits for the answer to a question: its attempt stopped
        `asked`, and no answer to that question reached it yet."""
        return task.id in self._waited and task.id not in self._woken

    def _goes_on(self, task: Task) -> bool:
        """Whether the attempt of the queued `task` goes on (`Queue.lean`'s `QueueEntry.question`):
        a run of it stopped `asked`, and it did not run again since; it waits for its answer, or
        was woken by it."""
        return task.id in self._waited

    def _holding(self) -> list[Task]:
        """The tasks that hold what makes a task exclusive, their claims and their conflicts
        (`Queue.lean`'s `holding`): those that run, then the queued tasks whose attempt goes on."""
        return [*self._running.values(), *(t for t in self._queued.values() if self._goes_on(t))]

    def _held_by_waiting(self, task: Task) -> bool:
        """Whether only what the tasks whose attempt goes on hold keeps the queued `task` from
        beginning an attempt (`Queue.lean`'s `heldByWaiting`): its dependencies are done, and
        what it needs is free of the running tasks alone, but not of the tasks whose attempt goes
        on, which hold a claim it needs or conflict with it."""
        return (
            not self._goes_on(task)
            and all(d in self._done_keys for d in task.after)
            and self._free(task, list(self._running.values()))
            and not self._free(task)
        )

    def _waits_for_answers(self) -> bool:
        """Whether nothing but answers may let a queued task start (`Queue.lean`'s
        `waitsForAnswers`): a queued task waits for an answer, and each queued task waits for an
        answer, or for a task it comes after, or only what the tasks whose attempt goes on hold
        keeps it from beginning an attempt (`_held_by_waiting`), or the starvation guard holds it
        back for such a task (`_guard_holds`). A task that could begin an attempt now keeps the
        queue from waiting for answers."""
        queued = list(self._queued.values())
        if not any(self._waits(t) for t in queued):
            return False
        rest = [t for t in queued if not (self._waits(t) or not all(d in self._done_keys for d in t.after) or self._held_by_waiting(t))]
        if not rest:
            return True
        guarded = {t.id for t, head in self._guard_holds(time.monotonic()) if self._held_by_waiting(head)}
        return all(t.id in guarded for t in rest)

    def _guard_holds(self, now: float) -> list[tuple[Task, Task]]:
        """The queued tasks the starvation guard would hold back in a pass at `now`, each with the
        task it holds a place for (`Queue.lean`'s `guardHolds`): the queue gone down in the
        pass's order, as `_start_ready` goes down it, beginning and deferring nothing."""
        ready = {**{t.id: now for t in self._queued.values() if self._startable(t, now)}, **self._ready_since}
        memo: dict[str, float] = {}
        late = self._late(memo, now)
        order = self._order(list(self._queued.values()), memo, now, ready)
        head: Task | None = None
        guarded = False
        held: list[tuple[Task, Task]] = []
        for task in [t for t in order if t.id not in late] + [t for t in order if t.id in late]:
            goes_on = self._goes_on(task)
            if (not goes_on and self._closed(task, now) is not None) or not self._startable(task, now):
                continue
            if not self._fits(task):
                if head is None:
                    head = task
                    guarded = self._overdue(task, now, ready) and self._possible(task)
                continue
            if head is not None and not goes_on and guarded and self._takes(task, head):
                held.append((task, head))
        return held

    def _awaited(self) -> list[tuple[str, int]]:
        """The questions the queued tasks wait for, by key and number, in the order of the
        queue."""
        return [(t.key, self._question_of(t)) for t in self._queued.values() if self._waits(t)]

    def _going_on(self) -> set[str]:
        """The keys of the queued tasks whose attempt goes on (`_goes_on`)."""
        return {t.key for t in self._queued.values() if self._goes_on(t)}

    def _question_of(self, task: Task) -> int:
        waited = self._waited[task.id]
        return waited.question if waited.question is not None else 0

    def _retry_due(self) -> bool:
        """Whether a queued task waits for its retry."""
        now = time.monotonic()
        return any(self._not_before.get(t.id, 0.0) > now for t in self._queued.values())

    # --- queueing -----------------------------------------------------------

    def add(self, task: Task) -> bool:
        """Queue one task. Same `.id` queues once (defensive — callers mint a
        fresh one per `Task` object, so this should never actually collide).
        A second task whose `.key` is already *in flight* (queued or
        running — not merely ever-seen) is a structural duplicate — the
        same unit of work dispatched twice at once — and is refused,
        loudly, rather than silently re-run. A task `skip` accepts finishes
        as `skipped` without launching."""
        if task.id in self._known:
            return False
        self._known.add(task.id)
        self._seq[task.id] = len(self._seq)
        if task.key in self._inflight_keys:
            self.on_event("duplicate_key_refused", task, key=task.key)
            return False
        self._inflight_keys.add(task.key)
        self.on_event("queued", task)
        if self._skip is not None and not task.fingerprint_at_start and self._skip(task):
            self._settle(TaskResult.skipped(task))
            return True
        self._enqueue(task)
        self._skip_startable([task])
        if self._wake is not None:
            self._wake.set()
        return True

    def extend(self, tasks: Iterable[Task]) -> None:
        """Queue follow-up work: `add()` each task, and finish one it refuses as a
        duplicate key as `duplicate_key`, so whoever waits for it is answered."""
        for task in tasks:
            if task.id in self._known:
                continue
            if not self.add(task):
                self._settle(TaskResult.duplicate_key(task))

    def cancel(self, key: str) -> bool:
        """Cancel the task of `key` (see the module docstring): one queued finishes `cancelled`
        now, one that waits for an answer (`asked`) ends its attempt without a launch (the
        runner's `end_asked(task, result)`, when it has one), its claims released; for one
        running, the runner's `cancel(task)` is called, when it has one, and the task is not
        retried. Whether a task of `key` was queued or running; one that
        finished, or that the queue does not know, is left as it is."""
        for task in self._queued.values():
            if task.key == key:
                self._dequeue(task)
                waited = self._waited.pop(task.id, None)
                self._woken.discard(task.id)
                if waited is None:
                    result, attempt = TaskResult.cancelled(task), 0
                else:
                    self._release(task)
                    result, attempt = self._end_asked(task, waited), self._attempt.get(task.id, 0)
                self._record(result, attempt)
                self._settle(result)
                return True
        for task in self._running.values():
            if task.key == key:
                self._cancelled.add(task.id)
                ask = getattr(self.runner, "cancel", None)
                if ask is not None:
                    try:
                        ask(task)
                    except Exception as exc:  # a broken hook must not stop the queue: the task runs on
                        self.on_event("note", task, cancel_failed=repr(exc)[:200])
                return True
        return False

    def _enqueue(self, task: Task, *, first: bool = False) -> None:
        """Put `task` in the queue, and among the tasks after each key it names. `first`:
        before the others (a retry)."""
        if first:
            self._queued = {task.id: task, **self._queued}
        else:
            self._queued[task.id] = task
        for dep in task.after:
            self._successors.setdefault(dep, {})[task.id] = task

    def _dequeue(self, task: Task) -> None:
        """Take `task` out of the queue: it starts, or it finishes without a launch."""
        del self._queued[task.id]
        self._ready_since.pop(task.id, None)
        for dep in task.after:
            after_dep = self._successors.get(dep)
            if after_dep is not None and after_dep.pop(task.id, None) is not None and not after_dep:
                del self._successors[dep]

    # --- launch conditions --------------------------------------------------

    def past_deadline(self) -> bool:
        return self.deadline_at is not None and time.monotonic() >= self.deadline_at

    def past_hard_stop(self) -> bool:
        return self.hard_stop_at is not None and time.monotonic() >= self.hard_stop_at

    def in_endgame(self) -> bool:
        """From `deadline - slack_s` on: ordered for the deadline (the module docstring)."""
        return self.deadline_at is not None and time.monotonic() >= self.deadline_at - self.slack_s

    @staticmethod
    def _shielded(task: Task) -> bool:
        """Whether `task` was created in a shield box."""
        return any(box.shield for box in task.time_boxes)

    def _boxes(self, task: Task) -> tuple[TimeBox, ...]:
        """Every time box whose deadline `task` is held to, outermost first: the run's and its flow
        calls'; for a task of a shield box, the innermost shield box it is in and the boxes inside
        it (`Queue.lean`'s `boxes`)."""
        shields = [i for i, box in enumerate(task.time_boxes) if box.shield]
        if shields:
            return task.time_boxes[shields[-1] :]
        return ((self.time_box,) if self.time_box is not None else ()) + task.time_boxes

    def _closed(self, task: Task, now: float) -> Deferral | None:
        """Why `task` may no longer launch: a task of a shield box, past the run's grace window;
        any task, past the deadline of a box it is held to, the outermost first (`_boxes`)."""
        if self.time_box is not None and self.hard_stop_at is not None and now >= self.hard_stop_at and self._shielded(task):
            return Deferral(_named("grace window exhausted", self.time_box), self.time_box.cause("grace_window"))
        for box in self._boxes(task):
            if now >= box.deadline_at:
                return Deferral(_named("deadline", box), box.cause("deadline"))
        return None

    def _endgame_box(self, task: Task, now: float) -> TimeBox | None:
        """The box, of those `task` is in, whose endgame it is in (from `deadline -
        slack_s`) with the earliest deadline; None outside every endgame."""
        boxes = [b for b in self._boxes(task) if now >= b.deadline_at - b.slack_s]
        return min(boxes, key=lambda b: b.deadline_at) if boxes else None

    def slots(self) -> int:
        """Current concurrency cap. Halved right after back-to-back 429s."""
        if time.monotonic() < self._throttled_until:
            return max(1, self.max_concurrent // 2)
        return self.max_concurrent

    def _startable(self, task: Task, now: float) -> bool:
        """Its dependencies are done, it is not waiting for a retry, and it waits for no answer."""
        return all(d in self._done_keys for d in task.after) and now >= self._not_before.get(task.id, 0.0) and not self._waits(task)

    def _under_cap(self, task: Task) -> bool:
        """A place under its kind's cap: fewer running tasks of its kind than the cap. A task
        that waits for an answer holds no place under it."""
        cap = self.runner.config(task).max_concurrent
        return cap is None or sum(1 for t in self._running.values() if t.kind == task.kind) < cap

    def _free(self, task: Task, holding: list[Task] | None = None) -> bool:
        """What it needs is free: a place under its kind's cap, every name it claims, and no
        task that holds its claims and its conflicts (`_holding`) that it conflicts with.
        `holding`: those tasks, when not those of the queue (`_waits_for_answers` asks of the
        running tasks alone)."""
        if not self._under_cap(task):
            return False
        if holding is None:
            held, holding = self._held, self._holding()
        else:
            held = {name: sum(1 for t in holding if name in t.claims) for name in set(task.claims)}
        if any(held.get(name, 0) >= self._capacity(name, held.get(name, 0)) for name in set(task.claims)):
            return False
        return not any(self._conflicts(task, other) for other in holding)

    def _fits(self, task: Task) -> bool:
        """What the queued `task` needs to run is free (`Queue.lean`'s `fits`): for one whose
        attempt goes on, a place under its kind's cap, for it holds its claims and its
        conflicts; for any other, what it needs (`_free`)."""
        return self._under_cap(task) if self._goes_on(task) else self._free(task)

    def _conflicts(self, task: Task, other: Task) -> bool:
        """Whether `task` may not start while `other` runs: the runner's `conflicts`, when it
        has one. It reads what the queue holds a task by, not its fingerprint, which the
        runner may complete as the task starts (`starting`)."""
        ask = getattr(self.runner, "conflicts", None)
        return bool(ask(task, other)) if ask is not None else False

    def _possible(self, task: Task) -> bool:
        """It could start with nothing else running: no cap or capacity of 0 stands in its
        way. A capacity worked out when it is asked (`ClaimCapacity`) is none: what it is
        now, while other tasks run, says nothing of then. A conflict is none: it is with a
        running task."""
        cap = self.runner.config(task).max_concurrent
        return (cap is None or cap > 0) and all(entry > 0 for name in task.claims if isinstance(entry := self._entry(name), int))

    def _takes(self, task: Task, head: Task) -> bool:
        """Whether starting `task` takes what `head` still needs: the last place on a name
        both claim, or the last place under their kind's cap; or `head` may not start while
        `task` runs. A name or a cap with room for both is not taken."""
        if any(self._held.get(name, 0) + 1 >= self.capacity(name) for name in set(task.claims) & set(head.claims)):
            return True
        cap = self.runner.config(head).max_concurrent
        if task.kind == head.kind and cap is not None and sum(1 for t in self._running.values() if t.kind == head.kind) + 1 >= cap:
            return True
        return self._conflicts(head, task)

    # --- progress -----------------------------------------------------------

    def run(self) -> dict[str, Any]:
        """Run the queue to its end on a new event loop (`run_async`), and return its
        summary: `wall_s`, `finished`, `ok`, `by_stop` (results by stop value), `by_kind`
        (`n`, `ok`, `wall_s` of each kind), `cancelled` (the cancelled tasks' keys) and
        `deferred` (the deferred tasks' keys); `summary_counts` says what it counts.

        From a thread whose event loop is running (an `async def` function, a notebook)
        it raises RuntimeError: `await queue.run_async()` there instead. Ctrl-C ends the
        loop's wait at once and raises `KeyboardInterrupt`, as in any Python code."""
        return run_sync(self.run_async, called="WorkQueue.run()", instead="await queue.run_async()")

    async def run_async(self) -> dict[str, Any]:
        """Run the queue to its end on the running event loop, and return its summary
        (`run` lists its keys). Each task's runner call runs on a thread of the queue's
        own pool, so the event loop stays free while tasks run; every callback, and
        `add()` and `extend()`, run on the event loop's thread. It ends when no task is
        queued or running, and `between_passes` (when given) says no more will come.

        A task that another coroutine of the same event loop adds while the queue waits
        (`add`, `extend`) wakes the queue: it may start at once. Await it once per queue:
        a queue runs one loop at a time."""
        t0 = time.monotonic()
        loop = asyncio.get_running_loop()
        self._wake = asyncio.Event()
        try:
            with ThreadPoolExecutor(max_workers=self.max_concurrent) as pool:
                while True:
                    more = await self.between_passes() if self.between_passes is not None else False
                    finished = self._finished
                    self._start_ready(loop, pool)
                    if self._finished != finished:
                        # The pass finished a task without a launch (a rest, a closed time box,
                        # work that cannot finish): a task after it can start now, and so can
                        # what its follow-ups queued. The pass looked at neither.
                        continue
                    if not self._running:
                        if not self._queued:
                            if not more or self.past_hard_stop():
                                break
                            # Work outside the queue may still add tasks: wait for one, at most
                            # until the grace window ends.
                            left = self.hard_stop_at - time.monotonic() if self.hard_stop_at is not None else POLL_S
                            await self._wait(set(), max(0.0, min(POLL_S, left)))
                            continue
                        # Nothing runs, and the pass started and finished nothing: what is
                        # queued waits for a retry, for answers, or nothing can launch it.
                        if await self._sleep_until_retry():
                            continue
                        # Until the run tells of an answer (`answered`): only answers may let a
                        # task start, or no queued task would begin an attempt that more than
                        # the tasks whose attempt goes on keeps back.
                        if self._waits_for_answers() or not any(
                            not self._goes_on(t) and not self._held_by_waiting(t) for t in self._queued.values()
                        ):
                            await self._wait(set(), POLL_S)
                            continue
                        self._give_up()
                        continue
                    for fut in await self._wait(set(self._running), POLL_S):
                        self._on_done(self._running.pop(fut), fut)
        finally:
            self._wake = None
        return self._summary(time.monotonic() - t0)

    async def _wait(self, running: set[asyncio.Future[TaskResult]], timeout: float) -> set[asyncio.Future[TaskResult]]:
        """Wait until one of `running` finishes, a task is added from outside the pass
        (`add` sets `_wake`), or `timeout` passes; the futures of `running` that finished.
        What the pass itself added is no reason to wake: the next pass sees it anyway."""
        assert self._wake is not None
        self._wake.clear()
        woken = asyncio.ensure_future(self._wake.wait())
        try:
            done, _ = await asyncio.wait(running | {woken}, timeout=timeout, return_when=asyncio.FIRST_COMPLETED)
        finally:
            woken.cancel()
        return {fut for fut in running if fut in done}

    def _defer_closed(self, now: float) -> None:
        """Defer every queued task a time box no longer lets launch (`_closed`), but one whose
        attempt goes on: a box decides whether an attempt may begin."""
        closed = [(t, why) for t in self._queued.values() if not self._goes_on(t) and (why := self._closed(t, now)) is not None]
        for t, _ in closed:
            self._dequeue(t)
        for t, why in closed:
            self._defer(t, why)

    def _known_est(self, task: Task) -> float | None:
        if task.estimate_s is not None:
            return task.estimate_s
        return self._estimate_fn(task) if self._estimate_fn is not None else None

    def _est(self, task: Task) -> float:
        est = self._known_est(task)
        return est if est is not None else DEFAULT_ESTIMATE_S

    def _blevel(self, task: Task, memo: dict[str, float]) -> float:
        """Bottom level: this task's estimate plus the longer of the longest
        path through the queued tasks after it (Kwok & Ahmad 1999, the HLFET
        family) and its `tail_s`, the work after it not queued yet. Memoized,
        cycle-safe (a key revisited while open contributes nothing), and
        iterative, so a long chain costs no stack."""
        on_path: set[str] = set()
        stack: list[tuple[Task, bool]] = [(task, False)]
        while stack:
            t, expanded = stack.pop()
            successors = self._successors.get(t.key, {}).values()
            if expanded:
                on_path.discard(t.key)
                tail = max((memo.get(d.key, 0.0) for d in successors), default=0.0)
                memo[t.key] = self._est(t) + max(tail, t.tail_s or 0.0)
            elif t.key not in memo and t.key not in on_path:
                on_path.add(t.key)
                stack.append((t, True))
                stack.extend((d, False) for d in successors if d.key not in memo and d.key not in on_path)
        return memo[task.key]

    def _overdue(self, task: Task, now: float, ready: Mapping[str, float] | None = None) -> bool:
        """Whether `task` waited `overdue_s` since it became startable; `ready`: when each task
        did, when not `_ready_since`."""
        since = (self._ready_since if ready is None else ready).get(task.id)
        return since is not None and now - since >= self.overdue_s

    def _order(self, tasks: list[Task], memo: dict[str, float], now: float, ready: Mapping[str, float] | None = None) -> list[Task]:
        """The launch order (the module docstring). First the tasks in a time box's
        endgame, the smallest bottom level first. Then
        overdue tasks, the longest waiting first (tasks that became startable
        together: the highest bottom level first); then the highest bottom level.
        In each, the highest `priority` breaks a tie, then arrival. `ready`: when each task
        became startable, when not `_ready_since`."""
        since = self._ready_since if ready is None else ready

        def key(t: Task) -> tuple:
            seq = self._seq.get(t.id, 0)
            if self._endgame_box(t, now) is not None:
                return (0, self._blevel(t, memo), -t.priority, seq)
            if self._overdue(t, now, since):
                return (1, since[t.id], -self._blevel(t, memo), -t.priority, seq)
            return (2, 0.0, -self._blevel(t, memo), -t.priority, seq)

        return sorted(tasks, key=key)

    def _entry(self, name: str) -> int | ClaimCapacity:
        """`name`'s own entry in `claim_capacity`, else the longest pattern that matches it; 1."""
        if name in self.claim_capacity:
            return self.claim_capacity[name]
        for pattern in self._claim_patterns:
            if fnmatch.fnmatchcase(name, pattern):
                return self.claim_capacity[pattern]
        return 1

    def _capacity(self, name: str, held: int) -> int:
        entry = self._entry(name)
        return entry if isinstance(entry, int) else entry.allowed(held)

    def capacity(self, name: str) -> int:
        """How many tasks may hold `name` at once, now, those that run and those whose attempt
        goes on: its own entry in `claim_capacity`, else the longest pattern that matches it; 1
        when none does. A `ClaimCapacity` is asked with the number of tasks that hold it."""
        return self._capacity(name, self._held.get(name, 0))

    def _start_ready(self, loop: asyncio.AbstractEventLoop, pool: ThreadPoolExecutor) -> None:
        now = time.monotonic()
        for entry in self.claim_capacity.values():
            if not isinstance(entry, int):
                entry.refresh()
        self._defer_closed(now)
        for t in self._queued.values():  # each task's wait starts when it could start but for resources
            if t.id not in self._ready_since and self._startable(t, now):
                self._ready_since[t.id] = now
        memo: dict[str, float] = {}
        late = self._late(memo, now)
        order = self._order(list(self._queued.values()), memo, now)
        order = [t for t in order if t.id not in late] + [t for t in order if t.id in late]
        head: Task | None = None  # the first task in the order that cannot start
        guarded = False
        started = 0
        for i, task in enumerate(order):
            if len(self._running) >= self.slots():
                # Every slot is taken. A late task the pass did not reach lost its slot to
                # work more likely to finish: deferred, when this pass started that work.
                if started:
                    self._defer_displaced([t for t in order[i:] if t.id in late], late)
                break
            if task.id not in self._queued:
                continue  # finished since the order was made: a deferral in this pass let a resume skip it
            # A task whose answer came goes on with its attempt, the task it was, its claims
            # held: no box, guard or deferral stands in its way. Any other begins a new attempt.
            waited = self._waited.get(task.id)
            if waited is None and self._closed(task, now) is not None:
                continue  # queued by a deferral's follow-up; deferred on the next pass
            if not self._startable(task, now):
                continue
            if not self._fits(task):
                if head is None:
                    head = task
                    guarded = self._overdue(task, now) and self._possible(task)
                continue
            if waited is None and guarded and head is not None and self._takes(task, head):
                continue  # the starvation guard
            why = self._deferral(task) if waited is None else None
            if why:  # the runner has no way to launch it now
                self._dequeue(task)
                self._defer(task, why)
                continue
            self._dequeue(task)
            if task.fingerprint_at_start and waited is None and self._attempt.get(task.id, 0) == 0:
                # Its first attempt in this invocation takes the fingerprint as it starts (`skip` was
                # asked when its dependencies were done); a retry starts with the task that one made.
                task = self._starting(task)
            attempt = self._attempt.get(task.id, 0) + (1 if waited is None else 0)
            self._attempt[task.id] = attempt
            event = "start" if waited is None else "continued"
            self.on_event(event, task, attempt=attempt, running=len(self._running) + 1, slots=self.slots())
            if waited is None:
                self._occupy(task)
            self._running[loop.run_in_executor(pool, _run_going_on, self.runner, task, waited)] = task
            started += 1

    def _skip_startable(self, tasks: Iterable[Task]) -> None:
        """Ask `skip` about each of `tasks` whose fingerprint is complete only when it starts
        (`Task.fingerprint_at_start`), that is queued, not asked before, and whose
        dependencies are done: given as it starts (`starting`), it finishes as `skipped` at
        once when `skip` accepts it; else it stays queued."""
        if self._skip is None:
            return
        now = time.monotonic()
        for task in tasks:
            if not task.fingerprint_at_start or task.id in self._asked or task.id in self._attempt:
                continue
            if not self._startable(task, now) or task.id not in self._queued:
                continue
            self._asked.add(task.id)
            started = self._starting(task)
            if self._skip(started):
                self._dequeue(task)
                self._settle(TaskResult.skipped(started))

    def _late(self, memo: dict[str, float], now: float) -> dict[str, Deferral]:
        """The late tasks, by `.id`, each with its deferral: startable, of the tasks that would
        begin an attempt, in a time box's endgame before its deadline, and with a finish chance below
        `FINISH_CHANCE`."""
        late: dict[str, Deferral] = {}
        for t in self._queued.values():
            if self._goes_on(t) or not self._startable(t, now):
                continue  # the endgame displaces no attempt that goes on
            for box in self._boxes(t):
                left = box.deadline_at - now
                if left <= 0 or now < box.deadline_at - box.slack_s:
                    continue
                chance = self._finish_chance(t, left, memo)
                if chance is not None and chance < FINISH_CHANCE:
                    need = self._blevel(t, memo)
                    reason = _named(
                        f"cannot finish before the deadline: needs {need:.0f}s, {left:.0f}s left, finish chance {chance:.0%}", box
                    )
                    late[t.id] = Deferral(reason, box.cause("cannot_finish", need_s=round(need), left_s=round(left)))
                    break
        return late

    def _finish_chance(self, task: Task, left: float, memo: dict[str, float]) -> float | None:
        """The chance that `task` and the work after it end within `left` seconds: from its
        own `estimate_s`, else the `finish_chance` callback, else the `estimate` callback; a
        point estimate gives 1 or 0. None when none of them knows the task."""
        after = max((self._blevel(d, memo) for d in self._successors.get(task.key, {}).values()), default=0.0)
        if task.estimate_s is None and self._finish_chance_fn is not None:
            chance = self._finish_chance_fn(task, left, after)
            if chance is not None:
                return chance
        est = self._known_est(task)
        if est is None:
            return None
        return 1.0 if est + max(after, task.tail_s or 0.0) <= left else 0.0

    def _defer_displaced(self, tasks: list[Task], late: Mapping[str, Deferral]) -> None:
        """Defer each of the late `tasks` still queued: every slot went to other tasks."""
        ids = {t.id for t in tasks}
        displaced = [t for t in self._queued.values() if t.id in ids]
        for t in displaced:
            self._dequeue(t)
        for t in displaced:
            self._defer(t, late[t.id])

    def _occupy(self, task: Task) -> None:
        """`task` begins an attempt: it holds the names it claims until the attempt ends
        (`_release`), also while it waits for an answer."""
        for name in set(task.claims):
            self._held[name] = self._held.get(name, 0) + 1
            entry = self._entry(name)
            if not isinstance(entry, int):
                entry.started(task.key)

    def _release(self, task: Task) -> None:
        """The attempt of `task` ended: the names it claims are free of it."""
        for name in set(task.claims):
            self._held[name] -= 1
            if self._held[name] <= 0:
                del self._held[name]
            entry = self._entry(name)
            if not isinstance(entry, int):
                entry.ended(task.key)

    def _deferral(self, task: Task) -> Deferral | None:
        """The runner's `Deferral` of `task` now (`deferral`), if it gives one."""
        ask = getattr(self.runner, "deferral", None)
        if ask is None:
            return None
        try:
            return ask(task)
        except Exception as exc:  # a broken check must not stop the queue: launch, and say so
            self.on_event("note", task, deferral_failed=repr(exc)[:200])
            return None

    def _starting(self, task: Task) -> Task:
        """The task as it starts: `task` with the fingerprint, the outside state's digest and
        the fingerprint's parts of the task the runner gives (`starting`), if it gives one.
        Nothing else of what the runner gives is taken, so the task that starts has the id,
        the key, the dependencies and the claims the queue holds it by. A hook that raises
        leaves the task as it was, and says so."""
        ask = getattr(self.runner, "starting", None)
        if ask is None:
            return task
        try:
            given = ask(task)
            return replace(task, fingerprint=given.fingerprint, outside=given.outside, fingerprint_parts=given.fingerprint_parts)
        except Exception as exc:  # a broken hook must not stop the queue
            self.on_event("note", task, starting_failed=repr(exc)[:200])
            return task

    def _on_done(self, task: Task, fut: asyncio.Future[TaskResult]) -> None:
        cancelled = task.id in self._cancelled  # `cancel` was called: not retried
        self._cancelled.discard(task.id)
        try:
            res: TaskResult = fut.result()
        except Exception as exc:  # one task must not stop the driver
            res = TaskResult.launch_failed(task, f"exception: {exc!r}")
        self._woken.discard(task.id)
        if res.stop == STOP_ASKED:
            if not cancelled:
                # Not an end: the attempt waits, queued first, for the answer to its question,
                # its claims held.
                self._waited[task.id] = res
                self._not_before.pop(task.id, None)
                self._enqueue(task, first=True)
                self.on_event("asked", task, question=res.question if res.question is not None else 0)
                return
            res = self._end_asked(task, res)  # a cancel came as it stopped: its attempt ends
        self._waited.pop(task.id, None)
        self._release(task)
        if res.stop == STOP_DEFERRED:  # started, then found no way to launch: never launched
            self.on_event("deferred", task, reason=res.reason, cause=res.cause)
            self._ready_since.pop(task.id, None)
            self.deferred.append(task)
            self._settle(res)
            return
        self._record(res, self._attempt.get(task.id, 0))
        if res.stop in self.throttle_on:
            self._consec_throttled += 1
            if self._consec_throttled >= 2 and time.monotonic() >= self._throttled_until:
                self._throttled_until = time.monotonic() + self.throttle_s
                self.on_event("throttle", task, slots=self.slots(), throttle_s=self.throttle_s)
        else:
            self._consec_throttled = 0

        past_a_deadline = any(time.monotonic() >= box.deadline_at for box in self._boxes(task))
        if res.stop in self.retry_on and res.retryable and self._attempt.get(task.id, 1) < 2 and not past_a_deadline and not cancelled:
            # Full jitter (AWS's "Exponential Backoff and Jitter"): with a
            # fixed wait, every task that failed in the same outage would
            # retry at the same instant.
            wait_s = random.uniform(0, self.retry_wait_s)
            self.on_event("retry", task, stop=res.stop, wait_s=wait_s, reason=res.reason)
            self._not_before[task.id] = time.monotonic() + wait_s  # its wait starts again after the retry wait
            self._enqueue(task, first=True)
            return
        self._settle(res)

    def _record(self, res: TaskResult, attempt: int) -> None:
        """Report what the runner noted beside `res` (`TaskResult.notes`), and give `res` to
        `on_result` as attempt `attempt`."""
        if res.notes:
            self.on_event("note", res.task, **res.notes)
        if self._on_result is not None:
            try:
                self._on_result(res, attempt)
            except Exception as exc:  # recording never stops progress
                self.on_event("note", res.task, record_failed=repr(exc)[:200])

    def _end_asked(self, task: Task, asked: TaskResult) -> TaskResult:
        """The result of the attempt of `task` that stopped `asked` (`asked`), ended by a
        cancel: the runner's `end_asked(task, asked)`, when it has one, which launches nothing
        and gives the attempt's result, `cancelled`, with its launches; else `cancelled`, with
        none."""
        ask = getattr(self.runner, "end_asked", None)
        if ask is not None:
            try:
                return ask(task, asked)
            except Exception as exc:  # a broken hook must not stop the queue: the task ends anyway
                self.on_event("note", task, end_asked_failed=repr(exc)[:200])
        return TaskResult.cancelled(task)

    def _settle(self, res: TaskResult) -> None:
        """Finish `res`, and every result its follow-ups settle in turn, from
        one deque: a call made while a drain is under way only appends."""
        self._settling.append(res)
        if self._draining:
            return
        self._draining = True
        try:
            while self._settling:
                self._finish(self._settling.popleft())
        finally:
            self._draining = False

    def _finish(self, res: TaskResult) -> None:
        """Close one task; queue whatever `follow_up` returns.

        A `duplicate_key` result leaves the key's bookkeeping alone (the key
        belongs to the task in flight). A `deferred` result marks its key done,
        so a task after it can launch, but is no `end` and no entry
        in `results`: it never launched.

        `follow_up()` is caller-supplied logic (deciding what runs next) — a
        bug or an unexpected state shape in one callback must not take down
        every other item's progress. A raise here just means this one
        result's follow-up work never gets queued; everything already running
        or queued continues.
        """
        task = res.task
        self._finished += 1
        if res.stop != STOP_DUPLICATE_KEY:
            self._done_keys.add(task.key)
            self._inflight_keys.discard(task.key)
        if res.stop not in (STOP_DEFERRED, STOP_DUPLICATE_KEY):
            self.results.append(res)
            self._done[task.id] = res
            self.on_event("end", task, attempt=self._attempt.get(task.id, 0), **res.summary())
        try:
            follow_ups = self.follow_up(res)
        except Exception as exc:  # one callback must not stop the queue
            self.on_event("note", task, follow_up_failed=repr(exc)[:300])
            follow_ups = []
        self.extend(follow_ups)
        if res.stop != STOP_DUPLICATE_KEY:  # its key is done: what waited for it may be skipped now
            self._skip_startable(list(self._successors.get(task.key, {}).values()))

    async def _sleep_until_retry(self) -> bool:
        """Wait for the next retry time when retries are pending (a task added from
        outside ends the wait early)."""
        now = time.monotonic()
        waits = [self._not_before[t.id] - now for t in self._queued.values() if self._not_before.get(t.id, 0.0) > now]
        if not waits:
            return False
        await self._wait(set(), min(max(0.05, min(waits)), 5.0))
        return True

    def _give_up(self) -> None:
        """Nothing runs, and a pass could start nothing: defer the queued tasks that nothing
        can launch, each with its cause. One names a key in `after` that is neither done nor
        in flight (`dependency_not_queued`); one whose dependencies are done finds no room
        with nothing running (`no_capacity`: a claim capacity or its kind's cap is 0). A
        task that only waits for one of them stays queued: the deferral marks that key
        done, as any deferral does, so the next pass may start it. With no such task, every
        queued task waits for another: they wait for each other, and all are deferred
        (`dependency_cycle`), but those that only what the tasks whose attempt goes on hold keeps
        back (`_held_by_waiting`). `no_capacity` counts no task whose attempt goes on. A task
        whose attempt goes on is never given up: the loop waits for its answer, and the run's
        close answers it (`_waits_for_answers`). (`Queue.lean`'s `giveUpList`.)"""
        fresh = [t for t in self._queued.values() if not self._goes_on(t)]
        running = list(self._running.values())
        stuck: list[tuple[Task, Deferral]] = []
        for t in fresh:
            waits_for = [d for d in t.after if d not in self._done_keys]
            if any(d not in self._inflight_keys for d in waits_for):
                stuck.append((t, _NOT_QUEUED))
            elif not waits_for and not self._free(t, running):
                stuck.append((t, _NO_CAPACITY))
        if not stuck:
            stuck = [(t, _CYCLE) for t in fresh if not self._held_by_waiting(t)]
        for t, _ in stuck:
            self._dequeue(t)
        for t, why in stuck:
            self._defer(t, why)

    def _defer(self, task: Task, deferral: Deferral) -> None:
        """Not launched: reported as `deferred`, then finished as such."""
        self.on_event("deferred", task, reason=deferral.reason, cause=deferral.cause)
        self.deferred.append(task)
        self._settle(TaskResult.deferred(task, deferral))

    def _summary(self, wall_s: float) -> dict[str, Any]:
        return {"wall_s": round(wall_s, 1), **summary_counts(self.results), "deferred": [t.key for t in self.deferred]}


def summary_counts(results: Iterable[TaskResult]) -> dict[str, Any]:
    """What a queue's summary counts of the results of the tasks it finished: `finished`, `ok`
    (the results that are ok), `by_stop` (the results by stop value), `by_kind` (`n`, `ok`,
    `wall_s` of each kind) and `cancelled` (the keys of the results with stop `cancelled`,
    which are never ok). A pipeline counts what flow code got of each task: the cancel, in place
    of an attempt that ended as the cancel came (`RunReport.summary`)."""
    results = list(results)
    by_stop: dict[str, int] = {}
    for r in results:
        by_stop[r.stop] = by_stop.get(r.stop, 0) + 1
    # Per-kind count and wall time. A domain's own per-kind figures (calls,
    # context use) come from its own summary, not from this one.
    by_kind: dict[str, dict[str, Any]] = {}
    for k in {r.task.kind for r in results}:
        rs = [r for r in results if r.task.kind == k]
        by_kind[k] = {"n": len(rs), "ok": sum(1 for r in rs if r.ok), "wall_s": round(sum(r.wall_s for r in rs), 1)}
    return {
        "finished": len(results),
        "ok": sum(1 for r in results if r.ok),
        "by_stop": by_stop,
        "by_kind": by_kind,
        "cancelled": [r.task.key for r in results if r.stop == STOP_CANCELLED],
    }
