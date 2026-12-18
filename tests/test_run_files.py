"""`contraagent._internal.runs`: a run document is replaced whole, never seen in part; a log is
appended whole and read by complete lines; one file name per task key; one time format."""

from __future__ import annotations

import ast
import asyncio
import errno
import json
import os
import random
import threading
from pathlib import Path

import pytest
from pydantic import BaseModel

import contraagent
from contraagent import Pipeline, python_task
from contraagent._internal.runs import layout
from contraagent._internal.runs import names as names_module
from contraagent._internal.runs.files import (
    append_lines,
    last_line,
    lines_at,
    parse_rows,
    read_document,
    read_lines,
    read_rows,
    seek_line,
    write_document,
)
from contraagent._internal.runs.times import iso_of, now_iso, parse_iso
from contraagent.config import PipelineConfig


def test_write_document_replaces_whole_and_leaves_no_temporary(tmp_path: Path):
    path = tmp_path / "run.json"
    path.write_text('{"old": true, "padding": "' + "x" * 1000 + '"}')
    assert write_document(path, '{"new": 1}') == path
    assert json.loads(read_document(path)) == {"new": 1}
    assert [p.name for p in tmp_path.iterdir()] == ["run.json"]


def test_write_document_keeps_no_temporary_when_the_replace_fails(tmp_path: Path):
    (tmp_path / "x.json").mkdir()  # a folder in the way: the replace fails
    with pytest.raises(OSError):
        write_document(tmp_path / "x.json", "{}")
    assert [p.name for p in tmp_path.iterdir()] == ["x.json"]


def test_concurrent_writers_end_with_one_valid_document(tmp_path: Path):
    path = tmp_path / "doc.json"
    barrier = threading.Barrier(8)

    def writer(n: int) -> None:
        barrier.wait()
        for i in range(50):
            write_document(path, json.dumps({"writer": n, "i": i, "body": "y" * 4000}))

    threads = [threading.Thread(target=writer, args=(n,)) for n in range(8)]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    doc = json.loads(read_document(path))
    assert doc["i"] == 49 and len(doc["body"]) == 4000
    assert [p.name for p in tmp_path.iterdir()] == ["doc.json"]


def test_a_reader_listing_json_never_sees_a_temporary_or_a_part(tmp_path: Path):
    folder = tmp_path / layout.CONTRACTS
    folder.mkdir()
    stop = threading.Event()
    errors: list[str] = []

    def writer(n: int) -> None:
        i = 0
        while not stop.is_set():
            write_document(folder / f"t{n % 3}.json", json.dumps({"n": n, "i": i, "body": "z" * 4000}))
            i += 1

    threads = [threading.Thread(target=writer, args=(n,)) for n in range(4)]
    for t in threads:
        t.start()
    try:
        for _ in range(300):
            for p in folder.glob("*.json"):
                if not p.name.startswith("t"):
                    errors.append(f"listed {p.name}")
                    continue
                try:
                    doc = json.loads(read_document(p))
                except ValueError as e:
                    errors.append(f"{p.name}: {e}")
                    continue
                if len(doc["body"]) != 4000:
                    errors.append(f"{p.name}: partial body")
    finally:
        stop.set()
        for t in threads:
            t.join()
    assert errors == []
    assert sorted(p.name for p in folder.iterdir()) == ["t0.json", "t1.json", "t2.json"]


#: The modules that write run records: documents (`run.json`, `cursor.json`, `contracts/`,
#: `definitions/`, `calls/`, `inflight/`, `pipeline/`) and logs; and a hub's and a relay's own files.
WRITERS = (
    "execution/run.py",
    "execution/journal.py",
    "execution/cursor.py",
    "execution/pipeline_files.py",
    "backends/launch.py",
    "contracts/contract.py",
    "contracts/calls.py",
    "execution/runner.py",
    "execution/python_tasks.py",
    "backends/process.py",
    "backends/transcript.py",
    "backends/omp/rpc.py",
    "pipeline/adapter.py",
    "hub/relay.py",
    "hub/store.py",
    "hub/segment_objects.py",
)


