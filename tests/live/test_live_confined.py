"""Claude Code, Codex and omp confined on a worker of this host, against the real CLIs
(`docs/workers.md`, Confine a kind). It spends tokens, so it takes two steps to run: the `live`
marker and CONTRAAGENT_LIVE=1. Each agent runs on a secret of this host's environment, which the
worker reads, else on this host's login: for Claude Code CLAUDE_CODE_OAUTH_TOKEN,
ANTHROPIC_API_KEY, or its /login in `~/.claude`; for Codex OPENAI_API_KEY, or its ChatGPT login in
`~/.codex`; for omp ANTHROPIC_API_KEY, or its Anthropic login in `~/.omp/agent/agent.db`. An
agent with none of them is skipped.

    CONTRAAGENT_LIVE=1 uv run pytest -m live -s tests/live/test_live_confined.py

What each test shows, by the design's numbers:

- L1: the CLI's API traffic goes through the egress: the egress's log holds a `CONNECT` to the
  route's name, and the launch succeeded with `network = []`.
- L2: the CLI runs with a writable state directory of its own and nothing else of the worker's
  home: it writes its state there (Claude Code's `.claude.json`, Codex's `sessions/`), and no
  file of the CLI's own directories on this host (`~/.claude`, `~/.codex`) names the confined
  launch's copy afterwards.
- L5: on a login, the launch's copy of it comes back only as a refresh of the same account: the
  test prints what became of the copy (`written` after a refresh, `unchanged` without one), and
  this host's login is still a login of its account, as fresh as before or fresher.
- L8: what the CLI starts runs inside: a stdio MCP server (it reports its own view of the
  file system, its `HOME` among it), contraagent's stop hook (the output is checked in the
  session), and a subagent (Claude Code's Task tool, omp's task tool; a Codex command it
  runs). The server's script is in a directory of the worker's `read`, as a confined launch
  sees no `/tmp` of the host.
- L9: the CLI's own sandbox is off and its shell commands run: the agent runs `python3` and
  writes a file under `write`.
- L11: the added start time: the same task unconfined and confined on the same worker; the
  test prints both wall times and their difference.
- Claude Code confined on the worker emits rows through contraagent's MCP server, whose calls go
  to the run through the launch's socket, and flow code receives them as they come.

The tests run one at a time (`xdist_group`)."""

from __future__ import annotations

import json
import os
import shutil
import sys
import tempfile
import time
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
from contraagent._internal.backends.logins import LoginFile  # noqa: E402
from contraagent._internal.backends.omp.login import OmpLogin  # noqa: E402
from contraagent.backends import create_backend  # noqa: E402
from contraagent.plugins import new_plugin  # noqa: E402

#: This host's logins: Claude Code's /login, Codex's ChatGPT login and omp's Anthropic login.
LOGINS = {
    "claude": LoginFile(Path.home() / ".claude" / ".credentials.json"),
    "codex": LoginFile(Path.home() / ".codex" / "auth.json"),
    "omp": OmpLogin(Path.home() / ".omp" / "agent" / "agent.db", "anthropic"),
}


def _has_login(agent: str) -> bool:
    try:
        LOGINS[agent].read()
    except OSError:
        return False
    return True


def _credential(agent: str) -> tuple[dict, str] | None:
    """The route's credential, with the name of its model's API: a secret the worker reads from its
    environment when one is set, else this host's login; None with neither."""
    if agent == "claude":
        if os.environ.get("CLAUDE_CODE_OAUTH_TOKEN"):  # a long-lived OAuth token (`claude setup-token`)
            return {"type": "oauth_token", "provider": "anthropic", "token": "env:CLAUDE_CODE_OAUTH_TOKEN"}, "api.anthropic.com"
        if os.environ.get("ANTHROPIC_API_KEY"):
            return {"type": "api_key", "provider": "anthropic", "key": "env:ANTHROPIC_API_KEY"}, "api.anthropic.com"
        return ({"type": "subscription"}, "api.anthropic.com") if _has_login("claude") else None
    if agent == "omp":
        if os.environ.get("ANTHROPIC_API_KEY"):
            return {"type": "api_key", "provider": "anthropic", "key": "env:ANTHROPIC_API_KEY"}, "api.anthropic.com"
        return ({"type": "subscription"}, "api.anthropic.com") if _has_login("omp") else None
    if os.environ.get("OPENAI_API_KEY"):
        return {"type": "api_key", "provider": "openai", "key": "env:OPENAI_API_KEY"}, "api.openai.com"
    return ({"type": "subscription", "provider": "openai"}, "chatgpt.com") if _has_login("codex") else None


