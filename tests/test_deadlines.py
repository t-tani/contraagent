"""Questions and time boxes as sources of `contraagent.arrivals`, in the order they arrive
(`lean/Contraagent/Dispatch/Flow/Deadlines.lean`, `lean/Contraagent/Pipeline/Pipeline/Deadlines.lean`):
a question is an item as the driver gives it to the flow code, and a box's deadline once the clock
passes it, or where the record of an `Arrivals` names it. A box's deadline is fixed as `async with`
enters it, never later than the box around it; the run writes it before the box exists, and a
resume gives the box that deadline when `[run] deadline_from` is `run` or `chain`."""

from __future__ import annotations

import asyncio
import json
import time
from datetime import UTC, datetime, timedelta
from pathlib import Path
from typing import Any

import pytest
from pydantic import BaseModel

import contraagent
from contraagent import Ask, ContraagentError, Pipeline, Task, TaskResult, TimeBox, agent_task, python_task
from contraagent._internal.routing.config import RUN_KEYS
from contraagent._internal.runs import arrivals as arrivals_log
from contraagent._internal.runs import files, layout, notices
from contraagent._internal.runs.arrivals import ArrivalItem, ArrivalRow, DeadlineMark, NoticeMark, RecordedArrival
from contraagent.engine import FlowDriver
from contraagent.testing import StubAgent, asks, writes
from flow_run import GivenRun, driver_in

#: The time 0 of the tests' clock.
EPOCH = datetime(2026, 1, 1, tzinfo=UTC)


class Clock:
    """A wall clock the test moves: `now` seconds after `EPOCH`."""

    def __init__(self) -> None:
        self.now = 0.0

    def __call__(self) -> datetime:
        return EPOCH + timedelta(seconds=self.now)


class Board:
    """In the queue's place, where no event loop runs: the tasks the driver gave it, and the
    keys it cancelled."""

    #: The run's own time box and the end of its grace window, which the driver caps the boxes of
    #: flow code by: none, as in a run with no deadline.
    time_box = None
    hard_stop_at = None

    def __init__(self) -> None:
        self.tasks: dict[str, Task] = {}
        self.cancels: list[str] = []
        self.between_passes = None

    def extend(self, tasks: Any) -> None:
        self.tasks.update((task.key, task) for task in tasks)

    def cancel(self, key: str) -> bool:
        self.cancels.append(key)
        return True

    def wake(self) -> None:
        return None

    def past_hard_stop(self) -> bool:
        return False


def drive(driver: FlowDriver, flow: Any, *steps: Any) -> Board:
    """Run `flow` on `driver` where no event loop runs: settle, then each step (a function of the
    board) followed by a settle, then finish."""
    board = Board()
    with driver.driving():
        driver.start(flow)
        driver.attach(board)
        driver.settle_here()
        for step in steps:
            step(board)
            driver.settle_here()
        driver.finish_here()
    return board


def finished(driver: FlowDriver, board: Board, key: str, *, asked: int = 0, stop: str = "completed") -> None:
    """The task of `key` finished with `stop`, having asked `asked` questions in all and emitted no row."""
    task = board.tasks.get(key) or Task("step", key=key)
    driver._follow_up(TaskResult(task=task, ok=stop in ("completed", "skipped"), stop=stop), asks_after=[0] * asked)


def named(item: Any) -> str:
    """An item as the tests name it: a time box's deadline, a question by its number, a result by its key."""
    if isinstance(item, TimeBox):
        return "deadline"
    if isinstance(item, Ask):
        return f"{item.key} question {item.number}"
    return f"{item.key} result"


def at(clock: Clock, seconds: float) -> Any:
    """A step that moves `clock` to `seconds`."""

    def move(board: Board) -> None:
        clock.now = seconds

    return move


# --- time boxes on the driver -------------------------------------------------------------------


def test_a_box_s_deadline_arrives_once_it_passed_never_before_and_once_only():
    clock = Clock()
    seen: list[tuple[float, str]] = []

    async def flow():
        async with contraagent.time_box(10) as limit:
            assert limit.deadline == EPOCH + timedelta(seconds=10) and limit.name == "0#0" and limit.deadline_s == 10
            async for source, item in contraagent.arrivals(limit, Task("step", key="a")):
                seen.append((clock.now, named(item)))
                assert source is item

    driver = driver_in(GivenRun(clock=clock))
    drive(driver, flow(), at(clock, 5), at(clock, 9.999), at(clock, 10), at(clock, 30), lambda b: finished(driver, b, "a"), at(clock, 60))
    assert seen == [(10, "deadline"), (30, "a result")]
    assert driver.calls["0"].state == "returned"


