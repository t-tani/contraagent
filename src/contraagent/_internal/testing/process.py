"""The process agent: a coding agent for tests that runs as a process group of its own, on the
launch path of a real one. `contraagent.testing` publishes it, and its module docstring is the
reference; `program.py` is the program it runs as.
"""

from __future__ import annotations

import json
import os
import stat
import sys
import tempfile
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from pydantic import BaseModel

from contraagent._internal.backends import Backend
from contraagent._internal.backends.claude.backend import ClaudeBackend

_UNSET: Any = object()
#: The program it runs as, a POSIX script that this module does not import.
PROGRAM = Path(__file__).with_name("program.py")


def _json(value: Any) -> Any:
    """`value` as the JSON the program is given: a pydantic model by its aliases."""
    if isinstance(value, BaseModel):
        return value.model_dump(mode="json", by_alias=True)
    if isinstance(value, (list, tuple)):
        return [_json(v) for v in value]
    return value


class Acts:
    """What the process agent does on one launch, in order: each method returns these acts with
    one more at the end, so one `Acts` can begin several. With no act, or once its acts ran out,
    the launch ends ok and writes nothing.

        Acts().emits(Row(id="a")).sleeps(600)                 # emits a row, then runs until stopped
        Acts().starts_child(session=True).fails()             # leaves a child behind, and fails
        Acts().ignores_term().sleeps(600)                     # a stop must kill it
        Acts().asks(Question(text="which?")).exits(Answer(text="that one"))
    """

    def __init__(self) -> None:
        self._acts: tuple[dict[str, Any], ...] = ()

    def _with(self, act: dict[str, Any]) -> Acts:
        made = Acts()
        made._acts = (*self._acts, act)
        return made

    def sleeps(self, seconds: float) -> Acts:
        """Sleep `seconds`."""
        return self._with({"act": "sleeps", "seconds": float(seconds)})

    def starts_child(self, *, session: bool = False, ignores_term: bool = False) -> Acts:
        """Start a child process that sleeps until it is ended: in the launch's process group,
        or with `session`, in a session of its own, outside that group, as a daemon's double fork
        leaves one; with `ignores_term`, it ignores SIGTERM, so only a SIGKILL ends it."""
        return self._with({"act": "starts_child", "session": session, "ignores_term": ignores_term})

    def ignores_term(self) -> Acts:
        """Ignore SIGTERM from here on: a stop of the launch ends it only with SIGKILL. The
        signal is noted all the same (`ProcessLaunch.signals`)."""
        return self._with({"act": "ignores_term"})

    def emits(self, row: Any) -> Acts:
        """Emit `row`, a pydantic model or its JSON, through the `emit` tool of contraagent's MCP
        server, which the launch starts as Claude Code does, for a task whose kind emits rows
        (`agent_task(emits=)`). The tool's answer is noted (`ProcessLaunch.emitted`)."""
        return self._with({"act": "emits", "row": _json(row)})

    def asks(self, question: Any) -> Acts:
        """Ask flow code `question`, a pydantic model or its JSON, through the `ask` tool of
        contraagent's MCP server, for a task whose kind asks questions (`agent_task(asks=)`).
        When the answer came, it is noted (`ProcessLaunch.answers`) and the launch goes on; else
        the launch ends its turn there, writing nothing, and the task stops `asked` and waits for
        the answer. Its answer round is the task's next launch: the next acts of its script,
        which ask the same question to read the answer."""
        return self._with({"act": "asks", "question": _json(question)})

    def takes_notices(self) -> Acts:
        """Take the notices sent to the task, as Claude Code does after a turn's tool calls: run
        the `PostToolBatch` hooks of the launch's plugins, contraagent's notice hooks among them,
        and note what they handed (`ProcessLaunch.notices`)."""
        return self._with({"act": "takes_notices"})

    def exits(self, output: Any = _UNSET) -> Acts:
        """End the launch ok, as a coding agent that is done: with `output`, first write it where
        the call file says (its output file, or the final message for `output_from="message"`):
        a pydantic model or a JSON value as JSON, a `str` as it is, rows (`Rows[Row]`) a list, one
        JSON object per line. The acts after it are not run."""
        return self._with({"act": "exits", **({"output": _json(output)} if output is not _UNSET else {})})

    def fails(self, code: int = 1) -> Acts:
        """End the launch with exit status `code` and no result line: the launch stops `error`.
        The acts after it are not run."""
        if code == 0:
            raise ValueError("Acts.fails(): give a nonzero exit status; Acts.exits() ends a launch ok")
        return self._with({"act": "fails", "code": int(code)})

    def _json(self) -> list[dict[str, Any]]:
        """The acts as the program reads them."""
        return [dict(act) for act in self._acts]

    def __repr__(self) -> str:
        return f"Acts({', '.join(a['act'] for a in self._acts)})"


