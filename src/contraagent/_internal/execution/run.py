"""One run of a pipeline: its directory, journal, lock, and queue wiring (the `Run`
docstring lists its files).

It builds `WorkQueue`s that journal every result, record the plan and mark
running tasks, and reads its own journal back (`Journal`) so a resumed
run skips the work a previous attempt finished: a key whose last journal row
is ok and carries the task's `fingerprint`.
"""

from __future__ import annotations

import contextlib
import itertools
import json
import logging
import math
import os
import sys
import threading
import time
import uuid
from collections.abc import Callable, Collection, Generator, Iterable, Mapping, Sequence
from dataclasses import replace
from datetime import datetime
from pathlib import Path
from typing import Any

from pydantic import ValidationError

from contraagent._internal.backends import live_processes
from contraagent._internal.backends.base import Backend
from contraagent._internal.backends.credentials import Credential
from contraagent._internal.backends.launch import RunSpend, Stop
from contraagent._internal.contracts.input_file import input_files_of
from contraagent._internal.dispatch import steps
from contraagent._internal.dispatch.flow import FlowState
from contraagent._internal.dispatch.interceptors import ResultEnricher, TaskScope
from contraagent._internal.dispatch.python_task import make_python_task
from contraagent._internal.dispatch.queue import (
    GRACE_S,
    MAX_CONCURRENT,
    OVERDUE_S,
    RETRY_WAIT_S,
    THROTTLE_S,
    FinishChance,
    FollowUp,
    RunnerConfig,
    TaskRunner,
    WorkQueue,
    going_on,
)
from contraagent._internal.dispatch.records import DeferralCause, Frame, QuotaReading, Rest, RestEvent, TimeBoxRecord
from contraagent._internal.dispatch.task import (
    STOP_CANCELLED,
    STOP_DEFERRED,
    STOP_PARTIAL,
    Task,
    TaskResult,
    TimeBox,
    fingerprint_of,
    kind_name,
)
from contraagent._internal.errors import ContraagentError
from contraagent._internal.execution import teardown as _teardown
from contraagent._internal.execution.adapter import TaskAdapter
from contraagent._internal.execution.cursor import CursorStore
from contraagent._internal.execution.estimates import JournalEstimates, recent_runs
from contraagent._internal.execution.journal import Journal, unfinished_keys, unread_warnings, without_process
from contraagent._internal.execution.pipeline_files import writing_into
from contraagent._internal.execution.python_tasks import PythonTaskRunner
from contraagent._internal.execution.runner import AgentRunner
from contraagent._internal.execution.schemas import (
    DeferredRow,
    FlowCallRow,
    JournalRow,
    PlanRow,
    WorkerRow,
)
from contraagent._internal.platform import processes
from contraagent._internal.platform.flushing import flush_folder
from contraagent._internal.platform.groups import GroupsAlive, stop_named
from contraagent._internal.platform.locks import locks
from contraagent._internal.routing.capacity import sized
from contraagent._internal.routing.config import PerTask, PipelineConfig
from contraagent._internal.routing.kind_config import KindConfig
from contraagent._internal.routing.quota import CredentialRests, QuotaRule, caps_of
from contraagent._internal.routing.router import Router
from contraagent._internal.runs import arrivals as arrivals_log
from contraagent._internal.runs import cancels as cancels_log
from contraagent._internal.runs import checkpoints, emitted, layout, notices
from contraagent._internal.runs import spend as spend_log
from contraagent._internal.runs.arrivals import RecordedArrival
from contraagent._internal.runs.files import LogRows, append_lines, end_line, parse_rows, read_document, read_log, read_rows, write_document
from contraagent._internal.runs.names import check_portable
from contraagent._internal.runs.source import DirectorySource, parse_info
from contraagent._internal.runs.times import iso_of, now_iso, parse_iso

_logger = logging.getLogger(__name__)

#: A launch that never ran is retried once by the queue, unless its result is not
#: retryable (a command the operating system refused to start); a rate limit counts
#: toward its throttle. These are the stop values naming those cases.
RETRY_ON = frozenset({Stop.API_ERROR.value, Stop.NO_OUTPUT.value, Stop.LAUNCH_FAILED.value})
THROTTLE_ON = frozenset({Stop.RATE_LIMITED.value})


#: Why a resume runs a task again whose journal row matches it (`resume_skip`).
UNREAD = "its output no longer reads under its output schema"

#: Why a resume runs a task again that fills in another task's file (`output_of`) when the
#: file is not as the task, or a task after it that fills it in, left it.
REFILL = "the file it fills in (output_of) is not as the earlier attempts left it"

#: Why a resume runs a task again whose journal row matches it, when an attempt of it began
#: after that row and the run ended before the attempt did (`journal.unfinished_keys`).
UNFINISHED = "an attempt after its last finished one did not finish"

#: Why a resume runs a task again whose journal row matches it, when its kind emits rows or asks
#: questions and the life the row names has no `ended` row in its emitted rows log (journal
#: `life`, `runs.emitted.count_of`): the flow would not know how many of the task's rows it is
#: given.
EMITTED_CUT = "the rows it emitted have no end: their count is not known"

#: How a resume reads the emitted rows logs of a run (`ResumeEnv.emittedCount`): of the task of
#: a key and a life of its emitted rows, the number of rows of that life, None when it has no
#: `ended` row.
EmittedCount = Callable[[str, int], int | None]

#: How the rerun reason of a divergence starts (`rerun_reason`).
DIVERGENCE = "divergence"


def emitted_counts(run_dir: Path) -> EmittedCount:
    """The counts a resume reads of the emitted rows logs of the run in `run_dir`
    (`emittedCounts`): of the life `life` of the task `key`, the number of rows that its `ended`
    row holds (`runs.emitted.count_of`), as the log is when asked. None when the life has no
    `ended` row, the task has no log, or the log cannot be read: a resume then runs the task
    again (`EMITTED_CUT`)."""

    def count(key: str, life: int) -> int | None:
        try:
            return emitted.count_of(emitted.path_of(run_dir, key), life)
        except OSError:
            return None

    return count


#: How a resume reads where the questions of a life came among its rows (`ResumeEnv.asksAfter`):
#: of the task of a key and a life, for each question of that life, in order, how many of its
#: rows came before it; None when the life has no `ended` row.
AsksAfter = Callable[[str, int], list[int] | None]


def asks_after(run_dir: Path) -> AsksAfter:
    """Where the questions of a life came among its rows, as a resume reads the emitted rows logs
    of the run in `run_dir` (`asksAfter`): of the life `life` of the task `key`, for each
    question, how many rows came before it, when the life has an `ended` row
    (`runs.emitted.asks_after_of`), as the log is when asked; None when it has none, the task
    has no log, or the log cannot be read."""

    def after(key: str, life: int) -> list[int] | None:
        try:
            return emitted.asks_after_of(emitted.path_of(run_dir, key), life)
        except OSError:
            return None

    return after


def named_life(row: Mapping[str, Any]) -> int | None:
    """The life of its task that a journal row names (`life`), a whole number; None for a row
    that names none, as of an earlier release, and for a value that is no whole number."""
    life = row.get("life")
    return life if isinstance(life, int) and not isinstance(life, bool) and life >= 0 else None


def _emitted_known(row: Mapping[str, Any], task: Task, emitted_count: EmittedCount | None, emits: Callable[[Task], bool] | None) -> bool:
    """Whether a resume knows how many rows `row`'s attempt of `task` emitted (`emittedKnown`):
    always for a task whose kind emits no rows and asks no questions (`emits`), and for a row
    that names no life, as of an earlier release; else when the life it names has an `ended`
    row in the task's emitted rows log. A value that is no whole number is a life whose count is
    not known."""
    if emits is None or not emits(task) or row.get("life") is None:
        return True
    life = named_life(row)
    return life is not None and emitted_count is not None and emitted_count(task.key, life) is not None


def skipped_emitted(last: Mapping[str, Mapping[str, Any]], key: str, emitted_count: EmittedCount | None) -> int:
    """How many rows a resume gives the flow of the task `key`, which it skips
    (`skippedResult`), given each key's last journal row (`last`): the count of the life that
    the row names (`emitted_count`), so the flow gets the rows that were recorded; 0 for a row
    that names no life, and for a task with no rows of that life, as of a kind that emits no
    rows."""
    row = last.get(key)
    life = named_life(row) if row is not None else None
    count = emitted_count(key, life) if life is not None and emitted_count is not None else None
    return count if count is not None else 0


def skipped_asks(last: Mapping[str, Mapping[str, Any]], key: str, after: AsksAfter | None) -> list[int]:
    """Where the questions came among the rows that a resume gives the flow of the task `key`,
    which it skips (`skippedResult`): for each question of the life its last journal row names,
    how many rows came before it (`after`, `asksAfter`), so the flow gets the questions that were
    recorded among the rows, in the order the task sent them, before the result; none for a row
    that names no life."""
    row = last.get(key)
    life = named_life(row) if row is not None else None
    positions = after(key, life) if life is not None and after is not None else None
    return positions if positions is not None else []


def finished_before(row: dict[str, Any] | None, task: Task, fingerprint: str | None = None) -> bool:
    """Whether `row`, its key's last journal row, shows `task` finished: ok and not
    `partial`, with the task's fingerprint (`fingerprint`, when given, in its place). What a
    resume skips; never a task whose `on_resume` is `run_again` (`Task.on_resume`)."""
    if task.on_resume == "run_again" or row is None or row.get("stop") == STOP_PARTIAL:
        return False
    return bool(row.get("ok")) and row.get("fingerprint", "") == (task.fingerprint if fingerprint is None else fingerprint)


def carries(task: Task, began_with: str | None) -> bool:
    """Whether `task`, which starts and begins a life of its emitted rows, carries the current life
    of its emitted rows log into the new one (`carries`): its `on_resume` is `keep`, and the current
    life of the log began with the fingerprint the task starts with (`began_with`,
    `EmittedLog.began_with`). How that life ended, and what it was handed, do not count."""
    return task.on_resume == "keep" and began_with == task.fingerprint


def _left_by(rows: Iterable[Mapping[str, Any]]) -> dict[tuple[str, str], set[str]]:
    """For the tasks that fill in another task's file (`output_of`): each file (journal
    `output_of_file`) and digest it had before such a task started, with the digests the
    task left it with. A file's history is its own: another file may hold the same content."""
    out: dict[tuple[str, str], set[str]] = {}
    for row in rows:
        parts = row.get("fingerprint_parts") or {}
        if "output_of" in parts and row.get("output_of_after"):
            file = str(row.get("output_of_file") or "")
            out.setdefault((file, str(parts["output_of"])), set()).add(str(row["output_of_after"]))
    return out


def _as_left(row: Mapping[str, Any], now: str, left_by: Mapping[tuple[str, str], set[str]]) -> bool:
    """Whether a file that a task fills in (`output_of`), whose digest is `now`, is as the
    task's last attempt (`row`) left it, or as a task after it that fills the same file in
    left it."""
    file = str(row.get("output_of_file") or "")
    first = str(row.get("output_of_after") or "")
    seen: set[str] = set()
    todo = [first] if first else []
    while todo:
        digest = todo.pop()
        if digest in seen:
            continue
        if digest == now:
            return True
        seen.add(digest)
        todo.extend(left_by.get((file, digest), ()))
    return False


