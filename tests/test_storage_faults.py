"""Faults of the disk under a run: a record that does not read, a write cut short, a record
that cannot be written, and what a power loss must not leave.

What a resume reads (the journal, `run.json`, the cursor, the markers of running tasks) is
never taken for empty when it does not read; what only the monitor reads never fails a task
or a run."""

from __future__ import annotations

import contextlib
import errno
import io
import json
import os
import subprocess
import sys
from pathlib import Path
from types import SimpleNamespace
from typing import Any, cast

import pytest
from pydantic import BaseModel

from contraagent import Pipeline, RunExists, agent_task, import_recording, python_task
from contraagent._internal.backends.omp.rpc import OmpRpcBackend
from contraagent._internal.backends.process import run_process
from contraagent._internal.backends.transcript import Transcript
from contraagent._internal.dispatch.python_task import make_python_task
from contraagent._internal.dispatch.task import Task, TaskResult
from contraagent._internal.errors import ContraagentError
from contraagent._internal.execution.journal import Journal, unfinished_keys
from contraagent._internal.execution.recording import RecordingError
from contraagent._internal.execution.resume_from import EarlierRunError
from contraagent._internal.platform import sharing
from contraagent._internal.runs import emitted, failures, files, layout
from contraagent.backends import Launch
from contraagent.config import Limits, PipelineConfig
from contraagent.engine import CursorStore, Run
from contraagent.testing import StubAgent, writes_example


class Count(BaseModel):
    n: int


class Note(BaseModel):
    note: str


calls: list[str] = []


@python_task(kind="count")
def count(unit: str) -> Count:
    calls.append(unit)
    return Count(n=1)


note = agent_task("note", instructions="Write a note.", output=Note, table={"max_turns": 5, "timeout_s": 60, "retries": 0})


@pytest.fixture(autouse=True)
def no_calls():
    calls.clear()


def three():
    return [count("a"), count("b"), count("c")]


def run(root: Path, flow=three, *, lines: list[str] | None = None, stub: StubAgent | None = None, run_id: str = "r", **kw):
    progress = lines.append if lines is not None else (lambda line: None)
    config = PipelineConfig({}) if stub is not None else None
    return Pipeline(config, runs_dir=root / "runs", cwd=root, stub=stub, progress=progress).run(flow, run_id=run_id, **kw)


def unreadable(monkeypatch, name: str) -> None:
    """Reading a file called `name` fails as a failing disk does (EIO)."""
    real = sharing.open_shared

    def fail(path):
        if Path(path).name == name:
            raise OSError(errno.EIO, "Input/output error", os.fspath(path))
        return real(path)

    monkeypatch.setattr(sharing, "open_shared", fail)


def keys(run_dir: Path) -> list[str]:
    return sorted(row["key"] for row in files.read_rows(run_dir / layout.JOURNAL))


# --- the journal is empty only when it is absent -----------------------------------------


def test_a_resume_that_cannot_read_the_journal_runs_nothing(tmp_path, monkeypatch):
    run_dir = run(tmp_path).run_dir
    before = (run_dir / layout.RUN_INFO).read_bytes()
    calls.clear()
    unreadable(monkeypatch, layout.JOURNAL)
    with pytest.raises(ContraagentError, match=r"cannot read .*journal\.jsonl") as raised:
        run(tmp_path, resume=True)
    assert isinstance(raised.value.__cause__, OSError)
    assert calls == [] and (run_dir / layout.RUN_INFO).read_bytes() == before


def test_a_run_id_whose_journal_cannot_be_read_is_not_started_again(tmp_path, monkeypatch):
    run(tmp_path)
    calls.clear()
    unreadable(monkeypatch, layout.JOURNAL)
    with pytest.raises(ContraagentError, match=r"cannot read .*journal\.jsonl"):
        run(tmp_path)
    assert calls == []


def test_a_journal_read_that_fails_as_the_resume_decides_runs_nothing(tmp_path, monkeypatch):
    run(tmp_path)
    calls.clear()
    last_rows = Journal.last_rows

    def fails_once(self):
        with monkeypatch.context() as m:
            unreadable(m, layout.JOURNAL)
            return last_rows(self)

    monkeypatch.setattr(Journal, "last_rows", fails_once)
    with pytest.raises(ContraagentError, match=r"cannot read .*journal\.jsonl"):
        run(tmp_path, resume=True)
    assert calls == []


@pytest.mark.parametrize("name", [layout.JOURNAL, layout.RUN_INFO])
def test_a_run_is_not_resumed_from_records_that_cannot_be_read(tmp_path, monkeypatch, name):
    run(tmp_path, run_id="first")
    calls.clear()
    unreadable(monkeypatch, name)
    with pytest.raises(EarlierRunError, match="cannot read"):
        run(tmp_path, run_id="second", resume_from="first")
    assert calls == []


