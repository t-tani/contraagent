"""Scenarios of a task's emitted rows, played on `runs/emitted.py` and on the Lean specification.

    uv run python tests/lean/emitted_scenarios.py     # rewrites tests/lean/emitted_scenarios.jsonl

A scenario is what one task's emitted rows log is told, in order: a life of a given number
begins, or begins as a carry of the current life under a cap, with the fingerprint of the task
that starts it, a row is emitted under a cap by a session of an attempt, a question is asked under
the same cap by a session of an attempt (with the numbers of the questions of the life that have
its value), or the current life ends; and the lives a reader then asks about.
`lean/Conformance/Emitted.lean` has its fields. `play` returns what each step answers (the life's
number, or `refused` for a begin of an earlier life; a row's number, or why the emit was refused;
the number of the question the tool waits for the answer to, or why it was refused), the rows of
the log after them, what a session that starts after them is told, and what the readers read of
each life asked about (its rows with their numbers, whether it is complete, the count a resume
gives; and, when a step asked a question, its questions, where each came among the rows of the
life and what a resume gives of them, with the questions a new session is told; and, when a step
carried or began with a fingerprint, the fingerprint the current life began with), as the
specification writes them (`lake exe contraagent-lean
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
#: The fingerprints a task starts with.
FINGERPRINTS = ("f1", "f2")


def _row(row: dict[str, Any]) -> list[Any]:
    """A row of the log as the specification writes it."""
    if row.get("began") is True:
        return ["began", row["life"], row["fingerprint"]] if row.get("fingerprint") else ["began", row["life"]]
    if row.get("ended") is True:
        return ["ended", row["life"], row["count"]]
    if row.get("asked") is True:
        return ["asked", row["life"], row["number"], row["attempt"], row["session"]]
    copied = [row["from"]] if "from" in row else []
    return ["emitted", row["life"], row["seq"], row["attempt"], row["session"], *copied]


def _numbered(rows: Sequence[emitted.Emitted]) -> list[list[Any]]:
    """Emitted rows as a reader reads them: the number, the attempt and the session of each."""
    return [[row.seq, row.attempt, row.session] for row in rows]


def _questions(asks: Sequence[emitted.Asked]) -> list[list[Any]]:
    """Questions as a reader reads them: the number, the attempt and the session of each."""
    return [[q.number, q.attempt, q.session] for q in asks]


def _read(log: Any, lives: list[int], asks: bool) -> tuple[list[dict[str, Any]], list[Any], list[Any]]:
    """What the readers of `log` read, an `EmittedLog` or this module's functions on the whole
    log: of each life of `lives`, of the session that starts now, and of its questions."""
    whole = not isinstance(log, emitted.EmittedLog)
    reader: Any = emitted if whole else log
    args: tuple[Any, ...] = (log,) if whole else ()
    read = [
        {
            "life": life,
            "rows": _numbered(reader.rows_of(*args, life)),
            "complete": reader.complete(*args, life),
            "count": reader.count_of(*args, life),
            **(
                {
                    "asks": _questions(reader.asks_of(*args, life)),
                    "after": [q.after for q in reader.asks_of(*args, life)],
                    "asksAfter": reader.asks_after_of(*args, life),
                }
                if asks
                else {}
            ),
        }
        for life in lives
    ]
    return read, _numbered(reader.told(*args)), _questions(reader.told_asks(*args))


def play(scenario: dict[str, Any]) -> dict[str, Any]:
    """What each step of `scenario` answers on `runs/emitted.py`, the log's rows after them,
    what a session that starts after them is told, and what the readers read of each life
    asked about. Each step goes where it goes in a run: a begin and a finish to the module's
    functions, as the run makes them, which read the whole log; an emit to the `EmittedLog`
    of a session's emit tool, kept across the emits; and the readers to an `EmittedLog` that
    reads after each step, as the run's poll does, which reads only what was appended. It
    checks on its own that each row the log holds is the JSON of the emit it answered, and
    that the readers read what a read of the whole log reads, which the specification leaves
    out. A question's value is its step's own, unless `same` names a question of the current life:
    then that question's value with its keys in another order, which the tool compares in a
    canonical form (`same_json`)."""
    with tempfile.TemporaryDirectory() as run_dir:
        log = emitted.path_of(run_dir, "t")
        tool, poll = emitted.EmittedLog(log), emitted.EmittedLog(log)
        answers: list[Any] = []
        values: list[Any] = []
        for number, step in enumerate(scenario["steps"]):
            if step["op"] == "ask":
                value: Any = {"step": number, "of": "ask"}
                life = tool.current_life()
                held = tool.asks_of(life) if life is not None else ()
                for same in step.get("same", []):
                    if same < len(held):
                        value = dict(reversed(list(held[same].question.items())))
                        break
                answers.append(tool.ask(value, max_emitted=step.get("maxEmitted"), attempt=step["attempt"], session=step["session"]))
            elif step["op"] == "begin":
                try:
                    answers.append(emitted.begin(log, step.get("fingerprint", ""), step["life"]))
                except ValueError:
                    answers.append("refused")
            elif step["op"] == "carry":
                try:
                    carried = emitted.carry(log, step.get("fingerprint", ""), step["life"], max_emitted=step.get("maxEmitted"))
                except ValueError:
                    answers.append("refused")
                else:
                    if carried.source is not None:
                        values.extend(row.row for row in emitted.rows_of(log, carried.life))
                    answers.append(carried.life)
            elif step["op"] == "emit":
                value = {"step": number}
                answer: Any = tool.emit(value, max_emitted=step.get("maxEmitted"), attempt=step["attempt"], session=step["session"])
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
        asks = any(step["op"] == "ask" for step in scenario["steps"])
        lives, told, told_asks = _read(poll, scenario["lives"], asks)
        assert (lives, told, told_asks) == _read(log, scenario["lives"], asks), "a kept log reads other rows than a read of the whole log"
        out = {"answers": answers, "rows": [_row(row) for row in rows], "told": told, "lives": lives}
        if asks:
            out["toldAsks"] = told_asks
        if any(step["op"] == "carry" or "fingerprint" in step for step in scenario["steps"]):
            out["beganWith"] = poll.began_with()
            assert out["beganWith"] == emitted.began_with(log), "a kept log reads another fingerprint than a read of the whole log"
        return out


def scenario(rng: random.Random) -> dict[str, Any]:
    """A random scenario: most often a life begins first, then up to twenty-four steps, emits
    by five sessions of three attempts, the beginnings of lives (most of a later life, some after
    the current one ended, some cutting it, some skipping a number; some of the current life,
    which goes on; a few of an earlier life, which is refused) and the ends of lives, in any
    order, now and then before any life began or after the current one ended. The emits and the
    questions of a scenario pass one cap, as those of a kind do, or each its own. Half the
    scenarios ask questions too, some of them again with the value of a question the life holds
    (`same`), or of one it does not hold yet. Half the scenarios begin their lives with one of two
    fingerprints, some of them as carries of the current life under the cap. The readers are
    asked of every life up to one past the last that began."""
    one_cap = rng.random() < 0.5
    cap = rng.choice(CAPS)
    asks = rng.random() < 0.5
    carries = rng.random() < 0.5
    current: list[int] = []

    def given() -> dict[str, Any]:
        """A cap for a step: the scenario's, or each its own."""
        chosen = cap if one_cap else rng.choice(CAPS)
        return {} if chosen is None else {"maxEmitted": chosen}

    def begin() -> dict[str, Any]:
        roll = rng.random()
        if not current:
            life = rng.randint(0, 2)
        elif roll < 0.6:
            life = current[-1] + rng.choice([1, 1, 1, 2])
        elif roll < 0.9:
            life = current[-1]
        else:
            life = rng.randint(0, current[-1])
        current.append(max([life, *current]))
        if not carries:
            return {"op": "begin", "life": life}
        step: dict[str, Any] = {"op": rng.choice(["begin", "carry", "carry"]), "life": life, "fingerprint": rng.choice(FINGERPRINTS)}
        if step["op"] == "carry":
            step.update(given())
        return step

    steps: list[dict[str, Any]] = [begin()] if rng.random() < 0.8 else []
    for _ in range(rng.randint(0, 24)):
        roll = rng.random()
        if roll < 0.15:
            steps.append(begin())
        elif asks and roll < 0.5:
            attempt, session = rng.choice(SESSIONS)
            ask: dict[str, Any] = {"op": "ask", "attempt": attempt, "session": session, **given()}
            if rng.random() < 0.35:
                ask["same"] = [rng.randint(0, 3)]
            steps.append(ask)
        elif roll < 0.85:
            attempt, session = rng.choice(SESSIONS)
            steps.append({"op": "emit", "attempt": attempt, "session": session, **given()})
        else:
            steps.append({"op": "finish"})
    lives = list(range(max(current, default=0) + 2))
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
