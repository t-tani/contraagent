"""Notices: text sent to a running task, which each session of its coding agent is handed once,
in the order sent (`runs.notices`, `contraagent notice`, the runner, each agent's hooks)."""

import errno
import json
import os
import subprocess
import sys
import threading

import pytest
from pydantic import BaseModel

from contraagent import Pipeline, agent_task
from contraagent._internal.backends import notice_hooks
from contraagent._internal.backends.agy.hooks import command_line
from contraagent._internal.backends.codex.wire import hook_prompt
from contraagent._internal.cli import main
from contraagent._internal.platform import envvars
from contraagent._internal.runs import files, layout, notices
from contraagent._internal.runs.files import read_rows
from contraagent.backends import Stop
from contraagent.config import PipelineConfig
from contraagent.testing import StubAgent, writes

BUDGET = {"max_turns": 5, "timeout_s": 60}


class Count(BaseModel):
    n: int


def test_each_session_is_handed_each_notice_once_in_order(tmp_path):
    log = tmp_path / "notices" / "t.jsonl"
    assert notices.take(log, "0.a", "start") == [] and not log.exists()  # no notice: no log
    assert notices.send(log, "first", sender="person") == 0 and notices.send(log, "second", sender="person") == 1
    assert [n.text for n in notices.take(log, "0.a", "start")] == ["first", "second"]
    assert notices.take(log, "0.a", "turn") == []
    assert notices.send(log, "third", sender="person") == 2
    assert [n.number for n in notices.take(log, "0.a", "turn")] == [2]
    assert [n.number for n in notices.take(log, "1.b", "start")] == [0, 1, 2]  # a fresh session: every one
    notices.close(log)
    assert notices.send(log, "late", sender="person") is None and notices.take(log, "2.c", "start") == []
    held = notices.read(log)
    assert held.closed and [n.text for n in held.notices] == ["first", "second", "third"]
    assert [(h.session, h.point, h.numbers) for h in held.handings] == [
        ("0.a", "start", (0, 1)),
        ("0.a", "turn", (2,)),
        ("1.b", "start", (0, 1, 2)),
    ]


def test_a_task_that_ended_is_sent_nothing_although_it_was_sent_no_notice(tmp_path):
    log = tmp_path / "notices" / "t.jsonl"
    notices.close(log)
    assert notices.send(log, "late", sender="person") is None and notices.read(log).closed


def test_hooks_that_take_at_once_hand_each_notice_once(tmp_path):
    log = tmp_path / "notices" / "t.jsonl"
    for i in range(5):
        notices.send(log, f"n{i}", sender="person")
    got: list[int] = []
    lock = threading.Lock()

    def hook():
        taken = notices.take(log, "0.a", "turn")
        with lock:
            got.extend(n.number for n in taken)

    threads = [threading.Thread(target=hook) for _ in range(8)]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    assert sorted(got) == [0, 1, 2, 3, 4] and notices.read(log).handed_to("0.a") == [0, 1, 2, 3, 4]


def test_senders_at_once_never_pass_the_cap(tmp_path):
    """The cap is read under the lock that the send appends under: of senders at once, only as
    many as the cap allows are sent, and each refusal of flow code is recorded."""
    log = tmp_path / "notices" / "t.jsonl"
    got: list[int | None] = []
    lock = threading.Lock()

    def sender(i: int):
        number = notices.send(log, f"n{i}", sender="flow", max_notices=3)
        with lock:
            got.append(number)

    threads = [threading.Thread(target=sender, args=(i,)) for i in range(8)]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    held = notices.read(log)
    assert sorted(n for n in got if n is not None) == [0, 1, 2] and got.count(None) == 5
    assert held.held == 3 and [r.reason for r in held.refused] == ["full"] * 5