def resume_skip(
    last: Mapping[str, dict[str, Any]],
    reruns: dict[str, str] | None = None,
    reads: Callable[[Task], bool] | None = None,
    warn: Callable[[str], None] | None = None,
    unfinished: Collection[str] = (),
    emitted_count: EmittedCount | None = None,
    emits: Callable[[Task], bool] | None = None,
) -> Callable[[Task], bool]:
    """What a resume skips, given each key's last journal row: a task `finished_before`.
    A task given the output of a task whose last result was `partial` is skipped only when
    that task, run again, gives it the same output: the output is part of its params.
    `reads(task)`: whether the task's output still reads under its output schema; one that
    does not runs again. Asked once per task, as it is queued (a task whose fingerprint is
    complete only when it starts, once the tasks it waits for are done). A task an earlier
    attempt finished (its last row ok) that is not skipped goes into `reruns`, with why it
    runs again (`rerun_reason`); `warn(line)` is told of each divergence.

    A task that fills in another task's file (`output_of`) holds the file's digest as it
    is about to start in its fingerprint (`output_of` of `Task.fingerprint_parts`). The
    file then holds what the earlier attempts left in it, not what the task found there:
    when it is as the task's last attempt left it, or as a task after it that fills it in
    left it (journal `output_of_after`), the part is the one its journal row recorded,
    the digest of the file before the task started. A file that is not (changed by hand,
    or written again by a task before it) runs the task again (`REFILL`).

    `unfinished`: the keys of the tasks an attempt of which began after their last row and
    did not finish (`journal.unfinished_keys`). Such a task runs again (`UNFINISHED`): its
    row is of an earlier attempt, and its output file may hold what the later one wrote
    before the run ended.

    A finished attempt's result is final: the notices and answers its life was handed, by a
    person or by flow code, are part of its record, not inputs the resume compares, and the
    row's `notified` is not read. Flow code that runs again sends them again; once the queue
    reported the skip, they reach a life that ended: a notice whose id the life the row names
    (`life`) holds, of the same text, gives that notice's outcome, and any other is refused
    (`runs.notices`).

    A task whose kind emits rows or asks questions (`emits`) runs again when the life its row
    names (journal `life`) has no `ended` row in its emitted rows log (`EMITTED_CUT`), for the
    flow is given the count of a skipped task's rows. `emitted_count(key, life)`: that count,
    None for a life with no `ended` row (`emitted_counts`); without it, no life has one. A task that is not skipped
    is noted with the first of these that holds: an attempt that the run's end cut, an output
    that does not read, emitted rows with no end; then the others (`REFILL`,
    `rerun_reason`). `lean/Contraagent/Execution/Run.lean` describes this (`resumeSkip`)."""
    skipped: set[str] = set()
    left_by = _left_by(last.values())

    def skip(task: Task) -> bool:
        row = last.get(task.key)
        fingerprint = None
        refill = False
        judged = task  # the task as its row is compared with
        if row is not None and "output_of" in task.fingerprint_parts:
            recorded = (row.get("fingerprint_parts") or {}).get("output_of")
            if recorded is not None and _as_left(row, task.fingerprint_parts["output_of"], left_by):
                parts = {**task.fingerprint_parts, "output_of": str(recorded)}
                fingerprint = fingerprint_of(task.kind, task.unit, task.key, parts)
                judged = replace(task, fingerprint_parts=parts)  # the file is as left: that part did not change
            else:
                refill = True
        if row is None:
            return False
        finished = not refill and finished_before(row, task, fingerprint)
        cut = finished and task.key in unfinished
        unread = finished and not cut and reads is not None and not reads(task)
        uncounted = finished and not cut and not unread and not _emitted_known(row, task, emitted_count, emits)
        if finished and not (cut or unread or uncounted):
            skipped.add(task.key)
            return True
        if row.get("ok") and reruns is not None:
            if cut:
                why = UNFINISHED
            elif unread:
                why = UNREAD
            elif uncounted:
                why = EMITTED_CUT
            elif refill and task.on_resume != "run_again" and row.get("stop") != STOP_PARTIAL:
                why = REFILL
            else:
                why = rerun_reason(row, judged, skipped)
            reruns[task.key] = why
            if warn is not None and why.startswith(DIVERGENCE):
                warn(f"[resume] {task.key}: {why}")
        return False

    return skip


def rerun_reason(row: Mapping[str, Any], task: Task, skipped: Iterable[str] | None = None) -> str:
    """Why a resume runs `task` again although its last journal row, `row`, is ok: it is
    declared `on_resume="run_again"`; its last result was `partial`; its outside state changed;
    or other parts of its fingerprint did, each named (from the row's `fingerprint_parts`).

    A divergence: its params changed although every task it was given from
    (`Origin.given_from`) or created from (`Origin.created_from`) is in `skipped`, the keys
    this resume skipped, and its input files did not: a file on disk with other content is
    no divergence. The flow gave other params for the same outputs: its code takes
    another path on a clock, randomness or outside state, or the code itself changed."""
    if task.on_resume == "run_again":
        return "its kind is declared on_resume=run_again"
    if row.get("stop") == STOP_PARTIAL:
        return "its last result was partial"
    if task.outside and row.get("outside") and task.outside != row["outside"] and _changed(row, task) in ([], ["outside"]):
        return "its outside state changed"
    if task.fingerprint_at_start and not task.outside and row.get("outside"):
        return "its outside state could not be worked out"
    if not row.get("fingerprint_parts") or not task.fingerprint_parts:
        return "its fingerprint changed: its params or its definition"
    changed = _changed(row, task)
    if not changed:
        return "its fingerprint changed: its kind or its unit"
    named = ", ".join(_part_name(part) for part in changed)
    if "params" in changed and skipped is not None:
        done = set(skipped)
        given = task.origin.given_from if task.origin is not None else ()
        created = task.origin.created_from if task.origin is not None else ()
        if "input_files" not in changed and all(k in done for k in (*given, *created)):
            return (
                f"{DIVERGENCE}: the flow gave it other params for the same outputs, every task it was given "
                f"or created from skipped (a clock, randomness, outside state or changed flow code); changed: {named}"
            )
    return f"its fingerprint changed: {named}"


def _changed(row: Mapping[str, Any], task: Task) -> list[str]:
    """The names of the parts of `task`'s fingerprint whose digest differs from `row`'s, a
    part either of them lacks included, in a stable order."""
    before: Mapping[str, Any] = row.get("fingerprint_parts") or {}
    now = task.fingerprint_parts
    order = {"definition": 0, "params": 1, "input_files": 2, "outside": 3, "output_of": 4}
    names = [n for n in {**before, **now} if before.get(n) != now.get(n)]
    return sorted(names, key=lambda n: (order.get(n, len(order)), n))


def _part_name(part: str) -> str:
    """A part of a fingerprint (`Task.fingerprint_parts`) as a rerun reason names it; a part
    of another name, as a journal row of another writer may hold, by its name."""
    return {
        "definition": "its definition",
        "params": "its params",
        "input_files": "its input files",
        "outside": "its outside state",
        "output_of": "the file it fills in (output_of)",
    }.get(part, part)


def _name_of(fn: Callable[..., Any]) -> str:
    """A callable's `module.qualname`, as `run.json` names a quota rule."""
    fn = getattr(fn, "__func__", fn)
    qualname = getattr(fn, "__qualname__", "") or type(fn).__qualname__
    return f"{getattr(fn, '__module__', '') or ''}.{qualname}".lstrip(".")


class RunLocked(ContraagentError):
    """Another process already holds this run id."""


class RunExists(ContraagentError):
    """The run id already holds a run, and the caller did not ask to resume it.
    `run_dir` is the run's directory and `rows` the number of its journal rows."""

    run_dir: Path
    rows: int

    def __init__(self, run_dir: Path, rows: int):
        self.run_dir, self.rows = run_dir, rows
        super().__init__(
            f"{run_dir} already holds a run ({rows} journal rows): continue it with resume=True, or start a new one with another run_id"
        )


class RunFormatError(ContraagentError):
    """The run directory is of a run format this release does not read (`run.json` `format`):
    a newer contraagent wrote it."""


