"""The inner program of a confined launch: bubblewrap runs it first, inside, and it starts the
coding agent once the confinement holds (`python -I enter.py FD COMMAND...`, its spec on the
descriptor FD, which it reads whole and closes: a spec of many rules passes the 128 KiB Linux
allows one argument).

It sets `no_new_privs`, applies the plan's Landlock rules (ABI 2 at least: below it, a rename
across directories is refused and git breaks), installs the seccomp filter that refuses the plan's
system calls, starts the relay from the loopback port inside to the egress's socket, checks that
`/proc/self/status` says `NoNewPrivs: 1` and `Seccomp: 2`, that the variables are the plan's and
that no descriptor but 0, 1 and 2 is open, writes its mark, and replaces itself with the command.

It fails closed: a step that fails writes `failed: <reason>` to the mark and to stderr and exits
with `FAILED` before the command runs. The worker reads the mark (`ok` once every step passed) to
tell a launch that ran confined from one whose confinement did not start.

It is a script, run by its path with `-I`: it imports the standard library alone, so it runs
with the worker's Python inside the confinement whatever contraagent's dependencies need.

The spec is JSON: `rules` (`[path, right]` of each Landlock rule, the right `read`, `write` or `list`:
list directories and read no file), `refused` (system call names),
`socket` and `port` (the relay's ends), `env` (`names`, and `digest`: the SHA-256 of the
variables as `env_digest` writes them) and `mark` (the file of the mark).
"""

from __future__ import annotations

import contextlib
import ctypes
import functools
import hashlib
import json
import os
import platform
import socket
import struct
import sys
import threading
from collections.abc import Generator

#: The exit status of a confinement that did not start.
FAILED = 125

# --- Landlock (linux/landlock.h) ---

_CREATE_RULESET, _ADD_RULE, _RESTRICT_SELF = 444, 445, 446  # the same on x86_64 and aarch64
_CREATE_RULESET_VERSION = 1
_RULE_PATH_BENEATH = 1
_EXECUTE, _WRITE_FILE, _READ_FILE, _READ_DIR = 1 << 0, 1 << 1, 1 << 2, 1 << 3
_ABI1 = (1 << 13) - 1  # execute to make_sym
_REFER, _TRUNCATE, _IOCTL_DEV = 1 << 13, 1 << 14, 1 << 15
#: The lowest Landlock ABI a confinement runs on.
MIN_ABI = 2

# --- seccomp (linux/seccomp.h, linux/filter.h, linux/audit.h) ---

_PR_SET_NO_NEW_PRIVS, _PR_SET_SECCOMP, _SECCOMP_MODE_FILTER = 38, 22, 2
_RET_ALLOW, _RET_ERRNO, _RET_KILL_PROCESS = 0x7FFF0000, 0x00050000, 0x80000000
_LD_W_ABS, _JEQ_K, _JGE_K, _RET_K = 0x20, 0x15, 0x35, 0x06
_EPERM = 1
_AF_VSOCK = 40
_X32_BIT = 0x40000000

#: Each architecture's audit value and system call numbers.
SYSCALLS: dict[str, tuple[int, dict[str, int]]] = {
    "x86_64": (
        0xC000003E,
        {
            "io_uring_setup": 425,
            "io_uring_enter": 426,
            "io_uring_register": 427,
            "socket": 41,
            "bpf": 321,
            "perf_event_open": 298,
            "userfaultfd": 323,
            "keyctl": 250,
            "add_key": 248,
            "request_key": 249,
        },
    ),
    "aarch64": (
        0xC00000B7,
        {
            "io_uring_setup": 425,
            "io_uring_enter": 426,
            "io_uring_register": 427,
            "socket": 198,
            "bpf": 280,
            "perf_event_open": 241,
            "userfaultfd": 282,
            "keyctl": 219,
            "add_key": 217,
            "request_key": 218,
        },
    ),
}


class Refused(Exception):
    """A step of the confinement failed: the command does not run."""


