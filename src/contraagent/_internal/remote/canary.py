"""The canary: before its hello, a worker starts a child the way it starts a confined launch (the
same plan from `ConfineInput.canary`, the same bubblewrap arguments, the same `enter.py`), with
the canary's program (`probes.py`) in place of a coding agent, and reads what each item gave
(`confine.PROBES`). Items 1 to 14, 17 and 18 are tried inside; the worker sees 15 (every process
of the confinement ends when it kills bubblewrap) and 16 (the read-only file is unchanged) from
outside.

An item with no outcome fails: the canary did not start, timed out (`TIMEOUT_S` in all), or
printed what does not read. The worker's hello carries the outcomes (`Hello.canary`), and the
mechanisms whose items all passed are those its plans may use (`Hello.features`).
"""

from __future__ import annotations

import contextlib
import hashlib
import json
import os
import shutil
import signal
import socket
import subprocess
import sys
import threading
import time
from collections.abc import Generator
from dataclasses import dataclass, replace
from pathlib import Path
from typing import IO

from contraagent._internal.remote import bwrap, enter
from contraagent._internal.remote.confine import (
    CANARY_NAME,
    MECHANISMS,
    Bwrap,
    ConfineInput,
    Hello,
    HostPath,
    Plan,
    compile,
    host_path,
    render_path,
)
from contraagent._internal.remote.confined import hold, refusal
from contraagent._internal.remote.egress import Egress, own_addresses

#: How long the whole canary may take, in seconds.
TIMEOUT_S = 10.0
#: How long the processes of a killed confinement may take to end, in seconds.
END_S = 5.0
#: A name the canary's egress does not list.
UNLISTED = "unlisted.contraagent.invalid"
#: The least pid the canary signals from inside (item 10): more than its own namespace numbers
#: while it runs, threads included, so the number names no process inside. A worker that is
#: the first process of a container has a pid below it.
OUTSIDE_PID = 1000
#: The seccomp filters a confined process runs under: `enter.py`'s alone.
FILTERS = 1
#: The canary's program, run by its path inside.
PROGRAM = Path(__file__).resolve().with_name("probes.py")


@dataclass(frozen=True)
class Canary:
    """What a canary gave: each item's outcome, and why it gave none of some (`note`, '' when
    every item has one)."""

    outcomes: tuple[tuple[int, str], ...]
    note: str = ""


def _ended(pid: str) -> bool:
    """Whether process `pid` has ended and waits only to be reaped (a zombie): runs nothing. A
    worker that is the first process of a container is the parent of what a killed
    confinement leaves, and reaps nothing it did not start."""
    try:
        with open(f"/proc/{pid}/stat", "rb") as f:
            return f.read().rsplit(b")", 1)[1].split()[0] == b"Z"
    except (OSError, IndexError):
        return True


def _in_namespace(namespace: tuple[int, int]) -> list[int]:
    """The processes of this host in the PID namespace `namespace` (its device and inode) that
    have not ended."""
    found = []
    for entry in os.listdir("/proc"):
        if entry.isdigit():
            with contextlib.suppress(OSError):
                st = os.stat(f"/proc/{entry}/ns/pid")
                if (st.st_dev, st.st_ino) == namespace and not _ended(entry):
                    found.append(int(entry))
    return found


def _hold_namespace(inode: int) -> tuple[int, tuple[int, int]] | None:
    """A descriptor of the PID namespace whose inode is `inode`, opened through a process in it
    while the namespace lives, and its device and inode; None when no process in it is found.
    Linux gives a new namespace the number of one that ended, another confinement's on this host
    among them: while the worker holds the descriptor, the namespace stays, and its number names
    it alone."""
    for entry in os.listdir("/proc"):
        if not entry.isdigit():
            continue
        try:
            fd = os.open(f"/proc/{entry}/ns/pid", os.O_RDONLY)  # not inherited (PEP 446)
        except OSError:
            continue
        st = os.fstat(fd)
        if st.st_ino == inode:
            return fd, (st.st_dev, st.st_ino)
        os.close(fd)
    return None


def _read(stream: IO[bytes] | None, readline: bool = False) -> bytes:
    """A line of `stream`, or what it holds, within `TIMEOUT_S`; what came by then."""
    got: list[bytes] = []
    if stream is None:
        return b""
    reader = threading.Thread(target=lambda: got.append(stream.readline() if readline else stream.read()), daemon=True)
    reader.start()
    reader.join(TIMEOUT_S)
    return got[0] if got else b""


def _digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def run(home: Path, records: Path, executable: str, host: bwrap.Host) -> Canary:
    """Run the canary in `home/canary` (made afresh and removed after) with bubblewrap at
    `executable`: a launch's own paths under `launch/`, a path of the host it is shown but for one
    its kind hides under `host/`, and `records` and a file beside them hidden. `home` is resolved
    first, so the probes are handed the paths the plan mounts, as a launch is."""
    base = Path(os.path.realpath(home)) / "canary"
    shutil.rmtree(base, ignore_errors=True)
    launch, tree, decoy = base / "launch", base / "host", base / "decoy"
    copy, state = launch / "copy", launch / "state"
    for d in (copy / "w", copy / "l", state, launch / "sockets", tree / "shown" / "a", tree / "shown" / "left"):
        d.mkdir(parents=True)
    read_only = copy / "w" / "r"
    for path, text in (
        (read_only, "canary"),
        (decoy, "decoy"),
        (tree / "shown" / "b", "b"),
        (tree / "shown" / "left" / "x", "x"),
        (tree / "p", "p"),
    ):
        path.write_text(text, encoding="utf-8", newline="\n")
    before = _digest(read_only)
    given = ConfineInput(
        agent="canary",
        copy=host_path(str(copy)),
        state=host_path(str(state)),
        socket=host_path(str(launch / "sockets")),
        home=host_path(str(launch)),
        hidden=(host_path(os.path.realpath(records)), host_path(str(decoy))),
        system=host.system,
        links=host.links,
        port=bwrap.RELAY_PORT,
    ).canary(host_path(str(tree)))
    given = replace(given, links=bwrap.links_apart(given.links, given.shared()))
    made = compile(MECHANISMS, given)
    try:
        if not isinstance(made, Plan):
            return Canary((), f"its plan cannot be made: {refusal(made, Hello('linux', Bwrap.FOUND))}")
        plan = made.probe(given.copy + ("l",), (*host_path(str(tree)), "p"))
        return _run(plan, given, executable, host, read_only, before, host_path(str(tree)))
    finally:
        shutil.rmtree(base, ignore_errors=True)


