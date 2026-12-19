"""Claude Code and Codex confined on a worker of this host: what each backend needs (`Needs`), and
the command and the variables a confined launch of each gets inside. The coding agent is a
script under the agent's name that writes what it was given as its output and prints a
recording of the real CLI (`tests/fixtures/<agent>/<version>/json.jsonl`), so the backend reads
a real stream. A launch of the real CLI is a live test (`tests/live/test_live_confined.py`).

The tests that start bubblewrap skip where it or user namespaces are missing (`test_confined.py`)."""

from __future__ import annotations

import json
import os
import shutil
import sys
import tempfile
from collections.abc import Generator
from pathlib import Path

import pytest
from pydantic import BaseModel

from contraagent import Pipeline, agent_task
from contraagent._internal.backends.base import SYSTEM_PATH, installed
from contraagent._internal.backends.claude.backend import ClaudeBackend
from contraagent._internal.backends.codex.backend import CodexBackend
from contraagent._internal.backends.credentials import parse_credential
from contraagent._internal.backends.launch import Confinement, Launch
from contraagent._internal.backends.logins import LoginFile
from contraagent._internal.backends.process import confined_in
from contraagent._internal.remote import bwrap
from contraagent.config import PipelineConfig
from fake_cli import write_fake_cli
from test_confined import needs_bwrap

pytestmark = pytest.mark.skipif(sys.platform == "win32", reason="a worker runs on Linux and macOS")

FIXTURES = Path(__file__).parent / "fixtures"
SECRET = "sk-confined-test"


def _credential(table: dict) -> Launch:
    return Launch(prompt="", credential=parse_credential("c", table))


# --- what each backend needs -----------------------------------------------------------------


