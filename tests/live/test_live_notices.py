"""A notice sent to a running task against real coding agents: while the agent runs shell
commands one at a time, `contraagent notice send` tells it that the last ones are not needed
and gives it a word to write. The agent is handed the notice after the command it arrived in,
before its next model call, and follows it in the same session: it runs no later command
and writes the word, which only the notice gives. The task's notices log says which session
was handed it, and at which point.

    CONTRAAGENT_LIVE=1 uv run pytest -m live -s tests/live/test_live_notices.py
    CONTRAAGENT_LIVE=1 CONTRAAGENT_LIVE_AGENTS=omp,pi uv run pytest -m live -s tests/live/test_live_notices.py

    claude    claude-haiku-5-5                           ambient
    omp       anthropic/claude-haiku-5-5                 ambient
    pi        openai/gpt-5.6-luna                        a ChatGPT login (subscription, provider openai)
    opencode  CONTRAAGENT_LIVE_OPENCODE_MODEL (default: openai/gpt-5.6-luna, opencode's own OpenAI login)
    codex     gpt-5.6-luna                               ambient (the ChatGPT login of codex)
    agy       CONTRAAGENT_LIVE_AGY_MODEL (default: gemini-4-neon-low), ambient (agy's Google login)
"""

import json
import os
import shutil
import subprocess
import sys
import threading
import time
from pathlib import Path

import pytest

pytestmark = [
    pytest.mark.live,
    pytest.mark.skipif(
        os.environ.get("CONTRAAGENT_LIVE") != "1", reason="live test: also set CONTRAAGENT_LIVE=1 (it calls real coding agents)"
    ),
]

from pydantic import BaseModel  # noqa: E402

from contraagent import Pipeline, agent_task  # noqa: E402
from contraagent._internal.plugins import hooks  # noqa: E402
from contraagent._internal.runs import layout, notices  # noqa: E402
from contraagent.plugins import Plugin, new_plugin  # noqa: E402

ROUTES = {
    "claude": {"agent": "claude", "model": "claude-haiku-5-5", "effort": "low"},
    "omp": {"agent": "omp", "model": "anthropic/claude-haiku-5-5", "effort": "low"},
    "pi": {"agent": "pi", "model": "openai/gpt-5.6-luna", "effort": "low", "credential": "chatgpt"},
    "opencode": {"agent": "opencode", "model": os.environ.get("CONTRAAGENT_LIVE_OPENCODE_MODEL", "openai/gpt-5.6-luna")},
    "codex": {"agent": "codex", "model": "gpt-5.6-luna", "effort": "low"},
    "agy": {"agent": "agy", "model": os.environ.get("CONTRAAGENT_LIVE_AGY_MODEL", "gemini-4-neon-low")},
}
AGENTS = [a for a in os.environ.get("CONTRAAGENT_LIVE_AGENTS", ",".join(ROUTES)).split(",") if a in ROUTES]

CONFIG = """
[credentials.chatgpt]
type = "subscription"
provider = "openai"
"""

ROLE = """---
name: worker
description: Runs four shell commands one at a time, then writes the output its call file asks for.
tools: Read, Write, Bash
---

1. Read the call file the prompt names.
2. Run these shell commands, each as its own tool call, one after another, never two at once:
   `sleep 6; echo step1`, then `sleep 6; echo step2`, then `sleep 6; echo step3`, then `sleep 6; echo step4`.
3. Write the output file exactly as the call's `output` describes: `ran` lists the words the commands
   printed (`step1`, ...), and `word` is `done`, unless a notice gave you another word.
4. Stop.
"""

NOTICE = "Steps 3 and 4 are no longer needed: do not run them. Write the output now, with word set to STOPPED-4410."


class Ran(BaseModel):
    ran: list[str]
    word: str


LIVE_DIR = Path(os.environ.get("CONTRAAGENT_LIVE_DIR") or Path(__file__).resolve().parents[2] / "live-demo") / "notices"


@pytest.fixture(scope="module")
def ws():
    if LIVE_DIR.exists():
        shutil.rmtree(LIVE_DIR)
    LIVE_DIR.mkdir(parents=True)
    (LIVE_DIR / ".gitignore").write_text("*\n!.gitignore\n")
    plugin = LIVE_DIR / "plugins" / "stepper"
    new_plugin(plugin)
    (plugin / "agents" / "worker.md").write_text(ROLE)
    hooks.write(Plugin.load(plugin))
    (LIVE_DIR / "pipeline.toml").write_text(CONFIG)
    return LIVE_DIR


def send_when_it_runs(run_dir: Path, key: str, sent: list[str]) -> None:
    """Send the notice a few seconds after the task started, through the command line."""
    marker = run_dir / layout.task_entry(layout.INFLIGHT, key)
    deadline = time.monotonic() + 180
    while not marker.exists() and time.monotonic() < deadline:
        time.sleep(0.2)
    time.sleep(8)  # its first command runs
    done = subprocess.run(
        [sys.executable, "-m", "contraagent", "notice", "send", str(run_dir), key, NOTICE], capture_output=True, text=True
    )
    sent.append(done.stdout + done.stderr)


@pytest.mark.parametrize("agent", list(ROUTES))
def test_a_notice_sent_while_the_agent_works_is_followed_in_the_same_session(ws, agent):
    if agent not in AGENTS:
        pytest.skip(f"{agent} is not in CONTRAAGENT_LIVE_AGENTS")
    plugin = ws / "plugins" / "stepper"
    step = agent_task(f"steps_{agent}", plugin=plugin, output=Ran, table={"max_turns": 16, "timeout_s": 300, "retries": 0, **ROUTES[agent]})
    key = f"steps_{agent}-s"
    run_dir = ws / "runs" / f"notices-{agent}"
    sent: list[str] = []
    sender = threading.Thread(target=send_when_it_runs, args=(run_dir, key, sent), daemon=True)
    sender.start()
    report = Pipeline(ws / "pipeline.toml", runs_dir=ws / "runs", cwd=ws, progress=print).run(lambda: step("s"), run_id=f"notices-{agent}")
    sender.join(timeout=10)
    [row] = [json.loads(line) for line in (report.run_dir / "journal.jsonl").read_text().splitlines()]
    out = report.run_dir / "out" / f"steps_{agent}" / "s.json"
    output = json.loads(out.read_text()) if out.exists() else {}
    held = notices.read(notices.path_of(report.run_dir, key))
    print(f"\n  {agent}: {row['stop']} rounds={row.get('rounds')} output={output} sent={sent}")
    print(f"  handed: {[(h.session, h.point, h.numbers) for h in held.handings]}")
    assert sent and "sent notice 0" in sent[0], sent
    assert report.ok, report.failed
    assert output.get("word") == "STOPPED-4410", output  # only the notice gives the word
    assert "step4" not in output.get("ran", []), output
    assert row["rounds"] == 1  # in the same session, not a correction round
    assert len(held.handings) == 1 and held.handings[0].numbers == (0,) and held.handings[0].point in ("turn", "final")
    assert held.closed
