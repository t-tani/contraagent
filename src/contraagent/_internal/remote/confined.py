"""A confined launch on its worker: the input its plan is made from (`confine.ConfineInput`), its
egress, the start of each of its processes under the plan (`Confined.wrap`), and, once it ended,
what it records (`Confined.finish`): the digest of what the worker enforced, whether the
confinement held, and the requests its egress refused.

The confinement held when the launch started a process under its plan, each process it started
got past `enter.py` (its mark says `ok`), and every file of the copy the launch could not write
is as the run sent it, at its path. A launch whose confinement did not hold ends
`launch_failed`, not retried, and nothing of it comes back. After a launch that changed the
content of a file it could not write, the worker confines no other; a launch that moved or
removed one (by renaming a directory above it) broke only its own copy.

The launch writes its state directory and the writable directories of its copy, so the worker
reads and writes there through no link the launch left, and never waits on what it finds
(`platform/beneath.py`).

A launch on a login of the worker's gets a copy of the login in its state directory
(`place_login`): of its file, or of its entry in its coding agent's store (`LoginStore`). Once it
ended, the worker reads the copy back and writes it in place of its own login only as
`confine.settle_login` decides: a login of the same account, newer, over a login of the worker's
that did not change meanwhile; the record says what became of the copy (`Placed.settle`).
"""

from __future__ import annotations

import errno
import hashlib
import json
import os
import stat
import sys
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass, field, replace
from pathlib import Path
from typing import Any

from contraagent._internal.backends.base import Backend
from contraagent._internal.backends.launch import Confinement, Launch, Login, LoginStore, Needs, holes_of
from contraagent._internal.backends.process import Wrapped
from contraagent._internal.execution.changes import covered
from contraagent._internal.platform import beneath
from contraagent._internal.remote import bwrap
from contraagent._internal.remote.confine import (
    EGRESS_SOCKET,
    STATE_VARIABLES,
    ConfineInput,
    Hello,
    HostPath,
    LoginOutcome,
    Misplaced,
    Missing,
    Plan,
    Refusal,
    host_entry,
    host_path,
    names_git,
    prepare,
    read_patterns,
    refused_by_file,
    rel_segments,
    render_path,
    settle_login,
    through_no_link,
    unconfining,
)
from contraagent._internal.remote.egress import Egress, own_addresses

#: How many of the requests its egress refused a launch's record lists.
FIRST_REFUSED = 20

#: The longest mark of a process the worker reads (`ok`, or why it did not start).
MARK_LIMIT = 4096

#: The longest key file a credential names that the worker copies into a state directory.
KEY_LIMIT = 1 << 20

#: Why the worker kept its own login, in words, by the outcome of a launch's copy.
_KEPT = {
    LoginOutcome.UNFIT: "the copy is not a regular file the worker reads",
    LoginOutcome.MALFORMED: "the copy is not a login of its coding agent",
    LoginOutcome.SOURCE: "the worker's own login is no longer a login it reads",
    LoginOutcome.UNNAMED: "the copy or the worker's own login names no account",
    LoginOutcome.OTHER_ACCOUNT: "the copy names another account than the worker's own login",
    LoginOutcome.NOT_NEWER: "the copy is not newer than the worker's own login",
}


@dataclass(frozen=True)
class Placed:
    """A launch's copy of its login: where the worker keeps the login (`store`), the login the
    worker placed, and how the launch's coding agent reads a login (`Backend.read_login`)."""

    store: LoginStore
    placed: bytes
    parse: Callable[[bytes], Login | None]

    def settle(self, state: Path) -> tuple[LoginOutcome, str]:
        """Read the copy back, and write it in place of the worker's login when `settle_login`
        says so, if the worker's login is still the one it decided on (`LoginStore.write_back`);
        the outcome and, for a copy the worker did not write, why."""
        try:
            copy: bytes | None = self.store.read_copy(state)
            unfit = ""
        except (OSError, ValueError) as exc:
            copy, unfit = None, str(exc)
        try:
            source: bytes | None = self.store.read()
        except OSError:
            source = None
        after, outcome = settle_login(self.parse, self.placed, source, copy)
        if outcome is LoginOutcome.WRITTEN and after is not None and source is not None:
            try:
                self.store.write_back(after, source)
            except OSError as exc:  # the old login stays whole: the new one replaces it whole, or not at all
                return LoginOutcome.SOURCE, f"the worker's own login could not be replaced: {exc}"
        why = _KEPT.get(outcome, "")
        return outcome, f"{why}: {unfit}" if unfit else why


def place_login(store: LoginStore, state: Path, parse: Callable[[bytes], Login | None]) -> Placed:
    """Put a copy of the worker's login that `store` keeps in the state directory
    (`LoginStore.place`). Raises `OSError` when the worker has no such login."""
    login = store.read()
    store.place(state, login)
    return Placed(store, login, parse)


@dataclass(frozen=True)
class Shipped:
    """The files of a launch's copy, by their path in it, split by what the plan lets the launch
    do: those it may write (`writable`), those under a writable directory it may not
    (`read_only`, mounted read-only again), and the digest of each it may not write (`fixed`)."""

    areas: tuple[HostPath, ...]
    read_only: tuple[HostPath, ...]
    fixed: dict[str, str] = field(default_factory=dict)


