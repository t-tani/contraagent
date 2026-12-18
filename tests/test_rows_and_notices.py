"""A run's flow and its running tasks, joined as `lean/Contraagent/Pipeline/Pipeline.lean` says:
the rows a task emits reach flow code while the task runs (`Pending.emitted()`), flow code
sends a running task notices (`Pending.notify`), a Python task emits rows and reads its notices
(`contraagent.emit`, `contraagent.notices`), and a resume, or a run that resumes from another,
gives the flow the rows of a task it skips, in their order, before its result."""

from __future__ import annotations

import asyncio
import datetime as dt
import json
import os
import signal
import subprocess
import sys
import threading
import time
from pathlib import Path
from types import SimpleNamespace

import pytest
from pydantic import BaseModel, ConfigDict, RootModel

import contraagent
from contraagent import ConfigError, EmitRefused, NoCurrentRun, Pipeline, PipelineConfig, agent_task, python_task
from contraagent._internal.backends import notice_hooks, plugin_files
from contraagent._internal.backends.notice_hooks import notice as notice_hook
from contraagent._internal.backends.process import stop_requested
from contraagent._internal.contracts import calls, mcp_server
from contraagent._internal.dispatch import queue as queue_module
from contraagent._internal.dispatch.records import DeferralCause
from contraagent._internal.dispatch.task import Deferral, Task, TaskResult
from contraagent._internal.execution.run import Run
from contraagent._internal.platform import envvars, sharing
from contraagent._internal.runs import emitted, files, layout, notices
from contraagent.backends import Stop
from contraagent.testing import StubAgent, StubLaunch, fails, writes

BUDGET = {"max_turns": 5, "timeout_s": 60}


class Finding(BaseModel):
    id: str
    where: str = ""


class Report(BaseModel):
    count: int


class Verdict(BaseModel):
    real: bool


class Decision(BaseModel):
    approve: bool
    note: str = ""


survey = agent_task("survey", instructions="Survey.", output=Report, emits=Finding, **BUDGET)
verify = agent_task("verify", instructions="Verify.", output=Verdict, **BUDGET)


def emit_now(launch: StubLaunch, rows: list[Finding]) -> list[str]:
    """Emit `rows` now, through the emit tool of the launch's contraagent MCP server, as its
    coding agent does in the middle of its work; each answer's text."""
    table = plugin_files.mcp_servers(launch.launch.mcp_config)[mcp_server.SERVER]
    emitter = mcp_server.Emitter.from_env(table["env"])
    return [emitter.emit(row.model_dump(mode="json")).text for row in rows]


def pipeline(tmp_path: Path, agent: StubAgent, config: dict | None = None, lines: list[str] | None = None) -> Pipeline:
    progress = lines.append if lines is not None else (lambda line: None)
    return Pipeline(PipelineConfig(config or {}), runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path, progress=progress)


def journal(run_dir: Path) -> list[dict]:
    return files.read_rows(run_dir / layout.JOURNAL)


def wait_for(ready, timeout: float = 10.0) -> bool:
    deadline = time.monotonic() + timeout
    while not ready():
        if time.monotonic() > deadline:
            return False
        time.sleep(0.02)
    return True


# --- an agent task's rows reach the flow while it runs ------------------------------------------


def test_an_agent_task_s_rows_reach_the_flow_while_it_runs(tmp_path):
    verifying = threading.Event()
    waited: list[bool] = []

    def surveys(launch):
        emit_now(launch, [Finding(id="a", where="x"), Finding(id="b", where="y")])
        waited.append(verifying.wait(10))  # the flow's verify of a row starts while this task runs
        return writes(Report(count=2))

    def verifies(launch):
        verifying.set()
        return writes(Verdict(real=launch.unit == "a"))

    async def flow():
        s = survey("alpha")
        checks, kinds = [], set()
        async for finding in s.emitted():
            kinds.add(type(finding))
            checks.append(verify(finding.id))
        return [c.unit for c in checks], [(await c).real for c in checks], (await s).count, kinds

    report = pipeline(tmp_path, StubAgent({"survey": surveys, "verify": verifies})).run(flow, run_id="r")
    assert report.ok, report.failed
    assert report.value == (["a", "b"], [True, False], 2, {Finding}) and waited == [True]
    log = emitted.path_of(report.run_dir, "survey-alpha")
    assert emitted.count_of(log, 0) == 2 and emitted.current_life(log) == 0
    [row] = [r for r in journal(report.run_dir) if r["key"] == "survey-alpha"]
    assert row["emitted_life"] == 0 and row["notified"] is False


def test_leaving_async_with_early_cancels_a_cancel_unawaited_producer(tmp_path):
    stopped: list[bool] = []

    def surveys(launch):
        emit_now(launch, [Finding(id=name) for name in "abc"])
        stopped.append(wait_for(stop_requested))  # the run cancels it: its launch is asked to stop
        return fails(reason="stub: stopped")

    async def flow():
        s = survey.options(cancel_unawaited=True)("alpha")
        seen = []
        async with s.emitted() as rows:
            async for finding in rows:
                seen.append(finding.id)
                if len(seen) == 2:
                    break
        return seen

    report = pipeline(tmp_path, StubAgent({"survey": surveys})).run(flow, run_id="r")
    assert report.value == ["a", "b"] and stopped == [True]
    assert report.results["survey-alpha"].stop == "cancelled" and report.ok
    assert notices.read(notices.path_of(report.run_dir, "survey-alpha")).closed  # the cancel closed its notices
    assert emitted.count_of(emitted.path_of(report.run_dir, "survey-alpha"), 0) == 3


