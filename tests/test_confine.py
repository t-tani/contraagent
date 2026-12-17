"""A kind's confinement: how it is declared and configured, what `contraagent check` and the
run's start refuse, and the launches a run and a worker refuse. The worker's enforcement (its
canary, bubblewrap, `enter.py` and the egress) is in `tests/test_confined.py`.
`tests/test_lean_scenarios.py` holds the decisions of `remote/confine.py` against the Lean
description."""

from __future__ import annotations

import dataclasses
import ipaddress
import json
import random
import sys
from pathlib import Path

import pytest
from pydantic import BaseModel

from contraagent import Confinement, Pipeline, PipelineConfig, RoutingError, agent_task
from contraagent._internal.backends.base import url_names
from contraagent._internal.backends.claude import ClaudeBackend
from contraagent._internal.backends.launch import Launch, Limits, Needs, Stop, fill_confinement, fillable
from contraagent._internal.remote import bwrap, confine, frames, mirror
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
    assert "read holds '/etc/**': a path of the worker's host is a whole path, with no pattern and no .." in said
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
    shown = Confinement(read=("a/**", "/srv/data"), write=("src",), network=("*",), mount={"vendor/x": "/opt/x"})
    launch = Launch(prompt="p", confinement=shown)
    assert frames.launch_from_json(json.loads(json.dumps(frames.launch_to_json(launch)))) == launch


def test_a_worker_table_takes_offer_and_a_confinement_takes_host_paths_and_mounts(tmp_path: Path):
    workers = PipelineConfig({"workers": {"box": {"command": ["w"], "offer": ["/srv", "/opt/libs"]}}}).workers()
    assert workers["box"].offer == ("/srv", "/opt/libs")
    with pytest.raises(ConfigError, match=r"\[workers.box\].offer must be a list of absolute paths"):
        PipelineConfig({"workers": {"box": {"command": ["w"], "offer": ["srv"]}}}).workers()
    mount = {"vendor/x": "/opt/x", "vendor/x/y": "/opt/y", ".": "/opt/z", "../up": "/opt/u", "lib": "opt/l", "s*": "/opt/s"}
    config = PipelineConfig({"tasks": {"fix": {"confinement": {"read": ["/srv/data", "/srv/../etc", "/srv/*"], "mount": mount}}}})
    errors: list[str] = []
    config.task_tables(errors)
    said = "\n".join(errors)
    assert "read holds '/srv/data'" not in said
    assert "read holds '/srv/../etc': a path of the worker's host is a whole path, with no pattern and no .." in said
    assert "read holds '/srv/*': a path of the worker's host is a whole path" in said
    assert "mount holds 'vendor/x/y': it is under 'vendor/x', which another mount shows" in said
    assert "mount holds '.': it is the working directory" in said
    assert "mount holds '../up': it is not inside the working directory" in said
    assert "mount holds 'lib' = 'opt/l': it is not an absolute path of the worker's host" in said
    assert "mount holds 's*': a write entry is a directory, not a pattern" in said
    assert "'vendor/x'" not in said.replace("under 'vendor/x'", "")
    fix = _fix(confinement=Confinement(write=["src"], mount={"vendor/x": "/opt/x"}), worker="box", agent="stub")
    config = PipelineConfig({"workers": {"box": {"command": ["true"]}}, "tasks": {"fix": {"confinement": {"mount": {"lib": "/opt/l"}}}}})
    plan = RoutingPlan._build(config, ["fix"], StubAgent().backends(), declared={"fix": fix.config}, cwd=tmp_path)
    assert plan.configs["fix"].confinement == Confinement(write=("src",), mount={"lib": "/opt/l"})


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


