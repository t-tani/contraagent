"""Call options (`AgentTask.options`, `PythonTask.options`) and cancellation: by default a task
runs to its end whatever happens to the flow call that created it; one called with
`.options(cancel_unawaited=True)` is cancelled (stop `cancelled`) once the flow call that created
it returned or was closed and no flow call waits for it. A call whose options give a key gives the
task the flow created under that key for the same call."""

import asyncio
import errno
import json
import os
import sys
import threading
import time

import pytest
from pydantic import BaseModel

import contraagent
from contraagent import ContraagentError, Pipeline, RunReport, TaskDeferred, TaskFailed, agent_task, python_task
from contraagent._internal.backends.process import stop_requested
from contraagent._internal.execution import journal as journal_module
from contraagent._internal.execution.journal import Journal
from contraagent._internal.routing.config import RUN_KEYS
from contraagent._internal.runs import emitted
from contraagent.backends import ClaudeBackend
from contraagent.config import Limits
from contraagent.monitor import Monitor
from contraagent.testing import RunSteps, StubAgent, fails
from fake_cli import write_fake_cli


class Answer(BaseModel):
    text: str


def answered(launch):
    return {"text": launch.unit}


probe = agent_task("probe", instructions="Answer the question.", output=Answer, table={"max_turns": 1, "timeout_s": 30})


def pipeline(tmp_path, agent, **kw) -> Pipeline:
    run = {key: kw.pop(key) for key in list(kw) if key in RUN_KEYS}
    return Pipeline({"run": run}, runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path, progress=lambda line: None, **kw)


def journal(report) -> list[dict]:
    return [json.loads(line) for line in (report.run_dir / "journal.jsonl").read_text().splitlines()]


@python_task
def gate(unit: str) -> None:
    raise RuntimeError(f"{unit} is closed")


@python_task
def first(unit: str) -> str:
    return unit


# --- options ---------------------------------------------------------------------------------


def test_options_returns_the_same_declaration_with_its_options(tmp_path):
    keyed = probe.options(key="first", priority=2).options(cancel_unawaited=True)
    assert type(keyed) is type(probe) and keyed is not probe
    assert keyed.kind == probe.kind and keyed.digest() == probe.digest() and probe.differences(keyed) == []
    again = keyed.options(priority=5)  # what is not given keeps its value
    assert again._options.key == "first"

    seen: list[tuple] = []

    def flow():
        for task, unit in ((probe, "a"), (keyed, "b"), (again.options(key="second"), "c")):
            pending = task(unit)
            seen.append((pending.key, pending._node.priority, pending._node.cancel_unawaited, pending._node.spec is probe))

    report = pipeline(tmp_path, StubAgent({"probe": answered})).run(flow)
    assert report.ok, report.failed
    assert seen == [("probe-a", 0.0, False, True), ("first", 2.0, True, True), ("second", 5.0, True, True)]


def test_the_graph_computes_the_digest_of_one_declaration_once(tmp_path, monkeypatch):
    calls: list[str] = []
    digest = type(probe).digest

    def counted(self):
        calls.append(self.kind)
        return digest(self)

    monkeypatch.setattr(type(probe), "digest", counted)

    def flow():
        probe("a")
        probe.options(key="k1")("b")
        probe.options(key="k2", priority=1)("c")

    report = pipeline(tmp_path, StubAgent({"probe": answered})).run(flow)
    assert report.ok, report.failed
    assert calls.count("probe") == 1


def test_an_option_not_given_keeps_its_value_and_none_clears_it(tmp_path):
    keyed = probe.options(key="x", credential="team", priority=2)
    kept = keyed.options(cancel_unawaited=True)  # key, credential and priority not given: kept
    cleared = kept.options(key=None, credential=None)
    assert kept._options.key == "x" and kept._options.credential == "team" and kept._options.priority == 2.0
    assert cleared._options.key is None and cleared._options.credential == "" and cleared._options.priority == 2.0

    keys: list[str] = []

    def flow():
        keys.append(kept.options(credential=None)("a").key)
        keys.append(cleared("a").key)

    report = pipeline(tmp_path, StubAgent({"probe": answered})).run(flow)
    assert report.ok, report.failed
    assert keys == ["x", "probe-a"]


def test_options_of_a_python_task_keep_its_parameter_types_and_take_no_credential():
    @python_task
    def tally(n: int) -> int:
        return n

    ranked = tally.options(priority=3)
    assert ranked._param_types is tally._param_types  # built once, at the declaration
    with pytest.raises(TypeError):
        ranked.options(credential="team")  # type: ignore[call-arg]


@pytest.mark.parametrize("word", ["key", "after", "priority", "credential", "cancel_unawaited"])
def test_a_call_option_given_to_the_call_names_options(word):
    with pytest.raises(TypeError, match=rf"{word}= is a call option.*probe\.options\({word}=\.\.\.\)"):
        probe("a", **{word: "x"})


@pytest.mark.parametrize(
    ("given", "says"),
    [
        ({"key": 3}, "probe.options(...): key must be a string or None, not 3"),
        ({"priority": "high"}, "probe.options(...): priority must be a finite number"),
        ({"after": "other"}, "probe.options(...): after takes a list of tasks"),
        ({"credential": " team"}, "probe.options(...): credential must name a [credentials.<name>]"),
        ({"cancel_unawaited": 1}, "probe.options(...): cancel_unawaited must be True or False"),
    ],
)
def test_options_are_checked_where_they_are_given(given, says):
    with pytest.raises(TypeError) as caught:
        probe.options(**given)
    assert says in str(caught.value)


# --- a key names one task ----------------------------------------------------------------------


def test_a_call_with_a_key_gives_the_task_of_its_key_again_for_the_same_call(tmp_path):
    """Two calls with one key and the same params, in one flow call and in another, give one
    task: one `Pending`, one launch and one journal row. Without a key, the second call of a flow
    call is `<kind>-<unit>~2`."""
    agent = StubAgent({"probe": answered})
    keyed = probe.options(key="order-1")
    seen: list = []

    async def again():
        return keyed("q")

    async def flow():
        first = keyed("q")
        second = keyed("q")
        third = await asyncio.create_task(again())
        plain = [probe("p"), probe("p")]
        seen.extend([first is second is third, first.key, [p.key for p in plain]])
        return (await first).text, (await third).text

    report = pipeline(tmp_path, agent).run(flow, run_id="r")
    assert report.value == ("q", "q") and seen == [True, "order-1", ["probe-p", "probe-p~2"]]
    assert [launch.key for launch in agent.launches].count("order-1") == 1
    assert [row["key"] for row in journal(report)].count("order-1") == 1


