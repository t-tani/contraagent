"""contraagent's own MCP server: the tools a coding agent calls while it runs an agent task,
served over stdio (`contraagent call serve`).

A launch of a task whose kind emits rows (`agent_task(emits=)`) has it among its MCP servers,
named `contraagent` (`SERVER`): its coding agent starts it as `python -m contraagent call
serve`, with the task's call file, the session and the attempt in its environment
(`server_table`: `CONTRAAGENT_CALL`, `CONTRAAGENT_SESSION`, `CONTRAAGENT_ATTEMPT`). It offers
one tool, `emit`, whose `inputSchema` is the JSON Schema of one row (the call file's
`emits.json_schema`), so the agent emits each row as the tool's arguments. The server checks a
row with pydantic, under the row's model imported as the call file's `emits.schema_ref` names
it (as `contraagent call validate` imports the output's model), and refuses a row that does
not check: a tool result with `isError` that says what is wrong, so the agent corrects the row
and calls the tool again. A row that checks is appended to the task's emitted rows log
(`runs.emitted.EmittedLog.emit`, which the server keeps, so each emit reads only what was
appended since the one before), as the row of the session and the attempt, under the kind's
cap (`max_emitted`, which counts its rows and questions together), and the tool answers its number; when the log refuses it (`not_begun`,
`ended`, `full`), the tool says why, in words the agent can act on (`Emitter.emit`). The stub
agent (`contraagent.testing`) emits its scripted rows through the same `Emitter`.

A task whose kind asks flow code questions (`agent_task(asks=)`) has the server too, with the
tool `ask`, whose `inputSchema` is the JSON Schema of one question (the call file's
`asks.json_schema`); a kind that both emits rows and asks has both tools. The tool never waits.
Its `Asker` checks a question under the question's model (the call file's `asks.schema_ref`),
appends it to the task's emitted rows log (`runs.emitted.EmittedLog.ask`, which answers the
number of a question the life holds with the same JSON instead of appending it again), and
reads flow code's answer from the task's notices log (`runs.notices.hand_answer`, which records
the handing). When the answer is there, the tool returns it at once; else it tells the agent to
end its turn, and to call `ask` again with the same question once its session resumes. The
runner then finds the question with no answer (`calls.unanswered`) and the task waits for it, and the
run resumes the session once the answer comes (`contraagent docs tasks`, questions). The stub
agent asks its scripted questions through the same `Asker`.

A launch on a worker has none of the run's logs: there the worker gives the server a Unix
socket (`CONTRAAGENT_REQUESTS`), and each tool sends its call to the run through it
(`remote.requests`), which answers it with this module's `Emitter.emit` and `Asker.ask` on its
own host, as the session it sent the launch as, and the tool returns that answer.

The protocol is the base protocol of MCP over stdio, one JSON-RPC message per line, and the
tools of it: `tools/list` and `tools/call`, with `ping`. It uses no tasks extension, no
elicitation and no sampling, and sends no request or notification of its own. It speaks both
eras of MCP (`MODERN`, `LEGACY`): a request whose `_meta` names the protocol version
`2026-07-28` is answered by that revision, statelessly (`server/discover` too), and an
`initialize` request selects the earlier revision it names, or the latest earlier one the
server knows, for the rest of the process. The server reads the call file as it starts and
imports the row's model at its first `tools/call`. Its standard output carries the messages
alone: while it runs, what anything else writes there goes to standard error (`main`).
"""

from __future__ import annotations

import json
import os
import sys
import traceback
from collections.abc import Iterable, Mapping
from dataclasses import dataclass
from importlib import metadata
from pathlib import Path
from typing import Any, BinaryIO

from pydantic import BaseModel, ValidationError

from contraagent._internal.backends import plugin_files
from contraagent._internal.contracts.calls import CallFile, imported_schema
from contraagent._internal.contracts.contract import describe_errors
from contraagent._internal.platform import envvars, sockets
from contraagent._internal.runs import emitted, notices

