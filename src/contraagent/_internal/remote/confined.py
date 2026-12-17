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

import hashlib
import json
import os
import stat
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass, field, replace
from pathlib import Path
from typing import Any

from contraagent._internal.backends.base import Backend
from contraagent._internal.backends.launch import Confinement, Launch, Login, LoginStore, Needs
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
    left_out_entry,
    prepare,
    read_patterns,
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
    measured hello, the system paths it shows, bubblewrap, and its `read`, `network` and `offer`."""

    home: Path
    records: Path
    hello: Hello
    host: bwrap.Host
    executable: str
    read: tuple[str, ...] = ()
    network: tuple[str, ...] = ()
    offer: tuple[str, ...] = ()


@dataclass(frozen=True)
class KindPaths:
    """The paths of the worker's host a confined launch's kind names, resolved: those it is shown
    read-only at their own path (`shown`, `ConfineInput.kind_read`: what `assemble` shows of its
    `read`, then its mounts' paths), its mounts, each at its path under the copy's working
    directory (`mounts`), and the paths its `read` names, each shown or left out (`read_host`)."""

    shown: tuple[HostPath, ...]
    mounts: tuple[tuple[HostPath, HostPath], ...]
    read_host: tuple[tuple[bool, HostPath], ...]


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
    `read` or `offer`, passes through a symbolic link below it or names `..` (`through_no_link`), is
    shown and not on its host, or when what its `read` shows cannot be assembled (`assemble`)."""
    offered = offered_paths(worker)

    def resolved(text: str, shown: bool) -> HostPath | str:
        does = "shows" if shown else "leaves out"
        written = host_path(text)
        if not any(_under(o, written) for o, _ in offered):
            return f"{text}, which its confinement {does}, is under no path of this worker's read or offer"
        real = host_path(os.path.realpath(text))
        if shown and not os.path.exists(render_path(real)):
            return f"{text}, which its confinement {does}, is not on this worker's host"
        path = through_no_link(offered, written, real)
        if path is None:
            return (
                f"{text}, which its confinement {does}, passes through a symbolic link below the path of this worker's read or"
                " offer that holds it, or names ..: name the path the link leads to"
            )
        return path

    named = [(not left_out_entry(r), r.removeprefix("!")) for r in confinement.read if host_entry(r) or left_out_entry(r)]
    read_host = [(shown, resolved(text, shown)) for shown, text in named]
    mounts = [(("cwd", *rel_segments(at)), resolved(source, True)) for at, source in confinement.mount.items()]
    why = next((p for p in (*(p for _, p in read_host), *(source for _, source in mounts)) if isinstance(p, str)), None)
    if why is not None:
        return why
    entries = tuple((shown, p) for shown, p in read_host if not isinstance(p, str))
    placed = tuple((at, source) for at, source in mounts if not isinstance(source, str))
    shown = assemble(entries)
    if isinstance(shown, str):
        return shown
    return KindPaths(tuple(dict.fromkeys((*shown, *(source for _, source in placed)))), placed, entries)


def assemble(entries: Sequence[tuple[bool, HostPath]]) -> tuple[HostPath, ...] | str:
    """What a launch is shown, at their own path, of the paths of the worker's host its kind's
    `read` names (`entries`: each shown, True, or left out, False, resolved): each path shown that
    holds no path left out, whole; and in place of one that does, each entry of it but the one
    left out, an entry on the way to one left out in the same way, so that the launch sees the
    path but what is left out. A path shown below one left out is shown again. An entry that is a
    symbolic link, in a directory shown so, is not shown. Why not, when a directory on the way to
    a path left out cannot be listed or is a symbolic link."""
    left = [p for shown, p in entries if not shown]
    out: list[HostPath] = []

    def walk(d: HostPath) -> str | None:
        below = [e for e in left if _under(d, e) and e != d]
        if not below:
            out.append(d)
            return None
        try:
            names = sorted(os.listdir(render_path(d)))
        except OSError as exc:
            return f"{render_path(d)}, which holds a path its confinement leaves out, cannot be listed: {exc.strerror}"
        for name in names:
            entry = (*d, name)
            if entry in left:
                continue
            try:
                mode = os.lstat(render_path(entry)).st_mode
            except OSError:
                continue  # gone since the listing: not shown
            if stat.S_ISLNK(mode):
                if any(_under(entry, e) for e in below):
                    return f"{render_path(entry)}, on the way to a path its confinement leaves out, is a symbolic link"
                continue
            if stat.S_ISDIR(mode) and any(_under(entry, e) for e in below):
                if (why := walk(entry)) is not None:
                    return why
                continue
            out.append(entry)
        return None

    shown = [p for s, p in entries if s]
    for r in shown:  # a path shown below another, with nothing left out between them, is shown with it
        if any(a != r and _under(a, r) and not any(_under(a, e) and _under(e, r) for e in left) for a in shown):
            continue
        if (why := walk(r)) is not None:
            return why
    return tuple(dict.fromkeys(out))


def listable(shown: Sequence[HostPath], offered: Sequence[HostPath], held: Sequence[HostPath]) -> tuple[HostPath, ...]:
    """The directories a launch may list: each above a path of the worker's host its kind shows
    (`shown`), at or below the path of the worker's `read` or `offer` that holds it (`offered`,
    resolved), but the root and any that a path the launch is shown or keeps holds (`held`), which
    the launch reads already. Bubblewrap makes each, and it names only what lies on the way to a
    mount."""
    out = [
        k[:n] for k in shown for n in range(1, len(k)) if any(_under(o, k[:n]) for o in offered) and not any(_under(h, k[:n]) for h in held)
    ]
    return tuple(dict.fromkeys(out))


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
        home=host_path(os.path.realpath(worker.home)),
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
        read_host=kind.read_host,
        listable=listable(kind_read, [real for _, real in offered_paths(worker)], held),
        needs=replace(needs, secrets=tuple(os.path.realpath(s) for s in needs.secrets)),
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
