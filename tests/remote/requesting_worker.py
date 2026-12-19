"""A worker for the tests that relays requests as a launch's coding agent would send them, with
none of its own: for the launch the run sends, request 1 of that launch and request 2 of a
launch it never sent; once both replies came, the launch's end; then request 3 of the ended
launch. It writes the replies it got, by their number, to the file `argv[1]`."""

import json
import sys
from importlib.metadata import version


def send(frame: dict) -> None:
    sys.stdout.buffer.write(json.dumps(frame).encode() + b"\n")
    sys.stdout.buffer.flush()


def reply() -> dict:
    """The next `reply` frame the run writes."""
    while True:
        frame = json.loads(sys.stdin.buffer.readline())
        if frame.get("t") == "reply":
            return frame


hello = json.loads(sys.stdin.buffer.readline())
send({"t": "hello", "protocol": hello["protocol"], "version": version("contraagent"), "workspaces": "/nowhere"})
got: dict[int, dict] = {}
for line in sys.stdin.buffer:
    frame = json.loads(line)
    if frame.get("t") != "launch":
        continue
    id = frame["id"]
    send({"t": "request", "id": id, "n": 1, "request": {"op": "pending", "session": "someone else's"}})
    send({"t": "request", "id": 99, "n": 2, "request": {"op": "pending"}})
    for _ in range(2):
        r = reply()
        got[r["n"]] = r["reply"]
    send({"t": "ended", "id": id, "stop": "completed", "result": None, "files": {}})
    send({"t": "request", "id": id, "n": 3, "request": {"op": "pending"}})
    r = reply()
    got[r["n"]] = r["reply"]
    with open(sys.argv[1], "w") as f:
        json.dump(got, f)
