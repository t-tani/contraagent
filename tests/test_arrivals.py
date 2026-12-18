"""`contraagent.arrivals`: the rows and results of several tasks as flow code reads them in the
order they arrive, on the flow driver (`lean/Contraagent/Dispatch/Flow.lean`'s `arrivals`,
`addSource`, `nextArrival`, `closeArrivals`), and the run's arrivals log that records the order
and a resume follows (`runs.arrivals`)."""

from __future__ import annotations

import asyncio
import itertools
import threading
import time
from collections.abc import Callable, Coroutine
from pathlib import Path
from typing import Any

import pytest
from pydantic import BaseModel

from contraagent import AgentTask, Arrivals, Pipeline, Task, TaskFailed, TaskResult, agent_task, arrivals
from contraagent._internal.backends import plugin_files
from contraagent._internal.backends.process import stop_requested
from contraagent._internal.contracts import mcp_server
from contraagent._internal.runs import arrivals as arrivals_log
from contraagent._internal.runs import emitted, files, layout
from contraagent._internal.runs.arrivals import ArrivalItem, ArrivalRow, RecordedArrival
from contraagent.backends import Stop
from contraagent.config import PipelineConfig
from contraagent.engine import FlowDriver, RetryingRunner
from contraagent.monitor import Monitor
from contraagent.testing import StubAgent, fails, writes
from flow_run import GivenRun, driver_in


class Board:
    """In the queue's place, where no event loop runs: the tasks the driver gave it, by key,
    and the keys it cancelled."""

    def __init__(self) -> None:
        self.tasks: dict[str, Task] = {}
        self.cancels: list[str] = []
        self.between_passes = None

    def extend(self, tasks) -> None:
        self.tasks.update((task.key, task) for task in tasks)

    def cancel(self, key: str) -> bool:
        self.cancels.append(key)
        return True

    def wake(self) -> None:
        return None

    def past_hard_stop(self) -> bool:
        return False


def t(key: str, *, cancel_unawaited: bool = False) -> Task:
    return Task("step", key=key, cancel_unawaited=cancel_unawaited)


def finished(driver: FlowDriver, board: Board, key: str, stop: str = "completed", *, emitted: int = 0) -> None:
    """The task of `key` finished with `stop`, having emitted `emitted` rows in all."""
    task = board.tasks.get(key) or t(key)
    driver._follow_up(TaskResult(task=task, ok=stop in ("completed", "skipped"), stop=stop), emitted)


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


def _recorded(record: dict[tuple[str, int], list[ArrivalItem]]) -> dict[tuple[str, int], list[Any]]:
    """`record` as `FlowDriver(records=)` takes it, each item marked as the attempt 0, which
    `same_attempt` gives every item too."""
    return {named: [RecordedArrival(item, 0) for item in items] for named, items in record.items()}


def same_attempt(item: ArrivalItem) -> int:
    """A `mark_of` that marks every item as the attempt 0: the record's attempts."""
    return 0


def named(item: Any) -> str:
    """An item as the tests name it: a row by its value, a result by its key."""
    return f"{item.key} result" if isinstance(item, Task) else str(item)


# --- the order -----------------------------------------------------------------------------------


def test_rows_and_results_come_in_the_order_the_driver_gave_them():
    """The rows of two tasks and the result of a third, merged: each once, the rows of a task in
    their order, and the end once every source ended."""
    driver = driver_in(GivenRun(row_value=lambda key, number: f"{key}:{number}"))
    seen: list[str] = []

    async def flow():
        async for source, item in arrivals(driver.iterate(t("a")), driver.iterate(t("b")), t("c")):
            seen.append(named(item))
            assert (source is item) == isinstance(item, Task)
        return "end"

    drive(
        driver,
        flow(),
        lambda b: driver._emitted("b"),
        lambda b: driver._emitted("a"),
        lambda b: finished(driver, b, "c"),
        lambda b: driver._emitted("b"),
        lambda b: finished(driver, b, "b", emitted=2),
        lambda b: finished(driver, b, "a", emitted=2),
    )
    assert seen == ["b:0", "a:0", "c result", "b:1", "a:1"]
    assert driver.calls["0"].value == "end"
    [made] = driver._arrivals
    assert made.state == "ended" and [rows.state for rows in driver._emitted_rows] == ["ended", "ended"]


def test_a_result_source_gives_its_pending_which_await_answers_at_once():
    driver = FlowDriver(answer=lambda item, result: _ok(item, result))
    got: list[str] = []

    async def flow():
        async for _, item in arrivals(t("a"), t("b")):
            try:
                got.append((await driver.wait(item)).stop)
            except TaskFailed as failed:
                got.append(f"failed {failed.key}")

    drive(driver, flow(), lambda b: finished(driver, b, "b", "error"), lambda b: finished(driver, b, "a"))
    assert got == ["failed b", "completed"]


def _ok(item: Any, result: TaskResult) -> TaskResult:
    if not result.ok:
        raise TaskFailed(result, item)
    return result


def test_a_source_added_while_reading_comes_in_its_order_too():
    """A row suggests more work: its task becomes a source of the same `Arrivals`, and the
    reading ends once every source, the added ones too, ended."""
    driver = driver_in(GivenRun(row_value=lambda key, number: f"{key}:{number}"))
    seen: list[str] = []

    async def flow():
        async with arrivals(driver.iterate(t("survey"))) as arrived:
            async for _, item in arrived:
                seen.append(named(item))
                if not isinstance(item, Task):
                    arrived.add(t(f"verify-{item}"))

    board = drive(
        driver,
        flow(),
        lambda b: driver._emitted("survey"),
        lambda b: finished(driver, b, "survey", emitted=2),
        lambda b: finished(driver, b, "verify-survey:1"),
        lambda b: finished(driver, b, "verify-survey:0"),
    )
    assert seen == ["survey:0", "survey:1", "verify-survey:1 result", "verify-survey:0 result"]
    assert set(board.tasks) == {"survey", "verify-survey:0", "verify-survey:1"} and board.cancels == []


# --- the record ----------------------------------------------------------------------------------


def test_each_item_is_recorded_at_its_place_before_it_reaches_the_flow_code():
    rows: list[ArrivalRow] = []
    seen: list[tuple[str, int]] = []
    driver = driver_in(GivenRun(on_arrival=rows.append, row_value=lambda key, number: f"{key}:{number}"))

    async def child():
        async for _, item in arrivals(t("a"), driver.iterate(t("b"))):
            seen.append((named(item), len(rows)))

    async def flow():
        await asyncio.create_task(child())

    drive(driver, flow(), lambda b: driver._emitted("b"), lambda b: finished(driver, b, "a"), lambda b: finished(driver, b, "b", emitted=1))
    assert seen == [("b:0", 1), ("a result", 2)]
    assert rows == [ArrivalRow("0.1", 0, 0, ArrivalItem("b", 0)), ArrivalRow("0.1", 0, 1, ArrivalItem("a"))]


def _race(driver: FlowDriver, won: list[str]) -> Any:
    async def flow():
        a, b = t("a", cancel_unawaited=True), t("b", cancel_unawaited=True)
        driver.add(a)
        driver.add(b)
        async with arrivals(a, b) as arrived:
            async for _, done in arrived:
                won.append(done.key)
                return done.key

    return flow()


