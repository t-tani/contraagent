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

Each side writes its frames through a `Writer`: a thread of its own writes them in the order
they were sent, so a side whose reader at the other end takes nothing (a stalled link, a host
that stopped) still keeps its own clock: its deadlines, its lease and its kills. A write that
makes no progress for the writer's bound ends the connection.
"""

from __future__ import annotations

import base64
import collections
import dataclasses
import json
import threading
import time
from pathlib import Path
from typing import IO, Any

from contraagent._internal.backends.credentials import Credential, parse_credential
from contraagent._internal.backends.launch import (
    CallUsage,
    Confinement,
    Launch,
    LaunchResult,
    Limits,
    QuotaRefusal,
    Stop,
    Usage,
    holding,
    holes_of,
)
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


def line_of(frame: dict[str, Any]) -> bytes:
    """`frame` as one line, its newline included. A text that UTF-8 cannot carry (a name of the
    host that is not UTF-8, as `os.fsdecode` gives it) goes as JSON's escapes, so no frame fails to
    encode."""
    try:
        return json.dumps(frame, ensure_ascii=False, separators=(",", ":")).encode("utf-8") + b"\n"
    except UnicodeEncodeError:
        return json.dumps(frame, ensure_ascii=True, separators=(",", ":")).encode("ascii") + b"\n"


def printable(text: str) -> str:
    """`text` as words for a person: each byte of a name of the host that is not UTF-8 (a lone
    surrogate, as `os.fsdecode` gives it) written as `\\xNN`, so the text is UTF-8 and the name
    can still be told."""
    try:
        return text.encode("utf-8", "surrogateescape").decode("utf-8", "backslashreplace")
    except UnicodeEncodeError:
        return text.encode("utf-8", "backslashreplace").decode("utf-8")


def write_frame(out: IO[bytes], frame: dict[str, Any]) -> None:
    """`frame` as one line on `out`, flushed."""
    out.write(line_of(frame))
    out.flush()


#: How long a write of a frame may make no progress before the side that writes it ends the
#: connection, in seconds, when no lease bounds it (`Writer`).
WRITE_S = 30.0
#: The bytes of frames a `Writer` holds unwritten before a sender that may wait waits.
QUEUED = 32 * 1024 * 1024
#: The bytes a `Writer` writes at once: its progress is counted by them.
CHUNK = 64 * 1024


class Writer:
    """The frames one side of a connection writes to `out`, in the order they were sent, by a
    thread of its own: `send` never waits for the reader at the other end, only, when asked to
    (`wait`), for room while more than `QUEUED` bytes wait. A write that makes no progress for
    `bound_s` seconds is stuck (`stuck`): the writer ends, and the side ends the connection. A
    writer also ends when `out` refuses a write, and at `close`; it then takes no frame."""

    def __init__(self, out: IO[bytes], bound_s: float) -> None:
        #: The raw stream under a buffered one: a write that never returns holds no lock of it.
        self._out: Any = getattr(out, "raw", out)
        self.bound_s = bound_s
        self._lines: collections.deque[bytes] = collections.deque()
        self._queued = 0
        self._state = threading.Condition()
        #: When the write under way last made progress; None while none is under way.
        self._since: float | None = None
        self._ended = False
        self._jammed = False
        threading.Thread(target=self._write, daemon=True).start()

    def send(self, frame: dict[str, Any], wait: bool = False) -> bool:
        """Queue `frame` to be written; False once the writer has ended. `wait`: first wait while
        more than `QUEUED` bytes wait to be written, until the writer ends or is stuck."""
        line = line_of(frame)
        with self._state:
            while wait and self._queued and self._queued + len(line) > QUEUED and not self._ended:
                if self._stuck(time.monotonic()):
                    return False
                self._state.wait(0.25)
            if self._ended:
                return False
            self._lines.append(line)
            self._queued += len(line)
            self._state.notify_all()
        return True

    def ended(self) -> bool:
        """Whether the writer has ended: `out` refused a write, a write was stuck, or `close`."""
        with self._state:
            return self._ended

    def stuck(self) -> bool:
        """Whether a write has made no progress for `bound_s`: then the writer has ended."""
        with self._state:
            return self._stuck(time.monotonic())

    def _stuck(self, now: float) -> bool:
        if not self._jammed and self._since is not None and now - self._since > self.bound_s:
            self._jammed = True
            self._end()
        return self._jammed

    def flush(self, timeout_s: float) -> bool:
        """Wait until every frame sent is written, at most `timeout_s`; whether they were."""
        deadline = time.monotonic() + timeout_s
        with self._state:
            while self._queued and not self._ended and not self._stuck(time.monotonic()):
                left = deadline - time.monotonic()
                if left <= 0:
                    return False
                self._state.wait(min(left, 0.25))
            return not self._queued

    def close(self) -> None:
        """End the writer: what was not written yet is not."""
        with self._state:
            self._end()

    def _end(self) -> None:
        self._ended = True
        self._lines.clear()
        self._state.notify_all()

    def _write(self) -> None:
        while True:
            with self._state:
                while not self._lines and not self._ended:
                    self._state.wait()
                if self._ended:
                    return
                line = self._lines.popleft()
                self._since = time.monotonic()
            try:
                view = memoryview(line)
                while view:
                    n = self._out.write(view[:CHUNK])
                    view = view[n or 0 :]
                    with self._state:
                        self._since = time.monotonic()
                self._out.flush()
            except (OSError, ValueError):
                with self._state:
                    self._since = None
                    self._end()
                return
            with self._state:
                self._queued -= len(line)
                self._since = None
                self._state.notify_all()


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
            value = (
                None
                if value is None
                else {
                    **{k: list(getattr(value, k)) for k in ("read", "write", "network", "hide")},
                    "holes": list(holes_of(value)),
                    "mount": dict(value.mount),
                    "add_ons": value.add_ons,
                }
            )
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
            value = None if value is None else _confinement(dict(value))
        values[name] = value
    return Launch(**values)


def _confinement(value: dict[str, Any]) -> Confinement:
    lists = {k: tuple(value.get(k, ())) for k in ("read", "write", "network", "hide")}
    made = Confinement(**lists, mount=dict(value.get("mount", {})), add_ons=bool(value.get("add_ons", False)))
    return holding(made, value.get("holes", ()))  # the holes the run filled in, on the frame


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
