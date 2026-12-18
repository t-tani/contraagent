"""`WorkQueue`: every accepted task finishes once through `follow_up`, without recursion."""

import dataclasses
import inspect
import json
import random
import sys
import threading
import time
from types import SimpleNamespace

import contraagent._internal.dispatch.queue as queue_module
from contraagent import DeferralCause, Task, TaskResult
from contraagent._internal.dispatch.queue import FINISH_CHANCE
from contraagent._internal.dispatch.task import TimeBox
from contraagent.engine import Deferral, JournalEstimates, WorkQueue


def shield(seconds: float = 3600.0, at: float | None = None) -> tuple[TimeBox, ...]:
    """The time boxes of a task created in a shield box of `seconds` from now (`at`, on the queue's
    clock): the flow's clean-up, which launches past the run's deadline within its grace window."""
    now = time.monotonic() if at is None else at
    return (TimeBox._of(deadline=None, deadline_s=seconds, deadline_at=now + seconds, slack_s=seconds / 4, shield=True, name="0#0"),)


class Runner:
    """Runs a task by sleeping `params["sleep"]`, then waiting up to `params["gate_s"]` for
    the gate `params["gate"]` to be set, and ending with `params["stop"]`."""

    def __init__(self) -> None:
        self.launched: list[str] = []
        self.gates: dict[str, threading.Event] = {}
        self._lock = threading.Lock()

    def gate(self, name: str) -> threading.Event:
        with self._lock:
            return self.gates.setdefault(name, threading.Event())

    def config(self, task: Task) -> SimpleNamespace:
        return SimpleNamespace(max_concurrent=None)

    def run(self, task: Task) -> TaskResult:
        with self._lock:
            self.launched.append(task.key)
        time.sleep(task.params.get("sleep", 0.0))
        if "gate" in task.params:
            self.gate(task.params["gate"]).wait(timeout=task.params.get("gate_s", 10.0))
        stop = task.params.get("stop", "completed")
        return TaskResult(task=task, ok=stop == "completed", stop=stop)


def test_a_long_chain_of_skipped_follow_ups_drains_without_recursion():
    n = 2000
    seen: list[str] = []

    def follow_up(result: TaskResult) -> list[Task]:
        seen.append(result.stop)
        i = int(result.task.key.removeprefix("k")) + 1
        return [Task("step", key=f"k{i}")] if i < n else []

    runner = Runner()
    q = WorkQueue(runner, follow_up=follow_up, skip=lambda task: True)
    assert q.add(Task("step", key="k0"))
    assert len(seen) == n and set(seen) == {"skipped"}  # finished inside add(), at depth 1
    summary = q.run()
    assert runner.launched == [] and summary["by_stop"] == {"skipped": n}


def test_skip_is_asked_per_task():
    runner = Runner()
    q = WorkQueue(runner, skip=lambda task: task.kind == "old")
    q.add(Task("old", key="a"))
    q.add(Task("new", key="b"))
    q.run()
    assert runner.launched == ["b"] and {r.task.key: r.stop for r in q.results} == {"a": "skipped", "b": "completed"}


def test_a_deferred_task_finishes_through_follow_up_and_its_follow_up_still_runs():
    seen: list[tuple[str, str]] = []

    def follow_up(result: TaskResult) -> list[Task]:
        seen.append((result.task.key, result.stop))
        if result.stop == "deferred":
            return [Task("report", key="report", time_boxes=shield())]
        return []

    events: list[tuple[str, str]] = []
    runner = Runner()
    q = WorkQueue(
        runner,
        follow_up=follow_up,
        deadline_s=0.001,
        on_event=lambda event, task, **f: events.append((event, task.key)),
    )
    q.add(Task("scan", key="scan"))
    time.sleep(0.01)
    summary = q.run()
    assert seen == [("scan", "deferred"), ("report", "completed")]
    assert runner.launched == ["report"]
    assert summary["deferred"] == ["scan"] and summary["finished"] == 1  # a deferral is not a finished launch
    assert ("deferred", "scan") in events and ("end", "scan") not in events


def test_follow_ups_of_a_deferral_with_no_way_to_launch_are_deferred_too():
    seen: list[tuple[str, str]] = []

    def follow_up(result: TaskResult) -> list[Task]:
        seen.append((result.task.key, result.stop))
        return [Task("b", key="b", after=("never",))] if result.task.key == "a" else []

    q = WorkQueue(Runner(), follow_up=follow_up)
    q.add(Task("a", key="a", after=("never",)))
    q.run()
    assert seen == [("a", "deferred"), ("b", "deferred")]


