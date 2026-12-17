"""The requests of a launch on a worker: what its coding agent's contraagent MCP server and notice
hooks would read and write in the run's logs, which the worker's host does not have.

On the run's host they read and write the task's emitted rows log and notices log themselves. On
a worker, the worker gives each launch a Unix socket of its own (`RequestSocket`), whose path is
`CONTRAAGENT_REQUESTS` in the launch's environment and in contraagent's MCP server's; a confined
launch sees it in the directory of its sockets, beside its egress's. Each connection to it is one
request, one JSON object on a line (`platform.sockets`), and its reply:

    {"op": "emit", "arguments": {...}}   the MCP tool `emit`     {"text": ..., "error": ..., "seq": ...}
    {"op": "ask", "arguments": {...}}    the MCP tool `ask`      {"text": ..., "error": ..., "seq": ..., "life": ..., "handed": ...}
    {"op": "pending"}                    the notice hook         {"pending": true or false}
    {"op": "take", "point": "turn"}      `contraagent notice take` at a turn's end or "final"
                                                                 {"words": ...}

The worker sends each request to the run as a `request` frame with the number of the launch
whose socket it came on, so a launch's agent names no task and no session. The run takes it
(`Replies`) as the session it sent that launch as, with the functions a launch on its own host
goes through (`mcp_server.Emitter.emit`, `Asker.ask`, `runs.notices`), which record before they
return; then it writes the `reply` frame, and the worker writes the reply on the socket. A
request that the connection does not take (`Connection.request`: it was cut, or the launch
ended), and one that comes once the worker's connection ended, records nothing; its reply is
`{"refused": why}`. `lean/Contraagent/Remote/Client.lean` describes the run's side.

Each request carries an id of its own (`id`, which `sockets.ask` gives it). When the run's reply
does not come within `serve.REPLY_S`, the worker's reply is `{"again": why}`, and the request is
sent again with its id; the worker does not send a request with an id it sent before to the run
again, but gives it the reply of the first, so the run records each request once.
"""

from __future__ import annotations

import contextlib
import json
import os
import socket
import threading
from collections.abc import Callable
from pathlib import Path
from typing import Any

from contraagent._internal.backends import plugin_files
from contraagent._internal.backends.launch import Launch
from contraagent._internal.contracts import mcp_server
from contraagent._internal.platform import envvars, sockets
from contraagent._internal.runs import notices

#: The points at which a notice hook takes notices.
HOOK_POINTS = ("turn", "final")


