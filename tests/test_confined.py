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
import time
import unicodedata
from collections.abc import Generator
from pathlib import Path

import pytest
from pydantic import BaseModel

from contraagent import InputFile, Pipeline, RoutingError, agent_task
from contraagent._internal.backends.launch import Confinement, Launch, Needs, fill_confinement, holding, holes_of
from contraagent._internal.cli import main
from contraagent._internal.remote import bwrap, canary, confine, confined, enter, serve
from contraagent._internal.remote.confine import CANARY_NAME, Bwrap, ConfineInput, Hello, Mode, Plan
from contraagent._internal.remote.egress import Egress
from contraagent._internal.testing.stub import StubAgent
from contraagent.config import PipelineConfig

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
#: A test of what a worker does only on Linux, where it confines: its paths held by `O_PATH`, its
#: walk of a shown path, which tells a mount's root by statx, its options on a `memfd`, its canary,
#: its egress at a socket's path of any length.
on_linux = pytest.mark.skipif(not sys.platform.startswith("linux"), reason="a worker confines on Linux only")
pytestmark = pytest.mark.skipif(sys.platform == "win32", reason="a worker runs on Linux and macOS")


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
MOUNTS = {"--ro-bind": 2, "--ro-bind-fd": 2, "--bind": 2, "--tmpfs": 1, "--proc": 1, "--dev": 1, "--symlink": 2}


def test_bubblewrap_s_mount_arguments_and_the_plan_s_mounts_correspond_one_to_one():
    """H5: each group of mount arguments is one mount of the plan, in its order, and there is no
    other: the new `/proc` and `/dev` and the links are mounts of the plan too. What the kind
    shows is mounted from the descriptor the worker holds of it, here 9 and 10."""
    given, plan = _plan()
    held = {p: 9 + n for n, p in enumerate(given.kind_read)}
    args = bwrap.arguments(plan, held.__getitem__, given.kind_read)
    head = args[: args.index("--clearenv")]  # then the variables and the working directory
    groups: list[list[str]] = []
    i = 0
    while i < len(head):
        if head[i] in MOUNTS:
            groups.append(head[i : i + 1 + MOUNTS[head[i]]])
            i += 1 + MOUNTS[head[i]]
        else:
            i += 1
    assert groups == [bwrap.bind_group(b, held.__getitem__, given.kind_read) for b in plan.binds]
    assert [g[0] for g in groups[:3]] == ["--proc", "--dev", "--symlink"] and groups[2][1:] == ["/usr/bin", "/bin"]
    seen = {(g[-1], g[0]) for g in groups}
    flag = {Mode.READ_ONLY: "--ro-bind", Mode.EGRESS: "--ro-bind", Mode.WRITABLE: "--bind", Mode.FRESH: "--tmpfs"}
    flag |= {Mode.PROC: "--proc", Mode.DEV: "--dev", Mode.LINK: "--symlink", Mode.MOUNTED: "--ro-bind-fd"}

    def flag_of(b: confine.Bind) -> str:
        return "--ro-bind-fd" if b.mode is Mode.READ_ONLY and b.path in held else flag[b.mode]

    assert seen == {(confine.render_path(b.path), flag_of(b)) for b in plan.binds}
    fd = str(held[("srv", "data")])
    assert ["--ro-bind-fd", fd, "/h/w/1/cwd/vendor"] in groups  # a mount of the kind shows its path of the host, held
    namespaces = ["--unshare-all", "--unshare-user", "--disable-userns", "--die-with-parent", "--new-session"]
    assert args[:5] == namespaces
    after = args[args.index("--clearenv") + 1 :]
    assert [(after[i + 1], after[i + 2]) for i in range(0, len(after) - 2, 3)] == list(plan.env)
    assert after[-2:] == ["--chdir", "/h/w/1/cwd"] and plan.cwd == ("h", "w", "1", "cwd")


@on_linux
def test_the_options_and_their_secrets_reach_bubblewrap_on_a_descriptor_not_its_command_line():
    given, plan = _plan()
    options = bwrap.arguments(plan, {p: 9 for p in given.kind_read}.__getitem__, given.kind_read)
    started = bwrap.command("/usr/bin/bwrap", options, bwrap.spec(plan, ("h", "s", "1"), ("h", "e", "1.sock")), ["agent"])
    try:
        assert "secret" not in " ".join(started.argv)
        assert started.argv[1:3] == ["--args", str(started.fds[0])]
        options = os.read(started.fds[0], 1 << 20).split(b"\0")
        assert b"secret" in options
        assert started.argv[started.argv.index("-S") + 2] == str(started.fds[1])  # enter.py's spec is on a descriptor too
        inner = json.loads(enter._spec(started.fds[1]))
    finally:
        os.close(started.fds[0])
    assert inner["env"]["digest"] == enter.env_digest(dict(plan.env)) and "secret" not in json.dumps(inner)
    assert inner["refused"] == list(confine.REFUSED_CALLS)


def test_enter_refuses_to_go_on_below_landlock_abi_2_and_with_variables_not_the_plan_s(monkeypatch: pytest.MonkeyPatch):
    with pytest.raises(enter.Refused, match="Landlock ABI 1: a confinement needs ABI 2 at least"):
        enter.landlock([("/", "read")], 1)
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


@on_linux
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


@on_linux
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
def test_a_worker_whose_cache_is_under_a_symbolic_link_passes_its_canary_and_confines_a_launch(tmp_path: Path, outside_tmp: Path):
    """A worker's cache directory reached through a symbolic link (a home or a cache directory that
    is itself a link): the canary is handed the paths its plan mounts, and the worker resolves its
    directory once as it starts, so the run names a launch's copy where the launch sees it."""
    (outside_tmp / "real").mkdir()
    cache = outside_tmp / "cache"
    cache.symlink_to(outside_tmp / "real")
    records = cache / "records.json"
    records.write_text("{}")
    ran = canary.run(cache, records, str(shutil.which("bwrap")), bwrap.host())
    assert confine.Hello("linux", confine.Bwrap.FOUND, ran.outcomes).why() is None, ran
    pipeline, project = _pipeline(tmp_path, cache)
    fix = agent_task(
        "fix", instructions="Fix.", output=Attempted, changes=["src/**"], table={"max_turns": 3, "timeout_s": 60, "max_corrections": 0}
    )
    got: list[Attempted] = []

    async def flow():
        got.append(await fix("a"))

    report = pipeline.run(flow)
    assert report.ok, report
    assert got[0].own["read_shown"] == "ok" and got[0].own["write_writable"] == "ok" and got[0].own["read_hidden"] == "ENOENT"
    assert (project / "src" / "main.py").read_text() == "mainxx"
    hello = json.loads(next((tmp_path / "runs").glob("*/workers.jsonl")).read_text())
    assert hello["confines"] and [i["item"] for i in hello["canary"] if i["passed"]] == list(range(1, 19))
    row = json.loads(next((tmp_path / "runs").glob("*/launches.jsonl")).read_text().splitlines()[-1])
    assert row["confinement"]["held"] and Path(row["confinement"]["egress"]).is_relative_to(outside_tmp / "real")


@needs_bwrap
def test_the_canary_judges_its_own_pid_namespace_alone_though_linux_gives_its_number_to_a_new_one():
    """Item 15 looks for the processes left in the canary's PID namespace once the worker killed it.
    Linux gives a new namespace the number of one that ended, so the processes of another
    confinement on the host could pass for the canary's and fail the item: the worker holds the
    namespace from before the kill, and while it holds it, no new namespace takes its number."""

    def started() -> tuple[subprocess.Popen[str], int]:
        """A process in a new PID namespace, which lives until killed, and the namespace's number."""
        line = "stat -L -c %i /proc/self/ns/pid; exec sleep 30"
        options = ["--unshare-pid", "--unshare-user", "--die-with-parent", "--ro-bind", "/", "/", "--proc", "/proc", "--dev", "/dev"]
        proc = subprocess.Popen([str(shutil.which("bwrap")), *options, "sh", "-c", line], stdout=subprocess.PIPE, text=True)
        assert proc.stdout is not None
        with proc.stdout:
            return proc, int(proc.stdout.readline())

    first, inode = started()
    held = canary._hold_namespace(inode)
    assert held is not None and canary._in_namespace(held[1])
    first.kill()
    first.wait()
    others: list[tuple[subprocess.Popen[str], int]] = []
    try:
        others += [started() for _ in range(10)]
        numbers = {number for _, number in others}
        assert inode not in numbers and len(numbers) == len(others)
        for _ in range(100):
            if not canary._in_namespace(held[1]):
                break
            time.sleep(0.05)
        assert canary._in_namespace(held[1]) == []
    finally:
        os.close(held[0])
        for proc, _ in others:
            proc.kill()
            proc.wait()


