"""The JSON Schemas of the files contraagent reads and writes (`contraagent/docs/schemas/`):
current, and true of what a run writes and of the reference config."""

from __future__ import annotations

import asyncio
import json
import tomllib
from pathlib import Path
from typing import Any, get_args, get_origin

import pytest
from pydantic import BaseModel, RootModel

from contraagent import Pipeline, agent_task, python_task
from contraagent._internal import docs
from contraagent._internal.contracts.calls import CallFile
from contraagent._internal.execution import file_schemas
from contraagent._internal.routing import config as config_module
from contraagent._internal.routing.config_schema import DefaultsTable, PipelineFile, RunTable, TaskTable
from contraagent._internal.runs import layout
from contraagent.config import PipelineConfig
from contraagent.testing import StubAgent, fails, writes_example

FIXTURE = Path(__file__).parent / "fixtures" / "runs" / "v2" / "review"
REGENERATE = "uv run python -m contraagent._internal.execution.file_schemas"


def test_the_committed_schemas_are_current():
    made = {name: file_schemas.render(schema) for name, schema in file_schemas.schemas().items()}
    committed = {p.name: p.read_text() for p in file_schemas.DIR.glob("*.schema.json")}
    assert committed == made, f"the file schemas are stale: run `{REGENERATE}`"


def test_every_log_and_the_run_documents_have_a_schema():
    assert set(file_schemas.RECORDS) == {*layout.LOGS, layout.RUN_INFO, layout.CURSOR}
    assert set(file_schemas.TASK_LOGS) == {layout.EMITTED, layout.NOTICES, layout.CHECKPOINTS}  # a log per task, one schema per folder
    assert {"emitted.schema.json", "notices.schema.json", "checkpoints.schema.json"} <= set(file_schemas.schemas())


def _aliases(model: type[BaseModel]) -> set[str]:
    return {f.alias or name for name, f in model.model_fields.items()}


def test_the_config_schema_names_the_keys_the_loader_accepts():
    assert _aliases(PipelineFile) == set(config_module.TABLES)
    assert _aliases(RunTable) == {*config_module.RUN_KEYS, "_comment"}
    assert _aliases(DefaultsTable) == {*config_module.DEFAULTS_KEYS, "_comment"}
    assert _aliases(TaskTable) == {*config_module.TASK_KEYS, "_comment"}


def test_the_reference_config_matches_its_schema():
    path = docs.DIR / "examples" / "reference" / "pipeline.toml"
    PipelineFile.model_validate(tomllib.loads(path.read_text()))
    assert path.read_text().startswith("#:schema ../../schemas/pipeline.schema.json\n")


@pytest.mark.parametrize("bad", [{"defaults": {"max_passes": 0}}, {"tasks": {"k": {"timeout_s": True}}}, {"default": {}}])
def test_the_config_schema_refuses_what_the_loader_refuses(bad):
    with pytest.raises(ValueError):
        PipelineFile.model_validate(bad)


def _models_in(annotation: Any) -> list[type[BaseModel]]:
    if isinstance(annotation, type) and issubclass(annotation, BaseModel):
        return [annotation]
    return [m for arg in get_args(annotation) for m in _models_in(arg)]


def _undeclared(annotation: Any, value: Any, where: str) -> list[str]:
    """The keys in `value` that no model in `annotation` declares, as paths. A reader ignores
    such a key, so a writer must not write one."""
    models = _models_in(annotation)
    if not models:
        return []
    if isinstance(value, list):
        return [u for i, v in enumerate(value) for u in _undeclared(annotation, v, f"{where}[{i}]")]
    if not isinstance(value, dict):
        return []
    if get_origin(annotation) is dict or any(get_origin(a) is dict for a in get_args(annotation)):
        return [u for k, v in value.items() for u in _undeclared(get_args(annotation)[-1], v, f"{where}.{k}")]
    model = models[0]
    fields = {f.serialization_alias or f.alias or name: f for name, f in model.model_fields.items()}
    out = [f"{where}.{k}" for k in value if k not in fields]
    return out + [u for k, v in value.items() if k in fields for u in _undeclared(fields[k].annotation, v, f"{where}.{k}")]


