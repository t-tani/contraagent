"""Scenarios of the work queue, played on `WorkQueue` and on the Lean specification.

    uv run python tests/lean/queue_scenarios.py     # rewrites tests/lean/queue_scenarios.jsonl

A scenario is a queue's configuration, its tasks, and a script for everything the queue does
not decide; `lean/Conformance/Queue.lean` has its fields and the rules of its virtual time.
`play` plays one on `WorkQueue` and returns what the queue reported, as the specification
writes it (`lake exe contraagent-lean queue`). `tests/lean/queue_scenarios.jsonl` holds
scenarios (`scenarios`) with what the specification reports for each;
`tests/test_lean_scenarios.py` plays them on the code.
"""

from __future__ import annotations

import asyncio
import importlib.util
import random
import threading
from dataclasses import replace
from pathlib import Path
from types import SimpleNamespace
from typing import Any

import contraagent._internal.dispatch.queue as queue_module
from contraagent import DeferralCause, Task, TaskResult
from contraagent._internal.dispatch.task import TimeBox
from contraagent.engine import Deferral, WorkQueue

FILE = Path(__file__).with_name("queue_scenarios.jsonl")
#: What `lake exe contraagent-lean` is asked to play.
WHAT = "queue"
#: Where the clock starts (`Conformance.startAt`).
START_AT = 1000
#: The scenarios of the committed file: `scenarios(SEED, COUNT)`.
SEED, COUNT = 20261123, 150


class Clock:
    """The queue's clock: it moves only when the play moves it."""

    def __init__(self) -> None:
        self.now = float(START_AT)

    def monotonic(self) -> float:
        return self.now


def play(scenario: dict[str, Any]) -> list[list[Any]]:
    """Play `scenario` on a `WorkQueue`: the events it reported, the earliest first."""
    clock = Clock()
    saved = queue_module.time, queue_module.random
    queue_module.time = clock  # type: ignore[assignment]
    queue_module.random = SimpleNamespace(uniform=lambda low, high: high)  # type: ignore[assignment]  # the retry wait in full
    try:
        return _play(scenario, clock)
    finally:
        queue_module.time, queue_module.random = saved


def _task(spec: dict[str, Any]) -> Task:
    return Task(
        spec["kind"],
        id=spec["id"],
        key=spec["key"],
        after=tuple(spec["after"]),
        claims=tuple(spec["claims"]),
        estimate_s=spec["estimateS"],
        tail_s=spec["tailS"],
        priority=spec["priority"],
        fingerprint_at_start=spec["fingerprintAtStart"],
        time_boxes=tuple(
            TimeBox._of(
                deadline=None,
                deadline_s=b["deadlineS"],
                deadline_at=b["deadlineAt"],
                slack_s=b["slackS"],
                shield=b["shield"],
                name=b["name"],
            )
            for b in spec["timeBoxes"]
        ),
    )


