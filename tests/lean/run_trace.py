"""What each run of `Pipeline.run_async` did, noted while it ran, played on the Lean description
of a run and compared with what the code's run did and wrote.

`lean/Contraagent/Pipeline/Pipeline.lean` describes how a run joins the work queue, the flow
driver, the task graph, the logs of its tasks' notices and emitted rows, the spend log, the
arrivals log, the cancels log, the journal and the in-flight markers: `PipelineState.Reachable`
lists its steps.
`Recorder` notes, while a run runs, each such step in the order the run made it, with what the
outside answered in it: each call of the queue (a pass, a task's end, the give-up, and the
`extend` and `cancel` the driver makes) with the events it reported and the answers of its
callbacks; each call of the driver that flow code made and each of its own steps; each task call;
each poll; each notice sent or taken; each emitted row; each reservation and settle of the run
spend cap; each cancel of flow code (`cancel`); the stop of the run (`stop`); each resume. After
each step it reads what the code's run holds: the rows each log gained as the code's readers read
them, the markers written and removed, what the run spent and holds under its cap, and what the
driver answered. `lake exe contraagent-lean pipeline` plays the
steps on `PipelineState` (`lean/Conformance/Pipeline.lean`), and `differences` compares the two.

    CONTRAAGENT_TRACE=<folder> uv run pytest ...   # notes every run of the session too (tests/conftest.py)
    uv run python tests/lean/run_trace.py <folder> # checks the runs noted; needs Lean

The code makes some steps as several of the description's, or one as several, as `lean/README.md`
lists ("The description of a run ... differs from pipeline.py on purpose", and "How it is checked
against the code", which says how each is noted). In brief:

* As the code attaches the driver, the queue's events of each task flow code created before are
  noted in the step of the task call that made it, and of each cancel in the step that cancelled,
  or, of a task whose cancel the cancels log recorded, in the step of the task call that made it;
  the rows the logs gained up to the attach are compared together. An invocation that ends before
  the attach is not played.
* A notice of flow code that the run holds is written as the queue reports its task's start, end
  or deferral, in the step of that event. One held before the attach and written as the code
  attaches, of a task whose end the description reported in an earlier step (the task call's or
  the cancel's), answers its ticket in the step of its `notify` (`told`). The run's reads of a
  notices log at the poll are steps of their own (`readNotices`). A notice of a person from another
  process is a step of its own as the next step begins.
* A poll of the code is one `poll` step for each row it gives the driver; the run's word that a
  task started, given inside the queue's pass, is a `started` step after it.
* A reservation and a settle are steps of the runner's thread, and the row the code appends of
  each once the escrow changed is noted in its step. A reservation whose row cannot be written,
  and a resume that cannot append its charges, are no step.
* The journal row of an agent task's attempt, appended in the runner's thread, is noted in the
  step of the task's end (`done`); the rows of the attempts before the last of one running period
  are left out, and a marker's place is counted without them, so a marker written again at the
  place it held so counted is no change (`_marker_changes`). A marker, written in the runner's
  thread, is noted in the step of the pass that started its task.
* The rows a teardown appends are compared in the resume that follows; files a test changed
  between two invocations are given to the player as found (`found`).
* The driver keeps the result the queue reported of a key the cancels log records, and flow
  code gets the cancel in its place; each result given is noted with the reason the log records
  of its key (`given_json`), as the description keeps it.

Each hook wraps a method of the code by name and does what the method does; they are in place only
while a `Recorder` is entered. Their code is marked as contraagent's own (`_own`), so that a hook in
a task call or a wait is no frame of flow code. A run of more than `LARGEST` tasks, and one that
resumes from another (`resume_from`), are not played.
"""

from __future__ import annotations

import asyncio
import contextlib
import functools
import importlib.util
import json
import os
import sys
import threading
import traceback
import types
from collections.abc import Callable, Iterator
from datetime import UTC, datetime, timedelta
from pathlib import Path
from typing import Any

from pydantic import BaseModel

import contraagent._internal.dispatch.code as code_module
import contraagent._internal.dispatch.flow as flow_module
import contraagent._internal.dispatch.queue as queue_module
import contraagent._internal.execution.run as run_module
import contraagent._internal.pipeline.pipeline as pipeline_module
from contraagent._internal.backends.launch import RunSpend, SpendNotRecorded
from contraagent._internal.dispatch.flowloop import FlowTask
from contraagent._internal.dispatch.task import STOP_ASKED, STOP_DEFERRED, Task, TaskResult, kind_name
from contraagent._internal.execution.journal import Journal
from contraagent._internal.pipeline.graph import Graph, Pending, _writes_output
from contraagent._internal.runs import arrivals as arrivals_log
from contraagent._internal.runs import cancels as cancels_log
from contraagent._internal.runs import emitted as emitted_log
from contraagent._internal.runs import layout
from contraagent._internal.runs import notices as notices_log
from contraagent._internal.runs import spend as spend_log
from contraagent._internal.runs.files import iter_rows
from contraagent.engine import FlowDriver, WorkQueue

#: A time and a length of time in the trace: whole microseconds.
MICRO = 1_000_000


def us(seconds: float | None) -> int | None:
    """A time or a length of time in seconds, in whole microseconds."""
    return None if seconds is None else round(seconds * MICRO)


def wall(when: datetime) -> int:
    """A time of the wall clock in the trace: whole microseconds from 1970 (UTC). A deadline's time
    and the reading of the clock that makes or gives a deadline are noted so, as `now`."""
    return (when - datetime(1970, 1, 1, tzinfo=UTC)) // timedelta(microseconds=1)


def usd(amount: float | None) -> int | None:
    """An amount of USD in millionths."""
    return None if amount is None else round(amount * MICRO)


# --- what the description is told ---------------------------------------------------------


def _box(box: Any) -> dict[str, Any]:
    return {
        "deadlineAt": us(box.deadline_at),
        "deadlineS": us(box.deadline_s),
        "graceS": us(box.grace_s),
        "slackS": us(box.slack_s),
        "finishingKinds": sorted(box.finishing_kinds),
        "flowCall": box.flow_call,
    }


def task_json(task: Task) -> dict[str, Any]:
    """A task as the player reads it (`TaskSpec`)."""
    origin = task.origin
    return {
        "kind": kind_name(task.kind),
        "unit": task.unit,
        "after": list(task.after),
        "claims": list(task.claims),
        "timeBoxes": [_box(b) for b in task.time_boxes],
        "rerunOnResume": bool(task.rerun_on_resume),
        "estimateS": us(task.estimate_s),
        "tailS": us(task.tail_s),
        "priority": round(task.priority * 1000),
        "attempt": task.attempt,
        "id": task.id,
        "key": task.key,
        "origin": {"createdFrom": list(origin.created_from), "givenFrom": list(origin.given_from)} if origin is not None else None,
        "fingerprint": task.fingerprint,
        "fingerprintAtStart": bool(task.fingerprint_at_start),
        "outside": task.outside,
        "fingerprintParts": [[k, str(v)] for k, v in task.fingerprint_parts.items()],
        "cancellable": bool(task.cancellable),
    }


def cause_json(cause: Any) -> dict[str, Any] | None:
    if cause is None:
        return None
    return {"cause": cause.cause, "needS": cause.need_s, "leftS": cause.left_s, "flowCall": cause.flow_call}


def outcome_json(result: TaskResult) -> dict[str, Any]:
    return {
        "ok": bool(result.ok),
        "stop": result.stop,
        "cause": cause_json(result.cause),
        "retryable": bool(result.retryable),
        "question": result.question,
    }


def blank_env() -> dict[str, Any]:
    """What the outside answered in a step, before anything was asked (`EnvSpec`)."""
    return {
        "now": 0,
        "kindCaps": {},
        "capacity": {},
        "asked": [],
        "conflicts": [],
        "starting": [],
        "deferral": {},
        "estimate": {},
        "finishChance": {},
        "fingerprints": [],
        "reads": {},
        "filled": [],
        "task": None,
        "written": "whole",
        "markerUnread": [],
        "arrivalsFail": False,
        "attemptIds": {},
        "beginFails": [],
        "beganWritten": [],
        "placeFails": [],
        "cancelFails": [],
        "deadlineFails": False,
    }


#: The answers of `EnvSpec` held by what they were asked of: written as pairs.
KEYED = ("kindCaps", "capacity", "deferral", "estimate", "finishChance", "reads", "attemptIds")


def env_json(env: dict[str, Any]) -> dict[str, Any]:
    return {**env, **{name: [[k, v] for k, v in env[name].items()] for name in KEYED}}


STEP_FIELDS: dict[str, Any] = {
    "call": None,
    "decl": None,
    "unit": "",
    "asked": None,
    "after": [],
    "parent": None,
    "key": "",
    "stop": "",
    "how": "",
    "flag": False,
    "rows": None,
    "arrivals": None,
    "sources": [],
    "source": None,
    "id": None,
    "outcome": None,
    "waitS": 0,
    "session": "",
    "point": "",
    "attempt": 0,
    "text": "",
    "need": None,
    "cost": None,
    "appending": None,
    "config": None,
    "found": None,
    "same": [],
    "question": None,
    "asks": None,
    "life": 0,
    "written": True,
    "lost": [],
    "handle": None,
    "reason": None,
    "seconds": None,
}


# --- what the code's run holds, as its readers read it --------------------------------------


def journal_row(row: dict[str, Any]) -> dict[str, Any]:
    """A journal row as the player reports it, of what a resume reads."""
    life = run_module.named_life(row)
    return {
        "key": row.get("key"),
        "ok": bool(row.get("ok")),
        "stop": row.get("stop"),
        "fingerprint": row.get("fingerprint", ""),
        "fingerprintParts": dict(sorted((row.get("fingerprint_parts") or {}).items())),
        "outside": row.get("outside", ""),
        "outputOfAfter": row.get("output_of_after", ""),
        "outputOfFile": row.get("output_of_file", ""),
        "notified": bool(row.get("notified")),
        "emittedLife": life,
        "attemptId": row.get("attempt_id", ""),
        "noticesLife": run_module.notices_life(row),
    }


def notice_row(row: dict[str, Any]) -> list[Any]:
    """A row of a notices log as the player writes it (`Conformance.Notices.rowJson`): a row of a
    notice with an id ends with `{"id": id}`."""
    bare = _notice_bare(row)
    if ("sent" in row or "refused" in row) and isinstance(row.get("id"), str):
        return [*bare, {"id": row["id"]}]
    return bare


def _notice_bare(row: dict[str, Any]) -> list[Any]:
    """A row of a notices log as the player writes it, but for its id."""
    if isinstance(row.get("sent"), str):
        sender = row.get("sender", "person")
        if "answers" in row:
            return ["sent", row["sent"], sender, _named(row["answers"])]
        return ["sent", row["sent"]] if sender == "person" else ["sent", row["sent"], sender]
    if "handed" in row:
        return ["handed", row["session"], row["point"], row["handed"]]
    if "refused" in row:
        if "answers" in row:
            return ["refused", row["refused"], row["text"], row.get("length"), _named(row["answers"])]
        return ["refused", row["refused"], row["text"], *([row["length"]] if "length" in row else [])]
    if row.get("closed") is True:
        return ["closed"]
    if row.get("reopened") is True:
        return ["reopened"]
    if "answered" in row:
        return ["answered", row["session"], row["answered"]]
    return ["unknown", row]


def _named(question: Any) -> Any:
    """The question an answer's row names, as the player writes it: `[life, number]`."""
    return [question.get("life"), question.get("number")] if isinstance(question, dict) else question


def emitted_row(row: dict[str, Any]) -> list[Any]:
    """A row of an emitted rows log as the player writes it (`Conformance.Emitted.rowJson`)."""
    if row.get("began") is True:
        return ["began", row["life"], row["fingerprint"]] if row.get("fingerprint") else ["began", row["life"]]
    if row.get("ended") is True:
        return ["ended", row["life"], row["count"]]
    if row.get("asked") is True:
        return ["asked", row["life"], row.get("number"), row.get("attempt"), row.get("session")]
    copied = [row["from"]] if "from" in row else []
    return ["emitted", row.get("life"), row.get("seq"), row.get("attempt"), row.get("session"), *copied]


def marker_of(run_dir: Path, key: str) -> int | None | str:
    """The place the in-flight marker of `key` holds (`journal_rows`); None with no marker, `?`
    for one that does not read."""
    path = run_dir / layout.task_entry(layout.INFLIGHT, key)
    try:
        text = path.read_text(encoding="utf-8")
    except FileNotFoundError:
        return None
    except OSError:
        return "?"
    try:
        rows = json.loads(text).get("journal_rows")
    except (ValueError, AttributeError):
        return "?"
    return rows if isinstance(rows, int) else "?"