def test_check_accepts_a_login_and_refuses_the_host_s_own_identity(tmp_path: Path):
    workers = {"box": {"command": ["true"]}}
    said = _check(tmp_path, {"fix": {"agent": "stub", "worker": "box", "confinement": {}}}, workers)
    assert "credential" not in said
    login = {"login": {"type": "subscription"}}
    said = _check(tmp_path, {"fix": {"agent": "stub", "worker": "box", "credential": "login", "confinement": {}}}, workers, login)
    assert "credential" not in said
    identity = {"wif": {"type": "workload_identity", "federation_rule_id": "r", "organization_id": "o", "identity_token_file": "/t"}}
    said = _check(tmp_path, {"fix": {"agent": "stub", "worker": "box", "credential": "wif", "confinement": {}}}, workers, identity)
    assert "its credential wif is the worker host's own identity, which no launch sees" in said
    assert "give the kind an api_key, oauth_token, gateway, bedrock, vertex, subscription or ambient credential" in said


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


def test_check_refuses_a_host_path_the_worker_does_not_offer_and_a_mount_over_what_the_kind_writes(tmp_path: Path):
    workers = {"box": {"command": ["true"], "read": ["/opt/tools"], "offer": ["/srv/data", "/opt/libs/"]}}
    shown = {"read": ["/srv/data/images", "/opt/tools/bin", "/srv/datax"], "write": ["src"], "mount": {"vendor/x": "/opt/libs/x"}}
    said = _check(tmp_path, {"fix": {"agent": "stub", "worker": "box", "confinement": shown}}, workers, changes=["src/**"])
    assert "kind fix's confinement shows /srv/datax, a path of its worker's host that the worker does not offer" in said
    assert "/srv/data/images" not in said and "/opt/tools/bin" not in said and "/opt/libs/x" not in said
    mounts = {"src/vendor": "/srv/data", "docs": "/srv/data", ".git/hooks": "/srv/data", "out": "/srv/data"}
    tasks = {"fix": {"agent": "stub", "worker": "box", "confinement": {"write": ["src"], "mount": mounts}}}
    said = _check(tmp_path, tasks, workers, changes=["src/**", "out/*.json"])
    assert "kind fix's confinement mounts at 'src/vendor', over 'src', which the kind writes or changes" in said
    assert "kind fix's confinement mounts at 'src/vendor', over 'src/**', which the kind writes or changes" in said
    assert "kind fix's confinement mounts at 'out', over 'out/*.json'" in said
    assert "mounts at 'docs'" not in said
    assert "kind fix's confinement mounts at '.git/hooks', which names a git directory" in said


def test_check_and_the_run_s_start_refuse_a_host_path_under_the_working_directory(tmp_path: Path):
    project = (tmp_path / "project").resolve()
    project.mkdir()
    beside = tmp_path.resolve() / "projectx"
    workers = {"box": {"command": ["true"], "offer": [str(tmp_path.resolve())]}}
    shown = {"read": [str(project / "data"), str(beside), "data/**"], "mount": {"vendor/lib": str(project / "lib"), "own": str(project)}}
    tasks = {"fix": {"agent": "stub", "worker": "box", "confinement": shown}}
    fix = _fix()
    config = PipelineConfig({"workers": workers, "tasks": tasks})
    pipeline = Pipeline(config, runs_dir=tmp_path / "runs", backends=StubAgent().backends(), cwd=project, log=lambda line: None)
    said = "\n".join(pipeline.check(lambda: [fix("a")]).errors)
    for path in (project / "data", project / "lib", project):
        assert (
            f"kind fix's confinement shows {path}, which is under the run's working directory: a launch sees the working "
            "directory only through its copy; show those files by a relative read pattern instead" in said
        )
    assert str(beside) not in said and "shows data/**" not in said
    with pytest.raises(RoutingError, match=r"kind fix's confinement shows \S+/project/data, which is under the run's working directory"):
        pipeline.run(lambda: [fix("a")])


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
            "workers": {"box": {"command": _worker(tmp_path), "grace_s": 5, "kill_grace_s": 11}},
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


