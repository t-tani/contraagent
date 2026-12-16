"""The run's cancels log: a row for each task the run cancelled, with the reason
(`cancels.jsonl`).

Flow code cancels a task through what its task call returned (`Pending.cancel(reason)`), and
the flow driver cancels a task called with `.options(cancellable=True)` that no flow call waits
for any more, with the reason `unawaited` (`UNAWAITED`). A cancel is a fact of the run: the run
appends its row, on disk, before it tells the queue, and it holds in the invocation that made it
and in every later one. A resume reads the log as the invocation begins, and cancels the task of
each key it names as the task is queued, so the task never starts again:

    {"key": "survey-b", "reason": "the review found enough", "at": "..."}
    {"key": "verify-c", "reason": "unawaited", "at": "..."}

The log holds one row of a key at most: the run appends none for a key the log has a row of, so a
second cancel of a task adds nothing. A reader takes a key's first row (`reason_of`). An append
that fails (a full disk) leaves the log as it was (`files.append_or_none`), and the task is not
cancelled. A resume ends a last line whose write was cut (`files.end_line`) before it reads the
log; a line of another shape is passed over, and its number named (`Read.unread`): no cancel.

`lean/Contraagent/Runs/Cancels.lean` describes this module, and
`lean/Contraagent/Runs/Cancels/Once.lean` proves what a reader reads of it.
"""

from __future__ import annotations

import json
import os
import threading
from collections.abc import Iterable
from pathlib import Path
from typing import Any, NamedTuple

from contraagent._internal.runs import layout, times
from contraagent._internal.runs.files import append_or_none, read_lines

#: The reason of a cancel that flow code did not ask for: the flow driver cancelled a task called
#: with `.options(cancellable=True)` that no flow call waits for any more.
UNAWAITED = "unawaited"


class CancelRow(NamedTuple):
    """A row of the cancels log: the key of the task cancelled, and why."""

    key: str
    reason: str


class Read(NamedTuple):
    """The cancels log, read (`read`)."""

    #: Its rows, in the order of the log.
    rows: list[CancelRow]
    #: The numbers, from 1, of the lines that are no row of the log.
    unread: list[int]


# One append at a time: the run appends a row only for a key the log has none of.
_lock = threading.Lock()


def path_of(run_dir: str | os.PathLike[str]) -> Path:
    """The cancels log of the run in `run_dir`."""
    return Path(run_dir) / layout.CANCELS


def append(log: str | os.PathLike[str], row: CancelRow) -> None:
    """Append `row` to the cancels log `log`, with the row on disk when this returns. `OSError`
    when it cannot be written: the log is then as it was (`files.append_or_none`)."""
    line = json.dumps({"key": row.key, "reason": row.reason, "at": times.now_iso()}, ensure_ascii=False)
    with _lock:
        append_or_none(log, [line])


def _parse(line: str) -> CancelRow | None:
    """A line as a `CancelRow`, or None for a line of another shape. `at` is not read."""
    try:
        row: Any = json.loads(line)
    except ValueError:
        return None
    if not isinstance(row, dict):
        return None
    key, reason = row.get("key"), row.get("reason")
    if not isinstance(key, str) or not key or not isinstance(reason, str) or not reason:
        return None
    return CancelRow(key, reason)


def read(log: str | os.PathLike[str]) -> Read:
    """The cancels log at `log` (`parse`). An absent log is empty; `OSError` when it cannot be
    read."""
    try:
        lines, _ = read_lines(log)
    except FileNotFoundError:
        return Read([], [])
    return parse(lines)


def parse(lines: Iterable[str]) -> Read:
    """The rows of the cancels log whose complete lines are `lines`, and the lines that are no row
    of it."""
    rows: list[CancelRow] = []
    unread: list[int] = []
    for n, line in enumerate(lines, 1):
        parsed = _parse(line)
        if parsed is not None:
            rows.append(parsed)
        elif line.strip():
            unread.append(n)
    return Read(rows, unread)


def reason_of(rows: Iterable[CancelRow], key: str) -> str | None:
    """The reason `rows` give of the cancel of the task of `key`: that of the first row of the key;
    None when no row has the key, and the task is not cancelled."""
    return next((row.reason for row in rows if row.key == key), None)


def reasons(rows: Iterable[CancelRow]) -> dict[str, str]:
    """The reason of each key `rows` name (`reason_of`): the first row of each key."""
    out: dict[str, str] = {}
    for row in rows:
        out.setdefault(row.key, row.reason)
    return out