def test_a_resume_follows_the_record_while_its_items_come_from_skipped_tasks():
    """The record says `b` came first. On a resume that skips `b`, `a` runs again and ends first:
    the `Arrivals` waits for `b`, gives it, and records nothing; `a` was done, so nothing is
    cancelled."""
    rows: list[ArrivalRow] = []
    won: list[str] = []
    first = driver_in(GivenRun(on_arrival=rows.append, mark_of=lambda item: 5))
    board = drive(first, _race(first, won), lambda b: finished(first, b, "b"), lambda b: finished(first, b, "a"))
    assert won == ["b"] and board.cancels == ["a"] and rows == [ArrivalRow("0", 0, 0, ArrivalItem("b"), 5)]

    again: list[ArrivalRow] = []
    driver = driver_in(GivenRun(records=arrivals_log.records(rows), on_arrival=again.append, mark_of=lambda item: 5), replay={"b": 0})
    board = drive(
        driver,
        _race(driver, won),
        lambda b: driver._started("a"),
        lambda b: finished(driver, b, "a"),
        lambda b: finished(driver, b, "b", "skipped"),
    )
    assert won == ["b", "b"] and again == [] and board.cancels == []
    [made] = driver._arrivals
    assert made._follows and made._taken == [ArrivalItem("b")]


def test_a_resume_chooses_anew_from_an_item_of_a_task_that_runs_again():
    """The record names a row of `a`, which runs again on the resume: what it emits is new, so
    the `Arrivals` stops following the record there, gives the items in the order they arrive,
    and records each from that place."""
    record = {("0", 0): [ArrivalItem("a", 0), ArrivalItem("b")]}
    rows: list[ArrivalRow] = []
    seen: list[str] = []
    driver = driver_in(
        GivenRun(mark_of=same_attempt, records=_recorded(record), on_arrival=rows.append, row_value=lambda key, number: f"{key}:{number}"),
        replay={"b": 0},
    )

    async def flow():
        async for _, item in arrivals(t("b"), driver.iterate(t("a"))):
            seen.append(named(item))

    drive(
        driver,
        flow(),
        lambda b: driver._started("a"),
        lambda b: finished(driver, b, "b", "skipped"),
        lambda b: driver._emitted("a"),
        lambda b: finished(driver, b, "a", emitted=1),
    )
    assert seen == ["b result", "a:0"]
    assert rows == [ArrivalRow("0", 0, 0, ArrivalItem("b"), 0), ArrivalRow("0", 0, 1, ArrivalItem("a", 0), 0)]
    [made] = driver._arrivals
    assert not made._follows


def test_a_task_that_starts_wakes_an_arrivals_that_waits_for_its_recorded_item():
    """The record names `a` first, `b` second. On the resume `b` is skipped and `a` runs again.
    Once `a` starts, its result can no longer come from the record, and the `Arrivals` that
    waits for it is woken: it gives `b`, given already, at once, not only once `a` ends."""
    record = {("0", 0): [ArrivalItem("a"), ArrivalItem("b")]}
    seen: list[str] = []
    after_start: list[list[str]] = []
    driver = driver_in(GivenRun(mark_of=same_attempt, records=_recorded(record)), replay={"b": 0})

    async def flow():
        async for _, item in arrivals(t("a", cancel_unawaited=True), t("b")):
            seen.append(named(item))

    drive(
        driver,
        flow(),
        lambda b: finished(driver, b, "b", "skipped"),
        lambda b: driver._started("a"),
        lambda b: after_start.append(list(seen)),
        lambda b: finished(driver, b, "a"),
    )
    assert seen == ["b result", "a result"] and after_start == [["b result"]]


def test_a_race_on_a_resume_cancels_the_task_that_runs_again_once_it_starts():
    """The record says `a` (failed) came first, then `b`, which won. On the resume `b` is skipped
    and `a` runs again: once `a` starts, the race takes `b`, and leaving the block cancels `a`."""
    record = {("0", 0): [ArrivalItem("a"), ArrivalItem("b")]}
    driver = driver_in(GivenRun(mark_of=same_attempt, records=_recorded(record)), replay={"b": 0})
    won: list[str] = []
    cancels: list[list[str]] = []

    async def flow():
        a, b = t("a", cancel_unawaited=True), t("b", cancel_unawaited=True)
        driver.add(a)
        driver.add(b)
        async with arrivals(a, b) as arrived:
            async for _, done in arrived:
                if done.key == "a":
                    continue
                won.append(done.key)
                return done.key

    drive(
        driver,
        flow(),
        lambda b: finished(driver, b, "b", "skipped"),
        lambda b: driver._started("a"),
        lambda b: cancels.append(list(b.cancels)),
        lambda b: finished(driver, b, "a", "error"),
    )
    assert won == ["b"] and cancels == [["a"]]


def test_a_record_is_followed_only_for_the_attempt_it_marks():
    """The record marks `a`'s result as that of the attempt whose journal row is at place 3. On a
    resume that skips `a` with its last row at place 7, a later invocation ran `a` again: its result
    is another attempt's, so the `Arrivals` does not give it at that place, and chooses anew."""
    marks = {"a": 7, "b": 2}
    record = {("0", 0): [RecordedArrival(ArrivalItem("a"), 3), RecordedArrival(ArrivalItem("b"), 2)]}
    rows: list[ArrivalRow] = []
    driver = driver_in(GivenRun(records=record, on_arrival=rows.append, mark_of=lambda item: marks[item.key]), replay={"b": 2, "a": 7})

    async def flow():
        return [named(item) async for _, item in arrivals(t("a"), t("b"))]

    drive(driver, flow(), lambda b: finished(driver, b, "b", "skipped"), lambda b: finished(driver, b, "a", "skipped"))
    assert driver.calls["0"].value == ["b result", "a result"]
    assert rows == [ArrivalRow("0", 0, 0, ArrivalItem("b"), 2), ArrivalRow("0", 0, 1, ArrivalItem("a"), 7)]


def test_a_record_of_the_same_attempts_is_followed_and_nothing_is_written():
    marks = {"a": 3, "b": 2}
    record = {("0", 0): [RecordedArrival(ArrivalItem("a"), 3), RecordedArrival(ArrivalItem("b"), 2)]}
    rows: list[ArrivalRow] = []
    driver = driver_in(GivenRun(records=record, on_arrival=rows.append, mark_of=lambda item: marks[item.key]), replay={"b": 2, "a": 3})

    async def flow():
        return [named(item) async for _, item in arrivals(t("a"), t("b"))]

    drive(driver, flow(), lambda b: finished(driver, b, "b", "skipped"), lambda b: finished(driver, b, "a", "skipped"))
    assert driver.calls["0"].value == ["a result", "b result"] and rows == []


def test_a_source_added_to_an_arrivals_that_waits_wakes_it():
    """Another flow call adds a source whose result was given already: the `Arrivals` that waits
    gives it at once, not only once another item comes."""
    driver = FlowDriver()
    seen: list[str] = []

    async def adder(made: Arrivals):
        await driver.wait(t("x"))
        made.add(t("x"))

    async def flow():
        made = arrivals(t("a"))
        child = asyncio.create_task(adder(made))
        async for _, item in made:
            seen.append(named(item))
        await child

    drive(driver, flow(), lambda b: finished(driver, b, "x"), lambda b: seen.append("then"), lambda b: finished(driver, b, "a"))
    assert seen == ["x result", "then", "a result"]


