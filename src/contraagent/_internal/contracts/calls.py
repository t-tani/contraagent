"""Call files: how a run hands one agent task its parameters and its output contract.

An agent task's *procedure* lives in its plugin (the role's `agents/<role>.md`,
skills, hooks); what changes per task is data. The runner writes that data to
`runs/<run>/calls/<key>.json` and the prompt says only "carry out this call":

    {"key": "summarize-alpha", "kind": "summarize", "unit": "alpha",
     "params": {"path": "in/alpha.md"},
     "params_json_schema": {"title": "SummarizeParams", "type": "object", "properties": {...}},
     "output": {"path": ".../out/summarize/alpha.json", "format": "json", "from": "file",
                "json_schema": {...}, "schema_ref": {...}, "commands": [...], "preserve": [...]},
     "emits": {"log": ".../emitted/summarize-alpha.jsonl", "json_schema": {...},
               "schema_ref": {...}},
     "asks": {"log": ".../emitted/summarize-alpha.jsonl", "notices": ".../notices/summarize-alpha.jsonl",
              "json_schema": {...}, "schema_ref": {...}, "answers_json_schema": {...}},
     "max_emitted": 20}

The same file is what the plugin's Stop hook reads (`contraagent call validate`,
found through `CONTRAAGENT_CALL`), so the agent checks its output against the
same schema and the same command validators the runner checks after the launch.
`emits` is there for a task whose kind emits rows while it runs (`agent_task(emits=)`):
contraagent's own MCP server (`contraagent call serve`, `contracts.mcp_server`) reads it
to check each row the agent emits through its `emit` tool and to append it to the log.
`asks` is there for a task whose kind asks flow code questions (`agent_task(asks=)`): the same
server reads it to check each question the agent asks through its `ask` tool, to append it to
the emitted rows log, and to read flow code's answer from the task's notices log.
"""

from __future__ import annotations

import importlib
import json
import os
import sys
from collections.abc import Collection, Sequence
from pathlib import Path
from typing import Any, ClassVar, Literal

from pydantic import AliasChoices, BaseModel, ConfigDict, Field

from contraagent._internal.backends.launch import Launch
from contraagent._internal.contracts.contract import Check, OutputContract, check_file, correction_prompt
from contraagent._internal.contracts.rows import row_of, rows_file
from contraagent._internal.contracts.validators import CommandValidator
from contraagent._internal.dispatch.identity import found_by_name
from contraagent._internal.dispatch.records import RecordModel
from contraagent._internal.platform import envvars
from contraagent._internal.runs import emitted, notices
from contraagent._internal.runs.emitted import Asked, Emitted
from contraagent._internal.runs.files import read_document, write_document


class SchemaRef(RecordModel):
    """Where the output schema can be imported from, so a hook validates with pydantic itself."""

    module: str
    qualname: str
    search_path: str | None = None


class CallOutput(RecordModel):
    model_config: ClassVar[ConfigDict] = ConfigDict(serialize_by_alias=True)

    path: str
    #: `json`: one JSON document; `text`: any text; `jsonl`: rows, one JSON object per line,
    #: each meeting `json_schema` (`Rows`).
    format: Literal["json", "text", "jsonl"] = "json"
    #: `file`: the agent writes the output to `path`. `message`: its final message is the
    #: output, which the runner writes to `path` and checks there (`agent_task(output_from=)`).
    from_: Literal["file", "message"] = Field("file", validation_alias=AliasChoices("from", "from_"), serialization_alias="from")
    #: The output's JSON Schema; for rows, that of one line.
    json_schema: dict[str, Any] = Field(default_factory=dict)
    #: The model to import: the output's; for rows, the model of one line.
    schema_ref: SchemaRef | None = None
    #: Command validators (`validators.CommandValidator.to_dict()`); Python validators run in the runner only.
    commands: list[dict[str, Any]] = Field(default_factory=list)
    #: JSON pointers to the parts of the file the agent must keep as they are
    #: (`agent_task(preserve=)`): `*` is every member.
    preserve: list[str] = Field(default_factory=list)