def shipped(confinement: Confinement, write: Sequence[HostPath], outputs: Sequence[HostPath], files: Sequence[Sequence[Any]]) -> Shipped:
    """Split the files the run put in a copy (`[path, digest, mode]` each): a file of the working
    directory (`cwd/`) that a `read` pattern matches, and every other file but the outputs, is
    read-only; a file under a writable directory (`write`, `outputs`) that is not read-only is
    the launch's to write."""
    reads = covered(read_patterns(confinement))
    areas = (*write, *outputs)
    read_only: list[HostPath] = []
    fixed: dict[str, str] = {}
    for rel, sha, *_ in files:
        path = tuple(rel_segments(str(rel)))
        under = any(path[: len(a)] == a for a in areas)
        if path[:1] == ("cwd",):
            locked = reads("/".join(path[1:]))
        else:
            locked = not any(path[: len(o)] == o for o in outputs)
        if locked or not under:
            fixed["/".join(path)] = str(sha)
        if locked and under:
            read_only.append(path)
    return Shipped(areas, tuple(read_only), fixed)


@dataclass
class Confined:
    """A launch's confinement on its worker, from its plan to its record."""

    plan: Plan
    given: ConfineInput
    egress: Egress
    executable: str
    host: bwrap.Host
    place: Path
    fixed: dict[str, str]
    log: Path
    confinement: Confinement
    #: The device and inode of each file of `fixed` as the copy held it when the launch started.
    inodes: dict[str, tuple[int, int]] = field(default_factory=dict)
    started: int = 0
    #: The launch's copy of its login; None for a credential that is not a login.
    login: Placed | None = None
    #: The descriptors of the paths of the host its kind shows, which bubblewrap mounts from.
    held: Held = field(default_factory=lambda: Held({}))

    @property
    def state(self) -> Path:
        return Path(render_path(self.given.state))

    def start(self) -> None:
        self.egress.start()

    def close(self) -> None:
        """Stop the egress and close the descriptors held for the launch, once whatever ends it:
        `finish` does, and so does a worker that does not run the launch after all."""
        self.egress.close()
        self.held.close()

    def wrap(self, argv: list[str], env: dict[str, str], cwd: Path, /) -> Wrapped:
        """The command that starts `argv` under the plan: bubblewrap, then `enter.py`, in the
        plan's working directory (the launch's, `cwd`)."""
        beneath.remove(self.state, bwrap.MARK)
        self.started += 1
        given = bwrap.Descriptors(self.held.fds)  # the caller closes these once it started
        started = bwrap.command(
            self.executable,
            bwrap.arguments(self.plan, given.take, self.given.kind_read),
            bwrap.spec(self.plan, self.given.state, self.given.egress(), self.given.port),
            bwrap.resolve(argv, env.get("PATH")),
            tuple(given.taken),
        )
        return Wrapped(started.argv, {}, started.fds)

    def said(self) -> str:
        """What the mark of the launch's last process says: `ok` once it got past `enter.py`, else
        why it did not start. The mark is read through no link the launch left."""
        try:
            return beneath.read(self.state, bwrap.MARK, MARK_LIMIT).decode("utf-8", "replace")
        except FileNotFoundError:
            return "failed: bubblewrap did not start it"
        except OSError as exc:
            return f"failed: its mark is not one the worker reads ({exc})"

    def why(self) -> str:
        """Why the confinement did not hold: '' when it held; `broken: ...` when the content of a
        file the launch could not write changed at its path."""
        changed, moved = compare(self.place, self.fixed, self.inodes)
        if changed is not None:
            return f"broken: {changed}, which the launch could not write, changed"
        if not self.started:
            return "no process of the launch started under its plan"
        said = self.said()
        if said != "ok":
            return f"the confinement did not start: {said.removeprefix('failed: ')}"
        if moved is not None:
            return f"the launch moved or removed {moved}, which it could not write, and so broke its own copy"
        return ""

    def finish(self) -> tuple[dict[str, Any], str]:
        """Stop the egress and write its log, and settle the launch's copy of its login
        (`Placed.settle`); the launch's record, and why the confinement did not hold (`why`)."""
        self.close()
        login, login_why = self.login.settle(self.state) if self.login is not None else ("", "")
        self.log.parent.mkdir(parents=True, exist_ok=True)
        self.log.write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in self.egress.log), encoding="utf-8", newline="\n")
        why = self.why()
        refused = self.egress.refused()
        record = {
            "read": list(self.confinement.read),
            "write": list(self.confinement.write),
            "network": list(self.confinement.network),
            "mount": dict(self.confinement.mount),
            "hide": list(self.confinement.hide),
            "holes": list(holes_of(self.confinement)),
            "add_ons": [render_path(p) for p in self.given.add_ons],
            "digest": bwrap.digest(self.plan),
            "held": not why,
            "why": why,
            "requests": len(self.egress.log),
            "refused": len(refused),
            "first_refused": [{"name": r["name"], "port": r["port"], "why": r["why"]} for r in refused[:FIRST_REFUSED]],
            "egress": str(self.log),
            "login": login,
            "login_why": login_why,
        }
        return record, why


