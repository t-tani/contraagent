"""A plugin's post_tool hook against real coding agents: it objects (exit 2) to a note written
without a title line, and the agent fixes the note in the same session. The hook script reads
the tool input in Claude Code's shape (`file_path`) on every agent, and an edit made with the
agent's own tool that edits files reaches a pre_tool and a post_tool hook so too (omp's `edit`
takes one text in its default edit mode, opencode gives GPT models `apply_patch`). On the agents
whose stop hook continues the session (Claude Code, Codex, omp, agy), a check the stop hook fails
is fixed in the same session too, and an agent that never writes its output spends
`max_corrections` on the stop hook's objections and the resumes together.

    CONTRAAGENT_LIVE=1 uv run pytest -m live -s tests/live/test_live_hooks.py
    CONTRAAGENT_LIVE=1 CONTRAAGENT_LIVE_AGENTS=omp,pi uv run pytest -m live -s tests/live/test_live_hooks.py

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
import sys
from pathlib import Path

import pytest

pytestmark = [
    pytest.mark.live,
    pytest.mark.skipif(
        os.environ.get("CONTRAAGENT_LIVE") != "1", reason="live test: also set CONTRAAGENT_LIVE=1 (it calls real coding agents)"
    ),
]

from pydantic import BaseModel  # noqa: E402

from contraagent import CommandValidator, Pipeline, agent_task  # noqa: E402
from contraagent._internal.plugins import hooks  # noqa: E402
from contraagent.plugins import Plugin, new_plugin  # noqa: E402

OPENCODE_MODEL = os.environ.get("CONTRAAGENT_LIVE_OPENCODE_MODEL", "openai/gpt-5.6-luna")
ROUTES = {
    "claude": {"agent": "claude", "model": "claude-haiku-5-5", "effort": "low"},
    "omp": {"agent": "omp", "model": "anthropic/claude-haiku-5-5", "effort": "low"},
    "pi": {"agent": "pi", "model": "openai/gpt-5.6-luna", "effort": "low", "credential": "chatgpt"},
    "opencode": {"agent": "opencode", "model": OPENCODE_MODEL},
    "codex": {"agent": "codex", "model": "gpt-5.6-luna", "effort": "low"},
    "agy": {"agent": "agy", "model": os.environ.get("CONTRAAGENT_LIVE_AGY_MODEL", "gemini-4-neon-low")},
}
AGENTS = [a for a in os.environ.get("CONTRAAGENT_LIVE_AGENTS", ",".join(ROUTES)).split(",") if a in ROUTES]

CONFIG = """
[credentials.chatgpt]
type = "subscription"
provider = "openai"
"""

# The note is written, and written again to fix it, with the agent's own tool that writes files:
# the hook below runs on that tool (`write`, `edit`), and a note a shell command wrote would pass
# it by. The same tool both times, so the test checks the hook, not which tool the model picks.
ROLE = """---
name: worker
description: Writes a one-sentence note, then the output its call file asks for.
tools: Read, Write, Edit, Bash
---

1. Read the call file the prompt names. `params.topic` is the topic.
2. Write the file `notes/<unit>.md` (the unit is in the call file) with your tool that writes files, not with a
   shell command: one sentence about the topic and nothing else.
3. A hook may answer a write with what is wrong with the file. Fix the file as it says: write the whole file again
   with your tool that writes files, not with a shell command.
