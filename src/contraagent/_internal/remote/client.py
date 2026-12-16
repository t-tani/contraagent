"""The run's side of a worker: the worker's command as a process, the frames on its stdin and
stdout, and the `Connection` that decides by them.

`WorkerClient` starts the worker's command at its first launch (`ssh host contraagent worker`),
says hello, and then serves the launches of every thread of the run over the one connection.
A launch waits while a launch of its task or in its working directory is not released; it ends
when the worker's `ended` comes, at its deadline on the run's own clock, when it is cancelled,
or when the connection is cut. A connection that is cut is not used again: the next launch
starts the command again, as the next connection (`incarnation`), and that worker kills what
the cut one left.

What comes from the worker is read as anything (`frames.py`): a frame that does not read cuts
the connection, and only a launch whose end is the worker's (`LaunchEnded.reported`) gets the
result and the files the frame carries.

The worker relays the requests of a launch's coding agent (`request` frames, `requests.py`). The
run replies to one only while the connection takes it (`Connection.request`), with the launch's
`Replier`, which records it as the session the launch was sent as; then it writes the `reply`
frame. Else it records nothing and replies that the request is refused.
`lean/Contraagent/Remote/Client.lean` describes this.
"""

from __future__ import annotations

import contextlib
import hashlib
import logging
import subprocess
import threading
import time
from collections.abc import Callable, Sequence
from dataclasses import dataclass, field
from importlib.metadata import version
from typing import IO, Any, Protocol

from contraagent._internal.backends.launch import LaunchResult, Stop
from contraagent._internal.backends.process import stop_requested
from contraagent._internal.remote import frames
from contraagent._internal.remote.confine import Bwrap, Hello, admits, unconfining
from contraagent._internal.remote.connection import (
    Connection,
    Cut,
    Ended,
    Event,
    LaunchEnded,
    Released,
    Sent,
    SentCancel,
    Waits,
)

_logger = logging.getLogger(__name__)

#: How often the connection's clock ticks, in seconds.
TICK_S = 0.5


class Note(Protocol):
    """`note(key, worker, processes)`: the processes the worker reports of task `key`'s running
    launch, on the worker's host; None once the launch has ended (`Run.note_remote`)."""

    def __call__(self, key: str, worker: str, processes: list[dict[str, Any]] | None, /) -> None: ...


class Replier(Protocol):
    """`reply(request)`: the reply to a request of a launch's coding agent, once the run recorded
    what it reports (`requests.Replies`)."""

    def __call__(self, request: dict[str, Any], /) -> dict[str, Any]: ...


class WorkerError(Exception):
    """The worker's command could not be started, or did not say hello as a worker of this version."""


@dataclass(frozen=True)
class Reported:
    """A change the worker reports of one path of a copy's working directory: the digest of the
    file it left there and its content, both None for a file it removed."""

    path: str
    digest: str | None
    data: bytes | None


@dataclass
class Outcome:
    """How a launch on a worker ended: its stop, whether the end is the worker's (`reported`), the
    worker's result when it is, and the files it asked back, by their path in the launch's copy."""

    stop: str
    reported: bool
    result: LaunchResult | None = None
    files: dict[str, bytes | None] = field(default_factory=dict)
    why: str = ""
    #: The changes the worker reports of the copy's working directory since it was made.
    changes: list[Reported] = field(default_factory=list)
    #: False for a launch the run refused before sending it, which would be refused again.
    retryable: bool = True


@dataclass
class _Waiter:
    """A launch's thread, waiting for its end. `cancel`: its task was cancelled (`stopped_by`)."""

    lines: Callable[[bytes], None]
    key: str = ""
    #: The reply to each request of the launch's coding agent; None: every one is refused.
    reply: Replier | None = None
    ended: threading.Event = field(default_factory=threading.Event)
    outcome: Outcome | None = None
    cancel: bool = False