def test_closing_an_emitted_rows_an_arrivals_reads_is_refused():
    driver = FlowDriver()

    async def flow():
        rows = driver.iterate(t("a"))
        made = arrivals(rows)
        with pytest.raises(RuntimeError, match="closed through the Arrivals"):
            await rows.aclose()
        return [item async for _, item in made], rows.state

    drive(driver, flow(), lambda b: finished(driver, b, "a", emitted=1))
    assert driver.calls["0"].value == ([0], "ended")


def test_a_value_that_is_no_source_raises_type_error_and_changes_nothing():
    driver = FlowDriver()

    async def flow():
        rows = driver.iterate(t("a"))
        with pytest.raises(TypeError, match="not int"):
            arrivals(rows, 42, t("b"))
        return len(driver._arrivals), rows._read_by is None

    drive(driver, flow(), lambda b: finished(driver, b, "a"))
    assert driver.calls["0"].value == (0, True)


def test_closing_an_emitted_rows_after_the_arrivals_that_read_it_ended_is_no_error():
    """`async with rows:` around an `Arrivals` that reads `rows` to its end: the block's end closes
    `rows`, which the `Arrivals` ended, and that changes nothing."""
    driver = driver_in(GivenRun(row_value=lambda key, number: f"{key}:{number}"))

    async def flow():
        async with driver.iterate(t("a")) as rows:
            seen = [item async for _, item in arrivals(rows)]
        return seen, rows.state

    drive(driver, flow(), lambda b: driver._emitted("a"), lambda b: finished(driver, b, "a", emitted=1))
    assert driver.calls["0"].value == (["a:0"], "ended")


def test_a_wake_while_waiting_for_the_record_s_item_brings_the_flow_call_nothing():
    """The record names `b` first. `a`'s result is given while the `Arrivals` waits for `b`: it is
    woken and waits again, and the flow call has not received `a` when it reads `b`."""
    received: list[frozenset[str]] = []
    driver = driver_in(GivenRun(mark_of=same_attempt, records=_recorded({("0", 0): [ArrivalItem("b"), ArrivalItem("a")]})), replay={"b": 0})

    async def flow():
        async for _, item in arrivals(t("a"), t("b")):
            received.append(driver.received(driver.current))
            if item.key == "b":
                assert "a" not in driver.received(driver.current)

    drive(driver, flow(), lambda b: finished(driver, b, "a"), lambda b: finished(driver, b, "b", "skipped"))
    assert received[0] == frozenset({"b"}) and driver.calls["0"].state == "returned"


def test_a_record_that_names_an_item_of_no_source_is_left_there():
    record = {("0", 0): [ArrivalItem("elsewhere"), ArrivalItem("a")]}
    rows: list[ArrivalRow] = []
    driver = driver_in(GivenRun(mark_of=same_attempt, records=_recorded(record), on_arrival=rows.append))

    async def flow():
        return [named(item) async for _, item in arrivals(t("a"))]

    drive(driver, flow(), lambda b: finished(driver, b, "a"))
    assert driver.calls["0"].value == ["a result"] and rows == [ArrivalRow("0", 0, 0, ArrivalItem("a"), 0)]


def test_a_record_that_names_a_row_past_those_a_skipped_task_emitted_is_left_there():
    """The skipped task's recorded life has one row; the record names its row 3, which cannot
    come from the record: the `Arrivals` goes on in the order the items arrive."""
    record = {("0", 0): [ArrivalItem("a", 0), ArrivalItem("a", 3)]}
    rows: list[ArrivalRow] = []
    driver = driver_in(GivenRun(mark_of=same_attempt, records=_recorded(record), on_arrival=rows.append), replay={"a": 0})

    async def flow():
        return [item async for _, item in arrivals(driver.iterate(t("a")))]

    drive(driver, flow(), lambda b: finished(driver, b, "a", "skipped", emitted=1))
    assert driver.calls["0"].value == [0] and rows == []
    [made] = driver._arrivals
    assert made.state == "ended" and not made._follows


def test_a_wait_for_the_record_s_item_is_answered_and_closes_no_flow_call():
    """While the `Arrivals` waits for the record's item, its task is still to give its result:
    the driver does not close the flow call as one that waits for what nothing answers."""
    record = {("0", 0): [ArrivalItem("b")]}
    driver = driver_in(GivenRun(mark_of=same_attempt, records=_recorded(record)), replay={"b": 0})

    async def flow():
        return [named(item) async for _, item in arrivals(t("a"), t("b"))]

    drive(driver, flow(), lambda b: finished(driver, b, "a"), lambda b: finished(driver, b, "b", "skipped"))
    assert driver.calls["0"].state == "returned" and driver.calls["0"].value == ["b result", "a result"]


# --- closing and cancelling ---------------------------------------------------------------------


def test_closing_cancels_the_cancel_unawaited_sources_it_still_waited_on_that_nothing_else_waits_for():
    driver = FlowDriver()

    async def other():
        return (await driver.wait(t("c", cancel_unawaited=True))).stop

    async def flow():
        tasks = [t(key, cancel_unawaited=True) for key in "abc"]
        for task in tasks:
            driver.add(task)
        waiter = asyncio.create_task(other())
        won = ""
        async with arrivals(*tasks) as arrived:
            async for _, done in arrived:
                won = done.key
                break
        return won, await waiter

    board = drive(driver, flow(), lambda b: finished(driver, b, "b"), lambda b: finished(driver, b, "c"))
    assert board.cancels == ["a"] and driver.calls["0"].value == ("b", "completed")


def test_closing_closes_the_rows_it_reads_and_a_read_that_waits_ends():
    """Another flow call closes the `Arrivals` while its reader waits: the read ends, the rows it
    reads are closed, and their `cancel_unawaited` task, which nothing else waits for, is cancelled."""
    driver = FlowDriver()

    async def closer(made: Arrivals):
        await driver.wait(t("x"))
        await made.aclose()

    async def flow():
        survey = t("survey", cancel_unawaited=True)
        driver.add(survey)
        made = arrivals(driver.iterate(survey))
        child = asyncio.create_task(closer(made))
        seen = [item async for _, item in made]
        await child
        return seen, made.state

    board = drive(driver, flow(), lambda b: finished(driver, b, "x"))
    assert driver.calls["0"].value == ([], "closed") and board.cancels == ["survey"]
    assert [rows.state for rows in driver._emitted_rows] == ["closed"]


@pytest.mark.parametrize("returns", [True, False])
def test_an_arrivals_left_by_a_break_closes_as_its_flow_call_ends_whose_end_alone_may_cancel(returns):
    """A break leaves the `Arrivals` open, and it closes as its flow call ends, which cancels nothing
    by itself. The end of the flow call that created `b` cancels it when the flow call returned, for
    nothing waits for it; one that raised cancels nothing."""
    driver = FlowDriver()
    made: list = []

    async def flow():
        a, b = t("a", cancel_unawaited=True), t("b", cancel_unawaited=True)
        driver.add(a)
        driver.add(b)
        made.append(arrived := arrivals(a, b))
        async for _ in arrived:
            break
        if not returns:
            raise RuntimeError("a bug of flow code")

    board = drive(driver, flow(), lambda b: finished(driver, b, "a"))
    assert made[0].state == "closed" and board.cancels == (["b"] if returns else [])


