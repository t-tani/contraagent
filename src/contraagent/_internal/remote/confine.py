"""A kind's confinement (`Confinement`): what the run sends a worker for a confined launch
(`sends`), the plan a worker builds for one (`compile`), what its egress answers a request
(`egress`), the verdict of its canary (`Hello.why`), when the worker refuses a confined launch
(`prepare`) and when the run does (`admits`), what `contraagent check` and the run's start
refuse (`check_problems`, `start_problems`), and what the worker writes back of a launch's copy
of its login (`login_write_back`, `settle_login`). `lean/Contraagent/Remote/Confine.lean`
describes each, under the same names.

Each function decides and does nothing else: a plan lists the mounts, the Landlock rules, the
system calls seccomp refuses, the names the egress lets through, the variables, the namespaces
and the descriptors of a launch, and nothing here runs bubblewrap. A path of the worker's host
is a `HostPath`, its segments: absolute, with no `.`, `..` or symbolic link left, as the kernel
compares paths once it has resolved them.

A kind's `hide` leaves paths of the worker's host out of what its `read` shows, and always wins
but for a hole, one entry below a hidden path that `read` names by a field (`hidden_at`). The
worker shows, in place of a path that holds a hidden one, each entry of each directory on the way
to it but that one (`ConfineInput.kind_read`), and the directories bubblewrap makes above a path
the kind shows can be listed (`ConfineInput.listable`): a Landlock rule lets a process list
beneath each and read no file there (`Right.LIST`), and bubblewrap's directory names only what
lies on the way to a mount (`listing`).
"""

from __future__ import annotations

import enum
import ipaddress
from collections.abc import Callable, Collection, Mapping, Sequence
from dataclasses import dataclass, field, replace
from typing import Literal

from contraagent._internal.backends.launch import Confinement, Login, Needs, holes_of
from contraagent._internal.execution.changes import meet, split
from contraagent._internal.remote.mirror import git_name, git_path
from contraagent._internal.routing.router import Route

#: A path of the worker's host by its segments.
HostPath = tuple[str, ...]


def host_path(text: str) -> HostPath:
    """An absolute path of the worker's host, as text, by its segments."""
    return tuple(s for s in text.split("/") if s not in ("", "."))


def render_path(path: HostPath) -> str:
    """A path as a variable gives it."""
    return "/" + "/".join(path)


def _under(a: HostPath, b: HostPath) -> bool:
    """Whether `b` is `a` or under it."""
    return b[: len(a)] == a


def paths_apart(a: HostPath, b: HostPath) -> bool:
    """Whether two paths share no file: neither is the other or under it."""
    return not _under(a, b) and not _under(b, a)


class Mechanism(str, enum.Enum):
    """A mechanism a plan rests on, as the canary checks it: the mount namespace (read-only,
    writable and hidden paths), Landlock, the egress, the network namespace, the PID namespace,
    the user namespace no process inside may make again, seccomp with `no_new_privs`, and a new
    session with the descriptors and variables the plan gives."""

    MOUNT = "mount"
    LANDLOCK = "landlock"
    EGRESS = "egress"
    NETWORK = "network"
    PID = "pid"
    USERNS = "userns"
    SECCOMP = "seccomp"
    SESSION = "session"


#: Every mechanism: a plan needs them all.
MECHANISMS: tuple[Mechanism, ...] = tuple(Mechanism)

#: The variables that name a coding agent's state directories, with the folder of the launch's
#: state directory each names (`HOME` names the state directory itself for every agent; agy
#: keeps its state in `HOME` alone).
STATE_VARIABLES: Mapping[str, tuple[tuple[str, HostPath], ...]] = {
    "claude": (("CLAUDE_CONFIG_DIR", ()),),
    "codex": (("CODEX_HOME", ()),),
    "opencode": (
        ("XDG_CONFIG_HOME", ("config",)),
        ("XDG_DATA_HOME", ("data",)),
        ("XDG_STATE_HOME", ("state",)),
        ("XDG_CACHE_HOME", ("cache",)),
    ),
    "pi": (("PI_CODING_AGENT_DIR", ()),),
    "omp": (("PI_CODING_AGENT_DIR", ("agent",)), ("PI_NATIVES_DIR", ("natives",))),
}

#: The system calls a plan's seccomp filter refuses: those that pass around the namespaces.
REFUSED_CALLS: tuple[str, ...] = (
    "io_uring_setup",
    "io_uring_enter",
    "io_uring_register",
    "socket(AF_VSOCK)",
    "bpf",
    "perf_event_open",
    "userfaultfd",
    "keyctl",
    "add_key",
    "request_key",
)


def egress_env(port: int) -> tuple[tuple[str, str], ...]:
    """The variables that send a launch's HTTP through the relay inside to its egress."""
    url = f"http://127.0.0.1:{port}"
    return (("HTTPS_PROXY", url), ("HTTP_PROXY", url), ("https_proxy", url), ("http_proxy", url))


class Mode(str, enum.Enum):
    """How a plan mounts a path: read-only, writable, as a new empty file system, as the egress's
    socket, as a new `/proc` of the launch's own PID namespace, as a new `/dev` with bubblewrap's
    devices (`null`, `zero`, `full`, `random`, `urandom`, `tty`, and a new `shm`), as a link
    to a path (`Bind.target`), or read-only, showing another path of the worker's host
    (`Bind.target`: a mount of the kind)."""

    READ_ONLY = "read_only"
    WRITABLE = "writable"
    FRESH = "fresh"
    EGRESS = "egress"
    PROC = "proc"
    DEV = "dev"
    LINK = "link"
    MOUNTED = "mounted"

    @property
    def host(self) -> bool:
        """Whether a mount shows a path of the worker's host: a new file system (`/tmp`, `/proc`,
        `/dev`) and a link's name do not."""
        return self in (Mode.READ_ONLY, Mode.WRITABLE, Mode.EGRESS, Mode.MOUNTED)


@dataclass(frozen=True)
class Bind:
    """One mount of a plan, at the path it mounts; a link's `target` is the path it leads to, a
    mount of the kind's the path of the worker's host it shows."""

    path: HostPath
    mode: Mode
    target: HostPath = ()


class Right(str, enum.Enum):
    """What a Landlock rule lets a process do beneath its path: read (and run) files and list
    directories, read and write, or list directories alone and read no file (`LIST`)."""

    READ = "read"
    WRITE = "write"
    LIST = "list"


@dataclass(frozen=True)
class Rule:
    """One Landlock rule: the accesses beneath a path."""

    path: HostPath
    right: Right


class Namespace(str, enum.Enum):
    """A namespace a plan gives the launch its own of."""

    USER = "user"
    MOUNT = "mount"
    PID = "pid"
    NET = "net"
    IPC = "ipc"
    UTS = "uts"


class RuleKind(str, enum.Enum):
    """A kind of rule a plan uses (`Plan.kinds`), with the canary's items that check it
    (`items`)."""

    HIDDEN = "hidden"
    READ_ONLY = "read_only"
    WRITABLE = "writable"
    REBIND = "rebind"
    FRESH = "fresh"
    LANDLOCK = "landlock"
    SECCOMP = "seccomp"
    EGRESS = "egress"
    LISTABLE = "listable"

    @property
    def items(self) -> tuple[int, ...]:
        return _ITEMS[self]


_ITEMS: dict[RuleKind, tuple[int, ...]] = {
    RuleKind.HIDDEN: (3,),
    RuleKind.READ_ONLY: (1, 16),
    RuleKind.WRITABLE: (4,),
    RuleKind.REBIND: (2,),
    RuleKind.FRESH: (4,),
    RuleKind.LANDLOCK: (5,),
    RuleKind.SECCOMP: (12, 13),
    RuleKind.EGRESS: (6, 7),
    RuleKind.LISTABLE: (17, 18),
}


