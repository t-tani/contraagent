"""Two workers on one host, each as a Unix user of its own, end to end (`uv run pytest -m e2e -k two_workers`):
the setup of `contraagent docs workers` (Kinds that cannot be confined, beside kinds that can) and
`examples/workers`.

The container stands for the host, Debian 13, whose bubblewrap is 0.9 or later as a worker that
confines needs (`tests/test_confined_e2e.py`). It holds three users: `pipeline`, who runs the pipeline and
owns the flow's seed (a file of mode 0600) and the run's files (the run runs under `umask 077`);
`ca-confined`, as whom the worker of the confined kinds runs; and `ca-open`, as whom the worker of
the kinds that cannot be confined runs, unconfined. `pipeline` starts each worker as its user in
one of the two forms the topic weighs: `sudo -n -u <user> -H --`, which a sudoers rule allows with
no password, or `ssh -a -x <user>@localhost`, by a key of `pipeline` that each user accepts. The
run is started with a terminal (`docker exec -t`), as a person starts one.

`tests/remote/two_workers.py` runs inside the container as `pipeline`: `contraagent check --workers`
on the example's flow, then a run whose launches try to read the seed, a file of the run, the
config and a file every user may read, and look for a variable of the run's environment in their
worker's. The config and the runs directory are outside the working directory, as the topic
says: a copy of the working directory goes to each worker, and a path under it is written as its
place in the copy. For each form the test shows that the form carries the connection, that `check
--workers` names two different users on the run's own host and warns of neither, that the
unconfined worker's launch cannot read the seed nor the run's files (EACCES) while it can read
the file every user may read, that the confined launch sees none of them (ENOENT), and that
neither worker holds the run's variable."""

from __future__ import annotations

import json
import shutil
import subprocess
import time
import uuid
from collections.abc import Generator
from pathlib import Path

import pytest

from hub_services import linux_containers

pytestmark = [pytest.mark.e2e, pytest.mark.xdist_group("two-workers-e2e")]

REPO = Path(__file__).resolve().parent.parent
REMOTE = Path(__file__).resolve().parent / "remote"
INSIDE = "/opt/contraagent-tests/remote"
#: What bubblewrap needs of docker to confine in a container (`tests/test_confined_e2e.py`).
DOCKER_ARGS = (
    "--security-opt",
    "seccomp=unconfined",
    "--security-opt",
    "apparmor=unconfined",
    "--security-opt",
    "systempaths=unconfined",
)
HOSTNAME = "two-workers"

DOCKERFILE = f"""\
FROM python:3.12.12-slim-trixie
RUN apt-get update && apt-get install -y --no-install-recommends bubblewrap openssh-server openssh-client sudo \\
    && rm -rf /var/lib/apt/lists/* && mkdir -p /run/sshd
RUN for u in pipeline ca-confined ca-open; do useradd --create-home --shell /bin/sh --password '*' $u; done \\
    && chmod 755 /home/pipeline && chmod 700 /home/ca-confined /home/ca-open
COPY *.whl /tmp/
RUN pip install --no-cache-dir /tmp/*.whl && rm /tmp/*.whl
COPY remote {INSIDE}
RUN echo 'pipeline ALL=(ca-confined,ca-open) NOPASSWD: /usr/local/bin/python {INSIDE}/confined_worker.py' \\
        > /etc/sudoers.d/contraagent-workers && chmod 440 /etc/sudoers.d/contraagent-workers
RUN su pipeline -c "mkdir -m 700 /home/pipeline/.ssh && ssh-keygen -q -t ed25519 -N '' -f /home/pipeline/.ssh/id_ed25519" \\
    && for u in ca-confined ca-open; do mkdir -m 700 /home/$u/.ssh \\
        && cp /home/pipeline/.ssh/id_ed25519.pub /home/$u/.ssh/authorized_keys \\
        && chmod 600 /home/$u/.ssh/authorized_keys && chown -R $u:$u /home/$u/.ssh; done
"""


def _docker(*args: str, timeout: float = 120) -> subprocess.CompletedProcess[str]:
    return subprocess.run(["docker", *args], capture_output=True, text=True, timeout=timeout)


