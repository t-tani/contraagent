"""`FlowDriver`: async flows over a `WorkQueue`, with the default (raw `Task`) callbacks
and with `result_or_raise`."""

import asyncio
import logging
import threading
import time
from types import SimpleNamespace
from typing import Any

import pytest

from contraagent import Ask, Task, TaskDeferred, TaskFailed, TaskResult
from contraagent._internal.dispatch import result_or_raise, time_box
from contraagent._internal.runs.arrivals import ArrivalItem
from contraagent.engine import FlowDriver, WorkQueue
from flow_run import GivenRun, driver_in


class Runner:
    """Runs a task by waiting until `params["meet"]` tasks ran at once (10 s at most), or
    until every key of `params["after_ended"]` ended, and until its gate (`gates[key]`) is
    open, then sleeping `params["sleep"]` and
    ending with `params["stop"]`; records launches, ends and how many ran at once."""

    def __init__(self) -> None:
        self.launched: list[str] = []
        self.ended: list[str] = []
        self.peak = 0
        self.gates: dict[str, threading.Event] = {}
        self._running = 0
        self._lock = threading.Condition()

    def config(self, task: Task) -> SimpleNamespace:
        return SimpleNamespace(max_concurrent=None)

    def run(self, task: Task) -> TaskResult:
        with self._lock:
            self.launched.append(task.key)
            self._running += 1
            self.peak = max(self.peak, self._running)
            self._lock.notify_all()
            self._lock.wait_for(lambda: self.peak >= task.params.get("meet", 0), timeout=10)
            after = str(task.params.get("after_ended", ""))
            self._lock.wait_for(lambda: all(k in self.ended for k in after.split(",") if k), timeout=10)
        if task.key in self.gates:
            self.gates[task.key].wait(timeout=10)
        time.sleep(task.params.get("sleep", 0.0))
        with self._lock:
            self._running -= 1
            self.ended.append(task.key)
            self._lock.notify_all()
        stop = task.params.get("stop", "completed")
        return TaskResult(task=task, ok=stop == "completed", stop=stop, reason="" if stop == "completed" else "scripted")


def t(key: str, **params) -> Task:
    return Task(key.split("-")[0], key=key, params=params)


def drive(*flows, driver: FlowDriver, runner: Runner | None = None, **queue_options) -> tuple[FlowDriver, Runner, dict]:
    runner = runner or Runner()
    summary = driver.run(WorkQueue(runner, **queue_options), *flows)
    return driver, runner, summary


def test_an_await_receives_the_task_result():
    driver = FlowDriver()

    async def flow():
        res = await driver.wait(t("a-1"))
        return res.stop

    _, runner, _ = drive(flow(), driver=driver)
    top = driver.calls["0"]
    assert (top.state, top.value, runner.launched) == ("returned", "completed", ["a-1"])


def test_gather_waits_for_all_and_answers_in_order():
    driver = FlowDriver()

    async def flow():
        results = await asyncio.gather(driver.wait(t("a-slow", sleep=0.2, meet=2)), driver.wait(t("a-fast", meet=2)))
        return [r.task.key for r in results]

    _, runner, _ = drive(flow(), driver=driver)
    assert driver.calls["0"].value == ["a-slow", "a-fast"]
    assert runner.peak == 2


def test_every_task_takes_a_number_and_one_that_only_waits_is_not_on_record():
    events: list[tuple[str, str]] = []
    driver = FlowDriver(on_flow_call=lambda event, call: events.append((event, call.id)))

    async def child():
        return (await driver.wait(t("b-1"))).task.key

    async def adder():
        driver.add(t("c-1"))

    async def flow():
        await asyncio.gather(driver.wait(t("a-1")), driver.wait(t("a-2")))
        await asyncio.create_task(adder())
        return await asyncio.gather(child(), driver.wait(t("a-3")))

    drive(flow(), driver=driver)
    assert list(driver.calls) == ["0", "0.1", "0.2", "0.3", "0.4", "0.5"] and driver.calls["0"].value[0] == "b-1"
    assert [c.id for c in driver.calls.values() if c.recorded] == ["0", "0.3"]
    assert [e for e in events if e[0] == "start"] == [("start", "0"), ("start", "0.3")]
    assert ("end", "0.1") in events and driver.calls["0"].frontier == ("b-1", "a-3")