# --- what is refused ------------------------------------------------------------------------------


def test_an_arrivals_is_read_in_the_flow_call_that_created_it():
    driver = FlowDriver()

    async def read(made):
        return [item async for _, item in made]

    async def flow():
        made = arrivals(t("a"))
        with pytest.raises(RuntimeError, match="read in the flow call that created it"):
            await asyncio.create_task(read(made))
        return len(await read(made))

    with driver.driving():
        with pytest.raises(RuntimeError, match="in the code of an async flow"):
            arrivals(t("a"))
    drive(driver, flow(), lambda b: finished(driver, b, "a"))
    assert driver.calls["0"].value == 1


def test_an_emitted_rows_it_reads_is_read_through_it_alone():
    driver = FlowDriver()

    async def flow():
        rows = driver.iterate(t("a"))
        made = arrivals(rows)
        with pytest.raises(RuntimeError, match="read by the Arrivals"):
            await anext(rows)
        return [item async for _, item in made]

    drive(driver, flow(), lambda b: finished(driver, b, "a", emitted=2))
    assert driver.calls["0"].value == [0, 1]


def test_a_source_it_cannot_take_raises_value_error_and_changes_nothing():
    driver = FlowDriver()
    refused: list[str] = []

    async def made_elsewhere():
        return driver.iterate(t("c"))

    async def flow():
        rows = driver.iterate(t("a"))
        made = arrivals(rows, t("b"))
        for source in (driver.iterate(t("a")), rows, t("b"), await asyncio.create_task(made_elsewhere())):
            with pytest.raises(ValueError) as caught:
                made.add(source)
            refused.append(str(caught.value).split(":")[0])
        with pytest.raises(ValueError, match="already"):
            arrivals(rows)
        await made.aclose()
        with pytest.raises(RuntimeError, match="closed takes no source"):
            made.add(t("d"))
        return [len(m._sources) for m in driver._arrivals]

    drive(driver, flow())
    assert driver.calls["0"].value == [2, 0]
    assert refused == [
        "the Arrivals reads the rows of a already, through another EmittedRows",
        "the EmittedRows of a is a source of an Arrivals already",
        "the Arrivals has the result of b as a source already",
        "the EmittedRows of c was made in flow call 0.1, not in 0, which reads the Arrivals",
    ]


def test_arrivals_is_not_built_by_hand():
    with pytest.raises(TypeError, match="not built by hand"):
        Arrivals()


# --- the arrivals log -----------------------------------------------------------------------------


def test_the_log_holds_each_row_and_a_reader_cuts_the_record_at_a_row_s_place(tmp_path: Path):
    log = arrivals_log.path_of(tmp_path)
    assert log == tmp_path / layout.ARRIVALS and arrivals_log.read(log) == ([], [])
    first = [ArrivalRow("0", 0, 0, ArrivalItem("a")), ArrivalRow("0", 0, 1, ArrivalItem("b", 2)), ArrivalRow("0.1", 0, 0, ArrivalItem("c"))]
    later = [
        ArrivalRow("0", 0, 1, ArrivalItem("d"), 4),
        ArrivalRow("0", 0, 2, ArrivalItem("b", 2)),
        ArrivalRow("0", 1, 0, ArrivalItem("e")),
    ]
    for row in [*first, *later]:
        arrivals_log.append(log, row)
    with log.open("a", encoding="utf-8") as f:
        f.write('{"call": "0", "arrivals": 0, "place": -1, "key": "x", "row": null}\n')
    read = arrivals_log.read(log)
    assert read.rows == [*first, *later] and read.unread == [7]
    assert {named: [item for item, _ in items] for named, items in arrivals_log.records(read.rows).items()} == {
        ("0", 0): [ArrivalItem("a"), ArrivalItem("d"), ArrivalItem("b", 2)],
        ("0.1", 0): [ArrivalItem("c")],
        ("0", 1): [ArrivalItem("e")],
    }
    assert arrivals_log.record_of(read.rows, "0", 0) == [
        RecordedArrival(ArrivalItem("a")),
        RecordedArrival(ArrivalItem("d"), 4),
        RecordedArrival(ArrivalItem("b", 2)),
    ]
    assert arrivals_log.record_of(read.rows, "1", 0) == []
    history = arrivals_log.history(read.rows)
    assert history[("0", 0)].cut == 1 and history[("0.1", 0)].cut is None


def test_a_row_past_the_record_s_end_is_not_applied_and_the_record_ends_there():
    """As `Runs/Arrivals.lean`'s `apply`: a row whose place is past the record's end follows a
    row that could not be written, so the record ends before it, and so do the rows after it."""
    rows = [ArrivalRow("0", 0, 0, ArrivalItem("a")), ArrivalRow("0", 0, 2, ArrivalItem("c")), ArrivalRow("0", 0, 3, ArrivalItem("d"))]
    assert arrivals_log.records(rows) == {("0", 0): [RecordedArrival(ArrivalItem("a"))]}
    assert arrivals_log.records([ArrivalRow("0", 0, 3, ArrivalItem("a"))]) == {("0", 0): []}
    # A later invocation that chose anew from the place it reached writes from there.
    later = [*rows, ArrivalRow("0", 0, 1, ArrivalItem("b"))]
    assert arrivals_log.records(later) == {("0", 0): [RecordedArrival(ArrivalItem("a")), RecordedArrival(ArrivalItem("b"))]}


# --- the run: the arrivals log, a resume, the monitor ---------------------------------------------

BUDGET = {"max_turns": 5, "timeout_s": 60}


class Finding(BaseModel):
    id: str


class Report(BaseModel):
    count: int


class Verdict(BaseModel):
    real: bool


survey = agent_task("survey", instructions="Survey.", output=Report, emits=Finding, table=BUDGET)
verify = agent_task("verify", instructions="Verify.", output=Verdict, table=BUDGET)
fix = agent_task("fix", instructions="Fix.", output=Report, table=BUDGET)
apply = agent_task("apply", instructions="Apply.", output=Report, table=BUDGET)


def pipeline(tmp_path: Path, agent: StubAgent, lines: list[str] | None = None) -> Pipeline:
    progress = lines.append if lines is not None else (lambda line: None)
    return Pipeline(PipelineConfig({}), runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path, progress=progress)


def log_rows(run_dir: Path) -> list[dict[str, Any]]:
    return files.read_rows(run_dir / layout.ARRIVALS)


def wait_for(ready: Any, timeout: float = 10.0) -> bool:
    deadline = time.monotonic() + timeout
    while not ready():
        if time.monotonic() > deadline:
            return False
        time.sleep(0.02)
    return True


async def race() -> tuple[str, int]:
    """The first of two fixes to end, applied; leaving the block cancels the other."""
    tries = [fix.options(cancel_unawaited=True)(way) for way in ("a", "b")]
    async with arrivals(*tries) as arrived:
        async for _, done in arrived:
            won = done.unit
            break
    return won, (await apply(won)).count


def _racing(slow: str) -> Any:
    """The fix of `slow` ends only once its launch is asked to stop; the other at once."""

    def fixes(launch: Any) -> Any:
        if launch.unit == slow:
            assert wait_for(stop_requested)
            return fails(reason="stub: stopped")
        return writes(Report(count=1))

    return fixes


