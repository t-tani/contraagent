"""A confined launch's egress: an HTTP proxy on a Unix socket of its own, outside the confinement,
on the worker. The plan mounts the socket inside, and the relay of `enter.py` passes the launch's
`HTTPS_PROXY` connections to it.

It takes `CONNECT name:port` and an HTTP request with an absolute URI, and answers each as
`confine.egress` decides: it resolves the name itself, connects to an address of it and relays,
or answers `403` at once with the reason. It writes each request and its answer to its log, one
JSON line each (`Egress.log`), for the launch's records.
"""

from __future__ import annotations

import contextlib
import ipaddress
import json
import os
import socket
import threading
from collections.abc import Callable, Collection, Sequence
from pathlib import Path

from contraagent._internal.platform import sockets
from contraagent._internal.remote.confine import Address, Connect, EgressAsk, Http, Other, Pass, Refused, egress
from contraagent._internal.remote.enter import unix_path
from contraagent._internal.runs.times import now_iso

#: The most bytes of a request's head the egress reads.
HEAD_MAX = 65536
#: How long the egress waits for a request's head, and for an address to answer, in seconds.
WAIT_S = 30.0
#: The address the egress gives a name it answers itself (`Egress(itself=)`): a global address,
#: so the decision lets it through, that no network routes (the 6bone's, returned) and that the
#: egress never connects to.
ITSELF = ipaddress.ip_address("3ffe::1")


def resolve(name: str) -> list[Address]:
    """The addresses of a name, as this host resolves it; none when it does not."""
    try:
        found = socket.getaddrinfo(name, None, type=socket.SOCK_STREAM)
    except (OSError, UnicodeError):
        return []
    out: list[Address] = []
    for *_, sockaddr in found:
        address = ipaddress.ip_address(str(sockaddr[0]).split("%", 1)[0])
        if address not in out:
            out.append(address)
    return out


def own_addresses() -> list[Address]:
    """The addresses of this host's interfaces (Linux's `/proc/net`): the egress refuses them."""
    out: list[Address] = []
    with contextlib.suppress(OSError):
        lines = Path("/proc/net/fib_trie").read_text(encoding="ascii").splitlines()
        for before, line in zip(lines, lines[1:], strict=False):
            if "/32 host LOCAL" in line:
                out.append(ipaddress.ip_address(before.strip().split()[-1]))
    with contextlib.suppress(OSError, ValueError):
        for line in Path("/proc/net/if_inet6").read_text(encoding="ascii").splitlines():
            text = line.split()[0]
            out.append(ipaddress.ip_address(":".join(text[i : i + 4] for i in range(0, 32, 4))))
    return list(dict.fromkeys(out))


def parse(head: bytes) -> tuple[EgressAsk, str]:
    """The request a head asks, and its method."""
    line = head.split(b"\r\n", 1)[0].decode("latin-1")
    parts = line.split(" ")
    if len(parts) != 3 or not parts[2].startswith("HTTP/"):
        return Other(), ""
    method, target = parts[0], parts[1]
    if method == "CONNECT":
        host, sep, port = target.rpartition(":")
        if not sep or not port.isdigit():
            return Other(), method
        return Connect(host.strip("[]").lower(), int(port)), method
    if target.lower().startswith("http://"):
        authority = target[7:].split("/", 1)[0].rsplit("@", 1)[-1]
        if authority.startswith("["):
            host, _, rest = authority[1:].partition("]")
            port = rest.removeprefix(":")
        else:
            host, _, port = authority.partition(":")
        if port and not port.isdigit():
            return Other(), method
        return Http(host.lower(), int(port or 80)), method
    return Other(), method


def origin_form(head: bytes) -> bytes:
    """An absolute-URI request's head as the server takes it: its path alone on the request line,
    no `Proxy-` field, and `Connection: close`."""
    lines = head.split(b"\r\n")
    method, target, version = lines[0].split(b" ")
    rest = target[7:].split(b"/", 1)
    path = b"/" + (rest[1] if len(rest) > 1 else b"")
    kept = [x for x in lines[1:] if x and not x.lower().startswith((b"proxy-", b"connection:"))]
    return b"\r\n".join([b" ".join([method, path, version]), *kept, b"Connection: close", b"", b""])


def _answer(status: int, reason: str, text: str = "") -> bytes:
    body = text.encode()
    return f"HTTP/1.1 {status} {reason}\r\nContent-Length: {len(body)}\r\nConnection: close\r\n\r\n".encode() + body


def _pipe(source: socket.socket, target: socket.socket) -> None:
    try:
        while data := source.recv(65536):
            target.sendall(data)
    except OSError:
        pass
    for s, how in ((target, socket.SHUT_WR), (source, socket.SHUT_RD)):
        with contextlib.suppress(OSError):
            s.shutdown(how)


