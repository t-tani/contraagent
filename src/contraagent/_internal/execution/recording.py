"""Recordings: what each task attempt left behind, kept to be played again.

A **recording** (`Pipeline(record="recordings/")`, `contraagent run --record DIR`) keeps,
per task attempt (agent tasks and Python tasks), what a later run needs to play it again
without a launch or a call of the function:

    recordings/<kind>/<key>.json         the task's recording: one entry per attempt, in order
    recordings/<kind>/<key>/<id>/        the files of one attempt:
        output-<n>                       the final contents of its n-th output file
        output-<n>.message.txt           the whole final message beside an unwrapped output
        files/<path>                     what its `changes=` patterns saw created or modified
        stream.jsonl                     its part of the transcript, when transcripts are kept
        pipeline/<name>.jsonl            a Python task's rows of `contraagent.log(name, ...)`, in order
        pipeline/<name>.json             a Python task's last `contraagent.save(name, ...)`

A file over the recording's cap (`max_file_mb`, default 4 MB, `Pipeline(record_max_file_mb=)`,
`--record-max-file-mb`) is kept by its SHA-256 and size only (the entry's `by_hash`), so a
recording stays small enough to commit; the task's recording cannot be played then.

An agent task attempt's entry holds the facts of its last launch (stop, ok, final message,
structured output, turns, agent, model, ...), the task's fingerprint, and the paths its
patterns saw deleted. An attempt's entry, agent or Python, holds the rows it emitted while
it ran (`emitted`, their JSON in the order emitted: the rows of the task's current life that
the attempt emitted, `runs.emitted`); a replay emits them again, in order, as it plays the
attempt (`runs.emitted.emit`), so the flow is given them as it was given the recorded ones.
An entry of an earlier release holds none, and a replay of it emits none. An agent task
attempt's entry holds the questions it asked too (`asked`, their JSON in the order asked); a
replay asks them again, in order, as it plays the attempt, so the flow is given them as it was
given the recorded ones: the played launch ends its turn on a question that has no answer yet,
the task waits for the answer as any task does, and its answer round plays the rest of the
attempt. A Python task attempt's entry holds how its call ended (stop, ok,
reason, and `retry_on`: whether it raised an exception of its task's `retry_on`) and the
output file its return value was written to, which is what the flow receives, and what
its call wrote with `contraagent.log` and `contraagent.save` (`pipeline_files.capturing`):
a replay writes those rows and documents into the run's `pipeline/` as it plays the
attempt, so a panel reads the same. An agent task cannot call them (its coding agent runs
in another process), so it has none. Only what
the task declares is kept: its outputs and its `changes=`, never the rest of the working
directory. A task's first attempt in a run replaces its recording;
each later attempt adds to it. The entry file is replaced whole after the files it names
are written, so a reader sees the old recording or the new one.

A recording run compares the working directory at its start and its end (`Recorder.start`,
`Recorder.finish`), leaving out `.git`, `__pycache__`, the recordings and the run's own
files (`layout.OWN`; its `out/` is compared like any other folder), and what the
recording's exclusions match (`Pipeline(record_exclude=)`, `--record-exclude`; the walk does
not enter such a directory). A path created, modified or deleted that no task's outputs,
nor its `changes=` patterns, cover is an **undeclared change**: a replay cannot make it
again, since no recording holds it. They are written to `recordings/undeclared.json` (`run`,
`excluded`, `created`, `modified`, `deleted`), replaced by each recording run, and named in
warnings (`undeclared_warnings`). Tasks run at once, so they are the run's, not a task's.

A **replay** (`Pipeline(replay="recordings/")`, `contraagent run --replay DIR`) plays a
task's recording in place of a launch, or of a Python task's function: attempt 1 the first
entry, attempt 2 the second, past the last the last again. It writes the recorded outputs
and changed files into place, deletes the recorded deletions, appends the recorded
transcript, emits the recorded rows, and returns the recorded result with no cost and no
tokens: nothing was spent in this run. A Python task of a kind `execute` matches runs its function instead. A played
attempt's result says `replayed` (`TaskResult.replayed`, the journal row's `replayed`), and
names the recording it played (`TaskResult.played`, the row's `played`: its key, and the
fingerprint and outside state it was recorded with).

With `record_missing` (`Pipeline(replay=, record_missing=True)`, `--record-missing`), a
task with no recording launches, or runs its function, as in any run, and the `Recorder`
on the same directory records it there; the tasks with one are played. A key
minted with `~n` that has no recording of its own plays the first recording of its base
key after it (`summarize-alpha~3`, `summarize-alpha~4`, ... for `summarize-alpha~2`)
that no task of this run has played. A task
with no recording ends `error` after one attempt: `no recording for <key>`; so does a task
whose recording holds a file by hash only, its reason naming the file. With `record_missing`
such a recording counts as missing. A recording made with another
fingerprint is played all the same; the result's reason says so, and names another outside
state (`outside_state=`): a replay calls the function in its own working directory.

An **imported recording** (`recording_import.import_recording`) was written from the run
directory of a run that was not recorded; its entry names that run (`imported`). It is
played only for a task of its own key and of the fingerprint each attempt holds (one
imported `by_key` for any fingerprint, as a recorded one): for
another, the task ends `error` with a reason that names it, as a file kept by hash does,
and with `record_missing` it counts as missing. A `~n` key never plays one of its base.
"""

from __future__ import annotations

import contextlib
import glob
import hashlib
import json
import re
import secrets
import shutil
import threading
import time
from collections import Counter
from collections.abc import Callable, Iterable, Mapping, Sequence
from dataclasses import dataclass, field, replace
from pathlib import Path
from typing import Any

from contraagent._internal.backends import backend_class, known_agents
from contraagent._internal.backends.base import Backend, ModelChains
from contraagent._internal.backends.credentials import Credential, CredentialBinding
from contraagent._internal.backends.launch import Launch, LaunchResult, Stop
from contraagent._internal.backends.transcript import Transcript
from contraagent._internal.contracts.calls import CallFile
from contraagent._internal.contracts.contract import OutputContract, Stamp
from contraagent._internal.dispatch.records import Played, SafetyStop
from contraagent._internal.dispatch.task import STOP_DEFERRED, STOP_ERROR, STOP_INVALID_INPUT, Task, TaskResult, kind_matches, kind_name
from contraagent._internal.errors import ContraagentError
from contraagent._internal.execution.changes import EXCLUDE, compare, excluded, matcher, recent_digests, scan, scan_tree
from contraagent._internal.execution.pipeline_files import Written, write_captured
from contraagent._internal.platform import envvars
from contraagent._internal.runs import emitted, layout, notices
from contraagent._internal.runs.files import write_document
from contraagent._internal.runs.times import now_iso

