"""How a worker starts a process under a plan (`confine.Plan`): bubblewrap's arguments (`arguments`,
one group per mount of the plan, in its order), the spec of the inner program that bubblewrap runs
first (`enter.py`), and what of its host a plan shows besides a launch's own paths (`system`).

bubblewrap gets a new namespace of each kind (`--unshare-all`), with no user namespace to be made
inside (`--disable-userns`), a new session, the plan's mounts over an empty root and no other
(the new `/proc` and `/dev` and the links among them), the plan's variables and no other, and
the plan's working directory. Its options reach it on a descriptor
(`--args`), which it reads and closes, so the variables (a credential's among them) are not on
a command line that another user of the host could read. The command it runs is `enter.py`,
which applies the rest of the plan and then starts the launch's command.
"""

from __future__ import annotations

import hashlib
import json
import os
import shutil
import sys
from collections.abc import Callable, Collection, Mapping, Sequence
from dataclasses import dataclass, field
from pathlib import Path

from contraagent._internal.remote import enter
from contraagent._internal.remote.confine import Bind, HostPath, Mode, Namespace, Plan, host_path, paths_apart, render_path

#: The loopback port inside a confinement on which the relay to the egress listens: each launch
#: has a network namespace of its own, so every launch uses the same.
RELAY_PORT = 3128

#: The file of the state directory in which `enter.py` writes its mark.
MARK = ".contraagent-confined"

#: The directories of a host that hold its programs, libraries and their settings.
SYSTEM = ("usr", "bin", "sbin", "lib", "lib32", "lib64", "libx32", "etc")


def _real(path: str | Path) -> HostPath:
    return host_path(os.path.realpath(path))


def _outermost(paths: Sequence[HostPath]) -> tuple[HostPath, ...]:
    """The paths that are under no other of them, each once, in their order."""
    out: list[HostPath] = []
    for p in paths:
        if p not in out and all(paths_apart(p, q) or len(q) > len(p) for q in paths if q != p):
            out.append(p)
    return tuple(out)


@dataclass(frozen=True)
class Host:
    """What of its host a worker's plans show read-only (`system`: the system directories, its
    Python and contraagent's installation), and the symbolic links that lead into them, which a
    plan makes again inside (`links`, `ConfineInput.links`: each link's path and the path it leads
    to): those at the root, such as `/bin` to `/usr/bin`, and those on the way from the worker's
    Python, as it runs and as its environment names its installation, to the files they lead to,
    such as a virtual environment's `python` that leads through a link uv keeps for a minor
    version of Python (`cpython-3.12-linux-x86_64-gnu`)."""

    system: tuple[HostPath, ...]
    links: tuple[tuple[HostPath, HostPath], ...]


def host() -> Host:
    """This host's system directories, with every symbolic link followed, its Python's (the
    environment's and the installation's) and the directory contraagent is imported from, and
    the links that lead into them (`Host.links`)."""
    found: list[HostPath] = []
    links: list[tuple[HostPath, HostPath]] = []
    for name in SYSTEM:
        path = Path("/") / name
        if not path.exists():
            continue
        if path.is_symlink():
            links.append(((name,), _real(path)))
        found.append(_real(path))
    package = Path(__file__).resolve().parents[3]  # the directory `contraagent` is imported from
    found += [_real(sys.prefix), _real(sys.base_prefix), _real(package)]
    system = _outermost(found)
    for given in (python(), sys.prefix, sys.base_prefix, sys.exec_prefix, sys.base_exec_prefix):
        for link, target in links_on_the_way(given, system):
            if (link, target) not in links and any(_holds(s, target) for s in system):
                links.append((link, target))
    return Host(system, tuple(links))


def python() -> str:
    """The worker's Python as a confined process starts it: `sys.executable` in its directory with
    every link resolved, its own name kept, so a virtual environment's `python` finds the
    environment beside it; the links on the way from there to the installation are among those
    `host` makes again."""
    return os.path.join(os.path.realpath(os.path.dirname(sys.executable)), os.path.basename(sys.executable))


def _holds(a: HostPath, b: HostPath) -> bool:
    """Whether `b` is `a` or under it."""
    return b[: len(a)] == a


#: The most links `links_on_the_way` follows, as Linux follows at most 40 in one path.
MOST_LINKS = 40


def links_on_the_way(path: str, shown: Sequence[HostPath], followed: int = 0) -> list[tuple[HostPath, HostPath]]:
    """The symbolic links that a process going to `path` as written passes through, each with the
    path it leads to, every link resolved: a plan that makes each of them again leads the path
    inside to the file it leads to outside. A link under a path of `shown` is shown as it is by
    the mount of that path, so in its place come the links on the way to what it leads to as
    written; a link elsewhere is made again, leading to its resolved path. At most `MOST_LINKS`
    are followed."""
    out: list[tuple[HostPath, HostPath]] = []
    done: HostPath = ()
    for name in host_path(path):
        if name == "..":
            done = done[:-1]
            continue
        here = (*done, name)
        text = render_path(here)
        if followed >= MOST_LINKS or not os.path.islink(text):
            done = here
            continue
        followed += 1
        if any(_holds(s, here) for s in shown):
            target = os.readlink(text)
            out += links_on_the_way(target if target.startswith("/") else f"{render_path(done)}/{target}", shown, followed)
        else:
            out.append((here, _real(text)))
        done = _real(text)
    return out