def test_the_rows_name_the_sender_the_refusal_and_the_lives(tmp_path):
    log = tmp_path / "notices" / "t.jsonl"
    assert notices.send(log, "Use base 10.", sender="person") == 0
    assert notices.send(log, "Skip f1.", sender="flow", max_length=8) == 1
    assert notices.send(log, "too long", sender="flow", max_length=4) is None
    assert notices.send(log, "too long", sender="person", max_length=4) is None  # the command tells the person
    notices.close(log)
    notices.reopen(log)
    assert notices.send(log, "Skip f2.", sender="flow", max_notices=1) == 2
    assert notices.send(log, "Skip f3.", sender="flow", max_notices=1) is None  # the new life holds one already
    rows = [{k: v for k, v in row.items() if k != "at"} for row in read_rows(log)]
    assert rows == [
        {"sent": "Use base 10.", "sender": "person"},
        {"sent": "Skip f1.", "sender": "flow"},
        {"refused": "long", "text": "too ", "length": 8},
        {"closed": True},
        {"reopened": True},
        {"sent": "Skip f2.", "sender": "flow"},
        {"refused": "full", "text": "Skip f3."},
    ]
    assert all(row["at"] for row in read_rows(log))
    held = notices.read(log)
    assert [(n.sender, n.life) for n in held.notices] == [("person", 0), ("flow", 0), ("flow", 1)]
    assert held.life == 1 and not held.closed and held.held == 1 and held.notified
    assert [n.number for n in notices.take(log, "1.a", "start")] == [0, 2]  # flow code's notice of life 0 is not handed


def test_a_refused_text_is_recorded_up_to_the_length_cap_with_its_length(tmp_path):
    """A refused notice of flow code is recorded with no more of its text than `max_length`
    characters, whatever it was refused for, since every hook of the task reads the log."""
    log = tmp_path / "notices" / "t.jsonl"
    text = "é" * 3000 + "🙂" * 3000  # characters, not bytes: 6000 of them
    assert notices.send(log, text, sender="flow", max_length=4000) is None  # long
    assert notices.send(log, "short", sender="flow", max_notices=0, max_length=4000) is None  # full, and within the cap
    notices.close(log)
    assert notices.send(log, text, sender="flow", max_length=4000) is None  # ended, and past the cap
    assert notices.send(log, text, sender="flow") is None  # ended, under no cap of its length
    held = notices.read(log)
    assert [(r.reason, r.text, r.length) for r in held.refused] == [
        ("long", text[:4000], 6000),
        ("full", "short", None),
        ("ended", text[:4000], 6000),
        ("ended", text, None),
    ]


def test_each_change_is_on_disk_when_it_returns(tmp_path, monkeypatch):
    """A power loss takes back no change of a notices log that returned: a notice that `send`
    numbered, a refusal, a handing a hook reported, the end of a life and a new one."""
    log = tmp_path / "notices" / "t.jsonl"
    flushed: list[int] = []  # the log's size at each flush of it
    flush = files.flush_file

    def watched(fd: int) -> None:
        if log.exists() and os.path.samestat(os.fstat(fd), log.stat()):
            flushed.append(os.fstat(fd).st_size)
        flush(fd)

    monkeypatch.setattr(files, "flush_file", watched)
    changes = [
        lambda: notices.send(log, "Use base 10.", sender="person"),
        lambda: notices.send(log, "too long", sender="flow", max_length=3),
        lambda: notices.take(log, "0.a", "turn"),
        lambda: notices.close(log),
        lambda: notices.reopen(log),
        lambda: notices.ask(log, "1.b"),
    ]
    for change in changes:
        flushed.clear()
        change()
        assert flushed[-1:] == [log.stat().st_size], len(read_rows(log))
    assert len(read_rows(log)) == len(changes)