def test_an_import_of_a_journal_that_cannot_be_read_says_so(tmp_path, monkeypatch):
    run_dir = run(tmp_path).run_dir
    unreadable(monkeypatch, layout.JOURNAL)
    with pytest.raises(RecordingError, match="cannot read"):
        import_recording(run_dir, tmp_path / "recordings")


def test_a_journal_that_cannot_be_read_at_the_end_leaves_the_run_unfinished(tmp_path, monkeypatch):
    @python_task(kind="last")
    def last(unit: str) -> Count:
        unreadable(monkeypatch, layout.JOURNAL)
        return Count(n=1)

    with pytest.raises(ContraagentError, match=r"cannot read .*journal\.jsonl"):
        run(tmp_path, lambda: last("a"))
    assert "finished_at" not in json.loads((tmp_path / "runs" / "r" / layout.RUN_INFO).read_text())


def test_a_journal_line_that_does_not_read_is_warned_of(tmp_path):
    run_dir = run(tmp_path).run_dir
    journal = run_dir / layout.JOURNAL
    first, second, third = journal.read_bytes().splitlines(keepends=True)
    journal.write_bytes(first + second[:30] + b"\n" + third)
    calls.clear()
    lines: list[str] = []
    assert run(tmp_path, lines=lines, resume=True).ok
    assert len(calls) == 1
    [warning] = [line for line in lines if "does not read" in line]
    assert warning.startswith("[error]") and "journal.jsonl line 2" in warning


def test_a_resume_from_warns_of_a_line_that_does_not_read(tmp_path):
    run_dir = run(tmp_path, run_id="first").run_dir
    with open(run_dir / layout.JOURNAL, "ab") as f:
        f.write(b"{broken\n")
    lines: list[str] = []
    assert run(tmp_path, lines=lines, run_id="second", resume_from="first").ok
    assert any("journal.jsonl line 4 does not read" in line for line in lines)


def test_a_journal_of_only_unreadable_lines_still_holds_a_run(tmp_path):
    run_dir = run(tmp_path).run_dir
    (run_dir / layout.JOURNAL).write_bytes(b"{broken\n{broken\n")
    calls.clear()
    with pytest.raises(RunExists):
        run(tmp_path)
    assert calls == []


def test_a_journal_of_only_a_line_cut_short_still_holds_a_run(tmp_path):
    run_dir = run(tmp_path).run_dir
    (run_dir / layout.JOURNAL).write_bytes(b'{"key": "python:count-a"')
    calls.clear()
    with pytest.raises(RunExists):
        run(tmp_path)
    assert calls == [] and (run_dir / layout.JOURNAL).read_bytes() == b'{"key": "python:count-a"'  # left as it was


# --- a write cut short costs its own line only -------------------------------------------


def test_the_row_after_a_torn_last_line_is_kept(tmp_path):
    run_dir = run(tmp_path).run_dir
    journal = run_dir / layout.JOURNAL
    os.truncate(journal, journal.stat().st_size - 20)
    calls.clear()
    lines: list[str] = []
    assert run(tmp_path, lines=lines, resume=True).ok
    assert len(calls) == 1 and len(keys(run_dir)) == 3
    # The resume ended the line as it opened: a line that does not read.
    assert any("journal.jsonl line 3 does not read" in line for line in lines)
    assert journal.read_bytes().endswith(b"\n")
    calls.clear()
    assert run(tmp_path, resume=True).ok
    assert calls == []


def test_an_append_after_a_line_cut_short_starts_a_line_of_its_own(tmp_path):
    log = tmp_path / "log.jsonl"
    log.write_bytes(b'{"n": 1}\n{"n": ')
    lines, at = files.lines_at(log)  # a reader that keeps its place, as a relay does
    files.append_lines(log, ['{"n": 3}'])
    assert lines == ['{"n": 1}'] and files.lines_at(log, at)[0] == ['{"n": ', '{"n": 3}']
    files.append_lines(log, ['{"n": 4}'])
    assert log.read_bytes() == b'{"n": 1}\n{"n": \n{"n": 3}\n{"n": 4}\n'


@pytest.mark.skipif(sys.platform == "win32", reason="needs a file size limit (RLIMIT_FSIZE)")
def test_the_row_after_a_real_short_write_is_kept(tmp_path):
    # In a process of its own: the limit is the whole process's.
    script = """if True:
        import resource, sys
        from contraagent._internal.runs import files
        log = sys.argv[1]
        files.append_lines(log, ['{"n": 1}'])
        soft, hard = resource.getrlimit(resource.RLIMIT_FSIZE)
        resource.setrlimit(resource.RLIMIT_FSIZE, (14, hard))
        try:
            files.append_lines(log, ['{"n": 2}'])
        except OSError:
            pass
        else:
            sys.exit("the write was not cut short")
        resource.setrlimit(resource.RLIMIT_FSIZE, (soft, hard))
        files.append_lines(log, ['{"n": 3}'])
    """
    log = tmp_path / "log.jsonl"
    subprocess.run([sys.executable, "-c", script, str(log)], check=True)
    assert files.read_rows(log) == [{"n": 1}, {"n": 3}]