def test_child_coroutines_in_tasks_are_flow_calls_running_concurrently():
    started: list[tuple[str, str]] = []
    driver = FlowDriver(on_flow_call=lambda event, call: started.append((event, call.id)))

    async def per_unit(u):
        a = await driver.wait(t(f"a-{u}", meet=2))
        b = await driver.wait(t(f"b-{u}"))
        return (a.stop, b.task.key)

    async def flow():
        return await asyncio.gather(*[per_unit(u) for u in ("x", "y")])

    _, runner, _ = drive(flow(), driver=driver)
    assert driver.calls["0"].value == [("completed", "b-x"), ("completed", "b-y")]
    assert runner.peak == 2
    assert list(driver.calls) == ["0", "0.1", "0.2"]
    child = driver.calls["0.1"]
    assert child.parent is driver.calls["0"] and child.function.endswith("per_unit")
    assert child.site is not None and child.site[0] == __file__
    assert [e for e in started if e[0] == "create"] == [("create", "0"), ("create", "0.1"), ("create", "0.2")]
    assert ("start", "0") in started and ("start", "0.1") not in started and ("end", "0") == started[-1]


def test_create_task_and_task_group_make_flow_calls_too():
    driver = FlowDriver()

    async def child(u):
        return (await driver.wait(t(f"a-{u}"))).task.key

    async def flow():
        first = asyncio.create_task(child("1"))
        async with asyncio.TaskGroup() as group:
            second = group.create_task(child("2"))
        return [await first, second.result()]

    drive(flow(), driver=driver)
    assert driver.calls["0"].value == ["a-1", "a-2"] and list(driver.calls) == ["0", "0.1", "0.2"]


def test_an_awaited_coroutine_stays_in_the_same_flow_call():
    driver = FlowDriver()

    async def helper(u):
        r = await driver.wait(t(f"a-{u}"))
        return r.task.key

    async def flow():
        first = await helper("1")
        second = await helper("2")
        return [first, second]

    drive(flow(), driver=driver)
    assert list(driver.calls) == ["0"] and driver.calls["0"].value == ["a-1", "a-2"]


def test_a_child_flow_call_created_in_an_awaited_helper_records_its_site():
    driver = FlowDriver()

    async def child():
        return await driver.wait(t("a-1"))

    async def helper():
        return await asyncio.create_task(child())

    async def flow():
        return await helper()

    drive(flow(), driver=driver)
    site = driver.calls["0.1"].site
    assert site is not None and site[1] == helper.__code__.co_firstlineno + 1


def test_an_error_from_on_flow_call_at_a_child_start_fails_the_child_before_it_runs():
    ran: list[str] = []

    def on_flow_call(event, call):
        if event == "create" and call.id == "0.2":
            raise LookupError("refused")

    driver = FlowDriver(on_flow_call=on_flow_call)

    async def child(u):
        ran.append(u)
        return await driver.wait(t(f"a-{u}"))

    async def flow():
        try:
            await asyncio.gather(child("1"), child("2"))
        except LookupError as exc:
            return f"caught {exc}"

    _, runner, _ = drive(flow(), driver=driver)
    assert driver.calls["0"].value == "caught refused"
    assert (driver.calls["0.2"].state, str(driver.calls["0.2"].error)) == ("raised", "refused")
    assert "2" not in ran and "a-2" not in runner.launched


def test_a_child_exception_raises_at_the_parent_await():
    driver = FlowDriver()

    async def child():
        await driver.wait(t("a-1"))
        raise ValueError("bad")

    async def flow():
        try:
            await asyncio.gather(child())
        except ValueError as exc:
            return f"caught {exc}"

    drive(flow(), driver=driver)
    assert driver.calls["0.1"].state == "raised" and driver.calls["0"].value == "caught bad"


def test_an_uncaught_exception_ends_the_flow_call_raised():
    driver = FlowDriver()

    async def flow():
        await driver.wait(t("a-1"))
        raise RuntimeError("boom")

    drive(flow(), driver=driver)
    top = driver.calls["0"]
    assert top.state == "raised" and isinstance(top.error, RuntimeError)


def test_gather_with_return_exceptions_gives_each_failure_by_position():
    driver = FlowDriver(answer=result_or_raise)

    async def flow():
        return await asyncio.gather(
            driver.wait(t("a-ok", sleep=0.1)),
            driver.wait(t("a-late", stop="error", after_ended="a-early")),
            driver.wait(t("a-early", stop="timeout")),
            return_exceptions=True,
        )

    _, runner, _ = drive(flow(), driver=driver)
    ok, late, early = driver.calls["0"].value
    assert isinstance(ok, TaskResult) and ok.ok
    assert isinstance(late, TaskFailed) and not isinstance(late, TaskDeferred)
    assert (late.key, late.stop, late.result.reason) == ("a-late", "error", "scripted")
    assert late.item is late.result.task
    assert isinstance(early, TaskFailed) and early.stop == "timeout"
    assert sorted(runner.launched) == ["a-early", "a-late", "a-ok"]


def test_a_deferred_task_raises_task_deferred_and_the_flow_may_await_a_task_of_a_shield_box():
    driver = FlowDriver(answer=result_or_raise)

    async def flow():
        try:
            await driver.wait(t("scan-1"))
        except TaskDeferred as exc:
            async with time_box(60, shield=True):
                report = await driver.wait(t("report-1"))
            return (exc.stop, report.stop)

    q = WorkQueue(Runner(), deadline_s=0.001)
    while not q.past_deadline():
        pass
    driver.run(q, flow())
    assert driver.calls["0"].value == ("deferred", "completed")


