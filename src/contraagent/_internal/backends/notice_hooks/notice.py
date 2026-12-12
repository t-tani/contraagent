"""contraagent's notice hook: what a coding agent's hook runs at a turn's end or when the
agent would stop, `python -I -S notice.py POINT AGENT`.

It reads nothing of contraagent while the task was sent no notice: a task's notices log
(`CONTRAAGENT_NOTICES`) exists only once one was sent, so a launch pays for the hook only
then. Otherwise it runs `python -m contraagent notice take POINT AGENT`, which hands the
session (`CONTRAAGENT_SESSION`) the notices it was not handed yet, in the agent's own form.
"""

import os
import subprocess
import sys

sys.stdin.read()  # what the agent sends a hook: read, so that its write never fails
log = os.environ.get("CONTRAAGENT_NOTICES", "")
if not log or not os.path.isfile(log):
    sys.exit(0)
sys.exit(subprocess.run([sys.executable, "-m", "contraagent", "notice", "take", *sys.argv[1:]], stdin=subprocess.DEVNULL).returncode)
