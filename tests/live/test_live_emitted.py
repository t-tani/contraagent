"""Rows a task emits while it runs, and a notice of flow code, against real coding agents.

The first test has the agent emit three rows through the `emit` tool of contraagent's own MCP
server, in order, and the flow read them with `async for` while the task runs. The row model
holds a nested model and an enum, so its JSON schema has `$defs` and `$ref`: each coding agent
must take that schema as the tool's input. The second test has the flow read the first row and
send the running task a notice (`Pending.notify`) that asks it to emit no more rows and gives it
a word to write, which only the notice gives (the agent is handed it at its next turn, so how many
rows it emitted first depends on how it groups its tool calls); the journal row then says flow code notified the
task, so a resume would run it again.

    CONTRAAGENT_LIVE=1 uv run pytest -m live -n0 -s tests/live/test_live_emitted.py
    CONTRAAGENT_LIVE=1 CONTRAAGENT_LIVE_AGENTS=codex,agy uv run pytest -m live -n0 -s tests/live/test_live_emitted.py

The routes are those of `test_live_notices.py`.
"""

import enum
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

from contraagent import Pipeline, agent_task  # noqa: E402
from contraagent._internal.plugins import hooks  # noqa: E402
from contraagent._internal.runs import emitted  # noqa: E402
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

COUNTER = """---
name: worker
description: Emits the rows its call file asks for through the emit tool, then writes its output.
tools: Read, Write, Bash, mcp__contraagent__emit
---

1. Read the call file the prompt names.
2. Emit three rows through the `emit` tool of the MCP server `contraagent`, one call for each row,
   one after another: n = 1, 2 and 3, in that order. A row's `parity` is `odd` or `even` as its `n`
   is, and its `tag` is an object whose `text` is `row-` followed by `n` (`row-1`, ...).
3. Write the output file exactly as the call's `output` describes: `count` is how many rows you
   emitted, and `word` is `done`.
4. Stop.
"""

SLOW = """---
name: worker
description: Emits rows with a pause between them, then writes its output.
tools: Read, Write, Bash, mcp__contraagent__emit
---

1. Read the call file the prompt names.
2. For n = 1, 2, 3, in that order: emit the row through the `emit` tool of the MCP server
   `contraagent` (its `parity` is `odd` or `even` as `n` is, its `tag` an object whose `text` is
   `row-` followed by `n`), then run the shell command `sleep 8` as its own tool call.
3. Write the output file exactly as the call's `output` describes: `count` is how many rows you
   emitted, and `word` is `done`, unless a notice gave you another word.
4. Stop.
"""

NOTICE = "Emit no more rows. Write the output now: count is how many rows you emitted, and word is STOPPED-7719."


class Parity(enum.StrEnum):
    odd = "odd"
    even = "even"


class Tag(BaseModel):
    text: str


class Item(BaseModel):
    n: int
    parity: Parity
    tag: Tag


class Count(BaseModel):
    count: int
    word: str


LIVE_DIR = Path(os.environ.get("CONTRAAGENT_LIVE_DIR") or Path(__file__).resolve().parents[2] / "live-demo") / "emitted"


@pytest.fixture(scope="module")
def ws():
    if LIVE_DIR.exists():
        shutil.rmtree(LIVE_DIR)
    LIVE_DIR.mkdir(parents=True)
    (LIVE_DIR / ".gitignore").write_text("*\n!.gitignore\n")
    for name, role in (("counter", COUNTER), ("slow", SLOW)):
        plugin = LIVE_DIR / "plugins" / name
        new_plugin(plugin)
        (plugin / "agents" / "worker.md").write_text(role)  # the role new_plugin made
        hooks.write(Plugin.load(plugin))
    (LIVE_DIR / "pipeline.toml").write_text(CONFIG)
    return LIVE_DIR


def journal(run_dir: Path) -> list[dict]:
    return [json.loads(line) for line in (run_dir / "journal.jsonl").read_text().splitlines()]


@pytest.mark.parametrize("agent", list(ROUTES))
def test_the_rows_an_agent_emits_reach_the_flow_in_order_while_it_runs(ws, agent):
    if agent not in AGENTS:
        pytest.skip(f"{agent} is not in CONTRAAGENT_LIVE_AGENTS")
    count = agent_task(
        f"count_{agent}", plugin=ws / "plugins" / "counter", output=Count, emits=Item, max_emitted=10,
        max_turns=16, timeout_s=300, retries=0, **ROUTES[agent],
    )  # fmt: skip
    got: list[tuple[int, str, str]] = []

    async def flow() -> Count:
        pending = count("c")
        async for row in pending.emitted():
            got.append((row.n, row.parity.value, row.tag.text))
        return await pending

    report = Pipeline(ws / "pipeline.toml", runs_dir=ws / "runs", cwd=ws, log=print).run(flow, run_id=f"emitted-{agent}")
    [row] = journal(report.run_dir)
    log = emitted.path_of(report.run_dir, f"count_{agent}-c")
    print(f"\n  {agent}: {row['stop']} rounds={row.get('rounds')} got={got} life={row.get('emitted_life')}")
    assert report.ok, report.failed
    assert got == [(1, "odd", "row-1"), (2, "even", "row-2"), (3, "odd", "row-3")], got
    assert row["emitted_life"] == 0 and emitted.count_of(log, 0) == 3


@pytest.mark.parametrize("agent", list(ROUTES))
def test_a_notice_of_flow_code_stops_the_rows_and_the_journal_says_so(ws, agent):
    if agent not in AGENTS:
        pytest.skip(f"{agent} is not in CONTRAAGENT_LIVE_AGENTS")
    slow = agent_task(
        f"slow_{agent}", plugin=ws / "plugins" / "slow", output=Count, emits=Item, max_emitted=10,
        max_turns=20, timeout_s=300, retries=0, **ROUTES[agent],
    )  # fmt: skip
    got: list[int] = []

    async def flow() -> Count:
        pending = slow("s")
        async for row in pending.emitted():
            got.append(row.n)
            if row.n == 1:
                pending.notify(NOTICE)
        return await pending

    report = Pipeline(ws / "pipeline.toml", runs_dir=ws / "runs", cwd=ws, log=print).run(flow, run_id=f"steer-{agent}")
    [row] = journal(report.run_dir)
    out = report.run_dir / "out" / f"slow_{agent}" / "s.json"
    output = json.loads(out.read_text()) if out.exists() else {}
    print(f"\n  {agent}: {row['stop']} rounds={row.get('rounds')} got={got} output={output} notified={row.get('notified')}")
    assert report.ok, report.failed
    assert output.get("word") == "STOPPED-7719", output  # only the notice gives the word
    assert got[:1] == [1], got  # handed at its next turn: the rows before it depend on how it groups its tool calls
    assert output.get("count") == len(got), (output, got)
    assert row["notified"] is True