def test_writers_of_run_records_go_through_write_document_and_append_lines():
    root = Path(contraagent.__file__).parent / "_internal"
    direct: list[str] = []
    for name in WRITERS:
        tree = ast.parse((root / name).read_text())
        for node in ast.walk(tree):
            if not isinstance(node, ast.Call):
                continue
            if isinstance(node.func, ast.Attribute):
                attr, owner = node.func.attr, node.func.value
                if attr in ("write_text", "write_bytes") or (
                    attr in ("replace", "rename") and isinstance(owner, ast.Name) and owner.id == "os"
                ):
                    direct.append(f"{name}:{node.lineno} {attr}")
            elif isinstance(node.func, ast.Name) and node.func.id == "open":
                mode = node.args[1] if len(node.args) > 1 else next((k.value for k in node.keywords if k.arg == "mode"), None)
                if isinstance(mode, ast.Constant) and isinstance(mode.value, str) and ("a" in mode.value or "w" in mode.value):
                    direct.append(f"{name}:{node.lineno} open {mode.value!r}")
    assert direct == []


# --- logs: appended whole, read by complete lines ----------------------------------------


def test_lines_are_read_by_byte_offset_and_a_last_line_without_its_newline_waits(tmp_path):
    path = tmp_path / "log.jsonl"
    path.write_bytes("a\nbé\n".encode() + b"c" * 100 + b"\nd")
    assert lines_at(path, 0) == (["a", "bé"] + ["c" * 100], 107)
    assert lines_at(path, 0, max_lines=1) == (["a"], 2)
    assert lines_at(path, 0, max_bytes=4) == (["a"], 2)
    assert lines_at(path, 2, max_bytes=4) == (["bé"], 6)
    assert lines_at(path, 6, max_bytes=4) == (["c" * 100], 107)  # a longer line goes alone
    assert lines_at(path, 107) == ([], 107)  # "d" has no newline yet
    assert seek_line(path, 0) == (0, 0) and seek_line(path, 2) == (2, 6) and seek_line(path, 9) == (3, 107)
    assert read_lines(path) == (["a", "bé", "c" * 100], 3)
    assert read_lines(path, 1, 1) == (["bé"], 3)
    assert read_lines(path, 1, max_bytes=1) == (["bé"], 3)  # at least one line
    assert read_lines(path, 3) == ([], 3) and read_lines(path, 7) == ([], 3)
    assert read_lines(path, 0, 0) == ([], 3)


@pytest.mark.parametrize("block", [1, 3, 4096])
def test_the_last_complete_line_is_read_from_the_end(tmp_path, monkeypatch, block):
    from contraagent._internal.runs import files

    monkeypatch.setattr(files, "BLOCK", block)
    path = tmp_path / "log.jsonl"
    path.write_bytes(b"")
    assert last_line(path) is None
    path.write_bytes(b"d")
    assert last_line(path) is None  # no newline yet
    path.write_bytes("a\nbé\n".encode() + b"c" * 10 + b"\nd")
    assert last_line(path) == "c" * 10  # "d" has no newline yet
    path.write_bytes("bé\n".encode())
    assert last_line(path) == "bé"
    path.write_bytes(b"a\n\n")
    assert last_line(path) == ""


def test_a_line_breaks_at_a_newline_only(tmp_path):
    path = tmp_path / "log.jsonl"
    row = {"text": "one two\rthree\x0bfour"}
    path.write_bytes(json.dumps(row, ensure_ascii=False).encode() + b"\n" + b'{"b": "\xff"}\n')
    assert read_rows(path) == [row, {"b": "�"}]


def test_rows_skip_a_torn_line_and_a_value_that_is_not_an_object():
    assert parse_rows(['{"a": 1}', '{"a": 2', "[1, 2]", "3", '{"b": 3}']) == [{"a": 1}, {"b": 3}]


def cut_write(monkeypatch, written: int) -> None:
    """The next write to a file takes `written` bytes and then fails, as on a full disk."""
    real = os.write

    def write(fd: int, data) -> int:
        monkeypatch.setattr(os, "write", real)
        if written:
            real(fd, bytes(data)[:written])
        raise OSError(errno.ENOSPC, "No space left on device")

    monkeypatch.setattr(os, "write", write)


