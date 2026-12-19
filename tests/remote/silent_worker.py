"""A worker for the tests that says hello and then answers nothing (`silent`), reads nothing more
(`deaf`: the run's writes to it wait once its pipe is full), writes a frame that does not read
(`garbage`), or at a launch reports the launch's processes with no command line and then ends it
(`ps`)."""

import json
import sys
import time
from importlib.metadata import version

hello = json.loads(sys.stdin.buffer.readline())
answer = {"t": "hello", "protocol": hello["protocol"], "version": version("contraagent"), "workspaces": "/nowhere"}
sys.stdout.buffer.write(json.dumps(answer).encode() + b"\n")
sys.stdout.buffer.flush()
if sys.argv[1] == "deaf":
    time.sleep(3600)
for line in sys.stdin.buffer:
    frame = json.loads(line)
    if sys.argv[1] == "garbage" and frame.get("t") == "launch":
        sys.stdout.buffer.write(b"not json\n")
        sys.stdout.buffer.flush()
    if sys.argv[1] == "ps" and frame.get("t") == "launch":
        processes = {"t": "ps", "launches": {str(frame["id"]): [{"pid": 1, "ppid": 0, "age_s": 1}]}}
        ended = {"t": "ended", "id": frame["id"], "stop": "launch_failed", "result": None, "files": {}}
        sys.stdout.buffer.write(json.dumps(processes).encode() + b"\n" + json.dumps(ended).encode() + b"\n")
        sys.stdout.buffer.flush()
