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
"""

from __future__ import annotations

import hashlib
import json
import os
from collections.abc import Mapping, Sequence
from dataclasses import dataclass, field, replace
from pathlib import Path
from typing import Any

from contraagent._internal.backends.base import Backend
from contraagent._internal.backends.launch import Confinement, Launch, Needs
from contraagent._internal.backends.process import Wrapped
from contraagent._internal.execution.changes import covered
from contraagent._internal.platform import beneath
from contraagent._internal.remote import bwrap
from contraagent._internal.remote.confine import (
    STATE_VARIABLES,
    ConfineInput,
    Hello,
    HostPath,
    Misplaced,
    Missing,
    Plan,
    Refusal,
    host_path,
    prepare,
    rel_segments,
    render_path,
    unconfining,
)
from contraagent._internal.remote.egress import Egress, own_addresses

#: How many of the requests its egress refused a launch's record lists.
FIRST_REFUSED = 20

#: The longest mark of a process the worker reads (`ok`, or why it did not start).
MARK_LIMIT = 4096

#: The longest key file a credential names that the worker copies into a state directory.
KEY_LIMIT = 1 << 20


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
    reads = covered(confinement.read)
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
            bwrap.spec(self.plan, self.given.state, self.given.socket, self.given.port),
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
        """Stop the egress and write its log; the launch's record, and why the confinement did
        not hold (`why`)."""
        self.egress.close()
        self.log.parent.mkdir(parents=True, exist_ok=True)
        self.log.write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in self.egress.log), encoding="utf-8", newline="\n")
        why = self.why()
        refused = self.egress.refused()
        record = {
            "read": list(self.confinement.read),
            "write": list(self.confinement.write),
            "network": list(self.confinement.network),
            "digest": bwrap.digest(self.plan),
            "held": not why,
            "why": why,
            "requests": len(self.egress.log),
            "refused": len(refused),
            "first_refused": [{"name": r["name"], "port": r["port"], "why": r["why"]} for r in refused[:FIRST_REFUSED]],
            "egress": str(self.log),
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
    measured hello, the system paths it shows, bubblewrap, and its `read` and `network`."""

    home: Path
    records: Path
    hello: Hello
    host: bwrap.Host
    executable: str
    read: tuple[str, ...] = ()
    network: tuple[str, ...] = ()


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
    socket: Path,
    log: Path,
    frame: dict[str, Any],
    credential: Sequence[tuple[str, str]] = (),
) -> Confined | str:
    """The confinement of a launch in the copy `place`, with its state directory, its egress's
    socket and its credential's variables (`credential_env`); why the worker refuses it when it
    cannot be made."""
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
    state.mkdir(parents=True, exist_ok=True)
    real = host_path(os.path.realpath(place))
    origin = frame.get("origin")
    env = list(launch.env.items())
    given = ConfineInput(
        agent=agent,
        copy=real,
        state=host_path(os.path.realpath(state)),
        socket=host_path(os.path.realpath(socket.parent)) + (socket.name,),
        home=host_path(os.path.realpath(worker.home)),
        write=write,
        outputs=outputs,
        read_only=split.read_only,
        hidden=(host_path(os.path.realpath(worker.records)), *((host_path(str(origin)),) if isinstance(origin, str) else ())),
        system=worker.host.system,
        links=worker.host.links,
        workdir=tuple(rel_segments(os.path.relpath(launch.cwd, place))),
        worker_read=tuple(host_path(os.path.realpath(r)) for r in worker.read),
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
    gate = Egress(socket, made.names, own_addresses())
    return Confined(made, given, gate, worker.executable, worker.host, place, split.fixed, log, confinement, inodes)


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
