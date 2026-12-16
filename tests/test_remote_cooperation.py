"""What a task's agent and flow code have of each other when the task runs on a worker, and when
its kind is confined there: the rows it emits, the notices of flow code and of a person, its
questions and their answers, the run spend cap, an unknown cost, a notice's outcome and the
arrivals of flow code.

Each test runs a kind on a worker on this host (`contraagent worker`, whose `claude` is
`remote/cooperating/claude`). The worker's agent is told that the run's directory is not on its
host (FAKE_FOREIGN), as on any other host; a confined kind's launch does not see it anyway. A
feature that does not reach a task on a worker yet is marked `xfail` with the reason."""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from collections.abc import Callable, Generator
from pathlib import Path
from typing import Any

import pytest
from pydantic import BaseModel

from contraagent import Pipeline, PipelineConfig, agent_task, arrivals

HERE = Path(__file__).parent / "remote" / "cooperating"


def _cannot_confine() -> str:
    """Why this host cannot confine a launch; '' when it can."""
    found = shutil.which("bwrap")
    if not sys.platform.startswith("linux") or found is None or not Path("/var/tmp").is_dir():
        return "a worker confines on Linux, with bubblewrap and /var/tmp"
    tried = subprocess.run(
        [found, "--unshare-all", "--unshare-user", "--disable-userns", "--ro-bind", "/", "/", "true"], capture_output=True
    )
    return "" if tried.returncode == 0 else "bwrap makes no user namespace here"


CANNOT = _cannot_confine()

#: The features that do not reach a task on a worker yet, by (feature, place), with why.
_SERVER = (
    "the launch's MCP config goes to the worker by its content, unchanged: contraagent's server is given the run's call file "
    "(CONTRAAGENT_CALL) at its path on the run's host, and its rows and answers are the run's emitted/ and notices/ logs, "
    "of which the worker's copy holds nothing"
)
_HIDDEN = "a confined launch sees neither the run's directory nor its call file there, so contraagent's server cannot start"
_HOOK = (
    "the notice hook reads the task's notices log at CONTRAAGENT_NOTICES, a path of the run's host that the worker's copy "
    "does not hold, and finds no notice"
)
FAILS: dict[tuple[str, str], str] = {
    ("emitted", "worker"): _SERVER,
    ("emitted", "confined"): _HIDDEN,
    ("ask", "worker"): _SERVER,
    ("ask", "confined"): _HIDDEN,
    ("person notice", "worker"): _HOOK,
    ("person notice", "confined"): "a confined launch does not see the run's notices log, so the notice hook finds no notice",
}


def _places(feature: str) -> list[Any]:
    out = []
    for place in ("worker", "confined"):
        marks = [pytest.mark.xfail(strict=True, reason=FAILS[feature, place])] if (feature, place) in FAILS else []
        if place == "confined" and CANNOT:
            marks.append(pytest.mark.skip(reason=CANNOT))
        out.append(pytest.param(place, marks=marks, id=place))
    return out


@pytest.fixture
def cache() -> Generator[Path]:
    """The workers' directory: outside `/tmp`, where a confined launch's copy must be."""
    made = Path(tempfile.mkdtemp(prefix="contraagent-test-", dir="/var/tmp"))
    yield made
    shutil.rmtree(made, ignore_errors=True)


class Summary(BaseModel):
    summary: str


class Row(BaseModel):
    text: str


class Question(BaseModel):
    text: str


class Choice(BaseModel):
    choice: str


def _run(
    tmp_path: Path, cache: Path, place: str, kind: str, flow: Callable[[], Any], *, defaults: dict | None = None, **env: str
) -> tuple[Any, Path]:
    """Run `flow`, whose kind `kind` runs on a worker on this host (confined when `place` says
    so) with the agent's variables `env`; the report and the run's directory."""
    project = tmp_path / "project"
    (project / "src").mkdir(parents=True, exist_ok=True)
    given = {"PATH": f"{HERE}:{os.environ['PATH']}", "XDG_CACHE_HOME": str(cache), "FAKE_KEY": "sk-test"}
    if place == "worker":
        given["FAKE_FOREIGN"] = str(tmp_path / "runs")
    command = ["env", *(f"{k}={v}" for k, v in given.items()), sys.executable, "-m", "contraagent", "worker"]
    table: dict[str, Any] = {"agent": "claude", "worker": "box"}
    if place == "confined":
        table |= {"credential": "key", "confinement": {"write": ["src"]}}
    config = PipelineConfig(
        {
            "workers": {"box": {"command": command, "grace_s": 5, "kill_grace_s": 5}},
            "credentials": {"key": {"type": "api_key", "provider": "anthropic", "key": "env:FAKE_KEY"}},
            "defaults": defaults or {},
            "tasks": {kind: table},
        }
    )
    report = Pipeline(config, runs_dir=tmp_path / "runs", cwd=project, env=env, log=lambda line: None).run(flow)
    return report, report.run_dir


def _why(report: Any) -> str:
    """Each task's stop and reason, as the journal holds them."""
    journal = Path(report.run_dir) / "journal.jsonl"
    rows = [json.loads(line) for line in journal.read_text().splitlines()] if journal.is_file() else []
    return "; ".join(f"{r.get('key')}: {r.get('stop')} {str(r.get('reason', ''))[:400]}" for r in rows)


def _task(kind: str, **declared: Any) -> Any:
    return agent_task(
        kind, instructions="Do it.", output=Summary, changes=["src/**"], max_turns=3, timeout_s=60, max_corrections=0, **declared
    )


