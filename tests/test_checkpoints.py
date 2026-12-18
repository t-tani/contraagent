"""`contraagent.checkpoint`: a value a Python task's function draws or a piece of work it does once,
which every later run of the task with the same fingerprint gets back from the record instead of
doing it again: a fresh attempt, a resume after the task failed, each run of a chain that resumes
from the one before, and a run killed outright (SIGKILL) and resumed. Each call is a run step that
`contraagent.testing.RunSteps` notes, which says whether the value came from the record. Written
with contraagent's public API alone."""

from __future__ import annotations

import json
import os
import signal
import subprocess
import sys
import time
from pathlib import Path

import pytest
from pydantic import BaseModel

import contraagent
from contraagent import NoCurrentRun, Pipeline, TaskFailed, agent_task, python_task
from contraagent.testing import Acts, ProcessAgent, RunStep, RunSteps, StubAgent


class Flaky(Exception):
    pass


class Broken(Exception):
    pass


#: The calls of each checkpoint's function, as the tests count them; what a test sets to make a
#: task's function fail.
drawn: list[str] = []
failing: dict[str, bool] = {}


def draw(name: str) -> dict[str, object]:
    """A value that differs at each call, as a fresh id or the time would."""
    drawn.append(name)
    return {"id": f"{name}-{len(drawn)}", "parts": [1, 2]}


@python_task(retries=2, retry_on=(Flaky,))
def fetch(unit: str, version: int) -> str:
    """Draws an id once, fails as `failing` says, and returns the id."""
    got = contraagent.checkpoint("id", lambda: draw(unit))
    if failing.get("flaky"):
        failing["flaky"] = False
        raise Flaky("a fresh attempt cures it")
    if failing.get("broken"):
        raise Broken("the task fails")
    return str(got["id"])


def pipeline(root: Path) -> Pipeline:
    return Pipeline(None, runs_dir=root / "runs", backends=StubAgent({}).backends(), progress=lambda line: None)


async def flow(version: int = 1) -> str:
    try:
        return await fetch("a", version)
    except TaskFailed as failed:
        return f"failed: {failed.result.reason}"


@pytest.fixture(autouse=True)
def fresh() -> None:
    drawn.clear()
    failing.clear()


def recorded(root: Path, run_id: str) -> list[dict[str, object]]:
    """The rows of the checkpoints log of the run's one task."""
    [log] = sorted((root / "runs" / run_id / "checkpoints").glob("*.jsonl"))
    return [json.loads(line) for line in log.read_text(encoding="utf-8").splitlines()]


def made(noted: RunSteps) -> list[tuple[str | None, int | None, object, bool | None]]:
    """Each `checkpoint` step: its name, its attempt, its value and whether it came from the record."""
    return [(s.checkpoint, s.attempt, s.value, s.from_record) for s in noted.steps if s.step == "checkpoint"]


def test_a_fresh_attempt_gets_the_value_its_first_attempt_recorded(tmp_path):
    failing["flaky"] = True
    with RunSteps() as noted:
        report = pipeline(tmp_path).run(flow, run_id="r")
    assert report.value == "a-1" and drawn == ["a"]  # drawn once, by the first attempt
    [row] = recorded(tmp_path, "r")
    assert (row["name"], row["value"], row["attempt"]) == ("id", {"id": "a-1", "parts": [1, 2]}, 0)
    value = {"id": "a-1", "parts": [1, 2]}
    assert made(noted) == [("id", 0, value, False), ("id", 1, value, True)]
    assert {s.fingerprint for s in noted.steps if s.step == "checkpoint"} == {row["fingerprint"]}


def test_a_resume_and_each_run_that_resumes_from_another_get_the_value_back(tmp_path):
    failing["broken"] = True
    assert pipeline(tmp_path).run(flow, run_id="r").value.startswith("failed:")
    assert pipeline(tmp_path).run(flow, run_id="r", resume=True).value.startswith("failed:")  # the resume runs it again
    assert pipeline(tmp_path).run(flow, run_id="r2", resume_from="r").value.startswith("failed:")
    failing["broken"] = False
    with RunSteps() as noted:
        assert pipeline(tmp_path).run(flow, run_id="r3", resume_from="r2").value == "a-1"
    assert drawn == ["a"]  # four runs of the task, one call of the function
    assert [row["value"] for row in recorded(tmp_path, "r3")] == [{"id": "a-1", "parts": [1, 2]}]
    assert made(noted) == [("id", 0, {"id": "a-1", "parts": [1, 2]}, True)]


def test_another_fingerprint_does_the_work_again_and_records_its_own(tmp_path):
    failing["broken"] = True
    pipeline(tmp_path).run(flow, run_id="r")
    failing["broken"] = False
    assert pipeline(tmp_path).run(flow, 2, run_id="r", resume=True).value == "a-2"  # another param, another fingerprint
    assert pipeline(tmp_path).run(flow, 1, run_id="r2", resume_from="r").value == "a-1"  # the first one's again
    rows = recorded(tmp_path, "r2")
    assert len({row["fingerprint"] for row in rows}) == 2 and drawn == ["a", "a"]


