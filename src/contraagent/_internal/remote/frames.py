"""The frames between a run and a worker: one JSON object on each line of the worker's stdin and
stdout, and the JSON of a `Launch` and of a `LaunchResult` they carry.

Each frame names its kind in `t`. From the run: `hello` (the protocol and contraagent's version,
the run, the worker's name, the lease (`lease_s`), and the `read` and `network` of the worker's
table), `put` (a file's content by its SHA-256), `launch`, `cancel`, `reply` (the run's reply to
a request, by the request's number) and `beat` (which says only that the run is there, so that
the lease does not run out). From the worker: `hello` (its versions and the directory its copies
are in), `lines` (what a launch's coding agent printed, as it prints it), `request` (a request
of a launch's coding agent, with the launch's number and the request's, `requests.py`), `ended`
(the launch's group has ended, with its stop, its result and the files the run asked back) and
`error`. A file's content and printed bytes travel in base64.

A worker runs where a task's coding agent has a shell, so what comes from it is read as
anything: `read_frame` takes a line of JSON, an object with a `t`, or nothing; the reader of a
frame checks the fields it uses.
"""

from __future__ import annotations

import base64
import dataclasses
import json
from pathlib import Path
from typing import IO, Any

from contraagent._internal.backends.credentials import Credential, parse_credential
from contraagent._internal.backends.launch import CallUsage, Confinement, Launch, LaunchResult, Limits, QuotaRefusal, Stop, Usage
from contraagent._internal.dispatch.records import OtherModel, QuotaReading, SafetyStop

#: The version of the frames: a run and a worker that do not agree on it do not talk.
PROTOCOL = 1
#: The longest line a reader takes (a file's content in base64 is on one line).
MAX_LINE = 96 * 1024 * 1024


def encode(data: bytes) -> str:
    return base64.b64encode(data).decode("ascii")


def decode(text: object) -> bytes:
    """Base64 `text` as bytes; a `ValueError` for anything else."""
    if not isinstance(text, str):
        raise ValueError("not base64 text")
    return base64.b64decode(text.encode("ascii"), validate=True)


def write_frame(out: IO[bytes], frame: dict[str, Any]) -> None:
    """`frame` as one line on `out`, flushed."""
    out.write(json.dumps(frame, ensure_ascii=False, separators=(",", ":")).encode("utf-8") + b"\n")
    out.flush()


def read_frame(inp: IO[bytes]) -> dict[str, Any] | None:
    """The next frame on `inp`; None at its end. A line that is not a JSON object with a string
    `t`, or one longer than `MAX_LINE`, raises `ValueError`."""
    line = inp.readline(MAX_LINE + 1)
    if not line:
        return None
    if len(line) > MAX_LINE:
        raise ValueError("a frame longer than the protocol takes")
    frame = json.loads(line)
    if not isinstance(frame, dict) or not isinstance(frame.get("t"), str):
        raise ValueError("a frame that is not an object with a kind")
    return frame


# --- a launch ------------------------------------------------------------------------------

_PATHS = ("cwd", "stream_path", "session_dir", "out_dir")
_TUPLES = ("tools", "allowed_tools", "plugin_dirs", "context_files", "changes")


def launch_to_json(launch: Launch) -> dict[str, Any]:
    """A launch as JSON: its paths as text, its credential as its table and name."""
    out: dict[str, Any] = {}
    for f in dataclasses.fields(launch):
        value = getattr(launch, f.name)
        if f.name in _PATHS:
            value = None if value is None else Path(value).as_posix()
        elif f.name == "input_roots":
            value = [Path(p).as_posix() for p in value]
        elif f.name in _TUPLES:
            value = None if value is None else list(value)
        elif f.name == "limits":
            value = {**dataclasses.asdict(value), "disallowed_tools": list(value.disallowed_tools)}
        elif f.name == "credential":
            value = {"name": value.name, "table": value.model_dump(mode="json", exclude={"name"})}
        elif f.name == "confinement":
            value = None if value is None else {k: list(v) for k, v in dataclasses.asdict(value).items()}
        out[f.name] = value
    return out


def launch_from_json(data: dict[str, Any]) -> Launch:
    """The launch `launch_to_json` gave. Raises `ValueError` or `TypeError` for JSON that is not one."""
    known = {f.name for f in dataclasses.fields(Launch)}
    values: dict[str, Any] = {}
    for name, value in data.items():
        if name not in known:
            raise ValueError(f"not a field of a launch: {name}")
        if name in _PATHS:
            value = None if value is None else Path(value)
        elif name == "input_roots":
            value = tuple(Path(p) for p in value)
        elif name in _TUPLES:
            value = None if value is None else tuple(value)
        elif name == "limits":
            given: dict[str, Any] = dict(value)
            given["disallowed_tools"] = tuple(value.get("disallowed_tools", ()))
            value = Limits(**given)
        elif name == "credential":
            value = _credential(value)
        elif name == "confinement":
            value = None if value is None else Confinement(**{k: tuple(v) for k, v in dict(value).items()})
        values[name] = value
    return Launch(**values)


def _credential(value: dict[str, Any]) -> Credential:
    return parse_credential(str(value["name"]), dict(value["table"]))


# --- a launch's result ---------------------------------------------------------------------


def result_to_json(result: LaunchResult) -> dict[str, Any]:
    """A launch's result as JSON."""
    out: dict[str, Any] = {}
    for f in dataclasses.fields(result):
        value = getattr(result, f.name)
        if f.name == "stop":
            value = value.value
        elif f.name == "usage":
            value = {"calls": [dataclasses.asdict(c) for c in value.calls], "output_total": value.output_total}
        elif f.name == "other_models":
            value = {k: v.model_dump(mode="json") for k, v in value.items()}
        elif f.name in ("quota", "safety_stops"):
            value = [v.model_dump(mode="json") for v in value]
        elif f.name == "quota_refusal":
            value = None if value is None else dataclasses.asdict(value)
        out[f.name] = value
    return out


def result_from_json(data: dict[str, Any]) -> LaunchResult:
    """The result `result_to_json` gave. Raises `ValueError`, `TypeError` or a pydantic error for
    JSON that is not one."""
    known = {f.name for f in dataclasses.fields(LaunchResult)}
    values: dict[str, Any] = {}
    for name, value in data.items():
        if name not in known:
            raise ValueError(f"not a field of a launch's result: {name}")
        if name == "stop":
            value = Stop(value)
        elif name == "usage":
            value = Usage(calls=[CallUsage(**c) for c in value["calls"]], output_total=int(value["output_total"]))
        elif name == "other_models":
            value = {k: OtherModel.model_validate(v) for k, v in value.items()}
        elif name == "quota":
            value = [QuotaReading.model_validate(v) for v in value]
        elif name == "safety_stops":
            value = [SafetyStop.model_validate(v) for v in value]
        elif name == "quota_refusal":
            value = None if value is None else QuotaRefusal(**value)
        values[name] = value
    return LaunchResult(**values)
