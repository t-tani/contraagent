"""`contraagent worker`: run the launches of one run's connection on this host.

The run starts this process with a command whose stdin and stdout are the connection (`ssh
host contraagent worker`, `docker run --rm -i image contraagent worker`). It reads the frames of
`frames.py` on stdin and writes its own on stdout; nothing else may write there. It decides by
`WorkerFile` over the file of the run's workers on this host (`records.json`, under its lock),
and does what that decides: it starts each launch's coding agent with the agent's own backend
(`Backend.run`, in a thread of its own), sends what the agent prints as it prints it, stops the
process groups, and tells the run that a launch ended once no process of its group is alive,
with the launch's result and the files the run asked back.

Before its hello, it measures what it can confine (`measured`): the operating system, bubblewrap,
and on Linux with bubblewrap the canary (`canary.py`), whose outcomes its hello tells the run. It
runs a launch of a kind with a confinement under the launch's plan (`confined.py`): bubblewrap,
`enter.py` and the launch's egress. It refuses one it cannot confine: the launch ends
`launch_failed`, not retried, with the reason.

Each launch has a socket of its own while it runs (`requests.RequestSocket`), through which its
coding agent's contraagent MCP server and notice hooks send their requests to the run: the worker
sends each one as a `request` frame with the launch's number and writes the run's `reply` back.
A request once the connection ended is refused, and reaches no run.

When its stdin ends, the worker stops every group it started, waits for them to end and for the
end of each launch to be told to the run, and exits.
It does the same when it has heard nothing from the run for the lease its hello gave
(`lease_s`): the run writes a frame at least four times within it, so a run that is gone, or
out of reach, has its launches stopped by then.
A worker that starts takes a number no worker of the run on this host had (`WorkerFile.fresh`;
a resumed run's process counts its connections from 1 again), kills the groups that a worker
before it of the same run left alive, and says hello only once no process of them is alive and
their records have left the file: no launch of its connection starts before, nor is refused
for a launch of theirs.

The worker's own directory is `<cache>/contraagent/workers/<run uid>/<worker name>/`
(`$XDG_CACHE_HOME`, else `~/.cache`, its links resolved once as the worker starts, so that its
canary, the copies the run names and a confined launch's mounts all name one path): the file
of records and its lock, the contents the run put (`blobs/<connection>/`), and the copies the
launches work in (`w/<workspace>/`), each made afresh for a launch that starts a session and
kept for the rounds that resume it. A confined
launch also has a state directory beside its copy (`s/<workspace>/`, its coding agent's `HOME`)
and its egress's log (`egress/<connection>-<id>.jsonl`). The sockets of a launch are in a
directory of its own while it runs (`e/<connection>-<id>/`; off Linux, where an address holds
103 bytes and no `/proc` reaches a longer path, `<connection>-<id>/` in a short directory of the
worker's own under `/tmp`): its requests' (`requests.sock`) and, for a confined launch, its
egress's (`egress.sock`). A worker that ends removes its copies, their state directories, the
directories of its launches' sockets and the contents it was put; the file of records and the
egress logs stay. The file of records is written only when a decision changes it.

No write of the worker waits for the run to read it: its frames go through a thread of their
own (`frames.Writer`), so a run that reads nothing (a stalled link) does not keep the worker from
its ticks and its lease. Once its lease has passed with nothing heard since the last frame was
read, or a frame to the run makes no progress for the lease, the worker stops its launches
first, then tells the run why. A launch that the worker cannot prepare (its copy, its socket,
its confinement) is refused with the reason, and one that resumes a session in a copy that is
not on this worker (a worker before it removed it) is refused as such (`gone`), for the run to
start the round as a session of its own; the worker serves on. Whatever a launch leaves, its
end reaches the run.
"""

from __future__ import annotations

import argparse
import contextlib
import getpass
import hashlib
import json
import os
import platform
import posixpath
import queue
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import threading
import time
from collections.abc import Generator
from dataclasses import dataclass, field, replace
from pathlib import Path
from typing import IO, Any

from contraagent._internal.backends import create_backend, live_processes, plugin_files
from contraagent._internal.backends.base import Backend
from contraagent._internal.backends.credentials import CredentialError
from contraagent._internal.backends.launch import Launch, LaunchResult, Stop
from contraagent._internal.backends.process import confined_in, stopped_by, wrapped_by
from contraagent._internal.platform import beneath, envvars, processes
from contraagent._internal.platform.groups import named_alive, signal_named
from contraagent._internal.platform.locks import locks
from contraagent._internal.remote import bwrap, canary, confined, enter, frames
from contraagent._internal.remote.confine import REQUESTS_SOCKET, USERNS_SYSCTLS, Bwrap, Hello, HostFacts, render_path, unconfining
from contraagent._internal.remote.mirror import declared_by
from contraagent._internal.remote.requests import RequestSocket, relayed_server
from contraagent._internal.remote.worker import GroupEnded, Kill, Refused, Term, WorkerFile, WorkerRecord
from contraagent._internal.routing.config import WORKER_KILL_AFTER_S, WORKER_TICK_S