class Run:
    """One run of a pipeline: `runs/<run-id>/`, its journal, its lock, and its queues.

    A `Run` owns `runs/<run-id>/`:

        run.json                who is running it (pid, start time, working directory) and
                                which run it is across hosts (`run_uid`, `host_id`) — how a
                                monitor knows it is live
        journal.jsonl           one `JournalRow` per finished task
        launches.jsonl          the full `LaunchResult` of each agent launch
        streams/<key>.stream.jsonl  the raw agent transcript, when `keep_transcripts`
        plan.jsonl              every task a queue accepted, with its `after`, its `claims`, its
                                `priority` and its origin (`flow`, `created_from`, `flow_call`)
        flow_calls.jsonl        each flow call's start (`parent`, `function`, `flow`) and end
                                (`state`, `error`)
        deferred.jsonl          one row per deferred task: its key and why it was not launched
                                (`reason`, and `cause` as data: `Deferral`)
        rests.jsonl             each start and end of a credential's quota rest (`CredentialRests`)
        services.jsonl          each start and stop of a service (`execution.services`)
        spend.jsonl             what each launch round reserved of the run spend cap before
                                it launched, and what it cost (`runs.spend`): every
                                invocation of the run, so a resume counts what the earlier
                                ones spent
        arrivals.jsonl          the order in which each `Arrivals` of the flow code gave its
                                items (`runs.arrivals`), which a resume follows
        workers.jsonl           each worker's hello, once per connection (`note_worker`)
        cancels.jsonl           each task the run cancelled, with the reason and the cause
                                (`runs.cancels`): every later invocation cancels it as it
                                is queued, but one of cause `redone`, which it runs again
        inflight/<key>.json     one marker per running task, and of a task an attempt of which
                                the run's end cut or whose journal row could not be written,
                                until an attempt of it finishes; of a launch on a worker whose
                                connection was lost, until when a resume waits to start the
                                task (`lost`)
        notices/<key>.jsonl     the notices sent to a task and those handed (`runs.notices`):
                                a life of them begins as the task is queued, and ends as it
                                ends, is deferred, or is cancelled while it runs
        emitted/<key>.jsonl     the rows a task emits while it runs (`runs.emitted`): a life of
                                them begins as the task first starts in an invocation of the
                                run, and ends as it ends or is deferred
        contracts/, definitions/  what each task declared, for the monitor
        pipeline/<name>.jsonl   a pipeline log: the rows of `contraagent.log(name, row)`
        pipeline/<name>.json    a pipeline document: the last `contraagent.save(name, value)`

    and the run lock `runs/<run-id>.lock`, which refuses a second process
    driving the same run id: two drivers would launch the same work twice and
    bill for it twice.

    What a resume rests on reaches the disk in an order a power loss cannot undo: a journal
    row is on disk before the run goes on, the output of an ok task before its row, and a
    task's in-flight marker before the task starts. `run.json` and `cursor.json` are on disk
    when they are written, and each change of a task's emitted rows and of its notices when
    it returns, so a power loss takes back no row that `emit` numbered, no notice that was
    sent and none that a session was handed. The other records, and the files a task changes
    in its working directory, are left to the operating system to write; a file system that
    has no flush gets none. `Pipeline.run` says what happens to a record that cannot be read
    or written.
    """

    def __init__(
        self,
        run_id: str,
        runs_dir: str | Path = "runs",
        *,
        run_group: str = "",
        lock: bool = True,
        fresh: bool = False,
        row_extras: Callable[[TaskResult], dict[str, Any]] | None = None,
        unit_of: Callable[[Task], str] | None = None,
        progress: Callable[[str], None] | None = None,
        cwd: str | Path | None = None,
        config: PipelineConfig | None = None,
        resumed_from: Mapping[str, str] | None = None,
        chain_started_at: str | None = None,
    ):
        """`run_group` is a label grouping runs (default: the run id).
        `row_extras(result)` adds a domain's own columns to a journal row;
        `unit_of(task)` names the row's `unit` (default `task.unit`).
        `progress` receives the run's progress lines (duplicates, retries, failed
        `follow_up()`); without it they go to this module's logger, so a library
        caller decides through `logging` whether and where they appear.
        `cwd` is the run's working directory, where its agents run (default: this
        process's); `run.json` records it, and the monitor shows the flow code
        files under it relative to it.
        `config` is the config file the run was started with; its pipeline tables are what
        `contraagent.pipeline_table` reads in the run (none without it).
        `fresh` refuses a run id whose journal already has rows (`RunExists`), before
        anything is written: not its `run.json`, nor its lock file.
        `resumed_from` is the run this one resumes from (`EarlierRun.info`), for `run.json`;
        a run resumed later keeps it. `chain_started_at` is the first start of that run's chain of
        runs (`EarlierRun.chain_started_at`), which this run keeps as its own (`run.json`
        `chain_started_at`) when it has none yet; its own first start is its own
        (`first_started_at`).
        A `run_id` that is not a file name on every operating system (`<lambda>`, `a:b`,
        `CON`, a trailing `.`) is refused with ValueError, on every system alike."""
        self.run_id: str = check_portable(run_id, "run id")
        self.run_group: str = run_group or run_id
        self.runs_dir: Path = Path(runs_dir)
        self.dir: Path = self.runs_dir / run_id
        self.config = config
        # A task given no unit has it defaulted to its own key, which names
        # no unit; the journal row then carries an empty unit.
        self._unit_of = unit_of or (lambda t: t.declared_unit)
        self.journal: Journal = Journal(
            self.dir / layout.JOURNAL,
            self.dir / layout.LAUNCHES,
            run_id=run_id,
            run_group=self.run_group,
            unit_of=self._unit_of,
            row_extras=row_extras,
        )
        if fresh:
            self._refuse_existing(self.journal.read())
        self.dir.mkdir(parents=True, exist_ok=True)
        (self.dir / layout.STREAMS).mkdir(exist_ok=True)
        self._progress_to = progress
        self._lock_fd: int | None = None
        self._estimates: JournalEstimates | None = None
        self._torn_down = False
        self._teardown_lock = threading.Lock()
        self._teardown_callbacks: list[Callable[[], None]] = []
        # Called as the run closes (`close`): what its agent runners kept that must not outlive it.
        self._closing: list[Callable[[], None]] = []
        self._restore_signals: Callable[[], None] | None = None
        self._writing: contextlib.AbstractContextManager | None = None
        self._failures_lock = threading.Lock()
        # The run's records that could not be written, counted by file name, and the first
        # error of a journal row that could not be written (`_record_failed`).
        self._failures: dict[str, int] = {}
        self._journal_error: Exception | None = None
        # The tasks whose in-flight marker this process wrote as they started, each with the
        # rows it holds (`_mark_started`).
        self._marked: dict[str, int] = {}
        # The process groups of agents that a task's launches started on this host in its
        # current attempt, each its number and its leader's start (`_note_group`): every
        # writing of its marker holds them (`_write_marker`).
        self._groups: dict[str, list[dict[str, int | None]]] = {}
        # The rows of the attempts of a task's current running period that a fresh attempt
        # followed in its runner, by their `attempt_id` (`_mark_fresh`): its marker names them.
        self._followed: dict[str, list[str]] = {}
        # The tasks a journal row of whose attempts could not be written by this process
        # (`record_attempt`): their marker stays at their end and at a deferral.
        self._row_failed: set[str] = set()
        # Of each task whose marker an earlier invocation of this run left with a launch on a
        # worker whose connection was lost (`_note_lost`), the worker and until when a process of
        # it may run there, in seconds since the epoch (`_stop_left`): the task's next start
        # waits until then (`_wait_lost`).
        self._lost: dict[str, tuple[str, float]] = {}
        # The life of each task whose emitted rows log began it in this invocation of the run, by
        # key (`_begin_life`): only those lives does it end, and only theirs are polled.
        self._lives: dict[str, int] = {}
        # Of each task whose life of emitted rows began in this invocation as a carry of the life
        # before it (`_begin_life`), what it carried: the life it came from and how many rows.
        self._carried: dict[str, emitted.Carried] = {}
        # The cap of the rows of a task's kind (`max_emitted`; None: no cap), which a carry copies
        # under as the task begins its life (`_begin_life`): set by whoever builds the tasks; None,
        # no cap for any kind.
        self._max_emitted_of: Callable[[Task], int | None] | None = None
        # The number of each running task's latest start in this invocation, or of the continue
        # of its attempt once its answer came, from 0, in the order the queue reported them:
        # the order of the tasks that run (`_close_cut_cancels`).
        self._starts: dict[str, int] = {}
        #: A task's kind's own cap of tasks running at once, as the runner of the latest queue (`queue`) gives it:
        #: what `plan.jsonl` records of it.
        self._cap_of: Callable[[Task], int | None] = lambda _task: None
        self._start_numbers = itertools.count()
        # The tasks whose life of emitted rows could not begin as they started, with why
        # (`_begin_life`): they do not start (`_mark_started`).
        self._unbegun: dict[str, str] = {}
        # The keys whose current life of notices the run ended without its `closed` row reaching
        # the file (`_end_notices`), with the number of rows the file held then (None: not known).
        self._unclosed: dict[str, int | None] = {}
        # What the run's launches spent, every invocation's, and its run spend cap (`RunSpend`):
        # read from the spend log as the run opens (`_open`), the cap set by `_cap_spend`.
        self._spend = RunSpend()
        # Called with each task its queue starts (`start`): set by whoever drives the flows.
        self._on_start: Callable[[Task], None] | None = None
        # Told of each `asked` event, with the task's key and the question (`_Wiring.wake_answered`).
        self._on_asked: Callable[[str, int], None] | None = None
        # Told of each task that ended or was deferred, once its notices closed and its marker went
        # or stayed, with its stop (`deferred` for a deferral; `_Wiring.ended`).
        self._on_end: Callable[[Task, str], None] | None = None
        # Told of the key of each running task whose notices a cancel closed (`_Wiring.read_notices`).
        self._on_closed: Callable[[str], None] | None = None
        # Told as a teardown begins, before it stops anything (`_Wiring.stop`).
        self._on_stop: Callable[[], None] | None = None
        # Asked the reason of the cancel the run recorded of a key, None for none (`_Wiring.cancel_of`).
        self._cancel_of: Callable[[str], str | None] | None = None
        if lock:
            self._acquire()
            self._teardown_callbacks.append(self._close_notices_left)  # a Python task reading its notices ends
        try:
            with steps.noted("open", run=self, fresh=fresh, lock=lock, resumed_from=resumed_from):  # a resume: a step of the run
                self._open(fresh=fresh, lock=lock, cwd=cwd, resumed_from=resumed_from, chain_started_at=chain_started_at)
        except BaseException:
            self.close()
            raise

    def _open(
        self,
        *,
        fresh: bool,
        lock: bool,
        cwd: str | Path | None,
        resumed_from: Mapping[str, str] | None,
        chain_started_at: str | None,
    ) -> None:
        """Read what earlier attempts of this run id left, then write this one's `run.json`:
        nothing of theirs is replaced before all of it has read. With the run lock held, the
        last line of each log whose write was cut is ended before the logs are read
        (`_end_cut_lines`), so what is read then is what every later read reads; then every
        notices log the earlier invocations left open is closed (`_close_notices_left`), before
        anything is queued. Then the run's spend is read from its spend log (`_open_spend`), and
        a resume records the attempts of cancelled tasks that the end of the earlier invocation
        cut (`_close_cut_cancels`) before it clears the in-flight markers (`_clear_inflight`)."""
        if fresh:  # rows another process wrote before this one held the lock
            self._refuse_existing(self.journal.read())
            if lock:  # a copy a run that resumed from another left before it journaled a row
                (self.dir / layout.RESUMED_FROM).unlink(missing_ok=True)
        found = self._info()
        if found is not None:  # a run directory with no `run.json` has no format yet
            self._check_format(found)
        previous = found or {}
        if lock:
            self._end_cut_lines()
            self._close_notices_left(queued=not fresh)
            self._open_spend()
        journal = self.journal.read()
        for line in unread_warnings(self.journal.path, journal):
            self._log(logging.WARNING, line)
        # The tasks an attempt of which began in an earlier attempt of this run and did not
        # finish (`unfinished_keys`): a resume runs them again.
        self._unfinished: frozenset[str] = unfinished_keys(self.dir, self.journal.resume_rows())
        if lock:
            self._stop_left(resumed_from)
        if lock and not fresh and self._close_cut_cancels():
            self._unfinished = unfinished_keys(self.dir, self.journal.resume_rows())
        if lock:
            self._clear_inflight()
        uid = previous.get("run_uid")
        earlier = resumed_from or previous.get("resumed_from")
        clock = time.time()
        started = iso_of(clock)
        # The run's starts, which its deadline counts from (`[run] deadline_from`,
        # `Execution/Run.lean`'s `RunStarts.opened`): this one; the run's first, kept as its
        # `run_uid` is; and the first of its chain of runs, kept too, which a run that resumes from
        # another takes from that run. A kept start that does not read is written anew.
        kept = parse_iso(previous.get("first_started_at"))
        first = str(previous["first_started_at"]) if kept is not None else started
        chained = previous.get("chain_started_at") if parse_iso(previous.get("chain_started_at")) else chain_started_at
        chain_kept = parse_iso(chained)
        chain = str(chained) if chain_kept is not None else first
        # When this invocation, the run's first and its chain's first began, as `time.time()`
        # reads them (`run.json` `started_at`, `first_started_at`, `chain_started_at`).
        self._started: float = clock
        self._first_started: float = kept.timestamp() if kept is not None else clock
        self._chain_started: float = chain_kept.timestamp() if chain_kept is not None else self._first_started
        # The run's first start and its chain's, as `run.json` writes them (`steps`, `start`, `resume`).
        self.first_started_at: str = first
        self.chain_started_at: str = chain
        write_document(
            self.dir / layout.RUN_INFO,
            json.dumps(
                {
                    "format": layout.FORMAT,
                    "run_id": self.run_id,
                    # A resumed run keeps the id of the attempts before it.
                    "run_uid": uid if isinstance(uid, str) and uid else uuid.uuid4().hex,
                    "host_id": layout.host_id(),
                    "run_group": self.run_group,
                    "pid": os.getpid(),
                    "start_ticks": processes.start_ticks(os.getpid()),
                    "argv": list(sys.argv),
                    "cwd": str(Path(cwd or os.getcwd()).resolve()),
                    "started_at": started,
                    "first_started_at": first,
                    "chain_started_at": chain,
                    **({"resumed_from": dict(earlier)} if earlier else {}),
                }
            ),
            fsync=True,
        )
        flush_folder(self.runs_dir)  # the run directory's own name

    def _check_format(self, info: Mapping[str, Any]) -> None:
        """Refuse a run directory an earlier attempt left in a run format other than the one this
        release writes (`RunFormatError`), before its `run.json` is replaced: a release reads the
        runs of every format of `FORMATS`, and resumes those of `FORMAT` only; a new run id
        resumes from one of the others (`resume_from`)."""
        found = layout.format_of(info)
        if found == layout.FORMAT:
            return
        then = (
            f"start a new run id that resumes from it (resume_from={self.run_id!r}, --resume-from {self.run_id})"
            if found in layout.FORMATS
            else "start a new run id"
        )
        raise RunFormatError(
            f"{self.dir} is of run format {info.get('format', 1)!r}; this contraagent resumes run format {layout.FORMAT} only "
            f"(the monitor reads the others): resume it with the contraagent that wrote it, or {then}"
        )

    def _stop_left(self, resumed_from: Mapping[str, str] | None = None) -> None:
        """Stop the process groups that the in-flight markers of an earlier attempt of this run
        name (`_note_group`), and wait until no process of them is alive, before this attempt
        starts a task. With the run lock held, the attempt that started them has ended, killed
        outright when it left them: its watchdog stops them too, but this attempt does not
        start a task's next attempt beside its last one. Of a launch on a worker whose
        connection that invocation lost (`lost`, `_note_lost`), note until when a process of it
        may run there: the task's next start waits until then (`_wait_lost`), and every other
        task goes on. A run that resumes from another (`resumed_from`, `EarlierRun.info`, whose
        lock `EarlierRun` holds) reads the other run's in-flight markers too, and does the same
        of them, for it runs that run's unfinished tasks again in the same working directory.
        Raises `ContraagentError`, naming the groups, when a group is still alive after its kill
        (`stop_named`, `GroupsAlive`): the run starts no task."""
        folders = [self.dir / layout.INFLIGHT]
        if resumed_from is not None and (earlier := resumed_from.get("run_id")):
            folders.append(self.runs_dir / earlier / layout.INFLIGHT)
        named: list[tuple[int, int | None]] = []
        for path in (path for folder in folders for path in sorted(folder.glob("*.json"))):
            try:
                marker = json.loads(path.read_text(encoding="utf-8"))
            except (OSError, ValueError):
                continue
            if not isinstance(marker, dict):
                continue
            groups = marker.get("groups")
            for group in groups if isinstance(groups, list) else []:
                if isinstance(group, dict) and isinstance(group.get("pgid"), int):
                    start = group.get("start")
                    named.append((group["pgid"], start if isinstance(start, int) else None))
            lost, key = marker.get("lost"), marker.get("key")
            if isinstance(lost, dict) and isinstance(key, str) and (until := parse_iso(lost.get("until"))) is not None:
                self._lost[key] = (str(lost.get("worker") or ""), until.timestamp())
        try:
            stopped = stop_named(named)
        except GroupsAlive as exc:
            raise ContraagentError(
                f"{exc} of agents that an earlier attempt of this run left running did not end when killed: "
                "no task starts beside them; end them, then resume"
            ) from None
        if stopped:
            self._log(logging.WARNING, f"stopped {stopped} process group(s) of agents that an earlier attempt of this run left running")

    def _clear_inflight(self) -> None:
        """Remove the in-flight markers an earlier attempt of this run left: with the run
        lock held, no other process runs a task of it. The marker of a task whose attempt
        did not finish (`_unfinished`) stays until the task starts again, which writes it
        anew, and a deferral of the task leaves it (`_record_deferral`): a resume that does
        not run the task to its end leaves the next one to run it again. A marker that stays
        is written again without the process that ran its attempt (`journal.without_process`), for
        none runs it now: a marker that names a process is of an attempt that ran as the
        latest invocation ended (`_close_cut_cancels`). A marker that cannot be removed or
        written again is said and counted (`_never_fails`)."""
        keep = {layout.task_entry(layout.INFLIGHT, key) for key in self._unfinished}
        for path in (self.dir / layout.INFLIGHT).glob("*.json"):
            if path.relative_to(self.dir).as_posix() in keep:
                with self._never_fails(layout.INFLIGHT, path=path):
                    without_process(path)
                continue
            with self._never_fails(layout.INFLIGHT, path=path):
                path.unlink(missing_ok=True)

    def _end_cut_lines(self) -> None:
        """End the last line of each log this run appends to whose write was cut (`files.end_line`):
        the logs of `layout.LOGS`, the tasks' notices logs, their emitted rows logs, their
        checkpoints logs and the pipeline logs, not the transcripts a coding agent writes.
        With the run lock held, no other process of the run writes them; a notices log is ended
        under the lock of the run's notices, an emitted rows log under that of the run's emitted
        rows, which a sender and a tool call take too, and a checkpoints log under that of the
        run's checkpoints. A line whole but for its newline is read from then on, and a line
        cut inside a row stays no row: ended by the next append instead, it would become a row
        after the rows the run counted as it opened (`Journal.count`). The journal's must be ended
        (`Journal.end_line`); a line of another log that cannot be is said and counted
        (`_never_fails`), and the next append to that log ends it."""
        self.journal.end_line()
        for name in layout.LOGS:
            if name != layout.JOURNAL:
                with self._never_fails(name, path=self.dir / name):
                    end_line(self.dir / name)
        for log in sorted((self.dir / layout.NOTICES).glob("*.jsonl")):
            with self._never_fails(layout.NOTICES, path=log):
                notices.end_line(log)
        for log in sorted((self.dir / layout.EMITTED).glob("*.jsonl")):
            with self._never_fails(layout.EMITTED, path=log):
                emitted.end_line(log)
        for log in sorted((self.dir / layout.CHECKPOINTS).glob("*.jsonl")):
            with self._never_fails(layout.CHECKPOINTS, path=log):
                checkpoints.end_line(log)
        for log in sorted((self.dir / layout.PIPELINE).glob("*.jsonl")):
            with self._never_fails(layout.PIPELINE, path=log):
                end_line(log)

    def _close_notices_left(self, *, queued: bool = False) -> None:
        """Close every task's notices log (`runs.notices.close`): as the run opens, the lives an
        earlier invocation left open (a task deferred, or running as it ended), so that no notice
        of flow code sent in one invocation is handed in the next, whose flow code sends its own;
        and at its teardown, so that a Python task that reads its notices ends. At the teardown
        the log of each task this process started is closed too, made when there is none: a
        Python task that was never sent a notice asks a log that does not exist, and its
        iteration ends only once the log says its life ended, or the run knows it did
        (`_end_notices`). As the run opens (`queued`), so is
        the log of each task an earlier invocation queued (`plan.jsonl`) and left with none: its
        first life began as it was queued, and the end of that invocation, by an error that left
        the queue or a signal, closed no log of it. A `closed` row this invocation could not write
        is tried again. A log of a task whose key the run does not know that cannot be closed is said and
        counted (`_never_fails`); one of a task it knows is ended in memory (`_end_notices`)."""
        keys = set(self._marked)
        if queued:
            try:
                plan = read_log(self.dir / layout.PLAN).rows
            except OSError as exc:  # the logs of the tasks it names stay as they are
                self._record_failed(layout.PLAN, exc, path=self.dir / layout.PLAN, done="read")
                plan = []
            keys |= {row["key"] for row in plan if isinstance(row.get("key"), str) and row["key"]}
        for key in sorted(keys):
            self._end_notices(key, again=True)
        named = {notices.path_of(self.dir, key) for key in keys}
        for log in sorted(set((self.dir / layout.NOTICES).glob("*.jsonl")) - named):
            with self._never_fails(layout.NOTICES, path=log):
                notices.close(log)

    def _open_spend(self) -> None:
        """What the run's launches spent, every earlier invocation's, read from its spend log
        (`runs.spend`) with the run lock held: each reservation with no charge after it, of a
        launch the end of an earlier invocation cut, is charged at its amount. A line that does
        not read is a warning line. A log that cannot be read raises `ContraagentError`, as a
        journal does: what the run spent is not known. So does a log to which those charges
        cannot be appended, before any task runs: a later charge of the same task, of a round
        with no run spend cap, would close the reservation it left open, and a later
        invocation would no longer count the launch that was cut."""
        log = spend_log.path_of(self.dir)
        try:
            found = spend_log.read(log)
        except OSError as exc:
            raise ContraagentError(
                f"cannot read {log.as_posix()} ({type(exc).__name__}: {exc}); what the run spent is not known, so it is left as it is"
            ) from exc
        for n in found.unread:
            self._log(logging.WARNING, f"[error] {log.as_posix()} line {n} does not read; what it records is not counted")
        try:
            spent = spend_log.charge_open(log, found).spent
        except OSError as exc:
            cut = "the charge of 1 launch" if len(found.open) == 1 else f"the charges of {len(found.open)} launches"
            raise ContraagentError(
                f"cannot append to {log.as_posix()} {cut} an earlier invocation's end cut "
                f"({type(exc).__name__}: {exc}); resume the run when it can be written"
            ) from exc
        self._spend = RunSpend(None, spent, log)

    def _close_cut_cancels(self) -> list[tuple[str, str]]:
        """Record the attempts of cancelled tasks that the end of the earlier invocation cut
        (`Pipeline.lean`'s `cutCancels`): of each key the resume names as cut whose cancel of cause
        `flow` the cancels log records (`runs.cancels.kept`), and whose in-flight marker names the process that ran the attempt,
        so that the attempt ran as that invocation ended (`_write_marker`, `_clear_inflight`).
        The cancel came before the cut, so the attempt's outcome is the cancel. In the order the
        attempts started (`_starts`), the life of the task's emitted rows that the attempt ran in
        is closed with the count of its complete rows (`EmittedLog.finish`), and the journal
        gets the attempt's row, `cancelled`, with the cancel's reason, naming that life, which
        the marker names. From then on the task is one a resume gives from its record
        (`pipeline._Wiring.replays`). Before anything starts: a marker that does not read, a
        cancels log that cannot be read, or a close or a row that cannot be written raises
        `ContraagentError`, and the run does not begin; the next resume records what this one
        did not, and a life this one closed stays as it is. The id of each task and the attempt
        id of its row, in order."""
        if not self._unfinished:
            return []
        log = cancels_log.path_of(self.dir)
        try:
            reasons = cancels_log.kept(cancels_log.read(log).rows)
        except OSError as exc:
            raise ContraagentError(
                f"cannot read {log.as_posix()} ({type(exc).__name__}: {exc}); the attempts of cancelled tasks "
                "that the end of the run cut would not be recorded, so the run is left as it is"
            ) from exc
        cut: list[tuple[int, str, dict[str, Any]]] = []
        for key in sorted(k for k in self._unfinished if k in reasons):
            path = self.dir / layout.task_entry(layout.INFLIGHT, key)
            try:
                marker = json.loads(read_document(path))
                if not isinstance(marker, dict):
                    raise ValueError("not a JSON object")
            except (OSError, ValueError) as exc:
                raise ContraagentError(
                    f"cannot read the in-flight marker {path.as_posix()} of the cancelled task {key} "
                    f"({type(exc).__name__}: {exc}); remove it, and the resume cancels the task as it is queued"
                ) from exc
            if marker.get("pid"):  # else no attempt of it ran as the invocation ended
                number = marker.get("start_number")
                cut.append((number if type(number) is int else -1, key, marker))
        written: list[tuple[str, str]] = []
        for _, key, marker in sorted(cut, key=lambda c: (c[0], c[1])):
            try:
                emitted.EmittedLog(emitted.path_of(self.dir, key)).finish()
                held = notices.read(notices.path_of(self.dir, key))
                row = JournalRow(
                    ts=now_iso("milliseconds"),
                    run_id=self.run_id,
                    run_group=self.journal.run_group,
                    key=key,
                    attempt=int(marker.get("attempt") or 0),
                    kind=str(marker.get("kind") or ""),
                    executor="python" if marker.get("executor") == "python" else "agent",
                    unit=str(marker.get("unit") or ""),
                    stop=STOP_CANCELLED,
                    ok=False,
                    reason=reasons[key],
                    fingerprint=str(marker.get("fingerprint") or ""),
                    fingerprint_parts=dict(marker.get("fingerprint_parts") or {}),
                    outside=str(marker.get("outside") or ""),
                    notified=held.notified,
                    life=held.life,
                    attempt_id=uuid.uuid4().hex,
                    flow_call=marker.get("flow_call"),
                )
                self.journal.append_row(row)
            except (OSError, ValueError) as exc:
                raise ContraagentError(
                    f"cannot record the cut attempt of the cancelled task {key} ({type(exc).__name__}: {exc}); "
                    "resume the run when the run directory can be written"
                ) from exc
            written.append((str(marker.get("id") or ""), row.attempt_id))
        return written

    def _cancel_reasons(self) -> dict[str, str]:
        """The reason of each cancel of cause `flow` the run's invocations recorded, by key
        (`runs.cancels.kept`), read once from the cancels log before anything is queued, after the
        run ended the log's cut last line: a task of one of these keys is cancelled as it is
        queued, and never starts. A cancel of cause `redone` held in its invocation only, and is
        not among them. A line that does not read is a warning line, and no cancel. A log that
        cannot be read raises `ContraagentError`, as a journal does: a task it records as
        cancelled would start again."""
        log = cancels_log.path_of(self.dir)
        try:
            found = cancels_log.read(log)
        except OSError as exc:
            raise ContraagentError(
                f"cannot read {log.as_posix()} ({type(exc).__name__}: {exc}); the tasks it records as cancelled "
                "would start again, so the run is left as it is"
            ) from exc
        for n in found.unread:
            self._log(logging.WARNING, f"[error] {log.as_posix()} line {n} does not read; it records no cancel")
        return cancels_log.kept(found.rows)

    def _arrival_records(self) -> dict[tuple[str, int], list[RecordedArrival]]:
        """The record of each `Arrivals` of the run's earlier invocations, by the id of its flow
        call and its number in that flow call, read once from the arrivals log (`runs.arrivals`)
        before anything is queued, after the run ended the log's cut last line. A line that does
        not read is a warning line. A log that cannot be read is said and counted
        (`record_failures`), and the run goes on with no record: each `Arrivals` then gives its
        items in the order they arrive, which is sound, and records them."""
        log = arrivals_log.path_of(self.dir)
        try:
            found = arrivals_log.read(log)
        except OSError as exc:
            self._record_failed(layout.ARRIVALS, exc, path=log, done="read")
            return {}
        for n in found.unread:
            self._log(logging.WARNING, f"[error] {log.as_posix()} line {n} does not read; the order it records is not followed")
        return arrivals_log.records(found.rows)

    def _deadline_times(self) -> dict[tuple[str, int], datetime]:
        """The time of each deadline of the run's earlier invocations, by the id of its flow call
        and its number in that flow call, read once from the deadlines log (`runs.arrivals`) before
        anything is queued, after the run ended the log's cut last line: a deadline made again
        passes then. A line that does not read is a warning line. A log that cannot be read raises
        `ContraagentError`, as the cancels log does: the deadlines it records would pass at another
        time."""
        log = arrivals_log.deadlines_path_of(self.dir)
        try:
            found = arrivals_log.read_deadlines(log)
        except OSError as exc:
            raise ContraagentError(
                f"cannot read {log.as_posix()} ({type(exc).__name__}: {exc}); the deadlines it records would pass "
                "at another time, so the run is left as it is"
            ) from exc
        for n in found.unread:
            self._log(logging.WARNING, f"[error] {log.as_posix()} line {n} does not read; it records no deadline")
        return arrivals_log.deadline_times(found.rows)

    def _cap_spend(self, cap: float | None) -> RunSpend:
        """The run's spend (`RunSpend`) under the run spend cap `cap` for this invocation (None:
        none), which `run.json` records (`max_run_spend_usd`); the runners of the run reserve
        from it (`agent_runner`). Set before anything launches."""
        self._spend.cap = cap
        self.update_info(max_run_spend_usd=cap)
        return self._spend

    def _refuse_existing(self, journal: LogRows) -> None:
        """`RunExists` when the journal holds a run: a line that does not read was a row too, and
        so was a last line cut short."""
        if count := len(journal.rows) + len(journal.unread) + journal.cut_short:
            raise RunExists(self.dir, count)

    # --- lock and lifecycle ------------------------------------------------

    def _acquire(self) -> None:
        """Hold the run's lock (`locks`) until `close()` or process exit. Process exit, normal
        or killed, always releases it, which is what makes this safe under SIGKILL."""
        path = self.runs_dir / f"{self.run_id}.lock"
        fd = os.open(path, os.O_CREAT | os.O_RDWR, 0o644)
        try:
            taken = locks.try_lock(fd)
        except OSError as exc:  # no lock on this file system (ENOLCK on some NFS mounts)
            os.close(fd)
            raise OSError(exc.errno, f"cannot lock {path}: {exc.strerror}; the runs directory needs a file system with file locks") from exc
        if not taken:
            os.close(fd)
            raise RunLocked(
                f"another process already holds run id {self.run_id!r} ({path}); wait for it or pick a different run id"
            ) from None
        self._lock_fd = fd

    def close(self) -> None:
        """Release the run lock (process exit releases it too), and put back the signal
        handlers `stop_on_signals` replaced, after the teardown a signal started has ended.
        The sessions its agent runners kept for the answer rounds of tasks that still wait
        are discarded."""
        closing, self._closing = self._closing, []
        for close in closing:
            try:
                close()
            except Exception:  # what cannot be removed stays behind; the run's end goes on
                _logger.warning("[close] a session kept for an answer round could not be discarded", exc_info=True)
        if self._restore_signals is not None:
            self._restore_signals()
            self._restore_signals = None
        if self._lock_fd is not None:
            os.close(self._lock_fd)
            self._lock_fd = None

    def __enter__(self) -> Run:
        """The run, as the current run of `contraagent.log`, `save` and `pipeline_table`
        until the `with` ends."""
        self._writing = writing_into(self.dir.resolve(), self.config)
        self._writing.__enter__()
        return self

    def __exit__(self, *exc: object) -> None:
        writing, self._writing = self._writing, None
        try:
            self.close()
        finally:
            if writing is not None:
                writing.__exit__(None, None, None)

    def cursor(
        self, *, stages: Iterable[object] | None = None, steps: Iterable[object] | None = None, skip_when_completed: Iterable[object] = ()
    ) -> CursorStore:
        """This run's resume cursor, at `runs/<id>/cursor.json` where the monitor
        looks for it. `stages` / `steps` are the legal vocabulary (see `CursorStore`)."""
        return CursorStore(self.dir / layout.CURSOR, self.run_id, stages=stages, steps=steps, skip_when_completed=skip_when_completed)

    def finish(self) -> None:
        """Mark the run finished in run.json. The monitor then shows it as no
        longer live even while this process stays up (to serve a monitor, say)."""
        self.update_info(finished_at=now_iso())

    @property
    def uid(self) -> str:
        """The run's `run_uid`: the id no other run has, on any host, kept by a resume."""
        info = self._info() or {}
        return str(info.get("run_uid") or self.run_id)

    def update_info(self, **fields: Any) -> None:
        """Merge `fields` into run.json (what the monitor shows about this run)."""
        info = self._info() or {}
        info.update(fields)
        write_document(self.dir / layout.RUN_INFO, json.dumps(info), fsync=True)

    def _info(self) -> dict[str, Any] | None:
        """`run.json` as this run directory holds it; None only when it is absent.
        ContraagentError when it cannot be read or does not read: made again, it would lose
        the run's `run_uid` and run format."""
        path = self.dir / layout.RUN_INFO
        try:
            text = read_document(path)
        except FileNotFoundError:
            return None
        except OSError as exc:
            raise ContraagentError(f"cannot read {path.as_posix()} ({type(exc).__name__}: {exc}); it is left as it is") from exc
        if (info := parse_info(text)) is None:
            raise ContraagentError(
                f"{path.as_posix()} does not read as a JSON object and is left as it is: restore it, "
                "or remove it to go on with the run under a new run_uid"
            )
        return info

    def on_teardown(self, callback: Callable[[], None]) -> None:
        """Register a stop callback (a server, a VM lease) for `teardown`."""
        self._teardown_callbacks.append(callback)

    def teardown(self) -> None:
        """Stop the live agents and every registered callback. Idempotent, never raises.

        Reached from the main thread, the thread a signal wakes (`stop_on_signals`) and
        atexit, possibly overlapping, so the flag is claimed under a lock; a call that
        finds a teardown already under way returns at once.
        """
        if not self._teardown_lock.acquire(blocking=False):
            return
        try:
            if self._torn_down:
                return
            self._torn_down = True
        finally:
            self._teardown_lock.release()
        if self._on_stop is not None:
            try:
                self._on_stop()
            except Exception as exc:  # teardown never raises
                _logger.warning("[teardown] %s", exc)
        _teardown.run(*self._teardown_callbacks)

    def stop_on_signals(self) -> None:
        """Run `teardown` on SIGTERM and SIGINT until `close()`: an interrupted run stops its
        agents, whose sessions of their own a terminal's Ctrl-C does not reach. The teardown
        runs on a thread of its own, never in the signal handler, so it cannot wait for a
        lock the interrupted main thread holds; `close()` waits for it to end. SIGTERM then
        ends the process by its default action. Only on the main thread (Python's signal
        handlers live there); elsewhere it does nothing."""
        if threading.current_thread() is threading.main_thread() and self._restore_signals is None:
            self._restore_signals = _teardown.install_signal_handlers(self.teardown)

    def install_signal_handlers(self) -> None:
        """Run `teardown` on SIGTERM/SIGINT and at interpreter exit."""
        import atexit

        _teardown.install_signal_handlers(self.teardown)
        atexit.register(self.teardown)

    # --- journal -----------------------------------------------------------

    def record_taken_over(self, result: TaskResult, earlier: Mapping[str, Any], run_id: str) -> None:
        """Journal a task this run took over from run `run_id`, which it resumes from: the row
        of its skipped result, with the fingerprint, its parts, the outside state, the digest
        of the file it fills in and that file (`output_of_after`, `output_of_file`) and the
        life (`life`) of `earlier`, that run's last row of the
        task, and `resumed_from`. A row that cannot be written is said as `record_attempt`
        says it."""
        key = result.task.key
        try:
            row = self.journal.row(result).model_copy(
                update={
                    "fingerprint": str(earlier.get("fingerprint") or ""),
                    "fingerprint_parts": dict(earlier.get("fingerprint_parts") or {}),
                    "outside": str(earlier.get("outside") or ""),
                    "output_of_after": str(earlier.get("output_of_after") or ""),
                    "output_of_file": str(earlier.get("output_of_file") or ""),
                    # The life that row names, not the copied logs' current one: the flow was given its rows
                    # (`skipped_emitted`), and the ids of the notices flow code sends the task again take effect in it.
                    "life": named_life(earlier),
                    # The attempt it takes over: an `Arrivals` that named it in that run's record follows it.
                    "attempt_id": str(earlier.get("attempt_id") or ""),
                    "resumed_from": run_id,
                }
            )
            self.journal.flush_output(result.task)
            self.journal.append_row(row)
        except Exception as exc:  # the task's result stands; the run fails at its end
            self._record_failed(layout.JOURNAL, exc, key)

    def record_attempt(self, result: TaskResult) -> None:
        """Journal one finished attempt, and say so in one progress line. The queue of `queue`
        journals the result of every task it ends; pass it as
        `RetryingRunner(on_attempt=run.record_attempt)` for the attempts before the last.

        The row says whether flow code sent the task's current life a notice, and names the
        current life of its emitted rows for a task whose kind emits rows (`Journal.row`).

        A row that cannot be written does not raise: a warning line names the file and the
        error, and `Pipeline.run` raises at the end of the run, since a resume would run the
        task again. The task's in-flight marker then stays at its end and at a deferral: the
        next resume finds no row of the task after the place the
        marker holds, and runs it again, or judges it by the row when the write left the
        whole of it on disk after all. A `LaunchResult` that cannot be written to
        `launches.jsonl` gets the warning line only.

        A fresh attempt follows the attempt, so its row marks no result that flow code is given
        (`Journal.attempt_of`): when the fresh attempt launches nothing, the task is deferred,
        and the queue journals no row of it."""
        self._journal_attempt(result, followed=True)

    def _journal_attempt(self, result: TaskResult, *, followed: bool) -> None:
        """Journal `result` as `record_attempt` says: of an attempt a fresh attempt follows in its
        task's runner (`followed`), or of a result the queue ended (`_journal_queue_result`). Of a
        result the queue ended whose task the run holds a cancel of, flow code gets the cancel
        whatever the attempt ended with: the progress line says `cancelled`, and the row records
        the attempt as it ended. The row is a step of the run (`steps`, `finished`), whether or not
        it could be written; so is the start of the fresh attempt that follows (`started`)."""
        cancelled = not followed and self._cancel_of is not None and self._cancel_of(result.task.key) is not None
        key = result.task.key

        def launch_failed(exc: Exception) -> None:
            self._record_failed(layout.LAUNCHES, exc, key)

        with steps.noted("finished", run=self, result=result):  # a step of the run, written or not
            try:
                row = self.journal.append(result, on_launch_error=launch_failed, followed=followed)
            except Exception as exc:  # the task's result stands; the run fails at its end
                with self._failures_lock:
                    self._row_failed.add(key)
                self._record_failed(layout.JOURNAL, exc, key)
                row = None
        if followed:  # the fresh attempt starts: a step of the run
            with steps.noted("started", run=self, key=key, attempt=result.task.attempt + 1):
                if row is not None:
                    self._mark_fresh(result.task, row.attempt_id)
        if row is None:
            return
        if self._estimates is not None:
            self._estimates.observe_attempt(row.model_dump())
        launched = result.launch_result
        rounds = launched.rounds if launched is not None else None
        line = f"[end] {result.task.key}: {STOP_CANCELLED if cancelled else result.stop} in {result.wall_s:.1f}s"
        if cancelled and result.stop != STOP_CANCELLED:  # the cancel came as the attempt ended
            line += f", its attempt ended {result.stop} as the cancel came"
        if rounds and rounds > 1 and launched is not None and launched.round_errors and launched.round_errors[0]:
            # Why the first round went back: the correction is otherwise only a count here.
            first = " ".join(launched.round_errors[0][0].split())
            # A path in the run's directory as the run names it, so the cause fits in the line.
            for root in (self.dir.resolve().as_posix() + "/", self.dir.as_posix() + "/", str(self.dir.resolve()) + os.sep):
                first = first.replace(root, "")
            line += f", {rounds} rounds (round 1: {first[:160]}{'…' if len(first) > 160 else ''})"
        elif rounds and rounds > 1:
            line += f", {rounds} rounds"
        line += ", output unwrapped from the final message" if launched is not None and launched.unwrapped else ""
        line += f", on {result.route}" if len(result.hops) > 1 else ""
        self._log(logging.INFO, line)

    def rows(self) -> list[dict[str, Any]]:
        return self.journal.rows()

    def _record_failed(self, name: str, error: Exception, about: str = "", path: Path | None = None, *, done: str = "written") -> None:
        """A record of the run, its file `name` in the run directory, that could not be
        written (`done`: or read, as the poll of an emitted rows log): count it, keep the first
        error of a journal row, and say so in a warning progress line with the file, the task
        or flow call it is `about`, and the error. Called from the queue's threads too."""
        with self._failures_lock:
            self._failures[name] = self._failures.get(name, 0) + 1
            if name == layout.JOURNAL and self._journal_error is None:
                self._journal_error = error
        what = f" for {about}" if about else ""
        after = "; a resume runs the task again, and the run fails at its end" if name == layout.JOURNAL else ""
        file = (path or self.dir / name).as_posix()
        self._log(logging.WARNING, f"[error] {file} not {done}{what}: {type(error).__name__}: {error}{after}")

    @contextlib.contextmanager
    def _never_fails(self, name: str, about: str = "", path: Path | None = None) -> Generator[None]:
        """The write in the block is of a record only the monitor reads: when it fails, it
        is said and counted (`_record_failed`), and the run goes on."""
        try:
            yield
        except Exception as exc:
            self._record_failed(name, exc, about, path)

    def _record_failures(self) -> dict[str, int]:
        """How many writes of each record file failed so far, by file name, with the reads the
        run's poll of the emitted rows logs could not make; empty: none."""
        with self._failures_lock:
            return dict(self._failures)

    def _journal_failure(self) -> ContraagentError | None:
        """The error that ends a run some of whose journal rows could not be written; None
        when every row was written."""
        with self._failures_lock:
            error, count = self._journal_error, self._failures.get(layout.JOURNAL, 0)
        if error is None:
            return None
        rows = "1 journal row" if count == 1 else f"{count} journal rows"
        failure = ContraagentError(
            f"{rows} of run {self.run_id} could not be written to {(self.dir / layout.JOURNAL).as_posix()} "
            f"(first: {type(error).__name__}: {error}); those tasks finished, but a resume runs them again"
        )
        failure.__cause__ = error
        return failure

    # --- running tasks -----------------------------------------------------

    def agent_runner(
        self,
        backends: Backend | Mapping[str, Backend],
        configs: Mapping[str, KindConfig],
        *,
        adapter: TaskAdapter | None = None,
        routers: Mapping[str, Router] | None = None,
        model: str = "",
        model_failover: bool = False,
        credentials: Mapping[str, Credential] | None = None,
        env: Mapping[str, str] | None = None,
        keep_transcripts: bool = False,
        cwd: Path | str | None = None,
        input_roots: Mapping[str, Path] | None = None,
        scopes: Sequence[TaskScope] = (),
        enrichers: Sequence[ResultEnricher] = (),
        rests: CredentialRests | None = None,
        on_worker: Callable[[str, Backend], Backend] | None = None,
    ) -> AgentRunner:
        """An `AgentRunner` whose launches are attributed to this run and recorded under it, each
        launch round in the run's spend log (`spend.jsonl`) too; every argument is the
        `AgentRunner`'s."""
        runner = AgentRunner(
            backends,
            configs,
            run_dir=self.dir,
            run_id=self.run_id,
            adapter=adapter,
            routers=routers,
            model=model,
            model_failover=model_failover,
            credentials=credentials,
            env=env,
            keep_transcripts=keep_transcripts,
            cwd=cwd,
            input_roots=input_roots,
            scopes=scopes,
            enrichers=enrichers,
            rests=rests,
            on_worker=on_worker,
        )
        runner._report = self._record_failed
        runner._run_spend = self._spend
        # The sessions kept for answer rounds of tasks that still wait as the run ends go with it.
        self._closing.append(runner._discard_sessions)
        self.on_teardown(runner._discard_sessions)
        return runner

    def python_runner(
        self,
        inner: TaskRunner | None = None,
        adapter: TaskAdapter | None = None,
        cwd: str | Path | None = None,
        *,
        scopes: Sequence[TaskScope] = (),
        enrichers: Sequence[ResultEnricher] = (),
    ) -> PythonTaskRunner:
        """The runner for a queue that mixes Python tasks with agent tasks: Python
        tasks run in-process with their declared contracts checked, agent tasks go
        to `inner` (`RetryingRunner(...)`). Each attempt of a Python task is journaled:
        a retried one here, the last by the queue. `scopes` / `enrichers` wrap each
        attempt of a Python task (`PythonTaskRunner`)."""
        runner = PythonTaskRunner(
            inner,
            adapter=adapter,
            run_dir=self.dir,
            cwd=cwd,
            on_failed_attempt=self.record_attempt,
            scopes=scopes,
            enrichers=enrichers,
            config=self.config,
        )
        runner._report = self._record_failed
        runner._notices_ended = self._notices_ended
        return runner

    def estimator(self) -> JournalEstimates:
        """The estimates of durations and tails (`JournalEstimates`): read from the recent
        runs when first asked for, then told of this run's plan rows, attempts and flow
        call ends as they are recorded."""
        if self._estimates is None:
            self._estimates = JournalEstimates(self.runs_dir)
        return self._estimates

    def credential_rests(self, credentials: Mapping[str, Credential], rule: QuotaRule | None = None) -> CredentialRests:
        """The run's quota rests (`CredentialRests`) over `credentials`, told the utilization
        readings of the recent runs' journals (this run's included, when resumed): an
        account's windows outlast a run. `run.json` records the caps (`quota_caps`, by
        credential) and the rule's name (`quota_rule`, '' for none); `rests.jsonl` each start
        and end of a rest."""
        rests = CredentialRests(credentials, rule, on_change=self._record_rest)
        caps = {c.credential: c.model_dump(exclude={"credential"}, exclude_none=True) for c in caps_of(credentials)}
        self.update_info(quota_caps=caps, quota_rule=_name_of(rule) if rule is not None else "")
        source = DirectorySource(self.runs_dir)
        for run in recent_runs(source):
            for row in parse_rows(source.lines(run, layout.JOURNAL)[0]):
                for reading in row.get("quota") or ():
                    try:
                        rests.observe(QuotaReading.model_validate(reading))
                    except ValidationError:
                        continue
        return rests

    def queue(
        self,
        runner: TaskRunner,
        *,
        follow_up: FollowUp | None = None,
        resume: bool = False,
        max_concurrent: int = MAX_CONCURRENT,
        deadline_s: float | None = None,
        retry_wait_s: float = RETRY_WAIT_S,
        throttle_s: float = THROTTLE_S,
        skip: Callable[[Task], bool] | None = None,
        grace_s: float = GRACE_S,
        retry_on: frozenset[str] = RETRY_ON,
        throttle_on: frozenset[str] = THROTTLE_ON,
        claim_capacity: Mapping[str, int | PerTask] | None = None,
        estimate: Callable[[Task], float | None] | None = None,
        overdue_s: float = OVERDUE_S,
        slack_s: float | None = None,
        finish_chance: FinishChance | None = None,
        started_at: float | None = None,
    ) -> WorkQueue:
        """A `WorkQueue` over `runner` that records the plan, puts each task's in-flight
        marker on disk before the task runs and journals Python tasks; every other argument is
        the `WorkQueue`'s. It begins and ends the lives of each task's notices and emitted rows
        as the queue reports the task, and a cancel of a running task closes its notices.

        The queue journals the result of every task it ends (`on_result`): an agent task's, a
        Python task's, a task's that the queue cancelled before it launched, and the
        `launch_failed` the queue makes of a runner that raised, as it ends the task, so the
        journal holds the rows in the order the queue ended the tasks. The attempts before an
        agent task's last are journaled by `RetryingRunner(on_attempt=run.record_attempt)`, a
        Python task's by the Python runner, as each fresh attempt follows. `resume=True` skips every
        task an earlier attempt finished, unless `skip` is given. `retry_on` and `throttle_on`
        default to the stops of a coding agent's failure (`api_error`, `no_output`,
        `launch_failed`) and of its rate limit (`rate_limited`); `estimate`, to what the
        recent runs' journals say (`Run.estimator`), and then `finish_chance` to the same
        estimates' (`JournalEstimates.finish_chance`). A `PerTask` entry of `claim_capacity`
        is sized by this host and the memory its tasks' agents hold.
        """
        if skip is None and resume:
            skip = resume_skip(
                self.journal.last_rows(),
                self.journal.reruns,
                warn=lambda line: self._log(logging.WARNING, line),
                unfinished=self._unfinished,
                emitted_count=emitted_counts(self.dir),
                emits=self.journal.emits,
            )
        self._cap_of = lambda task: runner.config(task).max_concurrent
        q = WorkQueue(
            _Marking(runner, self._mark_started, on_cancel=self._cancel_closes, note=self._note_group, wait=self._wait_lost),
            follow_up=follow_up,
            on_event=self._on_event,
            on_result=self._journal_queue_result,
            max_concurrent=max_concurrent,
            deadline_s=deadline_s,
            retry_wait_s=retry_wait_s,
            throttle_s=throttle_s,
            skip=skip,
            grace_s=grace_s,
            retry_on=retry_on,
            throttle_on=throttle_on,
            claim_capacity=sized(claim_capacity) if claim_capacity else None,
            estimate=estimate if estimate is not None else self.estimator().estimate,
            overdue_s=overdue_s,
            slack_s=slack_s,
            finish_chance=finish_chance if finish_chance is not None or estimate is not None else self.estimator().finish_chance,
            started_at=started_at,
        )
        self.update_info(max_workers=q.max_concurrent)
        return q

    def run_python_steps(self, steps: list[tuple[str, Callable[[], None]]]) -> None:
        """Run `(name, fn)` steps as Python tasks, in order, through a queue, each
        queued by the previous one's success. The first failure is re-raised and
        queues nothing further."""
        if not steps:
            return
        failure: list[BaseException] = []

        def make(i: int) -> Task:
            name, fn = steps[i]

            def call():
                try:
                    fn()
                except Exception as exc:
                    failure.append(exc)
                    raise

            return make_python_task(name, call)

        index = {make_python_task(name, fn).key: i for i, (name, fn) in enumerate(steps)}

        def follow_up(res: TaskResult) -> list[Task]:
            i = index[res.task.key]
            return [make(i + 1)] if res.ok and i + 1 < len(steps) else []

        q = self.queue(self.python_runner(), follow_up=follow_up, max_concurrent=1)
        q.add(make(0))
        q.run()
        if failure:
            raise failure[0]

    # --- queue callbacks ---------------------------------------------------

    def _journal_queue_result(self, res: TaskResult, attempt: int) -> None:
        """Journal the result of each attempt the queue ends (`on_result`): the one an agent
        task's runner or a Python task's returned, the `launch_failed` the queue makes of a runner
        that raised, and the queue's own result of a task it cancelled while the task was queued
        (attempt 0). `Journal.attempt_of` names its row. The row of an attempt that ended
        `cancelled` holds the reason of the cancel the run recorded (`Pending.cancel(reason)`,
        `unawaited`), whatever reason the runner gave it. Its progress line says what flow code
        gets: `cancelled` once the run recorded a cancel of the task, also of an attempt that ended
        otherwise as the cancel came."""
        if res.stop == STOP_CANCELLED and self._cancel_of is not None and (reason := self._cancel_of(res.task.key)) is not None:
            res = replace(res, reason=reason)
        self._journal_attempt(res, followed=False)

    def _on_event(self, event: str, task: Task | None, **fields) -> None:
        """What the run does with an event of its queue, as `lean/Contraagent/Pipeline/Pipeline.lean`
        says (`handle`): `queued` records the plan and begins a new life of the task's notices
        (`runs.notices.reopen`); the first `start` of the task in this invocation begins a life
        of its emitted rows, when its kind emits rows (`_begin_life`; its marker is written as it
        runs, `_Marking`), and a later `start` begins it when that one could not; `asked` keeps
        the task's marker, its notices and its life of emitted rows, for its attempt goes on once
        its answer comes, and the run wakes it at once when the answer is in its notices log
        already (`_on_asked`); the marker is written again without this process while the task
        waits, and with it once `continued` (`_mark_waiting`); `end` and `deferred` end that life,
        close the task's notices, then remove its marker, or leave it (`_keep_marker`,
        `_record_deferral`). Whoever drives the flows is told of each start (`_on_start`), after
        the life began, and of each end and deferral (`_on_end`), after the marker."""
        if event == "queued" and task is not None:
            self._record_plan(task)
            self._reopen_notices(task)
        elif event in ("start", "end") and task is not None:
            if event == "start":
                self._starts[task.key] = next(self._start_numbers)
                if task.key not in self._lives:
                    self._begin_life(task)
                if self._on_start is not None:
                    self._on_start(task)
                why = self.journal.reruns.get(task.key, "") if fields.get("attempt") == 1 else ""
                # The credential its task call names, when that is in effect (the kind's is in `[route]`).
                cred = f" credential={task.credential}" if task.credential else ""
                self._log(logging.INFO, f"[start] {task.key}{cred}" + (f": runs again, {why}" if why else ""))
            else:
                self._finish_life(task)
                self._close_notices(task)
                if self._failed_row(task.key):
                    self._keep_marker(task)
                else:
                    self._unmark(task)
                if fields.get("stop") == "skipped":
                    self._log(logging.INFO, f"[skip] {task.key}: finished in an earlier attempt of this run")
                if self._on_end is not None:
                    self._on_end(task, str(fields.get("stop") or ""))
        if event == "deferred" and task is not None:
            cause = fields.get("cause")
            self._finish_life(task)
            self._close_notices(task)
            self._record_deferral(task, str(fields.get("reason") or ""), cause if isinstance(cause, DeferralCause) else None)
            if self._on_end is not None:
                self._on_end(task, STOP_DEFERRED)
        if event == "asked" and task is not None:
            question = int(fields.get("question") or 0)
            self._log(logging.INFO, f"[asked] {task.key}: waits for the answer to question {question}")
            self._mark_waiting(task, waiting=True)
            if self._on_asked is not None:
                self._on_asked(task.key, question)
        elif event == "continued" and task is not None:
            self._log(logging.INFO, f"[continued] {task.key}: its answer came; its attempt goes on")
            self._starts[task.key] = next(self._start_numbers)
            self._mark_waiting(task, waiting=False)
        if event == "duplicate_key_refused":
            self._log(logging.WARNING, f"[refused] {fields.get('key')}: already in flight")
        elif event == "retry" and task is not None:
            wait = f" in {fields['wait_s']:.0f}s" if isinstance(fields.get("wait_s"), (int, float)) else ""
            self._log(logging.INFO, f"[retry] {task.key}: {fields.get('stop') or 'no progress'}; again{wait}")
        elif event == "note" and "follow_up_failed" in fields:
            self._log(logging.WARNING, f"[error] {task.key if task is not None else '?'}: follow_up() raised {fields['follow_up_failed']}")
        elif event == "note" and (failed := _hook_failure(fields)):
            self._log(logging.WARNING, f"[error] {task.key if task is not None else '?'}: {failed}")
        elif event == "note" and isinstance(fields.get("context_warned"), dict) and task is not None:
            w = fields["context_warned"]
            peak, budget = w.get("peak_context") or 0, w.get("context_budget") or 0
            share = f" ({100 * peak // budget}% of context_budget {budget})" if budget else ""
            self._log(
                logging.WARNING,
                f"[context] {task.key}: peak context {peak} tokens{share}, past context_warn_pct {w.get('context_warn_pct')}%",
            )

    def _close_notices(self, task: Task) -> None:
        """The task's current life ended, as it ended, was deferred or was cancelled while it
        ran (`_end_notices`)."""
        self._end_notices(task.key)

    def _end_notices(self, key: str, *, again: bool = False) -> None:
        """The current life of the notices of `key` ended: no notice is sent to it or handed after
        (`runs.notices.close`), so a Python task's iteration of its notices ends. The run knows the
        life ended whether or not its `closed` row reaches the file. A row that cannot be appended
        (a full disk) is said and counted, and the run keeps the end in memory (`_unclosed`), with
        the rows the file held then: a Python task of this process that reads its notices stops
        (`_notices_ended`), the run reads the log with the row among them (`_known_notices`), so it
        decides each outcome and refuses a later notice as of a closed life, and the row is written
        as a new life begins (`_reopen_notices`), at the run's teardown (`again`) or as a resume
        opens the run (`_close_notices_left`). `lean/Contraagent/Pipeline/Pipeline.lean` describes
        the log as the run knows it."""
        if key in self._unclosed and not again:
            return
        log = notices.path_of(self.dir, key)
        try:
            notices.close(log)
        except Exception as exc:
            self._record_failed(layout.NOTICES, exc, key, log)
            if key not in self._unclosed:
                try:
                    held: int | None = len(read_rows(log))
                except OSError:
                    held = None
                self._unclosed[key] = held
            return
        self._unclosed.pop(key, None)

    def _notices_ended(self, key: str) -> bool:
        """Whether the run ended the current life of the notices of `key` without its `closed` row
        reaching the file (`_end_notices`): a Python task that reads its notices stops."""
        return key in self._unclosed

    def _known_notices(self, key: str) -> Callable[[list[dict]], list[dict]] | None:
        """The log of the notices of `key` as the run knows it, of the rows of its file: with the
        `closed` row the run could not write (`runs.notices.ended_at`); None when the file holds
        what the run knows."""
        if key not in self._unclosed:
            return None
        return notices.ended_at(self._unclosed[key])

    def _cancel_closes(self, task: Task) -> None:
        """The queue cancels `task`, which runs: its notices close (`_close_notices`), and whoever
        drives the flows reads them (`_on_closed`)."""
        self._close_notices(task)
        if self._on_closed is not None:
            self._on_closed(task.key)

    def _reopen_notices(self, task: Task) -> None:
        """The task was queued: a new life of its notices begins when the one before it ended
        (`runs.notices.reopen`), so a notice sent while the task is queued is held for it, after the
        `closed` row the run could not write as the life before it ended (`_unclosed`). A log that
        cannot be reopened is said and counted (`_never_fails`), and the run no longer holds the end
        in memory: the task runs in the life the file holds, its answers and its notices go on."""
        log = notices.path_of(self.dir, task.key)
        ended = task.key in self._unclosed
        self._unclosed.pop(task.key, None)  # the new life goes on, whether or not its row is written
        with self._never_fails(layout.NOTICES, task.key, log):
            notices.reopen(log, ended=ended)

    def _begin_life(self, task: Task) -> None:
        """The task starts, and its emitted rows log did not begin its life in this invocation:
        when its kind emits rows or asks questions (`Journal.emits`), the log begins the life its
        notices log holds now (`runs.notices.life_of`), the task in this invocation, with the
        fingerprint the task starts with, into which its sessions emit; `_lives` holds its
        number. A begin of the life the log holds already writes nothing: it goes on. It begins
        as a carry of the log's current life (`runs.emitted.carry`) when `carries` holds, under
        its kind's cap (`_max_emitted_of`): the rows of that life are copied into the new one
        first, which its sessions are told and the poll gives the flow from 0, and `_carried`
        notes what it carried; else it is a plain begin (`runs.emitted.begin`). A life that
        cannot begin, the notices log unread included, is said and counted (`_record_failed`),
        and the task does not start (`_mark_started`): its rows would have no life to go to, and
        its journal row none to name. A later start of it tries again. A carry whose copy of a
        row cannot be appended is said and counted, and the task starts with the rows copied
        before it."""
        self._unbegun.pop(task.key, None)
        if self.journal.emits is None or not self.journal.emits(task):
            return
        log = emitted.EmittedLog(emitted.path_of(self.dir, task.key))
        cap = self._max_emitted_of(task) if self._max_emitted_of is not None else None
        try:
            life = notices.life_of(notices.path_of(self.dir, task.key))
            if carries(task, log.began_with()):
                carried = log.carry(task.fingerprint, life, max_emitted=cap)
                self._lives[task.key], self._carried[task.key] = carried.life, carried
                if carried.copied and carried.source is not None:
                    self._log(logging.INFO, f"[carry] {task.key}: goes on from {carried.copied} rows of life {carried.source}")
            else:
                self._lives[task.key] = log.begin(task.fingerprint, life)
        except emitted.CarryCut as cut:
            self._lives[task.key], self._carried[task.key] = cut.carried.life, cut.carried
            self._record_failed(layout.EMITTED, cut, task.key, log.path)
        except Exception as exc:
            self._unbegun[task.key] = f"{type(exc).__name__}: {exc}"
            self._record_failed(layout.EMITTED, exc, task.key, log.path)

    def _finish_life(self, task: Task) -> None:
        """The task ended or was deferred: the life of its emitted rows that began in this
        invocation ends, with the rows it holds (`runs.emitted.finish`), before the result
        reaches the flow. A life an earlier invocation began is left as it is, cut or not. One
        that cannot be ended is said and counted (`_never_fails`): a resume runs the task again."""
        if task.key not in self._lives:
            return
        log = emitted.path_of(self.dir, task.key)
        with self._never_fails(layout.EMITTED, task.key, log):
            emitted.finish(log)

    def progress(self, line: str, *, warning: bool = False) -> None:
        """A progress line of the run's (a recording's file kept by hash, its summary): to
        the caller's `progress`, else to this module's logger, at WARNING with `warning`."""
        self._log(logging.WARNING if warning else logging.INFO, line)

    def _log(self, level: int, line: str) -> None:
        """A progress line to the caller's `progress`, else to this module's logger at `level`:
        a refused duplicate or a flow callback that raised is a warning, a retry is routine."""
        if self._progress_to is not None:
            self._progress_to(line)
        else:
            _logger.log(level, "%s", line)

    def _record_plan(self, task: Task) -> None:
        """Record every task a queue accepts, with its dependencies and its origin, in
        `plan.jsonl`: the monitor draws the pipeline from it, including the
        work that has not started yet (the journal only knows what finished).
        A task with no origin (built by hand) has an empty `flow` and `created_from`, and
        `flow_call` null. `base_kind` is there only for an implementation kind, `credential`
        and `cwd` only for a task whose call names one (`Task.credential`, `Task.cwd`),
        `input_files` only for a task
        whose params (its payload's, as JSON) hold input files, `max_concurrent` only for a task whose
        kind has a cap of its own."""
        origin = task.origin
        row = PlanRow(
            ts=now_iso("milliseconds"),
            key=task.key,
            kind=kind_name(task.kind),
            unit=self._unit_of(task),
            claims=list(task.claims),
            after=list(task.after),
            priority=task.priority,
            executor=task.executor,
            flow=list(origin.flow) if origin is not None else [],
            created_from=list(origin.created_from) if origin is not None else [],
            given_from=list(origin.given_from) if origin is not None else [],
            flow_call=origin.flow_call if origin is not None else None,
            base_kind=task.base_kind,
            credential=task.credential,
            cwd=task.cwd.as_posix() if task.cwd is not None else "",
            input_files=input_files_of(getattr(task.payload, "params", None)),
            max_concurrent=self._cap_of(task),
        ).to_dict()
        with self._never_fails(layout.PLAN, task.key):
            self._append(layout.PLAN, row)
        if self._estimates is not None:
            self._estimates.observe_plan(row)

    def _record_deferral(self, task: Task, reason: str, cause: DeferralCause | None) -> None:
        """Record a task the queue deferred in `deferred.jsonl` (a `DeferredRow`): the
        monitor names why it did not run. A task deferred after it started (its runner found
        no way to launch it) loses the marker its start wrote, but for a task an attempt of
        which an earlier end of the run cut (`_unfinished`), and one a row of whose attempts
        could not be written (`record_attempt`): its marker stays, whether the task started or
        not, so that the next resume runs it again too, for its output may hold what that
        attempt wrote (`_keep_marker`)."""
        if task.key in self._unfinished or self._failed_row(task.key):
            self._keep_marker(task)
        else:
            self._unmark(task)
        row = DeferredRow(
            ts=now_iso("milliseconds"), key=task.key, kind=kind_name(task.kind), unit=self._unit_of(task), reason=reason, cause=cause
        )
        with self._never_fails(layout.DEFERRED, task.key):
            self._append(layout.DEFERRED, row.to_dict())
        self._log(logging.INFO, f"[deferred] {task.key}: {reason}")

    def _record_rest(self, event: str, rest: Rest) -> None:
        """One line of `rests.jsonl` (a `RestEvent`): `event` `start` when the credential
        began resting, `end` when it was found not resting again (with the rest that ended)."""
        row = RestEvent.model_validate({"ts": now_iso(), "event": event, **rest.to_dict()})
        with self._never_fails(layout.RESTS, f"credential {rest.credential}"):  # the rest itself holds
            self._append(layout.RESTS, row.model_dump(mode="json", exclude_unset=True))
        self._log(logging.INFO, f"[rest] {rest.text()}" if event == "start" else f"[rest] {rest.credential} rests no more")

    def record_flow_call(
        self,
        event: str,
        call_id: str,
        *,
        parent: str | None = None,
        function: str = "",
        flow: Sequence[Frame] = (),
        state: FlowState | None = None,
        error: BaseException | None = None,
        time_box: TimeBox | None = None,
        started_at: float | None = None,
        raised_at: Frame | None = None,
        raised_by: str | None = None,
        unawaited: Sequence[str] = (),
        ended_at: float | None = None,
    ) -> None:
        """One line of `flow_calls.jsonl` (a `FlowCallRow`). `event` "start": its `parent`,
        `function` and `flow`, the flow path where the parent created it (the parent's frames,
        with their loops' passes, as in `plan.jsonl`; empty for a top flow call). `started_at`
        (`time.time()`): when the flow call started, the start row's `ts`; a flow call may go on
        record after it started (`FlowDriver`). "time_box": a `time_box` of its code (a
        `TimeBoxRecord`), as it entered it, and again once it caught a deferral it caused
        (`expired`).
        "end": its `state` and `error`, `raised_at` and `raised_by` when given, and for a top
        flow call the keys of its `unawaited` tasks when there are any; `ended_at`
        (`time.time()`): when it ended, the end row's `ts` (a top flow call's end may be
        recorded once the flow calls it started have ended)."""
        ts = now_iso()
        if event == "start":
            ts = iso_of(started_at) if started_at is not None else ts
            start = {"ts": ts, "id": call_id, "event": "start", "parent": parent, "function": function, "flow": list(flow)}
            row = FlowCallRow.model_validate(start)
        elif event == "time_box":
            assert time_box is not None
            row = FlowCallRow.model_validate({"ts": ts, "id": call_id, "event": "time_box", "time_box": _time_box_record(time_box)})
        else:
            ts = iso_of(ended_at) if ended_at is not None else ts
            error_text = f"{type(error).__name__}: {error}" if error is not None else None
            end: dict[str, Any] = {"ts": ts, "id": call_id, "event": "end", "state": state, "error": error_text}
            if raised_at is not None:
                end["raised_at"] = raised_at
            if raised_by is not None:
                end["raised_by"] = raised_by
            if unawaited:
                end["unawaited"] = list(unawaited)
            row = FlowCallRow.model_validate(end)
        with self._never_fails(layout.FLOW_CALLS, f"flow call {call_id}"):
            self._append(layout.FLOW_CALLS, row.to_dict())
        if event == "end" and self._estimates is not None:
            self._estimates.flow_call_ended(call_id, state or "")

    def _append(self, name: str, row: dict[str, Any]) -> None:
        append_lines(self.dir / name, [json.dumps(row)])

    def _mark_started(self, task: Task) -> None:
        """Write `task`'s in-flight marker (`inflight/<key>.json`), on disk when this returns,
        before the task runs (`_Marking`); raises when it cannot be written. It holds how many
        rows the journal holds (`journal_rows`): a resume tells by it an attempt that the
        run's end cut from one that finished (`journal.unfinished_keys`). It holds the
        process's pid and start (`processes.start_ticks`) too, so the monitor shows the task
        running even when nothing is a child process (a Python task, a backend that is a
        library call): a marker whose process is gone, or whose pid another process now has,
        is ignored by the monitor, so a crash leaves nothing that looks live.

        `NotStarted`, and no marker, for a task whose life of emitted rows could not begin
        (`_begin_life`), and for one whose marker cannot be written. Once the marker is written,
        the attempt starts: a step of the run (`steps`, `started`)."""
        if (why := self._unbegun.get(task.key)) is not None:
            raise NotStarted(f"the life of its emitted rows could not begin ({why})")
        rows = self.journal.count()
        self._groups.pop(task.key, None)
        self._followed.pop(task.key, None)
        try:
            self._write_marker(task, rows, running=True)
        except Exception as exc:
            raise NotStarted(f"its in-flight marker could not be written ({type(exc).__name__}: {exc})") from exc
        self._marked[task.key] = rows
        with steps.noted("started", run=self, key=task.key, attempt=task.attempt):  # the attempt starts: a step of the run
            pass

    def _write_marker(self, task: Task, rows: int, *, running: bool) -> None:
        """Write `task`'s in-flight marker, holding `rows` (`journal_rows`), on disk when this
        returns; with `running`, this process and its start too, which the monitor reads."""
        path = self.dir / layout.task_entry(layout.INFLIGHT, task.key)
        path.parent.mkdir(exist_ok=True)
        process = {"pid": os.getpid(), "start_ticks": processes.start_ticks(os.getpid())} if running else {}
        marker = {
            "key": task.key,
            "kind": kind_name(task.kind),
            "unit": self._unit_of(task),
            "claims": list(task.claims),
            "executor": task.executor,
            "started_at": now_iso("milliseconds"),
            "journal_rows": rows,
            # What a resume records of the attempt when the run's end cuts it after its cancel
            # (`_close_cut_cancels`): the number of its start among those of the invocation,
            # which orders the rows.
            "id": task.id,
            "attempt": task.attempt,
            "start_number": self._starts.get(task.key),
            "fingerprint": task.fingerprint,
            "fingerprint_parts": dict(task.fingerprint_parts),
            "outside": task.outside,
            "flow_call": task.origin.flow_call if task.origin is not None else None,
            **({"groups": list(groups)} if (groups := self._groups.get(task.key)) else {}),
            **({"followed": list(followed)} if (followed := self._followed.get(task.key)) else {}),
            **process,
        }
        write_document(path, json.dumps(marker), fsync=True)

    def _failed_row(self, key: str) -> bool:
        """Whether a journal row of an attempt of the task `key` could not be written by this
        process (`record_attempt`)."""
        with self._failures_lock:
            return key in self._row_failed

    def _keep_marker(self, task: Task) -> None:
        """Leave `task`'s in-flight marker as the task ends or is deferred, holding the rows it
        holds (`journal_rows`). A marker this process wrote as the task started is written
        again without the process (`_write_marker`), so that the monitor does not show the
        task running; one that cannot be is said and counted (`_never_fails`)."""
        if (rows := self._marked.get(task.key)) is not None:
            path = self.dir / layout.task_entry(layout.INFLIGHT, task.key)
            with self._never_fails(layout.INFLIGHT, task.key, path):
                self._write_marker(task, rows, running=False)

    def _mark_fresh(self, task: Task, attempt_id: str) -> None:
        """A fresh attempt of `task` follows the attempt whose row, of `attempt_id`, the journal
        just took, in the task's runner: the in-flight marker this process wrote as the task
        started is written again naming that row among those of the attempts a fresh attempt
        followed (`followed`), with no process group of the attempt before. A resume passes over
        those rows (`journal.unfinished_keys`), so after the run's end cut the fresh attempt it
        tells the attempt cut, as the description, which leaves out the rows of the attempts before
        the last of one running period, does. One that cannot be written is said and counted
        (`_never_fails`)."""
        if (rows := self._marked.get(task.key)) is None:
            return
        self._followed.setdefault(task.key, []).append(attempt_id)
        self._groups.pop(task.key, None)
        path = self.dir / layout.task_entry(layout.INFLIGHT, task.key)
        with self._never_fails(layout.INFLIGHT, task.key, path):
            self._write_marker(task, rows, running=True)

    def _mark_waiting(self, task: Task, *, waiting: bool) -> None:
        """A task that waits for an answer (`asked`) runs nothing: the in-flight marker this
        process wrote as it started, which stays for a resume, is written again without the
        process, so that the monitor does not show the task running, and with it again as its
        attempt goes on (`continued`), holding the same rows (`journal_rows`). One that cannot
        be written is said and counted (`_never_fails`)."""
        if (rows := self._marked.get(task.key)) is not None:
            path = self.dir / layout.task_entry(layout.INFLIGHT, task.key)
            with self._never_fails(layout.INFLIGHT, task.key, path):
                self._write_marker(task, rows, running=not waiting)

    def _note_group(self, task: Task, proc: Any) -> None:
        """Add the process group of an agent that a launch of `task` started on this host to the
        task's in-flight marker (`groups`: its number and its leader's start), on disk when this
        returns: a resume stops it (`_stop_left`) when this process ends without stopping it.
        A marker that cannot be written is said and counted (`_never_fails`); the watchdog of
        `live_processes` still stops the group."""
        path = self.dir / layout.task_entry(layout.INFLIGHT, task.key)
        groups = self._groups.setdefault(task.key, [])
        groups.append({"pgid": proc.pid, "start": processes.start_ticks(proc.pid)})
        with self._never_fails(layout.INFLIGHT, task.key, path):
            marker = json.loads(path.read_text(encoding="utf-8"))
            marker["groups"] = list(groups)
            write_document(path, json.dumps(marker), fsync=True)

    def _note_lost(self, key: str, worker: str, lost_at: float, until: float) -> None:
        """Record in task `key`'s in-flight marker that the run lost the connection of its launch on
        `worker` at `lost_at`, before the worker released it, and that a process of the launch may
        run on the worker's host until `until` (`lost`; `WorkerClient`), on disk when this returns.
        The launch waits until then, or until the next connection's hello; when this process ends
        first, a resume does not start the task before `until` (`_wait_lost`). The times are of
        the wall clock, to the millisecond, `until` rounded up. A marker that cannot be written is
        said and counted (`_never_fails`)."""
        path = self.dir / layout.task_entry(layout.INFLIGHT, key)
        with self._never_fails(layout.INFLIGHT, key, path):
            marker = json.loads(path.read_text(encoding="utf-8"))
            marker["lost"] = {
                "worker": worker,
                "at": iso_of(lost_at, "milliseconds"),
                "until": iso_of(math.ceil(until * 1000) / 1000, "milliseconds"),
            }
            write_document(path, json.dumps(marker), fsync=True)

    def _wait_lost(self, task: Task) -> None:
        """Wait, in the thread of `task`'s runner, until a process of the launch on a worker whose
        connection an earlier invocation of this run lost may no longer run there (`_stop_left`),
        before the task starts and its marker is written anew (`_Marking`): the task's next
        attempt, on any route, never runs beside that launch. Every other task goes on; this one
        holds its slot meanwhile, as the launch's own wait does. Until then the marker that
        invocation left holds the bound, so a resume after this process ends waits for it too."""
        lost = self._lost.pop(task.key, None)
        if lost is None:
            return
        worker, until = lost
        if until > time.time():
            self._log(
                logging.INFO,
                f"[wait] {task.key}: an earlier invocation of the run lost its connection to worker {worker} "
                f"while the task ran there; the task starts at {iso_of(until)}, once the worker has stopped it",
            )
        while (left := until - time.time()) > 0:
            time.sleep(min(left, 1.0))

    def note_remote(self, key: str, worker: str, processes: list[dict[str, Any]] | None) -> None:
        """Record the processes that `worker` reports of task `key`'s running launch, its own
        host's (`remote/<key>.json`); None, as the launch ends, removes the record. The monitor
        shows them in place of the processes of this host, which a launch on a worker has none
        of. A record that cannot be written or removed is said in a warning and counted, and
        `Pipeline.run` raises at the end of the run."""
        path = self.dir / layout.task_entry(layout.REMOTE, key)
        with self._never_fails(layout.REMOTE, key, path):
            if processes is None:
                path.unlink(missing_ok=True)
                return
            path.parent.mkdir(exist_ok=True)
            write_document(path, json.dumps({"key": key, "worker": worker, "at": now_iso(), "processes": processes}))

    def note_worker(self, row: dict[str, Any]) -> None:
        """Record a worker's hello on one connection (`workers.jsonl`, a `WorkerRow`): what it
        tells of its host and each item of its canary. A row that cannot be written is said in a
        warning and counted, and `Pipeline.run` raises at the end of the run."""
        with self._never_fails(layout.WORKERS, str(row.get("worker", ""))):
            self._append(layout.WORKERS, WorkerRow.model_validate(row).model_dump(mode="json"))

    def _unmark(self, task: Task) -> None:
        """Remove `task`'s in-flight marker, as the task ends. One that cannot be removed is
        said and counted (`_never_fails`): a row of the task after the place it names says
        that its attempt finished, and the next attempt of the run removes it
        (`_clear_inflight`)."""
        path = self.dir / layout.task_entry(layout.INFLIGHT, task.key)
        with self._never_fails(layout.INFLIGHT, task.key, path):
            path.unlink(missing_ok=True)