class Replies:
    """The run's replies to the requests of one launch on a worker: what contraagent's MCP server
    and notice hooks of the launch would do on the run's host, with the same functions, as the
    session the run sent the launch as: the MCP server of its MCP servers (the call file, the
    session and the attempt in its environment) and the task's notices log, session and mark in
    its environment."""

    def __init__(self, launch: Launch) -> None:
        self.notices = launch.env.get(envvars.NOTICES, "")
        self.session = launch.env.get(envvars.SESSION, "")
        self.mark = launch.env.get(envvars.NOTICE_MARK, "")
        own = plugin_files.mcp_servers(launch.mcp_config).get(mcp_server.SERVER) if launch.mcp_config else None
        self._env = {str(k): str(v) for k, v in dict(own.get("env") or {}).items()} if isinstance(own, dict) else None
        self._server: mcp_server.Server | str | None = None
        self._lock = threading.Lock()

    def server(self) -> mcp_server.Server | str:
        """The launch's MCP server as it would serve on the run's host; or why it has none."""
        with self._lock:
            if self._server is None:
                if self._env is None:
                    self._server = "the launch has no contraagent MCP server"
                else:
                    try:
                        self._server = mcp_server.Server.from_env(self._env)
                    except (OSError, ValueError) as exc:
                        self._server = str(exc)
            return self._server

    def __call__(self, request: dict[str, Any]) -> dict[str, Any]:
        """The reply to `request`, once the run recorded what it reports."""
        op = request.get("op")
        if op in (mcp_server.EMIT, mcp_server.ASK):
            undone = "The row was not emitted" if op == mcp_server.EMIT else "The question was not asked"
            server = self.server()
            if isinstance(server, str):
                return {"text": f"{undone}: contraagent cannot serve this tool to the launch ({server}).", "error": True}
            arguments = request.get("arguments")
            arguments = arguments if arguments is not None else {}
            if op == mcp_server.EMIT and server.emitter is not None:
                answer = server.emitter.emit(arguments)
            elif op == mcp_server.ASK and server.asker is not None:
                answer = server.asker.ask(arguments)
            else:
                return {"text": f"{undone}: the task has no `{op}` tool.", "error": True}
            return {"text": answer.text, "error": answer.error, "seq": answer.seq, "life": answer.life, "handed": answer.handed}
        if op == "pending":
            if not self.notices or not self.session:
                return {"pending": False}
            try:
                log = notices.read(self.notices)
            except OSError:
                return {"pending": True}  # as the hook does: the take says why
            return {"pending": not log.closed and bool(log.pending(self.session))}
        if op == "take" and request.get("point") in HOOK_POINTS:
            if not self.notices or not self.session:
                return {"words": ""}
            try:
                taken = notices.take(self.notices, self.session, request["point"])
            except OSError as exc:
                return {"refused": f"the task's notices could not be read: {exc}"}
            return {"words": notices.words(taken, self.mark)}
        return {"refused": "not a request contraagent takes"}


class RequestSocket:
    """The socket of one launch on a worker, at `path`: each connection one request, whose reply
    `relay` gives (the run's, through the connection), written back on the connection."""

    def __init__(self, path: Path, relay: Callable[[dict[str, Any]], dict[str, Any]]) -> None:
        self.path = path
        self.relay = relay
        self._listener: socket.socket | None = None

    def start(self) -> None:
        """Listen on the socket, made afresh, and answer each connection in a thread of its own."""
        self.path.parent.mkdir(parents=True, exist_ok=True)
        self.path.unlink(missing_ok=True)
        listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        try:
            with sockets.address(str(self.path)) as where:
                listener.bind(where)
            os.chmod(self.path, 0o600)
            listener.listen(16)
        except BaseException:
            listener.close()
            raise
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

    def _accept(self, listener: socket.socket) -> None:
        while True:
            try:
                client, _ = listener.accept()
            except OSError:
                return
            threading.Thread(target=self._serve, args=(client,), daemon=True).start()

    def _serve(self, client: socket.socket) -> None:
        with client:
            try:
                line = sockets.read_line(client)
                request = json.loads(line) if line else None
            except (OSError, ValueError):
                return
            reply = self.relay(request) if isinstance(request, dict) else {"refused": "a request is one JSON object on a line"}
            with contextlib.suppress(OSError):
                sockets.write_line(client, reply)


def relayed_server(launch: Launch, socket_path: Path, python: str) -> dict[str, dict] | None:
    """The MCP servers of `launch` with contraagent's own pointed at this host, when the launch has
    it: this host's Python, the call file the launch has here (`CONTRAAGENT_CALL`), and the
    launch's socket (`CONTRAAGENT_REQUESTS`), in place of the run's logs; None when it has none.
    The session and the attempt stay as the run wrote them; the run records each request as its
    own anyway."""
    if not launch.mcp_config:
        return None
    servers = plugin_files.mcp_servers(launch.mcp_config)
    own = servers.get(mcp_server.SERVER)
    if not isinstance(own, dict):
        return None
    table = mcp_server.server_table(python, launch.env.get(envvars.CALL, ""), "", 0)
    given = {str(k): str(v) for k, v in dict(own.get("env") or {}).items()}
    table["env"] = {**given, envvars.CALL: launch.env.get(envvars.CALL, ""), envvars.REQUESTS: str(socket_path)}
    return {**servers, mcp_server.SERVER: table}
