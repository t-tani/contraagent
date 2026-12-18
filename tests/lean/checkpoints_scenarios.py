"""Scenarios of the checkpoints of a Python task, played on `runs/checkpoints.py` and on the Lean
specification.

    uv run python tests/lean/checkpoints_scenarios.py    # rewrites tests/lean/checkpoints_scenarios.jsonl

A scenario is the calls of `checkpoint` that the runs of one task make, one after another, on one
log that is empty at first: each with its name, its fingerprint and its attempt, the value `fn`
returns as JSON text (None when it raises), the rows other threads append while `fn` runs
(`between`), and whether the row `checkpoint` would append reaches the log (`written`: else the
append raises `OSError`, as on a full disk); `lean/Conformance/Checkpoints.lean` has its fields.
`play` returns, of each call, what the task's function gets (the value as compact JSON text, None
for an error), whether `fn` was called and whether the value came from the record (as the call
tells it, False for an error), and the log's rows at the end, as the specification writes them
(`lake exe contraagent-lean checkpoints`). `tests/lean/checkpoints_scenarios.jsonl` holds scenarios
(`scenarios`) with what the specification answers for each; `tests/test_lean_scenarios.py` plays
them on the code.
"""

from __future__ import annotations

import importlib.util
import json
import random
import tempfile
from collections.abc import Iterable
from pathlib import Path
from typing import Any
from unittest import mock

from contraagent._internal.runs import checkpoints as checkpoints_log
from contraagent._internal.runs import files

FILE = Path(__file__).with_name("checkpoints_scenarios.jsonl")
#: What `lake exe contraagent-lean` is asked to play.
WHAT = "checkpoints"
#: The scenarios of the committed file: `scenarios(SEED, COUNT)`.
SEED, COUNT = 20261218, 300

NAMES = ["token", "id", "count"]
FINGERPRINTS = ["f1", "f2"]
VALUES = ['{"a":1}', "1", '"x"', "[1,2]", "null", "true", '{"b":[1,{"c":"d"}]}']


class Raised(Exception):
    """What `fn` raises in a scenario."""


def _compact(value: Any) -> str:
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"))


def _rows(log: Path) -> list[list[Any]]:
    return [[row.name, row.fingerprint, _compact(row.value), row.attempt] for row in checkpoints_log.read(log)]


def _append(log: Path, rows: Iterable[dict[str, Any]]) -> None:
    """The rows another thread of the task appends, as the log holds them."""
    for row in rows:
        line = {"name": row["name"], "fingerprint": row["fingerprint"], "value": json.loads(row["value"]), "attempt": row["attempt"]}
        files.append_lines(log, [json.dumps({**line, "session": "other", "at": "2026-12-18T00:00:00+00:00"})])


def play(scenario: dict[str, Any]) -> dict[str, Any]:
    """What `runs.checkpoints.checkpoint` gives for each call of `scenario`, and the rows it leaves."""
    refused = [False]
    real = checkpoints_log.append_lines

    def append_lines(path: Any, lines: Any, **kwargs: Any) -> None:
        if refused[0]:
            raise OSError(28, "No space left on device")
        real(path, lines, **kwargs)

    answers: list[dict[str, Any]] = []
    with tempfile.TemporaryDirectory() as folder, mock.patch.object(checkpoints_log, "append_lines", append_lines):
        log = Path(folder) / "checkpoints" / "python_k.jsonl"
        log.parent.mkdir()  # as the first keep makes it, so another thread's rows have a folder
        for call in scenario["calls"]:
            called: list[bool] = []
            from_record: list[bool] = []

            def fn(call: dict[str, Any] = call, called: list[bool] = called) -> Any:
                called.append(True)
                _append(log, call["between"])
                if call["value"] is None:
                    raise Raised("fn raised")
                refused[0] = not call["written"]
                return json.loads(call["value"])

            def told(value: Any, came: bool, /, from_record: list[bool] = from_record) -> None:
                from_record.append(came)

            try:
                name, fingerprint, attempt = call["name"], call["fingerprint"], call["attempt"]
                got = checkpoints_log.checkpoint(log, name, fingerprint, fn, attempt=attempt, session="s", told=told)
                answer: str | None = _compact(got)
            except (Raised, OSError):
                answer = None
            finally:
                refused[0] = False
            answers.append({"answer": answer, "called": bool(called), "from_record": from_record == [True]})
        return {"answers": answers, "rows": _rows(log)}


def _row(rng: random.Random) -> dict[str, Any]:
    return {"name": rng.choice(NAMES), "fingerprint": rng.choice(FINGERPRINTS), "value": rng.choice(VALUES), "attempt": rng.randint(0, 2)}


def scenario(rng: random.Random) -> dict[str, Any]:
    """Up to eight calls on the names of `NAMES` and the fingerprints of `FINGERPRINTS`, a value
    of `VALUES` or an exception from `fn`, sometimes rows of other threads while `fn` runs, and
    sometimes an append that fails."""
    calls = []
    for _ in range(rng.randint(1, 8)):
        calls.append(
            {
                "name": rng.choice(NAMES),
                "fingerprint": rng.choice(FINGERPRINTS),
                "attempt": rng.randint(0, 2),
                "value": rng.choice(VALUES) if rng.random() < 0.8 else None,
                "between": [_row(rng) for _ in range(rng.choice([0, 0, 0, 1, 2]))],
                "written": rng.random() < 0.85,
            }
        )
    return {"calls": calls}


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
