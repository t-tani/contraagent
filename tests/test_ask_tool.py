"""The `ask` tool of contraagent's own MCP server, which never waits, and what the run does around
it: the tool's answers, the stop hook that lets a session that waits end its turn, the answer
round that resumes the session, the fresh session when it cannot be resumed, the session kept
while the task waits, each coding agent's allowlist, the role check, and a replay that asks the
recorded questions again."""

import dataclasses
import json
import tomllib
from pathlib import Path

import pytest
from pydantic import BaseModel

from contraagent import Pipeline, PluginError, agent_task
from contraagent._internal.backends.agy.backend import server_name
from contraagent._internal.contracts.calls import (
    TOLD_ASKS_HEADING,
    CallAsks,
    CallFile,
    CallOutput,
    schema_ref_of,
    unanswered,
    validate_call,
)
from contraagent._internal.contracts.contract import answer_prompt
from contraagent._internal.contracts.mcp_server import ASK, ASK_TOOL, EMIT_TOOL, MODERN, NOT_YET, SERVER, Asker, Emitter, Server
from contraagent._internal.platform import envvars
from contraagent._internal.runs import emitted, files, layout, notices
from contraagent.backends import AgyBackend, ClaudeBackend, CodexBackend, OmpBackend, OpencodeBackend, PiBackend
from contraagent.config import PipelineConfig
from contraagent.plugins import new_plugin
from contraagent.testing import StubAgent, StubLaunch, asks


class Query(BaseModel):
    command: str


class Reply(BaseModel):
    passed: bool


class Verdict(BaseModel):
    verdict: str


class Row(BaseModel):
    id: str


inquire = agent_task("inquire", instructions="Inquire.", output=Verdict, asks=Query, answers=Reply, table={"max_turns": 5, "timeout_s": 30})


def _call(tmp_path: Path, *, cap: int | None = None, output: bool = False) -> CallFile:
    """A call file of a task that asks `Query` questions, its logs under `tmp_path`, its life begun."""
    call = CallFile(
        run="r",
        key="inquire-a",
        kind="inquire",
        unit="a",
        output=CallOutput(path=str(tmp_path / "out.json")) if output else None,
        asks=CallAsks(
            log=str(emitted.path_of(tmp_path, "inquire-a")),
            notices=str(notices.path_of(tmp_path, "inquire-a")),
            json_schema=Query.model_json_schema(),
            schema_ref=schema_ref_of(Query),
            answers_json_schema=Reply.model_json_schema(),
        ),
        max_emitted=cap,
    )
    call.write(tmp_path / "calls" / "inquire-a.json")
    emitted.begin(call.asks.log if call.asks is not None else "", "", 0)
    return call


def _modern(method: str, ident: object = 1, **params: object) -> dict:
    meta = {"io.modelcontextprotocol/protocolVersion": MODERN, "io.modelcontextprotocol/clientCapabilities": {}}
    return {"jsonrpc": "2.0", "id": ident, "method": method, "params": {**params, "_meta": meta}}


def _called(server: Server, arguments: dict) -> tuple[str, bool]:
    answer = server.handle(_modern("tools/call", 1, name=ASK, arguments=arguments))
    assert answer is not None and "result" in answer, answer
    [content] = answer["result"]["content"]
    return content["text"], answer["result"]["isError"]


def _asked_rows(call: CallFile) -> list[tuple[int, str, dict]]:
    assert call.asks is not None
    return [(r["number"], r["session"], r["question"]) for r in files.read_rows(Path(call.asks.log)) if "asked" in r]


# --- the tool -------------------------------------------------------------------------


def test_a_server_lists_the_tools_its_call_file_needs(tmp_path):
    call = _call(tmp_path)
    env = {envvars.CALL: str(tmp_path / "calls" / "inquire-a.json"), envvars.SESSION: "0.a", envvars.ATTEMPT: "0"}
    listed = Server.from_env(env).handle(_modern("tools/list"))
    assert listed is not None
    [tool] = listed["result"]["tools"]
    assert tool["name"] == ASK and tool["inputSchema"] == Query.model_json_schema() and "returns at once" in tool["description"]
    discover = Server.from_env(env).handle(_modern("server/discover"))
    assert discover is not None and "`ask`" in discover["result"]["instructions"]
    # Both tools, for a kind that emits rows and asks.
    emitter = Emitter(call.model_copy(update={"emits": _emits(tmp_path)}), session="0.a", attempt=0)
    both = Server(emitter, Asker(call, session="0.a", attempt=0))
    assert [t["name"] for t in both.tools()] == ["emit", ASK]
    with pytest.raises(ValueError, match="no emitted rows and no questions"):
        Server.from_env(env, call=_bare(tmp_path))


