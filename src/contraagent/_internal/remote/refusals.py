"""What `contraagent check` and a run's start refuse of the kinds' confinements, in words: the
problems `confine.check_problems` and `confine.start_problems` find over a routing plan, and why
a worker does not confine. Each sentence says what is missing and how to fix it, for the coding
agent that writes the pipeline (contraagent docs workers)."""

from __future__ import annotations

import os
import platform
import secrets
import sys
from collections.abc import Callable, Iterator, Mapping, Sequence
from dataclasses import replace
from pathlib import Path, PurePosixPath
from typing import NamedTuple

from contraagent._internal.backends.credentials import AMBIENT, Credential, Pool, model_provider
from contraagent._internal.backends.launch import Launch, Needs
from contraagent._internal.dispatch.task import kind_name
from contraagent._internal.remote.client import WorkerClient, WorkerError
from contraagent._internal.remote.confine import (
    ACCEPTED_CREDENTIALS,
    PROBES,
    Bwrap,
    Git,
    Hello,
    Here,
    HostFacts,
    KindSpec,
    Mixed,
    MountGit,
    MountOver,
    Outside,
    Problem,
    RouteFacts,
    Unaccepted,
    Unconfinable,
    UnderWorkdir,
    Unoffered,
    Unverified,
    check_problems,
    declared_parent,
    host_path,
    host_paths,
    start_problems,
    unconfining,
)
from contraagent._internal.remote.mirror import git_name
from contraagent._internal.routing.config import WorkerSpec
from contraagent._internal.routing.plan import RoutingPlan
from contraagent._internal.routing.router import Route

#: Why a credential type is not accepted for a confined kind, by type.
_REFUSED_TYPES = {"workload_identity": "the worker host's own identity, which no launch sees"}


def _route(route: tuple[str, str, str]) -> str:
    agent, model, credential = route
    return str(Route(agent, model, "" if credential == "ambient" else credential))


def problem(found: Problem, hellos: Mapping[str, Hello] | None = None) -> str:
    """A problem of the check or of the run's start, in words; `hellos`: the hello of each worker
    the start read."""
    match found:
        case Here(kind=kind):
            return (
                f"kind {kind} has a confinement and runs on this host: only a worker confines a launch; "
                f'give the kind a worker (worker = "<name>" and its [workers.<name>] table)'
            )
        case Unconfinable(kind=kind, route=route):
            return (
                f"kind {kind} has a confinement, and its route {_route(route)} cannot run confined: "
                f"{route[0]} does not say what it needs inside a confinement (Backend.confined)"
            )
        case Unaccepted(kind=kind, credential=credential, type=type):
            why = _REFUSED_TYPES.get(type, f"of type {type}")
            accepted = ", ".join(ACCEPTED_CREDENTIALS[:-1]) + f" or {ACCEPTED_CREDENTIALS[-1]}"
            return f"kind {kind} has a confinement, and its credential {credential} is {why}; give the kind an {accepted} credential"
        case Outside(kind=kind, pattern=pattern):
            return (
                f"kind {kind}'s changes pattern {pattern!r} is under no directory of its confinement's write: "
                "its agent could not make such a change"
            )
        case Git(kind=kind, pattern=pattern):
            return (
                f"kind {kind}'s changes pattern {pattern!r} may cover .git: a confined kind does not write back into .git; "
                'add "!.git/**" to its changes'
            )
        case Unoffered(kind=kind, path=path):
            parent = declared_parent(path)
            if parent == path:
                what, add = f"{path}, a path of its worker's host", "it"
            else:
                what, add = f"{path}, whose part before its first field, {parent}, is a path of its worker's host", parent
            return (
                f"kind {kind}'s confinement shows {what} that the worker does not offer: "
                f"add {add}, or a path above it, to the read or offer of its [workers.<name>] table"
            )
        case UnderWorkdir(kind=kind, path=path):
            may = "is" if declared_parent(path) == path else "may be, once the task call's values fill it in,"
            return (
                f"kind {kind}'s confinement shows {path}, which {may} the run's working directory or under it: a launch "
                "sees the working directory only through its copy; show those files by a relative read pattern instead "
                '(their path in the working directory, such as "data/**")'
            )
        case MountOver(kind=kind, mount=mount, over=over):
            return (
                f"kind {kind}'s confinement mounts at {mount!r}, over {over!r}, which the kind writes or changes: "
                "a mount is read-only; mount at a path apart from its write and changes"
            )
        case MountGit(kind=kind, mount=mount):
            return f"kind {kind}'s confinement mounts at {mount!r}, which names a git directory: mount at a path apart from .git"
        case Mixed(worker=worker, kind=kind):
            return (
                f"worker {worker} runs kinds with a confinement and kind {kind}, which has none: a worker that confines one kind "
                f"runs confined kinds only; give kind {kind} a confinement or another worker"
            )
        case Unverified(worker=worker, why=why):
            return f"worker {worker} does not confine: {unconfining(why, (hellos or {}).get(worker, Hello('', Bwrap.MISSING)))}"


