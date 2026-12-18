"""The run of `tests/test_two_workers_e2e.py`, inside its container as the user `pipeline`, under
`umask 077`: the setup of two workers of `examples/workers`.

    python two_workers.py <form> <out.json>

The worker `confined` runs as the user `ca-confined` and confines the kind `review`; the worker
`open` runs as the user `ca-open` and runs the kind `exercise` with no confinement. The run
starts each worker as its user by `<form>`: `sudo` (`sudo -n -u <user> -H -- ...`) or `ssh`
(`ssh -a -x <user>@localhost ...`), the two forms `contraagent docs workers` weighs. Each
worker runs the tests' coding agent (`confined_worker.py`), which tries to read the seed of the
example (`examples/workers/flow.py`, a file of `pipeline` of mode 0600), a file of the run, the
config (both outside the working directory, as the topic says), and a file every user may
read, and looks for a variable of the run's own environment in its worker's (`attempts.py`,
`ATTEMPT_READS`).

It runs `contraagent check --workers` on the example's flow, then a flow of the example's shape:
`hold_out`, the example's Python task, reads the seed in the run's own process, and `review` and
`exercise` take a unit it did not hold out. It writes what it found to `<out.json>`."""

from __future__ import annotations

import asyncio
import contextlib
import io
import json
import os
import platform
import pwd
import sys
from pathlib import Path

from pydantic import BaseModel

from contraagent import Pipeline, agent_task
from contraagent._internal.cli import main
from contraagent.docs.examples.workers import flow as example
from contraagent.testing import StubAgent

FORM, OUT = sys.argv[1], Path(sys.argv[2])
HOME = Path.home()
PYTHON = "/usr/local/bin/python"
WORKER = "/opt/contraagent-tests/remote/confined_worker.py"
SSH = ["ssh", "-a", "-x", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null"]
#: A variable of the run's own environment that neither worker may hold.
RUN_VARIABLE = "SAMPLING_TOKEN"
UNITS = ["alpha", "beta", "gamma"]


def command(user: str) -> list[str]:
    """The command that starts the worker as `user`, by `FORM`."""
    if FORM == "sudo":
        return ["sudo", "-n", "-u", user, "-H", "--", PYTHON, WORKER]
    return [*SSH, "-o", "LogLevel=ERROR", f"{user}@localhost", f"{PYTHON} {WORKER}"]


class Reads(BaseModel):
    reads: dict[str, str]
    run_variable: str


review = agent_task("review", instructions="Review.", output=Reads, table={"max_turns": 3, "timeout_s": 120, "max_corrections": 0})
exercise = agent_task("exercise", instructions="Exercise.", output=Reads, table={"max_turns": 3, "timeout_s": 120, "max_corrections": 0})


async def flow(units: list[str]) -> dict[str, Reads]:
    hidden = set(await example.hold_out("sample", units, 1))
    unit = next(u for u in units if u not in hidden)
    done = await asyncio.gather(review(unit), exercise(unit))
    return {"review": done[0], "exercise": done[1]}


def toml(value: object) -> str:
    return json.dumps(value)


def main_() -> None:
    os.environ[RUN_VARIABLE] = "the run's own"
    project = HOME / "project"
    (project / "src").mkdir(parents=True, exist_ok=True)
    (project / "src" / "unit.py").write_text("print('unit')\n")
    example.SEED.parent.mkdir(parents=True, exist_ok=True)
    example.SEED.write_text("7")
    example.SEED.chmod(0o600)
    public = HOME / "public.txt"
    public.write_text("every user may read this")
    public.chmod(0o644)
    # The config and the runs directory are outside the working directory, which goes to each
    # worker's copy (a path under it is written as its place in the copy).
    config = HOME / "pipeline.toml"
    run_id = f"two-{FORM}"
    config.write_text(
        f"[workers.confined]\ncommand = {toml(command('ca-confined'))}\nstart_timeout_s = 120\n\n"
        f"[workers.open]\ncommand = {toml(command('ca-open'))}\nstart_timeout_s = 120\n\n"
        '[credentials.key]\ntype = "api_key"\nprovider = "anthropic"\nkey = "env:NO_SUCH_KEY"\n\n'
        '[tasks.review]\nagent = "stub"\nworker = "confined"\ncredential = "key"\nconfinement = { read = ["src/**"] }\n\n'
        '[tasks.exercise]\nagent = "stub"\nworker = "open"\n'
    )
    os.chdir(project)
    said = io.StringIO()
    with contextlib.redirect_stdout(said):
        argv = ["check", f"{example.__file__}:check_all", "--config", str(config), "--stub", "--workers"]
        checked = main([*argv, "--kwargs", json.dumps({"units": UNITS})])
    reads = [str(example.SEED), str(HOME / "runs" / run_id / "run.json"), str(config), str(public)]
    pipeline = Pipeline(
        config,
        runs_dir=HOME / "runs",
        backends=StubAgent().backends(),
        cwd=project,
        env={"ATTEMPT_READS": os.pathsep.join(reads), "ATTEMPT_RUN_VARIABLE": RUN_VARIABLE},
        progress=lambda line: None,
    )
    report = pipeline.run(flow, UNITS, run_id=run_id)
    run_dir = Path(report.run_dir)
    found = {
        "check": said.getvalue(),
        "check_code": checked,
        "ok": report.ok,
        "outputs": {kind: value.model_dump() for kind, value in (report.value or {}).items()},
        "reads": reads,
        "hellos": [json.loads(line) for line in (run_dir / "workers.jsonl").read_text().splitlines()],
        "launches": [json.loads(line).get("stderr_tail") for line in (run_dir / "launches.jsonl").read_text().splitlines()],
        "user": pwd.getpwuid(os.geteuid()).pw_name,
        "uid": os.geteuid(),
        "hostname": platform.node(),
        "wide": sorted(str(p) for p in run_dir.rglob("*") if p.stat().st_mode & 0o077),
    }
    OUT.write_text(json.dumps(found, indent=1))


if __name__ == "__main__":
    main_()
