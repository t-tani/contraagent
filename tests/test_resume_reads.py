"""What a resume reads of a task's last journal row beside its fingerprint: the life of its
emitted rows that the attempt belongs to (`emitted_life`), whose count a resume gives the flow
of a task it skips; and what it does not read: whether flow code sent the task notices while it
ran (`notified`), which the row records for the monitor.
`tests/lean/resume_scenarios.py` compares `resume_skip` with the Lean specification on
scenarios; these tests cover what the run records of an attempt (`record_attempt`) and the
files a resume reads."""

from __future__ import annotations

from pathlib import Path

from pydantic import BaseModel

from contraagent import Pipeline, python_task
from contraagent._internal.dispatch.python_task import make_python_task
from contraagent._internal.dispatch.task import Task, TaskResult
from contraagent._internal.execution import run as runs
from contraagent._internal.execution.run import Run
from contraagent._internal.runs import emitted, files, layout, notices


class Count(BaseModel):
    n: int


def rows(run_dir: Path) -> dict[str, dict]:
    return {row["key"]: row for row in files.read_rows(run_dir / layout.JOURNAL)}


def test_a_resume_skips_a_finished_task_whoever_sent_it_notices(tmp_path):
    run_dir = tmp_path / "runs" / "r"
    calls: list[str] = []

    @python_task(kind="told")
    def told(unit: str) -> Count:
        calls.append(unit)
        sender = "flow" if unit == "a" else "person"  # as `Pending.notify` and `contraagent notice send` send
        notices.send(notices.path_of(run_dir, f"python:told-{unit}"), "leave out the drafts", sender=sender)
        return Count(n=1)

    def flow():
        return [told("a"), told("b")]

    pipeline = Pipeline(None, runs_dir=tmp_path / "runs", cwd=tmp_path, progress=lambda line: None)
    assert pipeline.run(flow, run_id="r").ok and sorted(calls) == ["a", "b"]
    calls.clear()
    lines: list[str] = []
    pipeline = Pipeline(None, runs_dir=tmp_path / "runs", cwd=tmp_path, progress=lines.append)
    assert pipeline.run(flow, run_id="r", resume=True).ok and calls == []
    assert not any("runs again" in line for line in lines)
    first = [row for row in files.read_rows(run_dir / layout.JOURNAL) if row["key"] == "python:told-a"][0]
    assert first["notified"] is True and rows(run_dir)["python:told-b"]["notified"] is False
    assert len(files.read_rows(run_dir / layout.JOURNAL)) == 2  # the resume ran nothing


KEY = "python:survey"


def survey_ran(runs_dir: Path, *, ended: bool) -> Path:
    """A run whose task emitted two rows into the life of its emitted rows that the run began
    as the task's first attempt started. The run ended that life as the task ended; or a
    power loss cut the run between the task's journal row and that end (`ended=False`), so
    the log holds no `ended` row."""
    first = Run("r", runs_dir, progress=lambda line: None)
    try:
        first.journal.emits = lambda task: True  # its kind declares emitted rows (`agent_task(emits=)`)
        log = emitted.path_of(first.dir, KEY)

        def survey() -> None:
            for n in range(2):
                emitted.emit(log, {"n": n}, max_emitted=None, attempt=0, session="0.a")

        queue = first.queue(first.python_runner())
        queue.add(make_python_task("survey", survey))
        queue.run()
    finally:
        first.close()
    *before, last = log.read_text(encoding="utf-8").splitlines(keepends=True)
    assert '"ended": true' in last and emitted.count_of(log, 0) == 2  # the run ended the life it began
    if not ended:
        log.write_text("".join(before), encoding="utf-8")
    return log


def test_a_resume_skips_a_task_whose_emitted_rows_ended(tmp_path):
    log = survey_ran(tmp_path / "runs", ended=True)
    ran: list[int] = []
    resumed = Run("r", tmp_path / "runs", progress=lambda line: None)
    try:
        queue = resumed.queue(resumed.python_runner(), resume=True)
        queue.add(make_python_task("survey", lambda: ran.append(1)))
        queue.run()
    finally:
        resumed.close()
    assert ran == [] and emitted.count_of(log, 0) == 2
    assert rows(tmp_path / "runs" / "r")[KEY]["emitted_life"] == 0