def test_a_refused_follow_up_task_finishes_as_duplicate_key():
    seen: list[TaskResult] = []
    retry = Task("slow", key="slow")

    def follow_up(result: TaskResult) -> list[Task]:
        seen.append(result)
        return [retry] if result.task.key == "fast" else []

    def on_event(event, task, **fields):
        if event == "duplicate_key_refused":
            runner.gate("refused").set()

    runner = Runner()
    q = WorkQueue(runner, follow_up=follow_up, on_event=on_event)
    q.add(Task("slow", key="slow", params={"gate": "refused"}))  # in flight until the retry is refused
    q.add(Task("fast", key="fast"))
    q.run()
    by_task = {id(r.task): r.stop for r in seen}
    assert by_task[id(retry)] == "duplicate_key"
    assert sorted(runner.launched) == ["fast", "slow"]
    assert {r.task.key: r.stop for r in q.results} == {"fast": "completed", "slow": "completed"}


def test_tail_s_counts_toward_the_critical_path():
    starts: list[str] = []
    q = WorkQueue(
        Runner(),
        max_concurrent=1,
        on_event=lambda event, task, **f: starts.append(task.key) if event == "start" else None,
    )
    q.add(Task("a", key="plain", estimate_s=10))
    q.add(Task("a", key="tail", estimate_s=10, tail_s=100))
    q.run()
    assert starts == ["tail", "plain"]


def test_a_dependency_chain_longer_than_the_recursion_limit_is_ordered():
    # A low limit for the run proves the same as a chain of thousands: nothing recurses per task.
    # The limit counts from the test's own depth, which pytest's plugins set.
    limit = sys.getrecursionlimit()
    sys.setrecursionlimit(len(inspect.stack(0)) + 150)
    try:
        n = sys.getrecursionlimit() + 200
        q = WorkQueue(Runner(), max_concurrent=1)
        for i in range(n):
            q.add(Task("step", key=f"k{i}", after=(f"k{i - 1}",) if i else ()))
        summary = q.run()
    finally:
        sys.setrecursionlimit(limit)
    assert summary["ok"] == n


def test_a_task_of_a_shield_box_after_a_deferred_one_launches():
    runner = Runner()
    q = WorkQueue(runner, deadline_s=0.001)
    q.add(Task("scan", key="scan"))
    q.add(Task("report", key="report", after=("scan",), time_boxes=shield()))
    time.sleep(0.01)
    summary = q.run()
    assert runner.launched == ["report"] and summary["deferred"] == ["scan"]


# --- the order, the starvation guard and the deadline -------------------------------------


def starts_of(**options):
    """A queue over `Runner` and the keys in the order they start."""
    starts: list[str] = []
    q = WorkQueue(Runner(), on_event=lambda event, task, **f: starts.append(task.key) if event == "start" else None, **options)
    return q, starts


def two_claims(overdue_s: float) -> list[str]:
    """`head` claims two names; `heavy` is held when it arrives, `net` is free, and three
    lower `fillers` claim `net` (the P1 probe of the scheduling report). `hold` holds
    `heavy` until `net0` starts, or for 2 s when nothing starts it."""
    runner, starts = Runner(), []

    def on_event(event, task, **fields):
        if event == "start":
            starts.append(task.key)
            if task.key == "net0":
                runner.gate("net0").set()

    q = WorkQueue(runner, max_concurrent=4, overdue_s=overdue_s, on_event=on_event)
    q.add(Task("hold", key="hold", claims=("heavy",), params={"gate": "net0", "gate_s": 2.0}))
    q.add(Task("kick", key="kick"))

    def follow_up(res: TaskResult) -> list[Task]:
        if res.task.key != "kick":
            return []
        head = Task("head", key="head", claims=("heavy", "net"), estimate_s=5000)
        return [head] + [Task("filler", key=f"net{i}", claims=("net",), estimate_s=10, params={"sleep": 0.1}) for i in range(3)]

    q.follow_up = follow_up
    q.run()
    return starts


def test_an_overdue_task_that_claims_two_names_keeps_the_free_one():
    assert two_claims(overdue_s=0.0) == ["hold", "kick", "head", "net0", "net1", "net2"]
    starts = two_claims(overdue_s=60.0)  # not overdue yet: greedy, the fillers take `net`
    assert starts.index("net0") < starts.index("head")


