"""A confined launch on its worker: the input its plan is made from (`confine.ConfineInput`), its
egress, the start of each of its processes under the plan (`Confined.wrap`), and, once it ended,
what it records (`Confined.finish`): the digest of what the worker enforced, whether the
confinement held, and the requests its egress refused.

The confinement held when each process the launch started got past `enter.py` (its mark says
`ok`), and every file of the copy the launch could not write is as the run sent it. A launch
whose confinement did not hold ends `launch_failed`, not retried, and nothing of it comes back;
after a launch that changed a file it could not write, the worker confines no other.
"""

from __future__ import annotations

import hashlib
import json
import os
import shutil
from collections.abc import Mapping, Sequence
from dataclasses import dataclass, field, replace
from pathlib import Path
from typing import Any

from contraagent._internal.backends.base import Backend
from contraagent._internal.backends.launch import Confinement, Launch, Needs
from contraagent._internal.backends.process import Wrapped
from contraagent._internal.execution.changes import covered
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
    started: int = 0

    @property
    def mark(self) -> Path:
        return Path(render_path(self.given.state)) / bwrap.MARK

    def start(self) -> None:
        self.egress.start()

    def wrap(self, argv: list[str], env: dict[str, str], cwd: Path, /) -> Wrapped:
        """The command that starts `argv` under the plan: bubblewrap, then `enter.py`, in the
        plan's working directory (the launch's, `cwd`)."""
        self.mark.unlink(missing_ok=True)
        self.started += 1
        started = bwrap.command(
            self.executable,
            bwrap.arguments(self.plan),
            bwrap.spec(self.plan, self.given.state, self.given.socket, self.given.port),
            bwrap.resolve(argv, env.get("PATH")),
        )
        return Wrapped(started.argv, {}, started.fds)

    def finish(self) -> tuple[dict[str, Any], str]:
        """Stop the egress and write its log; the launch's record, and why the confinement did
        not hold ('' when it held, or `broken: ...` when a file it could not write changed)."""
        self.egress.close()
        self.log.parent.mkdir(parents=True, exist_ok=True)
        self.log.write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in self.egress.log), encoding="utf-8", newline="\n")
        why = ""
        if self.started:
            try:
                said = self.mark.read_text(encoding="utf-8")
            except OSError:
                said = "failed: bubblewrap did not start it"
            if said != "ok":
                why = f"the confinement did not start: {said.removeprefix('failed: ')}"
        changed = next((rel for rel, sha in sorted(self.fixed.items()) if _digest(self.place / rel) != sha), None)
        if changed is not None:
            why = f"broken: {changed}, which the launch could not write, changed"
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


def _digest(path: Path) -> str | None:
    try:
        return hashlib.sha256(path.read_bytes()).hexdigest()
    except OSError:
        return None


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
    and a key file a variable names copied into the state directory, owner-only."""
    credential = launch.credential.model_copy(update={"isolate": False})
    bound = backend.bind_credential(credential, launch.model, env=dict(env), label=launch.label).env
    own = {"HOME", "TMPDIR", *(name for name, _ in STATE_VARIABLES.get(agent, ()))}
    out: list[tuple[str, str]] = []
    for name, value in bound.items():
        if name in own:
            continue
        if name in CREDENTIAL_FILES and value:
            copy = state / ".credentials" / Path(value).name
            copy.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
            shutil.copyfile(value, copy)
            os.chmod(copy, 0o600)
            value = str(copy)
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
    for area in split.areas:
        (place / "/".join(area)).mkdir(parents=True, exist_ok=True)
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
    gate = Egress(socket, made.names, own_addresses())
    return Confined(made, given, gate, worker.executable, worker.host, place, split.fixed, log, confinement)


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