#: The server's name among a launch's MCP servers (agy's launches name it apart, `AgyBackend`).
SERVER = plugin_files.SERVER
#: Its tool that emits a row.
EMIT = "emit"
#: The `emit` tool as Claude Code names an MCP tool (`mcp__<server>__<tool>`), the form
#: `Launch.allowed_tools` takes it in.
EMIT_TOOL = f"mcp__{SERVER}__{EMIT}"
#: Its tool that asks flow code a question, and the same as Claude Code names it.
ASK = "ask"
ASK_TOOL = f"mcp__{SERVER}__{ASK}"

#: The revision of MCP that names its version in each request's `_meta`, with no handshake.
MODERN = "2026-07-28"
#: The revisions that open with an `initialize` handshake, latest first.
LEGACY = ("2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05")
SUPPORTED = (MODERN, *LEGACY)

_VERSION = "io.modelcontextprotocol/protocolVersion"
_CAPABILITIES = "io.modelcontextprotocol/clientCapabilities"
_SERVER_INFO = "io.modelcontextprotocol/serverInfo"

# JSON-RPC error codes: JSON-RPC's own, and MCP's `UnsupportedProtocolVersion`.
PARSE_ERROR = -32700
INVALID_REQUEST = -32600
METHOD_NOT_FOUND = -32601
INVALID_PARAMS = -32602
INTERNAL_ERROR = -32603
UNSUPPORTED_VERSION = -32022

#: What the server tells a client it is for (`instructions`), by the tools it serves.
INSTRUCTIONS = "contraagent's tools for the task you run."
_TOOL_INSTRUCTIONS = {
    "emit": "`emit` emits one row of the task's results while you work.",
    "ask": "`ask` asks the flow that runs the task a question, and reads its answer once it came.",
}

#: The words of each refusal of the emitted rows log (`runs.emitted.Refusal`), after "The row
#: was not emitted: ". `{cap}` is the kind's `max_emitted`, which counts rows and questions together.
REFUSED: Mapping[emitted.Refusal, str] = {
    "not_begun": "the run takes no rows from this task now. Emit no more rows, and go on with the task.",
    "ended": "the run has ended this task, so it takes no more rows from it. Stop: your work on this task is over.",
    "full": "this task has sent {cap} rows and questions, the most it may (`max_emitted`). Emit no more rows, and finish the task.",
}


def server_table(python: str, call: str | os.PathLike[str], session: str, attempt: int) -> dict[str, Any]:
    """The server as a launch's MCP servers hold it (`.mcp.json`'s form): `python -m
    contraagent call serve`, with the call file, the session and the attempt in its
    environment. `-P` keeps the coding agent's working directory off its `sys.path`: the
    row's model is imported from the place the call file names."""
    env = {envvars.CALL: str(call), envvars.SESSION: session, envvars.ATTEMPT: str(attempt)}
    return {"command": python, "args": ["-P", "-m", "contraagent", "call", "serve"], "env": env}


@dataclass(frozen=True)
class Answer:
    """What a tool answers one call: its text, whether it is a refusal (`isError`), and the
    number of the row it emitted (None when it emitted none); for `Asker.ask`, the number of
    the question asked (None when it was refused)."""

    text: str
    error: bool
    seq: int | None = None
    #: For `Asker.ask`: the life of the task's emitted rows the question is of.
    life: int | None = None
    #: For `Asker.ask`: the text of the answer it handed, the answer's JSON or
    #: `runs.notices.NO_READER` or `NO_ANSWER`; None when it handed none.
    handed: str | None = None


