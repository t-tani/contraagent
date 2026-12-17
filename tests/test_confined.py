"""A worker's enforcement of a confinement: bubblewrap's arguments, `enter.py`, the egress over
real sockets, the canary, and a confined launch on a worker of this host whose coding agent
(`tests/remote/confined_worker.py`, `attempts.py`) and the child it starts try what the
confinement refuses. The tests that start bubblewrap skip where it or user namespaces are missing.

A worker's directory is under `/var/tmp`, not the tests' `/tmp`: a plan shows a new `/tmp`, and
refuses a copy beneath it (`ConfineInput.misplaced`)."""

from __future__ import annotations

import contextlib
import dataclasses
import io
import ipaddress
import json
import os
import platform
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
from collections.abc import Generator
from pathlib import Path

import pytest
from pydantic import BaseModel

from contraagent import Pipeline, PipelineConfig, RoutingError, agent_task
from contraagent._internal.backends.launch import Confinement, Needs
from contraagent._internal.cli import main
from contraagent._internal.remote import bwrap, canary, confine, confined, enter, serve
from contraagent._internal.remote.confine import CANARY_NAME, Bwrap, ConfineInput, Hello, Mode, Plan
from contraagent._internal.remote.egress import Egress
from contraagent._internal.testing.stub import StubAgent

HERE = Path(__file__).parent / "remote"


def _cannot_confine() -> str:
    """Why this host cannot confine a launch; '' when it can."""
    if not sys.platform.startswith("linux"):
        return "a worker confines on Linux only"
    found = shutil.which("bwrap")
    if found is None:
        return "bubblewrap (bwrap) is not installed"
    if not Path("/var/tmp").is_dir():
        return "no /var/tmp for a worker's directory outside /tmp"
    tried = subprocess.run(
        [found, "--unshare-all", "--unshare-user", "--disable-userns", "--ro-bind", "/", "/", "true"], capture_output=True
    )
    if tried.returncode != 0:
        return f"bwrap makes no user namespace here: {tried.stderr.decode(errors='replace').strip()}"
    return ""


CANNOT = _cannot_confine()
needs_bwrap = pytest.mark.skipif(bool(CANNOT), reason=CANNOT or "-")


@pytest.fixture
def outside_tmp() -> Generator[Path]:
    """A directory outside `/tmp`, removed after the test."""
    made = Path(tempfile.mkdtemp(prefix="contraagent-test-", dir="/var/tmp"))
    yield made
    shutil.rmtree(made, ignore_errors=True)


# --- bubblewrap's arguments and enter.py ---------------------------------------------------------


def _plan() -> tuple[ConfineInput, Plan]:
    given = ConfineInput(
        agent="claude",
        copy=("h", "w", "1"),
        state=("h", "s", "1"),
        socket=("h", "e", "1.sock"),
        home=("h",),
        write=(("cwd", "src"),),
        outputs=(("out", "fix"),),
        read_only=(("cwd", "src", "keep.txt"),),
        system=(("usr",), ("etc",)),
        links=((("bin",), ("usr", "bin")),),
        workdir=("cwd",),
        needs=Needs(install=("/opt/agent",)),
        pipeline_env=(("API_KEY", "secret"),),
        kind_read=(("srv", "data"),),
        mounts=((("cwd", "vendor"), ("srv", "data")),),
    )
    plan = confine.compile(confine.MECHANISMS, given)
    assert isinstance(plan, Plan)
    return given, plan


#: Each option of bubblewrap that makes a mount, and how many arguments follow it.
MOUNTS = {"--ro-bind": 2, "--bind": 2, "--tmpfs": 1, "--proc": 1, "--dev": 1, "--symlink": 2}