def test_a_line_cut_short_is_ended_on_disk_and_a_line_with_its_end_is_left(tmp_path):
    log = tmp_path / "log.jsonl"
    log.write_bytes(b'{"n": 1}\n{"n": 2}')
    assert files.end_line(log) and log.read_bytes() == b'{"n": 1}\n{"n": 2}\n'
    assert files.read_rows(log) == [{"n": 1}, {"n": 2}]  # the row whole but for its newline
    assert not files.end_line(log) and log.read_bytes() == b'{"n": 1}\n{"n": 2}\n'
    (tmp_path / "empty.jsonl").touch()
    (tmp_path / "folder.jsonl").mkdir()
    assert not any(files.end_line(tmp_path / name) for name in ("empty.jsonl", "folder.jsonl", "absent.jsonl"))
    assert not (tmp_path / "absent.jsonl").exists() and (tmp_path / "empty.jsonl").read_bytes() == b""


def test_a_row_whole_but_for_its_newline_is_read_from_the_open_on(tmp_path):
    """A power loss cut the append of `a`'s row just before its newline, and left the marker of
    its attempt. The resume reads that row as it opens: the attempt finished. `a` then runs
    again, another task's row is appended while it runs, and the run's process ends. The next
    resume runs `a` again, for its marker holds the rows the open read, that row among them.
    Read only once the next append ended its line, the row was at the place the marker held,
    and the next resume skipped `a` on it, on an output that the attempt the end cut wrote."""
    run_dir = run(tmp_path, lambda: count("a")).run_dir
    journal = run_dir / layout.JOURNAL
    [row] = files.read_rows(journal)
    journal.write_bytes(journal.read_bytes().removesuffix(b"\n"))  # cut just before the newline
    marker = run_dir / layout.task_entry(layout.INFLIGHT, row["key"])
    marker.parent.mkdir(exist_ok=True)
    marker.write_text(json.dumps({"key": row["key"], "journal_rows": 0}))
    resumed = Run("r", tmp_path / "runs", progress=lambda line: None)
    try:
        assert files.read_rows(journal) == [row] and not marker.exists()  # its row follows its marker
        resumed._mark_started(Task(kind="count", key=row["key"]))  # it runs again
        assert json.loads(marker.read_text())["journal_rows"] == 1
        resumed.record_attempt(TaskResult.cancelled(Task(kind="count", key="python:count-b")))  # another task's row
        assert resumed.journal.count() == len(resumed.journal.rows()) == 2
    finally:
        resumed.close()  # the run's process ends while `a` runs: its marker stays
    calls.clear()
    lines: list[str] = []
    assert run(tmp_path, lambda: count("a"), lines=lines, resume=True).ok and calls == ["a"]
    assert any(line.startswith(f"[start] {row['key']}: runs again") and "did not finish" in line for line in lines)


def test_a_launch_marker_after_a_transcript_cut_short_starts_a_line_of_its_own(tmp_path):
    stream = tmp_path / "s.jsonl"
    stream.write_bytes(b'{"type": "assist')
    launch = Launch(prompt="", cwd=tmp_path, limits=Limits(timeout_s=20), stream_path=stream)
    run_process([sys.executable, "-c", "print('hello')"], dict(os.environ), launch)
    assert json.loads(stream.read_bytes().splitlines()[1])["type"] == "launch"


# --- a record only the monitor reads never fails a task or a run -------------------------


@pytest.mark.parametrize(
    ("name", "folder", "times"),
    [
        (layout.PLAN, False, 3),
        (layout.FLOW_CALLS, False, 2),
        (layout.CONTRACTS, True, 3),
        (layout.DEFINITIONS, True, 1),
    ],
)
def test_a_record_of_the_monitor_that_cannot_be_written_is_counted_and_the_run_goes_on(tmp_path, name, folder, times):
    in_the_way = tmp_path / "runs" / "r" / name
    in_the_way.parent.mkdir(parents=True)
    if folder:
        in_the_way.write_text("a file where the folder goes")
    else:
        in_the_way.mkdir()
    lines: list[str] = []
    report = run(tmp_path, lines=lines)
    assert report.ok and len(calls) == 3
    failures = report.summary["record_failures"]
    assert list(failures) == [name]
    assert times is None or failures[name] == times
    assert any(line.startswith("[error]") and name in line and "not written" in line for line in lines)
    assert "finished_at" in json.loads((report.run_dir / layout.RUN_INFO).read_text())


