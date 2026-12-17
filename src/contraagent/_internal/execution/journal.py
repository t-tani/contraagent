"""The run journal: one `JournalRow` per finished task attempt.

`runs/<id>/journal.jsonl` is what the monitor draws and what a resumed run
reads to skip finished work; `runs/<id>/launches.jsonl` keeps the full
`LaunchResult` of every agent launch beside it.

A resume rests on the journal, so it is empty only when it is absent: one that cannot be
read stops the run. A row is on disk when it is written, and the output of a row that is
ok is on disk before the row (a write-ahead log's order: data, then the record that
commits it).

A row is of an attempt that finished. An attempt that began and did not finish, because
the run's process ended, leaves no row, and may leave a part of its work in the task's
output file. It leaves its in-flight marker (`inflight/<key>.json`), which holds how many
rows the journal held when the task started (`journal_rows`): `unfinished_keys` reads
which tasks were left so. It names the process group of each agent its launches started on
this host (`groups`), which a resume stops before it starts a task (`Run._stop_left`). A
marker is on disk before its task starts (`Run`), and the task does not start when it cannot
be written. The other records are not flushed: the monitor alone reads them.

A write cut by a power loss may leave the journal's last line with no newline. The run ends
that line as it opens, before it reads the journal (`end_line`): a row that is whole but for
its newline is read from then on, and the places markers hold count it.

A run that resumes from another (`resume_from`) keeps that run's journal as it read it, its rows
in `resumed_from.jsonl`, and the journal a resume of it reads is those rows, then its own
(`resume_rows`). A row it writes of a task it took over from that run (`resumed_from`) stands for
the row of the copy it was taken from: the monitor shows it, and a resume reads the copy's.

A row records what it reads of the task's other logs: whether flow code sent the current
life of the task a notice (`notified`, `runs.notices.notified`), as the log is when the row is
written, which the monitor shows and no resume reads; the current life of its notices
(`notices_life`), in which the ids of the notices flow code sends a task a resume skips take
effect; and for a task whose kind emits rows, the
life of its emitted rows that began in this invocation of the run (`emitted_life`,
`Journal.life_of`), none when none could, which a resume reads.
`lean/Contraagent/Execution/Run.lean` describes the row (`recordAttempt`), and
`lean/Contraagent/Execution/Journal.lean` what a resume reads of the journal.
"""

from __future__ import annotations

import json
import threading
import uuid
from collections.abc import Callable, Mapping, Sequence
from pathlib import Path
from typing import Any

from contraagent._internal.backends.process import signal_of
from contraagent._internal.dispatch.task import Task, TaskResult, kind_name
from contraagent._internal.errors import ContraagentError
from contraagent._internal.execution.schemas import JournalRow
from contraagent._internal.platform.flushing import flush_folder, flush_path
from contraagent._internal.runs import layout, notices
from contraagent._internal.runs.files import LogRows, append_lines, end_line, read_document, read_log, write_document
from contraagent._internal.runs.times import now_iso


def unfinished_keys(run_dir: Path, rows: Sequence[Mapping[str, Any]], format: int = layout.FORMAT) -> frozenset[str]:
    """The keys of the tasks that were in flight when the run's process last ended and whose
    attempt left no journal row: an in-flight marker is still there, and the journal's `rows`
    hold no row of its key from the place the marker names on (`journal_rows`, the rows the
    journal held when the task started). What is in such a task's output file may be what
    the attempt wrote before it ended, not a finished attempt's output.

    A marker that cannot be read, or does not read as one, still names its task by its file
    (`layout.task_entry`, of the run's run format `format`): its attempt may have begun after
    every row, so the task is one of these when the journal has its key, and so is each key
    whose file name it is, where two keys share one (run format 1). When the journal has no row of the key, the file names
    no key (`layout.file_name` does not give one back), and the marker says nothing a resume
    needs: a task with no row is not skipped, and a row it gets later is of an attempt that
    started after this resume and wrote a marker of its own. A marker that names no place, as
    one of a release before it was recorded, says nothing. The rows a marker names as those of
    attempts that a fresh attempt followed in the task's runner (`followed`, by `attempt_id`) are
    passed over: the fresh attempt that followed them is the one the marker stands for."""
    began: dict[str, int] = {}
    passed: dict[str, set[str]] = {}
    named: dict[str, list[str]] = {}
    for key in dict.fromkeys(row["key"] for row in rows if isinstance(row.get("key"), str)):
        named.setdefault(layout.task_entry(layout.INFLIGHT, key, format), []).append(key)
    for path in (run_dir / layout.INFLIGHT).glob("*.json"):
        try:
            marker = json.loads(read_document(path))
        except (OSError, ValueError):
            marker = None
        if isinstance(marker, dict) and isinstance(marker.get("key"), str):
            if type(marker.get("journal_rows")) is int:
                began[marker["key"]] = marker["journal_rows"]
                followed = marker.get("followed")
                passed[marker["key"]] = {i for i in followed if isinstance(i, str)} if isinstance(followed, list) else set()
        else:
            for key in named.get(f"{layout.INFLIGHT}/{path.name}", ()):
                began[key] = len(rows)
    if not began:
        return frozenset()
    last = {
        row["key"]: place for place, row in enumerate(rows) if row.get("key") and row.get("attempt_id") not in passed.get(row["key"], ())
    }
    return frozenset(key for key, place in began.items() if last.get(key, -1) < place)