class CallEmits(RecordModel):
    """The rows a task emits while it runs (`agent_task(emits=)`): what the `emit` tool of
    contraagent's MCP server checks each one against, where it appends it, and how many a
    life of the task may hold."""

    #: The task's emitted rows log (`runs.emitted`, `emitted/<key>.jsonl`), absolute: the `emit`
    #: tool appends to it; the agent never writes it.
    log: str
    #: The JSON Schema of one row, the `emit` tool's `inputSchema`.
    json_schema: dict[str, Any] = Field(default_factory=dict)
    #: The row's model to import, which checks each row; None when it cannot be imported
    #: from another process (`schema_ref_of`), and then no row is emitted.
    schema_ref: SchemaRef | None = None


class CallAsks(RecordModel):
    """The questions a task's coding agent asks flow code while it runs (`agent_task(asks=)`):
    what the `ask` tool of contraagent's MCP server checks each one against, where it appends it
    and reads its answer, and the schema of an answer. The cap is the call file's `max_emitted`."""

    #: The task's emitted rows log (`runs.emitted`, `emitted/<key>.jsonl`), absolute: the `ask`
    #: tool appends each question to it; the agent never writes it.
    log: str
    #: The task's notices log (`runs.notices`, `notices/<key>.jsonl`), absolute: the `ask` tool
    #: reads flow code's answer from it.
    notices: str
    #: The JSON Schema of one question, the `ask` tool's `inputSchema`.
    json_schema: dict[str, Any] = Field(default_factory=dict)
    #: The question's model to import, which checks each question; None when it cannot be
    #: imported from another process (`schema_ref_of`), and then no question is asked.
    schema_ref: SchemaRef | None = None
    #: The JSON Schema of one answer, which the `ask` tool tells the agent.
    answers_json_schema: dict[str, Any] = Field(default_factory=dict)


class CallFile(RecordModel):
    """One agent task's call: who it is, what it is given, what it must leave behind."""

    version: int = 1
    run: str
    #: The task's key (`Task.key`).
    key: str
    kind: str
    unit: str = ""
    #: The task's params as JSON: the fields of its params model's instance, by name.
    params: dict[str, Any] = Field(default_factory=dict)
    #: The JSON Schema of its params model, each field's description and constraints in it;
    #: an object with no properties for a task that takes no params.
    params_json_schema: dict[str, Any] = Field(default_factory=dict)
    output: CallOutput | None = None
    #: The task's working directory: where its command validators run, in the runner and in the hook.
    cwd: str = ""
    #: The rows it emits while it runs, for a kind that declares them (`agent_task(emits=)`); None for any other.
    emits: CallEmits | None = None
    #: The questions it asks flow code while it runs, for a kind that declares them (`agent_task(asks=)`); None for any other.
    asks: CallAsks | None = None
    #: The most rows and questions together a life of the task may hold (its kind's `max_emitted`),
    #: which the `emit` and `ask` tools share; None: no cap.
    max_emitted: int | None = None

    def write(self, path: Path) -> Path:
        path = Path(path)
        path.parent.mkdir(parents=True, exist_ok=True)
        return write_document(path, self.model_dump_json(indent=2) + "\n")

    @classmethod
    def read(cls, path: Path) -> CallFile:
        return cls.model_validate_json(read_document(path))

    @staticmethod
    def path_of(launch: Launch) -> Path | None:
        """The call file a launch hands its agent (`CONTRAAGENT_CALL` in its environment);
        None for a launch with none (a preflight's probe)."""
        path = launch.env.get(envvars.CALL)
        return Path(path) if path else None