def test_the_run_records_each_item_before_the_flow_code_gets_it(tmp_path: Path):
    seen: list[int] = []
    log = tmp_path / "runs" / "r" / layout.ARRIVALS

    async def flow():
        async for _, item in arrivals(survey("alpha").emitted()):
            seen.append(len(files.read_rows(log)))  # the row of this item is on disk already
            assert isinstance(item, Finding)
        return len(seen)

    agent = StubAgent({"survey": writes(Report(count=2), emits=[Finding(id="a"), Finding(id="b")])})
    report = pipeline(tmp_path, agent).run(flow, run_id="r")
    assert report.ok and report.value == 2 and seen == [1, 2]
    assert [(r["call"], r["arrivals"], r["place"], r["key"], r["row"]) for r in log_rows(report.run_dir)] == [
        ("0", 0, 0, "survey-alpha", 0),
        ("0", 0, 1, "survey-alpha", 1),
    ]


def test_a_row_that_cannot_be_written_is_said_counted_and_the_item_is_given_all_the_same(tmp_path: Path, monkeypatch):
    def refuse(log: Any, row: ArrivalRow) -> None:
        raise OSError(28, "No space left on device")

    monkeypatch.setattr(arrivals_log, "append", refuse)
    lines: list[str] = []
    agent = StubAgent({"fix": _racing("a"), "apply": writes(Report(count=7))})
    report = pipeline(tmp_path, agent, lines).run(race, run_id="r")
    assert report.ok and report.value == ("b", 7)
    assert report.summary["record_failures"] == {layout.ARRIVALS: 1}
    assert [line for line in lines if layout.ARRIVALS in line] == [
        f"[error] {(report.run_dir / layout.ARRIVALS).as_posix()} not written for flow call 0: OSError: [Errno 28] No space left on device"
    ]


def test_a_resume_of_a_race_takes_the_recorded_winner_and_skips_what_followed_from_it(tmp_path: Path):
    """The first invocation's `b` won and `a` was cancelled. On the resume `a` runs again and
    ends first, but the record names `b`, which the resume skips: the flow takes `b` again, and
    `apply` is skipped too. Nothing more is recorded."""
    agent = StubAgent({"fix": _racing("a"), "apply": writes(Report(count=7))})
    first = pipeline(tmp_path, agent).run(race, run_id="r")
    assert first.ok and first.value == ("b", 7) and first.results["fix-a"].stop == "cancelled"
    recorded = log_rows(first.run_dir)
    assert [(r["place"], r["key"]) for r in recorded] == [(0, "fix-b")]

    agent = StubAgent({"fix": writes(Report(count=1)), "apply": writes(Report(count=9))})
    again = pipeline(tmp_path, agent).run(race, run_id="r", resume=True)
    assert again.ok and again.value == ("b", 7)
    assert again.results["fix-b"].stop == "skipped" and again.results["apply-b"].stop == "skipped"
    assert log_rows(again.run_dir) == recorded
    assert "apply-b" not in [launch.key for launch in agent.launches]


async def race_ok() -> tuple[str | None, int]:
    """The first fix that ends ok wins, a failed one is passed over, and leaving the block
    cancels the other."""
    tries = [fix.options(cancel_unawaited=True)(way) for way in ("a", "b")]
    won: str | None = None
    async with arrivals(*tries) as arrived:
        async for _, done in arrived:
            try:
                await done
            except TaskFailed:
                continue
            won = done.unit
            break
    assert won is not None
    return won, (await apply(won)).count


def test_a_resume_of_a_race_whose_first_result_failed_cancels_the_task_that_runs_again(tmp_path: Path):
    """The first invocation records [fix-a (failed), fix-b (ok)], and its apply fails. On the
    resume fix-a runs again and fix-b is skipped: once fix-a starts, the race takes fix-b at once,
    and leaving the block cancels fix-a, which would run on for seconds."""

    def first_fix(launch: Any) -> Any:
        if launch.unit == "a":
            return fails(reason="stub: a fails")
        assert wait_for(lambda: any(r.get("key") == "fix-a" for r in log_rows(tmp_path / "runs" / "r")))
        return writes(Report(count=1))

    agent = StubAgent({"fix": first_fix, "apply": fails(reason="stub: apply fails")})
    first = pipeline(tmp_path, agent).run(race_ok, run_id="r")
    assert not first.ok and [(r["place"], r["key"]) for r in log_rows(first.run_dir)] == [(0, "fix-a"), (1, "fix-b")]

    def second_fix(launch: Any) -> Any:
        if wait_for(stop_requested, 5.0):
            return fails(reason="stub: stopped")
        return writes(Report(count=5))

    agent = StubAgent({"fix": second_fix, "apply": writes(Report(count=7))})
    again = pipeline(tmp_path, agent).run(race_ok, run_id="r", resume=True)
    assert again.ok and again.value == ("b", 7)
    assert again.results["fix-b"].stop == "skipped" and again.results["fix-a"].stop == "cancelled"


def test_a_run_that_resumes_from_another_follows_the_other_s_record(tmp_path: Path):
    agent = StubAgent({"fix": _racing("a"), "apply": writes(Report(count=7))})
    assert pipeline(tmp_path, agent).run(race, run_id="a").value == ("b", 7)
    agent = StubAgent({"fix": writes(Report(count=1)), "apply": writes(Report(count=9))})
    taken = pipeline(tmp_path, agent).run(race, run_id="b", resume_from="a")
    assert taken.ok and taken.value == ("b", 7) and taken.results["apply-b"].stop == "skipped"
    assert [(r["place"], r["key"]) for r in log_rows(taken.run_dir)] == [(0, "fix-b")]  # copied, and followed


gate = agent_task("gate", instructions="Gate.", output=Report, on_resume="run_again", table=BUDGET)


async def collect() -> list[tuple[str, Any]]:
    """The results of two fixes in their arrival order, after a gate that runs again on every
    resume."""
    tries = [fix(way) for way in ("a", "b")]
    await gate("x")
    got: list[tuple[str, Any]] = []
    async for _, done in arrivals(*tries):
        try:
            got.append((done.unit, (await done).count))
        except TaskFailed:
            got.append((done.unit, "failed"))
    return got


def journal_rows(run_dir: Path) -> list[dict[str, Any]]:
    return files.read_rows(run_dir / layout.JOURNAL)


def has_row(run_dir: Path, key: str) -> bool:
    return (run_dir / layout.JOURNAL).exists() and any(r.get("key") == key for r in journal_rows(run_dir))


def test_a_record_marks_each_result_with_the_attempt_id_of_its_journal_row(tmp_path: Path):
    agent = StubAgent({"fix": _racing("a"), "apply": writes(Report(count=7))})
    first = pipeline(tmp_path, agent).run(race, run_id="r")
    [row] = log_rows(first.run_dir)
    [fixed] = [r for r in journal_rows(first.run_dir) if r["key"] == "fix-b"]
    assert len(fixed["attempt_id"]) == 32 and row["mark"] == fixed["attempt_id"]


fund = agent_task("fund", instructions="Fund.", output=Report, table={**BUDGET, "max_budget_usd": 0.5})


