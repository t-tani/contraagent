"""Questions and deadlines as sources of `contraagent.arrivals`, in the order they arrive
(`lean/Contraagent/Dispatch/Flow/Deadlines.lean`, `lean/Contraagent/Pipeline/Pipeline/Deadlines.lean`):
a question is an item as the driver gives it to the flow code, and a deadline once the clock
passes its time, or where the record of an `Arrivals` names it; the run writes a deadline's time
before flow code gets it, and a resume gives it that time."""

from __future__ import annotations

import json
import time
from datetime import UTC, datetime, timedelta
from pathlib import Path
from typing import Any

import pytest
from pydantic import BaseModel

import contraagent
from contraagent import Ask, ContraagentError, Deadline, Pipeline, Task, TaskResult, agent_task, python_task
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
    """An item as the tests name it: a deadline, a question by its number, a result by its key."""
    if isinstance(item, Deadline):
        return "deadline"
    if isinstance(item, Ask):
        return f"{item.key} question {item.number}"
    return f"{item.key} result"


# --- deadlines on the driver --------------------------------------------------------------------


def test_a_deadline_arrives_once_its_time_passed_never_before_and_once_only():
    clock = Clock()
    seen: list[tuple[float, str]] = []

    async def flow():
        limit = contraagent.deadline(10)
        assert limit.time == EPOCH + timedelta(seconds=10)
        async for source, item in contraagent.arrivals(limit, Task("step", key="a")):
            seen.append((clock.now, named(item)))
            assert source is item

    def at(seconds: float) -> Any:
        def move(board: Board) -> None:
            clock.now = seconds

        return move

    driver = driver_in(GivenRun(clock=clock))
    drive(driver, flow(), at(5), at(9.999), at(10), at(30), lambda b: finished(driver, b, "a"), at(60))
    assert seen == [(10, "deadline"), (30, "a result")]
    assert driver.calls["0"].state == "returned"


def test_a_flow_call_that_waits_only_for_a_deadline_is_woken_by_the_clock_and_not_closed_as_stuck():
    clock = Clock()
    driver = driver_in(GivenRun(clock=clock))

    async def flow():
        async for _, item in contraagent.arrivals(contraagent.deadline(60)):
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


def test_while_an_arrivals_follows_its_record_the_deadline_arrives_at_its_recorded_place_without_the_clock():
    """A resume: the record names the deadline before the result of a task the resume skips. The
    result is given first, but the `Arrivals` gives the deadline at its recorded place, an hour
    before its time, and then the result: the same items in the same order. Nothing is recorded."""
    clock = Clock()
    record = {("0", 0): [RecordedArrival(ArrivalItem("", deadline=("0", 0)), DeadlineMark(0)), RecordedArrival(ArrivalItem("a"), "at-1")]}
    times = {("0", 0): EPOCH + timedelta(hours=1)}
    recorded: list[ArrivalRow] = []
    seen: list[str] = []

    def mark_of(item: ArrivalItem) -> Any:
        return DeadlineMark(item.deadline[1]) if item.deadline is not None else "at-1"

    async def flow():
        limit = contraagent.deadline(5)
        assert limit.time == EPOCH + timedelta(hours=1)  # the recorded time, not the clock's and the seconds
        async for _, item in contraagent.arrivals(Task("step", key="a"), limit):
            seen.append(named(item))

    driver = driver_in(GivenRun(clock=clock, records=record, deadlines=times, mark_of=mark_of, on_arrival=recorded.append), replay={"a": 0})
    drive(driver, flow(), lambda b: finished(driver, b, "a", stop="skipped"))
    assert seen == ["deadline", "a result"] and recorded == [] and clock.now == 0


def test_past_the_record_a_deadline_arrives_once_its_recorded_time_passed():
    """The record ends before the deadline: the `Arrivals` waits for it as one that chooses anew
    does, until the clock passes the recorded time, and records it."""
    clock = Clock()
    times = {("0", 0): EPOCH + timedelta(seconds=30)}
    recorded: list[ArrivalRow] = []
    seen: list[tuple[float, str]] = []

    async def flow():
        async for _, item in contraagent.arrivals(contraagent.deadline(5)):
            seen.append((clock.now, named(item)))

    def at(seconds: float) -> Any:
        def move(board: Board) -> None:
            clock.now = seconds

        return move

    driver = driver_in(GivenRun(clock=clock, deadlines=times, mark_of=lambda item: DeadlineMark(0), on_arrival=recorded.append))
    drive(driver, flow(), at(10), at(29), at(31))
    assert seen == [(31, "deadline")]
    assert recorded == [ArrivalRow("0", 0, 0, ArrivalItem("", deadline=("0", 0)), DeadlineMark(0))]