@needs_bwrap
def test_a_worker_s_python_that_leads_through_a_link_outside_what_a_plan_shows_runs_inside(outside_tmp: Path):
    """A virtual environment's `python` leads to the installation it was made from, often through a
    link the installer keeps for a minor version (uv's `cpython-3.12-linux-x86_64-gnu`), which lies
    beside the installation, outside every path a plan shows: the worker makes again each link on
    the way to its Python, leading where it leads outside, so the program runs inside at the path
    the worker starts it by."""
    installs, venv = outside_tmp / "installs", outside_tmp / "venv"
    (installs / "tool-1.2.3" / "bin").mkdir(parents=True)
    (venv / "bin").mkdir(parents=True)
    shutil.copy(str(shutil.which("true")), installs / "tool-1.2.3" / "bin" / "true")
    (installs / "tool-1.2").symlink_to("tool-1.2.3")  # relative, as uv makes it
    (venv / "bin" / "true").symlink_to(installs / "tool-1.2" / "bin" / "true")
    host = bwrap.host()
    shown = (*host.system, confine.host_path(str(venv)), confine.host_path(str(installs / "tool-1.2.3")))
    links = bwrap.links_on_the_way(str(venv / "bin" / "true"), shown)
    assert links == [(confine.host_path(str(installs / "tool-1.2")), confine.host_path(str(installs / "tool-1.2.3")))]
    inside = (confine.host_path(str(venv / "bin" / "true")), confine.host_path(str(installs / "tool-1.2.3" / "bin" / "true")))
    assert bwrap.links_apart([*links, inside], shown) == tuple(links)  # the mount of the environment shows its own link
    without = _confined_input(outside_tmp, system=shown)
    assert "No such file or directory" in _inside(without, [str(venv / "bin" / "true")]).stderr
    given = _confined_input(outside_tmp, system=shown, links=(*host.links, *links))
    ran = _inside(given, [str(venv / "bin" / "true")])
    assert ran.returncode == 0, ran.stderr


@needs_bwrap
@pytest.mark.parametrize(
    ("left_out", "item"),
    [("--disable-userns", 11), ("--die-with-parent", 15), ("--new-session", 14)],
)
def test_the_canary_fails_when_a_mechanism_is_left_out(outside_tmp: Path, monkeypatch: pytest.MonkeyPatch, left_out: str, item: int):
    arguments = bwrap.arguments
    monkeypatch.setattr(bwrap, "arguments", lambda plan, take, kind: [a for a in arguments(plan, take, kind) if a != left_out])
    records = outside_tmp / "records.json"
    records.write_text("{}")
    ran = canary.run(outside_tmp, records, str(shutil.which("bwrap")), bwrap.host())
    assert confine.Hello("linux", confine.Bwrap.FOUND, ran.outcomes).why() == confine.CanaryFailed(item)


@on_linux
def test_a_canary_under_tmp_gives_no_outcome_and_says_why(tmp_path: Path):
    records = tmp_path / "records.json"
    records.write_text("{}")
    ran = canary.run(tmp_path, records, "/usr/bin/bwrap", bwrap.host())
    assert ran.outcomes == () and f"its plan cannot be made: {tmp_path.resolve()}/canary/launch/copy and /tmp are placed so" in ran.note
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
                    "timeout_grace_s": 5,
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
    pipeline = Pipeline(
        config, runs_dir=tmp_path / "runs", backends=StubAgent().backends(), cwd=project, env=env, progress=lambda line: None
    )
    return pipeline, project


@needs_bwrap
def test_a_confined_launch_and_its_child_reach_only_what_the_confinement_shows(tmp_path: Path, outside_tmp: Path):
    fix = agent_task(
        "fix", instructions="Fix.", output=Attempted, changes=["src/**"], table={"max_turns": 3, "timeout_s": 60, "max_corrections": 0}
    )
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
    assert [i["item"] for i in hello["canary"] if i["passed"]] == list(range(1, 19))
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
    fix = agent_task(
        "fix", instructions="Fix.", output=Attempted, changes=["src/**"], table={"max_turns": 3, "timeout_s": 60, "max_corrections": 0}
    )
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
def test_a_path_offered_through_a_symbolic_link_is_shown_where_the_link_leads_and_check_says_so(tmp_path: Path, outside_tmp: Path):
    """A worker shows each path of its host where its links lead: a kind that names a path through
    a link above its worker's offer (a home directory that is itself a link) is shown it at the
    path the link leads to, read-only, and the path as written does not exist inside. `contraagent
    check` names the path to write."""
    data, link = outside_tmp / "data", outside_tmp / "link"
    for rel in ("lib/m.txt", "set/s.txt", "other/o.txt"):
        (data / rel).parent.mkdir(parents=True, exist_ok=True)
        (data / rel).write_text(rel)
    link.symlink_to(data)
    shown = {"read": ["docs/**", "src/keep.txt", str(link / "set")], "write": ["src"], "mount": {"vendor/lib": str(link / "lib")}}
    env = {"ATTEMPT_MOUNTED": "vendor/lib/m.txt", "ATTEMPT_KIND_READ": str(data / "set" / "s.txt")}
    env |= {"ATTEMPT_OFFERED": str(data / "other" / "o.txt"), "ATTEMPT_WRITTEN": str(link / "set" / "s.txt")}
    pipeline, _ = _pipeline(tmp_path, outside_tmp, confinement=shown, offer=[str(link)], env=env)
    fix = agent_task(
        "fix", instructions="Fix.", output=Attempted, changes=["src/**"], table={"max_turns": 3, "timeout_s": 60, "max_corrections": 0}
    )
    got: list[Attempted] = []

    async def flow():
        got.append(await fix("a"))

    warnings = pipeline.check(flow).warnings
    assert any(w.startswith(f"workers: kind fix shows {link}/set, which leads to {data}/set on this host") for w in warnings)
    assert any(w.startswith(f"workers: kind fix shows {link}/lib, which leads to {data}/lib on this host") for w in warnings)
    report = pipeline.run(flow)
    assert report.ok, report
    expected = {"read_mounted": "ok", "write_mounted": "EROFS", "read_kind": "ok", "write_kind": "EROFS", "read_offered": "ENOENT"}
    expected["read_written"] = "ENOENT"
    assert {k: got[0].own[k] for k in expected} == expected and {k: got[0].child[k] for k in expected} == expected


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
    fix = agent_task(
        "fix", instructions="Fix.", output=Attempted, changes=["src/**"], table={"max_turns": 3, "timeout_s": 60, "max_corrections": 0}
    )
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
    fix = agent_task(
        "fix", instructions="Fix.", output=Attempted, changes=["src/**"], table={"max_turns": 3, "timeout_s": 60, "max_corrections": 0}
    )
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


@on_linux
def test_a_worker_refuses_a_host_path_it_does_not_have_or_offer_its_links_resolved(tmp_path: Path):
    offered, elsewhere = tmp_path / "offered", tmp_path / "elsewhere"
    (offered / "set").mkdir(parents=True)
    elsewhere.mkdir()
    (offered / "link").symlink_to(elsewhere)
    worker = confined.Worker(tmp_path / "w", tmp_path / "w" / "records", Hello("linux", Bwrap.FOUND), bwrap.Host((), ()), "bwrap")
    worker = dataclasses.replace(worker, offer=(str(offered),))
    found = confined.kind_paths(Confinement(read=(str(offered / "set"),), mount={"vendor/x": str(offered / "set")}), worker)
    set_path = confine.host_path(os.path.realpath(offered / "set"))
    assert not isinstance(found, str)
    assert (found.shown, found.mounts) == ((set_path,), ((("cwd", "vendor", "x"), set_path),))  # each path once
    assert found.hide == () and found.holes == ()
    gone = confined.kind_paths(Confinement(read=(str(offered / "gone"),)), worker)
    assert gone == f"{offered / 'gone'}, which its confinement shows, is not on this worker's host as written"
    linked = confined.kind_paths(Confinement(mount={"v": str(offered / "link")}), worker)
    assert linked == (
        f"{offered / 'link'}, which its confinement shows, passes through a symbolic link below the path of this worker's read"
        " or offer that holds it, or names ..: name the path the link leads to"
    )
    assert isinstance(confined.kind_paths(Confinement(read=(str(elsewhere),)), worker), str)


