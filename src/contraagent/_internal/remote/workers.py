"""The workers of one run, by their name in the config: each started at its first launch, and
each kind's backend on a worker, made once."""

from __future__ import annotations

import threading
from collections.abc import Callable, Mapping, Sequence
from pathlib import Path

from contraagent._internal.backends.base import Backend
from contraagent._internal.remote.backend import RemoteBackend
from contraagent._internal.remote.client import Lost, Note, WorkerClient
from contraagent._internal.remote.confine import Hello
from contraagent._internal.routing.config import WorkerSpec


class Workers:
    """`[workers.<name>]` of one run (`run`: its uid, which names it on each worker's host);
    `note`: where the processes each worker reports of a running launch are recorded;
    `on_hello`: where each worker's hello is, on each connection; `lost`: where each launch whose
    connection was lost is, with until when a process of it may run (`WorkerClient`); `leave`:
    the runs directory and the config file, which no worker's copy holds (`RemoteBackend`)."""

    def __init__(
        self,
        specs: Mapping[str, WorkerSpec],
        run: str,
        note: Note | None = None,
        on_hello: Callable[[str, int, Hello], None] | None = None,
        lost: Lost | None = None,
        leave: Sequence[Path] = (),
    ) -> None:
        self.specs = dict(specs)
        self.leave = tuple(leave)
        self.run = run
        self.note = note
        self.on_hello = on_hello
        self.lost = lost
        self._clients: dict[str, WorkerClient] = {}
        self._backends: dict[tuple[str, str], Backend] = {}
        self._lock = threading.Lock()

    def on(self, worker: str, backend: Backend) -> Backend:
        """`backend`'s coding agent, run on `worker` (`AgentRunner(on_worker=)`)."""
        with self._lock:
            key = (worker, backend.name)
            if key not in self._backends:
                self._backends[key] = RemoteBackend(backend, self._client(worker), exclude=self.specs[worker].exclude, leave=self.leave)
            return self._backends[key]

    def hello(self, worker: str) -> Hello:
        """What `worker`'s hello says of its confinement; it starts the worker when none runs (a
        `WorkerError` when it does not answer)."""
        with self._lock:
            client = self._client(worker)
        return client.hello()

    def _client(self, worker: str) -> WorkerClient:
        if worker not in self._clients:
            spec = self.specs[worker]
            self._clients[worker] = WorkerClient(
                spec.name,
                spec.command,
                self.run,
                timeout_grace_s=spec.timeout_grace_s,
                kill_grace_s=spec.kill_grace_s,
                start_timeout_s=spec.start_timeout_s,
                note=self.note,
                read=spec.read,
                network=spec.network,
                offer=spec.offer,
                on_hello=self.on_hello,
                lost=self.lost,
            )
        return self._clients[worker]

    def close(self) -> None:
        """End every connection: each worker stops what it started and exits. A launch that waits
        after a lost connection waits on for its bound (`WorkerClient.close`)."""
        with self._lock:
            clients, self._clients, self._backends = list(self._clients.values()), {}, {}
        for client in clients:
            client.close()