@dataclass(frozen=True)
class ProcessSignal:
    """A stop signal a launch of the process agent received."""

    #: `SIGTERM`, `SIGINT` or `SIGHUP`.
    name: str
    #: When it came, in seconds since the epoch.
    at: float
    #: The reason the run's cancels log (`cancels.jsonl`) held for the launch's task as the
    #: signal came; None when it held none.
    cancel: str | None
    #: Whether the launch ignored it (`Acts.ignores_term`).
    ignored: bool


@dataclass(frozen=True)
class ProcessLaunch:
    """One launch of the process agent, as it noted what it did."""

    run: str
    key: str
    kind: str
    unit: str
    #: 1-based count of the task's launches in its run, across its invocations: correction
    #: rounds, answer rounds, retries and resumes all count.
    n: int
    #: True for a launch that resumed a session (`--resume`): a correction, continuation or answer round.
    resumed: bool
    #: The launch's prompt.
    prompt: str
    #: The launch's own process, its process group and its session.
    pid: int
    group: int
    session: int
    #: When it started, in seconds since the epoch.
    started_at: float
    #: The processes that the earlier launches of its task started (themselves, their children
    #: and their MCP servers) that were alive as this one started.
    alive_at_start: tuple[int, ...]
    #: The child processes it started (`Acts.starts_child`), in order.
    children: tuple[int, ...]
    #: What the `emit` tool answered to each row it emitted, in order.
    emitted: tuple[str, ...]
    #: The answer to each question it asked that had one, as JSON; None for an answer with no
    #: value.
    answers: tuple[Any, ...]
    #: What its takes of notices were handed, in order (`Acts.takes_notices`).
    notices: tuple[str, ...]
    #: The stop signals it received, in order.
    signals: tuple[ProcessSignal, ...]
    #: Its exit status when it ended by itself; None when a signal ended it, or it still runs.
    exit_code: int | None
    #: Every process it started, its own included, each its pid and its start.
    processes: tuple[tuple[int, int | str | None], ...]


def _of(events: list[dict[str, Any]]) -> Callable[[str], list[dict[str, Any]]]:
    """The events of one launch, by their name."""
    return lambda name: [e for e in events if e.get("event") == name]


def _signal(event: dict[str, Any]) -> ProcessSignal:
    return ProcessSignal(str(event["signal"]), float(event["at"]), event.get("cancel"), bool(event.get("ignored")))


def _launches(path: Path) -> list[ProcessLaunch]:
    """The launches the process agent noted in `path`, in the order they started."""
    try:
        lines = path.read_text(encoding="utf-8").splitlines()
    except FileNotFoundError:
        return []
    started: dict[str, dict[str, Any]] = {}
    events: dict[str, list[dict[str, Any]]] = {}
    for line in lines:
        try:
            event = json.loads(line)
        except ValueError:
            continue  # the last line of a launch killed while it wrote it
        if not isinstance(event, dict):
            continue
        if event.get("event") == "start":
            started[event["launch"]] = event
        events.setdefault(str(event.get("launch")), []).append(event)
    out = []
    for lid, start in started.items():
        of = _of(events.get(lid, []))
        ends = of("end")
        out.append(
            ProcessLaunch(
                run=str(start.get("run")),
                key=str(start.get("key")),
                kind=str(start.get("kind")),
                unit=str(start.get("unit", "")),
                n=int(start["n"]),
                resumed=bool(start.get("resumed")),
                prompt=str(start.get("prompt", "")),
                pid=int(start["pid"]),
                group=int(start["group"]),
                session=int(start["session"]),
                started_at=float(start["at"]),
                alive_at_start=tuple(start.get("alive", [])),
                children=tuple(e["pid"] for e in of("process") if e.get("what") == "child"),
                emitted=tuple(str(e.get("answer", "")) for e in of("emitted")),
                answers=tuple(e.get("answer") for e in of("asked") if not e.get("waits") and not e.get("error")),
                notices=tuple(text for e in of("notices") for text in e.get("handed", [])),
                signals=tuple(_signal(e) for e in of("signal")),
                exit_code=int(ends[-1]["code"]) if ends else None,
                processes=((int(start["pid"]), start.get("start")), *((int(e["pid"]), e.get("start")) for e in of("process"))),
            )
        )
    return out


