"""The checkpoints of a Python task (`contraagent.checkpoint(name, fn)`): the value of each,
recorded the first time, so that a later run of the task's function gets it back instead of calling
`fn` again: a fresh attempt (`retry_on`), a resume that runs the task again, and a run that resumes
from the run (`checkpoints/<file_name(key)>.jsonl`).

A row holds one value recorded: its name, the fingerprint of the task as it ran
(`Task.fingerprint`), the value as JSON, and the attempt and session that recorded it. A value
belongs to its name and its fingerprint: a run of the task with another fingerprint finds none of
the values of the first, and records its own. The log is appended to, never rewritten:

    {"name": "token", "fingerprint": "9f86d0...", "value": {...}, "attempt": 0, "session": "0.1a2b3c", "at": "..."}

`checkpoint` looks for the value recorded first of its name and fingerprint (`find`) under the lock
of the run's checkpoints (`files.folder_locked` on `checkpoints/.lock`) and returns it from the
record, and `fn` is not called. With none, it calls `fn`, outside the lock: an exception reaches the
caller and nothing is recorded; a value is kept under the lock (`keep`), which looks for the log's
value again first, so that a value another thread of the task recorded while `fn` ran comes first.
`checkpoint` returns the value recorded first, read back from its JSON, so a later run gets the same
value as the first. While it holds the lock, it tells its caller what it returns and whether that
came from the record (`Told`), so the calls of a log are told in the order their values were
decided. A row that cannot be appended raises `OSError`, and nothing is recorded; a row a kill cut is
a line no reader reads as a row (`files`), and a run ends that line as it opens (`end_line`).

A resume reads the log as the earlier invocations left it, and a run that resumes from another
begins with a copy of it (`execution.resume_from`). The log is not the emitted rows log: flow code
never reads it, and no kind's cap or carry applies to it.

`lean/Contraagent/Runs/Checkpoints.lean` describes this module, and
`Runs/Checkpoints/Found.lean` proves that a value `checkpoint` returned is returned unchanged from
the record by every later call with the same name and fingerprint, which does not call `fn`, and
that a call whose `fn` raised, or whose row could not be appended, records nothing.
"""

from __future__ import annotations

import json
import os
from collections.abc import Callable, Iterable, Mapping
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Protocol

from contraagent._internal.runs import files, layout, times
from contraagent._internal.runs.files import append_lines, folder_locked


@dataclass(frozen=True)
class Checkpoint:
    """One value recorded (a row of the log): its name, the fingerprint of the task that recorded
    it, the value (JSON, as read back), and the attempt and session that recorded it."""

    name: str
    fingerprint: str
    value: Any
    attempt: int
    session: str


class Told(Protocol):
    """What a call of `checkpoint` tells while it holds the lock, as it decides what it returns: the
    value, and whether it came from the record (`from_record`) rather than from this call's `fn`."""

    def __call__(self, value: Any, from_record: bool, /) -> None: ...


def _untold(value: Any, from_record: bool, /) -> None:
    """Tells no one."""


def path_of(run_dir: str | os.PathLike[str], key: str, format: int = layout.FORMAT) -> Path:
    """The checkpoints log of task `key` in the run directory `run_dir`."""
    return Path(run_dir) / layout.checkpoints(key, format)


def _parse_row(row: Mapping[str, Any]) -> Checkpoint | None:
    name, fingerprint, attempt = row.get("name"), row.get("fingerprint"), row.get("attempt")
    if not isinstance(name, str) or not isinstance(fingerprint, str) or "value" not in row:
        return None
    if not isinstance(attempt, int) or isinstance(attempt, bool) or attempt < 0:
        return None
    return Checkpoint(name, fingerprint, row["value"], attempt, str(row.get("session", "")))


def parse(rows: Iterable[Mapping[str, Any]]) -> list[Checkpoint]:
    """The values the rows record, in order; a row of another shape is passed over."""
    return [found for row in rows if (found := _parse_row(row)) is not None]


def read(log: str | os.PathLike[str]) -> list[Checkpoint]:
    """Every value the log records, in order; empty for an absent log. `OSError` when it cannot
    be read."""
    return parse(files.read_rows(log))


def find(log: str | os.PathLike[str], name: str, fingerprint: str) -> Checkpoint | None:
    """The value recorded first of `name` for `fingerprint` (`find`); None when none is."""
    return next((row for row in read(log) if row.name == name and row.fingerprint == fingerprint), None)


def keep(
    log: str | os.PathLike[str], name: str, fingerprint: str, value: Any, *, attempt: int, session: str, told: Told = _untold
) -> Checkpoint:
    """Keep `value`, a JSON value, as the value of `name` for `fingerprint` (`keep`), under the lock
    of the run's checkpoints: the value found first when the log holds one, else a row appended, on
    disk when this returns; `told` is told which, under the lock. The value recorded first, read
    back from its JSON. TypeError for a value that is not JSON, or that reads back from its JSON as
    another value (a tuple, a dict with keys that are not strings), OSError when the row cannot be
    appended; neither records anything, nor is told."""
    try:
        text = json.dumps(value, ensure_ascii=False, separators=(",", ":"), allow_nan=False)
    except (TypeError, ValueError) as exc:
        raise TypeError(f"checkpoint {name!r}: not a JSON value ({exc})") from exc
    if json.loads(text) != value:
        raise TypeError(f"checkpoint {name!r}: {value!r} reads back from its JSON as another value; give it as JSON")
    path = Path(log)
    with folder_locked(path):
        found = find(path, name, fingerprint)
        if found is not None:
            told(found.value, True)
            return found
        row = {"name": name, "fingerprint": fingerprint, "value": json.loads(text), "attempt": attempt, "session": session}
        append_lines(path, [json.dumps({**row, "at": times.now_iso()}, ensure_ascii=False)], fsync=True)
        kept = Checkpoint(name, fingerprint, json.loads(text), attempt, session)
        told(kept.value, False)
    return kept


def checkpoint(
    log: str | os.PathLike[str],
    name: str,
    fingerprint: str,
    fn: Callable[[], Any],
    *,
    attempt: int,
    session: str,
    told: Told = _untold,
) -> Any:
    """The value of `name` for `fingerprint` (`checkpoint`): the one found under the lock, from the
    record, without calling `fn`; else what `fn` returns, kept (`keep`). `told` is told the value and
    whether it came from the record, under the lock. What `fn` raises reaches the caller, and nothing
    is recorded."""
    path = Path(log)
    with folder_locked(path):
        found = find(path, name, fingerprint)
        if found is not None:
            told(found.value, True)
            return found.value
    return keep(path, name, fingerprint, fn(), attempt=attempt, session=session, told=told).value


def end_line(log: str | os.PathLike[str]) -> None:
    """End the log's last line when its write was cut (`files.end_line`), under the lock.
    `OSError` when it cannot be ended."""
    path = Path(log)
    with folder_locked(path):
        files.end_line(path)
