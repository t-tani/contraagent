"""What a resume reads of a task's last journal row beside its fingerprint: the task's life that
the attempt belongs to (`life`), the task in one invocation of the run as its notices log numbers
it, whose rows and questions a resume gives the flow of a task it skips; and what it does not
read: whether flow code sent the task notices while it ran (`notified`), which the row records
for the monitor.
`tests/lean/resume_scenarios.py` compares `resume_skip` with the Lean specification on
scenarios; these tests cover what the run records of an attempt (`record_attempt`) and the
files a resume reads."""

from __future__ import annotations

from pathlib import Path

import pytest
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
    assert rows(tmp_path / "runs" / "r")[KEY]["life"] == 0


def test_a_resume_runs_again_a_task_whose_emitted_rows_have_no_end(tmp_path):
    """The count of the rows the task emitted is not known: the flow, given the task's result,
    would not know which of its rows it was given. Only a task whose kind emits rows or asks
    questions reads its emitted rows log: of any other kind, the life its row names is never cut."""
    survey_ran(tmp_path / "runs", ended=False)
    ran: list[int] = []
    lines: list[str] = []
    resumed = Run("r", tmp_path / "runs", progress=lines.append)
    try:
        resumed.journal.emits = lambda task: True
        queue = resumed.queue(resumed.python_runner(), resume=True)
        queue.add(make_python_task("survey", lambda: ran.append(1)))
        queue.run()
    finally:
        resumed.close()
    assert ran == [1]
    assert f"[start] {KEY}: runs again, the rows it emitted have no end: their count is not known" in lines


def test_a_resume_skips_a_task_whose_kind_emits_nothing_whatever_its_emitted_rows_log_holds(tmp_path):
    survey_ran(tmp_path / "runs", ended=False)
    ran: list[int] = []
    lines: list[str] = []
    resumed = Run("r", tmp_path / "runs", progress=lines.append)
    try:
        resumed.journal.emits = lambda task: False
        queue = resumed.queue(resumed.python_runner(), resume=True)
        queue.add(make_python_task("survey", lambda: ran.append(1)))
        queue.run()
    finally:
        resumed.close()
    assert ran == [] and not any("runs again" in line for line in lines)


def test_the_row_of_an_attempt_names_the_task_s_life_which_its_emitted_rows_begin(tmp_path):
    """A task has one life in one invocation of the run: the journal row names the life its
    notices log holds, and the run begins the emitted rows log of a kind that emits rows in that
    same life, whatever lives the log began before."""
    run_ = Run("r", tmp_path / "runs", lock=False, progress=lambda line: None)
    run_.journal.emits = lambda task: task.key in {"a", "c"}

    def row(key: str) -> dict:
        run_.record_attempt(TaskResult.cancelled(Task(kind="k", key=key)))
        return [r for r in run_.rows() if r["key"] == key][-1]

    told = notices.path_of(run_.dir, "a")
    notices.send(told, "a person's", sender="person")
    assert row("a")["notified"] is False  # a person's notice does not count
    notices.send(told, "flow code's", sender="flow")
    assert row("a")["notified"] is True and row("a")["life"] == 0
    notices.close(told)
    notices.reopen(told)  # a new life, which flow code sent nothing
    assert row("a")["notified"] is False and row("a")["life"] == 1
    notices.send(notices.path_of(run_.dir, "b"), "flow code's", sender="flow", max_notices=0)  # refused
    assert row("b")["notified"] is False and row("b")["life"] == 0

    log = emitted.path_of(run_.dir, "a")
    emitted.begin(log, "", 0)  # the life an earlier invocation began and ended
    emitted.finish(log)
    run_._begin_life(Task(kind="k", key="a"))
    assert emitted.EmittedLog(log).current_life() == 1 and row("a")["life"] == 1  # the life its notices log holds
    run_._begin_life(Task(kind="k", key="a"))  # a begin of the current life writes nothing
    assert sum(1 for r in files.read_rows(log) if r.get("began")) == 2
    run_._begin_life(Task(kind="k", key="b"))
    assert not emitted.path_of(run_.dir, "b").exists()  # its kind emits no rows: no life begins there
    assert row("c")["life"] == 0 and row("d")["life"] == 0  # no notices log: the first life


