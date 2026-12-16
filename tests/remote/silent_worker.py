"""A worker for the tests that says hello and then answers nothing (`silent`), or writes a frame
that does not read (`garbage`)."""

import json
import sys
from importlib.metadata import version

hello = json.loads(sys.stdin.buffer.readline())
answer = {"t": "hello", "protocol": hello["protocol"], "version": version("contraagent"), "workspaces": "/nowhere"}
sys.stdout.buffer.write(json.dumps(answer).encode() + b"\n")
sys.stdout.buffer.flush()
for line in sys.stdin.buffer:
    if sys.argv[1] == "garbage" and json.loads(line).get("t") == "launch":
        sys.stdout.buffer.write(b"not json\n")
        sys.stdout.buffer.flush()