def test_a_box_s_deadline_is_fixed_as_it_is_entered_not_as_it_is_made():
    clock = Clock()

    async def flow():
        box = contraagent.time_box(10)
        assert box.deadline is None and box.name is None
        clock.now = 5
        async with box:
            return box.deadline

    driver = driver_in(GivenRun(clock=clock))
    drive(driver, flow())
    assert driver.calls["0"].value == EPOCH + timedelta(seconds=15)


def test_nested_boxes_take_the_earliest_deadline_and_the_run_s_bounds_the_outermost():
    """A box is never later than the box the code is in, and at the top level than the run's."""
    clock = Clock()
    got: dict[str, Any] = {}

    async def flow():
        async with contraagent.time_box(100) as outer:
            async with contraagent.time_box(10) as short:
                got["short"] = short.deadline
                assert contraagent.time_box() is short  # the innermost box the code is in
            async with contraagent.time_box(1000) as long:
                got["long"] = long.deadline
            assert contraagent.time_box() is outer
        got["outer"] = outer.deadline
        async with contraagent.time_box(9999) as late:
            got["late"] = late.deadline
        got["names"] = [outer.name, short.name, long.name, late.name]

    driver = driver_in(GivenRun(clock=clock, run_deadline=EPOCH + timedelta(seconds=500)))
    drive(driver, flow())
    assert got["outer"] == EPOCH + timedelta(seconds=100) and got["short"] == EPOCH + timedelta(seconds=10)
    assert got["long"] == EPOCH + timedelta(seconds=100)  # the outer box's
    assert got["late"] == EPOCH + timedelta(seconds=500)  # the run's
    assert got["names"] == ["0#0", "0#1", "0#2", "0#3"]


def test_the_run_s_box_is_the_box_at_the_top_level_taken_once_by_each_flow_call():
    clock = Clock()

    async def child():
        return contraagent.time_box()

    async def flow():
        run = contraagent.time_box()
        assert contraagent.time_box() is run and run.name is None and run.deadline_s is None
        async with contraagent.time_box(10) as box:
            inner = await asyncio.create_task(child())  # a flow call started in the box is in it
        other = await asyncio.create_task(child())
        with pytest.raises(RuntimeError, match="entered already"):
            async with run:
                pass
        return run, box, inner, other

    driver = driver_in(GivenRun(clock=clock, run_deadline=EPOCH + timedelta(seconds=60)))
    drive(driver, flow())
    run, box, inner, other = driver.calls["0"].value
    assert run.deadline == EPOCH + timedelta(seconds=60) and inner is box
    assert other is not run and other.deadline == run.deadline  # the run's box as that flow call took it
    assert box.name == "0#1"  # the run's box took number 0


def test_the_run_s_box_in_a_run_with_no_deadline_has_none_and_an_arrivals_passes_over_it():
    async def flow():
        run = contraagent.time_box()
        arrived = contraagent.arrivals(run, Task("step", key="a"))
        return run.deadline, len(arrived._sources)

    driver = driver_in(GivenRun(clock=Clock()))
    drive(driver, flow(), lambda b: finished(driver, b, "a"))
    assert driver.calls["0"].value == (None, 1) and driver._deadlines == []


def test_a_flow_call_that_waits_only_for_a_box_is_woken_by_the_clock_and_not_closed_as_stuck():
    clock = Clock()
    driver = driver_in(GivenRun(clock=clock))

    async def flow():
        async with contraagent.time_box(60) as limit:
            async for _, item in contraagent.arrivals(limit):
                return named(item)
        return None

    with driver.driving():
        driver.start(flow())
        driver.attach(Board())
        driver.settle_here()
        # Nothing else will answer the flow call, but the clock will: it is not closed, and the
        # flow is not quiescent, so the run answers no waiting task's question with no value.
        assert driver.alive() and driver.calls["0"].state == "running"
        assert not driver._waits_for_tasks()
        clock.now = 61
        driver.settle_here()
        driver.finish_here()
    assert driver.calls["0"].state == "returned" and driver.calls["0"].value == "deadline"