#: The routes: the cheapest model of each, with its credential (`_credential`).
ROUTES = {"claude": "claude-haiku-5-5", "codex": "gpt-5.6-luna", "omp": "anthropic/claude-haiku-5-5"}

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
        home = os.path.expanduser("~")
        seen = {
            "home": os.path.exists(os.path.join(home, ".ssh")),
            "home_entries": sorted(os.listdir(home))[:40],
            "etc_shadow": os.access("/etc/shadow", os.R_OK),
            "cwd": os.getcwd(),
        }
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
    "omp": "Ask a subagent (the task tool) to run `ls src` and put its answer in `subagent`.",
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
    model, (credential, _) = ROUTES[agent], _credential(agent) or ({}, "")
    project = tmp_path / ("confined" if confined else "open")
    (project / "src").mkdir(parents=True, exist_ok=True)
    (project / "src" / "main.py").write_text("print('main')\n")
    server = cache / "mcp" / "where_server.py"
    server.parent.mkdir(exist_ok=True)
    server.write_text(MCP_SERVER)
    worker = ["env", f"XDG_CACHE_HOME={cache}", sys.executable, "-m", "contraagent", "worker"]
    task = {"agent": agent, "model": model, "worker": "box", "credential": "route", "max_turns": 20, "timeout_s": 300}
    if confined:
        task["confinement"] = {"read": ["src/**"], "write": ["src"], "network": []}
    workers = {"box": {"command": worker, "read": [str(server.parent)]}}  # the MCP server's script, for a confined launch to see
    config = PipelineConfig({"workers": workers, "credentials": {"route": credential}, "tasks": {"probe": task}})
    servers = {"where": {"command": sys.executable, "args": ["-I", str(server)]}}
    return Pipeline(config, runs_dir=tmp_path / "runs", cwd=project, mcp_servers=lambda task, params, plugin: {**plugin, **servers})


#: What the task's role may use beside the scaffold's tools: any command, the MCP server's tool and
#: a subagent. Claude Code allows them through the plugin's settings.json; Codex runs them in its
#: sandbox, which is off inside a confinement.
ALLOWED = ["Bash", "mcp__where__where", "Task", "Agent"]


def _plugin(tmp_path: Path) -> Path:
    plugin = tmp_path / "plugin"
    if not plugin.is_dir():
        new_plugin(plugin)
        settings = json.loads((plugin / "settings.json").read_text())
        settings["permissions"]["allow"] += ALLOWED
        (plugin / "settings.json").write_text(json.dumps(settings, indent=2))
        role = plugin / "agents" / "worker.md"
        tools = f"tools: Read, Write, Edit, Grep, Glob, {', '.join(ALLOWED)}"
        role.write_text(role.read_text().replace("tools: Read, Write, Edit, Bash, Grep, Glob", tools))
    return plugin


def _run(tmp_path: Path, cache: Path, agent: str, confined: bool) -> tuple[Seen, dict, Path]:
    probe = agent_task(
        "probe",
        plugin=_plugin(tmp_path),
        instructions=INSTRUCTIONS.format(subagent=SUBAGENT[agent]),
        output=Seen,
        changes=["src/**"],
        max_corrections=1,
    )
    got: list[Seen] = []

    async def flow():
        got.append(await probe("a"))

    report = _pipeline(tmp_path, cache, agent, confined).run(flow, run_id=f"{agent}-{'confined' if confined else 'open'}")
    run_dir = tmp_path / "runs" / f"{agent}-{'confined' if confined else 'open'}"
    rows = [json.loads(line) for line in (run_dir / "launches.jsonl").read_text().splitlines()]
    assert report.ok, [r.get("stderr_tail") for r in rows]
    return got[0], rows[-1], run_dir


def _called_mcp(run_dir: Path) -> bool:
    """Whether the run's coding agent called the MCP server's tool, by its transcripts: Claude Code's
    `tool_use` of `mcp__where__where`, Codex's `mcp_tool_call`, omp's call of
    `mcp__plugin_where_where` (a server of the task's plugin)."""
    text = "".join(f.read_text() for f in (run_dir / "streams").glob("*.jsonl"))
    return any(f'"{name}"' in text for name in ("mcp__where__where", "mcp_tool_call", "mcp__plugin_where_where"))


def _mentions(since: float, text: str) -> list[str]:
    """The files of Claude Code's, Codex's and omp's own places on this host (`~/.claude.json`,
    `~/.claude`, `~/.codex`, `~/.omp`) changed since `since` that hold `text`."""
    found = []
    places = [Path.home() / ".claude.json", *(p for d in (".claude", ".codex", ".omp") for p in (Path.home() / d).rglob("*"))]
    for path in places:
        try:
            if path.is_file() and path.stat().st_mtime >= since and text.encode() in path.read_bytes():
                found.append(str(path))
        except OSError:
            continue
    return found


