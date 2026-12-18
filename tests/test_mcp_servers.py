"""The MCP servers a task's coding agent gets (`Pipeline(mcp_servers=)`, `McpServers`):
built per task from its params and its plugin's `.mcp.json`, and given to each coding
agent as it takes a plugin's."""

import json
from pathlib import Path

import pytest
from pydantic import BaseModel

from contraagent import Pipeline, agent_task
from contraagent._internal.routing.config import RUN_KEYS
from contraagent.backends import ClaudeBackend, CodexBackend, Launch, OmpBackend
from contraagent.plugins import new_plugin
from contraagent.testing import StubAgent


class Note(BaseModel):
    title: str


class Topic(BaseModel):
    index: str


@pytest.fixture
def plugin_dir(tmp_path):
    root = tmp_path / "plugins" / "write"
    new_plugin(root)
    (root / ".mcp.json").write_text(json.dumps({"mcpServers": {"docs": {"command": "docs-server"}}}), encoding="utf-8")
    return root


def run(tmp_path, agent, flow, **options):
    run = {key: options.pop(key) for key in list(options) if key in RUN_KEYS}
    pipeline = Pipeline({"run": run}, runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path, **options)
    return pipeline.run(flow)


def given(launch) -> dict | None:
    """The servers the launch's MCP config file holds, by name; None for no file."""
    path = launch.launch.mcp_config
    return None if path is None else json.loads(Path(path).read_text(encoding="utf-8"))["mcpServers"]


def test_the_function_adds_a_server_built_from_the_task_s_params_to_the_plugin_s(tmp_path, plugin_dir):
    write = agent_task("write", plugin=plugin_dir, params=Topic, output=Note, table={"max_turns": 5, "timeout_s": 60})
    calls = []

    def servers(task, params, plugin_servers):
        calls.append((task.key, params, plugin_servers))
        return {**plugin_servers, "index": {"command": "index-server", "args": ["--root", params["index"], "--unit", task.unit]}}

    agent = StubAgent({"write": {"title": "t"}})
    report = run(tmp_path, agent, lambda: write("alpha", Topic(index="indexes/alpha")), mcp_servers=servers)
    assert report.ok, report.failed
    assert calls == [("write-alpha", {"index": "indexes/alpha"}, {"docs": {"command": "docs-server"}})]
    [launch] = agent.launches
    assert given(launch) == {
        "docs": {"command": "docs-server"},
        "index": {"command": "index-server", "args": ["--root", "indexes/alpha", "--unit", "alpha"]},
    }
    path = Path(launch.launch.mcp_config)
    assert not path.is_relative_to(report.run_dir) and not path.is_relative_to(plugin_dir)  # never in the run's records


def test_the_example_gives_each_research_task_an_index_over_its_own_collection(tmp_path):
    from contraagent.docs.examples.mcp import flow as example

    agent = StubAgent({"research": {"text": "a", "sources": []}})
    pipeline = example.pipeline(runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path)
    assert pipeline.check(example.research_all, topics={"reports": "q"}).ok
    report = pipeline.run(example.research_all, topics={"reports": "What changed?", "reviews": "Who wrote the most?"})
    assert report.ok, report.failed
    by_unit = {launch.unit: given(launch) for launch in agent.launches}
    assert by_unit == {
        unit: {
            "glossary": {"command": "glossary-server", "args": ["--stdio"]},
            "index": {"command": "index-server", "args": ["--stdio", "--root", f"collections/{unit}"]},
        }
        for unit in ("reports", "reviews")
    }
    # On Claude Code a role's `tools:` is the whole set of its tools, and `settings.json` allows
    # an MCP tool without asking: both name every server the tasks get.
    from contraagent._internal.pipeline.spec import role_tools

    plugin = Path(example.__file__).parent / "plugins" / "research"
    servers = {f"mcp__{name}" for name in by_unit["reports"]}
    assert servers <= set(role_tools((plugin / "agents" / "worker.md").read_text(encoding="utf-8")) or [])
    assert servers <= set(json.loads((plugin / "settings.json").read_text(encoding="utf-8"))["permissions"]["allow"])


