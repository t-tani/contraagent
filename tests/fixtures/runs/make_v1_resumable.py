"""Writes `v1/resumable/` and `v1/pairs/`: run directories of run format 1, written by the
release 0.14.0, which `tests/test_run_format.py` resumes from. It is run with the
interpreter of a checkout of that tag, and kept as it wrote them:

    git worktree add <checkout> 0.14.0 && (cd <checkout> && uv sync)
    <checkout>/.venv/bin/python tests/fixtures/runs/make_v1_resumable.py

`resumable` has Python tasks whose keys run format 1 names by their readable part alone
(`python:fetch-alpha`), agent tasks under keys of their own (`review:alpha`), a notice a person
sent, and a review that failed. `pairs` has two keys that run format 1 gives one name,
`pair:x` and `pair_x`. A run's working directory becomes `/work/v1`, and its host `host-1`.
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

from pydantic import BaseModel

from contraagent import Pipeline, agent_task, python_task
from contraagent.testing import StubAgent, fails

HERE = Path(__file__).resolve().parent
CWD = "/work/v1"


class Source(BaseModel):
    text: str


class Review(BaseModel):
    ok: bool


@python_task
def fetch(unit: str) -> Source:
    return Source(text=f"text of {unit}")


review = agent_task("review", instructions="Review ${unit}.", output=Review, table={"max_turns": 3, "timeout_s": 60})


async def flow(units: list[str], pairs: bool = False) -> list[str]:
    """Each unit fetched, then reviewed under a key of its own; with `pairs`, the two keys that
    run format 1 names alike."""
    reviewed = []
    for unit in units:
        await fetch(unit)
        try:
            await review.options(key=f"review:{unit}")(unit)
            reviewed.append(unit)
        except Exception:
            continue
    if pairs:
        await fetch.options(key="pair:x")("x")
        await review.options(key="pair_x")("y")
    return reviewed


def stub(runs: Path) -> StubAgent:
    """The review of beta fails; a person sends the review of alpha a notice while it runs."""

    def reply(launch):
        if launch.unit == "beta":
            return fails()
        if launch.unit == "alpha" and launch.n == 1:
            command = [sys.executable, "-m", "contraagent", "notice", "send", str(runs / launch.run), launch.key, "Read the tests too."]
            subprocess.run(command, check=True, capture_output=True)
        return {"ok": True}

    return StubAgent({"review": reply})


def main() -> None:
    os.environ["CONTRAAGENT_HOST_ID"] = "host-1"
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp).resolve()
        runs = work / "runs"
        for run_id, pairs in (("resumable", False), ("pairs", True)):
            pipeline = Pipeline(
                {"run": {"retry_wait_s": 0}}, runs_dir=runs, backends=stub(runs).backends(), cwd=work, progress=lambda line: None
            )
            pipeline.run(flow, ["alpha", "beta"], pairs=pairs, run_id=run_id)
            out = HERE / "v1" / run_id
            shutil.rmtree(out, ignore_errors=True)
            shutil.copytree(runs / run_id, out)
            for path in out.rglob("*"):
                if path.is_file():
                    text = path.read_text(encoding="utf-8").replace(str(work), CWD).replace(str(HERE), CWD)
                    path.write_text(text, encoding="utf-8", newline="\n")
            info = json.loads((out / "run.json").read_text(encoding="utf-8"))
            info.update(pid=1, start_ticks=1, argv=["make_v1_resumable.py"])
            (out / "run.json").write_text(json.dumps(info), encoding="utf-8", newline="\n")


if __name__ == "__main__":
    main()