def test_the_rows_of_a_task_that_waits_for_its_retry_reach_the_flow_only_once_it_runs_again(tmp_path, monkeypatch):
    """The queue retries a task that failed on `api_error`: while the task waits for its retry it
    does not run, and its rows wait with it."""
    monkeypatch.setattr(queue_module, "POLL_S", 30.0)  # a pass of the queue comes only as a task ends or starts
    once = agent_task("once", instructions="Survey once.", output=Report, emits=Finding, retries=0, **BUDGET)
    lines: list[str] = []

    def started() -> int:
        return sum(1 for line in lines if line.startswith("[start] once-alpha"))

    async def flow():
        s = once("alpha")
        return [(finding.id, started()) async for finding in s.emitted()], (await s).count

    agent = StubAgent({"once": [fails(Stop.API_ERROR, emits=[Finding(id="a")]), writes(Report(count=1))]})
    report = Pipeline(
        PipelineConfig({}), runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path, progress=lines.append, retry_wait_s=0
    ).run(flow, run_id="r")
    assert report.ok, report.failed
    assert report.value == ([("a", 2)], 1)  # given once the retry started, not while it waited


def test_a_log_the_poll_cannot_read_is_said_once_counted_and_read_again(tmp_path, monkeypatch):
    monkeypatch.setattr(queue_module, "POLL_S", 0.05)
    lines: list[str] = []

    def unread() -> list[str]:
        return [line for line in lines if line.startswith("[error]") and " not read for survey-alpha" in line]

    def surveys(launch):
        emit_now(launch, [Finding(id="a")])
        assert launch.call.emits is not None
        log = Path(launch.call.emits.log)
        aside = log.with_name("aside.jsonl")
        log.rename(aside)
        log.mkdir()  # a log that cannot be read while the task runs
        try:
            assert wait_for(lambda: bool(unread()))
            time.sleep(0.3)  # passes of the queue go on meanwhile
        finally:
            log.rmdir()
            aside.rename(log)
        return writes(Report(count=1))

    async def flow():
        s = survey("alpha")
        return [finding.id async for finding in s.emitted()], (await s).count

    report = pipeline(tmp_path, StubAgent({"survey": surveys}), lines=lines).run(flow, run_id="r")
    assert report.ok and report.value == (["a"], 1)
    [line] = unread()
    log = emitted.path_of(report.run_dir, "survey-alpha").as_posix()
    assert line.startswith(f"[error] {log} not read for survey-alpha: IsADirectoryError")
    assert report.summary["record_failures"] == {layout.EMITTED: 1}


# --- a resume gives the rows of a task it skips -------------------------------------------------


def _surveyed(launch):
    return writes(Report(count=3), emits=[Finding(id=name, where="x") for name in "abc"])


async def _read_and_verify():
    """Read the survey's rows in one flow call and await its result in another: the order the
    flow is given them, and the verdict of each row."""
    s = survey("alpha")
    order: list[str] = []
    checks = []

    async def rows():
        async for finding in s.emitted():
            order.append(finding.id)
            checks.append(verify(finding.id))

    async def result():
        order.append(f"count {(await s).count}")

    await asyncio.gather(rows(), result())
    return order, [(await c).real for c in checks]


def test_a_resume_gives_a_skipped_task_s_rows_in_order_before_its_result_and_reruns_no_consumer(tmp_path):
    agent = StubAgent({"survey": _surveyed, "verify": writes(Verdict(real=True))})
    first = pipeline(tmp_path, agent).run(_read_and_verify, run_id="r")
    assert first.ok and first.value == (["a", "b", "c", "count 3"], [True, True, True])
    launched = len(agent.launches)
    lines: list[str] = []
    again = pipeline(tmp_path, agent, lines=lines).run(_read_and_verify, run_id="r", resume=True)
    assert again.ok and again.value == first.value
    assert len(agent.launches) == launched and not [line for line in lines if line.startswith("[start]")]
    assert again.results["survey-alpha"].stop == "skipped" and all(again.results[f"verify-{n}"].stop == "skipped" for n in "abc")


def told_rows(launch: StubLaunch) -> list[emitted.Emitted]:
    """The rows the session of `launch` is told as it starts: those of its task's current life."""
    table = plugin_files.mcp_servers(launch.launch.mcp_config)[mcp_server.SERVER]
    log = mcp_server.Emitter.from_env(table["env"]).emits
    assert log is not None
    return emitted.told(log.log)


def _surveys_on(cut: list[bool]):
    """A survey that emits the rows a, b, c it was not told of, as a coding agent does; while
    `cut[0]`, it fails after a and b."""

    def surveys(launch):
        told = {row.row["id"] for row in told_rows(launch)}
        if cut[0]:
            return fails(Stop.ERROR, emits=[Finding(id=n, where="x") for n in "ab" if n not in told])
        return writes(Report(count=3), emits=[Finding(id=n, where="x") for n in "abc" if n not in told])

    return surveys


def test_a_cut_end_of_a_life_runs_its_task_again_in_a_new_life_that_goes_on_from_its_rows(tmp_path):
    agent = StubAgent({"survey": _surveys_on([False]), "verify": writes(Verdict(real=True))})
    assert pipeline(tmp_path, agent).run(_read_and_verify, run_id="r").ok
    log = emitted.path_of(tmp_path / "runs" / "r", "survey-alpha")
    data = log.read_bytes()
    log.write_bytes(data[: len(data) - 12])  # a power loss cut the append of the life's `ended` row
    lines: list[str] = []
    again = pipeline(tmp_path, agent, lines=lines).run(_read_and_verify, run_id="r", resume=True)
    assert again.ok and again.value == (["a", "b", "c", "count 3"], [True, True, True])
    assert "[start] survey-alpha: runs again, the rows it emitted have no end: their count is not known" in lines
    assert "[carry] survey-alpha: goes on from 3 rows of life 0" in lines
    assert [launch.key for launch in agent.launches].count("survey-alpha") == 2
    assert [launch.key for launch in agent.launches].count("verify-a") == 1  # its row is the same: skipped
    assert emitted.current_life(log) == 1 and emitted.count_of(log, 1) == 3 and emitted.count_of(log, 0) is None
    assert [row.carried_from for row in emitted.rows_of(log, 1)] == [0, 0, 0]
    assert [r["emitted_life"] for r in journal(again.run_dir) if r["key"] == "survey-alpha"] == [0, 1]