class Holding:
    """What the code's run holds of the run directory `run_dir`: the journal, each key's notices
    and emitted rows, the spend log, the arrivals log, the cancels log and each key's marker, as the
    code's readers read them. A read reads again only what the hooks touched since (`touch`), and of a log the
    lines appended since; a full read reads every file."""

    def __init__(self, run_dir: Path) -> None:
        self.run_dir = Path(run_dir)
        self.keys: list[str] = []
        self._logs: dict[Path, tuple[tuple[int, int], int, list[Any]]] = {}
        self._state: dict[str, Any] | None = None
        # What the hooks touched, each with the threads that touched it: a thread's touch stays
        # until a read as a step of that thread ends, for a hook touches a file before its write.
        self._dirty: dict[tuple[str, ...], set[int]] = {}

    def know(self, key: str) -> None:
        if key not in self.keys:
            self.keys.append(key)
            for what in (("notices", key), ("emitted", key), ("inflight", key)):
                self.touch(*what)

    def touch(self, *what: str) -> None:
        """A hook writes the file of `what` (`journal`, `spend`, `arrivals`, `cancels`, or a folder and a
        key)."""
        self._dirty.setdefault(what, set()).add(threading.get_ident())

    def _log(self, path: Path, row_of: Callable[[dict[str, Any]], Any]) -> list[Any]:
        """The rows of a log, as the code's readers read them; of one that grew, those of the lines
        appended since are read."""
        try:
            st = path.stat()
        except FileNotFoundError:
            self._logs.pop(path, None)
            return []
        except OSError as exc:
            return [["unreadable", type(exc).__name__]]
        stamp = (st.st_size, st.st_mtime_ns)
        held = self._logs.get(path)
        if held is not None and held[0] == stamp:
            return held[2]
        start, rows = (held[1], held[2]) if held is not None and st.st_size >= held[0][0] else (0, [])
        try:
            with open(path, "rb") as f:
                f.seek(start)
                data = f.read()
        except OSError as exc:  # a test made it unreadable: what the code reads of it is not compared
            self._logs.pop(path, None)
            return [["unreadable", type(exc).__name__]]
        whole = data.rfind(b"\n") + 1
        lines = [line.decode("utf-8", errors="replace") for line in data[:whole].split(b"\n")[:-1]]
        added = [made for row in iter_rows(lines) if (made := row_of(row)) is not None]
        rows = [*rows, *added]
        self._logs[path] = (stamp, start + whole, rows)
        return rows

    def now(self, *, full: bool = False, notices: bool = False, keep: bool = False) -> dict[str, Any]:
        """What the run holds now: what the hooks touched read again, or, with `full`, everything;
        with `notices`, every key's notices log too (another process may send a notice). With
        `keep`, what the hooks touched stays to be read again: a hook touches a file before the
        step that writes it begins, and a read as the step begins comes before the write."""
        d = self.run_dir
        everything = full or self._state is None or ("all",) in self._dirty
        if full:
            self._logs.clear()
            self._dirty = {}
        state = self._state if self._state is not None and not everything else {"notices": {}, "emitted": {}, "inflight": {}}
        state = {**state, "notices": dict(state["notices"]), "emitted": dict(state["emitted"]), "inflight": dict(state["inflight"])}
        dirty = set(self._dirty)
        if not keep:
            here = threading.get_ident()
            for what in dirty:
                self._dirty[what].discard(here)
                if not self._dirty[what]:
                    del self._dirty[what]

        def due(*what: str) -> bool:
            return everything or what in dirty

        for key in self.keys:
            if due("notices", key) or notices:
                state["notices"].pop(key, None)
                if rows := self._log(notices_log.path_of(d, key), notice_row):
                    state["notices"][key] = rows
            if due("emitted", key):
                state["emitted"].pop(key, None)
                if rows := self._log(emitted_log.path_of(d, key), emitted_row):
                    state["emitted"][key] = rows
            if due("inflight", key):
                state["inflight"].pop(key, None)
                if (m := marker_of(d, key)) is not None:
                    state["inflight"][key] = m
        if due("journal"):
            state["journal"] = self._log(d / layout.JOURNAL, journal_row)
        if due("spend"):
            state["spend"] = self._log(spend_log.path_of(d), _spend_row)
        if due("arrivals"):
            state["arrivals"] = self._log(arrivals_log.path_of(d), _arrival_row)
        if due("cancels"):
            state["cancels"] = self._log(cancels_log.path_of(d), _cancel_row)
        self._state = state
        return state


def _tail(path: Path, row_of: Callable[[dict[str, Any]], Any]) -> dict[str, Any] | None:
    """What follows the last newline of a log: none; a row whole but for its newline; or bytes
    that are no row."""
    try:
        data = Path(path).read_bytes()
    except OSError:
        return None
    tail = data.rsplit(b"\n", 1)[-1]
    if not tail:
        return None
    try:
        row = json.loads(tail.decode("utf-8", errors="replace"))
    except ValueError:
        return {"row": None, "whole": False}
    return {"row": row_of(row) if isinstance(row, dict) else None, "whole": isinstance(row, dict)}


def _spend_row(row: dict[str, Any]) -> dict[str, Any] | None:
    parsed = spend_log._parse(json.dumps(row))
    if parsed is None:
        return None
    key, what, amount, unknown = parsed
    return {"key": key, what: usd(amount), **({"unknown": True} if unknown else {})}


def item_json(item: Any) -> dict[str, Any]:
    """An item of an `Arrivals` as the player writes it (`Conformance.Flow.itemJson`)."""
    notice = {"notice": item.notice} if item.notice is not None else {}
    ask = {"ask": item.ask} if item.ask is not None else {}
    deadline = {"call": item.deadline[0], "deadline": item.deadline[1]} if item.deadline is not None else {}
    return {"key": item.key, "row": item.row, **notice, **ask, **deadline}


def mark_json(mark: Any) -> Any:
    """A mark as the player writes it (`Conformance.Flow.markJson`)."""
    if isinstance(mark, arrivals_log.NoticeMark):
        return {"notice": mark.number}
    if isinstance(mark, arrivals_log.DeadlineMark):
        return {"deadline": mark.number}
    return mark


def _arrival_row(row: dict[str, Any]) -> list[Any] | None:
    parsed = arrivals_log._parse(json.dumps(row))
    return [parsed.call, parsed.arrivals, parsed.place, item_json(parsed.item), mark_json(parsed.mark)] if parsed else None


def _cancel_row(row: dict[str, Any]) -> list[Any] | None:
    parsed = cancels_log._parse(json.dumps(row))
    return [parsed.key, parsed.reason] if parsed else None


def _found_cancel(row: dict[str, Any]) -> dict[str, Any] | None:
    """A row of the cancels log as the player reads a found one (`cancelOfJson`)."""
    parsed = cancels_log._parse(json.dumps(row))
    return {"key": parsed.key, "reason": parsed.reason} if parsed else None


def found_spec(trace: Any, found: dict[str, Any]) -> dict[str, Any]:
    """The files of a run directory as a resume found them, as the player reads them (`FoundSpec`):
    the journal rows by their attempt ids, filtered by the rows the description leaves out when
    the trace is settled."""
    d = trace.run_dir
    log = lambda rows, path, row_of: {"rows": rows, "tail": _tail(path, row_of)}
    return {
        "journal": log(found["journal"], d / layout.JOURNAL, journal_row),
        "notices": [[k, log(rows, notices_log.path_of(d, k), notice_row)] for k, rows in found["notices"].items()],
        "emitted": [[k, log(rows, emitted_log.path_of(d, k), emitted_row)] for k, rows in found["emitted"].items()],
        "spend": log(found["spend"], spend_log.path_of(d), _spend_row),
        "arrivals": log(found["arrivals"], arrivals_log.path_of(d), _arrival_row),
        "cancels": {
            "rows": [{"key": key, "reason": reason} for key, reason in found["cancels"]],
            "tail": _tail(cancels_log.path_of(d), _found_cancel),
        },
        "inflight": [[k, v if isinstance(v, int) else 0] for k, v in found["inflight"].items()],
    }


def delta(before: dict[str, Any], after: dict[str, Any]) -> dict[str, Any]:
    """What the run's files gained from `before` to `after`."""

    def gained(a: list[Any], b: list[Any]) -> list[Any]:
        return b[len(a) :] if b[: len(a)] == a else ["<changed>", *b]

    def keyed(a: dict[str, list[Any]], b: dict[str, list[Any]]) -> dict[str, list[Any]]:
        return {k: g for k in b if (g := gained(a.get(k, []), b[k]))}

    return {
        "journal": gained(before["journal"], after["journal"]),
        "notices": keyed(before["notices"], after["notices"]),
        "emitted": keyed(before["emitted"], after["emitted"]),
        "spend": gained(before["spend"], after["spend"]),
        "arrivals": gained(before["arrivals"], after["arrivals"]),
        "cancels": gained(before["cancels"], after["cancels"]),
        "marked": {k: v for k, v in after["inflight"].items() if before["inflight"].get(k) != v},
        "unmarked": [k for k in before["inflight"] if k not in after["inflight"]],
    }


def merged(a: dict[str, Any], b: dict[str, Any]) -> dict[str, Any]:
    """Two deltas, one after the other."""
    keyed = lambda x, y: {k: [*x.get(k, []), *y.get(k, [])] for k in {**x, **y}}
    return {
        "journal": a["journal"] + b["journal"],
        "notices": keyed(a["notices"], b["notices"]),
        "emitted": keyed(a["emitted"], b["emitted"]),
        "spend": a["spend"] + b["spend"],
        "arrivals": a["arrivals"] + b["arrivals"],
        "cancels": a["cancels"] + b["cancels"],
        "marked": {**a["marked"], **b["marked"]},
        "unmarked": a["unmarked"] + [k for k in b["unmarked"] if k not in a["unmarked"]],
    }


EMPTY_DELTA: dict[str, Any] = {
    "journal": [],
    "notices": {},
    "emitted": {},
    "spend": [],
    "arrivals": [],
    "cancels": [],
    "marked": {},
    "unmarked": [],
}


# --- the steps ------------------------------------------------------------------------------


class Step:
    """One step of a run, as the description makes it: its op and fields, what the outside
    answered in it (`env`), and what the code reported and wrote in it (`answer`, `events`,
    `delta`, `spent`, `held`). `kind`: `driver` for a call of the driver, `queue` for a call of the
    queue, `task` for a step of a running task, `call` for a task call, `notice`, `resume`, or
    `write` for a write of the run in no step of the description, with what it is of (`of`)."""

    def __init__(self, op: str, kind: str, **fields: Any) -> None:
        self.op = op
        self.kind = kind
        self.fields = dict(fields)
        self.env = blank_env()
        self.answer: Any = None
        self.events: list[list[Any]] = []
        self.delta: dict[str, Any] = EMPTY_DELTA
        self.spent = 0
        self.held: dict[str, int] = {}
        self.of: dict[str, Any] = {}
        self.closed = False
        self.dropped = False
        self.thread = threading.get_ident()
        self.started: list[str] = []  # the keys the run told the driver of as started, in a pass
        self.less: dict[str, int] = {}  # of each marker noted here, the rows to count it without (`Settled.less`)
        self.block = False  # compared with the steps before the driver attached, together

    def spec(self) -> dict[str, Any]:
        return {"op": self.op, **STEP_FIELDS, **self.fields, "env": env_json(self.env)}


class RunTrace:
    """The steps of one run directory's invocations, in the order the run made them, and what the
    code held as each invocation ended."""

    def __init__(self, run: Any) -> None:
        self.test = os.environ.get("PYTEST_CURRENT_TEST", "").split(" ")[0]
        self.run_dir = Path(run.dir).resolve()
        self.holding = Holding(run.dir)
        self.steps: list[Step] = []
        self.run = run
        self.queue: WorkQueue | None = None
        self.driver: Any = None
        self.graph: Graph | None = None
        self.configs: list[dict[str, Any]] = []  # each invocation's
        self.states: list[dict[str, Any]] = []  # the code's, as each invocation ended
        self.last = self.holding.now()
        self.attached = False
        self.attaching = False
        self.tearing = False  # the run's teardown runs (`Run.teardown`)
        # The keys whose marker could not be written, could not be removed, or stayed as the task's
        # journal row reached the disk whole and its append raised: the description leaves out each.
        self.unmarkable: set[str] = set()
        self.task_steps: dict[str, Step] = {}  # by task id: the task call that made it
        self.cancel_steps: dict[str, Step] = {}  # by key: the step that cancelled it before the attach
        # The `notify` steps of the notices held before the attach, each with its handle, in order.
        self.held_steps: list[tuple[Step, int]] = []
        self.wiring: Any = None
        # By `Arrivals` id: its reads before the attach that waited, since its last that did not,
        # oldest first, of which the attach woke the last (`woken`).
        self.rewaits: dict[int, list[Step]] = {}
        # The `Arrivals` of `rewaits` whose first read after the attach was given to an earlier one.
        self.remapped: set[int] = set()
        self.max_emitted: dict[str, int | None] = {}
        self.max_asks: dict[str, int | None] = {}
        self.caps: dict[str, tuple[int | None, int | None]] = {}
        self.complete = False
        self.outside: list[str] = []  # what the description does not describe, which the run met
        self.ended: dict[str, Any] | None = None  # the files as the last invocation ended

    def catch_up(self) -> None:
        """What another process or the test wrote since the last read, outside every step: a
        notice a person sent (`contraagent notice send`), a step of its own; anything else, a write
        of no step of the description."""
        if len(self.holding.keys) > CAUGHT:
            return
        now = self.holding.now(notices=True, keep=True)
        found = delta(self.last, now)
        if found == EMPTY_DELTA:
            return
        sent = {k: rows for k, rows in found["notices"].items() if all(len(r) == 2 and r[0] == "sent" for r in rows)}
        made: list[Step] = []
        if {**found, "notices": {k: v for k, v in found["notices"].items() if k not in sent}} == EMPTY_DELTA:
            for key, rows in sent.items():
                for row in rows:
                    step = Step("person", "notice", key=key, text=row[1])
                    step.delta = {**EMPTY_DELTA, "notices": {key: [row]}}
                    made.append(step)
        else:
            step = Step("outside", "write")
            step.of = {"what": "a change of the run's files by another process or by the test"}
            step.delta = found
            made.append(step)
        self.last = now
        for step in made:
            step.closed = True
            step.spent = usd(self.run._spend.spent) or 0
            step.held = {k: usd(v) or 0 for k, v in self.run._spend.held.items()}
            self.steps.append(step)

    def snapshot(self, step: Step) -> None:
        """Read what the run holds now: what it gained since the last read goes to `step`."""
        now = self.holding.now()
        step.delta = merged(step.delta, delta(self.last, now))
        self.last = now
        spend = self.run._spend
        step.spent = usd(spend.spent) or 0
        step.held = {k: usd(v) or 0 for k, v in spend.held.items()}