def env_digest(env: dict[str, str]) -> str:
    """The SHA-256 of variables, in the order of their names."""
    text = json.dumps(sorted(env.items()), ensure_ascii=False)
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


@functools.cache
def _libc() -> ctypes.CDLL:
    """The C library, loaded at its first use: a worker imports this module on any system."""
    libc = ctypes.CDLL(None, use_errno=True)
    libc.syscall.restype = ctypes.c_long
    return libc


def _call(what: str, number: int, *args: object) -> int:
    """A system call whose integer arguments go as `long`, as `syscall(2)` reads them."""
    result = _libc().syscall(ctypes.c_long(number), *(ctypes.c_long(a) if isinstance(a, int) else a for a in args))
    if result < 0:
        errno = ctypes.get_errno()
        raise Refused(f"{what}: {os.strerror(errno)}")
    return result


def landlock_abi() -> int:
    """The kernel's Landlock ABI; 0 when it has none or it is turned off."""
    result = _libc().syscall(ctypes.c_long(_CREATE_RULESET), None, ctypes.c_long(0), ctypes.c_long(_CREATE_RULESET_VERSION))
    return max(int(result), 0)


class _PathBeneath(ctypes.Structure):
    # struct landlock_path_beneath_attr, packed: 12 bytes, the descriptor at offset 8. With no bit
    # field, the packing ctypes has always used ("ms") lays it out as GCC does; Python 3.14 asks
    # that the layout be named with _pack_, and refuses _pack_ with "gcc-sysv".
    _pack_ = 1
    _layout_ = "ms"
    _fields_ = (("allowed_access", ctypes.c_uint64), ("parent_fd", ctypes.c_int32))


def _handled(abi: int) -> int:
    return _ABI1 | _REFER | (_TRUNCATE if abi >= 3 else 0) | (_IOCTL_DEV if abi >= 5 else 0)


def landlock(rules: list[tuple[str, str]], abi: int) -> None:
    """Apply the rules: reading (and running) beneath a path of the right `read`, writing beneath
    one of `write`, and listing the directories beneath one of `list` (and reading no file there);
    every other access of a file is refused. Each right the ruleset handles is one the kernel
    handles, or this fails."""
    if abi < MIN_ABI:
        raise Refused(f"Landlock ABI {abi}: a confinement needs ABI {MIN_ABI} at least")
    if sys.platform != "linux":
        raise Refused("Landlock needs Linux")
    handled = _handled(abi)
    files = _EXECUTE | _WRITE_FILE | _READ_FILE | (_TRUNCATE | _IOCTL_DEV) & handled
    attr = ctypes.c_uint64(handled)
    ruleset = _call("landlock_create_ruleset", _CREATE_RULESET, ctypes.byref(attr), 8, 0)
    try:
        rights = {"read": _EXECUTE | _READ_FILE | _READ_DIR, "write": handled, "list": _READ_DIR}
        for path, right in rules:
            if right not in rights:
                raise Refused(f"a Landlock rule's right {right!r} is not one of {', '.join(rights)}")
            access = rights[right]
            try:
                fd = os.open(path, os.O_PATH | os.O_CLOEXEC)
            except OSError as exc:
                raise Refused(f"a Landlock rule's path {path}: {exc.strerror}") from exc
            try:
                if not os.path.isdir(f"/proc/self/fd/{fd}"):
                    access &= files
                    if not access:
                        raise Refused(f"{path}, which a process may list, is not a directory")
                beneath = _PathBeneath(access, fd)
                _call(f"landlock_add_rule {path}", _ADD_RULE, ruleset, _RULE_PATH_BENEATH, ctypes.byref(beneath), 0)
            finally:
                os.close(fd)
        _call("landlock_restrict_self", _RESTRICT_SELF, ruleset, 0)
    finally:
        os.close(ruleset)


def _instruction(code: int, jt: int, jf: int, k: int) -> bytes:
    return struct.pack("HBBI", code, jt, jf, k)