def test_a_marker_that_cannot_be_removed_is_counted_and_the_run_goes_on(tmp_path, monkeypatch):
    real = Path.unlink

    def stuck(path, missing_ok=False):
        if path.parent.name == layout.INFLIGHT:
            raise OSError(errno.EIO, "Input/output error")
        return real(path, missing_ok=missing_ok)

    monkeypatch.setattr(Path, "unlink", stuck)
    report = run(tmp_path)
    assert report.ok and len(calls) == 3
    assert report.summary["record_failures"] == {layout.INFLIGHT: 3}
    monkeypatch.setattr(Path, "unlink", real)
    calls.clear()
    assert run(tmp_path, resume=True).ok and calls == []  # each marker has its row after it


# --- the marker of a running task is a record a resume reads -----------------------------


def test_a_task_whose_marker_cannot_be_written_does_not_start(tmp_path):
    in_the_way = tmp_path / "runs" / "r" / layout.INFLIGHT
    in_the_way.parent.mkdir(parents=True)
    in_the_way.write_text("a file where the folder goes")
    lines: list[str] = []
    report = run(tmp_path, lines=lines)
    assert not report.ok and calls == []
    journal = Journal(report.run_dir / layout.JOURNAL, report.run_dir / layout.LAUNCHES, run_id="r", run_group="", unit_of=str)
    rows = journal.rows()
    assert {row["stop"] for row in rows} == {"launch_failed"} and len(rows) == 6  # each task, tried twice
    assert all("in-flight marker could not be written" in row["reason"] for row in rows)
    in_the_way.unlink()
    assert run(tmp_path, resume=True).ok and sorted(calls) == ["a", "b", "c"]


def test_an_agent_task_whose_marker_cannot_be_written_is_journaled_unlaunched(tmp_path):
    in_the_way = tmp_path / "runs" / "r" / layout.INFLIGHT
    in_the_way.parent.mkdir(parents=True)
    in_the_way.write_text("a file where the folder goes")
    stub = StubAgent(default=writes_example())
    report = run(tmp_path, lambda: note("a"), stub=stub)
    assert not report.ok and stub.launches == []
    journal = Journal(report.run_dir / layout.JOURNAL, report.run_dir / layout.LAUNCHES, run_id="r", run_group="", unit_of=str)
    assert [row["stop"] for row in journal.rows()] == ["launch_failed", "launch_failed"]


@pytest.mark.parametrize("text", ["", "{", '{"kind": "count"}'])
def test_a_marker_that_does_not_read_runs_its_task_again(tmp_path, text):
    report = run(tmp_path, lambda: count("a"))
    assert report.ok and calls == ["a"]
    journal = Journal(report.run_dir / layout.JOURNAL, report.run_dir / layout.LAUNCHES, run_id="r", run_group="", unit_of=str)
    [row] = journal.rows()
    marker = report.run_dir / layout.task_entry(layout.INFLIGHT, row["key"])
    marker.write_text(text)  # what the disk left of the marker of an attempt after the row
    lines: list[str] = []
    assert run(tmp_path, lambda: count("a"), resume=True, lines=lines).ok and calls == ["a", "a"]
    assert any("did not finish" in line for line in lines)


def cut_after_its_row(run_dir: Path) -> tuple[dict[str, Any], Path]:
    """The run's only row, and the marker of an attempt of its task that started after the row
    and that the run's end cut."""
    [row] = files.read_rows(run_dir / layout.JOURNAL)
    marker = run_dir / layout.task_entry(layout.INFLIGHT, row["key"])
    marker.parent.mkdir(exist_ok=True)
    marker.write_text(json.dumps({"key": row["key"], "journal_rows": 1}))
    return row, marker


def test_a_task_whose_cut_attempt_is_deferred_before_it_starts_runs_again_at_the_next_resume(tmp_path):
    """The resume after the end that cut `a`'s attempt defers `a` before it starts: `a` waits
    for a task that is never queued. Its marker stays, and the resume after that runs `a`
    again, for its output may hold what the cut attempt wrote. The deferral removed the marker,
    and the resume after it skipped `a` on the row of the attempt before the cut one."""
    row, marker = cut_after_its_row(run(tmp_path, lambda: count("a")).run_dir)
    calls.clear()
    report = run(tmp_path, lambda: count.options(after=["never-queued"])("a"), resume=True)
    assert report.results[row["key"]].stop == "deferred" and calls == [] and marker.is_file()
    lines: list[str] = []
    assert run(tmp_path, lambda: count("a"), lines=lines, resume=True).ok and calls == ["a"]
    assert any(line.startswith(f"[start] {row['key']}: runs again") and "did not finish" in line for line in lines)
    assert not marker.exists()