def test_bubblewrap_s_mount_arguments_and_the_plan_s_mounts_correspond_one_to_one():
    """H5: each group of mount arguments is one mount of the plan, in its order, and there is no
    other: the new `/proc` and `/dev` and the links are mounts of the plan too."""
    _, plan = _plan()
    args = bwrap.arguments(plan)
    head = args[: args.index("--clearenv")]  # then the variables and the working directory
    groups: list[list[str]] = []
    i = 0
    while i < len(head):
        if head[i] in MOUNTS:
            groups.append(head[i : i + 1 + MOUNTS[head[i]]])
            i += 1 + MOUNTS[head[i]]
        else:
            i += 1
    assert groups == [bwrap.bind_group(b) for b in plan.binds]
    assert [g[0] for g in groups[:3]] == ["--proc", "--dev", "--symlink"] and groups[2][1:] == ["/usr/bin", "/bin"]
    seen = {(g[-1], g[0]) for g in groups}
    flag = {Mode.READ_ONLY: "--ro-bind", Mode.EGRESS: "--ro-bind", Mode.WRITABLE: "--bind", Mode.FRESH: "--tmpfs"}
    flag |= {Mode.PROC: "--proc", Mode.DEV: "--dev", Mode.LINK: "--symlink", Mode.MOUNTED: "--ro-bind"}
    assert seen == {(confine.render_path(b.path), flag[b.mode]) for b in plan.binds}
    assert ["--ro-bind", "/srv/data", "/h/w/1/cwd/vendor"] in groups  # a mount of the kind shows its path of the host
    namespaces = ["--unshare-all", "--unshare-user", "--disable-userns", "--die-with-parent", "--new-session"]
    assert args[:5] == namespaces
    after = args[args.index("--clearenv") + 1 :]
    assert [(after[i + 1], after[i + 2]) for i in range(0, len(after) - 2, 3)] == list(plan.env)
    assert after[-2:] == ["--chdir", "/h/w/1/cwd"] and plan.cwd == ("h", "w", "1", "cwd")


def test_the_options_and_their_secrets_reach_bubblewrap_on_a_descriptor_not_its_command_line():
    _, plan = _plan()
    started = bwrap.command("/usr/bin/bwrap", bwrap.arguments(plan), bwrap.spec(plan, ("h", "s", "1"), ("h", "e", "1.sock")), ["agent"])
    try:
        assert "secret" not in " ".join(started.argv)
        assert started.argv[1:3] == ["--args", str(started.fds[0])]
        options = os.read(started.fds[0], 1 << 20).split(b"\0")
        assert b"secret" in options
    finally:
        os.close(started.fds[0])
    inner = json.loads(started.argv[started.argv.index("-S") + 2])
    assert inner["env"]["digest"] == enter.env_digest(dict(plan.env)) and "secret" not in json.dumps(inner)
    assert inner["refused"] == list(confine.REFUSED_CALLS)


def test_enter_refuses_to_go_on_below_landlock_abi_2_and_with_variables_not_the_plan_s(monkeypatch: pytest.MonkeyPatch):
    with pytest.raises(enter.Refused, match="Landlock ABI 1: a confinement needs ABI 2 at least"):
        enter.landlock([("/", False)], 1)
    monkeypatch.setattr(os, "environ", {"A": "b", "PWD": "/w"})
    assert enter.checked_env(["A"], enter.env_digest({"A": "b"})) == {"A": "b"}
    with pytest.raises(enter.Refused, match="not the plan's"):
        enter.checked_env(["A"], enter.env_digest({"A": "c"}))
    with pytest.raises(enter.Refused, match="no seccomp filter for the architecture sparc"):
        enter.seccomp_program("sparc", [])


def test_the_seccomp_filter_refuses_each_call_on_each_architecture():
    for machine in enter.SYSCALLS:
        program = enter.seccomp_program(machine, list(confine.REFUSED_CALLS))
        assert len(program) % 8 == 0 and len(program) // 8 < 64


# --- the egress ---------------------------------------------------------------------------------


def _ask(path: Path, request: bytes) -> bytes:
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
        s.settimeout(5)
        s.connect(str(path))
        s.sendall(request)
        out = b""
        while chunk := s.recv(4096):
            out += chunk
        return out


