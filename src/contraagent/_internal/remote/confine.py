"""A kind's confinement (`Confinement`): what the run sends a worker for a confined launch
(`sends`), the plan a worker builds for one (`compile`), what its egress answers a request
(`egress`), the verdict of its canary (`Hello.why`), when the worker refuses a confined launch
(`prepare`) and when the run does (`admits`), and what `contraagent check` and the run's start
refuse (`check_problems`, `start_problems`). `lean/Contraagent/Remote/Confine.lean` describes
each, under the same names.

Each function decides and does nothing else: a plan lists the mounts, the Landlock rules, the
system calls seccomp refuses, the names the egress lets through, the variables, the namespaces
and the descriptors of a launch, and nothing here runs bubblewrap. A path of the worker's host
is a `HostPath`, its segments: absolute, with no `.`, `..` or symbolic link left, as the kernel
compares paths once it has resolved them.
"""

from __future__ import annotations

import enum
import ipaddress
from collections.abc import Callable, Collection, Mapping, Sequence
from dataclasses import dataclass, field, replace
from typing import Literal

from contraagent._internal.backends.launch import Confinement, Needs
from contraagent._internal.execution.changes import folded, meet, split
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
    devices (`null`, `zero`, `full`, `random`, `urandom`, `tty`, and a new `shm`), or as a link
    to a path (`Bind.target`)."""

    READ_ONLY = "read_only"
    WRITABLE = "writable"
    FRESH = "fresh"
    EGRESS = "egress"
    PROC = "proc"
    DEV = "dev"
    LINK = "link"

    @property
    def host(self) -> bool:
        """Whether a mount shows a path of the worker's host: a new file system (`/tmp`, `/proc`,
        `/dev`) and a link's name do not."""
        return self in (Mode.READ_ONLY, Mode.WRITABLE, Mode.EGRESS)


@dataclass(frozen=True)
class Bind:
    """One mount of a plan, at the path it mounts; a link's `target` is the path it leads to."""

    path: HostPath
    mode: Mode
    target: HostPath = ()


@dataclass(frozen=True)
class Rule:
    """One Landlock rule: the accesses beneath a path, reading, or reading and writing."""

    path: HostPath
    writable: bool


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

    def probe(self, directory: HostPath) -> Plan:
        """The canary's plan: this one, with one more directory writable by the mounts that no
        Landlock rule lets it write (item 5)."""
        return replace(self, binds=(*self.binds, Bind(directory, Mode.WRITABLE)))

    def kinds(self) -> tuple[RuleKind, ...]:
        """The kinds of rule the plan uses: what it hides (always: the root is empty), a
        read-only mount, a writable one, a read-only mount under a writable one, a new file
        system, Landlock, seccomp and the egress's socket."""
        modes = {b.mode for b in self.binds}
        rebind = any(
            b.mode is Mode.READ_ONLY and any(w.mode is Mode.WRITABLE and _under(w.path, b.path) for w in self.binds) for b in self.binds
        )
        found = [
            (Mode.READ_ONLY in modes, RuleKind.READ_ONLY),
            (Mode.WRITABLE in modes, RuleKind.WRITABLE),
            (rebind, RuleKind.REBIND),
            (Mode.FRESH in modes, RuleKind.FRESH),
            (bool(self.rules), RuleKind.LANDLOCK),
            (bool(self.seccomp), RuleKind.SECCOMP),
            (Mode.EGRESS in modes, RuleKind.EGRESS),
        ]
        return (RuleKind.HIDDEN, *(kind for used, kind in found if used))


#: A name the egress of the canary answers itself, connecting nowhere.
CANARY_NAME = "canary.contraagent.invalid"


