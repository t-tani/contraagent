"""What the run records for the monitor's overview beside a task's result: the line of a Python
task's function an exception passed through (journal `raised`), its kind's own cap of tasks
running at once (plan `max_concurrent`), and when the queue deferred a task (`deferred_at`)."""

import json
from pathlib import Path

from pydantic import BaseModel

from contraagent import Pipeline, agent_task, python_task
from contraagent.config import PipelineConfig
from contraagent.monitor import Monitor
from contraagent.testing import StubAgent


class Note(BaseModel):
    text: str


class Unreadable(Exception):
    """An exception class of this module, not a builtin."""


def rows(run_dir: Path, name: str) -> list[dict]:
    return [json.loads(line) for line in (run_dir / name).read_text().splitlines()]


def parse(unit: str) -> Note:
    raise ValueError(f"{unit} is malformed")


@python_task
def prepare(unit: str) -> Note:
    text = unit.upper()
    return parse(text)  # the line the row names: the call of the helper that raised


@python_task
def read(unit: str) -> Note:
    raise Unreadable(unit)


def line_of(text: str) -> int:
    """The number of the line of this file that holds `text`."""
    return 1 + next(i for i, line in enumerate(Path(__file__).read_text().splitlines()) if text in line and "line_of" not in line)


def test_a_python_task_that_raised_records_its_function_s_line_and_the_exception(tmp_path):
    report = Pipeline(None, runs_dir=tmp_path / "runs", cwd=tmp_path, progress=lambda line: None).run(lambda: [prepare("z"), read("w")])
    by_key = {r["key"]: r for r in rows(report.run_dir, "journal.jsonl")}
    here = Path(__file__).resolve().relative_to(Path.cwd().resolve()).as_posix()
    # The line of the task's own function, not the helper's `raise`: the one its source shows.
    assert by_key["python:prepare-z"]["raised"] == {
        "type": "ValueError",
        "message": "Z is malformed",
        "file": here,
        "line": line_of("return parse(text)"),
    }
    assert by_key["python:read-w"]["raised"] == {
        "type": f"{__name__}.Unreadable",
        "message": "w",
        "file": here,
        "line": line_of("raise Unreadable(unit)"),
    }
    assert report.results["python:prepare-z"].raised is not None
    # The kind's definition names the same file, and its source holds the line.
    definition = json.loads((report.run_dir / "definitions" / "prepare.json").read_text())
    assert definition["file"] == here
    assert (
        definition["line"]
        <= by_key["python:prepare-z"]["raised"]["line"]
        < definition["line"] + len(definition["files"][0]["text"].splitlines())
    )
    # The monitor serves it with the row.
    journal, _ = Monitor(tmp_path / "runs").journal(report.run_dir.name)
    assert next(r for r in journal if r["key"] == "python:prepare-z")["raised"]["line"] == line_of("return parse(text)")


def test_an_attempt_that_did_not_raise_records_none(tmp_path):
    @python_task
    def fine(unit: str) -> Note:
        return Note(text=unit)

    report = Pipeline(None, runs_dir=tmp_path / "runs", cwd=tmp_path, progress=lambda line: None).run(lambda: fine("a"))
    [row] = rows(report.run_dir, "journal.jsonl")
    assert row["stop"] == "completed" and row["raised"] is None


def test_the_plan_records_a_kind_s_own_cap_and_only_that(tmp_path):
    @python_task
    def crunch(unit: str) -> Note:
        return Note(text=unit)

    summarize = agent_task("summarize", instructions="Summarize.", output=Note, table={"max_turns": 3, "timeout_s": 60})
    review = agent_task("review", instructions="Review.", output=Note, table={"max_turns": 3, "timeout_s": 60})
    config = PipelineConfig({"tasks": {"summarize": {"max_concurrent": 2}}})
    agent = StubAgent({"summarize": lambda launch: {"text": launch.unit}, "review": lambda launch: {"text": launch.unit}})
    report = Pipeline(config, runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path, progress=lambda line: None).run(
        lambda: [crunch("a"), summarize("a"), review("a")]
    )
    assert report.ok, report.failed
    caps = {r["kind"]: r.get("max_concurrent", "absent") for r in rows(report.run_dir, "plan.jsonl")}
    assert caps == {"crunch": "absent", "summarize": 2, "review": "absent"}
    plan = Monitor(tmp_path / "runs").plan(report.run_dir.name)
    assert {n["kind"]: n.get("max_concurrent") for n in plan["nodes"]} == {"crunch": None, "summarize": 2, "review": None}
