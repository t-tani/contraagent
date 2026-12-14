"""Scenarios of a task's emitted rows, played on `runs/emitted.py` and on the Lean specification.

    uv run python tests/lean/emitted_scenarios.py     # rewrites tests/lean/emitted_scenarios.jsonl

A scenario is what one task's emitted rows log is told, in order: a new life begins, a row is
emitted under a cap by a session of an attempt, or the current life ends; and the lives a
reader then asks about. `lean/Conformance/Emitted.lean` has its fields. `play` returns what
each step answers (the new life's number; a row's number, or why the emit was refused), the
rows of the log after them, what a session that starts after them is told, and what the
readers read of each life asked about (its rows with their numbers, whether it is complete,
the count a resume gives), as the specification writes them (`lake exe contraagent-lean
emitted`). `tests/lean/emitted_scenarios.jsonl` holds scenarios (`scenarios`) with what the
specification answers for each; `tests/test_lean_scenarios.py` plays them on the code.
"""

from __future__ import annotations

import importlib.util
import random
import tempfile
from collections.abc import Sequence
from pathlib import Path
from typing import Any

from contraagent._internal.runs import emitted
from contraagent._internal.runs.files import read_rows

FILE = Path(__file__).with_name("emitted_scenarios.jsonl")
WHAT = "emitted"
SEED, COUNT = 20261214, 300

#: The sessions that emit, by attempt: two hops of the attempt 0, one of the attempt 1, two of the attempt 2.
SESSIONS = ((0, "0.a"), (0, "0.b"), (1, "1.c"), (2, "2.d"), (2, "2.e"))
#: The caps a kind may set; None is no cap.
CAPS = (None, None, 0, 1, 2, 3, 5)


def _row(row: dict[str, Any]) -> list[Any]:
    """A row of the log as the specification writes it."""
    if row.get("began") is True:
        return ["began", row["life"]]
    if row.get("ended") is True:
        return ["ended", row["life"], row["count"]]
    return ["emitted", row["life"], row["seq"], row["attempt"], row["session"]]


def _numbered(rows: Sequence[emitted.Emitted]) -> list[list[Any]]:
    """Emitted rows as a reader reads them: the number, the attempt and the session of each."""
    return [[row.seq, row.attempt, row.session] for row in rows]


def play(scenario: dict[str, Any]) -> dict[str, Any]:
    """What each step of `scenario` answers on `runs/emitted.py`, the log's rows after them,
    what a session that starts after them is told, and what the readers read of each life
    asked about. Each step goes where it goes in a run: a begin and a finish to the module's
    functions, as the run makes them, which read the whole log; an emit to the `EmittedLog`
    of a session's emit tool, kept across the emits; and the readers to an `EmittedLog` that
    reads after each step, as the run's poll does, which reads only what was appended. It
    checks on its own that each row the log holds is the JSON of the emit it answered, and
    that the readers read what a read of the whole log reads, which the specification leaves
    out."""
    with tempfile.TemporaryDirectory() as run_dir:
        log = emitted.path_of(run_dir, "t")
        tool, poll = emitted.EmittedLog(log), emitted.EmittedLog(log)
        answers: list[Any] = []
        values: list[Any] = []
        for number, step in enumerate(scenario["steps"]):
            if step["op"] == "begin":
                answers.append(emitted.begin(log))
            elif step["op"] == "emit":
                value = {"step": number}
                answer = tool.emit(value, max_emitted=step.get("maxEmitted"), attempt=step["attempt"], session=step["session"])
                if isinstance(answer, int):
                    values.append(value)
                answers.append(answer)
            else:
                emitted.finish(log)
                answers.append(None)
            poll.told()
        rows = read_rows(log)
        held = [row["row"] for row in rows if "seq" in row]
        assert held == values, f"the log holds the rows {held}, the emits it answered gave {values}"
        lives = [
            {
                "life": life,
                "rows": _numbered(poll.rows_of(life)),
                "complete": poll.complete(life),
                "count": poll.count_of(life),
            }
            for life in scenario["lives"]
        ]
        whole = [
            {
                "life": life,
                "rows": _numbered(emitted.rows_of(log, life)),
                "complete": emitted.complete(log, life),
                "count": emitted.count_of(log, life),
            }
            for life in scenario["lives"]
        ]
        told = _numbered(poll.told())
        assert lives == whole and told == _numbered(emitted.told(log)), "a kept log reads other rows than a read of the whole log"
        return {"answers": answers, "rows": [_row(row) for row in rows], "told": told, "lives": lives}


def scenario(rng: random.Random) -> dict[str, Any]:
    """A random scenario: most often a life begins first, then up to twenty-four steps, emits
    by five sessions of three attempts, the beginnings of new lives (some after the current
    one ended, some cutting it) and the ends of lives, in any order, now and then before any
    life began or after the current one ended. The emits of a scenario pass one cap, as those of a kind do, or each its own. The
    readers are asked of every life that began and of one that did not."""
    one_cap = rng.random() < 0.5
    cap = rng.choice(CAPS)
    steps: list[dict[str, Any]] = [{"op": "begin"}] if rng.random() < 0.8 else []
    begun = len(steps)
    for _ in range(rng.randint(0, 24)):
        roll = rng.random()
        if roll < 0.15:
            steps.append({"op": "begin"})
            begun += 1
        elif roll < 0.85:
            attempt, session = rng.choice(SESSIONS)
            step: dict[str, Any] = {"op": "emit", "attempt": attempt, "session": session}
            given = cap if one_cap else rng.choice(CAPS)
            if given is not None:
                step["maxEmitted"] = given
            steps.append(step)
        else:
            steps.append({"op": "finish"})
    lives = list(range(begun + 1))
    rng.shuffle(lives)
    return {"steps": steps, "lives": lives}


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