# --- a task that starts again goes on from the rows of its cut life -------------------------------


def test_a_task_that_failed_goes_on_from_its_rows_on_a_resume(tmp_path):
    """The survey failed after two rows. The resume runs it again: its new life begins with copies
    of them, which its session is told and the flow is given again, and the task goes on from
    there; the verifies of the two rows are skipped, as their params are the same."""
    cut = [True]
    agent = StubAgent({"survey": _surveys_on(cut), "verify": writes(Verdict(real=True))})
    first = pipeline(tmp_path, agent).run(_read_and_verify, run_id="r")
    assert not first.ok and first.results["survey-alpha"].stop == "error"
    cut[0] = False
    lines: list[str] = []
    again = pipeline(tmp_path, agent, lines=lines).run(_read_and_verify, run_id="r", resume=True)
    assert again.ok and again.value == (["a", "b", "c", "count 3"], [True, True, True])
    assert "[carry] survey-alpha: goes on from 2 rows of life 0" in lines
    resumed = [launch for launch in agent.launches if launch.key == "survey-alpha"][-1]
    assert calls.TOLD_HEADING in resumed.prompt  # its session is told the rows it goes on from
    assert 'row 0: {"id": "a", "where": "x"}\nrow 1: {"id": "b", "where": "x"}' in resumed.prompt
    keys = [launch.key for launch in agent.launches]
    assert keys.count("verify-a") == 1 and keys.count("verify-b") == 1 and keys.count("verify-c") == 1
    log = emitted.path_of(again.run_dir, "survey-alpha")
    rows = emitted.rows_of(log, 1)
    assert [(row.seq, row.row["id"], row.carried_from) for row in rows] == [(0, "a", 0), (1, "b", 0), (2, "c", None)]
    assert [(row.attempt, row.session) for row in rows[:2]] == [(row.attempt, row.session) for row in emitted.rows_of(log, 0)]
    assert emitted.began_with(log) == again.results["survey-alpha"].task.fingerprint


survey_anew = agent_task("survey-anew", instructions="Survey.", output=Report, emits=Finding, carry_emitted=False, **BUDGET)
survey_changes = agent_task("survey-changes", instructions="Survey.", output=Report, emits=Finding, changes=["notes/*"], **BUDGET)


@pytest.mark.parametrize(
    ("kind", "config"),
    [
        ("survey-anew", None),  # declared carry_emitted=False
        ("survey", {"tasks": {"survey": {**BUDGET, "carry_emitted": False}}}),  # its task table says so
        ("survey-changes", None),  # a kind that changes files never carries
    ],
)
def test_a_kind_that_does_not_carry_starts_its_task_over_and_gives_none_of_the_cut_life_s_rows(tmp_path, kind, config):
    declared = {"survey": survey, "survey-anew": survey_anew, "survey-changes": survey_changes}[kind]

    async def flow():
        s = declared("alpha")
        found = [finding.id async for finding in s.emitted()]
        return found, (await s).count

    cut = [True]
    agent = StubAgent({kind: _surveys_on(cut)})
    assert not pipeline(tmp_path, agent, config).run(flow, run_id="r").ok
    cut[0] = False
    lines: list[str] = []
    again = pipeline(tmp_path, agent, config, lines=lines).run(flow, run_id="r", resume=True)
    assert again.ok and again.value == (["a", "b", "c"], 3)
    assert not [line for line in lines if line.startswith("[carry]")]
    log = emitted.path_of(again.run_dir, f"{kind}-alpha")
    assert [(row.row["id"], row.carried_from) for row in emitted.rows_of(log, 1)] == [("a", None), ("b", None), ("c", None)]


def test_a_task_whose_fingerprint_changed_starts_over(tmp_path):
    """The resumed run's survey has other instructions, so its fingerprint is not the one its cut
    life began with: its rows came of other work, and it starts over."""
    cut = [True]
    agent = StubAgent({"survey": _surveys_on(cut)})

    def flow_of(declared):
        async def flow():
            s = declared("alpha")
            return [finding.id async for finding in s.emitted()], (await s).count

        return flow

    assert not pipeline(tmp_path, agent).run(flow_of(survey), run_id="r").ok
    cut[0] = False
    other = agent_task("survey", instructions="Survey again.", output=Report, emits=Finding, **BUDGET)
    again = pipeline(tmp_path, agent).run(flow_of(other), run_id="r", resume=True)
    assert again.ok and again.value == (["a", "b", "c"], 3)
    log = emitted.path_of(again.run_dir, "survey-alpha")
    assert [row.carried_from for row in emitted.rows_of(log, 1)] == [None, None, None]
    assert emitted.began_with(log) == again.results["survey-alpha"].task.fingerprint != emitted.parse(files.read_rows(log))[0].fingerprint


@python_task(emits=Finding)
def collect(unit: str) -> int:
    """Emit the rows a, b, c that `contraagent.emitted()` does not give; while `_collect_cut`,
    raise after a and b."""
    have = {row.id for row in contraagent.emitted()}
    for name in "abc":
        if name not in have:
            contraagent.emit(Finding(id=name))
        if name == "b" and _collect_cut[0]:
            raise RuntimeError("cut")
    return len(contraagent.emitted())


_collect_cut = [True]