#: How often the worker kills what is due and looks for groups that have ended, in seconds.
TICK_S = WORKER_TICK_S
#: Every how many ticks the worker tells the run the processes of its launches.
PS_TICKS = 8
#: The most processes of one launch the worker tells the run of.
PS_MAX = 50
#: How long after a worker asks a group to stop it kills it, in seconds; a worker's table takes
#: no `kill_grace_s` shorter than this and two ticks (`MIN_KILL_GRACE_S`).
KILL_AFTER_S = WORKER_KILL_AFTER_S
#: How long the worker waits for the run's reply to a request before it tells the launch to send
#: it again (`again`), in seconds: a request sent again with its id waits for the same reply
#: (`sockets.ask`).
REPLY_S = 30.0
#: The MCP servers of a launch whose contraagent MCP server sends its requests to the run, in the
#: launch's copy (`requests.relayed_server`).
MCP_SERVERS = "requests.mcp.json"
#: The longest output file the worker returns of a launch: in base64, with the rest of its
#: frame, it fits one line (`frames.MAX_LINE`).
MAX_OUTPUT = frames.MAX_LINE // 2


def worker_root(env: dict[str, str] | None = None) -> Path:
    """Where this host keeps the workers' directories."""
    env = dict(os.environ if env is None else env)
    return Path(env.get("XDG_CACHE_HOME") or Path.home() / ".cache") / "contraagent" / "workers"


# --- process groups ------------------------------------------------------------------------


@dataclass
class _Asked:
    """A request the worker sent the run as its `n`th, waiting for its reply."""

    n: int
    done: threading.Event = field(default_factory=threading.Event)
    reply: dict[str, Any] | None = None


@dataclass
class _Group:
    """The process group of a launch this worker started: unknown until its agent process
    registers (`spawned`); `stop` is the launch's stop mark (`stopped_by`)."""

    thread: threading.Thread | None = None
    pgid: int | None = None
    start: int | None = None
    stop: threading.Event = field(default_factory=threading.Event)

    def spawned(self, proc: Any) -> None:
        self.pgid, self.start = proc.pid, processes.start_ticks(proc.pid)

    def to_json(self) -> dict[str, Any]:
        return {"pgid": self.pgid, "start": self.start}


def alive(group: Any) -> bool:
    """Whether a group the file names is alive: one of this worker's, or a record's as the file holds it."""
    if isinstance(group, _Group):
        if group.pgid is None:
            return group.thread is not None and group.thread.is_alive()
        return named_alive(group.pgid, group.start)
    if isinstance(group, dict):
        return named_alive(group.get("pgid"), group.get("start"))
    return False


def _signal(group: Any, kill: bool) -> None:
    """Ask a group to stop (`SIGTERM`), or kill it (`kill`: `SIGKILL`), when it is still the
    group the file names."""
    if sys.platform == "win32":
        return
    if isinstance(group, _Group):
        group.stop.set()  # a launch not started yet starts no process
        pgid, start = group.pgid, group.start
    elif isinstance(group, dict):
        pgid, start = group.get("pgid"), group.get("start")
    else:
        return
    signal_named(pgid, start, signal.SIGKILL if kill else signal.SIGTERM)


# --- the file of records -------------------------------------------------------------------


def _record_json(r: WorkerRecord) -> dict[str, Any]:
    group = r.group.to_json() if isinstance(r.group, _Group) else r.group
    return {"incarnation": r.incarnation, "id": r.id, "workspace": r.workspace, "group": group, "kill_at": r.kill_at}


class _File:
    """The file of the run's workers on this host, read and written under its lock."""

    def __init__(self, directory: Path, mine: dict[tuple[int, int], _Group]) -> None:
        directory.mkdir(parents=True, exist_ok=True)
        self.path = directory / "records.json"
        self.lock_path = directory / "records.lock"
        self.mine = mine
        self._threads = threading.Lock()

    @contextlib.contextmanager
    def held(self) -> Generator[WorkerFile]:
        """The file's state, under its lock; written back when it changed."""
        with self._threads:
            fd = os.open(self.lock_path, os.O_RDWR | os.O_CREAT, 0o600)
            try:
                locks.lock(fd)
                text, state = self._read()
                yield state
                self._write(state, text)
            finally:
                os.close(fd)

    def _read(self) -> tuple[str, WorkerFile]:
        state = WorkerFile(kill_after_s=KILL_AFTER_S)
        try:
            text = self.path.read_text(encoding="utf-8")
            data = json.loads(text)
        except (OSError, ValueError):
            return "", state
        state.current = int(data.get("current", 0))
        state.closed = [int(i) for i in data.get("closed", [])]
        state.seen = [(int(i), int(d)) for i, d in data.get("seen", [])]
        for r in data.get("records", []):
            key = (int(r["incarnation"]), int(r["id"]))
            group = self.mine.get(key, r.get("group"))
            state.records.append(WorkerRecord(key[0], key[1], str(r["workspace"]), group, r.get("kill_at")))
        return text, state

    def _write(self, state: WorkerFile, was: str) -> None:
        """Write `state` over the file, which held `was`, when it differs. The file keeps of
        `closed` and `seen` only what a later decision reads: a worker asks `launch` only while
        its connection is open, so the launches asked of a worker whose connection ended are
        named by no connection any more, nor is a closed worker below the one that holds the
        file (which `launch` refuses as not holding it); `fresh` still gives a number above
        each, which `current` is."""
        closed = [i for i in state.closed if i >= state.current]
        seen = [list(s) for s in state.seen if s[0] not in state.closed]
        data = json.dumps({"current": state.current, "closed": closed, "seen": seen, "records": [_record_json(r) for r in state.records]})
        if data == was:
            return
        tmp = self.path.with_suffix(".tmp")
        tmp.write_text(data, encoding="utf-8", newline="\n")
        os.replace(tmp, self.path)


