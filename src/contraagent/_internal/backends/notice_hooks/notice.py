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

A launch on a worker has no log of the run: there the hook asks the run whether a notice waits,
through the launch's socket (`CONTRAAGENT_REQUESTS`, `remote.requests`), and the take takes
them through it too. A socket that cannot be reached is left to the take, which says why.
"""

import json
import os
import socket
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


def asked(path: str) -> bool:
    """Whether the run says that a notice waits for the launch's session, asked through the
    launch's socket at `path`: one request on a line, one reply on a line, as `platform.sockets`
    sends them; none when the run refuses the request. A socket that cannot be reached, or a reply
    that does not read, is said to hold one, so that the take says why. A worker runs on Linux
    and macOS: on Windows, no socket is reached."""
    if sys.platform == "win32":
        return True
    fd = None
    try:
        where = path
        if sys.platform == "linux" and len(os.fsencode(path)) > 107:  # longer than an address may be: through its directory
            fd = os.open(os.path.dirname(path), os.O_PATH | os.O_CLOEXEC)
            where = f"/proc/self/fd/{fd}/{os.path.basename(path)}"
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
            sock.settimeout(60)
            sock.connect(where)
            sock.sendall(b'{"op":"pending"}\n')  # its newline ends it, as `platform.sockets` writes one
            data = b""
            while b"\n" not in data:
                chunk = sock.recv(4096)
                if not chunk:
                    break
                data += chunk
        reply = json.loads(data.split(b"\n", 1)[0])
        if isinstance(reply, dict) and "refused" in reply:  # the run takes no request of the launch now: nothing to hand
            return False
        return not isinstance(reply, dict) or reply.get("pending") is not False
    except (OSError, ValueError):
        return True
    finally:
        if fd is not None:
            os.close(fd)


def main() -> int:
    sys.stdin.read()  # what the agent sends a hook: read, so that its write never fails
    relay = os.environ.get("CONTRAAGENT_REQUESTS", "")
    log = os.environ.get("CONTRAAGENT_NOTICES", "")
    if relay:
        if not asked(relay):
            return 0
    elif not log or not pending(log, os.environ.get("CONTRAAGENT_SESSION", "")):
        return 0
    return subprocess.run([sys.executable, "-m", "contraagent", "notice", "take", *sys.argv[1:]], stdin=subprocess.DEVNULL).returncode


if __name__ == "__main__":
    sys.exit(main())