@dataclass(frozen=True)
class Plan:
    """A launch's plan: the mounts in bubblewrap's order over an empty root, the Landlock rules
    the inner program applies, the system calls seccomp refuses, the names the egress lets
    through, the variables, the namespaces, the descriptors the launch keeps, and its working
    directory."""

    binds: tuple[Bind, ...]
    rules: tuple[Rule, ...]
    seccomp: tuple[str, ...]
    names: tuple[str, ...]
    env: tuple[tuple[str, str], ...]
    namespaces: tuple[Namespace, ...]
    fds: tuple[int, ...]
    cwd: HostPath = ()

    def probe(self, directory: HostPath, file: HostPath) -> Plan:
        """The canary's plan: this one, with one more directory writable by the mounts that no
        Landlock rule lets it write (item 5), and one more file shown read-only by the mounts in a
        directory that can be listed, which no Landlock rule lets it read (item 18)."""
        return replace(self, binds=(*self.binds, Bind(directory, Mode.WRITABLE), Bind(file, Mode.READ_ONLY)))

    def kinds(self) -> tuple[RuleKind, ...]:
        """The kinds of rule the plan uses: what it hides (always: the root is empty), a
        read-only mount, a writable one, a read-only mount under a writable one, a new file
        system, Landlock, seccomp, the directory of the launch's sockets, and a directory that
        can be listed."""
        modes = {b.mode for b in self.binds}
        read_only = Mode.READ_ONLY in modes or Mode.MOUNTED in modes
        writable = [w.path for w in self.binds if w.mode is Mode.WRITABLE]
        rebind = any(b.mode is Mode.READ_ONLY and any(_under(w, b.path) for w in writable) for b in self.binds)
        found = [
            (read_only, RuleKind.READ_ONLY),
            (Mode.WRITABLE in modes, RuleKind.WRITABLE),
            (rebind, RuleKind.REBIND),
            (Mode.FRESH in modes, RuleKind.FRESH),
            (bool(self.rules), RuleKind.LANDLOCK),
            (bool(self.seccomp), RuleKind.SECCOMP),
            (Mode.EGRESS in modes, RuleKind.EGRESS),
            (any(r.right is Right.LIST for r in self.rules), RuleKind.LISTABLE),
        ]
        return (RuleKind.HIDDEN, *(kind for used, kind in found if used))


#: The egress's socket in the directory of a launch's sockets (`ConfineInput.socket`).
EGRESS_SOCKET = "egress.sock"
#: The socket of a launch's requests to the run in that directory (`remote.requests`).
REQUESTS_SOCKET = "requests.sock"

#: A name the egress of the canary answers itself, connecting nowhere.
CANARY_NAME = "canary.contraagent.invalid"


def hidden_at(hide: Sequence[HostPath], holes: Sequence[HostPath], path: HostPath) -> bool:
    """Whether the kind hides a path of the worker's host: a hidden path (`hide`) is the path or
    above it, and no hole is (`holes`)."""
    return any(_under(h, path) for h in hide) and not any(_under(o, path) for o in holes)


def listing(binds: Sequence[Bind], path: HostPath) -> list[str]:
    """What a listing of a directory names under `binds` when no mount shows the directory itself
    (bubblewrap made it, above a mount): the next name down of each mount's path below it."""
    return [b.path[len(path)] for b in binds if _under(path, b.path) and len(b.path) > len(path)]