def test_a_python_task_that_failed_reads_its_carried_rows_and_goes_on_from_them(tmp_path):
    async def flow():
        c = collect("alpha")
        return [finding.id async for finding in c.emitted()], await c

    _collect_cut[0] = True
    first = pipeline(tmp_path, StubAgent()).run(flow, run_id="r")
    assert not first.ok
    _collect_cut[0] = False
    again = pipeline(tmp_path, StubAgent()).run(flow, run_id="r", resume=True)
    assert again.ok and again.value == (["a", "b", "c"], 3)
    rows = emitted.rows_of(emitted.path_of(again.run_dir, "python:collect-alpha"), 1)
    assert [(row.row["id"], row.carried_from) for row in rows] == [("a", 0), ("b", 0), ("c", None)]


def test_a_carry_cut_short_by_a_full_disk_goes_on_from_the_rows_copied(tmp_path, monkeypatch):
    """A copy whose append fails ends the carry: it is said and counted, and the task starts with
    the rows copied before it, then emits the rest again."""
    cut = [True]
    agent = StubAgent({"survey": _surveys_on(cut), "verify": writes(Verdict(real=True))})
    assert not pipeline(tmp_path, agent).run(_read_and_verify, run_id="r").ok
    cut[0] = False
    real = emitted.append_lines
    failed: list[str] = []

    def append(path, lines, **kwargs):
        if not failed and '"from"' in lines[0] and '"id": "b"' in lines[0]:
            failed.append(lines[0])
            raise OSError(28, "No space left on device")
        return real(path, lines, **kwargs)

    monkeypatch.setattr(emitted, "append_lines", append)
    again = pipeline(tmp_path, agent).run(_read_and_verify, run_id="r", resume=True)
    assert failed and again.ok and again.summary["record_failures"] == {layout.EMITTED: 1}
    rows = emitted.rows_of(emitted.path_of(again.run_dir, "survey-alpha"), 1)
    assert [(row.row["id"], row.carried_from) for row in rows] == [("a", 0), ("b", None), ("c", None)]


def test_a_run_that_resumes_from_another_gives_the_rows_its_skipped_tasks_emitted_there(tmp_path):
    agent = StubAgent({"survey": _surveyed, "verify": writes(Verdict(real=True))})
    earlier = pipeline(tmp_path, agent).run(_read_and_verify, run_id="a")
    assert earlier.ok
    launched = len(agent.launches)
    taken = pipeline(tmp_path, agent).run(_read_and_verify, run_id="b", resume_from="a")
    assert taken.ok and taken.value == earlier.value and len(agent.launches) == launched
    [row] = [r for r in journal(taken.run_dir) if r["key"] == "survey-alpha"]
    assert row["resumed_from"] == "a" and row["emitted_life"] == 0
    assert emitted.count_of(emitted.path_of(taken.run_dir, "survey-alpha"), 0) == 3  # copied with out/
    again = pipeline(tmp_path, agent).run(_read_and_verify, run_id="b", resume=True)
    assert again.ok and again.value == earlier.value and len(agent.launches) == launched


def test_a_run_that_resumes_from_another_keeps_a_person_s_notices_for_the_tasks_it_runs_again(tmp_path):
    agent = StubAgent({"survey": lambda launch: fails() if launch.run == "a" else writes(Report(count=1))})
    earlier = pipeline(tmp_path, agent).run(lambda: survey("alpha"), run_id="a")
    assert not earlier.ok
    log = notices.path_of(earlier.run_dir, "survey-alpha")
    notices.reopen(log)  # queued again in a later invocation of the earlier run, which was cut while it ran
    notices.send(log, "Look at the tests too.", sender="person")
    notices.send(log, "Leave out the drafts.", sender="flow")
    taken = pipeline(tmp_path, agent).run(lambda: survey("alpha"), run_id="b", resume_from="a")
    assert taken.ok
    rerun = agent.launches[-1]
    assert rerun.run == "b" and "Look at the tests too." in rerun.prompt  # a person's notice stays in force
    assert "Leave out the drafts." not in rerun.prompt  # flow code's is handed only in the invocation that sent it
    held = notices.read(notices.path_of(taken.run_dir, "survey-alpha"))
    assert [(n.text, n.sender) for n in held.notices] == [("Look at the tests too.", "person"), ("Leave out the drafts.", "flow")]
    assert held.closed and held.life == 2


# --- notices of flow code -----------------------------------------------------------------------


def test_a_notice_flow_code_sends_before_the_attach_waits_for_the_queue_and_one_to_a_skipped_task_is_refused(tmp_path):
    """A notice that the flow's first step sends, before the driver gives the queue its tasks, is
    held and sent once the queue took the task: into the life the queue began for it, handed as
    its session starts. On a resume that skips the task, the queue reports the skip first, so the
    notice reaches a life that ended: refused (`ended`) and recorded, with no number, beginning no
    life of its own."""

    async def flow():
        a = survey("alpha")
        a.notify("Look at the tests too.")  # in the flow's first step: the queue has no task yet
        return (await a).count

    agent = StubAgent({"survey": lambda launch: writes(Report(count=1))})
    first = pipeline(tmp_path, agent).run(flow, run_id="r")
    assert first.ok and first.value == 1
    log = notices.path_of(first.run_dir, "survey-alpha")
    held = notices.read(log)
    assert [(n.number, n.sender, n.life) for n in held.notices] == [(0, "flow", 0)] and held.handings
    assert "Look at the tests too." in agent.launches[0].prompt
    before = files.read_rows(log)
    again = pipeline(tmp_path, agent).run(flow, run_id="r", resume=True)
    assert again.ok and again.value == 1 and again.results["survey-alpha"].stop == "skipped"
    assert len(agent.launches) == 1
    added = [{k: v for k, v in row.items() if k != "at"} for row in files.read_rows(log)[len(before) :]]
    # The queue's life of the skipped task (queued, then ended by the skip), then the refusal.
    assert added == [{"reopened": True}, {"closed": True}, {"refused": "ended", "text": "Look at the tests too."}]
    held = notices.read(log)
    assert [n.number for n in held.notices] == [0] and [(r.reason, r.life) for r in held.refused] == [("ended", 1)]