def test_a_mount_shows_a_shared_path_read_only_under_the_copy_apart_from_what_the_launch_writes():
    given = confine.ConfineInput(
        agent="claude",
        copy=("h", "w", "1"),
        state=("h", "s", "1"),
        socket=("h", "e", "1"),
        home=("h",),
        write=(("cwd", "src"),),
        kind_read=(("srv", "data"), ("opt", "libs", "x")),
        mounts=((("cwd", "vendor", "x"), ("opt", "libs", "x")),),
    )
    plan = confine.compile(confine.MECHANISMS, given)
    assert isinstance(plan, confine.Plan)
    shown = [b for b in plan.binds if b.mode is confine.Mode.MOUNTED]
    assert shown == [confine.Bind(("h", "w", "1", "cwd", "vendor", "x"), confine.Mode.MOUNTED, ("opt", "libs", "x"))]
    assert plan.binds.index(shown[0]) > max(i for i, b in enumerate(plan.binds) if b.mode is confine.Mode.WRITABLE)
    assert confine.Bind(("srv", "data"), confine.Mode.READ_ONLY) in plan.binds  # a path of the kind's read, at its own path
    assert confine.Bind(("opt", "libs", "x"), confine.Mode.READ_ONLY) in plan.binds  # a mount's path, at its own path too
    assert bwrap.bind_group(shown[0]) == ["--ro-bind", "/opt/libs/x", "/h/w/1/cwd/vendor/x"]
    assert confine.RuleKind.READ_ONLY in plan.kinds()
    unshared = confine.ConfineInput(**{**given.__dict__, "kind_read": (("srv", "data"),)})
    assert confine.compile(confine.MECHANISMS, unshared) == confine.Misplaced(("h", "w", "1", "cwd", "vendor", "x"), ("opt", "libs", "x"))
    over = confine.ConfineInput(**{**given.__dict__, "mounts": ((("cwd", "src", "lib"), ("srv", "data")),)})
    copy = ("h", "w", "1", "cwd")
    assert confine.compile(confine.MECHANISMS, over) == confine.Misplaced((*copy, "src", "lib"), (*copy, "src"))
    hidden = confine.ConfineInput(**{**given.__dict__, "kind_read": (("h",),), "mounts": ((("cwd", "v"), ("h", "x")),)})
    assert isinstance(confine.compile(confine.MECHANISMS, hidden), confine.Misplaced)


def test_the_egress_refuses_local_addresses_whatever_the_name():
    resolve = {"pypi.org": [ipaddress.ip_address("151.101.0.223")], "evil.pypi.org": [ipaddress.ip_address("::ffff:127.0.0.1")]}
    ask = lambda name: confine.egress(["pypi.org", "*.pypi.org"], [], lambda n: resolve.get(n, []), confine.Connect(name, 443))
    assert isinstance(ask("pypi.org"), confine.Pass)
    assert ask("evil.pypi.org") == confine.Refused("address")
    assert ask("github.com") == confine.Refused("name")
    assert ask("x.pypi.org") == confine.Refused("unresolved")


def test_a_hello_that_does_not_read_does_not_confine():
    assert confine.Hello.from_json(None).why() == confine.NotLinux("")
    hello = confine.Hello.from_json({"os": "linux", "bwrap": "found", "root": False, "canary": [[1, "EROFS"], ["x", 1], [2, 3]]})
    assert hello.canary == ((1, "EROFS"),) and hello.why() == confine.CanaryFailed(2)
    unsaid = confine.Hello.from_json({"os": "linux", "bwrap": "found", "canary": [[p.item, p.expected[0]] for p in confine.PROBES]})
    assert unsaid.why() == confine.Root()


def test_a_worker_that_runs_as_root_does_not_confine():
    """A launch's user would be root on the worker's host and read what only root may: the worker
    is refused whatever its canary saw, and the refusal says what to do."""
    passed = tuple((p.item, p.expected[0]) for p in confine.PROBES)
    hello = confine.Hello("linux", confine.Bwrap.FOUND, passed, root=True)
    assert hello.why() == confine.Root() and not hello.confines()
    assert confine.Hello("linux", confine.Bwrap.FOUND, passed).confines()
    assert "--user" in confine.unconfining(confine.Root(), hello)
    assert confine.hello_row("box", 1, hello, "t")["canary"] == []


# --- what a confined kind's write-back keeps out of git ------------------------------------------