def test_a_batch_of_notices_whose_write_fails_part_of_the_way_leaves_no_row(tmp_path, monkeypatch):
    """`notify` raises OSError when its rows cannot be written, and then none of them is a row of
    the log: a write that a full disk cuts after its first line takes that line back too."""
    log = tmp_path / "notices" / "t.jsonl"
    notices.send(log, "Use base 10.", sender="person")
    before = log.read_bytes()
    write_all = files.write_all

    def full_after_the_first_line(fd, data):
        cut = bytes(data).index(b"\n") + 5  # the first line and a few bytes of the second
        write_all(fd, bytes(data)[:cut])
        raise OSError(errno.ENOSPC, "No space left on device")

    monkeypatch.setattr(files, "write_all", full_after_the_first_line)
    with pytest.raises(OSError):
        notices.notify(log, [(notices.Position("0", 0), "Look at the tests."), (notices.Position("0", 1), "Look at the docs.")])
    monkeypatch.undo()
    assert log.read_bytes() == before
    assert [n.text for n in notices.read(log).notices] == ["Use base 10."]
    assert notices.notify(log, [(notices.Position("0", 0), "Look at the tests.")]) == [1]


def test_a_notice_of_flow_code_holds_its_id_a_name_as_a_string_and_a_position_as_an_object(tmp_path):
    """Every notice of flow code has an id; a position names the flow call and the notice's number
    among that call's notices to the task. A send of the same id and text gives the first's ticket;
    the log's current life is what the run begins the emitted rows log by."""
    log = tmp_path / "notices" / "t.jsonl"
    assert notices.life_of(log) == 0
    first = notices.Position("0.1", 0)
    assert notices.notify(log, [(first, "Look."), ("f-3", "Stop."), (first, "Look.")], max_notices=None) == [0, 1, 0]
    assert notices.notify(log, [(first, "Look again.")]) == ["reused"]
    rows = files.read_rows(log)
    assert [row.get("id") for row in rows] == [{"call": "0.1", "number": 0}, "f-3", {"call": "0.1", "number": 0}]
    assert [n.id for n in notices.read(log).notices] == [first, "f-3"] and notices.read(log).refused[0].id == first
    notices.close(log)
    notices.reopen(log)
    assert notices.life_of(log) == 1


def test_a_notice_that_names_no_sender_is_a_person_s(tmp_path):
    """A `sent` row that names no sender is a person's: every life is handed it, and flow code
    sent none."""
    log = tmp_path / "notices" / "t.jsonl"
    log.parent.mkdir()
    log.write_text(json.dumps({"sent": "Use base 10.", "at": "x"}) + "\n" + json.dumps({"closed": True, "at": "x"}) + "\n")
    notices.reopen(log)
    held = notices.read(log)
    assert [(n.sender, n.life) for n in held.notices] == [("person", 0)] and held.life == 1 and not held.notified
    assert [n.text for n in notices.take(log, "0.a", "start")] == ["Use base 10."]


def test_a_python_task_s_iteration_ends_once_its_life_ended(tmp_path):
    log = tmp_path / "notices" / "t.jsonl"
    assert notices.ask(log, "0.a") == ([], False) and not log.exists()  # no notice: no log
    notices.reopen(log)
    assert not log.exists()  # the first life goes on
    notices.send(log, '{"approve": true}', sender="person")
    handed, ended = notices.ask(log, "0.a")
    assert [n.text for n in handed] == ['{"approve": true}'] and not ended
    assert notices.ask(log, "0.a") == ([], False)
    notices.send(log, '{"approve": false}', sender="person")
    notices.close(log)  # a cancel: the notice sent before it is not handed
    assert notices.ask(log, "0.a") == ([], True)
    notices.reopen(log)
    handed, ended = notices.ask(log, "1.b")  # the attempt of the new life is handed the person's notices
    assert [n.number for n in handed] == [0, 1] and not ended
    assert [h.point for h in notices.read(log).handings] == ["read", "read"]


def test_notified_counts_flow_code_s_notices_of_the_current_life(tmp_path):
    log = tmp_path / "notices" / "t.jsonl"
    assert not notices.notified(log)
    notices.send(log, "a person's", sender="person")
    assert not notices.notified(log)
    notices.send(log, "refused", sender="flow", max_notices=1)
    assert not notices.notified(log)  # refused: not sent
    notices.close(log)
    notices.reopen(log)
    notices.send(log, "flow code's", sender="flow")
    assert notices.notified(log)
    notices.close(log)
    assert notices.notified(log)  # the journal row is written after the life ended
    notices.reopen(log)
    assert not notices.notified(log)


