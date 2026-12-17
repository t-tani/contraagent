"""The process of the tests' confined coding agent (`confined_worker.py`): it tries to read, write
and connect where `ATTEMPT_*` (`Pipeline(env=)`) and its call file point, starts itself again as a
child that tries the same, and writes `{"own": {...}, "child": {...}}` to its output file: `ok`
or the errno's name of each attempt, or the HTTP status of a request through the egress. With
`ATTEMPT_LOGIN` it first writes that text over its copy of its login (`login.json` in its `HOME`),
as a coding agent that refreshes its login does."""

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
    (`ATTEMPT_OFFERED`)."""
    if not os.environ.get("ATTEMPT_MOUNTED"):
        return {}
    return {
        "read_mounted": outcome(lambda: read(os.environ["ATTEMPT_MOUNTED"])),
        "write_mounted": outcome(lambda: write(os.environ["ATTEMPT_MOUNTED"])),
        "read_kind": outcome(lambda: read(os.environ["ATTEMPT_KIND_READ"])),
        "write_kind": outcome(lambda: write(os.environ["ATTEMPT_KIND_READ"])),
        "read_offered": outcome(lambda: read(os.environ["ATTEMPT_OFFERED"])),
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


def attempts():
    hidden = os.environ["ATTEMPT_HIDDEN"]
    return {
        **shown(),
        **add_ons(),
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