def test_a_deadline_whose_time_cannot_be_recorded_raises_and_makes_no_deadline():
    clock = Clock()
    written: list[tuple[str, int, datetime]] = []
    full = [True]

    def on_deadline(call: str, number: int, at: datetime) -> None:
        if full[0]:
            raise OSError(28, "No space left on device")
        written.append((call, number, at))

    async def flow():
        with pytest.raises(OSError, match="No space"):
            contraagent.deadline(5)
        full[0] = False
        made = contraagent.deadline(5)  # the first deadline the flow call made: number 0
        return made.time

    driver = driver_in(GivenRun(clock=clock, on_deadline=on_deadline))
    drive(driver, flow())
    assert written == [("0", 0, EPOCH + timedelta(seconds=5))]
    assert driver.calls["0"].value == EPOCH + timedelta(seconds=5) and len(driver._deadlines) == 1


def test_a_deadline_is_made_in_a_flow_call_and_takes_seconds_at_least_0():
    with pytest.raises(RuntimeError, match="async flow"):
        contraagent.deadline(5)
    errors: list[str] = []

    async def flow():
        for seconds in (-1, float("inf"), float("nan"), True, "5"):
            try:
                contraagent.deadline(seconds)  # pyright: ignore[reportArgumentType]
            except ValueError as exc:
                errors.append(str(exc))
        return len(contraagent.arrivals(contraagent.deadline(0))._sources)

    driver = driver_in(GivenRun(clock=Clock()))
    drive(driver, flow())
    assert len(errors) == 5 and all("finite number at least 0" in e for e in errors)
    assert driver.calls["0"].value == 1 and len(driver._deadlines) == 1


def test_a_deadline_is_a_source_once_and_of_no_task():
    async def flow():
        limit = contraagent.deadline(5)
        with pytest.raises(ValueError, match="as a source already"):
            contraagent.arrivals(limit, limit)
        async with contraagent.arrivals(limit) as arrived:
            pass
        return arrived.state

    driver = driver_in(GivenRun(clock=Clock()))
    board = drive(driver, flow())
    assert driver.calls["0"].value == "closed" and board.tasks == {} and board.cancels == []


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
    """A Python task against a deadline: which came first."""
    pending = slow("x", seconds=wait)
    limit = contraagent.deadline(seconds)
    async with contraagent.arrivals(pending, limit) as arrived:
        first, _ = await anext(arrived)
    winner = "deadline" if first is limit else "task"
    await pending
    return winner


def test_a_deadline_is_in_the_log_before_flow_code_gets_it_and_its_item_before_flow_code_reads_it(tmp_path: Path):
    run_dir = tmp_path / "runs" / "r"
    seen: list[tuple[int, int]] = []

    async def flow():
        limit = contraagent.deadline(0.05)
        seen.append((len(log_rows(run_dir / layout.DEADLINES)), 0))
        async for _, _item in contraagent.arrivals(limit):
            seen.append((len(log_rows(run_dir / layout.DEADLINES)), len(log_rows(run_dir / layout.ARRIVALS))))

    report = pipeline(tmp_path).run(flow, run_id="r")
    assert report.ok, report.failed
    assert seen == [(1, 0), (1, 1)]
    [row] = log_rows(run_dir / layout.DEADLINES)
    assert (row["call"], row["number"]) == ("0", 0) and datetime.fromisoformat(row["time"]).tzinfo is not None
    assert log_rows(run_dir / layout.ARRIVALS) == [
        {"call": "0", "arrivals": 0, "place": 0, "key": "", "row": None, "deadline": {"call": "0", "number": 0}, "mark": {"deadline": 0}}
    ]


@python_task
def wrap_up(unit: str) -> str:
    return f"wrapped {unit}"


async def until_the_run_s_deadline(wait: float) -> list[str]:
    """Reads a slow task and the run's deadline in one order: once the run's deadline came first, it
    cancels the task and wraps up with a task of a finishing kind."""
    pending = slow.options(cancel_unawaited=True)("x", seconds=wait)
    end = contraagent.deadline()
    seen: list[str] = []
    async with contraagent.arrivals(pending, end) as arrived:
        async for source, _ in arrived:
            if source is end:
                pending.cancel("the run's deadline")
                return [*seen, "deadline", end.time.isoformat(), await wrap_up("x")]
            seen.append("task")
    return seen


def test_the_run_s_deadline_arrives_in_its_place_and_a_resume_gives_it_there_again(tmp_path: Path):
    """`contraagent.deadline()` is the run's deadline: it arrives once the run's deadline passed, in
    its place among the items of the `Arrivals`, and the run writes no row of its time. The resume
    counts its deadline from its own start, but its `Arrivals` follows the record: the deadline
    arrives first again, and the wrap-up is skipped."""
    runs = pipeline(tmp_path, deadline_s=0.3, finishing_kinds=("wrap_up",))
    first = runs.run(until_the_run_s_deadline, 1.0, run_id="r")
    assert first.ok and first.value[0] == "deadline" and first.value[2] == "wrapped x", first.flow_errors
    started = datetime.fromisoformat(json.loads((first.run_dir / layout.RUN_INFO).read_text())["started_at"])
    assert abs((datetime.fromisoformat(first.value[1]) - started).total_seconds() - 0.3) < 1
    assert not (first.run_dir / layout.DEADLINES).exists()
    arrived = log_rows(first.run_dir / layout.ARRIVALS)
    assert arrived == [
        {"call": "0", "arrivals": 0, "place": 0, "key": "", "row": None, "deadline": {"call": "0", "number": 0}, "mark": {"deadline": 0}}
    ]

    again = runs.run(until_the_run_s_deadline, 1.0, run_id="r", resume=True)
    assert again.ok and again.value[0] == "deadline" and again.value[2] == "wrapped x"
    assert again.value[1] > first.value[1]  # the run's deadline of the resume's own invocation
    assert again.results["python:wrap_up-x"].stop == "skipped"
    assert log_rows(again.run_dir / layout.ARRIVALS) == arrived and not (again.run_dir / layout.DEADLINES).exists()


