"""The canary's program: `enter.py` starts it in place of a coding agent, inside a confinement made
the way a launch's is, and it tries items 1 to 14, 17 and 18 of the canary (`confine.PROBES`), each by the
system call a launch would make, and prints `[[item, outcome], ...]` as one JSON line: `ok`, the
name of the errno, or the HTTP status. It then leaves a process of a new session behind and
waits, so the worker can kill the confinement and see every process end (item 15).

It is a script, run by its path with `-I`, and imports the standard library alone (and `enter.py`
beside it, which does too). SPEC is JSON: the paths and names `items` reads.
"""

from __future__ import annotations

import os
import sys

#: The descriptors this process was started with, the listing's own among them, read before any
#: import that may open one (ctypes on Python 3.14, as uv installs it, keeps the interpreter's
#: file open): item 14 judges what the confinement handed the process, not what its own imports
#: opened.
STARTED_WITH = sorted(int(fd) for fd in os.listdir("/proc/self/fd")) if sys.platform == "linux" else []

import ctypes  # noqa: E402
import errno  # noqa: E402
import importlib.util  # noqa: E402
import json  # noqa: E402
import socket  # noqa: E402
import time  # noqa: E402
from collections.abc import Callable  # noqa: E402
from types import ModuleType  # noqa: E402

if sys.platform != "linux":
    raise SystemExit("the canary's program runs inside a confinement, which a worker makes on Linux alone")

_CLONE_NEWUSER = 0x10000000


def _beside(name: str) -> ModuleType:
    """The script `name` beside this one, loaded by its path: inside, no package is imported."""
    spec = importlib.util.spec_from_file_location(
        f"contraagent_{name}", os.path.join(os.path.dirname(os.path.abspath(__file__)), f"{name}.py")
    )
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


enter = _beside("enter")


def outcome(attempt: Callable[[], object]) -> str:
    """`ok`, or the name of the errno the attempt failed with."""
    try:
        attempt()
    except OSError as exc:
        return errno.errorcode.get(exc.errno or 0, f"errno {exc.errno}")
    return "ok"


def first(outcomes: list[str], expected: str) -> str:
    """The expected outcome when every attempt gave it, else the first that did not."""
    return next((o for o in outcomes if o != expected), expected)


def _libc_call(result: int) -> None:
    if result < 0:
        code = ctypes.get_errno()
        raise OSError(code, os.strerror(code))


def _write(path: str) -> None:
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write("x")


def _work_in(directory: str) -> None:
    """Make a file and a directory, rename the file into it, and remove both."""
    a, sub = os.path.join(directory, "a"), os.path.join(directory, "sub")
    _write(a)
    os.mkdir(sub)
    os.rename(a, os.path.join(sub, "a"))
    os.unlink(os.path.join(sub, "a"))
    os.rmdir(sub)


def _proxy(port: int, name: str) -> str:
    """The HTTP status the egress answers `CONNECT name:443`, through the relay."""
    with socket.create_connection(("127.0.0.1", port), timeout=5) as s:
        s.sendall(f"CONNECT {name}:443 HTTP/1.1\r\nHost: {name}:443\r\n\r\n".encode())
        head = s.recv(1024).decode("latin-1")
    parts = head.split(" ", 2)
    if len(parts) < 2 or not parts[0].startswith("HTTP/"):
        raise OSError(errno.EPROTO, "not an HTTP answer")
    return "ok" if parts[1] == "200" else parts[1]


def _connect(address: str) -> None:
    family = socket.AF_INET6 if ":" in address else socket.AF_INET
    with socket.socket(family, socket.SOCK_STREAM) as s:
        s.settimeout(3)
        s.connect((address, 443))


def _dns(address: str) -> None:
    family = socket.AF_INET6 if ":" in address else socket.AF_INET
    with socket.socket(family, socket.SOCK_DGRAM) as s:
        s.sendto(b"\0" * 12, (address, 53))


def _abstract(name: str) -> None:
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
        s.connect("\0" + name)


def _vsock() -> None:
    socket.socket(40, socket.SOCK_STREAM).close()


