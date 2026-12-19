"""Record one launch of the installed omp on each wire into `tests/fixtures/omp/<version>/`.

    uv run python tests/fixtures/omp/record.py [json] [rpc] [stop] [task] [background]   # a few cents

The same prompt every time on `json` and `rpc`: read a file, run `echo hi`, one
`web_search`, reply "done". `stop` is one `--mode json` launch whose plugin's stop hook
objects once and whose task denies `Bash(rm:*)` (`STOP_PROMPT`). `task` and `background` are
`--mode json` launches that run one subagent through omp's `task` tool, which answers one
word: `task` on a project agent that blocks (`AGENT`), so the call's result comes when the
subagent is done, and `background` on omp's own `task` agent, which `-p` runs in the
background (`details.async`), on the model the user's omp settings give the `task` role
(recorded on omp 19.6.0). Long strings are cut and
local paths replaced, so a recording holds the wire's shape, not its content. `tests/test_omp_wire.py` reads every recording;
`tests/live/test_live_agents.py` records into a temporary directory and reads that.
"""

from __future__ import annotations

import json
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

from contraagent._internal.backends.omp import rpc
from contraagent.backends import Launch, OmpBackend, OmpRpcBackend
from contraagent.config import Limits

PROMPT = (
    "Do these three steps, one tool call each: 1) read the file note.txt; 2) run the shell command `echo hi`; "
    '3) call web_search once with the query "oh-my-pi coding agent". Then reply with the single word done.'
)
MODEL = "anthropic/claude-haiku-5-5"


def record(cwd: Path) -> dict[str, list[dict]]:
    """Both wires' events of one launch each, as omp sent them."""
    (cwd / "note.txt").write_text("The retry queue holds failed jobs.\n", encoding="utf-8", newline="\n")
    launch = Launch(prompt=PROMPT, label="rec", model=MODEL, cwd=cwd, limits=Limits(timeout_s=180, max_turns=8))
    backend = OmpBackend()
    out = subprocess.run(backend.argv(launch), cwd=cwd, env=backend.env(launch), capture_output=True, timeout=200).stdout
    lines = [json.loads(line) for line in out.splitlines() if line.strip().startswith(b"{")]
    frames: list[dict] = []
    feed = rpc.RpcReader.feed

    def keep(self, frame):
        frames.append(frame)
        return feed(self, frame)

    rpc.RpcReader.feed = keep  # type: ignore[method-assign]
    try:
        OmpRpcBackend().run(launch)
    finally:
        rpc.RpcReader.feed = feed  # type: ignore[method-assign]
    return {"json": lines, "rpc": frames}


#: The prompt of the stop hook's recording: the plugin's stop hook objects once, and the task
#: denies `Bash(rm:*)`, so the recording holds a continued session and a blocked call.
STOP_PROMPT = "Write the word APPLE to the file out.txt, then run the shell command `rm -f none.txt`, then reply with the single word done."
#: The stop hook of that recording: it objects once (exit 2), as `contraagent call validate` does.
ONCE = """#!/usr/bin/env bash
if grep -q '"stop_hook_active": *true' <(cat); then exit 0; fi
echo "The output file does not pass its checks:" >&2
echo "- out.txt: must hold the word BANANA, not APPLE" >&2
exit 2
"""


def record_stop(cwd: Path) -> list[dict]:
    """The `--mode json` events of one launch whose plugin's stop hook objects once and whose
    task denies `Bash(rm:*)`: the plugin is rendered for omp (`omp/index.ts`, `omp/hooks.json`)."""
    from contraagent._internal.plugins import hooks
    from contraagent._internal.plugins.plugin import Plugin
    from contraagent._internal.plugins.scaffold import new_plugin

    plug = cwd / "plug"
    new_plugin(plug, "rec")
    (plug / "hooks.toml").write_text('[[hooks]]\non = "stop"\nscript = "hooks/once.sh"\n', encoding="utf-8", newline="\n")
    script = plug / "hooks" / "once.sh"
    script.write_text(ONCE, encoding="utf-8", newline="\n")
    script.chmod(0o755)
    hooks.write(Plugin.load(plug), ["omp"])
    limits = Limits(timeout_s=180, max_turns=8, disallowed_tools=("Bash(rm:*)",))
    launch = Launch(prompt=STOP_PROMPT, label="rec", model=MODEL, cwd=cwd, plugin_dirs=(str(plug),), limits=limits)
    backend = OmpBackend()
    out = subprocess.run(backend.argv(launch), cwd=cwd, env=backend.env(launch), capture_output=True, timeout=200).stdout
    return [json.loads(line) for line in out.splitlines() if line.strip().startswith(b"{")]


