"""The cancels log of a run (`runs.cancels`, `cancels.jsonl`): one row of a key at most, the
first row's reason is what a reader reads, and an append that fails leaves the log as it was."""

import errno

import pytest

from contraagent._internal.runs import cancels, files, layout


def test_a_reader_takes_the_first_row_of_a_key_and_passes_over_a_line_of_another_shape(tmp_path):
    log = cancels.path_of(tmp_path)
    assert log == tmp_path / layout.CANCELS and layout.CANCELS in layout.LOGS
    cancels.append(log, cancels.CancelRow("survey-a", "enough found"))
    with log.open("a") as f:
        f.write('{"key": "survey-b"}\nnot json\n')
    cancels.append(log, cancels.CancelRow("verify-c", cancels.UNAWAITED))
    cancels.append(log, cancels.CancelRow("survey-a", "a later reason"))  # a reader keeps the first
    found = cancels.read(log)
    assert found.unread == [2, 3]
    assert cancels.reasons(found.rows) == {"survey-a": "enough found", "verify-c": "unawaited"}
    assert cancels.reason_of(found.rows, "survey-a") == "enough found" and cancels.reason_of(found.rows, "survey-b") is None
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