def _checkout(root: Path) -> tuple[Path, Path]:
    """A project with a package installed in editable mode into its own environment, as an
    installer writes it: a `.pth` file in the environment's `site-packages` naming the project,
    which holds the package (`pkg`), a session directory for each of two units, and a file the
    tasks must not see. The project and its environment's Python."""
    project = root / "project"
    for rel, text in {"pkg/__init__.py": "NAME = 'pkg'\n", "pyproject.toml": "[project]\nname = 'pkg'\n", "secret.txt": "secret"}.items():
        (project / rel).parent.mkdir(parents=True, exist_ok=True)
        (project / rel).write_text(text)
    for unit in ("s1", "s2"):
        (project / "sessions" / unit).mkdir(parents=True)
        (project / "sessions" / unit / "notes").write_text(unit)
    subprocess.run([sys.executable, "-m", "venv", "--without-pip", str(project / ".venv")], check=True)
    site = next((project / ".venv" / "lib").glob("python*/site-packages"))
    (site / "_editable_impl_pkg.pth").write_text(f"{project.resolve()}\n")
    return project.resolve(), project / ".venv" / "bin" / "python"


@needs_bwrap
def test_one_declaration_confines_each_task_to_its_own_session_and_an_editable_package_imports(tmp_path: Path, outside_tmp: Path):
    project, python = _checkout(outside_tmp)
    shown = {"read": [str(project), f"{project}/sessions/{{unit}}"], "hide": [f"{project}/sessions", f"{project}/secret.txt"]}
    shown["write"] = ["src"]
    env = {"ATTEMPT_SESSIONS": str(project / "sessions"), "ATTEMPT_PROJECT": str(project), "ATTEMPT_IMPORT": f"{python} pkg"}
    pipeline, _ = _pipeline(tmp_path, outside_tmp, confinement=shown, offer=[str(project)], env=env)
    fix = agent_task(
        "fix", instructions="Fix.", output=Attempted, changes=["src/**"], table={"max_turns": 3, "timeout_s": 60, "max_corrections": 0}
    )
    got: dict[str, Attempted] = {}
    refused: list[str] = []

    async def flow():
        got["s1"] = await fix("s1")
        for unit in ("..", "a/b", ".git"):  # a call after the run's start raises
            try:
                fix(unit)
            except ValueError as exc:
                refused.append(str(exc))
        got["s2"] = await fix("s2")

    report = pipeline.run(flow)
    rows = [json.loads(line) for line in next((tmp_path / "runs").glob("*/launches.jsonl")).read_text().splitlines()]
    assert report.ok, (report.summary, [(r.get("stop"), r.get("stderr_tail"), (r.get("confinement") or {}).get("why")) for r in rows])
    assert refused[0].startswith("fix-..: {unit} is '..', which cannot fill in the confinement's path") and len(refused) == 3
    assert "names a git directory" in refused[2]
    for unit, other in (("s1", "s2"), ("s2", "s1")):
        expected = {
            "read_own_session": "ok",
            "read_other_session": "ENOENT",
            "stat_other_session": "ENOENT",
            "read_left_out": "ENOENT",
            "read_package": "ok",
            "sessions": unit,
            "project": ".venv,pkg,pyproject.toml,sessions",
            "import": "ok",
        }
        for process in ("own", "child"):
            assert {k: getattr(got[unit], process)[k] for k in expected} == expected, (unit, process)
        assert other not in got[unit].own["sessions"]
    filled = {row["confinement"]["holes"][0] for row in rows if row.get("confinement")}
    assert filled == {f"{project}/sessions/s1", f"{project}/sessions/s2"}
    assert all(row["confinement"]["hide"] == shown["hide"] for row in rows if row.get("confinement"))


@needs_bwrap
def test_a_unit_named_dot_git_never_reaches_a_launch_and_the_run_s_git_directory_stays_home(tmp_path: Path, outside_tmp: Path):
    """A flow whose units come from an earlier task's output: the unit `.git` would fill
    `write = ["{unit}"]` in to the run's git directory, its config and token included. The call
    is refused, and no launch reads the run's git directory."""
    pipeline, project = _pipeline(tmp_path, outside_tmp, confinement={"read": ["docs/**"], "write": ["{unit}"]})
    subprocess.run(["git", "init", "-q", str(project)], check=True)
    subprocess.run(["git", "-C", str(project), "config", "http.extraheader", "AUTHORIZATION: basic c2VjcmV0LXRva2Vu"], check=True)
    fix = agent_task(
        "fix", instructions="Fix.", output=Attempted, changes=["{unit}/**"], table={"max_turns": 3, "timeout_s": 60, "max_corrections": 0}
    )
    refused: list[str] = []

    async def flow():
        await fix("notes")
        try:
            await fix(".git")
        except ValueError as exc:
            refused.append(str(exc))

    report = pipeline.run(flow)
    assert report.ok, report.summary
    assert refused and refused[0].startswith("fix-.git: its kind's confinement, filled in, names a git directory in '.git'")
    rows = [json.loads(line) for line in next((tmp_path / "runs").glob("*/launches.jsonl")).read_text().splitlines()]
    assert [r["label"] for r in rows] == ["fix-notes"]
    copies = list((outside_tmp / "contraagent" / "workers").rglob("config"))
    assert not [c for c in copies if "c2VjcmV0LXRva2Vu" in c.read_text(errors="replace")]


class _Noted(BaseModel):
    note: InputFile


@needs_bwrap
def test_no_file_in_a_git_directory_reaches_a_confined_launch_s_copy_by_any_way_the_run_ships(tmp_path: Path, outside_tmp: Path):
    """Every file a confined launch's copy holds passes one refusal (`confine.frame`): an input
    file in the run's git directory (`InputFile(".git/config")`, a path an earlier task's output
    could give the flow) and a plugin directory that is a git checkout, its remote's token in its
    config, reach no copy, and the launch runs without them."""
    from contraagent.plugins import new_plugin

    pipeline, project = _pipeline(tmp_path, outside_tmp, confinement={"read": ["docs/**"], "write": ["src"]})
    subprocess.run(["git", "init", "-q", str(project)], check=True)
    subprocess.run(["git", "-C", str(project), "config", "http.extraheader", "AUTHORIZATION: basic c2VjcmV0LXRva2Vu"], check=True)
    plug = tmp_path / "plug"
    new_plugin(plug)
    subprocess.run(["git", "init", "-q", str(plug)], check=True)
    remote = "https://x-access-token:dG9rZW4tb2YtcGx1Zw@example.invalid/p.git"
    subprocess.run(["git", "-C", str(plug), "remote", "add", "origin", remote], check=True)
    fix = agent_task(
        "fix",
        params=_Noted,
        plugin=plug,
        output=Attempted,
        changes=["src/**"],
        table={"max_turns": 3, "timeout_s": 60, "max_corrections": 0},
    )

    async def flow():
        await fix("a", _Noted(note=InputFile(".git/config")))

    report = pipeline.run(flow)
    assert report.ok, report.summary
    copies = [f for f in (outside_tmp / "contraagent" / "workers").rglob("*") if f.is_file()]
    assert copies and not [f for f in copies if any(t in f.read_bytes() for t in (b"c2VjcmV0LXRva2Vu", b"dG9rZW4tb2YtcGx1Zw"))]
    assert not [f for f in copies if any(confine.git_name(seg) for seg in f.relative_to(outside_tmp).parts)]


def _toml(table: dict, at: str = "") -> str:
    """A config's tables as TOML: its values (strings, numbers and lists of them) as JSON writes
    them, and each table under its own header."""
    lines = [f"{k} = {json.dumps(v)}" for k, v in table.items() if not isinstance(v, dict)]
    head = [f"[{at}]"] if at and lines else []
    return "\n".join([*head, *lines, ""]) + "".join(_toml(v, f"{at}.{k}" if at else k) for k, v in table.items() if isinstance(v, dict))


