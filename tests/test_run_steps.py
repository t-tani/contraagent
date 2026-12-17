"""`contraagent.testing.RunSteps`, as a pipeline's own tests use it to record its runs and replay
them on a specification of its own flow: the run steps of a run on the stub agent, of its resume
and of a run that resumes from it, one row for each step in the order flow code saw them, with what
the pipeline's own reader read of its files after each. Written with contraagent's public API
alone."""

from __future__ import annotations

import asyncio
import json
from pathlib import Path
from typing import Any

import pytest
from pydantic import BaseModel

import contraagent
from contraagent import Pipeline, agent_task, python_task
from contraagent.testing import RunStep, RunSteps, StubAgent, writes


class Finding(BaseModel):
    id: str


class Coverage(BaseModel):
    files: int


class Verdict(BaseModel):
    real: bool


survey = agent_task("survey", instructions="Survey ${unit}.", output=Coverage, emits=Finding, max_turns=5, timeout_s=60)
verify = agent_task("verify", instructions="Verify the finding ${unit}.", output=Verdict, max_turns=5, timeout_s=60)


@python_task
def tally(unit: str, real: int) -> int:
    """The pipeline's own document of what the audit found."""
    contraagent.save("tally", {"unit": unit, "real": real})
    return real


async def audit(unit: str, enough: int = 2) -> list[bool]:
    """The first `enough` findings of the survey of `unit`, each verified as it comes."""
    surveying = survey(unit)
    surveying.notify("Look at the parser first.", id="parser")
    contraagent.deadline(3600)  # when the audit should be done; the flow does not wait for it
    checks = []
    async with contraagent.arrivals(surveying.emitted()) as arrived:
        async for _, finding in arrived:
            checks.append(verify(finding.id))
            if len(checks) == enough:
                break
    surveying.cancel("enough findings")
    verdicts = [(await check).real for check in checks]
    await tally(unit, sum(verdicts))
    return verdicts


def read_tally(run_dir: Path, step: RunStep) -> Any:
    """The pipeline's reader of its own document, after each step: None while there is none."""
    path = run_dir / "pipeline" / "tally.json"
    return json.loads(path.read_text(encoding="utf-8")) if path.exists() else None


def agent() -> StubAgent:
    findings = [Finding(id="a"), Finding(id="b"), Finding(id="c")]
    return StubAgent({"survey": writes(Coverage(files=3), emits=findings), "verify": writes(Verdict(real=True))})


def pipeline(root: Path, stub: StubAgent) -> Pipeline:
    return Pipeline(None, runs_dir=root / "runs", backends=stub.backends(), cwd=root, log=lambda line: None)


def test_the_steps_of_a_run_and_its_resume_come_one_row_each_in_the_order_flow_code_saw_them(tmp_path):
    stub = agent()
    with RunSteps(readers={"tally": read_tally}, path=tmp_path / "steps.jsonl") as noted:
        first = pipeline(tmp_path, stub).run(audit, "alpha", run_id="r")
        again = pipeline(tmp_path, stub).run(audit, "alpha", run_id="r", resume=True)
    assert first.value == again.value == [True, True]
    steps = noted.of("r")
    assert steps == noted.steps  # one run: its steps are every step noted
    written = (tmp_path / "steps.jsonl").read_text(encoding="utf-8").splitlines()
    assert [RunStep.model_validate_json(line) for line in written] == steps  # each appended as it was noted
    names = [s.step for s in steps]
    end = names.index("end")
    assert names[end + 1] == "resume" and names[-1] == "end" and names.count("end") == 2
    assert all(s.cut is False for s in steps if s.step == "end")

    for invocation in (steps[: end + 1], steps[end + 1 :]):
        what = [(s.step, s.key) for s in invocation if s.step in ("call", "notify", "deadline", "arrival", "cancel")]
        assert what == [
            ("call", "survey-alpha"),
            ("notify", "survey-alpha"),
            ("deadline", None),
            ("arrival", "survey-alpha"),
            ("call", "verify-a"),
            ("arrival", "survey-alpha"),
            ("call", "verify-b"),
            ("cancel", "survey-alpha"),
            ("call", "python:tally-alpha"),
        ]
        call = next(s for s in invocation if s.step == "call")
        assert (call.step, call.kind, call.unit, call.flow_call) == ("call", "survey", "alpha", "0")
        notice = next(s for s in invocation if s.step == "notify")
        assert (notice.text, notice.notice_id) == ("Look at the parser first.", "parser")
        items = [s for s in invocation if s.step == "arrival"]
        rows = [{"key": "survey-alpha", "row": 0}, {"key": "survey-alpha", "row": 1}]
        assert [(s.arrivals, s.place, s.item) for s in items] == [(0, 0, rows[0]), (0, 1, rows[1])]
        # Each item reached flow code after the driver gave it the row.
        for item in items:
            given = next(i for i, s in enumerate(invocation) if s.step == "give" and s.key == "survey-alpha" and s.row == item.item["row"])
            assert given < invocation.index(item)
        results = {s.key: (s.stop, s.ok) for s in invocation if s.step == "give" and s.row is None}
        assert results["verify-a"][1] and results["verify-b"][1] and results["python:tally-alpha"][1]

    # The resume gives the deadline the time the first invocation recorded, and the tasks it skips.
    deadlines = [s.time for s in steps if s.step == "deadline"]
    assert len(deadlines) == 2 and deadlines[0] == deadlines[1] and deadlines[0] is not None
    resumed = {s.key: s.stop for s in steps[end + 1 :] if s.step == "give" and s.row is None}
    assert resumed["verify-a"] == resumed["verify-b"] == resumed["python:tally-alpha"] == "skipped"

    # What flow code got of the cancel is what the cancels log holds.
    cancel = next(s for s in steps if s.step == "cancel")
    log = tmp_path / "runs" / "r" / "cancels.jsonl"
    logged = log.read_text(encoding="utf-8").splitlines() if log.exists() else []
    assert cancel.recorded == bool(logged) and cancel.reason == "enough findings"
    survey_given = next(s for s in steps[:end] if s.step == "give" and s.key == "survey-alpha" and s.row is None)
    assert survey_given.stop == ("cancelled" if cancel.recorded else "completed")

    # The reader read the pipeline's document after each step: there from the result of tally on.
    tallied = next(i for i, s in enumerate(steps) if s.step == "give" and s.key == "python:tally-alpha")
    assert all(s.read["tally"] is None for s in steps[: names.index("call", names.index("arrival"))])
    assert steps[tallied].read["tally"] == {"unit": "alpha", "real": 2}
    assert all(s.read["tally"] == {"unit": "alpha", "real": 2} for s in steps[tallied:])