def _written_back(changes: list[str], path: str, *, confined: bool = True) -> mirror.WriteBack:
    """The write-back of one change of `path` under the patterns `changes`, on a directory that
    did not change since the copy was made."""
    return mirror.write_back(mirror.declared_by(changes), lambda p: None, lambda p: None, True, confined, [mirror.Change(path, "d")])


@pytest.mark.parametrize(
    "path",
    [
        "src/.git/config",
        "src/.git/commondir",
        "src/vendor/lib/.git",
        "git~1/config",
        ".git./config",
        ".git /config",
        ".git::$INDEX_ALLOCATION/config",
        ".g‌it/config",
        "src/﻿.git/hooks/pre-commit",
    ],
)
def test_no_change_of_a_confined_kind_comes_back_into_a_git_directory(path: str):
    """A git directory's config and hooks run outside the confinement: at any depth, and in
    every form a host reads as `.git` (git's own NTFS and HFS+ rules), the write-back is refused
    as a whole, the path named."""
    assert _written_back(["**"], path) == mirror.IntoGit((path,))
    assert isinstance(_written_back(["**"], path, confined=False), mirror.Written)


@pytest.mark.parametrize("path", [".GIT/commondir", ".Git/config", ".gIt/hooks/pre-commit"])
def test_no_change_comes_back_into_git_under_another_case(path: str):
    """With the check's own advice (`changes = ["**", "!.git/**"]`), a case-insensitive host
    (macOS, Windows) would take these for `.git`'s."""
    assert _written_back(["**", "!.git/**"], path) == mirror.IntoGit((path,))


def test_a_write_back_with_a_git_path_writes_nothing_of_the_attempt():
    changes = [mirror.Change("src/a.py", "d1"), mirror.Change("src/.git/config", "d2")]
    done = mirror.Mirror()
    done.begin("c1", lambda p: None)
    assert done.finish("c1", mirror.declared_by(["src/**"]), lambda p: None, True, False, True, changes) == mirror.IntoGit(
        ("src/.git/config",)
    )


@pytest.mark.parametrize("name", [".github", ".gitignore", ".gitmodules", "git", ".gitx", "git~2", ".git.x"])
def test_a_name_that_only_starts_like_git_is_not_a_git_directory(name: str):
    assert not mirror.git_name(name) and isinstance(_written_back(["**"], f"{name}/a"), mirror.Written)


def test_the_check_and_the_write_back_read_a_git_directory_alike():
    """The check takes `!.GIT/**` for leaving git out; the write-back then refuses `.git/...` in
    any case, so no change the check let through goes into git."""
    changes = ["**", "!.GIT/**"]
    assert confine.covers_git("**") and confine.keeps_git_out(changes)
    assert _written_back(changes, ".git/commondir") == mirror.IntoGit((".git/commondir",))
    assert confine.covers_git("git~1/**") and confine.covers_git("src/.git/**") and confine.keeps_git_out(["**", "!git~1"])
    assert not confine.covers_git(".github/**") and not confine.keeps_git_out(["**", "!.github/**"])


# --- which addresses and ports the egress lets through -------------------------------------------


def _ask(address: str, ask: confine.EgressAsk | None = None, own: tuple[str, ...] = ()) -> confine.Pass | confine.Refused:
    owned = [ipaddress.ip_address(a) for a in own]
    return confine.egress(["*"], owned, lambda name: [ipaddress.ip_address(address)], ask or confine.Connect("x.example", 443))


@pytest.mark.parametrize(
    "address",
    [
        "fd00:ec2::254",  # AWS's IPv6 instance metadata
        "100.100.100.200",  # Alibaba Cloud's metadata, in the shared 100.64.0.0/10
        "64:ff9b::a9fe:a9fe",  # 169.254.169.254 through NAT64
        "::ffff:169.254.169.254",
        "172.17.0.1",  # a container's docker host
        "10.0.0.1",
        "192.168.1.1",
        "::127.0.0.1",
        "2002:7f00:1::",
        "2001::1",
        "64:ff9b:1::808:808",
        "224.0.0.1",
        "ff02::1",
        "fe80::1",
        "0.0.0.0",
        "255.255.255.255",
    ],
)
def test_no_name_leads_to_an_address_that_is_not_global(address: str):
    """With `network = ["*"]` (or any listed name that resolves there)."""
    assert _ask(address) == confine.Refused("address")