def _check_run(run_dir: Path) -> list[str]:
    """Every record of `run_dir` holds to its model and writes only the fields it declares;
    the task logs it checked."""
    for name, model in file_schemas.RECORDS.items():
        path = run_dir / name
        if not path.exists():
            continue
        rows = [json.loads(line) for line in path.read_text().splitlines()] if name.endswith(".jsonl") else [json.loads(path.read_text())]
        for row in rows:
            model.model_validate(row)
            assert not _undeclared(model, row, name), _undeclared(model, row, name)
    checked = []
    for folder, model in file_schemas.TASK_LOGS.items():
        for path in sorted((run_dir / folder).glob("*.jsonl")):
            for line in path.read_text().splitlines():
                row = json.loads(line)
                read = model.model_validate(row)
                shape = type(read.root) if isinstance(read, RootModel) else model  # the one shape of the line
                assert not _undeclared(shape, row, path.name), _undeclared(shape, row, path.name)
            checked.append(f"{folder}/{path.name}")
    for path in sorted((run_dir / layout.CALLS).glob("*.json")):
        assert not _undeclared(CallFile, json.loads(path.read_text()), path.name)
    return checked


def test_the_format_fixture_holds_to_the_schemas():
    _check_run(FIXTURE)


class Verdict(BaseModel):
    ok: bool


class Finding(BaseModel):
    id: str


review = agent_task(
    "check", instructions="Check the unit.", output=Verdict, emits=Finding, table={"max_turns": 5, "timeout_s": 60, "retries": 0}
)


@python_task
def double(unit: str) -> str:
    return unit * 2


async def _flow(units: list[str]):
    await asyncio.gather(*[double(u) for u in units])
    for unit in units:
        checked = review(unit)
        found = [finding async for finding in checked]
        try:
            await checked
        except Exception:
            pass
        for finding in found:
            checked.notify(f"{finding.id}: seen")  # the task ended: refused, and the log records why


def test_the_task_logs_schemas_take_every_line_their_writers_write(tmp_path):
    from contraagent._internal.runs import checkpoints, emitted, notices

    log = emitted.path_of(tmp_path, "survey-a")
    log.parent.mkdir()
    emitted.begin(log, "", 0)
    emitted.emit(log, {"id": "f1"}, max_emitted=None, attempt=0, session="0.abc")
    emitted.finish(log)
    told = notices.path_of(tmp_path, "survey-a")
    told.parent.mkdir()
    notices.send(told, "Look at the tests too.", sender="person")
    notices.take(told, "0.abc", "turn")
    # Flow code's notices, each with its id: its position, or the name flow code gave it.
    notices.notify(told, [(notices.Position("0", 0), "too long"), ("check", "ok")], max_length=3)
    notices.close(told)
    notices.reopen(told)
    kept = checkpoints.path_of(tmp_path, "survey-a")
    checkpoints.checkpoint(kept, "token", "9f86d0", lambda: {"id": "t1"}, attempt=0, session="0.abc")
    assert _check_run(tmp_path) == ["emitted/survey-a.jsonl", "notices/survey-a.jsonl", "checkpoints/survey-a.jsonl"]
    lines = {folder: (tmp_path / folder / "survey-a.jsonl").read_text().splitlines() for folder in file_schemas.TASK_LOGS}
    ids = [json.loads(line).get("id") for line in lines[layout.NOTICES]]
    assert ids == [None, None, {"call": "0", "number": 0}, "check", None, None]  # a person's notice has none

    def shape(model: type[BaseModel], line: str) -> str:
        read = model.model_validate(json.loads(line))
        return type(read.root).__name__ if isinstance(read, RootModel) else model.__name__

    shapes = {folder: [shape(model, line) for line in lines[folder]] for folder, model in file_schemas.TASK_LOGS.items()}
    assert shapes == {
        layout.EMITTED: ["LifeBegan", "RowEmitted", "LifeEnded"],
        layout.NOTICES: ["NoticeSent", "NoticesHanded", "NoticeRefused", "NoticeSent", "NoticesClosed", "NoticesReopened"],
        layout.CHECKPOINTS: ["CheckpointLogRow"],
    }


def test_what_a_run_writes_holds_to_the_schemas(tmp_path):
    stub = StubAgent({"check-b": fails()}, default=writes_example())
    report = Pipeline(PipelineConfig({}), runs_dir=tmp_path / "runs", cwd=tmp_path, stub=stub).run(_flow, units=["a", "b"])
    assert (report.run_dir / layout.LAUNCHES).read_text()
    assert _check_run(report.run_dir) == sorted(
        [
            layout.emitted("check-a"),
            layout.emitted("check-b"),
            layout.notices("check-a"),
            layout.notices("check-b"),
            layout.notices("python:double-a"),
            layout.notices("python:double-b"),
        ]
    )
    logs = sorted((report.run_dir / layout.NOTICES).glob("*.jsonl"))
    lines = [json.loads(line) for path in logs for line in path.read_text().splitlines()]
    assert {"refused", "closed"} <= {key for line in lines for key in line}