def resume_rows(run_dir: Path, *, ended: bool = False) -> list[dict[str, Any]]:
    """The journal rows a resume of the run in `run_dir` reads, in their order
    (`lean/Contraagent/Pipeline/Pipeline.lean`'s `journalRows`): the rows of the journal of the
    run it resumes from, as it copied them (`resumed_from.jsonl`), then the rows of its own
    journal, but those it took over from that run (`resumed_from`), each of which stands for a
    row of the copy. `ended`: the journal's last line with no newline read as a resume reads it
    once it ended the line (`end_line`), the file left as it is. `OSError` when a file cannot be
    read."""
    return read_log(run_dir / layout.RESUMED_FROM).rows + own_rows(read_log(run_dir / layout.JOURNAL, ended=ended))


def own_rows(log: LogRows) -> list[dict[str, Any]]:
    """The rows of a run's own journal `log` that a resume reads: all but those the run took over
    from the run it resumes from (`resumed_from`)."""
    return [row for row in log.rows if not row.get("resumed_from")]


def without_process(path: Path) -> None:
    """Write the in-flight marker at `path` again without the process that ran its attempt
    (`pid`, `start_ticks`, `Run._write_marker`), on disk when this returns. One that does not
    read, or names no process, stays as it is."""
    try:
        marker = json.loads(read_document(path))
    except ValueError:
        return
    if isinstance(marker, dict) and ("pid" in marker or "start_ticks" in marker):
        kept = {name: value for name, value in marker.items() if name not in ("pid", "start_ticks")}
        write_document(path, json.dumps(kept), fsync=True)