@pytest.mark.parametrize("address", ["93.184.216.34", "64:ff9b::5db8:d822", "::ffff:5db8:d822"])
def test_a_global_address_passes_unless_the_worker_s_host_has_it_also_written_in_ipv6(address: str):
    """93.184.216.34 itself, through NAT64 and IPv4-mapped."""
    assert isinstance(_ask(address), confine.Pass) and isinstance(_ask("2606:4700::1111"), confine.Pass)
    assert _ask(address, own=("93.184.216.34",)) == confine.Refused("address")


def test_every_ipv4_address_python_does_not_take_for_global_is_refused():
    rng = random.Random(7)
    for value in [rng.getrandbits(32) for _ in range(20000)]:
        address = ipaddress.IPv4Address(value)
        if not address.is_global or address.is_multicast:
            assert confine.refused_address([], address), address


def test_a_listed_name_allows_https_at_443_and_plain_http_at_80_only():
    assert isinstance(_ask("93.184.216.34", confine.Connect("x.example", 443)), confine.Pass)
    assert isinstance(_ask("93.184.216.34", confine.Http("x.example", 80)), confine.Pass)
    for ask in (confine.Connect("x.example", 22), confine.Connect("x.example", 80), confine.Http("x.example", 443)):
        assert _ask("93.184.216.34", ask) == confine.Refused("name")


def test_a_name_with_a_port_allows_that_port():
    resolve = lambda name: [ipaddress.ip_address("93.184.216.34")]
    names = ["git.example:8443"]
    assert isinstance(confine.egress(names, [], resolve, confine.Connect("git.example", 8443)), confine.Pass)
    assert isinstance(confine.egress(names, [], resolve, confine.Http("git.example", 8443)), confine.Pass)
    assert confine.egress(names, [], resolve, confine.Connect("git.example", 443)) == confine.Refused("name")
    assert url_names(lambda: "https://gw.example:8443/v1") == ("gw.example:8443",)
    assert url_names(lambda: "https://gw.example/v1") == ("gw.example",)


# --- a path for each task, paths left out, and directories a launch may list ---------------------


@pytest.mark.parametrize("value", ["s1", ".hidden", "a..", "-x", "ü", "a b", "{unit}", "*"])
def test_a_value_that_is_a_name_of_one_segment_fits(value: str):
    assert fillable(value)


@pytest.mark.parametrize("value", ["", ".", "..", "...", "a/b", "/", "a\\b", "x\x00y", "tab\there", "\x7f", "line\n"])
def test_a_value_that_could_leave_its_segment_does_not_fit(value: str):
    assert not fillable(value)


def test_a_confinement_is_filled_in_for_a_task_call():
    c = Confinement(
        read=("notes/{unit}/**", "!notes/{unit}/private", "/srv/sessions/{unit}", "!/srv/sessions/{unit}/keys", "/srv/{kind}"),
        write=("out/{key}",),
        network=("pypi.org",),
        mount={"lib": "/srv/libs/{unit}"},
    )
    filled = fill_confinement(c, unit="s[1]", key="fix-s[1]", kind="fix")
    assert filled.read == ("notes/s[[]1]/**", "!notes/s[[]1]/private", "/srv/sessions/s[1]", "!/srv/sessions/s[1]/keys", "/srv/fix")
    assert filled.write == ("out/fix-s[1]",) and filled.mount == {"lib": "/srv/libs/s[1]"} and filled.network == ("pypi.org",)
    with pytest.raises(ValueError, match=r"\{unit\} is '\.\.', which cannot fill in the confinement's path 'notes/\{unit\}/\*\*'"):
        fill_confinement(c, unit="..", key="fix", kind="fix")
    with pytest.raises(ValueError, match=r"\{key\} is 'a/b'"):
        fill_confinement(c, unit="s1", key="a/b", kind="fix")
    assert fill_confinement(Confinement(read=("/srv/{kind}",)), unit="", key="", kind="fix").read == ("/srv/fix",)