def _play(sc: dict[str, Any], clock: Clock) -> list[list[Any]]:
    tasks = {spec["id"]: _task(spec) for spec in sc["tasks"]}
    kind_caps, estimates = dict(sc["kindCaps"]), dict(sc["estimates"])
    follow_ups, outcomes, durations, cancels = dict(sc["followUps"]), dict(sc["outcomes"]), dict(sc["durations"]), dict(sc["cancels"])
    skip, rests = set(sc["skip"]), set(sc["rests"])
    starts, skip_prints = dict(sc["starts"]), set(sc["skipPrints"])
    conflicting = {tuple(pair) for pair in sc["conflicts"]}
    events: list[list[Any]] = []
    finished: list[str] = []
    ends_at: list[tuple[str, float]] = []  # the running tasks, in the order they started
    retry_at: dict[str, float] = {}
    gates: dict[str, threading.Event] = {}
    runs: dict[str, int] = {}  # by id: its starts and its goings on, as the outcomes count them
    state = {"cancels_seen": 0, "callback": False, "ending": None}

    class Runner:
        def config(self, task: Task) -> SimpleNamespace:
            return SimpleNamespace(max_concurrent=kind_caps.get(task.kind))

        def deferral(self, task: Task) -> Deferral | None:
            return Deferral("its credential rests", DeferralCause(cause="rest")) if task.key in rests else None

        def conflicts(self, task: Task, other: Task) -> bool:
            return (task.key, other.key) in conflicting or (other.key, task.key) in conflicting

        def starting(self, task: Task) -> Task:
            given = starts.get(task.id)
            if given is None:
                return task
            return replace(
                task,
                id=given["id"],
                key=given["key"],
                after=tuple(given["after"]),
                claims=tuple(given["claims"]),
                fingerprint=given["fingerprint"],
            )

        def run(self, task: Task) -> TaskResult:
            if not gates[task.id].wait(timeout=60):
                raise RuntimeError(f"the play never ended {task.id}")
            given = outcomes.get(task.id, [])
            run = runs[task.id]
            if run > len(given):
                return TaskResult(task=task, ok=True, stop="completed")
            o = given[run - 1]
            cause = DeferralCause(cause=o["cause"]) if o["cause"] is not None else None
            return TaskResult(task=task, ok=o["ok"], stop=o["stop"], retryable=o["retryable"], cause=cause, question=o["question"])

    def number(value: float | None) -> int | None:
        return None if value is None else int(value)

    def on_event(event: str, task: Task | None, **fields: Any) -> None:
        assert task is not None
        if event in ("start", "continued"):
            events.append([event, task.id, fields["attempt"], fields["running"], fields["slots"]])
            gates[task.id] = threading.Event()
            runs[task.id] = runs.get(task.id, 0) + 1
            ends_at.append((task.id, clock.now + durations.get(task.id, 1)))
            retry_at.pop(task.id, None)
        elif event == "asked":
            if state["ending"] == task.id:
                state["ending"] = None
            events.append(["asked", task.id, fields["question"]])
        elif event == "retry":
            events.append(["retry", task.id, fields["stop"], number(fields["wait_s"])])
            retry_at[task.id] = clock.now + fields["wait_s"]
        elif event == "throttle":
            events.append(["throttle", task.id, fields["slots"]])
        elif event == "deferred":
            cause = fields["cause"]
            if state["ending"] == task.id:
                state["ending"] = None
            retry_at.pop(task.id, None)
            if cause is None:
                events.append(["deferred", task.id, None, None, None, None])
            else:
                events.append(["deferred", task.id, cause.cause, number(cause.need_s), number(cause.left_s), cause.time_box])
        elif event == "end":
            events.append(["end", task.id, fields["attempt"], fields["stop"], fields["ok"]])
            retry_at.pop(task.id, None)
        elif event in ("queued", "duplicate_key_refused"):
            events.append([event, task.id])
        else:  # a note: a callback raised
            events.append([event, task.id, sorted(fields)])

    def on_result(result: TaskResult, attempt: int) -> None:
        if state["ending"] == result.task.id:
            state["ending"] = None
        events.append(["result", result.task.id, result.stop, attempt])

    def follow_up(result: TaskResult) -> list[Task]:
        events.append(["finished", result.task.id, result.stop])
        finished.append(result.task.id)
        return [tasks[i] for i in follow_ups.get(result.task.id, []) if i in tasks]

    def when_the_queue_waits() -> None:
        """Move the play on: end the running task that ends first, end the retry wait, or, when
        nothing but answers may let a queued task start, or no queued task would begin an attempt
        that more than the waiting tasks keep back (`afterPass` says `answers`), answer the question each waiting task waits for, in the
        queue's order (`Conformance.answerAll`)."""
        state["callback"] = False
        if state["ending"] is not None:
            return  # the task ended last is still on its way to the queue
        if ends_at:
            first = min(ends_at, key=lambda item: item[1])  # of those that end together, the first started
            ends_at.remove(first)
            clock.now = max(clock.now, first[1])
            state["ending"] = first[0]
            gates[first[0]].set()
        else:
            waits = [t for t in retry_at.values() if t > clock.now]
            if waits:
                clock.now = min(waits)
                q.wake()
            elif q._waits_for_answers() or not any(not q._goes_on(t) and not q._held_by_waiting(t) for t in q._queued.values()):
                for key, question in q._awaited():
                    q.answered(key, question)

    async def between_passes() -> bool:
        seen = len(finished)
        due = [key for i in finished[state["cancels_seen"] :] for key in cancels.get(i, [])]
        state["cancels_seen"] = seen
        for key in due:
            q.cancel(key)
        if not state["callback"]:
            state["callback"] = True
            asyncio.get_running_loop().call_soon(when_the_queue_waits)
        return False

    q = WorkQueue(
        Runner(),
        follow_up=follow_up,
        between_passes=between_passes,
        on_event=on_event,
        on_result=on_result,
        max_concurrent=sc["maxConcurrent"],
        deadline_s=sc["deadlineS"],
        grace_s=sc["graceS"],
        slack_s=sc["slackS"],
        retry_on=frozenset(sc["retryOn"]),
        throttle_on=frozenset(sc["throttleOn"]),
        throttle_s=sc["throttleS"],
        overdue_s=sc["overdueS"],
        retry_wait_s=sc["retryWaitS"],
        claim_capacity=dict(sc["claimCapacity"]),
        estimate=lambda task: estimates.get(task.kind),
        skip=lambda task: task.key in skip or task.fingerprint in skip_prints,
    )
    for i in sc["initial"]:
        q.add(tasks[i])
    q.run()
    return events


