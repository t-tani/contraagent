"""A coding agent run by a worker: the frames, a launch on a worker started as a local process,
and what the run does when the worker does not answer, says what does not read, or its
connection is cut. The worker's agent is `tests/remote/claude`, which writes the output its call
file asks for."""

from __future__ import annotations

import json
import os
import shutil
import sys
import threading
import time
from pathlib import Path
from types import SimpleNamespace
from typing import Any

import pytest
from pydantic import BaseModel

from contraagent import Pipeline, PipelineConfig, Task, TaskResult, agent_task
from contraagent._internal.backends.claude import ClaudeBackend
from contraagent._internal.backends.credentials import ApiKey, Secret
from contraagent._internal.backends.launch import CallUsage, Launch, LaunchResult, Limits, QuotaRefusal, Stop, Usage
from contraagent._internal.contracts.calls import CallFile, CallOutput
from contraagent._internal.execution.run import Run, _Marking
from contraagent._internal.platform import processes
from contraagent._internal.remote import frames
from contraagent._internal.remote.backend import RemoteBackend
from contraagent._internal.remote.client import WorkerClient
from contraagent._internal.routing.config import ConfigError
from contraagent._internal.runs import layout
from contraagent._internal.runs.times import parse_iso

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


# One attempt of a task at a time: a launch on a worker returns to the runner, which may start
# the next attempt anywhere, only once no process of it is alive on the worker's host.


def test_a_launch_whose_agent_left_a_command_running_ends_once_the_command_is_stopped(tmp_path: Path):
    launch, out = _task(tmp_path)
    launch = Launch(**{**launch.__dict__, "limits": Limits(timeout_s=15)})
    left = tmp_path / "left.pid"
    client = WorkerClient("left", _worker(tmp_path, FAKE_AGENT_BACKGROUND=str(left)), run="uid-12", grace_s=1, kill_grace_s=12)
    try:
        result = RemoteBackend(ClaudeBackend(), client).run(launch)
        assert not processes.alive(int(left.read_text()))
    finally:
        client.close()
    assert result.stop is Stop.COMPLETED and out.exists()


def test_a_launch_the_run_ended_returns_once_its_agent_has_stopped(tmp_path: Path):
    launch, _ = _task(tmp_path)
    launch = Launch(**{**launch.__dict__, "limits": Limits(timeout_s=1)})
    pid_file = tmp_path / "agent.pid"
    command = _worker(tmp_path, FAKE_AGENT_SLEEP="60", FAKE_AGENT_PID=str(pid_file), FAKE_AGENT_TERM_S="3")
    client = WorkerClient("ended", command, run="uid-13", grace_s=0.5, kill_grace_s=20)
    try:
        result = RemoteBackend(ClaudeBackend(), client).run(launch)
        pid = int(pid_file.read_text())
        assert not processes.alive(pid), "the run's own end of a launch came while its agent still ran on the worker"
    finally:
        client.close()
    assert result.stop is Stop.TIMEOUT and not result.ok


def test_a_launch_on_a_worker_out_of_reach_returns_once_its_lease_and_kill_grace_have_passed(tmp_path: Path):
    launch, _ = _task(tmp_path)
    launch = Launch(**{**launch.__dict__, "limits": Limits(timeout_s=60)})
    pid_file, down = tmp_path / "agent.pid", tmp_path / "down"
    given = {"PATH": f"{HERE}:{os.environ['PATH']}", "XDG_CACHE_HOME": str(tmp_path / "cache")}
    given |= {"FAKE_AGENT_SLEEP": "60", "FAKE_AGENT_PID": str(pid_file)}
    command = ["env", *(f"{k}={v}" for k, v in given.items()), sys.executable, str(HERE / "partition_worker.py"), str(down)]
    # The first hello may be slow on a busy host; the next connection, to a host out of reach, never says
    # hello, and the run does not wait for it past the lease and the kill grace.
    client = WorkerClient("far", command, run="uid-15", grace_s=1, kill_grace_s=3, lease_s=3, start_timeout_s=10)
    results: list[LaunchResult] = []
    thread = threading.Thread(target=lambda: results.append(RemoteBackend(ClaudeBackend(), client).run(launch)))
    thread.start()
    try:
        deadline = time.monotonic() + 20
        while not pid_file.exists() and time.monotonic() < deadline:
            time.sleep(0.1)
        pid = int(pid_file.read_text())
        down.write_text("")  # the link goes down: the run loses the connection, the worker hears nothing
        t0 = time.monotonic()
        thread.join(30)
        assert results and results[0].stop is Stop.LAUNCH_FAILED
        assert time.monotonic() - t0 >= 5.5  # the lease (3 s) and the kill grace (3 s), from the loss
        assert not processes.alive(pid), "the run's next attempt could start while the agent still ran out of reach"
    finally:
        client.close()
        thread.join(30)


