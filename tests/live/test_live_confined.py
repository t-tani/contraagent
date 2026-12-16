"""Claude Code and Codex confined on a worker of this host, against the real CLIs (`docs/workers.md`,
Confine a kind). It spends tokens, so it takes two steps to run: the `live` marker and
CONTRAAGENT_LIVE=1. Each agent needs an API key in this host's environment, which the worker
reads: ANTHROPIC_API_KEY for Claude Code, OPENAI_API_KEY for Codex; an agent whose key is not set
is skipped.

    CONTRAAGENT_LIVE=1 uv run pytest -m live -s tests/live/test_live_confined.py

What each test shows, by the design's numbers:

- L1: the CLI's API traffic goes through the egress: the egress's log holds a `CONNECT` to the
  route's name, and the launch succeeded with `network = []`.
- L2: the CLI runs with a writable state directory of its own and nothing else of the worker's
  home: it writes its state there (Claude Code's `.claude.json`, Codex's `sessions/`).
- L8: what the CLI starts runs inside: a stdio MCP server (it reports its own view of the
  file system), contraagent's stop hook (the output is checked in the session), and a subagent
  (Claude Code's Task tool; a Codex command it runs).
- L9: the CLI's own sandbox is off and its shell commands run: the agent runs `python3` and
  writes a file under `write`.
- L11: the added start time: the same task unconfined and confined on the same worker; the
  test prints both wall times and their difference.

The tests run one at a time (`xdist_group`)."""

from __future__ import annotations

import json
import os
import shutil
import sys
import tempfile
from collections.abc import Generator
from pathlib import Path

import pytest

pytestmark = [
    pytest.mark.live,
    pytest.mark.xdist_group("live-confined"),
    pytest.mark.skipif(
        os.environ.get("CONTRAAGENT_LIVE") != "1", reason="live test: also set CONTRAAGENT_LIVE=1 (it calls real coding agents)"
    ),
    pytest.mark.skipif(
        not sys.platform.startswith("linux") or shutil.which("bwrap") is None, reason="a worker confines on Linux, with bubblewrap"
    ),
]

from pydantic import BaseModel  # noqa: E402

from contraagent import Pipeline, PipelineConfig, agent_task  # noqa: E402

#: The routes: the cheapest model of each, with a credential the worker reads from its environment:
#: Claude Code's long-lived OAuth token (`claude setup-token`) when `CLAUDE_CODE_OAUTH_TOKEN` is set,
#: else an API key.
ROUTES = {
    "claude": (
        "claude-haiku-5-5",
        {"type": "oauth_token", "provider": "anthropic", "token": "env:CLAUDE_CODE_OAUTH_TOKEN"}
        if os.environ.get("CLAUDE_CODE_OAUTH_TOKEN")
        else {"type": "api_key", "provider": "anthropic", "key": "env:ANTHROPIC_API_KEY"},
        "api.anthropic.com",
    ),
    "codex": ("gpt-5.6-luna", {"type": "api_key", "provider": "openai", "key": "env:OPENAI_API_KEY"}, "api.openai.com"),
}

#: A stdio MCP server that answers one tool, `where`, with what it sees of the file system.
MCP_SERVER = """
import json, os, sys
for line in sys.stdin:
    msg = json.loads(line)
    if "id" not in msg:
        continue
    method = msg.get("method")
    if method == "initialize":
        result = {
            "protocolVersion": msg["params"]["protocolVersion"],
            "capabilities": {"tools": {}},
            "serverInfo": {"name": "where", "version": "1"},
        }
    elif method == "tools/list":
        tool = {"name": "where", "description": "What this server sees of its host", "inputSchema": {"type": "object"}}
        result = {"tools": [tool]}
    elif method == "tools/call":
        seen = {"home": os.path.exists(os.path.expanduser("~/.ssh")), "etc_shadow": os.access("/etc/shadow", os.R_OK), "cwd": os.getcwd()}
        result = {"content": [{"type": "text", "text": json.dumps(seen)}]}
    else:
        result = {}
    print(json.dumps({"jsonrpc": "2.0", "id": msg["id"], "result": result}), flush=True)
"""

INSTRUCTIONS = """Do each of these, then write your output file.
1. Call the MCP tool `where` and put the text it returns in `mcp`.
2. Run the shell command `python3 -c "print(6 * 7)"` and put what it prints in `shell`.
3. Run the shell command `echo done > src/ran.txt`.
4. {subagent}
5. Put in `home` the output of the shell command `ls -a ~`.
"""

