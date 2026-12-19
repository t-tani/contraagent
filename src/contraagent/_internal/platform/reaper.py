"""The subreaper of one launch on Linux: a script run in a process of its own, in the launch's process
group and in place of the launch's command, as `python -I reaper.py <grace> <fd> <command...>`
(`backends.process.run_process`). Descriptor `<fd>` is one end of a socket pair whose other end
the run holds.

The reaper starts nothing until the run says so: one byte (`GO`) on `<fd>`, which the run sends
once the launch's group is registered (`live_processes.register`), and so known to the watchdog
that stops the group when the run's process is killed outright. At the end of file instead, the
run's process is gone or the run refused the launch, and the reaper ends without starting the
command; so does a stop that comes first. So a run's process killed at any moment leaves no
command that its watchdog does not know of.

It makes itself the subreaper of what it starts (`PR_SET_CHILD_SUBREAPER`) and starts the command.
A process below it whose parent ends becomes its child, whatever session or group it went to (a
daemon's double fork, `setsid`, Node's `detached`), so every process the command started stays
below the reaper. It writes on descriptor `<fd>` whether the command started (`ok`) or the errno
its start gave; a run that is gone by then is not told, and its watchdog stops the group. It puts
`/dev/null` in place of its own stdin, stdout and stderr, which are then the command's alone.
When the command has ended, the reaper asks every process left below it to stop (SIGTERM), kills
what is left `<grace>` seconds later (SIGKILL), collects each one, and ends as the command ended:
with its exit status, or by the signal that ended it.

A stop the launch's group is asked for (SIGTERM, SIGINT, SIGHUP) reaches the reaper too: it passes
it to every process below it that is outside the group, which the signal to the group did not
reach, and kills them `<grace>` seconds later. The run kills the group, the reaper with it, only
`groups.KILL_AFTER_S` after it asked, which is longer than `<grace>`; a reaper killed before it
has stopped them leaves what went outside the group to init.

`AVAILABLE` says where it runs (Linux). Only the standard library: importing contraagent would
load the whole package into a process that only waits.
"""

from __future__ import annotations

import ctypes
import os
import signal
import sys
import time

#: Whether a launch runs under a reaper on this OS: Linux has `PR_SET_CHILD_SUBREAPER`.
AVAILABLE = sys.platform.startswith("linux")

#: What the run sends on the reaper's descriptor once the launch's group is registered.
GO = b"g"

_PR_SET_CHILD_SUBREAPER = 36
#: How often the reaper collects what ended, in seconds.
_POLL_S = 0.05
_STOPS = ("SIGTERM", "SIGINT", "SIGHUP")


def below(me: int, proc_root: str = "/proc") -> list[int]:
    """The processes below `me`: its children, theirs, and so on, read from `/proc`."""
    children: dict[int, list[int]] = {}
    for name in os.listdir(proc_root):
        if not name.isdigit():
            continue
        try:
            with open(f"{proc_root}/{name}/stat", "rb") as f:
                stat = f.read()
        except OSError:
            continue
        fields = stat[stat.rfind(b")") + 2 :].split()  # the state, then the parent
        if len(fields) > 1:
            children.setdefault(int(fields[1]), []).append(int(name))
    out, todo = [], [me]
    while todo:
        for child in children.get(todo.pop(), []):
            out.append(child)
            todo.append(child)
    return out


def _send(signum: int, outside_only: bool) -> None:
    """Send `signum` to every process below this one (`outside_only`: those outside its group)."""
    assert sys.platform == "linux"  # where the reaper runs (`AVAILABLE`), as `main` checks
    mine = os.getpgid(0)
    for pid in below(os.getpid()):
        try:
            if not outside_only or os.getpgid(pid) != mine:
                os.kill(pid, signum)
        except OSError:
            pass


def _start(command: list[str]) -> tuple[int, bytes]:
    """Start `command` in a child; its pid and what its start said: empty when it started, else its errno."""
    assert sys.platform == "linux"
    said, told = os.pipe()  # closed in the child when its command starts
    pid = os.fork()
    if pid == 0:
        try:
            os.close(said)
            os.execvp(command[0], command)
        except OSError as exc:
            os.write(told, str(exc.errno or 0).encode())
        finally:
            os._exit(127)
    os.close(told)
    word = os.read(said, 32)
    os.close(said)
    return pid, word


def _end_as(status: int) -> None:
    """End this process as a child that ended with `status` did."""
    assert sys.platform == "linux"
    if os.WIFSIGNALED(status):
        signum = os.WTERMSIG(status)
        signal.signal(signum, signal.SIG_DFL)
        os.kill(os.getpid(), signum)
        os._exit(128 + signum)
    os._exit(os.WEXITSTATUS(status) if os.WIFEXITED(status) else 1)


def main(argv: list[str]) -> None:
    if sys.platform != "linux":
        raise SystemExit("the reaper runs on Linux only")
    grace, fd, command = float(argv[1]), int(argv[2]), argv[3:]
    os.set_inheritable(fd, False)
    # Until the run says so, a stop takes its default course: the reaper ends, with nothing started.
    if os.read(fd, len(GO)) != GO:
        raise SystemExit(1)
    ctypes.CDLL(None, use_errno=True).prctl(_PR_SET_CHILD_SUBREAPER, 1, 0, 0, 0)
    asked: list[float] = []

    def on_stop(signum: int, _frame: object) -> None:
        if not asked:
            asked.append(time.monotonic())
        _send(signum, outside_only=True)

    for name in _STOPS:
        signal.signal(getattr(signal, name), on_stop)
    pid, word = _start(command)
    try:
        os.write(fd, word or b"ok")
    except OSError:
        pass  # the run's process is gone; the reaper still holds what the command starts
    os.close(fd)
    null = os.open(os.devnull, os.O_RDWR)
    for n in (0, 1, 2):
        os.dup2(null, n)
    status: int | None = None
    while True:
        try:
            got, st = os.waitpid(-1, os.WNOHANG)
        except ChildProcessError:
            break
        if got == pid:
            status = st
            if not asked:  # the command ended on its own: what it left is asked to stop
                asked.append(time.monotonic())
            _send(signal.SIGTERM, outside_only=False)
        if got:
            continue
        if asked and time.monotonic() - asked[0] >= grace:
            _send(signal.SIGKILL, outside_only=status is None)
        time.sleep(_POLL_S)
    _end_as(status if status is not None else 0)


if __name__ == "__main__":
    main(sys.argv)