@dataclass(frozen=True)
class ConfineInput:
    """What a worker builds a launch's plan from. Of the launch: its coding agent, its copy of
    the working directory, the confinement's `write`, and the output files' directories and the
    session directory under the copy (`outputs`), the files of the copy shown read-only (those
    `read` matches, the input files, the call file, the plugin and the settings), its state
    directory, its egress's socket, the confinement's `network`, its variables (the
    credential's, `Pipeline(env=)`'s and the run's own), and its working directory under the
    copy (`workdir`). Of the worker: the directory that holds its records and its copies
    (`home`), `/tmp`, `/proc` and `/dev` (each made new), the links at the root of its host that
    lead into a shared path (`links`: each link's path and the path it leads to), what no plan
    shows (`hidden`: the file of records and the run's working directory), its system
    directories, its `read` and `network`, and the loopback port of the relay to the egress."""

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
    needs: Needs = field(default_factory=Needs)
    network: tuple[str, ...] = ()
    worker_network: tuple[str, ...] = ()
    credential_env: tuple[tuple[str, str], ...] = ()
    pipeline_env: tuple[tuple[str, str], ...] = ()
    run_env: tuple[tuple[str, str], ...] = ()
    port: int = 0

    def shared(self) -> tuple[HostPath, ...]:
        """The paths every launch of the worker sees read-only."""
        return (*self.system, *(host_path(p) for p in self.needs.install), *self.worker_read)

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
        a writable directory), and the egress's socket."""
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
            Bind(self.socket, Mode.EGRESS),
        )

    def rules(self) -> tuple[Rule, ...]:
        """The Landlock rules: reading beneath the shared paths, the copy, the socket and
        `/proc`, and writing beneath the writable directories, the state directory, `/tmp` and
        `/dev`."""
        return (
            *(Rule(p, False) for p in self.shared()),
            Rule(self.copy, False),
            *(Rule(self.copy + w, True) for w in self.areas()),
            Rule(self.state, True),
            Rule(self.tmp, True),
            Rule(self.socket, False),
            Rule(self.proc, False),
            Rule(self.dev, True),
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
        `/tmp`, each shared path and the worker's home, `/tmp` and every hidden path, and each
        hidden path and the launch's own paths."""
        own = self.own()
        return [
            (self.copy, self.state),
            (self.copy, self.socket),
            (self.state, self.socket),
            *((x, self.tmp) for x in own),
            *((s, x) for s in self.shared() for x in (self.home, self.tmp, *self.hidden)),
            *((h, x) for h in self.hidden for x in own),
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

    def misplaced(self) -> tuple[HostPath, HostPath] | None:
        """A pair of paths placed so that a plan could show what it must not: a path of the
        launch not under the worker's home, a link and the path it leads to when that is under
        no shared path, or two paths that must be apart and are not."""
        for x in self.own():
            if not _under(self.home, x):
                return self.home, x
        for link, target in self.links:
            if not any(_under(s, target) for s in self.shared()):
                return link, target
        return next(((a, b) for a, b in (*self.pairs(), *self.entry_pairs()) if not paths_apart(a, b)), None)

    def canary(self) -> ConfineInput:
        """The canary's input: the worker's own paths, with one writable directory, a read-only
        file in it, and the canary's name."""
        return replace(self, write=(("w",),), outputs=(), read_only=(("w", "r"),), network=(CANARY_NAME,))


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


def _v4_local(address: ipaddress.IPv4Address) -> bool:
    """Loopback, link-local (the clouds' metadata among them), or the unspecified network."""
    first, second = address.packed[0], address.packed[1]
    return first in (0, 127) or (first == 169 and second == 254)


def is_local(own: Collection[Address], address: Address) -> bool:
    """Whether the egress refuses an address whatever its name: loopback, link-local,
    unspecified, the worker host's own (`own`), or an IPv4 one of them written in IPv6."""
    if address in own:
        return True
    if isinstance(address, ipaddress.IPv4Address):
        return _v4_local(address)
    mapped = address.ipv4_mapped
    if mapped is not None:
        return mapped in own or _v4_local(mapped)
    return int.from_bytes(address.packed[:2], "big") >> 6 == 0xFE80 >> 6 or int(address) in (0, 1)


def name_matches(pattern: str, name: str) -> bool:
    """Whether a name of the egress's list covers a name asked for: `*` covers every name, `*.x`
    every name under `x`, and any other the name itself."""
    return pattern == "*" or pattern == name or (pattern.startswith("*.") and name.endswith(pattern[1:]))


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

#: Why the egress refused a request (`403`): not a request it takes, a name not listed, a name
#: that resolves to nothing, or one with an address it refuses.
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
    """What the egress answers `ask`: a request for a name the list covers, which resolves to
    addresses none of which it refuses, is passed to those addresses; any other is refused. The
    egress resolves the name itself (`resolve`): inside, no name can be resolved."""
    if isinstance(ask, Other):
        return Refused("method")
    if not any(name_matches(p, ask.name) for p in names):
        return Refused("name")
    addresses = tuple(resolve(ask.name))
    if not addresses:
        return Refused("unresolved")
    if any(is_local(own, a) for a in addresses):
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
#: filter, a refused system call, the descriptors and variables, and, seen from outside, the end
#: of every process at the kill and the read-only files unchanged.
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
class CanaryFailed:
    """The first item of the canary that did not pass."""

    item: int


#: Why a worker does not confine.
Unconfining = NotLinux | NoBwrap | CanaryFailed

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
    (None: not measured; 0: none), the settings of `USERNS_SYSCTLS` it could read, and why the
    canary gave no outcome for some items (`note`, '' when it gave one for each)."""

    kernel: str = ""
    bwrap_path: str = ""
    bwrap_version: str = ""
    landlock: int | None = None
    userns: tuple[tuple[str, str], ...] = ()
    note: str = ""

    def to_json(self) -> dict[str, object]:
        return {
            "kernel": self.kernel,
            "bwrap_path": self.bwrap_path,
            "bwrap_version": self.bwrap_version,
            "landlock": self.landlock,
            "userns": dict(self.userns),
            "note": self.note,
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
        return cls(
            text("kernel"),
            text("bwrap_path"),
            text("bwrap_version"),
            landlock if type(landlock) is int else None,
            tuple((k, v) for k, v in (userns.items() if isinstance(userns, dict) else ()) if isinstance(k, str) and isinstance(v, str)),
            text("note"),
        )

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
    item's outcome in the canary (`canary`, by item; empty when no canary ran), and what it
    tells of its host (`host`), which no decision rests on."""

    os: str
    bwrap: Bwrap
    canary: tuple[tuple[int, str], ...] = ()
    host: HostFacts = field(default_factory=HostFacts)

    def why(self) -> Unconfining | None:
        """Why the worker does not confine: an operating system other than Linux, bubblewrap
        missing or setuid, or the first item of the canary that failed; None when it confines."""
        if self.os != "linux":
            return NotLinux(self.os)
        if self.bwrap is not Bwrap.FOUND:
            return NoBwrap(self.bwrap)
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
        return {"os": self.os, "bwrap": self.bwrap.value, "canary": canary, "host": self.host.to_json()}

    @classmethod
    def from_json(cls, value: object) -> Hello:
        """The hello a worker's frame gave, read as anything: what does not read is what the
        worker did not say (no operating system, no bubblewrap, no outcome), so it does not
        confine."""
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
        return cls(os if isinstance(os, str) else "", bwrap, canary, HostFacts.from_json(given.get("host")))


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
}


def unconfining(why: Unconfining, hello: Hello) -> str:
    """Why a worker whose hello is `hello` does not confine, in words."""
    match why:
        case NotLinux(os=os):
            return f"it runs on {os or 'an operating system it does not name'}, and a worker confines on Linux only"
        case NoBwrap(seen=Bwrap.SETUID):
            return "its bwrap is setuid, which a worker does not use"
        case NoBwrap():
            return "bubblewrap (bwrap) is not on its PATH"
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
    ran = hello.os == "linux" and hello.bwrap is Bwrap.FOUND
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


# --- what the run sends a worker -------------------------------------------------------------


def rel_segments(path: str) -> list[str]:
    """A path's segments, without the empty ones and `.`."""
    return [s for s in path.split("/") if s not in ("", ".")]


def under_dir(directory: str, path: str) -> bool:
    """Whether a path of the working directory is a directory's or under it."""
    d = rel_segments(directory)
    return rel_segments(path)[: len(d)] == d


def sends(read_matches: Callable[[str], bool], excluded: Callable[[str], bool], c: Confinement, needed: Collection[str], path: str) -> bool:
    """Whether the run sends a worker a file of the working directory (`path`, relative) for a
    launch of a confined kind: one that a `read` pattern matches (`read_matches`) or that is
    under a `write` directory, and that the worker's `exclude` does not leave out (`excluded`);
    or one the launch needs (the call file, the input files it names, the plugin and the
    settings)."""
    return ((read_matches(path) or any(under_dir(w, path) for w in c.write)) and not excluded(path)) or path in needed


def copy_of[T](
    read_matches: Callable[[str], bool], excluded: Callable[[str], bool], c: Confinement, needed: Collection[str], files: Mapping[str, T]
) -> dict[str, T]:
    """The working directory (`files`, by relative path) as the run sends it: the files it
    sends, and no other."""
    return {path: data for path, data in files.items() if sends(read_matches, excluded, c, needed, path)}


# --- what `contraagent check` and the run's start refuse ---------------------------------------

#: The credential types a confined kind may launch with: their secret does not change during a
#: launch. A login (`subscription`) and the host's own (`ambient`, `workload_identity`) are
#: refused, as is any other.
ACCEPTED_CREDENTIALS: tuple[str, ...] = ("api_key", "oauth_token", "gateway", "bedrock", "vertex")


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


def covers_git(pattern: str) -> bool:
    """Whether a pattern may cover `.git` or a file under it."""
    return meet(pattern, ".git")


def keeps_git_out(changes: Sequence[str]) -> bool:
    """Whether a kind's patterns leave all of `.git` out: `!.git` or `!.git/**`, folded."""
    whole = (folded(".git"), folded(".git/**"))
    return any(p.startswith("!") and folded(p[1:]) in whole for p in changes)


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
Problem = Here | Unconfinable | Unaccepted | Outside | Git | Mixed | Unverified


@dataclass(frozen=True)
class KindSpec:
    """A kind as the check reads it: its confinement, its worker (None: this host), the routes of
    its failover chain and its `changes` patterns."""

    name: str
    confinement: Confinement | None
    worker: str | None
    routes: tuple[Route, ...]
    changes: tuple[str, ...]

    def problems_under(self, facts: RouteFacts, c: Confinement) -> list[Problem]:
        """The problems of the kind under its confinement `c`: that it runs on this host, each
        route that cannot run confined, each credential type not accepted, each `changes`
        pattern under no `write` directory, and, unless `.git` is left out, each pattern that
        may cover it."""
        covering = split(self.changes)[0]
        out: list[Problem] = [Here(self.name)] if self.worker is None else []
        out += [Unconfinable(self.name, (r.agent, r.model, r.credential)) for r in self.routes if not facts.confinable(r)]
        out += [Unaccepted(self.name, r.credential, t) for r in self.routes for t in facts.types(r) if t not in ACCEPTED_CREDENTIALS]
        out += [Outside(self.name, p) for p in covering if not any(within_dir(p, w) for w in c.write)]
        if not keeps_git_out(self.changes):
            out += [Git(self.name, p) for p in covering if covers_git(p)]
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