def kind_specs(plan: RoutingPlan, changes: Mapping[str, Sequence[str]], cwd: Path) -> list[KindSpec]:
    """The plan's kinds as the check reads them: each route with its credential named, the paths
    its worker offers, its `read` and `offer`, and the run's working directory `cwd`, resolved
    (`changes`: each kind's patterns, by its name)."""
    specs = plan.config.workers()
    workdir = cwd.resolve().as_posix()
    out = []
    for kind, rc in plan.configs.items():
        router = plan.routers.get(kind)
        routes = router.routes if router is not None else (Route(rc.agent, rc.model, rc.credential),)
        named = tuple(replace(r, credential=r.credential or rc.credential) for r in routes)
        worker = specs.get(rc.worker) if rc.worker else None
        offered = (*worker.read, *worker.offer) if worker is not None else ()
        found = KindSpec(
            kind_name(kind), rc.confinement, rc.worker or None, named, tuple(changes.get(kind_name(kind), ())), offered, workdir
        )
        out.append(found)
    return out


def _members(plan: RoutingPlan, route: Route) -> list[Credential]:
    """The credentials a route launches with: its credential, or a pool's members."""
    credential = plan.credentials.get(route.credential)
    if credential is None:
        return []
    return [plan.credentials[m] for m in credential.members] if isinstance(credential, Pool) else [credential]


def _accepted(plan: RoutingPlan, route: Route) -> list[Credential]:
    """The credentials a route launches with that the check accepts (`ambient` for none named)."""
    return [m for m in _members(plan, route) or [AMBIENT] if m.type in ACCEPTED_CREDENTIALS]


def route_facts(plan: RoutingPlan) -> RouteFacts:
    """What the check asks of a route, answered by the plan's backends and credentials."""

    def confinable(route: Route) -> bool:
        """Whether the route's coding agent can run it confined with each credential the check
        accepts (one it does not accept is refused as such, not twice)."""
        backend = plan.backends.get(route.agent)
        return backend is not None and all(
            backend.confined(Launch(prompt="", model=route.model, credential=m)) is not None for m in _accepted(plan, route)
        )

    return RouteFacts(confinable, lambda route: [m.type for m in _members(plan, route)])


def _confined_needs(plan: RoutingPlan) -> Iterator[tuple[str, Route, Credential, Needs]]:
    """What each route of each confined kind needs to run confined, by credential it accepts, as
    its backend tells on this host: the kind's name, the route, the credential and its `Needs`."""
    for kind, rc in plan.configs.items():
        if rc.confinement is None:
            continue
        router = plan.routers.get(kind)
        for route in router.routes if router is not None else (Route(rc.agent, rc.model, rc.credential),):
            named = replace(route, credential=route.credential or rc.credential)
            backend = plan.backends.get(named.agent)
            if backend is None:
                continue
            for member in _accepted(plan, named):
                needs = backend.confined(Launch(prompt="", model=named.model, credential=member, confinement=rc.confinement))
                if needs is not None:
                    yield kind_name(kind), named, member, needs


def add_on_notes(plan: RoutingPlan) -> dict[str, list[str]]:
    """`contraagent check`'s note, by kind, of the add-ons a confined kind that asks for them shows
    (`Confinement.add_ons`): the directories each route's coding agent names on this host, which
    a worker of this host shows when they are there."""
    out: dict[str, list[str]] = {}
    for kind, route, _, needs in _confined_needs(plan):
        notes = out.setdefault(kind, []) if needs.add_ons else []
        for a in needs.add_ons:
            if f"{route.agent} {a}" not in notes:
                notes.append(f"{route.agent} {a}")
    return out


#: How many directories `git_messages` looks at under one path a kind shows whole.
GIT_SEARCH = 5000