class NotStarted(Exception):
    """Why a task does not start (`Run._mark_started`): a record that a resume rests on could
    not be written as it would start."""


class _Marking:
    """The runner of a run's queue (`Run.queue`): `runner`, but each task's in-flight marker
    is on disk before the task runs (`Run._mark_started`). A task whose marker cannot be
    written does not run, and its result is a `launch_failed` that says why: were it to run
    and the process to end during it, a resume could not tell what it left in its output
    file from a finished attempt's output. Nor does a task whose life of emitted rows could
    not begin (`Run._begin_life`). The queue journals that result, as any other. The queue's
    cancel of a running task closes its notices first (`on_cancel`), then asks `runner`'s
    cancel, when it has one. A task whose attempt goes on once its answer came (`going_on`) keeps
    the marker its attempt began with. `note` hears of each agent process group a launch of the
    task starts on this host (`Run._note_group`). `wait` returns once the task may start, before
    its marker is written (`Run._wait_lost`). Everything else is `runner`'s."""

    def __init__(
        self,
        runner: TaskRunner,
        mark: Callable[[Task], None],
        on_cancel: Callable[[Task], None],
        note: Callable[[Task, Any], None] | None = None,
        wait: Callable[[Task], None] | None = None,
    ) -> None:
        self._runner, self._mark, self._on_cancel, self._note, self._wait = runner, mark, on_cancel, note, wait

    def config(self, task: Task) -> RunnerConfig:
        return self._runner.config(task)

    def cancel(self, task: Task) -> None:
        """The queue cancels `task`, which runs (`WorkQueue.cancel`): its notices close, so a
        Python task's iteration of them ends, and `runner` stops what it can."""
        self._on_cancel(task)
        ask = getattr(self._runner, "cancel", None)
        if ask is not None:
            ask(task)

    def run(self, task: Task) -> TaskResult:
        if going_on() is None:  # an attempt that goes on keeps the marker it began with
            if self._wait is not None:
                self._wait(task)
            try:
                self._mark(task)
            except Exception as exc:
                why = str(exc) if isinstance(exc, NotStarted) else f"it could not be marked running ({type(exc).__name__}: {exc})"
                return TaskResult.launch_failed(task, f"{why}; it did not start"[:300])
        if self._note is None:
            return self._runner.run(task)
        note = self._note
        with live_processes.observed(lambda proc: note(task, proc)):  # each agent group goes into the marker
            return self._runner.run(task)

    def __getattr__(self, name: str) -> Any:  # the hooks the queue asks `runner` for, if it has them
        return getattr(self._runner, name)


def _hook_failure(fields: Mapping[str, Any]) -> str:
    """What a queue's note says of a callback that raised around a task (`WorkQueue`: its
    result's recording, its deferral check, the completion of its fingerprint); "" for
    another note."""
    if "record_failed" in fields:
        return f"recording its result raised {fields['record_failed']}"
    if "deferral_failed" in fields:
        return f"its deferral check raised {fields['deferral_failed']}; launched"
    if "starting_failed" in fields:
        return f"completing its fingerprint raised {fields['starting_failed']}; launched without it, so a resume runs it again"
    return ""


def _time_box_record(box: TimeBox) -> TimeBoxRecord:
    """`box`, entered, as `flow_calls.jsonl` records it."""
    assert box.deadline is not None and box.deadline_s is not None and box.name is not None
    return TimeBoxRecord(
        number=box._number,
        deadline=box.deadline.isoformat(timespec="microseconds"),
        deadline_s=box.deadline_s,
        shield=box.shield,
        expired=box.expired,
    )
