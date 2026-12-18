"""Time boxes: a deadline over the tasks a block of flow code creates (`async with
time_box(seconds)`), and those of the flow calls started in it, beside the run's own deadline."""

import asyncio
import json
import threading
import time
from datetime import datetime
from types import SimpleNamespace

import pytest

from contraagent import Pipeline, Task, TaskDeferred, TaskResult, python_task, time_box
from contraagent._internal.dispatch import result_or_raise
from contraagent.config import PipelineConfig
from contraagent.engine import FlowDriver, WorkQueue
from contraagent.monitor import Monitor


class FakeTime:
    """The queue's and the flow driver's clock (`time.monotonic`), moved only by `spend`: a
    deadline is crossed by the work a test says took time, never by how loaded the machine
    is. `sleep` and `time` stay real."""

    def __init__(self) -> None:
        self.now = 1000.0
        self._lock = threading.Lock()

    def monotonic(self) -> float:
        with self._lock:
            return self.now

    def spend(self, seconds: float) -> None:
        with self._lock:
            self.now += seconds

    sleep = staticmethod(time.sleep)
    time = staticmethod(time.time)


@pytest.fixture
def clock(monkeypatch):
    import contraagent._internal.dispatch.flow as flow_module
    import contraagent._internal.dispatch.queue as queue_module

    fake = FakeTime()
    monkeypatch.setattr(queue_module, "time", fake)
    monkeypatch.setattr(flow_module, "time", fake)
    return fake


class Runner:
    """Runs a task by spending `params["sleep"]` on `clock`; records the keys it launched."""

    def __init__(self, clock: FakeTime) -> None:
        self.clock = clock
        self.launched: list[str] = []
        self._lock = threading.Lock()

    def config(self, task: Task) -> SimpleNamespace:
        return SimpleNamespace(max_concurrent=None)

    def run(self, task: Task) -> TaskResult:
        with self._lock:
            self.launched.append(task.key)
        self.clock.spend(task.params.get("sleep", 0.0))
        return TaskResult(task=task, ok=True, stop="completed")


def t(key: str, **params) -> Task:
    return Task(key.split("-")[0], key=key, params=params)


#: The driver `drive` runs the flows with: what `w` waits through.
drivers: list[FlowDriver] = []


def w(task: Task):
    """Wait for `task` in a flow that `drive` runs."""
    return drivers[-1].wait(task)


def drive(clock: FakeTime, *flows, wait_s: float = 0.0, **queue_options):
    """Run `flows` on a fresh queue, `wait_s` on `clock` after making it (past a short run deadline)."""
    deferred: list[dict] = []

    def on_event(event, task, **fields):
        if event == "deferred":
            deferred.append({"key": task.key, **fields, "cause": fields["cause"].to_dict()})

    runner = Runner(clock)
    driver = FlowDriver(answer=result_or_raise)
    drivers.append(driver)
    queue = WorkQueue(runner, max_concurrent=4, on_event=on_event, **queue_options)
    clock.spend(wait_s)
    driver.run(queue, *flows)
    return runner, driver, {d["key"]: d for d in deferred}


# --- the queue's rules, per box ---------------------------------------------------


def test_past_its_deadline_a_box_launches_only_its_finishing_kinds_and_the_tasks_outside_go_on(clock):
    seen: list[str] = []

    async def inner():
        await w(t("slow-1", sleep=0.3))  # runs past the box's deadline
        try:
            await w(t("work-1"))  # created past it: deferred
        except TaskDeferred as exc:
            seen.append(exc.key)
        await w(t("report-1"))  # a finishing kind: launches in the grace window
        return "inner"

    async def flow():
        async with time_box(0.1, grace_s=30, finishing_kinds=["report"]) as box:
            value = await inner()
        await w(t("publish-1"))  # outside the box: launches though its deadline has passed
        return value, box

    runner, driver, deferred = drive(clock, flow())
    assert runner.launched == ["slow-1", "report-1", "publish-1"]
    value, box = driver.calls["0"].value
    assert seen == ["work-1"] and value == "inner"
    assert deferred["work-1"]["cause"] == {"cause": "deadline", "time_box": "0#0"}
    assert "time box 0#0" in deferred["work-1"]["reason"]
    assert box.deadline_s == 0.1 and box.name == "0#0" and driver.calls["0"].time_boxes == [box]


