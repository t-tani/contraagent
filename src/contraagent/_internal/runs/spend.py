"""The run's spend log: what each launch round of the run reserved of the run spend cap before
it launched, and what it cost (`spend.jsonl`).

A run with a run spend cap (`Pipeline(max_run_spend_usd=)`) holds what its launches may spend
in escrow (`backends.launch.RunSpend`): each launch round first reserves what it may spend,
then launches, then is charged what it cost, and its reservation is settled. The log records
both, one row each:

    {"key": "review-alpha", "reserved": 1.5, "at": "..."}   before the launch of a round that reserved
    {"key": "review-alpha", "charged": 0.42, "at": "..."}   after every launch round, with a cap or without

`charged` is the round's own cost as the coding agent reports it (0 when it reports none), or
its reservation when the coding agent raised and what the round cost is not known; `at` is when
the row was written. Each row is appended with the row on disk when the append
returns (`files.append_lines`), so a power loss takes back no reservation a launch began under.

A task launches one round at a time, so each of its `reserved` rows is followed by the
`charged` row of its round, unless the end of the invocation cut the round (a kill, a lost
host). As the run opens for a later invocation (`charge_open`), each reservation with no charge
after it is charged at the amount it reserved: a launch the end cut counts at the most it may
have cost, since its own cost was never reported. A charge closes the last reservation of its
task that is still open. An invocation whose `charge_open` cannot append its rows does not
begin (`execution.run`), so no round of it charges a reservation that an earlier invocation
left open, and the next invocation charges that reservation. What the run spent is the
`charged` rows together, of every invocation of the run.
A run resumed from another (`resume_from`) is a new run, with a log of its own. A row of
another shape is passed over, and its line named (`Spent.unread`).

`lean/Contraagent/Runs/Spend.lean` describes this module.
"""

from __future__ import annotations

import json
import math
import os
from collections.abc import Iterable
from pathlib import Path
from typing import Any, NamedTuple

from contraagent._internal.runs import layout, times
from contraagent._internal.runs.files import append_lines, read_lines


class Spent(NamedTuple):
    """The spend log, read (`read`)."""

    #: The `charged` rows together, in USD.
    spent: float
    #: Each reservation with no charge after it, in the order of the log: its task's key and
    #: the amount it reserved.
    open: list[tuple[str, float]]
    #: The numbers, from 1, of the lines that are no row of the log.
    unread: list[int]


def path_of(run_dir: str | os.PathLike[str]) -> Path:
    """The spend log of the run in `run_dir`."""
    return Path(run_dir) / layout.SPEND


def _amount(value: object) -> float | None:
    """`value` as an amount of USD: a finite number of 0 or more, not a `bool`; else None."""
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value) or value < 0:
        return None
    return float(value)


def _parse(line: str) -> tuple[str, str, float] | None:
    """A line as `(key, "reserved" or "charged", amount)`, or None for a line of another shape:
    one amount of the two, the other absent or null, as `SpendLogRow` reads it. `at` is not
    read."""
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
    return row["key"], what, amount if amount is not None else 0.0


def _append(log: Path, row: dict[str, Any]) -> None:
    append_lines(log, [json.dumps({**row, "at": times.now_iso()}, ensure_ascii=False)], fsync=True)


def reserved(log: str | os.PathLike[str], key: str, amount: float) -> None:
    """Record that the next launch round of task `key` reserved `amount` USD, before it
    launches. `OSError` when the row cannot be written."""
    _append(Path(log), {"key": key, "reserved": amount})


def charged(log: str | os.PathLike[str], key: str, cost: float) -> None:
    """Record that a launch round of task `key` cost `cost` USD, after it ended. `OSError` when
    the row cannot be written."""
    _append(Path(log), {"key": key, "charged": cost})


def read(log: str | os.PathLike[str]) -> Spent:
    """The spend log at `log` (`parse`). An absent log is empty; `OSError` when it cannot be read."""
    try:
        lines, _ = read_lines(log)
    except FileNotFoundError:
        return Spent(0.0, [], [])
    return parse(lines)


def parse(lines: Iterable[str]) -> Spent:
    """The spend log whose complete lines are `lines`: what its `charged` rows add up to, each
    reservation with no charge after it, and the lines that are no row of the log."""
    spent = 0.0
    held: dict[str, list[tuple[int, float]]] = {}  # each task's open reservations: their place, their amount
    unread: list[int] = []
    for n, line in enumerate(lines, 1):
        parsed = _parse(line)
        if parsed is None:
            if line.strip():
                unread.append(n)
            continue
        key, what, amount = parsed
        if what == "reserved":
            held.setdefault(key, []).append((n, amount))
        else:
            spent += amount
            if held.get(key):
                held[key].pop()
    left = sorted((n, key, amount) for key, rows in held.items() for n, amount in rows)
    return Spent(spent, [(key, amount) for _, key, amount in left], unread)


def charge_open(log: str | os.PathLike[str], found: Spent) -> Spent:
    """`found`, what `read` read of the log at `log` as an invocation of its run begins, with
    each reservation that has no charge after it charged at its amount: a `charged` row is
    appended for each, the latest reservation first, and the `Spent` returned counts them and
    has none open. A charge settles the last open reservation of its key, so the charges of any
    first rows of the append settle the reservations they name. Called with the run lock held,
    once the log's cut last line was ended (`files.end_line`). `OSError` when the rows cannot be
    appended: the invocation does not begin, and the next one finds the same reservations open,
    or those of the rows the append did not write whole."""
    if found.open:
        latest_first = reversed(found.open)
        rows = [json.dumps({"key": key, "charged": amount, "at": times.now_iso()}, ensure_ascii=False) for key, amount in latest_first]
        append_lines(log, rows, fsync=True)
    return Spent(found.spent + sum(amount for _, amount in found.open), [], found.unread)
