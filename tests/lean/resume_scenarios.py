"""Scenarios of a resume, played on `resume_skip` and on the Lean specification.

    uv run python tests/lean/resume_scenarios.py     # rewrites tests/lean/resume_scenarios.jsonl

A scenario is the rows of a journal, the in-flight markers the run left, those of them
that do not read (the keys they are named for), the tasks a resume is asked about, in
order, the keys whose output no longer reads, the keys whose kind emits rows or asks questions
(`emits`), and the emitted rows logs of some keys, each as the changes that made it
(`begin:<life>:<fingerprint>`, `carry:<life>:<fingerprint>`, `emit`, `finish`), and at times
whether to ask what a task carries (`carries`); each task says what a resume does with it
(`onResume`) and the life it begins as it starts (`life`);
`lean/Conformance/Run.lean` has its fields. A row may say that flow code sent its task notices
(`notified`), which no resume reads, and name the task's life (`life`); a row without them is one
of an earlier release.
`play` plays one on `resume_skip` and returns whether each task is skipped and why each task
that an earlier attempt finished runs again, and, with `carries`, of each task it does not
skip, whether the life the task begins as it starts carries the current life of its log
(`carries`) and how many rows that life then holds (`lake exe contraagent-lean resume`).
`tests/lean/resume_scenarios.jsonl` holds scenarios (`scenarios`) with what the specification
answers for each; `tests/test_lean_scenarios.py` plays them on the code.
"""

from __future__ import annotations

import importlib.util
import json
import random
import shutil
import tempfile
from pathlib import Path
from typing import Any

from contraagent import Task
from contraagent._internal.dispatch.task import Origin, fingerprint_of
from contraagent._internal.execution.journal import Journal, unfinished_keys
from contraagent._internal.execution.run import carries, emitted_counts, resume_skip
from contraagent._internal.runs import emitted, layout
from contraagent._internal.runs.files import append_lines

FILE = Path(__file__).with_name("resume_scenarios.jsonl")
#: What `lake exe contraagent-lean` is asked to play.
WHAT = "resume"
#: The scenarios of the committed file: `scenarios(SEED, COUNT)`.
SEED, COUNT = 20261214, 100


def _written(row: dict[str, Any]) -> dict[str, Any]:
    """A row of the scenario as the journal holds it: a row of an earlier release has no
    `notified` and no `life`."""
    written = {
        "key": row["key"],
        "ok": row["ok"],
        "stop": row["stop"],
        "fingerprint": row["fingerprint"],
        "fingerprint_parts": dict(row["fingerprintParts"]),
        "outside": row["outside"],
        "output_of_after": row["outputOfAfter"],
        "output_of_file": row["outputOfFile"],
    }
    if "notified" in row:
        written["notified"] = row["notified"]
    if "life" in row:
        written["life"] = row["life"]
    return written


def _emitted_log(log: Path, changes: list[str]) -> None:
    """The emitted rows log that `changes` make, one after another (`runs.emitted`)."""
    for change in changes:
        if change.startswith("begin:"):
            life, fingerprint = change.removeprefix("begin:").split(":", 1)
            emitted.begin(log, fingerprint, int(life))
        elif change.startswith("carry:"):
            life, fingerprint = change.removeprefix("carry:").split(":", 1)
            emitted.carry(log, fingerprint, int(life), max_emitted=None)
        elif change == "emit":
            emitted.emit(log, {}, max_emitted=None, attempt=0, session="")
        else:
            emitted.finish(log)


