"""The run's arrivals log: the order in which each `Arrivals` of the flow code gave its items
(`arrivals.jsonl`).

Flow code reads the rows and the results of several tasks in the order they arrive through an
`Arrivals` (`contraagent.arrivals`, `dispatch.flow`). That order is the one place where the
path of a flow may depend on when a task finished, so the run records it, and a resume gives
the flow code the same order while the items come from tasks it skips.

An `Arrivals` is named by the id of the flow call that created it (`call`) and by its number
among the `Arrivals` that flow call created, from 0 (`arrivals`): a flow call that runs again
on a resume has the same id, and its code creates its `Arrivals` in the same order. An item is
a row a task emitted, by the task's key and the row's number among the rows the task emitted,
from 0; the outcome of a notice flow code sent the task (`Pending.notify`), by the task's key and
the notice's place among the notices flow code sent the task in the invocation, from 0 (`notice`),
which flow code that runs again gives again; or the task's result (`row` is null, and the row has
no `notice`). A row of the log says that the `Arrivals` gave the item at the place `place`, from
0, of the items it gave, and what the item is of (`mark`): of a result, the attempt, by the
`attempt_id` of the journal row the run made of it (`Journal.attempt_of`, kept also when the row
could not be written; of a task a resume skipped, the id of its last journal row as the invocation
began, which a row taken over from another run copies); of a row, the life of the task's emitted
rows it is in (`runs.emitted`); of an outcome, the notice, by its number in the task's notices log
(`{"notice": 4}`, `NoticeMark`); null when the run knows none:

    {"call": "0.1", "arrivals": 0, "place": 0, "key": "survey-b", "row": 3, "mark": 0, "at": "..."}
    {"call": "0.1", "arrivals": 0, "place": 1, "key": "verify-b-3", "row": null, "mark": "5f0c...", "at": "..."}
    {"call": "0.1", "arrivals": 0, "place": 2, "key": "survey-b", "row": null, "notice": 0, "mark": {"notice": 4}, "at": "..."}

A resume takes an item from the record only when the task it skips gives the attempt the record
marks: a task that a later invocation ran again gives another attempt, whose content may differ.
It takes an outcome from the record once the run gave the outcome and marks the same notice: a
notices log keeps its rows across invocations and decides one outcome of a notice, final once
decided, and a notice with an id that flow code sends again to a task a resume skipped gets the
number of the notice of its id in the life of the task's record (`runs.notices.notify`).

An `Arrivals` that follows the record a resume gave it writes nothing; once it no longer does,
it writes a row for each item it gives, before the item reaches the flow code (`append`, under
a lock, with the row on disk when it returns); once a row of it cannot be written, the run writes
no later row of it in the invocation. A reader applies the rows of one `Arrivals` in order, each
cutting the record to its place and then appending its item (`records`): an invocation that
followed the record for a while and then chose anew keeps the record's items before the place
where it did. A row whose place is past the record's end is not applied, for a row before it
could not be written or does not read: the record ends at the first place whose row is missing.
A resume reads the log once as the invocation begins, after it ended a last line whose write was
cut (`files.end_line`). A line of another shape is passed over, and its number named
(`Read.unread`).

`lean/Contraagent/Runs/Arrivals.lean` describes this module, and
`lean/Contraagent/Runs/Arrivals/Record.lean` proves what a reader reads of it.
"""

from __future__ import annotations

import json
import os
import threading
from collections.abc import Iterable
from pathlib import Path
from typing import Any, NamedTuple, TypeGuard

from contraagent._internal.runs import layout, times
from contraagent._internal.runs.files import append_lines, read_lines


class ArrivalItem(NamedTuple):
    """An item an `Arrivals` gives the flow code: the row of number `row` (from 0) that the task
    of `key` emitted; with `notice`, the outcome of the notice flow code sent the task as its
    `notice`-th (from 0) in the invocation; with neither, the task's result."""

    key: str
    row: int | None = None
    notice: int | None = None


class NoticeMark(NamedTuple):
    """The mark of the outcome of a notice (`ArrivalRow.mark`): the number of the notice in its
    task's notices log (`runs.notices`)."""

    number: int


class ArrivalRow(NamedTuple):
    """A row of the arrivals log: the `Arrivals` that the flow call of id `call` created as its
    `arrivals`-th (from 0) gave `item` at the place `place` (from 0) of the items it gave; `mark`:
    the attempt a result is of, the life a row is in, or the notice an outcome is of (see the
    module docstring), None when the run knew none."""

    call: str
    arrivals: int
    place: int
    item: ArrivalItem
    mark: str | int | NoticeMark | None = None


class RecordedArrival(NamedTuple):
    """An item of a record, with the mark of what it is of (`ArrivalRow.mark`)."""

    item: ArrivalItem
    mark: str | int | NoticeMark | None = None


class Read(NamedTuple):
    """The arrivals log, read (`read`)."""

    #: Its rows, in the order of the log.
    rows: list[ArrivalRow]
    #: The numbers, from 1, of the lines that are no row of the log.
    unread: list[int]