# --- the worker ----------------------------------------------------------------------------


class Worker:
    """One connection's worker: it reads frames on `inp` and writes its own on `out`."""

    def __init__(self, inp: IO[bytes], out: IO[bytes], root: Path | None = None) -> None:
        self.inp = inp
        #: The frames to the run, written by a thread of their own: no send waits for the run.
        self._out = frames.Writer(out, frames.WRITE_S)
        self.root = Path(os.path.realpath(root or worker_root()))
        self._mine: dict[tuple[int, int], _Group] = {}
        self._groups = threading.Lock()  # over `_mine`, which the ticker and the launches change
        self._results: dict[int, dict[str, Any]] = {}
        self._ended: set[int] = set()
        self._backends: dict[str, Backend] = {}
        self._done = threading.Lock()
        self._incarnation = 0
        self._directory = self.root
        self._sockets = self.root / "e"
        self._file: _File | None = None
        self._closing = threading.Event()
        #: What this worker measured of its confinement, which its hello tells the run.
        self.confinement = Hello("linux" if sys.platform.startswith("linux") else sys.platform, _bwrap()[0])
        #: The `read` and `network` of the worker's table in the run's config.
        self._read: tuple[str, ...] = ()
        self._offer: tuple[str, ...] = ()
        self._network: tuple[str, ...] = ()
        #: Why this worker confines no launch any longer: one changed a file it could not write.
        self._broken = ""
        self._copies: set[str] = set()  # the copies this worker made, removed as it ends
        #: The thread of each launch this worker started, which tells the run of the launch's end.
        self._runs: list[threading.Thread] = []
        #: What each copy's working directory held when it was made: each file's digest, by its path.
        self._made: dict[str, dict[str, str]] = {}
        #: The requests sent to the run and waiting for their replies, by their number.
        self._asked: dict[int, _Asked] = {}
        #: Each request sent to the run with its own id, by its launch's number and that id: one
        #: sent again gets its reply, and reaches the run once.
        self._by_id: dict[tuple[int, str], _Asked] = {}
        self._asked_count = 0
        self._asking = threading.Lock()

    def send(self, frame: dict[str, Any], wait: bool = False) -> bool:
        """Send `frame` to the run, never waiting for the run to read it (`frames.Writer`); `wait`:
        while many frames wait to be written, wait for room first. False when the connection is
        gone."""
        return self._out.send(frame, wait)

    def relay(self, id: int, request: dict[str, Any]) -> dict[str, Any]:
        """Send request `request` of launch `id` to the run, numbered, and return the run's reply.
        A request with an id (`id`, `sockets.ask`) that came before is not sent again: it gets
        the reply of the first. It is refused, reaching no run, once the connection ended and
        when the frame cannot be written; when no reply comes within `REPLY_S`, the reply says
        to send it again (`again`)."""
        rid = request.get("id")
        key = (id, rid) if isinstance(rid, str) and rid else None
        with self._asking:
            if self._closing.is_set():
                return {"refused": "the worker's connection to the run has ended"}
            asked = self._by_id.get(key) if key is not None else None
            new = asked is None
            if asked is None:
                self._asked_count += 1
                asked = _Asked(self._asked_count)
                self._asked[asked.n] = asked
                if key is not None:
                    self._by_id[key] = asked
        try:
            if new and not self.send({"t": "request", "id": id, "n": asked.n, "request": request}):
                return {"refused": "the worker could not write to the run"}
            deadline = time.monotonic() + REPLY_S
            while not asked.done.wait(min(TICK_S, max(0.0, deadline - time.monotonic()))):
                if self._out.ended():
                    return {"refused": "the worker could not write to the run"}
                if time.monotonic() >= deadline:
                    return {"again": f"the run did not reply within {REPLY_S:g} s"}
            return asked.reply if asked.reply is not None else {"refused": "the run's reply does not read"}
        finally:
            if key is None:
                with self._asking:
                    self._asked.pop(asked.n, None)

    def _replied(self, frame: dict[str, Any]) -> None:
        """The run's reply to a request."""
        n, reply = frame.get("n"), frame.get("reply")
        with self._asking:
            asked = self._asked.pop(n, None) if isinstance(n, int) else None
        if asked is not None and not asked.done.is_set():
            asked.reply = reply if isinstance(reply, dict) else {"refused": "the run's reply does not read"}
            asked.done.set()

    def _forget(self, id: int) -> None:
        """Launch `id` ended: no request of it comes again."""
        with self._asking:
            for key in [key for key in self._by_id if key[0] == id]:
                self._asked.pop(self._by_id.pop(key).n, None)

    def _no_more_requests(self) -> None:
        """The connection ended: each request still waiting is refused."""
        with self._asking:
            self._closing.set()
            waiting = list(self._asked.values())
        for asked in waiting:
            if not asked.done.is_set():
                asked.reply = {"refused": "the worker's connection to the run has ended"}
                asked.done.set()

    # --- the life of a connection ---

    def serve(self) -> int:
        """Answer one connection until its end; the process's exit status."""
        hello = frames.read_frame(self.inp)
        if hello is None:
            return 0
        if hello.get("t") != "hello" or hello.get("protocol") != frames.PROTOCOL or hello.get("version") != _version():
            self.send({"t": "error", "message": f"this worker speaks protocol {frames.PROTOCOL} of contraagent {_version()}"})
            self._out.flush(self._out.bound_s)
            return 2
        self._directory = self.root / _part(str(hello["run"])) / _part(str(hello["name"]))
        self._file = _File(self._directory, self._mine)
        with self._file.held() as state:
            self._incarnation = state.fresh()
            self._act(state.start(self._incarnation, alive))
            left = [r.group for r in state.records]
        while any(alive(group) for group in left):  # killed: their processes end before a launch starts
            time.sleep(TICK_S)
        with self._file.held() as state:  # and their records leave the file before a launch comes
            self._act(state.reap(self._incarnation, alive))
        lease = hello.get("lease_s")
        lease_s = float(lease) if isinstance(lease, (int, float)) and lease > 0 else None
        self._out.bound_s = lease_s or frames.WRITE_S
        self._read = tuple(str(r) for r in hello.get("read", []))
        self._network = tuple(str(n) for n in hello.get("network", []))
        self._offer = tuple(str(o) for o in hello.get("offer", []))
        self.confinement = measured(self._directory, self._file.path)
        self._sockets = _sockets_home(self._directory)
        workspaces = self._directory / "w"
        workspaces.mkdir(parents=True, exist_ok=True)
        self.send(
            {
                "t": "hello",
                "protocol": frames.PROTOCOL,
                "version": _version(),
                "workspaces": workspaces.as_posix(),
                "confinement": self.confinement.to_json(),
            }
        )
        ticker = threading.Thread(target=self._tick, daemon=True)
        ticker.start()
        why = self._listen(lease_s)
        self._no_more_requests()  # the connection ended: so does the ticker, once its groups have
        with self._file.held() as state:  # its launches are asked to stop first, then the run is told why
            self._act(state.eof(time.monotonic(), self._incarnation))
        if why:
            self.send({"t": "error", "message": f"{why}: it stops its launches"})
        while self._running():
            time.sleep(TICK_S)
        for thread in self._runs:  # each launch's end is sent before the worker exits, and its copy is read first
            thread.join()
        self._out.flush(self._out.bound_s)  # and written, unless the run reads nothing
        for workspace in self._copies:  # nothing of a launch runs any longer; rmtree goes by descriptors, through no link
            shutil.rmtree(self._directory / "w" / workspace, ignore_errors=True)
            shutil.rmtree(self._directory / "s" / workspace, ignore_errors=True)
        shutil.rmtree(self._blobs(), ignore_errors=True)
        if self._sockets.parent == self._directory:
            for sockets in self._sockets.glob(f"{self._incarnation}-*"):
                shutil.rmtree(sockets, ignore_errors=True)
        else:
            shutil.rmtree(self._sockets, ignore_errors=True)
        return 0

    def _running(self) -> bool:
        """Whether the file holds a group of a launch this worker started."""
        with self._groups:
            return any(key[0] == self._incarnation for key in self._mine)

    def _listen(self, lease: float | None) -> str:
        """Take the run's frames until its stdin ends, a frame does not read, nothing came for
        `lease` seconds (None: no lease) since the last frame was read, or a frame to the run
        makes no progress (`frames.Writer.stuck`). Why the connection ended; '' at the end of
        stdin."""
        came: queue.Queue[tuple[float, dict[str, Any] | Exception | None]] = queue.Queue()

        def read() -> None:
            try:
                while (frame := frames.read_frame(self.inp)) is not None:
                    came.put((time.monotonic(), frame))
                came.put((time.monotonic(), None))
            except (OSError, ValueError) as exc:
                came.put((time.monotonic(), exc))

        threading.Thread(target=read, daemon=True).start()
        heard = time.monotonic()
        while True:
            if self._out.stuck():
                return f"a frame to the run made no progress for {self._out.bound_s:g} s"
            if self._out.ended():
                return "the run reads no frame of the worker any longer"
            try:
                at, item = came.get(timeout=TICK_S)
            except queue.Empty:
                if lease is not None and time.monotonic() - heard > lease:
                    return f"the worker heard nothing from the run for {lease:g} s"
                continue
            if item is None:
                return ""
            if isinstance(item, Exception):
                return f"the worker could not read a frame: {item}"
            heard = at
            try:
                self._take(item)
            except Exception as exc:  # the run's frame does not read: the connection ends as at a cut
                return f"the worker could not take a {item.get('t')} frame: {exc!r}"

    def _blobs(self) -> Path:
        """The contents the run put on this connection: a connection of its own does not share them."""
        return self._directory / "blobs" / str(self._incarnation)

    def _take(self, frame: dict[str, Any]) -> None:
        kind = frame["t"]
        if kind == "put":
            self._put(frame)
        elif kind == "launch":
            self._launch(frame)
        elif kind == "reply":
            self._replied(frame)
        elif kind == "cancel":
            assert self._file is not None
            with self._file.held() as state:
                self._act(state.cancel(time.monotonic(), self._incarnation, int(frame["id"])))

    def _tick(self) -> None:
        assert self._file is not None
        ticks = 0
        while True:
            time.sleep(TICK_S)
            ticks += 1
            if ticks % PS_TICKS == 0:
                self._report_processes()
            with self._file.held() as state:
                now = time.monotonic()
                self._act(state.tick(now, alive))
                self._act(state.reap(self._incarnation, alive))
            if self._closing.is_set() and not self._running():
                return

    def _act(self, events: list[Any]) -> None:
        """Do what the file decided."""
        for event in events:
            if isinstance(event, Term):
                _signal(event.group, kill=False)
            elif isinstance(event, Kill):
                _signal(event.group, kill=True)
            elif isinstance(event, Refused):
                self._finished(event.id, {"t": "ended", "id": event.id, "stop": Stop.LAUNCH_FAILED.value, "result": None, "files": {}})
                self._group_ended(event.id)
            elif isinstance(event, GroupEnded):
                with self._groups:
                    self._mine.pop((event.incarnation, event.id), None)
                self._group_ended(event.id)

    def _group_ended(self, id: int) -> None:
        with self._done:
            self._ended.add(id)
        self._send_ended(id)

    def _finished(self, id: int, frame: dict[str, Any]) -> None:
        with self._done:
            self._results[id] = frame
        self._send_ended(id)

    def _report_processes(self) -> None:
        """Tell the run the processes of each of its launches that run here: each group's leader
        and what it started, at most `PS_MAX` of them."""
        with self._groups:
            running = {key[1]: g for key, g in self._mine.items() if key[0] == self._incarnation and g.pgid is not None}
        if not running:
            return
        now = time.time()
        procs = processes.scan()
        children: dict[int, list[Any]] = {}
        for p in procs.values():
            children.setdefault(p.ppid, []).append(p)
        report: dict[str, list[dict[str, Any]]] = {}
        for id, group in running.items():
            leader = procs.get(group.pgid) if group.pgid is not None else None
            found, todo = [], [leader] if leader is not None else []
            while todo and len(found) < PS_MAX:
                p = todo.pop(0)
                found.append({"pid": p.pid, "ppid": p.ppid, "cmd": p.cmd[:600], "age_s": round(now - p.started)})
                todo += sorted(children.get(p.pid, []), key=lambda c: c.pid)
            report[str(id)] = found
        self.send({"t": "ps", "launches": report})

    def _send_ended(self, id: int) -> None:
        """Tell the run that launch `id` ended, once its group has ended and its result is there."""
        with self._done:
            if id not in self._ended or id not in self._results:
                return
            self._ended.discard(id)
            frame = self._results.pop(id)
        self.send(frame)

    # --- the frames ---

    def _put(self, frame: dict[str, Any]) -> None:
        data = frames.decode(frame["data"])
        sha = hashlib.sha256(data).hexdigest()
        if sha != frame.get("sha"):
            raise ValueError("a put whose content is not its SHA-256")
        blobs = self._blobs()
        blobs.mkdir(parents=True, exist_ok=True)
        (blobs / sha).write_bytes(data)

    def _launch(self, frame: dict[str, Any]) -> None:
        assert self._file is not None
        id = int(frame["id"])
        launch = frames.launch_from_json(frame["launch"])
        agent = str(frame["agent"])
        if launch.confinement is not None:  # refused before its copy is made
            why = self.confinement.why()
            refused = f"it does not confine: {unconfining(why, self.confinement)}" if why is not None else self._broken
            if refused:
                self._refuse(id, agent, launch, refused)
                return
        workspace = _part(str(frame["workspace"]))
        fresh = bool(frame.get("fresh"))
        if not fresh and workspace not in self._made:  # the copy was a worker's before this one, which removed it as it ended
            self._refuse(id, agent, launch, f"the copy {workspace} it resumes in is not on this worker", gone=True)
            return
        place = self._directory / "w" / workspace
        self._copies.add(workspace)
        try:  # a copy a launch of an earlier round wrote: through no link it left (`beneath`)
            if fresh:
                shutil.rmtree(place, ignore_errors=True)
                self._made[workspace] = {rel[4:]: sha for rel, sha, _ in frame.get("files", []) if rel.startswith("cwd/")}
            place.mkdir(parents=True, exist_ok=True)
            for rel, sha, mode in frame.get("files", []):
                _put_file(place, str(rel), (self._blobs() / _part(sha)).read_bytes(), int(mode) & 0o777)
            for rel in [*frame.get("dirs", []), *(posixpath.dirname(str(r)) for r in frame.get("returns", []))]:
                if rel:
                    beneath.make_dirs(place, str(rel))
        except (beneath.Unfit, ValueError) as exc:
            self._refuse(id, agent, launch, f"its copy is not as the worker made it: {exc}")
            return
        except OSError as exc:
            self._refuse(id, agent, launch, f"its copy cannot be made: {exc}")
            return
        sockets = self._sockets / f"{self._incarnation}-{id}"
        asks = RequestSocket(sockets / REQUESTS_SOCKET, lambda request: self.relay(id, request))
        try:
            asks.start()
            if (servers := relayed_server(launch, asks.path, bwrap.python())) is not None:  # through no link a launch left
                written = beneath.write(place, MCP_SERVERS, plugin_files.mcp_servers_json(servers).encode("utf-8"))
                launch = replace(launch, mcp_config=str(written))
        except (OSError, beneath.Unfit, ValueError) as exc:
            asks.close()
            self._refuse(id, agent, launch, f"its socket of requests to the run cannot be made: {exc}")
            return
        env = {**launch.env, envvars.PYTHON: bwrap.python(), envvars.REQUESTS: str(asks.path)}
        launch = replace(launch, stream_path=place / ".stream", env=env)
        jail: confined.Confined | None = None
        if launch.confinement is not None:
            try:
                made = self._confine(id, agent, launch, place, workspace, frame, sockets)
            except OSError as exc:
                made = f"its confinement cannot be made: {exc}"
            if isinstance(made, str):
                asks.close()
                self._refuse(id, agent, launch, made)
                return
            jail = made
        group = _Group()

        def spawn() -> _Group:
            with self._groups:
                self._mine[(self._incarnation, id)] = group
            group.thread = threading.Thread(
                target=self._run,
                args=(id, agent, launch, place, list(frame.get("returns", [])), group, self._made.get(workspace, {}), jail, asks),
                daemon=True,
            )
            group.thread.start()
            self._runs.append(group.thread)
            return group

        try:
            with self._file.held() as state:
                self._act(state.launch(self._incarnation, id, workspace, spawn))
        finally:
            if group.thread is None:  # the file refused it (an id it knows, a busy copy, an ended connection): nothing of it runs
                asks.close()
                if jail is not None:
                    jail.close()  # its egress and the descriptors it holds
                self._forget(id)

    def _confine(
        self, id: int, agent: str, launch: Launch, place: Path, workspace: str, frame: dict[str, Any], sockets: Path
    ) -> confined.Confined | str:
        """The confinement of a launch whose copy is made; why it is refused when it cannot be."""
        assert self._file is not None
        found, executable = _bwrap()
        if found is not Bwrap.FOUND or executable is None:
            return "bubblewrap (bwrap) is not on its PATH"
        worker = confined.Worker(
            self._directory,
            self._file.path,
            self.confinement,
            bwrap.host(),
            executable,
            self._read,
            self._network,
            self._offer,
            workers=self.root,
        )
        backend = self._backend(agent)
        state = self._directory / "s" / workspace
        try:
            needs = backend.confined(launch)
        except Exception as exc:  # a backend that cannot tell what it needs cannot run confined
            return f"its coding agent {agent} cannot tell what it needs to run confined: {exc}"
        if needs is None:
            return f"its coding agent {agent} cannot run confined with credential {launch.credential.label} ({launch.credential.type})"
        state.mkdir(parents=True, exist_ok=True)
        try:
            credential = confined.credential_env(backend, agent, launch, state, os.environ)
            login = confined.place_login(needs.login, state, backend.read_login) if needs.login is not None else None
        except (CredentialError, OSError) as exc:
            return f"its credential {launch.credential.label} cannot be read on this worker: {exc}"
        name = f"{self._incarnation}-{id}"
        return confined.confine(
            worker,
            agent,
            launch,
            needs,
            place,
            state,
            sockets,
            self._directory / "egress" / f"{name}.jsonl",
            frame,
            credential,
            login,
        )

    def _refuse(self, id: int, agent: str, launch: Launch, reason: str, gone: bool = False) -> None:
        """End a launch that this worker does not run (it does not confine it, cannot make its
        copy, its socket or its plan, or the copy it resumes in is not here: `gone`): it ends
        `launch_failed`, not retried, with the reason."""
        said = frames.printable(reason)  # a name of the host in it may not be UTF-8
        result = LaunchResult(label=launch.label, agent=agent, stop=Stop.LAUNCH_FAILED, retryable=False, stderr_tail=f"worker: {said}")
        ended = {"t": "ended", "id": id, "stop": result.stop.value, "result": frames.result_to_json(result), "files": {}}
        self._finished(id, {**ended, "gone": True} if gone else ended)
        self._group_ended(id)

    def _run(
        self,
        id: int,
        agent: str,
        launch: Any,
        place: Path,
        returns: list[str],
        group: _Group,
        made: dict[str, str],
        jail: confined.Confined | None = None,
        asks: RequestSocket | None = None,
    ) -> None:
        try:  # a round that resumes a session appends to the transcript of the rounds before
            offset = launch.stream_path.stat().st_size
        except OSError:
            offset = 0
        ran = threading.Event()
        tail = threading.Thread(target=self._tail, args=(id, launch.stream_path, offset, ran), daemon=True)
        tail.start()
        try:
            backend = self._backend(agent)
            with contextlib.ExitStack() as stack:
                stack.enter_context(live_processes.observed(lambda proc: self._spawned(group, proc)))
                stack.enter_context(stopped_by(group.stop))
                if jail is not None:
                    jail.start()
                    stack.enter_context(wrapped_by(jail.wrap))
                    stack.enter_context(confined_in(Path(render_path(jail.given.state))))
                result = backend.run(launch)
        except Exception as exc:  # a launch that could not run is a launch that failed
            result = LaunchResult(label=launch.label, agent=agent, stop=Stop.LAUNCH_FAILED, stderr_tail=f"worker: {exc}")
        if asks is not None:
            asks.close()
        self._forget(id)
        ran.set()
        tail.join()
        try:
            why = self._read_back(result, launch, place, returns, made, jail)
        except Exception as exc:  # whatever it left, its end reaches the run
            why = f"worker: its end cannot be read: {exc!r}"
        if isinstance(why, str):
            result.stop, result.ok, result.retryable = Stop.LAUNCH_FAILED, False, False
            result.stderr_tail = frames.printable(why)
            files: dict[str, str | None] = {}
            changes: list[list[Any]] = []
        else:
            files, changes = why
        ended = {"t": "ended", "id": id, "stop": result.stop.value, "result": frames.result_to_json(result), "files": files}
        self._finished(id, {**ended, "changes": changes})

    def _read_back(
        self, result: LaunchResult, launch: Launch, place: Path, returns: list[str], made: dict[str, str], jail: confined.Confined | None
    ) -> tuple[dict[str, str | None], list[list[Any]]] | str:
        """What goes back to the run of a launch that ran: the files it asked back and the
        changes of its copy's working directory; why the launch fails instead (its confinement
        did not hold, or a file it left is not one the worker returns or cannot be read)."""
        if jail is not None:
            record, why = jail.finish()
            result.confinement = record
            if why:
                if why.startswith("broken"):
                    self._broken = f"a launch broke out of its confinement: {why.removeprefix('broken: ')}"
                said = (result.stderr_tail or "").strip().splitlines()[-1:]  # bubblewrap's own words, when it did not start
                return f"worker: {why.removeprefix('broken: ')}" + (f" ({said[0][:300]})" if said and not why.startswith("broken") else "")
        files: dict[str, str | None] = {}
        for rel in returns:  # the launch wrote them: read through no link it left (`beneath`)
            try:
                files[rel] = frames.encode(beneath.read(place, rel, MAX_OUTPUT))
            except (beneath.Unfit, ValueError) as exc:
                return f"worker: its output {rel} is not a file the worker returns: {exc}"
            except OSError:
                files[rel] = None
        if not launch.changes:
            return files, []
        try:
            return files, _changes(place, os.path.relpath(launch.cwd, place), launch.changes, made)
        except (beneath.Unfit, ValueError) as exc:
            return f"worker: a change it left is not one the worker returns: {exc}"
        except OSError as exc:
            return f"worker: a file it left under its changes cannot be read: {exc}"

    def _spawned(self, group: _Group, proc: Any) -> None:
        """A launch's agent process started: its group goes to the file at once, so a worker that
        dies now leaves the group named for the next one to kill."""
        group.spawned(proc)
        assert self._file is not None
        with self._file.held():
            pass

    def _tail(self, id: int, path: Path, offset: int, ran: threading.Event) -> None:
        """Send what the launch's agent prints as it prints it, from `offset` of its transcript,
        until the launch has run (`ran`)."""
        while True:
            done = ran.is_set()
            try:
                with open(path, "rb") as f:
                    f.seek(offset)
                    data = f.read()
            except OSError:
                data = b""
            if data:
                offset += len(data)
                self.send({"t": "lines", "id": id, "data": frames.encode(data)}, wait=True)
            if done:
                return
            time.sleep(TICK_S)

    def _backend(self, agent: str) -> Backend:
        if agent not in self._backends:
            self._backends[agent] = create_backend(agent)
        return self._backends[agent]