def test_past_the_grace_window_a_waiting_flow_call_gets_the_deferral_and_goes_on():
    driver = FlowDriver(answer=result_or_raise)

    async def child():
        return await driver.wait(t("scan-1"))

    async def flow():
        try:
            await asyncio.gather(child())
        except TaskDeferred as exc:  # its clean-up, before the flow call ends
            assert exc.result.cause is not None
            try:
                await driver.wait(t("scan-2"))
            except TaskDeferred as again:
                return exc.key, exc.result.cause.cause, again.stop

    q = WorkQueue(Runner(), deadline_s=0.001, grace_s=0.0)
    while not q.past_hard_stop():
        pass
    driver.run(q, flow())
    assert driver.calls["0"].value == ("scan-1", "deadline", "deferred")
    assert {c.id: c.state for c in driver.calls.values()} == {"0": "returned", "0.1": "raised"}
    assert driver.flow_errors() == []


def test_ids_are_the_same_in_every_run_whatever_order_the_tasks_finish_in():
    def run(reverse: bool) -> dict[str, str]:
        driver = FlowDriver()

        async def leaf(i):
            # In the reversed run, each leaf's task ends only after the next leaf's.
            after = f"a-{i + 1}" if reverse and i < 3 else ""
            return await driver.wait(t(f"a-{i}", after_ended=after))

        async def mid(i):
            await asyncio.gather(leaf(i), leaf(i + 1))
            return await asyncio.create_task(leaf(i + 10))

        async def flow():
            return await asyncio.gather(mid(1), mid(2))

        drive(flow(), driver=driver, max_concurrent=8)
        return {c.id: c.function.rsplit(".", 1)[-1] for c in driver.calls.values()}

    forward, backward = run(False), run(True)
    assert forward == backward
    assert sorted(forward) == ["0", "0.1", "0.1.1", "0.1.2", "0.1.3", "0.2", "0.2.1", "0.2.2", "0.2.3"]


def test_the_frontier_follows_what_each_flow_call_received():
    seen: dict[str, tuple[str, ...]] = {}
    driver = FlowDriver()

    def frontier() -> tuple[str, ...]:
        return driver.current.frontier if driver.current else ()

    async def child(u):
        seen[f"child {u} start"] = frontier()
        await driver.wait(t(f"b-{u}"))
        seen[f"child {u} end"] = frontier()

    async def flow():
        await asyncio.gather(driver.wait(t("a-1")), driver.wait(t("a-2")))
        seen["after gather"] = frontier()
        await asyncio.gather(child("x"), child("y"))
        seen["after children"] = frontier()
        await driver.wait(t("c-1"))
        await driver.wait(t("c-2"))
        seen["after two awaits"] = frontier()

    drive(flow(), driver=driver)
    # As a generator flow's: a batch gives the union, a child its last frontier, an await its key.
    assert seen == {
        "after gather": ("a-1", "a-2"),
        "child x start": ("a-1", "a-2"),
        "child y start": ("a-1", "a-2"),
        "child x end": ("b-x",),
        "child y end": ("b-y",),
        "after children": ("b-x", "b-y"),
        "after two awaits": ("c-2",),
    }


def test_a_done_key_is_answered_at_once_and_a_shared_key_runs_once():
    driver = FlowDriver()

    async def child():
        return await driver.wait(t("a-shared", sleep=0.1))

    async def flow():
        first = await asyncio.gather(child(), child())
        again = await driver.wait(t("a-shared"))
        return [r.task.key for r in [*first, again]]

    _, runner, _ = drive(flow(), driver=driver)
    assert runner.launched == ["a-shared"]
    assert driver.calls["0"].value == ["a-shared"] * 3 and "a-shared" in driver.done


def test_added_tasks_run_whether_or_not_they_are_awaited():
    driver = FlowDriver()

    async def flow():
        driver.add(t("side-1"))
        return await driver.wait(t("a-1"))

    _, runner, _ = drive(flow(), driver=driver)
    assert sorted(runner.launched) == ["a-1", "side-1"] and driver.calls["0"].state == "returned"


def test_waits_for_errors_are_raised_at_the_await():
    driver = FlowDriver()

    async def flow():
        try:
            await driver.wait(3)
        except TypeError as exc:
            return str(exc)

    drive(flow(), driver=driver)
    assert "not int" in driver.calls["0"].value


def test_a_typed_answer_and_item_come_from_the_callbacks():
    driver = FlowDriver(waits_for=lambda item: t(item), answer=lambda item, result: f"{item}:{result.stop}")

    async def flow():
        return await asyncio.gather(driver.wait("a-1"), driver.wait("a-2"))

    drive(flow(), driver=driver)
    assert driver.calls["0"].value == ["a-1:completed", "a-2:completed"]