def seccomp_program(machine: str, refused: list[str]) -> bytes:
    """The filter: another architecture than the one it is built for is killed, an x32 call is
    refused, each refused call (and a socket of `AF_VSOCK`) returns `EPERM`, and the rest run."""
    if machine not in SYSCALLS:
        raise Refused(f"no seccomp filter for the architecture {machine}")
    arch, numbers = SYSCALLS[machine]
    unknown = [name for name in refused if name.split("(")[0] not in numbers]
    if unknown:
        raise Refused(f"no system call number for {', '.join(unknown)} on {machine}")
    deny = _instruction(_RET_K, 0, 0, _RET_ERRNO | _EPERM)
    out = [_instruction(_LD_W_ABS, 0, 0, 4), _instruction(_JEQ_K, 1, 0, arch), _instruction(_RET_K, 0, 0, _RET_KILL_PROCESS)]
    out.append(_instruction(_LD_W_ABS, 0, 0, 0))
    if machine == "x86_64":
        out += [_instruction(_JGE_K, 0, 1, _X32_BIT), deny]
    for name in refused:
        call, _, arg = name.partition("(")
        if arg:  # socket(AF_VSOCK): the first argument too
            out += [
                _instruction(_JEQ_K, 0, 4, numbers[call]),
                _instruction(_LD_W_ABS, 0, 0, 16),
                _instruction(_JEQ_K, 0, 1, _AF_VSOCK),
                deny,
                _instruction(_LD_W_ABS, 0, 0, 0),
            ]
        else:
            out += [_instruction(_JEQ_K, 0, 1, numbers[call]), deny]
    out.append(_instruction(_RET_K, 0, 0, _RET_ALLOW))
    return b"".join(out)


class _Fprog(ctypes.Structure):
    _fields_ = (("len", ctypes.c_ushort), ("filter", ctypes.c_void_p))


def _prctl(option: int, *args: object) -> int:
    return _libc().prctl(ctypes.c_int(option), *(ctypes.c_ulong(a) if isinstance(a, int) else a for a in args))


def no_new_privs() -> None:
    if _prctl(_PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) != 0:
        raise Refused(f"no_new_privs: {os.strerror(ctypes.get_errno())}")


