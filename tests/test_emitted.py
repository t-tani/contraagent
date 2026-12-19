"""Emitted rows: the rows a task emits while it runs, by life, in a log of the run
(`runs.emitted`). `tests/lean/emitted_scenarios.py` compares what each change answers and
what the readers read with the Lean specification; these tests cover what the scenarios
leave out: the file's rows, the lock, lines that are no row, and a log read by its place."""

import json
import threading
import time

import pytest

from contraagent._internal.runs import emitted, files, layout, times
from contraagent._internal.runs.files import read_rows


def test_each_change_appends_one_row_of_its_own_shape(tmp_path):
    log = emitted.path_of(tmp_path, "survey/a")
    assert log == tmp_path / "emitted" / f"{layout.file_name('survey/a')}.jsonl" and layout.EMITTED in layout.OWN
    assert emitted.begin(log, "fp1", 0) == 0 and emitted.began_with(log) == "fp1"
    assert emitted.emit(log, {"id": "f1", "summary": "défaut"}, max_emitted=None, attempt=0, session="0.a") == 0
    assert emitted.emit(log, ["any", 1], max_emitted=None, attempt=1, session="1.b") == 1
    emitted.finish(log)
    rows = read_rows(log)
    assert all(times.parse_iso(row.pop("at")) is not None for row in rows)
    assert rows == [
        {"life": 0, "began": True, "fingerprint": "fp1"},
        {"life": 0, "seq": 0, "attempt": 0, "session": "0.a", "row": {"id": "f1", "summary": "défaut"}},
        {"life": 0, "seq": 1, "attempt": 1, "session": "1.b", "row": ["any", 1]},
        {"life": 0, "ended": True, "count": 2},
    ]
    assert "défaut" in log.read_text(encoding="utf-8")  # the row's text as it is
    first, second = emitted.rows_of(log, 0)
    assert (first.life, first.seq, first.attempt, first.session, first.row) == (0, 0, 0, "0.a", {"id": "f1", "summary": "défaut"})
    assert times.parse_iso(second.at) is not None and second.row == ["any", 1]
    assert emitted.told(log) == [first, second] and emitted.count_of(log, 0) == 2 and emitted.complete(log, 0)


def test_a_refused_change_writes_nothing(tmp_path):
    log = emitted.path_of(tmp_path, "t")
    assert emitted.emit(log, {}, max_emitted=None, attempt=0, session="0.a") == "not_begun"
    emitted.finish(log)
    assert not (tmp_path / layout.EMITTED).exists()  # nothing began: no log, no folder
    assert emitted.current_life(log) is None and emitted.told(log) == [] and emitted.count_of(log, 0) is None
    emitted.begin(log, "", 0)
    assert emitted.emit(log, {}, max_emitted=0, attempt=0, session="0.a") == "full"
    emitted.finish(log)
    emitted.finish(log)
    assert emitted.emit(log, {}, max_emitted=None, attempt=0, session="0.a") == "ended"
    assert [sorted(row) for row in read_rows(log)] == [["at", "began", "fingerprint", "life"], ["at", "count", "ended", "life"]]
    assert set(emitted.REFUSALS) == {"not_begun", "ended", "full"}


def test_a_begin_names_its_life_and_a_begin_of_the_current_life_writes_nothing(tmp_path):
    """The run names each life it begins by the task's notices log, so numbers may skip; a begin
    of the life that is current goes on with it, and one below it is refused."""
    log = emitted.path_of(tmp_path, "t")
    assert emitted.begin(log, "fp", 2) == 2 and emitted.current_life(log) == 2
    assert emitted.emit(log, {"n": 0}, max_emitted=None, attempt=0, session="0.a") == 0
    rows = read_rows(log)
    assert emitted.begin(log, "fp", 2) == 2 and read_rows(log) == rows  # retried after it wrote its row
    with pytest.raises(ValueError, match="life 1 cannot begin"):
        emitted.begin(log, "fp", 1)
    assert read_rows(log) == rows and [r.row for r in emitted.told(log)] == [{"n": 0}]
    assert emitted.begin(log, "fp", 5) == 5 and emitted.told(log) == [] and emitted.rows_of(log, 2)[0].row == {"n": 0}


