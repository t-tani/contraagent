"""`contraagent.milestone`: the points a Python task's function reaches and names, which
`contraagent.testing.RunSteps` notes among the run's other steps, as a pipeline's own tests use
them to align a model of a task's work with what the run did: across a retry, and across a run
killed outright (SIGKILL) and its resume, beside an agent task that a real process runs, where the
value the task remembered (`contraagent.remember`) before the kill comes back. Written with
contraagent's public API alone."""

from __future__ import annotations

import os
import signal
import subprocess
import sys
import time
from pathlib import Path

import pytest
from pydantic import BaseModel

import contraagent
from contraagent import NoCurrentRun, Pipeline, agent_task, python_task
from contraagent.testing import Acts, ProcessAgent, RunStep, RunSteps, StubAgent


class Row(BaseModel):
    i: int


class Note(BaseModel):
    text: str


class Flaky(Exception):
    pass


tries: list[int] = []


@python_task(emits=Row, retries=1, retry_on=(Flaky,))
def count(unit: str) -> int:
    """Reaches `began`, emits its one row unless an earlier attempt did, reaches `emitted`; its
    first attempt then fails and is retried."""
    contraagent.milestone("began", {"unit": unit})
    if not contraagent.emitted():
        contraagent.emit(Row(i=0))
    contraagent.milestone("emitted", {"rows": len(contraagent.emitted())})
    tries.append(1)
    if len(tries) == 1:
        raise Flaky("the first attempt fails")
    return len(tries)


def test_each_attempt_reaches_its_milestones_under_its_own_number(tmp_path):
    tries.clear()

    async def flow() -> int:
        with pytest.raises(NoCurrentRun):
            contraagent.milestone("in the flow")  # only a Python task reaches a milestone
        return await count("u")

    with RunSteps() as noted:
        report = Pipeline(None, runs_dir=tmp_path / "runs", backends=StubAgent({}).backends(), progress=lambda line: None).run(
            flow, run_id="r"
        )
    assert report.value == 2
    reached = [(s.milestone, s.attempt, s.emitted, s.facts) for s in noted.steps if s.step == "milestone"]
    assert reached == [
        ("began", 0, 0, {"unit": "u"}),
        ("emitted", 0, 1, {"rows": 1}),
        ("began", 1, 1, {"unit": "u"}),  # the row of the first attempt stays emitted
        ("emitted", 1, 1, {"rows": 1}),
    ]
    assert {s.key for s in noted.steps if s.step == "milestone"} == {"python:count-u"}
    # Each attempt starts, reaches its milestones and finishes; the last one's result is given after.
    course = [(s.step, s.attempt, s.milestone or s.stop) for s in noted.steps if s.step in ("started", "milestone", "finished", "give")]
    assert [c for c in course if c[0] != "give" or c[2] is not None] == [
        ("started", 0, None),
        ("milestone", 0, "began"),
        ("milestone", 0, "emitted"),
        ("finished", 0, "error"),
        ("started", 1, None),
        ("milestone", 1, "began"),
        ("milestone", 1, "emitted"),
        ("finished", 1, "completed"),
        ("give", 1, "completed"),
    ]


# --- a run killed outright -------------------------------------------------------------------

think = agent_task("think", instructions="Think.", output=Note, emits=Row, table={"max_turns": 5, "timeout_s": 300})

#: The agent task's launches: the first emits a row and runs on until the run is killed, the
#: resume's writes its output.
THINK = {"think": [Acts().emits(Row(i=0)).sleeps(600), Acts().exits(Note(text="done"))]}


def draw(gate: str) -> str:
    """A value that differs at each call, noted beside `gate`, as a fresh id would."""
    with open(f"{gate}.drawn", "a", encoding="utf-8") as f:
        f.write("drawn\n")
    return os.urandom(4).hex()


@python_task(emits=Row)
def build(unit: str, gate: str) -> str:
    """Remembers an id, reaches `prepared`, emits its row unless its life holds it, waits until
    `gate` exists, and reaches `built`."""
    token = contraagent.remember("token", lambda: draw(gate))
    contraagent.milestone("prepared", {"unit": unit, "token": token})
    if not contraagent.emitted():
        contraagent.emit(Row(i=0))
    while not Path(gate).exists():
        time.sleep(0.05)
    contraagent.milestone("built", {"rows": len(contraagent.emitted())})
    return token