def test_a_call_with_a_key_raises_when_the_task_of_its_key_was_called_otherwise(tmp_path):
    raised: list[str] = []

    async def flow():
        keyed = probe.options(key="order-1")
        first = keyed("q")
        plain = probe("p")
        tries = (
            lambda: keyed("r"),
            lambda: keyed.options(priority=2)("q"),
            lambda: keyed.options(after=["x"])("q"),
            lambda: probe.options(key="probe-p")("p"),
        )
        for other in tries:
            try:
                other()
            except ValueError as exc:
                raised.append(str(exc))
        return (await first).text, (await plain).text

    report = pipeline(tmp_path, StubAgent({"probe": answered})).run(flow)
    assert report.value == ("q", "p")
    assert [message.split(" than ")[0] for message in raised] == [
        "task key 'order-1' is called again with other unit",
        "task key 'order-1' is called again with other priority",
        "task key 'order-1' is called again with other after",
        "task key 'probe-p' is called again with other key option",
    ]


def test_calls_with_a_key_give_one_task_across_a_resume(tmp_path):
    """The resume calls the key twice again: the task is skipped, launched by neither invocation
    again, and its journal holds the one attempt."""
    agent = StubAgent({"probe": answered})

    @python_task
    def tally(n: int, start: int = 0) -> int:
        return start + n

    async def flow():
        keyed = probe.options(key="order-1")
        counted = tally.options(key="tally")
        values = [(await keyed("q")).text, (await keyed("q")).text, await counted(2), await counted(2, start=0)]
        return values

    report = pipeline(tmp_path, agent).run(flow, run_id="r")
    assert report.value == ["q", "q", 2, 2]
    again = pipeline(tmp_path, agent).run(flow, run_id="r", resume=True)
    assert again.value == report.value and [launch.key for launch in agent.launches] == ["order-1"]
    assert [row["key"] for row in journal(again) if row.get("stop") != "skipped"] == ["order-1", "tally"]


def test_the_orders_example_launches_each_order_once_although_the_plan_gives_one_again(tmp_path):
    """The tasks topic's orders: the plan gives `order-1` twice; the flow calls its work each
    time, and the call with the key of an order gives the task of its key, so it launches once. The
    resume gives the plan's rows again and launches nothing."""
    from contraagent.docs.examples.orders import flow
    from contraagent.testing import writes

    first, second = {"id": "order-1", "part": "the parser"}, {"id": "order-2", "part": "the printer"}
    agent = StubAgent(
        {
            "plan": writes({"orders": 2}, emits=[first, second, first]),
            "work": lambda launch: {"summary": f"done: {launch.unit}"},
        }
    )
    report = pipeline(tmp_path, agent).run(flow.run_orders, "request-1", run_id="r")
    assert report.ok and report.value == {"order-1": "done: the parser", "order-2": "done: the printer"}
    assert sorted(launch.key for launch in agent.launches) == ["plan-request-1", "work-order-1", "work-order-2"]
    again = pipeline(tmp_path, agent).run(flow.run_orders, "request-1", run_id="r", resume=True)
    assert again.value == report.value and len(agent.launches) == 3


# --- cancellation ----------------------------------------------------------------------------


def closing_flow(task):
    """A flow whose TaskGroup closes the flow call that created `task` (held back by
    `after=` until the gate fails), and catches the failure."""

    async def asks(gated):
        return await task.options(after=[gated])("q")

    async def fails(gated):
        await gated

    async def flow():
        gated = gate("door")
        try:
            async with asyncio.TaskGroup() as group:
                group.create_task(asks(gated))
                group.create_task(fails(gated))
        except* TaskFailed:
            pass
        return "closed"

    return flow


def test_by_default_a_task_of_a_closed_flow_call_runs_to_its_end_and_is_journaled(tmp_path):
    agent = StubAgent({"probe": answered})
    report = pipeline(tmp_path, agent).run(closing_flow(probe))
    assert report.value == "closed"
    assert report.results["probe-q"].ok and [launch.unit for launch in agent.launches] == ["q"]
    assert [row["stop"] for row in journal(report) if row["key"] == "probe-q"] == ["completed"]
    assert report.cancelled == []
    calls = [json.loads(line) for line in (report.run_dir / "flow_calls.jsonl").read_text().splitlines()]
    assert any(row.get("state") == "closed" for row in calls)


def test_a_queued_cancel_unawaited_task_is_cancelled_and_never_launched(tmp_path):
    agent = StubAgent({"probe": answered})
    report = pipeline(tmp_path, agent).run(closing_flow(probe.options(cancel_unawaited=True)), run_id="r")
    assert report.value == "closed"
    assert agent.launches == []
    result = report.results["probe-q"]
    assert result.stop == "cancelled" and not result.ok and result.reason == "unawaited"
    assert report.cancelled == [result] and result not in report.failed
    [cancel] = [json.loads(line) for line in (report.run_dir / "cancels.jsonl").read_text().splitlines()]
    # The gate's failure closed the group: a resume runs the gate again, so the cancel is of cause `redone`.
    assert (cancel["key"], cancel["reason"], cancel["cause"]) == ("probe-q", "unawaited", "redone")
    [row] = [row for row in journal(report) if row["key"] == "probe-q"]
    assert row["stop"] == "cancelled" and not row["ok"]
    assert row["fingerprint"] == result.task.fingerprint and row["fingerprint_parts"] == result.task.fingerprint_parts
    assert row["fingerprint_parts"]  # journaled as any attempt is: a resume compares it part by part
    assert report.summary["by_stop"].get("cancelled") == 1
    monitor = Monitor(tmp_path / "runs")
    [node] = [n for n in monitor.plan("r")["nodes"] if n["key"] == "probe-q"]
    assert node["state"] == "cancelled"
    [run] = monitor.runs()
    assert run["tasks"]["cancelled"] == 1 and run["tasks"]["failed"] == 1  # the gate failed

    async def calm():  # the cancel held in its invocation only: the resume runs the task
        try:
            return (await probe.options(cancel_unawaited=True)("q")).text
        except TaskFailed as failed:
            return f"{failed.stop}: {failed.result.reason}"

    again = pipeline(tmp_path, agent).run(calm, run_id="r", resume=True)
    assert again.value == "q" and [launch.key for launch in agent.launches] == ["probe-q"]


