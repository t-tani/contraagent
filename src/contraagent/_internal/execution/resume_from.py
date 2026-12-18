"""A run that resumes from another run: `EarlierRun`, for `Pipeline.run(resume_from=)` and
`contraagent run --resume-from RUN_ID`.

A resume skips what an earlier attempt of the same run id finished. A run that resumes
from another run is a new run id, which skips by the same rule what the other run (the
earlier run) finished: a task whose key's last journal row there is ok with the same
fingerprint (`run.resume_skip`), its output still reading under its output schema. Every
other task runs, and one the earlier run finished says why it runs again (journal
`rerun`), as on a resume.

`EarlierRun` reads the earlier run once, as the new run starts, with the earlier run's lock
held, so no process changes it meanwhile; one that holds the lock refuses the new run
(`RunLocked`). It reads the earlier run's journal as a resume of that run reads it
(`journal.resume_rows`, the last line ended): the journal of the run it resumed from, if any,
then its own rows. Of it come each key's last journal row, its place in the journal (the order a
resume gives the flow the results of the tasks it skips), and the tasks an attempt of which the
earlier run's end cut (`unfinished_keys`). It then copies into the new run directory what a
resume would find in its own: those journal rows (`resumed_from.jsonl`, which a resume of the
new run, and a run that resumes from it, read before the new run's own journal, so every later
run skips what the earlier run finished, whether or not the new run took it over), the
in-flight markers of the tasks the earlier run's end cut, without the process (so every later
run runs them again, and the new run keeps a marker of one it defers), `out/` (the tasks' output files, and
each file a task fills in as the earlier run left it), `emitted/` (the rows each task
emitted, so a task the new run skips gives the flow the rows its recorded life emitted,
in their order, before its result), `checkpoints/` (the checkpoints of each Python task,
so a task the new run runs again with the same fingerprint gets their values back, as on a resume),
`notices/` (the notices sent to each task, so that a person's notices stay in force for a task
the new run runs again, as on a resume),
`pipeline/` (the pipeline logs and documents), `definitions/`, `spend.jsonl` (what every launch
of the earlier run reserved and cost, the runs it resumed from included, which the new run's run
spend cap counts with what its own launches spend, as a resume counts what the earlier invocations
spent), `arrivals.jsonl` (the order
in which each `Arrivals` of the flow code gave its items, which the new run follows while the
items come from tasks it skips), `cancels.jsonl` (the tasks the earlier run cancelled, which
the new run cancels as they are queued) and, when `[run] deadline_from` is `"chain"`,
`deadlines.jsonl` (the deadline of each time box the earlier run's flow code entered, which the
new run's boxes take). The new run's `run.json` takes the first start of the earlier run's chain
of runs as its own (`chain_started_at`), so the run's deadline counted from it
(`[run] deadline_from = "chain"`) holds across the chain; its own first start
(`first_started_at`) is its own. A copied log's last line
cut short is ended, as a resume ends its own (`runs.emitted.end_line`, `runs.notices.end_line`,
`runs.checkpoints.end_line`),
and a copied notices log whose life the earlier run left open is
closed (`runs.notices.close`), as a resume closes its own: a notice of flow code is handed
only in the invocation that sent it. As the flow is given the result of a task it skips
(`take_records`), the task's contract record and call file are copied too, their paths into
the earlier run directory made paths into the new one, and the new journal gets a row
for it, in the invocation that gives the result, the first or a resume of the new run
(`untaken`): stop `skipped`, the fingerprint and its parts, the life of its emitted rows
(`emitted_life`) and the id of the attempt (`attempt_id`) of the earlier run's row, and
`resumed_from`, the earlier run's id: the monitor's record of the work the new run took over,
which a resume of the new run passes over for the row it copied. So a resume of the new run, or
a run that resumes from it, skips what the earlier run finished, and follows the order an
`Arrivals` of the earlier run recorded while its items are of the attempts it took over.

The earlier run may be of any run format this release reads (`layout.FORMATS`); the new run is
of `layout.FORMAT`, so each file of a task or of a kind that it copies or takes over takes the
name this release gives it. A run of run format 1 named a task's files by the readable part of
its key alone, which two keys can share (`pair:x`, `pair_x`), and on macOS and Windows two
names that differ only in case are one file. Each such file is mapped to its key by the keys
the earlier run's plan and journal record (`layout.keys_by_name`): a file whose name one key
has is that key's. A file whose name two keys have holds the records of both, mixed, and one
whose name no key has is of no task the run records: the earlier run is then refused before
anything is written, naming each such file (`EarlierRunError`).

What the tasks left in the working directory is not copied: a run that resumes from
another works in the working directory as it is, as a resume does. As it starts, it stops the
agents that the earlier run's in-flight markers name, and a task whose launch on a worker the
earlier run lost the connection of starts no earlier than a resume of that run would start it
(`Run._stop_left`). Transcripts and
launches stay in the earlier run directory. A task that flow code or a person sent notices
or answers there is skipped by the same rule: the notices that flow code sends it again in the
new run reach a life that ended. One whose id the life its copied row names (`notices_life`)
holds, of the same text, gives the outcome that life gave it, in the copied log; any other is
refused.
"""

