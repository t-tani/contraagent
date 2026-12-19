"""The rows an agent task emits while it runs (`agent_task(emits=)`): the declaration,
contraagent's own MCP server and its `emit` tool (`contraagent call serve`), its place among
the MCP servers of each coding agent's launch, what the agent is told, `contraagent check`,
and the stub agent's emitted rows."""

import dataclasses
import json
import os
import subprocess
import sys
import tomllib
from pathlib import Path

import pytest
from pydantic import BaseModel, Field, RootModel

from contraagent import ConfigError, Pipeline, PluginError, agent_task
from contraagent._internal.backends.agy.backend import server_name
from contraagent._internal.contracts import mcp_server
from contraagent._internal.contracts.calls import (
    TOLD_CHARS,
    CallAsks,
    CallEmits,
    CallFile,
    SchemaRef,
    call_prompt,
    schema_ref_of,
    told_words,
)
from contraagent._internal.contracts.mcp_server import EMIT_TOOL, MODERN, SERVER, Emitter, Server
from contraagent._internal.platform import envvars
from contraagent._internal.runs import emitted
from contraagent._internal.runs.emitted import Emitted
from contraagent.backends import AgyBackend, ClaudeBackend, CodexBackend, Launch, OmpBackend, OpencodeBackend, PiBackend
from contraagent.config import PipelineConfig
from contraagent.plugins import new_plugin
from contraagent.testing import StubAgent, fails, writes, writes_example, writes_nothing


class Finding(BaseModel):
    id: str = Field(description="the name the agent gives what it found", examples=["f-{unit}"])
    where: str
    score: int = Field(0, ge=0)


class Report(BaseModel):
    count: int


class Listed(RootModel[list[str]]):
    pass


def _call(tmp_path: Path, *, cap: int | None = None, key: str = "survey-alpha", ref: SchemaRef | None = None) -> CallFile:
    """A call file of a task that emits `Finding` rows, its log under `tmp_path`, written there."""
    call = CallFile(
        run="r",
        key=key,
        kind="survey",
        unit="alpha",
        emits=CallEmits(
            log=str(emitted.path_of(tmp_path, key)),
            json_schema=Finding.model_json_schema(),
            schema_ref=ref or schema_ref_of(Finding),
        ),
        max_emitted=cap,
    )
    call.write(tmp_path / "calls" / f"{key}.json")
    return call


def _begun(log: str | Path) -> None:
    """Begin a life of the task, unless its current life is still open, as a run does as the
    task first starts in an invocation: for the tool on its own, with no run around it, the
    life after the current one."""
    life = emitted.current_life(log)
    if life is None or emitted.complete(log, life):
        emitted.begin(log, "", 0 if life is None else life + 1)


def _modern(method: str, ident: object = 1, **params: object) -> dict:
    meta = {"io.modelcontextprotocol/protocolVersion": MODERN, "io.modelcontextprotocol/clientCapabilities": {}}
    return {"jsonrpc": "2.0", "id": ident, "method": method, "params": {**params, "_meta": meta}}


def _legacy(method: str, ident: object = 1, **params: object) -> dict:
    return {"jsonrpc": "2.0", "id": ident, "method": method, "params": params}


def _initialized(server: Server, version: str = "2025-06-18") -> dict:
    answer = server.handle(_legacy("initialize", 0, protocolVersion=version, capabilities={}, clientInfo={"name": "t", "version": "1"}))
    assert answer is not None
    assert server.handle({"jsonrpc": "2.0", "method": "notifications/initialized"}) is None
    return answer["result"]


def _text(answer: dict | None) -> tuple[str, bool]:
    assert answer is not None and "result" in answer, answer
    [content] = answer["result"]["content"]
    return content["text"], answer["result"]["isError"]


# --- the server ---------------------------------------------------------------------


def test_an_initialize_selects_an_earlier_revision_and_lists_the_one_tool(tmp_path):
    server = Server(Emitter(_call(tmp_path), session="0.a", attempt=0))
    result = _initialized(server)
    assert result["protocolVersion"] == "2025-06-18" and result["capabilities"] == {"tools": {"listChanged": False}}
    assert result["serverInfo"]["name"] == SERVER
    # A revision the server does not know: the latest earlier one it does.
    assert _initialized(Server(Emitter(_call(tmp_path), session="0.a", attempt=0)), "2099-01-01")["protocolVersion"] == "2025-11-25"
    answer = server.handle(_legacy("tools/list", 2))
    assert answer is not None
    [tool] = answer["result"]["tools"]
    assert tool["name"] == "emit" and tool["inputSchema"] == Finding.model_json_schema()
    assert tool["annotations"]["destructiveHint"] is False and tool["annotations"]["openWorldHint"] is False
    assert "resultType" not in answer["result"]  # an earlier revision's result has none