def play(scenario: dict[str, Any]) -> dict[str, Any]:
    """Play `scenario` on `resume_skip`, over the last rows that `Journal` reads from a log
    of the scenario's rows and the counts the run reads of the emitted rows logs
    (`emitted_counts`): whether each task is skipped, and the reasons by key."""
    written = [_written(row) for row in scenario["rows"]]
    with tempfile.TemporaryDirectory() as folder:
        journal = Journal(Path(folder) / "journal.jsonl", Path(folder) / "launches.jsonl", run_id="r", run_group="", unit_of=str)
        append_lines(journal.path, [json.dumps(row) for row in written])
        last = journal.last_rows()
        for key, place in scenario["markers"]:  # what the run left of the tasks in flight as it ended
            marker = Path(folder) / layout.task_entry(layout.INFLIGHT, key)
            marker.parent.mkdir(exist_ok=True)
            marker.write_text(json.dumps({"key": key, "journal_rows": place}))
        for key in scenario["damaged"]:  # what a disk left of a marker: it names its task by its file only
            marker = Path(folder) / layout.task_entry(layout.INFLIGHT, key)
            marker.parent.mkdir(exist_ok=True)
            marker.write_text('{"key": "')
        unfinished = unfinished_keys(Path(folder), journal.rows())
        for key, changes in scenario.get("emitted", []):
            _emitted_log(emitted.path_of(folder, key), changes)
        unread, emits = set(scenario["unread"]), set(scenario.get("emits", []))
        reruns: dict[str, str] = {}
        skip = resume_skip(
            last,
            reruns,
            reads=lambda task: task.key not in unread,
            unfinished=unfinished,
            emitted_count=emitted_counts(Path(folder)),
            emits=lambda task: task.key in emits,
        )
        tasks = [
            Task(
                t["kind"],
                unit=t["unit"],
                key=t["key"],
                fingerprint=t["fingerprint"],
                fingerprint_parts=dict(t["fingerprintParts"]),
                outside=t["outside"],
                on_resume=t["onResume"],
                fingerprint_at_start=t["fingerprintAtStart"],
                origin=Origin(given_from=tuple(t["givenFrom"]), created_from=tuple(t["createdFrom"])) if t["hasOrigin"] else None,
            )
            for t in scenario["tasks"]
        ]
        skips = [skip(task) for task in tasks]
        out: dict[str, Any] = {"skips": skips, "reruns": [list(item) for item in sorted(reruns.items())]}
        if scenario.get("carries"):
            out["carries"] = [
                None if skipped else _begins(Path(folder), task, t.get("life", 0))
                for task, t, skipped in zip(tasks, scenario["tasks"], skips, strict=True)
            ]
    return out


def _begins(folder: Path, task: Task, life: int) -> list[Any]:
    """What the run does as `task` starts and begins the life `life` of its emitted rows
    (`Run._begin_life`), on a copy of its key's log: whether it carries the log's current life
    (`carries`), and how many rows the life it begins holds."""
    source = emitted.path_of(folder, task.key)
    copy = folder / "begins" / source.name
    copy.parent.mkdir(exist_ok=True)
    copy.unlink(missing_ok=True)
    if source.exists():
        shutil.copyfile(source, copy)
    log = emitted.EmittedLog(copy)
    carried = carries(task, log.began_with())
    if carried:
        log.carry(task.fingerprint, life, max_emitted=None)
    else:
        log.begin(task.fingerprint, life)
    return [carried, len(log.rows_of(life))]


def emitted_changes(rng: random.Random, fingerprints: list[str]) -> tuple[list[str], int]:
    """The changes that make a key's emitted rows log, and its current life (-1 for none): one to
    three lives, numbered upwards with gaps at times (a life the task was queued in and did not
    start), each begun, with no fingerprint or one of `fingerprints`, or as a carry of the life
    before it, with a few rows, and ended, or cut by a later life that begins; at times a begin of
    the current life again, which changes nothing, and an emit or an end before any life began or
    after the current one ended, which change nothing too."""
    changes: list[str] = []
    current = -1
    if rng.random() < 0.15:
        changes.append(rng.choice(["emit", "finish"]))
    for _ in range(rng.randint(1, 3)):
        life = current + rng.choice([1, 1, 1, 2]) if current < 0 or rng.random() < 0.9 else current
        current = max(current, life)
        how = rng.choice(["begin:", "carry:"]) if rng.random() < 0.85 else "begin:"
        fingerprint = rng.choice([fingerprints[0], *fingerprints]) if rng.random() < 0.85 else ""  # most often the task's own
        changes.append(f"{how}{life}:{fingerprint}")
        changes += ["emit"] * rng.randint(0, 3)
        if rng.random() < 0.65:
            changes.append("finish")
            if rng.random() < 0.15:
                changes.append(rng.choice(["emit", "finish"]))
    return changes, current