def git_messages(plan: RoutingPlan) -> list[str]:
    """`contraagent check`'s warnings of the git directories a confined kind shows: each path of
    the host its `read` or a mount shows whole (no field) that, on this host, holds a git
    directory (`git_name`) that no path of its `hide` covers, with the `hide` entry to add. A
    git directory's config may hold a token, and its hooks run outside the confinement. The
    search follows no link and looks at the first `GIT_SEARCH` directories of each path."""
    out: list[str] = []
    for kind, rc in plan.configs.items():
        c = rc.confinement
        if c is None:
            continue
        hidden = [PurePosixPath(h) for h in c.hide]
        shown = [p for p in (*c.read, *c.mount.values()) if p.startswith("/") and "{" not in p]
        for top in shown:
            # each one named as a path of the worker's host, whatever this host's separator
            for found in (PurePosixPath(top, *d.relative_to(top).parts) for d in _git_dirs(Path(top))):
                if not any(found == h or found.is_relative_to(h) for h in hidden):
                    out.append(
                        f"workers: kind {kind_name(kind)} shows {top} whole, which holds the git directory {found} on this host: "
                        f"its config may hold a token; hide it (hide = [{str(found)!r}])"
                    )
    return list(dict.fromkeys(out))


def _git_dirs(top: Path) -> list[Path]:
    """The git directories under `top` (`git_name`), its links not followed, among its first
    `GIT_SEARCH` directories."""
    found: list[Path] = []
    pending, seen = [top], 0
    while pending and seen < GIT_SEARCH:
        here = pending.pop()
        seen += 1
        try:
            entries = sorted(here.iterdir())
        except OSError:
            continue
        for entry in entries:
            if git_name(entry.name):
                found.append(entry)
            elif entry.is_dir() and not entry.is_symlink():
                pending.append(entry)
    return found


def link_messages(plan: RoutingPlan) -> list[str]:
    """`contraagent check`'s warnings of the paths of the host that a confined launch finds
    elsewhere than written: each path a confined kind shows by `read` or `mount` (by its declared
    parent, when it names a field), and each path of its worker's `read`, whose links lead, on
    this host, to another path. A worker shows each path of its host where its links lead, so a
    launch that names the path as written does not find it. Said on Linux alone, where a worker
    confines: another host's links say nothing of a worker's."""
    if not sys.platform.startswith("linux"):
        return []
    workers = plan.config.workers()
    out: list[str] = []
    for kind, rc in plan.configs.items():
        if rc.confinement is None:
            continue
        for path in host_paths(rc.confinement):
            parent = declared_parent(path)
            real = _elsewhere(parent)
            if real is not None:
                what = f"{path}, which" if parent == path else f"{path}, whose part before its first field, {parent},"
                out.append(f"workers: kind {kind_name(kind)} shows {what} {_found(real, parent == path)}")
        worker = workers.get(rc.worker) if rc.worker else None
        for path in worker.read if worker is not None else ():
            real = _elsewhere(path)
            if real is not None:
                out.append(f"workers: worker {rc.worker} reads {path}, which {_found(real, True)}")
    return list(dict.fromkeys(out))


def _elsewhere(path: str) -> str | None:
    """Where the links of a path of this host lead, when that is another path; None when it is
    the path itself, or the path names `..`, which a worker refuses."""
    if ".." in host_path(path):
        return None
    real = os.path.realpath(path)
    return real if host_path(real) != host_path(path) else None


def _found(real: str, whole: bool) -> str:
    at = "at" if whole else "under"
    return (
        f"leads to {real} on this host: a confined launch finds it {at} {real} alone, as a worker shows each path of"
        f" its host where its links lead; write {real} in the config and in what the task is told"
    )


def unnamed_messages(plan: RoutingPlan) -> list[str]:
    """`contraagent check`'s reminders of the confined kinds' routes whose coding agent knows no
    name of their model's provider (`Needs.names` empty): a login of a provider that the coding
    agent does not ship, such as one an extension adds, which calls hosts only the extension
    knows. Each names the provider, and what the kind's `confinement.network` and its worker's
    `network` list now, which must hold those hosts."""
    workers = plan.config.workers()
    out: list[str] = []
    for kind, route, member, needs in _confined_needs(plan):
        if needs.names:
            continue
        rc = plan.configs[next(k for k in plan.configs if kind_name(k) == kind)]
        worker = workers.get(rc.worker) if rc.worker else None
        listed = [*(rc.confinement.network if rc.confinement else ()), *(worker.network if worker is not None else ())]
        provider = model_provider(route.model) or getattr(member, "provider", "")
        out.append(
            f"workers: kind {kind} runs {_route(route.identity)} confined, and {route.agent} knows no host of "
            f"its provider {provider or '(not named)'}: the hosts of its API and of its login's refresh must be in the "
            f"kind's confinement network or its worker's ({', '.join(listed) or 'none listed'})"
        )
    return list(dict.fromkeys(out))


