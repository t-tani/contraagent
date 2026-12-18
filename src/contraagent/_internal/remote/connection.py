"""The connection to a worker: the launches the run sends it, which frame of the worker ends
which launch, when the run ends a launch without the worker, and when it cuts the connection.

A worker runs on another host or in a container, where a task's coding agent has a shell: the
agent can stop the worker or write to the connection in its place. So `Connection` takes any
frame at any time, and trusts the worker for nothing it decides. A launch ends by its deadline
on the run's own clock (`tick`), and the connection sends no launch of a task, or in a working
directory, while an earlier launch of the same is not released by the worker's `Ended`. A launch
the connection ended itself (at its deadline, on a cancel, at a cut) is never reported: its end
is the connection's, and the runner takes no output and no change of it, whatever the worker
sends after.

The worker also relays the requests of a launch's coding agent (contraagent's MCP server and
notice hooks on its host): `request` decides which task's such a request is, the launch's own,
while the launch runs on an open connection, and refuses it once the connection is cut or the
launch ended.

`Connection` decides and does nothing else: each method returns what it decided, as events in
the order they happen (`SentLaunch` and `SentCancel` are frames to write to the worker,
`LaunchEnded` the end the runner gets). The caller writes the frames and wakes the threads that
wait, and calls the methods under one lock. A released launch is forgotten: a frame about it is
ignored, as about a launch never sent.

`lean/Contraagent/Remote/Connection.lean` describes it; `Connection/Safe.lean` proves what the
module docstring says above, whatever frames come.
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Literal

from contraagent._internal.backends.launch import Stop
from contraagent._internal.dispatch.task import STOP_CANCELLED


@dataclass(frozen=True)
class Ended:
    """The worker's frame that the connection decides by: no process of launch `id`'s group is
    alive any longer, and the launch ended with `stop`."""

    id: int
    stop: str


@dataclass(frozen=True)
class SentLaunch:
    """Written to the worker: start launch `id`, of task `key`, in working directory `workspace`."""

    id: int
    key: str
    workspace: str


@dataclass(frozen=True)
class SentCancel:
    """Written to the worker: stop launch `id`'s group."""

    id: int


@dataclass(frozen=True)
class LaunchEnded:
    """Launch `id` ended with `stop`, as the runner gets it. `reported`: the end is the worker's,
    whose `Ended` came before the connection ended the launch itself; only then does the runner
    take the launch's outputs and changes."""

    id: int
    stop: str
    reported: bool


@dataclass(frozen=True)
class Released:
    """The worker said that no process of launch `id`'s group is alive."""

    id: int


@dataclass(frozen=True)
class Ignored:
    """A frame of a launch the connection never sent, one already released, or to a cut connection."""

    frame: Ended


@dataclass(frozen=True)
class Cut:
    """The connection was cut: it ended from outside (`unresponsive` None), or the worker did not
    release launch `unresponsive` within the kill grace after the connection ended it."""

    unresponsive: int | None = None


#: What a connection reports, in the order it happens.
Event = SentLaunch | SentCancel | LaunchEnded | Released | Ignored | Cut


@dataclass(frozen=True)
class Sent:
    """`launch` sent launch `id`."""

    id: int


@dataclass(frozen=True)
class Waits:
    """`launch` waits for launch `on`, of the same task or in the same working directory: the caller
    asks again once that one is released or the connection is cut."""

    on: int


#: What `launch` answers: sent, waiting, or the connection is cut.
LaunchAnswer = Sent | Waits | Literal["closed"]


@dataclass
class _Launch:
    """One launch the connection sent and the worker has not released. `deadline`: when the
    connection stops waiting for the worker's end. `cut_at`: when the connection is cut unless the
    worker releases the launch first, set when the connection ends the launch itself."""

    id: int
    key: str
    workspace: str
    deadline: float
    stop: str | None = None
    cut_at: float | None = None