def test_each_coding_agent_is_answered_in_its_own_form():
    words = notices.words([notices.Notice(0, "Stop after step 2.")], "m1")
    assert words.startswith(notices.heading("m1")) and words.endswith("Stop after step 2.")
    assert notices.heading("m1") in notices.told_of("m1")
    claude = json.loads(notice_hooks.answer("claude", "turn", words))
    assert claude == {"hookSpecificOutput": {"hookEventName": "PostToolBatch", "additionalContext": words}}
    assert json.loads(notice_hooks.answer("claude", "final", words))["hookSpecificOutput"]["hookEventName"] == "Stop"
    assert json.loads(notice_hooks.answer("codex", "turn", words))["hookSpecificOutput"]["hookEventName"] == "PostToolUse"
    assert json.loads(notice_hooks.answer("codex", "final", words)) == {"decision": "block", "reason": words}
    assert json.loads(notice_hooks.answer("agy", "turn", words)) == {"injectSteps": [{"systemMessage": {"systemMessage": words}}]}
    assert json.loads(notice_hooks.answer("agy", "final", words)) == {"decision": "continue", "reason": words}
    assert notice_hooks.answer("text", "turn", words) == words
    assert all(notice_hooks.answer(form, "turn", "") == "" for form in notice_hooks.FORMS)


def test_the_hook_reads_nothing_of_contraagent_until_a_notice_was_sent(tmp_path):
    log = tmp_path / "notices" / "t.jsonl"
    env = {**os.environ, envvars.NOTICES: str(log), envvars.SESSION: "0.a", envvars.NOTICE_MARK: "m1"}
    hook = [sys.executable, "-I", "-S", str(notice_hooks.SCRIPT), "turn", "claude"]
    quiet = subprocess.run(hook, input='{"hook_event_name": "PostToolBatch"}', capture_output=True, text=True, env=env)
    assert quiet.returncode == 0 and quiet.stdout == "" and not log.exists()
    notices.send(log, "Stop after step 2.", sender="person")
    said = subprocess.run(hook, input="{}", capture_output=True, text=True, env=env)
    assert said.returncode == 0, said.stderr
    context = json.loads(said.stdout)["hookSpecificOutput"]["additionalContext"]
    assert context.startswith(notices.heading("m1")) and "Stop after step 2." in context
    again = subprocess.run(hook, input="{}", capture_output=True, text=True, env=env)
    assert again.stdout == ""  # handed once


def test_notice_send_names_a_task_of_the_run_s_plan(tmp_path, capsys):
    run_dir = tmp_path / "r"
    (run_dir / layout.PLAN).parent.mkdir(parents=True)
    (run_dir / layout.RUN_INFO).write_text("{}")
    (run_dir / layout.PLAN).write_text(json.dumps({"key": "count-a", "kind": "count"}) + "\n")
    assert main(["notice", "send", str(run_dir), "count-b", "hello"]) == 1
    assert "no task 'count-b'" in capsys.readouterr().err
    assert main(["notice", "send", str(run_dir), "count-a", "hello"]) == 0
    assert "sent notice 0 to count-a" in capsys.readouterr().out
    assert [(n.sender, n.text) for n in notices.read(notices.path_of(run_dir, "count-a")).notices] == [("person", "hello")]
    notices.close(notices.path_of(run_dir, "count-a"))
    assert main(["notice", "send", str(run_dir), "count-a", "again"]) == 1
    assert "has ended" in capsys.readouterr().err
    assert main(["notice", "send", str(tmp_path / "nothing"), "count-a", "hello"]) == 1


def test_codex_s_stop_hook_handing_a_notice_is_no_objection():
    def message(*texts):
        parts = [{"type": "input_text", "text": f'<hook_prompt hook_run_id="r1">{t}</hook_prompt>'} for t in texts]
        return {"type": "message", "role": "user", "content": parts}

    words = notices.words([notices.Notice(0, "Stop after step 2.")], "m1")
    assert hook_prompt(message(words)) is None
    assert hook_prompt(message(words, "- n: not a number")) == "- n: not a number"