class Emitter:
    """The `emit` tool of one session of a task: the call file's `emits`, the session and the
    attempt whose rows it emits."""

    def __init__(self, call: CallFile, *, session: str, attempt: int, relay: str | None = None) -> None:
        if call.emits is None:
            raise ValueError(f"the call file of {call.key} declares no emitted rows (agent_task(emits=))")
        self.call = call
        self.emits = call.emits
        self.session = session
        self.attempt = attempt
        #: The socket each row goes to the run through, for a launch on a worker; None on the run's host.
        self.relay = relay
        self._model: type[BaseModel] | str | None = None
        # The log, kept by its place: each emit reads only what was appended since the one before.
        self._log = emitted.EmittedLog(call.emits.log)

    @classmethod
    def from_env(cls, env: Mapping[str, str], call: str | os.PathLike[str] | None = None) -> Emitter:
        """The tool of the session `env` names (`server_table`): its call file (`call`, else
        `CONTRAAGENT_CALL`), `CONTRAAGENT_SESSION` and `CONTRAAGENT_ATTEMPT`. `ValueError`
        when one is missing or the call file declares no emitted rows; `OSError` when the
        call file cannot be read."""
        loaded, session, attempt = cls.read_env(env, call)
        return cls(loaded, session=session, attempt=attempt, relay=env.get(envvars.REQUESTS) or None)

    @staticmethod
    def read_env(env: Mapping[str, str], call: str | os.PathLike[str] | None = None) -> tuple[CallFile, str, int]:
        """The call file, the session and the attempt of the session `env` names (`server_table`):
        `ValueError` when one is missing; `OSError` when the call file cannot be read."""
        path = call or env.get(envvars.CALL)
        session, attempt = env.get(envvars.SESSION, ""), env.get(envvars.ATTEMPT, "")
        missing = [name for name, value in ((envvars.CALL, path), (envvars.SESSION, session), (envvars.ATTEMPT, attempt)) if not value]
        if missing:
            verb = "is" if len(missing) == 1 else "are"
            raise ValueError(f"{', '.join(missing)} {verb} unset: contraagent starts this server for a launch")
        if not attempt.isdigit():
            raise ValueError(f"{envvars.ATTEMPT} is {attempt!r}, not a whole number")
        try:
            loaded = CallFile.read(Path(str(path)))
        except ValidationError as exc:
            raise ValueError(f"{path}: not a call file: {exc}") from None
        return loaded, session, int(attempt)

    def tool(self) -> dict[str, Any]:
        """The `emit` tool as `tools/list` lists it: its `inputSchema` the schema of one row."""
        title = "Emit a row"
        return {
            "name": EMIT,
            "title": title,
            "description": (
                "Emit one row of this task's results while you work: call it once for each row, as soon as you have "
                "the row, with the row's fields as the arguments. A row is final once emitted, and the flow that runs "
                "the task receives it at once. It answers the number of the row, or why the row was not emitted."
            ),
            "inputSchema": self.emits.json_schema or {"type": "object"},
            # Each hint said, so an agent that approves a tool by its hints (Codex's `auto`) sees one that
            # destroys nothing and reaches nothing outside.
            "annotations": {
                "title": title,
                "readOnlyHint": False,
                "destructiveHint": False,
                "idempotentHint": False,
                "openWorldHint": False,
            },
        }

    def model(self) -> type[BaseModel] | str:
        """The row's model, imported once; or why it cannot be imported here."""
        if self._model is None:
            ref = self.emits.schema_ref
            if ref is None:
                self._model = (
                    "the model of a row is defined in a script or inside a function, or its module gives its name to "
                    "another object, so no other process can import it"
                )
            else:
                found = imported_schema(ref)
                self._model = found if isinstance(found, type) else f"{ref.module}.{ref.qualname} cannot be imported here: {found}"
        return self._model

    def emit(self, arguments: Any) -> Answer:
        """Emit the row `arguments` (`tools/call`): checked under the row's model, then
        appended to the emitted rows log, as the JSON its model gives (by alias), under the
        cap. Its number, or a refusal that says why. On a worker, the run's answer (`relay`)."""
        if self.relay is not None:
            return relayed(self.relay, {"op": EMIT, "arguments": arguments}, "The row was not emitted", EMIT)
        model = self.model()
        if isinstance(model, str):
            return Answer(f"The row was not emitted: contraagent cannot check the rows of this task ({model}). Emit no more rows.", True)
        try:
            row = model.model_validate_json(json.dumps(arguments, ensure_ascii=False))
        except (ValidationError, TypeError, ValueError) as exc:
            errors = describe_errors(exc) if isinstance(exc, ValidationError) else [str(exc)]
            lines = "\n".join(f"- {error}" for error in errors)
            return Answer(
                "The row was not emitted: it does not match the schema of a row (`emits.json_schema` in the call file):\n"
                f"{lines}\nCorrect the row and call `emit` again.",
                True,
            )
        try:
            seq = self._log.emit(
                row.model_dump(mode="json", by_alias=True),
                max_emitted=self.call.max_emitted,
                attempt=self.attempt,
                session=self.session,
            )
        except OSError as exc:
            return Answer(f"The row was not emitted: contraagent could not write it ({exc}). Call `emit` again with the same row.", True)
        if isinstance(seq, int):
            return Answer(f"Emitted as row {seq}.", False, seq)
        return Answer("The row was not emitted: " + REFUSED[seq].format(cap=self.call.max_emitted), True)


