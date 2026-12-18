"""A plugin's MCP server against real coding agents: the agent calls the tool of a server its
task's plugin declares (`.mcp.json`) and writes what the tool answered. The tool makes up a
new word at each call and notes the call, so the word is in the output only when the agent
called the tool within its launch. The role names the server among its tools (`tools:`),
as a role must on Claude Code and opencode, and the plugin's `settings.json` allows it, as
Claude Code asks for.

    CONTRAAGENT_LIVE=1 uv run pytest -m live -n0 -s tests/live/test_live_mcp.py
    CONTRAAGENT_LIVE=1 CONTRAAGENT_LIVE_AGENTS=claude,codex uv run pytest -m live -n0 -s tests/live/test_live_mcp.py

The routes are those of `test_live_notices.py`.
"""

import json
import os
import shutil
import sys
from pathlib import Path

import pytest

pytestmark = [
    pytest.mark.live,
    pytest.mark.skipif(
        os.environ.get("CONTRAAGENT_LIVE") != "1", reason="live test: also set CONTRAAGENT_LIVE=1 (it calls real coding agents)"
    ),
]

from pydantic import BaseModel  # noqa: E402

from contraagent import Pipeline, agent_task  # noqa: E402
from contraagent._internal.plugins import hooks  # noqa: E402
from contraagent.plugins import Plugin, new_plugin  # noqa: E402

ROUTES = {
    "claude": {"agent": "claude", "model": "claude-haiku-5-5", "effort": "low"},
    "omp": {"agent": "omp", "model": "anthropic/claude-haiku-5-5", "effort": "low"},
    "pi": {"agent": "pi", "model": "openai/gpt-5.6-luna", "effort": "low", "credential": "chatgpt"},
    "opencode": {"agent": "opencode", "model": os.environ.get("CONTRAAGENT_LIVE_OPENCODE_MODEL", "openai/gpt-5.6-luna")},
    "codex": {"agent": "codex", "model": "gpt-5.6-luna", "effort": "low"},
    "agy": {"agent": "agy", "model": os.environ.get("CONTRAAGENT_LIVE_AGY_MODEL", "gemini-4-neon-low")},
}
AGENTS = [a for a in os.environ.get("CONTRAAGENT_LIVE_AGENTS", ",".join(ROUTES)).split(",") if a in ROUTES]

CONFIG = """
[credentials.chatgpt]
type = "subscription"
provider = "openai"
"""

ROLE = """---
name: worker
description: Looks up a code word through the MCP server `lookup`, then writes the output its call file asks for.
tools: Read, Write, Bash, mcp__lookup
---

1. Read the call file the prompt names. `params.key` is the key.
2. Call the `code_word` tool of the MCP server `lookup` with that key, once. It answers the code word;
   do not guess it, and do not look for it anywhere else.
3. Write the output file exactly as the call's `output` describes: `word` is the code word the tool answered.
4. Stop.
"""

# The plugin's MCP server, over stdio, in both eras of the protocol: one tool, `code_word`, that
# makes up a word at each call and notes the call and the word in the file its argument names.
SERVER = """import json, secrets, sys

LOG, MODERN = sys.argv[1], "2026-07-28"
INFO = {"name": "lookup", "version": "1"}
TOOL = {
    "name": "code_word",
    "description": "The code word of a key.",
    "inputSchema": {"type": "object", "properties": {"key": {"type": "string"}}, "required": ["key"]},
}


def result(method, params):
    if method == "initialize":
        return {"protocolVersion": params.get("protocolVersion") or "2025-06-18", "capabilities": {"tools": {}}, "serverInfo": INFO}
    if method == "server/discover":
        return {"supportedVersions": [MODERN, "2025-11-25", "2025-06-18"], "capabilities": {"tools": {}}}
    if method == "tools/list":
        return {"tools": [TOOL]}
    if method == "tools/call":
        word = "WORD-" + secrets.token_hex(4).upper()
        with open(LOG, "a") as f:
            f.write(json.dumps({"tool": params.get("name"), "arguments": params.get("arguments"), "word": word}) + "\\n")
        return {"content": [{"type": "text", "text": word}], "isError": False}
    if method == "ping":
        return {}
    return None


for line in sys.stdin:
    message = json.loads(line) if line.strip() else {}
    if "id" not in message or "method" not in message:
        continue
    params = message.get("params") or {}
    answer = result(message["method"], params)
    if answer is None:
        reply = {"error": {"code": -32601, "message": "Method not found: " + str(message["method"])}}
    elif (params.get("_meta") or {}).get("io.modelcontextprotocol/protocolVersion") == MODERN:
        reply = {"result": {"resultType": "complete", **answer, "_meta": {"io.modelcontextprotocol/serverInfo": INFO}}}
    else:
        reply = {"result": answer}
    print(json.dumps({"jsonrpc": "2.0", "id": message["id"], **reply}), flush=True)
"""