def test_a_request_of_the_modern_revision_is_answered_statelessly(tmp_path):
    server = Server(Emitter(_call(tmp_path), session="0.a", attempt=0))
    discover = server.handle(_modern("server/discover", "d"))
    assert discover is not None
    result = discover["result"]
    assert result["resultType"] == "complete" and MODERN in result["supportedVersions"] and result["capabilities"] == {"tools": {}}
    assert result["_meta"]["io.modelcontextprotocol/serverInfo"]["name"] == SERVER and result["ttlMs"] == 0
    listed = server.handle(_modern("tools/list", 2))
    assert listed is not None and listed["result"]["resultType"] == "complete" and listed["result"]["cacheScope"] == "private"
    assert [t["name"] for t in listed["result"]["tools"]] == ["emit"]
    _begun(emitted.path_of(tmp_path, "survey-alpha"))
    called = server.handle(_modern("tools/call", 3, name="emit", arguments={"id": "a", "where": "x"}))
    assert called is not None and called["result"]["resultType"] == "complete"
    assert _text(called) == ("Emitted as row 0.", False)
    # A version it does not know, a request with no version before any initialize, no capabilities.
    unknown = server.handle({**_modern("tools/list", 4), "params": {"_meta": {"io.modelcontextprotocol/protocolVersion": "1900-01-01"}}})
    assert unknown is not None and unknown["error"]["code"] == -32022
    assert unknown["error"]["data"] == {"supported": list(mcp_server.SUPPORTED), "requested": "1900-01-01"}
    bare = server.handle(_legacy("tools/list", 5))
    assert bare is not None and bare["error"]["code"] == -32602
    no_caps = {**_modern("tools/list", 6), "params": {"_meta": {"io.modelcontextprotocol/protocolVersion": MODERN}}}
    answer = server.handle(no_caps)
    assert answer is not None and answer["error"]["code"] == -32602


def test_a_row_that_checks_is_numbered_and_appended_as_its_session_s(tmp_path):
    server = Server(Emitter(_call(tmp_path), session="1.b2c3d4", attempt=1))
    _initialized(server)
    log = emitted.path_of(tmp_path, "survey-alpha")
    _begun(log)
    first = server.handle(_legacy("tools/call", 1, name="emit", arguments={"id": "a", "where": "x"}))
    second = server.handle(_legacy("tools/call", 2, name="emit", arguments={"id": "b", "where": "y", "score": "3"}))
    assert _text(first) == ("Emitted as row 0.", False) and _text(second) == ("Emitted as row 1.", False)
    rows = emitted.rows_of(log, 0)
    # The row as its model gives it: defaults filled in, values as the model holds them.
    assert [r.row for r in rows] == [{"id": "a", "where": "x", "score": 0}, {"id": "b", "where": "y", "score": 3}]
    assert {(r.attempt, r.session) for r in rows} == {(1, "1.b2c3d4")}


def test_a_row_that_does_not_check_is_refused_with_what_is_wrong(tmp_path):
    server = Server(Emitter(_call(tmp_path), session="0.a", attempt=0))
    _initialized(server)
    log = emitted.path_of(tmp_path, "survey-alpha")
    _begun(log)
    text, error = _text(server.handle(_legacy("tools/call", 1, name="emit", arguments={"id": "a", "score": -1})))
    assert error and text.startswith("The row was not emitted: it does not match the schema of a row")
    assert "- where: Field required" in text and "- score: Input should be greater than or equal to 0" in text
    assert text.endswith("Correct the row and call `emit` again.")
    text, error = _text(server.handle(_legacy("tools/call", 2, name="emit", arguments=["a"])))
    assert error and "does not match the schema" in text
    assert emitted.rows_of(log, 0) == []