#: The words of each refusal of a question (`runs.emitted.Refusal`), after "The question was not
#: asked: ". `{cap}` is the kind's `max_emitted`, which counts rows and questions together.
ASK_REFUSED: Mapping[emitted.Refusal, str] = {
    "not_begun": "the run takes no questions from this task now. Go on with the task without an answer.",
    "ended": "the run has ended this task, so it answers no more questions. Stop: your work on this task is over.",
    "full": "this task has sent {cap} rows and questions, the most it may (`max_emitted`). Ask no more, and go on with the task.",
}

#: What the tool says of an answer with no value (`runs.notices.NO_READER`, `NO_ANSWER`), after
#: "Your question {number} has no answer: ".
NO_VALUE: Mapping[str, str] = {
    notices.NO_READER: "the flow that runs this task reads none of its questions.",
    notices.NO_ANSWER: "nothing in the run can answer it any more.",
}

#: What the tool says when the question has no answer yet. `{number}` is the question's number.
NOT_YET = (
    "Asked as question {number}. Flow code answers it, but not while this turn goes on. End your turn now: "
    "make no more tool calls and write nothing more. The run resumes this session once the answer came; "
    "then call `ask` again with the same question, and it returns the answer."
)


class Asker:
    """The `ask` tool of one session of a task: the call file's `asks`, the session and the
    attempt whose questions it asks."""

    def __init__(self, call: CallFile, *, session: str, attempt: int, relay: str | None = None) -> None:
        if call.asks is None:
            raise ValueError(f"the call file of {call.key} declares no questions (agent_task(asks=))")
        self.call = call
        self.asks = call.asks
        self.session = session
        self.attempt = attempt
        #: The socket each question goes to the run through, for a launch on a worker; None on the run's host.
        self.relay = relay
        self._model: type[BaseModel] | str | None = None
        # The log, kept by its place: each question reads only what was appended since the one before.
        self._log = emitted.EmittedLog(call.asks.log)

    @classmethod
    def from_env(cls, env: Mapping[str, str], call: str | os.PathLike[str] | None = None) -> Asker:
        """The tool of the session `env` names, as `Emitter.from_env` reads it. `ValueError` when
        one is missing or the call file declares no questions; `OSError` when the call file
        cannot be read."""
        loaded, session, attempt = Emitter.read_env(env, call)
        return cls(loaded, session=session, attempt=attempt, relay=env.get(envvars.REQUESTS) or None)

    def tool(self) -> dict[str, Any]:
        """The `ask` tool as `tools/list` lists it: its `inputSchema` the schema of one question."""
        title = "Ask the flow a question"
        return {
            "name": ASK,
            "title": title,
            "description": (
                "Ask the flow that runs this task one question, with the question's fields as the arguments. The tool "
                "returns at once. When flow code has answered the question, it returns the answer, as JSON that matches "
                "`asks.answers_json_schema` in the call file. Else it says so: then end your turn at once, and when "
                "this session resumes, call `ask` again with the same question to read the answer. The same question "
                "asked again is the same question, never a new one."
            ),
            "inputSchema": self.asks.json_schema or {"type": "object"},
            "annotations": {
                "title": title,
                "readOnlyHint": False,
                "destructiveHint": False,
                "idempotentHint": True,
                "openWorldHint": False,
            },
        }

    def model(self) -> type[BaseModel] | str:
        """The question's model, imported once; or why it cannot be imported here."""
        if self._model is None:
            ref = self.asks.schema_ref
            if ref is None:
                self._model = (
                    "the model of a question is defined in a script or inside a function, or its module gives its name to "
                    "another object, so no other process can import it"
                )
            else:
                found = imported_schema(ref)
                self._model = found if isinstance(found, type) else f"{ref.module}.{ref.qualname} cannot be imported here: {found}"
        return self._model

    def ask(self, arguments: Any) -> Answer:
        """Ask the question `arguments` (`tools/call`), and never wait: checked under the
        question's model, then appended to the emitted rows log, as the JSON its model gives (by
        alias), under the cap; a question with the same JSON as one the life holds is that one.
        When the task's notices log holds the answer to it, the answer is handed to this session
        (`runs.notices.hand_answer`, recorded the first time) and returned: its JSON, said to be
        flow code's answer to the question, or what an answer with no value means (`NO_VALUE`).
        Else the tool tells the agent to end its turn and to ask again once its session resumes
        (`NOT_YET`). A refusal says why. On a worker, the run's answer (`relay`)."""
        if self.relay is not None:
            return relayed(self.relay, {"op": ASK, "arguments": arguments}, "The question was not asked", ASK)
        model = self.model()
        if isinstance(model, str):
            return Answer(f"The question was not asked: contraagent cannot check the questions of this task ({model}).", True)
        try:
            question = model.model_validate_json(json.dumps(arguments, ensure_ascii=False))
        except (ValidationError, TypeError, ValueError) as exc:
            errors = describe_errors(exc) if isinstance(exc, ValidationError) else [str(exc)]
            lines = "\n".join(f"- {error}" for error in errors)
            return Answer(
                "The question was not asked: it does not match the schema of a question (`asks.json_schema` in the call file):\n"
                f"{lines}\nCorrect the question and call `ask` again.",
                True,
            )
        again = "Call `ask` again with the same question."
        try:
            number = self._log.ask(
                question.model_dump(mode="json", by_alias=True),
                max_emitted=self.call.max_emitted,
                attempt=self.attempt,
                session=self.session,
            )
        except OSError as exc:
            return Answer(f"The question was not asked: contraagent could not write it ({exc}). {again}", True)
        if not isinstance(number, int):
            return Answer("The question was not asked: " + ASK_REFUSED[number].format(cap=self.call.max_emitted), True)
        life = self._log.current_life()  # the life that holds it: no life begins while the task runs
        if life is None:
            return Answer("The question was not asked: " + ASK_REFUSED["not_begun"], True)
        try:
            answer = notices.hand_answer(self.asks.notices, self.session, life, number)
        except OSError as exc:
            return Answer(f"Asked as question {number}, and its answer could not be read ({exc}). {again}", True, number, life)
        if answer is None:
            return Answer(NOT_YET.format(number=number), False, number, life)
        if answer.text in NO_VALUE:
            why = NO_VALUE[answer.text]
            text = f"Your question {number} has no answer: {why} Go on with the task without one, and do not ask it again."
            return Answer(text, False, number, life, answer.text)
        text = f"Flow code's answer to your question {number}, as JSON (`asks.answers_json_schema` in the call file):\n{answer.text}"
        return Answer(text, False, number, life, answer.text)


