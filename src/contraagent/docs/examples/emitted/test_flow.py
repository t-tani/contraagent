"""The survey example's own tests (`flow.py`), as a pipeline's tests are written: on a coding
agent that runs as a process group of its own (`ProcessAgent`), so a test sees what only a real
process shows, such as a launch that a cancel stops."""

from __future__ import annotations

import sys

import pytest

from contraagent import Pipeline
from contraagent.docs.examples.emitted.flow import Finding, Verdict, audit
from contraagent.testing import Acts, ProcessAgent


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
    assert launch.signals[0].name == "SIGTERM" and launch.signals[0].cancel == "unawaited"
    assert agent.alive() == []  # no process of any launch is left