@pytest.mark.parametrize("refusal", ["not_begun", "ended", "full"])
def test_a_row_the_log_refuses_is_answered_in_words_the_agent_can_act_on(tmp_path, refusal):
    server = Server(Emitter(_call(tmp_path, cap=1), session="0.a", attempt=0))
    _initialized(server)
    log = emitted.path_of(tmp_path, "survey-alpha")
    if refusal != "not_begun":
        emitted.begin(log, "", 0)
    if refusal == "full":
        first = server.handle(_legacy("tools/call", 1, name="emit", arguments={"id": "a", "where": "x"}))
        assert _text(first) == ("Emitted as row 0.", False)
    if refusal == "ended":
        emitted.finish(log)
    text, error = _text(server.handle(_legacy("tools/call", 2, name="emit", arguments={"id": "b", "where": "y"})))
    assert error and text == "The row was not emitted: " + mcp_server.REFUSED[refusal].format(cap=1)
    assert {"not_begun": "go on with the task", "ended": "Stop", "full": "most it may"}[refusal] in text
    assert len(emitted.rows_of(log, 0)) == (1 if refusal == "full" else 0)


def test_a_model_that_cannot_be_imported_refuses_every_row(tmp_path):
    call = _call(tmp_path, ref=SchemaRef(module="no_such_module_here", qualname="Finding"))
    emitted.begin(call.emits.log if call.emits is not None else "", "", 0)
    answer = Emitter(call, session="0.a", attempt=0).emit({"id": "a", "where": "x"})
    assert answer.error and answer.seq is None
    assert "no_such_module_here.Finding cannot be imported here" in answer.text and "Emit no more rows" in answer.text
    unimportable = CallFile(run="r", key="k", kind="k", emits=CallEmits(log=str(tmp_path / "k.jsonl"), schema_ref=None))
    answer = Emitter(unimportable, session="0.a", attempt=0).emit({})
    assert answer.error and "defined in a script or inside a function" in answer.text
    assert emitted.rows_of(call.emits.log if call.emits is not None else "", 0) == []
    with pytest.raises(ValueError, match="declares no emitted rows"):
        Emitter(CallFile(run="r", key="k", kind="k"), session="0.a", attempt=0)


def test_what_is_not_a_request_is_answered_as_json_rpc_says(tmp_path):
    server = Server(Emitter(_call(tmp_path), session="0.a", attempt=0))
    _initialized(server)
    unknown_tool = server.handle(_legacy("tools/call", 1, name="ask", arguments={}))
    assert unknown_tool is not None and unknown_tool["error"] == {"code": -32602, "message": "Unknown tool: ask"}
    no_method = server.handle(_legacy("resources/list", 2))
    assert no_method is not None and no_method["error"]["code"] == -32601
    assert server.handle({"jsonrpc": "2.0", "method": "notifications/cancelled", "params": {"requestId": 1}}) is None
    assert server.handle({"jsonrpc": "2.0", "id": 9, "result": {}}) is None  # a response: the server sent no request
    batch = server.handle([_legacy("ping", 3)])
    assert batch is not None and batch["error"]["code"] == -32600
    ping = server.handle(_legacy("ping", 4))
    assert ping == {"jsonrpc": "2.0", "id": 4, "result": {}}