class Recorder:
    """Notes what every run of `Pipeline.run_async` does while it is entered (`traces`).

    One lock (`lock`) orders the steps: each step holds it while it runs, and the run's escrow of
    the run spend cap waits on it (`RunSpend._changed`), so that a reservation that waits lets
    the others go on. The queue's clock stands still within each step of the queue's thread, so
    that a step reads one time."""

    def __init__(self) -> None:
        self.lock = threading.RLock()
        self.traces: list[RunTrace] = []
        self._local = threading.local()
        self._real: list[tuple[Any, str, Any, bool]] = []
        self._by_dir: dict[Path, RunTrace] = {}
        self.current: RunTrace | None = None
        self.pending: Any = None  # the `Pipeline` whose run begins: its `Run` opens next

    def local_step(self) -> Step | None:
        return getattr(self._local, "step", None)

    def frozen(self) -> float | None:
        return getattr(self._local, "frozen", None)

    @contextlib.contextmanager
    def step(self, op: str, kind: str, **fields: Any) -> Iterator[Step | None]:
        """A step of the current run on this thread: its own, or the one that runs here already
        (a call that the description makes part of it). A call of the driver inside another one's
        step ends that step first: each is a step of the description."""
        trace = self.current
        if trace is None:
            yield None
            return
        with self.lock:
            here = self.local_step()
            if here is not None and not (kind == "driver" and here.kind == "driver"):
                yield here
                return
            if here is not None:  # the outer call of the driver ends its step here
                trace.snapshot(here)
                here.closed = True
            else:
                trace.catch_up()
            step = Step(op, kind, **fields)
            trace.steps.append(step)
            self._local.step = step
            frozen = self.frozen()
            if frozen is None:
                self._local.frozen = queue_module.time.monotonic()  # the queue's clock, as it reads it
            step.env["now"] = us(self._local.frozen)
            try:
                yield step
            finally:
                trace.snapshot(step)
                step.closed = True
                self._local.step = None
                if frozen is None:
                    self._local.frozen = None
                for key in step.started:  # the run told the driver of each start: a step of its own
                    after = Step("started", "driver", key=key)
                    trace.steps.append(after)
                    trace.snapshot(after)
                    after.closed = True

    @contextlib.contextmanager
    def write(self, of: str, **about: Any) -> Iterator[Step | None]:
        """A write of the run's files: in the step that runs on this thread, or else in a step of
        its own (`write`), which the comparison gives to the step of the description it is of."""
        if self.current is None:
            yield None
            return
        with self.lock:
            here = self.local_step()
            if here is not None:
                yield here
                return
            trace = self.current
            with self.step("teardown" if trace.tearing else of, "write") as step:
                assert step is not None
                step.of = about
                yield step

    def _patch(self, owner: Any, name: str, value: Any) -> None:
        own = name in vars(owner)
        self._real.append((owner, name, vars(owner).get(name), own))
        setattr(owner, name, value)

    def __enter__(self) -> Recorder:
        install(self)
        return self

    def __exit__(self, *exc: object) -> None:
        for owner, name, value, own in reversed(self._real):
            if own:
                setattr(owner, name, value)
            else:
                delattr(owner, name)
        self._real = []

    def trace_of(self, run: Any) -> tuple[RunTrace, bool]:
        """The trace of `run`'s directory, and whether it is new."""
        key = Path(run.dir).resolve()
        found = self._by_dir.get(key)
        if found is not None:
            return found, False
        found = RunTrace(run)
        self._by_dir[key] = found
        self.traces.append(found)
        return found, True


#: A run of more tasks than this is not noted: each step reads what the run holds (`Holding`).
#: Of a run of more than `CAUGHT`, a notice another process sends is not looked for at each step.
LARGEST, CAUGHT = 300, 60

#: Why a run is not played: it resumes from another (`resume_from`), which the description does
#: not describe; or it begins with files of an invocation the recorder did not note.
NOT_DESCRIBED = "it resumes from another run (resume_from), which the description does not describe"
NOT_NOTED = "it begins with a run directory that no noted invocation wrote"
TOO_LARGE = f"it has more than {LARGEST} tasks"
NOT_CLOSED = "a notices log could not be closed, which the description's close always does"
NOT_CARRIED = "a copy of a carry could not be appended, which the description's carry under the kind's cap always appends"


_GRAPH_REFUSALS = {
    "is created by flow calls": "two_flow_calls",
    "is used twice": "key_used_twice",
    "both write out/": "same_layout",
    "not a path inside out/": "outside",
    "would both write": "one_writer",
    "already fills in": "filled_before",
}


def _refusal(message: str) -> str | None:
    """The graph's refusal a task call's ValueError says (`GraphRefusal`), None for another."""
    return next((name for part, name in _GRAPH_REFUSALS.items() if part in message), None)


def _size(path: Path) -> int:
    try:
        return path.stat().st_size
    except FileNotFoundError:
        return 0


def _event(name: str, task: Task, fields: dict[str, Any]) -> list[Any] | None:
    """An event of the queue as the player writes it (`Conformance.eventJson`)."""
    if name in ("queued", "duplicate_key_refused"):
        return [name, task.id]
    if name in ("start", "continued"):
        return [name, task.id, fields["attempt"], fields["running"], int(fields["slots"])]
    if name == "asked":
        return ["asked", task.id, fields["question"]]
    if name == "retry":
        return ["retry", task.id, fields["stop"], us(fields["wait_s"])]
    if name == "throttle":
        return ["throttle", task.id, fields["slots"]]
    if name == "deferred":
        c = fields.get("cause")
        return ["deferred", task.id, *((c.cause, c.need_s, c.left_s, c.flow_call) if c is not None else (None, None, None, None))]
    if name == "end":
        return ["end", task.id, fields["attempt"], fields["stop"], fields["ok"]]
    return None


class _Asked:
    """The queue's runner, as it is: what its `config` answers is noted (`kindCap`)."""

    def __init__(self, inner: Any, rec: Recorder) -> None:
        self._inner, self._rec = inner, rec

    def config(self, task: Task) -> Any:
        config = self._inner.config(task)
        step = self._rec.local_step()
        if step is not None:
            step.env["kindCaps"][kind_name(task.kind)] = config.max_concurrent
        return config

    def run(self, task: Task) -> TaskResult:
        return self._inner.run(task)

    def __getattr__(self, name: str) -> Any:
        return getattr(self._inner, name)