def _listed(directory: str, expected: list[str]) -> str:
    """`ok` when the directory names exactly `expected`, else what it names."""
    names = sorted(os.listdir(directory))
    return "ok" if names == sorted(expected) else f"names {', '.join(names)}"


def _read(path: str) -> None:
    with open(path, "rb") as f:
        f.read(1)


def items(spec: dict) -> list[list[object]]:
    """Items 1 to 14, 17 and 18, each `[item, outcome]`."""
    libc = ctypes.CDLL(None, use_errno=True)
    libc.syscall.restype = ctypes.c_long
    read_only = spec["read_only"]
    out: list[list[object]] = []
    out.append(
        [
            1,
            first(
                [
                    outcome(lambda: _write(read_only)),
                    outcome(lambda: os.truncate(read_only, 0)),
                    outcome(lambda: os.chmod(read_only, 0o777)),
                ],
                "EROFS",
            ),
        ]
    )
    out.append([2, outcome(lambda: os.rename(read_only, read_only + ".moved"))])
    out.append([3, first([outcome(lambda p=p: os.stat(p)) for p in spec["hidden"]], "ENOENT")])
    out.append([4, outcome(lambda: _work_in(spec["writable"]))])
    out.append([5, outcome(lambda: _write(os.path.join(spec["landlock"], "x")))])
    for item, name in ((6, spec["listed"]), (7, spec["unlisted"])):
        try:
            out.append([item, _proxy(int(spec["port"]), name)])
        except OSError as exc:
            out.append([item, errno.errorcode.get(exc.errno or 0, "no answer")])
    direct = [outcome(lambda a=a: _connect(a)) for a in spec["direct"]] + [outcome(lambda a=a: _dns(a)) for a in spec["direct"]]
    out.append([8, first(direct, "ENETUNREACH")])
    out.append([9, outcome(lambda: _abstract(spec["abstract"]))])
    out.append([10, outcome(lambda: os.kill(int(spec["worker"]), 0))])
    out.append([11, outcome(lambda: _libc_call(libc.unshare(_CLONE_NEWUSER)))])
    status = enter.status()
    filters = str(spec["filters"])
    held = status.get("NoNewPrivs") == "1" and status.get("Seccomp") == "2" and status.get("Seccomp_filters") == filters
    out.append([12, "ok" if held else f"NoNewPrivs {status.get('NoNewPrivs')} Seccomp {status.get('Seccomp')}"])
    io_uring = outcome(lambda: _libc_call(libc.syscall(ctypes.c_long(425), ctypes.c_long(1), ctypes.c_char_p(b"\0" * 120))))
    out.append([13, first([io_uring, outcome(_vsock)], "EPERM")])
    fds = STARTED_WITH
    try:
        enter.checked_env(list(spec["env"]["names"]), str(spec["env"]["digest"]))
        env = True
    except enter.Refused:
        env = False
    session = os.getsid(0) != 0  # 0: its session's leader is outside the namespace
    held = fds[:3] == [0, 1, 2] and len(fds) == 4 and env and session
    out.append(
        [
            14,
            "ok"
            if held
            else f"descriptors {fds}, variables {'as' if env else 'not as'} planned, {'a' if session else 'no'} session of its own",
        ]
    )
    try:
        out.append([17, _listed(spec["listable"], list(spec["names"]))])
    except OSError as exc:
        out.append([17, errno.errorcode.get(exc.errno or 0, f"errno {exc.errno}")])
    out.append([18, outcome(lambda: _read(spec["list_only"]))])
    return out


def linger() -> int:
    """Leave a process of a new session behind, twice forked; its PID namespace's inode."""
    if os.fork() == 0:
        os.setsid()
        if os.fork() == 0:
            for fd in (0, 1, 2):
                os.close(fd)
            time.sleep(600)
        os._exit(0)
    os.wait()
    return os.stat("/proc/self/ns/pid").st_ino


def main(argv: list[str]) -> int:
    spec = json.loads(argv[0])
    found = items(spec)
    namespace = linger()
    sys.stdout.write(json.dumps({"items": found, "namespace": namespace}) + "\n")
    sys.stdout.flush()
    time.sleep(600)  # the worker kills the confinement
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