def test_the_server_runs_over_stdio_and_its_standard_output_holds_messages_alone(tmp_path):
    """`python -m contraagent call serve`, as a coding agent starts it from a launch's MCP
    servers: the row's model is imported from where the call file says, and what its module
    prints at import goes to standard error."""
    (tmp_path / "rows_of_mine.py").write_text(
        "from pydantic import BaseModel\nprint('imported rows_of_mine')\nclass Row(BaseModel):\n    name: str\n", encoding="utf-8"
    )
    log = emitted.path_of(tmp_path, "k")
    call = CallFile(
        run="r",
        key="k",
        kind="k",
        emits=CallEmits(
            log=str(log),
            json_schema={"type": "object", "properties": {"name": {"type": "string"}}, "required": ["name"]},
            schema_ref=SchemaRef(module="rows_of_mine", qualname="Row", search_path=str(tmp_path)),
        ),
    )
    path = call.write(tmp_path / "calls" / "k.json")
    emitted.begin(log, "", 0)
    table = mcp_server.server_table(sys.executable, path, "0.feed", 0)
    assert table["args"] == ["-P", "-m", "contraagent", "call", "serve"]
    lines = [
        _legacy("initialize", 1, protocolVersion="2025-11-25", capabilities={}, clientInfo={"name": "t", "version": "1"}),
        {"jsonrpc": "2.0", "method": "notifications/initialized"},
        _legacy("tools/call", 2, name="emit", arguments={"name": "first"}),
        _legacy("tools/call", 3, name="emit", arguments={}),
    ]
    done = subprocess.run(
        [table["command"], *table["args"]],
        input="".join(json.dumps(m) + "\n" for m in lines) + "not json\n",
        capture_output=True,
        text=True,
        encoding="utf-8",
        env={**os.environ, **table["env"]},
        cwd=tmp_path,
        timeout=60,
    )
    assert done.returncode == 0, done.stderr
    answers = [json.loads(line) for line in done.stdout.splitlines()]
    assert [a.get("id") for a in answers] == [1, 2, 3, None]
    assert answers[0]["result"]["protocolVersion"] == "2025-11-25"
    assert _text(answers[1]) == ("Emitted as row 0.", False)
    assert _text(answers[2])[1] and "name: Field required" in _text(answers[2])[0]
    assert answers[3]["error"]["code"] == -32700
    assert "imported rows_of_mine" in done.stderr
    assert [r.row for r in emitted.rows_of(log, 0)] == [{"name": "first"}]
    # Started by hand, with no session: it says what is missing and stops.
    bare = subprocess.run(
        [sys.executable, "-m", "contraagent", "call", "serve", "--call", str(path)],
        input="",
        capture_output=True,
        text=True,
        env={k: v for k, v in os.environ.items() if not k.startswith(envvars.PREFIX)},
        timeout=60,
    )
    assert bare.returncode == 2 and "CONTRAAGENT_SESSION, CONTRAAGENT_ATTEMPT are unset" in bare.stderr


# --- the declaration and check ---------------------------------------------------


def test_the_declaration_takes_a_model_of_a_row_and_refuses_what_cannot_emit():
    survey = agent_task(
        "survey", instructions="Survey.", output=Report, emits=Finding, table={"max_emitted": 5, "max_turns": 5, "timeout_s": 60}
    )
    assert survey.emits is Finding and survey.config["max_emitted"] == 5
    plain = agent_task("survey", instructions="Survey.", output=Report, table={"max_turns": 5, "timeout_s": 60})
    assert "emits" in survey.differences(plain) and survey.digest() != plain.digest()
    with pytest.raises(TypeError, match=r"tools=\(\) \(a light launch\) has no MCP server"):
        agent_task("judge", instructions="J.", output=Report, output_from="message", tools=(), emits=Finding)
    with pytest.raises(TypeError, match="emits must be a pydantic model with fields"):
        agent_task("survey", instructions="S.", emits=Listed)
    with pytest.raises(TypeError, match="emits must be a pydantic model"):
        agent_task("survey", instructions="S.", emits=dict)  # ty: ignore[invalid-argument-type]
    with pytest.raises(TypeError, match="max_emitted caps the rows and questions a task sends: give emits= or asks="):
        agent_task("survey", instructions="S.", table={"max_emitted": 3})
    with pytest.raises(ConfigError, match="max_emitted = 0 is not a whole number of 1 or more"):
        agent_task("survey", instructions="S.", emits=Finding, table={"max_emitted": 0})


def test_a_role_that_names_its_tools_names_the_emit_tool(tmp_path):
    root = tmp_path / "plugins" / "survey"
    new_plugin(root)
    [role] = (root / "agents").glob("*.md")
    with pytest.raises(PluginError, match=f"add {EMIT_TOOL} to that list"):
        agent_task("survey", plugin=root, output=Report, emits=Finding)
    role.write_text(role.read_text(encoding="utf-8").replace("tools: Read,", f"tools: {EMIT_TOOL}, Read,"), encoding="utf-8")
    assert agent_task("survey", plugin=root, output=Report, emits=Finding).emits is Finding