def _outcome(stop: str, *, retryable: bool = True, cause: str | None = None, question: int | None = None) -> dict[str, Any]:
    """One run's outcome as a scenario gives it; one with a `question` stops `asked`."""
    return {"stop": stop, "ok": False, "retryable": retryable, "cause": cause, "question": question}


def scenario(rng: random.Random) -> dict[str, Any]:
    """A random scenario: up to eight tasks at the start and the follow-ups of some, with
    dependencies, claims, a kind under a cap, keys in flight twice, a resume's skips, rests,
    failed and throttled attempts, cancels, deadlines, and keys whose tasks conflict
    (a task with itself too: the key of a task given again). For some tasks whose fingerprint
    is complete as they start, the runner gives a fingerprint then, which a resume may skip,
    and for some of those it gives another task: another id, key, dependencies and claims."""
    n = rng.randint(1, 8)
    total = n + rng.randint(0, 4)
    box = rng.random() < 0.5
    deadline = rng.choice([3, 10, 40, 200]) if box else None
    specs: list[dict[str, Any]] = []
    for i in range(total):
        twin = rng.random() < 0.08 and i > 0  # the key of an earlier task: in flight twice, or queued again
        earlier = [s["key"] for s in specs]
        key = rng.choice(earlier) if twin else f"k{i}"
        # A task comes after keys older than its own only, so that no tasks wait for each other:
        # the specification's bottom level is the code's where `after` has no cycle.
        older = list(dict.fromkeys(earlier))
        older = older[: older.index(key)] if key in older else older
        after = [k for k in older if rng.random() < 0.3]
        if rng.random() < 0.04:
            after.append("never-queued")
        boxes = []
        if rng.random() < 0.12:
            length = rng.choice([2, 8, 30])
            boxes.append(
                {
                    "deadlineAt": START_AT + length,
                    "deadlineS": length,
                    "slackS": rng.choice([0, 2, 30]),
                    "shield": False,
                    "name": "0.1#0",
                }
            )
        if rng.random() < 0.08:  # a shield box: inside that box, or alone
            length = rng.choice([4, 60])
            boxes.append(
                {"deadlineAt": START_AT + length, "deadlineS": length, "slackS": rng.choice([0, 2]), "shield": True, "name": "0.1#1"}
            )
        specs.append(
            {
                "id": f"t{i}",
                "key": key,
                "kind": rng.choice(["a", "b", "capped", "report"]),
                "after": after,
                "claims": rng.sample(["x", "y"], rng.choice([0, 0, 1, 2])),
                "estimateS": rng.choice([None, 1, 20, 150]),
                "tailS": rng.choice([None, 0, 90]),
                "priority": rng.choice([0, 0, 0, 1, -1]),
                "fingerprintAtStart": rng.random() < 0.3,
                "timeBoxes": boxes,
            }
        )
    initial = [s["id"] for s in specs[:n]]
    rng.shuffle(initial)
    follow_ups: dict[str, list[str]] = {}
    for s in specs[n:]:  # each later task follows the result of an earlier one
        follow_ups.setdefault(rng.choice(specs[: int(s["id"][1:])])["id"], []).append(s["id"])
    keys = sorted({s["key"] for s in specs})
    outcomes: dict[str, list[dict[str, Any]]] = {}
    for s in specs:
        roll = rng.random()
        if roll < 0.12:
            outcomes[s["id"]] = [_outcome("error", retryable=rng.random() < 0.8)] * rng.choice([1, 2])
        elif roll < 0.22:
            outcomes[s["id"]] = [_outcome("rate_limited")]
        elif roll < 0.27:
            outcomes[s["id"]] = [_outcome("deferred", cause="rest")]
        elif roll < 0.32:
            outcomes[s["id"]] = [_outcome("invalid_output")]
        elif roll < 0.44:  # it stops to wait for answers, then ends as another run would
            asked = [_outcome("asked", question=n) for n in range(rng.choice([1, 1, 2]))]
            after = rng.choice([[], [_outcome("error")], [_outcome("rate_limited")], [_outcome("deferred", cause="rest")]])
            outcomes[s["id"]] = asked + after
    cancels: dict[str, list[str]] = {}
    for s in specs:
        if rng.random() < 0.08:
            cancels[s["id"]] = [rng.choice(keys)]
    starts: dict[str, dict[str, Any]] = {}
    for s in specs:
        if s["fingerprintAtStart"] and rng.random() < 0.6:
            given = {"id": s["id"], "key": s["key"], "after": s["after"], "claims": s["claims"]}
            if rng.random() < 0.4:  # a runner that gives another task
                given = {
                    "id": rng.choice([*[other["id"] for other in specs], "elsewhere"]),
                    "key": rng.choice([*keys, "elsewhere"]),
                    "after": [key for key in [*keys, "never-queued"] if rng.random() < 0.2],
                    "claims": rng.sample(["x", "y"], rng.choice([0, 1, 2])),
                }
            starts[s["id"]] = {**given, "fingerprint": rng.choice(["f0", "f1"])}
    return {
        "maxConcurrent": rng.randint(1, 4),
        "deadlineS": deadline,
        "graceS": rng.choice([0, 5, 50]),
        "slackS": rng.choice([0, 3, 200]),
        "retryOn": rng.choice([[], ["error"], ["error", "rate_limited"]]),
        "throttleOn": ["rate_limited"],
        "throttleS": rng.choice([5, 300]),
        "overdueS": rng.choice([2, 600]),
        "retryWaitS": rng.choice([0, 3]),
        "claimCapacity": sorted({"x": rng.choice([0, 1, 2]), "y": 1}.items()) if rng.random() < 0.5 else [],
        "kindCaps": [["capped", rng.choice([1, 2])]],
        "estimates": [["a", 5]] if rng.random() < 0.3 else [],
        "skip": [key for key in keys if rng.random() < 0.15],
        "rests": [key for key in keys if rng.random() < 0.15],
        "tasks": specs,
        "initial": initial,
        "followUps": sorted(follow_ups.items()),
        "outcomes": sorted(outcomes.items()),
        "durations": [[s["id"], rng.choice([0, 1, 3, 10])] for s in specs],
        "cancels": sorted(cancels.items()),
        "starts": sorted(starts.items()),
        "skipPrints": ["f1"] if rng.random() < 0.4 else [],
        "conflicts": sorted({(a, b) for a in keys for b in keys if rng.random() < 0.12}) if rng.random() < 0.6 else [],
    }


