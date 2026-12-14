"""Scenarios of a task's notices, played on `runs/notices.py` and on the Lean specification.

    uv run python tests/lean/notices_scenarios.py     # rewrites tests/lean/notices_scenarios.jsonl

A scenario is what one task's notices log is told, in order: a notice sent, by a person or by
flow code and under caps or none, the notices a session takes at a point, a round of a
Python task's iteration over its notices, the end of the task's current life, the beginning
of a new one, or the question whether flow code sent the current life a notice;
`lean/Conformance/Notices.lean` has its fields. `play` returns what each step answers (a
notice's number, or None when it was refused; the numbers a take hands; the numbers a round
of a Python task hands and whether its iteration ends; whether flow code sent the current
life a notice) and the rows of the log after them, as the specification writes them (`lake
exe contraagent-lean notices`). `tests/lean/notices_scenarios.jsonl` holds scenarios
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
SEED, COUNT = 20261214, 300

SESSIONS = ("0.a", "0.b", "1.c")


def _row(row: dict[str, Any]) -> list[Any]:
    """A row of the log as the specification writes it: a person's notice names no sender, and a
    refused one its length only when the row holds its first characters only. A row of another
    shape stays as it is, so that it differs from every row of the specification."""
    if isinstance(row.get("sent"), str):
        sender = row.get("sender", "person")
        return ["sent", row["sent"]] if sender == "person" else ["sent", row["sent"], sender]
    if "handed" in row:
        return ["handed", row["session"], row["point"], row["handed"]]
    if "refused" in row:
        return ["refused", row["refused"], row["text"], *([row["length"]] if "length" in row else [])]
    if row.get("closed") is True:
        return ["closed"]
    if row.get("reopened") is True:
        return ["reopened"]
    return ["unknown", row]


def play(scenario: dict[str, Any]) -> dict[str, Any]:
    """What each step of `scenario` answers on `runs/notices.py`, and the log's rows after them."""
    with tempfile.TemporaryDirectory() as run_dir:
        log = notices.path_of(run_dir, "t")
        answers: list[Any] = []
        for step in scenario["steps"]:
            op = step["op"]
            if op == "send":
                caps = {"max_notices": step.get("maxNotices"), "max_length": step.get("maxLength")}
                answers.append(notices.send(log, step["text"], sender=step.get("sender", "person"), **caps))
            elif op == "take":
                answers.append([n.number for n in notices.take(log, step["session"], step["point"])])
            elif op == "ask":
                handed, ended = notices.ask(log, step["session"])
                answers.append({"handed": [n.number for n in handed], "ended": ended})
            elif op == "notified":
                answers.append(notices.notified(log))
            elif op == "reopen":
                notices.reopen(log)
                answers.append(None)
            else:
                notices.close(log)
                answers.append(None)
        return {"answers": answers, "rows": [_row(row) for row in read_rows(log)]}


def _send(rng: random.Random, i: int) -> dict[str, Any]:
    """A send of a person (with no sender or with `person`) or of flow code, with a text of 0 to
    18 characters, some of them outside ASCII and one outside the basic plane, which JSON
    writes as two escapes, under each cap or none: caps that refuse nothing, caps the life or
    the text just reaches, and caps the life or the text is past, under which a refusal records
    the text's first characters, one outside the basic plane among them or not."""
    texts = ("", f"{i}", f"{i} stop", f"{i} été", f"{i} 日本語", f"{i} 🙂🙂", f"{i} use base 10 now")
    step: dict[str, Any] = {"op": "send", "text": rng.choice(texts)}
    roll = rng.random()
    if roll < 0.5:
        step["sender"] = "flow"
    elif roll < 0.65:
        step["sender"] = "person"
    if rng.random() < 0.5:
        step["maxNotices"] = rng.randint(0, 4)
    if rng.random() < 0.5:
        step["maxLength"] = rng.randint(0, 10)
    return step


def scenario(rng: random.Random) -> dict[str, Any]:
    """A random scenario: up to 24 rolls, each a send of either sender under caps or none, a
    take by one of three sessions at any point, a round of a Python task's iteration by one of
    them, the question whether flow code sent the current life a notice, the end of the
    current life, which a new life often follows at once, as a resume's queueing does, or a new
    life alone, which changes nothing while the current one goes on."""
    steps: list[dict[str, Any]] = []
    for i in range(rng.randint(1, 24)):
        roll = rng.random()
        if roll < 0.38:
            steps.append(_send(rng, i))
        elif roll < 0.63:
            steps.append({"op": "take", "session": rng.choice(SESSIONS), "point": rng.choice(notices.POINTS)})
        elif roll < 0.73:
            steps.append({"op": "ask", "session": rng.choice(SESSIONS)})
        elif roll < 0.81:
            steps.append({"op": "notified"})
        elif roll < 0.94:
            steps.append({"op": "close"})
            if rng.random() < 0.5:
                steps.append({"op": "reopen"})
        else:
            steps.append({"op": "reopen"})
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