def _emits(tmp_path: Path):
    from contraagent._internal.contracts.calls import CallEmits

    return CallEmits(log=str(emitted.path_of(tmp_path, "inquire-a")), json_schema=Row.model_json_schema(), schema_ref=schema_ref_of(Row))


def _bare(tmp_path: Path) -> str:
    path = tmp_path / "calls" / "bare.json"
    CallFile(run="r", key="bare", kind="bare").write(path)
    return str(path)


def test_a_new_question_is_recorded_and_the_agent_is_told_to_end_its_turn(tmp_path):
    call = _call(tmp_path)
    server = Server(asker=Asker(call, session="0.a", attempt=0))
    assert _called(server, {"command": "pytest"}) == (NOT_YET.format(number=0), False)
    assert "End your turn now" in NOT_YET and "call `ask` again with the same question" in NOT_YET
    # The same question, from the same session or a later one, is that question: nothing new is recorded.
    assert _called(Server(asker=Asker(call, session="0.b", attempt=0)), {"command": "pytest"})[0] == NOT_YET.format(number=0)
    assert _called(server, {"command": "ruff"})[0] == NOT_YET.format(number=1)
    assert _asked_rows(call) == [(0, "0.a", {"command": "pytest"}), (1, "0.a", {"command": "ruff"})]
    # A turn's end waits for a question of the life whichever session asked it, but for those whose answer round was given.
    assert unanswered(call) == 0 and unanswered(call, {0}) == 1 and unanswered(call, {0, 1}) is None


def test_a_question_with_an_answer_is_answered_at_once_and_the_handing_recorded(tmp_path):
    call = _call(tmp_path)
    assert call.asks is not None
    server = Server(asker=Asker(call, session="0.a", attempt=0))
    _called(server, {"command": "pytest"})
    assert notices.send_answer(call.asks.notices, 0, 0, '{"passed":true}') == 0
    assert unanswered(call) == 0  # the answer came, and no session was handed it: a turn's end still waits
    text, error = _called(server, {"command": "pytest"})
    assert not error and text.startswith("Flow code's answer to your question 0") and text.endswith('\n{"passed":true}')
    assert notices.read(call.asks.notices).answers_handed_to("0.a") == [0]
    assert unanswered(call) is None


@pytest.mark.parametrize(
    ("mark", "says"), [(notices.NO_READER, "reads none of its questions"), (notices.NO_ANSWER, "can answer it any more")]
)
def test_an_answer_with_no_value_says_the_question_has_none(tmp_path, mark, says):
    call = _call(tmp_path)
    assert call.asks is not None
    asker = Asker(call, session="0.a", attempt=0)
    asker.ask({"command": "pytest"})
    notices.send_answer(call.asks.notices, 0, 0, mark)
    answer = asker.ask({"command": "pytest"})
    assert answer.handed == mark and not answer.error
    assert answer.text.startswith("Your question 0 has no answer: ") and says in answer.text and "without one" in answer.text


def test_a_question_is_refused_past_the_cap_after_the_life_ended_and_off_its_schema(tmp_path):
    call = _call(tmp_path, cap=1)
    assert call.asks is not None
    server = Server(asker=Asker(call, session="0.a", attempt=0))
    _called(server, {"command": "pytest"})
    text, error = _called(server, {"command": "ruff"})
    assert error and "this task has sent 1 rows and questions, the most it may (`max_emitted`)" in text
    text, error = _called(server, {"cmd": 1})
    assert error and "does not match the schema of a question" in text
    emitted.finish(call.asks.log)
    text, error = _called(server, {"command": "pytest"})
    assert error and "your work on this task is over" in text


def test_the_emit_and_ask_tools_share_one_cap(tmp_path):
    """`max_emitted` counts a life's rows and questions together: once they reach it, each tool
    refuses `full`, in words that name both."""
    call = _call(tmp_path, cap=2).model_copy(update={"emits": _emits(tmp_path)})
    emitter, asker = Emitter(call, session="0.a", attempt=0), Asker(call, session="0.a", attempt=0)
    assert emitter.emit({"id": "a"}).seq == 0
    assert asker.ask({"command": "pytest"}).text == NOT_YET.format(number=0)
    full = emitter.emit({"id": "b"})
    assert full.error and "this task has sent 2 rows and questions, the most it may (`max_emitted`)" in full.text
    refused = asker.ask({"command": "ruff"})
    assert refused.error and "this task has sent 2 rows and questions, the most it may (`max_emitted`)" in refused.text
    assert asker.ask({"command": "pytest"}).text == NOT_YET.format(number=0)  # a question it holds is not a new one