def schema_ref_of(schema: type[BaseModel]) -> SchemaRef | None:
    """How to import `schema` again from another process, or None when it cannot be. A rows
    file's schema (`RowsFile`) is imported by its row: the call file says the format.

    A schema defined in a script (`__main__`) or inside a function has no import
    path, nor has one that its module's name for it does not give back (`found_by_name`): a
    name the module binds again to another model, or a model `create_model` made under a name
    a class of its own has. Another process would import the other model. The hook then
    checks the JSON Schema's shape only through the runner, after the turn.
    """
    schema = row_of(schema)
    module = sys.modules.get(schema.__module__)
    if schema.__module__ == "__main__" or module is None or not found_by_name(schema):
        return None
    search_path = None
    file = getattr(module, "__file__", None)
    if file:
        # The directory the top-level package (or the module itself) sits in.
        depth = schema.__module__.count(".")
        search_path = str(Path(file).resolve().parents[depth])
    return SchemaRef(module=schema.__module__, qualname=schema.__qualname__, search_path=search_path)


def import_schema(ref: SchemaRef) -> type[BaseModel] | None:
    """The schema a `SchemaRef` names, or None when it cannot be imported here
    (`imported_schema` says why). Its `search_path` goes first on `sys.path`, as the directory
    of a script `python` runs does, and stays there: a validator of the schema may import a
    neighbour of its module when it runs. This runs in the hook's own short process, or in
    contraagent's MCP server, so no other code shares that path."""
    found = imported_schema(ref)
    return found if isinstance(found, type) else None


def imported_schema(ref: SchemaRef) -> type[BaseModel] | str:
    """The schema a `SchemaRef` names (`import_schema`), or why it cannot be imported here."""
    if ref.search_path and ref.search_path not in sys.path:
        sys.path.insert(0, ref.search_path)
    try:
        obj: Any = importlib.import_module(ref.module)
        for part in ref.qualname.split("."):
            obj = getattr(obj, part)
    except Exception as exc:  # the runner's own check is the backstop
        return f"{type(exc).__name__}: {exc}"
    if isinstance(obj, type) and issubclass(obj, BaseModel):
        return obj
    return f"{ref.module}.{ref.qualname} is not a pydantic model"


def call_prompt(call_path: Path, call: CallFile, instructions: str = "") -> str:
    """The prompt of an agent task: a fixed protocol, no task knowledge.

    What to do is the plugin's (its role and skills); what to do it *with* is
    the call file's. `instructions` is the escape hatch for a task without a plugin.
    """
    unit = f" for unit `{call.unit}`" if call.unit else ""
    lines = [
        f"Task call: `{call.kind}`{unit}.",
        "",
        f"The call file `{call_path.as_posix()}` holds your parameters (`params`) and the output "
        "you must leave behind (`output`); `params_json_schema` says what each parameter is. "
        "Read it first, then carry out the task as your instructions describe.",
    ]
    if call.output is not None:
        what = {
            "json": "one JSON document matching `output.json_schema` exactly (no prose, no code fences)",
            "jsonl": "JSON Lines: one JSON object per line, each matching `output.json_schema` exactly (no prose, "
            "no code fences, no [ ] around them)",
        }.get(call.output.format, "the document the task asks for")
        if call.output.from_ == "message":
            lines += [
                "",
                f"Your final message is the output: end with {what}, as your whole message, "
                "and write no file. It is checked after you stop; if the check fails you will "
                "be sent the errors, so reply again with the corrected output.",
            ]
        else:
            lines += [
                "",
                f"Write {what} to `{call.output.path}`. It is checked when you stop; if the "
                "check fails you will be sent the errors, so fix the file and stop again.",
            ]
            if call.output.format == "jsonl":
                lines += [
                    "",
                    "Add each row to the end of the file as soon as you have it, one line at a time, "
                    "instead of writing the whole file at the end.",
                ]
        if call.output.preserve and call.output.from_ == "file":
            kept = ", ".join(f"`{p}`" for p in call.output.preserve)
            lines += [
                "",
                f"The file may already hold values you must keep exactly as they are: {kept} "
                "(JSON pointers; `*` is every member of an array or object). Read the file first, "
                "keep those values, and fill in the rest.",
            ]
    if call.emits is not None:
        lines += ["", emits_protocol(call)]
    if call.asks is not None:
        lines += ["", asks_protocol(call)]
    if instructions:
        lines = [instructions.rstrip(), "", *lines]
    return "\n".join(lines)