class ProcessAgent:
    """A coding agent that runs as a process group of its own, on the launch path of a real one.

    `script`: task key or kind -> the `Acts` of each launch of the task, or a list of them, one
    per launch, the last one repeating (the key wins over the kind, as `StubAgent`'s script).
    `default`: the acts of a task with none scripted; with none, its launch fails and says so.
    `home`: the directory it keeps its program, its script and its notes in (default: a new
    temporary one); two agents with the same home share their notes, so a run that a test kills
    in another process and its resume in this one number their launches together.
    """

    #: Its program, as it wrote it into its home.
    _program: Path

    def __init__(
        self,
        script: Mapping[str, Acts | Sequence[Acts]],
        *,
        default: Acts | None = None,
        home: str | os.PathLike[str] | None = None,
    ) -> None:
        if sys.platform == "win32":
            raise RuntimeError("ProcessAgent runs on Linux and macOS: its program is a #! script, which Windows does not start")
        #: Where it keeps its program, its script and its notes.
        self.home: Path = Path(home) if home is not None else Path(tempfile.mkdtemp(prefix="contraagent-agent-"))
        self.home.mkdir(parents=True, exist_ok=True)
        tasks = {key: [entry] if isinstance(entry, Acts) else list(entry) for key, entry in script.items()}
        for key, entries in tasks.items():
            if not entries or not all(isinstance(e, Acts) for e in entries):
                raise TypeError(f"ProcessAgent: the script of {key!r} is not an Acts or a list of them")
        written = {
            "tasks": {key: [e._json() for e in entries] for key, entries in tasks.items()},
            "default": [default._json()] if default is not None else None,
        }
        (self.home / "script.json").write_text(json.dumps(written, indent=2), encoding="utf-8", newline="\n")
        bindir = self.home / "bin"
        bindir.mkdir(exist_ok=True)
        source = PROGRAM.read_text(encoding="utf-8")
        program_file = bindir / "claude"
        program_file.write_text(
            f"#!{sys.executable} -I\n" + source.replace('HOME_DIR = ""', f"HOME_DIR = {str(self.home.resolve())!r}", 1),
            encoding="utf-8",
            newline="\n",
        )
        program_file.chmod(program_file.stat().st_mode | stat.S_IEXEC)
        self._program = program_file
        (self.home / "home").mkdir(exist_ok=True)

    def backends(self) -> dict[str, Backend]:
        """The backends for `Pipeline(backends=)`: Claude Code's (`ClaudeBackend`), with this
        agent's program in place of `claude`, so a route of the agent `claude` launches it."""
        env = {"PATH": os.environ.get("PATH", os.defpath), "HOME": str(self.home / "home")}
        return {"claude": ClaudeBackend(binary=str(self._program), base_env=env)}

    @property
    def launches(self) -> list[ProcessLaunch]:
        """Every launch, as noted so far, in the order they started: of every run that used this
        home, in this process and in any other."""
        return _launches(self.home / "launches.jsonl")

    def launches_of(self, key: str, run: str | None = None) -> list[ProcessLaunch]:
        """The launches of task `key`, of every run or of `run`."""
        return [launch for launch in self.launches if launch.key == key and run in (None, launch.run)]

    def alive(self) -> list[int]:
        """The processes its launches started, their own included, that are alive now; a
        process told by its pid and its start, a zombie not alive."""
        from contraagent._internal.testing import program  # POSIX only, as this agent is

        return [pid for launch in self.launches for pid, start in launch.processes if start is not None and program._starts(pid) == start]


__all__ = ["Acts", "ProcessAgent", "ProcessLaunch", "ProcessSignal"]
