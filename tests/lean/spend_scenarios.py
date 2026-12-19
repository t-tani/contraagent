"""Scenarios of the run spend cap and of the run's spend log, played on `RunSpend` of
`backends/launch.py`, on `runs/spend.py` and on the Lean specification.

    uv run python tests/lean/spend_scenarios.py     # rewrites tests/lean/spend_scenarios.jsonl

A scenario is a run spend cap, or none, and what the run spent before it, as a resume begins it;
the reservations and settles of the launch rounds of a few tasks, in an order the threads of a
run may give them, a settle with the cost its round reported or with none when its cost is not
known; and some spend logs, each as its rows, a `charged` row marked `unknown` or not. `lean/Conformance/Spend.lean` has its
fields. `play` returns, after each step, what it answers (a reservation's grant: an amount, or
none with no cap; a wait; the run spent out) and what the escrow then holds: what was spent, the
reservations held, what is free and whether the run spent its cap. Of each log it returns what
its rows charge, the reservations no charge settles, the rows a resume appends, and what the log
charges and leaves open once they are appended, as the specification writes them
(`lake exe contraagent-lean spend`). `tests/lean/spend_scenarios.jsonl` holds scenarios
(`scenarios`) with what the specification answers for each; `tests/test_lean_scenarios.py` plays
them on the code.

Every amount of a scenario is a whole number of quarters of a USD: the specification takes the
number as it is, a cost in a unit it leaves open, and the code takes it as a float of USD,
`n / 4`. A float holds each of them exactly, and each sum and difference of them that a
scenario reaches, so the two sides are compared with no rounding; `play` turns each amount the
code answers back into quarters, and fails when it is not a whole number of them.
"""

from __future__ import annotations

import importlib.util
import math
import random
import tempfile
from pathlib import Path
from typing import Any

from contraagent._internal.backends.launch import RunGrant, RunSpend
from contraagent._internal.runs import spend as spend_log
from contraagent._internal.runs.files import read_rows

FILE = Path(__file__).with_name("spend_scenarios.jsonl")
WHAT = "spend"
SEED, COUNT = 20261215, 300

#: The tasks whose rounds reserve and settle, and whose rows the logs hold.
KEYS = ("a", "b", "c")
#: Quarters of a USD in one USD: what a scenario's number is in the code.
QUARTERS = 4
#: How far a launch may cost past its need, in quarters: one API call past its cost cap.
OVERSHOOT = 2


def _usd(quarters: int | None) -> float | None:
    return None if quarters is None else quarters / QUARTERS


def _quarters(usd: float | None) -> int | None:
    """`usd` as the whole number of quarters the specification writes."""
    if usd is None:
        return None
    quarters = usd * QUARTERS
    assert quarters.is_integer(), f"the code answers {usd} USD, which is no whole number of quarters"
    return int(quarters)


def _grant(grant: RunGrant) -> Any:
    """A grant as the specification writes it."""
    if grant.answer == "granted":
        return {"granted": _quarters(grant.amount)}
    return grant.answer


def _state(run: RunSpend, answer: Any) -> dict[str, Any]:
    """What the escrow holds after a step, with what the step answered."""
    return {
        "grant": answer,
        "spent": _quarters(run.spent),
        "held": [[key, _quarters(amount)] for key, amount in run.held.items()],
        "free": _quarters(run.free()),
        "spentOut": run.spent_out(),
    }


def _waiting(before: RunSpend, run: RunSpend, key: str, need: float | None, grant: RunGrant) -> None:
    """Check that `RunSpend.reserve`, which waits, gives what `grant` says, on `before`, a copy
    of the escrow as it was before `run.try_reserve` answered `grant`: a copy that is stopped as
    soon as it would wait, and writes no log. The specification leaves the wait out."""
    got = before.reserve(key, need, lambda: True)
    if grant.answer != "granted":
        expected = None
    elif grant.amount is None:
        expected = need if need is not None else math.inf
    else:
        expected = grant.amount
    assert got == expected and before.held == run.held, (
        f"reserve gives {got} and holds {before.held}, where try_reserve answers {grant} and holds {run.held}"
    )


def _steps(scenario: dict[str, Any]) -> list[dict[str, Any]]:
    """The steps on `RunSpend.try_reserve` and `RunSpend.settle`, each checked on `reserve` too."""
    run = RunSpend(_usd(scenario.get("cap")), _usd(scenario["spent"]) or 0.0)
    states: list[dict[str, Any]] = []
    for step in scenario["steps"]:
        if step["op"] == "reserve":
            need = _usd(step.get("need"))
            before = RunSpend(run.cap, run.spent)
            before.held = dict(run.held)
            grant = run.try_reserve(step["key"], need)
            _waiting(before, run, step["key"], need, grant)
            states.append(_state(run, _grant(grant)))
        else:
            run.settle(step["key"], _usd(step.get("cost")))
            states.append(_state(run, None))
    return states


