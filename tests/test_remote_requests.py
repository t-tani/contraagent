"""The requests of a launch on a worker (`remote/requests.py`): the run records each one as the
session it sent the launch as, with the functions a launch on its host goes through, and only
while the connection takes it; the worker relays them through a socket of the launch's own and
refuses them once its connection ended; contraagent's MCP server and the notice hooks send them
there."""

from __future__ import annotations

import io
import json
import os
import shutil
import stat
import subprocess
import sys
import threading
import time
from collections.abc import Generator
from pathlib import Path
from typing import Any

import pytest
from pydantic import BaseModel

from contraagent._internal.backends import notice_hooks, plugin_files
from contraagent._internal.backends.launch import Launch
from contraagent._internal.contracts import mcp_server
from contraagent._internal.contracts.calls import CallEmits, CallFile, schema_ref_of
from contraagent._internal.platform import envvars, sockets
from contraagent._internal.remote import serve
from contraagent._internal.remote.client import WorkerClient
from contraagent._internal.remote.requests import Replies, RequestSocket
from contraagent._internal.runs import emitted, notices

pytestmark = pytest.mark.skipif(sys.platform == "win32", reason="a worker runs on Linux and macOS")

HERE = Path(__file__).parent / "remote"


class Row(BaseModel):
    text: str


@pytest.fixture
def home(tmp_path: Path) -> Generator[Path]:
    """Where a test's socket goes, as a worker keeps its launches' (`serve._sockets_home`): under
    `tmp_path` on Linux, elsewhere a short directory of its own under `/tmp`, removed after."""
    made = serve._sockets_home(tmp_path)
    yield made
    if not made.is_relative_to(tmp_path):
        shutil.rmtree(made, ignore_errors=True)


def _launch(tmp_path: Path) -> tuple[Launch, Path, Path]:
    """A launch of task `emitter-a`, session `0.abc` of attempt 0, as the runner builds one: its
    MCP servers hold contraagent's, and its notices log holds a notice. Its emitted rows log and
    its notices log."""
    log, notes = emitted.path_of(tmp_path, "emitter-a"), notices.path_of(tmp_path, "emitter-a")
    call = CallFile(
        run="r",
        key="emitter-a",
        kind="emitter",
        emits=CallEmits(log=str(log), json_schema=Row.model_json_schema(), schema_ref=schema_ref_of(Row)),
    )
    path = call.write(tmp_path / "calls" / "emitter-a.json")
    config = tmp_path / "emitter-a.mcp.json"
    plugin_files.write_mcp_servers(config, {mcp_server.SERVER: mcp_server.server_table(sys.executable, path, "0.abc", 0)})
    emitted.begin(log, "", 0)
    notices.send(notes, "use the second file", sender="person")
    env = {envvars.CALL: str(path), envvars.NOTICES: str(notes), envvars.SESSION: "0.abc", envvars.NOTICE_MARK: "m1"}
    return Launch(prompt="Do it.", label="emitter-a", env=env, mcp_config=str(config)), log, notes


def test_the_run_records_a_request_as_the_session_it_sent_the_launch_as(tmp_path: Path):
    launch, log, notes = _launch(tmp_path)
    replies = Replies(launch)
    # what the agent names of itself is no part of a request: the run takes the launch's session
    got = replies({"op": "emit", "arguments": {"text": "a row"}, "session": "9.other", "attempt": 9})
    assert got == {"text": "Emitted as row 0.", "error": False, "seq": 0, "life": None, "handed": None}
    (row,) = emitted.rows_of(log, 0)
    assert (row.session, row.attempt) == ("0.abc", 0)
    assert replies({"op": "pending"}) == {"pending": True}
    taken = replies({"op": "take", "point": "turn"})
    assert taken["words"].endswith("use the second file") and "(mark m1)" in taken["words"]
    assert notices.read(notes).handed_to("0.abc") == [0]
    assert replies({"op": "pending"}) == {"pending": False}


def test_a_reply_is_what_the_tool_answers_on_the_run_s_host(tmp_path: Path):
    launch, log, _ = _launch(tmp_path)
    local = mcp_server.Emitter.from_env({envvars.CALL: launch.env[envvars.CALL], envvars.SESSION: "0.abc", envvars.ATTEMPT: "0"})
    refused = local.emit({"txt": 1})
    assert Replies(launch)({"op": "emit", "arguments": {"txt": 1}}) == {
        "text": refused.text,
        "error": True,
        "seq": refused.seq,
        "life": refused.life,
        "handed": refused.handed,
    }
    assert emitted.rows_of(log, 0) == []  # a row that does not check is recorded by neither


def test_a_relayed_answer_carries_the_row_s_number_the_life_and_the_answer_handed(monkeypatch: pytest.MonkeyPatch):
    reply = {"text": "Asked.", "error": False, "seq": 3, "life": 1, "handed": '"yes"'}
    monkeypatch.setattr(sockets, "ask", lambda path, request: reply)
    answer = mcp_server.relayed("requests.sock", {"op": "ask"}, "The question was not asked", "ask")
    assert (answer.text, answer.error, answer.seq, answer.life, answer.handed) == ("Asked.", False, 3, 1, '"yes"')