def test_an_agy_launch_gets_the_notice_handlers():
    handlers = notice_hooks.agy_handlers("/py", command_line)
    assert set(handlers) == {"PreInvocation", "Stop"}
    assert handlers["PreInvocation"][0]["command"].endswith("notice.py turn agy")
    assert handlers["Stop"][0]["command"].endswith("notice.py final agy")


def test_a_session_is_handed_the_notices_sent_before_it_and_its_resume_the_later_ones(tmp_path):
    """A notice sent while the task waits reaches its first round's prompt; one sent during a
    round reaches the correction round's prompt; the task's end closes its log."""
    pipeline_box: dict = {}

    def reply(launch):
        log = notices.path_of(pipeline_box["run_dir"], launch.key)
        if launch.n == 1:
            notices.send(log, "Count the vowels too.", sender="person")
            return writes({"n": "many"})  # fails its checks: a correction round follows
        return writes({"n": 3})

    stub = StubAgent({"count": reply})
    task = agent_task("count", instructions="Count.", output=Count, table={**BUDGET, "max_corrections": 2, "retries": 0})
    pipeline = Pipeline(PipelineConfig({}), backends=stub.backends(), runs_dir=tmp_path / "runs", cwd=tmp_path)
    run_dir = tmp_path / "runs" / "r"
    pipeline_box["run_dir"] = run_dir
    report = pipeline.run(lambda: task("a"), run_id="r")
    assert report.ok
    first, second = stub.launches
    env = first.launch.env
    mark = env[envvars.NOTICE_MARK]
    assert notices.told_of(mark) in first.prompt and "Count the vowels too." not in first.prompt
    assert second.resumed and second.prompt.startswith(notices.heading(mark)) and "Count the vowels too." in second.prompt
    assert env[envvars.NOTICES] == str(notices.path_of(run_dir, "count-a").resolve()) and env[envvars.SESSION].startswith("0.")
    assert first.launch.plugin_dirs[-1] == str(notice_hooks.PLUGIN)
    held = notices.read(notices.path_of(run_dir, "count-a"))
    assert held.closed and [(h.point, h.numbers) for h in held.handings] == [("resume", (0,))]


@pytest.mark.parametrize("tools", [None, ()])
def test_a_fresh_session_is_handed_what_was_sent_before_it(tmp_path, tools):
    """A fresh attempt starts with every notice in its prompt; a light launch loads no hook."""
    box: dict = {}

    def reply(launch):
        if launch.n == 1:
            notices.send(notices.path_of(box["run_dir"], launch.key), "Use base 10.", sender="person")
            return writes({"n": 1}, stop=Stop.ERROR)
        return writes({"n": 1})

    stub = StubAgent({"count": reply})
    options = {"tools": tools, "output_from": "message"} if tools == () else {}
    task = agent_task("count", instructions="Count.", output=Count, **options, table={**BUDGET, "max_corrections": 0, "retries": 1})
    pipeline = Pipeline(PipelineConfig({}), backends=stub.backends(), runs_dir=tmp_path / "runs", cwd=tmp_path)
    box["run_dir"] = tmp_path / "runs" / "r"
    assert pipeline.run(lambda: task("a"), run_id="r").ok
    first, second = stub.launches
    assert "Use base 10." not in first.prompt and second.prompt.rstrip().endswith("Use base 10.")
    assert first.launch.env[envvars.SESSION] != second.launch.env[envvars.SESSION]
    assert first.launch.env[envvars.NOTICE_MARK] != second.launch.env[envvars.NOTICE_MARK]
    assert (str(notice_hooks.PLUGIN) in second.launch.plugin_dirs) == (tools is None)
    assert ("notices may be sent to you" in second.prompt) == (tools is None)  # a light launch is told of no hook