VERSION = 1

#: The facts of an attempt's last launch a replay gives back (`LaunchResult` fields).
LAUNCH_FIELDS = (
    "agent",
    "stop",
    "ok",
    "model",
    "credential",
    "session_id",
    "num_turns",
    "result_text",
    "structured_output",
    "hollow",
    "stderr_tail",
    "hook_errors",
    "web_queries",
    "safety_stops",
    "tool_uses",
)

_TILDE = re.compile(r"^(?P<base>.+)~(?P<n>[0-9]+)$")

#: The file in a recordings directory that names the last recording run's undeclared changes.
UNDECLARED = "undeclared.json"

#: How many undeclared changes under one directory of the working directory's top level
#: are named one by one; more are named in one line (`undeclared_warnings`).
UNDECLARED_LINES = 20

#: The size above which a recorded file is kept by hash only, in MB (MiB).
MAX_FILE_MB = 4.0
_MB = 1024 * 1024


def megabytes(size: int) -> str:
    """A file size in MB, for a line: `120 MB`, `4.5 MB`, `<0.1 MB`."""
    mb = size / _MB
    return f"{mb:,.0f} MB" if mb >= 10 else f"{mb:.1f} MB" if mb >= 0.05 else "<0.1 MB"


def undeclared_warnings(paths: Sequence[str], where: str) -> list[str]:
    """The warning lines for the undeclared changes `paths` (in path order), whose list is
    the file `where`: a line per path, but one line for a directory of the working
    directory's top level with more than `UNDECLARED_LINES` of them, where its first is."""
    under = Counter(p.split("/", 1)[0] for p in paths if "/" in p)
    lines: list[str] = []
    named: set[str] = set()
    for path in paths:
        top = path.split("/", 1)[0] if "/" in path else ""
        if under[top] <= UNDECLARED_LINES:
            lines.append(f"[record] undeclared change: {path}")
        elif top not in named:
            named.add(top)
            lines.append(f"[record] undeclared changes: {top}/ ({under[top]} paths), see {where}")
    return lines


def _sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


class RecordingError(ContraagentError):
    """A recording directory that cannot be replayed: missing, or holding no recording."""


def base_key(key: str) -> tuple[str, int]:
    """A key's base and its `~n` (1 for a key with none): `summarize-alpha~2` is `("summarize-alpha", 2)`."""
    m = _TILDE.match(key)
    return (m["base"], int(m["n"])) if m else (key, 1)


def _outputs(contracts: Sequence[OutputContract], cwd: Path) -> list[tuple[Path, Path]]:
    """Each output's file and the file beside it that keeps an unwrapped output's final message."""
    return [(c.resolve(cwd), c.message_path(cwd)) for c in contracts]


def _under(folder: str, pattern: str) -> str:
    """A `changes=` pattern relative to `folder` (a POSIX path) as one relative to its parent:
    `!` kept in front, the folder's name escaped."""
    leave = pattern.startswith(EXCLUDE)
    inner = pattern.removeprefix(EXCLUDE) if leave else pattern
    return f"{EXCLUDE if leave else ''}{glob.escape(folder)}/{inner.lstrip('/')}"


def _written(files: Path, pipeline: dict[str, Any]) -> Written:
    """What a recorded attempt wrote with `contraagent.log` and `save`, read back from its files."""
    written = Written()
    for name in pipeline.get("logs") or ():
        try:
            written.logs[name] = (files / layout.pipeline_log(name)).read_text(encoding="utf-8").splitlines(keepends=True)
        except OSError:
            continue
    for name in pipeline.get("documents") or ():
        try:
            written.documents[name] = (files / layout.pipeline_document(name)).read_text(encoding="utf-8")
        except OSError:
            continue
    return written


def _write(path: Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)


def _copy(src: Path, dst: Path) -> bool:
    try:
        data = src.read_bytes()
    except OSError:
        return False
    _write(dst, data)
    return True


def _emit_again(log: Path, rows: Iterable[Any], *, max_emitted: int | None, attempt: int, session: str) -> None:
    """Emit `rows`, the JSON of the rows a played attempt emitted, again into the task's current
    life, in their order (`runs.emitted.emit`), as the session `session` of the attempt
    `attempt`. A row refused, as past a cap lower than the recording's, ends them, as an agent
    emits no more after a refusal. `OSError` when the log cannot be written."""
    kept = emitted.EmittedLog(log)  # each emit reads only what the one before appended
    for row in rows:
        if isinstance(kept.emit(row, max_emitted=max_emitted, attempt=attempt, session=session), str):
            return


@dataclass
class _Mark:
    """What `Recorder.snapshot` saw before the dispatch: where the task's transcript ended."""

    stream_at: int