def test_a_task_a_live_flow_call_waits_for_is_not_cancelled(tmp_path):
    shared = []

    async def maker(gated):
        shared.append(pending := probe.options(cancel_unawaited=True, after=[gated])("q"))
        await pending

    async def fails(gated):
        await gated

    async def watcher():
        while not shared:
            await asyncio.sleep(0)
        return await shared[0]

    async def flow():
        watching = asyncio.create_task(watcher())
        gated = gate("door")
        try:
            async with asyncio.TaskGroup() as group:
                group.create_task(maker(gated))
                group.create_task(fails(gated))
        except* TaskFailed:
            pass
        return (await watching).text

    agent = StubAgent({"probe": answered})
    report = pipeline(tmp_path, agent).run(flow)
    assert report.value == "q"
    assert report.results["probe-q"].stop == "completed" and report.cancelled == []


def test_a_flow_call_that_waits_only_later_finds_the_task_cancelled(tmp_path):
    """The rule counts the flow calls that wait, not those that hold the task's call: `watcher`
    has it and waits for another task first, one that starts only after the gate has failed,
    so nothing waits for `probe-q` when its creator is closed. It is cancelled, and the later
    wait raises `TaskFailed`."""
    shared = []

    async def maker(gated):
        shared.append(pending := probe.options(cancel_unawaited=True, after=[gated])("q"))
        await pending

    async def fails(gated):
        await gated

    async def watcher(gated):
        while not shared:
            await asyncio.sleep(0)
        await first.options(after=[gated])("other")
        try:
            return (await shared[0]).text
        except TaskFailed as failed:
            return f"failed: {failed.result.stop}"

    async def flow():
        gated = gate("door")
        watching = asyncio.create_task(watcher(gated))
        try:
            async with asyncio.TaskGroup() as group:
                group.create_task(maker(gated))
                group.create_task(fails(gated))
        except* TaskFailed:
            pass
        return await watching

    agent = StubAgent({"probe": answered})
    report = pipeline(tmp_path, agent).run(flow)
    assert report.value == "failed: cancelled" and agent.launches == []
    assert [result.task.key for result in report.cancelled] == ["probe-q"]


def test_a_running_python_task_runs_to_its_end_when_it_is_cancelled_and_the_flow_gets_the_cancel(tmp_path, monkeypatch):
    from contraagent.engine import WorkQueue

    started, release = threading.Event(), threading.Event()
    cancelled: list[str] = []

    @python_task
    def slow(unit: str) -> int:
        started.set()
        assert release.wait(30), "cancel was never asked"
        return 7

    @python_task
    def door(unit: str) -> None:
        assert started.wait(30)
        raise RuntimeError("closed")

    cancel = WorkQueue.cancel

    def cancel_then_release(self, key):
        done = cancel(self, key)
        cancelled.append(key)
        release.set()
        return done

    monkeypatch.setattr(WorkQueue, "cancel", cancel_then_release)

    async def runs():
        return await slow.options(cancel_unawaited=True)("s")

    async def fails():
        await door("d")

    async def flow():
        try:
            async with asyncio.TaskGroup() as group:
                group.create_task(runs())
                group.create_task(fails())
        except* TaskFailed:
            pass
        return "closed"

    report = pipeline(tmp_path, StubAgent()).run(flow)
    assert report.value == "closed" and cancelled == ["python:slow-s"]
    result = report.results["python:slow-s"]  # the cancel wins: the run gives the cancel, not the value
    assert (result.ok, result.stop, result.reason) == (False, "cancelled", "unawaited") and report.cancelled == [result]
    [row] = [row for row in journal(report) if row["key"] == "python:slow-s"]
    assert row["ok"] and row["stop"] == "completed"  # the attempt ran to its end, journaled as it ended


class Seen(BaseModel):
    id: str


@pytest.mark.parametrize("closes", [True, False], ids=["closed", "close_fails"])
def test_a_cancelled_python_task_reading_its_notices_ends_although_its_closed_row_cannot_be_written(tmp_path, monkeypatch, closes):
    """A running Python task that reads its notices runs to its end when it is cancelled: the run
    ends its life of notices, and its iteration ends, also when the `closed` row cannot be
    appended (a full disk), for the run knows the life ended."""
    from contraagent._internal.runs import notices

    refused: list[str] = []
    real = notices._append

    def full(log, row):
        if row.get("closed") is True:
            refused.append(str(log))
            raise OSError(errno.ENOSPC, "No space left on device")
        real(log, row)

    if not closes:
        monkeypatch.setattr(notices, "_append", full)

    @python_task(emits=Seen)
    def listens() -> int:
        contraagent.emit(Seen(id="first"))
        return sum(1 for _ in contraagent.notices())

    async def flow():
        pending = listens()
        async for _ in pending:
            assert pending.cancel("enough")
            break
        try:
            await pending
        except TaskFailed as failed:
            return failed.stop

    reports: list[RunReport] = []
    runner = threading.Thread(target=lambda: reports.append(pipeline(tmp_path, StubAgent()).run(flow, run_id="r")), daemon=True)
    runner.start()
    runner.join(30)
    assert not runner.is_alive(), "the cancelled Python task's reading of its notices never ended"
    assert reports[0].value == "cancelled" and bool(refused) is not closes


SLOW_CLAUDE = r"""
import os, pathlib, sys, time
if "--version" in sys.argv:
    print("2.1.296 (Claude Code)"); sys.exit(0)
pathlib.Path("notes").mkdir(exist_ok=True)
pathlib.Path("notes/q.md").write_text("half a thought\n")
pathlib.Path("started").write_text(str(os.getpid()))
time.sleep(600)
"""


@pytest.mark.skipif(sys.platform == "win32", reason="a fake coding agent is a #! script")
def test_a_running_cancel_unawaited_agent_task_has_its_launch_stopped_and_is_not_retried(tmp_path):
    bindir = tmp_path / "bin"
    write_fake_cli(bindir, "claude", SLOW_CLAUDE)
    work = tmp_path / "work"
    work.mkdir()
    marker = work / "started"
    thinker = agent_task(
        "think",
        instructions="Think it over.",
        output=Answer,
        changes=["notes/{unit}.md"],
        table={"max_turns": 1, "timeout_s": 120, "retries": 2},
    )

    @python_task
    def door(unit: str) -> None:
        deadline = time.monotonic() + 60
        while not marker.exists():  # the launch is running
            assert time.monotonic() < deadline, "the launch never started"
            time.sleep(0.02)
        raise RuntimeError("closed")

    async def thinks():
        return await thinker.options(cancel_unawaited=True)("q")

    async def fails():
        await door("d")

    async def flow():
        try:
            async with asyncio.TaskGroup() as group:
                group.create_task(thinks())
                group.create_task(fails())
        except* TaskFailed:
            pass
        return "closed"

    backend = ClaudeBackend(base_env={"PATH": f"{bindir}{os.pathsep}/usr/bin:/bin", "HOME": str(tmp_path)})
    t0 = time.monotonic()
    pipeline = Pipeline(None, runs_dir=tmp_path / "runs", backends={"claude": backend}, cwd=work, progress=lambda line: None)
    report = pipeline.run(flow)
    assert time.monotonic() - t0 < 60
    assert report.value == "closed"
    result = report.results["think-q"]
    assert result.stop == "cancelled" and report.cancelled == [result]
    rows = [row for row in journal(report) if row["key"] == "think-q"]
    assert len(rows) == 1 and rows[0]["stop"] == "cancelled"  # one attempt: not retried
    assert rows[0]["reason"] == "unawaited"  # the cancel's, not the runner's
    assert rows[0]["changes"]["removed"] == ["notes/q.md"] and not (work / "notes" / "q.md").exists()
    assert result.wall_s < Limits(timeout_s=120).timeout_s


