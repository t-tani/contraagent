"""Scenarios of a run's workers on one host, played on `WorkerFile` and on the Lean specification.

    uv run python tests/lean/worker_scenarios.py   # rewrites tests/lean/worker_scenarios.jsonl

A scenario is the time after which a worker kills a group it asked to stop, and a list of steps at
times that do not go back: a call of a worker, the start of a worker that takes the number
`fresh` gives, or a group that ends on its own;
`lean/Conformance/Worker.lean` has its fields. `play` plays one on `WorkerFile` beside an
operating system as `HostPlay` takes it (a new group gets the next number; a group the worker
kills ends at once), and returns what the workers reported in the order it happened, the groups
alive, the file's records and the worker that holds the file at the end (`lake exe contraagent-lean worker`).
"""

from __future__ import annotations

import importlib.util
import random
from pathlib import Path
from typing import Any

from contraagent._internal.remote.worker import GroupEnded, Kill, Refused, Started, Term, WorkerFile

FILE = Path(__file__).with_name("worker_scenarios.jsonl")
#: What `lake exe contraagent-lean` is asked to play.
WHAT = "worker"
#: The scenarios of the committed file: `scenarios(SEED, COUNT)`.
SEED, COUNT = 20261212, 120


def _event(event: Any) -> dict[str, Any]:
    match event:
        case Started(incarnation=inc, id=id, group=group):
            return {"started": [inc, id, group]}
        case Refused(incarnation=inc, id=id):
            return {"refused": [inc, id]}
        case Term(group=group):
            return {"term": group}
        case Kill(group=group):
            return {"kill": group}
        case GroupEnded(incarnation=inc, id=id):
            return {"ended": [inc, id]}
    raise AssertionError(f"not an event: {event}")


def play(scenario: dict[str, Any]) -> dict[str, Any]:
    """Play `scenario` on a `WorkerFile` beside the scenario's operating system."""
    file = WorkerFile(kill_after_s=scenario["killAfter"])
    alive: list[int] = []
    killed: set[int] = set()
    next_group = 0
    events: list[Any] = []

    def is_alive(group: Any) -> bool:
        return group in alive

    for step in scenario["steps"]:
        now = step["now"]
        inc = file.current if step["current"] else step["inc"]
        match step["op"]:
            case "start":
                made = file.start(inc, is_alive)
            case "fresh":
                made = file.start(file.fresh(), is_alive)
            case "launch":
                group = next_group
                next_group += 1

                def spawn(group: int = group) -> int:
                    alive.insert(0, group)
                    return group

                made = file.launch(inc, step["id"], step["workspace"], spawn)
            case "cancel":
                made = file.cancel(now, inc, step["id"])
            case "eof":
                made = file.eof(now, inc)
            case "tick":
                made = file.tick(now, is_alive)
            case "reap":
                made = file.reap(inc, is_alive)
            case _:
                if step["group"] in alive:
                    alive.remove(step["group"])
                made = []
        events += made
        killed |= {e.group for e in made if isinstance(e, Kill)}
        alive[:] = [g for g in alive if g not in killed]
    records = [[r.incarnation, r.id, r.workspace, r.group, r.kill_at] for r in file.records]
    return {"events": [_event(e) for e in events], "alive": alive, "records": records, "current": file.current}


def scenario(rng: random.Random) -> dict[str, Any]:
    """A random scenario: up to forty steps of three workers, one after the other holding the
    file, on three working directories, with groups that end on their own."""
    now = 0
    steps = []
    for _ in range(rng.randint(3, 40)):
        now += rng.choice([0, 1, 5, 20])
        steps.append(
            {
                "op": rng.choices(["start", "fresh", "launch", "cancel", "eof", "tick", "reap", "exit"], [6, 6, 35, 8, 6, 15, 15, 13])[0],
                "now": now,
                "inc": rng.randint(0, 2),
                "id": rng.randint(1, 5),
                "workspace": rng.choice(["w1", "w2", "w3"]),
                "group": rng.randint(0, 8),
                "current": rng.random() < 0.5,
            }
        )
    return {"killAfter": rng.choice([0, 10]), "steps": steps}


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