class Recorder:
    """The `ResultEnricher` that writes each agent task attempt's recording under `directory`,
    and the recorder of each Python task attempt (`record_python`, by `PythonTaskRunner`).

    `outputs(task)`: an agent task's output contracts (`TaskAdapter.output_contracts`); `cwd`:
    the run's working directory, where outputs are resolved, and a task's changes unless it
    has its own (`Task.cwd`), and the one `start` and `finish` compare; `run_dir`: the run whose transcripts are
    copied. It runs after the enricher that records the task's changes, so it sees them.
    `max_file_mb`: an output or changed file larger is kept by hash only, and `progress` is given
    a line naming it; `summary()` is the line that sums up what this run recorded.
    `patterns(task)`: an agent task's `changes=` patterns, which declare what it may change
    (`start` and `finish` find the changes nothing declared). `exclude`: `Path.glob`
    patterns, relative to `cwd`, that `start` and `finish` leave out; one that matches a
    directory leaves out everything under it, and the walk does not enter it.
    """

    def __init__(
        self,
        directory: str | Path,
        outputs: Callable[[Task], Sequence[OutputContract]],
        *,
        cwd: Path,
        run_dir: Path,
        run_id: str = "",
        max_file_mb: float = MAX_FILE_MB,
        progress: Callable[[str], None] | None = None,
        patterns: Callable[[Task], Sequence[str]] = lambda task: (),
        exclude: Sequence[str] = (),
    ) -> None:
        self.directory: Path = Path(directory)
        self._patterns = patterns
        self._exclude = tuple(exclude)
        self._tree: dict[str, Stamp] | None = None
        self._digests: dict[str, str] = {}  # of the files `start` found just written (`recent_digests`)
        self._declared: set[str] = set()  # paths relative to cwd: outputs, and what changes= saw
        self._declared_patterns: set[tuple[str, ...]] = set()  # one task's patterns each: a `!` holds for its own
        self.max_file_mb = max_file_mb
        self._progress = progress or (lambda line: None)
        self._files = 0
        self._bytes = 0
        self._hashed = 0
        self._unplayable: dict[str, str] = {}  # key -> kind, of the tasks with a file kept by hash
        self._outputs = outputs
        self._cwd = Path(cwd)
        self._run_dir = Path(run_dir)
        self._run_id = run_id
        self._lock = threading.Lock()

    def snapshot(self, task: Task) -> _Mark:
        stream = self._run_dir / layout.stream(task.key)
        try:
            at = stream.stat().st_size
        except OSError:
            at = 0
        return _Mark(stream_at=at)

    def enrich(self, task: Task, before: _Mark, result: TaskResult) -> None:
        self.declare(self._outputs(task), self._patterns(task), result, task.cwd)
        # Nothing was launched: a deferral, or an input refused before launch; or it was played.
        if result.stop in (STOP_DEFERRED, STOP_INVALID_INPUT) or result.launch_result is None or result.replayed:
            return
        token, files = self._attempt_dir(task)
        by_hash: list[dict[str, Any]] = []

        outputs: list[dict[str, Any]] = []
        for n, (out, message) in enumerate(_outputs(self._outputs(task), self._cwd)):
            name = f"output-{n}"
            kept = self._store(task, out, files / name, by_hash)
            beside = self._store(task, message, files / f"{name}.message.txt", by_hash)
            outputs.append({"file": name if kept else None, "message": f"{name}.message.txt" if beside else None})

        changes = result.changes
        written: list[str] = []
        deleted: list[str] = []
        if changes is not None:
            removed = set(changes.removed)
            for rel in (*changes.created, *changes.modified):
                if rel not in removed and self._store(task, (task.cwd or self._cwd) / rel, files / "files" / rel, by_hash):
                    written.append(rel)
            deleted = list(changes.deleted)

        stream = None
        source = self._run_dir / layout.stream(task.key)
        try:
            with open(source, "rb") as f:
                f.seek(before.stream_at)
                part = f.read()
        except OSError:
            part = b""
        if part:
            _write(files / "stream.jsonl", part)
            stream = "stream.jsonl"
            self._count(len(part))

        o: LaunchResult = result.launch_result
        launch = {name: getattr(o, name) for name in LAUNCH_FIELDS}
        launch["stop"] = o.stop.value
        launch["safety_stops"] = [s.model_dump(mode="json", exclude_defaults=True) for s in o.safety_stops]
        attempt = {
            **self._facts(task, token, result),
            "route": result.route,
            "launch": launch,
            "outputs": outputs,
            "written": written,
            "deleted": deleted,
            "stream": stream,
            "emitted": self._emitted(task),
            "asked": self._asked(task),
            "by_hash": by_hash,
        }
        self._keep(task, "agent", attempt)

    def record_python(
        self, task: Task, result: TaskResult, outputs: Sequence[OutputContract], retry: bool, written: Written | None = None
    ) -> None:
        """Keep one call of a Python task's function: how it ended, `retry` (it raised an
        exception of its task's `retry_on`), when it finished ok (a `Partial` too) its output
        files, `written`, what it wrote with `contraagent.log` and `save`, and the rows it
        emitted (`contraagent.emit`), whatever its end."""
        token, files = self._attempt_dir(task)
        by_hash: list[dict[str, Any]] = []
        kept: list[dict[str, Any]] = []
        for n, (out, message) in enumerate(_outputs(outputs, self._cwd)):
            name = f"output-{n}"
            stored = result.ok and self._store(task, out, files / name, by_hash)
            beside = result.ok and self._store(task, message, files / f"{name}.message.txt", by_hash)
            kept.append({"file": name if stored else None, "message": f"{name}.message.txt" if beside else None})
        pipeline: dict[str, list[str]] = {"logs": [], "documents": []}
        for name, lines in (written.logs if written is not None else {}).items():
            data = "".join(lines).encode()
            if self._store_bytes(task, data, files / layout.pipeline_log(name), layout.pipeline_log(name), by_hash):
                pipeline["logs"].append(name)
        for name, text in (written.documents if written is not None else {}).items():
            data = text.encode()
            if self._store_bytes(task, data, files / layout.pipeline_document(name), layout.pipeline_document(name), by_hash):
                pipeline["documents"].append(name)
        facts = {
            **self._facts(task, token, result),
            "retry_on": retry,
            "outputs": kept,
            "pipeline": pipeline,
            "emitted": self._emitted(task),
            "by_hash": by_hash,
        }
        self._keep(task, "python", facts)

    def _emitted(self, task: Task) -> list[Any]:
        """The JSON of the rows `task`'s attempt emitted, in their order: the rows of its current
        life (`runs.emitted.told`) that this attempt emitted. A log that cannot be read is said
        in a line, and the attempt is kept with none."""
        log = emitted.path_of(self._run_dir, task.key)
        try:
            told = emitted.told(log)
        except OSError as exc:
            self._progress(
                f"[record] {task.key}: its emitted rows cannot be read from {log.as_posix()} ({type(exc).__name__}: {exc}): kept with none"
            )
            return []
        return [row.row for row in told if row.attempt == task.attempt]

    def _asked(self, task: Task) -> list[Any]:
        """The JSON of the questions `task`'s agent attempt asked, in their order: the questions of
        its current life (`runs.emitted.told_asks`) that this attempt asked. A log that cannot be
        read is said in a line, and the attempt is kept with none."""
        log = emitted.path_of(self._run_dir, task.key)
        try:
            asked = emitted.told_asks(log)
        except OSError as exc:
            why = f"{type(exc).__name__}: {exc}"
            self._progress(f"[record] {task.key}: its questions cannot be read from {log.as_posix()} ({why}): kept with none")
            return []
        return [a.question for a in asked if a.attempt == task.attempt]

    def _store_bytes(self, task: Task, data: bytes, dst: Path, shown: str, by_hash: list[dict[str, Any]]) -> bool:
        """`_store` for content held in memory, shown in a line as `shown`."""
        if len(data) <= self.max_file_mb * _MB:
            _write(dst, data)
            self._count(len(data))
            return True
        by_hash.append({"path": shown, "sha256": hashlib.sha256(data).hexdigest(), "bytes": len(data)})
        self._hashed_by(task, shown, len(data))
        return False

    def _hashed_by(self, task: Task, shown: str, size: int) -> None:
        with self._lock:
            self._hashed += 1
            self._unplayable[task.key] = kind_name(task.kind)
        self._progress(f"[record] {task.key}: {shown} ({megabytes(size)}) stored by hash only, over {self.max_file_mb:g} MB")

    def declare(
        self, outputs: Sequence[OutputContract], patterns: Sequence[str] = (), result: TaskResult | None = None, cwd: Path | None = None
    ) -> None:
        """What a task attempt declares it changes: its output files, its `changes=` patterns,
        and the paths those saw change (`result.changes`). Played attempts count too. `cwd`: the
        task's own working directory, which its patterns and changes are relative to; one
        inside the run's adds them under its path, one outside adds none (the run's working
        directory is the one compared)."""
        paths = [p for pair in _outputs(outputs, self._cwd) for p in pair]
        changes = result.changes if result is not None else None
        seen = [*changes.created, *changes.modified, *changes.deleted] if changes is not None else []
        if cwd is not None:
            under = self._relative(cwd)
            if under is None:
                seen, patterns = [], ()
            elif under != ".":
                seen = [f"{under}/{p}" for p in seen]
                patterns = [_under(under, p) for p in patterns]
        with self._lock:
            for p in paths:
                rel = self._relative(p)
                if rel is not None:
                    self._declared.add(rel)
            self._declared.update(seen)
            if patterns:
                self._declared_patterns.add(tuple(patterns))

    def _relative(self, path: Path) -> str | None:
        try:
            return path.resolve().relative_to(self._cwd.resolve()).as_posix()
        except ValueError:
            return None

    def _skip(self) -> Callable[[Path], bool]:
        """What the working directory's comparison leaves out: `.git`, `__pycache__`, the
        recordings, and the run's own files (`layout.OWN`) and lock, wherever they are, and
        what `exclude` matches."""
        own = {(self._run_dir / name).resolve() for name in layout.OWN}
        own |= {self.directory.resolve(), self._run_dir.parent.resolve() / f"{self._run_dir.name}.lock"}
        names = {".git", "__pycache__"}
        if not self._exclude:
            return lambda path: path.name in names or path in own
        cwd, matches = self._cwd.resolve(), matcher(self._exclude)
        return lambda path: path.name in names or path in own or matches(path.relative_to(cwd).as_posix())

    def start(self) -> None:
        """Stamp every file of the working directory, before the run's flow runs, with the
        content digest of each one written just before (`recent_digests`)."""
        since = time.time_ns()
        cwd = self._cwd.resolve()
        self._tree = scan_tree(cwd, self._skip())
        self._digests = recent_digests(cwd, self._tree, since)

    def finish(self) -> list[str]:
        """The undeclared changes since `start`, in path order: written to `undeclared.json`
        in the recordings directory (replacing an earlier run's), and returned."""
        if self._tree is None:
            return []
        cwd = self._cwd.resolve()
        found = compare(self._tree, scan_tree(cwd, self._skip()), self._digests, cwd)
        scans = [(group, *scan(cwd, group)) for group in sorted(self._declared_patterns)]

        def declared(rel: str) -> bool:
            parents = [p.as_posix() for p in Path(rel).parents][:-1]
            return rel in self._declared or any(
                rel in covered or (any(p in dirs for p in parents) and not excluded(group, rel)) for group, covered, dirs in scans
            )

        body = {
            "run": self._run_id,
            "excluded": list(self._exclude),
            "created": [p for p in found.created if not declared(p)],
            "modified": [p for p in found.modified if not declared(p)],
            "deleted": [p for p in found.deleted if not declared(p)],
        }
        self.directory.mkdir(parents=True, exist_ok=True)
        write_document(self.directory / UNDECLARED, json.dumps(body, ensure_ascii=False, indent=2) + "\n")
        return sorted([*body["created"], *body["modified"], *body["deleted"]])

    def _store(self, task: Task, src: Path, dst: Path, by_hash: list[dict[str, Any]]) -> bool:
        """Copy `src` into the recording; one over the cap goes to `by_hash` (its path, SHA-256
        and size) instead. Whether its content was kept."""
        try:
            size = src.stat().st_size
        except OSError:
            return False
        if size <= self.max_file_mb * _MB:
            kept = _copy(src, dst)
            if kept:
                self._count(size)
            return kept
        shown = self._shown(src)
        try:
            by_hash.append({"path": shown, "sha256": _sha256(src), "bytes": size})
        except OSError:
            return False
        self._hashed_by(task, shown, size)
        return False

    def _count(self, size: int) -> None:
        with self._lock:
            self._files += 1
            self._bytes += size

    def _shown(self, path: Path) -> str:
        """A recorded file's path for a line: relative to the working directory, or else to the run."""
        for root in (self._cwd, self._run_dir):
            try:
                return path.resolve().relative_to(root.resolve()).as_posix()
            except ValueError:
                continue
        return path.as_posix()

    def summary(self) -> str:
        """What this run recorded, in one line: files and size, the files kept by hash only,
        and the tasks those make unplayable, with their kinds."""
        with self._lock:
            facts = [f"{self._files:,} file{'s' if self._files != 1 else ''}, {megabytes(self._bytes)}"]
            if self._hashed:
                facts.append(f"{self._hashed:,} file{'s' if self._hashed != 1 else ''} stored by hash")
                n, kinds = len(self._unplayable), sorted(set(self._unplayable.values()))
                facts.append(f"{n} task{'s' if n != 1 else ''} cannot be replayed: kind{'s' if len(kinds) != 1 else ''} {', '.join(kinds)}")
        return f"[record] {self.directory}: " + " | ".join(facts)

    def _attempt_dir(self, task: Task) -> tuple[str, Path]:
        """A fresh folder for one attempt's files: its name and its path."""
        return attempt_folder(self.directory, kind_name(task.kind), task.key, task.attempt + 1)

    def _facts(self, task: Task, token: str, result: TaskResult) -> dict[str, Any]:
        return {
            "attempt": task.attempt + 1,
            "files": token,
            "run": self._run_id,
            "recorded_at": now_iso(),
            "fingerprint": task.fingerprint,
            **({"outside": task.outside} if task.outside else {}),
            "ok": result.ok,
            "stop": result.stop,
            "reason": result.reason,
        }

    def _keep(self, task: Task, executor: str, attempt: dict[str, Any]) -> None:
        """Add `attempt` to the task's recording (its first attempt in this run replaces it)."""
        kind = kind_name(task.kind)
        entry_file, _ = entry_paths(self.directory, kind, task.key)
        with self._lock:
            earlier: list[dict[str, Any]] = []
            if task.attempt > 0:
                try:
                    earlier = json.loads(entry_file.read_text(encoding="utf-8")).get("attempts", [])
                except (OSError, ValueError):
                    earlier = []
            write_entry(self.directory, kind, task.key, executor, task.declared_unit, [*earlier, attempt])