def emits_protocol(call: CallFile) -> str:
    """What the prompt of a task whose kind emits rows (`call.emits`) says of them: how and
    when to emit each one, what a refusal means, and the cap."""
    cap = call.max_emitted
    text = (
        "While you work, emit the rows of this task through the `emit` tool of the MCP server `contraagent`: "
        "call it once for each row, as soon as you have the row, with the row's fields as the tool's arguments "
        "(`emits.json_schema` in the call file is the schema of one row). The flow that runs this task receives "
        "each row at once. A row is final once emitted: it cannot be changed or taken back, so emit a row only "
        "when you are sure of it, and never emit the same row twice. The tool answers the number of the row. "
        "When it refuses a row, it says why: correct a row that does not match the schema and emit it again; "
        "after any other refusal, emit no more rows."
    )
    if cap is not None and call.asks is None:
        text += f" This task may emit {cap} {'row' if cap == 1 else 'rows'} at most."
    elif cap is not None:
        text += f" This task may emit rows and ask questions {cap} {'time' if cap == 1 else 'times'} at most, together."
    if call.output is not None:
        text += " The rows do not take the place of the output: leave the output as well."
    return text


def asks_protocol(call: CallFile) -> str:
    """What the prompt of a task whose kind asks flow code questions (`call.asks`) says of them:
    how to ask, that the tool never waits, what to do when it says the answer has not come, and
    the cap."""
    cap = call.max_emitted
    text = (
        "When you need the flow that runs this task to answer a question, ask it through the `ask` tool of the MCP "
        "server `contraagent`, with the question's fields as the tool's arguments (`asks.json_schema` in the call "
        "file is the schema of one question, `asks.answers_json_schema` that of an answer). The tool returns at "
        "once. When the answer has come, it returns the answer. When it has not, end your turn at once, without "
        "finishing the task: the run resumes this session once the answer comes, and you then call `ask` again "
        "with the same question to read it. When the tool says a question has no answer, go on without one."
    )
    if cap is not None and call.emits is None:  # else `emits_protocol` says the cap they share
        text += f" This task may ask {cap} {'question' if cap == 1 else 'questions'} at most."
    return text


def unanswered(call: CallFile, given: Collection[int] = ()) -> int | None:
    """The number of the first question of the task's current life of emitted rows whose answer
    no session of the life was handed (the notices log's `answered` rows), but for those in
    `given`: the question a session that ended its turn waits for, whichever session of the life
    asked it. Its answer may be in the log already, appended after the tool `ask` told the agent
    to end its turn: the queue then wakes the task at once. `given` holds the questions whose
    answer round the attempt already gave, so that an agent that does not read an answer does not
    wait for it again. None when there is none, when the call file declares no questions, when
    the current life ended, or when a log cannot be read."""
    if call.asks is None:
        return None
    try:
        log = emitted.EmittedLog(call.asks.log)
        life = log.current_life()
        if life is None or log.complete(life):
            return None
        asked = [a.number for a in log.asks_of(life) if a.number not in given]
        held = notices.read(call.asks.notices) if asked else None
    except (OSError, ValueError):
        return None
    if held is None or held.closed:
        return None
    handed = {a.number for a in held.answered}
    for number in asked:
        answer = held.answer_of(life, number)
        if answer is None or answer.number not in handed:
            return number
    return None