def test_an_append_after_a_write_that_was_cut_starts_on_a_line_of_its_own(tmp_path, monkeypatch):
    """A write that was cut leaves a line with no newline. The next append must not go on
    in that line: its first row would be read with the cut one, as one line that does not
    parse, and a resume would run that row's task again."""
    path = tmp_path / "journal.jsonl"
    append_lines(path, ['{"key": "a"}'])
    cut_write(monkeypatch, 9)
    with pytest.raises(OSError):
        append_lines(path, ['{"key": "b"}', '{"key": "lost"}'])
    assert path.read_bytes() == b'{"key": "a"}\n{"key": "'
    assert read_rows(path) == [{"key": "a"}]
    append_lines(path, ['{"key": "c"}', '{"key": "d"}'])
    assert read_rows(path) == [{"key": "a"}, {"key": "c"}, {"key": "d"}]
    assert read_lines(path) == (['{"key": "a"}', '{"key": "', '{"key": "c"}', '{"key": "d"}'], 4)
    append_lines(path, ['{"key": "e"}'])  # the log ends with a newline again: nothing is added
    assert path.read_bytes().endswith(b'{"key": "d"}\n{"key": "e"}\n')


def test_a_row_whose_newline_was_cut_is_read_once_the_next_append_ends_it(tmp_path, monkeypatch):
    path = tmp_path / "journal.jsonl"
    cut_write(monkeypatch, len('{"key": "a"}'))
    with pytest.raises(OSError):
        append_lines(path, ['{"key": "a"}'])
    assert read_rows(path) == []  # no newline yet: the line may still be being written
    append_lines(path, ['{"key": "b"}'])
    assert read_rows(path) == [{"key": "a"}, {"key": "b"}]


def test_a_write_cut_before_its_first_byte_changes_nothing(tmp_path, monkeypatch):
    path = tmp_path / "journal.jsonl"
    path.write_bytes(b'{"key": "a"}\n{"key": ')
    cut_write(monkeypatch, 0)
    with pytest.raises(OSError):
        append_lines(path, ['{"key": "b"}'])
    assert path.read_bytes() == b'{"key": "a"}\n{"key": '


def test_appended_lines_are_never_split_by_another_writer(tmp_path):
    path = tmp_path / "log.jsonl"
    barrier = threading.Barrier(8)

    def writer(n: int) -> None:
        barrier.wait()
        for i in range(100):
            append_lines(path, [json.dumps({"n": n, "i": i, "body": "x" * 3000}), json.dumps({"n": n, "i": i, "second": True})])

    threads = [threading.Thread(target=writer, args=(n,)) for n in range(8)]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    rows = read_rows(path)
    assert len(rows) == 1600
    assert all(b["n"] == a["n"] and b["i"] == a["i"] and b.get("second") for a, b in zip(rows[::2], rows[1::2], strict=True))


# --- names --------------------------------------------------------------------------------


@pytest.mark.parametrize(
    ("key", "name"),
    [
        ("summarize-alpha", "summarize-alpha"),
        ("pair_x", "pair_x"),
        ("python:prepare-alpha", "python_prepare-alpha~ea2e0c13"),
        ("pair:x", "pair_x~ba45220b"),
        ("Pair_X", "Pair_X~89f83096"),
        ("review-a~2", "review-a_2~fe7f3093"),
        ("x/../y", "x____y~cb660a78"),
        (".hidden", "_hidden~4747f185"),
        ("a@h.1", "a_h.1~44a770fd"),
        ("é/ü", "é_ü~5155a1d5"),
        ("con", "_con~f08dd14b"),
        ("a.", "a_~01248e26"),
    ],
)
def test_a_task_key_has_one_file_name_in_every_folder(key, name):
    # web/packages/api/src/export.test.ts checks taskFileName against the same pairs.
    assert layout.file_name(key) == name
    assert layout.stream(key) == f"streams/{name}.stream.jsonl"
    assert layout.stream_name(layout.stream(key)) == name
    folders = (layout.CONTRACTS, layout.CALLS, layout.INFLIGHT)
    assert [layout.task_entry(f, key) for f in folders] == [f"{f}/{name}.json" for f in folders]