def test_the_example_s_first_blocking_finding_cancels_the_probes_still_queued(tmp_path):
    """The tasks topic's example: one slot, so the security probe runs first; its blocking
    finding closes the other flow calls, and their probes are cancelled, never launched."""
    from contraagent.docs.examples.cancel import flow

    agent = StubAgent(
        {
            "probe-c1-security": {"blocking": True, "note": "the token is in the query string"},
            "probe": {"blocking": False, "note": "nothing found"},
        }
    )
    report = pipeline(tmp_path, agent, max_concurrent=1).run(flow.review, "c1", run_id="r")
    assert report.value == "blocked: the token is in the query string"
    assert [launch.key for launch in agent.launches] == ["probe-c1-security"]
    assert sorted(r.task.key for r in report.cancelled) == ["probe-c1-data", "probe-c1-license"]
    assert report.ok
    # Flow code chose the cancels on an ok finding: they hold, and a resume launches nothing again.
    assert {key: cause for key, _, cause in cancel_causes(report.run_dir)} == {"probe-c1-data": "flow", "probe-c1-license": "flow"}
    again = pipeline(tmp_path, agent, max_concurrent=1).run(flow.review, "c1", run_id="r", resume=True)
    assert again.value == report.value and len(agent.launches) == 1

    clear = pipeline(tmp_path / "clear", StubAgent({"probe": {"blocking": False, "note": "nothing found"}})).run(flow.review, "c2")
    assert clear.value == "clear" and clear.cancelled == []


def test_the_example_s_security_probe_cancels_the_others_with_its_reason_and_a_resume_keeps_them_cancelled(tmp_path):
    """The tasks topic's example of a cancel of flow code: one slot, so the security probe runs
    first; its blocking finding cancels the other probes, queued, with the reason, and a
    resume launches none of them."""
    from contraagent.docs.examples.cancel import flow

    agent = StubAgent(
        {
            "probe-c1-security": {"blocking": True, "note": "the token is in the query string"},
            "probe": {"blocking": False, "note": "nothing found"},
        }
    )
    report = pipeline(tmp_path, agent, max_concurrent=1).run(flow.review_security_first, "c1", run_id="r")
    assert report.value == "blocked: the token is in the query string"
    assert [launch.key for launch in agent.launches] == ["probe-c1-security"]
    reason = "the security probe blocks the change: the token is in the query string"
    assert {r.task.key: r.reason for r in report.cancelled} == {"probe-c1-data": reason, "probe-c1-license": reason}
    # The cancels are the flow's own decision: the run is ok, and its report counts them on their own.
    cancelled = ["probe-c1-data", "probe-c1-license"]
    assert report.ok and sorted(report.summary["cancelled"]) == cancelled and report.summary["ok"] == 1
    assert report.summary["by_stop"] == {"completed": 1, "cancelled": 2}
    assert {row["key"]: row["reason"] for row in journal(report) if row["stop"] == "cancelled"} == dict.fromkeys(cancelled, reason)
    # The finding that led to the cancels is ok, which a resume keeps: the cancels hold.
    assert {key: cause for key, _, cause in cancel_causes(report.run_dir)} == dict.fromkeys(cancelled, "flow")
    again = pipeline(tmp_path, agent, max_concurrent=1).run(flow.review_security_first, "c1", run_id="r", resume=True)
    assert again.value == report.value and len(agent.launches) == 1
    assert again.ok and sorted(again.summary["cancelled"]) == cancelled and again.summary["by_stop"] == {"skipped": 1, "cancelled": 2}


# --- a cancel of flow code, with a reason ------------------------------------------------------


def _waits(ready, timeout: float = 30.0) -> bool:
    deadline = time.monotonic() + timeout
    while not ready():
        if time.monotonic() > deadline:
            return False
        time.sleep(0.02)
    return True


def cancel_causes(run_dir) -> list[tuple[str, str, str]]:
    log = run_dir / "cancels.jsonl"
    return [(row["key"], row["reason"], row["cause"]) for row in map(json.loads, log.read_text().splitlines())]


def cancel_rows(run_dir) -> list[tuple[str, str]]:
    log = run_dir / "cancels.jsonl"
    return [(row["key"], row["reason"]) for row in map(json.loads, log.read_text().splitlines())] if log.exists() else []


async def reason_of(pending) -> str:
    """What flow code gets of a task it awaits: its output's text, or the cancel with its reason."""
    try:
        return (await pending).text
    except TaskFailed as failed:
        return f"{failed.stop}: {failed.result.reason}"


def test_a_cancel_is_recorded_before_the_queue_is_told_and_flow_code_gets_it_with_its_reason(tmp_path, monkeypatch):
    from contraagent.engine import WorkQueue

    run_dir = tmp_path / "runs" / "r"
    told: list[tuple[str, list[tuple[str, str]]]] = []
    cancel = WorkQueue.cancel

    def noted(self, key):
        told.append((key, cancel_rows(run_dir)))  # what the cancels log holds as the queue is told
        return cancel(self, key)

    monkeypatch.setattr(WorkQueue, "cancel", noted)

    async def flow():
        await first("ready")  # the queue runs
        pending = probe("q")
        return pending.cancel("the review found enough"), await reason_of(pending)

    agent = StubAgent({"probe": answered})
    report = pipeline(tmp_path, agent).run(flow, run_id="r")
    assert report.value == (True, "cancelled: the review found enough") and agent.launches == []
    assert told == [("probe-q", [("probe-q", "the review found enough")])]
    result = report.results["probe-q"]
    assert (result.stop, result.reason) == ("cancelled", "the review found enough") and report.cancelled == [result]
    [node] = [n for n in Monitor(tmp_path / "runs").plan("r")["nodes"] if n["key"] == "probe-q"]
    assert (node["state"], node["cancelled"]) == ("cancelled", "the review found enough")
    [row] = [row for row in journal(report) if row["key"] == "probe-q"]
    assert (row["stop"], row["reason"]) == ("cancelled", "the review found enough")  # the cancel's, not the queue's