def install(rec: Recorder) -> None:
    """Put the recorder's hooks in place. Each wraps a method of the code and does what the
    method does; it notes the step, and reads what the run holds after it."""

    def keyed(path: Any, folder: str) -> str | None:
        """The key whose log of `folder` is at `path`; the file is touched (`Holding.touch`)."""
        trace = rec.current
        if trace is None:
            return None
        p = Path(path).resolve()
        for key in trace.holding.keys:
            if (trace.run_dir / (layout.notices(key) if folder == "notices" else layout.emitted(key))).resolve() == p:
                trace.holding.touch(folder, key)
                return key
        trace.holding.touch("all")
        return None

    def touched(*what: str) -> None:
        if rec.current is not None:
            rec.current.holding.touch(*what)

    # --- the run, its invocations and its resumes

    real_run_async = pipeline_module.Pipeline.run_async

    @functools.wraps(real_run_async)
    async def run_async(self: Any, flow: Any, /, *args: Any, **kwargs: Any) -> Any:
        before = rec.current
        rec.current, rec.pending = None, self
        try:
            return await real_run_async(self, flow, *args, **kwargs)
        finally:
            trace = rec.current
            if trace is not None:
                end_invocation(trace)
            rec.current, rec.pending = before, None

    rec._patch(pipeline_module.Pipeline, "run_async", run_async)

    real_open = run_module.Run._open

    def _open(self: Any, *, fresh: bool, lock: bool, cwd: Any, resumed_from: Any) -> None:
        if not lock or rec.pending is None:
            return real_open(self, fresh=fresh, lock=lock, cwd=cwd, resumed_from=resumed_from)
        rec.pending = None
        trace, new = rec.trace_of(self)
        trace.run = self
        rec.current = trace
        if new:
            if resumed_from is not None:
                trace.outside.append(NOT_DESCRIBED)
            elif not fresh and _has_files(self.dir):
                trace.outside.append(NOT_NOTED)
            real_open(self, fresh=fresh, lock=lock, cwd=cwd, resumed_from=resumed_from)
            trace.last = trace.holding.now(full=True)
            return None
        found = trace.holding.now(full=True)
        if found != trace.last:
            # A test changed the files after the earlier invocation ended: the resume begins with
            # the files as found, which no step of the description reaches.
            step = Step("found", "found", found=found_spec(trace, found))
            step.delta = delta(trace.last, found)
            step.closed = True
            trace.steps.append(step)
            trace.last = found
            trace.outside.append("a test changed the run's files between two invocations: the resume is played from them")
        unread = [k for k in trace.holding.keys if marker_of(trace.run_dir, k) == "?"]
        try:
            with rec.step("resume", "resume") as step:
                assert step is not None
                trace.holding.touch("all")
                step.env["markerUnread"] = unread
                try:
                    real_open(self, fresh=fresh, lock=lock, cwd=cwd, resumed_from=resumed_from)
                except BaseException:
                    # No invocation begins (`Run._open_spend`): what the resume wrote before it
                    # stopped, the next one writes too.
                    step.of["aborted"] = True
                    raise
        except BaseException:
            trace.ended = trace.last
            rec.current = None
            raise
        return None

    rec._patch(run_module.Run, "_open", _open)

    real_close_cut = run_module.Run._close_cut_cancels

    def close_cut_cancels(self: Any) -> list[tuple[str, str]]:
        """The rows a resume writes of the cut attempts of cancelled tasks (`resumeCut`), in its
        step: the attempt id of each is the outside's answer, by the id of its task."""
        written = real_close_cut(self)
        step = rec.local_step()
        if step is not None:
            step.env["attemptIds"].update(dict(written))
        return written

    rec._patch(run_module.Run, "_close_cut_cancels", close_cut_cancels)

    real_graph_init = Graph.__init__

    @functools.wraps(real_graph_init)
    def graph_init(self: Any, *args: Any, **kwargs: Any) -> None:
        real_graph_init(self, *args, **kwargs)
        if rec.current is not None and rec.current.graph is None:
            rec.current.graph = self

    rec._patch(Graph, "__init__", graph_init)

    # --- the run spend cap: its condition waits on the recorder's lock

    real_spend_init = RunSpend.__init__

    @functools.wraps(real_spend_init)
    def spend_init(self: Any, *args: Any, **kwargs: Any) -> None:
        real_spend_init(self, *args, **kwargs)
        self._changed = threading.Condition(rec.lock)

    rec._patch(RunSpend, "__init__", spend_init)

    real_try = RunSpend.try_reserve

    def try_reserve(self: Any, key: str, need: float | None) -> Any:
        with rec.step("reserve", "task", key=key, need=usd(need)):
            return real_try(self, key, need)

    rec._patch(RunSpend, "try_reserve", try_reserve)

    real_reserve = RunSpend.reserve

    def reserve(self: Any, key: str, need: float | None, stopped: Any) -> Any:
        try:
            return real_reserve(self, key, need, stopped)
        except SpendNotRecorded:
            # The reservation is given back and its round does not launch: in the description, a
            # reservation appends its row whole (`lean/README.md`), so it is no step of it.
            trace, here = rec.current, threading.get_ident()
            if trace is not None:
                step = next((s for s in reversed(trace.steps) if s.op == "reserve" and s.thread == here), None)
                if step is not None:
                    step.dropped = True
            raise

    rec._patch(RunSpend, "reserve", reserve)

    real_settle = RunSpend.settle

    def settle(self: Any, key: str, cost: float | None) -> None:
        with rec.step("settle", "task", key=key, cost=usd(cost)):
            real_settle(self, key, cost)

    rec._patch(RunSpend, "settle", settle)

    for name in ("reserved", "charged"):

        def spend_row(
            log: Any, key: str, amount: float, *more: Any, real: Any = getattr(spend_log, name), name: str = name, **marks: Any
        ) -> None:
            with rec.write("spend", key=key, what=name):
                touched("spend")
                real(log, key, amount, *more, **marks)

        rec._patch(spend_log, name, spend_row)

    # --- the notices

    for name in ("take", "ask"):

        def handing(log: Any, session: str, *rest: Any, real: Any = getattr(notices_log, name), name: str = name) -> Any:
            with rec.step(name, "task", key=keyed(log, "notices") or "", session=session, point=rest[0] if rest else "asked"):
                return real(log, session, *rest)

        rec._patch(notices_log, name, handing)

    real_send = notices_log.send

    def send(log: Any, text: str, *, sender: Any, max_notices: Any = None, max_length: Any = None) -> Any:
        key = keyed(log, "notices")
        trace = rec.current
        if trace is not None and key is not None and sender == "flow":
            trace.caps[key] = (max_notices, max_length)
        # A notice of flow code that another than `Pending.notify` sends (a test, as flow code
        # sends it) is a notice of flow code all the same.
        with rec.step("notify" if sender == "flow" else "person", "notice", key=key or "", text=text):
            return real_send(log, text, sender=sender, max_notices=max_notices, max_length=max_length)

    rec._patch(notices_log, "send", send)

    real_notices_notify = notices_log.notify

    def notices_notify(log: Any, notes: Any, **kwargs: Any) -> Any:
        """A write of notices of flow code (`runs.notices.notify`): in the step of the run's
        `notify` or of the event that places them. The caps it is under are the task's."""
        key = keyed(log, "notices")
        trace = rec.current
        if trace is not None and key is not None:
            trace.caps[key] = (kwargs.get("max_notices"), kwargs.get("max_length"))
        return real_notices_notify(log, notes, **kwargs)

    rec._patch(notices_log, "notify", notices_notify)

    for name in ("close", "reopen", "end_line"):

        def changing(log: Any, real: Any = getattr(notices_log, name), name: str = name) -> Any:
            with rec.write("notices", key=keyed(log, "notices"), what=name):
                try:
                    return real(log)
                except OSError:
                    if name == "close" and rec.current is not None:
                        rec.current.outside.append(NOT_CLOSED)
                    raise

        rec._patch(notices_log, name, changing)

    real_notify = pipeline_module._Wiring.notify

    def notify(self: Any, task: Task, text: str, id: str | None) -> int:
        """A notice of flow code (`notify`): it answers its ticket when it has an id; one whose
        append fails changes nothing (`notifyFailed`). One the code holds before the attach gets its
        ticket as the attach places it (`attach`)."""
        with rec.step("notify", "notice", key=task.key, text=text, id=id) as step:
            try:
                handle = real_notify(self, task, text, id)
            except OSError:
                if step is not None:
                    step.op, step.fields = "notifyFailed", {}
                raise
            trace = rec.current
            if step is not None and trace is not None:
                ticket = self._notes[handle].ticket
                step.answer = ticket if id is not None else None
                if not trace.attached and ticket is None:
                    trace.held_steps.append((step, handle))
            return handle

    rec._patch(pipeline_module._Wiring, "notify", notify)

    real_read_notices = pipeline_module._Wiring.read_notices

    def read_notices(self: Any, key: str) -> None:
        """The run's read of a notices log: a step of its own at the poll (`readNotices`), part of
        the step it is made in otherwise."""
        with rec.step("readNotices", "notice", key=key):
            real_read_notices(self, key)

    rec._patch(pipeline_module._Wiring, "read_notices", read_notices)

    real_place = pipeline_module._Wiring.place

    def place(self: Any, task: Task, *, ended: bool) -> None:
        """The run writes the notices it holds for a task: an append that fails is the outside's
        answer of the step it is made in (`placeFails`)."""
        failed = self._run._failures.get(layout.NOTICES, 0)
        real_place(self, task, ended=ended)
        step = rec.local_step()
        if step is not None and self._run._failures.get(layout.NOTICES, 0) > failed:
            step.env["placeFails"].append(task.key)

    rec._patch(pipeline_module._Wiring, "place", place)

    real_wiring_cancel = pipeline_module._Wiring.cancel

    def wiring_cancel(self: Any, key: str, reason: str) -> bool:
        """The run's record of a cancel, part of the step it is made in: one whose append fails is the
        outside's answer of that step (`cancelFails`)."""
        touched("cancels")
        try:
            return real_wiring_cancel(self, key, reason)
        except OSError:
            step = rec.local_step()
            if step is not None:
                step.env["cancelFails"].append(key)
            raise

    rec._patch(pipeline_module._Wiring, "cancel", wiring_cancel)

    real_stop = pipeline_module._Wiring.stop

    def wiring_stop(self: Any) -> None:
        """The stop of the run (`stop`): a step of its own, the first time."""
        if self._stopping or rec.current is None:
            return real_stop(self)
        with rec.step("stop", "driver"):
            return real_stop(self)

    rec._patch(pipeline_module._Wiring, "stop", wiring_stop)

    real_wiring_init = pipeline_module._Wiring.__init__

    def wiring_init(self: Any, *args: Any, **kwargs: Any) -> None:
        real_wiring_init(self, *args, **kwargs)
        if rec.current is not None:
            rec.current.wiring = self

    rec._patch(pipeline_module._Wiring, "__init__", wiring_init)

    # --- the emitted rows

    real_emit = emitted_log.EmittedLog.emit

    def emit(self: Any, row_json: Any, *, max_emitted: Any, attempt: int, session: str) -> Any:
        key = keyed(self.path, "emitted")
        trace = rec.current
        if trace is not None and key is not None:
            trace.max_emitted[key] = max_emitted
        with rec.step("emit", "task", key=key or "", attempt=attempt, session=session):
            return real_emit(self, row_json, max_emitted=max_emitted, attempt=attempt, session=session)

    rec._patch(emitted_log.EmittedLog, "emit", emit)

    # --- the questions and their answers

    real_ask = emitted_log.EmittedLog.ask

    def ask(self: Any, question_json: Any, *, max_asks: Any, attempt: int, session: str) -> Any:
        """A question of a running task (`question`): the outside's answer `same` is the question
        of the life that has its value, which the code answered without appending a row."""
        key = keyed(self.path, "emitted")
        trace = rec.current
        if trace is not None and key is not None:
            trace.max_asks[key] = max_asks
        with rec.step("question", "task", key=key or "", attempt=attempt, session=session) as step:
            size = _size(self.path)
            got = real_ask(self, question_json, max_asks=max_asks, attempt=attempt, session=session)
            if step is not None:
                step.fields["same"] = [got] if isinstance(got, int) and _size(self.path) == size else []
            return got

    rec._patch(emitted_log.EmittedLog, "ask", ask)

    real_hand_answer = notices_log.hand_answer

    def hand_answer(log: Any, session: str, life: int, question: int) -> Any:
        with rec.step("handAnswer", "task", key=keyed(log, "notices") or "", session=session, life=life, question=question):
            return real_hand_answer(log, session, life, question)

    rec._patch(notices_log, "hand_answer", hand_answer)

    real_send_answer = notices_log.send_answer

    def send_answer(log: Any, life: int, question: int, text: str, *, ended: bool = False) -> Any:
        keyed(log, "notices")  # written in the step of the answer, of the poll or of the close
        return real_send_answer(log, life, question, text, ended=ended)

    rec._patch(notices_log, "send_answer", send_answer)

    real_send_mark = pipeline_module._Wiring._send_mark

    def send_mark(self: Any, key: str, number: int, text: str) -> bool:
        """An answer with no value that could not be written: the outside's answer of the step of
        the poll (`written`) or of the close (`lost`)."""
        written = real_send_mark(self, key, number, text)
        step = rec.local_step()
        if step is not None and not written:
            if step.op == "pollAsk":
                step.fields["written"] = False
            elif step.op == "closeAsked":
                step.fields["lost"] = [*step.fields.get("lost", []), key]
        return written

    rec._patch(pipeline_module._Wiring, "_send_mark", send_mark)

    real_poll_ask = pipeline_module._Wiring.poll_ask

    def poll_ask(self: Any, key: str) -> bool:
        with rec.step("pollAsk", "task", key=key):
            return real_poll_ask(self, key)

    rec._patch(pipeline_module._Wiring, "poll_ask", poll_ask)

    real_close_asked = pipeline_module._Wiring.close_asked

    def close_asked(self: Any) -> None:
        assert self.driver is not None
        with rec.step("closeAsked", "driver", flag=bool(self.driver._loop.ready())) as step:
            if step is not None:  # the questions it closes: those the queued tasks wait for, when it closes
                step.answer = [list(q) for q in self._queue._awaited()] if self.closes() else []
            real_close_asked(self)

    rec._patch(pipeline_module._Wiring, "close_asked", close_asked)

    for name in ("begin", "carry", "finish"):

        def living(self: Any, *args: Any, real: Any = getattr(emitted_log.EmittedLog, name), name: str = name, **kwargs: Any) -> Any:
            with rec.write("emitted", key=keyed(self.path, "emitted"), what=name):
                try:
                    return real(self, *args, **kwargs)
                except emitted_log.CarryCut:
                    if rec.current is not None:
                        rec.current.outside.append(NOT_CARRIED)
                    raise

        rec._patch(emitted_log.EmittedLog, name, living)

    real_end_emitted = emitted_log.end_line

    def end_emitted(log: Any) -> None:
        with rec.write("emitted", key=keyed(log, "emitted"), what="end_line"):
            real_end_emitted(log)

    rec._patch(emitted_log, "end_line", end_emitted)

    real_begin_life = run_module.Run._begin_life

    def begin_life(self: Any, task: Task) -> None:
        real_begin_life(self, task)
        step = rec.local_step()
        if step is not None and task.key in self._unbegun:
            step.env["beginFails"].append(task.key)

    rec._patch(run_module.Run, "_begin_life", begin_life)

    # --- the journal and the markers

    real_journal_append = Journal.append

    def journal_append(self: Any, result: TaskResult, on_launch_error: Any = None, *, followed: bool = False) -> Any:
        touched("journal")
        size = _size(self.path)
        rec._local.row = None
        with rec.write("journal", key=result.task.key, id=result.task.id) as step:
            failed = True
            try:
                row = real_journal_append(self, result, on_launch_error, followed=followed)
                failed = False
                return row
            finally:
                made = getattr(rec._local, "row", None)  # the row it made, written or not
                row_id = made.attempt_id if made is not None else ""
                line = getattr(rec._local, "line", 0)
                grew = _size(self.path) - size
                how = "whole" if grew >= line else "none" if grew <= 0 else "line" if grew >= line - 1 else "part"
                if failed and grew >= line and rec.current is not None:
                    # On disk whole, and the append raised: the run keeps the task's marker, the
                    # description removes it (`lean/README.md`, "What stays outside the proofs").
                    rec.current.unmarkable.add(result.task.key)
                if step is not None:
                    _wrote(step, result, row_id, how, getattr(rec._local, "row", None))

    rec._patch(Journal, "append", journal_append)

    real_row_append = Journal._append

    def row_append(self: Any, row: Any, *, followed: bool = False) -> None:
        rec._local.line = len(row.model_dump_json().encode("utf-8")) + 1
        rec._local.row = row
        real_row_append(self, row, followed=followed)

    rec._patch(Journal, "_append", row_append)

    real_taken = Journal.append_row

    def append_row(self: Any, row: Any) -> None:
        touched("journal")
        with rec.write("journal", key=row.key, taken=True):
            real_taken(self, row)

    rec._patch(Journal, "append_row", append_row)

    for name in ("_write_marker", "_unmark"):

        def marking(self: Any, task: Task, *args: Any, real: Any = getattr(run_module.Run, name), name: str = name, **kwargs: Any) -> Any:
            touched("inflight", task.key)
            trace = rec.current
            try:
                return real(self, task, *args, **kwargs)
            except OSError:
                if trace is not None:  # a marker that cannot be written: left out of the description
                    trace.unmarkable.add(task.key)
                raise
            finally:
                path = self.dir / layout.task_entry(layout.INFLIGHT, task.key)
                if name == "_unmark" and trace is not None and (path.exists() or path.is_symlink()):
                    trace.unmarkable.add(task.key)  # one that cannot be removed stays: left out of the description

        rec._patch(run_module.Run, name, marking)

    real_record = run_module.Run._journal_attempt

    def journal_attempt(self: Any, result: TaskResult, *, followed: bool) -> None:
        trace = rec.current
        if trace is None or trace.run is not self:
            return real_record(self, result, followed=followed)
        before = self._failures.get(layout.JOURNAL, 0)
        with rec.write("journal", key=result.task.key, id=result.task.id) as step:
            real_record(self, result, followed=followed)
            if step is not None and self._failures.get(layout.JOURNAL, 0) > before:
                step.of["rowFailed"] = True  # the run's own record: its row could not be written
                if step.kind == "write":
                    step.of.setdefault("written", "none")
        return None

    rec._patch(run_module.Run, "_journal_attempt", journal_attempt)

    real_teardown = run_module.Run.teardown

    def teardown(self: Any) -> None:
        trace = rec.current
        if trace is None or trace.run is not self:
            return real_teardown(self)
        trace.tearing = True
        try:
            return real_teardown(self)
        finally:
            trace.tearing = False

    rec._patch(run_module.Run, "teardown", teardown)

    real_mark = run_module.Run._mark_started

    def mark_started(self: Any, task: Task) -> None:
        with rec.write("marker", key=task.key, id=task.id):
            real_mark(self, task)

    rec._patch(run_module.Run, "_mark_started", mark_started)

    # --- the arrivals log

    real_arrival = pipeline_module._Wiring.arrival

    def arrival(self: Any, row: Any) -> None:
        touched("arrivals")
        lost = (row.call, row.arrivals) in self._lost
        real_arrival(self, row)
        step = rec.local_step()
        if step is not None and not lost and (row.call, row.arrivals) in self._lost:
            step.env["arrivalsFail"] = True

    rec._patch(pipeline_module._Wiring, "arrival", arrival)

    # --- the graph: task calls, and what a resume asks of it

    real_add = Graph.add

    def graph_add(self: Any, spec: Any, *, unit: str, key: str | None, after: Any, **rest: Any) -> Any:
        trace = rec.current
        if trace is None or self is not trace.graph:
            return real_add(self, spec, unit=unit, key=key, after=after, **rest)
        call = self.driver.current if self.driver is not None else None
        other = getattr(spec, "output_of", None)
        decl = {
            "kind": spec.kind,
            "python": spec.executor == "python",
            "outputName": spec.output_name if _writes_output(spec) else None,
            "outputOf": [other.kind, other.output_name] if other is not None else None,
        }
        named = [(a.key if isinstance(a, Pending) else str(a)) for a in after]
        with rec.step("call", "call", call=call.id if call is not None else None, decl=decl, unit=unit, asked=key, after=named) as step:
            assert step is not None
            try:
                pending = real_add(self, spec, unit=unit, key=key, after=after, **rest)
            except ValueError as exc:
                refusal = _refusal(str(exc))
                if refusal is None:
                    step.dropped = True
                step.answer = {"refused": refusal}
                raise
            except BaseException:
                step.dropped = True
                raise
            trace.holding.know(pending.key)
            if len(trace.holding.keys) > LARGEST:  # no longer noted: the run is not played
                trace.outside.append(TOO_LARGE)
                rec.current = None
                return pending
            task = self.task_of(pending._node)
            given = step.of.get("given")
            given = given if given is not None else trace.driver._outbox[-1] if trace.driver is not None and trace.driver._outbox else task
            step.env["task"] = task_json(given)
            step.answer = {"key": pending.key, "after": list(task.after)}
            trace.task_steps[task.id] = step
            return pending

    rec._patch(Graph, "add", graph_add)

    real_reads = Graph.output_reads

    def output_reads(self: Any, task: Task) -> bool:
        reads = real_reads(self, task)
        step = rec.local_step()
        if step is not None:
            step.env["reads"][task.id] = reads
        return reads

    rec._patch(Graph, "output_reads", output_reads)

    real_print = run_module.fingerprint_of

    def fingerprint_of(kind: Any, unit: str, key: str, parts: dict[str, str]) -> str:
        fp = real_print(kind, unit, key, parts)
        step = rec.local_step()
        if step is not None:
            spec = {"kind": kind_name(kind), "unit": unit, "key": key, "parts": [[k, str(v)] for k, v in parts.items()], "fingerprint": fp}
            step.env["fingerprints"].append(spec)
        return fp

    rec._patch(run_module, "fingerprint_of", fingerprint_of)

    install_queue(rec)
    install_driver(rec)