def test_a_contract_path_is_relative_to_the_run_cwd():
    assert layout.file_path("out/a.json", "/w") == Path("/w/out/a.json")
    assert layout.file_path("/abs/a.json", "/w") == Path("/abs/a.json")
    assert layout.file_path("out/a.json", None) == Path("out/a.json")
    records = [json.dumps({"outputs": [{"path": "out/a.json"}], "inputs": [{"path": "in/b.json"}, {"path": "out/a.json"}]}), "{torn"]
    assert layout.contract_paths(records) == ["out/a.json", "in/b.json"]


# --- times --------------------------------------------------------------------------------


def test_times_are_written_in_utc_and_read_back_with_a_zone():
    assert iso_of(0) == "1970-01-01T00:00:00+00:00"
    assert iso_of(0.5, "milliseconds") == "1970-01-01T00:00:00.500+00:00"
    assert now_iso().endswith("+00:00") and len(now_iso()) == 25
    at = parse_iso("2026-10-15T09:30:00Z")
    assert at is not None and at.utcoffset() is not None and at == parse_iso("2026-10-15T09:30:00")
    assert parse_iso("2026-10-15T18:30:00+09:00") == at
    assert parse_iso("") is None and parse_iso("yesterday") is None and parse_iso(None) is None


def test_two_keys_have_two_file_names_on_every_operating_system():
    """`file_name` is one to one with the key, also where names that differ only in case name
    one file (macOS, Windows), and gives a name every system takes, of a bounded length."""
    keys = ["pair:x", "pair_x", "pair/x", "Pair_X", "PAIR:X", "pair_x~1", "pair_x~ba45220b", "con", "CON", "a.", "a_", "x" * 97, "x" * 96]
    names = [layout.file_name(key) for key in keys]
    assert len({name.casefold() for name in names}) == len(keys)
    assert all(names_module.is_portable(name) and len(name) <= layout.NAME_LENGTH + 9 for name in names)
    assert layout.file_name("x" * 96) == "x" * 96 and layout.file_name("x" * 97) == "x" * 96 + "~" + layout.key_hash("x" * 97)


def test_two_tasks_whose_keys_share_a_readable_name_keep_their_rows_apart(tmp_path):
    """The emitted rows of `pair:x` and `pair_x` go to two logs, and each task's flow code reads
    its own rows."""

    class Row(BaseModel):
        who: str
        n: int

    def emits_three(unit: str) -> int:
        for n in range(3):
            contraagent.emit(Row(who=unit, n=n))
        return 3

    produce = python_task(emits=Row)(emits_three)
    gather = python_task(emits=Row, kind="gather")(emits_three)  # its own output file

    async def flow():
        a = produce.options(key="pair:x")("A")
        b = gather.options(key="pair_x")("B")

        async def read(pending) -> list[tuple[str, int]]:
            return [(row.who, row.n) async for row in pending.emitted()]

        rows = await asyncio.gather(read(a), read(b))
        await a
        await b
        return rows

    report = Pipeline(PipelineConfig({}), runs_dir=tmp_path / "runs", cwd=tmp_path, progress=lambda line: None).run(flow)
    assert report.ok, report.failed
    assert report.value == [[("A", 0), ("A", 1), ("A", 2)], [("B", 0), ("B", 1), ("B", 2)]]
    assert sorted(p.name for p in (report.run_dir / layout.EMITTED).glob("*.jsonl")) == ["pair_x.jsonl", "pair_x~ba45220b.jsonl"]


def test_every_writer_of_a_task_file_names_it_by_file_name(tmp_path):
    from contraagent import Task
    from contraagent._internal.pipeline.adapter import SpecAdapter

    task = Task("review", unit="a", key="review-a~2")
    assert SpecAdapter("r1", tmp_path).call_path(task) == tmp_path / layout.task_entry(layout.CALLS, task.key)
    assert layout.task_entry(layout.CALLS, task.key) == "calls/review-a_2~fe7f3093.json"


