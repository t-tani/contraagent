"""contraagent's own hooks, which hand a running task's coding agent the notices sent to the
task (`runs.notices`), in each coding agent's own form.

`PLUGIN` is a plugin directory that every launch with tools loads after its task's plugins,
so each coding agent finds its part where it finds a plugin's hooks:

    claude    hooks/hooks.json: `PostToolBatch` (after a turn's tool calls, before the next
              model call) and `Stop`, each answering `additionalContext`, which the model reads
              as a system reminder; at `Stop` it keeps the agent working
    codex     codex/hooks.json: `PostToolUse`, answering `additionalContext`, and `Stop`,
              answering `{"decision": "block"}`, which keeps the agent working
    omp, pi   omp/index.ts, pi/index.ts: a steering message (`sendUserMessage`) after a tool
              call and at a turn's end, which the model reads before its next call
    opencode  opencode/index.js: a message of the session (`promptAsync`) after a tool call
              and after a text the model finished, before the session goes idle

agy runs no hook of a plugin but through the bridge, so its backend gives the launch's
`hooks.json` two handlers of its own (`agy_handlers`): `PreInvocation`, before each model
call, answering a system message, and `Stop`, answering `{"decision": "continue"}`.

Every hook runs `notice.py` first, which reads nothing of contraagent while the task was sent
no notice. Each form was checked live on each coding agent: a notice that arrives during a
turn reaches the model at its next call, once, and keeps an agent that would stop working.
"""

from __future__ import annotations

import json
from pathlib import Path

#: The plugin directory of contraagent's own notice hooks.
PLUGIN = Path(__file__).parent
#: What every one of them runs first, `python -I -S notice.py POINT AGENT`.
SCRIPT = PLUGIN / "notice.py"
#: The forms `contraagent notice take` answers in: an agent's hook protocol, or the words alone.
FORMS = ("claude", "codex", "agy", "text")


def answer(form: str, point: str, words: str) -> str:
    """What a hook prints to hand its coding agent `words` at `point` (`turn` or `final`),
    in `form`; '' when there are none."""
    if not words:
        return ""
    if form == "text":
        return words
    if form == "agy":
        if point == "final":
            return json.dumps({"decision": "continue", "reason": words})
        return json.dumps({"injectSteps": [{"systemMessage": {"systemMessage": words}}]})
    if form == "codex" and point == "final":
        return json.dumps({"decision": "block", "reason": words})
    event = {"claude": "PostToolBatch", "codex": "PostToolUse"}[form] if point != "final" else "Stop"
    return json.dumps({"hookSpecificOutput": {"hookEventName": event, "additionalContext": words}})


def agy_handlers(python: str, command_line) -> dict[str, list[dict]]:
    """The two handlers agy's `hooks.json` gets for notices, by event: each runs `notice.py`
    with `python`, as `command_line` writes a command for agy's shell."""

    def handler(point: str) -> dict:
        return {"type": "command", "command": command_line([python, "-I", "-S", str(SCRIPT), point, "agy"]), "timeout": 30}

    return {"PreInvocation": [handler("turn")], "Stop": [handler("final")]}
