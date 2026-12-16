"""A request and its reply over a Unix socket of this host: one JSON object on one line each way,
one request for each connection.

A launch on a worker sends its requests to the run this way (`remote/requests.py`): contraagent's
MCP server (`contraagent call serve`) and `contraagent notice take` with `ask`, the notice hook
(`backends/notice_hooks/notice.py`) with the same lines and the standard library alone.
"""

from __future__ import annotations

import contextlib
import json
import os
import socket
from collections.abc import Generator
from typing import Any

#: The longest path a Unix socket's address holds, in bytes.
UNIX_PATH_MAX = 107
#: The longest line a reader takes.
MAX_LINE = 16 * 1024 * 1024
#: How long `ask` waits for a reply, in seconds.
WAIT_S = 120.0


@contextlib.contextmanager
def address(path: str) -> Generator[str]:
    """`path` as a Unix socket's address takes it: through a descriptor of its directory when it
    is longer than an address may be (on Linux, by `/proc/self/fd`)."""
    if len(os.fsencode(path)) <= UNIX_PATH_MAX:
        yield path
        return
    fd = os.open(os.path.dirname(path), os.O_PATH | os.O_CLOEXEC)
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
    """Send `request` to the socket at `path` and return its reply, a JSON object. `OSError` when
    the socket cannot be reached or closes with no reply; `ValueError` for a reply that is not an
    object."""
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
        sock.settimeout(wait_s)
        with address(path) as where:
            sock.connect(where)
        write_line(sock, request)
        sock.shutdown(socket.SHUT_WR)
        line = read_line(sock)
    if not line:
        raise ConnectionError(f"{path} closed with no reply")
    reply = json.loads(line)
    if not isinstance(reply, dict):
        raise ValueError(f"{path} replied with no object")
    return reply