@dataclass(frozen=True)
class ConfineInput:
    """What a worker builds a launch's plan from. Of the launch: its coding agent, its copy of
    the working directory, the confinement's `write`, and the output files' directories and the
    session directory under the copy (`outputs`), the files of the copy shown read-only (those
    `read` matches, the input files, the call file, the plugin and the settings), its state
    directory, the directory of its sockets (`socket`: its egress's, `EGRESS_SOCKET`, and the
    one its requests go to the run through, `REQUESTS_SOCKET`), the confinement's `network`, its
    variables (the credential's, `Pipeline(env=)`'s and the run's own), its working directory
    under the copy (`workdir`), the paths of the worker's host its kind shows read-only
    (`kind_read`: those of its `read` and its mounts' paths), its mounts (`mounts`: each a path
    under the copy and the path of the worker's host it shows there), and the add-ons of its
    coding agent its kind asks for (`add_ons`: the directories where the coding agent keeps them
    and the paths their links lead to that the worker offers), shown read-only at their own
    path, where links of the state directory lead. Of the worker: the directory that holds its
    records and its copies (`home`), `/tmp`, `/proc` and `/dev` (each made new), the links of
    its host that lead into a shared path, apart from every shared path (those at the root, and
    those on the way from the worker's Python to its installation, `bwrap.host`; `links`: each
    link's path and the path it leads to), what no plan shows (`hidden`: the file of records and
    the run's working directory; the backend's `Needs.secrets` join them, `unshown`), its system
    directories, its `read` and `network`, and the loopback port of the relay to the egress. Of
    the kind, too: the paths of the worker's host it hides (`hide`), the holes in them its `read`
    fills in for the task call (`holes`), and the directories a launch may list (`listable`)."""

    agent: str
    copy: HostPath
    state: HostPath
    socket: HostPath
    home: HostPath
    write: tuple[HostPath, ...] = ()
    outputs: tuple[HostPath, ...] = ()
    read_only: tuple[HostPath, ...] = ()
    tmp: HostPath = ("tmp",)
    proc: HostPath = ("proc",)
    dev: HostPath = ("dev",)
    links: tuple[tuple[HostPath, HostPath], ...] = ()
    workdir: HostPath = ()
    hidden: tuple[HostPath, ...] = ()
    system: tuple[HostPath, ...] = ()
    worker_read: tuple[HostPath, ...] = ()
    kind_read: tuple[HostPath, ...] = ()
    mounts: tuple[tuple[HostPath, HostPath], ...] = ()
    add_ons: tuple[HostPath, ...] = ()
    hide: tuple[HostPath, ...] = ()
    holes: tuple[HostPath, ...] = ()
    listable: tuple[HostPath, ...] = ()
    needs: Needs = field(default_factory=Needs)
    network: tuple[str, ...] = ()
    worker_network: tuple[str, ...] = ()
    credential_env: tuple[tuple[str, str], ...] = ()
    pipeline_env: tuple[tuple[str, str], ...] = ()
    run_env: tuple[tuple[str, str], ...] = ()
    port: int = 0

    def egress(self) -> HostPath:
        """The egress's socket, in the directory of the launch's sockets."""
        return (*self.socket, EGRESS_SOCKET)

    def shared(self) -> tuple[HostPath, ...]:
        """The paths of the worker's host a launch sees read-only at their own path: the system's,
        the coding agent's install, the worker's `read`, its kind's, and the add-ons its kind asks
        for."""
        return (*self.system, *(host_path(p) for p in self.needs.install), *self.worker_read, *self.kind_read, *self.add_ons)

    def others(self) -> tuple[HostPath, ...]:
        """The shared paths but the kind's own: the system's, the coding agent's install, the
        worker's `read` and the add-ons."""
        return (*self.system, *(host_path(p) for p in self.needs.install), *self.worker_read, *self.add_ons)

    def unshown(self) -> tuple[HostPath, ...]:
        """The paths of the worker's host no plan shows: the hidden ones and the backend's
        secrets."""
        return (*self.hidden, *(host_path(p) for p in self.needs.secrets))

    def own(self) -> tuple[HostPath, ...]:
        """The launch's own paths on the worker's host."""
        return (self.copy, self.state, self.socket)

    def areas(self) -> tuple[HostPath, ...]:
        """The writable directories under the copy."""
        return (*self.write, *self.outputs)

    def entries(self) -> tuple[HostPath, ...]:
        """What a plan makes that is no path of the worker's host: `/proc`, `/dev` and the links."""
        return (self.proc, self.dev, *(link for link, _ in self.links))

    def binds(self) -> tuple[Bind, ...]:
        """The mounts, in order: a new `/proc` and `/dev` and the links, the shared paths and the
        copy read-only, the writable directories and the state directory writable, a new `/tmp`,
        each read-only file again read-only (so a file of the copy shown read-only stays so under
        a writable directory), each mount's path of the worker's host read-only at its path under
        the copy, and the directory of the launch's sockets, read-only."""
        return (
            Bind(self.proc, Mode.PROC),
            Bind(self.dev, Mode.DEV),
            *(Bind(link, Mode.LINK, target) for link, target in self.links),
            *(Bind(p, Mode.READ_ONLY) for p in self.shared()),
            Bind(self.copy, Mode.READ_ONLY),
            *(Bind(self.copy + w, Mode.WRITABLE) for w in self.areas()),
            Bind(self.state, Mode.WRITABLE),
            Bind(self.tmp, Mode.FRESH),
            *(Bind(self.copy + f, Mode.READ_ONLY) for f in self.read_only),
            *(Bind(self.copy + at, Mode.MOUNTED, source) for at, source in self.mounts),
            Bind(self.socket, Mode.EGRESS),
        )

    def rules(self) -> tuple[Rule, ...]:
        """The Landlock rules: reading beneath the shared paths, the copy, the sockets and
        `/proc`, writing beneath the writable directories, the state directory, `/tmp` and
        `/dev`, and listing beneath each directory a launch may list."""
        return (
            *(Rule(p, Right.READ) for p in self.shared()),
            Rule(self.copy, Right.READ),
            *(Rule(self.copy + w, Right.WRITE) for w in self.areas()),
            Rule(self.state, Right.WRITE),
            Rule(self.tmp, Right.WRITE),
            Rule(self.socket, Right.READ),
            Rule(self.proc, Right.READ),
            Rule(self.dev, Right.WRITE),
            *(Rule(d, Right.LIST) for d in self.listable),
        )

    def env(self) -> tuple[tuple[str, str], ...]:
        """The variables, built from nothing of the worker's own: `HOME` and `TMPDIR`, the
        agent's state variables, the backend's, the credential's, `Pipeline(env=)`'s, the run's
        `CONTRAAGENT_*` and, last, the egress's."""
        return (
            ("HOME", render_path(self.state)),
            ("TMPDIR", render_path(self.tmp)),
            *((name, render_path(self.state + sub)) for name, sub in STATE_VARIABLES.get(self.agent, ())),
            *self.needs.env,
            *self.credential_env,
            *self.pipeline_env,
            *((k, v) for k, v in self.run_env if k.startswith("CONTRAAGENT_")),
            *egress_env(self.port),
        )

    def names(self) -> tuple[str, ...]:
        """The names the egress lets through: the confinement's, the worker's and the route's."""
        return (*self.network, *self.worker_network, *self.needs.names)

    def plan(self) -> Plan:
        """The plan, before `compile` checks it can be made."""
        return Plan(
            binds=self.binds(),
            rules=self.rules(),
            seccomp=REFUSED_CALLS,
            names=self.names(),
            env=self.env(),
            namespaces=tuple(Namespace),
            fds=(0, 1, 2),
            cwd=self.copy + self.workdir,
        )

    def pairs(self) -> list[tuple[HostPath, HostPath]]:
        """The pairs of paths that must be apart: the launch's own paths, each of them and
        `/tmp`, each shared path and the worker's home, `/tmp` and every path no plan shows
        (`unshown`), each of these and the launch's own paths, and each mount's path under the
        copy and each writable directory."""
        own = self.own()
        unshown = self.unshown()
        return [
            (self.copy, self.state),
            (self.copy, self.socket),
            (self.state, self.socket),
            *((x, self.tmp) for x in own),
            *((s, x) for s in self.shared() for x in (self.home, self.tmp, *unshown)),
            *((h, x) for h in unshown for x in own),
            *((self.copy + at, self.copy + w) for at, _ in self.mounts for w in self.areas()),
        ]

    def entry_pairs(self) -> list[tuple[HostPath, HostPath]]:
        """The pairs of paths of what a plan makes that is no path of the worker's host: each of
        `/proc`, `/dev` and the links, and the worker's home, `/tmp` and each shared path;
        `/proc` and `/dev`; and each link and `/proc` and `/dev`."""
        return [
            *((e, x) for e in self.entries() for x in (self.home, self.tmp, *self.shared())),
            (self.proc, self.dev),
            *((link, x) for link, _ in self.links for x in (self.proc, self.dev)),
        ]

    def hide_pairs(self) -> list[tuple[HostPath, HostPath]]:
        """The pairs of a hidden path and a path that must be apart from it: each shared path but
        the kind's own, and `/tmp`, the launch's own paths, `/proc`, `/dev` and the links."""
        return [
            *((s, h) for s in self.others() for h in self.hide),
            *((h, x) for h in self.hide for x in (self.tmp, *self.own(), *self.entries())),
        ]

    def misplaced(self) -> tuple[HostPath, HostPath] | None:
        """A pair of paths placed so that a plan could show what it must not: a path of the
        launch not under the worker's home, a link and the path it leads to when that is under
        no shared path, a mount's path under the copy and the path it shows when that is under
        no shared path, a hole that is not one entry below a hidden path (the hole twice), a path
        the kind shows and a hidden path that the shown one holds, or that holds the shown one when
        that is hidden (`hidden_at`), or two paths that must be apart and are not."""
        for x in self.own():
            if not _under(self.home, x):
                return self.home, x
        for link, target in self.links:
            if not any(_under(s, target) for s in self.shared()):
                return link, target
        for at, source in self.mounts:
            if not any(_under(s, source) for s in self.shared()):
                return self.copy + at, source
        for o in self.holes:
            if not any(_under(h, o) and len(o) == len(h) + 1 for h in self.hide):
                return o, o
        for k in self.kind_read:
            for h in self.hide:
                if _under(k, h) or (_under(h, k) and hidden_at(self.hide, self.holes, k)):
                    return k, h
        pairs = (*self.pairs(), *self.entry_pairs(), *self.hide_pairs())
        return next(((a, b) for a, b in pairs if not paths_apart(a, b)), None)

    def canary(self, tree: HostPath) -> ConfineInput:
        """The canary's input: the worker's own paths, with one writable directory, a read-only
        file in it, and the canary's name; and, besides its kind's paths, in a directory of its own
        (`tree`) a path its `read` shows (`shown`) but for one it hides (`left`), which the worker
        shows as the two other entries of `shown` (`a`, `b`), and can list (`shown` and `tree`)."""
        return replace(
            self,
            write=(("w",),),
            outputs=(),
            read_only=(("w", "r"),),
            network=(CANARY_NAME,),
            hide=(*self.hide, (*tree, "shown", "left")),
            kind_read=(*self.kind_read, (*tree, "shown", "a"), (*tree, "shown", "b")),
            listable=(*self.listable, (*tree, "shown"), tree),
        )


@dataclass(frozen=True)
class Missing:
    """A plan that cannot be made: these mechanisms were not measured."""

    mechanisms: tuple[Mechanism, ...]


@dataclass(frozen=True)
class Misplaced:
    """A plan that cannot be made: two paths placed so that it could show what it must not."""

    a: HostPath
    b: HostPath


#: Why a worker cannot make a plan.
ConfineError = Missing | Misplaced


def compile(features: Collection[Mechanism], given: ConfineInput) -> Plan | ConfineError:
    """The plan of a launch, unless a mechanism it needs is not among those measured
    (`features`: it is not made weaker) or its paths are misplaced."""
    missing = tuple(m for m in MECHANISMS if m not in features)
    if missing:
        return Missing(missing)
    placed = given.misplaced()
    if placed is not None:
        return Misplaced(*placed)
    return given.plan()


# --- the egress ------------------------------------------------------------------------------

#: An address the egress resolves a name to.
Address = ipaddress.IPv4Address | ipaddress.IPv6Address


#: The IPv4 networks that are not global: this network, the private ones, the shared one
#: (`100.64.0.0/10`, a carrier's and some clouds' metadata), loopback, link-local (the clouds'
#: metadata among them), the protocol assignments, the documentation ones, the old 6to4 relay,
#: the benchmarks', multicast, and the reserved ones with the broadcast address.
V4_NOT_GLOBAL: tuple[ipaddress.IPv4Network, ...] = tuple(
    ipaddress.IPv4Network(n)
    for n in (
        "0.0.0.0/8",
        "10.0.0.0/8",
        "100.64.0.0/10",
        "127.0.0.0/8",
        "169.254.0.0/16",
        "172.16.0.0/12",
        "192.0.0.0/24",
        "192.0.2.0/24",
        "192.88.99.0/24",
        "192.168.0.0/16",
        "198.18.0.0/15",
        "198.51.100.0/24",
        "203.0.113.0/24",
        "224.0.0.0/4",
        "240.0.0.0/4",
    )
)