@needs_bwrap
def test_no_worker_s_copy_holds_the_runs_directory_or_the_config_file_found_by_identity(tmp_path: Path, outside_tmp: Path):
    """A runs directory and a config file inside the working directory, the config also through a
    link, reach no worker's copy, though the kind's `read` shows every file: not another run's
    transcripts, journal and outputs, nor the config, nor the run's own journal and records named
    as an input file (a path an agent's output could give the flow). The launch still gets its own
    call file and runs. (`_frame` leaves both out of an unconfined launch's copy too: the test
    below.)"""
    pipeline, project = _pipeline(tmp_path, outside_tmp, confinement={"read": ["**"], "write": ["src"]})
    raw = json.loads(json.dumps(pipeline.config.raw))
    config = project / "settings" / "pipeline-config.toml"
    config.parent.mkdir()
    config.write_text("# marker-of-the-config\n" + _toml(raw))
    (project / "linked.toml").symlink_to(config)
    runs = project / "records"
    given = agent_task(
        "fix",
        instructions="Fix.",
        params=_Noted,
        output=Attempted,
        changes=["src/**"],
        table={"max_turns": 3, "timeout_s": 60, "max_corrections": 0},
    )
    for n in range(2):
        loaded = PipelineConfig.load(config)
        again = Pipeline(loaded, runs_dir=runs, backends=StubAgent().backends(), cwd=project, env=pipeline.env, progress=lambda line: None)

        async def flow(unit: str = f"u{n}", own: str = f"records/r{n}"):
            await given(unit, _Noted(note=InputFile("src/main.py")))
            for i, name in enumerate(("journal.jsonl", "launches.jsonl")):
                await given.options(key=f"g{i}")(unit, _Noted(note=InputFile(f"{own}/{name}")))

        report = again.run(flow, run_id=f"r{n}")
        assert report.ok, [str(getattr(c, "error", c))[:400] for c in report.flow_errors]
    copies = [f for f in (outside_tmp / "contraagent" / "workers").rglob("*") if f.is_file() and not f.is_symlink()]
    texts = [f.read_bytes() for f in copies]
    assert copies and not [f for f, t in zip(copies, texts, strict=True) if b"marker-of-the-config" in t]
    assert not [f for f in copies if f.name in ("journal.jsonl", "launches.jsonl", "run.json") or "transcript" in f.name]


def test_a_copy_leaves_out_the_runs_directory_and_the_config_by_device_and_inode(tmp_path: Path):
    """`_Left` finds the config file under another name (a hard link) and every file of the runs
    directory, of the run's own directory too (its journal, records, transcripts, emitted rows,
    notices and other tasks' call files), but the launch's own call file and its run's outputs,
    however often it is asked; the walk of the working directory leaves the runs directory out
    whole."""
    from contraagent._internal.remote import backend

    cwd = tmp_path / "w"
    runs, config = cwd / "records", cwd / "c.toml"
    own, other = runs / "r1", runs / "r0"
    mine, theirs = own / "calls" / "c.json", own / "calls" / "d.json"
    kept = (own / "out" / "o.json", mine)
    own_records = (
        own / "journal.jsonl",
        own / "launches.jsonl",
        own / "streams" / "d.jsonl",
        own / "emitted" / "d.jsonl",
        own / "notices" / "d.jsonl",
    )
    for f in (*kept, *own_records, theirs, other / "out" / "s.json", other / "journal.jsonl", cwd / "a.txt"):
        f.parent.mkdir(parents=True, exist_ok=True)
        f.write_text(f.name)
    config.write_text("[tasks]")
    os.link(config, cwd / "hard.toml")
    launch = Launch(prompt="p", cwd=cwd, out_dir=own / "out")
    left = backend._Left(launch, (runs, config), mine)
    for _ in range(2):
        assert left(str(other / "out" / "s.json")) and left(str(cwd / "hard.toml")) and left(str(config)) and left(str(theirs))
        assert all(left(str(f)) for f in own_records)
        assert not any(left(str(f)) for f in kept) and not left(str(cwd / "a.txt"))
    tree = backend._tree(launch, (), left)
    assert [rel for rel, _ in tree] == ["a.txt", "c.toml", "hard.toml"]
    for shown in (Confinement(read=("**",)), None):
        confined_launch = dataclasses.replace(launch, confinement=shown)
        fields, _ = backend._frame(
            confined_launch, None, backend._Copy(confined_launch, None, "/c"), lambda d: d.hex(), {}, "stub", tree, left
        )
        assert [f[0] for f in fields["files"]] == ["cwd/a.txt"]


def test_the_run_ships_a_confined_launch_no_file_whose_place_or_source_is_in_a_git_directory(tmp_path: Path):
    """`confine.frame` refuses a file by its place in the copy and by its path on the run's host,
    every link followed: an input file that is a link into a git directory, a plugin's git
    directory, a context file in one; the same files reach an unconfined launch's copy."""
    from contraagent._internal.contracts.calls import CallFile
    from contraagent._internal.remote import backend

    cwd = tmp_path / "w"
    (cwd / ".git").mkdir(parents=True)
    (cwd / ".git" / "config").write_text("token")
    (cwd / "docs").mkdir()
    (cwd / "docs" / "a.md").write_text("a")
    (cwd / "docs" / "linked").symlink_to(cwd / ".git" / "config")
    plug = tmp_path / "plug"
    (plug / ".git").mkdir(parents=True)
    (plug / ".git" / "config").write_text("token")
    (plug / "agents").mkdir()
    (plug / "agents" / "a.md").write_text("agent")
    calls = tmp_path / "run" / "calls"
    calls.mkdir(parents=True)
    call = calls / "fix-a.json"
    params = {"note": {"path": ".git/config", "sha256": "0" * 64}, "linked": {"path": "docs/linked", "sha256": "0" * 64}}
    CallFile(run="r", key="fix-a", kind="fix", params=params).write(call)
    base = dict(prompt="p", label="fix-a", cwd=cwd, plugin_dirs=(str(plug),), context_files=(str(plug / ".git" / "config"),))
    for shown, expect_git in ((Confinement(read=("docs/**",)), False), (None, True)):
        launch = Launch(**base, confinement=shown)  # type: ignore[arg-type]
        put: list[bytes] = []
        copy = backend._Copy(launch, call, "/c")
        tree = backend._tree(launch, ())
        fields, before = backend._frame(launch, call, copy, lambda data, put=put: str(put.append(data) or len(put)), {}, "stub", tree)
        places = [f[0] for f in fields["files"]]
        assert any(confine.git_path(p) for p in places) is expect_git, places
        assert (b"token" in put) is expect_git
        assert "cwd/docs/a.md" in places and "plugins/0/agents/a.md" in places and "calls/fix-a.json" in places
        assert ("docs/a.md" in before) and (".git/config" in before) is expect_git


@needs_bwrap
def test_a_name_that_is_not_utf8_beside_a_hidden_path_is_shown_as_it_is(tmp_path: Path, outside_tmp: Path):
    """Each entry of a directory shown one at a time is an option of bubblewrap, which takes the
    name's bytes as they are: a name that is not UTF-8 beside a hidden path no longer fails the
    launch, and the hidden path stays hidden."""
    data = (outside_tmp / "data").resolve()
    (data / "private").mkdir(parents=True)
    (data / "private" / "x").write_text("x")
    (data / "ok.txt").write_text("ok")
    os.mkdir(os.fsencode(str(data)) + b"/\xff")
    env = {"ATTEMPT_MOUNTED": "docs/a.md", "ATTEMPT_KIND_READ": str(data / "ok.txt"), "ATTEMPT_OFFERED": str(data / "private" / "x")}
    shown = {"read": ["docs/**", "src/keep.txt", str(data)], "write": ["src"], "hide": [f"{data}/private"]}
    pipeline, _ = _pipeline(tmp_path, outside_tmp, confinement=shown, offer=[str(data)], env=env)
    fix = agent_task(
        "fix", instructions="Fix.", output=Attempted, changes=["src/**"], table={"max_turns": 3, "timeout_s": 60, "max_corrections": 0}
    )
    got: list[Attempted] = []

    async def flow():
        got.append(await fix("a"))

    report = pipeline.run(flow)
    rows = [json.loads(line) for line in next((tmp_path / "runs").glob("*/launches.jsonl")).read_text().splitlines()]
    assert report.ok, [(r.get("stop"), r.get("stderr_tail")) for r in rows]
    assert (got[0].own["read_kind"], got[0].own["read_offered"]) == ("ok", "ENOENT")