from __future__ import annotations

import json
import os
import shutil
from collections.abc import Mapping
from pathlib import Path
from typing import Any

from contraagent._internal.errors import ContraagentError
from contraagent._internal.execution.journal import last_rows, own_rows, places, unfinished_keys, unread_warnings, without_process
from contraagent._internal.platform.locks import locks
from contraagent._internal.runs import checkpoints, emitted, layout, notices
from contraagent._internal.runs.files import end_line, read_document, read_log, write_document
from contraagent._internal.runs.source import parse_info
from contraagent._internal.runs.times import parse_iso

#: The folders copied into the new run directory as it starts.
COPIED = (layout.OUT, layout.EMITTED, layout.CHECKPOINTS, layout.NOTICES, layout.PIPELINE, layout.DEFINITIONS)
#: The logs copied into the new run directory as it starts.
COPIED_LOGS = (layout.SPEND, layout.ARRIVALS, layout.CANCELS)
#: The folders of a task's own documents, copied as the flow is given its result.
TAKEN_OVER = (layout.CONTRACTS, layout.CALLS)
#: The folders whose files of a task (`file_name(key)`) a new run reads by their names
#: (`COPIED`, `TAKEN_OVER`), with the suffix of their files; `DEFINITIONS` holds a kind's.
NAMED = (
    (layout.EMITTED, ".jsonl"),
    (layout.CHECKPOINTS, ".jsonl"),
    (layout.NOTICES, ".jsonl"),
    (layout.CONTRACTS, ".json"),
    (layout.CALLS, ".json"),
)


class EarlierRunError(ContraagentError):
    """The run to resume from cannot be: it does not exist, its `run.json` or its journal
    cannot be read, it is of a run format this release does not read, files of its tasks
    cannot be told apart by their names (run format 1), or another process drives it."""


