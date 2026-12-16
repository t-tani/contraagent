"""Record one launch of the installed opencode into `tests/fixtures/opencode/<version>/json.jsonl`.

    uv run python tests/fixtures/opencode/record.py     # GPT-5.6 Luna, through opencode's own OpenAI login
    uv run python tests/fixtures/opencode/record.py task    # into `task.jsonl`
    CONTRAAGENT_OPENCODE_MODEL=provider/model uv run python tests/fixtures/opencode/record.py

The same prompt every time: read a file, run `echo hi`, reply "done". The `task` scenario has
the launch run one subagent (opencode's `task` tool) that answers one word, then reply "done";
recorded on opencode 1.19.0. Long strings are cut and local paths replaced, so a recording
holds the wire's shape, not its content.
`tests/test_opencode_wire.py` reads every recording; `tests/live/test_live_agents.py` records
into a temporary directory, on its own opencode model, and reads that.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

from contraagent.backends import Launch, OpencodeBackend
from contraagent.config import Limits

PROMPT = (
    "Do these two steps, one tool call each: 1) read the file note.txt; 2) run the shell command `echo hi`. "
    "Then reply with the single word done."
)
#: Each scenario's prompt, by the name of the file it records into (`<name>.jsonl`).
SCENARIOS = {
    "json": PROMPT,
    "task": (
        "Call the task tool exactly once, with subagent_type general, description `answer`, and the prompt "
        "`Reply with the single word yes. Use no tool.` Then reply with the single word done."
    ),
}
MODEL = os.environ.get("CONTRAAGENT_OPENCODE_MODEL", "openai/gpt-5.6-luna")


def record(cwd: Path, model: str = MODEL, prompt: str = PROMPT) -> list[dict]:
    """The events of one launch of `prompt` on `model`, as opencode printed them."""
    (cwd / "note.txt").write_text("The retry queue holds failed jobs.\n", encoding="utf-8", newline="\n")
    launch = Launch(prompt=prompt, label="rec", model=model, cwd=cwd, limits=Limits(timeout_s=180, max_turns=8))
    backend = OpencodeBackend()
    out = subprocess.run(backend.argv(launch), cwd=cwd, env=backend.env(launch), capture_output=True, timeout=200).stdout
    return [json.loads(line) for line in out.splitlines() if line.strip().startswith(b"{")]


def slim(value, cwd: str):
    """Long strings cut at 160 characters, the working directory and home replaced."""
    if isinstance(value, dict):
        return {k: slim(v, cwd) for k, v in value.items()}
    if isinstance(value, list):
        return [slim(v, cwd) for v in value]
    if isinstance(value, str):
        value = value.replace(cwd, "/work").replace(cwd.lstrip("/"), "work").replace(str(Path.home()), "/home/user")
        return value if len(value) <= 160 else value[:160] + "…"
    return value


def main() -> int:
    scenario = sys.argv[1] if len(sys.argv) > 1 else "json"
    version = subprocess.run(["opencode", "--version"], capture_output=True, text=True, encoding="utf-8").stdout.strip()
    target = Path(__file__).parent / version
    target.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        cwd = str(Path(tmp).resolve())
        events = record(Path(cwd), prompt=SCENARIOS[scenario])
        (target / f"{scenario}.jsonl").write_text(
            "".join(json.dumps(slim(e, cwd), ensure_ascii=False) + "\n" for e in events), encoding="utf-8", newline="\n"
        )
    print(f"recorded opencode {version} into {target / f'{scenario}.jsonl'}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