def _wrote(step: Step, result: TaskResult, row_id: str, how: str, row: Any) -> None:
    """The journal row of `result` was appended in `step`, reaching the disk as `how` says."""
    if step.kind == "write":
        step.of.update(id=result.task.id, attempt_id=row_id, written=how)
    step.env["written"] = how if step.env["written"] == "whole" else step.env["written"]
    step.env["attemptIds"][result.task.id] = row_id
    if row is not None and (row.output_of_after or row.output_of_file):
        step.env["filled"].append({"id": result.task.id, "after": row.output_of_after, "file": row.output_of_file})


def _has_files(run_dir: Path) -> bool:
    d = Path(run_dir)
    return (d / layout.JOURNAL).exists() or any((d / layout.NOTICES).glob("*.jsonl")) or any((d / layout.EMITTED).glob("*.jsonl"))


def install_queue(rec: Recorder) -> None:
    """The hooks of the queue: its calls, the events it reports and what its callbacks answer."""

    def traced(queue: WorkQueue) -> bool:
        return rec.current is not None and getattr(queue, "_traced", None) is rec.current

    real_init = WorkQueue.__init__

    @functools.wraps(real_init)
    def __init__(queue: WorkQueue, *args: Any, **kwargs: Any) -> None:
        real_init(queue, *args, **kwargs)
        trace = rec.current
        if trace is None or trace.queue is not None:
            return
        queue._traced = trace  # type: ignore[attr-defined]
        trace.queue = queue
        on_event, on_result, follow_up = queue.on_event, queue._on_result, queue.follow_up

        def event(name: str, task: Task | None, **fields: Any) -> None:
            step = rec.local_step()
            if step is not None and task is not None and (note := _event(name, task, fields)) is not None:
                step.events.append(note)
            on_event(name, task, **fields)

        def result(res: TaskResult, attempt: int) -> None:
            step = rec.local_step()
            if step is not None:
                step.events.append(["result", res.task.id, res.stop, attempt])
            assert on_result is not None
            on_result(res, attempt)

        def finished(res: TaskResult) -> list[Task]:
            step = rec.local_step()
            if step is not None:
                step.events.append(["finished", res.task.id, res.stop])
            return follow_up(res)

        queue.on_event = event
        if on_result is not None:
            queue._on_result = result
        queue.follow_up = finished
        queue.runner = _Asked(queue.runner, rec)
        if queue._estimate_fn is not None:
            estimate = queue._estimate_fn

            def estimated(task: Task) -> float | None:
                answer = estimate(task)
                step = rec.local_step()
                if step is not None:
                    # The description's default estimate is 300 of its unit, the code's 300 s; the
                    # trace's unit is the microsecond, so an estimate the callback does not know is
                    # given as the code's default.
                    step.env["estimate"][task.id] = us(answer if answer is not None else queue_module.DEFAULT_ESTIMATE_S)
                return answer

            queue._estimate_fn = estimated
        if queue._finish_chance_fn is not None:
            chance_of = queue._finish_chance_fn

            def chance(task: Task, within: float, after: float) -> float | None:
                answer = chance_of(task, within, after)
                step = rec.local_step()
                if step is not None:
                    step.env["finishChance"][task.id] = None if answer is None else int(answer * 100)
                return answer

            queue._finish_chance_fn = chance

    rec._patch(WorkQueue, "__init__", __init__)

    for name, op in (("_start_ready", "pass"), ("_give_up", "giveUp")):

        def stepping(queue: WorkQueue, *args: Any, real: Any = getattr(WorkQueue, name), op: str = op) -> Any:
            if not traced(queue):
                return real(queue, *args)
            with rec.step(op, "queue"):
                return real(queue, *args)

        rec._patch(WorkQueue, name, stepping)

    real_done = WorkQueue._on_done

    def on_done(queue: WorkQueue, task: Task, fut: Any) -> None:
        if not traced(queue):
            return real_done(queue, task, fut)
        try:
            res = fut.result()
        except Exception as exc:  # as the queue takes it
            res = TaskResult.launch_failed(task, f"exception: {exc!r}")
        run = rec.current.run if rec.current is not None else None
        failed = set(run._row_failed) if run is not None else set()
        with rec.step("done", "queue", id=task.id, outcome=outcome_json(res)) as step:
            real_done(queue, task, fut)
            assert step is not None
            if run is not None and task.key in run._row_failed and task.key not in failed:
                step.of["rowFailed"] = True  # its journal row could not be written (`Run.record_attempt`)
            for e in step.events:
                if e[0] == "retry" and e[1] == task.id:
                    step.fields["waitS"] = e[3]
        return None

    rec._patch(WorkQueue, "_on_done", on_done)

    def switch(trace: RunTrace, step: Step | None) -> None:
        """As the code attaches the driver: what the queue does from now on goes to `step`, the
        step that made the task it is given, or that cancelled the key it cancels."""
        here = rec.local_step()
        trace.snapshot(here if here is not None else Step("attach", "write"))
        rec._local.step = step

    real_add = WorkQueue.add

    def add(queue: WorkQueue, task: Task) -> bool:
        trace = rec.current
        if traced(queue) and trace is not None and trace.attaching:
            switch(trace, trace.task_steps.get(task.id))
        return real_add(queue, task)

    rec._patch(WorkQueue, "add", add)

    real_cancel = WorkQueue.cancel

    def cancel(queue: WorkQueue, key: str) -> bool:
        trace = rec.current
        if traced(queue) and trace is not None and trace.attaching:
            step = trace.cancel_steps.get(key)
            if step is None:  # a cancel the log recorded: in the step of the task call that gave the task
                task = next((t for t in queue._queued.values() if t.key == key), None)
                step = trace.task_steps.get(task.id) if task is not None else None
            switch(trace, step)
        return real_cancel(queue, key)

    rec._patch(WorkQueue, "cancel", cancel)

    real_extend = WorkQueue.extend

    def extend(queue: WorkQueue, tasks: Any) -> None:
        tasks = list(tasks)
        step = rec.local_step()
        if traced(queue) and step is not None and step.op == "call" and len(tasks) == 1:
            step.of["given"] = tasks[0]
        return real_extend(queue, tasks)

    rec._patch(WorkQueue, "extend", extend)

    real_deferral = WorkQueue._deferral

    def deferral(queue: WorkQueue, task: Task) -> Any:
        why = real_deferral(queue, task)
        step = rec.local_step()
        # The run's own deferral (`run_spend`) the description makes of its run spend cap.
        if traced(queue) and step is not None and why is not None and why.cause is not None and why.cause.cause != "run_spend":
            step.env["deferral"][task.id] = cause_json(why.cause)
        return why

    rec._patch(WorkQueue, "_deferral", deferral)

    real_starting = WorkQueue._starting

    def starting(queue: WorkQueue, task: Task) -> Task:
        given = real_starting(queue, task)
        step = rec.local_step()
        if traced(queue) and step is not None:
            parts = [[k, str(v)] for k, v in given.fingerprint_parts.items()]
            answer = {"id": task.id, "fingerprint": given.fingerprint, "outside": given.outside, "fingerprintParts": parts}
            step.env["starting"].append(answer)
        return given

    rec._patch(WorkQueue, "_starting", starting)

    real_conflicts = WorkQueue._conflicts

    def conflicts(queue: WorkQueue, task: Task, other: Task) -> bool:
        answer = real_conflicts(queue, task, other)
        step = rec.local_step()
        if traced(queue) and step is not None and answer:
            step.env["conflicts"].append([task.id, other.id])
        return answer

    rec._patch(WorkQueue, "_conflicts", conflicts)

    real_capacity = WorkQueue._capacity

    def capacity(queue: WorkQueue, name: str, held: int) -> int:
        answer = real_capacity(queue, name, held)
        step = rec.local_step()
        if traced(queue) and step is not None:
            if isinstance(queue._entry(name), int):
                step.env["capacity"][name] = answer
            else:
                step.env["asked"].append({"name": name, "held": held, "allowed": answer})
        return answer

    rec._patch(WorkQueue, "_capacity", capacity)

    real_time = queue_module.time

    class Clock:
        """The queue's clock: it stands still within a step."""

        def monotonic(self) -> float:
            frozen = rec.frozen()
            return frozen if frozen is not None else real_time.monotonic()

        def __getattr__(self, name: str) -> Any:
            return getattr(real_time, name)

    rec._patch(queue_module, "time", Clock())


