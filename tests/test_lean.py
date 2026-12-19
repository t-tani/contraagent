"""The Lean specification (`lean/`) stays in step with the code it describes: each of its
files is named after a module, its imports follow the layers, and the names the two share
are the same. These tests read the files only; Lean builds and proves in its own CI job."""

import json
import re
import tomllib
from pathlib import Path
from typing import get_args

import contraagent._internal.dispatch.task as task_module
from contraagent._internal.backends.launch import Stop
from contraagent._internal.routing.config import DEADLINE_FROM
from contraagent._internal.runs import cancels, notices
from contraagent._internal.testing.steps import RunStep

ROOT = Path(__file__).resolve().parents[1]
SPECIFICATION = ROOT / "lean" / "Contraagent"
INTERNAL = ROOT / "src" / "contraagent" / "_internal"
VOCABULARY = ROOT / "tests" / "lean" / "vocabulary.json"

#: An import of a module of the specification, with the folder (the layer) it is in.
IMPORT = re.compile(r"^(?:(?:public|private|meta)\s+)*import\s+(?:all\s+)?Contraagent\.(\w+)\.", re.MULTILINE)


def snake(name: str) -> str:
    """A Lean file's or folder's name as the Python module's: `ResumeFrom` is `resume_from`."""
    return re.sub(r"(?<!^)(?=[A-Z])", "_", name).lower()


def lean_files() -> list[Path]:
    files = sorted(SPECIFICATION.rglob("*.lean"))
    assert files, f"no Lean file under {SPECIFICATION}"
    return files


def test_every_lean_file_is_named_after_the_module_it_describes():
    """`Contraagent/<Layer>/<Module>.lean` describes `_internal/<layer>/<module>.py`, and a
    file below `Contraagent/<Layer>/<Module>/` holds theorems about that description."""
    wrong: list[str] = []
    for path in lean_files():
        parts = path.relative_to(SPECIFICATION).with_suffix("").parts
        name = path.relative_to(ROOT).as_posix()
        if len(parts) < 2:
            wrong.append(f"{name}: not in a layer's folder")
            continue
        module = INTERNAL / snake(parts[0]) / f"{snake(parts[1])}.py"
        if not module.is_file():
            wrong.append(f"{name}: no {module.relative_to(ROOT).as_posix()}")
        elif len(parts) > 2 and not (SPECIFICATION / parts[0] / f"{parts[1]}.lean").is_file():
            wrong.append(f"{name}: no lean/Contraagent/{parts[0]}/{parts[1]}.lean, the description its theorems are about")
    assert not wrong, "\n".join(wrong)


def test_lean_imports_follow_the_layers():
    """A Lean file imports only files of its own layer and of the layers `_internal` lets
    that layer import (pyproject.toml's `layers` contract, the latest layer first)."""
    contracts = tomllib.loads((ROOT / "pyproject.toml").read_text(encoding="utf-8"))["tool"]["importlinter"]["contracts"]
    (layers,) = (c["layers"] for c in contracts if c["id"] == "layers")
    wrong: list[str] = []
    for path in lean_files():
        own = snake(path.relative_to(SPECIFICATION).parts[0])
        for imported in IMPORT.findall(path.read_text(encoding="utf-8")):
            if layers.index(snake(imported)) < layers.index(own):
                wrong.append(f"{path.relative_to(ROOT).as_posix()}: imports {imported}, a later layer than its own")
    assert not wrong, "\n".join(wrong)


def test_the_stop_values_are_those_task_py_names():
    vocabulary = json.loads(VOCABULARY.read_text(encoding="utf-8"))
    stops = [value for name, value in vars(task_module).items() if name.startswith("STOP_")]
    assert vocabulary["stops"] == stops, (
        "the stop values of lean/Contraagent/Dispatch/Task.lean (`Stop.named`) and the STOP_* constants of "
        "dispatch/task.py differ; after changing the Lean file, rewrite tests/lean/vocabulary.json in lean/: "
        "lake exe contraagent-lean vocabulary > ../tests/lean/vocabulary.json"
    )


def test_the_stops_of_a_launch_are_those_launch_py_names():
    vocabulary = json.loads(VOCABULARY.read_text(encoding="utf-8"))
    assert vocabulary["launchStops"] == [stop.value for stop in Stop], (
        "the stops of a launch in lean/Contraagent/Backends/Launch.lean (`launchStops`) and the members of `Stop` in "
        "backends/launch.py differ; after changing the Lean file, rewrite tests/lean/vocabulary.json in lean/: "
        "lake exe contraagent-lean vocabulary > ../tests/lean/vocabulary.json"
    )