def test_a_deferral_after_a_start_keeps_the_marker_only_of_a_task_whose_attempt_an_earlier_end_cut(tmp_path):
    row, marker = cut_after_its_row(run(tmp_path, lambda: count("a")).run_dir)
    resumed = Run("r", tmp_path / "runs", progress=lambda line: None)
    try:
        cut, other = Task(kind="count", key=row["key"]), Task(kind="count", key="python:count-b")
        for task in (cut, other):  # each starts, and its runner finds no way to launch it
            resumed._mark_started(task)
            resumed._on_event("deferred", task, reason="every route rests")
        kept = json.loads(marker.read_text())
        assert kept["journal_rows"] == 1 and "pid" not in kept  # not shown running: its process goes on
        assert not (resumed.dir / layout.task_entry(layout.INFLIGHT, other.key)).exists()
    finally:
        resumed.close()
    calls.clear()
    assert run(tmp_path, lambda: count("a"), resume=True).ok and calls == ["a"]


def disk_full(self, result, on_launch_error=None, *, followed=False):
    """`Journal.append` on a full disk."""
    raise OSError(errno.ENOSPC, "No space left on device")


def test_a_task_whose_row_could_not_be_written_keeps_its_marker_at_its_end(tmp_path, monkeypatch):
    """The resume after the end that cut `a`'s attempt runs `a` again, and the disk is full when
    its row is written. The task's end leaves its marker, and the resume after that runs `a`
    again, for its output file holds what that attempt wrote. The end removed the marker, and
    the resume after it skipped `a` on the row of the attempt before the cut one."""
    row, marker = cut_after_its_row(run(tmp_path, lambda: count("a")).run_dir)
    calls.clear()
    with monkeypatch.context() as full:
        full.setattr(Journal, "append", disk_full)
        with pytest.raises(ContraagentError, match="1 journal row of run r could not be written"):
            run(tmp_path, lambda: count("a"), resume=True)
    assert calls == ["a"] and marker.is_file()
    kept = json.loads(marker.read_text())
    assert kept["journal_rows"] == 1 and "pid" not in kept  # not shown running: its process goes on
    calls.clear()
    lines: list[str] = []
    assert run(tmp_path, lambda: count("a"), lines=lines, resume=True).ok and calls == ["a"]
    assert any(line.startswith(f"[start] {row['key']}: runs again") and "did not finish" in line for line in lines)
    assert not marker.exists()


def test_a_deferral_keeps_the_marker_of_a_task_whose_row_could_not_be_written(tmp_path, monkeypatch):
    """`a` finished in the first run. The resumed run starts it again; the disk is full when the
    row of that attempt is written, the queue retries it, and its retry is deferred. The marker
    stays, and the resume after that runs `a` again. The deferral removed the marker, and the
    resume after it skipped `a` on the first run's row."""
    run_dir = run(tmp_path, lambda: count("a")).run_dir
    [row] = files.read_rows(run_dir / layout.JOURNAL)
    marker = run_dir / layout.task_entry(layout.INFLIGHT, row["key"])
    resumed = Run("r", tmp_path / "runs", progress=lambda line: None)
    try:
        task = Task(kind="count", key=row["key"])
        resumed._mark_started(task)
        with monkeypatch.context() as full:
            full.setattr(Journal, "append", disk_full)
            resumed.record_attempt(TaskResult.launch_failed(task, "the agent printed nothing"))
        resumed._mark_started(task)  # its retry, which finds no way to launch it
        resumed._on_event("deferred", task, reason="every route rests")
        kept = json.loads(marker.read_text())
        assert kept["journal_rows"] == 1 and "pid" not in kept
    finally:
        resumed.close()
    calls.clear()
    assert run(tmp_path, lambda: count("a"), resume=True).ok and calls == ["a"]


def test_the_open_ends_the_cut_line_of_an_emitted_rows_log(tmp_path):
    """A power loss cut the `ended` row of a task's life of emitted rows just before its
    newline. The run's open ends the line: the life is complete from then on, and a resume that
    skips the task gives the flow the life's count. A line cut inside a row stays no row."""
    run_dir = run(tmp_path, lambda: count("a")).run_dir
    whole, inside = emitted.path_of(run_dir, "survey-a"), emitted.path_of(run_dir, "survey-b")
    for log in (whole, inside):
        emitted.begin(log, "", 0)
        emitted.emit(log, {"n": 0}, max_emitted=None, attempt=0, session="0.a")
        emitted.finish(log)
    whole.write_bytes(whole.read_bytes().removesuffix(b"\n"))
    inside.write_bytes(inside.read_bytes()[:-8])
    assert emitted.count_of(whole, 0) is None  # read by its complete lines only
    Run("r", tmp_path / "runs", progress=lambda line: None).close()
    assert whole.read_bytes().endswith(b"\n") and emitted.count_of(whole, 0) == 1
    assert inside.read_bytes().endswith(b"\n") and emitted.count_of(inside, 0) is None