def test_a_resume_starts_a_task_whose_lost_launch_may_still_run_once_its_lease_and_kill_grace_have_passed(tmp_path: Path):
    """The run loses the connection of a launch on a worker whose host is out of reach, then ends its
    connections and its process while the worker's lease runs. The task's in-flight marker holds until
    when a process of the launch may run there, and a resume right after starts the task no earlier,
    on whatever route, while it starts another task at once."""
    launch, _ = _task(tmp_path)
    launch = Launch(**{**launch.__dict__, "limits": Limits(timeout_s=60)})
    pid_file, down = tmp_path / "agent.pid", tmp_path / "down"
    given = {"PATH": f"{HERE}:{os.environ['PATH']}", "XDG_CACHE_HOME": str(tmp_path / "cache")}
    given |= {"FAKE_AGENT_SLEEP": "60", "FAKE_AGENT_PID": str(pid_file)}
    command = ["env", *(f"{k}={v}" for k, v in given.items()), sys.executable, str(HERE / "partition_worker.py"), str(down)]
    run = Run("r1", tmp_path / "runs", log=lambda line: None)
    client = WorkerClient("far", command, run="uid-16", grace_s=1, kill_grace_s=3, lease_s=3, start_timeout_s=10, lost=run._note_lost)

    class OnTheWorker:
        def config(self, task: Task) -> Any:
            return SimpleNamespace(max_concurrent=None)

        def run(self, task: Task) -> TaskResult:
            RemoteBackend(ClaudeBackend(), client).run(launch)
            return TaskResult(task=task, ok=False, stop="launch_failed")

    def first_attempt() -> None:
        _Marking(OnTheWorker(), run._mark_started, on_cancel=lambda t: None).run(Task("summarize", key="summarize-a", unit="a"))

    first, closing = threading.Thread(target=first_attempt), threading.Thread(target=client.close)
    first.start()
    marker = run.dir / layout.task_entry(layout.INFLIGHT, "summarize-a")
    try:
        deadline = time.monotonic() + 20
        while not pid_file.exists() and time.monotonic() < deadline:
            time.sleep(0.1)
        pid = int(pid_file.read_text())
        down.write_text("")  # the link goes down: the run loses the connection, the worker hears nothing
        while "lost" not in json.loads(marker.read_text()) and time.monotonic() < deadline:
            time.sleep(0.05)
        lost = json.loads(marker.read_text())["lost"]
        at, until = parse_iso(lost["at"]), parse_iso(lost["until"])
        assert lost["worker"] == "far" and at is not None and until is not None
        assert until.timestamp() - at.timestamp() == pytest.approx(6, abs=0.002)  # the lease (3 s) and the kill grace (3 s)
        closing.start()  # the run ends its connections while the lease runs
        time.sleep(1)
        assert first.is_alive(), "the launch returned while a process of it could still run"
        run.close()  # and its process ends: a resume takes the run over, the launch still waiting

        resumed = Run("r1", tmp_path / "runs", log=lambda line: None)
        starts: dict[str, tuple[float, bool]] = {}

        class Records:
            def config(self, task: Task) -> Any:
                return SimpleNamespace(max_concurrent=None)

            def run(self, task: Task) -> TaskResult:
                starts[task.key] = (time.time(), processes.alive(pid))
                return TaskResult(task=task, ok=True, stop="completed")

        queue = resumed.queue(Records(), max_concurrent=2)
        queue.add(Task("summarize", key="summarize-a", unit="a"))
        queue.add(Task("other", key="other-b", unit="b"))
        queue.run()
        resumed.close()
        assert starts["summarize-a"][0] >= until.timestamp(), "the resume started the task before its lost launch had to end"
        assert not starts["summarize-a"][1], "the agent of the lost launch still ran as the task started again"
        assert starts["other-b"][0] < until.timestamp() - 1, "the wait held another task"
    finally:
        client.close()
        first.join(30)
        if closing.is_alive():
            closing.join(60)


