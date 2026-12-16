"""Runs of `Pipeline.run_async` do what the Lean description of a run does with the same steps
(`tests/lean/run_trace.py`, `lean/Conformance/Pipeline.lean`): the runs of the tests that
exercise the run's wiring, and random small flows over a stub agent (`tests/lean/run_flows.py`),
each run once and resumed. Needs Lean: `-m lean`."""

from __future__ import annotations

import importlib.util
import json
import os
import random
import shutil
import subprocess
import sys
from pathlib import Path
from typing import Any

import pytest

pytestmark = pytest.mark.lean

ROOT = Path(__file__).resolve().parents[1]


def _load(name: str) -> Any:
    spec = importlib.util.spec_from_file_location(f"lean_{name}", ROOT / "tests" / "lean" / f"{name}.py")
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


run_trace = _load("run_trace")
run_flows = _load("run_flows")

#: The tests whose runs exercise the run's wiring: emitted rows and notices of flow code and of
#: a person, the outcomes of notices of flow code and the appends of them that fail, Python tasks
#: that emit rows and read notices, the run spend cap (a Python task after
#: it, deferrals, a resume with another cap, cut launches), retries, cancels, the recorded merge
#: (`Arrivals`) with resumes that follow it and that diverge, questions and deadlines in it and a
#: deadline whose row is not written, cut writes and full disks, time
#: boxes, runners that raise, services, and a run that a signal stops.
WIRING = (
    "tests/test_rows_and_notices.py",
    "tests/test_notice_outcomes.py",
    "tests/test_asks.py",
    "tests/test_arrivals.py",
    "tests/test_deadlines.py",
    "tests/test_run_spend_cap.py",
    "tests/test_spend_cap.py",
    "tests/test_cancel.py",
    "tests/test_keep_going.py",
    "tests/test_python_task_retries.py",
    "tests/test_resume_determinism.py",
    "tests/test_resume_reads.py",
    "tests/test_resume_from.py",
    "tests/test_storage_faults.py",
    "tests/test_record_failures.py",
    "tests/test_partial.py",
    "tests/test_async_flows.py",
    "tests/test_time_box.py",
    "tests/test_python_task_scopes.py",
    "tests/test_mcp_servers.py",
    "tests/test_services.py",
    "tests/test_run_async.py",
)


@pytest.fixture(autouse=True)
def lean():
    if shutil.which("lake") is None and not (Path.home() / ".elan" / "bin" / "lake").exists():
        pytest.skip("Lean is not installed (elan)")


def _report(found: list[tuple[dict[str, Any], list[str]]]) -> str:
    return "\n".join(f"{record['spec']['test']}: {line}" for record, lines in found for line in lines)


def _checked(records: list[dict[str, Any]]) -> None:
    """No run differs from the description."""
    found = run_trace.check(records)
    assert not found, _report(found)


def test_the_runs_of_the_wiring_tests_play_as_the_description_says(tmp_path):
    """Each run the wiring tests make is noted (`CONTRAAGENT_TRACE`) and played on the
    description; the two agree, step by step and as each invocation ends."""
    folder = tmp_path / "traces"
    env = {**os.environ, "CONTRAAGENT_TRACE": str(folder)}
    done = subprocess.run(
        [sys.executable, "-m", "pytest", "-q", "-n0", "-p", "no:cacheprovider", *WIRING],
        cwd=ROOT,
        env=env,
        capture_output=True,
        text=True,
    )
    assert done.returncode == 0, done.stdout[-3000:] + done.stderr[-3000:]
    records = [json.loads(line) for path in sorted(folder.glob("*.runs.jsonl")) for line in path.read_text(encoding="utf-8").splitlines()]
    assert len(records) > 100 and sum(len(r["spec"]["steps"]) for r in records) > 5000
    _checked(records)


def test_random_runs_play_as_the_description_says(tmp_path):
    """Random small flows over a stub agent, each run and resumed, with retries, cancels, rows,
    notices, `Arrivals` and run spend caps."""
    records = []
    seed = random.randrange(1 << 30)
    with run_trace.Recorder() as recorder:
        for n in range(40):
            root = tmp_path / str(n)
            run_flows.run(run_flows.scenario(random.Random(seed + n)), root)
            for settled in run_trace.playable(recorder.traces):
                record = run_trace.as_json(settled)
                record["spec"]["test"] = f"scenario {seed + n}"
                records.append(record)
            recorder.traces.clear()
            recorder._by_dir.clear()
    assert len(records) == 40, seed
    _checked(records)


def test_a_run_that_differs_from_the_description_is_found(tmp_path):
    """The check is of what the code did: a step changed by hand differs."""
    scenario = run_flows.scenario(random.Random(3))
    scenario["maxConcurrent"] = 1  # no task's journal row is appended while another task runs
    with run_trace.Recorder() as recorder:
        run_flows.run(scenario, tmp_path)
    (settled,) = run_trace.playable(recorder.traces)
    record = run_trace.as_json(settled)
    assert run_trace.check([record]) == []
    # The code's run is said to have appended a journal row the description does not.
    done = next(i for i, s in enumerate(record["spec"]["steps"]) if s["op"] == "done")
    record["code"][done]["delta"]["journal"] = [*record["code"][done]["delta"]["journal"], record["states"][0]["journal"][0]]
    ((_, lines),) = run_trace.check([record])
    assert any(f"step {done} (done" in line and "journal" in line for line in lines)
