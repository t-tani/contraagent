"""Record one launch of the installed Claude Code into `tests/fixtures/claude/<version>/json.jsonl`.

    uv run python tests/fixtures/claude/record.py      # spends a fraction of a cent (Haiku)
    uv run python tests/fixtures/claude/record.py turns killed task

The same prompt every time: read a file, run `echo hi`, reply "done", on the user's own
Claude Code login (`ambient`), launched as `ClaudeBackend` launches a task. Long strings are
cut, local paths replaced and the account's ids removed, so a recording holds the wire's
shape, not its content. `tests/test_claude_wire.py` reads every recording.

Other scenarios record into files of their own (`<scenario>.jsonl`; recorded on Claude Code
2.1.347): `turns` is a launch with a `max_turns` of 1 given a task of two tool calls,
`killed` the same task asked to stop (SIGTERM to its process group, as contraagent stops a
launch) once its first response arrived, and `task` one that runs one subagent (the `Task`
tool) which answers one word.
"""

from __future__ import annotations

import json
import os
import signal
import subprocess
import sys
import tempfile
from pathlib import Path

from contraagent.backends import ClaudeBackend, Launch
from contraagent.config import Limits

PROMPT = (
    "Do these two steps, one tool call each: 1) read the file note.txt; 2) run the shell command `echo hi`. "
    "Then reply with the single word done."
)
MODEL = "claude-haiku-5-5"
#: Each scenario: its prompt, the tools it allows and its `max_turns`.
SCENARIOS: dict[str, tuple[str, tuple[str, ...], int | None]] = {
    "json": (PROMPT, ("Read", "Bash(echo:*)"), None),
    "turns": (PROMPT, ("Read", "Bash(echo:*)"), 1),
    "killed": (PROMPT, ("Read", "Bash(echo:*)"), None),
    "task": (
        "Use the Task tool exactly once, with subagent_type general-purpose and the prompt "
        "`Reply with the single word yes. Use no tool.` Then reply with the single word done.",
        ("Task",),
        None,
    ),
}


def record(cwd: Path, scenario: str = "json") -> list[dict]:
    """The events of one launch, as Claude Code printed them."""
    (cwd / "note.txt").write_text("The retry queue holds failed jobs.\n", encoding="utf-8", newline="\n")
    prompt, tools, turns = SCENARIOS[scenario]
    limits = Limits(timeout_s=180, max_turns=turns)
    launch = Launch(prompt=prompt, label="rec", model=MODEL, cwd=cwd, allowed_tools=tools, limits=limits)
    backend = ClaudeBackend()
    if scenario == "killed":
        return record_killed(backend.argv(launch), cwd, backend.env(launch))
    out = subprocess.run(
        backend.argv(launch), cwd=cwd, env=backend.env(launch), capture_output=True, stdin=subprocess.DEVNULL, timeout=200
    ).stdout
    return [json.loads(line) for line in out.splitlines() if line.strip().startswith(b"{")]


def record_killed(argv: list[str], cwd: Path, env: dict[str, str]) -> list[dict]:
    """The events of a launch asked to stop (SIGTERM to its group) once its first response came."""
    proc = subprocess.Popen(argv, cwd=cwd, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, start_new_session=True)
    assert proc.stdout is not None
    lines = []
    for line in proc.stdout:
        lines.append(line)
        if line.strip().startswith(b"{") and json.loads(line).get("type") == "assistant":
            os.killpg(proc.pid, signal.SIGTERM)
            break
    lines += proc.stdout.readlines()
    proc.wait(timeout=30)
    return [json.loads(line) for line in lines if line.strip().startswith(b"{")]


#: Where Claude Code keeps a session's temporary files (a subagent's output among them).
CLAUDE_TMP = str(Path(tempfile.gettempdir()) / f"claude-{os.getuid()}") if hasattr(os, "getuid") else "/tmp/claude"
#: Keys whose values name the account, the organization or a path of the host: replaced.
PRIVATE = frozenset({"account_uuid", "organization_uuid", "organization_id", "user_id", "email", "messaging_socket_path"})
#: Keys of `system/init` that list what the host has installed: emptied.
INSTALLED = frozenset({"skills", "slash_commands", "terminal_slash_commands", "agents", "plugins", "mcp_servers"})


def slim(value, cwd: str):
    """Long strings cut at 160 characters, the working directory (also as Claude Code names
    its folders after it), Claude Code's temporary directory and home replaced, the account's
    ids and the host's paths (`PRIVATE`) removed, what the host has installed (`INSTALLED`)
    emptied."""
    if isinstance(value, dict):
        return {k: "x" if k in PRIVATE else [] if k in INSTALLED else slim(v, cwd) for k, v in value.items()}
    if isinstance(value, list):
        return [slim(v, cwd) for v in value]
    if isinstance(value, str):
        value = value.replace(cwd.replace("/", "-"), "-work").replace(cwd, "/work").replace(CLAUDE_TMP, "/tmp/claude")
        value = value.replace(str(Path.home()), "/home/user")
        return value if len(value) <= 160 else value[:160] + "…"
    return value


def main() -> int:
    said = subprocess.run(["claude", "--version"], capture_output=True, text=True, encoding="utf-8").stdout
    version = said.split()[0]
    target = Path(__file__).parent / version
    target.mkdir(exist_ok=True)
    for scenario in sys.argv[1:] or ["json"]:
        with tempfile.TemporaryDirectory() as tmp:
            cwd = str(Path(tmp).resolve())
            events = record(Path(cwd), scenario)
            (target / f"{scenario}.jsonl").write_text(
                "".join(json.dumps(slim(e, cwd), ensure_ascii=False) + "\n" for e in events), encoding="utf-8", newline="\n"
            )
        print(f"recorded claude {version} into {target / f'{scenario}.jsonl'}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