class _Wire:
    """One connection: the worker's process, its frames, and the `Connection`."""

    def __init__(self, client: WorkerClient, incarnation: int) -> None:
        self.client = client
        self.incarnation = incarnation
        self.connection = Connection(client.grace_s, client.kill_grace_s)
        self.lock = threading.Condition()
        self.write = threading.Lock()
        self.waiters: dict[int, _Waiter] = {}
        self.payloads: dict[int, dict[str, Any]] = {}
        self.sent: set[str] = set()
        self.workspaces = ""
        #: What the worker's hello says of its confinement, for the connection's life.
        self.confinement = Hello("", Bwrap.MISSING)
        self.closing = False
        self.reader: threading.Thread | None = None
        self.proc = subprocess.Popen(list(client.command), stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=client.stderr, bufsize=0)

    # --- frames out ---

    def send(self, frame: dict[str, Any]) -> None:
        assert self.proc.stdin is not None
        with self.write:
            try:
                frames.write_frame(self.proc.stdin, frame)
            except (OSError, ValueError):
                self.lose("the worker's stdin is closed")

    def put(self, data: bytes) -> str:
        sha = hashlib.sha256(data).hexdigest()
        if sha not in self.sent:
            self.send({"t": "put", "sha": sha, "data": frames.encode(data)})
            self.sent.add(sha)
        return sha

    # --- the start ---

    def hello(self, run: str, name: str, timeout_s: float) -> None:
        """Say hello and read the worker's, within `timeout_s`; raises `WorkerError` when it does not answer as one."""
        self.send(
            {
                "t": "hello",
                "protocol": frames.PROTOCOL,
                "version": version("contraagent"),
                "run": run,
                "name": name,
                "incarnation": self.incarnation,
                "read": list(self.client.read),
                "network": list(self.client.network),
            }
        )
        answer: list[dict[str, Any] | None] = []
        reading = threading.Thread(target=lambda: answer.append(_read(self.proc.stdout)), daemon=True)
        reading.start()
        reading.join(timeout_s)
        frame = answer[0] if answer else None
        if not isinstance(frame, dict) or frame.get("t") != "hello" or frame.get("protocol") != frames.PROTOCOL:
            message = frame.get("message") if isinstance(frame, dict) and frame.get("t") == "error" else "no hello"
            self.close()
            raise WorkerError(f"worker {name}: {message} (its command: {' '.join(self.client.command)})")
        self.workspaces = str(frame.get("workspaces", ""))
        self.confinement = Hello.from_json(frame.get("confinement"))
        self.reader = threading.Thread(target=self._read, daemon=True)
        self.reader.start()
        threading.Thread(target=self._tick, daemon=True).start()

    # --- frames in ---

    def _read(self) -> None:
        try:
            while (frame := _read(self.proc.stdout)) is not None:
                self._take(frame)
        except (OSError, ValueError) as exc:
            self.lose(f"a frame of the worker does not read: {exc}")
            return
        self.lose("the worker's stdout ended")

    def _take(self, frame: dict[str, Any]) -> None:
        kind = frame.get("t")
        if kind == "lines":
            id = frame.get("id")
            waiter = self.waiters.get(id) if isinstance(id, int) else None
            if waiter is not None:
                waiter.lines(frames.decode(frame.get("data")))
        elif kind == "ended":
            id, stop = frame.get("id"), frame.get("stop")
            if not isinstance(id, int) or not isinstance(stop, str):
                raise ValueError("an ended frame with no launch number or stop")
            with self.lock:
                self.payloads[id] = frame
                self.act(self.connection.receive(Ended(id, stop)))
                self.payloads.pop(id, None)
        elif kind == "request":
            id, n, request = frame.get("id"), frame.get("n"), frame.get("request")
            if not isinstance(id, int) or not isinstance(n, int) or not isinstance(request, dict):
                raise ValueError("a request frame with no launch number, number or request")
            self._request(id, n, request)
        elif kind == "ps":
            self._processes(frame.get("launches"))
        elif kind == "error":
            _logger.warning(f"[worker {self.client.name}] {frame.get('message')}")

    def _request(self, id: int, n: int, request: dict[str, Any]) -> None:
        """Request `n` of launch `id`: while the connection takes it, the launch's reply, which
        records it first; else refused, recording nothing. Then the reply, to the worker."""
        with self.lock:
            taken = self.connection.request(id) is not None
            waiter = self.waiters.get(id)
        replier = waiter.reply if taken and waiter is not None else None
        if replier is None:
            reply: dict[str, Any] = {"refused": "the launch has ended, or its connection to the run was cut"}
        else:
            try:
                reply = replier(request)
            except Exception as exc:  # the run's own fault: the launch is told, and the run goes on
                _logger.exception(f"[worker {self.client.name}] a request of launch {id} failed")
                reply = {"refused": f"the run could not answer it: {exc}"}
        self.send({"t": "reply", "id": id, "n": n, "reply": reply})

    def _processes(self, launches: object) -> None:
        """The processes the worker reports of each launch, as the run's record of it (`note`)."""
        note = self.client.note
        if note is None or not isinstance(launches, dict):
            return
        for id, procs in launches.items():
            waiter = self.waiters.get(int(id)) if isinstance(id, str) and id.isdigit() else None
            if waiter is None or not isinstance(procs, list):
                continue
            shown = [
                {"pid": int(p["pid"]), "ppid": int(p["ppid"]), "cmd": str(p["cmd"])[:600], "age_s": int(p["age_s"])}
                for p in procs[:50]
                if isinstance(p, dict) and all(isinstance(p.get(k), int) for k in ("pid", "ppid", "age_s"))
            ]
            note(waiter.key, self.client.name, shown)

    def _tick(self) -> None:
        while not self.connection.closed:
            time.sleep(TICK_S)
            with self.lock:
                self.act(self.connection.tick(time.monotonic()))
                for id, waiter in list(self.waiters.items()):
                    if waiter.cancel:
                        self.act(self.connection.cancel(time.monotonic(), id))

    def lose(self, why: str) -> None:
        """The connection ended from outside: cut it."""
        with self.lock:
            if not self.connection.closed and not self.closing:
                _logger.warning(f"[worker {self.client.name}] connection cut: {why}")
            self.act(self.connection.cut())

    def act(self, events: list[Event]) -> None:
        """Do what the connection decided; the caller holds `lock`."""
        for event in events:
            if isinstance(event, SentCancel):
                threading.Thread(target=self.send, args=({"t": "cancel", "id": event.id},), daemon=True).start()
            elif isinstance(event, LaunchEnded):
                waiter = self.waiters.get(event.id)
                if waiter is not None:
                    waiter.outcome = self._outcome(event)
                    waiter.ended.set()
            elif isinstance(event, Released):
                self.lock.notify_all()
            elif isinstance(event, Cut):
                self.lock.notify_all()
                threading.Thread(target=self.close, daemon=True).start()

    def _outcome(self, event: LaunchEnded) -> Outcome:
        if not event.reported:
            return Outcome(event.stop, False, why=_WHY.get(event.stop, event.stop))
        frame = self.payloads.get(event.id, {})
        try:
            result = frames.result_from_json(frame["result"]) if frame.get("result") is not None else None
            files = {str(k): (None if v is None else frames.decode(v)) for k, v in dict(frame.get("files") or {}).items()}
            changes = [_reported(c) for c in frame.get("changes") or []]
        except Exception as exc:  # the worker's frame is the worker's: anything that does not read fails the launch
            return Outcome(Stop.LAUNCH_FAILED.value, False, why=f"the worker's result does not read: {exc}")
        why = "" if result is not None else "the worker refused the launch"
        return Outcome(event.stop, True, result, files, why=why, changes=changes)

    # --- the end ---

    def close(self) -> None:
        """End the connection: the worker reads the end of its stdin, stops what it started and exits."""
        self.closing = True
        with contextlib.suppress(OSError, ValueError):
            if self.proc.stdin is not None:
                self.proc.stdin.close()
        try:
            self.proc.wait(timeout=self.client.kill_grace_s + 30)
        except subprocess.TimeoutExpired:
            self.proc.kill()
            with contextlib.suppress(subprocess.TimeoutExpired):
                self.proc.wait(timeout=5)
        if self.reader is not None and self.reader is not threading.current_thread():
            self.reader.join(timeout=5)
        if self.proc.stdout is not None and (self.reader is None or not self.reader.is_alive()):
            self.proc.stdout.close()