@python_task(retries=1, retry_on=(Flaky,))
def unlucky(unit: str) -> int:
    """Its first call of `fn` raises: nothing is recorded, and the fresh attempt calls it again."""

    def once() -> int:
        drawn.append(unit)
        if len(drawn) == 1:
            raise Flaky("the work failed")
        return len(drawn)

    return contraagent.checkpoint("count", once)


def test_a_function_that_raises_records_nothing_and_the_next_run_calls_it_again(tmp_path):
    async def run() -> int:
        return await unlucky("u")

    with RunSteps() as noted:
        assert pipeline(tmp_path).run(run, run_id="r").value == 2 and drawn == ["u", "u"]
    assert made(noted) == [("count", 0, None, False), ("count", 1, 2, False)]
    raised = next(s for s in noted.steps if s.step == "checkpoint")
    assert raised.error == "Flaky: the work failed"


@python_task
def wrong(unit: str) -> str:
    for value in [(1, 2), {1: "a"}, float("nan"), object()]:
        with pytest.raises(TypeError):
            contraagent.checkpoint(f"{unit}", lambda value=value: value)
    with pytest.raises(ValueError):
        contraagent.checkpoint("", lambda: 1)
    return "checked"


def test_a_value_that_is_not_json_is_refused_and_nothing_recorded(tmp_path):
    async def run() -> str:
        with pytest.raises(NoCurrentRun):
            contraagent.checkpoint("in the flow", lambda: 1)  # only a Python task makes a checkpoint
        return await wrong("w")

    with RunSteps() as noted:
        assert pipeline(tmp_path).run(run, run_id="r").value == "checked"
    assert not list((tmp_path / "runs" / "r").glob("checkpoints/*.jsonl"))
    refused = [s for s in noted.steps if s.step == "checkpoint"]
    assert len(refused) == 4 and all(s.error and s.error.startswith("TypeError") and s.from_record is False for s in refused)


def test_the_checkpoint_example_creates_one_draft_across_a_fresh_attempt_and_a_resume(tmp_path, monkeypatch):
    from contraagent.docs.examples.checkpoint import flow

    desk = flow.Desk()
    monkeypatch.setattr(flow, "desk", desk)
    real = desk.send

    def drops(draft: str) -> str:
        desk.line_up = False  # every attempt of this invocation loses the line
        return real(draft)

    monkeypatch.setattr(desk, "send", drops)
    first = pipeline(tmp_path).run(flow.reports, ["caching"], run_id="r")
    assert not first.ok and list(desk.drafts) == ["draft-1"]  # three attempts, one draft

    monkeypatch.setattr(desk, "send", real)
    desk.line_up = True
    again = pipeline(tmp_path).run(flow.reports, ["caching"], run_id="r", resume=True)
    assert again.value == ["published draft-1"] and list(desk.drafts) == ["draft-1"] and desk.sent == ["draft-1"]


# --- the steps of the checkpoints, beside the rows a task emits --------------------------------


class Row(BaseModel):
    i: int


class Note(BaseModel):
    text: str


tries: list[int] = []


@python_task(emits=Row, retries=1, retry_on=(Flaky,))
def count(unit: str) -> int:
    """Makes `began`, emits its one row unless an earlier attempt did, makes `emitted`; its first
    attempt then fails and is retried."""
    contraagent.checkpoint("began", lambda: {"unit": unit})
    if not contraagent.emitted():
        contraagent.emit(Row(i=0))
    contraagent.checkpoint("emitted", lambda: {"rows": len(contraagent.emitted())})
    tries.append(1)
    if len(tries) == 1:
        raise Flaky("the first attempt fails")
    return len(tries)


def test_each_attempt_makes_its_checkpoints_under_its_own_number(tmp_path):
    tries.clear()

    async def run() -> int:
        return await count("u")

    with RunSteps() as noted:
        report = pipeline(tmp_path).run(run, run_id="r")
    assert report.value == 2
    steps = [(s.checkpoint, s.attempt, s.emitted, s.value, s.from_record) for s in noted.steps if s.step == "checkpoint"]
    assert steps == [
        ("began", 0, 0, {"unit": "u"}, False),
        ("emitted", 0, 1, {"rows": 1}, False),
        ("began", 1, 1, {"unit": "u"}, True),  # the row of the first attempt stays emitted
        ("emitted", 1, 1, {"rows": 1}, True),
    ]
    assert {s.key for s in noted.steps if s.step == "checkpoint"} == {"python:count-u"}
    # Each attempt starts, makes its checkpoints and finishes; the last one's result is given after.
    course = [(s.step, s.attempt, s.checkpoint or s.stop) for s in noted.steps if s.step in ("started", "checkpoint", "finished", "give")]
    assert [c for c in course if c[0] != "give" or c[2] is not None] == [
        ("started", 0, None),
        ("checkpoint", 0, "began"),
        ("checkpoint", 0, "emitted"),
        ("finished", 0, "error"),
        ("started", 1, None),
        ("checkpoint", 1, "began"),
        ("checkpoint", 1, "emitted"),
        ("finished", 1, "completed"),
        ("give", 1, "completed"),
    ]