def test_an_overdue_task_of_a_capped_kind_keeps_its_place_under_the_cap():
    class Capped(Runner):
        def config(self, task: Task) -> SimpleNamespace:
            return SimpleNamespace(max_concurrent=1 if task.kind == "k" else None)

    starts: list[str] = []
    q = WorkQueue(
        Capped(),
        overdue_s=0.0,
        on_event=lambda event, task, **f: starts.append(task.key) if event == "start" else None,
    )
    q.add(Task("hold", key="hold", claims=("heavy",), estimate_s=5000, params={"sleep": 0.2}))
    q.add(Task("k", key="head", claims=("heavy",), estimate_s=1000))
    q.add(Task("k", key="low", estimate_s=1))
    q.run()
    assert starts == ["hold", "head", "low"]  # `low` would have taken kind k's one place


def test_a_task_waiting_longer_than_overdue_s_goes_before_a_higher_level_one():
    def order(overdue_s: float) -> list[str]:
        q, starts = starts_of(max_concurrent=1, overdue_s=overdue_s)
        q.add(Task("a", key="first", estimate_s=100, params={"sleep": 0.1}))
        q.add(Task("a", key="low", estimate_s=1))
        q.follow_up = lambda res: [Task("a", key="high", estimate_s=1000)] if res.task.key == "first" else []
        q.run()
        return starts

    assert order(overdue_s=0.05) == ["first", "low", "high"]
    assert order(overdue_s=60.0) == ["first", "high", "low"]


def test_before_the_deadline_less_slack_the_longest_work_goes_first_and_after_it_the_shortest():
    def order(slack_s: float) -> list[str]:
        q, starts = starts_of(max_concurrent=1, deadline_s=60, slack_s=slack_s)
        q.add(Task("a", key="big", estimate_s=3, tail_s=2))
        q.add(Task("a", key="small", estimate_s=1))
        q.add(Task("report", key="report", estimate_s=2))
        q.run()
        return starts

    assert order(slack_s=0.0) == ["big", "report", "small"]
    assert order(slack_s=60.0) == ["small", "report", "big"]  # the shortest first only from there


def test_a_task_of_a_shield_box_is_not_ordered_for_the_deadlines_outside_it():
    """In the run's endgame, the tasks held to its deadline come first; a task of a shield box is
    not held to it, so it comes after them, by its own bottom level."""
    q, starts = starts_of(max_concurrent=1, deadline_s=60, slack_s=60)
    q.add(Task("a", key="big", estimate_s=3))
    q.add(Task("report", key="report", estimate_s=1, time_boxes=shield()))
    q.add(Task("a", key="small", estimate_s=2))
    q.run()
    assert starts == ["small", "big", "report"]


def test_a_task_that_cannot_finish_before_the_deadline_is_deferred_when_other_tasks_take_the_slots():
    seen: list[tuple[str, str, str]] = []
    q, starts = starts_of(max_concurrent=2, deadline_s=30, slack_s=30)
    q.follow_up = lambda res: seen.append((res.task.key, res.stop, res.reason)) or []
    q.add(Task("a", key="huge", estimate_s=20, tail_s=100))
    q.add(Task("a", key="fits", estimate_s=1))
    q.add(Task("a", key="unknown"))  # no estimate: never deferred for the deadline
    q.add(Task("report", key="report", estimate_s=100, time_boxes=shield()))  # held to its own box, not the run's
    summary = q.run()
    assert sorted(starts) == ["fits", "report", "unknown"]
    assert summary["deferred"] == ["huge"]
    [(_, stop, reason)] = [s for s in seen if s[0] == "huge"]
    assert stop == "deferred" and reason.startswith("cannot finish before the deadline: needs 120s")


def test_priority_breaks_a_tie_of_bottom_levels_highest_first():
    q, starts = starts_of(max_concurrent=1)
    q.add(Task("a", key="plain", estimate_s=10))
    q.add(Task("a", key="low", estimate_s=10, priority=-1))
    q.add(Task("a", key="high", estimate_s=10, priority=2.5))
    q.add(Task("a", key="mid", estimate_s=10, priority=1))
    q.add(Task("a", key="plain2", estimate_s=10))
    q.run()
    assert starts == ["high", "mid", "plain", "plain2", "low"]  # equal priorities: arrival


def test_priority_does_not_beat_a_larger_bottom_level():
    q, starts = starts_of(max_concurrent=1)
    q.add(Task("a", key="urgent", estimate_s=1, priority=100))
    q.add(Task("a", key="long", estimate_s=10))
    q.add(Task("a", key="tail", estimate_s=1, tail_s=5))
    q.run()
    assert starts == ["long", "tail", "urgent"]


