"""What comes back from a worker's copy of a working directory: which of the changes the worker
reports are written to the directory itself, and when.

An attempt of a task on a worker works in a copy of the task's working directory, made as the
attempt starts (`Mirror.begin`). When the attempt ends, the worker reports what changed in the
copy. The worker runs where the task's coding agent has a shell, so its report may say
anything: a path outside the task's `changes` patterns, a path that leaves the directory, a file
the attempt never wrote. Only an attempt that ended ok, or one of a kind that keeps a failed
attempt's changes, is written back (`Mirror.finish`); of its report, only a change of a path that
stays in the directory (`safe_path`) and that the task's patterns declare is written, and none
when a file it would write changed in the directory since the copy was made. The check compares
the files an attempt writes, not those it read: it gives snapshot isolation (the first
write-back wins), not a serial order.

The functions decide; the caller reads the directory (`Read`: a path's digest, None where there
is no file) and writes the changes `write_back` keeps, in their order, under the directory's lock
between the check and the writes. `lean/Contraagent/Remote/Mirror.lean` describes them;
`Mirror/WriteBack.lean` and `Mirror/Apart.lean` prove what they keep.
"""

from __future__ import annotations

from collections.abc import Callable, Sequence
from dataclasses import dataclass, field

from contraagent._internal.execution.changes import excluded, matcher, split

#: A path's digest in the working directory, None where there is no file.
Read = Callable[[str], str | None]


@dataclass(frozen=True)
class Change:
    """A change the worker reports of one path of its copy: the digest of the file it left there,
    None for a file it removed."""

    path: str
    digest: str | None


@dataclass(frozen=True)
class Written:
    """The kept changes are to be written, in their order (`kept`); `ignored`: the paths of the
    report left out, not declared or leaving the directory."""

    kept: tuple[Change, ...]
    ignored: tuple[str, ...]


@dataclass(frozen=True)
class Refused:
    """Nothing is written: `path`, which a kept change would write, changed in the directory
    since the copy was made."""

    path: str


@dataclass(frozen=True)
class Dropped:
    """Nothing is written: the attempt failed, and its kind does not keep a failed attempt's changes."""


@dataclass(frozen=True)
class Unknown:
    """Nothing is written: there is no copy of that name (its write-back was done already)."""


WriteBack = Written | Refused | Dropped | Unknown


def safe_path(path: str) -> bool:
    """Whether a path a worker reports stays in the working directory: relative, with `/` between
    its segments, no `\\`, and no segment that is empty, `.` or `..`."""
    return not path.startswith("/") and "\\" not in path and all(seg not in ("", ".", "..") for seg in path.split("/"))


def declared_by(patterns: Sequence[str]) -> Callable[[str], bool]:
    """Whether a task's `changes` patterns declare a path relative to its working directory: a
    covering pattern matches it or a directory it is under, and no `!` pattern leaves it out
    (`matcher` and `excluded` of `execution/changes.py`, as `Changes` scans them)."""
    match = matcher(split(patterns)[0])

    def declared(path: str) -> bool:
        parts = path.split("/")
        return any(match("/".join(parts[:n])) for n in range(1, len(parts) + 1)) and not excluded(patterns, path)

    return declared


def write_back(declared: Callable[[str], bool], before: Read, now: Read, write: bool, changes: Sequence[Change]) -> WriteBack:
    """What a write-back does on the directory as it is `now`: nothing unless the attempt's
    changes are to be written (`write`); else the changes of a path that stays in the directory
    and that the task's patterns declare, unless one of their paths no longer holds what it held
    when the copy was made (`before`)."""
    if not write:
        return Dropped()
    kept = tuple(ch for ch in changes if safe_path(ch.path) and declared(ch.path))
    stale = next((ch for ch in kept if now(ch.path) != before(ch.path)), None)
    if stale is not None:
        return Refused(stale.path)
    return Written(kept, tuple(ch.path for ch in changes if not (safe_path(ch.path) and declared(ch.path))))


@dataclass
class Mirror:
    """The copies whose attempts have not ended, by the name of the copy on the worker
    (`workspace`): the directory as it was when each copy was made."""

    copies: dict[str, Read] = field(default_factory=dict)

    def begin(self, workspace: str, before: Read) -> None:
        """A copy of the directory as it is now (`before`), for an attempt that starts."""
        self.copies[workspace] = before

    def finish(
        self,
        workspace: str,
        declared: Callable[[str], bool],
        now: Read,
        ok: bool,
        keeps_failed: bool,
        changes: Sequence[Change],
    ) -> WriteBack:
        """The attempt of a copy ended, `ok` or not, and the worker reported `changes`: the copy is
        written back once (`write_back`), and is then gone. A name with no copy writes nothing."""
        before = self.copies.pop(workspace, None)
        if before is None:
            return Unknown()
        return write_back(declared, before, now, ok or keeps_failed, changes)