def compare(place: Path, fixed: Mapping[str, str], inodes: Mapping[str, tuple[int, int]]) -> tuple[str | None, str | None]:
    """The first file of the copy the launch could not write whose content changed at its path
    (the same file, by device and inode, as `inodes` says, with another digest than `fixed`); and
    the first that is no longer there as it was: missing, a link or another file, or one the
    worker cannot open. Each file is opened through no link the launch left."""
    changed: str | None = None
    moved: str | None = None
    for rel, sha in sorted(fixed.items()):
        try:
            with beneath.opened(place, rel) as (fd, st):
                if (st.st_dev, st.st_ino) != inodes.get(rel):
                    moved = moved or rel
                    continue
                digest = hashlib.sha256()
                while chunk := os.read(fd, 1 << 20):
                    digest.update(chunk)
        except (OSError, ValueError):
            moved = moved or rel
            continue
        if digest.hexdigest() != sha:
            changed = changed or rel
    return changed, moved


def inodes_of(place: Path, fixed: Mapping[str, str]) -> dict[str, tuple[int, int]] | str:
    """The device and inode of each file of the copy the launch may not write, as the copy holds
    it now; why not, when one is not a regular file there (a launch before this one moved it)."""
    out: dict[str, tuple[int, int]] = {}
    for rel in fixed:
        try:
            with beneath.opened(place, rel) as (_, st):
                out[rel] = (st.st_dev, st.st_ino)
        except (OSError, ValueError) as exc:
            return f"its copy does not hold {rel} as the run sent it: {exc}"
    return out


@dataclass(frozen=True)
class Worker:
    """What of its worker a confined launch's input takes: its directory and file of records, its
    measured hello, the system paths it shows, bubblewrap, its `read`, `network` and `offer`, and
    the directory that holds every worker's directory under its cache directory (`workers`; its
    own directory when None), from which every path a launch is shown stays apart."""

    home: Path
    records: Path
    hello: Hello
    host: bwrap.Host
    executable: str
    read: tuple[str, ...] = ()
    network: tuple[str, ...] = ()
    offer: tuple[str, ...] = ()
    workers: Path | None = None


@dataclass(frozen=True)
class KindPaths:
    """The paths of the worker's host a confined launch's kind names, resolved: those it is shown
    read-only at their own path (`shown`, `ConfineInput.kind_read`: what `assemble` shows of its
    `read`, the holes, then its mounts' paths), its mounts, each at its path under the copy's
    working directory (`mounts`), the paths it hides (`hide`), the holes in them that its
    `read` names (`holes`), the hidden paths by device and inode (`hidden`), and the descriptors
    of what it shows, which bubblewrap mounts from (`held`)."""

    shown: tuple[HostPath, ...]
    mounts: tuple[tuple[HostPath, HostPath], ...]
    hide: tuple[HostPath, ...]
    holes: tuple[HostPath, ...]
    hidden: Hidden = field(default_factory=lambda: Hidden({}, {}))
    held: Held = field(default_factory=lambda: Held({}))


#: A file of the worker's host by its device and inode.
FileId = tuple[int, int]


@dataclass(frozen=True)
class Hidden:
    """The paths a kind hides, by the device and inode of each (`marks`) and of each directory
    above one, from the root down (`above`), as the worker found them once, before it lists a
    directory: what the worker compares every path it shows against."""

    marks: Mapping[FileId, HostPath]
    above: Mapping[FileId, HostPath]


def _under(a: HostPath, b: HostPath) -> bool:
    return b[: len(a)] == a


def offered_paths(worker: Worker) -> list[tuple[HostPath, HostPath]]:
    """The paths of the worker's `read` and `offer`, each as written and as resolved, and the
    resolved one again as written, so a kind may name either."""
    out: list[tuple[HostPath, HostPath]] = []
    for o in (*worker.read, *worker.offer):
        real = host_path(os.path.realpath(o))
        out += [(host_path(o), real), (real, real)]
    return list(dict.fromkeys(out))