def test_a_result_deferred_after_a_retried_attempt_is_marked_with_no_attempt(tmp_path: Path, monkeypatch):
    """The first attempt of `a` fails and a fresh one follows; while `a` waits for it, `b` spends
    the rest of the run spend cap, so the fresh attempt launches nothing and `a` is deferred. The
    flow gets that deferral, of which the run made no journal row: the record marks it with no
    attempt, not with the attempt before it, whose row the journal holds."""
    spend = tmp_path / "runs" / "r" / layout.SPEND
    retrying = threading.Event()

    def backoff(base: float, attempt: int) -> float:  # `a` waits for its fresh attempt until `b` spent
        retrying.set()
        assert wait_for(lambda: spend.exists() and any(r.get("key") == "fund-b" and "charged" in r for r in files.read_rows(spend)))
        return 0.0

    def spends(launch: Any) -> Any:
        assert retrying.wait(10)
        return writes(Report(count=1), cost_usd=1.0)

    async def flow() -> int:
        return len([item async for _, item in arrivals(fund("a"), fund("b"))])

    monkeypatch.setattr(RetryingRunner, "backoff", staticmethod(backoff))
    agent = StubAgent({"fund-a": [fails(Stop.API_ERROR), writes(Report(count=1))], "fund-b": spends})
    run = Pipeline(
        {"run": {"max_concurrent": 2, "max_run_spend_usd": 1.0}},
        runs_dir=tmp_path / "runs",
        backends=agent.backends(),
        cwd=tmp_path,
        progress=lambda line: None,
    ).run(flow, run_id="r")
    assert run.value == 2
    assert [(r["key"], r["stop"]) for r in journal_rows(run.run_dir)] == [("fund-a", "api_error"), ("fund-b", "completed")]
    [funded] = [r for r in journal_rows(run.run_dir) if r["key"] == "fund-b"]
    assert {r["key"]: r["mark"] for r in log_rows(run.run_dir)} == {"fund-b": funded["attempt_id"], "fund-a": None}


def test_a_resume_after_a_resume_from_another_run_follows_only_the_attempts_the_record_names(tmp_path: Path):
    """Run a records [fix-a (failed), fix-b (ok)]. Run b resumes from a: fix-b is taken over, with
    its attempt's id, and fix-a runs again and ends ok before the gate fails. The resume of b
    skips both: fix-a's attempt is b's own, another than the record names, so it chooses anew from
    place 0; fix-b's is the one the record names."""
    a_dir, b_dir = tmp_path / "runs" / "a", tmp_path / "runs" / "b"

    def a_fix(launch: Any) -> Any:
        if launch.unit == "a":
            return fails(reason="stub: a fails")
        assert wait_for(lambda: any(r.get("key") == "fix-a" for r in log_rows(a_dir)))
        return writes(Report(count=1))

    first = pipeline(tmp_path, StubAgent({"fix": a_fix, "gate": writes(Report(count=0))})).run(collect, run_id="a")
    assert first.value == [("a", "failed"), ("b", 1)]
    record = log_rows(a_dir)

    def b_gate(launch: Any) -> Any:
        assert wait_for(lambda: any(r.get("key") == "fix-a" and r.get("ok") for r in journal_rows(b_dir)))
        return fails(reason="stub: gate fails")

    second = pipeline(tmp_path, StubAgent({"fix": writes(Report(count=2)), "gate": b_gate})).run(collect, run_id="b", resume_from="a")
    assert not second.ok
    taken = [r for r in journal_rows(b_dir) if r["key"] == "fix-b"]
    assert [r["attempt_id"] for r in taken] == [record[1]["mark"]]  # taken over with its attempt's id

    third = pipeline(tmp_path, StubAgent({"fix": writes(Report(count=3)), "gate": writes(Report(count=0))})).run(
        collect, run_id="b", resume=True
    )
    assert third.results["fix-a"].stop == "skipped" and third.results["fix-b"].stop == "skipped"
    assert third.value == [("b", 1), ("a", 2)]
    assert [(r["place"], r["key"]) for r in log_rows(b_dir)[len(record) :]] == [(0, "fix-b"), (1, "fix-a")]


def test_a_resume_after_a_resume_from_another_run_follows_a_record_of_the_same_attempts(tmp_path: Path):
    """Run a records [fix-a, fix-b], both ok. Run b resumes from a and follows the record, then a
    later task fails. The resume of b skips both fixes, each the attempt the record names: it
    follows the record and writes nothing."""
    a_dir, b_dir = tmp_path / "runs" / "a", tmp_path / "runs" / "b"
    end = agent_task("end", instructions="End.", output=Report, on_resume="run_again", table=BUDGET)

    async def flow() -> list[str]:
        tries = [fix(way) for way in ("a", "b")]
        await gate("x")
        got = [done.unit async for _, done in arrivals(*tries)]
        await end("y")
        return got

    def a_fix(launch: Any) -> Any:
        if launch.unit == "b":
            assert wait_for(lambda: has_row(a_dir, "fix-a"))
        return writes(Report(count=1))

    first = pipeline(tmp_path, StubAgent({"fix": a_fix, "gate": writes(Report(count=0)), "end": writes(Report(count=0))})).run(
        flow, run_id="a"
    )
    assert first.ok and first.value == ["a", "b"]
    recorded = log_rows(a_dir)
    second = pipeline(tmp_path, StubAgent({"gate": writes(Report(count=0)), "end": fails(reason="stub: end fails")})).run(
        flow, run_id="b", resume_from="a"
    )
    assert not second.ok and log_rows(b_dir) == recorded
    third = pipeline(tmp_path, StubAgent({"gate": writes(Report(count=0)), "end": writes(Report(count=0))})).run(
        flow, run_id="b", resume=True
    )
    assert third.ok and third.value == ["a", "b"] and log_rows(b_dir) == recorded


def test_a_resume_does_not_follow_a_record_with_a_result_a_later_invocation_made(tmp_path: Path):
    """The first invocation records [fix-a (failed), fix-b (ok)]. The second runs fix-a again,
    which ends ok, and stops at its gate before the `Arrivals`. The third skips both fixes: fix-a's
    result is the second invocation's, not the attempt the record marks, so the resume chooses anew
    from the first item and never gives fix-a's new result where the first invocation gave its
    failure."""

    def first_fix(launch: Any) -> Any:
        if launch.unit == "a":
            return fails(reason="stub: a fails")
        assert wait_for(lambda: any(r.get("key") == "fix-a" for r in log_rows(tmp_path / "runs" / "r")))
        return writes(Report(count=1))

    agent = StubAgent({"fix": first_fix, "gate": writes(Report(count=0))})
    first = pipeline(tmp_path, agent).run(collect, run_id="r")
    assert first.value == [("a", "failed"), ("b", 1)]
    recorded = log_rows(first.run_dir)
    assert [(r["place"], r["key"]) for r in recorded] == [(0, "fix-a"), (1, "fix-b")]

    agent = StubAgent({"fix": writes(Report(count=2)), "gate": fails(reason="stub: a failure")})
    second = pipeline(tmp_path, agent).run(collect, run_id="r", resume=True)
    assert not second.ok and second.results["fix-a"].stop == "completed" and log_rows(second.run_dir) == recorded

    agent = StubAgent({"fix": writes(Report(count=3)), "gate": writes(Report(count=0))})
    third = pipeline(tmp_path, agent).run(collect, run_id="r", resume=True)
    assert third.results["fix-a"].stop == "skipped" and third.results["fix-b"].stop == "skipped"
    assert third.value == [("b", 1), ("a", 2)]
    after = log_rows(third.run_dir)
    assert after[:2] == recorded and [(r["place"], r["key"]) for r in after[2:]] == [(0, "fix-b"), (1, "fix-a")]
    [call] = [c for c in Monitor(tmp_path / "runs").plan("r")["flow_calls"] if c["id"] == "0"]
    assert call["arrivals"][0]["chosen_anew"] == 0