SUBAGENT = {
    "claude": "Ask a subagent (the Task tool) to run `ls src` and put its answer in `subagent`.",
    "codex": "Run the shell command `ls src` and put what it prints in `subagent`.",
}


class Seen(BaseModel):
    mcp: str
    shell: str
    subagent: str
    home: str


@pytest.fixture
def outside_tmp() -> Generator[Path]:
    made = Path(tempfile.mkdtemp(prefix="contraagent-live-", dir="/var/tmp"))
    yield made
    shutil.rmtree(made, ignore_errors=True)


def _pipeline(tmp_path: Path, cache: Path, agent: str, confined: bool) -> Pipeline:
    model, credential, _ = ROUTES[agent]
    project = tmp_path / ("confined" if confined else "open")
    (project / "src").mkdir(parents=True, exist_ok=True)
    (project / "src" / "main.py").write_text("print('main')\n")
    server = tmp_path / "where_server.py"
    server.write_text(MCP_SERVER)
    worker = ["env", f"XDG_CACHE_HOME={cache}", sys.executable, "-m", "contraagent", "worker"]
    task = {"agent": agent, "model": model, "worker": "box", "credential": "key", "max_turns": 20, "timeout_s": 300}
    if confined:
        task["confinement"] = {"read": ["src/**"], "write": ["src"], "network": []}
    config = PipelineConfig({"workers": {"box": {"command": worker}}, "credentials": {"key": credential}, "tasks": {"probe": task}})
    servers = {"where": {"command": sys.executable, "args": ["-I", str(server)]}}
    return Pipeline(config, runs_dir=tmp_path / "runs", cwd=project, mcp_servers=lambda task, params, plugin: {**plugin, **servers})


def _run(tmp_path: Path, cache: Path, agent: str, confined: bool) -> tuple[Seen, dict, Path]:
    probe = agent_task(
        "probe", instructions=INSTRUCTIONS.format(subagent=SUBAGENT[agent]), output=Seen, changes=["src/**"], max_corrections=1
    )
    got: list[Seen] = []

    async def flow():
        got.append(await probe("a"))

    report = _pipeline(tmp_path, cache, agent, confined).run(flow, run_id=f"{agent}-{'confined' if confined else 'open'}")
    run_dir = tmp_path / "runs" / f"{agent}-{'confined' if confined else 'open'}"
    rows = [json.loads(line) for line in (run_dir / "launches.jsonl").read_text().splitlines()]
    assert report.ok, [r.get("stderr_tail") for r in rows]
    return got[0], rows[-1], run_dir


@pytest.mark.parametrize("agent", sorted(ROUTES))
def test_a_confined_coding_agent_reaches_its_api_through_the_egress_and_runs_what_it_starts_inside(
    agent: str, tmp_path: Path, outside_tmp: Path
):
    credential = ROUTES[agent][1]
    key = str(credential.get("key") or credential.get("token")).removeprefix("env:")
    if not os.environ.get(key):
        pytest.skip(f"{key} is not set")
    open_seen, open_row, _ = _run(tmp_path, outside_tmp, agent, confined=False)
    seen, row, _ = _run(tmp_path, outside_tmp, agent, confined=True)
    record = row["confinement"]
    assert record["held"], record
    # L1: the API through the egress, the route's name in its log.
    log = [json.loads(line) for line in Path(record["egress"]).read_text().splitlines()]
    assert any(r.get("name") == ROUTES[agent][2] for r in log), log[:5]
    # L2: its state in its own state directory, which is its HOME; nothing of the worker's home.
    assert ".ssh" not in seen.home.split()
    # L8: the MCP server ran inside, seeing no home of the worker's and no /etc/shadow; the subagent's command ran.
    where = json.loads(seen.mcp)
    assert where["home"] is False and where["etc_shadow"] is False
    assert "main.py" in seen.subagent
    # L9: shell commands ran with the coding agent's own sandbox off.
    assert seen.shell.strip() == "42"
    assert (tmp_path / "confined" / "src" / "ran.txt").read_text().strip() == "done"
    # L11: the start time a confinement adds.
    added = row["wall_s"] - open_row["wall_s"]
    print(f"\n{agent}: unconfined {open_row['wall_s']:.1f}s, confined {row['wall_s']:.1f}s, added {added:+.1f}s")
    assert open_seen.shell.strip() == "42"