def kind_paths(confinement: Confinement, worker: Worker) -> KindPaths | str:
    """The paths of the worker's host that a confined launch's kind names (`KindPaths`), with
    their links resolved; why the worker refuses the launch when one is not under a path of its
    `read` or `offer`, passes through a symbolic link below it or names `..` (`through_no_link`),
    or is not on its host; when a path its `read` shows lies in a hidden one, a hole is not one
    entry below a hidden path, or a mount's path lies in a hidden one or holds one; when a hidden
    path lies under no path its `read` shows, or when what its `read` shows cannot be assembled
    (`assemble`), or when a path it shows names a hidden one by device and inode
    (`apart_by_file`). A hole is only one the run handed with the confinement (`holes_of`), which
    its filling of the declaration made from a hidden path and a field (`fill_confinement`). It opens a descriptor of each path it
    shows as it identifies it (`hold`), which the caller closes."""
    offered = offered_paths(worker)

    def resolved(text: str, does: str) -> HostPath | str:
        written = host_path(text)
        if not any(_under(o, written) for o, _ in offered):
            return f"{text}, which its confinement {does}, is under no path of this worker's read or offer"
        if not os.path.lexists(text):
            return f"{text}, which its confinement {does}, is not on this worker's host as written"
        # a hidden path is the entry itself, a link among them; a shown one, the file it leads to
        real = host_path(os.path.realpath(os.path.dirname(text))) + written[-1:] if does == "hides" else host_path(os.path.realpath(text))
        path = through_no_link(offered, written, real)
        if path is None:
            return (
                f"{text}, which its confinement {does}, passes through a symbolic link below the path of this worker's read or"
                " offer that holds it, or names ..: name the path the link leads to"
            )
        return path

    named = [resolved(r, "shows") for r in confinement.read if host_entry(r)]
    holed = [resolved(o, "shows") for o in holes_of(confinement)]
    hidden = [resolved(h, "hides") for h in confinement.hide]
    mounts = [(("cwd", *rel_segments(at)), resolved(source, "shows")) for at, source in confinement.mount.items()]
    why = next((p for p in (*named, *holed, *hidden, *(source for _, source in mounts)) if isinstance(p, str)), None)
    if why is not None:
        return why
    hide = tuple(h for h in hidden if not isinstance(h, str))
    roots = [p for p in named if not isinstance(p, str)]
    holes = [p for p in holed if not isinstance(p, str)]
    placed = tuple((at, source) for at, source in mounts if not isinstance(source, str))
    for p in roots:
        if any(_under(h, p) for h in hide):
            return f"{render_path(p)}, which its confinement shows, lies in a path it hides: only a hole of its declaration may"
    for o in holes:
        if not any(_under(h, o) and len(o) == len(h) + 1 for h in hide):
            return f"{render_path(o)}, a hole of its confinement, is not one entry below a path it hides"
    for _, source in placed:
        if any(_under(h, source) or _under(source, h) for h in hide):
            return f"{render_path(source)}, which its confinement mounts, lies in or holds a path it hides: a mount shows it whole"
    for h in hide:
        if not any(_under(r, h) and r != h for r in roots):
            return f"{render_path(h)}, which its confinement hides, lies under no path its read shows"
    hidden = hidden_files(hide)
    if isinstance(hidden, str):
        return hidden
    shown = assemble(roots, hide, hidden)
    if isinstance(shown, str):
        return shown
    paths = tuple(dict.fromkeys((*shown, *holes, *(source for _, source in placed))))
    held = hold(paths)
    if isinstance(held, str):
        return held
    if (why := apart_by_file(paths, held, holes, hidden)) is not None:
        held.close()
        return why
    return KindPaths(paths, placed, hide, tuple(holes), hidden, held)


#: The most paths of the host a launch's kind may show (`KindPaths.shown`): each is a mount (three
#: of the 9000 arguments bubblewrap takes, `bwrap.MOST_ARGS`), a Landlock rule and a descriptor the
#: worker holds. A kind beyond it is refused before the launch, and so is a plan whose arguments
#: pass bubblewrap's limit.
MOST_SHOWN = 2500


@dataclass
class Held:
    """The descriptors the worker holds of the paths of its host a kind shows, by path, each
    opened (`O_PATH`) entry by entry from the root through no link: what bubblewrap mounts
    (`bwrap.bind_group`), so a rename on the host after the worker identified a path changes
    nothing the launch sees; and the device and inode of each of them and of each directory above
    one, as the descriptor opened at that step gives it (`ids`): one set of identities, which
    `apart_by_file` judges. `close` closes them once."""

    fds: dict[HostPath, int]
    ids: dict[HostPath, FileId] = field(default_factory=dict)

    def close(self) -> None:
        fds, self.fds = self.fds, {}
        for fd in fds.values():
            os.close(fd)


def hold(paths: Sequence[HostPath]) -> Held | str:
    """The descriptors of `paths` (`Held`), each opened entry by entry from the root through no
    link, with the identity of each step, and each of a regular file or a directory, never of a
    link, which bubblewrap's `--ro-bind-fd` would follow; why not, when there are more than `MOST_SHOWN`, when
    they would not fit beside the descriptors the worker holds already, or one cannot be opened
    so."""
    wanted = list(dict.fromkeys(paths))
    if len(wanted) > MOST_SHOWN:
        return (
            f"its kind shows {len(wanted)} paths of this worker's host, more than the {MOST_SHOWN} a launch may be shown (each"
            " is a mount): hide no path beside many entries, or name a directory nearer the hidden path"
        )
    if sys.platform != "linux":
        return "a worker confines on Linux only"
    import resource

    soft, hard = resource.getrlimit(resource.RLIMIT_NOFILE)
    above = {p[:n] for p in wanted for n in range(len(p))}
    need = _open_descriptors() + 2 * len(wanted) + len(above) + RESERVED_FDS  # held, given to bubblewrap, and the walk's
    if need > soft and soft < hard:
        resource.setrlimit(resource.RLIMIT_NOFILE, (min(hard, need), hard))
        soft, _ = resource.getrlimit(resource.RLIMIT_NOFILE)
    if need > soft:
        return (
            f"its kind shows {len(wanted)} paths of this worker's host, and with the {_open_descriptors()} descriptors this worker"
            f" holds now (its other launches' among them) they pass the {soft} it may open: try again once fewer launches run"
        )
    opened: dict[HostPath, int] = {}
    ids: dict[HostPath, FileId] = {}

    def step(q: HostPath, directory: bool) -> int:
        if q not in opened:
            flags = os.O_PATH | os.O_NOFOLLOW | os.O_CLOEXEC | (os.O_DIRECTORY if directory else 0)
            opened[q] = os.open("/", flags) if not q else os.open(q[-1], flags, dir_fd=step(q[:-1], True))
            st = os.fstat(opened[q])
            if not (stat.S_ISDIR(st.st_mode) or stat.S_ISREG(st.st_mode)):  # a link (bubblewrap would follow it), a socket, a device
                raise OSError(errno.ELOOP if stat.S_ISLNK(st.st_mode) else errno.EINVAL, "it is not a regular file or a directory")
            ids[q] = (st.st_dev, st.st_ino)
        return opened[q]

    try:
        for p in wanted:
            step(p, False)
    except OSError as exc:
        for fd in opened.values():
            os.close(fd)
        return f"{render_path(p)}, which its confinement shows, cannot be opened entry by entry through no link: {exc.strerror}"
    for q in [q for q in opened if q not in set(wanted)]:
        os.close(opened.pop(q))
    return Held(opened, ids)