def test_a_notice_reaches_the_task_and_a_resume_skips_it_whoever_sent_it(tmp_path):
    """A finished attempt's result is final, whatever notices its life was handed, by flow code
    or by a person. The resume gives the flow the same rows and results, and the notice with an
    id that flow code sends again after the skip takes effect in the recorded life, which holds
    it: it gives the outcome that life gave it, `handed`, and adds no row."""
    handed: list[tuple[str, str, str]] = []

    def surveys(launch):
        log, session = launch.launch.env[envvars.NOTICES], launch.launch.env[envvars.SESSION]
        if launch.unit == "alpha":
            emit_now(launch, [Finding(id="a")])
        else:  # a person sends this one notice, as `contraagent notice send` does
            sent = subprocess.run(
                [sys.executable, "-m", "contraagent", "notice", "send", str(Path(log).parents[1]), launch.key, "Look at the tests too."],
                capture_output=True,
                text=True,
                env={k: v for k, v in os.environ.items() if not k.startswith("CONTRAAGENT_")},
            )
            assert sent.returncode == 0, sent.stderr
        got: list[notices.Notice] = []
        assert wait_for(lambda: bool(got.extend(notices.take(log, session, "turn")) or got))  # as the hook at a turn's end
        handed.extend((launch.unit, n.text, n.sender) for n in got)
        return writes(Report(count=1))

    async def flow():
        a, b = survey("alpha"), survey("beta")
        told = [a.notify(f"{finding.id} is no finding", id=finding.id) async for finding in a.emitted()]
        reports = await asyncio.gather(a, b)
        return [await sent.outcome() for sent in told], [report.count for report in reports]

    def sent(run_dir: Path, key: str = "survey-alpha") -> list[tuple[int, str, int]]:
        held = notices.read(notices.path_of(run_dir, key))
        return [(n.number, n.sender, n.life) for n in held.notices]

    agent = StubAgent({"survey": surveys})
    first = pipeline(tmp_path, agent).run(flow, run_id="r")
    assert first.ok and first.value == (["handed"], [1, 1]) and sent(first.run_dir) == [(0, "flow", 0)]
    assert sorted(handed) == [("alpha", "a is no finding", "flow"), ("beta", "Look at the tests too.", "person")]
    rows = {r["key"]: r for r in journal(first.run_dir)}
    assert rows["survey-alpha"]["notified"] is True and rows["survey-beta"]["notified"] is False
    emitted_before = emitted.path_of(first.run_dir, "survey-alpha").read_text(encoding="utf-8")
    launches = len(agent.launches)
    handed.clear()
    lines: list[str] = []
    again = pipeline(tmp_path, agent, lines=lines).run(flow, run_id="r", resume=True)
    assert again.ok and again.value == first.value and handed == []
    assert {key: r.stop for key, r in again.results.items()} == {"survey-alpha": "skipped", "survey-beta": "skipped"}
    assert len(agent.launches) == launches  # no launch on the resume
    assert not any("runs again" in line for line in lines)
    assert emitted.path_of(again.run_dir, "survey-alpha").read_text(encoding="utf-8") == emitted_before
    assert sent(again.run_dir) == [(0, "flow", 0)] and sent(again.run_dir, "survey-beta") == [(0, "person", 0)]
    held = notices.read(notices.path_of(again.run_dir, "survey-alpha"))
    assert held.closed and held.refused == () and rows["survey-alpha"]["notices_life"] == 0


def test_the_caps_refuse_notices_of_flow_code_and_rows_past_them(tmp_path):
    config = {"defaults": {"max_notices": 1}, "tasks": {"survey": {"max_notice_length": 10}}}
    tally = agent_task("tally", instructions="Tally.", output=Report, emits=Finding, max_emitted=2, **BUDGET)

    def surveys(launch):
        emit_now(launch, [Finding(id="a")])
        log = notices.path_of(Path(launch.launch.env[envvars.NOTICES]).parents[1], launch.key)
        assert wait_for(lambda: len(notices.read(log).refused) == 2)
        return writes(Report(count=1))

    async def flow():
        s, t = survey("alpha"), tally("beta")
        async for _ in s.emitted():
            for text in ("a notice longer than ten", "short", "again"):
                s.notify(text)
        await s
        return [finding.id async for finding in t.emitted()], (await t).count

    agent = StubAgent({"survey": surveys, "tally": writes(Report(count=3), emits=[Finding(id=n) for n in "xyz"])})
    report = pipeline(tmp_path, agent, config).run(flow, run_id="r")
    assert report.ok and report.value == (["x", "y"], 3)
    held = notices.read(notices.path_of(report.run_dir, "survey-alpha"))
    assert [(r.reason, r.text, r.length) for r in held.refused] == [("long", "a notice l", 24), ("full", "again", None)]
    assert [(n.text, n.sender) for n in held.notices] == [("short", "flow")]


CUT = [("long", "a notice l", 24), ("full", "again", None)]  # the first ten characters of the long one, and its length


@pytest.mark.parametrize(
    ("caps", "config", "refused"),
    [
        ({"max_notices": 1, "max_notice_length": 10}, {"max_notices": 5, "max_notice_length": 100}, CUT),
        ({"max_notice_length": 10}, {"max_notices": 1}, CUT),
        ({}, {"max_notices": 1, "max_notice_length": 10}, CUT),
        ({"max_notices": 3}, {"max_notices": 1}, []),
    ],
)
def test_a_python_task_s_own_notice_caps_come_before_the_defaults(tmp_path, caps, config, refused):
    run_dir = tmp_path / "runs" / "r"

    @python_task(kind="inbox", emits=Decision, **caps)
    def inbox() -> int:
        contraagent.emit(Decision(approve=True))
        log = notices.path_of(run_dir, "python:inbox")
        assert wait_for(lambda: len(notices.read(log).refused) + len(notices.read(log).notices) == 3)
        return 1

    async def flow():
        task = inbox()
        async for _ in task.emitted():
            for text in ("a notice longer than ten", "short", "again"):
                task.notify(text)
        return await task

    report = pipeline(tmp_path, StubAgent(), {"defaults": config}).run(flow, run_id="r")
    assert report.ok, report.failed
    held = notices.read(notices.path_of(run_dir, "python:inbox"))
    assert [(r.reason, r.text, r.length) for r in held.refused] == refused