def test_priority_does_not_beat_an_overdue_task():
    def order(overdue_s: float) -> list[str]:
        q, starts = starts_of(max_concurrent=1, overdue_s=overdue_s)
        q.add(Task("a", key="first", estimate_s=100, params={"sleep": 0.1}))
        q.add(Task("a", key="waiting", estimate_s=1))
        q.follow_up = lambda res: [Task("a", key="late", estimate_s=1, priority=10)] if res.task.key == "first" else []
        q.run()
        return starts

    assert order(overdue_s=0.05) == ["first", "waiting", "late"]
    assert order(overdue_s=60.0) == ["first", "late", "waiting"]


def test_in_a_time_box_endgame_priority_breaks_ties_only():
    q, starts = starts_of(max_concurrent=1, deadline_s=60, slack_s=60)
    q.add(Task("a", key="plain", estimate_s=1))
    q.add(Task("a", key="high", estimate_s=1, priority=5))
    q.add(Task("a", key="short", estimate_s=0.5, priority=-3))
    q.add(Task("report", key="report", estimate_s=2))
    q.run()
    assert starts == ["short", "high", "plain", "report"]


class Spans(Runner):
    """Records each task's (start, end) to tell which ran at the same time."""

    def __init__(self) -> None:
        super().__init__()
        self.spans: dict[str, tuple[float, float]] = {}

    def run(self, task: Task) -> TaskResult:
        t0 = time.monotonic()
        res = super().run(task)
        self.spans[task.key] = (t0, time.monotonic())
        return res

    def overlap(self, a: str, b: str) -> bool:
        (a0, a1), (b0, b1) = self.spans[a], self.spans[b]
        return a0 < b1 and b0 < a1


# --- what a deferral queues during a pass ---------------------------------------------


class Resting(Runner):
    """A runner whose credential rests for `resting` kinds: it defers them (`deferral`)."""

    def __init__(self, resting: set[str]) -> None:
        super().__init__()
        self.resting = resting

    def deferral(self, task: Task) -> Deferral | None:
        return Deferral("personal rests", {"cause": "rest"}) if task.kind in self.resting else None


def finishes_after(deferred_key: str, *follow: Task):
    """A follow-up that answers `deferred_key`'s deferral with `follow`; `seen`: how each task ended."""
    seen: dict[str, str] = {}

    def follow_up(res: TaskResult) -> list[Task]:
        seen[res.task.key] = res.stop
        return list(follow) if res.task.key == deferred_key and res.stop == "deferred" else []

    return follow_up, seen


def test_a_task_a_rest_s_follow_up_queues_launches():
    """The H1 shape: a rest defers the only task, nothing runs, and its follow-up queues a
    Python task in the same pass. It launches (it was deferred as never queued)."""
    runner = Resting({"write"})
    follow_up, seen = finishes_after("write", Task("lint_check", key="lint_check"))
    q = WorkQueue(runner, follow_up=follow_up)
    q.add(Task("write", key="write"))
    summary = q.run()
    assert runner.launched == ["lint_check"]
    assert seen == {"write": "deferred", "lint_check": "completed"}
    assert summary["deferred"] == ["write"]


def test_a_task_queued_after_a_late_deferral_or_a_closed_box_launches():
    # Late: its bottom level does not fit in the time left.
    runner = Runner()
    follow_up, seen = finishes_after("huge", Task("report", key="report"))
    q = WorkQueue(runner, follow_up=follow_up, max_concurrent=1, deadline_s=30, slack_s=30)
    q.add(Task("a", key="huge", estimate_s=100))
    q.add(Task("a", key="fits", estimate_s=1))  # takes the only slot
    q.run()
    assert runner.launched == ["fits", "report"] and seen["huge"] == "deferred"
    # Closed: past the deadline, only the tasks of a shield box launch.
    runner = Runner()
    follow_up, seen = finishes_after("scan", Task("report", key="report", time_boxes=shield()))
    q = WorkQueue(runner, follow_up=follow_up, deadline_s=0.001)
    q.add(Task("scan", key="scan"))
    time.sleep(0.01)
    q.run()
    assert runner.launched == ["report"] and seen["scan"] == "deferred"


def test_a_dependency_that_never_comes_still_ends_deferred():
    seen: dict[str, str] = {}
    q = WorkQueue(Runner(), follow_up=lambda res: seen.update({res.task.key: res.stop}) or [])
    q.add(Task("b", key="b", after=("never",)))
    summary = q.run()
    assert seen == {"b": "deferred"} and summary["deferred"] == ["b"]