def test_a_request_contraagent_does_not_take_is_refused_and_records_nothing(tmp_path: Path):
    launch, log, notes = _launch(tmp_path)
    before = (log.read_bytes(), notes.read_bytes())
    replies = Replies(launch)
    assert "refused" in replies({"op": "take", "point": "start"})
    assert "refused" in replies({"op": "erase"})
    assert replies({"op": "ask", "arguments": {}})["error"] is True  # the task asks no questions
    assert (log.read_bytes(), notes.read_bytes()) == before


def test_the_run_replies_only_while_the_connection_takes_a_request(tmp_path: Path):
    """Request 1 of the running launch is recorded and replied; request 2, of a launch never
    sent, and request 3, of the launch once it ended, are refused and reach no `Replier`."""
    written = tmp_path / "replies.json"
    client = WorkerClient(
        "asking", [sys.executable, str(HERE / "requesting_worker.py"), str(written)], run="uid-r", timeout_grace_s=5, kill_grace_s=5
    )
    taken: list[dict[str, Any]] = []

    def reply(request: dict[str, Any]) -> dict[str, Any]:
        taken.append(request)
        return {"pending": True}

    try:
        client.launch("emitter-a", "emitter-a-1", 30, lambda root, put: {"launch": {}}, lambda data: None, reply=reply)
        deadline = time.monotonic() + 20
        while not written.exists() and time.monotonic() < deadline:  # request 3 comes after the end
            time.sleep(0.05)
    finally:
        client.close()
    got = json.loads(written.read_text())
    assert got["1"] == {"pending": True}
    assert "refused" in got["2"] and "refused" in got["3"]
    assert taken == [{"op": "pending", "session": "someone else's"}]


def test_a_request_once_the_worker_s_connection_ended_is_refused_and_sent_nowhere(tmp_path: Path):
    out = io.BytesIO()
    worker = serve.Worker(io.BytesIO(b""), out, tmp_path)
    worker._no_more_requests()
    assert "refused" in worker.relay(1, {"op": "pending"})
    assert out.getvalue() == b""


def test_a_request_the_worker_cannot_write_to_the_run_is_refused(tmp_path: Path):
    out = io.BytesIO()
    out.close()
    worker = serve.Worker(io.BytesIO(b""), out, tmp_path)
    assert worker.relay(1, {"op": "pending"}) == {"refused": "the worker could not write to the run"}


def test_a_request_waiting_as_the_worker_s_connection_ends_is_refused(tmp_path: Path):
    out = io.BytesIO()
    worker = serve.Worker(io.BytesIO(b""), out, tmp_path)
    got: list[dict[str, Any]] = []
    asking = threading.Thread(target=lambda: got.append(worker.relay(4, {"op": "pending"})))
    asking.start()
    while not out.getvalue():
        threading.Event().wait(0.01)
    assert json.loads(out.getvalue()) == {"t": "request", "id": 4, "n": 1, "request": {"op": "pending"}}
    worker._no_more_requests()
    asking.join(5)
    assert got == [{"refused": "the worker's connection to the run has ended"}]


def test_the_worker_relays_a_request_and_its_reply_through_the_launch_s_socket(tmp_path: Path, home: Path):
    out = io.BytesIO()
    worker = serve.Worker(io.BytesIO(b""), out, tmp_path)
    # on Linux, a path longer than a socket's address may be: reached through its directory
    path = (tmp_path / ("d" * 60) / ("e" * 60) if sys.platform.startswith("linux") else home) / "requests.sock"
    socket_ = RequestSocket(path, lambda request: worker.relay(7, request))
    socket_.start()
    try:
        got: list[dict[str, Any]] = []
        asking = threading.Thread(target=lambda: got.append(sockets.ask(str(path), {"op": "take", "point": "turn"})))
        asking.start()
        while not out.getvalue():
            threading.Event().wait(0.01)
        frame = json.loads(out.getvalue())
        sent = frame["request"].pop("id")
        assert isinstance(sent, str) and sent  # the request's own id, which a request sent again keeps
        assert frame == {"t": "request", "id": 7, "n": 1, "request": {"op": "take", "point": "turn"}}
        worker._replied({"t": "reply", "id": 7, "n": 1, "reply": {"words": "w"}})
        asking.join(5)
        assert got == [{"words": "w"}]
    finally:
        socket_.close()
    assert not path.exists()


