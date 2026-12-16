"""The canary: before its hello, a worker starts a child the way it starts a confined launch (the
same plan from `ConfineInput.canary`, the same bubblewrap arguments, the same `enter.py`), with
the canary's program (`probes.py`) in place of a coding agent, and reads what each item gave
(`confine.PROBES`). Items 1 to 14 are tried inside; the worker sees 15 (every process of the
confinement ends when it kills bubblewrap) and 16 (the read-only file is unchanged) from outside.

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
from dataclasses import dataclass
from pathlib import Path
from typing import IO

from contraagent._internal.remote import bwrap, enter
from contraagent._internal.remote.confine import CANARY_NAME, MECHANISMS, Bwrap, ConfineInput, Hello, Plan, compile, host_path, render_path
from contraagent._internal.remote.confined import refusal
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


def _in_namespace(inode: int) -> list[int]:
    """The processes of this host in the PID namespace `inode` that have not ended."""
    found = []
    for entry in os.listdir("/proc"):
        if entry.isdigit():
            with contextlib.suppress(OSError):
                if os.stat(f"/proc/{entry}/ns/pid").st_ino == inode and not _ended(entry):
                    found.append(int(entry))
    return found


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
    `executable`, hiding `records` and a file beside the copy."""
    base = home / "canary"
    shutil.rmtree(base, ignore_errors=True)
    copy, state, decoy = base / "copy", base / "state", base / "decoy"
    for d in (copy / "w", copy / "l", state, base / "sockets"):
        d.mkdir(parents=True)
    read_only = copy / "w" / "r"
    read_only.write_text("canary", encoding="utf-8", newline="\n")
    decoy.write_text("decoy", encoding="utf-8", newline="\n")
    before = _digest(read_only)
    given = ConfineInput(
        agent="canary",
        copy=host_path(os.path.realpath(copy)),
        state=host_path(os.path.realpath(state)),
        socket=host_path(os.path.realpath(base / "sockets")),
        home=host_path(os.path.realpath(home)),
        hidden=(host_path(os.path.realpath(records)), host_path(os.path.realpath(decoy))),
        system=host.system,
        links=host.links,
        port=bwrap.RELAY_PORT,
    ).canary()
    made = compile(MECHANISMS, given)
    try:
        if not isinstance(made, Plan):
            return Canary((), f"its plan cannot be made: {refusal(made, Hello('linux', Bwrap.FOUND))}")
        plan = made.probe(given.copy + ("l",))
        return _run(plan, given, executable, host, read_only, before)
    finally:
        shutil.rmtree(base, ignore_errors=True)


@contextlib.contextmanager
def outside_pid() -> Generator[int]:
    """A process of the worker's namespace whose pid is at least `OUTSIDE_PID`, alive in the
    block: the worker itself, else a child of its own, made once the pids pass it (children that
    end at once take the numbers below) and ended after."""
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


def _run(plan: Plan, given: ConfineInput, executable: str, host: bwrap.Host, read_only: Path, before: str) -> Canary:
    with outside_pid() as worker:
        return _probe(plan, given, executable, host, read_only, before, worker)


def _probe(plan: Plan, given: ConfineInput, executable: str, host: bwrap.Host, read_only: Path, before: str, worker: int) -> Canary:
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
        "hidden": [render_path(h) for h in given.hidden],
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
    started = bwrap.command(
        executable,
        bwrap.arguments(plan),
        bwrap.spec(plan, given.state, given.egress(), given.port),
        [sys.executable, "-I", "-S", str(PROGRAM), json.dumps(spec)],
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
    try:
        line = _read(proc.stdout, readline=True)
        proc.kill()
        proc.wait()
        try:
            said = json.loads(line) if line else None
            found = [(int(i), str(o)) for i, o in said["items"]] if isinstance(said, dict) else []
        except (ValueError, TypeError, KeyError):
            said, found = None, []
        inode = said.get("namespace") if isinstance(said, dict) else None
        if isinstance(inode, int):
            deadline = time.monotonic() + END_S
            while _in_namespace(inode) and time.monotonic() < deadline:
                time.sleep(0.05)
            left = _in_namespace(inode)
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
        for stream in (proc.stdout, proc.stderr):
            if stream is not None:
                stream.close()
        gate.close()
        abstract.close()
