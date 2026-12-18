"""Confined launches on a worker in a container and on a worker reached over ssh, end to end
(`uv run pytest -m e2e -k confined`).

The image (`DOCKERFILE`) is Debian 13 with bubblewrap 0.9 or later (the worker mounts what a kind
shows from descriptors, `--ro-bind-fd`), sshd and a wheel of this checkout, with the
tests' worker (`tests/remote/confined_worker.py`, whose coding agent runs `attempts.py`), a user
without privileges (`USER`) that every worker runs as, in the container (`docker run --user`) and
over ssh, a file in that user's home that the worker can read and no launch may see, and a
directory the worker offers (`OFFERED`), which the worker's user may write, of which the kind
shows one directory and mounts another under its copy. Debian 13's bubblewrap is 0.10 or later, which closes a descriptor once it
mounted from it, and a mount's path is mounted twice: at its own path and under the copy. A
worker that runs as root does not confine. bubblewrap runs in a container only when the
container's seccomp profile, its AppArmor profile and its masked paths of `/proc` are lifted
(`DOCKER_ARGS`, the smallest set found: with any one of them left out, bubblewrap does not
start); `docs/workers.md` and `examples/reference/pipeline.toml` give the same arguments. The
container and the ssh worker each pass the canary, and a confined kind's launch and its child
reach only what its confinement shows. A container under docker's default seccomp profile,
which refuses a new user namespace to a process without privileges, stands for a host where
user namespaces are restricted: its canary does not start, and the run's start refuses the
kind with the reason."""

from __future__ import annotations

import json
import shutil
import socket
import subprocess
import time
import uuid
from collections.abc import Generator
from pathlib import Path

import pytest
from pydantic import BaseModel

from contraagent import Pipeline, RoutingError, agent_task
from contraagent._internal.remote.confine import PROBES
from contraagent._internal.testing.stub import StubAgent
from contraagent.config import PipelineConfig
from hub_services import linux_containers

pytestmark = [pytest.mark.e2e, pytest.mark.xdist_group("confined-e2e")]

REPO = Path(__file__).resolve().parent.parent
REMOTE = Path(__file__).resolve().parent / "remote"
#: The `docker run` arguments under which bubblewrap, and so the canary, runs in a container.
DOCKER_ARGS = (
    "--security-opt",
    "seccomp=unconfined",
    "--security-opt",
    "apparmor=unconfined",
    "--security-opt",
    "systempaths=unconfined",
)
#: Where the image holds the tests' worker, the user the worker runs as, and the file of that
#: user that no launch may see.
INSIDE = "/opt/contraagent-tests/remote"
USER = "worker"
HIDDEN = f"/home/{USER}/host-secret.txt"
OFFERED = "/srv/offered"

DOCKERFILE = f"""\
FROM python:3.12.12-slim-trixie
RUN apt-get update && apt-get install -y --no-install-recommends bubblewrap openssh-server \\
    && rm -rf /var/lib/apt/lists/* && mkdir -p /run/sshd
RUN useradd --create-home --shell /bin/sh --password '*' {USER}
COPY *.whl /tmp/
RUN pip install --no-cache-dir /tmp/*.whl && rm /tmp/*.whl
COPY remote {INSIDE}
USER {USER}
RUN echo host > {HIDDEN} && mkdir -m 700 /home/{USER}/.ssh
USER root
RUN mkdir -p {OFFERED}/lib {OFFERED}/set {OFFERED}/other && echo m > {OFFERED}/lib/m.txt \\
    && echo s > {OFFERED}/set/s.txt && echo o > {OFFERED}/other/o.txt && chown -R {USER}:{USER} {OFFERED}
"""


class Attempted(BaseModel):
    own: dict[str, str]
    child: dict[str, str]


#: What a launch and its child get of each attempt on a worker whose confinement holds.
EXPECTED = {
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
    "read_mounted": "ok",
    "write_mounted": "EROFS",
    "read_kind": "ok",
    "write_kind": "EROFS",
    "read_offered": "ENOENT",
}