def relayed(path: str, request: dict[str, Any], undone: str, tool: str) -> Answer:
    """The run's answer to a tool's call sent through the socket at `path` (`remote.requests`), for
    a launch on a worker. `undone` begins what the tool says when the call did not reach the run,
    or the run refused it."""
    try:
        reply = sockets.ask(path, request)
    except (OSError, ValueError) as exc:
        return Answer(f"{undone}: contraagent could not reach the run ({exc}). Call `{tool}` again.", True)
    if "refused" in reply:
        why = reply["refused"]
        return Answer(f"{undone}: the run takes no more calls of this launch ({why}). Stop: your work on this task is over.", True)
    return Answer(
        str(reply.get("text", "")),
        bool(reply.get("error")),
        seq=_whole(reply.get("seq")),
        life=_whole(reply.get("life")),
        handed=reply.get("handed") if isinstance(reply.get("handed"), str) else None,
    )


def _whole(value: object) -> int | None:
    """`value` when the reply holds a whole number there, else None."""
    return value if isinstance(value, int) and not isinstance(value, bool) else None


class RequestError(Exception):
    """A request the server answers with a JSON-RPC error."""

    def __init__(self, code: int, message: str, data: Any = None) -> None:
        super().__init__(message)
        self.code = code
        self.data = data