def test_the_egress_answers_over_its_socket_as_it_decides(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    server = socket.create_server(("127.0.0.1", 0))
    port = server.getsockname()[1]

    def answer() -> None:
        conn, _ = server.accept()
        with conn:
            conn.sendall(b"hello " + conn.recv(100))

    threading.Thread(target=answer, daemon=True).start()
    names = {"api.example": [ipaddress.ip_address("93.184.216.34")], "local.example": [ipaddress.ip_address("127.0.0.1")]}
    own = [ipaddress.ip_address("8.8.4.4")]
    names["own.example"] = own
    gate = Egress(tmp_path / "e.sock", ["*.example"], own, lambda n: names.get(n, []))
    real_connect = Egress._connect
    monkeypatch.setattr(Egress, "_connect", staticmethod(lambda addresses, p: real_connect([ipaddress.ip_address("127.0.0.1")], port)))
    gate.start()
    try:
        assert _ask(gate.path, b"CONNECT api.example:443 HTTP/1.1\r\n\r\nping").startswith(
            b"HTTP/1.1 200 Connection established\r\n\r\nhello ping"
        )
        assert b" 403 " in _ask(gate.path, b"CONNECT local.example:443 HTTP/1.1\r\n\r\n")
        assert b" 403 " in _ask(gate.path, b"CONNECT own.example:443 HTTP/1.1\r\n\r\n")
        assert b" 403 " in _ask(gate.path, b"CONNECT github.com:443 HTTP/1.1\r\n\r\n")
        assert b" 403 " in _ask(gate.path, b"GET /x HTTP/1.1\r\n\r\n")
        assert b" 403 " in _ask(gate.path, b"CONNECT gone.example:443 HTTP/1.1\r\n\r\n")
    finally:
        gate.close()
        server.close()
    assert [(r["name"], r["status"], r["why"]) for r in gate.log] == [
        ("api.example", 200, ""),
        ("local.example", 403, "address"),
        ("own.example", 403, "address"),
        ("github.com", 403, "name"),
        ("", 403, "method"),
        ("gone.example", 403, "unresolved"),
    ]
    assert not gate.path.exists()


def test_the_egress_passes_a_plain_request_to_the_server_by_its_path(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    server = socket.create_server(("127.0.0.1", 0))
    port = server.getsockname()[1]
    seen: list[bytes] = []

    def answer() -> None:
        conn, _ = server.accept()
        with conn:
            seen.append(conn.recv(4096))
            conn.sendall(b"HTTP/1.1 204 No Content\r\n\r\n")

    threading.Thread(target=answer, daemon=True).start()
    gate = Egress(tmp_path / "e.sock", ["pypi.org"], (), lambda n: [ipaddress.ip_address("93.184.216.35")])
    real_connect = Egress._connect
    monkeypatch.setattr(Egress, "_connect", staticmethod(lambda addresses, p: real_connect([ipaddress.ip_address("127.0.0.1")], port)))
    gate.start()
    try:
        got = _ask(gate.path, b"GET http://pypi.org/simple/ HTTP/1.1\r\nHost: pypi.org\r\nProxy-Connection: keep-alive\r\n\r\n")
    finally:
        gate.close()
        server.close()
    assert got.startswith(b"HTTP/1.1 204")
    assert seen[0].startswith(b"GET /simple/ HTTP/1.1\r\n") and b"Proxy-" not in seen[0] and b"Connection: close" in seen[0]


# --- the canary ---------------------------------------------------------------------------------


@needs_bwrap
def test_the_canary_passes_on_this_host(outside_tmp: Path):
    records = outside_tmp / "records.json"
    records.write_text("{}")
    ran = canary.run(outside_tmp, records, str(shutil.which("bwrap")), bwrap.host())
    hello = confine.Hello("linux", confine.Bwrap.FOUND, ran.outcomes)
    assert hello.why() is None, (ran, hello.why())
    assert hello.features() == confine.MECHANISMS
    assert not (outside_tmp / "canary").exists()


@needs_bwrap
@pytest.mark.parametrize(
    ("left_out", "item"),
    [("--disable-userns", 11), ("--die-with-parent", 15), ("--new-session", 14)],
)
def test_the_canary_fails_when_a_mechanism_is_left_out(outside_tmp: Path, monkeypatch: pytest.MonkeyPatch, left_out: str, item: int):
    arguments = bwrap.arguments
    monkeypatch.setattr(bwrap, "arguments", lambda plan: [a for a in arguments(plan) if a != left_out])
    records = outside_tmp / "records.json"
    records.write_text("{}")
    ran = canary.run(outside_tmp, records, str(shutil.which("bwrap")), bwrap.host())
    assert confine.Hello("linux", confine.Bwrap.FOUND, ran.outcomes).why() == confine.CanaryFailed(item)


def test_a_canary_under_tmp_gives_no_outcome_and_says_why(tmp_path: Path):
    records = tmp_path / "records.json"
    records.write_text("{}")
    ran = canary.run(tmp_path, records, "/usr/bin/bwrap", bwrap.host())
    assert ran.outcomes == () and f"its plan cannot be made: {tmp_path.resolve()}/canary/copy and /tmp are placed so" in ran.note
    hello = confine.Hello("linux", confine.Bwrap.FOUND, ran.outcomes)
    assert confine.unconfining(confine.CanaryFailed(1), hello) == "its canary gave no outcome; the worker's stderr says why"


def test_a_worker_whose_python_is_under_tmp_does_not_confine_and_says_why(outside_tmp: Path):
    records = outside_tmp / "records.json"
    records.write_text("{}")
    for own in (sys.prefix, Path(confine.__file__).parents[3]):  # a launch sees the worker's Python and contraagent
        assert any(confine._under(p, confine.host_path(os.path.realpath(own))) for p in bwrap.host().system)
    host = bwrap.Host((("usr",), ("tmp", "venv")), ())  # a worker's Python under /tmp, as `bwrap.host` finds it
    ran = canary.run(outside_tmp, records, "/usr/bin/bwrap", host)
    assert ran.outcomes == () and "its plan cannot be made: /tmp/venv and /tmp are placed so that a plan could show" in ran.note


# --- a confined launch on a worker ---------------------------------------------------------------


class Attempted(BaseModel):
    own: dict[str, str]
    child: dict[str, str]


def _worker(cache: Path, *left_out: str, env: dict | None = None) -> list[str]:
    given = [f"{k}={v}" for k, v in (env or {}).items()]
    return ["env", f"XDG_CACHE_HOME={cache}", *given, sys.executable, str(HERE / "confined_worker.py"), *left_out]


def _pipeline(
    tmp_path: Path,
    cache: Path,
    *left_out: str,
    confinement: dict | None = None,
    offer: list[str] | None = None,
    env: dict | None = None,
    worker_env: dict | None = None,
    worker_read: list[str] | None = None,
) -> tuple[Pipeline, Path]:
    project = tmp_path / "project"
    for rel, text in {"docs/a.md": "doc", "src/main.py": "main", "src/keep.txt": "keep", "secret.txt": "secret"}.items():
        (project / rel).parent.mkdir(parents=True, exist_ok=True)
        (project / rel).write_text(text)
    (tmp_path / "host-secret.txt").write_text("host")
    config = PipelineConfig(
        {
            "workers": {
                "box": {
                    "command": _worker(cache, *left_out, env=worker_env),
                    "grace_s": 5,
                    "kill_grace_s": 11,
                    "offer": offer or [],
                    "read": worker_read or [],
                }
            },
            "credentials": {"key": {"type": "api_key", "provider": "anthropic", "key": "env:NO_SUCH_KEY"}},
            "tasks": {
                "fix": {
                    "agent": "stub",
                    "worker": "box",
                    "credential": "key",
                    "confinement": confinement or {"read": ["docs/**", "src/keep.txt"], "write": ["src"]},
                }
            },
        }
    )
    env = {"ATTEMPT_HIDDEN": str(tmp_path / "host-secret.txt"), **(env or {})}
    pipeline = Pipeline(config, runs_dir=tmp_path / "runs", backends=StubAgent().backends(), cwd=project, env=env, log=lambda line: None)
    return pipeline, project


@needs_bwrap
def test_a_confined_launch_and_its_child_reach_only_what_the_confinement_shows(tmp_path: Path, outside_tmp: Path):
    fix = agent_task("fix", instructions="Fix.", output=Attempted, changes=["src/**"], max_turns=3, timeout_s=60, max_corrections=0)
    pipeline, project = _pipeline(tmp_path, outside_tmp)
    got: list[Attempted] = []

    async def flow():
        got.append(await fix("a"))

    report = pipeline.run(flow)
    assert report.ok, report
    expected = {
        "read_shown": "ok",
        "read_unsent": "ENOENT",
        "read_hidden": "ENOENT",
        "write_writable": "ok",
        "create_writable": "ok",
        "write_read_only": "EROFS",
        "write_read_only_under_write": "EROFS",
        "write_outside": "EROFS",
        "write_home": "ok",
        "write_tmp": "ok",
        "connect_direct": "ENETUNREACH",
        "unlisted": "403",
    }
    assert got[0].own == expected and got[0].child == expected
    assert (project / "src" / "main.py").read_text() == "mainxx" and (project / "src" / "new.py").exists()
    assert (project / "src" / "keep.txt").read_text() == "keep"
    row = json.loads((tmp_path / "runs").glob("*/launches.jsonl").__next__().read_text().splitlines()[-1])
    record = row["confinement"]
    assert record["held"] and record["write"] == ["src"] and len(record["digest"]) == 64
    assert record["refused"] == 2 and record["first_refused"][0] == {"name": "unlisted.example", "port": 443, "why": "name"}
    assert Path(record["egress"]).is_file() and Path(record["egress"]).is_relative_to(outside_tmp)
    assert not list(outside_tmp.glob("contraagent/workers/*/box/e/*"))  # the egress's socket went with the launch
    hop = json.loads(next((tmp_path / "runs").glob("*/journal.jsonl")).read_text().splitlines()[-1])["hops"][0]
    assert hop["confinement"] == {"held": True, "requests": record["requests"], "refused": 2, "first_refused": record["first_refused"][:5]}
    hello = json.loads(next((tmp_path / "runs").glob("*/workers.jsonl")).read_text())
    assert hello["worker"] == "box" and hello["connection"] == 1 and hello["confines"] and hello["why"] == ""
    assert [i["item"] for i in hello["canary"] if i["passed"]] == list(range(1, 17))
    assert hello["kernel"] and hello["bwrap_version"] and hello["landlock"] >= 2
    assert f"{hello['user']} (uid {hello['uid']}) on {hello['hostname']}" == ME  # the user and host whose rights its launches have


@needs_bwrap
def test_a_confined_launch_sees_its_kind_s_host_paths_and_mounts_read_only_and_nothing_else_its_worker_offers(
    tmp_path: Path, outside_tmp: Path
):
    data = outside_tmp / "data"
    for rel in ("lib/m.txt", "set/s.txt", "other/o.txt"):
        (data / rel).parent.mkdir(parents=True, exist_ok=True)
        (data / rel).write_text(rel)
    shown = {"read": ["docs/**", "src/keep.txt", str(data / "set")], "write": ["src"], "mount": {"vendor/lib": str(data / "lib")}}
    env = {"ATTEMPT_MOUNTED": "vendor/lib/m.txt", "ATTEMPT_KIND_READ": str(data / "set" / "s.txt")}
    env["ATTEMPT_OFFERED"] = str(data / "other" / "o.txt")
    pipeline, project = _pipeline(tmp_path, outside_tmp, confinement=shown, offer=[str(data)], env=env)
    fix = agent_task("fix", instructions="Fix.", output=Attempted, changes=["src/**"], max_turns=3, timeout_s=60, max_corrections=0)
    got: list[Attempted] = []

    async def flow():
        got.append(await fix("a"))

    report = pipeline.run(flow)
    assert report.ok, report
    expected = {"read_mounted": "ok", "write_mounted": "EROFS", "read_kind": "ok", "write_kind": "EROFS", "read_offered": "ENOENT"}
    assert {k: got[0].own[k] for k in expected} == expected and {k: got[0].child[k] for k in expected} == expected
    assert (data / "lib" / "m.txt").read_text() == "lib/m.txt" and not (project / "vendor").exists()
    row = json.loads(next((tmp_path / "runs").glob("*/launches.jsonl")).read_text().splitlines()[-1])
    assert row["confinement"]["held"] and row["confinement"]["mount"] == {"vendor/lib": str(data / "lib")}


@needs_bwrap
def test_a_confined_launch_sees_its_coding_agent_s_add_ons_read_only_only_when_its_kind_asks(tmp_path: Path, outside_tmp: Path):
    add_ons, offered, elsewhere = outside_tmp / "home" / "addons", outside_tmp / "offered", outside_tmp / "elsewhere"
    for directory in (add_ons, offered / "plugin", elsewhere / "plugin"):
        directory.mkdir(parents=True)
    (add_ons / "skill.md").write_text("skill")
    (offered / "plugin" / "p.txt").write_text("linked")
    (elsewhere / "plugin" / "e.txt").write_text("unoffered")
    (add_ons / "linked").symlink_to(offered / "plugin")
    (add_ons / "unoffered").symlink_to(elsewhere / "plugin")
    env = {"ATTEMPT_ADD_ON": "skill.md", "ATTEMPT_ADD_ON_LINKED": "linked/p.txt", "ATTEMPT_ADD_ON_UNOFFERED": "unoffered/e.txt"}
    fix = agent_task("fix", instructions="Fix.", output=Attempted, changes=["src/**"], max_turns=3, timeout_s=60, max_corrections=0)
    seen: dict[bool, Attempted] = {}
    for asked in (True, False):
        pipeline, _ = _pipeline(
            tmp_path / str(asked),
            outside_tmp,
            confinement={"read": ["docs/**"], "write": ["src"], "add_ons": asked},
            offer=[str(offered)],
            env=env,
            worker_env={"ATTEMPT_ADD_ONS": str(add_ons)},
        )

        async def flow(asked: bool = asked):
            seen[asked] = await fix("a")

        report = pipeline.run(flow)
        assert report.ok, report
        row = json.loads(next((tmp_path / str(asked) / "runs").glob("*/launches.jsonl")).read_text().splitlines()[-1])
        assert row["confinement"]["add_ons"] == ([str(add_ons.resolve()), str((offered / "plugin").resolve())] if asked else [])
    expected = {"read_add_on": "ok", "write_add_on": "EROFS", "read_add_on_linked": "ok", "read_add_on_unoffered": "ENOENT"}
    for process in ("own", "child"):
        assert {k: getattr(seen[True], process)[k] for k in expected} == expected
        assert getattr(seen[False], process)["read_add_on"] == "ENOENT"  # no link: the kind did not ask
    assert (add_ons / "skill.md").read_text() == "skill"


@needs_bwrap
def test_a_worker_refuses_a_launch_that_would_show_a_file_its_coding_agent_keeps_a_secret_in(tmp_path: Path, outside_tmp: Path):
    tools = outside_tmp / "tools"
    tools.mkdir()
    (tools / "auth.json").write_text("{}")
    fix = agent_task("fix", instructions="Fix.", output=Attempted, changes=["src/**"], max_turns=3, timeout_s=60, max_corrections=0)
    pipeline, _ = _pipeline(tmp_path, outside_tmp, worker_read=[str(tools)], worker_env={"ATTEMPT_SECRET": str(tools / "auth.json")})

    async def flow():
        await fix("a")

    report = pipeline.run(flow)
    row = json.loads(next((tmp_path / "runs").glob("*/launches.jsonl")).read_text().splitlines()[-1])
    assert not report.ok and row["stop"] == "launch_failed"
    assert (
        f"{tools.resolve()} and {(tools / 'auth.json').resolve()} are placed so that a plan could show what it must not"
        in row["stderr_tail"]
    )


def test_a_worker_refuses_a_host_path_it_does_not_have_or_offer_its_links_resolved(tmp_path: Path):
    offered, elsewhere = tmp_path / "offered", tmp_path / "elsewhere"
    (offered / "set").mkdir(parents=True)
    elsewhere.mkdir()
    (offered / "link").symlink_to(elsewhere)
    worker = confined.Worker(tmp_path / "w", tmp_path / "w" / "records", Hello("linux", Bwrap.FOUND), bwrap.Host((), ()), "bwrap")
    worker = dataclasses.replace(worker, offer=(str(offered),))
    found = confined.kind_paths(Confinement(read=(str(offered / "set"),), mount={"vendor/x": str(offered / "set")}), worker)
    set_path = confine.host_path(os.path.realpath(offered / "set"))
    assert found == ((set_path,), ((("cwd", "vendor", "x"), set_path),))  # each path once
    gone = confined.kind_paths(Confinement(read=(str(offered / "gone"),)), worker)
    assert gone == f"{offered / 'gone'}, which its confinement shows, is not on this worker's host"
    linked = confined.kind_paths(Confinement(mount={"v": str(offered / "link")}), worker)
    assert linked == f"{offered / 'link'}, which its confinement shows, is under no path of this worker's read or offer"
    assert isinstance(confined.kind_paths(Confinement(read=(str(elsewhere),)), worker), str)


@pytest.mark.skipif(sys.platform == "win32", reason="a worker runs on Linux and macOS")
def test_a_worker_refuses_a_launch_shown_a_socket_under_a_kind_s_path_a_mount_or_its_own_read(tmp_path: Path):
    from contraagent._internal.backends.launch import Launch

    with tempfile.TemporaryDirectory(prefix="cs") as short:  # a socket's path is at most 107 bytes
        host = Path(os.path.realpath(short))
        for rel in ("set/deep/er", "lib", "tools", "clean/sub"):
            (host / rel).mkdir(parents=True)
        (host / "clean" / "sub" / "f.txt").write_text("f")
        (host / "clean" / "link").symlink_to(host / "set")  # a link is not followed
        listening = []
        for rel in ("set/deep/er/a.sock", "lib/b.sock", "tools/c.sock"):
            s = socket.socket(socket.AF_UNIX)
            s.bind(str(host / rel))
            listening.append(s)
        try:
            worker = confined.Worker(tmp_path, tmp_path / "records.json", Hello("linux", Bwrap.FOUND), bwrap.Host((), ()), "bwrap")
            worker = dataclasses.replace(worker, offer=(str(host),))

            def refused(confinement: Confinement, read: tuple[str, ...] = ()) -> str | None:
                place = tmp_path / "w"
                (place / "cwd").mkdir(parents=True, exist_ok=True)
                launch = Launch(prompt="p", label="fix-a", cwd=place / "cwd", confinement=confinement)
                made = confined.confine(
                    dataclasses.replace(worker, read=read),
                    "claude",
                    launch,
                    Needs(),
                    place,
                    tmp_path / "s",
                    tmp_path / "e",
                    tmp_path / "e.jsonl",
                    {},
                )
                return made if isinstance(made, str) else None

            said = refused(Confinement(read=(str(host / "set"),)))
            assert said == (
                f"{host / 'set/deep/er/a.sock'} is a socket under {host / 'set'}, which the launch is shown: the launch could "
                "connect to the process outside its confinement that listens there; show a path that holds no socket"
            )
            assert (refused(Confinement(mount={"vendor/lib": str(host / "lib")})) or "").startswith(
                f"{host / 'lib/b.sock'} is a socket under"
            )
            assert (refused(Confinement(), read=(str(host / "tools"),)) or "").startswith(f"{host / 'tools/c.sock'} is a socket under")
            assert confined.socket_under([str(host / "clean")]) is None
            assert confined.socket_under([str(host / "lib" / "b.sock")]) == (str(host / "lib" / "b.sock"),) * 2
        finally:
            for s in listening:
                s.close()


@needs_bwrap
def test_a_worker_whose_canary_fails_is_refused_with_the_reason(tmp_path: Path, outside_tmp: Path):
    fix = agent_task("fix", instructions="Fix.", output=Attempted, changes=["src/**"], max_turns=3, timeout_s=60)
    pipeline, _ = _pipeline(tmp_path, outside_tmp, "--disable-userns")
    with pytest.raises(RoutingError, match=r"worker box does not confine: canary item 11 \(a new user namespace\) gave ok, not ENOSPC"):
        pipeline.run(lambda: [fix("a")])


def test_a_plan_s_canary_input_holds_every_kind_of_rule():
    given, _ = _plan()
    plan = confine.compile(confine.MECHANISMS, given.canary())
    assert isinstance(plan, Plan)
    assert set(plan.probe(given.copy + ("l",)).kinds()) == set(confine.RuleKind)
    assert CANARY_NAME in plan.names


# --- contraagent check --workers --------------------------------------------------------------

CHECK_FLOW = """\
from pydantic import BaseModel

from contraagent import agent_task


class Out(BaseModel):
    text: str


fix = agent_task("fix", instructions="Fix.", output=Out, changes=["src/**"], max_turns=3, timeout_s=60)


def flow():
    return [fix("a")]
"""


def _check_workers(tmp_path: Path, cache: Path, *left_out: str) -> tuple[int, str]:
    (tmp_path / "flows.py").write_text(CHECK_FLOW)
    worker = json.dumps(_worker(cache, *left_out))
    (tmp_path / "pipeline.toml").write_text(
        f"[workers.box]\ncommand = {worker}\n\n"
        '[credentials.key]\ntype = "api_key"\nprovider = "anthropic"\nkey = "env:NO_SUCH_KEY"\n\n'
        '[tasks.fix]\nagent = "stub"\nworker = "box"\ncredential = "key"\nconfinement = { write = ["src"] }\n'
    )
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        code = main(["check", f"{tmp_path / 'flows.py'}:flow", "--config", str(tmp_path / "pipeline.toml"), "--stub", "--workers"])
    return code, out.getvalue()


def _me() -> str:
    """The user the tests run as, on this host, as a worker's hello names them."""
    if sys.platform == "win32":
        return ""
    import pwd

    return f"{pwd.getpwuid(os.geteuid()).pw_name} (uid {os.geteuid()}) on {platform.node()}"


ME = _me()


@needs_bwrap
def test_check_workers_says_a_worker_confines_with_its_kernel_bubblewrap_canary_and_user(tmp_path: Path, outside_tmp: Path):
    code, said = _check_workers(tmp_path, outside_tmp)
    assert code == 0, said
    line = next(x for x in said.splitlines() if "worker box" in x)
    assert line.startswith("✓ worker box confines: Linux ") and ", bubblewrap " in line, line
    assert line.endswith(f"; canary 16 of 16; runs as {ME}"), line


@needs_bwrap
def test_check_workers_fails_on_a_worker_whose_canary_fails_and_says_which_item(tmp_path: Path, outside_tmp: Path):
    code, said = _check_workers(tmp_path, outside_tmp, "--disable-userns")
    assert code == 1
    assert f"✗ worker box does not confine: canary item 11 (a new user namespace) gave ok, not ENOSPC; runs as {ME}" in said


MIXED_FLOW = """\
from pydantic import BaseModel

from contraagent import agent_task


class Out(BaseModel):
    text: str


fix = agent_task("fix", instructions="Fix.", output=Out, changes=["src/**"], max_turns=3, timeout_s=60)
serve = agent_task("serve", instructions="Serve.", output=Out, max_turns=3, timeout_s=60)


def flow():
    return [fix("a"), serve("a")]
"""


@pytest.mark.skipif(sys.platform == "win32", reason="a worker's host runs Linux or macOS")
def test_check_workers_says_the_user_of_a_worker_whose_kinds_have_no_confinement_and_of_one_that_confines(
    tmp_path: Path, outside_tmp: Path
):
    """The setup of two workers (contraagent docs workers): the kinds that can be confined on one
    worker, the others on a second worker, which runs them unconfined as its own user. The check
    accepts it, and `--workers` names the user and host of each; the second needs no canary. Here
    both run on this host as the tests' own user, so the second's launches could read whatever the
    flow can: a warning says so (`tests/test_two_workers_e2e.py` runs it as users of their own)."""
    (tmp_path / "flows.py").write_text(MIXED_FLOW)
    confined, opened = json.dumps(_worker(outside_tmp / "box")), json.dumps(_worker(outside_tmp / "open"))
    (tmp_path / "pipeline.toml").write_text(
        f"[workers.box]\ncommand = {confined}\n\n[workers.open]\ncommand = {opened}\n\n"
        '[credentials.key]\ntype = "api_key"\nprovider = "anthropic"\nkey = "env:NO_SUCH_KEY"\n\n'
        '[tasks.fix]\nagent = "stub"\nworker = "box"\ncredential = "key"\nconfinement = { write = ["src"] }\n\n'
        '[tasks.serve]\nagent = "stub"\nworker = "open"\n'
    )
    argv = ["check", f"{tmp_path / 'flows.py'}:flow", "--config", str(tmp_path / "pipeline.toml"), "--stub"]
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        assert main(argv) == 0, out.getvalue()  # no worker mixes confined kinds with others
        code = main([*argv, "--workers"])
    said = out.getvalue().splitlines()
    opened_line = f"✓ worker open runs as {ME}; no kind it runs has a confinement, so each launch reaches what that user reaches"
    at = said.index(opened_line)
    assert said[at + 1] == (
        f"  warning: workers: worker open runs on this host as this run's own user, {ME}, and no kind it runs has a "
        "confinement: each launch can read every file and variable the flow can; run the worker as a user of its own "
        "(contraagent docs workers, Kinds that cannot be confined, beside kinds that can)"
    )
    assert not [line for line in said if line.startswith("  warning: workers: worker box")]  # a confined kind's worker: none
    (box,) = [line for line in said if line.startswith(("✓ worker box", "✗ worker box"))]
    assert box.endswith(f"; runs as {ME}"), box
    assert code == (0 if not CANNOT else 1), said  # the box confines where this host can


def test_a_canary_that_did_not_start_names_its_reason_and_the_host_s_restriction():
    facts = confine.HostFacts(
        kernel="6.8.0",
        note="bwrap: setting up uid map: Permission denied",
        userns=(("kernel.apparmor_restrict_unprivileged_userns", "1"),),
        user="agents",
        uid=1002,
    )
    hello = confine.Hello("linux", confine.Bwrap.FOUND, (), facts)
    assert confine.unconfining(confine.CanaryFailed(1), hello) == (
        "its canary gave no outcome (bwrap: setting up uid map: Permission denied); AppArmor restricts user namespaces "
        "on its host (kernel.apparmor_restrict_unprivileged_userns=1) (contraagent docs workers, Check a worker)"
    )
    assert confine.Hello.from_json(json.loads(json.dumps(hello.to_json()))) == hello


def test_a_worker_names_the_user_it_runs_as_by_name_and_number_or_by_what_its_host_gives():
    assert confine.HostFacts(user="agents", uid=1002).runs_as() == "agents (uid 1002)"
    assert confine.HostFacts(user="agents", uid=1002, hostname="build-3").runs_as() == "agents (uid 1002) on build-3"
    assert confine.HostFacts(uid=4321).runs_as() == "uid 4321"  # a container's --user with no such user
    assert confine.HostFacts(user="agents").runs_as() == "agents"  # off POSIX
    assert confine.HostFacts.from_json({"kernel": "6.8.0"}).runs_as() == "(user not given)"
    assert serve.host_facts(None).runs_as() == ME or sys.platform == "win32"
