"""A request and its reply over a Unix socket of this host: one JSON object on one line each way,
one request for each connection.

A launch on a worker sends its requests to the run this way (`remote/requests.py`): contraagent's
MCP server (`contraagent call serve`) and `contraagent notice take` with `ask`, the notice hook
(`backends/notice_hooks/notice.py`) with the same lines and the standard library alone.

`ask` gives each request an id of its own (`id`). A worker that waited too long for the run's
reply says to send the request again (`again`); `ask` sends it again with the same id, which the
worker relays to the run once, so a request that the run recorded is not recorded twice.
"""

from __future__ import annotations

import contextlib
import errno
import json
import os
import secrets
import socket
import sys
import time
from collections.abc import Generator
from typing import Any

#: The longest path a Unix socket's address holds, in bytes: its `sun_path` less the closing
#: zero (108 bytes on Linux, 104 on macOS and the BSDs).
UNIX_PATH_MAX = 107 if sys.platform.startswith("linux") else 103
#: The longest line a reader takes.
MAX_LINE = 16 * 1024 * 1024
#: How long `ask` waits for a reply, in seconds.
WAIT_S = 120.0


@contextlib.contextmanager
def address(path: str) -> Generator[str]:
    """`path` as a Unix socket's address takes it: through a descriptor of its directory when it
    is longer than an address may be, on Linux (by `/proc/self/fd`). Elsewhere such a path raises
    `OSError` (`ENAMETOOLONG`)."""
    if len(os.fsencode(path)) <= UNIX_PATH_MAX:
        yield path
        return
    o_path = getattr(os, "O_PATH", None)
    if not sys.platform.startswith("linux") or o_path is None:
        raise OSError(errno.ENAMETOOLONG, f"a socket's path is longer than the {UNIX_PATH_MAX} bytes an address holds here", path)
    fd = os.open(os.path.dirname(path), o_path | os.O_CLOEXEC)
    try:
        yield f"/proc/self/fd/{fd}/{os.path.basename(path)}"
    finally:
        os.close(fd)


def read_line(sock: socket.socket) -> bytes:
    """The bytes up to the first newline `sock` sends, without it; what came when it closes
    before one. `ValueError` past `MAX_LINE`."""
    data = bytearray()
    while b"\n" not in data:
        chunk = sock.recv(65536)
        if not chunk:
            break
        data += chunk
        if len(data) > MAX_LINE:
            raise ValueError("a line longer than a request may be")
    return bytes(data.split(b"\n", 1)[0])


def write_line(sock: socket.socket, value: dict[str, Any]) -> None:
    """`value` as one line of JSON on `sock`."""
    sock.sendall(json.dumps(value, ensure_ascii=False, separators=(",", ":")).encode("utf-8") + b"\n")


def ask(path: str, request: dict[str, Any], wait_s: float = WAIT_S) -> dict[str, Any]:
    """Send `request` to the socket at `path`, with an id of its own, and return its reply, a JSON
    object; while the reply says to send it again (`again`), send it again with the same id,
    within `wait_s` in all. `OSError` when the socket cannot be reached or closes with no reply,
    and `TimeoutError` when no reply comes within `wait_s`; `ValueError` for a reply that is not
    an object."""
    request = {**request, "id": request.get("id") or secrets.token_hex(16)}
    deadline = time.monotonic() + wait_s
    while (left := deadline - time.monotonic()) > 0:
        reply = _exchange(path, request, left)
        if "again" not in reply:
            return reply
    raise TimeoutError(errno.ETIMEDOUT, f"no reply within {wait_s:g} s", path)


def unix_socket() -> socket.socket:
    """A new stream socket of the Unix family; `OSError` on Windows, where no worker runs (a
    worker runs on Linux and macOS), so no launch sends its requests this way."""
    if sys.platform == "win32":
        raise OSError(errno.EAFNOSUPPORT, "no Unix socket on Windows")
    return socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)


def _exchange(path: str, request: dict[str, Any], wait_s: float) -> dict[str, Any]:
    """One request on a connection of its own to the socket at `path`, and its reply. Its newline
    ends the request; the connection is not shut for writing after it, which macOS refuses
    (`ENOTCONN`) once the other end has replied and closed."""
    with unix_socket() as sock:
        sock.settimeout(wait_s)
        with address(path) as where:
            sock.connect(where)
        write_line(sock, request)
        line = read_line(sock)
    if not line:
        raise ConnectionError(f"{path} closed with no reply")
    reply = json.loads(line)
    if not isinstance(reply, dict):
        raise ValueError(f"{path} replied with no object")
    return reply