def _server_info() -> dict[str, str]:
    try:
        version = metadata.version("contraagent")
    except metadata.PackageNotFoundError:
        version = "0"
    return {"name": SERVER, "version": version}


class Server:
    """The MCP side of the server: one answer per request (`handle`), none for a notification.
    It serves `emit` with `emitter` and `ask` with `asker`, each when given (`for_call`).
    `legacy` is the revision an `initialize` request selected; None before one."""

    def __init__(self, emitter: Emitter | None = None, asker: Asker | None = None) -> None:
        if emitter is None and asker is None:
            raise ValueError("the server serves `emit`, `ask` or both: give an Emitter or an Asker")
        self.emitter = emitter
        self.asker = asker
        self.legacy: str | None = None

    @classmethod
    def from_env(cls, env: Mapping[str, str], call: str | os.PathLike[str] | None = None) -> Server:
        """The server of the session `env` names (`server_table`): `emit` when its call file
        declares emitted rows, `ask` when it declares questions. `ValueError` when one of the
        session's names is missing or the call file declares neither; `OSError` when the call
        file cannot be read."""
        loaded, session, attempt = Emitter.read_env(env, call)
        if loaded.emits is None and loaded.asks is None:
            raise ValueError(f"the call file of {loaded.key} declares no emitted rows and no questions (agent_task(emits=, asks=))")
        relay = env.get(envvars.REQUESTS) or None
        emitter = Emitter(loaded, session=session, attempt=attempt, relay=relay) if loaded.emits is not None else None
        asker = Asker(loaded, session=session, attempt=attempt, relay=relay) if loaded.asks is not None else None
        return cls(emitter, asker)

    def instructions(self) -> str:
        """What the server tells a client it is for: `INSTRUCTIONS`, then a word of each tool it serves."""
        served = [_TOOL_INSTRUCTIONS[name] for name, tool in ((EMIT, self.emitter), (ASK, self.asker)) if tool is not None]
        return " ".join((INSTRUCTIONS, *served))

    def tools(self) -> list[dict[str, Any]]:
        """The tools it serves, as `tools/list` lists them."""
        return [tool.tool() for tool in (self.emitter, self.asker) if tool is not None]

    def handle(self, message: Any) -> dict[str, Any] | None:
        """The answer to one message as JSON-RPC: a result or an error for a request, None for
        a notification or a response."""
        if not isinstance(message, dict):
            return _error(None, INVALID_REQUEST, "a message is one JSON-RPC object; batches are not taken")
        if "method" not in message:
            return None  # a response: the server sends no request, so it awaits none
        if "id" not in message:
            return None  # a notification (`notifications/initialized`, `notifications/cancelled`): nothing to answer
        ident = message["id"]
        try:
            return {"jsonrpc": "2.0", "id": ident, "result": self._result(message["method"], message.get("params"))}
        except RequestError as exc:
            return _error(ident, exc.code, str(exc), exc.data)
        except Exception as exc:  # a fault of the server's own: the client is told, the server goes on
            traceback.print_exc(file=sys.stderr)
            return _error(ident, INTERNAL_ERROR, f"{type(exc).__name__}: {exc}")

    def _result(self, method: Any, params: Any) -> dict[str, Any]:
        if params is None:
            params = {}
        if not isinstance(params, dict):
            raise RequestError(INVALID_PARAMS, "params must be an object")
        if method == "initialize":
            return self._initialize(params)
        modern = self._modern(params)
        if method == "ping":
            result: dict[str, Any] = {}
        elif method == "server/discover":
            result = {"supportedVersions": list(SUPPORTED), "capabilities": {"tools": {}}, "instructions": self.instructions()}
        elif method == "tools/list":
            result = {"tools": self.tools()}
        elif method == "tools/call":
            result = self._call(params)
        else:
            raise RequestError(METHOD_NOT_FOUND, f"Method not found: {method}")
        if not modern:
            return result
        if method in ("server/discover", "tools/list"):  # cacheable: the revision asks for the hints
            result = {**result, "ttlMs": 0, "cacheScope": "private"}
        return {"resultType": "complete", **result, "_meta": {_SERVER_INFO: _server_info()}}

    def _initialize(self, params: dict[str, Any]) -> dict[str, Any]:
        """The handshake of an earlier revision: the revision asked for when the server knows
        it, else the latest it knows."""
        asked = params.get("protocolVersion")
        self.legacy = asked if asked in LEGACY else LEGACY[0]
        return {
            "protocolVersion": self.legacy,
            "capabilities": {"tools": {"listChanged": False}},
            "serverInfo": _server_info(),
            "instructions": self.instructions(),
        }

    def _modern(self, params: dict[str, Any]) -> bool:
        """Whether a request is answered by the revision `2026-07-28`: its `_meta` names that
        version. A request that names another version the server does not know, or names none
        before an `initialize`, raises `RequestError`."""
        meta = params.get("_meta")
        version = meta.get(_VERSION) if isinstance(meta, dict) else None
        if version == MODERN:
            if not isinstance(meta, dict) or not isinstance(meta.get(_CAPABILITIES), dict):
                raise RequestError(INVALID_PARAMS, f"_meta must hold {_CAPABILITIES}")
            return True
        if version is not None and version not in LEGACY:
            raise RequestError(UNSUPPORTED_VERSION, "Unsupported protocol version", {"supported": list(SUPPORTED), "requested": version})
        if version is None and self.legacy is None:
            raise RequestError(INVALID_PARAMS, f"no protocol version: name it in _meta {_VERSION}, or send initialize first")
        return False

    def _call(self, params: dict[str, Any]) -> dict[str, Any]:
        name = params.get("name")
        arguments = params.get("arguments")
        arguments = arguments if arguments is not None else {}
        if name == EMIT and self.emitter is not None:
            answer = self.emitter.emit(arguments)
        elif name == ASK and self.asker is not None:
            answer = self.asker.ask(arguments)
        else:
            raise RequestError(INVALID_PARAMS, f"Unknown tool: {name}")
        return {"content": [{"type": "text", "text": answer.text}], "isError": answer.error}