def test_the_refusals_and_the_outcomes_of_a_notice_are_those_notices_py_names():
    vocabulary = json.loads(VOCABULARY.read_text(encoding="utf-8"))
    assert (vocabulary["noticeRefusals"], vocabulary["noticeOutcomes"]) == (list(notices.REFUSALS), list(notices.OUTCOMES)), (
        "the refusals and the outcomes of a notice in lean/Contraagent/Runs/Notices.lean (`NoticeRefusal`, "
        "`NoticeOutcome`, as Conformance/Notices.lean names them) and `Refusal`, `Outcome` of runs/notices.py differ; "
        "after changing the Lean file, rewrite tests/lean/vocabulary.json in lean/: "
        "lake exe contraagent-lean vocabulary > ../tests/lean/vocabulary.json"
    )


def test_the_reason_of_a_cancel_the_run_makes_by_itself_is_the_one_cancels_py_names():
    vocabulary = json.loads(VOCABULARY.read_text(encoding="utf-8"))
    assert vocabulary["cancelReasons"] == [cancels.UNAWAITED], (
        "the reason of the cancel of a task no flow call waits for in lean/Contraagent/Runs/Cancels.lean "
        "(`unawaitedReason`) and `UNAWAITED` of runs/cancels.py differ; after changing the Lean file, rewrite "
        "tests/lean/vocabulary.json in lean/: lake exe contraagent-lean vocabulary > ../tests/lean/vocabulary.json"
    )


def test_the_run_steps_are_those_runsteps_notes():
    vocabulary = json.loads(VOCABULARY.read_text(encoding="utf-8"))
    assert vocabulary["runSteps"] == list(get_args(RunStep.model_fields["step"].annotation)), (
        "the run steps in lean/Contraagent/Pipeline/Pipeline/Steps.lean (`RunStep.names`) and the `step` of "
        "`RunStep` of testing/steps.py differ; after changing the Lean file, rewrite tests/lean/vocabulary.json "
        "in lean/: lake exe contraagent-lean vocabulary > ../tests/lean/vocabulary.json"
    )


def test_the_causes_of_a_cancel_are_those_cancels_py_names():
    vocabulary = json.loads(VOCABULARY.read_text(encoding="utf-8"))
    assert vocabulary["cancelCauses"] == list(cancels.CAUSES), (
        "the causes of a cancel in lean/Contraagent/Runs/Cancels.lean (`CancelCause.name`) and `CAUSES` of "
        "runs/cancels.py differ; after changing the Lean file, rewrite tests/lean/vocabulary.json in lean/: "
        "lake exe contraagent-lean vocabulary > ../tests/lean/vocabulary.json"
    )


def test_no_launch_ends_with_a_stop_of_a_task_that_was_not_launched():
    """What the specification proves of `launchStops` (`launchStops_not_own`), of the code's
    own names: a result with one of these stops is of a task nothing launched for, which
    the runners and the queue rely on (a deferred result is not journaled, and its task is
    not counted as attempted)."""
    not_launched = {task_module.STOP_DEFERRED, task_module.STOP_SKIPPED, task_module.STOP_CANCELLED, task_module.STOP_DUPLICATE_KEY}
    assert not not_launched & {stop.value for stop in Stop}


def test_what_a_resume_does_with_a_task_is_what_task_py_names():
    vocabulary = json.loads(VOCABULARY.read_text(encoding="utf-8"))
    assert vocabulary["onResume"] == list(get_args(task_module.OnResume)), (
        "the values of `on_resume` in lean/Contraagent/Dispatch/Task.lean (`OnResume.name`) and `OnResume` of "
        "dispatch/task.py differ; after changing the Lean file, rewrite tests/lean/vocabulary.json in lean/: "
        "lake exe contraagent-lean vocabulary > ../tests/lean/vocabulary.json"
    )


def test_where_the_run_s_deadline_counts_from_is_what_config_py_names():
    vocabulary = json.loads(VOCABULARY.read_text(encoding="utf-8"))
    assert vocabulary["deadlineFrom"] == list(DEADLINE_FROM), (
        "the values of `deadline_from` in lean/Contraagent/Execution/Run.lean (`DeadlineFrom`) and `DEADLINE_FROM` of "
        "routing/config.py differ; after changing the Lean file, rewrite tests/lean/vocabulary.json in lean/: "
        "lake exe contraagent-lean vocabulary > ../tests/lean/vocabulary.json"
    )
