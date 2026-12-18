"""A run whose task emits rows and is sent notices, for the monitor's task page.

    uv run python web/e2e/survey.py    # writes demo-runs/survey in the current directory

It runs the `steer` flow of the `emitted` example (`contraagent docs tasks`, Rows a task
emits while it runs) on the stub agent. The survey of `billing` emits three findings; a
person sends it a notice while it runs, which its session is handed after a turn's tool
calls; the flow verifies each finding and tells the survey of the one that is not real.
"""

import subprocess
import sys
from pathlib import Path

from contraagent import Pipeline
from contraagent._internal.runs import notices
from contraagent.config import PipelineConfig
from contraagent.docs.examples.emitted.flow import Coverage, Finding, Verdict, steer
from contraagent.testing import StubAgent, writes

FINDINGS = [
    Finding(id="f1", where="src/db.py:41", summary="The connection is never closed when the query raises."),
    Finding(id="f2", where="src/db.py:88", summary="The retry loop sleeps while it holds the lock."),
    Finding(id="f3", where="src/api.py:12", summary="The token is written to the log."),
]


def surveys(launch):
    """Sends the task a person's notice (`contraagent notice send`), hands it to the session as
    the hook after a turn does, then emits the findings and writes the coverage."""
    log, session = launch.launch.env["CONTRAAGENT_NOTICES"], launch.launch.env["CONTRAAGENT_SESSION"]
    text = "Look at the tests too; the cache module has none."
    send = [sys.executable, "-m", "contraagent", "notice", "send", str(Path(log).parents[1]), launch.key, text]
    subprocess.run(send, check=True, capture_output=True)
    notices.take(log, session, "turn")
    return writes(Coverage(files=["src/db.py", "src/api.py"]), emits=FINDINGS)


def verifies(launch):
    real = launch.unit != "f2"
    return writes(Verdict(real=real, reason="It is real." if real else "The lock is released before the sleep."))


def main() -> None:
    agent = StubAgent({"survey": surveys, "verify": verifies})
    report = Pipeline(PipelineConfig({}), runs_dir="demo-runs", backends=agent.backends()).run(steer, "billing", run_id="survey")
    assert report.ok, report.failed


if __name__ == "__main__":
    main()
