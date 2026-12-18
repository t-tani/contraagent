"""The run's cancels log: a row for each task the run cancelled, with the reason and the cause
(`cancels.jsonl`).

Flow code cancels a task through what its task call returned (`Pending.cancel(reason)`), and
the flow driver cancels a task called with `.options(cancel_unawaited=True)` that no flow call waits
for any more, with the reason `unawaited` (`UNAWAITED`). The run appends the cancel's row, on
disk, before it tells the queue. The row names the cause of the cancel (`CAUSES`):

* `flow` (`FLOW`): flow code chose it. Every cancel through `Pending.cancel` is one, and so is
  an `unawaited` cancel to which no result that a resume redoes led. It is a fact of the run: it
  holds in the invocation that made it and in every later one. A resume reads the log as the
  invocation begins (`kept`), and cancels the task of each key such a row names as the task is
  queued, so the task never starts again.
* `redone` (`REDONE`): a result that a resume redoes led to it: the flow driver cancelled the
  task as `unawaited` once such a result had reached a flow call that created the task or waited
  for it (`FlowDriver.received`). A resume redoes a deferred, failed or partial result, the
  result of a task declared `on_resume="run_again"`, and a cancel of this cause, for it runs the task
  again: so the time box, the deadline, the failure or the cancel that led to this one may not
  come again. Such a cancel holds in the invocation that made it only: a later invocation does
  not read it as a cancel, and a resume runs the task again unless it skips it as any other.

    {"key": "survey-b", "reason": "the review found enough", "cause": "flow", "at": "..."}
    {"key": "verify-c", "reason": "unawaited", "cause": "redone", "at": "..."}

The run appends a row only for a key whose cancel no row in force records: in an invocation, the
rows of cause `flow` of the invocations before it and every row of its own. So the log holds at
most one row of a key of cause `flow`, and at most one row of a key in each invocation; a key a
cancel of cause `redone` named in an earlier invocation may have a row in a later one, of either
cause.
A reader takes a key's first row of cause `flow` (`kept`). An append that fails (a full disk)
leaves the log as it was (`files.append_or_none`), and the task is not cancelled. A resume ends a
last line whose write was cut (`files.end_line`) before it reads the log; a line of another shape
is passed over, and its number named (`Read.unread`): no cancel.

`lean/Contraagent/Runs/Cancels.lean` describes this module, and
`lean/Contraagent/Runs/Cancels/Once.lean` proves what a reader reads of it.
"""

from __future__ import annotations

import json
import os
import threading
from collections.abc import Iterable
from pathlib import Path
from typing import Any, Literal, NamedTuple

from contraagent._internal.runs import layout, times
from contraagent._internal.runs.files import append_or_none, read_lines

#: The reason of a cancel that flow code did not ask for: the flow driver cancelled a task called
#: with `.options(cancel_unawaited=True)` that no flow call waits for any more.
UNAWAITED = "unawaited"

#: The cause of a cancel, as a row of the cancels log names it.
CancelCause = Literal["flow", "redone"]
#: The cause of a cancel flow code chose: it holds in every later invocation of the run.
FLOW: CancelCause = "flow"
#: The cause of a cancel a result that a resume redoes led to: it holds in the invocation that
#: made it only.
REDONE: CancelCause = "redone"
#: The causes a row of the cancels log names, in the order the documentation gives them.
CAUSES: tuple[CancelCause, ...] = (FLOW, REDONE)


class CancelRow(NamedTuple):
    """A row of the cancels log: the key of the task cancelled, why, and the cause (`CAUSES`)."""

    key: str
    reason: str
    cause: CancelCause = FLOW


class Read(NamedTuple):
    """The cancels log, read (`read`)."""

    #: Its rows, in the order of the log.
    rows: list[CancelRow]
    #: The numbers, from 1, of the lines that are no row of the log.
    unread: list[int]


# One append at a time: the run appends a row only for a key whose cancel no row in force records.
_lock = threading.Lock()


def path_of(run_dir: str | os.PathLike[str]) -> Path:
    """The cancels log of the run in `run_dir`."""
    return Path(run_dir) / layout.CANCELS


def append(log: str | os.PathLike[str], row: CancelRow) -> None:
    """Append `row` to the cancels log `log`, with the row on disk when this returns. `OSError`
    when it cannot be written: the log is then as it was (`files.append_or_none`)."""
    line = json.dumps({"key": row.key, "reason": row.reason, "cause": row.cause, "at": times.now_iso()}, ensure_ascii=False)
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
    key, reason, cause = row.get("key"), row.get("reason"), row.get("cause")
    if not isinstance(key, str) or not key or not isinstance(reason, str) or not reason or cause not in CAUSES:
        return None
    return CancelRow(key, reason, cause)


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


def kept(rows: Iterable[CancelRow]) -> dict[str, str]:
    """The reason of each cancel of flow code's that `rows` give, by key: that of the key's first
    row of cause `flow`. These are the cancels in force as an invocation begins, which hold in
    every later invocation; a cancel of cause `redone` is not among them."""
    out: dict[str, str] = {}
    for row in rows:
        if row.cause == FLOW:
            out.setdefault(row.key, row.reason)
    return out


def last_of(rows: Iterable[CancelRow]) -> dict[str, CancelRow]:
    """Each key's last row in `rows`: the latest cancel of its task, of either cause."""
    return {row.key: row for row in rows}
