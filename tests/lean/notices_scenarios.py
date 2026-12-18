"""Scenarios of a task's notices, played on `runs/notices.py` and on the Lean specification.

    uv run python tests/lean/notices_scenarios.py     # rewrites tests/lean/notices_scenarios.jsonl

A scenario is what one task's notices log is told, in order: a notice sent, by a person or by
flow code and under caps or none, the notices a session takes at a point, a round of a
Python task's iteration over its notices, the end of the task's current life, the beginning
of a new one, the question whether flow code sent the current life a notice, an answer to a
question, the tool `ask` of a session asking for the answer to a question, what a new session
is told of the answers, a notice of flow code with its id, a name or a position (`notify`), or what became of a
notice (`outcome`); `lean/Conformance/Notices.lean` has its fields. `play` returns what each step
answers (a notice's number, or None when it was refused; of `notify`, its ticket, its number or
its refusal; of `outcome`, the outcome or None; the numbers a take
hands; the numbers a round of a Python task hands and whether its iteration ends; whether flow
code sent the current life a notice; the number of an answer, or None; the answers a new
session is told, each as its question and its number) and the rows of the log after them, as the specification writes them (`lake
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
    """A row of the log as the specification writes it: a person's notice names no sender, a
    refused one its length only when the row holds its first characters only, and a row of a
    notice with an id ends with `{"id": id}`, a name as a string and a position as
    `{"call": call, "number": number}`. A row of another shape stays as it is, so that it differs
    from every row of the specification."""
    bare = _bare(row)
    if ("sent" in row or "refused" in row) and "id" in row:
        return [*bare, {"id": row["id"]}]
    return bare


def _bare(row: dict[str, Any]) -> list[Any]:
    """A row of the log as the specification writes it, but for its id."""
    if isinstance(row.get("sent"), str):
        sender = row.get("sender", "person")
        if "answers" in row:
            return ["sent", row["sent"], sender, _named(row["answers"])]
        return ["sent", row["sent"]] if sender == "person" else ["sent", row["sent"], sender]
    if "handed" in row:
        return ["handed", row["session"], row["point"], row["handed"]]
    if "refused" in row:
        if "answers" in row:
            return ["refused", row["refused"], row["text"], row.get("length"), _named(row["answers"])]
        return ["refused", row["refused"], row["text"], *([row["length"]] if "length" in row else [])]
    if "answered" in row:
        return ["answered", row["session"], row["answered"]]
    if row.get("closed") is True:
        return ["closed"]
    if row.get("reopened") is True:
        return ["reopened"]
    return ["unknown", row]


def _named(question: Any) -> Any:
    """The question an answer's row names, as the specification writes it: `[life, number]`."""
    return [question.get("life"), question.get("number")] if isinstance(question, dict) else question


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
            elif op == "answer":
                life = step.get("life", 0)
                answers.append(notices.send_answer(log, life, step["question"], step["text"], ended=step.get("ended", False)))
            elif op == "handAnswer":
                answer = notices.hand_answer(log, step["session"], step.get("life", 0), step["question"])
                answers.append(None if answer is None else answer.number)
            elif op == "toldAnswers":
                told = notices.told_answers(log, step.get("life", 0))
                answers.append([[n.answers[1], n.number] for n in told if n.answers is not None])
            elif op == "notify":
                life = step.get("life")
                caps = {"max_notices": step.get("maxNotices"), "max_length": step.get("maxLength")}
                id = step["id"]
                note = (id if isinstance(id, str) else notices.Position(id["call"], id["number"]), step["text"])
                answers.append(notices.notify(log, [note], life=lambda now, life=life: now.life if life is None else life, **caps)[0])
            elif op == "outcome":
                answers.append(notices.read(log).outcome(step.get("number", 0)))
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


def _notify(rng: random.Random, i: int) -> dict[str, Any]:
    """A notice of flow code with one of two names or two positions as its id, with one of a few
    texts, so that a second send of an id often repeats the text of the first and sometimes does
    not, a long one
    among them, under caps or none; now and then with the life its id takes effect in named, as
    of a task a resume skipped."""
    step: dict[str, Any] = {"op": "notify", "text": rng.choice(("look", "look", "stop now", f"{i} 日本語 🙂"))}
    step["id"] = rng.choice(("a", "b", {"call": "0.1", "number": 0}, {"call": "0.1", "number": 1}))
    if rng.random() < 0.4:
        step["maxNotices"] = rng.randint(0, 3)
    if rng.random() < 0.4:
        step["maxLength"] = rng.randint(3, 8)
    if rng.random() < 0.2:
        step["life"] = rng.randint(0, 2)
    return step


def _answer(rng: random.Random, i: int) -> dict[str, Any]:
    """An answer of flow code, or of the run with no value, to one of four questions, now and
    then with the run's word that the life that asked ended; most of them to a question of the
    emitted rows' life 0, some to one of life 1."""
    text = rng.choice((f'{{"n": {i}}}', '"ok"', notices.NO_READER, notices.NO_ANSWER, f'"{i} 日本語"'))
    step: dict[str, Any] = {"op": "answer", "question": rng.randint(0, 3), "text": text, "life": rng.choice((0, 0, 1))}
    if rng.random() < 0.2:
        step["ended"] = True
    return step


def scenario(rng: random.Random) -> dict[str, Any]:
    """A random scenario: up to 24 rolls, each a send of either sender under caps or none, a
    take by one of three sessions at any point, a round of a Python task's iteration by one of
    them, the question whether flow code sent the current life a notice, the end of the
    current life, which a new life often follows at once, as a resume's queueing does, or a new
    life alone, which changes nothing while the current one goes on. Half the scenarios answer
    questions too: answers to four questions, again and after the life ended, the tool `ask` of
    a session asking for the answer to one of them, and what a new session is told of the
    answers. Half send notices of flow code with ids (`notify`) and ask what became of a notice
    (`outcome`)."""
    steps: list[dict[str, Any]] = []
    asks = rng.random() < 0.5
    ids = rng.random() < 0.5
    for i in range(rng.randint(1, 24)):
        if ids and rng.random() < 0.4:
            steps.append(_notify(rng, i) if rng.random() < 0.65 else {"op": "outcome", "number": rng.randint(0, 5)})
            continue
        if asks and rng.random() < 0.4:
            roll = rng.random()
            if roll < 0.45:
                steps.append(_answer(rng, i))
            elif roll < 0.85:
                steps.append(
                    {"op": "handAnswer", "session": rng.choice(SESSIONS), "question": rng.randint(0, 3), "life": rng.choice((0, 0, 1))}
                )
            else:
                steps.append({"op": "toldAnswers", "life": rng.choice((0, 0, 1))})
            continue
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