def test_the_stop_hook_lets_a_session_that_waits_for_an_answer_end_its_turn(tmp_path):
    call = _call(tmp_path, output=True)  # its output is not written
    assert call.asks is not None
    path = str(tmp_path / "calls" / "inquire-a.json")
    assert validate_call(path, env={envvars.SESSION: "0.a"})[0] == 2
    asker = Asker(call, session="0.a", attempt=0)
    asker.ask({"command": "pytest"})
    assert validate_call(path, env={envvars.SESSION: "0.a"}) == (0, "")
    assert validate_call(path, env={envvars.SESSION: "0.b"}) == (0, "")  # a question of the life, whichever session asked it
    notices.send_answer(call.asks.notices, 0, 0, '{"passed":true}')
    assert validate_call(path, env={envvars.SESSION: "0.b"}) == (0, "")  # its answer came, and no session was handed it
    asker.ask({"command": "pytest"})
    assert validate_call(path, env={envvars.SESSION: "0.a"})[0] == 2  # handed: the session goes on with its output


# --- the run --------------------------------------------------------------------------


def _pipeline(tmp_path: Path, agent: StubAgent) -> Pipeline:
    return Pipeline(PipelineConfig({}), runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path, progress=lambda line: None)


def _asking(launch: StubLaunch) -> object:
    return asks(Query(command="pytest"), lambda answer: Verdict(verdict=str(answer)))


async def _answered():
    r = inquire("a")
    async for ask in r:
        ask.answer(Reply(passed=True))
    return (await r).verdict


class _NoResume(StubAgent):
    """A stub agent that cannot resume a session."""

    def resumed(self, launch, prior, prompt):
        return None


class _Keeping(StubAgent):
    """A stub agent that notes each session it is told to discard, with the launches so far."""

    discarded: list[tuple[str, int]]

    def discard_session(self, launch, session_id):
        self.discarded.append((session_id, len(self.launches)))


def test_the_session_is_kept_while_the_task_waits_and_discarded_once_it_ends(tmp_path):
    agent = _Keeping({"inquire": _asking})
    agent.discarded = []
    report = _pipeline(tmp_path, agent).run(_answered, run_id="r")
    assert report.ok, report.failed
    first, again = agent.launches
    assert again.resumed and again.prompt.endswith(answer_prompt(0))
    assert len(agent.discarded) == 1 and agent.discarded[0][1] == 2  # after its answer round, not before


def test_a_session_that_cannot_be_resumed_goes_on_in_a_fresh_one_told_the_questions(tmp_path):
    agent = _NoResume({"inquire": _asking})
    report = _pipeline(tmp_path, agent).run(_answered, run_id="r")
    assert report.ok, report.failed
    assert report.value == "{'passed': True}"
    first, fresh = agent.launches
    assert not fresh.resumed and fresh.launch.env[envvars.SESSION] != first.launch.env[envvars.SESSION]
    assert TOLD_ASKS_HEADING in fresh.prompt and 'question 0: {"command": "pytest"} (no answer read yet' in fresh.prompt
    [row] = [r for r in files.read_rows(report.run_dir / layout.JOURNAL) if r["key"] == "inquire-a"]
    assert row["attempt"] == 0 and len(row["hops"]) == 2  # one attempt: the session that asked, then the fresh one


