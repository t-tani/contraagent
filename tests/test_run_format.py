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
    run = Run("r", tmp_path / "runs", progress=lambda line: None)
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
        with pytest.raises(RunFormatError, match=f"run format 1; this contraagent resumes run format {layout.FORMAT} only") as refused:
            Run("review", runs, progress=lambda line: None)
        assert "start a new run id that resumes from it (resume_from='review', --resume-from review)" in str(refused.value)
        assert info_path.read_text() == before
        assert Monitor(runs).task_detail("review", "python:fetch-alpha")["io"]["outputs"]


def test_a_fresh_run_directory_has_no_format_to_refuse(tmp_path):
    (tmp_path / "runs" / "r").mkdir(parents=True)  # made, and no run.json written yet
    run = Run("r", tmp_path / "runs", progress=lambda line: None)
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


def _released(name: str):
    """The module of `fixtures/runs/<name>.py`: the flow that wrote a fixture with a release."""
    import importlib.util

    spec = importlib.util.spec_from_file_location(name, FIXTURES / f"{name}.py")
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def _released_runs(tmp_path: Path) -> Path:
    """The runs of run format 1 that 0.14.0 wrote (`make_v1_resumable.py`), their working
    directory made `tmp_path`."""
    runs = tmp_path / "runs"
    for run_id in ("resumable", "pairs"):
        shutil.copytree(FIXTURES / "v1" / run_id, runs / run_id)
    for path in [p for p in runs.rglob("*") if p.is_file()]:
        path.write_text(path.read_text(encoding="utf-8").replace("/work/v1", tmp_path.as_posix()), encoding="utf-8")
    return runs


def _files(run_dir: Path) -> dict[str, str]:
    return {p.relative_to(run_dir).as_posix(): p.read_text(encoding="utf-8") for p in sorted(run_dir.rglob("*")) if p.is_file()}


def test_a_new_run_resumes_from_a_run_that_0_14_wrote_and_names_its_files_by_this_format(tmp_path):
    """A run of run format 1, which 0.14.0 wrote, is resumed from: the new run is of run format 2,
    skips what the earlier run finished, runs the review that failed, and holds the notice a
    person sent and the contract records of the tasks it took over under this format's names.
    The earlier run is only read."""
    from contraagent import Pipeline
    from contraagent.testing import StubAgent

    made = _released("make_v1_resumable")
    runs = _released_runs(tmp_path)
    before = _files(runs / "resumable")
    agent = StubAgent({"review": {"ok": True}})
    pipeline = Pipeline(None, runs_dir=runs, backends=agent.backends(), cwd=tmp_path, progress=lambda line: None)
    report = pipeline.run(made.flow, ["alpha", "beta"], run_id="after", resume_from="resumable")
    assert report.ok, report.failed
    assert report.value == ["alpha", "beta"]
    assert {k: r.stop for k, r in report.results.items()} == {
        "python:fetch-alpha": "skipped",
        "review:alpha": "skipped",
        "python:fetch-beta": "skipped",
        "review:beta": "completed",
    }
    assert [launch.key for launch in agent.launches] == ["review:beta"]
    new = report.run_dir
    assert json.loads((new / layout.RUN_INFO).read_text())["format"] == layout.FORMAT
    for key in ("python:fetch-alpha", "review:alpha", "python:fetch-beta"):
        assert (new / layout.task_entry(layout.CONTRACTS, key)).is_file(), key
        assert layout.task_entry(layout.CONTRACTS, key) != layout.task_entry(layout.CONTRACTS, key, 1)
    copied = [json.loads(line) for line in (new / layout.notices("review:alpha")).read_text().splitlines()]
    assert [row["sent"] for row in copied if "sent" in row] == ["Read the tests too."]
    named = [p.name for folder in (layout.CONTRACTS, layout.CALLS, layout.NOTICES) for p in (new / folder).iterdir()]
    assert not [n for n in named if n.startswith(("python_fetch-alpha.", "review_alpha."))]  # no name of format 1
    assert Monitor(runs).task_detail("after", "review:alpha")["io"]["outputs"]
    assert _files(runs / "resumable") == before


def test_a_run_of_format_1_whose_keys_share_a_file_is_not_resumed_from(tmp_path):
    """0.14.0 gave `pair:x` and `pair_x` one file each of notices, contract record and call file,
    which hold the records of both: a new run does not resume from that run, names the files,
    and writes nothing."""
    from contraagent import EarlierRunError, Pipeline
    from contraagent.testing import StubAgent

    made = _released("make_v1_resumable")
    runs = _released_runs(tmp_path)
    pipeline = Pipeline(None, runs_dir=runs, backends=StubAgent().backends(), cwd=tmp_path, progress=lambda line: None)
    with pytest.raises(EarlierRunError) as refused:
        pipeline.run(made.flow, ["alpha", "beta"], pairs=True, run_id="after", resume_from="pairs")
    message = str(refused.value)
    for name in ("notices/pair_x.jsonl", "contracts/pair_x.json", "calls/pair_x.json"):
        assert f"{name} (pair:x and pair_x)" in message
    assert "review_alpha" not in message and not (runs / "after").exists()


def test_the_fixture_of_format_1_is_resumed_from_under_this_format_s_names(tmp_path):
    """Each file of a task or a kind that a new run reads of the fixture of run format 1 is the
    file of the one key, or kind, that the plan names by its name; a copy takes this format's
    names. Two keys whose names differ only in case share a file on macOS and Windows, and a
    file whose name no key has is of no task: either refuses the run, naming the file."""
    from contraagent import EarlierRunError
    from contraagent._internal.execution.resume_from import EarlierRun, take_records

    runs = _runs(tmp_path, 1)
    earlier = EarlierRun(runs, "review")
    try:
        assert earlier.format == 1
        assert earlier.renamed["contracts/python_fetch-alpha.json"] == layout.task_entry(layout.CONTRACTS, "python:fetch-alpha")
        assert earlier.renamed["contracts/review-alpha.json"] == "contracts/review-alpha.json"
        assert earlier.renamed["definitions/fetch.json"] == "definitions/fetch.json"
        new = tmp_path / "new"
        new.mkdir()
        earlier.copy_into(new)
        assert (new / "out" / "fetch" / "alpha.json").is_file()
        take_records(earlier.dir, "python:fetch-alpha", new)
        assert (new / layout.task_entry(layout.CONTRACTS, "python:fetch-alpha")).is_file()
    finally:
        earlier.release()

    plan = runs / "review" / layout.PLAN
    row = json.loads(plan.read_text().splitlines()[0])
    plan.write_text(plan.read_text() + json.dumps({**row, "key": "Review-alpha"}) + "\n")
    with pytest.raises(EarlierRunError, match=r"contracts/review-alpha\.json \(review-alpha and Review-alpha\)"):
        EarlierRun(runs, "review")
    plan.write_text("".join(line + "\n" for line in plan.read_text().splitlines()[:-1]))
    (runs / "review" / layout.CONTRACTS / "stray.json").write_text("{}")
    with pytest.raises(EarlierRunError, match=r"contracts/stray\.json \(no task or kind the plan names\)"):
        EarlierRun(runs, "review")