class EarlierRun:
    """The run a new run resumes from (see the module docstring), read once."""

    def __init__(self, runs_dir: str | Path, run_id: str) -> None:
        self.run_id = run_id
        self.dir = Path(runs_dir) / run_id
        info = self._info()
        #: The earlier run's run format, one of `layout.FORMATS`.
        self.format: int = layout.read_format(info)
        self.run_uid = str(info.get("run_uid") or "")
        #: The first start of the earlier run's chain of runs (`run.json` `chain_started_at`, else
        #: its `first_started_at`), which the new run keeps as its own; None when it names none,
        #: and the new run's chain begins with it.
        first = info.get("chain_started_at") if parse_iso(info.get("chain_started_at")) else info.get("first_started_at")
        self.chain_started_at: str | None = str(first) if parse_iso(first) is not None else None
        self._lock_fd = self._hold(Path(runs_dir) / f"{run_id}.lock")
        journal = self.dir / layout.JOURNAL
        try:
            log = read_log(journal, ended=True)
            #: The journal rows a resume of the earlier run reads (`journal.resume_rows`): what
            #: the new run copies, and what every later run reads before its own.
            self.rows: list[dict[str, Any]] = read_log(self.dir / layout.RESUMED_FROM).rows + own_rows(log)
            #: The tasks an attempt of which began in the earlier run and did not finish.
            self.unfinished: frozenset[str] = unfinished_keys(self.dir, self.rows, self.format)
            #: Each file of a task or a kind that the new run reads, by its layout name in the
            #: earlier run, with its layout name in the new one: of an earlier run format, the
            #: names this release gives (`_renamed`); empty when the formats agree.
            self.renamed: dict[str, str] = self._renamed(log.rows) if self.format != layout.FORMAT else {}
        except OSError as exc:
            self.release()
            raise EarlierRunError(
                f"cannot read the journal of {self.dir.as_posix()} ({type(exc).__name__}: {exc}): resume from it when it reads"
            ) from exc
        except BaseException:
            self.release()
            raise
        #: A warning line for each line of its journal that does not read.
        self.warnings: list[str] = unread_warnings(journal, log)
        #: Each key's last journal row: what the new run compares a task with.
        self.last_rows: dict[str, dict[str, Any]] = last_rows(self.rows)
        #: Each key's place in the journal: the order the flow is given the skipped tasks' results.
        self.places: dict[str, int] = places(self.rows)

    def _info(self) -> Mapping[str, Any]:
        try:
            info = json.loads(read_document(self.dir / layout.RUN_INFO))
        except FileNotFoundError:
            raise EarlierRunError(f"no run {self.run_id!r} to resume from: {self.dir} holds none") from None
        except OSError as exc:
            raise EarlierRunError(f"cannot read {(self.dir / layout.RUN_INFO).as_posix()} ({type(exc).__name__}: {exc})") from exc
        except ValueError as exc:
            raise EarlierRunError(f"{self.dir / layout.RUN_INFO} does not read: {exc}") from None
        if not isinstance(info, dict) or layout.format_of(info) not in layout.FORMATS:
            found = info.get("format", 1) if isinstance(info, dict) else None
            formats = " and ".join(str(f) for f in layout.FORMATS)
            raise EarlierRunError(
                f"{self.dir} is of run format {found!r}; this contraagent resumes from run formats {formats} only: "
                "resume from it with the contraagent that wrote it"
            )
        return info

    def _renamed(self, journal: list[dict[str, Any]]) -> dict[str, str]:
        """Each file of `NAMED` and of `DEFINITIONS` in the earlier run, of an earlier run format,
        with the layout name this release gives it: the file of the one key, or the one kind,
        whose name in the earlier format is its own, by the keys and the kinds of the earlier
        run's plan and journal (`layout.keys_by_name`). EarlierRunError naming every file that
        two keys or none name, and every two files that would take one name."""
        plan = self.dir / layout.PLAN
        try:
            rows = [*read_log(plan).rows, *journal]
        except OSError as exc:
            raise EarlierRunError(f"cannot read {plan.as_posix()} ({type(exc).__name__}: {exc}): resume from it when it reads") from exc
        keys = layout.keys_by_name((r["key"] for r in rows if isinstance(r.get("key"), str)), self.format)
        kinds = layout.keys_by_name((r["kind"] for r in rows if isinstance(r.get("kind"), str)), self.format)
        renamed: dict[str, str] = {}
        unclear: list[str] = []
        for folder, suffix, owners in [*((f, s, keys) for f, s in NAMED), (layout.DEFINITIONS, ".json", kinds)]:
            for path in sorted((self.dir / folder).glob(f"*{suffix}")):
                found = owners.get(path.name[: -len(suffix)].casefold(), [])
                if len(found) == 1:
                    renamed[f"{folder}/{path.name}"] = f"{folder}/{layout.file_name(found[0])}{suffix}"
                else:
                    unclear.append(f"{folder}/{path.name} ({' and '.join(found) if found else 'no task or kind the plan names'})")
        taken: dict[str, str] = {}
        for old, new in renamed.items():
            if new.casefold() in taken:
                unclear.append(f"{taken[new.casefold()]} and {old} (both {new})")
            taken.setdefault(new.casefold(), old)
        if unclear:
            raise EarlierRunError(
                f"{self.dir} is of run format {self.format}, and its records do not tell whose some files are: "
                f"{'; '.join(unclear)}. Resume from it with the contraagent that wrote it"
            )
        return renamed

    def _hold(self, path: Path) -> int:
        """Hold the earlier run's lock until `release`: no process drives it while it is read."""
        fd = os.open(path, os.O_CREAT | os.O_RDWR, 0o644)
        try:
            taken = locks.try_lock(fd)
        except OSError:
            os.close(fd)
            raise
        if not taken:
            os.close(fd)
            raise EarlierRunError(f"another process drives run {self.run_id!r} ({path}); resume from it when it has ended")
        return fd

    def release(self) -> None:
        """Let go of the earlier run's lock."""
        if self._lock_fd is not None:
            try:
                locks.unlock(self._lock_fd)
            finally:
                os.close(self._lock_fd)
                self._lock_fd = None

    @property
    def info(self) -> dict[str, str]:
        """What the new run's `run.json` says of the earlier run (`resumed_from`)."""
        return {"run_id": self.run_id, "run_uid": self.run_uid}

    def copy_into(self, run_dir: Path, *, deadlines: bool = False) -> None:
        """Copy the earlier run's journal rows (`resumed_from.jsonl`), the in-flight markers of
        its `unfinished` tasks without their process, its `COPIED` folders and its `COPIED_LOGS`
        into `run_dir`, with its deadlines log too when `deadlines` (`[run] deadline_from` is
        `"chain"`), then let go of its lock. A document that names a path in the earlier run
        directory names it in `run_dir`, the cut last line of a copied log is ended, and each
        notices log's current life is closed."""
        try:
            write_document(
                run_dir / layout.RESUMED_FROM, "".join(json.dumps(row, ensure_ascii=False) + "\n" for row in self.rows), fsync=True
            )
            for key in sorted(self.unfinished):
                source = self.dir / layout.task_entry(layout.INFLIGHT, key, self.format)
                marker = run_dir / layout.task_entry(layout.INFLIGHT, key)
                if source.is_file():
                    marker.parent.mkdir(parents=True, exist_ok=True)
                    shutil.copyfile(source, marker)
                    without_process(marker)
            for folder in COPIED:
                source = self.dir / folder
                if source.is_dir():
                    shutil.copytree(source, run_dir / folder, dirs_exist_ok=True)
            for old, new in self.renamed.items():  # an earlier run format: its files under this release's names
                if old != new and (run_dir / old).is_file():
                    os.replace(run_dir / old, run_dir / new)
            for name in (*COPIED_LOGS, layout.DEADLINES) if deadlines else COPIED_LOGS:
                if (self.dir / name).is_file():
                    shutil.copyfile(self.dir / name, run_dir / name)
                    end_line(run_dir / name)
            for path in (run_dir / layout.DEFINITIONS).glob("*.json"):
                self._moved(path, path, run_dir)
            for log in sorted((run_dir / layout.EMITTED).glob("*.jsonl")):
                emitted.end_line(log)
            for log in sorted((run_dir / layout.CHECKPOINTS).glob("*.jsonl")):
                checkpoints.end_line(log)
            for log in sorted((run_dir / layout.NOTICES).glob("*.jsonl")):
                notices.end_line(log)
                notices.close(log)
        finally:
            self.release()

    def _moved(self, source: Path, target: Path, run_dir: Path) -> None:
        _moved(self.dir, source, target, run_dir)