def test_a_request_sent_again_after_the_worker_s_wait_gets_the_first_reply_and_reaches_the_run_once(
    tmp_path: Path, home: Path, monkeypatch: pytest.MonkeyPatch
):
    monkeypatch.setattr(serve, "REPLY_S", 0.3)
    out = io.BytesIO()
    worker = serve.Worker(io.BytesIO(b""), out, tmp_path)
    path = home / "requests.sock"
    relayed: list[dict[str, Any]] = []
    socket_ = RequestSocket(path, lambda request: (relayed.append(request), worker.relay(7, request))[1])
    socket_.start()
    try:
        got: list[dict[str, Any]] = []
        emit = {"op": "emit", "arguments": {"text": "a row"}}
        asking = threading.Thread(target=lambda: got.append(sockets.ask(str(path), emit, wait_s=10)))
        asking.start()
        deadline = time.monotonic() + 10
        while len(relayed) < 3 and time.monotonic() < deadline:  # the run is slow: the worker says to send it again
            time.sleep(0.05)
        assert len(relayed) >= 3 and len({r["id"] for r in relayed}) == 1  # sent again with its id
        sent = [json.loads(line) for line in out.getvalue().splitlines()]
        assert len(sent) == 1  # and relayed to the run once
        worker._replied({"t": "reply", "id": 7, "n": sent[0]["n"], "reply": {"text": "Row 1 emitted.", "error": False}})
        asking.join(5)
        assert got == [{"text": "Row 1 emitted.", "error": False}]
        assert [json.loads(line) for line in out.getvalue().splitlines()] == sent
    finally:
        socket_.close()


def test_a_request_the_run_never_replies_to_is_sent_again_until_the_ask_s_wait_has_passed(home: Path):
    path = home / "requests.sock"
    ids: list[str] = []
    socket_ = RequestSocket(path, lambda request: (ids.append(request["id"]), {"again": "the run did not reply"})[1])
    socket_.start()
    try:
        with pytest.raises(TimeoutError):
            sockets.ask(str(path), {"op": "pending"}, wait_s=0.5)
    finally:
        socket_.close()
    assert len(ids) >= 2 and len(set(ids)) == 1


def test_a_socket_path_longer_than_an_address_is_refused_where_no_proc_path_reaches_it(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    monkeypatch.setattr(sys, "platform", "darwin")
    path = tmp_path / ("d" * 120) / "requests.sock"
    socket_ = RequestSocket(path, lambda request: {})
    try:
        with pytest.raises(OSError, match="longer than the"):
            socket_.start()
    finally:
        socket_.close()


def test_a_worker_off_linux_keeps_its_sockets_in_a_short_directory_of_its_own(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    monkeypatch.setattr(sys, "platform", "darwin")
    home = serve._sockets_home(tmp_path / ("d" * 120))
    try:
        assert stat.S_IMODE(home.stat().st_mode) == 0o700
        assert len(os.fsencode(str(home / "12-345" / "requests.sock"))) <= 103  # what a macOS address holds
    finally:
        shutil.rmtree(home)


def test_the_mcp_tool_of_a_launch_on_a_worker_says_when_the_run_cannot_be_reached_or_refuses(tmp_path: Path, home: Path):
    launch, log, _ = _launch(tmp_path)
    env = {envvars.CALL: launch.env[envvars.CALL], envvars.SESSION: "0.abc", envvars.ATTEMPT: "0"}
    gone = mcp_server.Emitter.from_env({**env, envvars.REQUESTS: str(tmp_path / "none.sock")})
    answer = gone.emit({"text": "a row"})
    assert answer.error and "could not reach the run" in answer.text
    path = home / "requests.sock"
    refusing = RequestSocket(path, lambda request: {"refused": "the launch has ended"})
    refusing.start()
    try:
        answer = mcp_server.Emitter.from_env({**env, envvars.REQUESTS: str(path)}).emit({"text": "a row"})
    finally:
        refusing.close()
    assert answer.error and "the launch has ended" in answer.text and "Stop" in answer.text
    assert emitted.rows_of(log, 0) == []


@pytest.mark.parametrize(("reply", "takes"), [({"pending": False}, False), ({"refused": "ended"}, False), ({"pending": True}, True)])
def test_the_notice_hook_of_a_launch_on_a_worker_asks_the_run_whether_a_notice_waits(home: Path, reply: dict, takes: bool):
    path = home / "requests.sock"
    asked: list[dict[str, Any]] = []
    socket_ = RequestSocket(path, lambda request: asked.append(request) or reply)
    socket_.start()
    hook = Path(notice_hooks.__file__).with_name("notice.py")
    try:
        sys.path.insert(0, str(hook.parent))
        import notice  # the hook as the agent runs it: the standard library alone

        assert notice.asked(str(path)) is takes
        assert notice.asked(str(home / "none.sock")) is True  # left to the take, which says why
    finally:
        sys.path.remove(str(hook.parent))
        sys.modules.pop("notice", None)
        socket_.close()
    assert asked == [{"op": "pending"}]


def test_notice_take_on_a_worker_takes_through_the_launch_s_socket(home: Path):
    path = home / "requests.sock"
    socket_ = RequestSocket(path, lambda request: {"words": f"took at {request['point']}"} if request["op"] == "take" else {})
    socket_.start()
    try:
        env = {**os.environ, envvars.REQUESTS: str(path), envvars.NOTICES: "/nonexistent", envvars.SESSION: "0.abc"}
        done = subprocess.run(
            [sys.executable, "-m", "contraagent", "notice", "take", "turn", "text"], env=env, capture_output=True, text=True, timeout=60
        )
    finally:
        socket_.close()
    assert done.returncode == 0 and "took at turn" in done.stdout, done.stderr
