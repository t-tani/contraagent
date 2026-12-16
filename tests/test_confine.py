"""A kind's confinement: how it is declared and configured, what `contraagent check` and the
run's start refuse, and the launches a run and a worker refuse. The worker's enforcement (its
canary, bubblewrap, `enter.py` and the egress) is in `tests/test_confined.py`.
`tests/test_lean_scenarios.py` holds the decisions of `remote/confine.py` against the Lean
description."""

from __future__ import annotations

import ipaddress
import json
import sys
from pathlib import Path

import pytest
from pydantic import BaseModel

from contraagent import Confinement, Pipeline, PipelineConfig, RoutingError, agent_task
from contraagent._internal.backends.claude import ClaudeBackend
from contraagent._internal.backends.launch import Launch, Limits, Needs, Stop
from contraagent._internal.remote import confine, frames
from contraagent._internal.remote.backend import RemoteBackend, _Copy, _ship_tree
from contraagent._internal.remote.client import WorkerClient
from contraagent._internal.routing.config import ConfigError
from contraagent._internal.routing.plan import RoutingPlan
from contraagent._internal.testing import StubAgent

HERE = Path(__file__).parent / "remote"


class Summary(BaseModel):
    summary: str


def _worker(tmp_path: Path) -> list[str]:
    """The command of a worker on this host that does not confine: no bubblewrap on its PATH."""
    given = {"PATH": str(HERE), "XDG_CACHE_HOME": str(tmp_path / "cache")}
    return ["env", *(f"{k}={v}" for k, v in given.items()), sys.executable, "-m", "contraagent", "worker"]


def _fix(**more: object):
    return agent_task("fix", instructions="Fix.", output=Summary, max_turns=3, timeout_s=60, **more)  # ty: ignore[no-matching-overload]


# --- the declaration and the config ------------------------------------------------------------


def test_the_config_replaces_the_declared_confinement_key_by_key(tmp_path: Path):
    fix = _fix(confinement=Confinement(read=["tests/**"], write=["src"], network=["pypi.org"]), worker="box", agent="stub")
    config = PipelineConfig(
        {"workers": {"box": {"command": ["true"]}}, "tasks": {"fix": {"confinement": {"write": ["lib"], "network": []}}}}
    )
    plan = RoutingPlan._build(config, ["fix"], StubAgent().backends(), declared={"fix": fix.config}, cwd=tmp_path)
    assert plan.configs["fix"].confinement == Confinement(read=("tests/**",), write=("lib",), network=())


def test_a_confinement_table_is_checked():
    config = PipelineConfig(
        {
            "tasks": {
                "fix": {"confinement": {"read": ["/etc/**"], "write": ["src/*", "../up"], "network": ["PyPI.org", "*.x.org"], "hosts": []}}
            }
        }
    )
    errors: list[str] = []
    assert config.task_tables(errors) == {}
    said = "\n".join(errors)
    assert "[tasks.fix.confinement] has unknown keys 'hosts'; expected read, write, network" in said
    assert "read holds '/etc/**': it is not inside the working directory" in said
    assert "write holds 'src/*': a write entry is a directory, not a pattern" in said
    assert "write holds '../up': it is not inside the working directory" in said
    assert "network holds 'PyPI.org': each is a DNS name in lower case" in said


def test_a_declared_confinement_is_checked_as_the_table_is():
    with pytest.raises(ConfigError, match=r"agent_task: \[fix.confinement\] write holds 'src/\*\*'"):
        _fix(confinement=Confinement(write=["src/**"]))


def test_a_worker_table_takes_read_and_network():
    workers = PipelineConfig({"workers": {"box": {"command": ["w"], "read": ["/opt/tools"], "network": ["pypi.internal"]}}}).workers()
    assert (workers["box"].read, workers["box"].network) == (("/opt/tools",), ("pypi.internal",))
    with pytest.raises(ConfigError, match=r"\[workers.box\].read must be a list of absolute paths"):
        PipelineConfig({"workers": {"box": {"command": ["w"], "read": ["opt"]}}}).workers()
    with pytest.raises(ConfigError, match=r"\[workers.box\].network holds 'http://x'"):
        PipelineConfig({"workers": {"box": {"command": ["w"], "network": ["http://x"]}}}).workers()


def test_a_launch_frame_carries_its_confinement():
    launch = Launch(prompt="p", confinement=Confinement(read=("a/**",), write=("src",), network=("*",)))
    assert frames.launch_from_json(json.loads(json.dumps(frames.launch_to_json(launch)))) == launch


# --- what the check and the run's start refuse -----------------------------------------------