def test_a_resumed_run_launches_on_the_worker_its_earlier_process_used(tmp_path: Path):
    for _ in range(2):  # the run's process, then the process that resumes it: one run uid
        launch, out = _task(tmp_path)
        launch = Launch(**{**launch.__dict__, "limits": Limits(timeout_s=8)})
        client = WorkerClient("again", _worker(tmp_path), run="uid-14", grace_s=1, kill_grace_s=5)
        try:
            result = RemoteBackend(ClaudeBackend(), client).run(launch)
        finally:
            client.close()
        assert result.stop is Stop.COMPLETED, result.stderr_tail
        assert out.exists()
        out.unlink()
        for d in (tmp_path / "runs", tmp_path / "project"):
            shutil.rmtree(d)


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


def test_a_kind_on_a_worker_it_names_wrong_is_refused(tmp_path: Path):
    summarize = agent_task("summarize", instructions="Summarize.", output=Summary, max_turns=3, timeout_s=60)
    config = PipelineConfig({"workers": {"here": {"command": ["true"]}}, "tasks": {"summarize": {"worker": "there"}}})
    report = Pipeline(config, runs_dir=tmp_path / "runs", cwd=tmp_path).check(lambda: [summarize("a")])
    problems = " ".join(report.errors)
    assert "kind summarize runs on worker 'there', which no [workers.there] table gives; workers: here" in problems


def test_a_worker_table_without_a_command_is_refused():
    with pytest.raises(ConfigError, match=r"\[workers.here\].command must be a list"):
        PipelineConfig({"workers": {"here": {"grace_s": 5}}}).workers()


def test_a_running_launch_s_processes_on_the_worker_reach_the_run(tmp_path: Path):
    launch, _ = _task(tmp_path)
    pid_file = tmp_path / "agent.pid"
    notes: list[tuple[str, str, list[dict] | None]] = []
    command = _worker(tmp_path, FAKE_AGENT_SLEEP="3", FAKE_AGENT_PID=str(pid_file))
    client = WorkerClient("ps", command, run="uid-5", grace_s=5, kill_grace_s=5, note=lambda *n: notes.append(n))
    try:
        result = RemoteBackend(ClaudeBackend(), client).run(launch)
    finally:
        client.close()
    assert result.stop is Stop.COMPLETED and result.worker == "ps"
    pid = int(pid_file.read_text(encoding="utf-8"))
    reported = [n for n in notes if n[2]]
    assert reported and reported[0][:2] == ("summarize-a", "ps")
    assert any(p["pid"] == pid for _, _, procs in reported for p in procs or [])
    assert notes[-1] == ("summarize-a", "ps", None)  # the record goes as the launch ends


def test_the_monitor_shows_a_launch_on_a_worker_with_its_processes(tmp_path: Path):
    from contraagent._internal.runs import procs as live
    from contraagent._internal.runs.source import DirectorySource

    run = tmp_path / "runs" / "r1"
    (run / "inflight").mkdir(parents=True)
    me = os.getpid()
    (run / "run.json").write_text(json.dumps({"run_id": "r1", "pid": me, "start_ticks": processes.start_ticks(me)}), encoding="utf-8")
    marker = {"key": "summarize-a", "kind": "summarize", "unit": "a", "executor": "agent"}
    marker |= {"pid": me, "start_ticks": processes.start_ticks(me)}
    (run / "inflight" / "summarize-a.json").write_text(json.dumps({**marker, "started_at": "2026-12-13T00:00:00Z"}), encoding="utf-8")
    (run / "remote").mkdir()
    reported = [
        {"pid": 70, "ppid": 1, "cmd": "claude -p --model claude-sonnet-5-5", "age_s": 9},
        {"pid": 71, "ppid": 70, "cmd": "bash -c make test", "age_s": 2},
    ]
    doc = {"key": "summarize-a", "worker": "gpu", "at": "2026-12-13T00:00:09Z", "processes": reported}
    (run / "remote" / "summarize-a.json").write_text(json.dumps(doc), encoding="utf-8")
    [launch] = live.snapshot(DirectorySource(tmp_path / "runs"), "r1", scan=dict)["launches"]
    assert (launch["key"], launch["worker"], launch["pid"], launch["model"]) == ("summarize-a", "gpu", 70, "claude-sonnet-5-5")
    assert [c["pid"] for c in launch["children"]] == [71]


