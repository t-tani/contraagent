"""Scenarios of the write-backs of a worker's copies, played on `Mirror` and on the Lean
specification.

    uv run python tests/lean/mirror_scenarios.py   # rewrites tests/lean/mirror_scenarios.jsonl

A scenario is a set of paths, whether the file system takes two paths that differ in case for one
file, the directory's content, and a list of steps: a copy made (`begin`), a write to the
directory from outside (`write`) and an attempt that ended (`finish`); `lean/Conformance/Mirror.lean`
has its fields. `play` plays one on `Mirror` over a directory the scenario's file system holds,
and returns what each `finish` answered and the directory at the end
(`lake exe contraagent-lean mirror`). The worker's reports name declared paths and others, paths
that leave the directory, and the same path twice.
"""

from __future__ import annotations

import importlib.util
import random
from pathlib import Path
from typing import Any

from contraagent._internal.remote.mirror import Change, Dropped, IntoGit, Mirror, Refused, Unknown, Written

FILE = Path(__file__).with_name("mirror_scenarios.jsonl")
#: What `lake exe contraagent-lean` is asked to play.
WHAT = "mirror"
#: The scenarios of the committed file: `scenarios(SEED, COUNT)`.
SEED, COUNT = 20261211, 120

PATHS = [
    "a.md",
    "A.md",
    "src/x.py",
    "src/y.py",
    "docs/z.md",
    "../out.md",
    "src//x.py",
    "/etc/passwd",
    ".git/config",
    "src/.GIT/hooks/pre-commit",
    "git~1/config",
    ".git. /config",
    ".git::$INDEX_ALLOCATION/x",
    "src/.g\u200cit/config",
    ".github/ci.yml",
    ".gitx/y",
]


class _Directory:
    """A directory as the scenario's file system holds it: what each path holds is what the last
    write of a path it takes for the same file left, else what it held at first."""

    def __init__(self, first: dict[str, str | None], fold: bool) -> None:
        self.first = first
        self.fold = fold
        self.writes: list[tuple[str, str | None]] = []

    def same(self, a: str, b: str) -> bool:
        return a.lower() == b.lower() if self.fold else a == b

    def read(self, path: str) -> str | None:
        for written, digest in reversed(self.writes):
            if self.same(path, written):
                return digest
        return self.first.get(path)

    def snapshot(self) -> Any:
        writes, first, same = list(self.writes), self.first, self.same

        def read(path: str) -> str | None:
            for written, digest in reversed(writes):
                if same(path, written):
                    return digest
            return first.get(path)

        return read


def play(scenario: dict[str, Any]) -> dict[str, Any]:
    """Play `scenario` on a `Mirror`."""
    directory = _Directory({e["path"]: e["digest"] for e in scenario["dir"]}, scenario["fold"])
    mirror = Mirror()
    answers: list[Any] = []
    for step in scenario["steps"]:
        answer: Any = None
        match step["op"]:
            case "begin":
                mirror.begin(step["workspace"], directory.snapshot())
            case "write":
                directory.writes.append((step["path"], step["digest"]))
            case _:
                declared = set(step["declared"])
                done = mirror.finish(
                    step["workspace"],
                    lambda p, declared=declared: p in declared,
                    directory.read,
                    step["ok"],
                    step["keepsFailed"],
                    step["confined"],
                    [Change(c["path"], c["digest"]) for c in step["changes"]],
                )
                match done:
                    case Written(kept=kept, ignored=ignored):
                        directory.writes += [(ch.path, ch.digest) for ch in kept]
                        answer = {"written": [[ch.path for ch in kept], list(ignored)]}
                    case IntoGit(paths=paths):
                        answer = {"intoGit": list(paths)}
                    case Refused(path=path):
                        answer = {"refused": path}
                    case Dropped():
                        answer = "dropped"
                    case Unknown():
                        answer = "unknown"
        answers.append(answer)
    return {"answers": answers, "dir": [[p, directory.read(p)] for p in scenario["paths"]]}


def scenario(rng: random.Random) -> dict[str, Any]:
    """A random scenario: up to twenty steps on two copies, over a file system that tells case
    apart or not."""
    digests = [None, "d1", "d2", "d3"]
    steps = []
    for _ in range(rng.randint(2, 20)):
        steps.append(
            {
                "op": rng.choices(["begin", "write", "finish"], [35, 25, 40])[0],
                "workspace": rng.choice(["c1", "c2"]),
                "ok": rng.random() < 0.7,
                "keepsFailed": rng.random() < 0.2,
                "confined": rng.random() < 0.6,
                "declared": [p for p in PATHS if rng.random() < 0.5],
                "changes": [{"path": rng.choice(PATHS), "digest": rng.choice(digests)} for _ in range(rng.randint(0, 4))],
                "path": rng.choice(PATHS[:5]),
                "digest": rng.choice(digests),
            }
        )
    return {
        "paths": PATHS,
        "fold": rng.random() < 0.4,
        "dir": [{"path": p, "digest": rng.choice(digests)} for p in PATHS[:5]],
        "steps": steps,
    }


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