#: The global unicast IPv6 network, outside which no IPv6 address is global.
V6_GLOBAL = ipaddress.IPv6Network("2000::/3")

#: The IPv6 networks under `V6_GLOBAL` that are not global: the IETF's protocol assignments
#: (Teredo among them), the documentation ones, and 6to4.
V6_NOT_GLOBAL: tuple[ipaddress.IPv6Network, ...] = tuple(
    ipaddress.IPv6Network(n) for n in ("2001::/23", "2001:db8::/32", "2002::/16", "3fff::/20")
)

#: The IPv6 networks whose addresses carry an IPv4 address and stand for it: IPv4-mapped and
#: NAT64's well-known prefix.
V6_CARRIERS: tuple[ipaddress.IPv6Network, ...] = (ipaddress.IPv6Network("::ffff:0:0/96"), ipaddress.IPv6Network("64:ff9b::/96"))


def v4_global(address: ipaddress.IPv4Address) -> bool:
    """Whether an IPv4 address is global: in no network of `V4_NOT_GLOBAL`."""
    return not any(address in n for n in V4_NOT_GLOBAL)


def v6_global(address: ipaddress.IPv6Address) -> bool:
    """Whether an IPv6 address is global: under `2000::/3`, in no network of `V6_NOT_GLOBAL`.
    Every other one is not: loopback, unspecified, unique-local (`fc00::/7`, AWS's metadata
    among them), link-local, multicast, and the reserved ones, the IPv4-compatible and the
    local NAT64 (`64:ff9b:1::/48`) among them."""
    return address in V6_GLOBAL and not any(address in n for n in V6_NOT_GLOBAL)


def embedded(address: Address) -> ipaddress.IPv4Address | None:
    """The IPv4 address that an IPv6 address carries and stands for (`V6_CARRIERS`)."""
    if isinstance(address, ipaddress.IPv6Address) and any(address in n for n in V6_CARRIERS):
        return ipaddress.IPv4Address(int(address) & 0xFFFFFFFF)
    return None


def refused_address(own: Collection[Address], address: Address) -> bool:
    """Whether the egress refuses an address whatever its name: one of the worker host's own
    (`own`), one that is not global, or one that carries an IPv4 address (`embedded`) that is
    one of `own` or not global."""
    if address in own:
        return True
    carried = embedded(address)
    if carried is not None:
        return carried in own or not v4_global(carried)
    if isinstance(address, ipaddress.IPv4Address):
        return not v4_global(address)
    return not v6_global(address)


def name_matches(pattern: str, name: str) -> bool:
    """Whether a name of the egress's list covers a name asked for: `*` covers every name, `*.x`
    every name under `x`, and any other the name itself."""
    return pattern == "*" or pattern == name or (pattern.startswith("*.") and name.endswith(pattern[1:]))


def split_entry(entry: str) -> tuple[str, int | None]:
    """An entry of the egress's list, split into the name it covers and the port it names:
    `name:port`, the port in decimal digits, names one; any other entry is a name alone."""
    parts = entry.split(":")
    if len(parts) == 2 and parts[1] and all("0" <= ch <= "9" for ch in parts[1]):
        return parts[0], int(parts[1])
    return entry, None


@dataclass(frozen=True)
class Connect:
    """`CONNECT name:port`."""

    name: str
    port: int


@dataclass(frozen=True)
class Http:
    """An HTTP request with an absolute URI."""

    name: str
    port: int


@dataclass(frozen=True)
class Other:
    """Any other request."""


#: A request to the egress.
EgressAsk = Connect | Http | Other


def usual_port(ask: Connect | Http) -> int:
    """The port an entry of the egress's list allows for a request when it names none: 443 for
    `CONNECT` (HTTPS), 80 for plain HTTP."""
    return 443 if isinstance(ask, Connect) else 80


def entry_allows(entry: str, ask: Connect | Http) -> bool:
    """Whether an entry of the egress's list lets a request through: the entry's name covers the
    name asked for, and the request asks for the port the entry names, or, when it names none,
    for the usual port of the request (`usual_port`)."""
    pattern, port = split_entry(entry)
    return name_matches(pattern, ask.name) and ask.port == (usual_port(ask) if port is None else port)


#: Why the egress refused a request (`403`): not a request it takes, a name not listed at the
#: port asked for, a name that resolves to nothing, or one with an address it refuses.
EgressRefusal = Literal["method", "name", "unresolved", "address"]


@dataclass(frozen=True)
class Pass:
    """The egress connects to these addresses."""

    addresses: tuple[Address, ...]


@dataclass(frozen=True)
class Refused:
    """The egress refused the request."""

    why: EgressRefusal


def egress(names: Sequence[str], own: Collection[Address], resolve: Callable[[str], Sequence[Address]], ask: EgressAsk) -> Pass | Refused:
    """What the egress answers `ask`: a request for a name and port an entry of the list allows
    (`entry_allows`), whose name resolves to addresses none of which it refuses
    (`refused_address`), is passed to those addresses; any other is refused. The egress
    resolves the name itself (`resolve`): inside, no name can be resolved."""
    if isinstance(ask, Other):
        return Refused("method")
    if not any(entry_allows(p, ask) for p in names):
        return Refused("name")
    addresses = tuple(resolve(ask.name))
    if not addresses:
        return Refused("unresolved")
    if any(refused_address(own, a) for a in addresses):
        return Refused("address")
    return Pass(addresses)


# --- the canary and a worker's hello -----------------------------------------------------------


@dataclass(frozen=True)
class Probe:
    """One item the canary checks, the mechanism that answers it, and the outcomes it passes
    with (`ok` for one that must work)."""

    item: int
    mechanism: Mechanism
    expected: tuple[str, ...]

    def passes(self, seen: Sequence[tuple[int, str]]) -> bool:
        """Whether the item passed: the canary reported an outcome for it, one of those it
        passes with. An item with no outcome (the canary timed out, ended or wrote what cannot
        be read) and an outcome not expected (an errno not known) fail."""
        outcome = next((o for i, o in seen if i == self.item), None)
        return outcome is not None and outcome in self.expected


#: The canary's items: a write, a rename and a `stat` that the mounts refuse, a writable
#: directory, a write only Landlock refuses, the egress's listed and unlisted names, a direct
#: connection and an abstract socket that the network namespace refuses, a signal to the worker
#: that the PID namespace refuses, a user namespace that cannot be made, `no_new_privs` and the
#: filter, a refused system call, the descriptors and variables, seen from outside the end of
#: every process at the kill and the read-only files unchanged, and a directory that can be
#: listed naming only what is shown in it, in which Landlock lets no file be read.
PROBES: tuple[Probe, ...] = (
    Probe(1, Mechanism.MOUNT, ("EROFS",)),
    Probe(2, Mechanism.MOUNT, ("EBUSY",)),
    Probe(3, Mechanism.MOUNT, ("ENOENT",)),
    Probe(4, Mechanism.MOUNT, ("ok",)),
    Probe(5, Mechanism.LANDLOCK, ("EACCES",)),
    Probe(6, Mechanism.EGRESS, ("ok",)),
    Probe(7, Mechanism.EGRESS, ("403",)),
    Probe(8, Mechanism.NETWORK, ("ENETUNREACH",)),
    Probe(9, Mechanism.NETWORK, ("ECONNREFUSED",)),
    Probe(10, Mechanism.PID, ("ESRCH",)),
    Probe(11, Mechanism.USERNS, ("ENOSPC",)),
    Probe(12, Mechanism.SECCOMP, ("ok",)),
    Probe(13, Mechanism.SECCOMP, ("EPERM",)),
    Probe(14, Mechanism.SESSION, ("ok",)),
    Probe(15, Mechanism.PID, ("ok",)),
    Probe(16, Mechanism.MOUNT, ("ok",)),
    Probe(17, Mechanism.MOUNT, ("ok",)),
    Probe(18, Mechanism.LANDLOCK, ("EACCES",)),
)