def _reported(change: object) -> Reported:
    """One change of an `ended` frame, `[path, digest, content]`: a content whose SHA-256 is not
    its digest, or a digest with no content, does not read."""
    if not isinstance(change, list) or len(change) != 3 or not isinstance(change[0], str):
        raise ValueError("a change that is not [path, digest, content]")
    path, digest, data = change
    if digest is None:
        if data is not None:
            raise ValueError(f"a removed file with content: {path}")
        return Reported(path, None, None)
    content = frames.decode(data)
    if not isinstance(digest, str) or hashlib.sha256(content).hexdigest() != digest:
        raise ValueError(f"a change whose content is not its digest: {path}")
    return Reported(path, digest, content)


_WHY = {
    Stop.TIMEOUT.value: "the worker did not end the launch by its deadline",
    "cancelled": "the task was cancelled",
    Stop.LAUNCH_FAILED.value: "the connection to the worker was cut",
}


def _read(stream: IO[bytes] | None) -> dict[str, Any] | None:
    return None if stream is None else frames.read_frame(stream)


class WorkerClient:
    """The run's side of one worker, by its name in the config (`[workers.<name>]`). `command`
    starts it with the connection on its stdin and stdout; `run` names the run on the worker's
    host (the run's uid); `grace_s`, `kill_grace_s`: those of `Connection`; `start_timeout_s`: how
    long the worker may take to say hello; `read`, `network`: those of its table, which its hello
    tells the worker for the plans of its confined launches; `on_hello`: told the worker's hello
    on each connection, with the connection's number (`workers.jsonl`)."""

    def __init__(
        self,
        name: str,
        command: Sequence[str],
        run: str,
        *,
        grace_s: float = 30.0,
        kill_grace_s: float = 30.0,
        start_timeout_s: float = 120.0,
        stderr: int | IO[bytes] | None = None,
        note: Note | None = None,
        read: Sequence[str] = (),
        network: Sequence[str] = (),
        on_hello: Callable[[str, int, Hello], None] | None = None,
    ) -> None:
        self.name = name
        self.on_hello = on_hello
        self.command = tuple(command)
        self.run = run
        self.read = tuple(read)
        self.network = tuple(network)
        self.grace_s = grace_s
        self.kill_grace_s = kill_grace_s
        self.start_timeout_s = start_timeout_s
        self.stderr = stderr
        self.note = note
        self._wire: _Wire | None = None
        self._incarnation = 0
        self._opening = threading.Lock()

    def _open(self) -> _Wire:
        with self._opening:
            if self._wire is None or self._wire.connection.closed:
                self._incarnation += 1
                try:
                    wire = _Wire(self, self._incarnation)
                except OSError as exc:
                    raise WorkerError(f"worker {self.name}: its command does not start: {exc}") from exc
                wire.hello(self.run, self.name, self.start_timeout_s)
                self._wire = wire
                if self.on_hello is not None:
                    self.on_hello(self.name, self._incarnation, wire.confinement)
            return self._wire

    def workspaces(self) -> str:
        """The directory on the worker's host its copies are in (it starts the worker when none runs)."""
        return self._open().workspaces

    def hello(self) -> Hello:
        """What the worker's hello says of its confinement (it starts the worker when none runs)."""
        return self._open().confinement

    def launch(
        self,
        key: str,
        workspace: str,
        timeout_s: float,
        build: Callable[[str, Callable[[bytes], str]], dict[str, Any]],
        lines: Callable[[bytes], None],
        confined: bool = False,
        reply: Replier | None = None,
    ) -> Outcome:
        """Run one launch of task `key` in `workspace` on the worker, to its end. `build(root,
        put)` gives the launch frame's fields for the copy at `root` on the worker's host, putting
        the files it names with `put` (which gives a content's SHA-256). `lines` takes what the
        launch's agent prints, as it comes; `reply`, each request of its coding agent that the
        worker relays. A `confined` launch is sent only when the worker's hello says it confines
        (`admits`); else it ends `launch_failed`, not retried."""
        wire = self._open()
        if not admits(wire.confinement, confined):
            why = wire.confinement.why()
            assert why is not None
            return Outcome(
                Stop.LAUNCH_FAILED.value, False, why=f"it does not confine: {unconfining(why, wire.confinement)}", retryable=False
            )
        fields = build(f"{wire.workspaces}/{workspace}", wire.put)
        waiter = _Waiter(lines=lines, key=key, reply=reply)
        with wire.lock:
            while True:
                answer, events = wire.connection.launch(time.monotonic(), key, workspace, timeout_s)
                if isinstance(answer, Sent):
                    id = answer.id
                    wire.waiters[id] = waiter
                    break
                if answer == "closed":
                    return Outcome(Stop.LAUNCH_FAILED.value, False, why="the connection to the worker was cut")
                assert isinstance(answer, Waits)
                wire.lock.wait(timeout=TICK_S)
            wire.act(events)
        try:
            wire.send({"t": "launch", "id": id, "workspace": workspace, **fields})
            while not waiter.ended.wait(TICK_S):
                waiter.cancel = waiter.cancel or stop_requested()
            assert waiter.outcome is not None
            return waiter.outcome
        finally:
            with wire.lock:
                wire.waiters.pop(id, None)
            if self.note is not None:
                self.note(key, self.name, None)

    def close(self) -> None:
        """End the connection, if one is open: the worker stops what it started and exits."""
        wire, self._wire = self._wire, None
        if wire is not None:
            wire.close()