@needs_bwrap
def test_a_launch_sees_no_other_worker_s_directory_under_the_worker_s_cache(tmp_path: Path, outside_tmp: Path):
    """Every worker of a user keeps its files under one directory of its cache: a path that holds
    another run's copies there is refused, though it is apart from this worker's own directory."""
    other = outside_tmp / "contraagent" / "workers" / "another-run" / "box" / "w"
    other.mkdir(parents=True)
    (other / "copy.txt").write_text("another run's copy")
    shown = {"read": ["docs/**", str(other.parent.parent)], "write": ["src"]}
    pipeline, _ = _pipeline(tmp_path, outside_tmp, confinement=shown, offer=[str(outside_tmp / "contraagent" / "workers")])
    fix = agent_task(
        "fix", instructions="Fix.", output=Attempted, changes=["src/**"], table={"max_turns": 3, "timeout_s": 60, "max_corrections": 0}
    )

    report = pipeline.run(lambda: [fix("a")])
    row = json.loads(next((tmp_path / "runs").glob("*/launches.jsonl")).read_text().splitlines()[-1])
    assert not report.ok and row["stop"] == "launch_failed"
    assert "are placed so that a plan could show what it must not" in row["stderr_tail"]


def _confined_input(root: Path, **more: object) -> ConfineInput:
    """A launch's input with its own paths under `root/home`, the system of this host, and `more`."""
    host = bwrap.host()
    own = {name: root / "home" / name for name in ("copy", "state", "sockets")}
    for d in own.values():
        d.mkdir(parents=True, exist_ok=True)
    given = ConfineInput(
        agent="stub",
        copy=confine.host_path(str(own["copy"].resolve())),
        state=confine.host_path(str(own["state"].resolve())),
        socket=confine.host_path(str(own["sockets"].resolve())),
        home=confine.host_path(str((root / "home").resolve())),
        system=host.system,
        links=host.links,
        port=bwrap.RELAY_PORT,
    )
    return dataclasses.replace(given, **more)  # ty: ignore[invalid-argument-type]


def _inside(
    given: ConfineInput, argv: list[str], plan: Plan | None = None, held: confined.Held | None = None
) -> subprocess.CompletedProcess[str]:
    """`argv` run under the plan of `given` (or under `plan`), as a confined launch's process is:
    the kind's paths mounted from the descriptors `held` holds of them, when given."""
    if plan is None:
        made = confine.compile(confine.MECHANISMS, given)
        assert isinstance(made, Plan), made
        plan = made
    fds = bwrap.Descriptors(held.fds if held is not None else {})
    started = bwrap.command(
        str(shutil.which("bwrap")),
        bwrap.arguments(plan, fds.take, given.kind_read if held is not None else ()),
        bwrap.spec(plan, given.state, given.egress(), given.port),
        argv,
        tuple(fds.taken),
    )
    try:
        return subprocess.run(started.argv, capture_output=True, text=True, pass_fds=started.fds, timeout=60)
    finally:
        for fd in started.fds:
            os.close(fd)


@needs_bwrap
def test_an_editable_package_imports_only_when_the_directory_its_pth_file_names_can_be_listed(outside_tmp: Path):
    """The installer's `.pth` file names the project, and Python's path finder lists that directory
    to find the package in it: with the project shown only by parts, bubblewrap makes it, and
    Landlock refuses to list it unless the plan lets it be listed. Listed, it names only what is
    shown in it, and Landlock lets no file in it be read."""
    project, python = _checkout(outside_tmp)
    parts = tuple(confine.host_path(str(project / name)) for name in (".venv", "pkg", "sessions/s1"))
    probe = "import os, pkg; print(','.join(sorted(os.listdir(os.path.dirname(pkg.__path__[0])))))"
    unlisted = _inside(_confined_input(outside_tmp, kind_read=parts), [str(python), "-c", probe])
    assert unlisted.returncode != 0 and "ModuleNotFoundError: No module named 'pkg'" in unlisted.stderr
    lists = (confine.host_path(str(project)), confine.host_path(str(project / "sessions")))
    listed = _inside(_confined_input(outside_tmp, kind_read=parts, listable=lists), [str(python), "-c", probe])
    assert listed.returncode == 0, listed.stderr
    assert listed.stdout.strip() == ".venv,pkg,sessions"
    read = f"import os; print(os.listdir('{project}/sessions')); open('{project}/secret.txt')"
    beside = _inside(_confined_input(outside_tmp, kind_read=parts, listable=lists), [str(python), "-c", read])
    assert "['s1']" in beside.stdout and "FileNotFoundError" in beside.stderr


@needs_bwrap
def test_landlock_alone_lists_beneath_a_listed_directory_and_reads_no_file_there(outside_tmp: Path):
    """What each mechanism grants a directory that can be listed: Landlock's rule names every entry
    beneath it (a hidden path among them, were a mount there wrong) and lets no file in it be read,
    while a directory bubblewrap makes names only what leads to a mount. So the mounts keep hidden
    names apart, and the mounts and Landlock each keep hidden files unread."""
    project = (outside_tmp / "project").resolve()
    for rel in ("README", "sessions/s1/notes", "sessions/s2/deep/er/notes"):
        (project / rel).parent.mkdir(parents=True, exist_ok=True)
        (project / rel).write_text(rel)
    worker = _hiding_worker(outside_tmp, project)
    kind = confined.kind_paths(
        holding(Confinement(read=(str(project),), hide=(f"{project}/sessions",)), [f"{project}/sessions/s1"]), worker
    )
    assert not isinstance(kind, str)
    real = confine.host_path(str(project))
    given = _confined_input(outside_tmp, kind_read=kind.shown, hide=kind.hide, holes=kind.holes)
    given = dataclasses.replace(given, listable=confined.listable(kind.shown, [real], (*given.shared(), *given.own())))
    left = (*real, "sessions")
    assert left in given.listable and left in given.hide  # hidden, and listed for its hole
    made = confine.compile(confine.MECHANISMS, given)
    assert isinstance(made, Plan)
    listed = f"import os; print(sorted(os.listdir('{project}/sessions'))); open('{project}/sessions/s2/deep/er/notes')"
    ran = _inside(given, [sys.executable, "-I", "-c", listed], made)
    assert ran.stdout.split("\n")[0] == "['s1']" and "FileNotFoundError" in ran.stderr, ran.stderr
    wrong = dataclasses.replace(made, binds=(*made.binds, confine.Bind((*left, "s2"), Mode.READ_ONLY)))
    probe = (
        f"import os; print(sorted(os.listdir('{project}/sessions/s2/deep'))); "
        f"print(sorted(os.listdir('{project}/sessions/s2/deep/er'))); open('{project}/sessions/s2/deep/er/notes')"
    )
    ran = _inside(given, [sys.executable, "-I", "-c", probe], wrong)
    assert ran.stdout.split("\n")[:2] == ["['er']", "['notes']"] and "PermissionError" in ran.stderr, ran.stderr


def _hiding_worker(tmp_path: Path, offer: Path) -> confined.Worker:
    worker = confined.Worker(tmp_path / "w", tmp_path / "w" / "records", Hello("linux", Bwrap.FOUND), bwrap.Host((), ()), "bwrap")
    return dataclasses.replace(worker, offer=(str(offer),))