@pytest.mark.parametrize(
    ("tools", "allowed"),
    [
        ("tools:\n  - Read\n  - Write\n", False),  # a YAML block list
        (f"tools:\n  - Read\n  # the rows\n  - {EMIT_TOOL}\n", True),
        ("tools:\n  - Read\n  - mcp__contraagent\n", True),  # every tool of the server
        ("tools: Read, mcp__contraagent__*\n", True),
        ('tools: ["Read", "mcp__contraagent__*"]\n', True),
        ("tools: Read, mcp__contraagent_other\n", False),
        (f"tools: Read, mcp__docs, mcp__index__search, {EMIT_TOOL}\n", True),  # the plugin's servers beside it
        ("tools:\n  - Read\n  - mcp__docs\n  - mcp__index__*\n", False),  # the plugin's servers alone
    ],
)
def test_the_role_check_reads_a_block_list_and_the_names_that_allow_the_emit_tool(tmp_path, tools, allowed):
    root = tmp_path / "plugins" / "survey"
    new_plugin(root)
    [role] = (root / "agents").glob("*.md")
    head, _, rest = role.read_text(encoding="utf-8").partition("tools: ")
    role.write_text(head + tools + rest.split("\n", 1)[1], encoding="utf-8")
    if allowed:
        assert agent_task("survey", plugin=root, output=Report, emits=Finding).emits is Finding
    else:
        with pytest.raises(PluginError, match=f"add {EMIT_TOOL} to that list"):
            agent_task("survey", plugin=root, output=Report, emits=Finding)


def test_the_config_s_max_emitted_outranks_the_declaration_s_and_reaches_the_call_file(tmp_path):
    survey = agent_task(
        "survey", instructions="Survey.", output=Report, emits=Finding, table={"max_emitted": 5, "max_turns": 5, "timeout_s": 60}
    )
    agent = StubAgent({"survey": {"count": 0}})
    config = PipelineConfig({"tasks": {"survey": {"max_emitted": 2}}})
    assert Pipeline(config, runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path).run(lambda: survey("alpha")).ok
    [launch] = agent.launches
    assert launch.call.emits is not None and launch.call.max_emitted == 2
    assert launch.call.emits.json_schema == Finding.model_json_schema() and launch.call.emits.schema_ref == schema_ref_of(Finding)
    log = Path(launch.call.emits.log)
    assert log.is_absolute() and log == emitted.path_of(log.parents[1], "survey-alpha")
    with pytest.raises(ConfigError, match="max_emitted"):
        PipelineConfig({"tasks": {"survey": {"max_emitted": True}}}).task_tables()
    # `[defaults]` lies under the declaration's.
    agent = StubAgent({"survey": {"count": 0}})
    unset = agent_task("survey", instructions="Survey.", output=Report, emits=Finding, table={"max_turns": 5, "timeout_s": 60})
    for declared, cap in ((unset, 3), (survey, 5)):
        defaults = PipelineConfig({"defaults": {"max_emitted": 3}})
        assert (
            Pipeline(defaults, runs_dir=tmp_path / str(cap), backends=agent.backends(), cwd=tmp_path)
            .run(lambda declared=declared: declared("a"))
            .ok
        )
        assert agent.launches[-1].call.emits is not None and agent.launches[-1].call.max_emitted == cap


def test_check_says_when_a_kind_cannot_emit_its_rows(tmp_path):
    def local_model():
        class Local(BaseModel):
            x: int

        return Local

    survey = agent_task("survey", instructions="Survey.", output=Report, emits=local_model(), table={"max_turns": 5, "timeout_s": 60})
    light = dataclasses.replace(
        agent_task("judge", instructions="J.", output=Report, output_from="message", table={"max_turns": 1, "timeout_s": 60}),
        tools=(),
        emits=Finding,
    )
    report = Pipeline(None, backends=StubAgent({}).backends(), cwd=tmp_path).check(lambda: [survey("a"), light("a")])
    unimportable = "where contraagent's MCP server cannot import it"
    assert any(e.startswith("survey: emits ") and unimportable in e for e in report.errors), report.errors
    assert any(e.startswith("judge: emits rows, and tools=() (a light launch) has no MCP server") for e in report.errors), report.errors
    note = agent_task("note", instructions="N.", output=Report, table={"max_turns": 5, "timeout_s": 60})
    config = PipelineConfig({"tasks": {"note": {"max_emitted": 3}}})
    warned = Pipeline(config, backends=StubAgent({}).backends(), cwd=tmp_path).check(lambda: note("a"))
    ignored = "[tasks.note] max_emitted caps the rows and questions a task sends, and kind note declares neither"
    assert any(ignored in w for w in warned.warnings)