def test_a_task_after_a_rested_one_launches_when_the_pass_met_it_first():
    """A rest defers a task in a pass that had already met the task after it: the endgame
    orders the smaller bottom level first. The deferral marks the key done, so the task after it
    launches (it was deferred as a dependency never queued)."""
    runner = Resting({"write"})
    seen: dict[str, str] = {}
    q = WorkQueue(
        runner,
        follow_up=lambda res: seen.update({res.task.key: res.stop}) or [],
        deadline_s=1000,
        slack_s=1000,
    )
    q.add(Task("write", key="write"))
    q.add(Task("report", key="report", after=("write",)))
    summary = q.run()
    assert runner.launched == ["report"]
    assert seen == {"write": "deferred", "report": "completed"} and summary["deferred"] == ["write"]


def test_the_queue_takes_only_the_fingerprint_of_the_task_a_runner_gives_as_it_starts():
    """A runner's `starting` gives the task with its fingerprint completed. One that gives
    another task (another id, key, kind, claims and dependencies) does not change the task
    the queue holds: that one starts, with the fingerprint given."""

    class Other(Runner):
        def __init__(self) -> None:
            super().__init__()
            self.ran: list[Task] = []

        def starting(self, task: Task) -> Task:
            parts = {"outside": "o1"}
            return Task("b", key="elsewhere", after=("never",), claims=("held",), fingerprint="f1", outside="o1", fingerprint_parts=parts)

        def run(self, task: Task) -> TaskResult:
            self.ran.append(task)
            return super().run(task)

    runner = Other()
    q = WorkQueue(runner)
    task = Task("a", key="write", claims=("x",), fingerprint_at_start=True)
    q.add(task)
    q.add(Task("a", key="next", after=("write",)))
    summary = q.run()
    assert [t.key for t in runner.ran] == ["write", "next"] and summary["ok"] == 2
    started = runner.ran[0]
    assert (started.id, started.kind, started.claims, started.after) == (task.id, "a", ("x",), ())
    assert (started.fingerprint, started.outside, started.fingerprint_parts) == ("f1", "o1", {"outside": "o1"})


def test_a_retry_starts_with_the_fingerprint_of_the_task_s_first_start():
    """The queue asks the runner for the task as it starts at its first attempt only: a retry
    starts with the task that first start made, so every attempt of the task in an invocation
    has one fingerprint, the one its life of emitted rows began with."""

    class Changing(Runner):
        def __init__(self) -> None:
            super().__init__()
            self.asked = 0
            self.ran: list[str] = []

        def starting(self, task: Task) -> Task:
            self.asked += 1
            return dataclasses.replace(task, fingerprint=f"fp{self.asked}", outside=f"out{self.asked}")

        def run(self, task: Task) -> TaskResult:
            self.ran.append(task.fingerprint)
            if len(self.ran) == 1:
                return TaskResult(task=task, ok=False, stop="api_error", retryable=True)
            return super().run(task)

    runner = Changing()
    q = WorkQueue(runner, retry_on=frozenset({"api_error"}), retry_wait_s=0)
    q.add(Task("a", key="write", fingerprint_at_start=True))
    summary = q.run()
    assert runner.ran == ["fp1", "fp1"] and runner.asked == 1 and summary["ok"] == 1


def test_a_resume_skips_a_task_after_one_a_rest_deferred_in_the_same_pass():
    """The deferral of `write` marks its key done, so the resume skips `fill`, which the
    pass has not met yet: the pass goes on to `other` (it raised ValueError at `fill`, no
    longer queued)."""
    runner = Resting({"write"})
    seen: dict[str, str] = {}
    q = WorkQueue(runner, follow_up=lambda res: seen.update({res.task.key: res.stop}) or [], skip=lambda task: task.key == "fill")
    q.add(Task("write", key="write"))
    q.add(Task("fill", key="fill", after=("write",), fingerprint_at_start=True))
    q.add(Task("other", key="other"))
    q.run()
    assert runner.launched == ["other"]
    assert seen == {"write": "deferred", "fill": "skipped", "other": "completed"}