def _scene(tasks: list[dict[str, Any]], outcomes: dict[str, list[dict[str, Any]]], **given: Any) -> dict[str, Any]:
    """A scenario written out: `tasks` (each of kind `a`, with no dependency, claim or box unless
    it says so), all queued at the start, with `outcomes`, and the fields of `given`."""
    specs = [
        {
            "id": f"t{i}",
            "key": f"k{i}",
            "kind": "a",
            "after": [],
            "claims": [],
            "estimateS": None,
            "tailS": None,
            "priority": -i,
            "fingerprintAtStart": False,
            "timeBoxes": [],
            **task,
        }
        for i, task in enumerate(tasks)
    ]
    return {
        "maxConcurrent": 2,
        "deadlineS": None,
        "graceS": 0,
        "slackS": 0,
        "retryOn": [],
        "throttleOn": ["rate_limited"],
        "throttleS": 5,
        "overdueS": 600,
        "retryWaitS": 0,
        "claimCapacity": [],
        "kindCaps": [["capped", 1]],
        "estimates": [],
        "skip": [],
        "rests": [],
        "tasks": specs,
        "initial": [s["id"] for s in specs],
        "followUps": [],
        "outcomes": sorted(outcomes.items()),
        "durations": [],
        "cancels": [],
        "starts": [],
        "skipPrints": [],
        "conflicts": [],
        **given,
    }


