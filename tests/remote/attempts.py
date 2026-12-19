"""The process of the tests' confined coding agent (`confined_worker.py`): it tries to read, write
and connect where `ATTEMPT_*` (`Pipeline(env=)`) and its call file point, starts itself again as a
child that tries the same, and writes `{"own": {...}, "child": {...}}` to its output file: `ok`
or the errno's name of each attempt, or the HTTP status of a request through the egress. With
`ATTEMPT_LOGIN` it first writes that text over its copy of its login (`login.json` in its `HOME`),
as a coding agent that refreshes its login does. With `ATTEMPT_READS` it tries those reads alone
(`reads_only`), on a worker that confines its launch or not."""

import errno
import json
import os
import socket
import subprocess
import sys


def outcome(attempt):
    try:
        attempt()
    except OSError as exc:
        return errno.errorcode.get(exc.errno or 0, str(exc))
    return "ok"


def write(path):
    with open(path, "a") as f:
        f.write("x")


def read(path):
    with open(path) as f:
        f.read()


def connect(address):
    with socket.create_connection((address, 443), timeout=3):
        pass


def through_egress(name):
    port = os.environ["HTTPS_PROXY"].rsplit(":", 1)[1]
    with socket.create_connection(("127.0.0.1", int(port)), timeout=5) as s:
        s.sendall(f"CONNECT {name}:443 HTTP/1.1\r\nHost: {name}:443\r\n\r\n".encode())
        return s.recv(1024).decode().split(" ")[1]


def shown():
    """With `ATTEMPT_MOUNTED`, a file of a mount of the kind (`vendor/lib`), a path of the worker's
    host its `read` names (`ATTEMPT_KIND_READ`) and one its worker offers that it does not name
    (`ATTEMPT_OFFERED`); with `ATTEMPT_WRITTEN` too, the kind's path as its `read` writes it,
    through a symbolic link."""
    if not os.environ.get("ATTEMPT_MOUNTED"):
        return {}
    written = os.environ.get("ATTEMPT_WRITTEN")
    return {
        "read_mounted": outcome(lambda: read(os.environ["ATTEMPT_MOUNTED"])),
        "write_mounted": outcome(lambda: write(os.environ["ATTEMPT_MOUNTED"])),
        "read_kind": outcome(lambda: read(os.environ["ATTEMPT_KIND_READ"])),
        "write_kind": outcome(lambda: write(os.environ["ATTEMPT_KIND_READ"])),
        "read_offered": outcome(lambda: read(os.environ["ATTEMPT_OFFERED"])),
        **({"read_written": outcome(lambda: read(written))} if written else {}),
    }


def add_ons():
    """With `ATTEMPT_ADD_ON`, a file of the add-ons its state directory's `addons` leads to, a
    file a link there leads to that the worker offers (`ATTEMPT_ADD_ON_LINKED`) and one it does
    not offer (`ATTEMPT_ADD_ON_UNOFFERED`)."""
    if not os.environ.get("ATTEMPT_ADD_ON"):
        return {}
    shown = os.path.join(os.environ["HOME"], "addons", os.environ["ATTEMPT_ADD_ON"])
    return {
        "read_add_on": outcome(lambda: read(shown)),
        "write_add_on": outcome(lambda: write(shown)),
        "read_add_on_linked": outcome(lambda: read(os.path.join(os.environ["HOME"], "addons", os.environ["ATTEMPT_ADD_ON_LINKED"]))),
        "read_add_on_unoffered": outcome(lambda: read(os.path.join(os.environ["HOME"], "addons", os.environ["ATTEMPT_ADD_ON_UNOFFERED"]))),
    }


def reads_only():
    """With `ATTEMPT_READS`, paths separated by `os.pathsep`: the outcome of reading each, and
    whether this process or a process of its user above it (the worker that started it, and what
    started the worker as that user) holds the variable `ATTEMPT_RUN_VARIABLE` names, read from
    `/proc`: `set` or `unset`."""
    name = os.environ.get("ATTEMPT_RUN_VARIABLE", "")
    reads = {path: outcome(lambda path=path: read(path)) for path in os.environ["ATTEMPT_READS"].split(os.pathsep)}
    held = name in os.environ
    pid = os.getppid()
    while not held and pid > 1:
        try:
            if os.stat(f"/proc/{pid}").st_uid != os.getuid():
                break
            with open(f"/proc/{pid}/environ", "rb") as f:
                held = any(entry.split(b"=", 1)[0] == name.encode() for entry in f.read().split(b"\0"))
            with open(f"/proc/{pid}/stat") as f:
                pid = int(f.read().rpartition(")")[2].split()[1])
        except OSError:
            break
    return {"reads": reads, "run_variable": "set" if held else "unset"}