def _sockets_home(directory: Path) -> Path:
    """Where a worker keeps the directories of its launches' sockets: `e/` in its own directory
    `directory` on Linux, where an address of any length is reached through `/proc/self/fd`
    (`sockets.address`); elsewhere a short directory of its own under `/tmp` (mode 0700), so
    that each socket's path fits the 103 bytes an address holds there."""
    if sys.platform.startswith("linux"):
        return directory / "e"
    return Path(tempfile.mkdtemp(prefix="contraagent-", dir="/tmp"))


def _put_file(place: Path, rel: str, data: bytes, mode: int) -> None:
    """Write a file the run sent into the copy `place`, through no link (`beneath.write`). A file
    there that an earlier round of the copy was sent read-only is replaced, not written through."""
    try:
        beneath.write(place, rel, data, mode)
    except PermissionError:
        beneath.remove(place, rel)
        beneath.write(place, rel, data, mode)


def _bwrap() -> tuple[Bwrap, str | None]:
    """bubblewrap on this host's `PATH`, and where."""
    found = shutil.which("bwrap")
    if found is None:
        return Bwrap.MISSING, None
    return (Bwrap.SETUID if os.stat(found).st_mode & stat.S_ISUID else Bwrap.FOUND), found


def host_facts(executable: str | None, note: str = "") -> HostFacts:
    """What this host tells of itself beside its canary: its kernel's release, bubblewrap at
    `executable` and its version, its Landlock ABI, its settings of user namespaces, the user
    this process runs as, and the host's name."""
    version = ""
    if executable is not None:
        try:
            said = subprocess.run(
                [executable, "--version"],
                capture_output=True,
                text=True,
                encoding="utf-8",
                errors="replace",
                timeout=10,
                stdin=subprocess.DEVNULL,
            )
            version = said.stdout.strip().removeprefix("bubblewrap ").strip()
        except (OSError, subprocess.SubprocessError):
            version = ""
    userns: list[tuple[str, str]] = []
    for name in USERNS_SYSCTLS:
        try:
            userns.append((name, Path("/proc/sys", *name.split(".")).read_text(encoding="ascii").strip()))
        except OSError:
            continue
    landlock = enter.landlock_abi() if sys.platform.startswith("linux") else None
    user, uid = _user()
    return HostFacts(platform.release(), executable or "", version, landlock, tuple(userns), note, user, uid, platform.node())