def test_a_python_task_s_notice_caps_are_whole_numbers_of_one_or_more():
    for caps in ({"max_notices": 0}, {"max_notice_length": True}, {"max_notices": "3"}):
        with pytest.raises(TypeError, match="must be a whole number of 1 or more"):
            python_task(kind="inbox", **caps)(lambda: None)


def test_the_notice_caps_take_whole_numbers_of_one_or_more(tmp_path):
    given = PipelineConfig({"defaults": {"max_notices": 3}, "tasks": {"survey": {"max_notice_length": 50}}})
    assert given.defaults()["max_notices"] == 3 and given.task_tables()["survey"]["max_notice_length"] == 50
    with pytest.raises(ConfigError, match="max_notices = 0 is not a whole number of 1 or more"):
        PipelineConfig({"defaults": {"max_notices": 0}}).defaults()
    with pytest.raises(ConfigError, match="max_notice_length = 'long' is not a whole number"):
        PipelineConfig({"tasks": {"survey": {"max_notice_length": "long"}}}).task_tables()


# --- Python tasks -------------------------------------------------------------------------------


ran: list[str] = []


@python_task(emits=Decision)
def approvals() -> None:
    """The inbox of a run: each notice a person sends is a decision the flow reads as a row."""
    ran.append("approvals")
    for text in contraagent.notices():
        contraagent.emit(Decision.model_validate_json(text))


async def _decided():
    decisions = []
    async with approvals.options(cancel_unawaited=True)().emitted() as rows:
        async for decision in rows:
            decisions.append(decision)
            if len(decisions) == 2:
                break
    return decisions


def _send_when_queued(run_dir: Path, key: str, texts: list[str]) -> threading.Thread:
    """A person who sends `texts` to the task of `key` with `contraagent notice send`, once the
    run's plan holds the task."""

    def send() -> None:
        assert wait_for(lambda: any(row.get("key") == key for row in files.read_rows(run_dir / layout.PLAN)), 30)
        for text in texts:
            command = [sys.executable, "-m", "contraagent", "notice", "send", str(run_dir), key, text]
            subprocess.run(command, check=True, capture_output=True)

    thread = threading.Thread(target=send)
    thread.start()
    return thread


def test_a_python_task_turns_a_person_s_notices_into_rows_ends_when_cancelled_and_replays_on_resume(tmp_path):
    ran.clear()
    run_dir = tmp_path / "runs" / "r"
    person = _send_when_queued(run_dir, "python:approvals", ['{"approve": true}', '{"approve": false, "note": "no"}'])
    first = pipeline(tmp_path, StubAgent()).run(_decided, run_id="r")
    person.join()
    assert first.ok and first.value == [Decision(approve=True), Decision(approve=False, note="no")] and ran == ["approvals"]
    # Its notices ended as the flow stopped reading, which cancelled it: the flow gets the cancel,
    # and the journal the attempt, which ended as its notices did.
    given = first.results["python:approvals"]
    assert (given.stop, given.reason) == ("cancelled", "unawaited")
    assert notices.read(notices.path_of(run_dir, "python:approvals")).closed
    [row] = [r for r in journal(run_dir) if r["key"] == "python:approvals"]
    assert row["emitted_life"] == 0 and row["notified"] is False and row["ok"] and row["stop"] == "completed"
    again = pipeline(tmp_path, StubAgent()).run(_decided, run_id="r", resume=True)
    assert again.ok and again.value == first.value and ran == ["approvals"]  # skipped: its rows replayed, in order
    assert again.results["python:approvals"].reason == "unawaited"


_INBOX = """
import sys

from pydantic import BaseModel

import contraagent
from contraagent import Pipeline, PipelineConfig, python_task


class D(BaseModel):
    x: int


@python_task(emits=D)
def inbox() -> None:
    print("inbox started", flush=True)
    for text in contraagent.notices():
        contraagent.emit(D(x=int(text)))
    print("inbox ended", flush=True)


async def flow():
    return [d.x async for d in inbox().emitted()]


Pipeline(PipelineConfig({}), runs_dir=sys.argv[1], progress=lambda line: None).run(flow, run_id="r")
"""


@pytest.mark.skipif(os.name == "nt", reason="a signal to another process")
def test_one_ctrl_c_ends_a_run_whose_python_task_reads_notices_it_was_never_sent(tmp_path):
    """The task's notices log does not exist, since nothing was ever sent to it: the teardown
    makes it, closed, so that the task's iteration of its notices ends and the run with it."""
    script = tmp_path / "inbox.py"
    script.write_text(_INBOX, encoding="utf-8")
    env = {k: v for k, v in os.environ.items() if not k.startswith("CONTRAAGENT_")}
    out: list[str] = []
    command = [sys.executable, str(script), str(tmp_path / "runs")]
    with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, env=env) as process:
        reader = threading.Thread(target=lambda: out.extend(process.stdout or ()))
        reader.start()
        try:
            assert wait_for(lambda: "inbox started\n" in out, 60), "".join(out)
            process.send_signal(signal.SIGINT)
            process.wait(timeout=30)
        except subprocess.TimeoutExpired:
            process.kill()
            pytest.fail("one Ctrl-C did not end the run")
        finally:
            process.wait()
            reader.join()
    assert "inbox ended\n" in out and "KeyboardInterrupt" in "".join(out)
    assert process.returncode == -signal.SIGINT
    assert notices.read(notices.path_of(tmp_path / "runs" / "r", "python:inbox")).closed