def test_work_a_resume_skipped_does_not_count_after_a_task():
    """`first` takes 10 s of the 60 left. The 100 s of `done`, the task after it, are not
    ahead of it: a resume skipped `done`. So `first` is not late, and no other task's
    start defers it."""
    runner = Runner()
    q = WorkQueue(runner, skip=lambda task: task.key == "done", max_concurrent=1, deadline_s=60, slack_s=60)
    q.add(Task("a", key="first", estimate_s=10))
    q.add(Task("a", key="done", after=("first",), estimate_s=100))
    q.add(Task("a", key="other", estimate_s=1))
    summary = q.run()
    assert runner.launched == ["other", "first"] and summary["deferred"] == []


def test_work_that_was_cancelled_does_not_count_after_a_task():
    """As for a task a resume skipped: the 100 s of `then`, cancelled while queued, are not
    ahead of `first`."""
    runner = Runner()
    q = WorkQueue(runner, max_concurrent=1, deadline_s=60, slack_s=60)
    q.add(Task("a", key="first", estimate_s=10))
    q.add(Task("a", key="then", after=("first",), estimate_s=100))
    q.add(Task("a", key="other", estimate_s=1))
    assert q.cancel("then")
    summary = q.run()
    assert runner.launched == ["other", "first"] and summary["deferred"] == []


def causes_of(queue_options: dict, *tasks: Task) -> tuple[list[str], dict[str, str]]:
    """The keys launched, and the cause each deferred task was deferred with."""
    runner = Runner()
    causes: dict[str, str] = {}
    q = WorkQueue(runner, on_event=lambda e, t, **f: causes.update({t.key: f["cause"].cause}) if e == "deferred" else None, **queue_options)
    for task in tasks:
        q.add(task)
    q.run()
    return runner.launched, causes


def test_a_task_that_nothing_can_launch_is_deferred_with_its_own_cause():
    """A capacity of 0, a dependency never queued and tasks that wait for each other are
    three causes (each was `dependency_not_queued`)."""
    launched, causes = causes_of(
        {"claim_capacity": {"heavy": 0}},
        Task("a", key="closed", claims=("heavy",)),
        Task("a", key="orphan", after=("never",)),
        Task("a", key="one", after=("other",)),
        Task("a", key="other", after=("one",)),
    )
    assert launched == []
    assert causes == {"closed": "no_capacity", "orphan": "dependency_not_queued", "one": "dependency_cycle", "other": "dependency_cycle"}


def test_a_task_after_one_that_nothing_can_launch_starts_once_that_one_is_deferred():
    """As after any deferral: `then` only waits for `closed`, so it is not deferred with it
    (it was, as a task whose dependency was never queued)."""
    launched, causes = causes_of(
        {"claim_capacity": {"heavy": 0}},
        Task("a", key="closed", claims=("heavy",)),
        Task("a", key="orphan", after=("never",)),
        Task("a", key="then", after=("closed", "orphan")),
        Task("a", key="last", after=("then",)),
    )
    assert launched == ["then", "last"]
    assert causes == {"closed": "no_capacity", "orphan": "dependency_not_queued"}


# --- no idle slot, and the finish chance ------------------------------------------------


def test_a_late_task_with_no_other_work_starts():
    seen: list[str] = []
    q, starts = starts_of(max_concurrent=2, deadline_s=30, slack_s=30)
    q.follow_up = lambda res: seen.append(res.stop) or []
    q.add(Task("a", key="huge", estimate_s=100))  # cannot finish, but nothing else wants the slot
    summary = q.run()
    assert starts == ["huge"] and summary["deferred"] == [] and seen == ["completed"]


def test_a_late_task_starts_in_a_slot_the_other_tasks_leave_free():
    q, starts = starts_of(max_concurrent=2, deadline_s=30, slack_s=30)
    q.add(Task("a", key="huge", estimate_s=100))
    q.add(Task("a", key="fits", estimate_s=1))
    summary = q.run()
    assert starts == ["fits", "huge"] and summary["deferred"] == []  # the late one goes last


def chance_run(chance: float | None) -> tuple[list[str], dict[str, str]]:
    """`maybe` (finish chance `chance`) and `other` (none known) on one slot, from the endgame."""
    seen: dict[str, str] = {}
    q, starts = starts_of(
        max_concurrent=1,
        deadline_s=60,
        slack_s=60,
        finish_chance=lambda task, within_s, after_s: chance if task.key == "maybe" else None,
    )
    q.follow_up = lambda res: seen.update({res.task.key: res.stop}) or []
    q.add(Task("a", key="maybe"))  # first by arrival: the bottom levels are equal
    q.add(Task("a", key="other"))
    q.run()
    return starts, seen