def cost_words(usd: float) -> str:
    """What the first prompt of a session says of its cost cap, `usd`: the launch's own
    `max_budget_usd`, lowered to what the task may still spend (`max_spend_usd`) and to what
    the session reserved of the run spend cap (`max_run_spend_usd`)."""
    return (
        f"This session may spend at most {usd:.4g} USD of API cost; it is stopped once it spends more, so do the most important work first."
    )


#: How the rows a new session is told of begin (`told_words`).
TOLD_HEADING = "Rows this task emitted before this session started"
#: How many characters of rows a new session is told at most (`told_words`): the latest rows
#: that fit, so that a long life does not make every later prompt longer without bound.
TOLD_CHARS = 16_000


def told_words(told: Sequence[Emitted], budget: int = TOLD_CHARS) -> str:
    """What a new session of a task (a fresh hop or attempt) is told, after its prompt, of the
    rows the task emitted so far in its current life (`runs.emitted.told`): each row with its
    number, so that it emits none of them again; '' for none. The rows take `budget` characters
    at most, the latest that fit; when some do not, it says how many rows the life holds and
    that every one of them is in the log the call file names (`emits.log`), which the agent
    reads."""
    if not told:
        return ""
    lines = [f"row {row.seq}: {json.dumps(row.row, ensure_ascii=False)}" for row in told]
    shown: list[str] = []
    used = 0
    for line in reversed(lines):
        if used + len(line) + 1 > budget:
            break
        shown.insert(0, line)
        used += len(line) + 1
    final = "They are final: do not emit them again, and emit only rows that are not among them."
    if len(shown) == len(lines):
        head = f"{TOLD_HEADING}: an earlier session of this task emitted them, and the flow has them. {final}"
    else:
        life = told[0].life
        where = (
            "Every one of them is in the log that `emits.log` in the call file names, one JSON object per line: "
            f'the rows of this life are its lines with `"life": {life}` that hold a `"row"`, numbered by `"seq"`. '
            "Read them there before you emit a row."
        )
        last = f"the last {len(shown)} of them follow" if shown else "none of them fits here"
        head = (
            f"{TOLD_HEADING}: an earlier session of this task emitted {len(lines)} rows, and the flow has them. "
            f"{final} {where} Of the rows, {last}."
        )
    return "\n".join([head, *shown])


#: How the questions a new session is told of begin (`told_asks_words`).
TOLD_ASKS_HEADING = "Questions this task asked before this session started"


def told_asks_words(asks: Sequence[Asked], answers: Sequence[notices.Notice]) -> str:
    """What a new session of a task (a fresh hop or attempt, or a session that could not be
    resumed) is told, after its prompt, of the questions the task asked so far in its current
    life (`runs.emitted.told_asks`) and of the answers handed to them (`runs.notices.told_answers`):
    each question with its number, and the answer handed to it when there is one; '' for none.
    A question with no answer handed is asked again with the same JSON, which is that question,
    never a new one."""
    if not asks:
        return ""
    handed = {n.answers[1]: n.text for n in answers if n.answers is not None}
    lines = []
    for a in asks:
        line = f"question {a.number}: {json.dumps(a.question, ensure_ascii=False)}"
        text = handed.get(a.number)
        if text is None:
            line += " (no answer read yet: call `ask` with this same question to read its answer)"
        elif text in (notices.NO_READER, notices.NO_ANSWER):
            line += " (it has no answer: go on without one)"
        else:
            line += f" answered: {text}"
        lines.append(line)
    head = f"{TOLD_ASKS_HEADING}: an earlier session of this task asked them. Do not ask them again for another answer."
    return "\n".join([head, *lines])