def test_a_reader_holding_a_document_open_does_not_stop_its_replace(tmp_path):
    # Windows refuses to replace a file that Python's `open` holds: `platform.sharing` opens
    # it with delete sharing and replaces it with POSIX semantics.
    from contraagent._internal.platform import sharing

    doc = tmp_path / "d.json"
    write_document(doc, '{"n": 0}')
    with sharing.open_shared(doc) as held:
        write_document(doc, '{"n": 1}')
        assert json.loads(read_document(doc)) == {"n": 1}
        assert json.loads(held.read()) == {"n": 0}
    write_document(doc, '{"n": 2}')
    assert json.loads(read_document(doc)) == {"n": 2}
    assert [p.name for p in tmp_path.iterdir()] == ["d.json"]


def test_a_replace_refused_while_the_target_is_held_waits_for_its_close(tmp_path, monkeypatch, caplog):
    # What Windows does where a holder does not share deleting, or where the file system has
    # no POSIX rename; played here by refusing the first two replaces.
    from contraagent._internal.platform import sharing

    refusals = [PermissionError("held"), PermissionError("held")]

    def replace_once(src: str, dst: str) -> None:
        if refusals:
            raise refusals.pop()

    monkeypatch.setattr(sharing, "_replace_once", replace_once)
    monkeypatch.setattr(sharing, "_refusal_stays", lambda dst: False)
    monkeypatch.setattr(sharing, "POLL_S", 0)
    with caplog.at_level("WARNING", logger=sharing.__name__):
        sharing.replace(tmp_path / "a", tmp_path / "b")
    assert refusals == []
    held = f"{tmp_path / 'b'} is held open by another process; its replace waits until it is closed"
    assert [r.getMessage() for r in caplog.records] == [held]

    def denied(src: str, dst: str) -> None:
        raise PermissionError("denied")

    # A refusal that no close ends (a folder, a read-only file, denied access) is raised at once.
    monkeypatch.setattr(sharing, "_replace_once", denied)
    monkeypatch.setattr(sharing, "_refusal_stays", lambda dst: True)
    with pytest.raises(PermissionError):
        sharing.replace(tmp_path / "a", tmp_path / "b")


def test_an_absent_document_is_reported_at_once(tmp_path):
    with pytest.raises(FileNotFoundError):
        read_document(tmp_path / "d.json")


def test_every_folder_and_log_a_run_writes_is_one_of_its_own_files():
    """A working directory's comparison leaves out the run's own files (`layout.OWN`): a folder or
    log the run writes that is missing there would be recorded as a change of the workspace when
    the run directory is under it."""
    assert set(layout.FOLDERS) | set(layout.TASK_LOGS) | set(layout.LOGS) | {layout.STREAMS} <= set(layout.OWN)


class _Noted(BaseModel):
    text: str


@pytest.mark.skipif(os.name != "posix", reason="a umask and a file's mode bits are POSIX's")
def test_a_run_under_umask_077_leaves_each_of_its_files_to_its_own_user(tmp_path: Path):
    """The two workers of `contraagent docs workers` (Kinds that cannot be confined): a run
    started with `umask 077` writes no file or directory that another user of the host may
    read, a Python task's output and its logs among them, since contraagent widens no mode."""
    from contraagent import agent_task
    from contraagent.testing import StubAgent, writes

    seed = tmp_path / "seed"
    seed.write_text("7")
    seed.chmod(0o600)

    @python_task
    def chosen(unit: str, units: list[str]) -> list[str]:
        return random.Random(int(seed.read_text())).sample(units, 1)

    note = agent_task("note", instructions="Note.", output=_Noted, table={"max_turns": 3, "timeout_s": 60})

    async def flow():
        for unit in await chosen("sample", ["a", "b"]):
            await note(unit)

    before = os.umask(0o077)
    try:
        stub = StubAgent({"note": writes({"text": "ok"})}, execute=["chosen"])
        report = Pipeline(PipelineConfig({}), runs_dir=tmp_path / "runs", stub=stub, cwd=tmp_path).run(flow, run_id="r")
    finally:
        os.umask(before)
    assert report.ok, report
    found = [p for p in (tmp_path / "runs").rglob("*")]
    assert any(p.name == "journal.jsonl" for p in found) and any(p.parent.name == "out" or "out" in p.parts for p in found)
    wide = {p.relative_to(tmp_path).as_posix(): oct(p.stat().st_mode & 0o777) for p in found if p.stat().st_mode & 0o077}
    assert wide == {}