def test_past_its_grace_window_a_box_launches_nothing_and_its_flow_receives_task_deferred(clock):
    async def inner():
        await w(t("slow-1", sleep=0.2))
        await w(t("report-1"))

    async def flow():
        try:
            async with time_box(0.05, grace_s=0.0, finishing_kinds=["report"]):
                await inner()
        except TaskDeferred as exc:
            await w(t("publish-1"))
            return exc.key

    runner, driver, deferred = drive(clock, flow())
    assert runner.launched == ["slow-1", "publish-1"]
    assert driver.calls["0"].value == "report-1"  # the deferral left the block; the code after it caught it
    assert deferred["report-1"]["cause"] == {"cause": "grace_window", "time_box": "0#0"}


def test_nested_boxes_the_earliest_deadline_stops_a_task_and_names_its_box(clock):
    async def innermost():
        await w(t("slow-1", sleep=0.3))
        await w(t("work-1"))  # past the outer box's deadline, inside the inner's

    async def outer():
        async with time_box(60):  # later than the box it is in: it takes that box's deadline
            await innermost()
        await w(t("work-2"))

    async def other():
        try:
            async with time_box(0.1):  # an inner box earlier than its outer one
                await t_gen("in-1")
        except TaskDeferred:
            pass
        await w(t("after-1"))  # in the outer box only: its deadline is a minute away

    async def flow():
        try:
            async with time_box(0.1):
                await asyncio.create_task(outer())  # a flow call started in the box is in it
        except TaskDeferred:
            pass
        async with time_box(60):
            await other()

    runner, driver, deferred = drive(clock, flow())
    assert deferred["work-1"]["cause"] == {"cause": "deadline", "time_box": "0#0"}  # the outer box, the earlier
    assert "work-2" not in runner.launched
    assert "in-2" in deferred and deferred["in-2"]["cause"]["time_box"] == "0#2"
    assert "after-1" in runner.launched
    [outer_box] = driver.calls["0"].time_boxes[:1]
    [inner_box] = driver.calls["0.1"].time_boxes
    assert inner_box.deadline_s == 60 and inner_box.name == "0.1#0"
    assert inner_box.deadline == outer_box.deadline and inner_box.deadline_at <= outer_box.deadline_at


async def t_gen(key):
    await w(t(key, sleep=0.25))
    await w(t(key.replace("-1", "-2")))


def test_in_a_box_s_endgame_a_task_that_cannot_finish_gives_its_slot_to_other_work(clock):
    async def inner():
        await w(Task("long", key="long-1", estimate_s=1000))

    async def boxed():
        try:
            async with time_box(5, slack_s=5):
                await inner()
        except TaskDeferred:
            pass

    async def flow(others: int):
        await asyncio.gather(boxed(), *[w(t(f"other-{i}")) for i in range(others)])
        await w(t("publish-1"))

    # Four other tasks take the four slots: the long one is deferred.
    runner, _, deferred = drive(clock, flow(4))
    assert sorted(runner.launched) == ["other-0", "other-1", "other-2", "other-3", "publish-1"]
    cause = deferred["long-1"]["cause"]
    assert cause["cause"] == "cannot_finish" and cause["time_box"] == "0.1#0" and cause["need_s"] == 1000
    # With a slot left over, it starts: a slot never idles while a task can start.
    runner, _, deferred = drive(clock, flow(3))
    assert "long-1" in runner.launched and deferred == {}


def test_the_run_s_own_deadline_is_unchanged_and_names_no_box(clock):
    async def flow():
        try:
            await w(t("scan-1"))
        except TaskDeferred:
            await w(t("report-1"))

    runner, _, deferred = drive(clock, flow(), wait_s=0.01, deadline_s=0.001, finishing_kinds=("report",))
    assert runner.launched == ["report-1"]
    assert deferred["scan-1"]["cause"] == {"cause": "deadline"}