def test_a_key_in_flight_outside_the_driver_raises_task_failed_duplicate_key():
    driver = FlowDriver(answer=result_or_raise)

    async def flow():
        try:
            await driver.wait(t("a-1"))
        except TaskFailed as exc:
            return exc.stop

    q = WorkQueue(Runner())
    q.add(t("a-1", sleep=0.2))
    driver.run(q, flow())
    assert driver.calls["0"].value == "duplicate_key" and driver.done["a-1"].stop == "completed"


def test_a_thousand_children_and_a_deep_nesting_use_no_recursion():
    driver = FlowDriver()

    async def leaf(i):
        return await driver.wait(t(f"a-{i}"))

    async def flow():
        return len(await asyncio.gather(*[leaf(i) for i in range(1000)]))

    _, runner, _ = drive(flow(), driver=driver, max_concurrent=32)
    assert driver.calls["0"].value == 1000 and len(runner.launched) == 1000
    assert len(driver.calls) == 1001

    async def nest(n):
        if n == 0:
            return 0
        return await asyncio.create_task(nest(n - 1)) + 1

    deep = FlowDriver()
    drive(nest(3000), driver=deep)
    assert deep.calls["0"].value == 3000


def test_a_flow_that_awaits_a_clock_raises_type_error_there():
    driver = FlowDriver()

    async def flow():
        try:
            await asyncio.sleep(0.05)
        except TypeError as exc:
            return str(exc), (await driver.wait(t("a-1"))).stop

    _, runner, _ = drive(flow(), driver=driver)
    message, stop = driver.calls["0"].value
    assert "needs a clock" in message and "time_box(seconds)" in message and "Python task" in message
    assert stop == "completed" and runner.launched == ["a-1"]


def test_a_flow_call_that_waits_for_what_nothing_answers_is_closed_at_once():
    driver = FlowDriver()
    never = asyncio.Event()

    async def flow():
        await never.wait()

    q = WorkQueue(Runner())  # no deadline: nothing else would end the run
    driver.run(q, flow())
    top = driver.calls["0"]
    assert top.state == "closed" and isinstance(top.error, RuntimeError)
    assert f"waits at {__file__}:{flow.__code__.co_firstlineno + 1}" in str(top.error)


def test_cancelling_a_flow_call_leaves_its_tasks_running():
    runner = Runner()
    runner.gates["a-slow"] = threading.Event()  # opened once flow call 0.1 is closed

    def on_flow_call(event, call):
        if event == "end" and call.id == "0.1":
            runner.gates["a-slow"].set()

    driver = FlowDriver(answer=result_or_raise, on_flow_call=on_flow_call)

    async def slow():
        await driver.wait(t("a-slow"))

    async def bad():
        await driver.wait(t("a-bad", stop="error"))

    async def flow():
        try:
            async with asyncio.TaskGroup() as group:
                group.create_task(slow())
                group.create_task(bad())
        except ExceptionGroup as group:
            return [type(e).__name__ for e in group.exceptions]

    drive(flow(), driver=driver, runner=runner)
    assert driver.calls["0"].value == ["TaskFailed"]
    assert (driver.calls["0.1"].state, driver.calls["0.2"].state) == ("closed", "raised")
    assert sorted(runner.ended) == ["a-bad", "a-slow"]


def test_a_time_box_holds_the_tasks_of_the_flow_calls_started_in_its_block():
    driver = FlowDriver(answer=result_or_raise)

    async def child():
        return (await driver.wait(t("a-1"))).task.time_boxes

    async def flow():
        async with time_box(600):
            return await asyncio.create_task(child())

    drive(flow(), driver=driver)
    [box] = driver.calls["0"].value
    assert box.name == "0#0" and box.deadline_s == 600 and driver.calls["0"].time_boxes == [box]
    assert driver.calls["0.1"].time_boxes == []  # entered by the code of its parent


def test_finish_closes_what_is_still_running():
    driver = FlowDriver()

    async def flow():
        await driver.wait(t("a-1"))

    async def main():
        with driver.driving():
            driver.start(flow())
            assert await driver.settle()
            assert [task.key for task in driver._outbox] == ["a-1"]
            await driver.finish()

    asyncio.run(main())
    assert driver.calls["0"].state == "closed" and not driver.alive()


def test_one_driver_per_event_loop():
    async def main():
        with FlowDriver().driving():
            with pytest.raises(RuntimeError, match="one event loop runs one run at a time"):
                with FlowDriver().driving():
                    pass

    asyncio.run(main())


def test_a_slow_step_is_logged(caplog):
    driver = FlowDriver(slow_step_s=0.01)

    async def flow():
        time.sleep(0.02)
        await driver.wait(t("a-1"))

    with caplog.at_level(logging.WARNING):
        drive(flow(), driver=driver)
    assert "heavy work belongs in a Python task" in caplog.text


