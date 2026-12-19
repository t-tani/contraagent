"""The survey example's own tests (`flow.py`), as a pipeline's tests are written: on a coding
agent that runs as a process group of its own (`ProcessAgent`), so a test sees what only a real
process shows, such as a launch that a cancel stops; and the steps of a run and of its resume
as flow code observed them (`RunSteps`), which a test replays on a specification of the flow."""

from __future__ import annotations

import sys
from pathlib import Path

import pytest

from contraagent import Pipeline
from contraagent.docs.examples.emitted.flow import Coverage, Finding, Verdict, audit
from contraagent.testing import Acts, ProcessAgent, RunStep, RunSteps, StubAgent, writes


def finding(n: int) -> Finding:
    return Finding(id=f"alpha-{n}", where=f"src/alpha.py:{n}", summary="The file is never closed.")


@pytest.mark.skipif(sys.platform == "win32", reason="the process agent's program is a #! script, which Windows does not start")
def test_audit_stops_the_survey_once_it_has_enough_findings(tmp_path):
    agent = ProcessAgent(
        {
            "survey": Acts().emits(finding(1)).emits(finding(2)).sleeps(600),  # runs until it is stopped
            "verify": Acts().exits(Verdict(real=True, reason="Nothing closes the file.")),
        },
        home=tmp_path / "agent",
    )
    pipeline = Pipeline(None, runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path)
    report = pipeline.run(audit, "alpha", enough=2)
    assert [verdict.real for verdict in report.value] == [True, True]
    (launch,) = agent.launches_of("survey-alpha")
    # The run recorded the cancel before it stopped the launch: the log held it as SIGTERM came.
    assert launch.signals[0].name == "SIGTERM" and launch.signals[0].cancel == "2 findings are enough"
    assert agent.alive() == []  # no process of any launch is left


def verified(run_dir: Path, step: RunStep) -> list[str]:
    """The pipeline's reader of its own files: the findings verified so far, by the outputs written."""
    return sorted(path.stem for path in (run_dir / "out" / "verify").glob("*.json"))


def test_the_steps_of_audit_and_of_its_resume(tmp_path):
    findings = [finding(1), finding(2), finding(3)]
    stub = StubAgent(
        {
            "survey": writes(Coverage(files=["src/alpha.py"]), emits=findings),
            "verify": writes(Verdict(real=True, reason="Nothing closes the file.")),
        }
    )
    pipeline = Pipeline(None, runs_dir=tmp_path / "runs", backends=stub.backends(), cwd=tmp_path)
    with RunSteps(readers={"verified": verified}) as noted:
        pipeline.run(audit, "alpha", enough=2, run_id="audit")
        pipeline.run(audit, "alpha", enough=2, run_id="audit", resume=True)
    calls = [(step.step, step.key) for step in noted.of("audit") if step.step in ("call", "end", "resume")]
    once = [("call", "survey-alpha"), ("call", "verify-alpha-1"), ("call", "verify-alpha-2"), ("end", None)]
    assert calls == [*once, ("resume", None), *once]  # the resume takes the same path
    given = [step for step in noted.steps if step.step == "give" and step.key == "verify-alpha-1"]
    assert [step.stop for step in given] == ["completed", "skipped"]  # the resume skips what was done
    assert "alpha-1" in given[0].read["verified"]  # its output was there as flow code got it