def test_while_an_arrivals_follows_its_record_the_box_arrives_at_its_recorded_place_without_the_clock():
    """A resume: the record names the box before the result of a task the resume skips. The
    result is given first, but the `Arrivals` gives the box at its recorded place, an hour
    before its deadline, and then the result: the same items in the same order. Nothing is recorded."""
    clock = Clock()
    record = {("0", 0): [RecordedArrival(ArrivalItem("", deadline=("0", 0)), DeadlineMark(0)), RecordedArrival(ArrivalItem("a"), "at-1")]}
    times = {("0", 0): EPOCH + timedelta(hours=1)}
    recorded: list[ArrivalRow] = []
    seen: list[str] = []

    def mark_of(item: ArrivalItem) -> Any:
        return DeadlineMark(item.deadline[1]) if item.deadline is not None else "at-1"

    async def flow():
        a = Task("step", key="a")
        async with contraagent.time_box(5) as limit:
            assert limit.deadline == EPOCH + timedelta(hours=1)  # the recorded deadline, not the clock's and the seconds
            async for _, item in contraagent.arrivals(a, limit):
                seen.append(named(item))

    driver = driver_in(GivenRun(clock=clock, records=record, deadlines=times, mark_of=mark_of, on_arrival=recorded.append), replay={"a": 0})
    drive(driver, flow(), lambda b: finished(driver, b, "a", stop="skipped"))
    assert seen == ["deadline", "a result"] and recorded == [] and clock.now == 0


def test_past_the_record_a_box_arrives_once_its_recorded_deadline_passed():
    """The record ends before the box: the `Arrivals` waits for it as one that chooses anew
    does, until the clock passes the recorded deadline, and records it."""
    clock = Clock()
    times = {("0", 0): EPOCH + timedelta(seconds=30)}
    recorded: list[ArrivalRow] = []
    seen: list[tuple[float, str]] = []

    async def flow():
        async with contraagent.time_box(5) as limit:
            async for _, item in contraagent.arrivals(limit):
                seen.append((clock.now, named(item)))

    driver = driver_in(GivenRun(clock=clock, deadlines=times, mark_of=lambda item: DeadlineMark(0), on_arrival=recorded.append))
    drive(driver, flow(), at(clock, 10), at(clock, 29), at(clock, 31))
    assert seen == [(31, "deadline")]
    assert recorded == [ArrivalRow("0", 0, 0, ArrivalItem("", deadline=("0", 0)), DeadlineMark(0))]


def test_a_box_whose_deadline_cannot_be_recorded_raises_and_makes_no_box():
    clock = Clock()
    written: list[tuple[str, int, datetime]] = []
    full = [True]

    def on_deadline(call: str, number: int, at: datetime) -> None:
        if full[0]:
            raise OSError(28, "No space left on device")
        written.append((call, number, at))

    async def flow():
        box = contraagent.time_box(5)
        with pytest.raises(OSError, match="No space"):
            async with box:
                pass
        assert box.deadline is None and box.name is None
        full[0] = False
        async with contraagent.time_box(5) as made:  # the first box the flow call has: number 0
            return made.deadline

    driver = driver_in(GivenRun(clock=clock, on_deadline=on_deadline))
    drive(driver, flow())
    assert written == [("0", 0, EPOCH + timedelta(seconds=5))]
    assert driver.calls["0"].value == EPOCH + timedelta(seconds=5) and len(driver._deadlines) == 1


def test_a_box_is_made_in_a_flow_call_and_takes_seconds_at_least_0():
    with pytest.raises(RuntimeError, match="async flow"):
        contraagent.time_box(5)
    errors: list[str] = []

    async def flow():
        for seconds in (-1, float("inf"), float("nan"), True, "5"):
            try:
                contraagent.time_box(seconds)  # pyright: ignore[reportArgumentType]
            except ValueError as exc:
                errors.append(str(exc))
        with pytest.raises(ValueError, match="once `async with` entered it"):
            contraagent.arrivals(contraagent.time_box(5))
        async with contraagent.time_box(0) as box:
            return len(contraagent.arrivals(box)._sources)

    driver = driver_in(GivenRun(clock=Clock()))
    drive(driver, flow())
    assert len(errors) == 5 and all("finite number at least 0" in e for e in errors)
    assert driver.calls["0"].value == 1 and len(driver._deadlines) == 1