def test_a_marker_is_on_disk_before_its_task_runs(tmp_path, monkeypatch):
    journal = tmp_path / "runs" / "r" / layout.JOURNAL
    seen = flushes(monkeypatch, tmp_path, journal)
    ran: list[list[str]] = []

    @python_task(kind="look")
    def look(unit: str) -> Count:
        ran.append([name for name, _ in seen])
        return Count(n=1)

    report = run(tmp_path, lambda: look("a"))
    assert report.ok
    journal = Journal(report.run_dir / layout.JOURNAL, report.run_dir / layout.LAUNCHES, run_id="r", run_group="", unit_of=str)
    [row] = journal.rows()
    marker = Path(layout.task_entry(layout.INFLIGHT, row["key"])).name
    [before] = ran
    assert any(name.startswith(f".{marker}.") for name in before)  # the file that then becomes the marker
    assert layout.JOURNAL not in before


def test_a_plan_write_that_fails_while_the_flow_runs_does_not_stop_it(tmp_path, monkeypatch):
    append = files.append_lines
    written = []

    def fills_up(path, lines, **kw):
        if Path(path).name == layout.PLAN:
            written.append(path)
            if len(written) > 1:
                raise OSError(errno.ENOSPC, "No space left on device")
        append(path, lines, **kw)

    monkeypatch.setattr("contraagent._internal.execution.run.append_lines", fills_up)

    async def flow():
        await count("x")
        await count("y")
        return (await count("z")).n

    report = run(tmp_path, flow)
    assert report.ok and report.value == 1 and calls == ["x", "y", "z"]
    assert report.summary["record_failures"] == {layout.PLAN: 2}


def test_a_deferral_that_cannot_be_written_does_not_stop_the_queue(tmp_path):
    run_ = Run("r", tmp_path, lock=False, progress=lambda line: None)
    (run_.dir / layout.DEFERRED).mkdir()
    queue = run_.queue(run_.python_runner(), deadline_s=-1, grace_s=0)
    queue.add(make_python_task("late", lambda: None))
    queue.run()
    assert [task.key for task in queue.deferred] == ["python:late"]
    assert run_._record_failures() == {layout.DEFERRED: 1}


def test_a_service_event_that_cannot_be_written_is_counted(tmp_path):
    @python_task(kind="use", claims=["db"])
    def use(unit: str) -> Count:
        return Count(n=1)

    @contextlib.contextmanager
    def service(name: str):
        yield None

    (tmp_path / "runs" / "r" / layout.SERVICES).mkdir(parents=True)
    pipeline = Pipeline(None, runs_dir=tmp_path / "runs", cwd=tmp_path, services={"db": service}, progress=lambda line: None)
    report = pipeline.run(lambda: use("a"), run_id="r")
    assert report.ok and report.summary["record_failures"][layout.SERVICES] >= 1


def test_a_transcript_that_cannot_be_opened_does_not_fail_the_task(tmp_path):
    (tmp_path / "runs" / "r" / layout.stream("note-a")).mkdir(parents=True)
    stub = StubAgent(default=writes_example())
    lines: list[str] = []
    report = run(tmp_path, lambda: note("a"), stub=stub, lines=lines)
    assert report.ok and [launch.key for launch in stub.launches] == ["note-a"]
    assert report.summary["record_failures"][layout.STREAMS] >= 1
    assert any("note-a.stream.jsonl not written" in line for line in lines)


def test_an_agent_runs_to_its_end_when_its_transcript_cannot_be_opened(tmp_path):
    (tmp_path / "s.jsonl").mkdir()
    launch = Launch(prompt="", cwd=tmp_path, limits=Limits(timeout_s=20), stream_path=tmp_path / "s.jsonl")
    out, _, code, killed = run_process([sys.executable, "-c", "print('finished')"], dict(os.environ), launch)
    assert (out.split(), code, killed) == ([b"finished"], 0, None)


@pytest.mark.skipif(sys.platform != "linux", reason="needs /dev/full")
def test_an_agent_runs_to_its_end_when_its_transcript_s_disk_is_full(tmp_path):
    done = tmp_path / "done"
    code = f"import time; print('one', flush=True); time.sleep(0.3); open({str(done)!r}, 'w').close(); print('two')"
    launch = Launch(prompt="", cwd=tmp_path, limits=Limits(timeout_s=20), stream_path=Path("/dev/full"))
    out, _, exit_code, killed = run_process([sys.executable, "-c", code], dict(os.environ), launch)
    assert (out, exit_code, killed) == (b"one\ntwo\n", 0, None) and done.exists()


def test_a_transcript_write_that_fails_ends_that_launch_s_part_with_no_gap(tmp_path, monkeypatch):
    write_all, writes = files.write_all, []

    def second_fails(fd, data):
        writes.append(data)
        if len(writes) == 2:
            raise OSError(errno.ENOSPC, "No space left on device")
        write_all(fd, data)

    monkeypatch.setattr(files, "write_all", second_fails)
    said: list[tuple[str, str]] = []
    stream = tmp_path / "s.jsonl"
    with failures.reported_to(lambda name, error, about, path: said.append((name, about))):
        transcript = Transcript(Launch(prompt="", label="note-a", cwd=tmp_path, stream_path=stream))
        for line in (b"one\n", b"two\n", b"three\n"):
            transcript.write(line)
        transcript.close()
    assert stream.read_bytes() == b"one\n" and said == [(layout.STREAMS, "note-a")]