# --- the launch: wiring and what the agent is told ---------------------------------


def _plugin(tmp_path: Path) -> Path:
    root = tmp_path / "plugins" / "survey"
    new_plugin(root)
    [role] = (root / "agents").glob("*.md")
    role.write_text(role.read_text(encoding="utf-8").replace("tools: Read,", f"tools: {EMIT_TOOL}, Read,"), encoding="utf-8")
    (root / ".mcp.json").write_text(json.dumps({"mcpServers": {"docs": {"command": "docs-server"}}}), encoding="utf-8")
    return root


def _servers(launch: Launch) -> dict:
    assert launch.mcp_config is not None
    return json.loads(Path(launch.mcp_config).read_text(encoding="utf-8"))["mcpServers"]


def _run(tmp_path: Path, agent: StubAgent, flow, **tasks) -> Pipeline:
    pipeline = Pipeline(PipelineConfig({}), runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path)
    report = pipeline.run(flow)
    assert report.ok, report.failed
    return pipeline


def test_a_launch_of_a_kind_that_emits_gets_the_server_and_its_tool_allowed(tmp_path):
    plugin = _plugin(tmp_path)
    survey = agent_task("survey", plugin=plugin, output=Report, emits=Finding, table={"max_turns": 5, "timeout_s": 60})
    note = agent_task("note", plugin=plugin, output=Report, table={"max_turns": 5, "timeout_s": 60})
    seen: dict[str, dict] = {}

    def reply(launch):
        seen[launch.kind] = _servers(launch.launch) if launch.launch.mcp_config else {}
        return {"count": 0}

    agent = StubAgent({"survey": reply, "note": reply})
    _run(tmp_path, agent, lambda: [survey("alpha"), note("alpha")])
    by_kind = {launch.kind: launch for launch in agent.launches}
    own = by_kind["survey"]
    assert set(seen["survey"]) == {"docs", SERVER} and seen["survey"]["docs"] == {"command": "docs-server"}
    table = seen["survey"][SERVER]
    assert table["command"] == sys.executable and table["args"] == ["-P", "-m", "contraagent", "call", "serve"]
    assert table["env"] == {
        envvars.CALL: own.launch.env[envvars.CALL],
        envvars.SESSION: own.launch.env[envvars.SESSION],
        envvars.ATTEMPT: "0",
    }
    assert own.launch.allowed_tools == (EMIT_TOOL,)
    assert not Path(own.launch.mcp_config or "").is_relative_to(tmp_path / "runs")  # never in the run's records
    # A kind that emits no rows launches as before: its plugin's servers, nothing allowed.
    other = by_kind["note"]
    assert other.launch.mcp_config == str(plugin / ".mcp.json") and other.launch.allowed_tools == ()
    assert other.call.emits is None and "`emit` tool" not in other.prompt