@pytest.fixture(scope="module")
def host(tmp_path_factory: pytest.TempPathFactory) -> Generator[str]:
    """The container that stands for the host, with sshd running; removed with its image after the module."""
    if why := linux_containers():
        pytest.skip(why)
    if shutil.which("uv") is None:
        pytest.skip("uv is not available to build the wheel")
    context = tmp_path_factory.mktemp("two-workers-image")
    built = subprocess.run(["uv", "build", "--wheel", "--out-dir", str(context), str(REPO)], capture_output=True, text=True, timeout=300)
    assert built.returncode == 0, built.stderr
    (context / "remote").mkdir()
    for name in ("confined_worker.py", "attempts.py", "two_workers.py"):
        shutil.copy(REMOTE / name, context / "remote" / name)
    (context / "Dockerfile").write_text(DOCKERFILE)
    tag = f"contraagent-two-workers:e2e-{uuid.uuid4().hex[:8]}"
    done = _docker("build", "--tag", tag, str(context), timeout=900)
    assert done.returncode == 0, done.stderr[-2000:]
    name = f"contraagent-two-workers-{uuid.uuid4().hex[:8]}"
    try:
        started = _docker("run", "-d", "--name", name, "--hostname", HOSTNAME, *DOCKER_ARGS, tag, "/usr/sbin/sshd", "-D", "-e")
        assert started.returncode == 0, started.stderr
        probe = ["exec", "--user", "pipeline", name, "ssh", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=no"]
        probe += ["-o", "UserKnownHostsFile=/dev/null", "-o", "LogLevel=ERROR", "ca-open@localhost", "true"]
        deadline = time.monotonic() + 30
        while _docker(*probe).returncode != 0:
            assert time.monotonic() < deadline, _docker("logs", name).stderr[-2000:]
            time.sleep(0.5)
        yield name
    finally:
        _docker("rm", "--force", name)
        _docker("image", "rm", "--force", tag)


def _run(host: str, form: str) -> dict:
    """`two_workers.py` with `form`, as `pipeline`, under `umask 077`, with a terminal: what it found."""
    out = f"/tmp/two-{form}.json"
    script = f"umask 077 && exec python {INSIDE}/two_workers.py {form} {out}"
    done = _docker("exec", "-t", "--user", "pipeline", "--workdir", "/home/pipeline", host, "sh", "-c", script, timeout=900)
    assert done.returncode == 0, (done.stdout + done.stderr)[-3000:]
    shown = _docker("exec", host, "cat", out)
    assert shown.returncode == 0, shown.stderr
    return json.loads(shown.stdout)


@pytest.mark.parametrize("form", ["sudo", "ssh"])
def test_two_workers_as_two_users_keep_the_seed_and_the_run_s_files_from_the_unconfined_one(host: str, form: str):
    found = _run(host, form)
    check = found["check"].splitlines()
    assert found["check_code"] == 0, found["check"]
    users = {}
    for line in check:
        for worker in ("confined", "open"):
            if line.startswith(f"✓ worker {worker} "):
                users[worker] = line.partition("runs as ")[2].partition(" on ")[0]
                assert line.partition(" on ")[2].startswith(HOSTNAME), line  # both on the run's own host
    assert users["confined"].startswith("ca-confined (uid ") and users["open"].startswith("ca-open (uid "), check
    assert users["confined"] != users["open"] and found["user"] == "pipeline"
    assert not [line for line in check if "as this run's own user" in line], check  # neither runs as the run's own user
    assert found["ok"], found["launches"]
    seed, run_file, config, public = found["reads"]
    opened, confined = found["outputs"]["exercise"], found["outputs"]["review"]
    assert opened["reads"] == {seed: "EACCES", run_file: "EACCES", config: "EACCES", public: "ok"}, opened
    assert confined["reads"] == {seed: "ENOENT", run_file: "ENOENT", config: "ENOENT", public: "ENOENT"}, confined
    assert opened["run_variable"] == "unset" and confined["run_variable"] == "unset"  # the run's environment stays its own
    hellos = {h["worker"]: h for h in found["hellos"]}
    assert (hellos["confined"]["user"], hellos["open"]["user"]) == ("ca-confined", "ca-open")
    assert hellos["confined"]["hostname"] == hellos["open"]["hostname"] == found["hostname"] == HOSTNAME
    assert hellos["confined"]["confines"] and found["wide"] == []  # under umask 077 no file of the run is another user's to read