def entry_paths(directory: Path, kind: str, key: str) -> tuple[Path, Path]:
    """Where task `key`'s recording is in `directory`: its entry file and the folder of its attempts' files."""
    home = directory / layout.file_name(kind)
    return home / f"{layout.file_name(key)}.json", home / layout.file_name(key)


def attempt_folder(directory: Path, kind: str, key: str, attempt: int) -> tuple[str, Path]:
    """A fresh folder for the files of attempt `attempt` (from 1) of task `key`: its name and its path."""
    token = f"{attempt}-{secrets.token_hex(4)}"
    files = entry_paths(directory, kind, key)[1] / token
    files.mkdir(parents=True, exist_ok=True)
    return token, files


def write_entry(
    directory: Path, kind: str, key: str, executor: str, unit: str, attempts: list[dict[str, Any]], imported: dict[str, Any] | None = None
) -> Path:
    """Replace task `key`'s recording with `attempts`, then remove the folders of attempts it
    no longer names: an earlier recording of this key. `imported`: where an imported
    recording came from (`import_recording`). The entry file."""
    entry_file, folder = entry_paths(directory, kind, key)
    body: dict[str, Any] = {"version": VERSION, "key": key, "kind": kind, "executor": executor, "unit": unit}
    if imported is not None:
        body["imported"] = imported
    body["attempts"] = attempts
    write_document(entry_file, json.dumps(body, ensure_ascii=False, indent=2, default=str) + "\n")
    named = {a.get("files") for a in attempts}
    for old in folder.iterdir() if folder.is_dir() else ():
        if old.is_dir() and old.name not in named:
            shutil.rmtree(old, ignore_errors=True)
    return entry_file


