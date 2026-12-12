"""A coding agent run by a worker: the frames, a launch on a worker started as a local process,
and what the run does when the worker does not answer, says what does not read, or its
connection is cut. The worker's agent is `tests/remote/claude`, which writes the output its call
file asks for."""

from __future__ import annotations

import json
import os
import sys
import threading
import time
from pathlib import Path

import pytest
from pydantic import BaseModel

from contraagent import Pipeline, PipelineConfig, agent_task
from contraagent._internal.backends.claude import ClaudeBackend
from contraagent._internal.backends.credentials import ApiKey, Secret
from contraagent._internal.backends.launch import CallUsage, Launch, LaunchResult, Limits, QuotaRefusal, Stop, Usage
from contraagent._internal.contracts.calls import CallFile, CallOutput
from contraagent._internal.platform import processes
from contraagent._internal.remote import frames
from contraagent._internal.remote.backend import RemoteBackend
from contraagent._internal.remote.client import WorkerClient
from contraagent._internal.routing.config import ConfigError

pytestmark = pytest.mark.skipif(sys.platform == "win32", reason="a worker runs on Linux and macOS")

HERE = Path(__file__).parent / "remote"


def test_a_launch_and_its_result_travel_as_they_are():
    launch = Launch(
        prompt="p",
        label="k",
        model="m",
        tools=("Read",),
        limits=Limits(timeout_s=30, disallowed_tools=("Bash",)),
        credential=ApiKey(name="zdr", provider="anthropic", key=Secret("env:K")),
        cwd=Path("/w"),
        env={"A": "b"},
        plugin_dirs=("/p",),
        session_dir=Path("/s"),
        input_roots=(Path("/r"),),
    )
    assert frames.launch_from_json(json.loads(json.dumps(frames.launch_to_json(launch)))) == launch
    result = LaunchResult(
        label="k", stop=Stop.COMPLETED, ok=True, usage=Usage([CallUsage("m", 1, 2, 3, 4)], 5), quota_refusal=QuotaRefusal(3.0)
    )
    assert frames.result_from_json(json.loads(json.dumps(frames.result_to_json(result)))) == result


def _task(tmp_path: Path) -> tuple[Launch, Path]:
    """A launch as the runner builds one for task `summarize-a`, and its output file."""
    run, cwd = tmp_path / "runs" / "r1", tmp_path / "project"
    for d in (run / "calls", run / "out", run / "streams", cwd):
        d.mkdir(parents=True)
    out = run / "out" / "summarize" / "a.json"
    call = CallFile(run="r1", key="summarize-a", kind="summarize", unit="a", output=CallOutput(path=out.as_posix()), cwd=str(cwd))
    path = call.write(run / "calls" / "summarize-a.json")
    launch = Launch(
        prompt=f"Carry out the call file `{path.as_posix()}`.",
        label="summarize-a",
        cwd=cwd,
        out_dir=run / "out",
        env={"CONTRAAGENT_CALL": path.as_posix()},
        stream_path=run / "streams" / "summarize-a.jsonl",
        limits=Limits(timeout_s=30),
    )
    return launch, out


def _worker(tmp_path: Path, **env: str) -> list[str]:
    """The command of a worker on this host, with the tests' agent on its PATH."""
    given = {"PATH": f"{HERE}:{os.environ['PATH']}", "XDG_CACHE_HOME": str(tmp_path / "cache"), **env}
    return ["env", *(f"{k}={v}" for k, v in given.items()), sys.executable, "-m", "contraagent", "worker"]


def test_a_launch_runs_in_the_worker_s_copy_and_its_output_comes_back(tmp_path: Path):
    launch, out = _task(tmp_path)
    client = WorkerClient("here", _worker(tmp_path), run="uid-1", grace_s=5, kill_grace_s=5)
    try:
        result = RemoteBackend(ClaudeBackend(), client).run(launch)
    finally:
        client.close()
    assert result.stop is Stop.COMPLETED and result.ok and result.cost_usd == 0.001
    assert result.argv[0] == "claude"
    written = json.loads(out.read_text())["summary"]
    assert written.startswith("written in ") and written.endswith("/w/summarize-a-1/cwd")
    assert str(tmp_path / "cache" / "contraagent" / "workers") in written
    assert launch.stream_path is not None and b'"type":"result"' in launch.stream_path.read_bytes().replace(b" ", b"")
    worker = tmp_path / "cache/contraagent/workers/uid-1/here"
    records = json.loads((worker / "records.json").read_text(encoding="utf-8"))
    assert records["records"] == [] and records["closed"] == [1]
    assert not any((worker / "w").iterdir()) and not (worker / "blobs" / "1").exists()  # its copies went with it