def _project(tmp_path: Path) -> Path:
    project = tmp_path / "project"
    (project / "notes").mkdir(parents=True)
    (project / "README.md").write_text("the project\n", encoding="utf-8")
    (project / "notes" / "old.md").write_text("old\n", encoding="utf-8")
    (project / ".venv").mkdir()
    (project / ".venv" / "big").write_text("left out\n", encoding="utf-8")
    return project


def _edit_pipeline(tmp_path: Path, project: Path, **env: str) -> Any:
    write = agent_task("write", instructions="Write.", output=Summary, changes=["notes/**"], max_turns=3, timeout_s=60, max_corrections=0)
    config = PipelineConfig(
        {
            "workers": {"here": {"command": _worker(tmp_path, **env), "exclude": [".venv"], "grace_s": 5, "kill_grace_s": 5}},
            "tasks": {"write": {"agent": "claude", "worker": "here"}},
        }
    )

    async def flow():
        await write("a")

    return Pipeline(config, runs_dir=project / "runs", cwd=project, log=lambda line: None).run(flow)


def test_a_kept_attempt_s_declared_changes_come_back_and_nothing_else(tmp_path: Path):
    project = _project(tmp_path)
    report = _edit_pipeline(tmp_path, project, FAKE_AGENT_WRITE="notes/new.md=hello;notes/old.md=changed;stray.txt=no")
    assert report.ok, report
    assert (project / "notes" / "new.md").read_text(encoding="utf-8") == "hello"
    assert (project / "notes" / "old.md").read_text(encoding="utf-8") == "changed"
    assert not (project / "stray.txt").exists()  # the agent wrote it, but no pattern declares it
    row = json.loads((project / "runs" / "flow" / "journal.jsonl").read_text(encoding="utf-8").splitlines()[-1])
    assert row["worker"] == "here"
    assert row["changes"]["created"] == ["notes/new.md"] and row["changes"]["modified"] == ["notes/old.md"]


def test_a_failed_attempt_writes_nothing_back(tmp_path: Path):
    project = _project(tmp_path)
    report = _edit_pipeline(tmp_path, project, FAKE_AGENT_WRITE="notes/new.md=hello", FAKE_AGENT_BAD="1")
    assert not report.ok
    assert not (project / "notes" / "new.md").exists()
    assert (project / "notes" / "old.md").read_text(encoding="utf-8") == "old\n"


def test_a_change_made_here_meanwhile_refuses_the_write_back(tmp_path: Path):
    launch, _ = _task(tmp_path)
    project = Path(launch.cwd)
    (project / "notes").mkdir()
    (project / "notes" / "old.md").write_text("old\n", encoding="utf-8")
    launch = Launch(**{**launch.__dict__, "changes": ("notes/**",)})
    client = WorkerClient("meanwhile", _worker(tmp_path, FAKE_AGENT_WRITE="notes/old.md=theirs"), run="uid-6", grace_s=5, kill_grace_s=5)
    backend = RemoteBackend(ClaudeBackend(), client)
    try:
        assert backend.run(launch).ok
        (project / "notes" / "old.md").write_text("mine\n", encoding="utf-8")  # a change here since the copy was made
        why = backend.settle(launch, True)
    finally:
        client.close()
    assert "notes/old.md changed here since the copy was made" in why
    assert (project / "notes" / "old.md").read_text(encoding="utf-8") == "mine\n"


def test_a_later_round_writes_its_copy_through_no_link_an_earlier_round_left(tmp_path: Path):
    """Round one puts a link to a directory of the worker's in the place of its output's
    directory; round two, which reuses the copy, is refused before it runs, the worker's
    directory untouched, and the connection goes on."""
    launch, _ = _task(tmp_path)
    own = tmp_path / "worker-own"
    own.mkdir()
    client = WorkerClient("rounds", _worker(tmp_path, FAKE_AGENT_LINK=str(own)), run="uid-7", grace_s=5, kill_grace_s=5)
    backend = RemoteBackend(ClaudeBackend(), client)
    try:
        first = backend.run(launch)
        second = backend.run(Launch(**{**launch.__dict__, "resume": "s1"}))
        third = backend.run(launch)  # a fresh copy: the connection still serves
    finally:
        client.close()
    assert not first.ok and "is not a file the worker returns" in (first.stderr_tail or "")
    assert second.stop is Stop.LAUNCH_FAILED and "its copy is not as the worker made it" in (second.stderr_tail or "")
    assert not any(own.iterdir())
    assert third.stop is Stop.LAUNCH_FAILED and not any(own.iterdir())
