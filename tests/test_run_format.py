"""The format of a run directory (`run.json` `format`): what a run writes, what a resume
refuses, and the run directories of every format the monitor reads."""

from __future__ import annotations

import json
import shutil
from datetime import date
from pathlib import Path

import pytest
from pydantic import TypeAdapter

from contraagent import RunFormatError
from contraagent._internal.monitor import api
from contraagent._internal.monitor.views import VIEWS, serialize
from contraagent._internal.runs import layout
from contraagent.engine import Run
from contraagent.monitor import Monitor, Period

FIXTURES = Path(__file__).parent / "fixtures" / "runs"

#: A run directory of each format this release reads, by format.
FORMAT_FIXTURES = {1: FIXTURES / "v1" / "review", 2: FIXTURES / "v2" / "review"}


def test_every_format_read_has_a_fixture():
    assert set(FORMAT_FIXTURES) == set(layout.FORMATS)
    assert layout.FORMAT == max(layout.FORMATS)
    for fmt, run_dir in FORMAT_FIXTURES.items():
        assert json.loads((run_dir / layout.RUN_INFO).read_text())["format"] == fmt


def _runs(tmp_path: Path, fmt: int) -> Path:
    runs = tmp_path / "runs"
    shutil.copytree(FORMAT_FIXTURES[fmt], runs / "review")
    return runs


@pytest.mark.parametrize("fmt", sorted(FORMAT_FIXTURES))
def test_the_monitor_reads_a_run_of_each_format(tmp_path, fmt):
    mon = Monitor(_runs(tmp_path, fmt))
    (summary,) = TypeAdapter(list[api.RunSummary]).validate_python(mon.runs())
    assert summary.run == "review" and summary.host_id == "host-1" and not summary.running and summary.stub
    for view in VIEWS.values():
        serialize(view.model, view.read(mon, "review"))
    plan = mon.plan("review")
    states = {n["key"]: n["state"] for n in plan["nodes"]}
    assert states["review-alpha"] == "done" and states["review-gamma"] == "failed"
    # Format 2 has a cancels log, of each cause; format 1 has none.
    cancelled = {n["key"]: (n["cancelled"], n["cancelled_cause"]) for n in plan["nodes"] if n["state"] == "cancelled"}
    if fmt == 2:
        assert cancelled == {"python:fetch-delta": ("three units are enough", "flow"), "review-gamma-again": ("unawaited", "redone")}
    else:
        assert cancelled == {}
    assert len(mon.journal("review")[0]) == {1: 7, 2: 11}[fmt]
    for key in states:
        detail = TypeAdapter(api.TaskDetail).validate_python(mon.task_detail("review", key))
        # each task's files are found under the names of the run's format: its contract, its transcript
        assert (FORMAT_FIXTURES[fmt] / layout.task_entry(layout.CONTRACTS, key, fmt)).is_file() or key in cancelled
        assert detail.io is not None and (detail.io.outputs or key == "review-gamma" or key in cancelled), key
        assert (detail.stream is not None) == (key.startswith("review-") and key not in cancelled), key
    assert layout.task_entry(layout.CONTRACTS, "python:fetch-alpha", 1) != layout.task_entry(layout.CONTRACTS, "python:fetch-alpha", 2)
    for key in [k for k in states if k.startswith("review-") and k not in cancelled]:
        page, _ = mon.stream("review", key, 0)
        assert TypeAdapter(api.StreamPage).validate_python(page).events
    day = date.fromisoformat(json.loads((FORMAT_FIXTURES[fmt] / layout.RUN_INFO).read_text())["started_at"][:10])
    trends = TypeAdapter(api.Trends).validate_python(mon.trends(Period(day, day), stub=True))
    assert trends.model_dump()


def test_a_run_records_its_format(tmp_path):
    run = Run("r", tmp_path / "runs", log=lambda line: None)
    run.close()
    assert json.loads((run.dir / layout.RUN_INFO).read_text())["format"] == layout.FORMAT