def install_driver(rec: Recorder) -> None:
    """The hooks of the driver: a driver of the run's own class that notes each call the
    description makes a step, as `tests/lean/flow_scenarios.py` notes them."""

    def call_id(driver: Any) -> str | None:
        call = driver.current
        return call.id if call is not None else None

    class TracedDriver(FlowDriver):
        def __init__(self, *args: Any, **kwargs: Any) -> None:
            answer = kwargs.get("answer")
            if answer is not None:
                kwargs["answer"] = self._answered_by(answer)
            super().__init__(*args, **kwargs)
            self._quiet = False
            if rec.current is not None:
                rec.current.driver = self
            # The clock's last reading, which the step that read it notes as `now`.
            self._read: datetime | None = None
            clock = self._clock

            def read() -> datetime:
                self._read = clock()
                return self._read

            self._clock = read

        def _answered_by(self, answer: Any) -> Any:
            def answered(item: Any, result: TaskResult) -> Any:
                with rec.step("waited", "driver", call=call_id(self), stop=result.stop, flag=self._past()) as step:
                    if step is not None:
                        step.answer = False
                return answer(item, result)

            return answered

        def _past(self) -> bool:
            return bool(self.past_grace is not None and self.past_grace())

        def _cancel(self, call: Any, own: bool) -> Any:
            with rec.step("waited", "driver", call=call_id(self), stop=STOP_DEFERRED, flag=True) as step:
                if step is not None:
                    step.answer = True
                return super()._cancel(call, own)

        def _give_next(self) -> None:
            key = self._kept[0] if self._kept else (self._replayed[0][2] if self._replayed else self._results[0]).result.task.key
            with rec.step("give", "driver") as step:
                if step is not None:
                    step.answer = key
                super()._give_next()

        def emitted(self, key: str) -> None:
            with rec.step("poll", "task", key=key):
                super().emitted(key)

        def iterate(self, item: Any) -> Any:
            task = self._waits_for(item)
            with rec.step("iterate", "driver", call=call_id(self), key=task.key) as step:
                rows = super().iterate(item)
                if step is not None:
                    step.answer = rows.id
                return rows

        def _next_row(self, rows: Any) -> Any:
            with rec.step("nextRow", "driver", call=call_id(self), rows=rows.id) as step:
                try:
                    got = super()._next_row(rows)
                except RuntimeError:
                    if step is not None:
                        step.answer = "refused"
                    raise
                if step is not None:
                    step.answer = "ended" if got is None else got if isinstance(got, int) else "waits"
                return got

        def _close_rows(self, rows: Any) -> None:
            with rec.step("closeRows", "driver", rows=rows.id):
                super()._close_rows(rows)

        def iterate_asks(self, item: Any) -> Any:
            task = self._waits_for(item)
            with rec.step("iterateAsks", "driver", call=call_id(self), key=task.key) as step:
                asks = super().iterate_asks(item)
                if step is not None:
                    step.answer = asks.id
                return asks

        def _next_ask(self, asks: Any) -> Any:
            with rec.step("nextAsk", "driver", call=call_id(self), asks=asks.id) as step:
                try:
                    got = super()._next_ask(asks)
                except RuntimeError:
                    if step is not None:
                        step.answer = "refused"
                    raise
                if step is not None:
                    step.answer = "ended" if got is None else got if isinstance(got, int) else "waits"
                return got

        def _close_asks(self, asks: Any) -> None:
            with rec.step("closeAsks", "driver", asks=asks.id):
                super()._close_asks(asks)

        def _answer_question(self, key: str, number: int, answer: Any) -> None:
            """An answer of flow code (`answer`), with the text the run writes of it; one that the
            run could not write, or whose value it refused, changes nothing (`answerFailed`)."""
            text = answer.model_dump_json(by_alias=True) if isinstance(answer, BaseModel) else ""
            with rec.step("answer", "driver", key=key, question=number, text=text) as step:
                try:
                    super()._answer_question(key, number, answer)
                except RuntimeError:  # the driver refuses it
                    if step is not None:
                        step.answer = False
                    raise
                except Exception:
                    if step is not None:
                        step.op, step.answer = "answerFailed", None
                    raise
                if step is not None:
                    step.answer = True

        def started(self, key: str) -> None:
            step = rec.local_step()
            if step is not None and step.kind == "queue":  # a step of its own, after the pass
                step.started.append(key)
                return super().started(key)
            with rec.step("started", "driver", key=key):
                super().started(key)
            return None

        def _source(self, source: Any) -> dict[str, Any]:
            if isinstance(source, flow_module.EmittedRows):
                return {"rows": source.id, "result": None}
            if isinstance(source, flow_module.SentNotice):
                return {"rows": None, "result": None, "outcome": source.key, "place": source._place}
            if isinstance(source, flow_module.Asks):
                return {"rows": None, "result": None, "asks": source.key}
            if isinstance(source, flow_module.Deadline):
                return {"rows": None, "result": None, "deadline": source._call_id, "place": source._number}
            return {"rows": None, "result": self._waits_for(source).key}

        def deadline(self, seconds: float) -> Any:
            # The seconds and the clock's reading in microseconds, so that the description's time,
            # their sum, is the code's; null when no deadline is made, as when its row is not written.
            length = timedelta(seconds=seconds) // timedelta(microseconds=1)
            with rec.step("deadline", "driver", call=call_id(self), seconds=length) as step:
                self._read = None
                try:
                    made = super().deadline(seconds)
                except OSError:
                    if step is not None:
                        step.env["deadlineFails"] = True
                    raise
                finally:
                    if step is not None and self._read is not None:
                        step.env["now"] = wall(self._read)
                if step is not None:
                    step.answer = wall(made.time)
                return made

        def _tick(self) -> bool:
            with rec.step("clock", "driver") as step:
                self._read = None
                try:
                    return super()._tick()
                finally:
                    if step is not None and self._read is not None:
                        step.env["now"] = wall(self._read)

        def _due_recorded(self) -> bool:
            with rec.step("dueRecorded", "driver"):
                return super()._due_recorded()

        def _await_outcome(self, sent: Any) -> Any:
            # The step is noted as the wait begins: the outcome when the run knows it, else null.
            with rec.step("awaitOutcome", "driver", call=call_id(self), handle=sent._handle) as step:
                if step is not None:
                    step.answer = self._outcome_of(sent._handle)
            return (yield from super()._await_outcome(sent))

        def arrivals(self, *sources: Any) -> Any:
            try:
                spec = [self._source(s) for s in sources]
            except TypeError:
                return super().arrivals(*sources)
            with rec.step("arrivals", "driver", call=call_id(self), sources=spec) as step:
                try:
                    return super().arrivals(*sources)
                finally:
                    if step is not None and self._arrivals:
                        step.answer = self._arrivals[-1]._id

        def _add_source(self, made: Any, source: Any) -> None:
            with rec.step("addSource", "driver", arrivals=made._id, source=self._source(source)):
                super()._add_source(made, source)

        def _next_arrival(self, made: Any) -> Any:
            trace = rec.current
            reads = trace.rewaits.pop(made._id, None) if trace is not None else None
            got = self._traced_next_arrival(made)
            step = trace.steps[-1] if trace is not None and trace.steps else None
            if trace is None or not reads or step is None or step.op != "nextArrival":
                return got
            if not isinstance(step.answer, dict):
                _left_reads(trace, made._id, reads)
                return got
            # A read before the attach gave it: first an outcome, or a question of a skipped task,
            # which the description gives at the first read after the step that made it known
            # there; then each item the code gives after it, at the next read that waited.
            first = made._id not in trace.remapped
            if first and step.answer.get("notice") is None and step.answer.get("ask") is None:
                return got
            known = _known_at(trace, step.answer) if first else -1
            at = next((n for n, r in enumerate(reads) if trace.steps.index(r) > known), None)
            if at is None:
                return got
            waited = reads[at]
            waited.answer, step.dropped = step.answer, True
            waited.delta = merged(waited.delta, step.delta)
            if reads[at + 1 :]:
                trace.rewaits[made._id] = reads[at + 1 :]
                trace.remapped.add(made._id)
            else:
                trace.remapped.discard(made._id)
            return got

        def _traced_next_arrival(self, made: Any) -> Any:
            with rec.step("nextArrival", "driver", call=call_id(self), arrivals=made._id) as step:
                try:
                    got = super()._next_arrival(made)
                except RuntimeError:
                    if step is not None:
                        step.answer = "refused"
                    raise
                if step is not None:
                    if got is None:
                        step.answer = "ended"
                    elif isinstance(got, asyncio.Future):
                        step.answer = "waits"
                    else:
                        step.answer = item_json(made._taken[-1])
                return got

        def _close_arrivals(self, made: Any) -> None:
            trace = rec.current
            if trace is not None and made._id in trace.rewaits:
                _left_reads(trace, made._id, trace.rewaits.pop(made._id))
            with rec.step("closeArrivals", "driver", arrivals=made._id):
                super()._close_arrivals(made)

        def _make_task(self, coro: Any, *, name: str | None = None, context: Any = None) -> Any:
            with rec.step("create", "driver") as step:
                task = super()._make_task(coro, name=name, context=context)
                if step is not None and self._made is not None:
                    step.answer = self._made.id
                    step.fields["parent"] = self._made.parent.id if self._made.parent is not None else None
                return task

        def _waiting(self, item: Any) -> Any:
            # The step is noted as the wait begins; what the wait does before it suspends changes
            # the driver alone (a wait gives the queue no task the description holds).
            task = self._waits_for(item)
            with rec.step("wait", "driver", call=call_id(self), key=task.key) as step:
                if step is not None:
                    step.answer = task.key in self.done
            return (yield from super()._waiting(item))

        def _task_done(self, call: Any, task: Any) -> None:
            if call.state != "running" or rec.current is None:
                return super()._task_done(call, task)
            how = "cancelled" if task.cancelled() else "raised" if task.exception() is not None else "returned"
            with rec.step("ended", "driver", call=call.id, how=how) as step:
                super()._task_done(call, task)
                if step is not None:
                    step.answer = call.state
            return None

        def _close_stuck(self) -> bool:
            with rec.step("closeStuck", "driver", flag=bool(self._loop.ready())) as step:
                closed = super()._close_stuck()
                if step is not None:
                    step.answer = closed
                return closed

        def _end_stuck(self) -> None:
            with rec.step("endStuck", "driver", flag=bool(self._loop.ready())):
                super()._end_stuck()

        def _cancel_rest(self) -> None:
            with rec.step("cancelRest", "driver"):
                self._quiet = True
                try:
                    super()._cancel_rest()
                finally:
                    self._quiet = False

        def _close_rest(self) -> None:
            with rec.step("closeRest", "driver"):
                super()._close_rest()

        def _note_cancel(self, key: str, step: Step | None, was: str | None) -> None:
            """Before the attach, a cancel that this step recorded: the queue's events of it, as the
            code attaches, are this step's. Of a key recorded before, they are the task call's."""
            trace = rec.current
            if self._queue is None and trace is not None and step is not None and was is None and self._cancel_of(key) is not None:
                trace.cancel_steps[key] = step

        def cancel(self, key: str, reason: str) -> bool:
            """A cancel of flow code (`cancel`): it answers `recorded`, `late`, `stopping` or `failed`."""
            with rec.step("cancel", "driver", key=key, reason=reason) as step:
                was = self._cancel_of(key)
                try:
                    told = super().cancel(key, reason)
                except OSError:
                    if step is not None:
                        step.answer = "failed"
                    raise
                self._note_cancel(key, step, was)
                if step is not None:
                    wiring = rec.current.wiring if rec.current is not None else None
                    late = wiring is not None and wiring.late(key)
                    step.answer = "recorded" if told else "late" if late else "stopping"
                return told

        def _cancel_task(self, key: str) -> None:
            was = self._cancel_of(key)
            super()._cancel_task(key)
            self._note_cancel(key, rec.local_step(), was)

        def attach(self, queue: Any) -> None:
            trace = rec.current
            if trace is None:
                return super().attach(queue)
            # The `Asks` that wait as the queue takes the tasks of the outbox: one the attach feeds
            # with a question of a task a resume skipped got it as the description's task call gives
            # the task to the queue, before its read; its read is noted with the question it got.
            waiting = {asks._id: asks._taken for asks in self._asks if asks._waits()}
            merging = [made for made in self._arrivals if made._waits()]
            with rec.lock:
                trace.snapshot(Step("attach", "write"))  # nothing is written between steps
                trace.attaching = True
                try:
                    super().attach(queue)
                    for step in reversed(trace.steps):  # the last read of each `Asks` that waits
                        if step.op != "nextAsk" or step.fields["asks"] not in waiting:
                            continue
                        asks, taken = self._asks[step.fields["asks"]], waiting.pop(step.fields["asks"])
                        if step.answer == "waits" and not asks._waits() and asks._taken > taken:
                            step.answer = taken
                finally:
                    here = rec.local_step()
                    if here is not None:
                        trace.snapshot(here)
                    rec._local.step = None
                    trace.attaching = False
                    trace.attached = True
                    for step in reversed(trace.steps):  # of this invocation
                        if step.op in ("end", "resume"):
                            break
                        step.block = True
                    told(trace)
                    woken(trace, [made._id for made in merging if not made._waits()])
            return None

    class Told(FlowTask):  # pyright: ignore[reportMissingTypeArgument]
        """A flow call's Task that tells when it is cancelled."""

        def cancel(self, msg: Any = None) -> bool:
            trace = rec.current
            driver = trace.driver if trace is not None else None
            if driver is not None and not self.done() and not driver._quiet:
                call = next((c for c in driver.calls.values() if c.task is self), None)
                if call is not None:
                    with rec.step("cancelled", "driver", call=call.id):
                        return super().cancel(msg)
            return super().cancel(msg)

    rec._patch(pipeline_module, "FlowDriver", TracedDriver)
    rec._patch(flow_module, "FlowTask", Told)


def told(trace: RunTrace) -> None:
    """What the notices that the code held before the attach and wrote as it attached answer: of a
    task whose end the description reported in an earlier step than the notice's `notify` (the
    task call's or the cancel's), the description wrote the notice in that `notify` and read the
    log, so the `notify` answers its ticket, when it has an id, and each wait for its outcome
    before the attach answers the outcome."""
    held, trace.held_steps = trace.held_steps, []
    graph, wiring = trace.graph, trace.wiring
    if graph is None or wiring is None:
        return
    for step, handle in held:
        note = wiring._notes[handle]
        node = graph._by_key.get(note.key)
        if note.ticket is None or node is None:
            continue
        task_id = graph.task_of(node).id
        at = trace.steps.index(step)
        if not any(e[0] in ("end", "deferred") and e[1] == task_id for s in trace.steps[:at] for e in s.events):
            continue
        if note.id is not None:
            step.answer = note.ticket
        for later in trace.steps[at + 1 :]:
            if later.op == "awaitOutcome" and later.fields.get("handle") == handle and later.answer is None:
                later.answer = wiring.outcome_of(handle)


def woken(trace: RunTrace, ids: list[int]) -> None:
    """The `Arrivals` that waited as the code attached and that the attach woke, as it wrote the
    notices the code held or gave the questions of a task a resume skipped: the reads of each
    before the attach waited since its last read that did not, and the description, which wrote
    the notices in their `notify` and gave the questions as the task call gave the task to the
    queue, gave the outcome or the question the code gives at the next read (`_next_arrival`) at
    the first of them after that step, and each item the code gives after it, at the next of them
    while some are left: a read before the attach waited for the outcome, as the record put it
    first, where the description gave it and went on. Each such read of the code is then no step of
    its own, and the reads left once the code gives nothing more are left out (`_left_reads`)."""
    for made in ids:
        reads: list[Step] = []
        for step in reversed(trace.steps):
            if step.op in ("end", "resume"):
                break
            if step.op == "nextArrival" and step.fields.get("arrivals") == made:
                if step.answer != "waits":
                    break
                reads.insert(0, step)
        if reads:
            trace.rewaits[made] = reads