#: The descriptors a worker keeps besides those it holds for a launch.
RESERVED_FDS = 256


def _open_descriptors() -> int:
    """How many descriptors this process holds open now."""
    try:
        return len(os.listdir("/proc/self/fd")) - 1  # the listing's own
    except OSError:
        return 0


def apart_by_file(shown: Sequence[HostPath], held: Held, holes: Sequence[HostPath], hidden: Hidden) -> str | None:
    """Why the worker refuses a launch that would be shown a hidden path through another path,
    by device and inode (a bind mount, a file system that folds case, a rename after the walk):
    each path the launch is shown whole (`shown`; of one the worker holds, and of each directory
    above it, the identity the descriptor opened at that step gives, `Held.ids`) and each directory
    above it is no hidden path, but a hole's own hidden path, and no
    path it is shown whole is a directory above a hidden path (`confine.refused_by_file`). None
    when none is. It compares with the hidden paths themselves, not with what lies in them: a
    file in a walked directory with another name is left out by `assemble`, and an alias the host
    made elsewhere of something in a hidden path is a limit of the confinement (H9)."""
    ids: dict[HostPath, FileId | None] = {}

    def ident(p: HostPath) -> FileId | None:
        if p in held.ids:  # as the descriptor the walk opened at that step gives it
            return held.ids[p]
        if p not in ids:
            try:
                st = os.stat(render_path(p))
                ids[p] = (st.st_dev, st.st_ino)
            except OSError:
                ids[p] = None
        return ids[p]

    p = refused_by_file(ident, list(dict.fromkeys(shown)), set(holes), hidden.marks, hidden.above)
    if p is None:
        return None
    return (
        f"{render_path(p)}, which the launch is shown whole, is or lies in a path its confinement hides, or holds one, by its"
        " device and inode"
    )


def _file_id(path: HostPath) -> tuple[FileId, int]:
    """A path's device and inode and its mode, its link not followed; raises `OSError`."""
    st = os.lstat(render_path(path))
    return (st.st_dev, st.st_ino), st.st_mode


#: statx's attribute of a mount's root (`STATX_ATTR_MOUNT_ROOT`), which Linux 5.8 and later tell.
STATX_ATTR_MOUNT_ROOT = 0x2000


def mount_root(path: HostPath) -> bool | None:
    """Whether a path of the host is the root of a mount, a bind mount within one file system
    among them, its link not followed (statx, `STATX_ATTR_MOUNT_ROOT`); True for one that cannot be
    read, and None when the host does not tell (Linux before 5.8)."""
    import ctypes  # a worker confines on Linux alone

    try:
        statx = ctypes.CDLL(None, use_errno=True).statx
    except (OSError, AttributeError):
        return None
    buf = ctypes.create_string_buffer(256)
    if statx(-100, os.fsencode(render_path(path)), 0x100, 0, buf) != 0:  # AT_FDCWD, AT_SYMLINK_NOFOLLOW
        return True
    attributes, told = (int.from_bytes(buf.raw[at : at + 8], "little") for at in (8, 56))  # stx_attributes, stx_attributes_mask
    if not told & STATX_ATTR_MOUNT_ROOT:
        return None
    return bool(attributes & STATX_ATTR_MOUNT_ROOT)


def mount_roots_told() -> str:
    """Why this host cannot confine for want of telling a mount's root (`mount_root`); '' when it
    tells."""
    if mount_root(()) is not None:
        return ""
    import platform

    return (
        f"a kernel and a C library that tell a mount's root are needed (statx, Linux 5.8 and glibc 2.28 or later); this host"
        f" runs Linux {platform.release()}"
    )


def _links(path: HostPath) -> int:
    """How many names a file has (`st_nlink`), its link not followed; 0 when it is gone."""
    try:
        return os.lstat(render_path(path)).st_nlink
    except OSError:
        return 0


def hidden_files(hide: Sequence[HostPath]) -> Hidden | str:
    """The paths a kind hides (`hide`, resolved but their last entry) by their device and inode,
    and each directory above one (`Hidden`); why not, when a hidden path is not on the worker's
    host or a path above one is not a directory."""
    marks: dict[FileId, HostPath] = {}
    above: dict[FileId, HostPath] = {}
    for h in hide:
        try:
            ident, _ = _file_id(h)
            marks[ident] = h
            for n in range(len(h)):
                step, mode = _file_id(h[:n])
                if not stat.S_ISDIR(mode):
                    return f"{render_path(h[:n])}, on the way to a path its confinement hides, is not a directory"
                above.setdefault(step, h[:n])
        except OSError as exc:
            return f"{render_path(h)}, which its confinement hides, is not on this worker's host as written: {exc.strerror}"
    return Hidden(marks, above)