def test_a_run_of_a_newer_format_is_not_resumed_nor_overwritten(tmp_path):
    runs = _runs(tmp_path, layout.FORMAT)
    info_path = runs / "review" / layout.RUN_INFO
    info = json.loads(info_path.read_text())
    info_path.write_text(json.dumps({**info, "format": layout.FORMAT + 1}))
    before = info_path.read_text()
    with pytest.raises(RunFormatError, match=rf"run format {layout.FORMAT + 1}; this contraagent resumes run format {layout.FORMAT} only"):
        Run("review", runs)
    assert info_path.read_text() == before
    # The lock was let go: a later Run of the same id is refused for its format, not its lock.
    with pytest.raises(RunFormatError):
        Run("review", runs)


@pytest.mark.parametrize("value", ["1", 0, True, None])
def test_a_format_that_is_not_a_positive_whole_number_is_refused(tmp_path, value):
    runs = _runs(tmp_path, layout.FORMAT)
    info_path = runs / "review" / layout.RUN_INFO
    info_path.write_text(json.dumps({**json.loads(info_path.read_text()), "format": value}))
    with pytest.raises(RunFormatError):
        Run("review", runs)


def test_a_run_of_format_1_is_read_and_not_resumed(tmp_path):
    """This release reads a run of run format 1, a `run.json` without `format` too, and resumes
    only runs of the format it writes: it refuses the run, and leaves it as it is."""
    runs = _runs(tmp_path, 1)
    info_path = runs / "review" / layout.RUN_INFO
    info = json.loads(info_path.read_text())
    for held in (info, {k: v for k, v in info.items() if k != "format"}):
        info_path.write_text(json.dumps(held))
        before = info_path.read_text()
        assert layout.format_of(held) == 1 and 1 in layout.FORMATS
        with pytest.raises(RunFormatError, match=f"run format 1; this contraagent resumes run format {layout.FORMAT} only"):
            Run("review", runs, log=lambda line: None)
        assert info_path.read_text() == before
        assert Monitor(runs).task_detail("review", "python:fetch-alpha")["io"]["outputs"]


def test_a_fresh_run_directory_has_no_format_to_refuse(tmp_path):
    (tmp_path / "runs" / "r").mkdir(parents=True)  # made, and no run.json written yet
    run = Run("r", tmp_path / "runs", log=lambda line: None)
    run.close()
    assert json.loads((run.dir / layout.RUN_INFO).read_text())["format"] == layout.FORMAT


@pytest.mark.parametrize("fmt", sorted(FORMAT_FIXTURES))
def test_every_reader_names_a_task_s_files_by_the_run_s_format(tmp_path, fmt):
    """A diagnosis, an import of recordings and a person's notice find and name the files of a
    task as the run's format does: `python:fetch-alpha` is `python_fetch-alpha` in run format 1."""
    from contraagent._internal.cli import main
    from contraagent._internal.execution.recording_import import import_recording
    from contraagent._internal.monitor.diagnosis import diagnose
    from contraagent._internal.runs import notices

    runs = _runs(tmp_path, fmt)
    run_dir = runs / "review"
    for path in [p for p in run_dir.rglob("*") if p.is_file()]:  # the run's working directory is here now
        path.write_text(path.read_text().replace("/work/review", tmp_path.as_posix()))
    assert diagnose(run_dir).run == "review"
    imported = import_recording(run_dir, tmp_path / "rec")
    assert "python:fetch-alpha" in imported.imported
    entry = json.loads((tmp_path / "rec" / "fetch" / f"{layout.file_name('python:fetch-alpha')}.json").read_text())
    assert entry["attempts"][0]["outputs"]  # its output, which its contract under the run's name holds
    # the run of format 2 closed the task's log as it ended, and the one of format 1 had none
    assert main(["notice", "send", str(run_dir), "python:fetch-alpha", "Look again."]) == (0 if fmt == 1 else 1)
    log = run_dir / layout.notices("python:fetch-alpha", fmt)
    assert log.is_file() and notices.read(log).closed is (fmt == 2)


def test_a_reader_names_files_by_the_run_s_format_and_by_this_release_s_without_one():
    assert layout.read_format({"run_id": "r"}) == 1 and layout.read_format({"format": 1}) == 1
    assert layout.read_format({"format": 2}) == layout.read_format(None) == layout.read_format({}) == layout.FORMAT
    assert layout.read_format({"format": 9}) == layout.FORMAT  # a format this release does not read
    assert layout.file_name("pair:x", 1) == layout.file_name("pair_x", 1) == "pair_x" != layout.file_name("pair:x")