class Egress:
    """One launch's egress on the Unix socket `path`: it lets through the names and ports `names`
    allows, to no address `own` holds nor any that is not global. `itself`: a name it
    answers `200` and closes, connecting nowhere (the canary's)."""

    def __init__(
        self,
        path: Path,
        names: Sequence[str],
        own: Collection[Address] = (),
        resolve: Callable[[str], Sequence[Address]] = resolve,
        itself: str | None = None,
    ) -> None:
        self.path = path
        self.names = tuple(names)
        self.own = tuple(own)
        self._resolve = resolve
        self.itself = itself
        #: Each request and its answer, in order: `ts`, `method`, `name`, `port`, `status`, and
        #: `why` (the reason of a `403`).
        self.log: list[dict[str, object]] = []
        self._lock = threading.Lock()
        self._listener: socket.socket | None = None

    def start(self) -> None:
        """Listen on the socket, made afresh, and answer each connection in a thread of its own."""
        self.path.parent.mkdir(parents=True, exist_ok=True)
        self.path.unlink(missing_ok=True)
        listener = sockets.unix_socket()
        with unix_path(str(self.path)) as address:
            listener.bind(address)
        os.chmod(self.path, 0o600)
        listener.listen(64)
        self._listener = listener
        threading.Thread(target=self._accept, args=(listener,), daemon=True).start()

    def close(self) -> None:
        """Stop answering, and remove the socket."""
        listener, self._listener = self._listener, None
        if listener is not None:
            with contextlib.suppress(OSError):
                listener.shutdown(socket.SHUT_RDWR)
            listener.close()
        self.path.unlink(missing_ok=True)

    def refused(self) -> list[dict[str, object]]:
        """The requests it refused, in order."""
        with self._lock:
            return [r for r in self.log if r["status"] == 403]

    def _accept(self, listener: socket.socket) -> None:
        while True:
            try:
                client, _ = listener.accept()
            except OSError:
                return
            threading.Thread(target=self._serve, args=(client,), daemon=True).start()

    def _note(self, method: str, ask: EgressAsk, status: int, why: str = "") -> None:
        name, port = (ask.name, ask.port) if isinstance(ask, (Connect, Http)) else ("", 0)
        with self._lock:
            self.log.append({"ts": now_iso(), "method": method, "name": name, "port": port, "status": status, "why": why})

    def _decide(self, ask: EgressAsk) -> Pass | Refused:
        itself = self.itself
        resolve = self._resolve if itself is None else (lambda name: [ITSELF] if name == itself else self._resolve(name))
        return egress(self.names, self.own, resolve, ask)

    def _serve(self, client: socket.socket) -> None:
        with client:
            client.settimeout(WAIT_S)
            head = b""
            try:
                while b"\r\n\r\n" not in head and len(head) < HEAD_MAX:
                    data = client.recv(4096)
                    if not data:
                        return
                    head += data
            except OSError:
                return
            head, _, rest = head.partition(b"\r\n\r\n")
            head += b"\r\n\r\n"
            ask, method = parse(head)
            decided = self._decide(ask)
            if isinstance(decided, Refused):
                self._note(method, ask, 403, decided.why)
                with contextlib.suppress(OSError):
                    client.sendall(_answer(403, "Forbidden", f"contraagent's egress refused this request: {decided.why}\n"))
                return
            assert isinstance(ask, (Connect, Http))
            if ask.name == self.itself:
                self._note(method, ask, 200)
                with contextlib.suppress(OSError):
                    client.sendall(b"HTTP/1.1 200 Connection established\r\n\r\n")
                return
            upstream = self._connect(decided.addresses, ask.port)
            if upstream is None:
                self._note(method, ask, 502, "")
                with contextlib.suppress(OSError):
                    client.sendall(_answer(502, "Bad Gateway"))
                return
            self._note(method, ask, 200)
            with upstream:
                try:
                    if isinstance(ask, Connect):
                        client.sendall(b"HTTP/1.1 200 Connection established\r\n\r\n")
                        upstream.sendall(rest)
                    else:
                        upstream.sendall(origin_form(head) + rest)
                except OSError:
                    return
                client.settimeout(None)
                upstream.settimeout(None)
                back = threading.Thread(target=_pipe, args=(upstream, client), daemon=True)
                back.start()
                _pipe(client, upstream)
                back.join()

    @staticmethod
    def _connect(addresses: Sequence[Address], port: int) -> socket.socket | None:
        for address in addresses:
            family = socket.AF_INET6 if address.version == 6 else socket.AF_INET
            s = socket.socket(family, socket.SOCK_STREAM)
            s.settimeout(WAIT_S)
            try:
                s.connect((str(address), port))
            except OSError:
                s.close()
                continue
            return s
        return None


def log_lines(log: Sequence[dict[str, object]]) -> list[str]:
    """The log as its file holds it, one JSON line each."""
    return [json.dumps(r, ensure_ascii=False) for r in log]