def test_a_box_is_a_source_once_and_of_no_task():
    async def flow():
        async with contraagent.time_box(5) as limit:
            with pytest.raises(ValueError, match="as a source already"):
                contraagent.arrivals(limit, limit)
            async with contraagent.arrivals(limit) as arrived:
                pass
        return arrived.state

    driver = driver_in(GivenRun(clock=Clock()))
    board = drive(driver, flow())
    assert driver.calls["0"].value == "closed" and board.tasks == {} and board.cancels == []


def test_tasks_created_in_a_box_are_held_to_it_and_one_created_before_is_not():
    """A task created in the block, or in a flow call started in it, carries the box, inside the
    boxes around it; one created before the box does not, even when the block awaits it."""

    async def sub():
        return await driver.wait(Task("step", key="child"))

    async def flow():
        before = Task("step", key="before")
        driver.add(before)
        async with contraagent.time_box(60) as outer:
            async with contraagent.time_box(30) as inner:
                driver.add(Task("step", key="in"))
                waited = asyncio.create_task(sub())
                await driver.wait(before)
            driver.add(Task("step", key="out"))
        driver.add(Task("step", key="after"))
        await waited
        return outer, inner

    driver = driver_in(GivenRun(clock=Clock()))
    board = drive(driver, flow(), lambda b: finished(driver, b, "before"), lambda b: finished(driver, b, "child"))
    outer, inner = driver.calls["0"].value
    boxes = {key: task.time_boxes for key, task in board.tasks.items()}
    assert boxes == {"before": (), "in": (outer, inner), "child": (outer, inner), "out": (outer,), "after": ()}


def test_a_record_item_of_another_shape_is_no_item_of_any_source():
    """A question with a row is no shape the driver gives: the `Arrivals` chooses anew there."""
    record = {("0", 0): [RecordedArrival(ArrivalItem("a", 0, ask=0), 1)]}
    recorded: list[ArrivalRow] = []
    seen: list[str] = []

    async def flow():
        async for _, item in contraagent.arrivals(Task("step", key="a")):
            seen.append(named(item))

    driver = driver_in(GivenRun(records=record, mark_of=lambda item: 1, on_arrival=recorded.append))
    drive(driver, flow(), lambda b: finished(driver, b, "a"))
    assert seen == ["a result"] and [row.place for row in recorded] == [0]


# --- questions on the driver --------------------------------------------------------------------


def test_questions_arrive_as_items_in_the_order_given_and_an_arrivals_with_their_task_as_a_source_reads_them():
    """The questions of a task and the result of another, through one `Arrivals` that has both
    tasks as sources: each question once, in the order the driver gave them, each answerable.
    While the `Arrivals` is open the run answers none with no value; once it is closed it does,
    and closing it cancelled nothing, as the flow code did not create the task."""
    seen: list[str] = []
    answered: list[tuple[str, int, Any]] = []
    unread: list[bool] = []

    async def flow():
        a = Task("step", key="a", cancel_unawaited=True)
        async with contraagent.arrivals(a, Task("step", key="b")) as arrived:
            async for _, item in arrived:
                seen.append(named(item))
                if isinstance(item, Ask):
                    item.answer(f"answer {item.number}")
                if len(seen) == 3:
                    break

    driver = driver_in(GivenRun(on_answer=lambda key, number, answer: answered.append((key, number, answer))))
    board = drive(
        driver,
        flow(),
        lambda b: unread.append(driver._asked("a")),
        lambda b: finished(driver, b, "b"),
        lambda b: unread.append(driver._asked("a")),
        lambda b: unread.append(driver._asked("a")),
    )
    assert seen == ["a question 0", "b result", "a question 1"]
    assert answered == [("a", 0, "answer 0"), ("a", 1, "answer 1")]
    assert unread == [False, False, True]  # the third came once the `Arrivals` was closed
    assert "a" in board.tasks and board.cancels == []  # queued as for a wait; closing cancelled nothing


def test_a_skipped_task_s_questions_arrive_before_its_result():
    seen: list[str] = []

    async def flow():
        a = Task("step", key="a")
        async for _, item in contraagent.arrivals(a):
            seen.append(named(item))

    driver = FlowDriver(replay={"a": 0})
    drive(driver, flow(), lambda b: finished(driver, b, "a", asked=2, stop="skipped"))
    assert seen == ["a question 0", "a question 1", "a result"]


# --- the logs -------------------------------------------------------------------------------------