def scenario(rng: random.Random) -> dict[str, Any]:
    """A random scenario: up to seven tasks, most with a row of an earlier attempt that
    differs in no part, in one, or in its kind; tasks that fill in one of two files, whose
    digests are few, so that the two files hold the same content at times; rows that are not
    ok or partial, outside states, tasks that rerun on resume, and outputs that no longer read;
    rows that say flow code sent the task notices; and tasks that emit rows, whose rows name a
    life of a log that holds it complete, cut, or not at all, or a key with no log."""
    digests = ["d0", "d1", "d2", "d3"]
    files = ["out/sheet/a.json", "out/sheet/b.json"]
    rows: list[dict[str, Any]] = []
    tasks: list[dict[str, Any]] = []
    keys: list[str] = []
    logs: dict[str, list[str]] = {}
    emitting: list[str] = []
    for i in range(rng.randint(1, 7)):
        key = f"k{i}"
        kind, unit = rng.choice(["write", "fill"]), rng.choice(["a", "b"])
        parts = {"definition": rng.choice(["def1", "def2"]), "params": rng.choice(["p1", "p2"])}
        if rng.random() < 0.3:
            parts["input_files"] = rng.choice(["i1", "i2"])
        outside = rng.choice(["o1", "o2"]) if rng.random() < 0.3 else ""
        if outside:
            parts["outside"] = outside
        fills = rng.random() < 0.45
        earlier, earlier_kind, earlier_outside = dict(parts), kind, outside
        for name in list(earlier):  # what the earlier attempt differed in
            if rng.random() < 0.15:
                earlier[name] = earlier[name] + "-before"
        if rng.random() < 0.08:
            earlier.pop(rng.choice(list(earlier)))
        if rng.random() < 0.08:
            earlier_kind = "other"
        if outside and "outside" in earlier:
            earlier_outside = earlier["outside"]
        elif rng.random() < 0.1:
            earlier_outside = "o-before"
        after, file = "", ""
        if fills:
            file = rng.choice(files)
            earlier["output_of"] = rng.choice(digests)  # the file as the earlier attempt found it
            after = rng.choice([*digests, ""])
            parts["output_of"] = after if after and rng.random() < 0.55 else rng.choice(digests)  # as it is now
        spliced = None
        emits = rng.random() < 0.45
        current = -1
        if emits and rng.random() < 0.85:
            now, before = fingerprint_of(kind, unit, key, parts), fingerprint_of(earlier_kind, unit, key, earlier)
            logs[key], current = emitted_changes(rng, [now, before, "fx"])
        if emits:
            emitting.append(key)
        lives = current + 1
        if rng.random() < 0.88:
            named = rng.random() < 0.9
            rows.append(
                {
                    "key": key,
                    "ok": (ok := rng.random() < 0.85),
                    "stop": rng.choice(["completed"] * 6 + ["partial"]) if ok else rng.choice(["error", "cancelled"]),
                    "fingerprint": fingerprint_of(earlier_kind, unit, key, earlier) if rng.random() < 0.95 else "",
                    "fingerprintParts": sorted(earlier.items()) if named else [],
                    "outside": earlier_outside,
                    "outputOfAfter": after,
                    "outputOfFile": file,
                    **({"notified": rng.random() < 0.2} if rng.random() < 0.85 else {}),
                    **({"life": max(lives - 1, 0) if rng.random() < 0.6 else rng.randint(0, lives + 1)} if rng.random() < 0.9 else {}),
                }
            )
            if "output_of" in parts and named and "output_of" in earlier:
                spliced = fingerprint_of(kind, unit, key, {**parts, "output_of": earlier["output_of"]})
        tasks.append(
            {
                "key": key,
                "kind": kind,
                "unit": unit,
                "fingerprint": fingerprint_of(kind, unit, key, parts),
                "fingerprintParts": sorted(parts.items()) if rng.random() < 0.93 else [],
                "outside": outside,
                "onResume": rng.choices(["keep", "start_over", "run_again"], weights=[70, 22, 8])[0],
                "fingerprintAtStart": fills or bool(outside) or rng.random() < 0.1,
                "hasOrigin": (flowed := rng.random() < 0.8),
                "givenFrom": [k for k in keys if flowed and rng.random() < 0.3],
                "createdFrom": [k for k in keys if flowed and rng.random() < 0.3],
                "spliced": spliced,
                "life": max(current, 0) + rng.choice([0, 1, 1, 1, 2]),
            }
        )
        keys.append(key)
    journal: list[dict[str, Any]] = []
    for row in rows:  # some keys have rows of earlier attempts, before their last one
        for _ in range(rng.choice([0, 0, 0, 1, 2])):
            earlier_ok = rng.random() < 0.5
            older = {
                **row,
                "ok": earlier_ok,
                "stop": "completed" if earlier_ok else "error",
                "fingerprint": rng.choice(["", row["fingerprint"]]),
            }
            journal.insert(rng.randint(0, len(journal)), older)
        journal.append(row)
    # Some tasks were in flight as the run ended: with a row since they started, or with none.
    markers = [[k, rng.randint(0, len(journal))] for k in keys if rng.random() < 0.25]
    marked = {k for k, _ in markers}
    damaged = [k for k in keys if k not in marked and rng.random() < 0.1]  # one marker a task, as on disk
    out = {
        "rows": journal,
        "tasks": tasks,
        "unread": [k for k in keys if rng.random() < 0.1],
        "markers": markers,
        "damaged": damaged,
        "emits": emitting,
        "emitted": [[key, changes] for key, changes in logs.items()],
    }
    if rng.random() < 0.6:
        out["carries"] = True
    return out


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