async def build_flow(gate: str) -> tuple[str, str]:
    thinking = think("q")
    built = build("b", gate)
    return (await thinking).text, await built


def pipeline(root: Path, agent: ProcessAgent) -> Pipeline:
    return Pipeline(None, runs_dir=root / "runs", backends=agent.backends(), cwd=root, progress=lambda line: None)


def run_killed(root: str) -> None:
    """The first invocation, in a process of its own that the test kills."""
    agent = ProcessAgent(THINK, home=Path(root) / "agent")
    with RunSteps(path=Path(root) / "steps.jsonl"):
        pipeline(Path(root), agent).run(build_flow, str(Path(root) / "gate"), run_id="r")


def noted(path: Path) -> list[RunStep]:
    return [RunStep.model_validate_json(line) for line in path.read_text(encoding="utf-8").splitlines() if line]


@pytest.mark.skipif(sys.platform == "win32", reason="the process agent's program is a #! script, which Windows does not start")
def test_a_run_killed_outright_and_resumed_reaches_the_milestones_of_its_task_again(tmp_path):
    """The run is killed outright while its Python task waits after `prepared` and its agent task's
    launch runs. The steps file holds what it made up to the kill and no `end`; the resume names
    both tasks as cut, and the Python task starts over from attempt 0: it gets back the id it
    remembered before the kill without drawing another, reaches `prepared` again, its new life
    holding the row it carried, then `built`."""
    agent = ProcessAgent(THINK, home=tmp_path / "agent")
    steps = tmp_path / "steps.jsonl"
    here = str(Path(__file__).resolve().parent)
    code = f"import sys; sys.path.insert(0, {here!r}); import test_milestones as t; t.run_killed({str(tmp_path)!r})"
    run = subprocess.Popen([sys.executable, "-c", code], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        deadline = time.monotonic() + 120
        while not (steps.exists() and any(s.milestone == "prepared" for s in noted(steps)) and any(lc.emitted for lc in agent.launches)):
            assert run.poll() is None, "the run ended before its tasks got under way"
            assert time.monotonic() < deadline, "the tasks never got under way"
            time.sleep(0.1)
    finally:
        os.kill(run.pid, signal.SIGKILL)
        run.wait()
    killed = noted(steps)
    assert killed[0].step == "start" and "end" not in [s.step for s in killed]
    attempts = {(s.step, s.key, s.attempt) for s in killed if s.step in ("started", "finished")}
    assert attempts == {("started", "think-q", 0), ("started", "python:build-b", 0)}  # both cut: neither finished
    [prepared] = [s for s in killed if s.step == "milestone"]
    assert (prepared.milestone, prepared.attempt, prepared.emitted) == ("prepared", 0, 0)
    token = (prepared.facts or {})["token"]

    (tmp_path / "gate").touch()
    with RunSteps(path=steps):
        report = pipeline(tmp_path, agent).run(build_flow, str(tmp_path / "gate"), run_id="r", resume=True)
    assert report.value == ("done", token)
    assert (tmp_path / "gate.drawn").read_text(encoding="utf-8") == "drawn\n"  # one draw, before the kill
    after = noted(steps)[len(killed) :]
    assert after[0].step == "resume" and after[0].unfinished == ("python:build-b", "think-q")
    assert [(s.milestone, s.attempt, s.emitted, s.facts) for s in after if s.step == "milestone"] == [
        ("prepared", 0, 1, {"unit": "b", "token": token}),  # its new life began with the row it carried
        ("built", 0, 1, {"rows": 1}),
    ]
    finished = [(s.key, s.attempt, s.stop) for s in after if s.step == "finished"]
    assert sorted(finished) == [("python:build-b", 0, "completed"), ("think-q", 0, "completed")]
    assert after[-1].step == "end" and after[-1].cut is False
    assert agent.alive() == []
