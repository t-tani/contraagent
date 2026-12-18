"""`contraagent.remember`: a value a Python task's function draws or a piece of work it does once,
which every later run of the task with the same fingerprint gets back instead of doing it again:
a fresh attempt, a resume after the task failed, and each run of a chain that resumes from the
one before. Written with contraagent's public API alone; `test_milestones.py` has a run killed
outright."""

from __future__ import annotations

import json
from pathlib import Path

import pytest

import contraagent
from contraagent import NoCurrentRun, Pipeline, TaskFailed, python_task
from contraagent.testing import StubAgent


class Flaky(Exception):
    pass


class Broken(Exception):
    pass


#: The calls of each remembered function, as the tests count them; what a test sets to make a
#: task's function fail.
drawn: list[str] = []
failing: dict[str, bool] = {}


def draw(name: str) -> dict[str, object]:
    """A value that differs at each call, as a fresh id or the time would."""
    drawn.append(name)
    return {"id": f"{name}-{len(drawn)}", "parts": [1, 2]}


@python_task(retries=2, retry_on=(Flaky,))
def fetch(unit: str, version: int) -> str:
    """Remembers an id, fails as `failing` says, and returns the id."""
    got = contraagent.remember("id", lambda: draw(unit))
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


def remembered(root: Path, run_id: str) -> list[dict[str, object]]:
    """The rows of the remembered values log of the run's one task."""
    [log] = sorted((root / "runs" / run_id / "remembered").glob("*.jsonl"))
    return [json.loads(line) for line in log.read_text(encoding="utf-8").splitlines()]


def test_a_fresh_attempt_gets_the_value_its_first_attempt_remembered(tmp_path):
    failing["flaky"] = True
    report = pipeline(tmp_path).run(flow, run_id="r")
    assert report.value == "a-1" and drawn == ["a"]  # drawn once, by the first attempt
    [row] = remembered(tmp_path, "r")
    assert (row["name"], row["value"], row["attempt"]) == ("id", {"id": "a-1", "parts": [1, 2]}, 0)


def test_a_resume_and_each_run_that_resumes_from_another_get_the_value_back(tmp_path):
    failing["broken"] = True
    assert pipeline(tmp_path).run(flow, run_id="r").value.startswith("failed:")
    assert pipeline(tmp_path).run(flow, run_id="r", resume=True).value.startswith("failed:")  # the resume runs it again
    assert pipeline(tmp_path).run(flow, run_id="r2", resume_from="r").value.startswith("failed:")
    failing["broken"] = False
    assert pipeline(tmp_path).run(flow, run_id="r3", resume_from="r2").value == "a-1"
    assert drawn == ["a"]  # four runs of the task, one call of the function
    assert [row["value"] for row in remembered(tmp_path, "r3")] == [{"id": "a-1", "parts": [1, 2]}]


def test_another_fingerprint_does_the_work_again_and_keeps_its_own(tmp_path):
    failing["broken"] = True
    pipeline(tmp_path).run(flow, run_id="r")
    failing["broken"] = False
    assert pipeline(tmp_path).run(flow, 2, run_id="r", resume=True).value == "a-2"  # another param, another fingerprint
    assert pipeline(tmp_path).run(flow, 1, run_id="r2", resume_from="r").value == "a-1"  # the first one's again
    rows = remembered(tmp_path, "r2")
    assert len({row["fingerprint"] for row in rows}) == 2 and drawn == ["a", "a"]


@python_task(retries=1, retry_on=(Flaky,))
def unlucky(unit: str) -> int:
    """Its first call of `fn` raises: nothing is remembered, and the fresh attempt calls it again."""

    def once() -> int:
        drawn.append(unit)
        if len(drawn) == 1:
            raise Flaky("the work failed")
        return len(drawn)

    return contraagent.remember("count", once)


def test_a_function_that_raises_keeps_nothing_and_the_next_run_calls_it_again(tmp_path):
    async def run() -> int:
        return await unlucky("u")

    assert pipeline(tmp_path).run(run, run_id="r").value == 2 and drawn == ["u", "u"]


@python_task
def wrong(unit: str) -> str:
    for value in [(1, 2), {1: "a"}, float("nan"), object()]:
        with pytest.raises(TypeError):
            contraagent.remember(f"{unit}", lambda value=value: value)
    with pytest.raises(ValueError):
        contraagent.remember("", lambda: 1)
    return "checked"


def test_a_value_that_is_not_json_is_refused_and_nothing_kept(tmp_path):
    async def run() -> str:
        with pytest.raises(NoCurrentRun):
            contraagent.remember("in the flow", lambda: 1)
        return await wrong("w")

    assert pipeline(tmp_path).run(run, run_id="r").value == "checked"
    assert not list((tmp_path / "runs" / "r").glob("remembered/*.jsonl"))


def test_the_remember_example_creates_one_draft_across_a_fresh_attempt_and_a_resume(tmp_path, monkeypatch):
    from contraagent.docs.examples.remember import flow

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