def _held(found: spend_log.Spent) -> list[list[Any]]:
    return [[key, _quarters(amount)] for key, amount in found.open]


def _log(run_dir: Path, number: int, rows: list[dict[str, Any]]) -> dict[str, Any]:
    """What `runs/spend.py` reads of a log of `rows`, written by its own writers, what
    `charge_open` appends to it as a run opens, and what it reads of the log then. It checks on
    its own that `charge_open` answers what a read of the log after it reads, which the
    specification leaves out."""
    log = run_dir / f"{number}.jsonl"
    for row in rows:
        if "reserved" in row:
            spend_log.reserved(log, row["key"], row["reserved"] / QUARTERS)
        else:
            spend_log.charged(log, row["key"], row["charged"] / QUARTERS, unknown=row.get("unknown", False))
    found = spend_log.read(log)
    assert not found.unread, f"lines {found.unread} of the log its writers wrote do not read"
    opened = spend_log.charge_open(log, found)
    after = spend_log.read(log)
    assert (opened.spent, opened.open) == (after.spent, after.open), f"charge_open answers {opened}, a read of the log after it {after}"
    appended = read_rows(log)[len(rows) :]
    return {
        "spent": _quarters(found.spent),
        "unsettled": _held(found),
        "charges": [
            {"key": row["key"], "charged": _quarters(row["charged"]), **({"unknown": True} if row.get("unknown") is True else {})}
            for row in appended
        ],
        "resumed": _quarters(after.spent),
        "left": _held(after),
    }


def play(scenario: dict[str, Any]) -> dict[str, Any]:
    """What each step of `scenario` answers on `RunSpend`, with what the escrow holds after it,
    and what `runs/spend.py` reads of each log of the scenario and appends to it as a run opens."""
    with tempfile.TemporaryDirectory() as run_dir:
        logs = [_log(Path(run_dir), number, rows) for number, rows in enumerate(scenario["logs"])]
    return {"steps": _steps(scenario), "logs": logs}


def scenario(rng: random.Random) -> dict[str, Any]:
    """A random scenario. The cap is none now and then, else from a quarter to 10 USD; the run
    spent nothing before, most often, else up to past its cap. Up to twenty-four steps of three
    tasks. A task launches one round at a time, so its steps take turns: a reservation, then the
    settle of that round, then the next reservation. A round whose reservation was not granted
    is settled too, with a cost that no reservation holds, as every round of a run with no cap
    is. A need is none now and then, else up to 3 USD; a round costs up to its need and one
    overshoot of half a USD, or up to 3 USD with no need, and now and then reports no cost. Up
    to three logs of up to twelve rows, each a reservation or a charge of any of the tasks, in
    any order, a charge marked `unknown` now and then: a log holds more than one
    reservation of a task with no charge after them when a charge could not be appended while
    the run went on, or when a run opened and could not append its charges (`charge_open`)."""
    cap = None if rng.random() < 0.2 else rng.randint(1, 40)
    spent = 0 if rng.random() < 0.6 else rng.randint(0, (cap or 12) + 4)
    steps: list[dict[str, Any]] = []
    asked: dict[str, int | None] = {}  # the tasks whose last step was a reservation, with its need
    for _ in range(rng.randint(0, 24)):
        key = rng.choice(KEYS)
        if key in asked:
            need = asked.pop(key)
            settle: dict[str, Any] = {"op": "settle", "key": key}
            if rng.random() >= 0.2:
                settle["cost"] = rng.randint(0, (10 if need is None else need) + OVERSHOOT)
            steps.append(settle)
        else:
            step: dict[str, Any] = {"op": "reserve", "key": key}
            need = None if rng.random() < 0.2 else rng.randint(0, 12)
            if need is not None:
                step["need"] = need
            asked[key] = need
            steps.append(step)
    logs = [[_row(rng) for _ in range(rng.randint(0, 12))] for _ in range(rng.randint(0, 3))]
    made: dict[str, Any] = {"spent": spent, "steps": steps, "logs": logs}
    if cap is not None:
        made["cap"] = cap
    return made


def _row(rng: random.Random) -> dict[str, Any]:
    """A row of a log: a reservation or a charge of any of the tasks, a charge marked `unknown`
    now and then."""
    what = rng.choice(("reserved", "charged"))
    row: dict[str, Any] = {"key": rng.choice(KEYS), what: rng.randint(0, 12)}
    if what == "charged" and rng.random() < 0.25:
        row["unknown"] = True
    return row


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