def _user() -> tuple[str, int | None]:
    """The user this process runs as: its name, '' when the host's user database names none
    (a container's `--user 4321`), and its effective number; off POSIX, the login's name and
    no number."""
    if sys.platform == "win32":
        try:
            return getpass.getuser(), None
        except (OSError, KeyError, ImportError):
            return "", None
    import pwd

    uid = os.geteuid()
    try:
        return pwd.getpwuid(uid).pw_name, uid
    except KeyError:
        return "", uid


def measured(directory: Path, records: Path) -> Hello:
    """What this host offers a confinement: its operating system, bubblewrap, and on Linux with
    bubblewrap (not setuid) the outcome of each item of the canary, run in `directory` with the
    file of records `records` hidden, with what it tells of itself (`host_facts`). Why an item
    has no outcome goes to stderr too. A worker that runs as root does not confine, so it runs
    no canary, and nor does one whose bubblewrap is older than `bwrap.NEEDED`, or whose kernel does
    not tell a mount's root (`confined.mount_roots_told`, Linux 5.8): its canary gives no
    outcome, and says which version is needed."""
    os_name = "linux" if sys.platform.startswith("linux") else sys.platform
    found, executable = _bwrap()
    root = os_name == "linux" and os.geteuid() == 0
    if os_name != "linux" or found is not Bwrap.FOUND or executable is None or root:
        return Hello(os_name, found, host=host_facts(executable), root=root)
    facts = host_facts(executable)
    if old := bwrap.too_old(facts.bwrap_version) or confined.mount_roots_told():  # its canary could not start: say why
        sys.stderr.write(f"contraagent worker: the canary: {old}\n")
        return Hello(os_name, found, (), host_facts(executable, old))
    ran = canary.run(directory, records, executable, bwrap.host())
    if ran.note:
        sys.stderr.write(f"contraagent worker: the canary: {ran.note}\n")
    return Hello(os_name, found, ran.outcomes, host_facts(executable, ran.note))