#: The `Arrivals` of a flow call and a number: `(call, arrivals)`.
Named = tuple[str, int]

# One append at a time, each on disk before the next begins: the rows reach the log in the
# order the driver gave the items.
_lock = threading.Lock()


def path_of(run_dir: str | os.PathLike[str]) -> Path:
    """The arrivals log of the run in `run_dir`."""
    return Path(run_dir) / layout.ARRIVALS


def append(log: str | os.PathLike[str], row: ArrivalRow) -> None:
    """Append `row` to the arrivals log `log`, with the row on disk when this returns. `OSError`
    when it cannot be written."""
    notice = {"notice": row.item.notice} if row.item.notice is not None else {}
    mark = {"notice": row.mark.number} if isinstance(row.mark, NoticeMark) else row.mark
    line = json.dumps(
        {
            "call": row.call,
            "arrivals": row.arrivals,
            "place": row.place,
            "key": row.item.key,
            "row": row.item.row,
            **notice,
            "mark": mark,
            "at": times.now_iso(),
        },
        ensure_ascii=False,
    )
    with _lock:
        append_lines(log, [line], fsync=True)


def _whole(value: object) -> TypeGuard[int]:
    """Whether `value` is a whole number: an `int`, not a `bool`, and not below 0."""
    return isinstance(value, int) and not isinstance(value, bool) and value >= 0


def _parse(line: str) -> ArrivalRow | None:
    """A line as an `ArrivalRow`, or None for a line of another shape. `at` is not read."""
    try:
        row: Any = json.loads(line)
    except ValueError:
        return None
    if not isinstance(row, dict):
        return None
    call, arrivals, place, key, number = row.get("call"), row.get("arrivals"), row.get("place"), row.get("key"), row.get("row")
    notice, mark = row.get("notice"), row.get("mark")
    if not isinstance(call, str) or not call or not isinstance(key, str) or not key:
        return None
    if not _whole(arrivals) or not _whole(place) or (number is not None and not _whole(number)):
        return None
    if notice is not None and (not _whole(notice) or number is not None):
        return None
    if isinstance(mark, dict):
        if not _whole(mark.get("notice")) or len(mark) != 1:
            return None
        mark = NoticeMark(mark["notice"])
    elif mark is not None and not _whole(mark) and not (isinstance(mark, str) and mark):
        return None
    return ArrivalRow(call, arrivals, place, ArrivalItem(key, number, notice), mark)


def read(log: str | os.PathLike[str]) -> Read:
    """The arrivals log at `log` (`parse`). An absent log is empty; `OSError` when it cannot be
    read."""
    try:
        lines, _ = read_lines(log)
    except FileNotFoundError:
        return Read([], [])
    return parse(lines)


def parse(lines: Iterable[str]) -> Read:
    """The rows of the arrivals log whose complete lines are `lines`, and the lines that are no
    row of it."""
    rows: list[ArrivalRow] = []
    unread: list[int] = []
    for n, line in enumerate(lines, 1):
        parsed = _parse(line)
        if parsed is not None:
            rows.append(parsed)
        elif line.strip():
            unread.append(n)
    return Read(rows, unread)


class Record(NamedTuple):
    """What a reader reads of the arrivals log for one `Arrivals`: the items it gave, in order, each
    with its mark, and the place of the latest row that cut a longer record (`cut`): where a resume
    stopped following the record and chose anew, None when no row did."""

    items: list[RecordedArrival]
    cut: int | None = None


def history(rows: Iterable[ArrivalRow]) -> dict[Named, Record]:
    """What a reader reads of `rows` for each `Arrivals` they name, by `(call, arrivals)`: its
    rows applied in order, each cutting the record to its place, then appending its item. A row
    whose place is past the record's end is not applied: a row before it could not be written,
    so the record ends there, and a later invocation chooses anew from that place."""
    out: dict[Named, Record] = {}
    for row in rows:
        named = (row.call, row.arrivals)
        items, cut = out.get(named, Record([]))
        if row.place > len(items):  # past the end: a row before it could not be written
            out[named] = Record(items, cut)
            continue
        if row.place < len(items):
            cut = row.place
        out[named] = Record([*items[: row.place], RecordedArrival(row.item, row.mark)], cut)
    return out


def records(rows: Iterable[ArrivalRow]) -> dict[Named, list[RecordedArrival]]:
    """The record of each `Arrivals` that `rows` name, by `(call, arrivals)` (`history`): what a
    resume gives a new `Arrivals` of that flow call and number."""
    return {named: record.items for named, record in history(rows).items()}


def record_of(rows: Iterable[ArrivalRow], call: str, arrivals: int) -> list[RecordedArrival]:
    """What a reader reads of `rows` for the `Arrivals` that the flow call `call` created as its
    `arrivals`-th (`recordOf`, with `marksOf`): its rows applied in order, from an empty record."""
    return records(row for row in rows if (row.call, row.arrivals) == (call, arrivals)).get((call, arrivals), [])
