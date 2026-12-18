"""`contraagent.testing.ProcessAgent`: a coding agent that runs as a process group of its own, on
Claude Code's launch path. What only a real process shows, written as a pipeline's own tests write
it, with contraagent's public API alone: the cancel recorded before the stop, a cancel that races
an ok end, no process of an earlier attempt alive as the next one starts, and the rows a run killed
outright carries into its resume."""

from __future__ import annotations

import json
import os
import signal
import subprocess
import sys
import time
from pathlib import Path
from typing import Any

import pytest
from pydantic import BaseModel

from contraagent import Pipeline, TaskFailed, agent_task, python_task
from contraagent.testing import Acts, ProcessAgent

pytestmark = pytest.mark.skipif(sys.platform == "win32", reason="the process agent's program is a #! script, which Windows does not start")


class Note(BaseModel):
    text: str


class Row(BaseModel):
    i: int


class Question(BaseModel):
    topic: str


class Said(BaseModel):
    text: str


think = agent_task("think", instructions="Think.", output=Note, emits=Row, table={"max_turns": 5, "timeout_s": 120})
asking = agent_task("asking", instructions="Ask.", output=Note, asks=Question, answers=Said, table={"max_turns": 5, "timeout_s": 120})
survey = agent_task("survey", instructions="Survey.", output=Note, table={"max_turns": 5, "timeout_s": 120, "retries": 1})
carried = agent_task("carried", instructions="Survey.", output=Note, emits=Row, table={"max_turns": 5, "timeout_s": 300})


def pipeline(root: Path, agent: ProcessAgent) -> Pipeline:
    return Pipeline(None, runs_dir=root / "runs", backends=agent.backends(), cwd=root, progress=lambda line: None)


def rows(path: Path) -> list[dict[str, Any]]:
    """The rows of a log of the run, as its files hold them."""
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines()] if path.exists() else []


async def outcome(pending: Any) -> str:
    """What flow code gets of a task it awaits: its output's text, or how it ended."""
    try:
        return (await pending).text
    except TaskFailed as failed:
        return f"{failed.stop}: {failed.result.reason}"


def test_the_cancel_is_recorded_before_the_launch_is_stopped(tmp_path):
    """The agent ignores SIGTERM and runs on; flow code cancels the task once its first row came.
    As the stop's SIGTERM reaches the launch, the run's cancels log holds the cancel; the run then
    kills the launch, and flow code gets the cancel."""
    agent = ProcessAgent({"think": Acts().ignores_term().emits(Row(i=0)).sleeps(600)}, home=tmp_path / "agent")

    async def flow():
        pending = think("q")
        async for _ in pending:  # its launch runs
            pending.cancel("enough")
            break
        return await outcome(pending)

    report = pipeline(tmp_path, agent).run(flow, run_id="r")
    assert report.value == "cancelled: enough"
    (launch,) = agent.launches
    assert [(s.name, s.cancel, s.ignored) for s in launch.signals][:1] == [("SIGTERM", "enough", True)]
    assert launch.exit_code is None  # the stop killed it
    assert [(row["key"], row["reason"]) for row in rows(report.run_dir / "cancels.jsonl")] == [("think-q", "enough")]
    assert agent.alive() == []


def test_a_launch_takes_the_notices_flow_code_sends_it_through_the_notice_hooks(tmp_path):
    agent = ProcessAgent({"think": Acts().emits(Row(i=0)).sleeps(2).takes_notices().exits(Note(text="done"))}, home=tmp_path / "agent")

    async def flow():
        pending = think("q")
        async for _ in pending:
            pending.notify("Look at the parser first.")
        return (await pending).text

    report = pipeline(tmp_path, agent).run(flow, run_id="r")
    assert report.value == "done"
    (launch,) = agent.launches
    assert len(launch.notices) == 1 and "Look at the parser first." in launch.notices[0]
    assert launch.emitted and launch.exit_code == 0


def test_a_launch_asks_and_its_answer_round_reads_the_answer(tmp_path):
    """The launch asks, finds no answer and ends its turn; flow code answers once that turn ended,
    and the answer round reads the answer. The `ask` tool looks for the answer after it recorded
    the question, so flow code that answered at once could answer before the tool looked, and the
    first launch would read the answer itself (`Acts.asks`)."""
    ask = Acts().asks(Question(topic="parser"))
    agent = ProcessAgent({"asking": [ask, ask.exits(Note(text="answered"))]}, home=tmp_path / "agent")

    @python_task
    def turn_ended() -> None:
        """Return once the asking launch noted its end, which follows the tool's answer."""
        deadline = time.monotonic() + 120
        while not any(launch.exit_code is not None for launch in agent.launches):
            assert time.monotonic() < deadline, "the asking launch never ended its turn"
            time.sleep(0.05)

    async def flow():
        pending = asking("q")
        async for question in pending:
            await turn_ended()
            question.answer(Said(text=f"look at the {question.question.topic}"))
        return (await pending).text

    report = pipeline(tmp_path, agent).run(flow, run_id="r")
    assert report.value == "answered"
    first, second = agent.launches
    assert first.answers == () and first.exit_code == 0  # it ended its turn to wait
    assert second.resumed and second.answers == ({"text": "look at the parser"},)