def test_none_keeps_the_plugin_s_and_an_empty_table_gives_none(tmp_path, plugin_dir):
    write = agent_task("write", plugin=plugin_dir, output=Note, table={"max_turns": 5, "timeout_s": 60})
    agent = StubAgent({"write": {"title": "t"}})
    run(
        tmp_path,
        agent,
        lambda: [write("alpha"), write("beta")],
        mcp_servers=lambda task, params, servers: {} if task.unit == "beta" else None,
    )
    by_unit = {launch.unit: launch for launch in agent.launches}
    assert by_unit["alpha"].launch.mcp_config == str(plugin_dir / ".mcp.json")
    assert given(by_unit["beta"]) == {}


def test_a_task_with_no_plugin_gets_servers_too_and_a_light_launch_none(tmp_path):
    note = agent_task("note", instructions="Write a note.", output=Note, table={"max_turns": 5, "timeout_s": 60})
    judge = agent_task(
        "judge", instructions="Judge.", output=Note, output_from="message", tools=(), table={"max_turns": 1, "timeout_s": 60}
    )
    agent = StubAgent({"note": {"title": "t"}, "judge": {"title": "j"}})
    report = run(
        tmp_path, agent, lambda: [note("a"), judge("a")], mcp_servers=lambda task, params, servers: {"x": {"url": "http://127.0.0.1:9/mcp"}}
    )
    assert report.ok, report.failed
    by_kind = {launch.kind: launch for launch in agent.launches}
    assert given(by_kind["note"]) == {"x": {"url": "http://127.0.0.1:9/mcp"}}
    assert by_kind["judge"].launch.mcp_config is None


@pytest.mark.parametrize(
    ("returned", "said"),
    [
        (["docs"], "returned list"),
        ({"docs": {"args": ["x"]}}, "give it a command"),
        ({"docs": {"command": "x", "env": {"K": object()}}}, "JSON cannot hold"),
    ],
)
def test_check_reports_what_the_function_returns_that_is_no_table_of_servers(tmp_path, plugin_dir, returned, said):
    write = agent_task("write", plugin=plugin_dir, output=Note, table={"max_turns": 5, "timeout_s": 60})
    pipeline = Pipeline(None, backends=StubAgent({}).backends(), cwd=tmp_path, mcp_servers=lambda task, params, servers: returned)
    report = pipeline.check(lambda: write("alpha"))
    assert any(e.startswith("write-alpha: mcp_servers:") and said in e for e in report.errors), report.errors
    assert "plugins" in report.topics


def _servers_file(tmp_path: Path, servers: dict) -> str:
    path = tmp_path / "task.mcp.json"
    path.write_text(json.dumps({"mcpServers": servers}), encoding="utf-8")
    return str(path)


def _plugin_dirs(argv: list[str]) -> list[str]:
    return [argv[i + 1] for i, a in enumerate(argv) if a == "--plugin-dir"]


def test_omp_gets_a_copy_of_the_plugin_whose_mcp_json_is_the_task_s(tmp_path, plugin_dir):
    omp = OmpBackend()
    own = Launch(prompt="p", label="write-alpha", plugin_dirs=(str(plugin_dir),), mcp_config=str(plugin_dir / ".mcp.json"))
    assert _plugin_dirs(omp.argv(own)) == [str(plugin_dir)]
    servers = _servers_file(tmp_path, {"index": {"command": "i"}})
    [mirror] = _plugin_dirs(omp.argv(Launch(prompt="p", label="write-alpha", plugin_dirs=(str(plugin_dir),), mcp_config=servers)))
    assert mirror != str(plugin_dir)
    assert json.loads((Path(mirror) / ".mcp.json").read_text(encoding="utf-8")) == {"mcpServers": {"index": {"command": "i"}}}
    assert (Path(mirror) / "agents").resolve() == (plugin_dir / "agents").resolve()
    assert json.loads((plugin_dir / ".mcp.json").read_text(encoding="utf-8")) == {"mcpServers": {"docs": {"command": "docs-server"}}}
    [only] = _plugin_dirs(omp.argv(Launch(prompt="p", label="note-a", mcp_config=_servers_file(tmp_path, {"x": {"command": "x"}}))))
    assert sorted(p.name for p in Path(only).iterdir()) == [".claude-plugin", ".mcp.json"]


