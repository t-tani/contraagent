"""A worker behind a link that a test cuts, as a network that goes down does: it starts `contraagent
worker` and passes the frames both ways until the file its first argument names exists. Then it
passes nothing more, ends its own stdout (the run loses the connection) and keeps the worker's
stdin open (the worker hears nothing, and no end). With `stall` as its second argument, it also
reads nothing more of the worker's stdout, whose writes then wait once its pipe is full, as on a
link whose buffers fill. Started while the file exists, it answers nothing: the worker's host is
out of reach."""

import os
import subprocess
import sys
import threading
import time

down = sys.argv[1]
stall = sys.argv[2:] == ["stall"]
if os.path.exists(down):
    sys.stdin.buffer.read()
    sys.exit(0)
worker = subprocess.Popen([sys.executable, "-m", "contraagent", "worker"], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
assert worker.stdin is not None and worker.stdout is not None
lock = threading.Lock()


def to_worker() -> None:
    for line in sys.stdin.buffer:
        if os.path.exists(down):
            return
        worker.stdin.write(line)
        worker.stdin.flush()


def to_run() -> None:
    for line in worker.stdout:
        if stall and os.path.exists(down):
            return  # the worker's stdout is read no further
        with lock:
            if not os.path.exists(down):  # else dropped, as a link that is down drops it
                sys.stdout.buffer.write(line)
                sys.stdout.buffer.flush()


def cut() -> None:
    while not os.path.exists(down):
        time.sleep(0.05)
    with lock:
        os.dup2(os.open(os.devnull, os.O_WRONLY), 1)  # the run's end of the link reads its end


for target in (to_worker, to_run, cut):
    threading.Thread(target=target, daemon=True).start()
sys.exit(worker.wait())