def test_a_task_whose_finish_chance_is_below_the_threshold_gives_its_slot_to_other_work():
    above, below = FINISH_CHANCE + 0.1, FINISH_CHANCE - 0.1
    assert chance_run(above) == (["maybe", "other"], {"maybe": "completed", "other": "completed"})
    assert chance_run(FINISH_CHANCE) == (["maybe", "other"], {"maybe": "completed", "other": "completed"})
    assert chance_run(below) == (["other"], {"maybe": "deferred", "other": "completed"})
    assert chance_run(None) == (["maybe", "other"], {"maybe": "completed", "other": "completed"})  # no samples


def test_the_finish_chance_is_asked_with_the_time_left_and_the_known_work_after_the_task():
    asked: list[tuple[str, float, float]] = []

    def finish_chance(task: Task, within_s: float, after_s: float) -> float:
        asked.append((task.key, within_s, after_s))
        return 1.0

    q = WorkQueue(Runner(), max_concurrent=1, deadline_s=60, slack_s=60, estimate=lambda t: 10.0, finish_chance=finish_chance)
    q.add(Task("a", key="first"))
    q.add(Task("b", key="then", after=("first",), tail_s=5))
    q.run()
    key, within_s, after_s = asked[0]
    assert key == "first" and 55 < within_s <= 60 and after_s == 15  # then: 10 + its tail 5


def test_the_order_keeps_the_median_of_the_samples(tmp_path):
    run = tmp_path / "r"
    run.mkdir()
    walls = [("spiky", w) for w in (1, 1, 1, 100, 100)] + [("steady", 5)] * 3  # mean 40.6 against 5
    rows = [{"key": f"k{i}", "kind": kind, "wall_s": w, "stop": "completed"} for i, (kind, w) in enumerate(walls)]
    (run / "journal.jsonl").write_text("".join(json.dumps(r) + "\n" for r in rows))
    est = JournalEstimates(tmp_path)
    q, starts = starts_of(max_concurrent=1, estimate=est.estimate, finish_chance=est.finish_chance)
    q.add(Task("spiky", key="spiky"))
    q.add(Task("steady", key="steady"))
    q.run()
    assert starts == ["steady", "spiky"]


class FakeClock:
    """The queue's clock, moved only by `spend`, so a deadline is crossed by the work a test
    says took time, never by how loaded the machine is."""

    def __init__(self) -> None:
        self.now = 1000.0
        self._lock = threading.Lock()

    def monotonic(self) -> float:
        with self._lock:
            return self.now

    def spend(self, seconds: float) -> None:
        with self._lock:
            self.now += seconds


class Checked(WorkQueue):
    """A queue that checks, each time it waits or gives up what is queued, that no slot is
    free while a queued task could start, and, at each `cannot_finish` deferral, that every
    slot is taken."""

    def __init__(self, *args, **kwargs) -> None:
        super().__init__(*args, on_event=self._seen, **kwargs)
        self.broken: list[str] = []
        self.late = 0

    def _seen(self, event: str, task: Task | None, **fields) -> None:
        cause = fields.get("cause")
        if event == "deferred" and cause is not None and cause.cause == "cannot_finish":
            self.late += 1
            if len(self._running) < self.slots():
                self.broken.append(f"{task.key if task else ''} deferred with a slot free")

    def _idle(self) -> None:
        now = queue_module.time.monotonic()
        if len(self._running) < self.slots():
            for t in self._queued.values():
                if self._startable(t, now) and self._free(t) and self._closed(t, now) is None and self._deferral(t) is None:
                    self.broken.append(f"{t.key} could start, {len(self._running)} of {self.slots()} slots taken")

    async def _wait(self, running, timeout):
        self._idle()
        return await super()._wait(running, timeout)

    def _give_up(self) -> None:
        self._idle()
        super()._give_up()