def test_claude_and_codex_take_the_task_s_file_as_they_take_a_plugin_s(tmp_path):
    path = _servers_file(tmp_path, {"index": {"command": "index-server", "args": ["--root", "r"]}})
    argv = ClaudeBackend(base_env={"PATH": str(tmp_path)}).argv(Launch(prompt="p", mcp_config=path))  # no claude to ask its version
    assert argv[argv.index("--mcp-config") + 1] == path and "--strict-mcp-config" in argv
    codex = CodexBackend().argv(Launch(prompt="p", mcp_config=path))
    assert any(a.startswith("mcp_servers.index=") and "index-server" in a for a in codex)  # the bare name: codex reads no quoted key


def test_a_function_that_raises_fails_the_launch_and_launches_nothing(tmp_path, plugin_dir):
    write = agent_task("write", plugin=plugin_dir, output=Note, table={"max_turns": 5, "timeout_s": 60, "retries": 0})

    def servers(task, params, plugin_servers):
        raise RuntimeError("no index for this unit")

    agent = StubAgent({"write": {"title": "t"}})
    report = run(tmp_path, agent, lambda: write("alpha"), mcp_servers=servers, retry_wait_s=0)
    assert not report.ok and not agent.launches
    result = report.results["write-alpha"]
    assert "no index for this unit" in (result.reason or ""), result


def test_codex_names_an_mcp_server_by_its_bare_name_and_refuses_one_it_cannot_read():
    """`codex -c` splits a dotted key on its dots and reads no quoted key: `mcp_servers."index"`
    names a server whose name holds the quotes, which codex never starts. The key is the name
    itself, and a name codex cannot read as one key is refused before the launch."""
    from contraagent._internal.backends.codex.backend import server_key
    from contraagent._internal.backends.process import LaunchError

    assert server_key("index-server_2") == "index-server_2"
    for bad in ("index.server", 'in"dex', "index server", ""):
        with pytest.raises(LaunchError, match="letters, digits"):
            server_key(bad)


def _codex_servers(argv: list[str]) -> dict[str, dict]:
    """The `mcp_servers.<name>=<table>` values of a codex command line, by name."""
    import tomllib

    values = [a.removeprefix("mcp_servers.") for a in argv if a.startswith("mcp_servers.")]
    return {name: tomllib.loads(f"s = {table}")["s"] for name, table in (v.split("=", 1) for v in values)}


def test_codex_approves_every_tool_of_a_launch_s_servers_beforehand_but_the_denied_ones(tmp_path):
    """`codex exec` has nobody to approve an MCP tool call and refuses one it would ask about:
    each server the launch is given, a plugin's or the task's own, has its tools approved
    (`default_tools_approval_mode`), allowed by name or not. A tool the task denies is not
    offered (`disabled_tools`); of a server it denies whole no tool is approved, as before."""
    from contraagent.config import Limits

    path = _servers_file(tmp_path, {name: {"command": f"{name}-server"} for name in ("docs", "index", "web", "shell")})
    denied = ("mcp__index__drop", "mcp__index__purge", "mcp__web", "mcp__shell__*", "Bash(rm:*)")
    launch = Launch(prompt="p", mcp_config=path, allowed_tools=("mcp__docs__search",), limits=Limits(disallowed_tools=denied))
    servers = _codex_servers(CodexBackend().argv(launch))
    assert set(servers) == {"docs", "index", "web", "shell"}
    assert servers["docs"]["default_tools_approval_mode"] == "approve" and "tools" not in servers["docs"]
    assert "disabled_tools" not in servers["docs"]
    assert servers["index"]["default_tools_approval_mode"] == "approve"
    assert servers["index"]["disabled_tools"] == ["drop", "purge"]
    for whole in ("web", "shell"):
        assert not {"default_tools_approval_mode", "disabled_tools", "tools"} & set(servers[whole]), servers[whole]
        assert servers[whole]["command"] == f"{whole}-server"  # still started: codex refuses each call of it
    bare = _codex_servers(CodexBackend().argv(Launch(prompt="p", mcp_config=path)))
    assert all(table["default_tools_approval_mode"] == "approve" for table in bare.values())