def test_a_flow_is_a_coroutine():
    def generator():
        yield t("a-1")

    async def main():
        with FlowDriver().driving() as driver:
            with pytest.raises(TypeError, match="not function"):
                driver.start(lambda: None)  # type: ignore[arg-type]
            with pytest.raises(TypeError, match=r"`yield x` -> `await x`"):
                driver.start(generator())  # type: ignore[arg-type]

    asyncio.run(main())


# --- emitted rows ------------------------------------------------------------------------------


class Board:
    """In the queue's place, where no event loop runs: the tasks the driver gave it, by key,
    and the keys it cancelled."""

    #: The run's own time box and the end of its grace window, which the driver caps the boxes of
    #: flow code by: none, as in a run with no deadline.
    time_box = None
    hard_stop_at = None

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


def finished(driver: FlowDriver, board: Board, key: str, stop: str = "completed", *, emitted: int = 0) -> None:
    """The task of `key` finished with `stop`, having emitted `emitted` rows in all."""
    task = board.tasks.get(key) or t(key)
    driver._follow_up(TaskResult(task=task, ok=stop in ("completed", "skipped", "partial"), stop=stop), emitted)


def test_async_for_reads_the_rows_of_a_task_while_it_runs():
    """Each row reaches the flow code while its task still runs: the task emits the next row
    only once the flow code read the one before."""
    read = [threading.Event() for _ in range(3)]
    driver = driver_in(GivenRun(row_value=lambda key, number: f"{key}:{number}"))
    loops: list[asyncio.AbstractEventLoop] = []

    class Emitting(Runner):
        def run(self, task: Task) -> TaskResult:
            for number in range(3):  # as the queue's poll finds each row, on the queue's event loop
                loops[0].call_soon_threadsafe(driver._emitted, task.key)
                assert read[number].wait(10), f"row {number} did not reach the flow code"
            return super().run(task)

    async def flow():
        got = []
        async for row in driver.read(t("survey-1")):
            got.append(row)
            read[len(got) - 1].set()
        return got, (await driver.wait(t("survey-1"))).stop

    async def run() -> None:
        loops.append(asyncio.get_running_loop())
        queue = WorkQueue(Emitting())
        with driver.driving():
            queue.follow_up = lambda result: driver._follow_up(result, 3)
            driver.start(flow())
            driver.attach(queue)
            try:
                await queue.run_async()
            finally:
                await driver.finish()

    asyncio.run(run())
    assert driver.calls["0"].value == (["survey-1:0", "survey-1:1", "survey-1:2"], "completed")


def test_a_result_comes_after_every_row_it_counts():
    """Rows the poll did not find before the task ended come from the result's count, before
    the result."""
    seen: list[str] = []
    driver = FlowDriver(on_give=lambda result: seen.append(result.task.key))
    board = Board()

    async def flow():
        async for number in driver.read(t("survey-1")):
            seen.append(f"row {number}")
        seen.append("end")

    with driver.driving():
        driver.start(flow())
        driver.attach(board)
        driver.settle_here()
        driver._emitted("survey-1")
        finished(driver, board, "survey-1", emitted=3)
        driver.settle_here()
        driver.finish_here()
    assert seen == ["row 0", "row 1", "row 2", "survey-1", "end"]


def test_the_rows_of_a_skipped_task_come_right_before_its_result_in_the_order_of_replay():
    seen: list[str] = []
    driver = FlowDriver(replay={"b-1": 0, "a-1": 1}, on_give=lambda result: seen.append(result.task.key))
    board = Board()

    async def read(key: str) -> None:
        async for number in driver.read(t(key)):
            seen.append(f"{key} row {number}")

    async def flow():
        await asyncio.gather(read("a-1"), read("b-1"))

    with driver.driving():
        driver.start(flow())
        driver.attach(board)
        driver.settle_here()
        finished(driver, board, "a-1", "skipped", emitted=1)
        finished(driver, board, "b-1", "skipped", emitted=2)
        driver.settle_here()
        driver.finish_here()
    assert seen == ["b-1 row 0", "b-1 row 1", "b-1", "a-1 row 0", "a-1"]