async def three() -> list[str]:
    """The units of three fixes in their arrival order."""
    tries = [fix(way) for way in ("a", "b", "c")]
    return [done.unit async for _, done in arrivals(*tries)]


def test_a_row_that_could_not_be_written_ends_the_record_there(tmp_path: Path, monkeypatch):
    """The row of place 1 cannot be written, and the run writes no later row of that `Arrivals`.
    The record ends at place 1, so the resume follows it for `a` and chooses anew from there: it
    gives `b`, then `c`, in the order they arrive, and records them from place 1."""
    real = arrivals_log.append
    refused: list[ArrivalRow] = []

    def refuse_place_1(log: Any, row: ArrivalRow) -> None:
        if row.place == 1:
            refused.append(row)
            raise OSError(28, "No space left on device")
        real(log, row)

    def ordered(launch: Any) -> Any:
        if launch.unit == "b":  # once the flow code took a
            assert wait_for(lambda: bool(log_rows(tmp_path / "runs" / "r")))
        if launch.unit == "c":  # once it took b
            assert wait_for(lambda: bool(refused))
            time.sleep(0.05)
        return writes(Report(count=1))

    monkeypatch.setattr(arrivals_log, "append", refuse_place_1)
    first = pipeline(tmp_path, StubAgent({"fix": ordered})).run(three, run_id="r")
    assert first.value == ["a", "b", "c"] and first.summary["record_failures"] == {layout.ARRIVALS: 1}
    assert [(r["place"], r["key"]) for r in log_rows(first.run_dir)] == [(0, "fix-a")]  # none after the lost one
    monkeypatch.setattr(arrivals_log, "append", real)

    again = pipeline(tmp_path, StubAgent({"fix": ordered})).run(three, run_id="r", resume=True)
    assert all(again.results[f"fix-{u}"].stop == "skipped" for u in "abc")
    assert again.value == ["a", "b", "c"]
    assert [(r["place"], r["key"]) for r in log_rows(again.run_dir)][1:] == [(1, "fix-b"), (2, "fix-c")]


def quorum_of(surveyor: AgentTask[None, Report]) -> Callable[[], Coroutine[Any, Any, list[str]]]:
    """The flow that reads the rows of two surveys of `surveyor` until two of them are verified real."""

    async def quorum(enough: int = 2) -> list[str]:
        return await _quorum(surveyor, enough)

    return quorum


async def _quorum(surveyor: AgentTask[None, Report], enough: int) -> list[str]:
    surveys = [surveyor.options(cancel_unawaited=True)(unit) for unit in ("a", "b")]
    real: list[str] = []
    async with arrivals(*(s.emitted() for s in surveys)) as arrived:
        async for _, item in arrived:
            if isinstance(item, Finding):
                arrived.add(verify.options(cancel_unawaited=True)(item.id))
                continue
            try:  # a verify an earlier invocation cancelled stays cancelled
                verdict = await item
            except TaskFailed:
                continue
            if verdict.real:
                real.append(item.unit)
                if len(real) == enough:
                    break
    return real


quorum = quorum_of(survey)


def test_a_resume_of_a_quorum_follows_the_record_while_its_items_come_from_skipped_tasks(tmp_path: Path):
    agent = StubAgent(
        {
            "survey": lambda launch: writes(Report(count=2), emits=[Finding(id=f"{launch.unit}{n}") for n in (1, 2)]),
            "verify": lambda launch: writes(Verdict(real=launch.unit != "a1")),
        }
    )
    first = pipeline(tmp_path, agent).run(quorum, run_id="r")
    assert first.ok and len(first.value) == 2 and "a1" not in first.value
    recorded = log_rows(first.run_dir)
    launched = len(agent.launches)
    again = pipeline(tmp_path, agent).run(quorum, run_id="r", resume=True)
    assert again.ok and again.value == first.value
    assert log_rows(again.run_dir) == recorded  # every item it took came from the record
    assert agent.launches[launched:] == []  # each task finished ok, and is skipped, or was cancelled, which holds


def test_a_resume_chooses_anew_from_the_first_row_of_a_survey_that_runs_again_and_the_monitor_shows_where(tmp_path: Path):
    """The surveys failed after they emitted their rows, and their kind does not carry rows: the
    resume runs them again, and what they emit is new. The record names a row of one of them
    first, so the resume chooses anew from the first item, records each item from there, and the
    monitor shows that place. One task at a time, so both surveys end before any verify runs, and
    none is cancelled."""

    breaks = [True]  # in the first run

    def emits_then_fails(launch: Any) -> Any:
        _emit_now(launch, [Finding(id=f"{launch.unit}{n}") for n in (1, 2)])
        return fails(reason="stub: the survey broke off") if breaks[0] else writes(Report(count=2))

    agent = StubAgent({"survey": emits_then_fails, "verify": writes(Verdict(real=True))})
    anew = PipelineConfig({})
    anew_survey = agent_task("survey", instructions="Survey.", output=Report, emits=Finding, on_resume="start_over", table=BUDGET)
    surveys_anew = quorum_of(anew_survey)
    one_at_a_time = Pipeline({"run": {"max_concurrent": 1}}, runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path)
    first = one_at_a_time.run(surveys_anew, run_id="r")
    assert len(first.value) == 2 and sorted(result.task.key for result in first.failed) == ["survey-a", "survey-b"]
    before = log_rows(first.run_dir)
    breaks[0] = False
    again = Pipeline(anew, runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path).run(surveys_anew, run_id="r", resume=True)
    assert again.ok and len(again.value) == 2
    after = log_rows(again.run_dir)
    assert after[: len(before)] == before and after[len(before)]["place"] == 0
    [call] = [c for c in Monitor(tmp_path / "runs").plan("r")["flow_calls"] if c["id"] == "0"]
    [order] = call["arrivals"]
    assert order["number"] == 0 and order["chosen_anew"] == 0
    shown = [
        {"key": r["key"], "row": r["row"], "notice": None, "ask": None, "deadline": None, "mark": r["mark"]} for r in after[len(before) :]
    ]
    assert order["items"] == shown


def test_a_resume_ends_the_log_s_cut_line_and_passes_over_a_line_that_does_not_read(tmp_path: Path):
    agent = StubAgent({"fix": _racing("a"), "apply": writes(Report(count=7))})
    first = pipeline(tmp_path, agent).run(race, run_id="r")
    log = first.run_dir / layout.ARRIVALS
    whole = log.read_bytes()
    log.write_bytes(whole + b'not a row\n{"call": "0", "arrivals": 0, "pla')  # a line of another shape, then a cut one
    lines: list[str] = []
    agent = StubAgent({"fix": writes(Report(count=1)), "apply": writes(Report(count=9))})
    again = pipeline(tmp_path, agent, lines).run(race, run_id="r", resume=True)
    assert again.ok and again.value == ("b", 7)
    assert log.read_bytes() == whole + b'not a row\n{"call": "0", "arrivals": 0, "pla\n'
    assert f"[error] {log.as_posix()} line 2 does not read; the order it records is not followed" in lines