def test_time_box_is_made_in_a_flow_and_takes_seconds_at_least_0(clock):
    with pytest.raises(RuntimeError, match="in the code of an async flow"):
        time_box(1)

    async def flow():
        with pytest.raises(ValueError, match="finite number at least 0"):
            time_box(-1)
        with pytest.raises(ValueError, match="not negative"):
            time_box(1, grace_s=-1)
        with pytest.raises(TypeError, match="not the string"):
            time_box(1, finishing_kinds="report")
        with pytest.raises(TypeError, match="takes no other argument"):
            time_box(grace_s=5)
        box = time_box(100)
        async with box:
            with pytest.raises(RuntimeError, match="entered already"):
                async with box:
                    pass
            await t_gen("a-1")
        return box

    _, driver, _ = drive(clock, flow())
    box = driver.calls["0"].value
    assert box.slack_s == 25 and box.grace_s == 900  # a quarter of its seconds, as the run's; the run's default grace


# --- a pipeline: the record, the monitor, resume --------------------------------------

slept: list[str] = []


#: The clock `slow` spends on: the test's `clock`.
spent: list["FakeTime"] = []


@python_task
def slow(unit: str) -> str:
    slept.append(unit)
    spent[-1].spend(0.3)  # past the box's 0.15 s
    return unit


@python_task
def late(unit: str) -> str:
    return unit


@python_task
def publish(unit: str) -> str:
    return unit


async def work(unit):
    await slow(unit)
    try:
        await late(unit)
    except TaskDeferred:
        return "cut"
    return "whole"


async def cycle(unit: str):
    async with time_box(0.15, grace_s=60, finishing_kinds=["publish"]):
        done = await work(unit)
    await publish(unit)
    return done


def rows(path):
    return [json.loads(line) for line in path.read_text().splitlines()]


def test_a_pipeline_records_the_box_and_a_resume_starts_its_clock_again(tmp_path, clock):
    slept.clear()
    spent[:] = [clock]
    pipeline = Pipeline(PipelineConfig({}), runs_dir=tmp_path / "runs", cwd=tmp_path, progress=lambda line: None)
    first = pipeline.run(cycle, run_id="c", unit="a")
    assert first.value == "cut"
    entered = [r for r in rows(first.run_dir / "flow_calls.jsonl") if r["event"] == "time_box"]
    assert [r["id"] for r in entered] == ["0"]
    box = entered[0]["time_box"]
    assert box["number"] == 0 and box["deadline_s"] == 0.15 and box["grace_s"] == 60 and box["finishing_kinds"] == ["publish"]
    assert datetime.fromisoformat(box["deadline"]).tzinfo is not None
    [deferral] = rows(first.run_dir / "deferred.jsonl")
    assert deferral["key"] == "python:late-a" and deferral["cause"] == {"cause": "deadline", "time_box": "0#0"}

    mon = Monitor(tmp_path / "runs")
    plan = mon.plan("c")
    [call] = [c for c in plan["flow_calls"] if c["id"] == "0"]
    assert [b["deadline_s"] for b in call["time_boxes"]] == [0.15]
    [node] = [n for n in plan["nodes"] if n["key"] == "python:late-a"]
    assert node["deferred_cause"]["time_box"] == "0#0"

    # Resumed under `deadline_from = "invocation"`, the box counts again from when this run
    # start enters it: `slow` is skipped at once, so `late` now starts before the deadline.
    second = pipeline.run(cycle, run_id="c", unit="a", resume=True)
    assert second.value == "whole" and slept == ["a"]


def test_the_time_box_example_cuts_the_writes_and_still_summarizes_and_publishes(tmp_path, clock):
    from contraagent.docs.examples.time_box.flow import cycle as topics_cycle
    from contraagent.testing import StubAgent

    def write(launch):
        clock.spend(0.25)  # each write takes a quarter second: a and b start before 0.4 s, c after
        return {"topic": launch.unit, "summary": "s"}

    agent = StubAgent({"write": write, "summarize": {"text": "t"}})
    pipeline = Pipeline(None, runs_dir=tmp_path / "runs", cwd=tmp_path, backends=agent.backends(), progress=lambda line: None)
    report = pipeline.run(topics_cycle, topics=["a", "b", "c", "d"], seconds=0.4)
    assert report.value == ["a", "b"]  # c was created past the deadline
    assert [launch.key for launch in agent.launches] == ["write-a", "write-b", "summarize"]
    assert report.results["python:publish"].ok
    [deferral] = rows(report.run_dir / "deferred.jsonl")
    assert deferral["key"] == "write-c" and deferral["cause"] == {"cause": "deadline", "time_box": "0#0"}
    assert report.ok and [r.task.key for r in report.deferred] == ["write-c"]  # the other topics wait: no failure