def scenes() -> list[dict[str, Any]]:
    """Scenarios written out for what a random one seldom meets: a task that waits for an answer
    keeps its claim, and its conflict, from a task that needs it until its answer came and its
    attempt ended; a cancel of a task that waits ends its attempt; a run that stopped `asked`
    after a cancel ends `cancelled`; the queue gives up a task that nothing can launch while
    another waits, and never the one that waits, nor one that only what the waiting task holds
    keeps back; a time box that closes while a task waits does not stop its attempt; the
    starvation guard holding a task back for one that only a waiting task keeps back leaves the
    queue waiting for answers; and a task of a shield box launches past the deadlines outside it
    within the run's grace window, and not past it."""
    asked = [_outcome("asked", question=0)]
    box = {"deadlineAt": START_AT + 2, "deadlineS": 2, "slackS": 0, "shield": False, "name": "0.1#0"}
    outer = {"deadlineAt": START_AT + 1, "deadlineS": 1, "slackS": 0, "shield": False, "name": "0.1#0"}
    shield = {"deadlineAt": START_AT + 60, "deadlineS": 60, "slackS": 0, "shield": True, "name": "0.1#1"}
    return [
        _scene([{"claims": ["x"]}, {"claims": ["x"]}], {"t0": asked}),
        _scene([{}, {}], {"t0": asked}, conflicts=[["k0", "k1"]]),
        _scene([{}, {}], {"t0": asked}, durations=[["t1", 3]], cancels=[["t1", ["k0"]]]),
        _scene([{}, {}], {"t0": asked}, durations=[["t0", 3]], cancels=[["t1", ["k0"]]]),
        _scene([{}, {"claims": ["x"]}], {"t0": asked}, claimCapacity=[["x", 0]]),
        _scene([{"timeBoxes": [box]}, {}], {"t0": asked}, durations=[["t1", 5]]),
        # The guard holds `t2` back for `t1`, which only the claim of `t0`, waiting, keeps back.
        _scene(
            [{"claims": ["x"]}, {"claims": ["x"]}, {}],
            {"t0": asked},
            maxConcurrent=1,
            overdueS=2,
            durations=[["t0", 3]],
            conflicts=[["k1", "k2"]],
        ),
        # The queue gives up `t2`, which nothing can launch, and keeps `t1`, which only `t0` keeps back.
        _scene([{"claims": ["x"]}, {"claims": ["x"]}, {"claims": ["y"]}], {"t0": asked}, claimCapacity=[["y", 0]]),
        # A task of a shield box inside another box launches past that box's deadline and the run's,
        # within the run's grace window, and a task of the other box alone does not; past the
        # window, neither does.
        *(
            _scene(
                [{}, {"timeBoxes": [outer, shield]}, {"timeBoxes": [outer]}],
                {},
                maxConcurrent=1,
                deadlineS=2,
                graceS=5,
                durations=[["t0", first]],
            )
            for first in (3, 8)
        ),
    ]


def scenarios(seed: int, count: int) -> list[dict[str, Any]]:
    """`count` random scenarios from `seed`, then the scenes written out (`scenes`)."""
    rng = random.Random(seed)
    return [scenario(rng) for _ in range(count)] + scenes()


def _exe() -> Any:
    spec = importlib.util.spec_from_file_location("lean_exe", Path(__file__).with_name("exe.py"))
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


if __name__ == "__main__":
    _exe().rewrite(FILE, WHAT, scenarios(SEED, COUNT))