def test_the_arrivals_log_holds_questions_and_deadlines_and_a_reader_skips_other_shapes(tmp_path: Path):
    log = tmp_path / layout.ARRIVALS
    rows = [
        ArrivalRow("0", 0, 0, ArrivalItem("a", ask=1), 2),
        ArrivalRow("0", 0, 1, ArrivalItem("", deadline=("0.1", 3)), DeadlineMark(3)),
        ArrivalRow("0", 0, 2, ArrivalItem("a", notice=0), NoticeMark(4)),
        ArrivalRow("0", 0, 3, ArrivalItem("a", notice=1), NoticeMark("ended")),  # a refused notice
    ]
    for row in rows:
        arrivals_log.append(log, row)
    other = [
        {"call": "0", "arrivals": 0, "place": 3, "key": "a", "row": 0, "ask": 1, "mark": 0},  # a question with a row
        {"call": "0", "arrivals": 0, "place": 3, "key": "a", "row": None, "ask": 1, "notice": 0, "mark": 0},  # two kinds
        {"call": "0", "arrivals": 0, "place": 3, "key": "a", "row": None, "deadline": {"call": "0", "number": 0}, "mark": None},
        {"call": "0", "arrivals": 0, "place": 3, "key": "", "row": None, "mark": None},  # a result of no task
        {"call": "0", "arrivals": 0, "place": 3, "key": "a", "row": None, "mark": {"deadline": 0, "notice": 1}},
        {"call": "0", "arrivals": 0, "place": 3, "key": "a", "row": None, "mark": {"later": 1}},
        {"call": "0", "arrivals": 0, "place": 3, "key": "a", "row": None, "notice": 1, "mark": {"notice": "late"}},  # no refusal
    ]
    files.append_lines(log, [json.dumps(row) for row in other])
    read = arrivals_log.read(log)
    assert read.rows == rows and read.unread == [5, 6, 7, 8, 9, 10, 11]
    assert arrivals_log.record_of(read.rows, "0", 0)[1] == RecordedArrival(ArrivalItem("", deadline=("0.1", 3)), DeadlineMark(3))


def test_the_deadlines_log_gives_each_deadline_the_time_of_its_first_row(tmp_path: Path):
    log = arrivals_log.deadlines_path_of(tmp_path)
    first, later = EPOCH + timedelta(seconds=1.234567), EPOCH + timedelta(hours=1)
    arrivals_log.append_deadline(log, arrivals_log.DeadlineRow("0.1", 0, first))
    arrivals_log.append_deadline(log, arrivals_log.DeadlineRow("0.1", 0, later))
    files.append_lines(log, ['{"call": "0.1", "number": 1, "time": "soon"}'])
    read = arrivals_log.read_deadlines(log)
    assert read.unread == [3]
    assert arrivals_log.deadline_of(read.rows, "0.1", 0) == first and arrivals_log.deadline_of(read.rows, "0.1", 1) is None
    assert arrivals_log.deadline_times(read.rows) == {("0.1", 0): first}


# --- runs -----------------------------------------------------------------------------------------


class Count(BaseModel):
    n: int


class Question(BaseModel):
    i: int


class Answer(BaseModel):
    i: int


work = agent_task("work", instructions="Work.", output=Count, asks=Question, answers=Answer, table={"max_turns": 5, "timeout_s": 30})


@python_task
def slow(unit: str, seconds: float = 0.0) -> int:
    time.sleep(seconds)
    return len(unit)


def pipeline(tmp_path: Path, agent: StubAgent | None = None, **kw: Any) -> Pipeline:
    agent = agent or StubAgent({})
    run = {key: kw.pop(key) for key in list(kw) if key in RUN_KEYS}
    return Pipeline({"run": run}, runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path, progress=lambda line: None, **kw)


def log_rows(path: Path) -> list[dict]:
    return [{k: v for k, v in row.items() if k != "at"} for row in files.read_rows(path)] if path.exists() else []


async def race(seconds: float, wait: float) -> str:
    """A Python task against a time box: which came first. The task is created before the box, so
    the box's deadline does not stop it."""
    pending = slow("x", seconds=wait)
    async with contraagent.time_box(seconds) as limit, contraagent.arrivals(pending, limit) as arrived:
        first, _ = await anext(arrived)
    winner = "deadline" if first is limit else "task"
    await pending
    return winner