def test_a_cancel_that_cannot_be_recorded_raises_and_changes_nothing(tmp_path, monkeypatch):
    from contraagent._internal.runs import files

    write_all = files.write_all

    def full(fd, data):  # the disk is full as the cancel's row is half written
        if b'"reason": "out of room"' not in data:
            return write_all(fd, data)
        write_all(fd, data[: len(data) // 2])
        raise OSError(errno.ENOSPC, "No space left on device")

    monkeypatch.setattr(files, "write_all", full)

    async def flow():
        await first("ready")
        pending = probe("q")
        try:
            pending.cancel("out of room")
        except OSError as exc:
            raised = exc.errno
        return raised, await reason_of(pending)

    report = pipeline(tmp_path, StubAgent({"probe": answered})).run(flow, run_id="r")
    assert report.value == (errno.ENOSPC, "q") and report.ok  # the task went on, and flow code got its output
    assert (tmp_path / "runs" / "r" / "cancels.jsonl").read_bytes() == b""  # the half row was taken back


def test_a_cancel_before_the_attach_of_a_task_the_resume_skips_is_late_and_records_nothing(tmp_path):
    """Flow code that cancels, in its first step, a task the first run finished: the resume skips
    the task as the queue is attached, so the cancel answers False, as a cancel after the result
    does, and flow code gets the output."""

    async def flow(cancel: bool):
        pending = probe("q")
        said = pending.cancel("cancelled before the attach") if cancel else None
        return said, await reason_of(pending)

    agent = StubAgent({"probe": answered})
    assert pipeline(tmp_path, agent).run(flow, False, run_id="r").value == (None, "q")
    again = pipeline(tmp_path, agent).run(flow, True, run_id="r", resume=True)
    assert again.value == (False, "q") and len(agent.launches) == 1
    assert cancel_rows(again.run_dir) == [] and again.results["probe-q"].stop == "skipped"


def test_a_cancel_after_the_result_came_is_late_and_changes_nothing(tmp_path):
    async def flow():
        pending = probe("q")
        value = await reason_of(pending)
        return value, pending.cancel("too late")

    report = pipeline(tmp_path, StubAgent({"probe": answered})).run(flow, run_id="r")
    assert report.value == ("q", False) and report.results["probe-q"].ok
    assert cancel_rows(report.run_dir) == []


def test_a_second_cancel_records_nothing_and_answers_as_the_first_in_every_invocation(tmp_path):
    """The first cancel ends the queued task at once; the second one still answers True, for the
    log records the cancel, and so does the same cancel on a resume."""

    async def flow():
        pending = probe("q")
        return pending.cancel("first"), pending.cancel("second"), await reason_of(pending)

    report = pipeline(tmp_path, StubAgent({"probe": answered})).run(flow, run_id="r")
    assert report.value == (True, True, "cancelled: first")
    assert cancel_rows(report.run_dir) == [("probe-q", "first")]
    again = pipeline(tmp_path, StubAgent({"probe": answered})).run(flow, run_id="r", resume=True)
    assert again.value == report.value and cancel_rows(again.run_dir) == [("probe-q", "first")]


def test_the_cancel_wins_over_an_attempt_that_ends_ok_as_it_comes(tmp_path):
    """A running Python task cannot be stopped: it ends ok after the cancel. Its attempt is
    journaled as it ended, and flow code gets the cancel, never its value: not by an await, and
    not by `Pending.output`, which raises as for any task that failed. The progress line of its
    end says what flow code gets, as the report does, and names how the attempt ended."""
    started, release = threading.Event(), threading.Event()

    @python_task
    def slow(unit: str) -> int:
        started.set()
        assert release.wait(30), "the cancel never came"
        return 7

    @python_task
    def door(unit: str) -> None:
        assert started.wait(30)

    async def flow():
        pending = slow("s")
        await door("d")  # the slow task runs
        said = pending.cancel("enough found")
        release.set()
        try:
            return said, await pending
        except TaskFailed as failed:
            with pytest.raises(ValueError, match="ended cancelled"):
                _ = pending.output
            return said, failed.stop, failed.result.reason

    lines: list[str] = []
    report = Pipeline(None, runs_dir=tmp_path / "runs", backends=StubAgent().backends(), cwd=tmp_path, progress=lines.append).run(
        flow, run_id="r"
    )
    assert report.value == (True, "cancelled", "enough found")
    [row] = [row for row in journal(report) if row["key"] == "python:slow-s"]
    assert row["ok"] and row["stop"] == "completed"
    [end] = [line for line in lines if line.startswith("[end] python:slow-s:")]
    assert end.startswith("[end] python:slow-s: cancelled in ") and end.endswith(", its attempt ended completed as the cancel came")
    assert report.results["python:slow-s"].stop == "cancelled"
    # The report counts what flow code got: the cancel, never the attempt's ok.
    assert report.summary["cancelled"] == ["python:slow-s"] and report.summary["ok"] == 1
    assert report.summary["by_stop"] == {"completed": 1, "cancelled": 1}
    assert report.summary["by_kind"]["slow"] == {**report.summary["by_kind"]["slow"], "n": 1, "ok": 0}


# --- what a resume does with a cancel ---------------------------------------------------------

late = agent_task("late", instructions="Answer late.", output=Answer, table={"max_turns": 1, "timeout_s": 30})


@python_task
def hold(unit: str, seconds: float) -> int:
    time.sleep(seconds)
    return len(unit)


def boxed(decides: bool):
    """A time box whose `asyncio.TaskGroup` closes the flow call that waits for a probe: the
    group's other flow call awaits `late`, which the box defers at its deadline, and lets the
    deferral pass. The probe is created in a shield box inside it and waits for a task outside
    it, so it is still queued as the group closes. Called with `cancel_unawaited=True`, the close cancels
    it (`decides` False); else flow code cancels it with a reason as it catches the deferral."""

    async def part(block):
        made: list = []

        async def waits_late():
            await hold("hold", 0.4)  # past the box's deadline
            await late("x")  # deferred by the box

        async def waits_probe():
            async with contraagent.time_box(60, shield=True):  # launches past the box's deadline
                made.append(pending := probe.options(cancel_unawaited=not decides, after=[block])("wanted"))
            return (await pending).text

        said = None
        try:
            async with asyncio.TaskGroup() as group:
                group.create_task(waits_late())
                got = group.create_task(waits_probe())
            said = got.result()
        except* TaskDeferred:
            if decides:
                made[0].cancel("out of time")
            said = "out of time"
        except* TaskFailed:
            said = "cancelled"
        return said, made[0]

    async def flow(deadline_s: float):
        block = hold("block", 1.0)
        async with contraagent.time_box(deadline_s):
            said, wanted = await part(block)
        return said, await reason_of(wanted)

    return flow


def test_a_task_cancelled_as_its_time_box_closed_runs_again_on_a_resume_whose_box_has_time(tmp_path):
    agent = StubAgent({"probe": answered, "late": answered})
    flow = boxed(decides=False)
    report = pipeline(tmp_path, agent).run(flow, 0.2, run_id="r")
    assert report.value == ("out of time", "cancelled: unawaited") and report.ok
    assert [launch.key for launch in agent.launches] == []
    [cancel] = [json.loads(line) for line in (report.run_dir / "cancels.jsonl").read_text().splitlines()]
    assert (cancel["key"], cancel["reason"], cancel["cause"]) == ("probe-wanted", "unawaited", "redone")
    [node] = [n for n in Monitor(tmp_path / "runs").plan("r")["nodes"] if n["key"] == "probe-wanted"]
    assert (node["state"], node["cancelled"], node["cancelled_cause"]) == ("cancelled", "unawaited", "redone")

    again = pipeline(tmp_path, agent).run(flow, 60, run_id="r", resume=True)
    assert again.value == ("wanted", "wanted") and again.ok and again.cancelled == []
    assert sorted(launch.key for launch in agent.launches) == ["late-x", "probe-wanted"]
    assert cancel_rows(again.run_dir) == [("probe-wanted", "unawaited")]  # the log keeps the row
    [node] = [n for n in Monitor(tmp_path / "runs").plan("r")["nodes"] if n["key"] == "probe-wanted"]
    assert node["state"] == "done" and "cancelled" not in node and "cancelled_cause" not in node


def test_flow_code_s_cancel_after_its_time_box_deferred_a_task_runs_again_on_a_resume(tmp_path):
    """Flow code cancels the probe with a reason as it catches the deferral: the deferral reached its
    flow call, so the cancel holds in its invocation only (cause `redone`), as the close of the
    group's flow call would. The resume, whose box has time, runs the probe again."""
    agent = StubAgent({"probe": answered, "late": answered})
    flow = boxed(decides=True)
    report = pipeline(tmp_path, agent).run(flow, 0.2, run_id="r")
    assert report.value == ("out of time", "cancelled: out of time")
    [cancel] = [json.loads(line) for line in (report.run_dir / "cancels.jsonl").read_text().splitlines()]
    assert (cancel["key"], cancel["reason"], cancel["cause"]) == ("probe-wanted", "out of time", "redone")
    [node] = [n for n in Monitor(tmp_path / "runs").plan("r")["nodes"] if n["key"] == "probe-wanted"]
    assert (node["state"], node["cancelled"], node["cancelled_cause"]) == ("cancelled", "out of time", "redone")

    again = pipeline(tmp_path, agent).run(flow, 60, run_id="r", resume=True)
    assert again.value == ("wanted", "wanted") and again.ok and again.cancelled == []
    assert sorted(launch.key for launch in agent.launches) == ["late-x", "probe-wanted"]


def test_flow_code_s_cancel_after_a_failure_runs_again_on_a_resume(tmp_path):
    """One task at a time: `first` fails, after its retry too, and flow code that caught the failure
    cancels `second`, still queued. The failure is work a resume redoes, so the cancel holds in its
    invocation only: its run step is not kept, and the resume, in which `first` ends ok, runs
    `second` too."""
    fixed: list[bool] = []

    def first_fails_until_fixed(launch):
        return {"text": launch.unit} if fixed else fails(reason="stub: not yet")

    async def flow():
        first, second = probe("first"), probe("second")
        try:
            await first
        except TaskFailed:
            second.cancel("the first probe failed")
        return await reason_of(second)

    agent = StubAgent({"probe-first": first_fails_until_fixed, "probe": answered})
    with RunSteps() as noted:
        report = pipeline(tmp_path, agent, max_concurrent=1).run(flow, run_id="r")
    assert report.value == "cancelled: the first probe failed"
    assert {launch.key for launch in agent.launches} == {"probe-first"}
    assert cancel_causes(report.run_dir) == [("probe-second", "the first probe failed", "redone")]
    [step] = [s for s in noted.steps if s.step == "cancel"]
    assert (step.key, step.recorded, step.kept) == ("probe-second", True, False)

    fixed.append(True)
    tried = len(agent.launches)
    again = pipeline(tmp_path, agent, max_concurrent=1).run(flow, run_id="r", resume=True)
    assert again.ok and again.value == "second" and again.cancelled == []
    assert [launch.key for launch in agent.launches[tried:]] == ["probe-first", "probe-second"]


def test_flow_code_s_cancel_after_ok_results_only_holds_in_every_later_invocation(tmp_path):
    """No result that a resume redoes reached the flow call that cancels: the cancel is kept (cause
    `flow`), and a resume gives flow code the same cancel and launches nothing again."""

    async def flow():
        first, second = probe("first"), probe("second")
        await first
        second.cancel("the first probe is enough")
        return await reason_of(second)

    agent = StubAgent({"probe": answered})
    with RunSteps() as noted:
        report = pipeline(tmp_path, agent, max_concurrent=1).run(flow, run_id="r")
        again = pipeline(tmp_path, agent, max_concurrent=1).run(flow, run_id="r", resume=True)
    assert report.value == again.value == "cancelled: the first probe is enough"
    assert [launch.key for launch in agent.launches] == ["probe-first"]
    assert cancel_causes(report.run_dir) == [("probe-second", "the first probe is enough", "flow")]
    assert [(s.recorded, s.kept) for s in noted.steps if s.step == "cancel"] == [(True, True), (True, True)]


def test_a_cancel_unawaited_task_of_a_flow_call_that_returns_is_cancelled(tmp_path):
    """A flow call that returns lets go of the tasks it created with `.options(cancel_unawaited=True)`,
    as one that is closed does: a task that nothing awaits is cancelled, never launched, and the
    cancel holds in every later invocation, for no result that a resume redoes reached the flow
    call. A flow call that raises keeps its tasks: they run to their end."""

    async def creates(block, raises: bool) -> None:
        probe.options(cancel_unawaited=True, after=[block])("raises" if raises else "returns")
        if raises:
            raise RuntimeError("a bug of flow code")

    async def flow():
        block = hold("block", 0.3)
        await asyncio.create_task(creates(block, False))
        try:
            await asyncio.create_task(creates(block, True))
        except RuntimeError:
            pass
        await block
        return "done"

    agent = StubAgent({"probe": answered})
    report = pipeline(tmp_path, agent).run(flow, run_id="r")
    assert report.value == "done"
    assert [launch.key for launch in agent.launches] == ["probe-raises"] and report.results["probe-raises"].ok
    assert report.results["probe-returns"].stop == "cancelled"
    assert cancel_causes(report.run_dir) == [("probe-returns", "unawaited", "flow")]

    again = pipeline(tmp_path, agent).run(flow, run_id="r", resume=True)
    assert again.value == "done" and len(agent.launches) == 1
    assert again.results["probe-returns"].stop == "cancelled"


def test_a_task_cancelled_as_a_failed_sibling_closed_its_group_runs_again_on_a_resume(tmp_path):
    """One task at a time: `first` fails in the first invocation, after its retry too, its flow call
    raises, and the group closes the other flow call, whose cancel_unawaited `second` is still queued:
    it is cancelled, never launched, of cause `redone`, for a resume runs the failed task again. On
    the resume `first` ends ok, `second` runs, and flow code gets both values."""
    fixed: list[bool] = []

    def first_fails_until_fixed(launch):
        return {"text": launch.unit} if fixed else fails(reason="stub: not yet")

    async def flow():
        got: dict[str, str] = {}

        async def take(unit: str, cancel_unawaited: bool):
            got[unit] = (await probe.options(cancel_unawaited=cancel_unawaited)(unit)).text

        try:
            async with asyncio.TaskGroup() as group:
                group.create_task(take("first", False))
                group.create_task(take("second", True))
        except* TaskFailed:
            pass
        return got

    agent = StubAgent({"probe-first": first_fails_until_fixed, "probe": answered})
    report = pipeline(tmp_path, agent, max_concurrent=1).run(flow, run_id="r")
    assert report.value == {} and {launch.key for launch in agent.launches} == {"probe-first"}
    assert report.results["probe-second"].stop == "cancelled"
    assert cancel_causes(report.run_dir) == [("probe-second", "unawaited", "redone")]
    fixed.append(True)
    tried = len(agent.launches)
    again = pipeline(tmp_path, agent, max_concurrent=1).run(flow, run_id="r", resume=True)
    assert again.ok and again.value == {"first": "first", "second": "second"}
    assert [launch.key for launch in agent.launches[tried:]] == ["probe-first", "probe-second"]


def test_a_flow_that_lets_the_cancel_of_a_task_it_awaits_pass_fails_the_run(tmp_path):
    async def flow():
        pending = probe("q")
        pending.cancel("not needed")
        return await pending

    report = pipeline(tmp_path, StubAgent({"probe": answered})).run(flow)
    assert not report.ok and not report.failed and [r.task.key for r in report.cancelled] == ["probe-q"]
    [call] = report.flow_errors
    assert isinstance(call.error, TaskFailed) and call.error.stop == "cancelled"


def test_the_run_command_counts_cancels_on_their_own(tmp_path, capsys, monkeypatch):
    from contraagent._internal.cli import main

    (tmp_path / "race.py").write_text(
        "from contraagent import python_task\n"
        "@python_task\ndef answer(unit: str) -> str:\n    return unit\n"
        "async def flow():\n"
        "    loser = answer('b')\n"
        "    loser.cancel('a answered first')\n"
        "    return await answer('a')\n"
    )
    monkeypatch.chdir(tmp_path)
    monkeypatch.setattr(sys, "path", list(sys.path))
    try:
        assert main(["run", "race.py:flow"]) == 0
    finally:
        sys.modules.pop("race", None)
    out = capsys.readouterr().out
    assert "✓ 1/2 tasks done, 1 cancelled in" in out and "  python:answer-b: cancelled a answered first" in out


def test_flow_code_gets_the_cancel_only_after_the_task_stopped(tmp_path):
    started = threading.Event()
    stopped: list[str] = []

    def runs_until_stopped(launch):
        started.set()
        assert _waits(stop_requested), "the launch was never stopped"
        stopped.append(launch.unit)
        return fails(reason="stub: stopped")

    @python_task
    def door(unit: str) -> None:
        assert started.wait(30)

    async def flow():
        pending = probe("q")
        await door("d")  # the agent task runs
        pending.cancel("no longer needed")
        reason = await reason_of(pending)
        return list(stopped), reason

    report = pipeline(tmp_path, StubAgent({"probe": runs_until_stopped})).run(flow, run_id="r")
    assert report.value == (["q"], "cancelled: no longer needed")
    [row] = [row for row in journal(report) if row["key"] == "probe-q"]
    assert row["stop"] == "cancelled"  # the runner's end of the stopped attempt


def test_a_resume_never_starts_a_cancelled_task_and_gives_the_recorded_reason(tmp_path):
    async def flow(cancel: bool):
        pending = probe("q")
        if cancel:
            pending.cancel("the first run had enough")
        return await reason_of(pending)

    agent = StubAgent({"probe": answered})
    first_run = pipeline(tmp_path, agent).run(flow, True, run_id="r")
    assert first_run.value == "cancelled: the first run had enough"
    again = pipeline(tmp_path, agent).run(flow, False, run_id="r", resume=True)
    assert again.value == "cancelled: the first run had enough" and agent.launches == []
    assert again.results["probe-q"].reason == "the first run had enough"
    assert cancel_rows(again.run_dir) == [("probe-q", "the first run had enough")]


def test_what_the_end_of_a_run_stops_is_no_cancel_and_a_resume_runs_it_again(tmp_path):
    """An interrupt leaves the queue; the run's end closes the flow calls, and the cancel_unawaited
    task no flow call waits for any more is not cancelled: the run records nothing."""
    breaks = [True]

    @python_task
    def boom(unit: str) -> str:
        if breaks[0]:
            raise KeyboardInterrupt  # leaves the queue, as an interrupt does
        return unit

    async def flow():
        gated = boom("x")
        return (await probe.options(cancel_unawaited=True, after=[gated])("q")).text

    agent = StubAgent({"probe": answered})
    with pytest.raises(KeyboardInterrupt):
        pipeline(tmp_path, agent).run(flow, run_id="r")
    assert cancel_rows(tmp_path / "runs" / "r") == [] and agent.launches == []
    breaks[0] = False
    again = pipeline(tmp_path, agent).run(flow, run_id="r", resume=True)
    assert again.value == "q" and [launch.unit for launch in agent.launches] == ["q"]


def test_notices_sent_to_a_cancelled_task_are_refused_ended(tmp_path):
    async def flow():
        await first("ready")
        pending = probe("q")
        held = pending.notify("look at the tests first")  # held: the task has not started
        pending.cancel("not needed")
        later = pending.notify("and at the docs")
        return await held, await later, await reason_of(pending)

    report = pipeline(tmp_path, StubAgent({"probe": answered})).run(flow, run_id="r")
    assert report.value == ("ended", "ended", "cancelled: not needed")


# --- the attempt of a cancelled task that the end of the run cut --------------------------------


class Row(BaseModel):
    i: int


def journal_text(run_dir) -> str:
    log = run_dir / "journal.jsonl"
    return log.read_text() if log.exists() else ""


def cut_survey(started: list[str]):
    """A Python task that emits two rows, then reads its notices until its cancel closes them, and
    then ends the run as an interrupt does, while it still runs: its attempt leaves no row."""

    @python_task(emits=Row)
    def survey(unit: str) -> int:
        started.append(unit)
        contraagent.emit(Row(i=0))
        contraagent.emit(Row(i=1))
        for _ in contraagent.notices():
            pass
        raise KeyboardInterrupt

    return survey


def survey_flow(survey):
    async def flow():
        pending = survey("s")
        seen = []
        async for row in pending:
            seen.append(row.i)
            if len(seen) == 2:
                pending.cancel("two are enough")
        try:
            await pending
        except TaskFailed as failed:
            return seen, failed.result.reason
        return seen, "not cancelled"

    return flow


def test_a_resume_records_the_cut_attempt_of_a_cancelled_task_and_gives_its_rows_then_the_cancel(tmp_path):
    """The end of the run cuts the attempt of a task after its cancel: the resume records the attempt
    as the cancel, naming the life its rows went to, closes that life, and gives the rows, then the
    cancel, without starting the task again."""
    started: list[str] = []
    flow = survey_flow(cut_survey(started))
    with pytest.raises(KeyboardInterrupt):
        pipeline(tmp_path, StubAgent({})).run(flow, run_id="r")
    run_dir = tmp_path / "runs" / "r"
    [(key, _)] = cancel_rows(run_dir)
    assert started == ["s"] and key not in journal_text(run_dir)
    again = pipeline(tmp_path, StubAgent({})).run(flow, run_id="r", resume=True)
    assert again.value == ([0, 1], "two are enough") and started == ["s"]
    [row] = [row for row in journal(again) if row["key"] == key]
    assert (row["stop"], row["ok"], row["reason"], row["life"]) == ("cancelled", False, "two are enough", 0)
    assert emitted.EmittedLog(emitted.path_of(run_dir, key)).count_of(0) == 2  # the life it ran in, closed
    assert not (run_dir / "inflight").exists() or not list((run_dir / "inflight").iterdir())
    assert {r.task.key: r.reason for r in again.cancelled} == {key: "two are enough"}


@pytest.mark.parametrize("fails", ["row", "close"])
def test_a_resume_that_cannot_record_the_cut_attempt_of_a_cancelled_task_starts_nothing(tmp_path, monkeypatch, fails):
    """The row of the cut attempt, or the close of its life, cannot be written: the resume stops with
    an error before it starts any task or runs flow code. The next resume records the attempt, and
    closes its life once."""
    started: list[str] = []
    flow = survey_flow(cut_survey(started))
    with pytest.raises(KeyboardInterrupt):
        pipeline(tmp_path, StubAgent({})).run(flow, run_id="r")
    run_dir = tmp_path / "runs" / "r"
    rows = journal_text(run_dir)
    ran: list[bool] = []

    async def counted():
        ran.append(True)
        return await flow()

    def full(*args, **kwargs):
        raise OSError(errno.ENOSPC, "No space left on device")

    with monkeypatch.context() as m:
        m.setattr(*((Journal, "append_row", full) if fails == "row" else (emitted.EmittedLog, "finish", full)))
        with pytest.raises(ContraagentError, match="cut attempt of the cancelled task.*No space left"):
            pipeline(tmp_path, StubAgent({})).run(counted, run_id="r", resume=True)
    assert ran == [] and started == ["s"] and journal_text(run_dir) == rows
    again = pipeline(tmp_path, StubAgent({})).run(flow, run_id="r", resume=True)
    assert again.value == ([0, 1], "two are enough") and started == ["s"]
    [(key, _)] = cancel_rows(run_dir)
    assert [row["stop"] for row in journal(again) if row["key"] == key] == ["cancelled"]
    ended = [row for row in map(json.loads, emitted.path_of(run_dir, key).read_text().splitlines()) if row.get("ended")]
    assert [(row["life"], row["count"]) for row in ended] == [(0, 2)]


def test_an_attempt_an_earlier_end_cut_before_the_cancel_is_not_recorded_as_the_cancel(tmp_path, monkeypatch):
    """The first run's end cuts an attempt of a task that no cancel came before. The second
    cancels the task as it is queued, and cannot write that row: the in-flight marker of the cut
    attempt stays, and the resume wrote it again without the process that ran it. So the third
    does not take that attempt for one the cancel came before: it cancels the task as it is
    queued, in the life of its own invocation, and gives no row of the cut attempt."""
    started: list[str] = []

    @python_task(emits=Row)
    def dies(unit: str) -> int:
        started.append(unit)
        contraagent.emit(Row(i=0))
        raise KeyboardInterrupt

    async def flow(cancel: bool):
        pending = dies("s")
        if cancel:
            pending.cancel("not needed")
        seen = [row.i async for row in pending]
        try:
            await pending
        except TaskFailed as failed:
            return seen, failed.result.reason
        return seen, "not cancelled"

    with pytest.raises(KeyboardInterrupt):
        pipeline(tmp_path, StubAgent({})).run(flow, False, run_id="r")
    run_dir = tmp_path / "runs" / "r"
    [marker] = (run_dir / "inflight").iterdir()
    key = json.loads(marker.read_text())["key"]
    real = journal_module.append_lines

    def refused(path, lines, **kwargs):
        if any(json.loads(line)["key"] == key for line in lines):
            raise OSError(errno.ENOSPC, "No space left on device")
        return real(path, lines, **kwargs)

    with monkeypatch.context() as m:
        m.setattr(journal_module, "append_lines", refused)
        with pytest.raises(ContraagentError):
            pipeline(tmp_path, StubAgent({})).run(flow, True, run_id="r", resume=True)
    assert "pid" not in json.loads(marker.read_text())
    again = pipeline(tmp_path, StubAgent({})).run(flow, True, run_id="r", resume=True)
    assert again.value == ([], "not needed") and started == ["s"]
    [row] = [row for row in journal(again) if row["key"] == key]
    # The row names the life of the third invocation, not the life 0 the cut attempt ran in, and
    # no life of the emitted rows log began after that one.
    assert (row["stop"], row["life"]) == ("cancelled", 2)
    assert emitted.current_life(emitted.path_of(run_dir, key)) == 0