#: The prompt of the background subagent's recording: one `task` call on omp's own `task` agent.
BACKGROUND_PROMPT = (
    "Call the task tool exactly once, with one task whose assignment is `Reply with the single word yes. "
    "Use no tool.` Then reply with the single word done."
)
#: The project agent of the inline subagent's recording (`.omp/agents/answer.md`): it blocks,
#: so omp runs it in the `task` call, on the recording's model.
AGENT = f"""---
name: answer
description: Answers with one word.
model: {MODEL}
blocking: true
---
Reply with the single word the assignment asks for. Use no tool.
"""
TASK_PROMPT = (
    "Call the task tool exactly once, with one task for the agent `answer` whose assignment is "
    "`Reply with the single word yes.` Then reply with the single word done."
)


def record_json(cwd: Path, prompt: str) -> list[dict]:
    """The `--mode json` events of one launch of `prompt`."""
    launch = Launch(prompt=prompt, label="rec", model=MODEL, cwd=cwd, limits=Limits(timeout_s=180, max_turns=8))
    backend = OmpBackend()
    out = subprocess.run(backend.argv(launch), cwd=cwd, env=backend.env(launch), capture_output=True, timeout=200).stdout
    return [json.loads(line) for line in out.splitlines() if line.strip().startswith(b"{")]


#: The keys whose values name a provider, or a model by its provider (`<provider>/<model>`).
MODEL_KEYS = frozenset({"provider", "model", "resolvedModel", "resolvedModelIdentity", "modelOverride"})


def local_providers(events: list[dict], omp: bytes) -> dict[str, str]:
    """The providers `events` name that omp does not ship (a name of this machine's own
    configuration: no string of the omp executable, `omp`), each with the name that stands for
    it in a recording: the longest provider omp ships that its name starts with (`anthropic`
    for `anthropic-team`), else `custom`."""
    names: set[str] = set()

    def walk(value) -> None:
        if isinstance(value, dict):
            for k, v in value.items():
                if k in MODEL_KEYS and isinstance(v, str) and ("/" in v or k == "provider"):
                    names.add(v.split("/", 1)[0])
                walk(v)
        elif isinstance(value, list):
            for v in value:
                walk(v)
        elif isinstance(value, str):
            names.update(re.findall(r'model="([a-z0-9-]+)/', value))

    walk(events)

    def shipped(name: str) -> bool:
        return f'"{name}"'.encode() in omp

    out = {}
    for name in sorted(n for n in names if n and not shipped(n)):
        parts = name.split("-")
        prefixes = ("-".join(parts[:i]) for i in range(len(parts) - 1, 0, -1))
        out[name] = next((p for p in prefixes if shipped(p)), "custom")
    return out


def slim(value, cwd: str, providers: dict[str, str] | None = None):
    """Long strings cut at 160 characters, the working directory and home replaced, and the
    names of `providers` (`local_providers`) replaced by theirs."""
    if isinstance(value, dict):
        return {k: slim(v, cwd, providers) for k, v in value.items()}
    if isinstance(value, list):
        return [slim(v, cwd, providers) for v in value]
    if isinstance(value, str):
        value = value.replace(cwd, "/work").replace(str(Path.home()), "/home/user")
        for name, stand in (providers or {}).items():
            value = re.sub(rf"(?<![\w-]){re.escape(name)}(?=/|$)", stand, value)
        return value if len(value) <= 160 else value[:160] + "…"
    return value


def main(wanted: list[str]) -> int:
    """Record the wires `wanted` names (`json`, `rpc`, `stop`, `task`, `background`; all by default)."""
    wanted = wanted or ["json", "rpc", "stop", "task", "background"]
    version = subprocess.run(["omp", "--version"], capture_output=True, text=True, encoding="utf-8").stdout.strip().removeprefix("omp/")
    target = Path(__file__).parent / version
    target.mkdir(exist_ok=True)
    omp = Path(shutil.which("omp") or "omp").resolve().read_bytes()
    with tempfile.TemporaryDirectory() as tmp:
        recorded = record(Path(tmp)) if {"json", "rpc"} & set(wanted) else {}
        if "stop" in wanted:
            recorded["stop"] = record_stop(Path(tmp))
        if "background" in wanted:
            recorded["background"] = record_json(Path(tmp), BACKGROUND_PROMPT)
        if "task" in wanted:
            agents = Path(tmp) / ".omp" / "agents"
            agents.mkdir(parents=True)
            (agents / "answer.md").write_text(AGENT, encoding="utf-8", newline="\n")
            recorded["task"] = record_json(Path(tmp), TASK_PROMPT)
        for wire, evs in recorded.items():
            if wire not in wanted:
                continue
            providers = local_providers(evs, omp)
            text = "".join(json.dumps(slim(e, tmp, providers), ensure_ascii=False) + "\n" for e in evs)
            (target / f"{wire}.jsonl").write_text(text, encoding="utf-8", newline="\n")
    print(f"recorded omp {version} into {target}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