def test_a_box_is_in_the_logs_before_flow_code_gets_it_and_its_item_before_flow_code_reads_it(tmp_path: Path):
    run_dir = tmp_path / "runs" / "r"
    seen: list[tuple[int, int]] = []

    async def flow():
        async with contraagent.time_box(0.05) as limit:
            seen.append((len(log_rows(run_dir / layout.DEADLINES)), 0))
            async for _, _item in contraagent.arrivals(limit):
                seen.append((len(log_rows(run_dir / layout.DEADLINES)), len(log_rows(run_dir / layout.ARRIVALS))))
        assert limit.deadline is not None
        return limit.deadline.isoformat(timespec="microseconds")

    report = pipeline(tmp_path).run(flow, run_id="r")
    assert report.ok, report.failed
    assert seen == [(1, 0), (1, 1)]
    [row] = log_rows(run_dir / layout.DEADLINES)
    assert (row["call"], row["number"], row["time"]) == ("0", 0, report.value)
    assert log_rows(run_dir / layout.ARRIVALS) == [
        {"call": "0", "arrivals": 0, "place": 0, "key": "", "row": None, "deadline": {"call": "0", "number": 0}, "mark": {"deadline": 0}}
    ]
    # The monitor's record: the box the flow call entered, after the flow call's start.
    events = [(row["event"], row.get("time_box")) for row in files.read_rows(run_dir / layout.FLOW_CALLS)]
    assert [event for event, _ in events] == ["start", "time_box", "end"]
    box = events[1][1]
    assert (box["number"], box["deadline"], box["deadline_s"]) == (0, report.value, 0.05)


@python_task
def wrap_up(unit: str) -> str:
    return f"wrapped {unit}"


async def until_the_run_s_deadline(wait: float) -> list[str]:
    """Reads a slow task and the run's box in one order: once the run's deadline came first, it
    cancels the task and wraps up with a task of a shield box."""
    pending = slow.options(cancel_unawaited=True)("x", seconds=wait)
    end = contraagent.time_box()
    seen: list[str] = []
    async with contraagent.arrivals(pending, end) as arrived:
        async for source, _ in arrived:
            if source is end:
                pending.cancel("the run's deadline")
                assert end.deadline is not None
                async with contraagent.time_box(60, shield=True):  # launches past the run's deadline
                    return [*seen, "deadline", end.deadline.isoformat(), await wrap_up("x")]
            seen.append("task")
    return seen


def test_the_run_s_box_arrives_in_its_place_and_a_resume_gives_it_there_again(tmp_path: Path):
    """`contraagent.time_box()` at the top level is the run's box: it arrives once the run's
    deadline passed, in its place among the items of the `Arrivals`, and the run writes no row of
    it, only of the shield box of the wrap-up. The resume counts its deadline from its own start,
    but its `Arrivals` follows the record: the box arrives first again, and the wrap-up is
    skipped."""
    runs = pipeline(tmp_path, deadline_s=0.3)
    first = runs.run(until_the_run_s_deadline, 1.0, run_id="r")
    assert first.ok and first.value[0] == "deadline" and first.value[2] == "wrapped x", first.flow_errors
    started = datetime.fromisoformat(json.loads((first.run_dir / layout.RUN_INFO).read_text())["started_at"])
    assert abs((datetime.fromisoformat(first.value[1]) - started).total_seconds() - 0.3) < 1
    assert [(row["call"], row["number"]) for row in log_rows(first.run_dir / layout.DEADLINES)] == [("0", 1)]
    arrived = log_rows(first.run_dir / layout.ARRIVALS)
    assert arrived == [
        {"call": "0", "arrivals": 0, "place": 0, "key": "", "row": None, "deadline": {"call": "0", "number": 0}, "mark": {"deadline": 0}}
    ]

    again = runs.run(until_the_run_s_deadline, 1.0, run_id="r", resume=True)
    assert again.ok and again.value[0] == "deadline" and again.value[2] == "wrapped x"
    assert again.value[1] > first.value[1]  # the run's deadline of the resume's own invocation
    assert again.results["python:wrap_up-x"].stop == "skipped"
    assert log_rows(again.run_dir / layout.ARRIVALS) == arrived
    assert [(row["call"], row["number"]) for row in log_rows(again.run_dir / layout.DEADLINES)] == [("0", 1), ("0", 1)]


