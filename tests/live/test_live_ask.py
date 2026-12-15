"""Questions a task asks flow code, against real coding agents.

The first test has the agent ask flow code one question through the `ask` tool of contraagent's
own MCP server. The tool returns at once with no answer, so the agent ends its turn; the task
waits, holding no slot, while flow code answers; the run then resumes the same session in an
answer round, and the agent asks again with the same question, reads the answer and writes the
code word the answer holds, which only the answer gives. The answer is the output of a Python
task and the run has one slot, so the answer cannot come before the agent ended its turn: the
Python task starts only once the task that asked gave its slot up. The second test has no flow call read
the task's questions: the run answers the question at once with no value (`no_reader`), and the
agent writes that it got no answer.

    CONTRAAGENT_LIVE=1 uv run pytest -m live -n0 -s tests/live/test_live_ask.py
    CONTRAAGENT_LIVE=1 CONTRAAGENT_LIVE_AGENTS=codex,agy uv run pytest -m live -n0 -s tests/live/test_live_ask.py

The routes are those of `test_live_emitted.py`.
"""

import json
import os
import shutil
from pathlib import Path

import pytest

pytestmark = [
    pytest.mark.live,
    pytest.mark.skipif(
        os.environ.get("CONTRAAGENT_LIVE") != "1", reason="live test: also set CONTRAAGENT_LIVE=1 (it calls real coding agents)"
    ),
]

from pydantic import BaseModel  # noqa: E402

from contraagent import Pipeline, agent_task, python_task  # noqa: E402
from contraagent._internal.plugins import hooks  # noqa: E402
from contraagent._internal.runs import files, notices  # noqa: E402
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

ASKER = """---
name: worker
description: Asks the flow for a code word through the ask tool, then writes it to its output.
tools: Read, Write, mcp__contraagent__ask
---

1. Read the call file the prompt names.
2. Ask the flow for the code word through the `ask` tool of the MCP server `contraagent`, with the
   question `{"topic": "code word"}`.
3. When the tool returns an answer, write the output file exactly as the call's `output`
   describes: `word` is the answer's `word`, or `none` when the tool says the question has no
   answer.
4. When the tool says the answer has not come, end your turn at once: write nothing. Once the
   session resumes, call `ask` again with the same question, and go on from step 3.
5. Stop.
"""

WORD = "ANSWERED-4821"


class Topic(BaseModel):
    topic: str


class CodeWord(BaseModel):
    word: str


class Written(BaseModel):
    word: str


@python_task
def give_word(unit: str) -> CodeWord:
    """The answer to a question: a task, so that it waits for a slot."""
    return CodeWord(word=WORD)


LIVE_DIR = Path(os.environ.get("CONTRAAGENT_LIVE_DIR") or Path(__file__).resolve().parents[2] / "live-demo") / "ask"


@pytest.fixture(scope="module")
def ws():
    if LIVE_DIR.exists():
        shutil.rmtree(LIVE_DIR)
    LIVE_DIR.mkdir(parents=True)
    (LIVE_DIR / ".gitignore").write_text("*\n!.gitignore\n")
    plugin = LIVE_DIR / "plugins" / "asker"
    new_plugin(plugin)
    (plugin / "agents" / "worker.md").write_text(ASKER)  # the role new_plugin made
    hooks.write(Plugin.load(plugin))
    (LIVE_DIR / "pipeline.toml").write_text(CONFIG)
    return LIVE_DIR


def journal(run_dir: Path) -> list[dict]:
    return [json.loads(line) for line in (run_dir / "journal.jsonl").read_text().splitlines()]


def _kind(ws: Path, name: str, agent: str):
    return agent_task(
        f"{name}_{agent}", plugin=ws / "plugins" / "asker", output=Written, asks=Topic, answers=CodeWord, max_asks=3,
        max_turns=16, timeout_s=300, retries=0, **ROUTES[agent],
    )  # fmt: skip


def _output(run_dir: Path, kind: str) -> dict:
    out = run_dir / "out" / kind / "a.json"
    return json.loads(out.read_text()) if out.exists() else {}


@pytest.mark.parametrize("agent", list(ROUTES))
def test_a_task_asks_ends_its_turn_and_its_resumed_session_reads_the_answer(ws, agent):
    if agent not in AGENTS:
        pytest.skip(f"{agent} is not in CONTRAAGENT_LIVE_AGENTS")
    kind = _kind(ws, "ask", agent)
    questions: list[str] = []

    async def flow() -> Written:
        pending = kind("a")
        async for ask in pending.asks():
            questions.append(ask.question.topic)
            ask.answer(await give_word(f"{agent}-{ask.number}"))  # starts once the asking task gave its slot up
        return await pending

    pipeline = Pipeline(ws / "pipeline.toml", runs_dir=ws / "runs", cwd=ws, max_concurrent=1, log=print)
    report = pipeline.run(flow, run_id=f"ask-{agent}")
    [row] = [r for r in journal(report.run_dir) if r["key"] == f"ask_{agent}-a"]
    output = _output(report.run_dir, f"ask_{agent}")
    log = files.read_rows(notices.path_of(report.run_dir, f"ask_{agent}-a"))
    handed = [r for r in log if "answered" in r]
    print(
        f"\n  {agent}: {row['stop']} rounds={row.get('rounds')} answer_rounds={row.get('answer_rounds')} questions={questions}"
        f" output={output} handed={handed} cost={row.get('cost_usd')}"
    )
    assert report.ok, report.failed
    assert questions == ["code word"], questions  # asked once: the second call is the same question
    assert output.get("word") == WORD, output  # only the answer gives the word
    assert row["attempt"] == 0 and (row.get("rounds") or 0) >= 2, row  # one attempt: its answer round resumed the session
    assert len({r["session"] for r in handed}) == 1, handed  # handed to the session that asked


@pytest.mark.parametrize("agent", list(ROUTES))
def test_a_question_no_flow_call_reads_gets_no_reader(ws, agent):
    if agent not in AGENTS:
        pytest.skip(f"{agent} is not in CONTRAAGENT_LIVE_AGENTS")
    kind = _kind(ws, "unread", agent)

    async def flow() -> Written:
        return await kind("a")  # reads no question

    report = Pipeline(ws / "pipeline.toml", runs_dir=ws / "runs", cwd=ws, log=print).run(flow, run_id=f"unread-{agent}")
    [row] = journal(report.run_dir)
    output = _output(report.run_dir, f"unread_{agent}")
    sent = [r for r in files.read_rows(notices.path_of(report.run_dir, f"unread_{agent}-a")) if "sent" in r]
    print(
        f"\n  {agent}: {row['stop']} rounds={row.get('rounds')} answer_rounds={row.get('answer_rounds')}"
        f" round_errors={row.get('round_errors')} output={output} sent={[r['sent'] for r in sent]} cost={row.get('cost_usd')}"
    )
    assert report.ok, report.failed
    assert [r["sent"] for r in sent] == [notices.NO_READER]
    assert output.get("word") == "none", output