def test_a_python_task_s_emit_is_checked_and_capped(tmp_path):
    @python_task(emits=Decision, max_emitted=1)
    def decide() -> list[str]:
        answers = [str(contraagent.emit({"approve": True}))]
        try:
            contraagent.emit(Decision(approve=False))
        except EmitRefused as exc:
            answers.append(exc.reason)
        try:
            contraagent.emit({"approve": "maybe"})
        except ValueError:  # pydantic's ValidationError: nothing written
            answers.append("invalid")
        return answers

    async def flow():
        d = decide()
        return [row async for row in d.emitted()], await d

    report = pipeline(tmp_path, StubAgent()).run(flow, run_id="r")
    assert report.ok, report.failed
    assert report.value == ([Decision(approve=True)], ["0", "full", "invalid"])


def test_the_poll_and_each_emit_read_only_what_was_appended(tmp_path, monkeypatch):
    """Of a Python task that emits many rows while the flow reads them, the bytes read of its log
    by all its emits, every pass of the run's poll and the beginning and the end of its life are a
    few times the bytes it holds: no emit and no pass reads the whole log again."""
    run_dir = tmp_path / "runs" / "r"
    log = emitted.path_of(run_dir, "python:many")
    open_shared, read = sharing.open_shared, []

    class Counted:
        """The log opened for reading, which counts the bytes read of it."""

        def __init__(self, f):
            self._f = f

        def __enter__(self):
            return self

        def __exit__(self, *exc):
            self._f.close()

        def read(self, size=-1):
            data = self._f.read(size)
            read.append(len(data))
            return data

        def __getattr__(self, name):
            return getattr(self._f, name)

    monkeypatch.setattr(sharing, "open_shared", lambda path: Counted(open_shared(path)) if Path(path) == log else open_shared(path))

    @python_task(kind="many", emits=Decision)
    def many() -> int:
        for n in range(300):
            contraagent.emit(Decision(approve=n % 2 == 0))
        return 300

    async def flow():
        task = many()
        return len([row async for row in task.emitted()]), await task

    report = pipeline(tmp_path, StubAgent()).run(flow, run_id="r")
    assert report.ok and report.value == (300, 300)
    assert sum(read) <= 6 * log.stat().st_size, (sum(read), log.stat().st_size)  # each emit read it whole: 150 times
    assert len(files.read_rows(log)) == 302


tries: list[int] = []


@python_task(emits=Decision, retries=1, retry_on=(RuntimeError,))
def decide_once() -> list[bool]:
    """A task whose first attempt emits its row and fails: the retry reads the row back and does
    not emit it again."""
    tries.append(len(tries))
    seen = [decision.approve for decision in contraagent.emitted()]
    if not seen:
        contraagent.emit(Decision(approve=True))
    if len(tries) == 1:
        raise RuntimeError("the index server went away")
    return seen


def test_a_retried_python_task_reads_the_rows_of_its_life_and_does_not_emit_them_again(tmp_path):
    tries.clear()

    async def flow():
        d = decide_once()
        return [decision.approve async for decision in d.emitted()], await d

    report = pipeline(tmp_path, StubAgent()).run(flow, run_id="r")
    assert report.ok and tries == [0, 1]
    assert report.value == ([True], [True])  # one row, read back by the second attempt
    rows = emitted.rows_of(emitted.path_of(report.run_dir, "python:decide_once"), 0)
    assert [(row.seq, row.attempt) for row in rows] == [(0, 0)]


class Stamp(BaseModel):
    model_config = ConfigDict(strict=True)
    at: dt.datetime


@python_task(emits=Stamp)
def stamp() -> str:
    contraagent.emit(Stamp(at=dt.datetime(2026, 1, 2, tzinfo=dt.UTC)))
    return contraagent.emitted()[0].at.isoformat()


def test_a_strict_model_s_rows_read_from_their_json(tmp_path):
    """A strict model takes a date from JSON text, and never from a Python string: the flow and
    `contraagent.emitted()` read a row from the JSON its log holds, as `emit` wrote it."""

    async def flow():
        s = stamp()
        return [row async for row in s.emitted()], await s

    report = pipeline(tmp_path, StubAgent()).run(flow, run_id="r")
    assert report.ok, report.failed
    assert report.value == ([Stamp(at=dt.datetime(2026, 1, 2, tzinfo=dt.UTC))], "2026-01-02T00:00:00+00:00")


def test_emit_and_notices_belong_to_a_python_task_of_a_run(tmp_path):
    with pytest.raises(NoCurrentRun):
        contraagent.emit({"approve": True})
    with pytest.raises(NoCurrentRun):
        contraagent.emitted()
    with pytest.raises(NoCurrentRun):
        next(iter(contraagent.notices()))

    @python_task
    def plain() -> str:
        try:
            contraagent.emitted()
        except TypeError as exc:
            return str(exc)
        return ""

    assert "declares no rows to emit" in pipeline(tmp_path, StubAgent()).run(lambda: plain(), run_id="p").value.output

    async def flow():
        try:
            contraagent.emit({"approve": True})
        except NoCurrentRun:
            return "flow code emits nothing"

    assert pipeline(tmp_path, StubAgent()).run(flow, run_id="r").value == "flow code emits nothing"