@dataclass
class _Playing:
    """The recording one task plays in this run, and what its result says about it."""

    task: Task
    key: str | None  # the recorded key played; None when there is none
    attempts: list[dict[str, Any]] = field(default_factory=list)
    folder: Path | None = None
    #: Why the recording cannot be played (a file kept by hash only); empty when it can.
    blocked: str = ""


class Replay:
    """A recording directory, played in place of the coding agents (`backends()`) and of
    the Python tasks' functions (`play_python`, by `PythonTaskRunner`).

    It is the `ResultEnricher` that tells its agents which task each launch is: give it
    to the runner's enrichers, and its `backends()` as the runner's backends. Bind it to a
    run's output contracts and working directory with `start` before the run.
    `execute`: the Python task kinds whose functions run instead of being played, by name or
    `fnmatch` pattern (`("*",)`: every Python task's).
    `record_missing`: a task with no recording launches on the coding agents given to
    `backends(real=)`, or runs its function, instead of ending `error`; the directory may
    be empty, or not exist yet.
    """

    def __init__(self, directory: str | Path, *, execute: Iterable[str] = (), record_missing: bool = False) -> None:
        self.directory: Path = Path(directory)
        self.execute: frozenset[str] = frozenset(execute)
        self.record_missing = record_missing
        if record_missing:
            self.directory.mkdir(parents=True, exist_ok=True)
        if not self.directory.is_dir():
            raise RecordingError(f"replay: {self.directory} is not a directory of recordings")
        #: Recorded key -> (its entry, the folder of its attempts' files).
        self.recordings: dict[str, tuple[dict[str, Any], Path]] = {}
        for entry_file in sorted(self.directory.glob("*/*.json")):
            try:
                body = json.loads(entry_file.read_text(encoding="utf-8"))
            except (OSError, ValueError) as exc:
                raise RecordingError(f"replay: {entry_file} is not a recording: {exc}") from exc
            if not isinstance(body, dict) or not body.get("key") or not body.get("attempts"):
                raise RecordingError(f"replay: {entry_file} is not a recording (no key, or no attempt)")
            self.recordings[str(body["key"])] = (body, entry_file.with_suffix(""))
        if not self.recordings and not record_missing:
            raise RecordingError(f"replay: {self.directory} holds no recording (<kind>/<key>.json)")
        self._outputs: Callable[[Task], Sequence[OutputContract]] = lambda task: ()
        self._cwd = Path.cwd()
        self._playing: dict[str, _Playing] = {}
        self._played: set[str] = set()
        self._lock = threading.Lock()

    def start(self, outputs: Callable[[Task], Sequence[OutputContract]], cwd: Path) -> None:
        """Bind to a run: `outputs(task)`, the task's output contracts, and `cwd`, where its
        changes are written. No recording counts as played yet."""
        self._outputs = outputs
        self._cwd = Path(cwd)
        with self._lock:
            self._playing.clear()
            self._played.clear()

    def backends(self, names: Iterable[str] | None = None, *, real: Mapping[str, Backend] | None = None) -> dict[str, Backend]:
        """A player under every coding-agent name (default: every registered one, or those of
        `real`), for the runner: a config's routes all land on it. `real`: the coding agents
        a task with no recording launches on (`record_missing`)."""
        if names is None:
            names = list(real) if real is not None else known_agents()
        return {n: ReplayAgent(self, n, real=(real or {}).get(n)) for n in names}

    def plays(self, key: str) -> bool:
        """Whether the task `key` plays a recording in this run (False: it launches; only with
        `record_missing`)."""
        with self._lock:
            playing = self._playing.get(key)
        return not self.record_missing or (playing is not None and playing.key is not None)

    def plays_task(self, task: Task) -> bool:
        """Whether this run plays `task`: no function of its runs and no coding agent
        launches for it. False for a Python task of a kind it executes, and, with
        `record_missing`, for a task with no recording it can play (chosen now, as its
        first attempt would)."""
        if task.fn is not None and kind_matches(task.kind, self.execute):
            return False
        return not self.record_missing or self._take(task).key is not None

    # --- ResultEnricher ------------------------------------------------------

    def snapshot(self, task: Task) -> None:
        """Choose the recording `task` plays, on its first attempt in this run."""
        self._take(task)

    def _take(self, task: Task) -> _Playing:
        """The recording `task` plays: chosen on its first attempt in this run."""
        with self._lock:
            if task.key in self._playing:
                self._playing[task.key].task = task
                return self._playing[task.key]
            key = self._choose(task.key)
            blocked = self._blocked(task, key) if key is not None else ""
            if blocked and self.record_missing:  # recorded again in full
                key, blocked = None, ""
            playing = _Playing(task=task, key=key, blocked=blocked)
            if key is not None:
                self._played.add(key)
                body, folder = self.recordings[key]
                playing.attempts, playing.folder = list(body["attempts"]), folder
            self._playing[task.key] = playing
            return playing

    def _blocked(self, task: Task, key: str) -> str:
        """Why the recording `key` cannot be played for `task`: an imported recording of
        another fingerprint (not imported `by_key`), or a file it keeps by hash only."""
        body, _ = self.recordings[key]
        imported = body.get("imported")
        if isinstance(imported, dict) and not imported.get("by_key") and task.fingerprint:
            for attempt in body.get("attempts") or ():
                if attempt.get("fingerprint") != task.fingerprint:
                    return (
                        f"the recording of {key} was imported from run {imported.get('run') or '?'} with another fingerprint "
                        f"({str(attempt.get('fingerprint') or '')[:12]}, task {task.fingerprint[:12]}): "
                        "import a run of this definition, or with --by-key, or use --record-missing"
                    )
        for attempt in body.get("attempts") or ():
            for kept in attempt.get("by_hash") or ():
                kind = kind_name(task.kind)
                fix = f"run kind {kind} with --execute" if task.fn is not None else "record it again with a larger --record-max-file-mb"
                return (
                    f"the recording of {key} holds {kept.get('path')} ({megabytes(int(kept.get('bytes') or 0))}) "
                    f"by hash only: {fix}, or use --record-missing"
                )
        return ""

    def enrich(self, task: Task, before: None, result: TaskResult) -> TaskResult | None:
        """A played attempt is `replayed`; a task with no recording is not retried (no attempt
        finds one), unless it launched (`record_missing`)."""
        with self._lock:
            playing = self._playing.get(task.key)
        if playing is None:
            return None
        if playing.blocked:
            return replace(result, retryable=False)
        if playing.key is not None and result.launch_result is not None:
            return replace(result, replayed=True, played=self._played_of(playing, task))
        if playing.key is None and not self.record_missing:
            return replace(result, retryable=False)
        return None

    def _choose(self, key: str) -> str | None:
        """The key's own recording; for a `~n` key with none, the first recording of its base
        after `~n` that no task has played and that was not imported (an imported recording
        plays only for its own key)."""
        if key in self.recordings:
            return key
        base, n = base_key(key)
        if n == 1:
            return None
        later = sorted(
            (k for k in self.recordings if base_key(k)[0] == base and base_key(k)[1] > n and "imported" not in self.recordings[k][0]),
            key=lambda k: base_key(k)[1],
        )
        return next((k for k in later if k not in self._played), None)

    # --- playing ---------------------------------------------------------------

    def play_python(
        self, task: Task, outputs: Sequence[OutputContract], cwd: Path, run_dir: Path | None = None
    ) -> tuple[TaskResult, bool] | None:
        """A Python task's recorded call for its attempt, its output files written into place,
        its pipeline log rows and documents into `run_dir`'s `pipeline/` and the rows it emitted
        into the task's emitted rows log there (`_emit_again`), and whether that call raised an
        exception of its `retry_on`; None for a kind `execute` matches, whose
        function runs, and for a task with no recording with `record_missing`. A task with no recording
        ends `error` otherwise, not retried."""
        if kind_matches(task.kind, self.execute):
            return None
        started = time.monotonic()
        playing = self._take(task)
        if playing.key is None or playing.folder is None:
            if self.record_missing:
                return None
            return TaskResult(task=task, ok=False, stop=STOP_ERROR, reason=f"no recording for {task.key}", retryable=False), False
        if playing.blocked:
            return TaskResult(task=task, ok=False, stop=STOP_ERROR, reason=playing.blocked, retryable=False), False
        attempt = playing.attempts[min(task.attempt, len(playing.attempts) - 1)]
        files = playing.folder / str(attempt.get("files", ""))
        self._place(files, attempt, outputs, cwd)
        if run_dir is not None:
            write_captured(run_dir, _written(files, attempt.get("pipeline") or {}))
            if getattr(task.payload, "emits", None) is not None:
                log = emitted.path_of(run_dir, task.key)
                session = f"{task.attempt}.{secrets.token_hex(3)}"
                try:
                    _emit_again(
                        log,
                        attempt.get("emitted") or (),
                        max_emitted=getattr(task.payload, "max_emitted", None),
                        attempt=task.attempt,
                        session=session,
                    )
                except OSError as exc:
                    reason = f"its recorded rows could not be emitted again to {log.as_posix()}: {type(exc).__name__}: {exc}"
                    return TaskResult(task=task, ok=False, stop=STOP_ERROR, reason=reason, replayed=True), False
        reason = "; ".join([*self._notes(playing, task, attempt), *([attempt["reason"]] if attempt.get("reason") else [])])
        result = TaskResult(
            task=task,
            ok=bool(attempt.get("ok")),
            stop=str(attempt.get("stop") or STOP_ERROR),
            wall_s=time.monotonic() - started,
            reason=reason,
            replayed=True,
            played=self._played_of(playing, task),
        )
        return result, bool(attempt.get("retry_on"))

    @staticmethod
    def _place(files: Path, attempt: dict[str, Any], outputs: Sequence[OutputContract], cwd: Path) -> None:
        """Write an attempt's recorded outputs and changed files into place, and delete its deletions."""
        for (out, message), recorded in zip(_outputs(outputs, cwd), attempt.get("outputs") or (), strict=False):
            if recorded.get("file"):
                _copy(files / recorded["file"], out)
            if recorded.get("message"):
                _copy(files / recorded["message"], message)
        for rel in attempt.get("written") or ():
            _copy(files / "files" / rel, cwd / rel)
        for rel in attempt.get("deleted") or ():
            (cwd / rel).unlink(missing_ok=True)

    @staticmethod
    def _played_of(playing: _Playing, task: Task) -> Played:
        """The recording `task` played on its attempt: its key, and the fingerprint and outside
        state digest the attempt played was recorded with."""
        attempt = playing.attempts[min(task.attempt, len(playing.attempts) - 1)] if playing.attempts else {}
        return Played(
            key=str(playing.key or ""), fingerprint=str(attempt.get("fingerprint") or ""), outside=str(attempt.get("outside") or "")
        )

    @staticmethod
    def _notes(playing: _Playing, task: Task, attempt: dict[str, Any]) -> list[str]:
        """What the result says about the recording played: another key's, another fingerprint."""
        notes = []
        if playing.key != task.key:
            notes.append(f"played the recording of {playing.key}")
        if attempt.get("fingerprint") and task.fingerprint and attempt["fingerprint"] != task.fingerprint:
            notes.append(f"the recording has another fingerprint ({attempt['fingerprint'][:12]}, task {task.fingerprint[:12]})")
        if attempt.get("outside") and task.outside and attempt["outside"] != task.outside:
            notes.append("the recording was made with another outside state")
        return notes

    @staticmethod
    def _emit_played(launch: Launch, task: Task, attempt: dict[str, Any]) -> None:
        """Emit again the rows the played agent attempt emitted (`_emit_again`), into the log its
        call file names (`CallFile.emits`), under the cap it gives, as the session the launch
        is: what the `emit` tool would have written. Nothing for a launch whose call file names
        no emitted rows. `OSError` when the log cannot be written."""
        rows = attempt.get("emitted") or ()
        path = CallFile.path_of(launch)
        if not rows or path is None:
            return
        try:
            call = CallFile.read(path)
        except (OSError, ValueError):  # the adapter's call file: the launch reports what is wrong with it
            return
        if call.emits is not None:
            session = launch.env.get(envvars.SESSION, "")
            _emit_again(Path(call.emits.log), rows, max_emitted=call.emits.max_emitted, attempt=task.attempt, session=session)

    @staticmethod
    def _ask_played(launch: Launch, task: Task, attempt: dict[str, Any]) -> bool:
        """Ask again the questions the played agent attempt asked (`asked`), in their order, into
        the log its call file names (`CallFile.asks`), as the session the launch is: what the
        `ask` tool would have recorded, a question equal to one the life holds being that one.
        False when one of them has no answer in the task's notices log yet: the launch then ends
        its turn there, and the attempt goes on in an answer round once the answer came, which
        asks them again. True when each has an answer, or was refused, and for a launch whose call
        file names no questions. `OSError` when a log cannot be read or written."""
        questions = attempt.get("asked") or ()
        path = CallFile.path_of(launch)
        if not questions or path is None:
            return True
        try:
            call = CallFile.read(path)
        except (OSError, ValueError):  # the adapter's call file: the launch reports what is wrong with it
            return True
        if call.asks is None:
            return True
        session = launch.env.get(envvars.SESSION, "")
        log = emitted.EmittedLog(call.asks.log)  # each question reads only what the one before appended
        for question in questions:
            number = log.ask(question, max_asks=call.asks.max_asks, attempt=task.attempt, session=session)
            life = log.current_life()
            if not isinstance(number, int) or life is None:
                return True  # refused: the recorded agent went on without an answer, and asked no more
            if notices.hand_answer(call.asks.notices, session, life, number) is None:
                return False
        return True

    def play(self, launch: Launch, agent: str) -> LaunchResult:
        """The recorded result of the launch's task for its attempt, its files written and the
        rows it emitted emitted again, once each question it asked was asked again and has an
        answer (`_ask_played`); until then a launch that ends its turn on a question, with
        nothing written."""
        started = time.monotonic()
        key = launch.env.get(envvars.TASK, launch.label)
        with self._lock:
            playing = self._playing.get(key)
        if playing is None or playing.key is None or playing.folder is None or playing.blocked:
            return LaunchResult(
                label=launch.label,
                agent=agent,
                stop=Stop.ERROR,
                ok=False,
                model=launch.model,
                credential=launch.credential.label,
                stderr_tail=playing.blocked if playing is not None and playing.blocked else f"no recording for {key}",
                cost_usd=0.0,
            )
        task = playing.task
        attempt = playing.attempts[min(task.attempt, len(playing.attempts) - 1)]
        try:
            answered = self._ask_played(launch, task, attempt)
        except OSError as exc:
            return LaunchResult(
                label=launch.label,
                agent=agent,
                stop=Stop.ERROR,
                ok=False,
                model=launch.model,
                credential=launch.credential.label,
                stderr_tail=f"its recorded questions could not be asked again: {type(exc).__name__}: {exc}",
                cost_usd=0.0,
            )
        if not answered:  # its turn ends on the question: the session goes on once the answer came
            session = launch.env.get(envvars.SESSION, "") or launch.label
            return LaunchResult(
                label=launch.label,
                agent=agent,
                stop=Stop.COMPLETED,
                ok=True,
                model=launch.model,
                credential=launch.credential.label,
                wall_s=round(time.monotonic() - started, 3),
                session_id=session,
                cost_usd=0.0,
            )
        files = playing.folder / str(attempt.get("files", ""))
        self._place(files, attempt, self._outputs(task), launch.cwd)
        try:
            self._emit_played(launch, task, attempt)
        except OSError as exc:
            return LaunchResult(
                label=launch.label,
                agent=agent,
                stop=Stop.ERROR,
                ok=False,
                model=launch.model,
                credential=launch.credential.label,
                stderr_tail=f"its recorded rows could not be emitted again: {type(exc).__name__}: {exc}",
                cost_usd=0.0,
            )
        if attempt.get("stream") and launch.stream_path is not None:
            try:
                part = (files / attempt["stream"]).read_bytes()
            except OSError:
                part = b""
            with contextlib.suppress(OSError):  # the write below reports a folder that is not there
                launch.stream_path.parent.mkdir(parents=True, exist_ok=True)
            transcript = Transcript(launch)
            transcript.write(part)
            transcript.close()
        recorded = dict(attempt.get("launch") or {})
        notes = self._notes(playing, task, attempt)
        tail = str(recorded.get("stderr_tail") or "")
        return LaunchResult(
            label=launch.label,
            agent=str(recorded.get("agent") or agent),
            stop=Stop(recorded.get("stop", Stop.ERROR.value)),
            ok=bool(recorded.get("ok")),
            model=str(recorded.get("model") or launch.model),
            credential=str(recorded.get("credential") or launch.credential.label),
            wall_s=round(time.monotonic() - started, 3),
            session_id=str(recorded.get("session_id") or ""),
            num_turns=recorded.get("num_turns"),
            result_text=str(recorded.get("result_text") or ""),
            structured_output=recorded.get("structured_output"),
            hollow=bool(recorded.get("hollow")),
            stderr_tail="; ".join([*notes, tail] if tail else notes),
            hook_errors=list(recorded.get("hook_errors") or []),
            web_queries=list(recorded.get("web_queries") or []),
            safety_stops=[SafetyStop.model_validate(s) for s in recorded.get("safety_stops") or []],
            tool_uses=dict(recorded.get("tool_uses") or {}),
            cost_usd=0.0,
        )