def assemble(roots: Sequence[HostPath], hide: Sequence[HostPath], hidden: Hidden) -> tuple[HostPath, ...] | str:
    """What a launch is shown, at their own path, of the paths of the worker's host its kind's
    `read` shows (`roots`, resolved) but the paths it hides (`hide`, found as `hidden`): each path
    shown that holds no hidden path, whole; and in place of one that does, each entry of it but
    the hidden one, an entry on the way to a hidden path in the same way. A hidden path and each
    directory on the way to it are known by their device and inode, not by how a path spells
    them, so a hidden path that the host's listing spells otherwise (another Unicode form, another
    case on a file system that folds case) is left out all the same; one the listing does not hold
    refuses the launch. An entry that is a symbolic link, a regular file with more than one name
    (a hard link, which could name a hidden file), or the root of a mount (a bind mount, which
    could show a hidden path's file or directory; `mount_root`), in a directory shown so, is not
    shown.
    Why not, when a directory on the way to a hidden path cannot be listed, or the listing does
    not hold a hidden path."""
    outermost = [r for r in dict.fromkeys(roots) if not any(a != r and _under(a, r) for a in roots)]
    marks = hidden.marks
    way = {ident for ident, d in hidden.above.items() if any(_under(r, d) and d != r for r in outermost)}
    found: set[FileId] = set()
    out: list[HostPath] = []

    def walk(d: HostPath) -> str | None:
        try:
            names = sorted(os.listdir(render_path(d)))
        except OSError as exc:
            return f"{render_path(d)}, which holds a path its confinement hides, cannot be listed: {exc.strerror}"
        for name in names:
            entry = (*d, name)
            try:
                ident, mode = _file_id(entry)
            except OSError:
                continue  # gone since the listing: not shown
            if ident in marks:
                found.add(ident)
            elif stat.S_ISLNK(mode) or (stat.S_ISREG(mode) and _links(entry) != 1):
                continue  # a link, or a file another name may hold (a hard link of a hidden one): not shown
            elif stat.S_ISDIR(mode) and ident in way:
                if (why := walk(entry)) is not None:
                    return why
            elif (root := mount_root(entry)) is None:
                return f"{render_path(entry)} cannot be told from a mount's root on this host: {mount_roots_told()}"
            elif root:
                continue  # a mount's root (a bind mount of a hidden path's file among them): not shown
            else:
                out.append(entry)
        return None

    for r in outermost:
        if not any(_under(r, h) for h in hide):
            out.append(r)
        elif (why := walk(r)) is not None:
            return why
    missing = next((h for ident, h in marks.items() if ident not in found), None)
    if missing is not None:
        return (
            f"{render_path(missing)}, which its confinement hides, is not in the listing of the directory that holds it: name it"
            " as the worker's host spells it"
        )
    return tuple(dict.fromkeys(out))


def listable(shown: Sequence[HostPath], offered: Sequence[HostPath], held: Sequence[HostPath]) -> tuple[HostPath, ...]:
    """The directories a launch may list: each above a path of the worker's host its kind shows
    (`shown`), at or below the path of the worker's `read` or `offer` that holds it (`offered`,
    resolved), but the root and any that a path the launch is shown or keeps holds (`held`), which
    the launch reads already. Bubblewrap makes each, and it names only what lies on the way to a
    mount. Each directory is judged once, by its own path and those above it."""
    offers, holds = set(offered), set(held)
    out: dict[HostPath, None] = {}
    seen: set[HostPath] = set()
    for k in shown:
        for n in range(1, len(k)):
            a = k[:n]
            if a in seen:
                continue
            seen.add(a)
            above = [a[:m] for m in range(n + 1)]
            if any(q in offers for q in above) and not any(q in holds for q in above):
                out[a] = None
    return tuple(out)


def add_on_paths(add_ons: Sequence[str], offered: Sequence[str]) -> tuple[HostPath, ...]:
    """What a worker shows of its coding agent's add-ons (`Needs.add_ons`): each directory that
    is on its host, its links resolved, and each path a link in one leads to outside it that is
    under a path of `offered` (the worker's `read` and `offer`, their links resolved), so a
    plugin linked from elsewhere loads as it does outside. The search follows no link, and a
    link to a path the worker does not offer leads nowhere inside."""
    held = [host_path(os.path.realpath(o)) for o in offered]
    shown: list[HostPath] = []
    for given in add_ons:
        real = os.path.realpath(given)
        if not os.path.isdir(real):
            continue
        top = host_path(real)
        shown.append(top)
        pending = [real]
        while pending:
            try:
                with os.scandir(pending.pop()) as entries:
                    listed = list(entries)
            except OSError:
                continue
            for entry in listed:
                try:
                    if entry.is_symlink():
                        target = host_path(os.path.realpath(entry.path))
                        if target[: len(top)] != top and any(target[: len(o)] == o for o in held) and os.path.exists(entry.path):
                            shown.append(target)
                    elif entry.is_dir(follow_symlinks=False):
                        pending.append(entry.path)
                except OSError:
                    continue
    return tuple(dict.fromkeys(shown))