def test_the_run_s_deadline_in_a_run_with_none_raises_and_makes_no_deadline(tmp_path: Path):
    async def flow():
        try:
            contraagent.deadline()
        except RuntimeError as exc:
            return str(exc), len(contraagent.deadline(5)._driver._deadlines)
        return None

    report = pipeline(tmp_path).run(flow, run_id="r")
    assert report.ok and "this run has none" in report.value[0]
    assert report.value[1] == 1  # the next deadline the flow call makes is its first


def test_a_deadline_whose_row_cannot_be_written_raises_to_flow_code_and_is_not_made(tmp_path: Path, monkeypatch):
    def refuse(log: Any, row: Any) -> None:
        raise OSError(28, "No space left on device")

    monkeypatch.setattr(arrivals_log, "append_deadline", refuse)

    async def flow():
        try:
            contraagent.deadline(1)
        except OSError as exc:
            return str(exc)
        return None

    report = pipeline(tmp_path).run(flow, run_id="r")
    assert report.ok and report.value == "[Errno 28] No space left on device"
    assert not (report.run_dir / layout.DEADLINES).exists()


def test_a_resume_gives_the_deadline_its_recorded_time_and_takes_the_same_path(tmp_path: Path):
    """The deadline came before the task; on the resume the task is skipped and ends at once, but
    the record gives the deadline first again, with the time of the first invocation: nothing new
    is written."""
    first = pipeline(tmp_path).run(race, 0.05, 0.5, run_id="r")
    assert first.ok and first.value == "deadline"
    deadlines, arrived = log_rows(first.run_dir / layout.DEADLINES), log_rows(first.run_dir / layout.ARRIVALS)
    assert len(deadlines) == 1 and [row["place"] for row in arrived] == [0] and "deadline" in arrived[0]

    again = pipeline(tmp_path).run(race, 0.05, 0.5, run_id="r", resume=True)
    assert again.ok and again.value == "deadline" and again.results["python:slow-x"].stop == "skipped"
    assert log_rows(again.run_dir / layout.DEADLINES) == deadlines and log_rows(again.run_dir / layout.ARRIVALS) == arrived


def test_a_deadline_made_again_on_a_later_resume_arrives_at_once_when_its_time_is_past(tmp_path: Path, monkeypatch):
    """The first invocation ends before the deadline passed (the flow raises). A resume an hour later,
    as its clock reads, makes it again with its recorded time, which passed: it arrives at once."""

    async def flow(fail: bool) -> float:
        limit = contraagent.deadline(3600)
        if fail:
            raise RuntimeError("the first invocation ends here")
        t0 = time.monotonic()
        async for _ in contraagent.arrivals(limit):
            pass
        return time.monotonic() - t0

    with pytest.raises(RuntimeError, match="first invocation ends here"):
        pipeline(tmp_path).run(flow, True, run_id="r")
    [row] = log_rows(tmp_path / "runs" / "r" / layout.DEADLINES)
    later = datetime.fromisoformat(row["time"]) + timedelta(seconds=1)
    monkeypatch.setattr("contraagent._internal.runs.times.now", lambda: later)
    again = pipeline(tmp_path).run(flow, False, run_id="r", resume=True)
    assert again.ok and again.value < 5
    assert log_rows(again.run_dir / layout.DEADLINES) == [row]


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
def test_a_run_waits_for_a_deadline_and_ends(tmp_path: Path, seconds: float):
    async def flow():
        t0 = time.monotonic()
        async for _ in contraagent.arrivals(contraagent.deadline(seconds)):
            pass
        return time.monotonic() - t0

    report = pipeline(tmp_path).run(flow, run_id="r")
    assert report.ok and seconds <= report.value < seconds + 1.0


def test_a_resume_whose_deadlines_log_cannot_be_read_stops_before_anything_runs(tmp_path: Path, monkeypatch):
    """The deadlines it records would pass at another time: the resume raises, and runs nothing."""
    first = pipeline(tmp_path).run(race, 0.05, 0.2, run_id="r")
    assert first.ok and first.value == "deadline"

    def unreadable(log: Any) -> Any:
        raise PermissionError(13, "Permission denied")

    monkeypatch.setattr(arrivals_log, "read_deadlines", unreadable)
    agent = StubAgent({})
    with pytest.raises(ContraagentError, match=r"cannot read .*deadlines\.jsonl"):
        pipeline(tmp_path, agent).run(race, 0.05, 0.2, run_id="r", resume=True)
    assert agent.launches == []