def test_the_run_s_box_in_a_run_with_none_has_no_deadline_and_takes_no_number(tmp_path: Path):
    async def flow():
        run = contraagent.time_box()
        async with contraagent.time_box(5) as box:
            pass
        return run.deadline, box.name

    report = pipeline(tmp_path).run(flow, run_id="r")
    assert report.ok and report.value == (None, "0#0")  # the box the flow call enters is its first


def test_a_box_whose_row_cannot_be_written_raises_to_flow_code_and_is_not_made(tmp_path: Path, monkeypatch):
    def refuse(log: Any, row: Any) -> None:
        raise OSError(28, "No space left on device")

    monkeypatch.setattr(arrivals_log, "append_deadline", refuse)

    async def flow():
        try:
            async with contraagent.time_box(1):
                pass
        except OSError as exc:
            return str(exc)
        return None

    report = pipeline(tmp_path).run(flow, run_id="r")
    assert report.ok and report.value == "[Errno 28] No space left on device"
    assert not (report.run_dir / layout.DEADLINES).exists()


@pytest.mark.parametrize("deadline_from", ["invocation", "run"])
def test_a_resume_takes_the_same_path_and_keeps_the_box_s_deadline_only_when_deadline_from_says(tmp_path: Path, deadline_from: str):
    """The box came before the task; on the resume the task is skipped and ends at once, but the
    record gives the box first again. Under `run` the box keeps the deadline of the first
    invocation, and nothing new is written; under `invocation` the resume fixes it anew and writes
    its row."""
    first = pipeline(tmp_path, deadline_from=deadline_from).run(race, 0.05, 0.5, run_id="r")
    assert first.ok and first.value == "deadline"
    deadlines, arrived = log_rows(first.run_dir / layout.DEADLINES), log_rows(first.run_dir / layout.ARRIVALS)
    assert len(deadlines) == 1 and [row["place"] for row in arrived] == [0] and "deadline" in arrived[0]

    again = pipeline(tmp_path, deadline_from=deadline_from).run(race, 0.05, 0.5, run_id="r", resume=True)
    assert again.ok and again.value == "deadline" and again.results["python:slow-x"].stop == "skipped"
    assert log_rows(again.run_dir / layout.ARRIVALS) == arrived
    rows = log_rows(again.run_dir / layout.DEADLINES)
    if deadline_from == "run":
        assert rows == deadlines
    else:
        assert rows[0] == deadlines[0] and len(rows) == 2 and rows[1]["time"] > rows[0]["time"]


async def entered_long_ago(fail: bool) -> float:
    """Enters a box of an hour, and raises in the first invocation; else waits for the box."""
    async with contraagent.time_box(3600) as limit:
        if fail:
            raise RuntimeError("the first invocation ends here")
        t0 = time.monotonic()
        async for _ in contraagent.arrivals(limit):
            pass
        return time.monotonic() - t0


def test_a_box_entered_again_on_a_later_resume_arrives_at_once_when_its_kept_deadline_is_past(tmp_path: Path, monkeypatch):
    """The first invocation ends before the box's deadline passed (the flow raises). A resume an
    hour later, as its clock reads, under `deadline_from = "run"`, enters it again with its
    recorded deadline, which passed: it arrives at once."""
    with pytest.raises(RuntimeError, match="first invocation ends here"):
        pipeline(tmp_path, deadline_from="run").run(entered_long_ago, True, run_id="r")
    [row] = log_rows(tmp_path / "runs" / "r" / layout.DEADLINES)
    later = datetime.fromisoformat(row["time"]) + timedelta(seconds=1)
    monkeypatch.setattr("contraagent._internal.runs.times.now", lambda: later)
    again = pipeline(tmp_path, deadline_from="run").run(entered_long_ago, False, run_id="r", resume=True)
    assert again.ok and again.value < 5
    assert log_rows(again.run_dir / layout.DEADLINES) == [row]


