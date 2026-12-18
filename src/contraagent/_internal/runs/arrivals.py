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
which flow code that runs again gives again; a question the task asked (`Pending.asks()`), by the
task's key and the question's number among the questions of its life, from 0 (`ask`); the
deadline of a time box (`contraagent.time_box`), by the id of the flow call of the box and its
number among the boxes of that flow call, from 0 (`deadline`), with the empty key, for a box is of
no task; or the task's result (`row` is null, and the row has no `notice`, `ask` or `deadline`). A row
of the log says that the `Arrivals` gave the item at the place `place`, from 0, of the items it
gave, and what the item is of (`mark`): of a result, the attempt, by the `attempt_id` of the
journal row the run made of it (`Journal.attempt_of`, kept also when the row could not be written;
of a task a resume skipped, the id of its last journal row as the invocation began, which a row
taken over from another run copies); of a row or a question, the life of the task's emitted rows
it is in (`runs.emitted`); of an outcome, the ticket of the notice (`runs.notices.Ticket`,
`NoticeMark`): its number in the task's notices log (`{"notice": 4}`), or the refusal it got as it
was sent (`{"notice": "ended"}`), which is its outcome; of a box's deadline, the box's number (`{"deadline": 0}`,
`DeadlineMark`); null when the run knows none:

    {"call": "0.1", "arrivals": 0, "place": 0, "key": "survey-b", "row": 3, "mark": 0, "at": "..."}
    {"call": "0.1", "arrivals": 0, "place": 1, "key": "verify-b-3", "row": null, "mark": "5f0c...", "at": "..."}
    {"call": "0.1", "arrivals": 0, "place": 2, "key": "survey-b", "row": null, "notice": 0, "mark": {"notice": 4}, "at": "..."}
    {"call": "0.1", "arrivals": 0, "place": 3, "key": "survey-b", "row": null, "ask": 0, "mark": 0, "at": "..."}
    {"call": "0.1", "arrivals": 0, "place": 4, "key": "", "row": null, "deadline": {"call": "0.1", "number": 0},
     "mark": {"deadline": 0}, "at": "..."}

A row of another shape is no row: a row with more than one of `notice`, `ask` and `deadline`, one of
them beside a `row` that is not null, a deadline with a key, or another item with none.

A resume takes an item from the record only when the task it skips gives the attempt the record
marks: a task that a later invocation ran again gives another attempt, whose content may differ.
It takes an outcome from the record once the run gave the outcome and the notice has the ticket the
record marks: a notices log keeps its rows across invocations and decides one outcome of a notice,
final once decided, and a refusal is the outcome; a notice with an id that flow code sends again to a
task a resume skipped gets the ticket of the notice of its id in the life of the task's record, its
number or its refusal (`runs.notices.notify`). The outcome of a notice refused otherwise than the
record marks may differ from the recorded one, and the resume chooses anew from there.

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

The deadline of each time box is in a log of its own, the deadlines log (`deadlines.jsonl`), so
that a reader of either log reads rows of one shape. As flow code enters a box, the run appends its
deadline by the wall clock (`DeadlineRow`), on disk, before the box exists (`append_deadline`),
unless a resume kept the deadline of that box; an append that fails leaves the log as it was and
raises, and flow code gets no box. A resume that keeps the deadlines (`[run] deadline_from` is
`"run"` or `"chain"`) reads the log once as the invocation begins (`read_deadlines`) and gives a
box entered again the deadline of its first row (`deadline_of`), so that it passes when it passed
before, at once when that time is past:

    {"call": "0.1", "number": 0, "time": "2026-12-16T10:47:50.123456+00:00", "at": "..."}