# --- a run killed outright -------------------------------------------------------------------

think = agent_task("think", instructions="Think.", output=Note, emits=Row, table={"max_turns": 5, "timeout_s": 300})

#: The agent task's launches: the first emits a row and runs on until the run is killed, the
#: resume's writes its output.
THINK = {"think": [Acts().emits(Row(i=0)).sleeps(600), Acts().exits(Note(text="done"))]}


def draw_token(gate: str) -> str:
    """A value that differs at each call, noted beside `gate`, as a fresh id would."""
    with open(f"{gate}.drawn", "a", encoding="utf-8") as f:
        f.write("drawn\n")
    return os.urandom(4).hex()


@python_task(emits=Row)
def build(unit: str, gate: str) -> str:
    """Draws a token once, emits its row unless its life holds it, waits until `gate` exists, and
    makes `built`."""
    token = contraagent.checkpoint("token", lambda: draw_token(gate))
    if not contraagent.emitted():
        contraagent.emit(Row(i=0))
    while not Path(gate).exists():
        time.sleep(0.05)
    contraagent.checkpoint("built", lambda: {"rows": len(contraagent.emitted())})
    return token


async def build_flow(gate: str) -> tuple[str, str]:
    thinking = think("q")
    built = build("b", gate)
    return (await thinking).text, await built


def process_pipeline(root: Path, agent: ProcessAgent) -> Pipeline:
    return Pipeline(None, runs_dir=root / "runs", backends=agent.backends(), cwd=root, progress=lambda line: None)


def run_killed(root: str) -> None:
    """The first invocation, in a process of its own that the test kills."""
    agent = ProcessAgent(THINK, home=Path(root) / "agent")
    with RunSteps(path=Path(root) / "steps.jsonl"):
        process_pipeline(Path(root), agent).run(build_flow, str(Path(root) / "gate"), run_id="r")


def noted_in(path: Path) -> list[RunStep]:
    return [RunStep.model_validate_json(line) for line in path.read_text(encoding="utf-8").splitlines() if line]


@pytest.mark.skipif(sys.platform == "win32", reason="the process agent's program is a #! script, which Windows does not start")
def test_a_run_killed_outright_and_resumed_gets_its_checkpoints_back(tmp_path):
    """The run is killed outright while its Python task waits after `token` and its agent task's
    launch runs. The steps file holds what it made up to the kill and no `end`; the resume names
    both tasks as cut, and the Python task starts over from attempt 0: it gets back the token it
    recorded before the kill from the record, without drawing another, its new life holding the
    row it carried, then makes `built`."""
    agent = ProcessAgent(THINK, home=tmp_path / "agent")
    steps = tmp_path / "steps.jsonl"
    here = str(Path(__file__).resolve().parent)
    code = f"import sys; sys.path.insert(0, {here!r}); import test_checkpoints as t; t.run_killed({str(tmp_path)!r})"
    run = subprocess.Popen([sys.executable, "-c", code], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        deadline = time.monotonic() + 120
        while not (steps.exists() and any(s.checkpoint == "token" for s in noted_in(steps)) and any(lc.emitted for lc in agent.launches)):
            assert run.poll() is None, "the run ended before its tasks got under way"
            assert time.monotonic() < deadline, "the tasks never got under way"
            time.sleep(0.1)
    finally:
        os.kill(run.pid, signal.SIGKILL)
        run.wait()
    killed = noted_in(steps)
    assert killed[0].step == "start" and "end" not in [s.step for s in killed]
    attempts = {(s.step, s.key, s.attempt) for s in killed if s.step in ("started", "finished")}
    assert attempts == {("started", "think-q", 0), ("started", "python:build-b", 0)}  # both cut: neither finished
    [token] = [s for s in killed if s.step == "checkpoint"]
    assert (token.checkpoint, token.attempt, token.emitted, token.from_record) == ("token", 0, 0, False)

    (tmp_path / "gate").touch()
    with RunSteps(path=steps):
        report = process_pipeline(tmp_path, agent).run(build_flow, str(tmp_path / "gate"), run_id="r", resume=True)
    assert report.value == ("done", token.value)
    assert (tmp_path / "gate.drawn").read_text(encoding="utf-8") == "drawn\n"  # one draw, before the kill
    after = noted_in(steps)[len(killed) :]
    assert after[0].step == "resume" and after[0].unfinished == ("python:build-b", "think-q")
    assert [(s.checkpoint, s.attempt, s.emitted, s.value, s.from_record) for s in after if s.step == "checkpoint"] == [
        ("token", 0, 1, token.value, True),  # its new life began with the row it carried
        ("built", 0, 1, {"rows": 1}, False),
    ]
    finished = [(s.key, s.attempt, s.stop) for s in after if s.step == "finished"]
    assert sorted(finished) == [("python:build-b", 0, "completed"), ("think-q", 0, "completed")]
    assert after[-1].step == "end" and after[-1].cut is False
    assert agent.alive() == []