def resumed_from(run_dir: Path) -> str:
    """The id of the run that the run in `run_dir` resumes from (`run.json` `resumed_from`); ''
    for a run that resumes from none, and for a `run.json` that does not read."""
    try:
        info = json.loads(read_document(run_dir / layout.RUN_INFO))
    except (OSError, ValueError):
        return ""
    earlier = info.get("resumed_from") if isinstance(info, dict) else None
    return str(earlier.get("run_id") or "") if isinstance(earlier, dict) else ""


def untaken(run_dir: Path) -> dict[str, dict[str, Any]]:
    """Of the run in `run_dir`, each key's last row in its copy of the journal of the run it
    resumes from (`resumed_from.jsonl`) of which its own journal holds no row: a task it neither
    ran nor took over yet. Empty for a run that resumes from none. `OSError` when a journal
    cannot be read."""
    own = {row.get("key") for row in read_log(run_dir / layout.JOURNAL).rows}
    return {key: row for key, row in last_rows(read_log(run_dir / layout.RESUMED_FROM).rows).items() if key not in own}


def take_records(earlier_dir: Path, key: str, run_dir: Path) -> None:
    """Copy the contract record and the call file of task `key` that the run in `earlier_dir`
    holds into `run_dir`, each path into `earlier_dir` made the same path into `run_dir`. The
    earlier run names them by its own run format (`layout.read_format`), the new run by the names
    this release gives them. Of run format 1, a file named by `key` is the task's alone: the new
    run refused the earlier run as it started when files of two keys shared a name (`EarlierRun`).
    `OSError` when the earlier run's `run.json` cannot be read."""
    format = layout.read_format(parse_info(read_document(earlier_dir / layout.RUN_INFO)))
    for folder in TAKEN_OVER:
        name = layout.task_entry(folder, key, format)
        if (earlier_dir / name).is_file():
            _moved(earlier_dir, earlier_dir / name, run_dir / layout.task_entry(folder, key), run_dir)


def _moved(earlier_dir: Path, source: Path, target: Path, run_dir: Path) -> None:
    """Write the JSON document `source` to `target` with each path into `earlier_dir` made the
    same path into `run_dir`; one that does not read is copied as it is."""
    text = read_document(source)
    target.parent.mkdir(parents=True, exist_ok=True)
    try:
        doc = json.loads(text)
    except ValueError:
        write_document(target, text)
        return
    prefixes = _prefixes(earlier_dir, run_dir)
    write_document(target, json.dumps(_repath(doc, prefixes), ensure_ascii=False))


def _prefixes(old: Path, new: Path) -> list[tuple[str, str]]:
    """The forms a path into run directory `old` takes in a record (absolute, and relative
    to this process's directory), each with its form for `new`; the longest first."""
    pairs = {(str(old.resolve()), str(new.resolve())), (old.resolve().as_posix(), new.resolve().as_posix())}
    if not old.is_absolute():
        pairs |= {(str(old), str(new)), (old.as_posix(), new.as_posix())}
    return sorted(pairs, key=lambda p: -len(p[0]))


def _repath(value: Any, prefixes: list[tuple[str, str]]) -> Any:
    if isinstance(value, dict):
        return {k: _repath(v, prefixes) for k, v in value.items()}
    if isinstance(value, list):
        return [_repath(v, prefixes) for v in value]
    if isinstance(value, str):
        for old, new in prefixes:
            if value == old or value.startswith((old + "/", old + os.sep)):
                return new + value[len(old) :]
    return value
