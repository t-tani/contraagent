"""The run's spend log: what each launch round of the run reserved of the run spend cap before
it launched, and what it cost (`spend.jsonl`).

A run with a run spend cap (`Pipeline(max_run_spend_usd=)`) holds what its launches may spend
in escrow (`backends.launch.RunSpend`): each launch round first reserves what it may spend,
then launches, then is charged what it cost, and its reservation is settled. The log records
both, one row each:

    {"key": "review-alpha", "reserved": 1.5, "at": "..."}   before the launch of a round that reserved
    {"key": "review-alpha", "charged": 0.42, "billing": "metered", "billing_from": "agent", "at": "..."}
        after every launch round, with a cap or without
    {"key": "review-beta", "charged": 1.5, "unknown": true, "at": "..."}   after a round of unknown cost

`charged` is what the round was charged: its own cost as the coding agent reports it, or, for a
round whose cost is not known (`unknown`: its coding agent reported none, raised, or was killed
before it reported), its reservation, 0 when it held none; `at` is when the row was written.
`billing` and `billing_from` say how the round's credential is billed, and where that came from,
as its launch recorded them (`LaunchResult.billing`): a round charged 0 on a flat-rate login
reads apart from a metered round that cost nothing. A round whose launch returned no result (it
raised, or the end of an invocation cut it) has neither. Nothing here reads them.
Each row is appended with the row on disk when the append returns (`files.append_lines`), so a
power loss takes back no reservation a launch began under.

A task launches one round at a time, so each of its `reserved` rows is followed by the
`charged` row of its round, unless the end of the invocation cut the round (a kill, a lost
host). As the run opens for a later invocation (`charge_open`), each reservation with no charge
after it is charged at the amount it reserved, as a round whose cost is not known: a launch the
end cut counts at the most it may have cost, since its own cost was never reported. A charge closes the last reservation of its
task that is still open. An invocation whose `charge_open` cannot append its rows does not
begin (`execution.run`), so no round of it charges a reservation that an earlier invocation
left open, and the next invocation charges that reservation. What the run spent is the
`charged` rows together, of every invocation of the run.
A run resumed from another (`resume_from`) begins with a copy of that run's log, so what it spent
counts what every run of the chain spent. A row of
another shape is passed over, and its line named (`Spent.unread`).

What launch rounds cost together, over the rounds of a hop, the hops of an attempt, the attempts
of a task and the tasks of a run, is a `CostTotal`: the costs reported, summed, and how many
rounds reported none. The journal's rows and the monitor's totals hold one. Beside it they hold
the list-price estimates of launches on flat-rate logins, summed apart (`add_estimates`): no
cost and no part of a cap.

`lean/Contraagent/Runs/Spend.lean` describes this module.
"""

from __future__ import annotations

import json
import math
import os
from collections.abc import Iterable, Mapping
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Literal, NamedTuple

from contraagent._internal.runs import layout, times
from contraagent._internal.runs.files import append_lines, read_lines


@dataclass(frozen=True)
class CostTotal:
    """What launch rounds cost together, as their coding agents reported it: `cost`, the costs
    reported, summed, in USD (None when no round reported one), and `unknown`, how many rounds
    reported no cost. A total is known when `unknown` is 0, and is then `cost`; else the rounds
    cost at least `cost`, and how much more is not known. A total of totals is known only when
    every part is. `CostTotal` in `lean/Contraagent/Runs/Spend.lean` describes it."""

    cost: float | None = None
    unknown: int = 0

    @classmethod
    def of(cls, reported: float | None) -> CostTotal:
        """The total of one launch round that reported `reported`: None when its cost is not known."""
        return cls(reported) if reported is not None else cls(None, 1)

    def __add__(self, other: CostTotal) -> CostTotal:
        """The two together: the costs reported, summed, and the rounds that reported none."""
        known = [c for c in (self.cost, other.cost) if c is not None]
        return CostTotal(sum(known) if known else None, self.unknown + other.unknown)

    @classmethod
    def sum(cls, parts: Iterable[CostTotal]) -> CostTotal:
        """`parts` together; the total of nothing reports nothing and holds nothing unknown."""
        total = cls()
        for part in parts:
            total += part
        return total

    @property
    def reported(self) -> float | None:
        """The total as one cost: `cost` when every round reported one, else None."""
        return self.cost if not self.unknown else None

    @classmethod
    def read(cls, record: Mapping[str, Any]) -> CostTotal:
        """The total a record holds as `cost_usd` and `cost_unknown` (a journal row, a hop, a
        launch's row): a cost that is no finite number of 0 or more is none."""
        count = record.get("cost_unknown")
        unknown = count if isinstance(count, int) and not isinstance(count, bool) and count > 0 else 0
        return cls(_amount(record.get("cost_usd")), unknown)

    def fields(self) -> dict[str, Any]:
        """The total as a record holds it: `cost_usd`, rounded to 6 places, and `cost_unknown`."""
        return {"cost_usd": round(self.cost, 6) if self.cost is not None else None, "cost_unknown": self.unknown}


def add_estimates(a: float | None, b: float | None) -> float | None:
    """Two list-price estimates together (`LaunchResult.list_price_usd`): the amounts reported,
    summed; None when neither part reported one. An estimate is what a launch on a flat-rate
    login would have cost at its coding agent's list prices, never a cost: no cap counts it."""
    known = [x for x in (a, b) if x is not None]
    return round(sum(known), 6) if known else None


def estimate_of(record: Mapping[str, Any]) -> float | None:
    """The list-price estimate a record holds as `list_price_usd` (a journal row, a hop, a
    launch's row): an amount that is no finite number of 0 or more is none."""
    return _amount(record.get("list_price_usd"))