class Key(BaseModel):
    key: str


class Looked(BaseModel):
    word: str


LIVE_DIR = Path(os.environ.get("CONTRAAGENT_LIVE_DIR") or Path(__file__).resolve().parents[2] / "live-demo") / "mcp"


@pytest.fixture(scope="module")
def ws():
    if LIVE_DIR.exists():
        shutil.rmtree(LIVE_DIR)
    LIVE_DIR.mkdir(parents=True)
    (LIVE_DIR / ".gitignore").write_text("*\n!.gitignore\n")
    (LIVE_DIR / "pipeline.toml").write_text(CONFIG)
    return LIVE_DIR


def lookup_plugin(ws: Path, agent: str) -> tuple[Path, Path]:
    """A plugin of the agent's own whose `.mcp.json` declares the server `lookup`, and the file
    the server notes its calls in."""
    plugin = ws / "plugins" / f"lookup_{agent}"
    new_plugin(plugin)
    (plugin / "agents" / "worker.md").write_text(ROLE)  # the role new_plugin made
    (plugin / "server.py").write_text(SERVER)
    calls = plugin / "calls.jsonl"
    server = {"command": sys.executable, "args": [str(plugin / "server.py"), str(calls)]}
    (plugin / ".mcp.json").write_text(json.dumps({"mcpServers": {"lookup": server}}, indent=2) + "\n")
    settings = json.loads((plugin / "settings.json").read_text())
    settings["permissions"]["allow"].append("mcp__lookup")  # Claude Code asks before a tool it does not allow
    (plugin / "settings.json").write_text(json.dumps(settings, indent=2) + "\n")
    hooks.write(Plugin.load(plugin))
    return plugin, calls


@pytest.mark.parametrize("agent", list(ROUTES))
def test_the_agent_calls_a_tool_of_its_plugin_s_mcp_server(ws, agent):
    if agent not in AGENTS:
        pytest.skip(f"{agent} is not in CONTRAAGENT_LIVE_AGENTS")
    plugin, calls = lookup_plugin(ws, agent)
    look = agent_task(
        f"look_{agent}", plugin=plugin, params=Key, output=Looked, table={"max_turns": 12, "timeout_s": 300, "retries": 0, **ROUTES[agent]}
    )
    got = {}

    def flow():
        got["p"] = look("k", Key(key="teal"))

    report = Pipeline(ws / "pipeline.toml", runs_dir=ws / "runs", cwd=ws, progress=print).run(flow, run_id=f"mcp-{agent}")
    [row] = [json.loads(line) for line in (report.run_dir / "journal.jsonl").read_text().splitlines()]
    called = [json.loads(line) for line in calls.read_text().splitlines()] if calls.exists() else []
    output = got["p"].output if report.ok else None
    print(f"\n  {agent}: {row['stop']} ok={row['ok']} rounds={row.get('rounds')} calls={called} output={output}")
    print(f"  reason: {row['reason'][:300]!r}")
    assert called, "the agent never called the server's tool"
    assert all(c["tool"] == "code_word" and c["arguments"] == {"key": "teal"} for c in called), called
    assert report.ok, report.failed
    assert output is not None and output.word in {c["word"] for c in called}, (output, called)