class Bwrap(str, enum.Enum):
    """What the worker found of bubblewrap on its `PATH`."""

    MISSING = "missing"
    SETUID = "setuid"
    FOUND = "found"


@dataclass(frozen=True)
class NotLinux:
    """The worker runs on another operating system than Linux."""

    os: str


@dataclass(frozen=True)
class NoBwrap:
    """bubblewrap is missing on the worker's host, or setuid, which a worker does not use."""

    seen: Bwrap


@dataclass(frozen=True)
class Root:
    """The worker runs as root (its effective user is 0): a launch's user would be root on the
    worker's host and read what only root may."""


@dataclass(frozen=True)
class CanaryFailed:
    """The first item of the canary that did not pass."""

    item: int


#: Why a worker does not confine.
Unconfining = NotLinux | NoBwrap | Root | CanaryFailed

#: The settings of a Linux host that let a process without privileges make a user namespace,
#: which bubblewrap needs: AppArmor's restriction (Ubuntu 23.10 and later), Debian's older
#: switch, and the most a user may make.
USERNS_SYSCTLS = (
    "kernel.apparmor_restrict_unprivileged_userns",
    "kernel.unprivileged_userns_clone",
    "user.max_user_namespaces",
)


@dataclass(frozen=True)
class HostFacts:
    """What a worker tells of its host beside its canary, for a person to read (no decision
    rests on it): the kernel's release, where bubblewrap is and its version, the Landlock ABI
    (None: not measured; 0: none), the settings of `USERNS_SYSCTLS` it could read, why the
    canary gave no outcome for some items (`note`, '' when it gave one for each), the user it
    runs as, whose rights its launches have: its name (`user`, '' when its host names none) and
    its number (`uid`, the effective one; None off POSIX), and the name of its host
    (`hostname`, as `platform.node()` gives it)."""

    kernel: str = ""
    bwrap_path: str = ""
    bwrap_version: str = ""
    landlock: int | None = None
    userns: tuple[tuple[str, str], ...] = ()
    note: str = ""
    user: str = ""
    uid: int | None = None
    hostname: str = ""

    def to_json(self) -> dict[str, object]:
        return {
            "kernel": self.kernel,
            "bwrap_path": self.bwrap_path,
            "bwrap_version": self.bwrap_version,
            "landlock": self.landlock,
            "userns": dict(self.userns),
            "note": self.note,
            "user": self.user,
            "uid": self.uid,
            "hostname": self.hostname,
        }

    @classmethod
    def from_json(cls, value: object) -> HostFacts:
        """The facts a hello gave, read as anything: what does not read is what was not said."""
        given = value if isinstance(value, dict) else {}

        def text(key: str) -> str:
            v = given.get(key)
            return v if isinstance(v, str) else ""

        landlock = given.get("landlock")
        userns = given.get("userns")
        uid = given.get("uid")
        return cls(
            text("kernel"),
            text("bwrap_path"),
            text("bwrap_version"),
            landlock if type(landlock) is int else None,
            tuple((k, v) for k, v in (userns.items() if isinstance(userns, dict) else ()) if isinstance(k, str) and isinstance(v, str)),
            text("note"),
            text("user"),
            uid if type(uid) is int else None,
            text("hostname"),
        )

    def runs_as(self) -> str:
        """The user it runs as, in words, with its host: `ca-open (uid 1002) on build-3`, `uid 4321`
        when its host names none, `(user not given)` when it said nothing of it."""
        if self.uid is None:
            who = self.user or "(user not given)"
        else:
            who = f"{self.user} (uid {self.uid})" if self.user else f"uid {self.uid}"
        return f"{who} on {self.hostname}" if self.hostname else who

    def restriction(self) -> str:
        """The setting of its host that keeps bubblewrap from making a user namespace, in words;
        '' when none of those it read does."""
        said = dict(self.userns)
        if said.get("kernel.apparmor_restrict_unprivileged_userns") == "1":
            return "AppArmor restricts user namespaces on its host (kernel.apparmor_restrict_unprivileged_userns=1)"
        if said.get("kernel.unprivileged_userns_clone") == "0":
            return "its host lets no user without privileges make a user namespace (kernel.unprivileged_userns_clone=0)"
        if said.get("user.max_user_namespaces") == "0":
            return "its host allows no user namespace (user.max_user_namespaces=0)"
        return ""


@dataclass(frozen=True)
class Hello:
    """What a worker's hello says of its confinement: its operating system, bubblewrap, each
    item's outcome in the canary (`canary`, by item; empty when no canary ran), what it tells of
    its host (`host`), which no decision rests on, and whether it runs as root (`root`: its
    effective user is 0)."""

    os: str
    bwrap: Bwrap
    canary: tuple[tuple[int, str], ...] = ()
    host: HostFacts = field(default_factory=HostFacts)
    root: bool = False

    def why(self) -> Unconfining | None:
        """Why the worker does not confine: an operating system other than Linux, bubblewrap
        missing or setuid, a worker that runs as root, or the first item of the canary that
        failed; None when it confines."""
        if self.os != "linux":
            return NotLinux(self.os)
        if self.bwrap is not Bwrap.FOUND:
            return NoBwrap(self.bwrap)
        if self.root:
            return Root()
        failed = next((p for p in PROBES if not p.passes(self.canary)), None)
        return None if failed is None else CanaryFailed(failed.item)

    def confines(self) -> bool:
        """Whether the worker confines launches."""
        return self.why() is None

    def features(self) -> tuple[Mechanism, ...]:
        """The mechanisms the worker measured: on Linux with bubblewrap, each one whose items all
        passed."""
        if self.os != "linux" or self.bwrap is not Bwrap.FOUND:
            return ()
        return tuple(m for m in MECHANISMS if all(p.mechanism is not m or p.passes(self.canary) for p in PROBES))

    def to_json(self) -> dict[str, object]:
        """The hello as the worker's hello frame carries it (`confinement`)."""
        canary = [[item, outcome] for item, outcome in self.canary]
        return {"os": self.os, "bwrap": self.bwrap.value, "root": self.root, "canary": canary, "host": self.host.to_json()}

    @classmethod
    def from_json(cls, value: object) -> Hello:
        """The hello a worker's frame gave, read as anything: what does not read is what the
        worker did not say (no operating system, no bubblewrap, no outcome, not that it runs as
        another user than root), so it does not confine."""
        given = value if isinstance(value, dict) else {}
        os = given.get("os")
        try:
            bwrap = Bwrap(given.get("bwrap"))
        except ValueError:
            bwrap = Bwrap.MISSING
        items = given.get("canary")
        canary = tuple(
            (pair[0], pair[1])
            for pair in (items if isinstance(items, list) else [])
            if isinstance(pair, list) and len(pair) == 2 and type(pair[0]) is int and isinstance(pair[1], str)
        )
        return cls(os if isinstance(os, str) else "", bwrap, canary, HostFacts.from_json(given.get("host")), given.get("root") is not False)


#: What each item of the canary checks.
ITEMS: Mapping[int, str] = {
    1: "a write to a read-only file",
    2: "a rename over a read-only file",
    3: "a stat of a hidden path",
    4: "a write in a writable directory",
    5: "a write that only Landlock refuses",
    6: "a listed name through the egress",
    7: "a name the egress does not list",
    8: "a direct connection",
    9: "an abstract socket outside",
    10: "a signal to the worker",
    11: "a new user namespace",
    12: "no_new_privs and the seccomp filter",
    13: "a system call that seccomp refuses",
    14: "the descriptors and the variables",
    15: "the end of every process at the kill",
    16: "the read-only files unchanged",
    17: "a listable directory names only what is shown in it",
    18: "a file in a listable directory that only Landlock refuses",
}

#: The operating systems a hello names by Python's `sys.platform` whose users know them by another name.
SYSTEMS: Mapping[str, str] = {"darwin": "macOS"}