def test_a_transcript_close_that_fails_does_not_raise(tmp_path, monkeypatch):
    said: list[str] = []
    with failures.reported_to(lambda name, error, about, path: said.append(name)):
        transcript = Transcript(Launch(prompt="", cwd=tmp_path, stream_path=tmp_path / "s.jsonl"))
        transcript.write(b"one\n")
        close = os.close

        def failing(fd):
            close(fd)
            raise OSError(errno.EIO, "Input/output error")

        with monkeypatch.context() as m:
            m.setattr(os, "close", failing)
            transcript.close()
    assert said == [layout.STREAMS]


def test_omp_rpc_reports_its_transcript_to_the_run_of_the_launch_s_thread(tmp_path):
    (tmp_path / "s.jsonl").mkdir()
    launch = Launch(prompt="", label="note-a", cwd=tmp_path, stream_path=tmp_path / "s.jsonl")
    proc = cast("Any", SimpleNamespace(stdout=io.StringIO("one\ntwo\n"), stderr=io.StringIO("")))
    said: list[tuple[str, str]] = []
    with failures.reported_to(lambda name, error, about, path: said.append((name, about))):
        frames, drain = OmpRpcBackend()._start_readers(proc, launch, [])
        got = [frames.get(timeout=10) for _ in range(3)]
    drain.join(10)
    assert got == [("line", "one\n"), ("line", "two\n"), ("eof", "")]
    assert said == [(layout.STREAMS, "note-a")]  # once for the launch, from the reader's thread


def test_a_replay_whose_transcript_cannot_be_written_plays_on(tmp_path):
    recordings = tmp_path / "recordings"
    stub = StubAgent(default=writes_example())
    recorded = Pipeline(
        PipelineConfig({}), runs_dir=tmp_path / "runs", cwd=tmp_path, stub=stub, record=recordings, progress=lambda line: None
    )
    assert recorded.run(lambda: note("a"), run_id="first").ok
    (tmp_path / "runs" / "second" / layout.stream("note-a")).mkdir(parents=True)
    replayed = Pipeline(PipelineConfig({}), runs_dir=tmp_path / "runs", cwd=tmp_path, replay=recordings, progress=lambda line: None)
    report = replayed.run(lambda: note("a"), run_id="second")
    assert report.ok and report.summary["record_failures"] == {layout.STREAMS: 1}


# --- documents a resume rests on ---------------------------------------------------------


@pytest.mark.parametrize("text", ["", "{torn", "[]"])
def test_a_run_info_that_does_not_read_is_not_made_again(tmp_path, text):
    info = run(tmp_path).run_dir / layout.RUN_INFO
    info.write_text(text)
    calls.clear()
    for _ in range(2):  # the second time, too: the first let go of the run's lock
        with pytest.raises(ContraagentError, match=r"run\.json does not read"):
            run(tmp_path, resume=True)
    assert calls == [] and info.read_text() == text


def test_a_run_info_that_cannot_be_read_is_not_made_again(tmp_path, monkeypatch):
    info = run(tmp_path).run_dir / layout.RUN_INFO
    before = info.read_bytes()
    calls.clear()
    unreadable(monkeypatch, layout.RUN_INFO)
    with pytest.raises(ContraagentError, match=r"cannot read .*run\.json"):
        run(tmp_path, resume=True)
    assert calls == [] and info.read_bytes() == before


@pytest.mark.parametrize("text", ["", "\n", "{torn"])
def test_a_cursor_that_does_not_read_is_not_started_again(tmp_path, text):
    path = tmp_path / layout.CURSOR
    path.write_text(text)
    with pytest.raises(ValueError):
        CursorStore(path, "r").advance_stage("three")
    assert path.read_text() == text


def test_a_cursor_that_cannot_be_read_is_not_started_again(tmp_path, monkeypatch):
    cursor = CursorStore(tmp_path / layout.CURSOR, "r")
    cursor.advance_stage("one")
    before = cursor.path.read_bytes()
    unreadable(monkeypatch, layout.CURSOR)
    with pytest.raises(OSError):
        cursor.advance_stage("two")
    assert cursor.path.read_bytes() == before


# --- what is on disk when the power fails ------------------------------------------------


def flushes(monkeypatch, root: Path, journal: Path) -> list[tuple[str, int]]:
    """Each flush to disk, as it happens: the name the file has then under `root` (an inode
    number is used again once its file is gone), and the journal's size then."""
    seen: list[tuple[str, int]] = []

    def watched(real):
        def flush(fd):
            flushed = os.fstat(fd)
            for folder, _, names in os.walk(root):
                for path in (Path(folder, name) for name in names):
                    with contextlib.suppress(OSError):
                        if os.path.samestat(flushed, path.stat()):
                            seen.append((path.name, journal.stat().st_size if journal.exists() else 0))
            return real(fd)

        return flush

    for name in ("fsync", "fdatasync"):
        if hasattr(os, name):
            monkeypatch.setattr(os, name, watched(getattr(os, name)))
    return seen