class Billing(NamedTuple):
    """How a launch round's credential is billed, as its launch recorded it: `metered` or
    `flat-rate` (`LaunchResult.billing`), and where that came from (`source`): `declared`, the
    credential's table, or `agent`, what the coding agent told from its host
    (`LaunchResult.billing_from`)."""

    billing: Literal["metered", "flat-rate"]
    source: Literal["declared", "agent"]


class Spent(NamedTuple):
    """The spend log, read (`read`)."""

    #: The `charged` rows together, in USD.
    spent: float
    #: Each reservation with no charge after it, in the order of the log: its task's key and
    #: the amount it reserved.
    open: list[tuple[str, float]]
    #: The numbers, from 1, of the lines that are no row of the log.
    unread: list[int]
    #: What the `charged` rows of rounds whose cost was not known (`unknown`) charge, in USD: a
    #: part of `spent`.
    unknown: float = 0.0


def path_of(run_dir: str | os.PathLike[str]) -> Path:
    """The spend log of the run in `run_dir`."""
    return Path(run_dir) / layout.SPEND


def _amount(value: object) -> float | None:
    """`value` as an amount of USD: a finite number of 0 or more, not a `bool`; else None."""
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value) or value < 0:
        return None
    return float(value)


def _parse(line: str) -> tuple[str, str, float, bool] | None:
    """A line as `(key, "reserved" or "charged", amount, unknown)`, or None for a line of another
    shape: one amount of the two, the other absent or null, as `SpendLogRow` reads it; `unknown`
    true only on a `charged` row that says so. `at` is not read."""
    try:
        row: Any = json.loads(line)
    except ValueError:
        return None
    if not isinstance(row, dict) or not isinstance(row.get("key"), str) or not row["key"]:
        return None
    found = [(what, _amount(row[what])) for what in ("reserved", "charged") if row.get(what) is not None]
    if len(found) != 1 or found[0][1] is None:
        return None
    what, amount = found[0]
    unknown = what == "charged" and row.get("unknown") is True
    return row["key"], what, amount if amount is not None else 0.0, unknown


def _append(log: Path, row: dict[str, Any]) -> None:
    append_lines(log, [json.dumps({**row, "at": times.now_iso()}, ensure_ascii=False)], fsync=True)


def reserved(log: str | os.PathLike[str], key: str, amount: float) -> None:
    """Record that the next launch round of task `key` reserved `amount` USD, before it
    launches. `OSError` when the row cannot be written."""
    _append(Path(log), {"key": key, "reserved": amount})


def charged(log: str | os.PathLike[str], key: str, cost: float, unknown: bool = False, billing: Billing | None = None) -> None:
    """Record that a launch round of task `key` was charged `cost` USD, after it ended: its own
    cost, or, when the round's cost is not known (`unknown`), its reservation; with how its
    credential is billed (`billing`), when its launch said. `OSError` when the row cannot be
    written."""
    _append(Path(log), _charged_row(key, cost, unknown, billing))


def _charged_row(key: str, cost: float, unknown: bool, billing: Billing | None = None) -> dict[str, Any]:
    billed = {"billing": billing.billing, "billing_from": billing.source} if billing is not None else {}
    return {"key": key, "charged": cost, **({"unknown": True} if unknown else {}), **billed}


def read(log: str | os.PathLike[str]) -> Spent:
    """The spend log at `log` (`parse`). An absent log is empty; `OSError` when it cannot be read."""
    try:
        lines, _ = read_lines(log)
    except FileNotFoundError:
        return Spent(0.0, [], [])
    return parse(lines)


def parse(lines: Iterable[str]) -> Spent:
    """The spend log whose complete lines are `lines`: what its `charged` rows add up to, each
    reservation with no charge after it, the lines that are no row of the log, and what the
    `charged` rows of rounds whose cost was not known add up to."""
    spent = unknown = 0.0
    held: dict[str, list[tuple[int, float]]] = {}  # each task's open reservations: their place, their amount
    unread: list[int] = []
    for n, line in enumerate(lines, 1):
        parsed = _parse(line)
        if parsed is None:
            if line.strip():
                unread.append(n)
            continue
        key, what, amount, not_known = parsed
        if what == "reserved":
            held.setdefault(key, []).append((n, amount))
        else:
            spent += amount
            unknown += amount if not_known else 0.0
            if held.get(key):
                held[key].pop()
    left = sorted((n, key, amount) for key, rows in held.items() for n, amount in rows)
    return Spent(spent, [(key, amount) for _, key, amount in left], unread, unknown)


def charge_open(log: str | os.PathLike[str], found: Spent) -> Spent:
    """`found`, what `read` read of the log at `log` as an invocation of its run begins, with
    each reservation that has no charge after it charged at its amount, as a round whose cost is
    not known: a `charged` row marked `unknown` is appended for each, the latest reservation
    first, and the `Spent` returned counts them and has none open. A charge settles the last
    open reservation of its key, so the charges of any first rows of the append settle the
    reservations they name. Called with the run lock held,
    once the log's cut last line was ended (`files.end_line`). `OSError` when the rows cannot be
    appended: the invocation does not begin, and the next one finds the same reservations open,
    or those of the rows the append did not write whole."""
    if found.open:
        latest_first = reversed(found.open)
        at = times.now_iso()
        rows = [json.dumps({**_charged_row(key, amount, True), "at": at}, ensure_ascii=False) for key, amount in latest_first]
        append_lines(log, rows, fsync=True)
    charges = sum(amount for _, amount in found.open)
    return Spent(found.spent + charges, [], found.unread, found.unknown + charges)