class ReplayAgent(Backend):
    """A coding agent that plays a `Replay`'s recordings under one coding agent's name.

    With `real` (`record_missing`), a launch of a task with no recording, and a preflight's
    probe, go to that coding agent; it answers for credentials, models and sessions."""

    binary = ""

    def __init__(self, replay: Replay, name: str, *, real: Backend | None = None) -> None:
        super().__init__(base_env={})
        self.replay = replay
        self.name = name
        self.real = real
        cls = type(real) if real is not None else backend_class(name)
        if cls is not None:
            self.light_launch = cls.light_launch
            self.tool_deny_problem = cls.tool_deny_problem
            self.reports_cost = cls.reports_cost
        if real is not None:
            for flag in ("native_model_chain", "drivable_model_chain", "needs_inline_role_file", "cost_is_session_total", "effort_levels"):
                setattr(self, flag, getattr(real, flag))

    def _launches(self, launch: Launch) -> Backend | None:
        """The coding agent this launch goes to; None when it plays a recording."""
        if self.real is None or self.replay.plays(launch.env.get(envvars.TASK, launch.label)):
            return None
        return self.real

    def argv(self, launch: Launch) -> list[str]:
        real = self._launches(launch)
        return real.argv(launch) if real is not None else ["replay", "--model", launch.model or "-"]

    def env(self, launch: Launch) -> dict[str, str]:
        real = self._launches(launch)
        return real.env(launch) if real is not None else {}

    def bind_credential(
        self, credential: Credential, model: str = "", *, env: dict[str, str] | None = None, label: str = ""
    ) -> CredentialBinding:
        """Any credential: a replay makes no API call. With `real`, that agent's binding."""
        if self.real is not None:
            return self.real.bind_credential(credential, model, env=env, label=label)
        return CredentialBinding(isolated=True, isolation="replay: no API calls")

    def _bind_credential_in(
        self, cwd: Path, credential: Credential, model: str = "", *, env: dict[str, str] | None = None, label: str = ""
    ) -> CredentialBinding:
        if self.real is not None:
            return self.real._bind_credential_in(cwd, credential, model, env=env, label=label)
        return self.bind_credential(credential, model, env=env, label=label)

    def account(self, credential: Credential, model: str = "") -> str:
        return self.real.account(credential, model) if self.real is not None else ""

    def _account_in(self, cwd: Path, credential: Credential, model: str = "") -> str:
        return self.real._account_in(cwd, credential, model) if self.real is not None else ""

    def zero_cost_problem(self, credential: Credential, model: str) -> str | None:
        return self.real.zero_cost_problem(credential, model) if self.real is not None else None

    def metered(self, credential: Credential, model: str = "") -> bool:
        return self.real.metered(credential, model) if self.real is not None else super().metered(credential, model)

    def catalogue(self) -> set[str] | None:
        return self.real.catalogue() if self.real is not None else None

    def _catalogue_in(self, cwd: Path) -> set[str] | None:
        return self.real._catalogue_in(cwd) if self.real is not None else None

    def model_chains(self, cwd: Path | None = None) -> ModelChains | None:
        return self.real.model_chains(cwd) if self.real is not None else None

    def attest(self, launch_result: LaunchResult, credential: Credential) -> str | None:
        return self.real.attest(launch_result, credential) if self.real is not None else None

    def resumable(self, launch: Launch) -> Launch:
        real = self._launches(launch)
        return real.resumable(launch) if real is not None else launch

    def resumed(self, launch: Launch, prior: LaunchResult, prompt: str) -> Launch | None:
        real = self._launches(launch)
        return real.resumed(launch, prior, prompt) if real is not None else super().resumed(launch, prior, prompt)

    def discard_session(self, launch: Launch, session_id: str) -> None:
        real = self._launches(launch)
        if real is not None:
            real.discard_session(launch, session_id)

    def run(self, launch: Launch) -> LaunchResult:
        real = self._launches(launch)
        return real.run(launch) if real is not None else self.replay.play(launch, self.name)


__all__ = ["MAX_FILE_MB", "Recorder", "RecordingError", "Replay", "ReplayAgent", "base_key", "megabytes"]