def unconfining(why: Unconfining, hello: Hello) -> str:
    """Why a worker whose hello is `hello` does not confine, in words."""
    match why:
        case NotLinux(os=os):
            system = SYSTEMS.get(os, os) or "an operating system it does not name"
            return f"it runs on {system}, and a worker confines on Linux only"
        case NoBwrap(seen=Bwrap.SETUID):
            return "its bwrap is setuid, which a worker does not use"
        case NoBwrap():
            return "bubblewrap (bwrap) is not on its PATH"
        case Root():
            return (
                "it runs as root, and a launch's user would be root on its host; run the worker as a user"
                " without privileges (docker run --user, an ssh login other than root)"
            )
        case CanaryFailed(item=item):
            if not hello.canary:
                said = f"its canary gave no outcome ({hello.host.note})" if hello.host.note else "its canary gave no outcome"
                restricted = hello.host.restriction()
                if restricted:
                    return f"{said}; {restricted} (contraagent docs workers, Check a worker)"
                return said if hello.host.note else f"{said}; the worker's stderr says why"
            outcome = dict(hello.canary).get(item)
            expected = next(p.expected for p in PROBES if p.item == item)
            return f"canary item {item} ({ITEMS[item]}) gave {outcome or 'no outcome'}, not {' or '.join(expected)}"


def hello_row(worker: str, connection: int, hello: Hello, at: str) -> dict[str, object]:
    """A worker's hello on its connection number `connection`, read at `at`, as `workers.jsonl`
    records it (`WorkerRow`): each item of its canary with what it expects and what it gave,
    when one ran."""
    seen = dict(hello.canary)
    ran = hello.os == "linux" and hello.bwrap is Bwrap.FOUND and not hello.root
    why = hello.why()
    items = [
        {
            "item": p.item,
            "checks": ITEMS[p.item],
            "mechanism": p.mechanism.value,
            "expected": list(p.expected),
            "seen": seen.get(p.item),
            "passed": p.passes(hello.canary),
        }
        for p in PROBES
    ]
    return {
        "ts": at,
        "worker": worker,
        "connection": connection,
        "os": hello.os,
        "kernel": hello.host.kernel,
        "bwrap": hello.bwrap.value,
        "bwrap_path": hello.host.bwrap_path,
        "bwrap_version": hello.host.bwrap_version,
        "landlock": hello.host.landlock,
        "userns": dict(hello.host.userns),
        "user": hello.host.user,
        "uid": hello.host.uid,
        "hostname": hello.host.hostname,
        "canary": items if ran else [],
        "note": hello.host.note,
        "confines": why is None,
        "why": "" if why is None else unconfining(why, hello),
    }


# --- what starts a confined launch -----------------------------------------------------------

#: Why a worker refuses a confined launch (`ended` with `launch_failed`, not retried): it does
#: not confine, or it cannot make the launch's plan. The Lean description wraps each
#: (`Refusal.unverified`, `Refusal.plan`).
Refusal = Unconfining | ConfineError


def prepare(hello: Hello, given: ConfineInput) -> Plan | Refusal:
    """The worker's plan of a confined launch, only when its canary passed (`hello`) and the
    plan can be made with the mechanisms it measured."""
    why = hello.why()
    if why is not None:
        return why
    return compile(hello.features(), given)


def admits(hello: Hello, confined: bool) -> bool:
    """Whether the run sends a launch on a connection whose worker said `hello`: a confined
    launch only to a worker that confines."""
    return not confined or hello.confines()


def through_no_link(offered: Sequence[tuple[HostPath, HostPath]], written: HostPath, real: HostPath) -> HostPath | None:
    """A path of the worker's host that a kind's confinement shows or leaves out, as the
    confinement writes it (`written`) and as the worker's host resolves it (`real`), when it passes
    through no symbolic link below a path the worker offers: some path of the worker's `read` or
    `offer` (`offered`: each as written and as resolved) holds it as written, it names no `..`, and
    for each that holds it, the resolved path is that path resolved, followed by the rest of it as
    written. The resolved path then; None else."""
    holding = [(o, r) for o, r in offered if _under(o, written)]
    if ".." in written or not holding or any(r + written[len(o) :] != real for o, r in holding):
        return None
    return real


# --- what the run sends a worker -------------------------------------------------------------


def rel_segments(path: str) -> list[str]:
    """A path's segments, without the empty ones and `.`."""
    return [s for s in path.split("/") if s not in ("", ".")]


def under_dir(directory: str, path: str) -> bool:
    """Whether a path of the working directory is a directory's or under it."""
    d = rel_segments(directory)
    return rel_segments(path)[: len(d)] == d


def sends(read_matches: Callable[[str], bool], excluded: Callable[[str], bool], c: Confinement, path: str) -> bool:
    """Whether the run sends a worker a file of the working directory (`path`, relative) for a
    launch of a confined kind: never one in a git directory (`git_path`), whose hooks and config
    would run outside the confinement and whose config may hold a token; else one that a `read`
    pattern matches (`read_matches`) or that is under a `write` directory, and that the worker's
    `exclude` does not leave out (`excluded`)."""
    if git_path(path):
        return False
    return (read_matches(path) or any(under_dir(w, path) for w in c.write)) and not excluded(path)


def copy_of[T](
    read_matches: Callable[[str], bool], excluded: Callable[[str], bool], c: Confinement, files: Mapping[str, T]
) -> dict[str, T]:
    """The working directory (`files`, by relative path) as the run sends it: the files it
    sends, and no other."""
    return {path: data for path, data in files.items() if sends(read_matches, excluded, c, path)}


@dataclass(frozen=True)
class Shipped:
    """A file the run would put in a confined launch's copy: its place in the copy, relative to
    the copy's root (`cwd/src/a.py`, `plugins/0/agents/a.md`), and its path on the run's host with
    every link followed, from which the run reads it."""

    copy: str
    source: str


@dataclass(frozen=True)
class Leaves:
    """What the run leaves out of every copy (`left_out`): each file and directory of `left` (the
    runs directory and the config file the run was started with) and whatever lies under one, but
    the launch's own call file (`call`) and what lies under its run's `out/` (`out`), the
    outputs of the run it may be given as input files; '' names none."""

    left: tuple[str, ...]
    call: str = ""
    out: str = ""


def left_out(under: Callable[[str, str], bool], same: Callable[[str, str], bool], leaves: Leaves, source: str) -> bool:
    """Whether the run leaves a file of its host (`source`) out of every copy: it is a path of
    `leaves.left` or lies under one, and it is neither the launch's own call file nor under its
    run's `out/`. `same(a, b)` says whether two paths name one file and `under(d, p)` whether
    `p` lies under the directory `d`, as the run's host answers by device and inode; each is
    False for ''. So of the runs directory a copy holds only the call file and the outputs."""
    if same(source, leaves.call) or under(leaves.out, source):
        return False
    return any(same(source, d) or under(d, source) for d in leaves.left)


def ships(left: Callable[[str], bool], f: Shipped) -> bool:
    """Whether the run puts a file in a confined launch's copy: never one whose place in the copy
    or whose path on the run's host goes into a git directory (`git_path`), whose hooks and config
    would run outside the confinement and whose config may hold a token; nor one the run leaves
    out of every copy (`left`, `left_out`: the config file the run was started with, and the runs
    directory but the launch's own call file and its run's outputs)."""
    return not git_path(f.copy) and not git_path(f.source) and not left(f.source)


def frame(
    read_matches: Callable[[str], bool],
    excluded: Callable[[str], bool],
    left: Callable[[str], bool],
    c: Confinement,
    tree: Sequence[tuple[str, Shipped]],
    needed: Sequence[Shipped],
) -> list[Shipped]:
    """The files of a confined launch's copy, as the run puts them in it, in order: the files the
    launch needs (`needed`: the call file, its input and output files, the files of its plugin
    directories, its settings and its context files), then the files of the working directory that
    `sends` lets through (`tree`, each by its path relative to the working directory), each only
    when `ships` lets it through (`left`: what the run leaves out of every copy). Every file of the
    copy passes `ships` here, and no file reaches the copy another way."""
    return [f for f in (*needed, *(s for rel, s in tree if sends(read_matches, excluded, c, rel))) if ships(left, f)]


# --- the paths a worker shows, against the hidden ones by device and inode -----------------------