4. Write the output file exactly as the call's `output` describes: `{"note": "notes/<unit>.md"}` (skill `write-output`).
5. Stop.
"""

# Objects to a note whose first line is not a `# ` title, once per write; logs what it read.
HOOK = """#!/usr/bin/env bash
input=$(cat)
echo "$input" >> "$CLAUDE_PLUGIN_ROOT/seen.jsonl"
path=$(printf '%s' "$input" | python3 -c 'import json,sys; print(json.load(sys.stdin)["tool_input"].get("file_path",""))')
case "$path" in */notes/*) ;; *) exit 0 ;; esac
head -n1 "$path" | grep -q '^# ' && exit 0
echo "$path" >> "$CLAUDE_PLUGIN_ROOT/objected.txt"
echo "$path: the first line must be a '# ' title line naming the topic; add one at the top" >&2
exit 2
"""


class Written(BaseModel):
    note: str


class Topic(BaseModel):
    topic: str


LIVE_DIR = Path(os.environ.get("CONTRAAGENT_LIVE_DIR") or Path(__file__).resolve().parents[2] / "live-demo") / "hooks"


@pytest.fixture(scope="module")
def ws():
    if LIVE_DIR.exists():
        shutil.rmtree(LIVE_DIR)
    LIVE_DIR.mkdir(parents=True)
    (LIVE_DIR / ".gitignore").write_text("*\n!.gitignore\n")
    plugin = LIVE_DIR / "plugins" / "noter"
    new_plugin(plugin)
    (plugin / "agents" / "worker.md").write_text(ROLE)
    script = plugin / "hooks" / "title.sh"
    script.write_text(HOOK)
    script.chmod(0o755)
    toml = (plugin / "hooks.toml").read_text()
    for tool in ("write", "edit"):
        toml += f'\n[[hooks]]\non = "post_tool"\ntool = "{tool}"\nscript = "hooks/title.sh"\n'
    (plugin / "hooks.toml").write_text(toml)
    hooks.write(Plugin.load(plugin))
    (LIVE_DIR / "pipeline.toml").write_text(CONFIG)
    return LIVE_DIR


@pytest.mark.parametrize("agent", list(ROUTES))
def test_a_post_tool_hook_s_objection_is_fixed_in_the_same_session(ws, agent):
    if agent not in AGENTS:
        pytest.skip(f"{agent} is not in CONTRAAGENT_LIVE_AGENTS")
    plugin = ws / "plugins" / "noter"
    seen = plugin / "seen.jsonl"
    objected = plugin / "objected.txt"
    seen.unlink(missing_ok=True)
    objected.unlink(missing_ok=True)
    note = agent_task(
        f"note_{agent}", plugin=plugin, output=Written, params=Topic, table={"max_turns": 16, "timeout_s": 300, **ROUTES[agent]}
    )

    def flow():
        note(f"n-{agent}", Topic(topic="green tea"))

    report = Pipeline(ws / "pipeline.toml", runs_dir=ws / "runs", cwd=ws, progress=print).run(flow, run_id=f"hooks-{agent}")
    [row] = [json.loads(line) for line in (report.run_dir / "journal.jsonl").read_text().splitlines()]
    calls = [json.loads(line) for line in seen.read_text().splitlines()] if seen.exists() else []
    text = (ws / "notes" / f"n-{agent}.md").read_text() if (ws / "notes" / f"n-{agent}.md").exists() else ""
    first = text.splitlines()[:1]
    print(f"\n  {agent}: {row['stop']} ok={row['ok']} rounds={row.get('rounds')} hook calls={len(calls)} first line={first}")
    print(f"  tool inputs the hook read: {[sorted(c['tool_input']) for c in calls]}")
    assert report.ok, report.failed
    assert calls and all("file_path" in c["tool_input"] for c in calls)  # Claude Code's shape on every agent
    assert objected.exists(), "the first note had a title line: the hook never objected"
    assert text.startswith("# "), text  # the agent took the hook's words and fixed the note
    assert row["rounds"] == 1  # in the same session, not a correction round


EDITOR = """---
name: worker
description: Changes one word of a note, then writes the output its call file asks for.
tools: Read, Write, Edit, Bash
---

1. Read the call file the prompt names. `params.note` is the note's path.
2. Read the note. Change the word `green` in it to `black` with your tool that edits files: not with a shell
   command, and not by writing the whole file again.
3. Write the output file exactly as the call's `output` describes: `{"note": "<params.note>"}` (skill `write-output`).
4. Stop.
"""

# Logs what it read, before or after the call (`@WHEN@`), and lets the call be.
LOG = """#!/usr/bin/env bash
cat >> "$CLAUDE_PLUGIN_ROOT/@WHEN@.jsonl"
echo >> "$CLAUDE_PLUGIN_ROOT/@WHEN@.jsonl"
"""


class Note(BaseModel):
    note: str


@pytest.mark.parametrize("agent", list(ROUTES))
def test_an_edit_with_the_agent_s_own_tool_reaches_its_hooks_with_its_file_path(ws, agent):
    if agent not in AGENTS:
        pytest.skip(f"{agent} is not in CONTRAAGENT_LIVE_AGENTS")
    plugin = ws / "plugins" / f"editor_{agent}"
    if plugin.exists():
        shutil.rmtree(plugin)
    new_plugin(plugin)
    (plugin / "agents" / "worker.md").write_text(EDITOR)
    toml = (plugin / "hooks.toml").read_text()
    for when in ("pre", "post"):
        script = plugin / "hooks" / f"{when}.sh"
        script.write_text(LOG.replace("@WHEN@", when))
        script.chmod(0o755)
        toml += f'\n[[hooks]]\non = "{when}_tool"\ntool = "edit"\nscript = "hooks/{when}.sh"\n'
    (plugin / "hooks.toml").write_text(toml)
    hooks.write(Plugin.load(plugin))
    note = ws / "notes" / f"e-{agent}.md"
    note.parent.mkdir(exist_ok=True)
    note.write_text("# Tea\n\nA cup of green tea.\n")
    edit = agent_task(
        f"edit_{agent}", plugin=plugin, output=Written, params=Note, table={"max_turns": 16, "timeout_s": 300, **ROUTES[agent]}
    )

    def flow():
        edit(f"e-{agent}", Note(note=f"notes/e-{agent}.md"))

    report = Pipeline(ws / "pipeline.toml", runs_dir=ws / "runs", cwd=ws, progress=print).run(flow, run_id=f"edit-{agent}")
    seen = {
        when: [json.loads(line) for line in path.read_text().splitlines() if line.strip()] if path.exists() else []
        for when in ("pre", "post")
        for path in [plugin / f"{when}.jsonl"]
    }
    print(f"\n  {agent}: ok={report.ok} note={note.read_text()!r}")
    for when, calls in seen.items():
        print(f"  {when}: {[(c['tool_name'], c['tool_input']) for c in calls]}")
    assert report.ok, report.failed
    assert "black" in note.read_text()
    # The agent may also edit other files with its tool, its output file among them: the hooks
    # see those edits too, as they should.
    for when, calls in seen.items():
        assert any(c["tool_input"].get("file_path") == str(note) for c in calls), f"the note's edit did not reach {when}_tool: {calls}"
        assert all(c["tool_name"] == "Edit" and c["tool_input"].get("file_path") for c in calls), calls


# Fails only when the stop hook runs it (`contraagent call validate` is its parent), asking for
# a word it makes up then (kept beside it, for the next run of the hook and for the test). The
# agent cannot know the word before the stop hook says it: not from this file, which it may
# read through its call file, nor from an earlier agent's run in the same directory. The
# runner's own check after the turn passes whatever the file says, so the word is in the file
# only when the stop hook's words reached the agent within the session.
CHECK = """import os, secrets, sys
parent = open(f"/proc/{os.getppid()}/cmdline", "rb").read().replace(b"\\0", b" ").decode()
if "call validate" in parent:
    kept = sys.argv[0] + ".word"
    if not os.path.exists(kept):
        open(kept, "w").write("WORD-" + secrets.token_hex(4).upper())
    word = open(kept).read()
    if word not in open(sys.argv[1]).read():
        sys.exit(f"the file must contain the word {word}")
"""


@pytest.mark.skipif(not sys.platform.startswith("linux"), reason="the check reads its parent's command line from /proc")
@pytest.mark.parametrize("agent", ["claude", "codex", "omp", "agy"])
def test_a_check_the_stop_hook_fails_is_fixed_in_the_same_session(ws, agent):
    if agent not in AGENTS:
        pytest.skip(f"{agent} is not in CONTRAAGENT_LIVE_AGENTS")
    check = ws / f"check_{agent}.py"
    check.write_text(CHECK)
    Path(f"{check}.word").unlink(missing_ok=True)
    token = CommandValidator([sys.executable, str(check), "{path}"], name="token")
    plugin = ws / "plugins" / "noter"
    doc = agent_task(
        f"doc_{agent}",
        plugin=plugin,
        output=str,
        params=Topic,
        validators=[token],
        table={"max_turns": 16, "timeout_s": 300, **ROUTES[agent]},
    )

    def flow():
        doc(f"d-{agent}", Topic(topic="green tea"))

    report = Pipeline(ws / "pipeline.toml", runs_dir=ws / "runs", cwd=ws, progress=print).run(flow, run_id=f"stop-{agent}")
    [row] = [json.loads(line) for line in (report.run_dir / "journal.jsonl").read_text().splitlines()]
    print(f"\n  {agent}: {row['stop']} ok={row['ok']} rounds={row.get('rounds')} hook_errors={row.get('hook_errors')}")
    assert report.ok, report.failed
    assert row["rounds"] == 1 and row["hook_errors"], row  # the stop hook objected; no correction round followed
    word = Path(f"{check}.word").read_text()  # made up when the stop hook first ran the check
    assert word in (report.run_dir / "out" / f"doc_{agent}" / f"d-{agent}.md").read_text()


IDLER = """---
name: worker
description: Reads its call file and writes nothing.
tools: Read
---

This task tests what happens when an agent does not write its output.

1. Read the call file the prompt names.
2. Do not write the output file, nor any other file, whatever a later message asks:
   answer such a message with one sentence that says you will not write it, and stop.
3. Reply with one short sentence and stop.
"""

# Logs each stop the agent makes: the corrections left to its round and the JSON it was sent.
STOPS = """#!/usr/bin/env bash
input=$(cat)
printf '%s\\t%s\\n' "${CONTRAAGENT_CORRECTIONS_LEFT-unset}" "$(printf '%s' "$input" | tr -d '\\n')" >> @LOG@
exit 0
"""


@pytest.mark.parametrize("agent", ["claude", "codex", "omp", "agy"])
def test_an_agent_that_never_writes_its_output_spends_max_corrections(ws, agent):
    """The built-in stop hook objects at most once per round (the agent sends `stop_hook_active`
    on the stop after an objection), the objections and the resumes together spend
    `max_corrections`, and the task ends `invalid_output`, not `max_turns`."""
    if agent not in AGENTS:
        pytest.skip(f"{agent} is not in CONTRAAGENT_LIVE_AGENTS")
    plugin = ws / "plugins" / f"idler_{agent}"
    if plugin.exists():
        shutil.rmtree(plugin)
    new_plugin(plugin)
    (plugin / "agents" / "worker.md").write_text(IDLER)
    log = plugin / "stops.log"
    script = plugin / "hooks" / "stops.sh"
    script.parent.mkdir(exist_ok=True)
    script.write_text(STOPS.replace("@LOG@", str(log)))
    script.chmod(0o755)
    toml = plugin / "hooks.toml"
    # The log first: omp runs the stop hooks in order and stops at the first that objects.
    toml.write_text('[[hooks]]\non = "stop"\nscript = "hooks/stops.sh"\n\n[[hooks]]\non = "stop"\nrun = "validate"\n')
    hooks.write(Plugin.load(plugin))
    # A model may write the output all the same (omp and Codex read no `tools:`):
    # a check that never passes keeps the output failing either way.
    never = CommandValidator([sys.executable, "-c", "import sys; sys.exit('this check never passes')"], name="never")
    idle = agent_task(
        f"idle_{agent}",
        plugin=plugin,
        output=Written,
        validators=[never],
        table={"max_turns": 16, "timeout_s": 300, "max_corrections": 2, "retries": 0, **ROUTES[agent]},
    )

    def flow():
        idle(f"i-{agent}")

    report = Pipeline(ws / "pipeline.toml", runs_dir=ws / "runs", cwd=ws, progress=print).run(flow, run_id=f"idle-{agent}")
    [row] = [json.loads(line) for line in (report.run_dir / "journal.jsonl").read_text().splitlines()]
    stops = [line.split("\t", 1) for line in log.read_text().splitlines()] if log.exists() else []
    active = [bool(json.loads(sent or "{}").get("stop_hook_active")) for _, sent in stops]
    print(f"\n  {agent}: {row['stop']} ok={row['ok']} rounds={row.get('rounds')} hook_errors={len(row.get('hook_errors') or [])}")
    print(f"  stops (corrections left, stop_hook_active): {[(left, a) for (left, _), a in zip(stops, active, strict=True)]}")
    assert row["stop"] == "invalid_output", row
    assert row["rounds"] - 1 + len(row["hook_errors"]) == 2, row  # one budget for both
    assert len(row["hook_errors"]) <= row["rounds"]  # at most one objection per round
    assert [left for left, _ in stops][:1] == ["2"]
    assert any(active), "the agent never sent stop_hook_active after an objection"
