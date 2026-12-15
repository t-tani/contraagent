"""contraagent's notice hook: what a coding agent's hook runs at a turn's end or when the
agent would stop, `python -I -S notice.py POINT AGENT`.

It runs `python -m contraagent notice take POINT AGENT`, which hands the session
(`CONTRAAGENT_SESSION`) the notices it was not handed yet, in the agent's own form, only when
the task's notices log (`CONTRAAGENT_NOTICES`) holds one: a notice eligible in the task's
current life that the session was not handed, while that life has not ended (`pending`). The
hook reads the log itself, with the standard library alone, as `runs.notices.parse` reads it,
so a launch pays for contraagent only when a notice waits: a log exists once a notice was sent,
and also once the task was queued, ended or deferred in a run, mostly with none to hand. The
take reads the log again under its lock and hands what is pending then. A log that cannot be
read is left to the take, which says why.
"""

import json
import os
import subprocess
import sys


def pending(path: str, session: str) -> bool:
    """Whether the notices log at `path` holds a notice that `session` was not handed yet and
    that is eligible in the task's current life (a person's, or one flow code sent in that
    life, but never an answer to a question, which only the tool `ask` hands), while the
    current life has not ended. A log that cannot be read is said to hold one,
    so that the take reads it."""
    try:
        with open(path, "rb") as f:
            lines = f.read().split(b"\n")[:-1]  # its complete lines: the last one is still being written
    except FileNotFoundError:
        return False
    except OSError:
        return True
    sent: list[tuple[str, int, bool]] = []  # each notice's sender, life and whether it answers a question, by its number
    handed: set[int] = set()
    life, closed = 0, False
    for line in lines:
        try:
            row = json.loads(line.decode("utf-8", "replace"))
        except ValueError:
            continue
        if not isinstance(row, dict):
            continue
        if isinstance(row.get("sent"), str):
            sent.append(("flow" if row.get("sender") == "flow" else "person", life, row.get("answers") is not None))
        elif isinstance(row.get("handed"), list):
            if str(row.get("session", "")) == session:
                handed.update(n for n in row["handed"] if isinstance(n, int) and not isinstance(n, bool))
        elif row.get("refused") in ("ended", "full", "long") and isinstance(row.get("text"), str):
            continue  # a refused notice of flow code: never handed
        elif row.get("closed") is True:
            closed = True
        elif row.get("reopened") is True:
            life, closed = life + 1, False
    if closed:
        return False
    return any(
        number not in handed and not answer and (sender == "person" or sent_in == life)
        for number, (sender, sent_in, answer) in enumerate(sent)
    )


def main() -> int:
    sys.stdin.read()  # what the agent sends a hook: read, so that its write never fails
    log = os.environ.get("CONTRAAGENT_NOTICES", "")
    if not log or not pending(log, os.environ.get("CONTRAAGENT_SESSION", "")):
        return 0
    return subprocess.run([sys.executable, "-m", "contraagent", "notice", "take", *sys.argv[1:]], stdin=subprocess.DEVNULL).returncode


if __name__ == "__main__":
    sys.exit(main())