@pytest.mark.parametrize("deadline_from", ["invocation", "run", "chain"])
def test_a_run_that_resumes_from_another_takes_its_box_deadlines_only_under_chain(tmp_path: Path, monkeypatch, deadline_from: str):
    """Under `chain` the new run copies the earlier run's deadlines log, and its box keeps the
    deadline it got there; under `run` and `invocation` it begins with no row, and fixes it anew."""
    with pytest.raises(RuntimeError, match="first invocation ends here"):
        pipeline(tmp_path, deadline_from=deadline_from).run(entered_long_ago, True, run_id="a")
    [row] = log_rows(tmp_path / "runs" / "a" / layout.DEADLINES)
    later = datetime.fromisoformat(row["time"]) + timedelta(seconds=1)
    monkeypatch.setattr("contraagent._internal.runs.times.now", lambda: later)
    if deadline_from == "chain":
        report = pipeline(tmp_path, deadline_from=deadline_from).run(entered_long_ago, False, run_id="b", resume_from="a")
        assert report.ok and report.value < 5  # the copied deadline had passed
        assert log_rows(report.run_dir / layout.DEADLINES) == [row]
        return

    # Fixed anew, an hour from the new run's clock: the flow waits for it, so the run is stopped first.
    async def enters() -> str:
        async with contraagent.time_box(3600) as limit:
            assert limit.deadline is not None
            return limit.deadline.isoformat(timespec="microseconds")

    report = pipeline(tmp_path, deadline_from=deadline_from).run(enters, run_id="b", resume_from="a")
    assert report.ok and report.value > row["time"]
    assert [r["time"] for r in log_rows(report.run_dir / layout.DEADLINES)] == [report.value]


def test_a_resume_gives_the_questions_of_a_skipped_task_in_the_recorded_order(tmp_path: Path):
    """The questions of an agent task and its result, through one `Arrivals`, each question
    answered: each item is in the arrivals log before flow code reads it, and the record marks
    each question with its life. A resume skips the task and gives the same items in the same
    order, and writes no row."""

    def asking(launch: Any) -> Any:
        return asks(Question(i=0), lambda a: asks(Question(i=1), lambda b: writes(Count(n=2))))

    log = tmp_path / "runs" / "r" / layout.ARRIVALS
    logged: list[int] = []

    async def flow():
        pending = work("a")
        got: list[str] = []
        async for _, item in contraagent.arrivals(pending):
            logged.append(len(log_rows(log)))
            if isinstance(item, Ask):
                got.append(f"question {item.question.i}")
                item.answer(Answer(i=item.question.i))
            else:
                got.append("result")
        return got

    first = pipeline(tmp_path, StubAgent({"work": asking})).run(flow, run_id="r")
    assert first.ok, first.failed
    assert first.value == ["question 0", "question 1", "result"] and logged == [1, 2, 3]
    arrived = log_rows(first.run_dir / layout.ARRIVALS)
    assert [(row.get("ask"), row["mark"]) for row in arrived[:2]] == [(0, 0), (1, 0)]
    sent = [row for row in log_rows(notices.path_of(first.run_dir, "work-a")) if "sent" in row]
    # Read through the `Arrivals`: answered by flow code, none with no value as no flow call read it.
    assert [row["sender"] for row in sent] == ["flow", "flow"] and notices.NO_READER not in [row["sent"] for row in sent]

    agent = StubAgent({"work": asking})
    again = pipeline(tmp_path, agent).run(flow, run_id="r", resume=True)
    assert again.ok and again.value == first.value and agent.launches == []
    assert log_rows(again.run_dir / layout.ARRIVALS) == arrived


@pytest.mark.parametrize("seconds", [0.0, 0.2])
def test_a_run_waits_for_a_box_and_ends(tmp_path: Path, seconds: float):
    async def flow():
        t0 = time.monotonic()
        async with contraagent.time_box(seconds) as limit:
            async for _ in contraagent.arrivals(limit):
                pass
        return time.monotonic() - t0

    report = pipeline(tmp_path).run(flow, run_id="r")
    assert report.ok and seconds <= report.value < seconds + 1.0


def test_a_resume_whose_deadlines_log_cannot_be_read_stops_before_anything_runs(tmp_path: Path, monkeypatch):
    """Under `deadline_from = "run"` the deadlines it records would pass at another time: the
    resume raises, and runs nothing."""
    first = pipeline(tmp_path, deadline_from="run").run(race, 0.05, 0.2, run_id="r")
    assert first.ok and first.value == "deadline"

    def unreadable(log: Any) -> Any:
        raise PermissionError(13, "Permission denied")

    monkeypatch.setattr(arrivals_log, "read_deadlines", unreadable)
    agent = StubAgent({})
    with pytest.raises(ContraagentError, match=r"cannot read .*deadlines\.jsonl"):
        pipeline(tmp_path, agent, deadline_from="run").run(race, 0.05, 0.2, run_id="r", resume=True)

    assert agent.launches == []