def _left_reads(trace: RunTrace, made: int, reads: list[Step]) -> None:
    """The reads before the attach that waited and that no item the code gave after the attach was
    given to, once the code's next read gives none or flow code closes the `Arrivals`: when an
    earlier one was given an item, they are dropped, for the description gave flow code that item
    at the earlier read, and flow code, which went on from it, made no such read."""
    if made in trace.remapped:
        for read in reads:
            read.dropped = True
    trace.remapped.discard(made)


def _known_at(trace: RunTrace, item: dict[str, Any]) -> int:
    """The place in `trace.steps` of the step of the current invocation that made `item` known to
    the description: of an outcome, the `notify` of its notice, by the notice's place among those
    flow code sent its task; of a question, the task call of its task. -1 when none is found."""
    start = max((i for i, s in enumerate(trace.steps) if s.op in ("end", "resume")), default=-1)
    key, notice = item.get("key"), item.get("notice")
    sent = 0
    for i in range(start + 1, len(trace.steps)):
        step = trace.steps[i]
        if notice is not None and step.op == "notify" and step.fields.get("key") == key:
            if sent == notice:
                return i
            sent += 1
        if notice is None and step.op == "call" and isinstance(step.answer, dict) and step.answer.get("key") == key:
            return i
    return -1


def end_invocation(trace: RunTrace) -> None:
    """What the run holds as an invocation ends, and the configuration it ran with. An invocation
    that ended before the code attached the driver (its routing or its preflight raised) is no
    step of the description, which describes a run from the attach on."""
    graph, queue, run = trace.graph, trace.queue, trace.run
    if not trace.attached:
        for step in reversed(trace.steps):
            if step.op in ("end", "resume"):
                break
            step.dropped = True
        trace.outside.append("an invocation ended before the driver attached")
        trace.queue, trace.driver, trace.graph = None, None, None
        trace.ended = trace.holding.now(full=True)
        trace.last = trace.ended
        if not trace.configs:  # the run begins at the next invocation, as a run of no file would
            trace.outside.append(NOT_NOTED)
        return
    emits, carry = [], []
    if graph is not None:
        for node in graph.nodes:
            trace.holding.know(node.key)
            task = graph.task_of(node)
            if graph.emits(task):
                emits.append(node.key)
                if run._carry_of is not None:  # the kind's word on carrying, and the cap a carry copies under
                    carries, cap = run._carry_of(task)
                    if carries:
                        carry.append(node.key)
                    trace.max_emitted.setdefault(node.key, cap)
    state = trace.holding.now(full=True)
    trace.ended = state
    if trace.driver is not None:
        state = {**state, "driver": driver_state(trace.driver, trace)}
        wiring = trace.wiring
        if wiring is not None and any(note.id is not None for note in wiring._notes):
            state["driver"]["notes"] = notes_state(trace, wiring)
    spend = run._spend
    trace.states.append({**state, "spent": usd(spend.spent) or 0, "held": {k: usd(v) or 0 for k, v in spend.held.items()}})
    box = queue.time_box if queue is not None else None
    trace.configs.append(
        {
            "queue": {
                "maxConcurrent": queue.max_concurrent if queue is not None else 1,
                "timeBox": _box(box) if box is not None else None,
                "retryOn": sorted(queue.retry_on) if queue is not None else [],
                "throttleOn": sorted(queue.throttle_on) if queue is not None else [],
                "throttleS": us(queue.throttle_s) if queue is not None else 0,
                "overdueS": us(queue.overdue_s) if queue is not None else 0,
            },
            "emits": emits,
            "maxEmitted": [[k, v] for k, v in trace.max_emitted.items()],
            "maxAsks": [[k, v] for k, v in trace.max_asks.items()],
            "carryEmitted": carry,
            "maxNotices": [[k, c[0]] for k, c in trace.caps.items()],
            "maxLength": [[k, c[1]] for k, c in trace.caps.items()],
            "maxRunSpend": usd(spend.cap),
        }
    )
    trace.queue, trace.driver, trace.graph = None, None, None
    trace.attached = False
    trace.task_steps, trace.cancel_steps, trace.held_steps, trace.wiring, trace.rewaits = {}, {}, [], None, {}
    trace.remapped = set()
    trace.steps.append(Step("end", "end"))
    trace.complete = True


def notes_state(trace: RunTrace, wiring: Any) -> list[list[Any]]:
    """Each notice flow code sent in the invocation, `[key, id, ticket, outcome]`, the outcome its
    ticket has in the whole of its key's notices log as it is (`outcomeOf`)."""
    out: list[list[Any]] = []
    for note in wiring._notes:
        outcome = None
        if note.ticket is not None:
            outcome = notices_log.read(notices_log.path_of(trace.run_dir, note.key)).outcome(note.ticket)
        out.append([note.key, note.id, note.ticket, outcome])
    return out


def given_json(trace: RunTrace, key: str, result: TaskResult) -> list[Any]:
    """A result the driver gave the flow code, as the player writes it (`givenJson`): its key and
    the stop the queue reported, and of a key the cancels log records, the reason."""
    reason = trace.wiring.cancel_of(key) if trace.wiring is not None else None
    return [key, result.stop] if reason is None else [key, result.stop, reason]


def driver_state(driver: Any, trace: RunTrace) -> dict[str, Any]:
    """The driver's state that the description holds too."""
    return {
        "given": [given_json(trace, k, r) for k, r in driver.done.items()],
        "rowsGiven": dict(driver._rows_given),
        "calls": [[c.id, c.state] for c in driver.calls.values()],
        "rows": [[r.id, r.key, list(r.numbers), r.state] for r in driver._emitted_rows],
        "arrivalsMade": [
            [m._id, m._call.id, m._number, [item_json(i) for i in m._taken], m._follows, m.state, m._waits()] for m in driver._arrivals
        ],
        "asksGiven": dict(driver._asks_given),
        "asksMade": [[a._id, a.key, list(a.numbers), a.state, a._waits()] for a in driver._asks],
        "answered": [[key, number] for key, number in driver._answered],
    }


# --- the steps of the description, and the comparison ------------------------------------------


class Settled:
    """A trace's steps as the description makes them (`steps`, the writes of no step given to
    the step they are of), the ids of the journal rows the description leaves out (`left_out`:
    of the attempts before the last of one running period), and the writes that are of no step
    of the description (`outside`).

    `less`: of each key, how many rows the journal gained between the pass that started its task
    and the marker the runner's thread wrote as the task began to run, which the description writes
    in that pass: the marker's place is compared less those rows (`lean/README.md`, "What stays
    outside the proofs").
    """

    def __init__(self, trace: RunTrace) -> None:
        self.trace = trace
        self.steps: list[Step] = []
        self.left_out: set[str] = set()
        self.outside: list[str] = list(trace.outside)
        self.less: dict[str, int] = {}
        pending: dict[str, list[Step]] = {}
        aborted: Step | None = None
        # The teardown's writes of each invocation (the notices logs it closes): the resume that
        # follows makes them in the description, and the state as the invocation ended is
        # compared without them.
        torn: dict[str, Any] = EMPTY_DELTA
        self.torn: list[dict[str, Any]] = []
        for step in trace.steps:
            if step.dropped:
                continue
            if step.op == "teardown":
                torn = merged(torn, step.delta)
                continue
            if step.op == "end":
                self.torn.append(torn)
            if step.op == "resume" and step.of.get("aborted"):
                aborted = step
                continue
            if step.op == "resume":
                step.delta = merged(merged(torn, aborted.delta if aborted is not None else EMPTY_DELTA), step.delta)
                if aborted is not None:  # the rows it wrote before it stopped have their attempt ids
                    step.env["attemptIds"] = {**aborted.env["attemptIds"], **step.env["attemptIds"]}
                torn, aborted = EMPTY_DELTA, None
            if step.kind == "write":
                self._write(step, pending)
                continue
            if step.op == "done":
                self._done(step, pending.pop(step.fields["id"], []))
            self.steps.append(step)
        for rows in pending.values():  # rows of an attempt whose end no step of the queue heard
            self.left_out.update(r.of.get("attempt_id", "") for r in rows)
            self.outside.append(f"{len(rows)} journal rows of an attempt the queue never heard end")
        journal = trace.states[-1]["journal"] if trace.states else []
        self._kept = [row["attemptId"] not in self.left_out for row in journal]

    def _write(self, step: Step, pending: dict[str, list[Step]]) -> None:
        of = step.op
        if of == "journal" and not step.of.get("taken"):
            pending.setdefault(step.of.get("id", ""), []).append(step)
            return
        target: Step | None = None
        if of == "marker":
            started = next(
                (
                    i
                    for i in range(len(self.steps) - 1, -1, -1)
                    if any(e[0] == "start" and e[1] == step.of.get("id") for e in self.steps[i].events)
                ),
                None,
            )
            target = self.steps[started] if started is not None else None
            if started is not None:  # the rows the journal gained since the pass that started the task
                gained = sum(len(s.delta["journal"]) for s in self.steps[started + 1 :])
                self.less[step.of.get("key", "")] = gained
                target.less[step.of.get("key", "")] = gained
        elif of == "spend":
            key = step.of.get("key")
            target = next(
                (
                    s
                    for s in reversed(self.steps)
                    if s.op in ("reserve", "settle") and s.fields.get("key") == key and s.thread == step.thread
                ),
                None,
            )
        if target is not None:
            target.delta = merged(target.delta, step.delta)
        elif step.delta != EMPTY_DELTA:
            self.outside.append(f"a write of the {of} log in no step of the description ({step.of})")

    def _done(self, step: Step, rows: list[Step]) -> None:
        """The end of a running task: the journal row of its result, appended in the runner's
        thread, is noted here; the rows of the attempts before it are left out. A result that is
        deferred or `asked` has no row, so every row of the running period is left out."""
        if step.of.get("rowFailed") and not rows and not step.delta["journal"]:
            # The run's own record says the row could not be written, and no row reached the file.
            step.env["written"] = "none"
        if rows and step.fields["outcome"]["stop"] not in (STOP_DEFERRED, STOP_ASKED) and not step.delta["journal"]:
            last = rows.pop()
            step.delta = merged(last.delta, step.delta)
            step.env["written"] = last.of.get("written", "whole")
            step.env["attemptIds"] = {**last.env["attemptIds"], **step.env["attemptIds"]}
            step.env["filled"] = [*last.env["filled"], *step.env["filled"]]
        self.left_out.update(r.of.get("attempt_id", "") for r in rows)

    def _found(self, found: dict[str, Any]) -> dict[str, Any]:
        """Found files, with the journal rows the description leaves out left out, and markers
        placed without them."""
        journal = found["journal"]
        rows = [_lean_input(r) for r in journal["rows"] if r["attemptId"] not in self.left_out]
        tail = journal["tail"]
        if tail is not None and tail["row"] is not None:
            tail = {**tail, "row": _lean_input(tail["row"])}
        return {**found, "journal": {"rows": rows, "tail": tail}, "inflight": [[k, self.place(v)] for k, v in found["inflight"]]}

    def place(self, place: Any) -> Any:
        """A marker's place in the code's journal, counted without the rows left out."""
        if not isinstance(place, int):
            return place
        return sum(self._kept[:place]) + max(0, place - len(self._kept))

    def spec(self) -> dict[str, Any]:
        """What the player reads (`TraceSpec`)."""
        trace = self.trace
        steps = []
        invocation = 0
        for step in self.steps:
            if step.op == "end":
                continue
            spec = step.spec()
            if step.op == "found":
                spec["found"] = self._found(spec["found"])
            if step.op == "resume":
                invocation += 1
                spec["config"] = trace.configs[invocation] if invocation < len(trace.configs) else trace.configs[-1]
            steps.append(spec)
        return {"test": trace.test, "config": trace.configs[0], "steps": steps}


def _lean_input(row: dict[str, Any]) -> dict[str, Any]:
    """A journal row as the player reads it: its parts as pairs."""
    return {**row, "fingerprintParts": [[k, v] for k, v in row["fingerprintParts"].items()]}


def _lean_journal(row: dict[str, Any]) -> dict[str, Any]:
    return {**row, "fingerprintParts": dict(sorted((k, v) for k, v in row["fingerprintParts"]))}


def _lean_event(event: list[Any]) -> list[Any]:
    if event[0] == "deferred":
        return [*event[:3], *(round(x / MICRO) if isinstance(x, int) else x for x in event[3:5]), event[5]]
    return event


def _lean_delta(step: dict[str, Any]) -> dict[str, Any]:
    return {
        "journal": [_lean_journal(r) for r in step["journal"]],
        "notices": dict(step["notices"]),
        "emitted": dict(step["emitted"]),
        "spend": step["spend"],
        "arrivals": step["arrivals"],
        "cancels": step.get("cancels", []),
        "marked": dict(step["marked"]),
        "unmarked": step["unmarked"],
    }