def socket_under(paths: Sequence[str]) -> tuple[str, str] | None:
    """The first socket under one of `paths` (paths of the worker's host a launch is shown, each a
    file or a directory), with the path it is under; None when there is none. A shown socket
    lets a launch connect to the process outside that listens there, which could then act for
    it. The search follows no symbolic link: the link's target is shown only when a path of
    `paths` holds it, and is searched there. A directory the worker cannot read is passed over,
    as the launch, of the same user, cannot read it either."""

    def walk(top: str) -> str | None:
        pending = [top]
        while pending:
            try:
                with os.scandir(pending.pop()) as entries:
                    listed = list(entries)
            except OSError:
                continue
            for entry in listed:
                try:
                    if stat.S_ISSOCK(entry.stat(follow_symlinks=False).st_mode):
                        return entry.path
                    if entry.is_dir(follow_symlinks=False):
                        pending.append(entry.path)
                except OSError:
                    continue
        return None

    for path in paths:
        try:
            mode = os.lstat(path).st_mode
        except OSError:
            continue
        if stat.S_ISSOCK(mode):
            return path, path
        if stat.S_ISDIR(mode) and (found := walk(path)) is not None:
            return found, path
    return None


#: The variables of a credential that name a file of the worker's host (a key file): a confined
#: launch gets a copy of the file in its state directory.
CREDENTIAL_FILES = ("GOOGLE_APPLICATION_CREDENTIALS",)


def credential_env(backend: Backend, agent: str, launch: Launch, state: Path, env: Mapping[str, str]) -> tuple[tuple[str, str], ...]:
    """The variables of a confined launch's credential, its secrets read from the worker's
    variables (`env`): the credential as its coding agent takes it, but with no directory of the
    worker's (the launch's state directory stands for its config directories, `STATE_VARIABLES`),
    and a key file a variable names copied into the state directory, owner-only, through no
    link a launch before this one left there (`beneath`)."""
    credential = launch.credential.model_copy(update={"isolate": False})
    bound = backend.bind_credential(credential, launch.model, env=dict(env), label=launch.label).env
    own = {"HOME", "TMPDIR", *(name for name, _ in STATE_VARIABLES.get(agent, ()))}
    out: list[tuple[str, str]] = []
    for name, value in bound.items():
        if name in own:
            continue
        if name in CREDENTIAL_FILES and value:
            with open(value, "rb") as key:
                data = key.read(KEY_LIMIT + 1)
            if len(data) > KEY_LIMIT:
                raise OSError(f"{value} is longer than {KEY_LIMIT} bytes")
            value = str(beneath.write(state, f".credentials/{Path(value).name}", data, 0o600))
        out.append((name, value))
    return tuple(out)


def confine(
    worker: Worker,
    agent: str,
    launch: Launch,
    needs: Needs,
    place: Path,
    state: Path,
    sockets: Path,
    log: Path,
    frame: dict[str, Any],
    credential: Sequence[tuple[str, str]] = (),
    login: Placed | None = None,
) -> Confined | str:
    """The confinement of a launch in the copy `place`, with its state directory, its egress's
    socket (in `sockets`, the directory of its sockets, beside the socket of its requests to the
    run), its credential's variables (`credential_env`) and its copy of its login
    (`place_login`); why the worker refuses it when it cannot be made."""
    confinement = launch.confinement
    assert confinement is not None
    needs = replace(needs, install=_own_install(needs.install, worker.host.system))
    if (git := names_git(confinement)) is not None:
        return f"its confinement names a git directory in {git!r}: a launch never sees or writes one"
    if up := next((w for w in confinement.write if ".." in rel_segments(w)), None):
        return f"its confinement's write directory {up!r} names .., which leaves the working directory"
    write = tuple(("cwd", *rel_segments(w)) for w in confinement.write)
    outputs = tuple(dict.fromkeys(tuple(rel_segments(str(r)))[:-1] for r in frame.get("returns", [])))
    if launch.session_dir is not None:
        outputs += (("session",),)
    split = shipped(confinement, write, outputs, frame.get("files", []))
    try:  # a launch of an earlier round of the copy wrote these: a plan mounts them, so no link
        for area in split.areas:
            beneath.make_dirs(place, "/".join(area))
    except (beneath.Unfit, ValueError) as exc:
        return f"its copy is not as the worker made it: {exc}"
    kind = kind_paths(confinement, worker)
    if isinstance(kind, str):
        return kind
    try:
        made = _confine_kind(
            worker, agent, launch, needs, place, state, sockets, log, frame, credential, login, kind, split, write, outputs
        )
    except BaseException:
        kind.held.close()
        raise
    if isinstance(made, str):
        kind.held.close()
    return made