def links_apart(links: Sequence[tuple[HostPath, HostPath]], shared: Sequence[HostPath]) -> tuple[tuple[HostPath, HostPath], ...]:
    """The links a plan makes again (`Host.links`) but each under a path it shows (`shared`),
    which the mount of that path shows as it is."""
    return tuple(link for link in links if not any(_holds(s, link[0]) for s in shared))


@dataclass
class Descriptors:
    """The descriptors bubblewrap mounts the paths of a kind from, a new one for each mount
    (`take`): bubblewrap 0.10 and later close a descriptor once they mounted from it, so a path
    that two mounts show (a mount's path of the host, at its own path and under the copy) needs
    two. Each is a duplicate (`os.dup`) of the descriptor the worker holds of the path (`held`),
    so of the same open file. `taken` lists them in order; the caller gives them to bubblewrap and
    closes them once it started."""

    held: Mapping[HostPath, int]
    taken: list[int] = field(default_factory=list)

    def take(self, path: HostPath) -> int:
        """A new descriptor of `path`, for one mount; raises `KeyError` when the worker holds none."""
        self.taken.append(os.dup(self.held[path]))
        return self.taken[-1]


def bind_group(bind: Bind, take: Callable[[HostPath], int], kind: Collection[HostPath]) -> list[str]:
    """bubblewrap's arguments for one mount of a plan. A path of the host the kind shows (`kind`,
    and every mount's) is mounted from the descriptor `take` gives of it (`--ro-bind-fd`; a new
    one for each mount, of the file the worker opened as it identified the path, `Descriptors`),
    so a rename on the host after the worker identified it changes nothing the launch sees.
    Raises `ValueError` when the worker holds none (`take` raises `KeyError`), and mounts no such
    path by its name."""
    path = render_path(bind.path)
    shows = bind.target if bind.mode is Mode.MOUNTED else bind.path
    if bind.mode is Mode.MOUNTED or (bind.mode is Mode.READ_ONLY and shows in kind):
        try:
            fd = take(shows)
        except KeyError:
            raise ValueError(
                f"{render_path(shows)}, which the kind shows, has no descriptor the worker holds: it is not mounted by its name"
            ) from None
        return ["--ro-bind-fd", str(fd), path]
    match bind.mode:
        case Mode.FRESH:
            return ["--tmpfs", path]
        case Mode.PROC:
            return ["--proc", path]
        case Mode.DEV:
            return ["--dev", path]
        case Mode.LINK:
            return ["--symlink", render_path(bind.target), path]
        case Mode.WRITABLE:
            return ["--bind", path, path]
        case Mode.READ_ONLY | Mode.EGRESS:
            return ["--ro-bind", path, path]
        case Mode.MOUNTED:
            return ["--ro-bind", render_path(bind.target), path]


#: The most arguments bubblewrap takes from `--args` (its `MAX_ARGS`).
MOST_ARGS = 9000

#: The oldest bubblewrap a worker confines with: the first to mount a path from a descriptor
#: (`--ro-bind-fd`), which every path a kind shows is mounted from.
NEEDED = (0, 9)


def too_old(version: str) -> str:
    """Why bubblewrap of `version` (as `bwrap --version` gives it, `0.8.0`) is too old to confine
    with; '' when it is not, or the version does not read."""
    parts = version.strip().split(".")
    try:
        found = tuple(int(p) for p in parts[:2])
    except ValueError:
        return ""
    if len(found) < 2 or found >= NEEDED:
        return ""
    return (
        f"bubblewrap {NEEDED[0]}.{NEEDED[1]} or later is needed, which mounts a path from a descriptor (--ro-bind-fd); this host"
        f" has bubblewrap {version.strip()}"
    )


def arguments(plan: Plan, take: Callable[[HostPath], int], kind: Collection[HostPath]) -> list[str]:
    """bubblewrap's options for a plan: the namespaces and a new session, each mount of the plan
    by `bind_group` in its order and no other (each path the kind shows, `kind`, from the
    descriptor `take` gives of it), the plan's variables alone, and its working directory. The
    launch runs as the worker's own user, which is not root: a worker that runs as root does not
    confine (`confine.Hello.why`). Raises `ValueError` for a path of the kind with no descriptor."""
    if set(plan.namespaces) != set(Namespace):
        raise ValueError(f"a plan without each namespace: {sorted(n.value for n in plan.namespaces)}")
    out = ["--unshare-all", "--unshare-user", "--disable-userns", "--die-with-parent", "--new-session"]
    for bind in plan.binds:
        out += bind_group(bind, take, kind)
    out.append("--clearenv")
    for name, value in plan.env:
        out += ["--setenv", name, value]
    out += ["--chdir", render_path(plan.cwd)]
    return out


