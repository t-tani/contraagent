"""The cancels log of a run (`runs.cancels`, `cancels.jsonl`): each row names its cause; a reader
takes the first row of a key of cause `flow` as the cancel in force as an invocation begins, a row
of cause `redone` is none, and an append that fails leaves the log as it was."""

import errno
import json

import pytest

from contraagent._internal.runs import cancels, files, layout


def test_a_reader_keeps_the_first_row_of_flow_code_s_cause_and_passes_over_a_line_of_another_shape(tmp_path):
    log = cancels.path_of(tmp_path)
    assert log == tmp_path / layout.CANCELS and layout.CANCELS in layout.LOGS
    cancels.append(log, cancels.CancelRow("survey-a", "enough found"))
    with log.open("a") as f:
        f.write('{"key": "survey-b", "reason": "r"}\nnot json\n{"key": "survey-b", "reason": "r", "cause": "time"}\n')
    cancels.append(log, cancels.CancelRow("verify-c", cancels.UNAWAITED, cancels.REDONE))
    cancels.append(log, cancels.CancelRow("survey-a", "a later reason"))  # a reader keeps the first
    cancels.append(log, cancels.CancelRow("verify-c", "the review found enough", cancels.FLOW))  # in a later invocation
    found = cancels.read(log)
    assert found.unread == [2, 3, 4]  # no cause, not JSON, a cause of another name
    assert [json.loads(line)["cause"] for line in log.read_text().splitlines() if "cause" in line][:2] == ["flow", "time"]
    assert cancels.kept(found.rows) == {"survey-a": "enough found", "verify-c": "the review found enough"}
    assert cancels.kept(found.rows[:2]) == {"survey-a": "enough found"}  # a cancel of cause `redone` is no cancel in force
    assert cancels.last_of(found.rows)["verify-c"] == cancels.CancelRow("verify-c", "the review found enough", "flow")
    assert cancels.CAUSES == ("flow", "redone")
    assert cancels.read(tmp_path / "absent.jsonl") == cancels.Read([], [])


@pytest.mark.parametrize("where", ["write", "flush"])
def test_an_append_that_fails_leaves_the_log_as_it_was(tmp_path, monkeypatch, where):
    log = cancels.path_of(tmp_path)
    cancels.append(log, cancels.CancelRow("survey-a", "enough found"))
    log.write_bytes(log.read_bytes()[:-1])  # its last line's newline cut: the next write ends it
    before = log.read_bytes()
    write_all = files.write_all

    def full_write(fd, data):
        write_all(fd, data[: len(data) // 2])
        raise OSError(errno.ENOSPC, "No space left on device")

    def full_flush(fd):
        raise OSError(errno.ENOSPC, "No space left on device")

    if where == "write":
        monkeypatch.setattr(files, "write_all", full_write)
    else:
        monkeypatch.setattr(files, "flush_file", full_flush)
    with pytest.raises(OSError):
        cancels.append(log, cancels.CancelRow("verify-c", "unawaited"))
    assert log.read_bytes() == before