def test_a_reader_gives_its_task_s_rows_and_questions_in_the_order_sent_and_reads_the_questions_while_open():
    """One reader gives the rows and the questions of its task in the order the task sent them,
    also those that only the result counts, and ends after the result. While it is open the
    task's questions are read: the run answers none with no value."""
    driver = FlowDriver()
    board = Board()
    unread: list[bool] = []

    async def flow():
        got = []
        async for item in driver.read(t("a-1")):
            got.append(f"question {item.number}" if isinstance(item, Ask) else item)
        return got

    with driver.driving():
        driver.start(flow())
        driver.attach(board)
        driver.settle_here()
        driver._emitted("a-1")
        unread.append(driver._asked("a-1"))
        driver.settle_here()
        driver._emitted("a-1")
        driver.settle_here()
        # Row 2 and question 1 came after row 1, in that order; the poll did not find them.
        driver._follow_up(TaskResult(task=board.tasks["a-1"], ok=True, stop="completed"), 3, [1, 3])
        driver.settle_here()
        driver.finish_here()
    assert driver.calls["0"].value == [0, "question 0", 1, 2, "question 1"]
    assert unread == [False] and driver._asks_given_of("a-1") == 2


def test_leaving_an_arrivals_of_the_task_by_async_with_cancels_a_cancel_unawaited_task_nothing_else_waits_for():
    """Flow code that stops reading a task's rows early, and gives the task up, reads them
    through an `Arrivals` with the task as a source and leaves it. The flow call that created the
    task goes on, and returns: closing the `Arrivals` is enough."""
    driver = FlowDriver()
    board = Board()

    async def flow():
        survey = Task("survey", key="survey-1", cancel_unawaited=True)
        driver.add(survey)
        async with driver.arrivals(survey) as arrived:
            async for _, number in arrived:
                assert board.cancels == []
                return number

    with driver.driving():
        driver.start(flow())
        driver.attach(board)
        driver.settle_here()
        driver._emitted("survey-1")
        driver.settle_here()
        assert board.cancels == ["survey-1"]
        driver.finish_here()
    assert (driver.calls["0"].state, driver.calls["0"].value) == ("returned", 0)


def test_closing_an_arrivals_of_the_task_cancels_nothing_while_another_flow_call_waits_for_it():
    driver = FlowDriver()
    board = Board()

    async def waiter():
        return (await driver.wait(t("survey-1"))).stop

    async def reader():
        async with driver.arrivals(t("survey-1")) as arrived:
            async for _, number in arrived:
                return number

    async def flow():
        driver.add(Task("survey", key="survey-1", cancel_unawaited=True))
        return await asyncio.gather(waiter(), reader())

    with driver.driving():
        driver.start(flow())
        driver.attach(board)
        driver.settle_here()
        driver._emitted("survey-1")
        driver.settle_here()
        finished(driver, board, "survey-1", emitted=2)
        driver.settle_here()
        driver.finish_here()
    assert board.cancels == [] and driver.calls["0"].value == ["completed", 0]
    [made] = driver._arrivals
    assert (made.state, made._taken) == ("closed", [ArrivalItem("survey-1", 0)])


@pytest.mark.parametrize("returns", [True, False])
def test_a_reader_left_by_a_break_closes_as_its_flow_call_ends_whose_end_alone_may_cancel(returns):
    """A break leaves the reader open, and it closes as its flow call ends, which cancels nothing by
    itself: a question of its task that comes then is unread. The end of the flow call that created
    the task cancels it when the flow call returned, for nothing waits for it; one that raised
    cancels nothing."""
    driver = FlowDriver()
    board = Board()
    made: list[Any] = []

    async def flow():
        survey = Task("survey", key="survey-1", cancel_unawaited=True)
        driver.add(survey)
        made.append(rows := driver.read(survey))
        async for _ in rows:
            break
        if not returns:
            raise RuntimeError("a bug of flow code")

    with driver.driving():
        driver.start(flow())
        driver.attach(board)
        driver.settle_here()
        driver._emitted("survey-1")
        driver.settle_here()
        assert made[0].state == "closed"
        assert driver._asked("survey-1")
        driver.finish_here()
    assert board.cancels == (["survey-1"] if returns else [])


def test_an_open_reader_is_a_wait_for_its_task_that_closing_an_arrivals_does_not_cancel():
    """A reader left by a `break` stays open while its flow call goes on: it still waits for its
    task, so closing an `Arrivals` with the task as a source cancels nothing, and the reader goes
    on from the row after the last it gave."""
    driver = FlowDriver()
    board = Board()

    async def flow():
        survey = Task("survey", key="survey-1", cancel_unawaited=True)
        driver.add(survey)
        rows = driver.read(survey)
        async for _ in rows:
            break
        async with driver.arrivals(survey):
            pass
        assert board.cancels == []
        return [number async for number in rows]

    with driver.driving():
        driver.start(flow())
        driver.attach(board)
        driver.settle_here()
        driver._emitted("survey-1")
        driver.settle_here()
        finished(driver, board, "survey-1", emitted=3)
        driver.settle_here()
        driver.finish_here()
    assert board.cancels == [] and driver.calls["0"].value == [1, 2]