`lean/Contraagent/Runs/Arrivals.lean` describes this module, and
`lean/Contraagent/Runs/Arrivals/Record.lean` proves what a reader reads of it.
"""

from __future__ import annotations

import json
import os
import threading
from collections.abc import Iterable
from datetime import datetime
from pathlib import Path
from typing import Any, NamedTuple, TypeGuard

from contraagent._internal.runs import layout, notices, times
from contraagent._internal.runs.files import append_lines, append_or_none, read_lines


class ArrivalItem(NamedTuple):
    """An item an `Arrivals` gives the flow code: the row of number `row` (from 0) that the task
    of `key` emitted; with `notice`, the outcome of the notice flow code sent the task as its
    `notice`-th (from 0) in the invocation; with `ask`, the question of that number (from 0) that
    the task asked in its life; with `deadline`, the deadline that the flow call of the id
    `deadline[0]` made as its `deadline[1]`-th (from 0), with the empty key; with none of them, the
    task's result."""

    key: str
    row: int | None = None
    notice: int | None = None
    ask: int | None = None
    deadline: tuple[str, int] | None = None

    def well_formed(self) -> bool:
        """Whether the item has a shape the driver gives: a row or a result, or an outcome, a
        question or a deadline with no row, a deadline with the empty key. An item of a record of
        another shape is no next item of any source."""
        kinds = (self.notice is not None) + (self.ask is not None) + (self.deadline is not None)
        if kinds == 0:
            return True
        return kinds == 1 and self.row is None and (self.deadline is None or self.key == "")


class NoticeMark(NamedTuple):
    """The mark of the outcome of a notice (`ArrivalRow.mark`): its ticket (`runs.notices.Ticket`),
    the number of the notice in its task's notices log, or the refusal it got as it was sent."""

    ticket: notices.Ticket


class DeadlineMark(NamedTuple):
    """The mark of a time box's deadline (`ArrivalRow.mark`): the box's number among the boxes of
    its flow call, from 0."""

    number: int


def same_mark(a: str | int | NoticeMark | DeadlineMark | None, b: str | int | NoticeMark | DeadlineMark | None) -> bool:
    """Whether two marks are one: of one kind and one value (a `NoticeMark` is no `DeadlineMark`
    of the same number)."""
    return type(a) is type(b) and a == b


class ArrivalRow(NamedTuple):
    """A row of the arrivals log: the `Arrivals` that the flow call of id `call` created as its
    `arrivals`-th (from 0) gave `item` at the place `place` (from 0) of the items it gave; `mark`:
    the attempt a result is of, the life a row or a question is in, the ticket of the notice an
    outcome is of, or the number of a deadline (see the module docstring), None when the run knew
    none."""

    call: str
    arrivals: int
    place: int
    item: ArrivalItem
    mark: str | int | NoticeMark | DeadlineMark | None = None