def test_no_slot_idles_while_a_task_can_start(monkeypatch):
    """A property over random small graphs, some revealed only as tasks finish, under a
    deadline whose endgame starts at once, with claims and kind caps."""
    clock = FakeClock()
    monkeypatch.setattr(queue_module, "time", clock)
    rng = random.Random(13)
    late = 0
    for case in range(150):
        n = rng.randint(1, 10)
        costs = {f"t{i}": rng.choice([0.0, 1.0, 3.0]) for i in range(40)}

        class Spending(Runner):
            def config(self, task: Task) -> SimpleNamespace:
                return SimpleNamespace(max_concurrent=2 if task.kind == "capped" else None)

            def run(self, task: Task, costs=costs) -> TaskResult:
                clock.spend(costs.get(task.key, 1.0))
                return TaskResult(task=task, ok=True, stop="completed")

        def make(i: int, after: tuple[str, ...]) -> Task:
            kind = rng.choice(["a", "b", "capped", "report"])
            return Task(
                kind,
                key=f"t{i}",
                after=after,
                estimate_s=rng.choice([None, 1.0, 20.0, 150.0]),
                tail_s=rng.choice([None, 0.0, 90.0]),
                claims=tuple(rng.sample(["x", "y"], rng.randint(0, 1))),
                time_boxes=shield(120, at=clock.now) if kind == "report" else (),  # the clean-up
            )

        tasks = [make(i, tuple(f"t{j}" for j in range(i) if rng.random() < 0.3)) for i in range(n)]
        later = {t.key: make(n + i, (t.key,)) for i, t in enumerate(tasks) if rng.random() < 0.4}
        q = Checked(
            Spending(),
            max_concurrent=rng.randint(1, 4),
            deadline_s=100,
            slack_s=100,
            grace_s=50,
            follow_up=lambda res, later=later: [later[res.task.key]] if res.task.key in later else [],
        )
        for t in tasks:
            q.add(t)
        q.run()
        assert q.broken == [], (case, q.broken)
        late += q.late
    assert late > 0  # the cases defer some late tasks


def test_no_slot_idles_when_rests_defer_tasks_and_a_resume_skips_some(monkeypatch):
    """The same property when the runner defers some tasks as they would start (a rest) and
    a resume skips others, some only once their dependencies are done: each such task
    finishes within a pass, which changes what the rest of the pass and the next can start."""
    clock = FakeClock()
    monkeypatch.setattr(queue_module, "time", clock)
    rng = random.Random(29)
    rested = skipped = 0
    for case in range(300):
        n = rng.randint(1, 10)
        keys = [f"t{i}" for i in range(2 * n)]
        resting = {k for k in keys if rng.random() < 0.25}
        done_before = {k for k in keys if rng.random() < 0.25}

        class Resting(Runner):
            def config(self, task: Task) -> SimpleNamespace:
                return SimpleNamespace(max_concurrent=2 if task.kind == "capped" else None)

            def run(self, task: Task) -> TaskResult:
                clock.spend(1.0)
                return TaskResult(task=task, ok=True, stop="completed")

            def deferral(self, task: Task, resting=resting) -> Deferral | None:
                return Deferral("personal rests", DeferralCause(cause="rest")) if task.key in resting else None

        def make(i: int, after: tuple[str, ...], endgame: bool = case % 2 == 1) -> Task:
            kind = rng.choice(["a", "b", "capped", "report"])
            return Task(
                kind,
                key=f"t{i}",
                after=after,
                estimate_s=rng.choice([None, 1.0, 20.0]),
                claims=tuple(rng.sample(["x", "y"], rng.randint(0, 1))),
                fingerprint_at_start=rng.random() < 0.5,
                time_boxes=shield(2000, at=clock.now) if kind == "report" and endgame else (),  # the clean-up
            )

        tasks = [make(i, tuple(f"t{j}" for j in range(i) if rng.random() < 0.3)) for i in range(n)]
        later = {t.key: make(n + i, (t.key,)) for i, t in enumerate(tasks) if rng.random() < 0.4}
        ended: dict[str, list[str]] = {}

        def follow_up(res: TaskResult, later=later, ended=ended) -> list[Task]:
            ended.setdefault(res.task.key, []).append(res.stop)
            return [later[res.task.key]] if res.task.key in later else []

        endgame = {"deadline_s": 1000, "slack_s": 1000} if case % 2 == 1 else {}
        q = Checked(
            Resting(), max_concurrent=rng.randint(1, 4), follow_up=follow_up, skip=lambda task, s=done_before: task.key in s, **endgame
        )
        for t in rng.sample(tasks, len(tasks)):  # in any order: a task may arrive before one it is after
            q.add(t)
        q.run()
        assert q.broken == [], (case, q.broken)
        expected = {t.key for t in tasks} | {t.key for t in later.values()}
        assert {key: len(stops) for key, stops in ended.items()} == dict.fromkeys(expected, 1), case  # each finished once
        for key, (stop,) in ended.items():
            assert stop == ("skipped" if key in done_before else "deferred" if key in resting else "completed"), (case, key, stop)
        rested += sum(1 for (stop,) in ended.values() if stop == "deferred")
        skipped += sum(1 for (stop,) in ended.values() if stop == "skipped")
    assert rested > 100 and skipped > 100