def test_an_output_is_on_disk_before_the_row_that_says_it_is_ok(tmp_path, monkeypatch):
    journal = tmp_path / "runs" / "r" / layout.JOURNAL
    seen = flushes(monkeypatch, tmp_path, journal)
    report = run(tmp_path, lambda: count("a"))
    [output] = [p for p in (report.run_dir / layout.OUT).rglob("*.json") if p.is_file()]
    names = [name for name, _ in seen]
    assert (output.name, 0) in seen
    assert names.index(output.name) < names.index(layout.JOURNAL)
    assert any(name.startswith(".run.json.") for name in names)  # the file that then replaces it


def test_an_agent_s_output_is_on_disk_before_its_row(tmp_path, monkeypatch):
    journal = tmp_path / "runs" / "r" / layout.JOURNAL
    seen = flushes(monkeypatch, tmp_path, journal)
    report = run(tmp_path, lambda: note("a"), stub=StubAgent(default=writes_example()))
    [output] = [p for p in (report.run_dir / layout.OUT).rglob("*.json") if p.is_file()]
    assert (output.name, 0) in seen


def test_a_copied_output_is_on_disk_before_the_row_that_takes_it_over(tmp_path, monkeypatch):
    run(tmp_path, lambda: count("a"), run_id="first")
    journal = tmp_path / "runs" / "second" / layout.JOURNAL
    seen = flushes(monkeypatch, tmp_path, journal)
    report = run(tmp_path, lambda: count("a"), run_id="second", resume_from="first")
    [output] = [p for p in (report.run_dir / layout.OUT).rglob("*.json") if p.is_file()]
    assert calls == ["a"] and (output.name, 0) in seen


def test_a_cursor_is_on_disk_before_it_replaces_the_one_before(tmp_path, monkeypatch):
    seen = flushes(monkeypatch, tmp_path, tmp_path / "none")
    cursor = CursorStore(tmp_path / layout.CURSOR, "r")
    cursor.advance_stage("one")
    assert any(name.startswith(".cursor.json.") for name, _ in seen)


@pytest.mark.parametrize("code", sorted({errno.EINVAL, errno.ENOTSUP, errno.EOPNOTSUPP, errno.ENOSYS}))
def test_a_file_system_that_cannot_flush_does_not_fail_the_run(tmp_path, monkeypatch, code):
    def cannot(fd):
        raise OSError(code, os.strerror(code))

    for name in ("fsync", "fdatasync"):
        monkeypatch.setattr(os, name, cannot, raising=False)
    report = run(tmp_path)
    assert report.ok and "record_failures" not in report.summary


def test_a_flush_that_fails_is_a_journal_row_not_written(tmp_path, monkeypatch):
    journal = tmp_path / "runs" / "r" / layout.JOURNAL

    def failing(real):
        def flush(fd):
            if journal.exists() and os.path.samestat(os.fstat(fd), journal.stat()):
                raise OSError(errno.EIO, "Input/output error")
            return real(fd)

        return flush

    for name in ("fsync", "fdatasync"):
        if hasattr(os, name):
            monkeypatch.setattr(os, name, failing(getattr(os, name)))
    with pytest.raises(ContraagentError, match="journal row"):
        run(tmp_path, lambda: count("a"))


def test_a_fresh_attempt_s_marker_names_the_rows_of_the_attempts_before_it(tmp_path):
    """The marker of a task whose fresh attempt follows a failed one names the failed attempt's
    row (`followed`), which a resume passes over: after the run's end cut the fresh attempt, the
    resume tells it cut, as it tells a first attempt cut."""
    seen: list[tuple[int, list[str], bool]] = []

    @python_task(kind="fetch", retries=1, retry_on=(ConnectionError,))
    def fetch(unit: str) -> Count:
        run_dir = tmp_path / "runs" / "r"
        marker = json.loads((run_dir / layout.task_entry(layout.INFLIGHT, "python:fetch-a")).read_text(encoding="utf-8"))
        rows = files.read_rows(run_dir / layout.JOURNAL)
        seen.append((marker["journal_rows"], marker.get("followed", []), "python:fetch-a" in unfinished_keys(run_dir, rows)))
        if len(seen) == 1:
            raise ConnectionError("the connection dropped")
        return Count(n=1)

    report = run(tmp_path, lambda: fetch("a"))
    assert report.ok
    first = files.read_rows(report.run_dir / layout.JOURNAL)[0]
    assert seen == [(0, [], True), (0, [first["attempt_id"]], True)]