def test_check_and_the_run_s_start_refuse_a_task_call_whose_value_cannot_fill_its_kind_s_confinement(tmp_path: Path):
    workers = {"box": {"command": ["true"], "offer": ["/srv"]}}
    tasks = {"fix": {"agent": "stub", "worker": "box", "confinement": {"read": ["/srv/sessions/{unit}"]}}}
    fix = _fix()
    pipeline = Pipeline(PipelineConfig({"workers": workers, "tasks": tasks}), runs_dir=tmp_path / "runs", backends=StubAgent().backends())
    said = "\n".join(pipeline.check(lambda: [fix(".."), fix("s1")]).errors)
    assert "fix-..: {unit} is '..', which cannot fill in the confinement's path '/srv/sessions/{unit}'" in said
    assert "fix-s1" not in said
    with pytest.raises(RoutingError, match=r"fix-a/b: \{unit\} is 'a/b'"):
        pipeline.run(lambda: [fix("a/b")])


def test_check_reads_a_path_with_a_field_by_the_part_before_it(tmp_path: Path):
    workers = {"box": {"command": ["true"], "offer": ["/srv/sessions"]}}
    shown = {
        "read": ["/srv/sessions/{unit}/notes", "/srv/s-{unit}"],
        "write": ["notes/{unit}"],
        "mount": {"notes/x": "/srv/sessions/{key}"},
    }
    said = _check(tmp_path, {"fix": {"agent": "stub", "worker": "box", "confinement": shown}}, workers)
    assert "/srv/sessions/{unit}/notes" not in said and "shows /srv/sessions/{key}" not in said
    assert (
        "kind fix's confinement shows /srv/s-{unit}, whose part before its first field, /srv, is a path of its worker's host that the "
        "worker does not offer: add /srv, or a path above it" in said
    )
    assert "kind fix's confinement mounts at 'notes/x', over 'notes/{unit}', which the kind writes or changes" in said
    assert confine.declared_parent("/srv/sessions/{unit}/notes") == "/srv/sessions" and confine.declared_parent("/a/b") == "/a/b"
    project = (tmp_path / "project").resolve()
    project.mkdir()
    under = {"read": [str(project / "{unit}")]}
    config = PipelineConfig(
        {
            "workers": {"box": {"command": ["true"], "offer": [str(tmp_path.resolve())]}},
            "tasks": {"fix": {"agent": "stub", "worker": "box", "confinement": under}},
        }
    )
    fix = _fix()
    report = Pipeline(config, runs_dir=tmp_path / "runs", backends=StubAgent().backends(), cwd=project).check(lambda: [fix("a")])
    said = "\n".join(report.errors)
    assert f"kind fix's confinement shows {project}/{{unit}}, whose part before its first field, {project}, is under the run's" in said


def test_a_confinement_table_leaves_out_only_under_what_it_shows_and_names_no_field_in_a_mount_s_path():
    read = ["/srv/p", "!/srv/p/sessions", "/srv/p/sessions/{unit}", "!/srv/p/sessions/{unit}/keys", "!/opt/x", "!/srv/p", "/srv/{nope}"]
    config = PipelineConfig({"tasks": {"fix": {"confinement": {"read": read, "mount": {"lib/{unit}": "/srv/l/{unit}"}}}}})
    errors: list[str] = []
    config.task_tables(errors)
    said = "\n".join(errors)
    assert "'!/srv/p/sessions'" not in said and "'!/srv/p/sessions/{unit}/keys'" not in said and "'/srv/p/sessions/{unit}'" not in said
    assert "read holds '!/opt/x': it leaves out a path that no path of the worker's host in read holds" in said
    assert "read holds '!/srv/p': it leaves out a path read also shows" in said
    assert "read holds '/srv/{nope}': it names nope; it may name unit, key and kind" in said
    assert "mount holds 'lib/{unit}': a mount's path of the working directory names no field" in said
    assert "'/srv/l/{unit}'" not in said