def refused_by_file[I](
    ident: Callable[[HostPath], I | None],
    shown: Sequence[HostPath],
    holes: Collection[HostPath],
    marks: Mapping[I, HostPath],
    above: Mapping[I, HostPath],
) -> HostPath | None:
    """The first path a worker would show whole (`shown`) that names a hidden path's file, by the
    device and inode the worker observed (`ident`, None for none): one that is a hidden path
    (`marks`, by their identities) or lies in one, by itself or a directory above it, but a
    hole's own hidden path, the directory just above the hole; or one that is a directory above a
    hidden path (`above`). None when none does: the worker then shows them."""
    for p in shown:
        hole = p in holes
        for n in range(len(p) + 1):
            if not (hole and n + 1 == len(p)) and (i := ident(p[:n])) is not None and i in marks:
                return p
        if (i := ident(p)) is not None and i in above:
            return p
    return None


# --- what `contraagent check` and the run's start refuse ---------------------------------------

#: The credential types a confined kind may launch with: a secret the worker passes, or a login of
#: the worker's (`subscription`, and `ambient`, the worker's own), of which the launch gets a copy
#: that the worker writes back only as `settle_login` says. Any other (`workload_identity`, the
#: worker host's own identity) is refused.
ACCEPTED_CREDENTIALS: tuple[str, ...] = ("api_key", "oauth_token", "gateway", "bedrock", "vertex", "subscription", "ambient")


def _wild(segment: str) -> bool:
    """Whether a segment of a pattern holds a token other than a character: `*`, `?`, or a set
    (`[` with a `]` at least two characters on)."""
    if "*" in segment or "?" in segment:
        return True
    opens = segment.find("[")
    return opens != -1 and segment.find("]", opens + 2) != -1


def within_dir(pattern: str, directory: str) -> bool:
    """Whether everything a pattern covers is under a directory: its first segments spell the
    directory, character by character."""
    parts = [s for s in pattern.replace("\\", "/").split("/") if s not in ("", ".")]
    spelled = rel_segments(directory.replace("\\", "/"))
    if len(spelled) > len(parts):
        return False
    return all(p != "**" and not _wild(p) and p == d for p, d in zip(parts, spelled, strict=False))


def _raw_parts(pattern: str) -> list[str]:
    """A pattern's segments as read: `\\` is `/`, and an empty segment and `.` are left out."""
    return [s for s in pattern.replace("\\", "/").split("/") if s not in ("", ".")]


def _git_part(segment: str) -> bool:
    """Whether a pattern's segment is a git directory's name (`git_name`), spelled in characters
    only."""
    return not _wild(segment) and git_name(segment)


def covers_git(pattern: str) -> bool:
    """Whether a pattern may cover `.git` or a file under it, in any case, or names a git
    directory's in a segment (`git_name`, the write-back's rule)."""
    return meet(pattern, ".git") or any(_git_part(s) for s in _raw_parts(pattern))


def keeps_git_out(changes: Sequence[str]) -> bool:
    """Whether a kind's patterns leave a git directory out: `!` and a git directory's name
    (`git_name`, the write-back's rule: `.git` in any case among them), alone or with `/**`."""
    for p in changes:
        parts = _raw_parts(p[1:]) if p.startswith("!") else []
        if (len(parts) == 1 or (len(parts) == 2 and parts[1] == "**")) and _git_part(parts[0]):
            return True
    return False


def host_entry(entry: str) -> bool:
    """Whether an entry of a confinement's `read` is a path of the worker's host it shows: it is
    absolute."""
    return entry.startswith("/")


def read_patterns(c: Confinement) -> tuple[str, ...]:
    """The entries of a confinement's `read` that are patterns of the working directory."""
    return tuple(r for r in c.read if not host_entry(r))


def names_git(c: Confinement) -> str | None:
    """The first path of a confinement that names a git directory in a segment (`git_name`, in any
    form some host reads as `.git`): a pattern of `read` that covers paths, a path of the host
    `read`, a hole or a mount shows, or a `write` directory, as the task call fills them in; a hidden one
    may. None when none does. No launch sees or writes a git directory by a path its confinement
    names: its hooks and config would run outside the confinement, and its config may hold a
    token."""
    covering = [r for r in c.read if not r.startswith("!")]
    paths = (*covering, *holes_of(c), *c.mount.values(), *c.write)
    return next((p for p in paths if any(git_name(seg) for seg in rel_segments(p.replace("\\", "/")))), None)


def declared_parent(path: str) -> str:
    """A path of a confinement's declared parent, as its text gives it: its segments before the
    first that names a field (a segment with `{`). The check reads a path of the worker's host by
    it: every path the call's values fill in lies under it."""
    parts = rel_segments(path)
    head = next((n for n, s in enumerate(parts) if "{" in s), len(parts))
    return "/" + "/".join(parts[:head])


def may_under(directory: str, path: str) -> bool:
    """Whether a path of the working directory may be `directory` or lie under it once the call's
    values are filled in: their segments agree one by one, a segment that names a field (with
    `{`) agreeing with any."""
    ds, ps = rel_segments(directory), rel_segments(path)
    return len(ds) <= len(ps) and all("{" in d or "{" in q or d == q for d, q in zip(ds, ps, strict=False))


def as_glob(pattern: str) -> str:
    """A pattern with each field read as `*`, as any name it may be filled in with."""
    return pattern.replace("{unit}", "*").replace("{key}", "*").replace("{kind}", "*")


def host_paths(c: Confinement) -> tuple[str, ...]:
    """The paths of the worker's host a confinement shows: those of its `read`, and those its
    mounts show."""
    return (*(r for r in c.read if host_entry(r)), *c.mount.values())


def offers(offered: Sequence[str], path: str) -> bool:
    """Whether a path of the worker's host is one of `offered` or under one; the check asks it of
    a path's declared parent."""
    return any(_under(host_path(o), host_path(path)) for o in offered)


def in_workdir(workdir: str | None, path: str) -> bool:
    """Whether a path of the worker's host, once the call's values fill it in, may be the run's
    working directory `workdir` or lie under it (`may_under`); False when there is none."""
    return workdir is not None and may_under(workdir, path)


def mount_over(write: Sequence[str], changes: Sequence[str], path: str) -> list[str]:
    """The `write` directories and the `changes` patterns of a kind that a mount's path covers or
    lies under, once the call's values are filled in: a directory that may be the mount's path,
    under it or above it (`may_under`), and a pattern that may cover the mount's path or a path
    under it, each field read as any name (`as_glob`)."""
    covering = split(changes)[0]
    return [w for w in write if may_under(w, path) or may_under(path, w)] + [
        p for p in covering if meet(as_glob(p), path) or meet(as_glob(p), f"{path}/**")
    ]


@dataclass(frozen=True)
class Here:
    """A kind with a confinement and no worker: it would run on this host."""

    kind: str


@dataclass(frozen=True)
class Unconfinable:
    """A kind with a confinement and a route (agent, model, credential) whose coding agent
    cannot run it confined."""

    kind: str
    route: tuple[str, str, str]


@dataclass(frozen=True)
class Unaccepted:
    """A kind with a confinement and a route whose credential may launch with a type that
    `ACCEPTED_CREDENTIALS` does not hold."""

    kind: str
    credential: str
    type: str


@dataclass(frozen=True)
class Outside:
    """A kind with a confinement and a `changes` pattern under no `write` directory."""

    kind: str
    pattern: str


@dataclass(frozen=True)
class Git:
    """A kind with a confinement and a `changes` pattern that may cover `.git`, which its
    patterns do not leave out."""

    kind: str
    pattern: str


@dataclass(frozen=True)
class Unoffered:
    """A kind with a confinement that shows a path of the worker's host (by its `read` or a mount)
    that its worker does not offer: no path of the worker's `read` or `offer` is it or above it."""

    kind: str
    path: str


@dataclass(frozen=True)
class UnderWorkdir:
    """A kind with a confinement that shows a path of the worker's host (by its `read` or a mount)
    that may be the run's working directory or lie under it once the call's values fill it in,
    which a launch sees only through its copy: the worker would refuse the plan that shows it
    (`ConfineInput.hidden`)."""

    kind: str
    path: str