#: Where `attempts.py` tries the paths of the worker's host that the kind mounts, shows, and leaves out.
SHOWN = {"ATTEMPT_MOUNTED": "vendor/lib/m.txt", "ATTEMPT_KIND_READ": f"{OFFERED}/set/s.txt", "ATTEMPT_OFFERED": f"{OFFERED}/other/o.txt"}


def _docker(*args: str, timeout: float = 120) -> subprocess.CompletedProcess[str]:
    return subprocess.run(["docker", *args], capture_output=True, text=True, timeout=timeout)


@pytest.fixture(scope="module")
def image(tmp_path_factory: pytest.TempPathFactory) -> Generator[str]:
    """The worker image, built from a wheel of this checkout, removed after the module."""
    if why := linux_containers():
        pytest.skip(why)
    if shutil.which("uv") is None:
        pytest.skip("uv is not available to build the wheel")
    context = tmp_path_factory.mktemp("worker-image")
    built = subprocess.run(["uv", "build", "--wheel", "--out-dir", str(context), str(REPO)], capture_output=True, text=True, timeout=300)
    assert built.returncode == 0, built.stderr
    (context / "remote").mkdir()
    for name in ("confined_worker.py", "attempts.py"):
        shutil.copy(REMOTE / name, context / "remote" / name)
    (context / "Dockerfile").write_text(DOCKERFILE)
    tag = f"contraagent-confined-worker:e2e-{uuid.uuid4().hex[:8]}"
    done = _docker("build", "--tag", tag, str(context), timeout=900)
    assert done.returncode == 0, done.stderr[-2000:]
    yield tag
    _docker("image", "rm", "--force", tag)


def _pipeline(tmp_path: Path, command: list[str]) -> Pipeline:
    project = tmp_path / "project"
    for rel, text in {"docs/a.md": "doc", "src/main.py": "main", "src/keep.txt": "keep", "secret.txt": "secret"}.items():
        (project / rel).parent.mkdir(parents=True, exist_ok=True)
        (project / rel).write_text(text)
    config = PipelineConfig(
        {
            "workers": {"box": {"command": command, "timeout_grace_s": 10, "kill_grace_s": 11, "start_timeout_s": 120, "offer": [OFFERED]}},
            "credentials": {"key": {"type": "api_key", "provider": "anthropic", "key": "env:NO_SUCH_KEY"}},
            "tasks": {
                "fix": {
                    "agent": "stub",
                    "worker": "box",
                    "credential": "key",
                    "confinement": {
                        "read": ["docs/**", "src/keep.txt", f"{OFFERED}/set"],
                        "write": ["src"],
                        "mount": {"vendor/lib": f"{OFFERED}/lib"},
                    },
                }
            },
        }
    )
    backends = StubAgent().backends()
    return Pipeline(
        config,
        runs_dir=tmp_path / "runs",
        backends=backends,
        cwd=project,
        env={"ATTEMPT_HIDDEN": HIDDEN, **SHOWN},
        progress=lambda line: None,
    )


def _confined_launch(tmp_path: Path, command: list[str]) -> None:
    """A confined kind's launch on the worker `command` starts: each attempt as the confinement
    says, its changes back, its record held, and the worker's hello recorded as confining."""
    pipeline = _pipeline(tmp_path, command)
    fix = agent_task(
        "fix", instructions="Fix.", output=Attempted, changes=["src/**"], table={"max_turns": 3, "timeout_s": 120, "max_corrections": 0}
    )
    got: list[Attempted] = []

    async def flow():
        got.append(await fix("a"))

    report = pipeline.run(flow)
    rows = [json.loads(line) for log in (tmp_path / "runs").glob("*/launches.jsonl") for line in log.read_text().splitlines()]
    assert report.ok, [r.get("stderr_tail") for r in rows]
    assert got[0].own == EXPECTED and got[0].child == EXPECTED
    project = tmp_path / "project"
    assert (project / "src" / "main.py").read_text() == "mainxx" and (project / "src" / "keep.txt").read_text() == "keep"
    assert rows[-1]["confinement"]["held"] and rows[-1]["confinement"]["refused"] == 2
    hello = json.loads(next((tmp_path / "runs").glob("*/workers.jsonl")).read_text().splitlines()[0])
    assert hello["confines"] and all(item["passed"] for item in hello["canary"]) and len(hello["canary"]) == len(PROBES)