def test_the_nearest_path_of_read_above_a_path_decides_whether_it_is_left_out():
    entries = ((True, ("p",)), (False, ("p", "sessions")), (True, ("p", "sessions", "s1")), (False, ("p", "sessions", "s1", "keys")))
    assert not confine.excluded_at(entries, ("p", "src"))
    assert confine.excluded_at(entries, ("p", "sessions")) and confine.excluded_at(entries, ("p", "sessions", "s2", "notes"))
    assert not confine.excluded_at(entries, ("p", "sessions", "s1", "notes"))
    assert confine.excluded_at(entries, ("p", "sessions", "s1", "keys", "k"))
    assert not confine.excluded_at(entries, ("q",))
    assert confine.excluded_at(((True, ("p",)), (False, ("p",))), ("p", "x"))  # at one depth, leaving out wins


def _left_input(**more: object) -> confine.ConfineInput:
    given = confine.ConfineInput(
        agent="claude",
        copy=("h", "w", "1"),
        state=("h", "s", "1"),
        socket=("h", "e", "1"),
        home=("h",),
        system=(("usr",),),
        read_host=((True, ("p",)), (False, ("p", "sessions")), (True, ("p", "sessions", "s1"))),
        kind_read=(("p", "src"), ("p", ".venv"), ("p", "sessions", "s1")),
        listable=(("p",), ("p", "sessions")),
    )
    return dataclasses.replace(given, **more)  # ty: ignore[invalid-argument-type]


def test_a_plan_shows_nothing_a_kind_s_read_leaves_out_and_lists_only_what_leads_to_a_mount():
    given = _left_input()
    plan = confine.compile(confine.MECHANISMS, given)
    assert isinstance(plan, confine.Plan)
    assert plan.lists == (("p",), ("p", "sessions")) and confine.RuleKind.LISTABLE in plan.kinds()
    assert bwrap.spec(plan, given.state, given.egress())["lists"] == ["/p", "/p/sessions"]
    assert sorted(confine.listing(plan.binds, ("p",))) == [".venv", "sessions", "src"]
    assert confine.listing(plan.binds, ("p", "sessions")) == ["s1"]
    assert not any(b.path[:2] == ("p", "sessions") and b.path[2:3] != ("s1",) for b in plan.binds)
    for path in (("p", "sessions", "s2"), ("p", "sessions")):
        assert not any(r.path == path[: len(r.path)] for r in plan.rules)  # no Landlock rule lets it be read
    in_left = _left_input(kind_read=(("p", "src"), ("p", "sessions", "s2")))
    assert confine.compile(confine.MECHANISMS, in_left) == confine.Misplaced(("p", "sessions", "s2"), ("p", "sessions"))
    above = _left_input(kind_read=(("p",),))
    assert confine.compile(confine.MECHANISMS, above) == confine.Misplaced(("p",), ("p", "sessions"))
    system = _left_input(system=(("usr",), ("p", "sessions", "s3")))
    assert confine.compile(confine.MECHANISMS, system) == confine.Misplaced(("p", "sessions", "s3"), ("p", "sessions"))


def test_a_path_shown_passes_through_no_link_below_the_path_the_worker_offers_that_holds_it():
    offered = [(("srv",), ("srv",)), (("data",), ("mnt", "data"))]
    assert confine.through_no_link(offered, ("srv", "s1"), ("srv", "s1")) == ("srv", "s1")
    assert confine.through_no_link(offered, ("data", "s1"), ("mnt", "data", "s1")) == ("mnt", "data", "s1")
    assert confine.through_no_link(offered, ("srv", "s1"), ("srv", "s2")) is None  # s1 leads to s2
    assert confine.through_no_link(offered, ("srv", "..", "etc"), ("etc",)) is None
    assert confine.through_no_link(offered, ("etc",), ("etc",)) is None