def test_each_coding_agent_takes_the_server_and_allows_the_ask_tool(tmp_path):
    root = tmp_path / "plugins" / "inq"
    new_plugin(root)
    [role] = (root / "agents").glob("*.md")
    role.write_text(role.read_text(encoding="utf-8").replace("tools: Read,", f"tools: {ASK_TOOL}, Read,"), encoding="utf-8")
    kind = agent_task("inq-only", plugin=root, output=Verdict, asks=Query, answers=Reply, table={"max_turns": 5, "timeout_s": 60})
    agent = StubAgent({"inq-only": {"verdict": "ok"}})
    report = Pipeline(PipelineConfig({}), runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path).run(lambda: kind("a"))
    assert report.ok, report.failed
    [played] = agent.launches
    launch = dataclasses.replace(played.launch, cwd=tmp_path, model="m")
    assert launch.allowed_tools == (ASK_TOOL,)
    table = json.loads(Path(launch.mcp_config or "").read_text(encoding="utf-8"))["mcpServers"][SERVER]
    claude = ClaudeBackend(base_env={"PATH": str(tmp_path)}).argv(launch)
    assert claude[claude.index("--allowedTools") + 1] == ASK_TOOL
    codex = CodexBackend().argv(launch)
    [value] = [a.split("=", 1)[1] for a in codex if a.startswith(f"mcp_servers.{SERVER}=")]
    assert tomllib.loads(f"s = {value}")["s"]["default_tools_approval_mode"] == "approve"
    permission = OpencodeBackend(base_env={}).config(launch)["permission"]
    assert permission["contraagent_ask"] == "allow" and "contraagent_emit" not in permission
    agy = AgyBackend(base_env={"PATH": str(tmp_path), "HOME": str(Path.home())}).argv(launch)
    settings = json.loads(Path(agy[agy.index("--settings") + 1]).read_text(encoding="utf-8"))
    assert f"mcp({server_name(launch)}/*)" in settings["permissions"]["allow"]  # the session's own name
    omp = OmpBackend().argv(launch)
    mirror = Path(omp[omp.index("--plugin-dir") + 1])
    assert json.loads((mirror / ".mcp.json").read_text(encoding="utf-8"))["mcpServers"][SERVER] == table
    (tmp_path / "pi-home").mkdir()
    pi = PiBackend(base_env={"PI_CODING_AGENT_DIR": str(tmp_path / "pi-home")}, agent_dirs=tmp_path / "pi-dirs")
    assert "builtin:mcp" in pi.argv(launch) and pi.env(launch)["CONTRAAGENT_PI_MCP_CONFIG"] == launch.mcp_config
    # A kind that emits rows and asks allows both tools.
    both = dataclasses.replace(launch, allowed_tools=(EMIT_TOOL, ASK_TOOL))
    claude = ClaudeBackend(base_env={"PATH": str(tmp_path)}).argv(both)
    assert claude[claude.index("--allowedTools") + 1 : claude.index("--allowedTools") + 3] == [EMIT_TOOL, ASK_TOOL]


def test_a_role_that_names_its_tools_names_the_ask_tool(tmp_path):
    root = tmp_path / "plugins" / "inq"
    new_plugin(root)
    [role] = (root / "agents").glob("*.md")
    with pytest.raises(PluginError, match=f"asks questions through the tool {ASK_TOOL}.*add {ASK_TOOL} to that list"):
        agent_task("inq-role", plugin=root, output=Verdict, asks=Query, answers=Reply, table={"max_turns": 5, "timeout_s": 60})
    with pytest.raises(PluginError, match=f"add {EMIT_TOOL}, {ASK_TOOL} to that list"):
        agent_task("inq-role", plugin=root, output=Verdict, emits=Row, asks=Query, answers=Reply, table={"max_turns": 5, "timeout_s": 60})
    role.write_text(role.read_text(encoding="utf-8").replace("tools: Read,", "tools: mcp__contraagent, Read,"), encoding="utf-8")
    agent_task("inq-role", plugin=root, output=Verdict, emits=Row, asks=Query, answers=Reply, table={"max_turns": 5, "timeout_s": 60})


def test_a_replay_asks_the_recorded_questions_again_in_order(tmp_path):
    def two(launch: StubLaunch) -> object:
        return asks(Query(command="pytest"), lambda first: asks(Query(command="ruff"), lambda second: Verdict(verdict=f"{first} {second}")))

    async def flow():
        r = inquire("a")
        seen = []
        async for ask in r:
            seen.append(ask.question.command)
            ask.answer(Reply(passed=ask.question.command == "pytest"))
        return seen, (await r).verdict

    (tmp_path / "live").mkdir()
    agent = StubAgent({"inquire": two})
    recorded = Pipeline(
        PipelineConfig({}), runs_dir=tmp_path / "runs", cwd=tmp_path / "live", backends=agent.backends(), record=tmp_path / "rec"
    ).run(flow)
    assert recorded.ok, recorded.failed
    assert recorded.value == (["pytest", "ruff"], "{'passed': True} {'passed': False}")
    entry = json.loads((tmp_path / "rec" / "inquire" / "inquire-a.json").read_text())
    assert [a["asked"] for a in entry["attempts"]] == [[{"command": "pytest"}, {"command": "ruff"}]]
    (tmp_path / "replay").mkdir()
    played = Pipeline(PipelineConfig({}), runs_dir=tmp_path / "replay-runs", cwd=tmp_path / "replay", replay=tmp_path / "rec").run(flow)
    assert played.ok, played.failed
    assert played.value == recorded.value and all(r.replayed for r in played.results.values())
    log = files.read_rows(emitted.path_of(played.run_dir, "inquire-a"))
    assert [r["question"] for r in log if "asked" in r] == [{"command": "pytest"}, {"command": "ruff"}]