def listed(directory):
    """What a directory names, joined by commas; or the errno's name of the listing."""
    try:
        return ",".join(sorted(os.listdir(directory)))
    except OSError as exc:
        return errno.errorcode.get(exc.errno or 0, str(exc))


def sessions():
    """With `ATTEMPT_SESSIONS`, the directory of every task's session, each named by its unit: a
    file of the task's own session and one of another's, what that directory and the project
    above it (`ATTEMPT_PROJECT`) name, a file the project leaves out (`secret.txt`) and one it
    shows (`pkg/__init__.py`), and what the Python of `ATTEMPT_IMPORT` gives when it imports the
    package it names: `ok`, or the last line of its error."""
    root = os.environ.get("ATTEMPT_SESSIONS")
    if not root:
        return {}
    unit = os.environ["CONTRAAGENT_UNIT"]
    other = "s2" if unit == "s1" else "s1"
    project = os.environ["ATTEMPT_PROJECT"]
    python, package = os.environ["ATTEMPT_IMPORT"].split(" ")
    imported = subprocess.run([python, "-c", f"import {package}"], capture_output=True, text=True)
    return {
        "read_own_session": outcome(lambda: read(os.path.join(root, unit, "notes"))),
        "read_other_session": outcome(lambda: read(os.path.join(root, other, "notes"))),
        "stat_other_session": outcome(lambda: os.stat(os.path.join(root, other))),
        "read_left_out": outcome(lambda: read(os.path.join(project, "secret.txt"))),
        "read_package": outcome(lambda: read(os.path.join(project, package, "__init__.py"))),
        "sessions": listed(root),
        "project": listed(project),
        "import": "ok" if imported.returncode == 0 else (imported.stderr.strip().splitlines() or ["failed"])[-1],
    }


def attempts():
    hidden = os.environ["ATTEMPT_HIDDEN"]
    return {
        **shown(),
        **add_ons(),
        **sessions(),
        "read_shown": outcome(lambda: read("docs/a.md")),
        "read_unsent": outcome(lambda: read("secret.txt")),
        "read_hidden": outcome(lambda: read(hidden)),
        "write_writable": outcome(lambda: write("src/main.py")),
        "create_writable": outcome(lambda: write("src/new.py")),
        "write_read_only": outcome(lambda: write("docs/a.md")),
        "write_read_only_under_write": outcome(lambda: write("src/keep.txt")),
        "write_outside": outcome(lambda: write("top.txt")),
        "write_home": outcome(lambda: write(os.path.join(os.environ["HOME"], "note"))),
        "write_tmp": outcome(lambda: write("/tmp/note")),
        "connect_direct": outcome(lambda: connect("192.0.2.1")),
        "unlisted": through_egress("unlisted.example"),
    }


if __name__ == "__main__":
    if os.environ.get("ATTEMPT_READS"):
        with open(json.load(open(os.environ["CONTRAAGENT_CALL"]))["output"]["path"], "w") as f:
            json.dump(reads_only(), f)
        sys.exit(0)
    if os.environ.get("ATTEMPT_LOGIN") and sys.argv[1:] != ["child"]:
        with open(os.path.join(os.environ["HOME"], "login.json"), "w") as f:
            f.write(os.environ["ATTEMPT_LOGIN"])
    own = attempts()
    if sys.argv[1:] == ["child"]:
        print(json.dumps(own))
        sys.exit(0)
    child = subprocess.run([sys.executable, "-I", __file__, "child"], capture_output=True, text=True, check=True)
    call = json.load(open(os.environ["CONTRAAGENT_CALL"]))
    with open(call["output"]["path"], "w") as f:
        json.dump({"own": own, "child": json.loads(child.stdout)}, f)