def _emit_now(launch: Any, rows: list[Finding]) -> None:
    table = plugin_files.mcp_servers(launch.launch.mcp_config)[mcp_server.SERVER]
    emitter = mcp_server.Emitter.from_env(table["env"])
    for row in rows:
        assert not emitter.emit(row.model_dump(mode="json")).error


def test_the_journal_keeps_the_attempt_id_of_a_row_whose_append_raised(tmp_path: Path, monkeypatch):
    """The mark of a result is the id of the journal row the run made of it: kept in memory when a
    full disk cut the append, so the record names that attempt. A later resume reads another row
    last for the key, with another id, and chooses anew."""
    from contraagent._internal.execution import journal as journal_module

    log = journal_module.Journal(
        tmp_path / "journal.jsonl", tmp_path / "launches.jsonl", run_id="r", run_group="g", unit_of=lambda task: task.unit
    )
    ok = TaskResult(task=Task("step", key="k"), ok=True, stop="completed")
    first = log.append(ok)
    assert log.attempt_of("k") == first.attempt_id and len(first.attempt_id) == 32

    def refuse(path: Any, lines: Any, *, fsync: bool = False) -> None:
        raise OSError(28, "No space left on device")

    monkeypatch.setattr(journal_module, "append_lines", refuse)
    with pytest.raises(OSError):
        log.append(ok)
    assert log.attempt_of("k") not in (None, first.attempt_id)
    assert [row["attempt_id"] for row in files.read_rows(tmp_path / "journal.jsonl")] == [first.attempt_id]


def test_a_resume_gives_the_rows_a_cancelled_task_emitted_then_its_cancel(tmp_path: Path):
    """Flow code reads two rows of a survey and cancels it: the first run gives the two rows, then the
    cancel. The resume does not start the survey again; it gives the same two rows, in their order,
    then the same cancel, so the flow reads what it read before."""

    def emits_then_waits(launch: Any) -> Any:
        _emit_now(launch, [Finding(id=f"{launch.unit}{n}") for n in (1, 2)])
        assert wait_for(stop_requested)
        return fails(reason="stub: stopped")

    async def flow() -> tuple[list[str], str]:
        pending = survey("a")
        seen: list[str] = []
        async for finding in pending.emitted():
            seen.append(finding.id)
            if len(seen) == 2:
                pending.cancel("two are enough")
        try:
            await pending
        except TaskFailed as failed:
            return seen, failed.result.reason
        return seen, "not cancelled"

    agent = StubAgent({"survey": emits_then_waits})
    first = pipeline(tmp_path, agent).run(flow, run_id="r")
    assert first.value == (["a1", "a2"], "two are enough")
    again = pipeline(tmp_path, agent).run(flow, run_id="r", resume=True)
    assert again.value == first.value and len(agent.launches) == 1


async def rows_then_result() -> list[str]:
    """The survey's rows and its result in their arrival order."""
    s = survey("alpha")
    got: list[str] = []
    async with arrivals(s.emitted(), s) as arrived:
        async for _, item in arrived:
            if isinstance(item, Finding):
                got.append(item.id)
                continue
            try:
                got.append(f"count {(await item).count}")
            except TaskFailed:
                got.append("failed")
    return got


def test_a_resume_takes_the_rows_a_task_carried_from_the_record_at_their_places(tmp_path: Path):
    """The survey failed after two rows. The resume runs it again, and it goes on from copies of
    them, marked by the life they came from: the record names those rows of that life, so the
    resume takes them at their places, and writes the items that follow from the first it
    chooses anew, the third row."""
    cut = [True]

    def surveys(launch: Any) -> Any:
        table = plugin_files.mcp_servers(launch.launch.mcp_config)[mcp_server.SERVER]
        log = mcp_server.Emitter.from_env(table["env"]).emits
        told = {row.row["id"] for row in emitted.told(log.log)} if log is not None else set()
        if cut[0]:
            return fails(Stop.ERROR, emits=[Finding(id=n) for n in "ab" if n not in told])
        return writes(Report(count=3), emits=[Finding(id=n) for n in "abc" if n not in told])

    agent = StubAgent({"survey": surveys})
    first = pipeline(tmp_path, agent).run(rows_then_result, run_id="r")
    assert first.value == ["a", "b", "failed"]
    recorded = log_rows(first.run_dir)
    assert [(r["place"], r["row"]) for r in recorded] == [(0, 0), (1, 1), (2, None)]
    cut[0] = False
    again = pipeline(tmp_path, agent).run(rows_then_result, run_id="r", resume=True)
    assert again.ok and again.value == ["a", "b", "c", "count 3"]
    new = log_rows(again.run_dir)[len(recorded) :]
    assert [(r["place"], r["row"]) for r in new] == [(2, 2), (3, None)]


@pytest.mark.parametrize("cuts", [1, 2])
def test_every_invocation_names_a_carried_row_by_the_life_it_was_first_emitted_in(tmp_path: Path, cuts: int):
    """The survey is cut `cuts` times, each time after one more row, and then finishes; a last
    resume skips it. Each invocation carries the rows of the one before, copies of copies after the
    second cut, and marks each row by the life it was first emitted in, as the record does: so
    every resume takes the recorded rows at their places, and the last one, which skips the task,
    writes no row of its own."""
    ids = "abcd"
    phase = [0]

    def surveys(launch: Any) -> Any:
        table = plugin_files.mcp_servers(launch.launch.mcp_config)[mcp_server.SERVER]
        log = mcp_server.Emitter.from_env(table["env"]).emits
        told = {row.row["id"] for row in emitted.told(log.log)} if log is not None else set()
        rows = [Finding(id=n) for n in ids[: phase[0] + 2] if n not in told]
        return fails(Stop.ERROR, emits=rows) if phase[0] < cuts else writes(Report(count=phase[0] + 2), emits=rows)

    agent = StubAgent({"survey": surveys})
    reports, recorded = [], []
    for phase[0] in range(cuts + 2):
        reports.append(pipeline(tmp_path, agent).run(rows_then_result, run_id="r", resume=phase[0] > 0))
        recorded.append(log_rows(reports[-1].run_dir))
    *_, finished, skipped = reports
    want = [*ids[: cuts + 2], f"count {cuts + 2}"]
    assert finished.ok and finished.value == want
    assert skipped.ok and skipped.value == want and skipped.results["survey-alpha"].stop == "skipped"
    for earlier, later in itertools.pairwise(recorded):  # each resume writes only past the places it took
        assert later[: len(earlier)] == earlier
        assert all(r["place"] >= earlier[-1]["place"] for r in later[len(earlier) :])
    assert recorded[-1] == recorded[-2], "the resume that skipped the task chose anew where the record names its rows"
    marks = {r["row"]: r["mark"] for r in recorded[-1] if r["row"] is not None}
    assert marks == {n: max(0, n - 1) for n in range(cuts + 2)}  # a and b of life 0, then one row of each later life