@contextlib.contextmanager
def outside_pid() -> Generator[int]:
    """A process of the worker's namespace whose pid is at least `OUTSIDE_PID`, alive in the
    block: the worker itself, else a child of its own, made once the pids pass it (children that
    end at once take the numbers below) and ended after."""
    assert sys.platform == "linux"  # a worker runs its canary on Linux alone (`serve.measured`)
    if os.getpid() >= OUTSIDE_PID:
        yield os.getpid()
        return
    while True:
        pid = os.fork()
        if pid == 0:  # the child: it ends at once, or waits for its end as the one signalled
            if os.getpid() >= OUTSIDE_PID:
                signal.pause()
            os._exit(0)
        if pid >= OUTSIDE_PID:
            break
        os.waitpid(pid, 0)
    try:
        yield pid
    finally:
        os.kill(pid, signal.SIGKILL)
        os.waitpid(pid, 0)


def _run(plan: Plan, given: ConfineInput, executable: str, host: bwrap.Host, read_only: Path, before: str, tree: HostPath) -> Canary:
    with outside_pid() as worker:
        return _probe(plan, given, executable, host, read_only, before, worker, tree)


def _probe(
    plan: Plan, given: ConfineInput, executable: str, host: bwrap.Host, read_only: Path, before: str, worker: int, tree: HostPath
) -> Canary:
    assert sys.platform == "linux"
    held = hold(given.kind_read)  # the kind's paths, from descriptors as a launch's: bubblewrap must take --ro-bind-fd
    if isinstance(held, str):
        return Canary((), f"its paths cannot be held: {held}")
    copy = Path(render_path(given.copy))
    gate = Egress(Path(render_path(given.egress())), plan.names, own_addresses(), itself=CANARY_NAME)
    gate.start()
    abstract = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    name = f"contraagent-canary-{os.getpid()}-{os.urandom(4).hex()}"
    abstract.bind("\0" + name)
    abstract.listen(1)
    env = dict(plan.env)
    outside = [str(a) for a in own_addresses() if not a.is_loopback and not a.is_link_local][:1]
    spec = {
        "read_only": str(read_only),
        "hidden": [render_path(h) for h in (*given.hidden, *given.hide)],
        "listable": render_path((*tree, "shown")),
        "names": ["a", "b"],
        "list_only": render_path((*tree, "p")),
        "writable": str(copy / "w"),
        "landlock": str(copy / "l"),
        "port": given.port,
        "listed": CANARY_NAME,
        "unlisted": UNLISTED,
        "direct": [*outside, "192.0.2.1", "2001:db8::1"],
        "abstract": name,
        "worker": worker,
        "filters": FILTERS,
        "env": {"names": sorted(env), "digest": enter.env_digest(env)},
    }
    taken = bwrap.Descriptors(held.fds)
    started = bwrap.command(
        executable,
        bwrap.arguments(plan, taken.take, given.kind_read),
        bwrap.spec(plan, given.state, given.egress(), given.port),
        [bwrap.python(), "-I", "-S", str(PROGRAM), json.dumps(spec)],
        tuple(taken.taken),
    )
    try:
        proc = subprocess.Popen(
            started.argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, pass_fds=started.fds
        )
    except OSError as exc:
        return Canary((), f"bubblewrap does not start: {exc}")
    finally:
        for fd in started.fds:
            os.close(fd)
        held.close()
    held_ns: tuple[int, tuple[int, int]] | None = None
    try:
        line = _read(proc.stdout, readline=True)
        try:
            said = json.loads(line) if line else None
            found = [(int(i), str(o)) for i, o in said["items"]] if isinstance(said, dict) else []
        except (ValueError, TypeError, KeyError):
            said, found = None, []
        inode = said.get("namespace") if isinstance(said, dict) else None
        if isinstance(inode, int):  # the canary waits to be killed: its namespace lives
            held_ns = _hold_namespace(inode)
        proc.kill()
        proc.wait()
        if held_ns is None and isinstance(inode, int):
            found.append((15, "not found"))
        elif held_ns is not None:
            namespace = held_ns[1]
            deadline = time.monotonic() + END_S
            while _in_namespace(namespace) and time.monotonic() < deadline:
                time.sleep(0.05)
            left = _in_namespace(namespace)
            found.append((15, "alive" if left else "ok"))
            for pid in left:  # what the kill left, the worker ends itself
                with contextlib.suppress(OSError):
                    os.kill(pid, signal.SIGKILL)
        if not found:
            err = _read(proc.stderr).decode(errors="replace").strip()
            return Canary((), f"the canary printed nothing that reads{': ' + err[-300:] if err else ''}")
        found.append((16, "ok" if read_only.exists() and _digest(read_only) == before else "changed"))
        return Canary(tuple(found))
    finally:
        if held_ns is not None:
            os.close(held_ns[0])
        for stream in (proc.stdout, proc.stderr):
            if stream is not None:
                stream.close()
        gate.close()
        abstract.close()