@on_linux
def test_a_worker_shows_a_path_but_what_its_kind_hides_and_follows_no_link_on_the_way(tmp_path: Path):
    project = tmp_path / "project"
    for rel in ("src/a.py", "sessions/s1/notes", "sessions/s2/notes", "secret.txt"):
        (project / rel).parent.mkdir(parents=True, exist_ok=True)
        (project / rel).write_text(rel)
    (project / "readme").symlink_to("src/a.py")
    (project / "sessions" / "s3").symlink_to(project / "sessions" / "s2")
    worker = _hiding_worker(tmp_path, project)
    real = confine.host_path(os.path.realpath(project))
    c = holding(Confinement(read=(str(project),), hide=(f"{project}/sessions", f"{project}/secret.txt")), [f"{project}/sessions/s1"])
    found = confined.kind_paths(c, worker)
    assert not isinstance(found, str)
    assert sorted(found.shown) == [(*real, "sessions", "s1"), (*real, "src")]  # no link, nothing hidden
    assert found.hide == ((*real, "sessions"), (*real, "secret.txt")) and found.holes == ((*real, "sessions", "s1"),)
    held = (*found.shown, ("h",))
    assert confined.listable(found.shown, [real], held) == (real, (*real, "sessions"))
    linked = confined.kind_paths(
        holding(Confinement(read=(str(project),), hide=(f"{project}/sessions",)), [f"{project}/sessions/s3"]), worker
    )
    assert isinstance(linked, str) and "passes through a symbolic link below the path of this worker's read or offer" in linked
    up = confined.kind_paths(Confinement(read=(f"{project}/sessions/../secret.txt",)), worker)
    assert isinstance(up, str) and "names .." in up


@on_linux
@pytest.mark.parametrize(
    ("on_disk", "written"),
    [
        (unicodedata.normalize("NFD", "café"), unicodedata.normalize("NFC", "café")),  # one name to a reader, two to ext4
        ("private", "privat"),  # a typo: the hidden path is not there
    ],
)
def test_a_worker_refuses_a_hidden_path_that_is_not_on_its_host_as_written(tmp_path: Path, on_disk: str, written: str):
    """A hidden path must be on the worker's host as its kind writes it: one spelled otherwise (a
    Unicode form ext4 tells apart, a typo) refuses the launch, where it would have shown the
    directory whole."""
    project = (tmp_path / "project").resolve()
    (project / "sessions" / on_disk).mkdir(parents=True)
    (project / "sessions" / "mine").mkdir()
    c = Confinement(read=(str(project),), hide=(f"{project}/sessions/{written}",))
    said = confined.kind_paths(c, _hiding_worker(tmp_path, project))
    assert isinstance(said, str) and "which its confinement hides, is not on this worker's host as written" in said


@on_linux
def test_a_worker_leaves_out_a_hidden_path_by_its_device_and_inode_whatever_the_listing_spells(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
):
    """On a file system that folds case, a listing spells a hidden path `PRIVATE` where the kind
    wrote `private`: the walk knows it by its device and inode and leaves it out all the same; a
    hidden path the listing does not hold refuses the launch."""
    project = (tmp_path / "project").resolve()
    for rel in ("private/keys", "public/x"):
        (project / rel).parent.mkdir(parents=True, exist_ok=True)
        (project / rel).write_text(rel)
    listdir, file_id = os.listdir, confined._file_id
    folded = {"PRIVATE": "private"}
    monkeypatch.setattr(confined.os, "listdir", lambda d: ["PRIVATE" if n == "private" else n for n in listdir(d)])
    monkeypatch.setattr(confined, "_file_id", lambda p: file_id((*p[:-1], folded.get(p[-1], p[-1])) if p else p))
    real = confine.host_path(str(project))
    hidden = confined.hidden_files([(*real, "private")])
    assert not isinstance(hidden, str)
    shown = confined.assemble([real], [(*real, "private")], hidden)
    assert shown == ((*real, "public"),)
    monkeypatch.setattr(confined.os, "listdir", lambda d: [n for n in listdir(d) if n != "private"])
    missing = confined.assemble([real], [(*real, "private")], hidden)
    assert isinstance(missing, str) and "is not in the listing of the directory that holds it" in missing


@on_linux
def test_a_path_in_a_hidden_one_is_shown_only_as_a_hole_its_declaration_made_whatever_builds_it(tmp_path: Path):
    """The hole rule is the confinement's own: building one refuses `P/{unit}/public` beside a
    hidden `P/private` (the unit `private` would show `P/private/public`), a literal path in a
    hidden one, and a mount in one, through the engine's `KindConfig` and the config alike; and
    the worker shows nothing in a hidden path but a hole the fill made, one entry below it, even
    from a run that skipped the check."""
    from contraagent.config import KindConfig

    project = (tmp_path / "project").resolve()
    for rel in ("a/public/x", "private/public/keys", "private/other", "s/A/n", "s/B/n"):
        (project / rel).parent.mkdir(parents=True, exist_ok=True)
        (project / rel).write_text(rel)
    for read, hide, mount in (
        ((str(project), f"{project}/{{unit}}/public"), f"{project}/private", {}),
        ((str(project), f"{project}/s/B"), f"{project}/s", {}),
        ((str(project),), f"{project}/s", {"mine": f"{project}/s/{{unit}}"}),
    ):
        with pytest.raises(ValueError, match="hide hides"):
            Confinement(read=read, hide=(hide,), mount=mount)
        with pytest.raises(ValueError, match="hide hides"):
            KindConfig.build({}, {"confinement": {"read": list(read), "hide": [hide], "mount": mount}})
    filled = fill_confinement(
        Confinement(read=(str(project), f"{project}/s/{{unit}}"), hide=(f"{project}/s",)), unit="A", key="k", kind="f"
    )
    assert filled.read == (str(project),) and holes_of(filled) == (f"{project}/s/A",)
    assert "holes" not in {f.name for f in dataclasses.fields(Confinement) if f.init}  # no caller gives a hole
    worker = _hiding_worker(tmp_path, project)
    kind = confined.kind_paths(filled, worker)
    assert not isinstance(kind, str) and kind.holes == ((*confine.host_path(str(project)), "s", "A"),)
    unchecked = Confinement(read=(str(project),), hide=(f"{project}/private",))
    object.__setattr__(unchecked, "read", (str(project), f"{project}/private/public"))  # as a run that skipped the check sends it
    said = confined.kind_paths(unchecked, worker)
    assert isinstance(said, str) and "lies in a path it hides: only a hole of its declaration may" in said
    deep = holding(Confinement(read=(str(project),), hide=(f"{project}/private",)), [f"{project}/private/public/keys"])
    said = confined.kind_paths(deep, worker)  # as a frame that names a hole deeper than one entry
    assert isinstance(said, str) and "is not one entry below a path it hides" in said


@on_linux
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
    fix = agent_task("fix", instructions="Fix.", output=Attempted, changes=["src/**"], table={"max_turns": 3, "timeout_s": 60})
    pipeline, _ = _pipeline(tmp_path, outside_tmp, "--disable-userns")
    with pytest.raises(RoutingError, match=r"worker box does not confine: canary item 11 \(a new user namespace\) gave ok, not ENOSPC"):
        pipeline.run(lambda: [fix("a")])


def test_a_plan_s_canary_input_holds_every_kind_of_rule():
    given, _ = _plan()
    plan = confine.compile(confine.MECHANISMS, given.canary(("canary-tree",)))
    assert isinstance(plan, Plan)
    assert set(plan.probe(given.copy + ("l",), ("canary-tree", "p")).kinds()) == set(confine.RuleKind)
    assert CANARY_NAME in plan.names


# --- contraagent check --workers --------------------------------------------------------------

CHECK_FLOW = """\
from pydantic import BaseModel

from contraagent import agent_task


class Out(BaseModel):
    text: str


fix = agent_task("fix", instructions="Fix.", output=Out, changes=["src/**"], table={"max_turns": 3, "timeout_s": 60})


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
    canary = f"; canary {len(confine.PROBES)} of {len(confine.PROBES)}; "
    kept = "it keeps launches out of the workers' files under its own cache directory alone"
    assert line.startswith("✓ worker box confines: Linux ") and ", bubblewrap " in line and canary + kept in line, line
    assert line.endswith(f"; runs as {ME}"), line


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


fix = agent_task("fix", instructions="Fix.", output=Out, changes=["src/**"], table={"max_turns": 3, "timeout_s": 60})
serve = agent_task("serve", instructions="Serve.", output=Out, table={"max_turns": 3, "timeout_s": 60})


def flow():
    return [fix("a"), serve("a")]
"""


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


def _kind_input(root: Path, kind: confined.KindPaths, offer: Path) -> ConfineInput:
    """A launch's input that shows what `kind` shows, offered `offer`."""
    held = (*bwrap.host().system, *kind.shown)
    real = confine.host_path(str(offer.resolve()))
    return _confined_input(
        root, kind_read=kind.shown, hide=kind.hide, holes=kind.holes, listable=confined.listable(kind.shown, [real], held)
    )