def test_one_cap_bounds_the_rows_and_the_questions_of_a_life_together(tmp_path):
    """`max_emitted` counts rows and questions together; a question knows how many rows of its
    life came before it in the log."""
    log = emitted.path_of(tmp_path, "t")
    emitted.begin(log, "", 0)
    assert emitted.emit(log, {"n": 0}, max_emitted=3, attempt=0, session="0.a") == 0
    assert emitted.ask(log, {"q": 0}, max_emitted=3, attempt=0, session="0.a") == 0
    assert emitted.emit(log, {"n": 1}, max_emitted=3, attempt=0, session="0.a") == 1
    assert emitted.ask(log, {"q": 1}, max_emitted=3, attempt=0, session="0.a") == "full"
    assert emitted.emit(log, {"n": 2}, max_emitted=3, attempt=0, session="0.a") == "full"
    assert emitted.ask(log, {"q": 0}, max_emitted=3, attempt=0, session="0.a") == 0  # the same question: no new one
    assert emitted.ask(log, {"q": 1}, max_emitted=None, attempt=0, session="0.a") == 1
    assert [(q.number, q.after) for q in emitted.asks_of(log, 0)] == [(0, 1), (1, 2)]
    assert [(q.number, q.after) for q in emitted.parse(read_rows(log)) if isinstance(q, emitted.Asked)] == [(0, 1), (1, 2)]
    assert emitted.asks_after_of(log, 0) is None  # the life is cut
    emitted.finish(log)
    assert emitted.asks_after_of(log, 0) == [1, 2] and emitted.count_of(log, 0) == 2


def test_a_carry_begins_a_life_with_copies_of_the_rows_of_the_life_before_it(tmp_path):
    """A carry begins a new life, with the fingerprint given, whose first rows are the rows of the
    life that was current, in order, each with its number, its attempt, its session and its JSON,
    naming the life it came from; the life carried from stays as it is, and no question is
    carried. A new session is told the copies, and emits after them."""
    log = emitted.path_of(tmp_path, "t")
    emitted.begin(log, "fp", 0)
    emitted.emit(log, {"n": 0}, max_emitted=None, attempt=0, session="0.a")
    emitted.ask(log, {"q": 1}, max_emitted=None, attempt=0, session="0.a")
    emitted.emit(log, {"n": 1}, max_emitted=None, attempt=1, session="1.b")  # the life is cut: no end
    carried = emitted.carry(log, "fp", 1, max_emitted=None)
    assert carried == emitted.Carried(life=1, source=0, copied=2)
    assert emitted.current_life(log) == 1 and emitted.began_with(log) == "fp" and not emitted.complete(log, 1)
    rows = read_rows(log)[-3:]
    for row in rows:
        row.pop("at")
    assert rows == [
        {"life": 1, "began": True, "fingerprint": "fp"},
        {"life": 1, "seq": 0, "attempt": 0, "session": "0.a", "row": {"n": 0}, "from": 0},
        {"life": 1, "seq": 1, "attempt": 1, "session": "1.b", "row": {"n": 1}, "from": 0},
    ]
    told = emitted.told(log)
    assert [(r.seq, r.attempt, r.session, r.row, r.carried_from) for r in told] == [(0, 0, "0.a", {"n": 0}, 0), (1, 1, "1.b", {"n": 1}, 0)]
    assert [(r.seq, r.carried_from) for r in emitted.rows_of(log, 0)] == [(0, None), (1, None)] and emitted.count_of(log, 0) is None
    assert emitted.told_asks(log) == [] and len(emitted.asks_of(log, 0)) == 1
    assert emitted.emit(log, {"n": 2}, max_emitted=None, attempt=0, session="0.c") == 2
    emitted.finish(log)
    assert emitted.count_of(log, 1) == 3


def test_a_carry_copies_under_the_cap_and_a_carry_of_no_life_is_a_begin(tmp_path):
    log = emitted.path_of(tmp_path, "t")
    assert emitted.carry(log, "fp", 0, max_emitted=2) == emitted.Carried(life=0, source=None, copied=0)
    for n in range(3):
        emitted.emit(log, {"n": n}, max_emitted=None, attempt=0, session="0.a")
    emitted.finish(log)  # how the life ended does not count
    assert emitted.carry(log, "fp2", 2, max_emitted=2) == emitted.Carried(life=2, source=0, copied=2)
    assert [r.row for r in emitted.told(log)] == [{"n": 0}, {"n": 1}] and emitted.began_with(log) == "fp2"
    assert emitted.emit(log, {"n": 2}, max_emitted=2, attempt=0, session="0.b") == "full"
    # A carry of a carried life copies its copies, each naming the life it was copied from.
    assert emitted.carry(log, "fp2", 3, max_emitted=None) == emitted.Carried(life=3, source=2, copied=2)
    assert [r.carried_from for r in emitted.told(log)] == [2, 2]
    # A carry into the life that is current already writes nothing, as a begin does.
    rows = read_rows(log)
    assert emitted.carry(log, "fp2", 3, max_emitted=None) == emitted.Carried(life=3, source=None, copied=2) and read_rows(log) == rows