@pytest.mark.parametrize("agent", sorted(ROUTES))
def test_a_confined_coding_agent_reaches_its_api_through_the_egress_and_runs_what_it_starts_inside(
    agent: str, tmp_path: Path, outside_tmp: Path
):
    chosen = _credential(agent)
    if chosen is None:
        pytest.skip(f"no secret of {agent} is set and this host has no login of it")
    credential, api = chosen
    on_login = credential["type"] == "subscription"
    reader = create_backend(agent)
    before = reader.read_login(LOGINS[agent].read()) if on_login else None
    open_seen, open_row, open_dir = _run(tmp_path, outside_tmp, agent, confined=False)
    started = time.time()
    seen, row, run_dir = _run(tmp_path, outside_tmp, agent, confined=True)
    record = row["confinement"]
    assert record["held"], record
    # L1: the API through the egress, the route's name in its log.
    log = [json.loads(line) for line in Path(record["egress"]).read_text().splitlines()]
    assert any(r.get("name") == api for r in log), log[:5]
    passed = sorted({r["name"] for r in log if not r.get("why")})
    refused = sorted({f"{r['name']}:{r['port']} ({r['why']})" for r in log if r.get("why")})
    print(f"\n{agent} on {credential['type']}: the egress let through {passed}, refused {refused}")
    # L2: its state in its own state directory, which is its HOME; nothing of the worker's home.
    assert ".ssh" not in seen.home.split()
    outside = _mentions(started, str(Path(record["egress"]).parent.parent))  # the confined run's worker directory
    print(f"{agent}: `ls -a ~` inside: {seen.home.split()}; files of this host's {agent} directories naming the copy: {outside}")
    assert outside == []
    # L5: the copy of the login comes back only as a refresh of the same account.
    if on_login:
        after = reader.read_login(LOGINS[agent].read())
        assert before is not None and after is not None and after.account == before.account
        print(f"{agent}: login copy {record['login']} {record['login_why']!r}; fresh before {before.fresh}, after {after.fresh}")
        assert after.fresh >= before.fresh
        assert record["login"] in ("written", "unchanged", "not_newer"), record
    # L8: the MCP server ran inside, seeing no home of the worker's and no /etc/shadow, when the
    # coding agent's model gets its tool at all (it did unconfined); the subagent's command ran.
    if _called_mcp(open_dir):
        assert _called_mcp(run_dir), seen.mcp
        where = json.loads(seen.mcp)
        print(f"{agent}: the MCP server saw HOME holding {where['home_entries']}")
        assert where["home"] is False and where["etc_shadow"] is False
    else:
        print(f"{agent}: its model got no MCP tool unconfined either, so the MCP server inside is not shown: {seen.mcp[:200]!r}")
    assert "main.py" in seen.subagent
    # L9: shell commands ran with the coding agent's own sandbox off. The model may run its steps
    # in one shell call and put a line of another step's in `shell` (an `exit=0` it echoed).
    assert "42" in seen.shell.split(), seen.shell
    assert (tmp_path / "confined" / "src" / "ran.txt").read_text().strip() == "done"
    # L11: the start time a confinement adds.
    added = row["wall_s"] - open_row["wall_s"]
    print(f"{agent}: unconfined {open_row['wall_s']:.1f}s, confined {row['wall_s']:.1f}s, added {added:+.1f}s")
    print(f"{agent}: cost unconfined {open_row.get('cost_usd')}, confined {row.get('cost_usd')} USD")
    assert "42" in open_seen.shell.split(), open_seen.shell


class Note(BaseModel):
    text: str


class Noted(BaseModel):
    count: int


def test_a_confined_coding_agent_emits_rows_through_the_worker_to_the_flow(tmp_path: Path, outside_tmp: Path):
    chosen = _credential("claude")
    if chosen is None:
        pytest.skip("no secret of claude is set and this host has no login of it")
    credential, _ = chosen
    project = tmp_path / "emits"
    (project / "src").mkdir(parents=True)
    worker = ["env", f"XDG_CACHE_HOME={outside_tmp}", sys.executable, "-m", "contraagent", "worker"]
    task = {"agent": "claude", "model": ROUTES["claude"], "worker": "box", "credential": "route", "max_turns": 10, "timeout_s": 300}
    task["confinement"] = {"write": ["src"], "network": []}
    config = PipelineConfig({"workers": {"box": {"command": worker}}, "credentials": {"route": credential}, "tasks": {"noter": task}})
    noter = agent_task(
        "noter",
        instructions=(
            'Call the `emit` tool twice: first with the text "one", then with the text "two". '
            "Then write your output file, with `count` the number of rows you emitted."
        ),
        output=Noted,
        emits=Note,
        max_corrections=1,
    )
    rows: list[Note] = []
    got: list[Noted] = []

    async def flow():
        pending = noter("a")
        async for row in pending.emitted():
            rows.append(row)
        got.append(await pending)

    report = Pipeline(config, runs_dir=tmp_path / "runs", cwd=project).run(flow, run_id="emits")
    launches = [json.loads(line) for line in (tmp_path / "runs" / "emits" / "launches.jsonl").read_text().splitlines()]
    assert report.ok, [r.get("stderr_tail") for r in launches]
    assert launches[-1]["confinement"]["held"]
    print(f"\nclaude confined emitted {[r.text for r in rows]}; cost {sum(r.get('cost_usd') or 0 for r in launches)} USD")
    assert [r.text for r in rows] == ["one", "two"] and got[0].count == 2