def test_each_reader_reads_every_row_from_the_first():
    """A reader begun once the result was given gets each row at once, then the end; a row the
    poll finds after the result is not given."""
    driver = FlowDriver()
    board = Board()

    async def flow():
        first = [number async for number in driver.read(t("survey-1"))]
        await driver.wait(t("survey-1"))
        return first, [number async for number in driver.read(t("survey-1"))]

    with driver.driving():
        driver.start(flow())
        driver.attach(board)
        driver.settle_here()
        driver._emitted("survey-1")
        driver.settle_here()
        finished(driver, board, "survey-1", emitted=2)
        driver._emitted("survey-1")  # after the result: not a row of its life
        driver.settle_here()
        driver.finish_here()
    assert driver.calls["0"].value == ([0, 1], [0, 1])
    assert [(reader.taken, reader.state) for reader in driver._readers_of["survey-1"]] == [(2, "ended"), (2, "ended")]


def test_a_reader_is_read_in_the_flow_call_that_began_it():
    driver = FlowDriver()
    board = Board()

    async def read(rows):
        return [number async for number in rows]

    async def flow():
        rows = driver.read(t("survey-1"))
        with pytest.raises(RuntimeError, match="read in the flow call that began the async for"):
            await asyncio.create_task(read(rows))
        return await read(rows)

    with driver.driving():
        with pytest.raises(RuntimeError, match="in the code of an async flow"):
            driver.read(t("survey-1"))
        driver.start(flow())
        driver.attach(board)
        driver.settle_here()
        finished(driver, board, "survey-1", emitted=1)
        driver.settle_here()
        driver.finish_here()
    assert driver.calls["0"].value == [0]


def test_a_row_reaches_the_flow_call_that_reads_it():
    """A task created after a row is created from the task that emitted it, whether the row
    came while the flow call waited or at once."""
    driver = FlowDriver()
    board = Board()
    seen: list[tuple[tuple[str, ...], bool]] = []

    async def flow():
        await driver.wait(t("other-1"))
        rows = driver.read(t("survey-1"))
        async for _ in rows:
            call = driver.current
            assert call is not None
            seen.append((call.frontier, "survey-1" in driver.received(call)))
            await driver.wait(t("other-2"))

    with driver.driving():
        driver.start(flow())
        driver.attach(board)
        driver.settle_here()
        finished(driver, board, "other-1")
        driver.settle_here()
        driver._emitted("survey-1")
        driver.settle_here()  # row 0 while it waits for it
        driver._emitted("survey-1")
        driver.settle_here()  # row 1 while it waits for other-2
        finished(driver, board, "other-2")
        driver.settle_here()  # row 1 at once
        finished(driver, board, "survey-1", emitted=2)
        driver.settle_here()
        driver.finish_here()
    assert seen == [(("survey-1",), True), (("survey-1",), True)]


# --- the cause of a cancel ---------------------------------------------------------------------


def cancels_of(flow, *results: tuple[str, str]) -> list[tuple[str, str, str]]:
    """The cancels the driver records as `flow` runs and the tasks of `results` finish, in order,
    each with its stop: `(key, reason, cause)`."""
    cancels: list[tuple[str, str, str]] = []
    driver = FlowDriver(answer=result_or_raise)._in_run(GivenRun(on_cancel=lambda *cancel: cancels.append(cancel)))
    board = Board()
    with driver.driving():
        driver.start(flow(driver))
        driver.attach(board)
        driver.settle_here()
        for key, stop in results:
            finished(driver, board, key, stop)
            driver.settle_here()
        driver.finish_here()
    return cancels


@pytest.mark.parametrize("stop", ["deferred", "error", "partial"])
def test_a_cancel_that_a_result_a_resume_redoes_led_to_is_of_the_cause_redone(stop):
    """A deferred, failed or partial result reached the flow call that the group closed, through
    the group's close: a resume runs that task again, so the cancel of the closed flow call's task
    holds in its invocation only. A partial result is ok: here the flow code gives the group up on
    its placeholder."""

    async def flow(driver: FlowDriver):
        async def first():
            result = await driver.wait(Task("step", key="late"))
            if result.stop == "partial":
                raise RuntimeError("a placeholder")

        async def waits_wanted():
            wanted = Task("step", key="wanted", cancel_unawaited=True)
            driver.add(wanted)  # a task call: this flow call creates it
            await driver.wait(wanted)

        try:
            async with asyncio.TaskGroup() as group:
                group.create_task(first())
                group.create_task(waits_wanted())
        except* (TaskFailed, RuntimeError):
            pass

    assert cancels_of(flow, ("late", stop)) == [("wanted", "unawaited", "redone")]


