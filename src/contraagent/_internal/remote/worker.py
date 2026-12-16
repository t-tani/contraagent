"""A worker's decisions: which launch it starts, which it refuses, when it asks the host to stop
a launch's process group (`SIGTERM`, then `SIGKILL`), and when it tells its connection that a
launch ended.

The workers of one run on one host keep one file of records, which a worker reads and writes
under the file's lock: each launch it started, by its worker's number (`incarnation`, which the
file gives each worker that starts: `fresh`), its launch number, its working directory and its
process group. A worker that starts takes the file over (`current`), and kills every group the
file names that is still alive: those of a worker before it whose connection was cut, or that
was killed. A worker starts a launch only while it
holds the file, while its connection is open, and while the file names no launch in the launch's
working directory; it records the launch as it starts the group. It removes a launch from the
file only once the group has ended, and only then tells its connection that the launch ended: an
`Ended` says no process of the launch's group is alive.

`WorkerFile` decides and does nothing else: each method returns what it decided, as events in the
order they happen. The caller holds the file's lock across a method, starts the group when
`launch` asks (`spawn`), sends the signals, and writes `Ended` to its connection.
`lean/Contraagent/Remote/Worker.lean` describes it; `Worker/Host.lean` proves, while the coding
agent cannot reach the worker, that a working directory has one live group at most, that a launch
starts once, that an `Ended` holds, and that nothing a worker started is alive once its connection
ended and its kill came; `Worker/Alone.lean`, that when a worker starts a launch, no process of a
launch of another worker is alive, and that `fresh` gives a number new to the file.
"""

from __future__ import annotations

from collections.abc import Callable
from dataclasses import dataclass, field, replace
from typing import Any


@dataclass(frozen=True)
class WorkerRecord:
    """A launch a worker started, as the file keeps it. `group`: its process group, as the
    caller knows it (on POSIX, the group's number and the start of its leader). `kill_at`: when
    the worker kills the group, once it asked it to stop."""

    incarnation: int
    id: int
    workspace: str
    group: Any
    kill_at: float | None = None

    def terminate(self, kill_after_s: float, now: float) -> WorkerRecord:
        """Asked to stop at `now`: killed `kill_after_s` later, unless it was asked before."""
        return self if self.kill_at is not None else replace(self, kill_at=now + kill_after_s)

    def due(self, now: float) -> bool:
        """Whether the time to kill the group has come at `now`."""
        return self.kill_at is not None and self.kill_at <= now


@dataclass(frozen=True)
class Started:
    incarnation: int
    id: int
    group: Any


@dataclass(frozen=True)
class Refused:
    """The connection gets `Ended` with `launch_failed`."""

    incarnation: int
    id: int


@dataclass(frozen=True)
class Term:
    """Ask the group to stop (`SIGTERM`)."""

    group: Any


@dataclass(frozen=True)
class Kill:
    """Kill the group (`SIGKILL`)."""

    group: Any


@dataclass(frozen=True)
class GroupEnded:
    """Tell connection `incarnation` that launch `id` ended: no process of its group is alive."""

    incarnation: int
    id: int


WorkerEvent = Started | Refused | Term | Kill | GroupEnded


@dataclass
class WorkerFile:
    """The file of one run's workers on one host: the worker that holds it (`current`), the
    workers whose connection ended (`closed`), the launches each worker was asked for (`seen`),
    and the records. `kill_after_s`: how long after a worker asks a group to stop it kills it."""

    kill_after_s: float
    current: int = 0
    closed: list[int] = field(default_factory=list)
    seen: list[tuple[int, int]] = field(default_factory=list)
    records: list[WorkerRecord] = field(default_factory=list)

    def fresh(self) -> int:
        """A worker's number that no worker of the file had: above the one that holds it, each
        whose connection ended, each asked for a launch and each a record names."""
        taken = [self.current, *self.closed, *(i for i, _ in self.seen), *(r.incarnation for r in self.records)]
        return max(taken) + 1

    def start(self, inc: int, alive: Callable[[Any], bool]) -> list[WorkerEvent]:
        """Worker `inc` starts: it takes the file over and kills every group the file names that is alive."""
        self.current = inc
        return [Kill(r.group) for r in self.records if alive(r.group)]

    def launch(self, inc: int, id: int, workspace: str, spawn: Callable[[], Any]) -> list[WorkerEvent]:
        """Launch `id` of worker `inc`, in `workspace`: one asked for before does nothing; one the
        worker may not start is refused; else its group is started (`spawn`, which gives the group)
        and recorded. A worker may start one only while it holds the file, its connection is open,
        and the file names no launch in that working directory."""
        if (inc, id) in self.seen:
            return []
        self.seen.append((inc, id))
        if inc != self.current or inc in self.closed or any(r.workspace == workspace for r in self.records):
            return [Refused(inc, id)]
        group = spawn()
        self.records.append(WorkerRecord(inc, id, workspace, group))
        return [Started(inc, id, group)]

    def cancel(self, now: float, inc: int, id: int) -> list[WorkerEvent]:
        """Worker `inc` is asked to stop launch `id`: its group is asked to stop."""
        return self._terminate(now, lambda r: r.incarnation == inc and r.id == id)

    def eof(self, now: float, inc: int) -> list[WorkerEvent]:
        """Worker `inc`'s connection ended: it starts no launch from then on, and asks the group of
        each launch it started to stop."""
        self.closed.append(inc)
        return self._terminate(now, lambda r: r.incarnation == inc)

    def _terminate(self, now: float, mine: Callable[[WorkerRecord], bool]) -> list[WorkerEvent]:
        events: list[WorkerEvent] = [Term(r.group) for r in self.records if mine(r) and r.kill_at is None]
        self.records = [r.terminate(self.kill_after_s, now) if mine(r) else r for r in self.records]
        return events

    def tick(self, now: float, alive: Callable[[Any], bool]) -> list[WorkerEvent]:
        """Every group whose time to be killed has come and that is alive is killed."""
        return [Kill(r.group) for r in self.records if r.due(now) and alive(r.group)]

    def owns(self, inc: int, record: WorkerRecord) -> bool:
        """Whether worker `inc` answers for a record: its own, or one of a worker that no longer holds the file."""
        return record.incarnation == inc or record.incarnation != self.current

    def reap(self, inc: int, alive: Callable[[Any], bool]) -> list[WorkerEvent]:
        """Each record worker `inc` answers for whose group has ended leaves the file; for each of
        its own, its connection is told that the launch ended."""
        gone = [r for r in self.records if self.owns(inc, r) and not alive(r.group)]
        self.records = [r for r in self.records if r not in gone]
        return [GroupEnded(r.incarnation, r.id) for r in gone if r.incarnation == inc]
