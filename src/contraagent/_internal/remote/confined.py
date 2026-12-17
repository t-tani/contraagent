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

A launch on a login of the worker's gets a copy of the login file in its state directory
(`place_login`). Once it ended, the worker reads the copy back and, under a lock on the
directory of its own login, writes it over its own login only as `confine.settle_login` decides:
a login of the same account, newer; the record says what became of the copy (`Placed.settle`).
"""

from __future__ import annotations

import contextlib
import hashlib
import json
import os
import secrets
import stat
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass, field, replace
from pathlib import Path
from typing import Any

from contraagent._internal.backends.base import Backend
from contraagent._internal.backends.launch import Confinement, Launch, Login, Needs
from contraagent._internal.backends.process import Wrapped
from contraagent._internal.execution.changes import covered
from contraagent._internal.platform import beneath
from contraagent._internal.platform.locks import locks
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
    host_path,
    prepare,
    read_patterns,
    rel_segments,
    render_path,
    settle_login,
    unconfining,
)
from contraagent._internal.remote.egress import Egress, own_addresses

#: How many of the requests its egress refused a launch's record lists.
FIRST_REFUSED = 20

#: The longest mark of a process the worker reads (`ok`, or why it did not start).
MARK_LIMIT = 4096

#: The longest key file a credential names that the worker copies into a state directory.
KEY_LIMIT = 1 << 20

#: The longest login file the worker copies into a state directory and reads back.
LOGIN_LIMIT = 1 << 20

#: Why the worker kept its own login, in words, by the outcome of a launch's copy.
_KEPT = {
    LoginOutcome.UNFIT: "the copy is not a regular file the worker reads",
    LoginOutcome.MALFORMED: "the copy is not a login of its coding agent",
    LoginOutcome.SOURCE: "the worker's own login is no longer a login it reads",
    LoginOutcome.UNNAMED: "the copy or the worker's own login names no account",
    LoginOutcome.OTHER_ACCOUNT: "the copy names another account than the worker's own login",
    LoginOutcome.NOT_NEWER: "the copy is not newer than the worker's own login",
}


def _read_own(path: Path) -> bytes | None:
    """The worker's own login file, a regular file of at most `LOGIN_LIMIT` bytes; None when it is
    missing or not one."""
    try:
        fd = os.open(path, os.O_RDONLY | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0))
    except OSError:
        return None
    with os.fdopen(fd, "rb") as f:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or st.st_size > LOGIN_LIMIT:
            return None
        data = f.read(LOGIN_LIMIT + 1)
    return data if len(data) <= LOGIN_LIMIT else None


@dataclass(frozen=True)
class Placed:
    """A launch's copy of its login: the worker's login file (`source`, its links resolved), the
    copy's name in the launch's state directory, the content the worker placed, and how the
    launch's coding agent reads a login (`Backend.read_login`)."""

    source: Path
    name: str
    placed: bytes
    parse: Callable[[bytes], Login | None]

    def settle(self, state: Path) -> tuple[LoginOutcome, str]:
        """Read the copy back through no link the launch left, and, holding the lock on the
        directory of the worker's login, write it over that login by replacing the file, when
        `settle_login` says so; the outcome and, for a copy the worker did not write, why."""
        try:
            copy: bytes | None = beneath.read(state, self.name, LOGIN_LIMIT)
            unfit = ""
        except (OSError, ValueError) as exc:
            copy, unfit = None, str(exc)
        try:
            directory = os.open(self.source.parent, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_CLOEXEC", 0))
        except OSError as exc:
            return LoginOutcome.SOURCE, f"{_KEPT[LoginOutcome.SOURCE]}: {exc}"
        try:
            locks.lock(directory)  # every worker on this host writing this login back takes it
            source = _read_own(self.source)
            after, outcome = settle_login(self.parse, self.placed, source, copy)
            if outcome is LoginOutcome.WRITTEN and after is not None:
                try:
                    _replace(directory, self.source.name, after)
                except OSError as exc:  # the old login stays whole: the new one is renamed over it, or not at all
                    return LoginOutcome.SOURCE, f"the worker's own login could not be replaced: {exc}"
        finally:
            os.close(directory)  # and so lets go of the lock
        why = _KEPT.get(outcome, "")
        return outcome, f"{why}: {unfit}" if unfit else why


def _replace(directory: int, name: str, data: bytes) -> None:
    """Replace the file `name` in the open `directory` with `data`, owner-only: a new file of its
    own, written whole, then renamed over it, so a reader finds the old login or the new one."""
    made = f".{name}.contraagent-{secrets.token_hex(6)}"
    fd = os.open(made, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0), 0o600, dir_fd=directory)
    try:
        with os.fdopen(fd, "wb") as out:
            out.write(data)
            out.flush()
            os.fsync(out.fileno())
        os.replace(made, name, src_dir_fd=directory, dst_dir_fd=directory)
    except BaseException:
        with contextlib.suppress(OSError):
            os.unlink(made, dir_fd=directory)
        raise
    os.fsync(directory)


