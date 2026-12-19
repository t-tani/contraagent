"""What comes back from a worker's copy of a working directory: which of the changes the worker
reports are written to the directory itself, and when.

An attempt of a task on a worker works in a copy of the task's working directory, made as the
attempt starts (`Mirror.begin`). When the attempt ends, the worker reports what changed in the
copy. The worker runs where the task's coding agent has a shell, so its report may say
anything: a path outside the task's `changes` patterns, a path that leaves the directory, a file
the attempt never wrote. Only an attempt that ended ok, or one of a kind that keeps a failed
attempt's changes, is written back (`Mirror.finish`); of its report, only a change of a path that
stays in the directory (`safe_path`) and that the task's patterns declare is written, none when
the attempt is of a kind with a confinement and one of those paths goes into a git directory
(`git_path`: its hooks and config would run outside the confinement), and none when a file it
would write changed in the directory since the copy was made. The check compares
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
class IntoGit:
    """Nothing is written: the attempt, of a kind with a confinement, changed `paths`, which go
    into a git directory (`git_path`)."""

    paths: tuple[str, ...]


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


WriteBack = Written | IntoGit | Refused | Dropped | Unknown

#: The code points HFS+ leaves out of a name (git's `next_hfs_char`).
HFS_IGNORED = frozenset(
    (0x200C, 0x200D, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x206A, 0x206B, 0x206C, 0x206D, 0x206E, 0x206F, 0xFEFF)
)


def _lower(text: str) -> str:
    """`text` with its ASCII letters in lower case, and no other character changed."""
    return "".join(chr(ord(ch) + 32) if "A" <= ch <= "Z" else ch for ch in text)


def git_name(name: str) -> bool:
    """Whether a name is a git directory's in a form some host reads as `.git`: to NTFS (git's
    `is_ntfs_dotgit`: `.git` or its short name `git~1`, then nothing but dots and spaces up to
    the end or a `:`) or to HFS+ (git's `is_hfs_dotgit`: `.git` once the code points HFS+ leaves
    out are), in any case."""
    low = _lower(name)
    rest = low[4:] if low.startswith(".git") else low[5:] if low.startswith("git~1") else None
    if rest is not None and all(ch in ". " for ch in rest.split(":", 1)[0]):
        return True
    return "".join(ch for ch in low if ord(ch) not in HFS_IGNORED) == ".git"


def git_path(path: str) -> bool:
    """Whether a path goes into a git directory: one of its segments is a git directory's name
    (`git_name`)."""
    return any(git_name(seg) for seg in path.split("/"))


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


def write_back(
    declared: Callable[[str], bool], before: Read, now: Read, write: bool, confined: bool, changes: Sequence[Change]
) -> WriteBack:
    """What a write-back does on the directory as it is `now`: nothing unless the attempt's
    changes are to be written (`write`); nothing, the paths named, when the attempt is of a kind
    with a confinement (`confined`) and a change it would write goes into a git directory; else
    the changes of a path that stays in the directory and that the task's patterns declare,
    unless one of their paths no longer holds what it held when the copy was made (`before`)."""
    if not write:
        return Dropped()
    kept = tuple(ch for ch in changes if safe_path(ch.path) and declared(ch.path))
    into = tuple(ch.path for ch in kept if git_path(ch.path))
    if confined and into:
        return IntoGit(into)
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
        confined: bool,
        changes: Sequence[Change],
    ) -> WriteBack:
        """The attempt of a copy ended, `ok` or not, and the worker reported `changes`: the copy is
        written back once (`write_back`), and is then gone. A name with no copy writes nothing.
        `confined`: the attempt's kind has a confinement."""
        before = self.copies.pop(workspace, None)
        if before is None:
            return Unknown()
        return write_back(declared, before, now, ok or keeps_failed, confined, changes)