@on_linux
def test_a_worker_refuses_a_shown_path_that_names_a_hidden_file_by_device_and_inode(tmp_path: Path):
    """A path the kind shows that is a hidden file under another name (a hard link) refuses the
    launch, and so does one below a directory whose device and inode are a hidden path's (a bind
    mount of it, or another case on a file system that folds case: here the worker's record of
    the hidden path names that directory)."""
    project = (tmp_path / "project").resolve()
    for rel in ("real/secret.txt", "real/pub/x", "other/y"):
        (project / rel).parent.mkdir(parents=True, exist_ok=True)
        (project / rel).write_text(rel)
    os.link(project / "real" / "secret.txt", project / "other" / "mirror.txt")
    worker = _hiding_worker(tmp_path, project)
    c = Confinement(read=(f"{project}/real", f"{project}/other/mirror.txt"), hide=(f"{project}/real/secret.txt",))
    said = confined.kind_paths(c, worker)
    assert isinstance(said, str) and "mirror.txt, which the launch is shown whole, is or lies in a path its confinement hides" in said
    other = confine.host_path(str(project / "other"))
    st = os.stat(project / "other")
    aliased = confined.Hidden({(st.st_dev, st.st_ino): (*other,)}, {})
    said = confined.apart_by_file([(*other, "y")], confined.Held({}), (), aliased)
    assert said is not None and "other/y, which the launch is shown whole, is or lies in" in said
    st = os.stat(project / "real")
    above = confined.Hidden({}, {(st.st_dev, st.st_ino): confine.host_path(str(project / "real"))})
    said = confined.apart_by_file([confine.host_path(str(project / "real"))], confined.Held({}), (), above)
    assert said is not None and "real, which the launch is shown whole, is or lies in a path its confinement hides, or holds one" in said


@needs_bwrap
def test_a_rename_after_the_walk_changes_nothing_a_launch_sees(tmp_path: Path, outside_tmp: Path):
    """The worker mounts each path its kind shows from the descriptor it opened as it identified
    it: swapping a shown hole with a hidden sibling after the walk shows the launch the hole it
    identified, not the hidden one."""
    project = (outside_tmp / "project").resolve()
    for rel in ("sessions/A/notes", "sessions/B/notes"):
        (project / rel).parent.mkdir(parents=True, exist_ok=True)
        (project / rel).write_text(rel)
    declared = Confinement(read=(str(project), f"{project}/sessions/{{unit}}"), hide=(f"{project}/sessions",))
    kind = confined.kind_paths(fill_confinement(declared, unit="A", key="k", kind="fix"), _hiding_worker(outside_tmp, project))
    assert not isinstance(kind, str), kind
    try:
        given = _kind_input(outside_tmp, kind, project)
        os.rename(project / "sessions" / "A", project / "sessions" / "A.old")
        os.rename(project / "sessions" / "B", project / "sessions" / "A")
        ran = _inside(given, [sys.executable, "-I", "-c", f"print(open('{project}/sessions/A/notes').read())"], held=kind.held)
    finally:
        kind.held.close()
    assert ran.stdout.strip() == "sessions/A/notes", ran.stderr


@needs_bwrap
def test_a_launch_beside_thousands_of_entries_starts_and_a_plan_past_the_limit_is_refused(outside_tmp: Path):
    """Each entry beside a hidden path is a mount, a Landlock rule and a descriptor: enter.py's
    spec goes on a descriptor, not the command line (whose arguments Linux caps at 128 KiB), so
    2000 of them start; a kind that shows more than `MOST_SHOWN` paths, past what bubblewrap's
    arguments hold, is refused before the launch, with the reason."""
    data = (outside_tmp / "data").resolve()
    (data / "private").mkdir(parents=True)
    for i in range(5000):
        (data / ("many" if i >= 2000 else "few") / f"f{i:06d}").parent.mkdir(exist_ok=True)
        (data / ("many" if i >= 2000 else "few") / f"f{i:06d}").write_text("x")
    (data / "few" / "private").mkdir()
    (data / "many" / "private").mkdir()
    c = Confinement(read=(f"{data}/few",), hide=(f"{data}/few/private",))
    kind = confined.kind_paths(c, _hiding_worker(outside_tmp, data))
    assert not isinstance(kind, str), kind
    try:
        ran = _inside(_kind_input(outside_tmp, kind, data), [sys.executable, "-I", "-c", "print('started')"], held=kind.held)
    finally:
        kind.held.close()
    assert ran.stdout.strip() == "started", ran.stderr[-500:]
    said = confined.kind_paths(Confinement(read=(f"{data}/many",), hide=(f"{data}/many/private",)), _hiding_worker(outside_tmp, data))
    assert isinstance(said, str) and f"more than the {confined.MOST_SHOWN} a launch may be shown" in said


@needs_bwrap
def test_a_refusal_that_names_a_path_that_is_not_utf8_reaches_the_run(tmp_path: Path, outside_tmp: Path):
    """A worker refuses a launch shown a socket, by its path; a name that is not UTF-8 is written
    with `\\xNN` in the refusal, and the run gets it, not a cut connection."""
    data = (outside_tmp / "data").resolve()
    data.mkdir()
    s = socket.socket(socket.AF_UNIX)
    s.bind(os.fsencode(str(data)) + b"/\xff.sock")
    try:
        pipeline, _ = _pipeline(tmp_path, outside_tmp, confinement={"read": [str(data)]}, offer=[str(data)])
        fix = agent_task("fix", instructions="Fix.", output=Attempted, table={"max_turns": 3, "timeout_s": 60, "max_corrections": 0})

        async def flow():
            await fix("a")

        pipeline.run(flow)
    finally:
        s.close()
    rows = [json.loads(line) for line in next((tmp_path / "runs").glob("*/launches.jsonl")).read_text().splitlines()]
    assert rows and all("\\xff.sock is a socket under" in r["stderr_tail"] for r in rows), [r.get("stderr_tail") for r in rows]


