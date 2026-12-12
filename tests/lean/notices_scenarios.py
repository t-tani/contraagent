"""Scenarios of a task's notices, played on `runs/notices.py` and on the Lean specification.

    uv run python tests/lean/notices_scenarios.py     # rewrites tests/lean/notices_scenarios.jsonl

A scenario is what one task's notices log is told, in order: a notice sent, the notices a
session takes at a point, or the task's end; `lean/Conformance/Notices.lean` has its fields.
`play` returns what each step answers (a notice's number, or None when it was refused; the
numbers a take hands) and the rows of the log after them, as the specification writes them
(`lake exe contraagent-lean notices`). `tests/lean/notices_scenarios.jsonl` holds scenarios
(`scenarios`) with what the specification answers for each; `tests/test_lean_scenarios.py`
plays them on the code.
"""

from __future__ import annotations

import importlib.util
import random
import tempfile
from pathlib import Path
from typing import Any

from contraagent._internal.runs import notices
from contraagent._internal.runs.files import read_rows

FILE = Path(__file__).with_name("notices_scenarios.jsonl")
WHAT = "notices"
SEED, COUNT = 20261213, 200

SESSIONS = ("0.a", "0.b", "1.c")


def _row(row: dict[str, Any]) -> list[Any]:
    """A row of the log as the specification writes it."""
    if "sent" in row:
        return ["sent", row["sent"]]
    if "handed" in row:
        return ["handed", row["session"], row["point"], row["handed"]]
    return ["closed"]


def play(scenario: dict[str, Any]) -> dict[str, Any]:
    """What each step of `scenario` answers on `runs/notices.py`, and the log's rows after them."""
    with tempfile.TemporaryDirectory() as run_dir:
        log = notices.path_of(run_dir, "t")
        answers: list[Any] = []
        for step in scenario["steps"]:
            if step["op"] == "send":
                answers.append(notices.send(log, step["text"]))
            elif step["op"] == "take":
                answers.append([n.number for n in notices.take(log, step["session"], step["point"])])
            else:
                notices.close(log)
                answers.append(None)
        return {"answers": answers, "rows": [_row(row) for row in read_rows(log)]}


def scenario(rng: random.Random) -> dict[str, Any]:
    """A random scenario: up to twenty steps, sends and takes by three sessions at every point
    in any order, and now and then the task's end, after which every step is refused."""
    steps: list[dict[str, Any]] = []
    for i in range(rng.randint(1, 20)):
        roll = rng.random()
        if roll < 0.4:
            steps.append({"op": "send", "text": f"notice {i}"})
        elif roll < 0.93:
            steps.append({"op": "take", "session": rng.choice(SESSIONS), "point": rng.choice(notices.POINTS)})
        else:
            steps.append({"op": "close"})
    return {"steps": steps}


def scenarios(seed: int, count: int) -> list[dict[str, Any]]:
    rng = random.Random(seed)
    return [scenario(rng) for _ in range(count)]


def _exe() -> Any:
    spec = importlib.util.spec_from_file_location("lean_exe", Path(__file__).with_name("exe.py"))
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


if __name__ == "__main__":
    _exe().rewrite(FILE, WHAT, scenarios(SEED, COUNT))