def inline_prompt(call: CallFile, instructions: str = "") -> str:
    """The prompt of a light launch (`agent_task(tools=())`): the agent has no tool to read
    a call file with, so the call is in the prompt itself: its params as JSON with their
    JSON Schema and, for a JSON output, its JSON Schema. Its final message is the output."""
    unit = f" for unit `{call.unit}`" if call.unit else ""
    params = json.dumps(call.params, ensure_ascii=False, indent=1)
    lines = [f"Task call: `{call.kind}`{unit}.", "", "Your parameters:", "```json", params, "```"]
    if call.params_json_schema.get("properties"):
        described = json.dumps(call.params_json_schema, ensure_ascii=False, indent=1)
        lines += ["", "What each parameter is, as a JSON Schema:", "```json", described, "```"]
    out = call.output
    if out is not None and out.format in ("json", "jsonl"):
        schema = json.dumps(out.json_schema, ensure_ascii=False, indent=1)
        what = (
            "one JSON document matching this JSON Schema exactly"
            if out.format == "json"
            else "JSON Lines, one JSON object per line, each matching this JSON Schema exactly"
        )
        lines += [
            "",
            f"Your final message is the output: {what}, as your whole message, with no prose and no code fences around it.",
            "```json",
            schema,
            "```",
        ]
    elif out is not None:
        lines += ["", "Your final message is the output: the document the task asks for, as your whole message."]
    lines += [
        "",
        "It is checked after you reply; if the check fails you will be sent the errors, so reply again with the corrected output.",
    ]
    if instructions:
        lines = [instructions.rstrip(), "", *lines]
    return "\n".join(lines)


def validate_call(call_path: str | Path | None = None, stdin_text: str = "", env: dict | None = None) -> tuple[int, str]:
    """What a plugin's Stop hook runs. Returns (exit_code, message).

    Exit 2 with the errors tells the coding agent to keep going and fix the
    file in the same turn: a correction. `stop_hook_active` (this hook already blocked once)
    ends the loop: the runner checks again after the turn and resumes the
    session if it must. So does `CONTRAAGENT_CORRECTIONS_LEFT` at 0 (the task's
    `max_corrections` are spent): the runner's check then ends the task. So does a task whose
    life holds a question whose answer no session was handed (`unanswered`): its session ends its
    turn to wait for the answer, or to be handed it in an answer round, and its output is checked
    once a session ends its work. Freshness and
    the parts to keep (`output.preserve`) are the runner's to judge; the hook sees no "before".
    """
    env = dict(os.environ if env is None else env)
    try:
        if json.loads(stdin_text or "{}").get("stop_hook_active"):
            return 0, ""
    except ValueError:
        pass
    if env.get(envvars.CORRECTIONS_LEFT, "").strip() == "0":
        return 0, ""
    path = call_path or env.get(envvars.CALL)
    if not path:
        return 0, f"no call file ({envvars.CALL} is unset): nothing to check"
    call = CallFile.read(Path(path))
    if call.output is None or call.output.from_ == "message":
        return 0, ""  # an output in the final message exists only after the turn: the runner checks it
    if unanswered(call) is not None:
        return 0, ""  # the task waits for an answer, or its session was not handed one yet: its output comes after it
    out = call.output
    schema = None
    if out.format in ("json", "jsonl") and out.schema_ref is not None:
        schema = import_schema(out.schema_ref)
        if schema is None:
            return 0, (f"cannot import {out.schema_ref.module}.{out.schema_ref.qualname} here; the runner checks the output after the turn")
        if out.format == "jsonl":
            schema = rows_file(schema)
    commands = tuple(CommandValidator.from_dict(c) for c in out.commands)
    contract = OutputContract(Path(out.path), schema, fresh=False, validators=commands)
    cwd = Path(call.cwd) if call.cwd else None
    chk = check_file(Path(out.path), schema, validators=commands, params=call.params, call=Path(path), cwd=cwd)
    if chk.ok and out.format == "json" and schema is None:
        # No importable schema (defined in a script): at least the JSON must parse.
        try:
            json.loads(Path(out.path).read_text(encoding="utf-8"))
        except ValueError as exc:
            chk = Check(Path(out.path), False, [f"{out.path}: not valid JSON: {exc}"])
    if chk.ok:
        return 0, ""
    return 2, correction_prompt([contract], [chk])