def test_a_life_below_the_current_one_does_not_begin(tmp_path):
    log = emitted.path_of(tmp_path, "survey-a")
    assert emitted.begin(log, "", 2) == 2  # numbers may skip: the run queued the task in lives 0 and 1 and never started it
    with pytest.raises(ValueError, match="life 1 cannot begin: life 2 began before"):
        emitted.begin(log, "", 1)
    with pytest.raises(ValueError, match="life 1 cannot begin"):
        emitted.carry(log, "", 1, max_emitted=None)
    assert [r["life"] for r in files.read_rows(log)] == [2]


def test_a_task_whose_life_of_emitted_rows_cannot_begin_does_not_start(tmp_path):
    """As a task whose running marker cannot be written: its rows would have no life to go to.
    Its journal row names its life all the same: the life its notices log holds, which its
    emitted rows log did not begin."""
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
    assert row["reason"].endswith("; it did not start") and row["life"] == 0
    assert any(line.startswith(f"[error] {(run_.dir / layout.emitted(KEY)).as_posix()} not written for {KEY}") for line in lines)
    assert not (run_.dir / layout.task_entry(layout.INFLIGHT, KEY)).exists()  # it never started


def test_a_skipped_task_gives_the_flow_the_count_of_the_life_its_row_names(tmp_path):
    log = emitted.path_of(tmp_path, "survey-a")
    emitted.begin(log, "", 0)
    for n in range(3):
        emitted.emit(log, {"n": n}, max_emitted=None, attempt=0, session="0.a")
    emitted.finish(log)
    emitted.begin(log, "", 1)  # a later life, cut
    emitted.emit(log, {"n": 0}, max_emitted=None, attempt=0, session="1.a")
    counts = runs.emitted_counts(tmp_path)
    assert (counts("survey-a", 0), counts("survey-a", 1), counts("survey-a", 2), counts("note-a", 0)) == (3, None, None, None)
    last = {"survey-a": {"key": "survey-a", "life": 0}, "note-a": {"key": "note-a"}}
    assert runs.skipped_emitted(last, "survey-a", counts) == 3
    assert runs.skipped_emitted(last, "note-a", counts) == 0  # its row names no life
    assert runs.skipped_emitted(last, "survey-a", None) == 0  # no log: the resume does not skip it


def test_a_skipped_task_gives_the_flow_its_questions_where_they_came_among_its_rows(tmp_path):
    """Of each question of the life the row names, how many of its rows came before it: the flow
    reads the rows and questions of a skipped task in the order the task sent them."""
    log = emitted.path_of(tmp_path, "survey-a")
    emitted.begin(log, "", 0)
    emitted.ask(log, {"q": "first"}, max_emitted=None, attempt=0, session="0.a")
    emitted.emit(log, {"n": 0}, max_emitted=None, attempt=0, session="0.a")
    emitted.emit(log, {"n": 1}, max_emitted=None, attempt=0, session="0.a")
    emitted.ask(log, {"q": "second"}, max_emitted=None, attempt=0, session="0.a")
    emitted.finish(log)
    emitted.begin(log, "", 3)  # a later life, cut
    emitted.emit(log, {"n": 0}, max_emitted=None, attempt=0, session="3.a")
    emitted.ask(log, {"q": "third"}, max_emitted=None, attempt=0, session="3.a")
    after = runs.asks_after(tmp_path)
    assert (after("survey-a", 0), after("survey-a", 3), after("note-a", 0)) == ([0, 2], None, None)
    assert [q.after for q in emitted.told_asks(log)] == [1]  # the cut life's question came after its row
    last = {"survey-a": {"key": "survey-a", "life": 0}, "note-a": {"key": "note-a"}}
    assert runs.skipped_asks(last, "survey-a", after) == [0, 2]
    assert runs.skipped_asks(last, "note-a", after) == []  # its row names no life
    assert runs.skipped_asks({"survey-a": {"key": "survey-a", "life": 3}}, "survey-a", after) == []  # a cut life gives none