def test_each_coding_agent_takes_the_server_and_allows_its_tool(tmp_path):
    plugin = _plugin(tmp_path)
    survey = agent_task("survey", plugin=plugin, role=None, output=Report, emits=Finding, table={"max_turns": 5, "timeout_s": 60})
    agent = StubAgent({"survey": {"count": 0}})
    _run(tmp_path, agent, lambda: survey("alpha"))
    [played] = agent.launches
    launch = dataclasses.replace(played.launch, cwd=tmp_path, model="m")
    table = _servers(launch)[SERVER]
    # Claude Code: the file, and the tool allowed by flag.
    claude = ClaudeBackend(base_env={"PATH": str(tmp_path)}).argv(launch)
    assert claude[claude.index("--mcp-config") + 1] == launch.mcp_config
    assert claude[claude.index("--allowedTools") + 1] == EMIT_TOOL
    # Codex: the server as config, its tools approved beforehand (`codex exec` asks nobody).
    codex = CodexBackend().argv(launch)
    [value] = [a.split("=", 1)[1] for a in codex if a.startswith(f"mcp_servers.{SERVER}=")]
    server = tomllib.loads(f"s = {value}")["s"]
    assert server["command"] == table["command"] and server["args"] == table["args"]
    assert {k: server["env"][k] for k in table["env"]} == table["env"]
    assert server["default_tools_approval_mode"] == "approve"
    # opencode: the server as config, its tool allowed after the role's own tools.
    config = OpencodeBackend(base_env={}).config(launch)
    assert config["mcp"][SERVER] == {"type": "local", "command": [table["command"], *table["args"]], "environment": table["env"]}
    permission = config["permission"]
    assert permission["*"] == "deny" and permission["contraagent_emit"] == "allow"
    assert list(permission).index("contraagent_emit") > list(permission).index("*")
    # agy: the server in the launch's own `mcp_config.json` under the session's own name, allowed by a permission rule.
    agy = AgyBackend(base_env={"PATH": str(tmp_path), "HOME": str(Path.home())}).argv(launch)
    root = Path(agy[agy.index("--add-dir") + 1])
    own = server_name(launch)
    assert json.loads((root / ".agents" / "mcp_config.json").read_text(encoding="utf-8"))["mcpServers"][own] == table
    settings = json.loads(Path(agy[agy.index("--settings") + 1]).read_text(encoding="utf-8"))
    assert f"mcp({own}/*)" in settings["permissions"]["allow"]
    # omp: a copy of the plugin whose `.mcp.json` holds the server; it asks no permission.
    omp = OmpBackend().argv(launch)
    mirror = Path(omp[omp.index("--plugin-dir") + 1])
    assert json.loads((mirror / ".mcp.json").read_text(encoding="utf-8"))["mcpServers"][SERVER] == table
    # pi: the file, through contraagent's extension; it asks no permission.
    (tmp_path / "pi-home").mkdir()
    pi = PiBackend(base_env={"PI_CODING_AGENT_DIR": str(tmp_path / "pi-home")}, agent_dirs=tmp_path / "pi-dirs")
    assert "builtin:mcp" in pi.argv(launch) and pi.env(launch)["CONTRAAGENT_PI_MCP_CONFIG"] == launch.mcp_config


def test_the_prompt_says_how_and_when_to_emit_and_the_cap(tmp_path):
    call = _call(tmp_path, cap=3)
    text = call_prompt(tmp_path / "calls" / "survey-alpha.json", call)
    assert "the `emit` tool of the MCP server `contraagent`" in text and "as soon as you have the row" in text
    assert "A row is final once emitted" in text and "never emit the same row twice" in text
    assert "correct a row that does not match the schema and emit it again" in text
    assert "This task may emit 3 rows at most." in text
    assert "leave the output as well" not in text  # no output
    # A kind that also asks questions: one cap counts its rows and questions together, said once.
    log = str(emitted.path_of(tmp_path, "survey-alpha"))
    both = call_prompt(tmp_path / "c.json", call.model_copy(update={"asks": CallAsks(log=log, notices=str(tmp_path / "n.jsonl"))}))
    assert "This task may emit rows and ask questions 3 times at most, together." in both
    assert "may emit 3 rows" not in both and "may ask 3 questions" not in both
    asks_only = call_prompt(tmp_path / "c.json", call.model_copy(update={"emits": None, "asks": CallAsks(log=log, notices=log)}))
    assert "This task may ask 3 questions at most." in asks_only and "emit" not in asks_only
    plain = call_prompt(tmp_path / "c.json", CallFile(run="r", key="k", kind="k"))
    assert "emit" not in plain


def test_a_new_session_is_told_the_rows_its_task_emitted_in_the_current_life(tmp_path):
    survey = agent_task(
        "survey", instructions="Survey.", output=Report, emits=Finding, table={"retries": 1, "max_turns": 5, "timeout_s": 60}
    )

    agent = StubAgent({"survey": [fails(emits=[Finding(id="a", where="x"), Finding(id="b", where="y")]), writes(Report(count=2))]})
    _run(tmp_path, agent, lambda: survey("alpha"))
    one, two = agent.launches
    assert told_words([]) == "" and "Rows this task emitted" not in one.prompt
    told = two.prompt.split("Rows this task emitted before this session started")[-1]
    assert told.splitlines()[1:] == ['row 0: {"id": "a", "where": "x", "score": 0}', 'row 1: {"id": "b", "where": "y", "score": 0}']
    assert "do not emit them again" in told
    assert _servers(two.launch)[SERVER]["env"][envvars.ATTEMPT] == "1"
    rows = emitted.rows_of(two.call.emits.log, 0)
    assert [(r.seq, r.attempt) for r in rows] == [(0, 0), (1, 0)]


# --- the stub agent ------------------------------------------------------------------