@pytest.mark.parametrize("delay_s", [0.0, 0.0, 0.2, 2.0])
def test_a_cancel_that_races_an_ok_end_is_the_one_or_the_other(tmp_path, delay_s):
    """The launch emits a row and ends ok `delay_s` later; flow code cancels the task as the row
    comes. Either the cancel came first: the cancels log holds it and flow code gets it, whatever
    the launch ended with; or the result came first: the cancel is late, records nothing, and flow
    code gets the output. Never a mix, and no process of the launch is left. With the end two
    seconds after the row, the cancel comes first, and the launch is stopped."""
    agent = ProcessAgent({"think": Acts().emits(Row(i=0)).sleeps(delay_s).exits(Note(text="done"))}, home=tmp_path / "agent")

    async def flow():
        pending = think("q")
        said = None
        async for _ in pending:
            said = pending.cancel("enough")
            break
        return said, await outcome(pending)

    report = pipeline(tmp_path, agent).run(flow, run_id="r")
    said, got = report.value
    cancels = [row["key"] for row in rows(report.run_dir / "cancels.jsonl")]
    (row,) = [row for row in rows(report.run_dir / "journal.jsonl") if row["key"] == "think-q"]
    if said:
        assert got == "cancelled: enough" and cancels == ["think-q"] and report.cancelled
        assert row["stop"] in ("cancelled", "completed")  # the attempt as it ended
    else:
        assert got == "done" and cancels == [] and not report.cancelled and row["stop"] == "completed"
    if delay_s >= 2.0:
        (launch,) = agent.launches
        assert said and row["stop"] == "cancelled" and launch.signals[0].cancel == "enough"
    assert agent.alive() == []


@pytest.mark.skipif(
    not sys.platform.startswith("linux"),
    reason="only Linux has a subreaper: elsewhere a process that leaves the launch's group outlives it, a limit of local runs (guide)",
)
def test_no_process_of_an_earlier_attempt_is_alive_as_the_next_one_starts(tmp_path):
    """The first attempt's launch leaves three children behind, two of them in sessions of their own
    and one of those deaf to SIGTERM, and fails; the retry's launch finds none of them alive."""
    leaves = Acts().starts_child().starts_child(session=True).starts_child(session=True, ignores_term=True).fails()
    agent = ProcessAgent({"survey": [leaves, Acts().exits(Note(text="done"))]}, home=tmp_path / "agent")
    report = pipeline(tmp_path, agent).run(lambda: survey("q"), run_id="r")
    assert report.ok and report.results["survey-q"].stop == "completed"
    first, second = agent.launches
    assert len(first.children) == 3 and first.exit_code == 1 and not second.resumed
    assert second.alive_at_start == ()
    assert agent.alive() == []


CARRY = {
    "carried": [
        Acts().emits(Row(i=0)).emits(Row(i=1)).sleeps(600),
        Acts().emits(Row(i=2)).exits(Note(text="three")),
    ]
}


async def carry_flow():
    pending = carried("q")
    return [row.i async for row in pending], (await pending).text


def run_carry(root: str) -> None:
    """The first invocation of the carrying run, in a process of its own that the test kills."""
    agent = ProcessAgent(CARRY, home=Path(root) / "agent")
    pipeline(Path(root), agent).run(carry_flow, run_id="r")


def test_a_run_killed_outright_carries_its_task_s_rows_into_the_resume(tmp_path):
    """The run is killed outright (SIGKILL) while its task's launch has emitted two rows and runs
    on. The resume stops what the killed run left, so its launch finds no process of the earlier one
    alive, and the task goes on from the two rows: its new life begins with copies of them, its
    session is told them, and flow code gets all three rows."""
    agent = ProcessAgent(CARRY, home=tmp_path / "agent")
    here = str(Path(__file__).resolve().parent)
    code = f"import sys; sys.path.insert(0, {here!r}); import test_process_agent as t; t.run_carry({str(tmp_path)!r})"
    run = subprocess.Popen([sys.executable, "-c", code], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        deadline = time.monotonic() + 120
        while not any(len(launch.emitted) == 2 for launch in agent.launches):
            assert run.poll() is None, "the run ended before its task emitted two rows"
            assert time.monotonic() < deadline, "the task never emitted two rows"
            time.sleep(0.1)
    finally:
        os.kill(run.pid, signal.SIGKILL)
        run.wait()

    report = pipeline(tmp_path, agent).run(carry_flow, run_id="r", resume=True)
    assert report.value == ([0, 1, 2], "three")
    life = [row for row in rows(report.run_dir / "emitted" / "carried-q.jsonl") if row.get("life") == 1 and "seq" in row]
    assert [(row["row"]["i"], row.get("from")) for row in life] == [(0, 0), (1, 0), (2, None)]
    killed, resumed = agent.launches
    assert killed.exit_code is None and resumed.n == 2 and resumed.alive_at_start == ()
    assert '{"i": 0}' in resumed.prompt and '{"i": 1}' in resumed.prompt  # told the rows it goes on from
    assert agent.alive() == []