class Connection:
    """The run's side of one connection to a worker. `timeout_grace_s`: how long past a launch's
    `timeout_s` it waits for the worker's end. `kill_grace_s`: how long after it ends a launch
    itself it waits for the worker's `Ended` before it cuts the connection. `lease_s`: how long
    the worker goes on with no frame from the run before it stops its launches, as at the end of
    its connection (the run's hello tells the worker; the run writes a frame at least four
    times within it)."""

    def __init__(self, timeout_grace_s: float, kill_grace_s: float, lease_s: float = 0.0) -> None:
        self.timeout_grace_s = timeout_grace_s
        self.kill_grace_s = kill_grace_s
        self.lease_s = lease_s
        self.closed = False
        self._next = 1
        self._launches: list[_Launch] = []

    def _find(self, id: int) -> _Launch | None:
        return next((launch for launch in self._launches if launch.id == id), None)

    def launch(self, now: float, key: str, workspace: str, timeout_s: float) -> tuple[LaunchAnswer, list[Event]]:
        """A new launch of task `key` in `workspace`, sent to the worker, unless the connection is
        cut or a launch of the same task or in the same working directory is not released."""
        if self.closed:
            return "closed", []
        for other in self._launches:
            if other.key == key or other.workspace == workspace:
                return Waits(other.id), []
        launch = _Launch(self._next, key, workspace, now + timeout_s + self.timeout_grace_s)
        self._launches.append(launch)
        self._next += 1
        return Sent(launch.id), [SentLaunch(launch.id, key, workspace)]

    def receive(self, frame: Ended) -> list[Event]:
        """The worker's `Ended`: the launch is released, and ends with the worker's stop, reported,
        unless the connection ended it already. A cut connection, a launch it never sent and one
        already released ignore it."""
        launch = self._find(frame.id)
        if launch is None or self.closed:
            return [Ignored(frame)]
        events: list[Event] = []
        if launch.stop is None:
            events.append(LaunchEnded(frame.id, frame.stop, reported=True))
        self._launches.remove(launch)
        events.append(Released(frame.id))
        return events

    def cancel(self, now: float, id: int) -> list[Event]:
        """A launch that still runs ends `cancelled`, and the worker is asked to stop its group."""
        launch = self._find(id)
        if launch is None or self.closed or launch.stop is not None:
            return []
        launch.stop, launch.cut_at = STOP_CANCELLED, now + self.kill_grace_s
        return [LaunchEnded(id, STOP_CANCELLED, reported=False), SentCancel(id)]

    def cut(self, unresponsive: int | None = None) -> list[Event]:
        """The connection is closed: each launch that still runs ends `launch_failed`. None is
        released, since nothing says its group ended."""
        if self.closed:
            return []
        events: list[Event] = []
        for launch in self._launches:
            if launch.stop is None:
                launch.stop = Stop.LAUNCH_FAILED.value
                events.append(LaunchEnded(launch.id, launch.stop, reported=False))
        self.closed = True
        events.append(Cut(unresponsive))
        return events

    def request(self, id: int) -> str | None:
        """The task a request of launch `id` is recorded as of, the launch's own, while the launch
        runs on an open connection; None (the request is refused) once the connection is cut, and
        for a launch it never sent, released or ended."""
        launch = self._find(id)
        if self.closed or launch is None or launch.stop is not None:
            return None
        return launch.key

    def free_after(self, lost_at: float) -> float:
        """From when the run starts another attempt of a task whose launch, not released, was on
        this connection, which the run lost at `lost_at`: once the worker, hearing nothing for
        `lease_s`, has asked the launch's group to stop, and `kill_grace_s` has let it kill what
        was left. The hello of the next connection to the worker says as much sooner."""
        return lost_at + self.lease_s + self.kill_grace_s

    def tick(self, now: float) -> list[Event]:
        """Each launch past its deadline ends `timeout`, and the worker is asked to stop its group;
        then, when the worker has not released a launch the connection ended at least
        `kill_grace_s` ago, the connection is cut."""
        if self.closed:
            return []
        events: list[Event] = []
        for launch in self._launches:
            if launch.stop is None and launch.deadline <= now:
                launch.stop, launch.cut_at = Stop.TIMEOUT.value, now + self.kill_grace_s
                events += [LaunchEnded(launch.id, launch.stop, reported=False), SentCancel(launch.id)]
        late = next((launch for launch in self._launches if launch.cut_at is not None and launch.cut_at <= now), None)
        if late is not None:
            events += self.cut(unresponsive=late.id)
        return events