def _check(tmp_path: Path, tasks: dict, workers: dict | None = None, credentials: dict | None = None, **declared: object) -> str:
    fix = _fix(**declared)
    config = PipelineConfig({"workers": workers or {}, "credentials": credentials or {}, "tasks": tasks})
    report = Pipeline(config, runs_dir=tmp_path / "runs", backends=StubAgent().backends(), cwd=tmp_path).check(lambda: [fix("a")])
    return "\n".join(report.errors)


def test_check_refuses_a_confined_kind_on_this_host(tmp_path: Path):
    said = _check(tmp_path, {"fix": {"agent": "stub", "confinement": {}}})
    assert "kind fix has a confinement and runs on this host: only a worker confines a launch" in said


def test_check_refuses_a_route_that_cannot_run_confined(tmp_path: Path):
    workers = {"box": {"command": ["true"]}}
    key = {"key": {"type": "api_key", "provider": "anthropic", "key": "env:NO_SUCH_KEY"}}
    said = _check(tmp_path, {"fix": {"agent": "opencode", "worker": "box", "credential": "key", "confinement": {}}}, workers, key)
    assert "kind fix has a confinement, and its route opencode@key cannot run confined" in said
    said = _check(tmp_path, {"fix": {"agent": "claude", "worker": "box", "credential": "key", "confinement": {}}}, workers, key)
    assert "cannot run confined" not in said


def test_check_refuses_a_login_and_the_host_s_own_credential(tmp_path: Path):
    workers = {"box": {"command": ["true"]}}
    said = _check(tmp_path, {"fix": {"agent": "stub", "worker": "box", "confinement": {}}}, workers)
    assert "its credential ambient is the worker host's own setup" in said
    assert "give the kind an api_key, oauth_token, gateway, bedrock or vertex credential" in said


def test_check_refuses_changes_a_confined_agent_could_not_make_or_that_reach_git(tmp_path: Path):
    workers = {"box": {"command": ["true"]}}
    tasks = {"fix": {"agent": "stub", "worker": "box", "confinement": {"write": ["src"]}}}
    said = _check(tmp_path, tasks, workers, changes=["src/**", "docs/**"])
    assert "kind fix's changes pattern 'docs/**' is under no directory of its confinement's write" in said
    assert "'src/**'" not in said
    said = _check(tmp_path, {"fix": {**tasks["fix"], "confinement": {"write": ["."]}}}, workers, changes=["**"])
    assert "kind fix's changes pattern '**' may cover .git" in said
    said = _check(tmp_path, {"fix": {**tasks["fix"], "confinement": {"write": ["."]}}}, workers, changes=["**", "!.git/**"])
    assert ".git" not in said


def test_check_refuses_a_worker_that_runs_confined_and_unconfined_kinds(tmp_path: Path):
    fix = _fix()
    lint = agent_task("lint", instructions="Lint.", output=Summary, max_turns=3, timeout_s=60)
    config = PipelineConfig(
        {
            "workers": {"box": {"command": ["true"]}},
            "tasks": {"fix": {"agent": "stub", "worker": "box", "confinement": {}}, "lint": {"agent": "stub", "worker": "box"}},
        }
    )
    report = Pipeline(config, runs_dir=tmp_path / "runs", backends=StubAgent().backends(), cwd=tmp_path).check(
        lambda: [fix("a"), lint("a")]
    )
    said = "\n".join(report.errors)
    assert "worker box runs kinds with a confinement and kind lint, which has none" in said
    assert "workers" in report.topics


def test_the_run_s_start_refuses_a_worker_that_does_not_confine(tmp_path: Path):
    fix = _fix()
    project = tmp_path / "project"
    project.mkdir()
    config = PipelineConfig(
        {
            "workers": {"box": {"command": _worker(tmp_path), "grace_s": 5, "kill_grace_s": 5}},
            "credentials": {"key": {"type": "api_key", "provider": "anthropic", "key": "env:NO_SUCH_KEY"}},
            "tasks": {"fix": {"agent": "stub", "worker": "box", "credential": "key", "confinement": {"read": ["**"]}}},
        }
    )
    stub = StubAgent()
    pipeline = Pipeline(config, runs_dir=tmp_path / "runs", backends=stub.backends(), cwd=project, log=lambda line: None)
    with pytest.raises(RoutingError, match=r"worker box does not confine: bubblewrap \(bwrap\) is not on its PATH"):
        pipeline.run(lambda: [fix("a")])
    assert not stub.launches
    assert not (tmp_path / "cache" / "contraagent" / "workers").exists() or not any(
        (tmp_path / "cache" / "contraagent" / "workers").glob("*/box/w/*")
    )


# --- the launches a run and a worker refuse ----------------------------------------------------


def _launch(tmp_path: Path) -> Launch:
    cwd = tmp_path / "project"
    cwd.mkdir(exist_ok=True)
    return Launch(prompt="p", label="fix-a", cwd=cwd, limits=Limits(timeout_s=30), confinement=Confinement())


