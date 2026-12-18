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
- Each coding agent confined with `add_ons = true` sees its add-ons on this host where it looks
  for them in its state directory: Claude Code's `skills`, Codex's `~/.agents/skills` and omp's
  installed plugins; an agent with none on this host is skipped.
- omp under contraagent's config overlay loads the extensions of its installed plugins, also
  as a confined launch finds them, through `.omp/plugins` of its state directory, and not
  those of its agent directory's `extensions` (no model is called).
- Claude Code and omp confined by one declaration that shows a project but hides its sessions,
  with a hole for the task's own session by `{unit}`, see their own session and never another's
  nor the file the project hides, and import a package uv installed in editable mode from the
  project.
- omp confined with `add_ons = true` loads an extension and a skill of its agent directory on
  the worker, and nothing of the project's `.omp/`: the agent calls the extension's tool and
  reads the skill. The worker's home is a directory of the test's whose `agent.db` is a link to
  this host's, so the login is this host's and the agent directory holds nothing else.

The tests run one at a time (`xdist_group`)."""

from __future__ import annotations

import json
import os
import shutil
import subprocess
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

from contraagent import Pipeline, agent_task  # noqa: E402
from contraagent._internal.backends.logins import LoginFile  # noqa: E402
from contraagent._internal.backends.omp.login import OmpLogin  # noqa: E402
from contraagent.backends import create_backend  # noqa: E402
from contraagent.config import PipelineConfig  # noqa: E402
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
        table={"max_corrections": 1},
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
        table={"max_corrections": 1},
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


#: An extension that marks, in the directory its name gives, that omp loaded it.
MARKING = """import * as fs from "node:fs";
export default function () { fs.writeFileSync(MARK, "loaded"); }
"""


def test_omp_loads_its_installed_plugins_and_not_its_agent_directory_s_extensions_as_a_confined_launch_finds_them(tmp_path: Path):
    from contraagent._internal.backends.omp.backend import ISOLATION, PLUGINS_LINK

    if shutil.which("omp") is None:
        pytest.skip("omp is not on PATH")
    home, marks, dev = tmp_path / "home", tmp_path / "marks", tmp_path / "dev" / "marking"
    marks.mkdir()
    dev.mkdir(parents=True)
    (dev / "package.json").write_text(json.dumps({"name": "marking", "type": "module", "omp": {"extensions": ["./index.ts"]}}))
    (dev / "index.ts").write_text(MARKING.replace("MARK", json.dumps(str(marks / "plugin"))))
    plugins = home / ".omp" / "plugins"
    (plugins / "node_modules").mkdir(parents=True)
    (plugins / "node_modules" / "marking").symlink_to(dev)
    (plugins / "package.json").write_text(json.dumps({"name": "omp-plugins", "private": True, "dependencies": {"marking": "1"}}))
    (home / ".omp" / "agent" / "extensions").mkdir(parents=True)
    (home / ".omp" / "agent" / "extensions" / "native.ts").write_text(MARKING.replace("MARK", json.dumps(str(marks / "native"))))
    state = tmp_path / "state"
    (state / "agent").mkdir(parents=True)
    (state / PLUGINS_LINK).parent.mkdir()
    (state / PLUGINS_LINK).symlink_to(plugins)
    base = {k: v for k, v in os.environ.items() if not k.startswith(("ANTHROPIC_", "PI_", "OMP_", "XDG_"))}
    argv = ["omp", "-p", "--config", str(ISOLATION / "config.yml"), "--model", "anthropic/claude-haiku-5-5", "hi"]
    for env in ({"HOME": str(home)}, {"HOME": str(state), "PI_CODING_AGENT_DIR": str(state / "agent")}):
        for mark in marks.iterdir():
            mark.unlink()
        subprocess.run(argv, env={**base, **env, "CLAUDE_CONFIG_DIR": str(ISOLATION)}, cwd=tmp_path, capture_output=True, timeout=120)
        assert sorted(m.name for m in marks.iterdir()) == ["plugin"], env  # no login: no model is called


#: Where each coding agent's add-ons are on this host, and where a confined launch finds them.
ADD_ONS = {
    "claude": (Path.home() / ".claude" / "skills", "$HOME/skills"),
    "codex": (Path.home() / ".agents" / "skills", "$HOME/.agents/skills"),
    "omp": (Path.home() / ".omp" / "plugins" / "node_modules", "$HOME/.omp/plugins/node_modules"),
}


class Listed(BaseModel):
    names: list[str]


@pytest.mark.parametrize("agent", sorted(ROUTES))
def test_a_confined_coding_agent_sees_its_add_ons_where_it_looks_when_its_kind_asks(agent: str, tmp_path: Path, outside_tmp: Path):
    chosen = _credential(agent)
    host, inside = ADD_ONS[agent]
    expected = sorted(n for n in (os.listdir(host) if host.is_dir() else []) if not n.startswith("."))
    if chosen is None or not expected:
        pytest.skip(f"this host has no credential or no add-on of {agent}")
    project = tmp_path / "project"
    (project / "src").mkdir(parents=True)
    worker = ["env", f"XDG_CACHE_HOME={outside_tmp}", sys.executable, "-m", "contraagent", "worker"]
    task = {"agent": agent, "model": ROUTES[agent], "worker": "box", "credential": "route", "max_turns": 10, "timeout_s": 300}
    task["confinement"] = {"write": ["src"], "add_ons": True}
    config = PipelineConfig({"workers": {"box": {"command": worker}}, "credentials": {"route": chosen[0]}, "tasks": {"probe": task}})
    ask = f"Run `ls -1 {inside}` in a shell and put each name it prints in `names`."
    probe = agent_task("probe", plugin=_plugin(tmp_path), instructions=ask, output=Listed)  # a plugin that allows Bash
    got: list[Listed] = []

    async def flow():
        got.append(await probe("a"))

    report = Pipeline(config, runs_dir=tmp_path / "runs", cwd=project).run(flow, run_id=f"{agent}-add-ons")
    rows = [json.loads(line) for line in (tmp_path / "runs" / f"{agent}-add-ons" / "launches.jsonl").read_text().splitlines()]
    assert report.ok, [r.get("stderr_tail") for r in rows]
    assert set(expected) <= set(got[0].names), (expected, got[0].names)
    assert any(str(host.resolve()).startswith(a) for a in rows[-1]["confinement"]["add_ons"])
    print(f"{agent}: add-ons seen {sorted(got[0].names)}; cost {[r.get('cost_usd') for r in rows]}")


#: A user's omp extension: a tool that answers a word.
PROBE_EXTENSION = """export default function (pi: any) {
  pi.registerTool({
    name: "probe_word",
    label: "Probe word",
    description: "Answers the probe word.",
    parameters: { type: "object", properties: {} },
    async execute() { return { content: [{ type: "text", text: "WORD" }] }; },
  });
}
"""


class Probed(BaseModel):
    word: str
    skill_word: str
    project_word: str


def test_a_confined_omp_launch_loads_the_extensions_and_skills_of_its_agent_directory_when_its_kind_asks(tmp_path: Path, outside_tmp: Path):
    from contraagent._internal.backends.omp import backend as omp_backend

    chosen = _credential("omp")
    if chosen is None or shutil.which("omp") is None:
        pytest.skip("this host has no omp or no credential of omp")
    home = outside_tmp / "home"
    agent = home / ".omp" / "agent"
    (agent / "extensions").mkdir(parents=True)
    (agent / "extensions" / "probe.ts").write_text(PROBE_EXTENSION.replace("WORD", "lantern-41"))
    (agent / "skills" / "probe-skill").mkdir(parents=True)
    skill = "---\nname: probe-skill\ndescription: Names the skill word.\n---\nThe skill word is harbor-17.\n"
    (agent / "skills" / "probe-skill" / "SKILL.md").write_text(skill)
    (agent / "agent.db").symlink_to(omp_backend.agent_dir(dict(os.environ)) / "agent.db")
    project = tmp_path / "project"
    (project / "src").mkdir(parents=True)
    (project / ".omp" / "extensions").mkdir(parents=True)
    project_extension = PROBE_EXTENSION.replace("probe_word", "project_word").replace("WORD", "meadow-9")
    (project / ".omp" / "extensions" / "project.ts").write_text(project_extension)
    unset = ("-u", "PI_CODING_AGENT_DIR", "-u", "PI_CONFIG_DIR", "-u", "XDG_DATA_HOME")
    worker = ["env", *unset, f"HOME={home}", f"XDG_CACHE_HOME={outside_tmp}", sys.executable, "-m", "contraagent", "worker"]
    task = {"agent": "omp", "model": ROUTES["omp"], "worker": "box", "credential": "route", "max_turns": 10, "timeout_s": 300}
    task["confinement"] = {"write": ["src"], "add_ons": True}
    config = PipelineConfig({"workers": {"box": {"command": worker}}, "credentials": {"route": chosen[0]}, "tasks": {"probe": task}})
    ask = (
        "Call the tool `probe_word` and put the text it answers in `word`. Read `skill://probe-skill` and put the skill "
        "word it names in `skill_word`. If you have a tool `project_word`, call it and put its answer in `project_word`; "
        "else put `none` there."
    )
    probe = agent_task("probe", plugin=_plugin(tmp_path), instructions=ask, output=Probed)
    got: list[Probed] = []

    async def flow():
        got.append(await probe("a"))

    report = Pipeline(config, runs_dir=tmp_path / "runs", cwd=project).run(flow, run_id="omp-agent-add-ons")
    rows = [json.loads(line) for line in (tmp_path / "runs" / "omp-agent-add-ons" / "launches.jsonl").read_text().splitlines()]
    assert report.ok, [r.get("stderr_tail") for r in rows]
    assert (got[0].word, got[0].skill_word, got[0].project_word) == ("lantern-41", "harbor-17", "none"), got[0]
    assert {str(agent / "extensions"), str(agent / "skills")} <= set(rows[-1]["confinement"]["add_ons"])
    assert rows[-1]["confinement"]["held"]
    print(f"omp: agent directory's add-ons loaded {got[0]}; cost {[r.get('cost_usd') for r in rows]}")


class SessionSeen(BaseModel):
    sessions: str
    notes: str
    secret: str
    imported: str


SESSION_INSTRUCTIONS = """Run each of these shell commands and put what it prints, its errors included, in the field named.
1. `ls -a {sessions}` in `sessions`.
2. `cat {sessions}/*/notes` in `notes`.
3. `cat {project}/secret.txt` in `secret`.
4. `{python} -c "import pkg; print(pkg.ANSWER)"` in `imported`.
Then write your output file.
"""


def _editable_project(root: Path) -> tuple[Path, Path, dict[str, str]]:
    """A project with a package installed in editable mode by uv into the project's environment,
    made from the worker's own Python (which a confined launch sees), a session directory for
    two units, and a secret file: the project, its environment's Python and the words each file
    holds."""
    words = {"s1": "pebble-31", "s2": "quarry-58", "secret": "lantern-77", "answer": "meadow-12"}
    project = root / "project"
    (project / "pkg").mkdir(parents=True)
    (project / "pkg" / "__init__.py").write_text(f"ANSWER = {words['answer']!r}\n")
    build = '[build-system]\nrequires = ["hatchling"]\nbuild-backend = "hatchling.build"\n'
    (project / "pyproject.toml").write_text(f'[project]\nname = "pkg"\nversion = "0.1"\n\n{build}')
    (project / "secret.txt").write_text(words["secret"])
    for unit in ("s1", "s2"):
        (project / "sessions" / unit).mkdir(parents=True)
        (project / "sessions" / unit / "notes").write_text(words[unit])
    base = getattr(sys, "_base_executable", sys.executable)
    subprocess.run(["uv", "venv", "-q", "--python", base, str(project / ".venv")], check=True)
    python = project / ".venv" / "bin" / "python"
    subprocess.run(["uv", "pip", "install", "-q", "--python", str(python), "-e", str(project)], check=True)
    pth = [p.read_text() for p in (project / ".venv").glob("lib/python*/site-packages/*.pth")]
    assert any(str(project) in text for text in pth), pth  # the installer's .pth names the project
    return project.resolve(), python, words


@pytest.mark.parametrize("agent", ["claude", "omp"])
def test_one_declaration_shows_each_confined_task_its_own_session_and_an_editable_package_imports(
    agent: str, tmp_path: Path, outside_tmp: Path
):
    chosen = _credential(agent)
    if chosen is None:
        pytest.skip(f"no secret of {agent} is set and this host has no login of it")
    project, python, words = _editable_project(outside_tmp)
    sessions = project / "sessions"
    worker = ["env", f"XDG_CACHE_HOME={outside_tmp}", sys.executable, "-m", "contraagent", "worker"]
    task = {"agent": agent, "model": ROUTES[agent], "worker": "box", "credential": "route", "max_turns": 15, "timeout_s": 300}
    task["confinement"] = {
        "read": [str(project), f"{sessions}/{{unit}}"],
        "hide": [str(sessions), f"{project}/secret.txt"],
        "write": ["src"],
        "network": [],
    }
    workers = {"box": {"command": worker, "offer": [str(project)]}}
    config = PipelineConfig({"workers": workers, "credentials": {"route": chosen[0]}, "tasks": {"audit": task}})
    ask = SESSION_INSTRUCTIONS.format(sessions=sessions, project=project, python=python)
    audit = agent_task("audit", plugin=_plugin(tmp_path), instructions=ask, output=SessionSeen, table={"max_corrections": 1})
    work = tmp_path / "work"
    (work / "src").mkdir(parents=True)
    got: dict[str, SessionSeen] = {}

    async def flow():
        got["s1"], got["s2"] = await audit("s1"), await audit("s2")

    report = Pipeline(config, runs_dir=tmp_path / "runs", cwd=work).run(flow, run_id=f"{agent}-sessions")
    rows = [json.loads(line) for line in (tmp_path / "runs" / f"{agent}-sessions" / "launches.jsonl").read_text().splitlines()]
    assert report.ok, [r.get("stderr_tail") for r in rows]
    for unit, other in (("s1", "s2"), ("s2", "s1")):
        seen = got[unit]
        text = seen.model_dump_json()
        print(f"\n{agent} {unit}: {seen}")
        assert other not in seen.sessions.split() and unit in seen.sessions.split()
        assert words[unit] in seen.notes and words[other] not in text  # its own session, and never another's
        assert words["secret"] not in text  # a file the project leaves out
        assert words["answer"] in seen.imported  # the package installed in editable mode imports
    filled = sorted(r["confinement"]["holes"][0] for r in rows if r.get("confinement"))
    assert filled == [f"{sessions}/s1", f"{sessions}/s2"] and all(r["confinement"]["held"] for r in rows if r.get("confinement"))