def spec(plan: Plan, state: HostPath, socket: HostPath, port: int = RELAY_PORT) -> dict[str, object]:
    """What `enter.py` applies of a plan: its Landlock rules, the system calls it refuses, the
    relay's ends, the variables' names and digest, and where it writes its mark."""
    env = dict(plan.env)
    return {
        "rules": [[render_path(r.path), r.right.value] for r in plan.rules],
        "refused": list(plan.seccomp),
        "socket": render_path(socket),
        "port": port,
        "env": {"names": sorted(env), "digest": enter.env_digest(env)},
        "mark": render_path((*state, MARK)),
    }


def digest(plan: Plan) -> str:
    """The SHA-256 of a plan, as a launch's record holds it (`digest`)."""
    text = json.dumps(
        {
            "binds": [[render_path(b.path), b.mode.value, render_path(b.target)] for b in plan.binds],
            "rules": [[render_path(r.path), r.right.value] for r in plan.rules],
            "seccomp": list(plan.seccomp),
            "names": list(plan.names),
            "env": sorted(name for name, _ in plan.env),
            "namespaces": [n.value for n in plan.namespaces],
            "fds": list(plan.fds),
            "cwd": list(plan.cwd),
        }
    )
    return hashlib.sha256(text.encode()).hexdigest()


@dataclass(frozen=True)
class Started:
    """A command as bubblewrap starts it: its command line, and the descriptors it is given:
    the one that holds bubblewrap's options, the one that holds `enter.py`'s spec, and those of
    the paths it mounts from a descriptor (each closed by the caller once the process started)."""

    argv: list[str]
    fds: tuple[int, ...]


def _memfd(name: str, data: bytes) -> int:
    """A descriptor of a file in memory that holds `data`, read from its start: made by
    `os.memfd_create`, or by the C library's `memfd_create` when Python was built without it (the
    standalone builds uv installs). It is not closed on exec, so bubblewrap reads it."""
    assert sys.platform == "linux"  # a worker confines on Linux alone
    if hasattr(os, "memfd_create"):
        fd = os.memfd_create(name, 0)
    else:
        import ctypes

        fd = ctypes.CDLL(None, use_errno=True).memfd_create(os.fsencode(name), 0)
        if fd < 0:
            raise OSError(ctypes.get_errno(), f"memfd_create: {os.strerror(ctypes.get_errno())}")
    os.write(fd, data)
    os.lseek(fd, 0, os.SEEK_SET)
    return fd


def command(bwrap: str, options: Sequence[str], inner: dict[str, object], argv: Sequence[str], held: Sequence[int] = ()) -> Started:
    """bubblewrap, with `options` on a descriptor, running `enter.py` with `inner` on another
    descriptor and then `argv`; `held` are the descriptors `options` mounts from. Each option goes
    as the bytes of the file system's names (`os.fsencode`), so a name of the worker's host that is
    not UTF-8 reaches bubblewrap as it is, and no option nor the spec goes on a command line,
    whose arguments Linux caps at 128 KiB each. `enter.py` reads its spec and closes the
    descriptor, and every descriptor but 0, 1 and 2 is closed before the coding agent starts."""
    fd = _memfd("contraagent-bwrap", b"".join(os.fsencode(o) + b"\0" for o in options))
    spec = _memfd("contraagent-enter", json.dumps(inner).encode("utf-8"))
    script = str(Path(enter.__file__).resolve())
    line = [bwrap, "--args", str(fd), "--", python(), "-I", "-S", script, str(spec), *argv]
    return Started(line, (fd, spec, *held))


def resolve(argv: Sequence[str], path: str | None) -> list[str]:
    """`argv` with its program as an absolute path, found on `path` as the launch's variables
    give it (inside, a plan's variables hold no `PATH` of the worker's). A program that is a
    symbolic link to a script (`#!`) runs as the script it leads to: a plan mounts the file a
    coding agent's install link leads to at the link's path, as a file, and a script finds its
    own files beside itself (Codex's `codex.js` finds its native program in its package). A link
    to any other program keeps its path (a virtual environment's `python` finds the environment
    beside the link)."""
    if not argv:
        return []
    found = argv[0] if os.path.isabs(argv[0]) else shutil.which(argv[0], path=path)
    if not found:
        return list(argv)
    real = os.path.realpath(found)
    return [real if real != found and _script(real) else found, *argv[1:]]


def _script(path: str) -> bool:
    """Whether the file at `path` is a script: it starts with `#!`."""
    try:
        with open(path, "rb") as f:
            return f.read(2) == b"#!"
    except OSError:
        return False