def _confine_kind(
    worker: Worker,
    agent: str,
    launch: Launch,
    needs: Needs,
    place: Path,
    state: Path,
    sockets: Path,
    log: Path,
    frame: dict[str, Any],
    credential: Sequence[tuple[str, str]],
    login: Placed | None,
    kind: KindPaths,
    split: Shipped,
    write: tuple[HostPath, ...],
    outputs: tuple[HostPath, ...],
) -> Confined | str:
    """`confine` once the worker resolved its kind's paths (`kind`): the rest of its checks and the
    launch's plan; why not."""
    confinement = launch.confinement
    assert confinement is not None
    kind_read, mounts = kind.shown, kind.mounts
    add_ons = add_on_paths(needs.add_ons, (*worker.read, *worker.offer)) if confinement.add_ons else ()
    shown = (*kind_read, *add_ons)
    socket = socket_under([*(render_path(p) for p in shown), *(os.path.realpath(r) for r in worker.read)])
    if socket is not None:
        return (
            f"{socket[0]} is a socket under {socket[1]}, which the launch is shown: the launch could connect to the "
            "process outside its confinement that listens there; show a path that holds no socket"
        )
    try:  # a plan mounts at these: each is a directory of the copy, made through no link
        for at, _ in mounts:
            beneath.make_dirs(place, "/".join(at))
    except (beneath.Unfit, ValueError) as exc:
        return f"a path its confinement mounts at is not a directory of its copy: {exc}"
    state.mkdir(parents=True, exist_ok=True)
    try:  # the launch of an earlier round wrote the state directory: through no link it left
        for at, target in needs.links if confinement.add_ons else ():
            beneath.link(state, at, os.path.realpath(target))
    except (beneath.Unfit, ValueError) as exc:
        return f"its state directory is not as the worker made it: {exc}"
    real = host_path(os.path.realpath(place))
    origin = frame.get("origin")
    env = list(launch.env.items())
    worker_read = tuple(host_path(os.path.realpath(r)) for r in worker.read)
    own = (real, host_path(os.path.realpath(state)), host_path(os.path.realpath(sockets)))
    held = (*worker.host.system, *(host_path(p) for p in needs.install), *worker_read, *kind_read, *add_ons, *own)
    given = ConfineInput(
        agent=agent,
        copy=real,
        state=host_path(os.path.realpath(state)),
        socket=host_path(os.path.realpath(sockets)),
        home=host_path(os.path.realpath(worker.workers or worker.home)),
        write=write,
        outputs=outputs,
        read_only=split.read_only,
        hidden=(host_path(os.path.realpath(worker.records)), *((host_path(str(origin)),) if isinstance(origin, str) else ())),
        system=worker.host.system,
        links=worker.host.links,
        workdir=tuple(rel_segments(os.path.relpath(launch.cwd, place))),
        worker_read=worker_read,
        kind_read=kind_read,
        mounts=mounts,
        add_ons=add_ons,
        hide=kind.hide,
        holes=kind.holes,
        listable=listable(kind_read, [real for _, real in offered_paths(worker)], held),
        needs=replace(needs, secrets=tuple(os.path.realpath(s) for s in needs.secrets)),
        network=confinement.network,
        credential_env=tuple(credential),
        worker_network=worker.network,
        pipeline_env=tuple((k, v) for k, v in env if not k.startswith("CONTRAAGENT_")),
        run_env=tuple((k, v) for k, v in env if k.startswith("CONTRAAGENT_")),
        port=bwrap.RELAY_PORT,
    )
    given = replace(given, links=bwrap.links_apart(given.links, given.shared()))
    made: Plan | Refusal = prepare(worker.hello, given)
    if not isinstance(made, Plan):
        return refusal(made, worker.hello)
    inodes = inodes_of(place, split.fixed)
    if isinstance(inodes, str):
        return inodes
    try:
        count = len(bwrap.arguments(made, kind.held.fds.__getitem__, kind_read))
    except ValueError as exc:
        return str(exc)
    if count > bwrap.MOST_ARGS:
        return f"its plan is {count} arguments of bubblewrap, more than the {bwrap.MOST_ARGS} it takes: show fewer paths of the host"
    whole = (*add_ons, *worker_read, *worker.host.system, *(host_path(p) for p in needs.install), *own)
    if (why := apart_by_file(whole, Held({}), (), kind.hidden)) is not None:
        return why
    gate = Egress(sockets / EGRESS_SOCKET, made.names, own_addresses())
    fixed = split.fixed
    return Confined(made, given, gate, worker.executable, worker.host, place, fixed, log, confinement, inodes, login=login, held=kind.held)


def _own_install(install: Sequence[str], system: Sequence[HostPath]) -> tuple[str, ...]:
    """The paths of a coding agent's install that a plan mounts: each one that no system path and
    no other path of the install holds (the system's `/usr/bin/node`, a script inside its
    package), so no mount lands inside one made read-only before it."""
    paths = [host_path(p) for p in install]
    held = [*system, *paths]
    return tuple(dict.fromkeys(render_path(p) for p in paths if not any(q != p and q[: len(q)] == p[: len(q)] for q in held)))


def refusal(why: Refusal, hello: Hello) -> str:
    """Why a worker refuses a confined launch, in words."""
    if isinstance(why, Missing):
        return f"it did not measure {', '.join(m.value for m in why.mechanisms)}"
    if isinstance(why, Misplaced):
        return f"{render_path(why.a)} and {render_path(why.b)} are placed so that a plan could show what it must not"
    return f"it does not confine: {unconfining(why, hello)}"