def seccomp(refused: list[str]) -> None:
    program = seccomp_program(platform.machine(), refused)
    buffer = ctypes.create_string_buffer(program, len(program))
    prog = _Fprog(len(program) // 8, ctypes.cast(buffer, ctypes.c_void_p))
    if _prctl(_PR_SET_SECCOMP, _SECCOMP_MODE_FILTER, ctypes.byref(prog), 0, 0) != 0:
        raise Refused(f"seccomp: {os.strerror(ctypes.get_errno())}")


# --- the relay to the egress ---

#: The longest path a Unix socket's address holds, in bytes.
UNIX_PATH_MAX = 107


@contextlib.contextmanager
def unix_path(path: str) -> Generator[str]:
    """`path` as a Unix socket's address takes it: through a descriptor of its directory when it
    is longer than an address may be, on Linux (elsewhere such a path is refused where it is
    used)."""
    if len(os.fsencode(path)) <= UNIX_PATH_MAX or sys.platform != "linux":
        yield path
        return
    fd = os.open(os.path.dirname(path), os.O_PATH | os.O_CLOEXEC)
    try:
        yield f"/proc/self/fd/{fd}/{os.path.basename(path)}"
    finally:
        os.close(fd)


def _pipe(source: socket.socket, target: socket.socket) -> None:
    try:
        while data := source.recv(65536):
            target.sendall(data)
    except OSError:
        pass
    for s, how in ((target, socket.SHUT_WR), (source, socket.SHUT_RD)):
        try:
            s.shutdown(how)
        except OSError:
            pass


def _serve(client: socket.socket, path: str) -> None:
    assert sys.platform == "linux"  # the relay runs inside a confinement
    with client:
        upstream = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        with upstream:
            try:
                with unix_path(path) as address:
                    upstream.connect(address)
            except OSError:
                return
            back = threading.Thread(target=_pipe, args=(upstream, client), daemon=True)
            back.start()
            _pipe(client, upstream)
            back.join()


def relay(port: int, path: str) -> None:
    """Listen on the loopback port and pass each connection to the egress's socket, in a process
    of its own that holds none of the command's descriptors."""
    assert sys.platform == "linux"
    listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    try:
        listener.bind(("127.0.0.1", port))
    except OSError as exc:
        raise Refused(f"the relay's port {port}: {exc.strerror}") from exc
    listener.listen(64)
    if os.fork() != 0:
        listener.close()
        return
    try:
        null = os.open("/dev/null", os.O_RDWR)
        for fd in (0, 1, 2):
            os.dup2(null, fd)
        while True:
            client, _ = listener.accept()
            threading.Thread(target=_serve, args=(client, path), daemon=True).start()
    finally:
        os._exit(0)


# --- the checks ---


def status() -> dict[str, str]:
    with open("/proc/self/status", encoding="utf-8") as f:
        return dict(line.rstrip("\n").split(":\t", 1) for line in f if ":\t" in line)


def checked_env(names: list[str], digest: str) -> dict[str, str]:
    """The variables the command gets: those bubblewrap set, which must be the plan's. bubblewrap
    adds `PWD` and Python `LC_CTYPE` when the plan has neither; they are dropped."""
    env = dict(os.environ)
    for added in ("PWD", "LC_CTYPE"):
        if added not in names:
            env.pop(added, None)
    if sorted(env) != sorted(names) or env_digest(env) != digest:
        raise Refused("the variables are not the plan's")
    return env


def enter(spec: dict, command: list[str]) -> None:
    """Confine this process as `spec` says and replace it with `command`; raises `Refused`."""
    if sys.platform != "linux":
        raise Refused("a confinement starts on Linux only")
    if not command:
        raise Refused("no command")
    no_new_privs()
    landlock([(str(p), str(r)) for p, r in spec["rules"]], landlock_abi())
    seccomp(list(spec["refused"]))
    relay(int(spec["port"]), str(spec["socket"]))
    seen = status()
    if seen.get("NoNewPrivs") != "1" or seen.get("Seccomp") != "2":
        raise Refused(f"/proc/self/status says NoNewPrivs {seen.get('NoNewPrivs')}, Seccomp {seen.get('Seccomp')}")
    env = checked_env(list(spec["env"]["names"]), str(spec["env"]["digest"]))
    os.closerange(3, os.sysconf("SC_OPEN_MAX"))
    left = sorted(int(fd) for fd in os.listdir("/proc/self/fd"))
    if left[:3] != [0, 1, 2] or len(left) > 4:  # the listing's own descriptor is the fourth
        raise Refused(f"descriptors {left} are open")
    _mark(spec, "ok")
    try:
        os.execve(command[0], command, env)
    except OSError as exc:
        raise Refused(f"{command[0]}: {exc.strerror}") from exc


def _mark(spec: dict, text: str) -> None:
    try:
        with open(str(spec["mark"]), "w", encoding="utf-8", newline="\n") as f:
            f.write(text)
    except (OSError, KeyError, TypeError):
        pass


def _spec(fd: int) -> bytes:
    """The spec `bwrap.command` put on a descriptor, read whole; the descriptor is closed."""
    parts = []
    try:
        while chunk := os.read(fd, 1 << 16):
            parts.append(chunk)
    finally:
        os.close(fd)
    return b"".join(parts)


def main(argv: list[str]) -> int:
    spec: dict = {}
    try:
        spec = json.loads(_spec(int(argv[0])))
        enter(spec, argv[1:])
    except (Refused, ValueError, KeyError, TypeError, IndexError, OSError) as exc:
        reason = f"failed: {exc}"
        _mark(spec, reason)
        sys.stderr.write(f"contraagent: the confinement did not start: {exc}\n")
        return FAILED
    return FAILED  # execve does not return


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