def test_the_declarations_refuse_rows_they_cannot_emit_or_read(tmp_path):
    class Listed(RootModel[list[str]]):
        pass

    with pytest.raises(TypeError, match="pydantic model with fields"):
        python_task(emits=Listed)(lambda: None)
    with pytest.raises(TypeError, match="max_emitted caps"):

        @python_task(max_emitted=3)
        def capped() -> None:
            pass

    async def flow():
        try:
            verify("a").emitted()
        except TypeError as exc:
            return str(exc)

    report = pipeline(tmp_path, StubAgent({"verify": writes(Verdict(real=True))})).run(flow, run_id="r")
    assert "emits no rows" in report.value


def test_the_declarations_refuse_a_carry_of_rows_a_resume_would_not_carry(tmp_path):
    with pytest.raises(TypeError, match="carry_emitted carries the rows a task emits: give emits="):
        agent_task("v", instructions="V.", output=Verdict, carry_emitted=False, **BUDGET)
    with pytest.raises(TypeError, match="carry_emitted=True with changes="):
        agent_task("s", instructions="S.", output=Report, emits=Finding, changes=["notes/*"], carry_emitted=True, **BUDGET)
    with pytest.raises(TypeError, match="carry_emitted=True with rerun_on_resume=True"):
        agent_task("s", instructions="S.", output=Report, emits=Finding, rerun_on_resume=True, carry_emitted=True, **BUDGET)
    with pytest.raises(ConfigError, match="carry_emitted = 'no' is not a boolean"):
        agent_task("s", instructions="S.", output=Report, emits=Finding, carry_emitted="no", **BUDGET)  # ty: ignore[invalid-argument-type]
    with pytest.raises(TypeError, match="carry_emitted must be True or False"):
        python_task(emits=Finding, carry_emitted="no")(lambda: None)  # ty: ignore[invalid-argument-type]
    with pytest.raises(TypeError, match="carry_emitted=True with rerun_on_resume=True"):
        python_task(emits=Finding, rerun_on_resume=True, carry_emitted=True)(lambda: None)
    assert agent_task("s", instructions="S.", output=Report, emits=Finding, carry_emitted=False, **BUDGET).config["carry_emitted"] is False
    assert python_task(emits=Finding, carry_emitted=False)(lambda: None).carry_emitted is False
    assert python_task(emits=Finding)(lambda: None).carry_emitted is True
    # A task table that turns it on for a kind that changes files is refused by the check, and one
    # of a kind that emits nothing is said to be ignored.
    config = PipelineConfig({"tasks": {"survey-changes": {**BUDGET, "carry_emitted": True}, "verify": {**BUDGET, "carry_emitted": False}}})
    agent = StubAgent({})
    report = Pipeline(config, runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path).check(
        lambda: (survey_changes("a"), verify("a"))
    )
    assert any("[tasks.survey-changes] carry_emitted = true" in e and "changes=" in e for e in report.errors), report.errors
    assert any("[tasks.verify] carry_emitted carries the rows a task emits" in w for w in report.warnings), report.warnings
    with pytest.raises(ConfigError, match=r"carry_emitted = 'no' is not a boolean"):
        PipelineConfig({"tasks": {"survey": {"carry_emitted": "no"}}}).task_tables()


# --- the lives of a task's logs -----------------------------------------------------------------


class _Defers:
    """A runner that finds no way to launch the task once it has started."""

    def config(self, task: Task) -> SimpleNamespace:
        return SimpleNamespace(max_concurrent=None)

    def run(self, task: Task) -> TaskResult:
        return TaskResult.deferred(task, Deferral("no route", DeferralCause(cause="rest")))


def test_a_deferral_ends_the_life_it_began_and_closes_the_task_s_notices(tmp_path):
    run = Run("r", tmp_path / "runs", progress=lambda line: None)
    try:
        run.journal.emits = lambda task: True
        queue = run.queue(_Defers())
        queue.add(Task("survey", key="survey-a"))
        queue.run()
    finally:
        run.close()
    assert [(r["key"], r["reason"]) for r in files.read_rows(run.dir / layout.DEFERRED)] == [("survey-a", "no route")]
    log = emitted.path_of(run.dir, "survey-a")
    assert emitted.current_life(log) == 0 and emitted.count_of(log, 0) == 0
    assert notices.read(notices.path_of(run.dir, "survey-a")).closed


def test_a_resume_closes_every_notices_log_the_earlier_invocation_left_open(tmp_path):
    first = Run("r", tmp_path / "runs", progress=lambda line: None)
    log = notices.path_of(first.dir, "survey-a")
    notices.send(log, "keep going", sender="flow")  # its task ran as the run ended: its life is open
    first.close()
    resumed = Run("r", tmp_path / "runs", progress=lambda line: None)
    resumed.close()
    assert notices.read(log).closed and notices.ask(log, "0.a") == ([], True)


@pytest.mark.parametrize(
    "rows",
    [
        [],
        [{"closed": True}],
        [{"sent": "x"}],
        [{"sent": "x"}, {"handed": [0], "session": "s"}],
        [{"sent": "x"}, {"handed": [0], "session": "other"}],
        [{"sent": "x", "sender": "flow"}, {"closed": True}, {"reopened": True}],
        [{"sent": "x"}, {"closed": True}, {"reopened": True}],
        [{"sent": "x"}, {"closed": True}],
        [{"refused": "full", "text": "x"}, {"reopened": True}],
        [{"sent": "x", "sender": "flow"}, {"sent": "y"}, {"handed": [0, 1], "session": "s"}, {"sent": "z", "sender": "flow"}],
    ],
)
def test_the_hook_asks_contraagent_only_when_a_notice_waits_for_the_session(tmp_path, rows):
    log = tmp_path / "notices" / "t.jsonl"
    log.parent.mkdir()
    log.write_text("".join(json.dumps(row) + "\n" for row in rows) + '{"sent": "cut', encoding="utf-8")
    held = notices.read(log)
    assert notice_hook.pending(str(log), "s") == (not held.closed and bool(held.pending("s")))
    assert notice_hooks.SCRIPT == Path(notice_hook.__file__)