def _changes(place: Path, cwd: str, patterns: tuple[str, ...], made: dict[str, str]) -> list[list[Any]]:
    """What changed in a copy's working directory (`cwd`, beneath the copy `place`) since it was
    made, under a task's `changes` patterns: `[path, digest, content]` of each file created or
    changed, `[path, None, None]` of each removed. The launch wrote it: the walk enters no link
    and no mount, opens nothing but regular files, and reads at most `MAX_OUTPUT` of each
    (`beneath.files`); a link or another kind of file is no file of the directory."""
    declared = declared_by(patterns)
    out: list[list[Any]] = []
    now: set[str] = set()
    try:
        for rel, data in beneath.files(place, "" if cwd == "." else cwd, MAX_OUTPUT, declared):
            now.add(rel)
            sha = hashlib.sha256(data).hexdigest()
            if made.get(rel) != sha:
                out.append([rel, sha, frames.encode(data)])
    except FileNotFoundError:
        pass
    out += [[rel, None, None] for rel in sorted(made) if rel not in now and declared(rel)]
    return out


def _version() -> str:
    from importlib.metadata import version

    return version("contraagent")


def _part(name: str) -> str:
    """`name` as one path component: anything but letters, digits and `-_.` replaced by `_`."""
    safe = "".join(ch if ch.isalnum() or ch in "-_." else "_" for ch in name)
    return safe if safe not in ("", ".", "..") else "_"


def add_arguments(ap: argparse.ArgumentParser) -> None:
    ap.description = (
        "Run the launches of one connection of a run on this host. The run starts this command "
        "with the connection on its stdin and stdout (the command of [workers.<name>] in its config, "
        "such as ssh HOST contraagent worker); it is not run by hand. It runs on Linux and macOS, "
        "with the coding agents the run's tasks name on its PATH, as their own logins."
    )


def run(args: argparse.Namespace) -> int:
    """Serve the connection on this process's stdin and stdout."""
    if sys.platform == "win32":
        sys.stderr.write("contraagent worker runs on Linux and macOS\n")
        return 2
    out = sys.stdout.buffer
    sys.stdout = sys.stderr  # nothing but frames goes to the connection
    signal.signal(signal.SIGTERM, lambda *_: sys.stdin.buffer.close())
    return Worker(sys.stdin.buffer, out).serve()