def test_a_cancel_that_an_ok_result_led_to_is_flow_code_s_unless_the_task_runs_again_on_each_resume():
    """An ok result a resume skips, and keeps: a cancel flow code chose on it is `flow`. A task
    declared `on_resume="run_again"` runs again on each resume, so a cancel its ok result led to is
    `redone`."""

    def chooses(rerun: bool):
        async def flow(driver: FlowDriver):
            async def waits_wanted():
                wanted = Task("step", key="wanted", cancel_unawaited=True)
                driver.add(wanted)
                await driver.wait(wanted)

            other = asyncio.create_task(waits_wanted())
            await driver.wait(Task("step", key="done", on_resume="run_again" if rerun else "keep"))
            other.cancel()  # flow code closes the flow call that waits, after an ok result

        return flow

    assert cancels_of(chooses(False), ("done", "completed")) == [("wanted", "unawaited", "flow")]
    assert cancels_of(chooses(True), ("done", "completed")) == [("wanted", "unawaited", "redone")]


def test_a_cancel_that_a_cancel_of_the_cause_redone_led_to_is_of_that_cause_too():
    """The first group's close cancels `wanted` for the deferral; the second group awaits it, gets
    the cancel, and closes the flow call of `other`, whose cancel a resume does not keep either."""

    async def flow(driver: FlowDriver):
        async def waits(key: str, cancel_unawaited: bool = False):
            task = Task("step", key=key, cancel_unawaited=cancel_unawaited)
            if cancel_unawaited:
                driver.add(task)  # a task call: this flow call creates it
            await driver.wait(task)

        async def second():
            async with asyncio.TaskGroup() as group:
                group.create_task(waits("wanted"))
                group.create_task(waits("other", cancel_unawaited=True))

        try:
            async with asyncio.TaskGroup() as group:
                group.create_task(waits("late"))
                group.create_task(waits("wanted", cancel_unawaited=True))
        except* TaskFailed:
            pass
        try:
            await second()
        except* TaskFailed:
            pass

    assert cancels_of(flow, ("late", "deferred"), ("wanted", "cancelled")) == [
        ("wanted", "unawaited", "redone"),
        ("other", "unawaited", "redone"),
    ]


def test_leaving_an_arrivals_as_a_deferral_passes_is_a_cancel_of_the_cause_redone():
    async def leaves(driver: FlowDriver):
        survey = Task("step", key="survey", cancel_unawaited=True)
        driver.add(survey)
        async with driver.arrivals(survey):
            await driver.wait(Task("step", key="late"))  # TaskDeferred leaves the `async with`

    assert cancels_of(leaves, ("late", "deferred")) == [("survey", "unawaited", "redone")]


@pytest.mark.parametrize("stop", ["deferred", "error", "partial"])
def test_flow_code_s_cancel_after_a_result_a_resume_redoes_is_of_the_cause_redone(stop):
    """`Pending.cancel` follows the rule of every cancel: the flow call that cancels had received a
    result that a resume redoes, so the cancel holds in its invocation only."""

    async def cancels(driver: FlowDriver):
        survey = Task("step", key="survey")
        driver.add(survey)
        try:
            await driver.wait(Task("step", key="late"))
        except TaskFailed:
            pass
        driver.cancel("survey", "out of time")

    assert cancels_of(cancels, ("late", stop)) == [("survey", "out of time", "redone")]


def test_flow_code_s_cancel_after_ok_results_only_is_of_the_cause_flow():
    """The flow call received only an ok result, which a resume skips and keeps; another flow
    call's failure did not reach it. Its cancel holds in every later invocation."""

    async def cancels(driver: FlowDriver):
        survey = Task("step", key="survey")
        driver.add(survey)

        async def fails():
            try:
                await driver.wait(Task("step", key="late"))
            except TaskFailed:
                pass

        await asyncio.gather(fails(), driver.wait(Task("step", key="done")))  # the failure reaches this flow call
        driver.cancel("survey", "enough")

    async def apart(driver: FlowDriver):
        survey = Task("step", key="survey")
        driver.add(survey)
        other = asyncio.create_task(driver.wait(Task("step", key="late")))  # never awaited here
        await driver.wait(Task("step", key="done"))
        driver.cancel("survey", "enough")
        other.cancel()

    assert cancels_of(apart, ("late", "error"), ("done", "completed")) == [("survey", "enough", "flow")]
    assert cancels_of(cancels, ("late", "error"), ("done", "completed")) == [("survey", "enough", "redone")]


@pytest.mark.parametrize("returns", [True, False])
def test_a_flow_call_that_returns_cancels_the_cancel_unawaited_tasks_nothing_awaits(returns):
    """A flow call that returns lets go of the `cancel_unawaited` tasks it created, as one that is
    closed does: a task nothing awaits is cancelled. One that raises keeps them: they run on."""

    async def flow(driver: FlowDriver):
        async def creates():
            driver.add(Task("step", key="wanted", cancel_unawaited=True))
            await driver.wait(Task("step", key="done"))
            if not returns:
                raise RuntimeError("a bug of flow code")

        try:
            await asyncio.create_task(creates())
        except RuntimeError:
            pass

    expected = [("wanted", "unawaited", "flow")] if returns else []
    assert cancels_of(flow, ("done", "completed")) == expected