def test_a_carry_whose_copy_cannot_be_appended_keeps_the_rows_copied_before_it(tmp_path, monkeypatch):
    log = emitted.path_of(tmp_path, "t")
    emitted.begin(log, "fp", 0)
    for n in range(3):
        emitted.emit(log, {"n": n}, max_emitted=None, attempt=0, session="0.a")
    real = emitted.append_lines
    appended: list[str] = []

    def append(path, lines, **kwargs):
        if '"from"' in lines[0] and len(appended) == 2:
            raise OSError(28, "No space left on device")
        appended.extend(lines)
        return real(path, lines, **kwargs)

    monkeypatch.setattr(emitted, "append_lines", append)
    with pytest.raises(emitted.CarryCut) as cut:
        emitted.carry(log, "fp", 1, max_emitted=None)
    assert cut.value.carried == emitted.Carried(life=1, source=0, copied=1)
    assert [r.row for r in emitted.told(log)] == [{"n": 0}]  # the life holds the first rows, as a lower cap would leave


def test_a_began_row_with_no_fingerprint_begins_a_life_no_carry_goes_on_from(tmp_path):
    log = emitted.path_of(tmp_path, "t")
    log.parent.mkdir(parents=True)
    log.write_text(json.dumps({"life": 0, "began": True}) + "\n", encoding="utf-8")
    assert emitted.current_life(log) == 0 and emitted.began_with(log) is None


def test_emits_that_run_at_once_number_their_rows_one_after_another(tmp_path):
    log = emitted.path_of(tmp_path, "t")
    emitted.begin(log, "", 0)
    got: list[int | str] = []
    lock = threading.Lock()

    def tool_call(n: int) -> None:
        answer = emitted.emit(log, {"n": n}, max_emitted=12, attempt=0, session="0.a")
        with lock:
            got.append(answer)

    threads = [threading.Thread(target=tool_call, args=(n,)) for n in range(16)]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    assert sorted(a for a in got if isinstance(a, int)) == list(range(12)) and got.count("full") == 4
    assert [row.seq for row in emitted.rows_of(log, 0)] == list(range(12))
    assert len({row.row["n"] for row in emitted.rows_of(log, 0)}) == 12


def test_a_reader_is_not_refused_the_log_while_a_change_holds_its_lock(tmp_path):
    log = emitted.path_of(tmp_path, "t")
    emitted.begin(log, "", 0)
    with files.folder_locked(log):
        assert emitted.current_life(log) == 0 and emitted.told(log) == []


def test_a_line_that_is_no_row_is_passed_over(tmp_path):
    log = emitted.path_of(tmp_path, "t")
    emitted.begin(log, "", 0)
    with log.open("a", encoding="utf-8") as f:
        f.write("not json\n")
        f.write(json.dumps({"life": 0, "seq": "0", "attempt": 0, "session": "0.a", "row": {}}) + "\n")  # no number
        f.write(json.dumps({"life": True, "began": True}) + "\n")  # no life
        f.write(json.dumps([1, 2]) + "\n")
    assert emitted.emit(log, {}, max_emitted=None, attempt=0, session="0.a") == 0
    assert emitted.begin(log, "", 1) == 1 and emitted.current_life(log) == 1


def test_a_change_reads_the_row_whose_write_was_cut_before_its_newline(tmp_path):
    """A row whole but for its newline is ended before the next change reads the log, so the
    row after it takes the next number, not the same."""
    log = emitted.path_of(tmp_path, "t")
    emitted.begin(log, "", 0)
    emitted.emit(log, {"n": 0}, max_emitted=None, attempt=0, session="0.a")
    whole = log.read_bytes()
    with log.open("ab") as f:
        f.write(whole.splitlines(keepends=True)[-1].replace(b'"seq": 0', b'"seq": 1').rstrip(b"\n"))
    assert [row.seq for row in emitted.rows_of(log, 0)] == [0]  # a line with no end is not read yet
    assert emitted.emit(log, {"n": 2}, max_emitted=None, attempt=0, session="0.a") == 2
    assert [row.seq for row in emitted.rows_of(log, 0)] == [0, 1, 2]


def test_a_line_cut_inside_a_row_stays_no_row(tmp_path):
    log = emitted.path_of(tmp_path, "t")
    emitted.begin(log, "", 0)
    with log.open("a", encoding="utf-8") as f:
        f.write('{"life": 0, "seq": 0, "att')
    emitted.end_line(log)
    assert log.read_text(encoding="utf-8").endswith("\n")
    assert emitted.emit(log, {}, max_emitted=None, attempt=0, session="0.a") == 0
    emitted.finish(log)
    assert emitted.count_of(log, 0) == 1