# --- a deferral in the run's report: not a failure -------------------------------


def test_a_deferral_the_flow_caught_leaves_the_run_ok(tmp_path, clock):
    spent[:] = [clock]
    report = Pipeline(PipelineConfig({}), runs_dir=tmp_path / "runs", cwd=tmp_path, progress=lambda line: None).run(cycle, unit="a")
    assert report.value == "cut" and report.ok and not report.failed and not report.flow_errors
    [deferred] = report.deferred
    assert deferred.task.key == "python:late-a" and deferred.stop == "deferred"
    assert deferred.cause is not None and deferred.cause.cause == "deadline" and "time box 0#0" in deferred.reason


async def uncaught(unit):
    await slow(unit)
    await late(unit)  # deferred: the flow does not catch TaskDeferred
    return "whole"


def test_a_deferral_the_flow_does_not_catch_ends_the_flow_and_the_run_is_not_ok(tmp_path, clock):
    spent[:] = [clock]

    async def flow(unit):
        async with time_box(0.15):
            return await uncaught(unit)

    report = Pipeline(PipelineConfig({}), runs_dir=tmp_path / "runs", cwd=tmp_path, progress=lambda line: None).run(flow, unit="a")
    assert not report.ok and report.value is None and not report.failed
    assert [r.task.key for r in report.deferred] == ["python:late-a"]
    [call] = report.flow_errors
    assert isinstance(call.error, TaskDeferred)


@python_task
def echo(text: str) -> str:
    return text


async def hands_on(unit):
    await slow(unit)
    return late(unit)  # not waited for: created past the deadline, deferred


def test_a_deferred_input_raises_task_deferred_and_its_reader_is_never_created(tmp_path, clock):
    spent[:] = [clock]
    raised = []

    async def flow(unit):
        async with time_box(0.15):
            late_call = await hands_on(unit)
        publish.options(after=[late_call])(unit)  # only ordered after it: it launches
        try:
            echo(unit, text=await late_call)  # outside the box; its input never comes
        except TaskDeferred as exc:
            raised.append(exc.key)

    report = Pipeline(PipelineConfig({}), runs_dir=tmp_path / "runs", cwd=tmp_path, progress=lambda line: None).run(flow, unit="a")
    assert report.ok and not report.failed
    assert raised == ["python:late-a"]
    assert [r.task.key for r in report.deferred] == ["python:late-a"] and "python:echo-a" not in report.results
    assert report.results["python:publish-a"].ok
    assert all(r["cause"]["cause"] != "dependency_deferred" for r in rows(report.run_dir / "deferred.jsonl"))


def test_contraagent_run_exits_0_when_its_tasks_were_deferred_and_the_flow_caught_it(tmp_path, capsys, monkeypatch):
    import sys

    from contraagent._internal.cli import main

    (tmp_path / "boxed.py").write_text(
        "import time\n"
        "from contraagent import TaskDeferred, python_task, time_box\n"
        # `slow` outlasts the box, which leaves `slow` 3 s to start on a slow machine.
        "@python_task\ndef slow(unit: str) -> str:\n    time.sleep(3.5)\n    return unit\n"
        "@python_task\ndef late(unit: str) -> str:\n    return unit\n"
        "async def work(unit):\n    await slow(unit)\n    try:\n        await late(unit)\n    except TaskDeferred:\n        return 'cut'\n"
        "async def flow(unit):\n    async with time_box(3.0):\n        return await work(unit)\n"
    )
    monkeypatch.chdir(tmp_path)
    monkeypatch.setattr(sys, "path", list(sys.path))
    try:
        assert main(["run", "boxed.py:flow", "--kwargs", '{"unit": "a"}']) == 0
    finally:
        sys.modules.pop("boxed", None)
    out = capsys.readouterr().out
    assert "1/2 tasks done, 1 deferred" in out and "python:late-a: deferred" in out
