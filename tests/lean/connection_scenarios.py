"""Scenarios of a connection to a worker, played on `Connection` and on the Lean specification.

    uv run python tests/lean/connection_scenarios.py   # rewrites tests/lean/connection_scenarios.jsonl

A scenario is a connection's timeout grace and kill grace, and a list of calls of a `Connection`, each
with the clock's reading and what the call takes; `lean/Conformance/Connection.lean` has its
fields. `play` plays one on `Connection` and returns what each `launch` and each `request`
answered, what the connection reported in the order it happened, and the launches whose end is
the worker's (`lake exe contraagent-lean connection`). The worker's frames are any frames: of
launches sent and never sent, twice, late, after a cut.
"""

from __future__ import annotations

import importlib.util
import random
from pathlib import Path
from typing import Any

from contraagent._internal.remote.connection import (
    Connection,
    Cut,
    Ended,
    Ignored,
    LaunchEnded,
    Released,
    Sent,
    SentCancel,
    SentLaunch,
    Waits,
)

FILE = Path(__file__).with_name("connection_scenarios.jsonl")
#: What `lake exe contraagent-lean` is asked to play.
WHAT = "connection"
#: The scenarios of the committed file: `scenarios(SEED, COUNT)`.
SEED, COUNT = 20261210, 120


def _event(event: Any) -> dict[str, Any]:
    match event:
        case SentLaunch(id=id, key=key, workspace=workspace):
            return {"launch": [id, key, workspace]}
        case SentCancel(id=id):
            return {"cancel": id}
        case LaunchEnded(id=id, stop=stop):
            return {"ended": [id, stop]}
        case Released(id=id):
            return {"released": id}
        case Ignored(frame=frame):
            return {"ignored": [frame.id, frame.stop]}
        case Cut(unresponsive=id):
            return {"cut": id}
    raise AssertionError(f"not an event: {event}")


def play(scenario: dict[str, Any]) -> dict[str, Any]:
    """Play `scenario` on a `Connection`."""
    conn = Connection(scenario["timeoutGrace"], scenario["killGrace"])
    answers: list[Any] = []
    events: list[Any] = []
    for step in scenario["steps"]:
        answer = None
        match step["op"]:
            case "launch":
                given, made = conn.launch(step["now"], step["key"], step["workspace"], step["timeout"])
                answer = {"sent": given.id} if isinstance(given, Sent) else {"waits": given.on} if isinstance(given, Waits) else given
            case "receive":
                made = conn.receive(Ended(step["id"], step["stop"]))
            case "cancel":
                made = conn.cancel(step["now"], step["id"])
            case "cut":
                made = conn.cut()
            case "request":
                key = conn.request(step["id"])
                answer, made = ({"request": key} if key is not None else "refused"), []
            case _:
                made = conn.tick(step["now"])
        answers.append(answer)
        events += made
    reported = sorted(e.id for e in events if isinstance(e, LaunchEnded) and e.reported)
    return {"answers": answers, "events": [_event(e) for e in events], "reported": reported}


def scenario(rng: random.Random) -> dict[str, Any]:
    """A random scenario: up to forty calls on three tasks and three working directories, the
    worker's frames (an end, a request) for launches sent and never sent, at times within and past
    the deadlines and the kill grace."""
    now = 0
    steps = []
    for _ in range(rng.randint(3, 40)):
        now += rng.choice([0, 1, 3, 10, 40])
        steps.append(
            {
                "op": rng.choices(["launch", "receive", "cancel", "cut", "tick", "request"], [35, 30, 8, 3, 24, 20])[0],
                "now": now,
                "key": rng.choice(["a", "b", "c"]),
                "workspace": rng.choice(["w1", "w2", "w3"]),
                "timeout": rng.choice([5, 20, 60]),
                "id": rng.randint(0, 8),
                "stop": rng.choice(["completed", "error", "timeout"]),
            }
        )
    return {"timeoutGrace": rng.choice([0, 5]), "killGrace": rng.choice([0, 10]), "steps": steps}


def scenarios(seed: int, count: int) -> list[dict[str, Any]]:
    rng = random.Random(seed)
    return [scenario(rng) for _ in range(count)]


def _exe() -> Any:
    spec = importlib.util.spec_from_file_location("lean_exe", Path(__file__).with_name("exe.py"))
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


if __name__ == "__main__":
    _exe().rewrite(FILE, WHAT, scenarios(SEED, COUNT))