def test_a_log_that_cannot_be_read_is_not_read_as_empty(tmp_path):
    log = emitted.path_of(tmp_path, "t")
    log.mkdir(parents=True)  # a folder in its place
    with pytest.raises(OSError):
        emitted.count_of(log, 0)
    with pytest.raises(OSError):
        emitted.emit(log, {}, max_emitted=None, attempt=0, session="0.a")


def _no_flush(monkeypatch):
    """What is measured is the reading: a flush to disk takes what the disk takes."""
    monkeypatch.setattr(files, "flush_file", lambda fd: None)
    monkeypatch.setattr(files, "flush_folder", lambda path: None)


def test_a_kept_log_emits_and_polls_many_rows_in_time_linear_in_them(tmp_path, monkeypatch):
    """Each emit and each poll of a kept log reads only the rows appended since its last read,
    so the last thousand rows of a long log cost what the first thousand did. Read whole each
    time, the fifth thousand of them would cost some nine times the first."""
    _no_flush(monkeypatch)
    log = emitted.path_of(tmp_path, "t")
    tool, poll = emitted.EmittedLog(log), emitted.EmittedLog(log)  # a session's emit tool, the run's poll
    tool.begin("", 0)
    batches: list[float] = []
    for batch in range(6):
        start = time.perf_counter()
        for n in range(batch * 1000, (batch + 1) * 1000):
            assert tool.emit({"n": n, "text": "x" * 60}, max_emitted=None, attempt=0, session="0.a") == n
            assert len(poll.told()) == n + 1
        batches.append(time.perf_counter() - start)
    assert min(batches[-2:]) < 4 * min(batches[:2]) + 0.05, batches
    assert [row.row["n"] for row in emitted.told(log)] == list(range(6000))  # what a read of the whole log reads


def _lines(rows: list[dict]) -> bytes:
    return "".join(json.dumps(row) + "\n" for row in rows).encode()


def test_a_kept_log_reads_a_log_replaced_or_written_anew_from_its_start(tmp_path):
    log = emitted.path_of(tmp_path, "t")
    kept = emitted.EmittedLog(log)
    emitted.begin(log, "", 0)
    for n in range(3):
        emitted.emit(log, {"n": n}, max_emitted=None, attempt=0, session="0.a")
    assert [row.row["n"] for row in kept.told()] == [0, 1, 2]
    first = log.read_bytes()

    def rows(life: int, values: range, *, at: str) -> list[dict]:
        began = {"life": life, "began": True, "at": at}
        return [began] + [{"life": life, "seq": i, "attempt": 0, "session": "0.b", "row": {"n": n}, "at": at} for i, n in enumerate(values)]

    # Another file in its place, longer than the place the kept log reached.
    files.write_document(log, _lines(rows(0, range(10, 30), at="x") + [{"life": 0, "ended": True, "count": 20, "at": "x"}]))
    assert [row.row["n"] for row in kept.told()] == list(range(10, 30)) and kept.count_of(0) == 20
    # The same file, cut back to fewer bytes than that place.
    assert len(first) < log.stat().st_size
    log.write_bytes(first)
    assert [row.row["n"] for row in kept.told()] == [0, 1, 2] and not kept.complete(0)
    # The same file written anew in place, as long as before or longer, from another first line.
    with log.open("r+b") as f:
        f.write(_lines(rows(0, range(20, 24), at="y") + rows(1, range(30, 32), at="y")))
    assert kept.current_life() == 1 and [row.row["n"] for row in kept.rows_of(0)] == [20, 21, 22, 23]
    assert [row.row["n"] for row in kept.told()] == [30, 31] == [row.row["n"] for row in emitted.told(log)]
    # No file: an empty log.
    log.unlink()
    assert kept.current_life() is None and list(kept.told()) == [] and kept.count_of(0) is None


def test_a_kept_log_that_cannot_be_read_keeps_what_it_read(tmp_path):
    log = emitted.path_of(tmp_path, "t")
    kept = emitted.EmittedLog(log)
    emitted.begin(log, "", 0)
    emitted.emit(log, {"n": 0}, max_emitted=None, attempt=0, session="0.a")
    assert len(kept.told()) == 1
    moved = log.with_name("moved.jsonl")
    log.rename(moved)
    log.mkdir()  # a folder in its place
    with pytest.raises(OSError):
        kept.told()
    log.rmdir()
    moved.rename(log)
    emitted.emit(log, {"n": 1}, max_emitted=None, attempt=0, session="0.a")
    assert [row.row["n"] for row in kept.told()] == [0, 1]