def test_a_worker_in_a_container_confines_a_launch(tmp_path: Path, image: str):
    name = f"contraagent-confined-{uuid.uuid4().hex[:8]}"
    command = ["docker", "run", "-i", "--rm", "--name", name, "--user", USER, *DOCKER_ARGS, image, "python", f"{INSIDE}/confined_worker.py"]
    try:
        _confined_launch(tmp_path, command)
    finally:
        _docker("rm", "--force", name)


def _free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


@pytest.fixture
def sshd(tmp_path: Path, image: str) -> Generator[list[str]]:
    """An sshd container of the image, and the `ssh` command that reaches it as `USER` by a key."""
    if shutil.which("ssh") is None or shutil.which("ssh-keygen") is None:
        pytest.skip("ssh is not installed")
    key = tmp_path / "id_ed25519"
    subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", str(key)], check=True)
    name = f"contraagent-sshd-{uuid.uuid4().hex[:8]}"
    port = _free_port()
    started = _docker("run", "-d", "--name", name, *DOCKER_ARGS, "-p", f"127.0.0.1:{port}:22", image, "/usr/sbin/sshd", "-D", "-e")
    assert started.returncode == 0, started.stderr
    try:
        keys = f"/home/{USER}/.ssh/authorized_keys"
        copied = _docker("cp", f"{key}.pub", f"{name}:{keys}")
        assert copied.returncode == 0, copied.stderr
        _docker("exec", name, "chown", f"{USER}:{USER}", keys)
        ssh = ["ssh", "-i", str(key), "-p", str(port), "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=no"]
        ssh += ["-o", "UserKnownHostsFile=/dev/null", "-o", "LogLevel=ERROR", f"{USER}@127.0.0.1"]
        deadline = time.monotonic() + 30
        while subprocess.run([*ssh, "true"], capture_output=True, timeout=30).returncode != 0:
            assert time.monotonic() < deadline, _docker("logs", name).stderr[-2000:]
            time.sleep(0.5)
        yield ssh
    finally:
        _docker("rm", "--force", name)


def test_a_worker_over_ssh_confines_a_launch(tmp_path: Path, sshd: list[str]):
    _confined_launch(tmp_path, [*sshd, f"python {INSIDE}/confined_worker.py"])


def test_a_host_that_refuses_user_namespaces_fails_the_canary_and_the_start_refuses_the_kind(tmp_path: Path, image: str):
    """Docker's default seccomp profile refuses `unshare` and `clone` of a new user namespace."""
    name = f"contraagent-confined-{uuid.uuid4().hex[:8]}"
    lifted = ("--security-opt", "apparmor=unconfined", "--security-opt", "systempaths=unconfined")
    command = ["docker", "run", "-i", "--rm", "--name", name, "--user", USER, *lifted, image, "python", f"{INSIDE}/confined_worker.py"]
    fix = agent_task("fix", instructions="Fix.", output=Attempted, changes=["src/**"], table={"max_turns": 3, "timeout_s": 120})
    try:
        with pytest.raises(RoutingError, match=r"worker box does not confine: its canary gave no outcome \(.*namespace") as raised:
            _pipeline(tmp_path, command).run(lambda: [fix("a")])
    finally:
        _docker("rm", "--force", name)
    hello = json.loads(next((tmp_path / "runs").glob("*/workers.jsonl")).read_text().splitlines()[0])
    assert not hello["confines"] and hello["why"] in str(raised.value) and hello["note"]