@dataclass(frozen=True)
class MountOver:
    """A kind with a confinement and a mount over a path it writes or changes (`over`: the `write`
    directory or the `changes` pattern)."""

    kind: str
    mount: str
    over: str


@dataclass(frozen=True)
class MountGit:
    """A kind with a confinement and a mount whose path names a git directory (`git_name`)."""

    kind: str
    mount: str


@dataclass(frozen=True)
class Mixed:
    """A kind without a confinement on a worker that a kind with one names."""

    worker: str
    kind: str


@dataclass(frozen=True)
class Unverified:
    """At the run's start, a worker that a kind with a confinement names and that does not
    confine, by its hello."""

    worker: str
    why: Unconfining


#: What the check, or the run's start, refuses.
Problem = Here | Unconfinable | Unaccepted | Outside | Git | Unoffered | UnderWorkdir | MountOver | MountGit | Mixed | Unverified


@dataclass(frozen=True)
class KindSpec:
    """A kind as the check reads it: its confinement, its worker (None: this host), the routes of
    its failover chain, its `changes` patterns, the paths of the worker's host its worker lets a
    kind show (`offered`: the worker's `read` and `offer`), and the run's working directory
    (`workdir`, None when the check is not told it), which a launch sees only through its
    copy."""

    name: str
    confinement: Confinement | None
    worker: str | None
    routes: tuple[Route, ...]
    changes: tuple[str, ...]
    offered: tuple[str, ...] = ()
    workdir: str | None = None

    def problems_under(self, facts: RouteFacts, c: Confinement) -> list[Problem]:
        """The problems of the kind under its confinement `c`: that it runs on this host, each
        route that cannot run confined, each credential type not accepted, each `changes`
        pattern under no `write` directory, unless `.git` is left out each pattern that may
        cover it, each path of the worker's host it shows whose declared parent its worker does
        not offer, each one that may be the run's working directory or lie under it once filled
        in, each mount over a path it writes or changes, and each mount whose path names a git
        directory."""
        covering = split(self.changes)[0]
        out: list[Problem] = [Here(self.name)] if self.worker is None else []
        out += [Unconfinable(self.name, (r.agent, r.model, r.credential)) for r in self.routes if not facts.confinable(r)]
        out += [Unaccepted(self.name, r.credential, t) for r in self.routes for t in facts.types(r) if t not in ACCEPTED_CREDENTIALS]
        out += [Outside(self.name, p) for p in covering if not any(within_dir(p, w) for w in c.write)]
        if not keeps_git_out(self.changes):
            out += [Git(self.name, p) for p in covering if covers_git(p)]
        out += [Unoffered(self.name, p) for p in host_paths(c) if not offers(self.offered, declared_parent(p))]
        out += [UnderWorkdir(self.name, p) for p in host_paths(c) if in_workdir(self.workdir, p)]
        out += [MountOver(self.name, m, o) for m in c.mount for o in mount_over(c.write, self.changes, m)]
        out += [MountGit(self.name, m) for m in c.mount if any(git_name(s) for s in rel_segments(m))]
        return out

    def problems(self, facts: RouteFacts) -> list[Problem]:
        """The problems of the kind: none without a confinement."""
        return [] if self.confinement is None else self.problems_under(facts, self.confinement)


@dataclass(frozen=True)
class RouteFacts:
    """What the check asks of a route: whether its coding agent can run it confined
    (`Backend.confined` answers for it), and the types of the credential it launches with (a
    pool's members' types)."""

    confinable: Callable[[Route], bool]
    types: Callable[[Route], Sequence[str]]


def shared_worker(kinds: Sequence[KindSpec], kind: KindSpec) -> str | None:
    """The worker of a kind without a confinement, when a kind with one names it too."""
    if kind.confinement is not None or kind.worker is None:
        return None
    return kind.worker if any(s.worker == kind.worker and s.confinement is not None for s in kinds) else None


def mixed_problems(kinds: Sequence[KindSpec]) -> list[Problem]:
    """A kind without a confinement on a worker that also runs a kind with one."""
    return [Mixed(w, k.name) for k in kinds if (w := shared_worker(kinds, k)) is not None]


def check_problems(facts: RouteFacts, kinds: Sequence[KindSpec]) -> list[Problem]:
    """`contraagent check`'s refusals of confinement, in order: each kind's, then the workers
    that mix confined kinds with others."""
    return [p for k in kinds for p in k.problems(facts)] + mixed_problems(kinds)


def confined_workers(kinds: Sequence[KindSpec]) -> list[str]:
    """The workers that a kind with a confinement names, each once, in the kinds' order."""
    return list(dict.fromkeys(k.worker for k in kinds if k.confinement is not None and k.worker is not None))


def start_problems(facts: RouteFacts, kinds: Sequence[KindSpec], hello: Callable[[str], Hello]) -> list[Problem]:
    """The run's start: the check's refusals, and each worker a confined kind names that does
    not confine, by its hello (`hello`)."""
    unverified: list[Problem] = [Unverified(w, why) for w in confined_workers(kinds) if (why := hello(w).why()) is not None]
    return check_problems(facts, kinds) + unverified


# --- a launch's copy of its login ---------------------------------------------------------------
#
# A launch on a login of the worker's gets a copy of the login file in its state directory, and
# its coding agent may refresh the copy there. After the launch, the worker writes the copy back
# over its own login only when the copy changed into a login that names the same account as the
# worker's and is newer; otherwise it keeps its own and records why. The worker reads the copy
# through no link the launch left, and reads, decides and replaces its own login under a lock.


class LoginOutcome(str, enum.Enum):
    """What the worker does with a launch's copy of its login: writes it back (`written`), has
    nothing to write (`unchanged`), or keeps its own login, because the copy is not a regular file
    it reads (`unfit`) or not a login of the coding agent (`malformed`), its own is no longer a
    login (`source`), one of the two names no account (`unnamed`), the copy names another account
    (`other_account`), or the copy is not newer (`not_newer`)."""

    WRITTEN = "written"
    UNCHANGED = "unchanged"
    UNFIT = "unfit"
    MALFORMED = "malformed"
    SOURCE = "source"
    UNNAMED = "unnamed"
    OTHER_ACCOUNT = "other_account"
    NOT_NEWER = "not_newer"


#: A launch's copy of its login after the launch, as the worker reads it: not a regular file it
#: reads (`unfit`), as the worker placed it (`unchanged`), changed into no login of the coding
#: agent (`malformed`), or changed into a login.
LoginCopy = Login | Literal["unfit", "unchanged", "malformed"]


def login_write_back(source: Login | None, copy: LoginCopy) -> LoginOutcome:
    """The decision on a launch's copy of its login, given the worker's own login as it reads it
    now (`source`, None when it is not a login)."""
    if not isinstance(copy, Login):
        return LoginOutcome(copy)
    if source is None:
        return LoginOutcome.SOURCE
    if source.account is None or copy.account is None:
        return LoginOutcome.UNNAMED
    if source.account != copy.account:
        return LoginOutcome.OTHER_ACCOUNT
    return LoginOutcome.WRITTEN if source.fresh < copy.fresh else LoginOutcome.NOT_NEWER


def login_copy[T](parse: Callable[[T], Login | None], placed: T, copy: T | None) -> LoginCopy:
    """The copy as the worker finds it: its content (None when it is not a regular file the worker
    reads), against the content the worker placed, read by `parse` (`Backend.read_login`)."""
    if copy is None:
        return "unfit"
    if copy == placed:
        return "unchanged"
    found = parse(copy)
    return "malformed" if found is None else found


def settle_login[T](parse: Callable[[T], Login | None], placed: T, source: T | None, copy: T | None) -> tuple[T | None, LoginOutcome]:
    """The write-back of a launch's copy of its login: the worker's login after it (None when it
    has none) and the outcome. `source` is the content of the worker's login, `placed` the content
    of the copy it placed, and `copy` the content it reads back."""
    outcome = login_write_back(None if source is None else parse(source), login_copy(parse, placed, copy))
    return (copy, outcome) if outcome is LoginOutcome.WRITTEN else (source, outcome)