def _code_delta(settled: Settled, delta: dict[str, Any], less: dict[str, int]) -> dict[str, Any]:
    return {
        **delta,
        "journal": [r for r in delta["journal"] if not isinstance(r, dict) or r["attemptId"] not in settled.left_out],
        "marked": {k: settled.place(v) - less.get(k, 0) if isinstance(v, int) else v for k, v in delta["marked"].items()},
    }


def _marker_changes(deltas: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """The deltas of the steps in order, each marker the code wrote again at the place it held, as
    the description counts places (`Settled.place`), left out of `marked`: a marker the run writes
    anew at a task's start after a resume kept it holds the rows the journal holds then, which the
    description, with the rows of the attempts it leaves out left out, finds the same."""
    held: dict[str, Any] = {}
    out = []
    for delta in deltas:
        marked = {k: v for k, v in delta["marked"].items() if held.get(k, object()) != v}
        held.update(delta["marked"])
        for key in delta["unmarked"]:
            held.pop(key, None)
        out.append({**delta, "marked": marked})
    return out


def _same_delta(a: dict[str, Any], b: dict[str, Any]) -> list[str]:
    out = []
    for name in ("journal", "notices", "emitted", "spend", "arrivals", "cancels", "marked"):
        if a[name] != b[name]:
            out.append(f"{name}: {_shown(name, a[name], b[name])}")
    if sorted(a["unmarked"]) != sorted(b["unmarked"]):
        out.append(f"unmarked: the description {a['unmarked']}, the code {b['unmarked']}")
    return out


def _by_key(rows: list[dict[str, Any]]) -> dict[str, list[Any]]:
    """The rows of the spend log, by key: rows of two keys may come in either order."""
    out: dict[str, list[Any]] = {}
    for row in rows:
        out.setdefault(row["key"], []).append(row)
    return out


def _place(kept: list[bool], place: Any) -> Any:
    """A marker's place in the code's journal, counted without the rows the description leaves
    out (`kept`: whether each row of the journal is one it keeps)."""
    if not isinstance(place, int):
        return place
    return sum(kept[:place]) + max(0, place - len(kept))


def differences(record: dict[str, Any], played: dict[str, Any]) -> list[str]:
    """Where the code's run (`record`, `as_json`) and the description's play of its steps differ."""
    out: list[str] = []
    specs, codes = record["spec"]["steps"], record["code"]
    # The markers that could not be written, which the description leaves out, and those that do not read.
    unmarkable = set(record.get("unmarkable", [])) | {k for c in codes for k, v in c["delta"]["marked"].items() if not isinstance(v, int)}
    reports = played["steps"]
    if len(reports) != len(codes):
        return [f"the player reported {len(reports)} steps of {len(codes)}"]
    block_lean: dict[str, Any] = EMPTY_DELTA
    block_code: dict[str, Any] = EMPTY_DELTA
    in_block = False
    for i, (spec, code, lean) in enumerate(zip(specs, codes, reports, strict=True)):
        fields = {k: v for k, v in spec.items() if k not in ("env", "op") and v != STEP_FIELDS.get(k)}
        where = f"step {i} ({spec['op']} {json.dumps(fields, default=str)[:200]})"
        if code["kind"] == "found":  # the files a test left: what the description plays from
            continue
        if lean["premises"]:
            out.append(f"{where}: a premise of the description does not hold: {lean['premises']}")
        if code["kind"] in ("driver", "call") and lean["answer"] != code["answer"]:
            out.append(f"{where}: the description answers {lean['answer']}, the code {code['answer']}")
        events = [_lean_event(e) for e in lean["events"]]
        if events != code["events"]:
            out.append(f"{where}: the description reports {events}, the code {code['events']}")
        lean_delta, code_delta = _without(_lean_delta(lean), unmarkable), _without(code["delta"], unmarkable)
        if code["block"]:
            in_block = True
            block_lean, block_code = merged(block_lean, lean_delta), merged(block_code, code_delta)
        else:
            if in_block:
                out += [f"the steps before the driver attached: {d}" for d in _same_delta(block_lean, block_code)]
                block_lean, block_code, in_block = EMPTY_DELTA, EMPTY_DELTA, False
            out += [f"{where}: {d}" for d in _same_delta(lean_delta, code_delta)]
        if lean["spent"] != code["spent"] or dict(lean["held"]) != code["held"]:
            held = f"the description spent {lean['spent']} holding {lean['held']}, the code {code['spent']} holding {code['held']}"
            out.append(f"{where}: {held}")
        if len(out) > 12:
            return [*out, "..."]
    if in_block:
        out += [f"the steps before the driver attached: {d}" for d in _same_delta(block_lean, block_code)]
    for n, (lean, code) in enumerate(zip(played["states"], record["states"], strict=False)):
        out += [f"as invocation {n} ended: {d}" for d in _same_state(record, lean, code, unmarkable)]
    return out


def _without(delta: dict[str, Any], keys: set[str]) -> dict[str, Any]:
    """A delta without the markers of `keys`."""
    if not keys:
        return delta
    return {
        **delta,
        "marked": {k: v for k, v in delta["marked"].items() if k not in keys},
        "unmarked": [k for k in delta["unmarked"] if k not in keys],
    }


def _same_state(record: dict[str, Any], lean: dict[str, Any], code: dict[str, Any], unmarkable: set[str] = frozenset()) -> list[str]:
    left_out, kept = set(record["leftOut"]), record["kept"]
    out = []
    pairs = {
        "journal": ([_lean_journal(r) for r in lean["journal"]], [r for r in code["journal"] if r["attemptId"] not in left_out]),
        "notices": (dict(lean["notices"]), code["notices"]),
        "emitted": (dict(lean["emitted"]), code["emitted"]),
        "spend": (_by_key(lean["spend"]), _by_key(code["spend"])),
        "arrivals": (lean["arrivals"], code["arrivals"]),
        "cancels": (lean["cancelRows"], code["cancels"]),
        "inflight": (
            {k: v for k, v in lean["inflight"] if k not in unmarkable},
            {
                k: _place(kept, v) - record.get("less", {}).get(k, 0)
                for k, v in code["inflight"].items()
                if k not in unmarkable and isinstance(v, int)
            },
        ),
        "spent": (lean["spent"], code["spent"]),
        "held": (dict(lean["held"]), code["held"]),
    }
    driver = code.get("driver")
    if driver is not None:
        pairs |= {
            "given": (lean["given"], driver["given"]),
            "rowsGiven": (dict(lean["rowsGiven"]), driver["rowsGiven"]),
            "calls": (lean["calls"], driver["calls"]),
            "rows": (lean["rows"], driver["rows"]),
            "arrivalsMade": (lean["arrivalsMade"], driver["arrivalsMade"]),
            "asksGiven": (dict(lean["asksGiven"]), driver["asksGiven"]),
            "asksMade": (lean["asksMade"], driver["asksMade"]),
            "answered": (lean["answered"], driver["answered"]),
            "notes": (lean.get("notes"), driver.get("notes")),
        }
    for name, (a, b) in pairs.items():
        if a != b:
            out.append(f"{name}: {_shown(name, a, b)}")
    return out


def _shown(name: str, a: Any, b: Any) -> str:
    """How two values that differ differ, in brief: the journal by its rows' keys, and whether
    the same rows come in another order."""
    if name == "journal":
        keys = lambda rows: [f"{r['key']}:{r['stop']}{'*' if r['notified'] else ''}" for r in rows]
        order = " (the same rows in another order)" if sorted(map(json.dumps, a)) == sorted(map(json.dumps, b)) else ""
        if not order and len(a) == len(b):
            changed = [(x, y) for x, y in zip(a, b, strict=True) if x != y]
            fields = sorted({k for x, y in changed for k in x if x.get(k) != y.get(k)})
            order = f" (rows that differ in {fields}: {[(x['key'], {k: (x[k], y[k]) for k in fields}) for x, y in changed][:3]})"
        return f"the description {keys(a)}, the code {keys(b)}{order}"
    return f"the description {a}, the code {b}"


def _exe() -> Any:
    spec = importlib.util.spec_from_file_location("lean_exe", Path(__file__).with_name("exe.py"))
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


#: Loaded as this module is, before a test is given a home of its own: it reads where elan is.
exe = _exe()


def playable(traces: list[RunTrace]) -> list[Settled]:
    """The traces the player can play: of runs whose first invocation the recorder noted from its
    start."""
    return [Settled(t) for t in traces if t.configs and not {NOT_DESCRIBED, NOT_NOTED, TOO_LARGE, NOT_CLOSED, NOT_CARRIED} & set(t.outside)]


def as_json(settled: Settled) -> dict[str, Any]:
    """A run as a line of a folder of traces: what the player reads (`spec`), and what the code
    reported and wrote in each step and held as each invocation ended."""
    steps = [s for s in settled.steps if s.op != "end"]
    code = [
        {
            "kind": s.kind,
            "answer": s.answer,
            "events": s.events,
            "delta": delta,
            "spent": s.spent,
            "held": s.held,
            "block": s.block,
        }
        for s, delta in zip(steps, _marker_changes([_code_delta(settled, s.delta, s.less) for s in steps]), strict=True)
    ]
    states = [
        _untorn(state, torn)
        for state, torn in zip(settled.trace.states, [*settled.torn, *[EMPTY_DELTA] * len(settled.trace.states)], strict=False)
    ]
    return {
        "spec": settled.spec(),
        "code": code,
        "states": states,
        "leftOut": sorted(settled.left_out),
        "kept": settled._kept,
        "outside": settled.outside,
        "less": settled.less,
        "unmarkable": sorted(settled.trace.unmarkable),
    }


def _untorn(state: dict[str, Any], torn: dict[str, Any]) -> dict[str, Any]:
    """The state as an invocation ended, without the rows its teardown appended last."""
    if torn == EMPTY_DELTA:
        return state

    def cut(rows: list[Any], last: list[Any]) -> list[Any]:
        return rows[: len(rows) - len(last)] if last and rows[len(rows) - len(last) :] == last else rows

    out = dict(state)
    for name in ("notices", "emitted"):
        out[name] = {k: kept for k, rows in state[name].items() if (kept := cut(rows, torn[name].get(k, [])))}
    for name in ("journal", "spend", "arrivals", "cancels"):
        out[name] = cut(state[name], torn[name])
    return out


def check(records: list[dict[str, Any]]) -> list[tuple[dict[str, Any], list[str]]]:
    """Where each run (`as_json`) differs from the description's play of its steps: each run that
    differs, with the differences. Needs Lean."""
    if not records:
        return []
    played = exe.specified("pipeline", [r["spec"] for r in records])
    found = [(r, differences(r, p)) for r, p in zip(records, played, strict=True)]
    return [(r, d) for r, d in found if d]


def write(traces: list[RunTrace], folder: Path) -> Path:
    """Write the traces of runs as `<folder>/<process id>.runs.jsonl`, one on each line."""
    folder.mkdir(parents=True, exist_ok=True)
    path = folder / f"{os.getpid()}.runs.jsonl"
    lines = []
    for trace in traces:
        try:
            for settled in playable([trace]):
                lines.append(json.dumps(as_json(settled), separators=(",", ":"), default=str))
        except Exception as exc:  # a fault of the recorder: said, not lost with the other runs
            where = traceback.extract_tb(exc.__traceback__)[-1]
            lines.append(json.dumps({"error": f"{trace.test}: {type(exc).__name__}: {exc} (line {where.lineno})"}))
    path.write_text("".join(line + "\n" for line in lines), encoding="utf-8")
    return path


def main(folder: Path) -> int:
    """Check every run noted under `folder`; print where each differs. 1 when one differs."""
    lines = [json.loads(line) for path in sorted(folder.glob("*.runs.jsonl")) for line in path.read_text(encoding="utf-8").splitlines()]
    errors = [line["error"] for line in lines if "error" in line]
    for error in errors:
        print(f"not noted: {error}")
    given = [line for line in lines if "error" not in line]
    found = check(given)
    for record, differ in found:
        for line in differ:
            print(f"{record['spec']['test']}: {line}")
    steps = sum(len(g["spec"]["steps"]) for g in given)
    print(f"{len(given)} runs, {steps} steps; {len(found)} differ from the description")
    return 1 if found or errors else 0


def _own(code: types.CodeType) -> types.CodeType:
    """`code`, and the code it holds, as code of contraagent's own (`dispatch/code.py`): a hook
    that is a frame of a task call or of a wait is no frame of flow code, so the flow path, a flow
    call's loops and where it raised are what they are with no recorder in place."""
    consts = tuple(_own(c) if isinstance(c, types.CodeType) else c for c in code.co_consts)
    return code.replace(co_filename=OWN, co_consts=consts)


#: The file the hooks' code names: one of contraagent's own (`dispatch/code.py`'s `contraagent_file`).
OWN = str(Path(code_module.__file__).resolve().parents[1] / "lean_run_trace.py")

for _value in list(globals().values()):
    if isinstance(_value, types.FunctionType) and _value.__module__ == __name__:
        _value.__code__ = _own(_value.__code__)
    elif isinstance(_value, type) and _value.__module__ == __name__:
        for _member in vars(_value).values():
            _function = getattr(_member, "__func__", _member)
            if isinstance(_function, types.FunctionType):
                _function.__code__ = _own(_function.__code__)
            elif isinstance(_member, property) and _member.fget is not None:
                _member.fget.__code__ = _own(_member.fget.__code__)


if __name__ == "__main__":
    sys.exit(main(Path(sys.argv[1])))