def test_a_resume_runs_again_a_task_whose_emitted_rows_have_no_end(tmp_path):
    """The count of the rows the task emitted is not known: the flow, given the task's result,
    would not know which of its rows it was given."""
    survey_ran(tmp_path / "runs", ended=False)
    ran: list[int] = []
    lines: list[str] = []
    resumed = Run("r", tmp_path / "runs", progress=lines.append)
    try:
        queue = resumed.queue(resumed.python_runner(), resume=True)
        queue.add(make_python_task("survey", lambda: ran.append(1)))
        queue.run()
    finally:
        resumed.close()
    assert ran == [1]
    assert f"[start] {KEY}: runs again, the rows it emitted have no end: their count is not known" in lines


def test_the_row_of_an_attempt_names_the_current_life_of_its_notices_and_the_life_of_rows_the_run_began(tmp_path):
    run_ = Run("r", tmp_path / "runs", lock=False, progress=lambda line: None)
    run_.journal.emits = lambda task: task.key in {"a", "c"}

    def row(key: str) -> dict:
        run_.record_attempt(TaskResult.cancelled(Task(kind="k", key=key)))
        return [r for r in run_.rows() if r["key"] == key][-1]

    told = notices.path_of(run_.dir, "a")
    notices.send(told, "a person's", sender="person")
    assert row("a")["notified"] is False  # a person's notice does not count
    notices.send(told, "flow code's", sender="flow")
    assert row("a")["notified"] is True
    notices.close(told)
    notices.reopen(told)  # a new life, which flow code sent nothing
    assert row("a")["notified"] is False
    notices.send(notices.path_of(run_.dir, "b"), "flow code's", sender="flow", max_notices=0)  # refused
    assert row("b")["notified"] is False

    life = emitted.path_of(run_.dir, "a")
    assert row("a")["emitted_life"] is None  # no life began
    emitted.begin(life)  # lives an earlier invocation began, the last one cut
    emitted.finish(life)
    emitted.begin(life)
    assert row("a")["emitted_life"] is None  # this invocation began none: the log's current life is not its own
    run_._begin_life(Task(kind="k", key="a"))
    assert row("a")["emitted_life"] == 2  # the life this invocation began
    run_._begin_life(Task(kind="k", key="b"))
    assert row("b")["emitted_life"] is None  # its kind emits no rows: no life begins
    assert not emitted.path_of(run_.dir, "b").exists()
    assert row("c")["emitted_life"] is None and row("d")["emitted_life"] is None


def test_a_task_whose_life_of_emitted_rows_cannot_begin_does_not_start(tmp_path):
    """As a task whose running marker cannot be written: its rows would have no life to go to,
    and its journal row none to name."""
    lines: list[str] = []
    run_ = Run("r", tmp_path / "runs", progress=lines.append)
    ran: list[int] = []
    try:
        run_.journal.emits = lambda task: True
        (run_.dir / layout.EMITTED).write_text("a file where the folder of the logs goes", encoding="utf-8")
        queue = run_.queue(run_.python_runner(), retry_wait_s=0)
        queue.add(make_python_task("survey", lambda: ran.append(1)))
        summary = queue.run()
    finally:
        run_.close()
    assert ran == [] and summary["by_stop"] == {"launch_failed": 1}
    [*_, row] = [r for r in files.read_rows(run_.dir / layout.JOURNAL) if r["key"] == KEY]
    assert row["stop"] == "launch_failed" and row["reason"].startswith("the life of its emitted rows could not begin")
    assert row["reason"].endswith("; it did not start") and row["emitted_life"] is None
    assert any(line.startswith(f"[error] {(run_.dir / layout.emitted(KEY)).as_posix()} not written for {KEY}") for line in lines)
    assert not (run_.dir / layout.task_entry(layout.INFLIGHT, KEY)).exists()  # it never started


def test_a_skipped_task_gives_the_flow_the_count_of_the_life_its_row_names(tmp_path):
    log = emitted.path_of(tmp_path, "survey-a")
    emitted.begin(log)
    for n in range(3):
        emitted.emit(log, {"n": n}, max_emitted=None, attempt=0, session="0.a")
    emitted.finish(log)
    emitted.begin(log)  # a later life, cut
    emitted.emit(log, {"n": 0}, max_emitted=None, attempt=0, session="1.a")
    counts = runs.emitted_counts(tmp_path)
    assert (counts("survey-a", 0), counts("survey-a", 1), counts("survey-a", 2), counts("note-a", 0)) == (3, None, None, None)
    last = {"survey-a": {"key": "survey-a", "emitted_life": 0}, "note-a": {"key": "note-a"}}
    assert runs.skipped_emitted(last, "survey-a", counts) == 3
    assert runs.skipped_emitted(last, "note-a", counts) == 0  # its row names no life
    assert runs.skipped_emitted(last, "survey-a", None) == 0  # no log: the resume does not skip it