def test_claude_needs_its_install_its_defaults_and_the_names_of_its_credential(tmp_path: Path):
    bindir = tmp_path / "bin"
    versions = tmp_path / "share" / "versions"
    versions.mkdir(parents=True)
    (versions / "2.1.347").write_bytes(b"\x7fELF")
    (versions / "2.1.347").chmod(0o755)
    bindir.mkdir()
    (bindir / "claude").symlink_to(versions / "2.1.347")
    backend = ClaudeBackend(base_env={"PATH": str(bindir)})
    needs = backend.confined(_credential({"type": "api_key", "provider": "anthropic", "key": "env:K"}))
    assert needs is not None
    assert needs.install == (str(bindir / "claude"), str(versions / "2.1.347"))
    env = dict(needs.env)
    assert env["PATH"] == os.pathsep.join((str(bindir), *SYSTEM_PATH))
    assert env["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] == "1" and env["CLAUDE_CODE_TMPDIR"] == "/tmp"
    assert needs.names == ("api.anthropic.com",)
    names = {
        "oauth_token": ({"type": "oauth_token", "token": "env:T"}, ("api.anthropic.com",)),
        "gateway": ({"type": "gateway", "base_url": "https://llm.example.com/anthropic", "token": "env:T"}, ("llm.example.com",)),
        "bedrock": ({"type": "bedrock", "region": "us-east-1", "bearer": "env:B"}, ("bedrock-runtime.us-east-1.amazonaws.com",)),
        "vertex": (
            {"type": "vertex", "project": "p", "region": "europe-west4", "credentials_file": "/k.json"},
            ("europe-west4-aiplatform.googleapis.com", "oauth2.googleapis.com"),
        ),
    }
    for table, expected in names.values():
        got = backend.confined(_credential(table))
        assert got is not None and got.names == expected and got.login is None, table
    refused = [
        {"type": "bedrock", "region": "us-east-1", "aws_profile": "p"},
        {"type": "vertex", "project": "p", "region": "europe-west4"},
    ]
    for table in refused:
        assert backend.confined(_credential(table)) is None, table


def test_claude_on_a_login_needs_its_credentials_file_and_the_login_s_names(tmp_path: Path):
    backend = ClaudeBackend(base_env={"PATH": "", "HOME": str(tmp_path)})
    login = ("api.anthropic.com", "platform.claude.com", "claude.ai")
    own = backend.confined(_credential({"type": "subscription"}))
    assert own is not None and own.names == login and own.login == LoginFile(tmp_path / ".claude" / ".credentials.json")
    named = backend.confined(_credential({"type": "subscription", "config_dir": str(tmp_path / "work")}))
    assert named is not None and named.login == LoginFile(tmp_path / "work" / ".credentials.json")
    env = ClaudeBackend(base_env={"PATH": "", "HOME": str(tmp_path), "CLAUDE_CONFIG_DIR": str(tmp_path / "cfg")})
    ambient = env.confined(_credential({"type": "ambient"}))
    assert ambient is not None and ambient.names == login and ambient.login == LoginFile(tmp_path / "cfg" / ".credentials.json")


def _asking(table: dict, add_ons: bool = True) -> Launch:
    return Launch(prompt="", credential=parse_credential("c", table), confinement=Confinement(add_ons=add_ons))


def _claude_home(home: Path) -> Path:
    """A Claude Code config directory with a skill, an agent, a command, two plugins installed for
    the user (one enabled) and one for a project, and its login and settings."""
    config = home / ".claude"
    for rel in ("skills/s/SKILL.md", "agents/a.md", "commands/c.md", "plugins/cache/m/on/1/x.md", "plugins/cache/m/off/1/x.md"):
        (config / rel).parent.mkdir(parents=True, exist_ok=True)
        (config / rel).write_text("x")
    entry = {"scope": "user", "installPath": str(config / "plugins/cache/m/on/1")}
    installed_ = {
        "on@m": [entry],
        "off@m": [{**entry, "installPath": str(config / "plugins/cache/m/off/1")}],
        "project@m": [{"scope": "project", "installPath": "/elsewhere"}],
    }
    (config / "plugins" / "installed_plugins.json").write_text(json.dumps({"version": 2, "plugins": installed_}))
    enabled = {"on@m": True, "off@m": False, "project@m": True}
    (config / "settings.json").write_text(json.dumps({"enabledPlugins": enabled, "env": {"TOKEN": "secret"}}))
    (config / ".credentials.json").write_text("{}")
    return config


def test_claude_shows_its_skills_agents_commands_and_enabled_plugins_only_when_asked(tmp_path: Path):
    config = _claude_home(tmp_path)
    backend = ClaudeBackend(base_env={"PATH": "", "HOME": str(tmp_path)})
    needs = backend.confined(_asking({"type": "subscription"}))
    assert needs is not None
    assert needs.add_ons == (*(str(config / d) for d in ("skills", "agents", "commands")), str(config / "plugins/cache/m/on/1"))
    assert needs.links == tuple((d, str(config / d)) for d in ("skills", "agents", "commands"))
    secrets = {str(config / n) for n in (".credentials.json", "settings.json", "settings.local.json", ".claude.json")}
    assert set(needs.secrets) == {*secrets, str(tmp_path / ".claude.json")}
    assert not any(a == str(config) or a.startswith(str(config / "plugins") + "/data") for a in needs.add_ons)
    unasked = backend.confined(_asking({"type": "subscription"}, add_ons=False))
    assert unasked is not None and unasked.add_ons == () and unasked.links == () and set(unasked.secrets) == set(needs.secrets)
    launch = Launch(prompt="p", credential=parse_credential("c", {"type": "subscription"}), confinement=Confinement(add_ons=True))
    assert backend.argv(launch)[backend.argv(launch).index("--setting-sources") + 1] == ""  # not confined: no add-ons
    with confined_in(tmp_path / "state"):
        argv = backend.argv(launch)
        plain = backend.argv(Launch(prompt="p", credential=launch.credential, confinement=Confinement()))
    assert argv[argv.index("--setting-sources") + 1] == "user" and plain[plain.index("--setting-sources") + 1] == ""
    assert [argv[i + 1] for i, a in enumerate(argv) if a == "--plugin-dir"] == [str(config / "plugins/cache/m/on/1")]
    assert "--plugin-dir" not in plain


def test_codex_shows_the_user_s_skills_after_its_plugins_and_its_prompts_only_when_asked(tmp_path: Path):
    codex = tmp_path / ".codex"
    for rel in ("prompts/p.md", "auth.json"):
        (codex / rel).parent.mkdir(parents=True, exist_ok=True)
        (codex / rel).write_text("{}")
    user = tmp_path / ".agents" / "skills"
    plugin = tmp_path / "plugin"
    for skills, name in ((user, "mine"), (user, "both"), (plugin / "skills", "both")):
        (skills / name).mkdir(parents=True, exist_ok=True)
        (skills / name / "SKILL.md").write_text(str(skills))
    backend = CodexBackend(base_env={"PATH": "", "HOME": str(tmp_path)})
    needs = backend.confined(_asking({"type": "subscription", "provider": "openai"}))
    assert needs is not None and needs.add_ons == (str(user), str(codex / "prompts"))
    assert needs.links == (("prompts", str(codex / "prompts")),)
    assert set(needs.secrets) == {str(codex / "auth.json"), str(codex / "config.toml")}
    unasked = backend.confined(_asking({"type": "subscription", "provider": "openai"}, add_ons=False))
    assert unasked is not None and unasked.add_ons == () and unasked.links == ()
    state = tmp_path / "state"
    state.mkdir()
    launch = Launch(
        prompt="p", plugin_dirs=(str(plugin),), credential=parse_credential("c", {"type": "ambient"}), confinement=Confinement(add_ons=True)
    )
    with confined_in(state):
        backend.skill_home(launch)
    linked = {e.name: os.path.realpath(e) for e in (state / ".agents" / "skills").iterdir()}
    assert linked == {"both": str((plugin / "skills" / "both").resolve()), "mine": str((user / "mine").resolve())}  # the plugin's first
    with confined_in(state):
        backend.skill_home(Launch(prompt="p", plugin_dirs=(str(plugin),), credential=launch.credential, confinement=Confinement()))
    assert {e.name for e in (state / ".agents" / "skills").iterdir()} == {"both"}


def test_a_gateway_whose_url_this_host_cannot_read_names_nothing_here():
    backend = ClaudeBackend(base_env={})
    needs = backend.confined(_credential({"type": "gateway", "base_url": "env:NO_SUCH_URL", "token": "env:T"}))
    assert needs is not None and needs.names == ()


def test_codex_needs_its_script_its_package_and_node(tmp_path: Path):
    package = tmp_path / "lib" / "node_modules" / "@openai" / "codex"
    (package / "bin").mkdir(parents=True)
    (package / "package.json").write_text("{}")
    (package / "bin" / "codex.js").write_text("#!/usr/bin/env node\n")
    (package / "bin" / "codex.js").chmod(0o755)
    bindir = tmp_path / "bin"
    bindir.mkdir()
    (bindir / "codex").symlink_to(package / "bin" / "codex.js")
    (bindir / "node").write_bytes(b"\x7fELF")
    (bindir / "node").chmod(0o755)
    backend = CodexBackend(base_env={"PATH": str(bindir)})
    needs = backend.confined(_credential({"type": "api_key", "provider": "openai", "key": "env:K"}))
    assert needs is not None
    assert needs.install == (str(bindir / "codex"), str(package / "bin" / "codex.js"), str(package), str(bindir / "node"))
    assert dict(needs.env)["PATH"].split(os.pathsep)[0] == str(bindir)
    assert needs.names == ("api.openai.com",)
    gateway = backend.confined(_credential({"type": "gateway", "provider": "acme", "base_url": "https://gw.example/v1", "token": "env:T"}))
    assert gateway is not None and gateway.names == ("gw.example",)
    assert backend.confined(_credential({"type": "api_key", "provider": "anthropic", "key": "env:K"})) is None
    home = CodexBackend(base_env={"PATH": str(bindir), "HOME": str(tmp_path)})
    chatgpt = home.confined(_credential({"type": "subscription", "provider": "openai"}))
    assert chatgpt is not None and chatgpt.names == ("chatgpt.com", "auth.openai.com")
    assert chatgpt.login == LoginFile(tmp_path / ".codex" / "auth.json")
    ambient = CodexBackend(base_env={"PATH": str(bindir), "CODEX_HOME": str(tmp_path / "ch")}).confined(_credential({"type": "ambient"}))
    assert ambient is not None and ambient.names == ("api.openai.com", "chatgpt.com", "auth.openai.com")
    assert ambient.login == LoginFile(tmp_path / "ch" / "auth.json")


def test_a_link_to_a_script_runs_as_the_script_and_a_link_to_a_program_keeps_its_path(tmp_path: Path):
    package = tmp_path / "lib" / "codex" / "bin"
    package.mkdir(parents=True)
    (package / "codex.js").write_text("#!/usr/bin/env node\n")
    (tmp_path / "python3.12").write_bytes(b"\x7fELF")
    bindir = tmp_path / "bin"
    bindir.mkdir()
    (bindir / "codex").symlink_to(package / "codex.js")
    (bindir / "python").symlink_to(tmp_path / "python3.12")
    for f in (package / "codex.js", tmp_path / "python3.12"):
        f.chmod(0o755)
    assert bwrap.resolve(["codex", "exec"], str(bindir)) == [str(package / "codex.js"), "exec"]
    assert bwrap.resolve(["python", "-I"], str(bindir)) == [str(bindir / "python"), "-I"]
    assert bwrap.resolve([str(bindir / "codex")], None) == [str(package / "codex.js")]
    assert bwrap.resolve(["no-such-program"], str(bindir)) == ["no-such-program"]


def test_a_program_that_is_not_installed_needs_nothing_shown():
    assert installed("no-such-coding-agent", "/nonexistent").paths == ()


# --- a confined launch of each ----------------------------------------------------------------


#: The fake CLI: what it was given, as its output, and whether each absolute path its command
#: line names exists inside; then the recording on its stdout.
FAKE = """
import json, os, re, sys
if "--version" in sys.argv:
    print(VERSION)
    sys.exit(0)
paths = [p for a in sys.argv[1:] for p in re.findall(r'(?:^|["=])(/[\\w./@+-]+)', a)]
call = json.load(open(os.environ["CONTRAAGENT_CALL"]))
out = call["output"]["path"]
with open(out, "w") as f:
    json.dump({"argv": sys.argv[1:], "env": dict(os.environ), "missing": [p for p in paths if not os.path.exists(p)]}, f)
sys.stdout.write(RECORDING)
"""


class Seen(BaseModel):
    argv: list[str]
    env: dict[str, str]
    missing: list[str]


@pytest.fixture
def outside_tmp() -> Generator[Path]:
    """A directory outside `/tmp` (a plan shows a new `/tmp`), removed after the test."""
    made = Path(tempfile.mkdtemp(prefix="contraagent-test-", dir="/var/tmp"))
    yield made
    shutil.rmtree(made, ignore_errors=True)


def _latest(agent: str) -> Path:
    return sorted((FIXTURES / agent).glob("*/json.jsonl"), key=lambda p: tuple(int(x) for x in p.parent.name.split(".")))[-1]


def _launch(tmp_path: Path, outside_tmp: Path, agent: str, version: str, credential: dict) -> Seen:
    bindir = outside_tmp / "bin"
    recording = _latest(agent).read_text()
    write_fake_cli(bindir, agent, f"VERSION = {version!r}\nRECORDING = {recording!r}\n{FAKE}")
    project = tmp_path / "project"
    (project / "src").mkdir(parents=True)
    (project / "src" / "main.py").write_text("main")
    given = {"PATH": f"{bindir}:{os.environ['PATH']}", "XDG_CACHE_HOME": str(outside_tmp), "CONFINED_TEST_KEY": SECRET, "WORKER_ONLY": "x"}
    worker = ["env", *(f"{k}={v}" for k, v in given.items()), sys.executable, "-m", "contraagent", "worker"]
    config = PipelineConfig(
        {
            "workers": {"box": {"command": worker, "timeout_grace_s": 5, "kill_grace_s": 11}},
            "credentials": {"key": credential},
            "tasks": {"fix": {"agent": agent, "worker": "box", "credential": "key", "confinement": {"write": ["src"]}}},
        }
    )
    fix = agent_task(
        "fix", instructions="Fix.", output=Seen, changes=["src/**"], table={"max_turns": 3, "timeout_s": 60, "max_corrections": 0}
    )
    got: list[Seen] = []

    async def flow():
        got.append(await fix("a"))

    report = Pipeline(config, runs_dir=tmp_path / "runs", cwd=project, progress=lambda line: None).run(flow)
    assert report.ok, [
        json.loads(line).get("stderr_tail") for log in (tmp_path / "runs").glob("*/launches.jsonl") for line in log.read_text().splitlines()
    ]
    return got[0]


def _common(seen: Seen, bindir: Path) -> dict[str, str]:
    """The variables every confined launch has, checked; the rest, returned."""
    env = {k: v for k, v in seen.env.items() if not k.startswith("CONTRAAGENT_") and k != "LC_CTYPE"}
    assert seen.missing == []
    assert "WORKER_ONLY" not in env
    assert env.pop("TMPDIR") == "/tmp"
    assert env.pop("PATH").split(os.pathsep)[0] == str(bindir)
    for proxy in ("HTTPS_PROXY", "HTTP_PROXY", "https_proxy", "http_proxy"):
        assert env.pop(proxy).startswith("http://127.0.0.1:")
    return env


@needs_bwrap
def test_claude_code_runs_confined_with_its_state_in_the_launch_s_state_directory(tmp_path: Path, outside_tmp: Path):
    version = _latest("claude").parent.name
    seen = _launch(tmp_path, outside_tmp, "claude", f"{version} (Claude Code)", {"type": "oauth_token", "token": "env:CONFINED_TEST_KEY"})
    env = _common(seen, outside_tmp / "bin")
    home = env.pop("HOME")
    assert env.pop("CLAUDE_CONFIG_DIR") == home and Path(home).is_relative_to(outside_tmp)
    assert env.pop("CLAUDE_CODE_OAUTH_TOKEN") == SECRET
    assert env == {
        "CLAUDE_CODE_DISABLE_CLAUDE_MDS": "1",
        "CLAUDE_CODE_DISABLE_AUTO_MEMORY": "1",
        "AGMSG_SKIP": "1",
        "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
        "DISABLE_AUTOUPDATER": "1",
        "CLAUDE_CODE_TMPDIR": "/tmp",
    }
    assert seen.argv[0] == "-p" and "--model" in seen.argv


@needs_bwrap
def test_codex_runs_confined_with_its_own_sandbox_off(tmp_path: Path, outside_tmp: Path):
    version = _latest("codex").parent.name
    seen = _launch(
        tmp_path, outside_tmp, "codex", f"codex-cli {version}", {"type": "api_key", "provider": "openai", "key": "env:CONFINED_TEST_KEY"}
    )
    env = _common(seen, outside_tmp / "bin")
    home = env.pop("HOME")
    assert env.pop("CODEX_HOME") == home and Path(home).is_relative_to(outside_tmp)
    assert env == {"CODEX_API_KEY": SECRET}
    assert 'sandbox_mode="danger-full-access"' in seen.argv
    assert "analytics.enabled=false" in seen.argv and "check_for_update_on_startup=false" in seen.argv
    assert not any("writable_roots" in a or "set.TMPDIR" in a for a in seen.argv)
    assert f"shell_environment_policy.set.HOME={json_string(home)}" in seen.argv


def json_string(text: str) -> str:
    return '"' + text.replace("\\", "\\\\").replace('"', '\\"') + '"'