@needs_bwrap
def test_check_workers_names_the_bubblewrap_a_worker_needs_when_its_own_is_too_old(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    """A worker whose bubblewrap cannot mount from a descriptor (older than 0.9) runs no canary,
    does not confine, and `check --workers` says which version is needed and which it has."""
    from contraagent._internal.remote import refusals, serve

    assert bwrap.too_old("0.9.0") == bwrap.too_old("0.12.0") == bwrap.too_old("") == bwrap.too_old("git") == ""
    facts = serve.host_facts

    def old(executable: str | None, note: str = "") -> confine.HostFacts:
        return dataclasses.replace(facts(executable, note), bwrap_version="0.8.0")

    monkeypatch.setattr(serve, "host_facts", old)
    hello = serve.measured(tmp_path, tmp_path / "records")
    assert not hello.confines() and hello.canary == ()
    line = refusals.worker_line("box", hello)
    assert line.startswith("worker box does not confine: its canary gave no outcome (bubblewrap 0.9 or later is needed"), line
    assert "this host has bubblewrap 0.8.0" in line
    monkeypatch.setattr(serve, "host_facts", facts)
    monkeypatch.setattr(confined, "mount_root", lambda path: None)  # a kernel before 5.8 does not tell a mount's root
    line = refusals.worker_line("box", serve.measured(tmp_path, tmp_path / "records"))
    assert line.startswith("worker box does not confine: its canary gave no outcome (a kernel and a C library that tell"), line


@pytest.mark.skipif(not sys.platform.startswith("linux"), reason="a worker confines on Linux alone")
def test_a_worker_closes_the_descriptors_it_holds_whatever_ends_a_launch(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    """The descriptors a worker holds of what a kind shows are closed when it refuses the launch
    after holding them, when making its plan raises, and when the launch it made does not run
    (`Confined.close`, which a refused launch's end calls): after many such launches the worker
    holds no more descriptors than before."""
    project = (tmp_path / "project").resolve()
    (project / "private").mkdir(parents=True)
    for i in range(40):
        (project / f"e{i}").write_text("x")
    worker = _hiding_worker(tmp_path, project)
    place = tmp_path / "w" / "copy"
    (place / "cwd").mkdir(parents=True)
    launch = Launch(prompt="p", cwd=place / "cwd", confinement=Confinement(read=(str(project),), hide=(f"{project}/private",)))

    def attempt() -> confined.Confined | str:
        return confined.confine(worker, "stub", launch, Needs(), place, tmp_path / "w" / "s", tmp_path / "w" / "e", tmp_path / "log", {})

    def count() -> int:
        return len(os.listdir("/proc/self/fd"))

    before = count()
    for _ in range(5):
        made = attempt()  # this test's hello measured no mechanism: refused once its kind's paths are held
        assert isinstance(made, str), made
    assert count() == before

    def raises(*args: object) -> confined.Confined:
        raise OSError("a disk that failed")

    with monkeypatch.context() as m:
        m.setattr(confined, "_confine_kind", raises)
        for _ in range(5):
            with pytest.raises(OSError):
                attempt()
    assert count() == before
    kind = confined.kind_paths(launch.confinement, worker)  # ty: ignore[invalid-argument-type]
    assert not isinstance(kind, str) and len(kind.held.fds) == 40 and count() == before + 40
    jail = confined.Confined(
        confine.Plan((), (), (), (), (), (), (), ()),
        _confined_input(tmp_path),
        confined.Egress(tmp_path / "e.sock", (), ()),  # ty: ignore[unresolved-attribute]
        "bwrap",
        bwrap.Host((), ()),
        place,
        {},
        tmp_path / "log",
        launch.confinement,
        held=kind.held,  # ty: ignore[invalid-argument-type]
    )
    jail.close()
    jail.close()
    assert count() == before


@on_linux
def test_a_walked_directory_shows_no_file_with_another_name(tmp_path: Path):
    """In a directory the worker shows entry by entry, a regular file with another name (a hard
    link beside a hidden directory to a file in it) is not shown, as a symbolic link is not; a file
    with one name is."""
    project = (tmp_path / "project").resolve()
    (project / "secret").mkdir(parents=True)
    (project / "secret" / "keys").write_text("keys")
    (project / "plain.txt").write_text("plain")
    os.link(project / "secret" / "keys", project / "pub.txt")
    kind = confined.kind_paths(Confinement(read=(str(project),), hide=(f"{project}/secret",)), _hiding_worker(tmp_path, project))
    assert not isinstance(kind, str), kind
    kind.held.close()
    assert sorted(p[-1] for p in kind.shown) == ["plain.txt"]


_SHOWN_IN_NAMESPACE = """
import dataclasses, sys
from pathlib import Path
from contraagent._internal.backends.launch import Confinement
from contraagent._internal.remote import bwrap, confined
from contraagent._internal.remote.confine import Bwrap, Hello
root, project = Path(sys.argv[1]), Path(sys.argv[2])
worker = confined.Worker(root / "w", root / "w" / "records", Hello("linux", Bwrap.FOUND), bwrap.Host((), ()), "bwrap")
worker = dataclasses.replace(worker, offer=(str(project),))
kind = confined.kind_paths(Confinement(read=(str(project),), hide=(f"{project}/secret",)), worker)
print("refused" if isinstance(kind, str) else " ".join(sorted(p[-1] for p in kind.shown)))
"""


@pytest.mark.skipif(not sys.platform.startswith("linux") or shutil.which("unshare") is None, reason="needs Linux and unshare")
def test_a_walked_directory_shows_no_mount_root_a_bind_mount_of_a_hidden_path_s_file_among_them(tmp_path: Path):
    """In a directory the worker shows entry by entry, an entry that is the root of a mount is not
    shown: a bind mount of a file in the hidden directory (one name, so not a hard link) and one of
    a directory in it. `mount_root` tells a mount's root on this host."""
    assert confined.mount_root(()) is True and confined.mount_root(confine.host_path(str(tmp_path))) is False
    assert confined.mount_roots_told() == ""
    project = (tmp_path / "project").resolve()
    (project / "secret" / "sub").mkdir(parents=True)
    (project / "secret" / "keys").write_text("keys")
    (project / "pub.txt").write_text("pub")
    (project / "pubdir").mkdir()
    (project / "plain.txt").write_text("plain")
    mounts = f"mount --bind {project}/secret/keys {project}/pub.txt && mount --bind {project}/secret/sub {project}/pubdir"
    script = tmp_path / "shown.py"
    script.write_text(_SHOWN_IN_NAMESPACE)
    inner = f"{sys.executable} {script} {tmp_path} {project}"
    ran = subprocess.run(["unshare", "-Urm", "sh", "-c", f"{mounts} && {inner}"], capture_output=True, text=True, timeout=120)
    if "unshare failed" in ran.stderr or "Operation not permitted" in ran.stderr:
        pytest.skip(f"this host makes no user namespace: {ran.stderr.strip()[-200:]}")
    assert ran.stdout.split() == ["plain.txt"], (ran.stdout, ran.stderr[-500:])


@pytest.mark.skipif(not sys.platform.startswith("linux"), reason="a worker confines on Linux alone")
def test_a_rename_around_the_hold_is_judged_by_the_descriptors_the_walk_opened(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    """A writer of the host that puts a hidden directory where a directory above a shown root is,
    just before the worker holds what it shows, and puts it back just after: the worker opens each
    path entry by entry and judges the identity each step's descriptor gives, so it refuses."""
    project = (tmp_path / "project").resolve()
    (project / "r1" / "H" / "b").mkdir(parents=True)
    (project / "r1" / "H" / "b" / "keys").write_text("hidden keys")
    (project / "r1" / "pub").mkdir()
    (project / "r2" / "b").mkdir(parents=True)
    (project / "r2" / "b" / "keys").write_text("public")
    hold = confined.hold

    def racing(paths: list[confine.HostPath]) -> confined.Held | str:
        os.rename(project / "r2", project / "r2.away")
        os.rename(project / "r1" / "H", project / "r2")
        try:
            return hold(paths)
        finally:
            os.rename(project / "r2", project / "r1" / "H")
            os.rename(project / "r2.away", project / "r2")

    monkeypatch.setattr(confined, "hold", racing)
    c = Confinement(read=(f"{project}/r1", f"{project}/r2/b"), hide=(f"{project}/r1/H",))
    said = confined.kind_paths(c, _hiding_worker(tmp_path, project))
    assert isinstance(said, str) and "r2/b, which the launch is shown whole, is or lies in a path its confinement hides" in said


@pytest.mark.skipif(not sys.platform.startswith("linux"), reason="a worker confines on Linux alone")
def test_a_kind_s_paths_that_would_not_fit_beside_the_descriptors_open_are_refused(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    """`hold` counts the descriptors the worker holds already (its other launches'): a kind whose
    paths would not fit beside them is refused with the reason, before any is opened."""
    import resource

    project = (tmp_path / "project").resolve()
    (project / "private").mkdir(parents=True)
    (project / "e").write_text("x")
    _, hard = resource.getrlimit(resource.RLIMIT_NOFILE)
    monkeypatch.setattr(confined, "_open_descriptors", lambda: hard)
    said = confined.kind_paths(Confinement(read=(str(project),), hide=(f"{project}/private",)), _hiding_worker(tmp_path, project))
    assert isinstance(said, str) and "descriptors this worker holds now" in said


@pytest.mark.skipif(not sys.platform.startswith("linux"), reason="a worker confines on Linux alone")
def test_a_shown_entry_replaced_by_a_link_before_the_hold_is_refused(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    """A writer of the host that swaps a shown entry for a symbolic link to a hidden directory
    between the walk and `hold`: the descriptor of the last step would be the link's, which
    bubblewrap's `--ro-bind-fd` follows. Every held descriptor is of a regular file or a directory,
    so the worker refuses the launch."""
    project = (tmp_path / "project").resolve()
    for rel in ("sessions/A/notes", "sessions/B/notes"):
        (project / rel).parent.mkdir(parents=True, exist_ok=True)
        (project / rel).write_text(rel)
    hold = confined.hold

    def racing(paths: list[confine.HostPath]) -> confined.Held | str:
        os.rename(project / "sessions" / "A", project / "sessions" / "A.old")
        (project / "sessions" / "A").symlink_to(project / "sessions" / "B")
        return hold(paths)

    monkeypatch.setattr(confined, "hold", racing)
    said = confined.kind_paths(Confinement(read=(str(project),), hide=(f"{project}/sessions/B",)), _hiding_worker(tmp_path, project))
    assert isinstance(said, str) and "sessions/A, which its confinement shows, cannot be opened" in said
    assert "not a regular file or a directory" in said