def _error(ident: Any, code: int, message: str, data: Any = None) -> dict[str, Any]:
    error: dict[str, Any] = {"code": code, "message": message}
    if data is not None:
        error["data"] = data
    return {"jsonrpc": "2.0", "id": ident, "error": error}


def serve(server: Server, lines: Iterable[bytes], out: BinaryIO) -> None:
    """Answer each message of `lines` (one JSON-RPC message per line) on `out`, one per line,
    until the lines end: the client closed the server's standard input."""
    for raw in lines:
        line = raw.strip()
        if not line:
            continue
        try:
            message = json.loads(line)
        except ValueError as exc:
            answer: dict[str, Any] | None = _error(None, PARSE_ERROR, f"Parse error: {exc}")
        else:
            answer = server.handle(message)
        if answer is not None:
            out.write(json.dumps(answer, ensure_ascii=False, separators=(",", ":")).encode("utf-8") + b"\n")
            out.flush()


def main(call: str | None = None, env: Mapping[str, str] | None = None) -> int:
    """`contraagent call serve`: serve the tools of the session the environment names
    (`Server.from_env`) on standard input and output until standard input closes. 2, with the
    reason on standard error, when the session or its call file cannot be read."""
    try:
        server = Server.from_env(os.environ if env is None else env, call)
    except (OSError, ValueError) as exc:
        sys.stderr.write(f"contraagent call serve: {exc}\n")
        return 2
    sys.stdout.flush()
    channel = os.fdopen(os.dup(sys.stdout.fileno()), "wb")
    os.dup2(sys.stderr.fileno(), sys.stdout.fileno())  # what anything else writes goes to standard error
    with channel:
        serve(server, sys.stdin.buffer, channel)
    return 0