def place_login(source: str, state: Path, parse: Callable[[bytes], Login | None]) -> Placed:
    """Copy the worker's login file `source` into the state directory under its name, owner-only,
    through no link a launch before this one left there (`beneath`). Raises `OSError` when the
    worker has no such login: no regular file there of at most `LOGIN_LIMIT` bytes."""
    real = Path(os.path.realpath(source))
    data = _read_own(real)
    if data is None:
        raise FileNotFoundError(f"no login file at {source}")
    name = Path(source).name
    beneath.remove(state, name)
    beneath.write(state, name, data, 0o600)
    return Placed(real, name, data, parse)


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

    @property
    def state(self) -> Path:
        return Path(render_path(self.given.state))

    def start(self) -> None:
        self.egress.start()

    def wrap(self, argv: list[str], env: dict[str, str], cwd: Path, /) -> Wrapped:
        """The command that starts `argv` under the plan: bubblewrap, then `enter.py`, in the
        plan's working directory (the launch's, `cwd`)."""
        beneath.remove(self.state, bwrap.MARK)
        self.started += 1
        started = bwrap.command(
            self.executable,
            bwrap.arguments(self.plan),
            bwrap.spec(self.plan, self.given.state, self.given.egress(), self.given.port),
            bwrap.resolve(argv, env.get("PATH")),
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
        self.egress.close()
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
    measured hello, the system paths it shows, bubblewrap, and its `read`, `network` and `offer`."""

    home: Path
    records: Path
    hello: Hello
    host: bwrap.Host
    executable: str
    read: tuple[str, ...] = ()
    network: tuple[str, ...] = ()
    offer: tuple[str, ...] = ()


def kind_paths(confinement: Confinement, worker: Worker) -> tuple[tuple[HostPath, ...], tuple[tuple[HostPath, HostPath], ...]] | str:
    """The paths of the worker's host that a confined launch's kind shows read-only, those of its
    `read` and then its mounts' (`ConfineInput.kind_read`), and its mounts, each at its path under
    the copy's working directory (`ConfineInput.mounts`), with their links resolved; why the
    worker refuses the launch when one is not on its host, or is under no path of its `read` or
    `offer`, their links resolved too."""
    offered = [host_path(os.path.realpath(o)) for o in (*worker.read, *worker.offer)]

    def resolved(text: str) -> HostPath | str:
        real = os.path.realpath(text)
        if not os.path.exists(real):
            return f"{text}, which its confinement shows, is not on this worker's host"
        path = host_path(real)
        if not any(path[: len(o)] == o for o in offered):
            return f"{text}, which its confinement shows, is under no path of this worker's read or offer"
        return path

    reads = [resolved(r) for r in confinement.read if r.startswith("/")]
    mounts = [(("cwd", *rel_segments(at)), resolved(source)) for at, source in confinement.mount.items()]
    why = next((p for p in (*reads, *(source for _, source in mounts)) if isinstance(p, str)), None)
    if why is not None:
        return why
    shown = tuple(p for p in reads if not isinstance(p, str))
    placed = tuple((at, source) for at, source in mounts if not isinstance(source, str))
    return tuple(dict.fromkeys((*shown, *(source for _, source in placed)))), placed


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
    kind_read, mounts = kind
    try:  # a plan mounts at these: each is a directory of the copy, made through no link
        for at, _ in mounts:
            beneath.make_dirs(place, "/".join(at))
    except (beneath.Unfit, ValueError) as exc:
        return f"a path its confinement mounts at is not a directory of its copy: {exc}"
    state.mkdir(parents=True, exist_ok=True)
    real = host_path(os.path.realpath(place))
    origin = frame.get("origin")
    env = list(launch.env.items())
    given = ConfineInput(
        agent=agent,
        copy=real,
        state=host_path(os.path.realpath(state)),
        socket=host_path(os.path.realpath(sockets)),
        home=host_path(os.path.realpath(worker.home)),
        write=write,
        outputs=outputs,
        read_only=split.read_only,
        hidden=(host_path(os.path.realpath(worker.records)), *((host_path(str(origin)),) if isinstance(origin, str) else ())),
        system=worker.host.system,
        links=worker.host.links,
        workdir=tuple(rel_segments(os.path.relpath(launch.cwd, place))),
        worker_read=tuple(host_path(os.path.realpath(r)) for r in worker.read),
        kind_read=kind_read,
        mounts=mounts,
        needs=needs,
        network=confinement.network,
        credential_env=tuple(credential),
        worker_network=worker.network,
        pipeline_env=tuple((k, v) for k, v in env if not k.startswith("CONTRAAGENT_")),
        run_env=tuple((k, v) for k, v in env if k.startswith("CONTRAAGENT_")),
        port=bwrap.RELAY_PORT,
    )
    made: Plan | Refusal = prepare(worker.hello, given)
    if not isinstance(made, Plan):
        return refusal(made, worker.hello)
    inodes = inodes_of(place, split.fixed)
    if isinstance(inodes, str):
        return inodes
    gate = Egress(sockets / EGRESS_SOCKET, made.names, own_addresses())
    return Confined(made, given, gate, worker.executable, worker.host, place, split.fixed, log, confinement, inodes, login=login)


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