def test_the_stub_emits_its_scripted_rows_through_the_emit_tool(tmp_path):
    survey = agent_task(
        "survey", instructions="Survey.", output=Report, emits=Finding, table={"max_emitted": 2, "max_turns": 5, "timeout_s": 60}
    )

    rows = [Finding(id="a", where="x"), {"id": "b"}, {"id": "c", "where": "z"}, {"id": "d", "where": "w"}]
    agent = StubAgent({"survey": writes(Report(count=2), emits=rows)})
    pipeline = _run(tmp_path, agent, lambda: survey("alpha"))
    [launch] = agent.launches
    log = launch.call.emits.log
    assert [r.row["id"] for r in emitted.rows_of(log, 0)] == ["a", "c"]  # b does not check; d is past the cap
    stream = (Path(log).parents[1] / "streams" / "survey-alpha.stream.jsonl").read_text(encoding="utf-8")
    answers = [json.loads(line) for line in stream.splitlines()]
    results = [c for a in answers for c in a.get("message", {}).get("content", []) if c.get("type") == "tool_result"]
    uses = [c for a in answers for c in a.get("message", {}).get("content", []) if c.get("type") == "tool_use"]
    assert [u["name"] for u in uses if u["name"] == EMIT_TOOL] == [EMIT_TOOL] * 4
    texts = [(r["content"], r["is_error"]) for r in results if "row" in r["content"]]
    assert texts[0] == ("Emitted as row 0.", False) and texts[2] == ("Emitted as row 1.", False)
    assert texts[1][1] and texts[3][1] and "most it may" in texts[3][0]
    assert pipeline is not None


def test_the_example_reply_emits_the_example_of_a_row_unless_the_task_emitted_one(tmp_path):
    survey = agent_task(
        "survey", instructions="Survey.", output=Report, emits=Finding, table={"retries": 1, "max_turns": 5, "timeout_s": 60}
    )

    agent = StubAgent({"survey-alpha": writes_example(), "survey-beta": [fails(emits=[Finding(id="b", where="y")]), writes_example()]})
    _run(tmp_path, agent, lambda: [survey("alpha"), survey("beta")])
    logs = {launch.key: launch.call.emits.log for launch in agent.launches if launch.call.emits is not None}
    assert [r.row for r in emitted.rows_of(logs["survey-alpha"], 0)] == [{"id": "f-alpha", "where": "", "score": 0}]
    assert [r.row for r in emitted.rows_of(logs["survey-beta"], 0)] == [{"id": "b", "where": "y", "score": 0}]


def test_a_stub_reply_that_emits_on_a_kind_without_emits_fails_and_says_so(tmp_path):
    note = agent_task("note", instructions="Note.", output=Report, table={"retries": 0, "max_turns": 5, "timeout_s": 60})
    agent = StubAgent({"note": writes_nothing(emits=[{"id": "a"}])})
    pipeline = Pipeline(PipelineConfig({}), runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path)
    report = pipeline.run(lambda: note("alpha"))
    assert not report.ok and "has no emit tool" in (report.results["note-alpha"].reason or "")


def test_a_new_session_is_told_the_latest_rows_that_fit_and_where_the_rest_are():
    told = [
        Emitted(life=2, seq=n, attempt=0, session="0.a", row={"id": f"finding-{n:04}", "where": "src/x.py"}, at="") for n in range(1000)
    ]
    words = told_words(told)
    lines = words.splitlines()
    shown = [line for line in lines if line.startswith("row ")]
    assert len(words) <= TOLD_CHARS + len(lines[0]) + 1 and 0 < len(shown) < 1000
    assert shown[-1] == 'row 999: {"id": "finding-0999", "where": "src/x.py"}'  # the latest rows, in order
    assert [int(line.split(":")[0].split()[1]) for line in shown] == list(range(1000 - len(shown), 1000))
    head = lines[0]
    assert "emitted 1000 rows" in head and "do not emit them again" in head
    assert "`emits.log` in the call file" in head and '`"life": 2`' in head and f"the last {len(shown)} of them follow" in head
    assert told_words(told[:3]).splitlines()[1:] == [f'row {n}: {{"id": "finding-000{n}", "where": "src/x.py"}}' for n in range(3)]
    assert "emits.log" not in told_words(told[:3])  # every row fits
    assert "none of them fits here" in told_words(told[:3], budget=10)