@pytest.mark.skipif(sys.platform == "win32", reason="a worker runs on Linux and macOS")
def test_the_run_sends_no_confined_launch_to_a_worker_that_does_not_confine(tmp_path: Path):
    client = WorkerClient("box", _worker(tmp_path), run="uid-c1", grace_s=5, kill_grace_s=5)
    try:
        assert client.hello().canary == () and not client.hello().confines()
        result = RemoteBackend(ClaudeBackend(), client).run(_launch(tmp_path))
    finally:
        client.close()
    assert result.stop is Stop.LAUNCH_FAILED and not result.retryable
    assert "worker box: it does not confine: bubblewrap (bwrap) is not on its PATH" in result.stderr_tail


@pytest.mark.skipif(sys.platform == "win32", reason="a worker runs on Linux and macOS")
def test_a_worker_that_does_not_confine_refuses_a_confined_launch(tmp_path: Path):
    client = WorkerClient("box", _worker(tmp_path), run="uid-c2", grace_s=5, kill_grace_s=5)
    passed = confine.Hello("linux", confine.Bwrap.FOUND, tuple((p.item, p.expected[0]) for p in confine.PROBES))
    try:
        client._open().confinement = passed  # a run that believes the worker confines sends it
        result = RemoteBackend(ClaudeBackend(), client).run(_launch(tmp_path))
    finally:
        client.close()
    assert result.stop is Stop.LAUNCH_FAILED and not result.retryable
    assert "worker: it does not confine" in result.stderr_tail
    assert not any((tmp_path / "cache" / "contraagent" / "workers" / "uid-c2" / "box" / "w").iterdir())


def test_a_confined_launch_s_copy_holds_only_what_its_confinement_shows(tmp_path: Path):
    cwd = tmp_path / "project"
    for rel in ("src/a.py", "tests/t.py", "tests/secret.txt", ".env", "README.md"):
        (cwd / rel).parent.mkdir(parents=True, exist_ok=True)
        (cwd / rel).write_text(rel)
    launch = Launch(prompt="p", cwd=cwd, confinement=Confinement(read=("tests/**", "!tests/secret.txt"), write=("src",)))
    files: list[list] = []
    before = _ship_tree(launch, _Copy(launch, None, "/w"), lambda data: data.decode(), files, ())
    assert sorted(before) == ["src/a.py", "tests/t.py"]
    unconfined = Launch(prompt="p", cwd=cwd)
    assert len(_ship_tree(unconfined, _Copy(unconfined, None, "/w"), lambda data: data.decode(), [], ())) == 5


# --- the decisions -----------------------------------------------------------------------------


def test_a_plan_is_made_from_every_mechanism_and_well_placed_paths():
    given = confine.ConfineInput(
        agent="claude",
        copy=("h", "w", "1"),
        state=("h", "s", "1"),
        socket=("h", "e", "1"),
        home=("h",),
        system=(("usr",),),
        needs=Needs(install=("/opt/claude",), names=("api.anthropic.com",)),
        network=("pypi.org",),
    )
    plan = confine.compile(confine.MECHANISMS, given)
    assert isinstance(plan, confine.Plan)
    assert plan.names == ("pypi.org", "api.anthropic.com")
    assert ("CLAUDE_CONFIG_DIR", "/h/s/1") in plan.env and plan.fds == (0, 1, 2)
    assert confine.compile(confine.MECHANISMS[1:], given) == confine.Missing((confine.Mechanism.MOUNT,))
    assert confine.compile(confine.MECHANISMS, confine.ConfineInput(**{**given.__dict__, "system": (("h",),)})) == confine.Misplaced(
        ("h",), ("h",)
    )


def test_the_egress_refuses_local_addresses_whatever_the_name():
    resolve = {"pypi.org": [ipaddress.ip_address("151.101.0.223")], "evil.pypi.org": [ipaddress.ip_address("::ffff:127.0.0.1")]}
    ask = lambda name: confine.egress(["pypi.org", "*.pypi.org"], [], lambda n: resolve.get(n, []), confine.Connect(name, 443))
    assert isinstance(ask("pypi.org"), confine.Pass)
    assert ask("evil.pypi.org") == confine.Refused("address")
    assert ask("github.com") == confine.Refused("name")
    assert ask("x.pypi.org") == confine.Refused("unresolved")


def test_a_hello_that_does_not_read_does_not_confine():
    assert confine.Hello.from_json(None).why() == confine.NotLinux("")
    hello = confine.Hello.from_json({"os": "linux", "bwrap": "found", "canary": [[1, "EROFS"], ["x", 1], [2, 3]]})
    assert hello.canary == ((1, "EROFS"),) and hello.why() == confine.CanaryFailed(2)