@pytest.mark.parametrize("place", _places("emitted"))
def test_the_rows_a_task_emits_on_a_worker_reach_flow_code(tmp_path: Path, cache: Path, place: str):
    emitter = _task("emitter", emits=Row)
    rows: list[Row] = []
    got: list[Summary] = []

    async def flow():
        pending = emitter("a")
        async for row in pending.emitted():
            rows.append(row)
        got.append(await pending)

    report, _ = _run(tmp_path, cache, place, "emitter", flow, FAKE_DO="emit")
    assert report.ok, _why(report)
    assert rows == [Row(text="a row")], got


@pytest.mark.parametrize("place", _places("flow notice"))
def test_a_notice_of_flow_code_reaches_the_agent_on_a_worker(tmp_path: Path, cache: Path, place: str):
    noticed = _task("noticed")
    got: list[Summary] = []

    async def flow():
        pending = noticed("a")
        pending.notify("use the second file")
        got.append(await pending)

    report, _ = _run(tmp_path, cache, place, "noticed", flow, FAKE_DO="prompt")
    assert report.ok, _why(report)
    assert "use the second file" in got[0].summary


@pytest.mark.parametrize("place", _places("person notice"))
def test_a_person_s_notice_reaches_a_running_agent_on_a_worker_through_its_hooks(tmp_path: Path, cache: Path, place: str):
    hooked = _task("hooked")
    got: list[Summary] = []
    sent: list[subprocess.CompletedProcess[str]] = []

    def send_once_running() -> None:
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline:
            found = list((tmp_path / "runs").glob("*/inflight/hooked-a.json"))
            if found:
                run_dir = found[0].parent.parent
                sent.append(
                    subprocess.run(
                        [sys.executable, "-m", "contraagent", "notice", "send", str(run_dir), "hooked-a", "use the second file"],
                        capture_output=True,
                        text=True,
                    )
                )
                return
            time.sleep(0.1)

    async def flow():
        got.append(await hooked("a"))

    sender = threading.Thread(target=send_once_running)
    sender.start()
    report, _ = _run(tmp_path, cache, place, "hooked", flow, FAKE_DO="hook")
    sender.join()
    assert sent and sent[0].returncode == 0, sent
    assert report.ok, _why(report)
    assert "use the second file" in got[0].summary


@pytest.mark.parametrize("place", _places("ask"))
def test_a_question_asked_on_a_worker_is_answered_and_the_agent_goes_on(tmp_path: Path, cache: Path, place: str):
    asker = _task("asker", asks=Question, answers=Choice)
    got: list[Summary] = []

    async def flow():
        pending = asker("a")
        async for ask in pending.asks():
            ask.answer(Choice(choice="the first"))
        got.append(await pending)

    report, _ = _run(tmp_path, cache, place, "asker", flow, FAKE_DO="ask")
    assert report.ok, _why(report)
    assert "the first" in got[0].summary


@pytest.mark.parametrize("place", _places("spend cap"))
def test_a_launch_on_a_worker_reserves_from_the_run_spend_cap_and_is_charged(tmp_path: Path, cache: Path, place: str):
    spender = _task("spender", max_budget_usd=0.5)

    async def flow():
        await spender("a")

    report, run_dir = _run(tmp_path, cache, place, "spender", flow, defaults={"max_run_spend_usd": 1.0}, FAKE_COST="0.01")
    assert report.ok, _why(report)
    rows = [json.loads(line) for line in (run_dir / "spend.jsonl").read_text().splitlines()]
    assert [r.get("reserved") for r in rows if "reserved" in r] == [0.5]
    assert [r.get("charged") for r in rows if "charged" in r] == [0.01]


@pytest.mark.parametrize("place", _places("unknown cost"))
def test_a_launch_on_a_worker_that_reports_no_cost_is_counted_unknown(tmp_path: Path, cache: Path, place: str):
    free = _task("free")

    async def flow():
        await free("a")

    report, run_dir = _run(tmp_path, cache, place, "free", flow, FAKE_COST="none")
    assert report.ok, _why(report)
    row = json.loads((run_dir / "journal.jsonl").read_text().splitlines()[-1])
    assert row["cost_unknown"] == 1 and row["hops"][0]["cost_unknown"] == 1


@pytest.mark.parametrize("place", _places("notice outcome"))
def test_a_notice_handed_to_an_agent_on_a_worker_has_the_outcome_handed(tmp_path: Path, cache: Path, place: str):
    noticed = _task("noticed")
    outcomes: list[Any] = []

    async def flow():
        pending = noticed("a")
        sent = pending.notify("use the second file")
        await pending
        outcomes.append(await sent.outcome())

    report, _ = _run(tmp_path, cache, place, "noticed", flow, FAKE_DO="prompt")
    assert report.ok, _why(report)
    assert outcomes == ["handed"]


@pytest.mark.parametrize("place", _places("arrivals"))
def test_the_results_of_tasks_on_a_worker_arrive_to_flow_code(tmp_path: Path, cache: Path, place: str):
    arriving = _task("arriving")
    seen: list[str] = []

    async def flow():
        async for _, item in arrivals(arriving("a"), arriving("b")):
            seen.append((await item).summary)

    report, _ = _run(tmp_path, cache, place, "arriving", flow)
    assert report.ok, _why(report)
    assert seen == ["done", "done"]