class Journal:
    """Appends journal rows and reads them back. Safe from worker threads."""

    def __init__(
        self,
        path: Path,
        launches_path: Path,
        *,
        run_id: str,
        run_group: str,
        unit_of: Callable[[Task], str],
        row_extras: Callable[[TaskResult], dict[str, Any]] | None = None,
    ) -> None:
        self.path: Path = Path(path)
        self.launches_path: Path = Path(launches_path)
        self.run_id = run_id
        self.run_group = run_group
        self._unit_of = unit_of
        self._row_extras = row_extras
        #: Why a resume runs each task again that an earlier attempt finished, by key
        #: (`resume_skip`): the `rerun` of each of its rows.
        self.reruns: dict[str, str] = {}
        #: The digest of the file a task fills in (`output_of`) as it is now, after an attempt
        #: (`output_of_after`); empty for a task that fills in none. Set by whoever knows the files.
        self.filled_after: Callable[[Task], str] | None = None
        #: The file such a task fills in, as its path under the run directory (`output_of_file`);
        #: empty for a task that fills in none. Set with `filled_after`.
        self.filled_file: Callable[[Task], str] | None = None
        #: The output file of a task, None for one that has none: put on disk before a row that
        #: says the task is ok. Set by whoever knows the files.
        self.output_file: Callable[[Task], Path | None] | None = None
        #: Whether a task's kind declares emitted rows (`agent_task(emits=)`). Set by whoever
        #: knows the kinds; without it, no task's kind emits rows.
        self.emits: Callable[[Task], bool] | None = None
        #: The life of a task's emitted rows that began in this invocation of the run, by key, as
        #: the run holds it (`Run._lives`); None when none began: its row names that life
        #: (`emitted_life`), never one it reads off the log, which an earlier invocation may have
        #: begun. Set by the run; without it, no row names a life.
        self.life_of: Callable[[str], int | None] | None = None
        self._count: int | None = None  # the rows on disk, once counted (`count`)
        # The id of the row this process made of the last result the queue ended, by key (`attempt_of`).
        self._attempts_here: dict[str, str] = {}
        self._cut = False  # an append raised: count the rows again after the next one
        self._count_lock = threading.Lock()

    def row(self, result: TaskResult) -> JournalRow:
        """The journal row for one finished attempt (`recordAttempt`), with what the task's
        notices log holds now and the life of its emitted rows that began in this invocation
        (`life_of`). `OSError` when the notices log cannot be read: the row would not say what a
        resume must know."""
        o = result.launch_result
        exit_code = o.exit_code if o is not None else None
        task = result.task
        run_dir = self.path.parent
        held = notices.read(notices.path_of(run_dir, task.key))
        return JournalRow(
            ts=now_iso("milliseconds"),
            run_id=self.run_id,
            run_group=self.run_group,
            key=task.key,
            attempt=task.attempt,
            kind=kind_name(task.kind),
            executor=task.executor,
            unit=self._unit_of(task),
            agent=o.agent if o is not None else "",
            model=o.model if o is not None else "",
            credential=o.credential if o is not None else "",
            worker=o.worker if o is not None else "",
            route=result.route,
            hops=list(result.hops),
            skipped_hops=list(result.skipped_hops),
            stop=result.stop,
            ok=result.ok,
            wall_s=round(result.wall_s, 1),
            exit_code=exit_code,
            signal=signal_of(exit_code),
            reason=result.reason,
            rounds=result.rounds,
            continuations=o.continuations if o is not None else 0,
            answer_rounds=o.answer_rounds if o is not None else 0,
            round_errors=[list(errors[:5]) for errors in result.round_errors],
            max_corrections=result.max_corrections,
            hook_errors=[list(errors[:5]) for errors in o.hook_errors] if o is not None else [],
            usage=o.usage.totals(o.context_window) if o is not None else None,
            cost_usd=(round(o.cost_usd, 6) if o is not None and o.cost_usd is not None else None),
            cost_unknown=o.cost_unknown if o is not None else 0,
            list_price_usd=(round(o.list_price_usd, 6) if o is not None and o.list_price_usd is not None else None),
            quota=[r for r in (o.quota if o is not None else []) if r.five_hour_pct is not None or r.seven_day_pct is not None],
            web_queries=list(o.web_queries) if o is not None else [],
            safety_stops=list(o.safety_stops) if o is not None else [],
            unread_events=dict(o.unread_events) if o is not None else {},
            usage_unknown=o.usage_unknown if o is not None else "",
            changes=result.changes,
            context_budget=getattr(o, "context_budget", None),
            context_warned=bool(getattr(o, "context_warned", False)),
            fingerprint=task.fingerprint,
            fingerprint_parts=dict(task.fingerprint_parts),
            outside=task.outside,
            rerun=self.reruns.get(task.key, ""),
            output_of_after=self.filled_after(task) if self.filled_after is not None else "",
            output_of_file=self.filled_file(task) if self.filled_file is not None else "",
            notified=held.notified,
            emitted_life=self.life_of(task.key) if self.life_of is not None else None,
            notices_life=held.life,
            attempt_id=uuid.uuid4().hex,
            flow_call=task.origin.flow_call if task.origin is not None else None,
            replayed=result.replayed,
            played=result.played,
            raised=result.raised,
            **(self._row_extras(result) if self._row_extras else {}),
        )

    def append(
        self, result: TaskResult, on_launch_error: Callable[[Exception], None] | None = None, *, followed: bool = False
    ) -> JournalRow:
        """Append one row, plus the full `LaunchResult` when the attempt was an agent launch.
        Returns the row, on disk, and before it the output of an ok one. `on_launch_error(error)`:
        the `LaunchResult` could not be written (the row was); without it, the error is raised.
        `followed`: a fresh attempt follows this one in the task's runner (`RetryingRunner`'s
        `on_attempt`, a Python task's retry), so the row is of no result the queue ends, and
        `attempt_of` does not name it."""
        row = self.row(result)
        if result.ok:
            self.flush_output(result.task)
        self._append(row, followed=followed)
        if result.launch_result is not None:
            try:
                result.launch_result.record(self.launches_path)
            except Exception as exc:
                if on_launch_error is None:
                    raise
                on_launch_error(exc)
        return row

    def append_row(self, row: JournalRow) -> None:
        """Append a row made apart from an attempt (`Run.record_taken_over`)."""
        self._append(row)

    def _append(self, row: JournalRow, *, followed: bool = False) -> None:
        with self._count_lock:
            if not followed:  # the result the queue ended, written or not
                self._attempts_here[row.key] = row.attempt_id
            held = self._held()
            try:
                append_lines(self.path, [row.model_dump_json()], fsync=True)
            except BaseException:
                # The write may have left the row whole but for its newline, which the next
                # append ends: the rows are counted again after it.
                self._cut = True
                raise
            self._count = len(self.resume_rows()) if self._cut else held + (0 if row.resumed_from else 1)
            self._cut = False

    def _held(self) -> int:
        if self._count is None or self._cut:
            self._count = len(self.resume_rows())
        return self._count

    def attempt_of(self, key: str) -> str | None:
        """The `attempt_id` of the row this process made of the last result of `key` that the queue
        ended (`PipelineState.attempted`), whether or not its append raised: what marks the result
        an `Arrivals` gives of the task (`runs.arrivals`). Never the row of an attempt that a fresh
        attempt followed in the task's runner (`append(followed=True)`): when that fresh attempt
        launches nothing, the task is deferred, and that result has no row. None when it made none."""
        with self._count_lock:
            return self._attempts_here.get(key)

    def count(self) -> int:
        """How many rows a resume reads of the journal (`resume_rows`): the place the next row
        gets (`places`). The rows are counted once, and then one more for each row appended but
        a row taken over from the run this run resumes from; after an append that raised, again
        after the next one, which ends the line the failed write may have left. The run counts
        them after it ends the journal's cut line (`end_line`), and again after it copied the
        journal of the run it resumes from (`recount`), so the count is the rows that every later
        read reads before the rows appended since."""
        with self._count_lock:
            return self._held()

    def recount(self) -> None:
        """Count the rows again at the next `count`: the run copied the journal of the run it
        resumes from (`resumed_from.jsonl`)."""
        with self._count_lock:
            self._count = None

    def end_line(self) -> None:
        """End the journal's last line when its write was cut (`files.end_line`), flushed, before
        the journal is read: a row whole but for its newline is read from then on, and a line cut
        inside a row stays no row. ContraagentError when it cannot be ended: a resume would read
        the row only after the next append, at a place after the rows it counted."""
        with self._count_lock:
            try:
                end_line(self.path)
            except OSError as exc:
                raise ContraagentError(
                    f"cannot end the last line of {self.path.as_posix()}, which a write cut short "
                    f"({type(exc).__name__}: {exc}); resume the run when it can be written"
                ) from exc
            self._count, self._cut = None, False

    def flush_output(self, task: Task) -> None:
        """Put `task`'s output file (`output_file`) on disk, before a row says it is ok."""
        path = self.output_file(task) if self.output_file is not None else None
        if path is not None:
            flush_path(path)
            flush_folder(path.parent)

    def read(self) -> LogRows:
        """The journal as it is on disk; empty when it is absent. ContraagentError when it
        cannot be read: taken for empty, it would run every finished task again."""
        try:
            return read_log(self.path)
        except OSError as exc:
            raise ContraagentError(
                f"cannot read {self.path.as_posix()} ({type(exc).__name__}: {exc}): the journal says which tasks finished, "
                "so it is not taken for empty; resume the run when it can be read"
            ) from exc

    def rows(self) -> list[dict[str, Any]]:
        """Every row on disk, as dicts (a domain's extra columns included); as `read` reads them."""
        return self.read().rows

    def resume_rows(self) -> list[dict[str, Any]]:
        """The rows a resume reads (`resume_rows`): those of the journal of the run this run
        resumes from, then this run's own. ContraagentError when they cannot be read, as `read`."""
        try:
            return resume_rows(self.path.parent)
        except OSError as exc:
            raise ContraagentError(
                f"cannot read the journal of {self.path.parent.as_posix()} ({type(exc).__name__}: {exc}): it says which "
                "tasks finished, so it is not taken for empty; resume the run when it can be read"
            ) from exc

    def last_rows(self) -> dict[str, dict[str, Any]]:
        """Each key's last row a resume reads (`resume_rows`): what a resume compares a task with."""
        return last_rows(self.resume_rows())

    def places(self) -> dict[str, int]:
        """Each key's place in the order the journal recorded its tasks, as a resume reads it
        (`resume_rows`): the index of its last row. A resume gives the flow the results of the
        tasks it skips in this order."""
        return places(self.resume_rows())


def last_rows(rows: Sequence[dict[str, Any]]) -> dict[str, dict[str, Any]]:
    """Each key's last row of `rows`."""
    return {r["key"]: r for r in rows if r.get("key")}


def places(rows: Sequence[dict[str, Any]]) -> dict[str, int]:
    """Each key's place in `rows`: the index of its last row."""
    return {r["key"]: i for i, r in enumerate(rows) if r.get("key")}


def unread_warnings(path: Path, log: LogRows) -> list[str]:
    """A warning line for each line of the journal at `path` that a resume cannot read."""
    name = path.as_posix()
    out = [f"[error] {name} line {n} does not read; a resume runs again a task whose last row it was" for n in log.unread]
    if log.cut_short:
        out.append(f"[error] {name}: its last line was cut short as it was written; a resume runs again the task it was of")
    return out