def worker_line(name: str, hello: Hello, confined: bool = True) -> str:
    """What `contraagent check --workers` says of a worker by its hello: for a worker that a kind
    with a confinement names (`confined`), what confines, how much of its canary passed and the
    limit of its check of the workers' files, or why it does not confine; for any other, that its
    launches are not confined. Then the user it runs as, whose rights its launches have, and its
    host."""
    user = f"runs as {hello.host.runs_as()}"
    if not confined:
        return f"worker {name} {user}; no kind it runs has a confinement, so each launch reaches what that user reaches"
    why = hello.why()
    if why is not None:
        return f"worker {name} does not confine: {unconfining(why, hello)}; {user}"
    host = hello.host
    passed = sum(p.passes(hello.canary) for p in PROBES)
    landlock = f", Landlock ABI {host.landlock}" if host.landlock is not None else ""
    kernel, bwrap = host.kernel or "(release not given)", host.bwrap_version or "(version not given)"
    return (
        f"worker {name} confines: Linux {kernel}, bubblewrap {bwrap}{landlock}; canary {passed} of {len(PROBES)}; it keeps"
        " launches out of the workers' files under its own cache directory alone: offer no path that holds those of a worker"
        f" with another; {user}"
    )


def as_this_run(host: HostFacts) -> bool:
    """Whether a worker runs on the run's own host as the run's own user, by what its hello
    tells: the same host name and the same effective user. False off POSIX, and when the hello
    does not say."""
    geteuid = getattr(os, "geteuid", None)
    if geteuid is None or host.uid is None or not host.hostname:
        return False
    return host.hostname == platform.node() and host.uid == geteuid()


class WorkerSaid(NamedTuple):
    """What `contraagent check --workers` says of one worker: whether it passes, its line
    (`worker_line`), and a warning, '' for none."""

    ok: bool
    line: str
    warning: str = ""


def check_workers(specs: Mapping[str, WorkerSpec], names: Sequence[str], confined: Sequence[str]) -> list[WorkerSaid]:
    """Start each worker of `names` as a run would, read its hello, end its connection: whether it
    answered and, when a kind with a confinement names it (`confined`), whether it confines by
    its canary; what `worker_line` says (or why it did not answer); and a warning for a worker of
    kinds with no confinement that runs on this host as this run's user, whose launches can then
    read whatever the flow can."""
    out: list[WorkerSaid] = []
    run = f"check-{secrets.token_hex(6)}"
    for name in names:
        spec = specs[name]
        client = WorkerClient(
            name,
            spec.command,
            run,
            start_timeout_s=spec.start_timeout_s,
            kill_grace_s=spec.kill_grace_s,
            read=spec.read,
            network=spec.network,
            offer=spec.offer,
        )
        try:
            hello = client.hello()
        except WorkerError as exc:
            said = "does not confine: it did not answer" if name in confined else "did not answer"
            out.append(WorkerSaid(False, f"worker {name} {said} ({exc})"))
            continue
        finally:
            client.close()
        needs = name in confined
        warning = (
            f"workers: worker {name} runs on this host as this run's own user, {hello.host.runs_as()}, and no kind it "
            "runs has a confinement: each launch can read every file and variable the flow can; run the worker as a user "
            "of its own (contraagent docs workers, Kinds that cannot be confined, beside kinds that can)"
            if not needs and as_this_run(hello.host)
            else ""
        )
        out.append(WorkerSaid(hello.confines() or not needs, worker_line(name, hello, needs), warning))
    return out


def check_messages(plan: RoutingPlan, changes: Mapping[str, Sequence[str]], cwd: Path) -> list[str]:
    """`contraagent check`'s refusals of the plan's confinements, in words (`cwd`: the run's
    working directory)."""
    return [problem(p) for p in check_problems(route_facts(plan), kind_specs(plan, changes, cwd))]


def start_messages(plan: RoutingPlan, changes: Mapping[str, Sequence[str]], cwd: Path, hello: Callable[[str], Hello]) -> list[str]:
    """The run's start's refusals: the check's, and each worker a confined kind names whose
    hello (`hello`, which starts it) says it does not confine (`cwd`: the run's working
    directory)."""
    hellos: dict[str, Hello] = {}
    silent: dict[str, str] = {}

    def read(worker: str) -> Hello:
        try:
            hellos[worker] = hello(worker)
        except WorkerError as exc:  # a worker that does not answer says nothing of its confinement
            silent[worker] = str(exc)
            hellos[worker] = Hello("", Bwrap.MISSING)
        return hellos[worker]

    found = start_problems(route_facts(plan), kind_specs(plan, changes, cwd), read)
    return [silent[p.worker] if isinstance(p, Unverified) and p.worker in silent else problem(p, hellos) for p in found]