class RecordedArrival(NamedTuple):
    """An item of a record, with the mark of what it is of (`ArrivalRow.mark`)."""

    item: ArrivalItem
    mark: str | int | NoticeMark | DeadlineMark | None = None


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
    item = row.item
    notice = {"notice": item.notice} if item.notice is not None else {}
    ask = {"ask": item.ask} if item.ask is not None else {}
    deadline = {"deadline": {"call": item.deadline[0], "number": item.deadline[1]}} if item.deadline is not None else {}
    mark = row.mark
    if isinstance(mark, NoticeMark):
        shown: object = {"notice": mark.ticket}
    elif isinstance(mark, DeadlineMark):
        shown = {"deadline": mark.number}
    else:
        shown = mark
    line = json.dumps(
        {
            "call": row.call,
            "arrivals": row.arrivals,
            "place": row.place,
            "key": item.key,
            "row": item.row,
            **notice,
            **ask,
            **deadline,
            "mark": shown,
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
    notice, ask, deadline, mark = row.get("notice"), row.get("ask"), row.get("deadline"), row.get("mark")
    if not isinstance(call, str) or not call or not isinstance(key, str):
        return None
    if not _whole(arrivals) or not _whole(place) or (number is not None and not _whole(number)):
        return None
    if (notice is not None and not _whole(notice)) or (ask is not None and not _whole(ask)):
        return None
    named: tuple[str, int] | None = None
    if deadline is not None:
        if not isinstance(deadline, dict) or len(deadline) != 2:
            return None
        made, nth = deadline.get("call"), deadline.get("number")
        if not isinstance(made, str) or not made or not _whole(nth):
            return None
        named = (made, nth)
    item = ArrivalItem(key, number, notice, ask, named)
    if not item.well_formed() or (named is None and not key):
        return None
    reads, parsed = _mark(mark)
    return ArrivalRow(call, arrivals, place, item, parsed) if reads else None


def _mark(mark: object) -> tuple[bool, str | int | NoticeMark | DeadlineMark | None]:
    """A row's `mark`: whether it reads as a mark, and the mark."""
    if isinstance(mark, dict):
        notice, deadline = mark.get("notice"), mark.get("deadline")
        if len(mark) == 1 and (_whole(notice) or notice in notices.REFUSALS):
            return True, NoticeMark(notice)
        if len(mark) == 1 and _whole(deadline):
            return True, DeadlineMark(deadline)
        return False, None
    if mark is None or _whole(mark) or (isinstance(mark, str) and mark):
        return True, mark
    return False, None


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


class DeadlineRow(NamedTuple):
    """A row of the deadlines log: the code of the flow call of id `call` entered its `number`-th
    time box (from 0), whose deadline is `time` by the wall clock."""

    call: str
    number: int
    time: datetime


class DeadlinesRead(NamedTuple):
    """The deadlines log, read (`read_deadlines`)."""

    #: Its rows, in the order of the log.
    rows: list[DeadlineRow]
    #: The numbers, from 1, of the lines that are no row of the log.
    unread: list[int]


def deadlines_path_of(run_dir: str | os.PathLike[str]) -> Path:
    """The deadlines log of the run in `run_dir`."""
    return Path(run_dir) / layout.DEADLINES


def append_deadline(log: str | os.PathLike[str], row: DeadlineRow) -> None:
    """Append `row` to the deadlines log `log`, with the row on disk when this returns. `OSError`
    when it cannot be written: the log is then as it was (`files.append_or_none`)."""
    line = json.dumps(
        {"call": row.call, "number": row.number, "time": row.time.isoformat(timespec="microseconds"), "at": times.now_iso()},
        ensure_ascii=False,
    )
    append_or_none(log, [line])


def _parse_deadline(line: str) -> DeadlineRow | None:
    """A line as a `DeadlineRow`, or None for a line of another shape. `at` is not read."""
    try:
        row: Any = json.loads(line)
    except ValueError:
        return None
    if not isinstance(row, dict):
        return None
    call, number, time = row.get("call"), row.get("number"), times.parse_iso(row.get("time"))
    if not isinstance(call, str) or not call or not _whole(number) or time is None:
        return None
    return DeadlineRow(call, number, time)


def read_deadlines(log: str | os.PathLike[str]) -> DeadlinesRead:
    """The deadlines log at `log` (`parse_deadlines`). An absent log is empty; `OSError` when it
    cannot be read."""
    try:
        lines, _ = read_lines(log)
    except FileNotFoundError:
        return DeadlinesRead([], [])
    return parse_deadlines(lines)


def parse_deadlines(lines: Iterable[str]) -> DeadlinesRead:
    """The rows of the deadlines log whose complete lines are `lines`, and the lines that are no
    row of it."""
    rows: list[DeadlineRow] = []
    unread: list[int] = []
    for n, line in enumerate(lines, 1):
        parsed = _parse_deadline(line)
        if parsed is not None:
            rows.append(parsed)
        elif line.strip():
            unread.append(n)
    return DeadlinesRead(rows, unread)


def deadline_of(rows: Iterable[DeadlineRow], call: str, number: int) -> datetime | None:
    """The time `rows` give the `number`-th deadline of the flow call `call` (`deadlineOf`): that of
    its first row; None with no row of it."""
    return next((row.time for row in rows if (row.call, row.number) == (call, number)), None)


def deadline_times(rows: Iterable[DeadlineRow]) -> dict[tuple[str, int], datetime]:
    """The time of each deadline `rows` name, by `(call, number)` (`deadline_of`): that of its first
    row, which a resume gives the deadline made again."""
    out: dict[tuple[str, int], datetime] = {}
    for row in rows:
        out.setdefault((row.call, row.number), row.time)
    return out