def test_a_run_that_resumes_from_another_begins_with_its_resume(tmp_path):
    stub = agent()
    pipeline(tmp_path, stub).run(audit, "alpha", run_id="r")
    with RunSteps() as noted:
        report = pipeline(tmp_path, stub).run(audit, "alpha", run_id="r2", resume_from="r")
    assert report.value == [True, True] and {s.run_id for s in noted.steps} == {"r2"}
    first = noted.steps[0]
    assert (first.step, first.resumed_from, first.unfinished) == ("resume", "r", ())
    assert noted.steps[-1].step == "end"
    assert {s.key: s.stop for s in noted.steps if s.step == "give" and s.row is None}["verify-a"] == "skipped"


def test_a_run_that_an_interrupt_ends_ends_cut_and_its_resume_names_what_it_cut(tmp_path):
    stopping = [True]

    @python_task
    def wait(unit: str) -> str:
        if stopping[0]:
            raise KeyboardInterrupt  # the run ends as Ctrl-C ends it, while the task runs
        return unit

    async def flow() -> str:
        return await wait("w")

    with RunSteps() as noted:
        with pytest.raises(KeyboardInterrupt):
            pipeline(tmp_path, agent()).run(flow, run_id="r")
        stopping[0] = False
        again = pipeline(tmp_path, agent()).run(flow, run_id="r", resume=True)
    assert again.value == "w"
    names = [s.step for s in noted.steps]
    end = names.index("end")
    assert noted.steps[end].cut is True and "KeyboardInterrupt" in (noted.steps[end].error or "")
    resume = noted.steps[end + 1]
    assert resume.step == "resume" and resume.unfinished == ("python:wait-w",)


def test_a_refused_task_call_is_a_step_with_the_error_flow_code_got(tmp_path):
    async def flow() -> str:
        verify("a")

        async def other() -> str:
            try:
                verify("a")  # the key of a task another flow call created: the graph refuses it
            except ValueError as exc:
                return str(exc)
            return ""

        return await asyncio.create_task(other())

    with RunSteps() as noted:
        report = pipeline(tmp_path, agent()).run(flow, run_id="r")
    first, refused = [s for s in noted.steps if s.step == "call"]
    assert (first.key, first.flow_call, first.error) == ("verify-a", "0", None)
    assert (refused.flow_call, refused.error) == ("0.1", f"ValueError: {report.value}")


def test_a_reader_that_raises_fails_the_recorder_as_it_is_left_and_the_run_goes_on(tmp_path):
    def broken(run_dir: Path, step: RunStep) -> Any:
        raise OSError("cannot read")

    with pytest.raises(RuntimeError, match="a reader of RunSteps raised: OSError: cannot read"):
        with RunSteps(readers={"broken": broken}) as noted:
            report = pipeline(tmp_path, agent()).run(audit, "alpha", run_id="r")
    assert report.value == [True, True] and noted.steps and all("broken" not in s.read for s in noted.steps)


def test_a_recorder_that_was_left_notes_nothing_more(tmp_path):
    with RunSteps() as noted:
        pass
    with RunSteps() as other:
        pipeline(tmp_path, agent()).run(audit, "alpha", run_id="r")
    assert noted.steps == [] and other.steps