def test_a_worker_that_does_not_answer_ends_the_launch_at_its_deadline(tmp_path: Path):
    launch, out = _task(tmp_path)
    launch = Launch(**{**launch.__dict__, "limits": Limits(timeout_s=1)})
    command = [sys.executable, str(HERE / "silent_worker.py"), "silent"]
    client = WorkerClient("silent", command, run="uid-2", grace_s=0.5, kill_grace_s=0.5)
    t0 = time.monotonic()
    try:
        result = RemoteBackend(ClaudeBackend(), client).run(launch)
    finally:
        client.close()
    assert result.stop is Stop.TIMEOUT and not result.ok and result.killed
    assert "did not end the launch by its deadline" in result.stderr_tail
    assert time.monotonic() - t0 < 10
    assert not out.exists()  # nothing came back from a launch the run ended itself


def test_a_frame_that_does_not_read_cuts_the_connection(tmp_path: Path):
    launch, out = _task(tmp_path)
    command = [sys.executable, str(HERE / "silent_worker.py"), "garbage"]
    client = WorkerClient("garbage", command, run="uid-3", grace_s=5, kill_grace_s=5)
    try:
        result = RemoteBackend(ClaudeBackend(), client).run(launch)
    finally:
        client.close()
    assert result.stop is Stop.LAUNCH_FAILED and "cut" in result.stderr_tail
    assert not out.exists()


def test_a_cut_connection_stops_the_agent_on_the_worker(tmp_path: Path):
    launch, out = _task(tmp_path)
    pid_file = tmp_path / "agent.pid"
    command = _worker(tmp_path, FAKE_AGENT_SLEEP="60", FAKE_AGENT_PID=str(pid_file))
    client = WorkerClient("cut", command, run="uid-4", grace_s=5, kill_grace_s=5)
    results: list[LaunchResult] = []
    thread = threading.Thread(target=lambda: results.append(RemoteBackend(ClaudeBackend(), client).run(launch)))
    thread.start()
    deadline = time.monotonic() + 20
    while not pid_file.exists() and time.monotonic() < deadline:
        time.sleep(0.1)
    pid = int(pid_file.read_text())
    assert processes.alive(pid)
    client.close()  # the worker reads the end of its stdin
    thread.join(20)
    assert results and results[0].stop is Stop.LAUNCH_FAILED and not out.exists()
    deadline = time.monotonic() + 20
    while processes.alive(pid) and time.monotonic() < deadline:
        time.sleep(0.1)
    assert not processes.alive(pid)


class Summary(BaseModel):
    summary: str


def test_a_kind_on_a_worker_runs_there_and_its_output_reaches_the_flow(tmp_path: Path):
    summarize = agent_task("summarize", instructions="Summarize.", output=Summary, max_turns=3, timeout_s=60)
    project = tmp_path / "project"
    project.mkdir()
    config = PipelineConfig(
        {
            "workers": {"here": {"command": _worker(tmp_path), "grace_s": 5, "kill_grace_s": 5}},
            "tasks": {"summarize": {"agent": "claude", "worker": "here"}},
        }
    )
    got: list[Summary] = []

    async def flow():
        got.append(await summarize("a"))

    report = Pipeline(config, runs_dir=tmp_path / "runs", cwd=project, log=lambda line: None).run(flow)
    assert report.ok, report
    assert got and got[0].summary.endswith("/w/summarize-a-1/cwd")
    assert not any(project.iterdir())  # the agent worked in the worker's copy, not here


def test_a_kind_on_a_worker_it_names_wrong_or_with_changes_is_refused(tmp_path: Path):
    summarize = agent_task("summarize", instructions="Summarize.", output=Summary, max_turns=3, timeout_s=60)
    edit = agent_task("edit", instructions="Edit.", output=Summary, changes=["src/**"], max_turns=3, timeout_s=60)
    config = PipelineConfig(
        {
            "workers": {"here": {"command": ["true"]}},
            "tasks": {"summarize": {"worker": "there"}, "edit": {"worker": "here"}},
        }
    )
    report = Pipeline(config, runs_dir=tmp_path / "runs", cwd=tmp_path).check(lambda: [summarize("a"), edit("a")])
    problems = " ".join(report.errors)
    assert "kind summarize runs on worker 'there', which no [workers.there] table gives; workers: here" in problems
    assert "kind edit runs on worker 'here' and declares changes" in problems


def test_a_worker_table_without_a_command_is_refused():
    with pytest.raises(ConfigError, match=r"\[workers.here\].command must be a list"):
        PipelineConfig({"workers": {"here": {"grace_s": 5}}}).workers()
