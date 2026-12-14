"""omp's event wire, read from recordings of a real omp: `--mode json` lines and RPC frames.

`tests/fixtures/omp/<version>/` holds one launch per wire, recorded with the same prompt
(read a file, run `echo hi`, one `web_search`, reply "done") and slimmed (long strings cut,
paths replaced) by `fixtures/omp/record.py`, and `stop.jsonl`, a launch whose plugin's stop
hook objected once and whose task denied a command. A newer omp gets a new directory recorded the
same way; the tests run on every recording.
"""

import json
from collections import Counter
from pathlib import Path

import pytest

from contraagent._internal.backends.omp.rpc import RpcReader
from contraagent._internal.backends.omp.wire import TraceReader, normalize_event
from contraagent.backends import Launch, Stop

FIXTURES = Path(__file__).parent / "fixtures" / "omp"
VERSIONS = sorted(p.parent.name for p in FIXTURES.glob("*/json.jsonl"))
LAUNCH = Launch(prompt="x", label="t", model="anthropic/claude-haiku-5-5")


def events(version: str, wire: str) -> list[dict]:
    return [json.loads(line) for line in (FIXTURES / version / f"{wire}.jsonl").read_text(encoding="utf-8").splitlines() if line.strip()]


def via_json(version: str):
    return TraceReader().read((FIXTURES / version / "json.jsonl").read_bytes()).result(LAUNCH, "omp", exit_code=0, killed=None)


def via_rpc(version: str):
    rpc = RpcReader("t")
    for frame in events(version, "rpc"):
        rpc.feed(frame)
        if rpc.done:
            break
    return rpc.result(LAUNCH, "omp-rpc", exit_code=None, killed=None)


@pytest.mark.parametrize("version", VERSIONS)
@pytest.mark.parametrize("read", [via_json, via_rpc], ids=["json", "rpc"])
def test_a_recorded_launch_reads_whole_and_counts_each_call_once(version, read):
    result = read(version)
    assert result.stop == Stop.COMPLETED and result.ok and result.result_text == "done"
    assert result.tool_uses == {"read": 1, "bash": 1, "web_search": 1}
    assert result.web_queries == ["oh-my-pi coding agent"]
    assert len(result.usage.calls) >= 2 and sum(c.output for c in result.usage.calls) > 0 and result.cost_usd and result.cost_usd > 0
    assert result.unread_events == {}, "omp sends events this reader does not know"
    assert json.loads(result.raw_result["tool_args"]["bash"][0])["command"] == "echo hi"


@pytest.mark.parametrize("version", VERSIONS)
def test_omp_answers_get_state_after_stdin_s_eof(version):
    """The recorder closes stdin right after `get_state` (`OmpRpcBackend._harvest_state`):
    the response still comes, with the session id and the model's context window."""
    rpc = RpcReader("t")
    for frame in events(version, "rpc"):
        rpc.feed(frame)
    assert rpc.state_seen and rpc.session_id and rpc.context_window
    result = rpc.result(LAUNCH, "omp-rpc", exit_code=None, killed=None)
    assert result.unread_events == {}


@pytest.mark.parametrize("version", VERSIONS)
def test_both_wires_read_the_same_launch_alike(version):
    a, b = via_json(version), via_rpc(version)
    assert (a.tool_uses, a.web_queries, a.result_text) == (b.tool_uses, b.web_queries, b.result_text)
    assert len(a.usage.calls) == len(b.usage.calls)
    assert a.session_id  # `--mode json` names its session; the RPC launch ran with --no-session


@pytest.mark.parametrize("version", VERSIONS)
def test_the_monitor_shows_each_tool_call_of_a_recording(version):
    shown = [normalize_event(e) for e in events(version, "json")]
    starts = [e for e in shown if e["type"] == "tool_execution_start"]
    assert [e["tool"] for e in starts] == ["read", "bash", "web_search"]
    assert starts[1]["cmd"] == "echo hi" and "web_query" not in starts[1]
    assert starts[2]["cmd"] == starts[2]["web_query"] == "oh-my-pi coding agent"
    ends = [e for e in shown if e["type"] == "tool_execution_end"]
    assert len(ends) == 3 and "hi" in ends[1]["out"]


def test_an_event_this_reader_does_not_know_is_counted():
    reader = TraceReader()
    reader.feed({"type": "brand_new_event"})
    reader.feed({"type": "message_update", "assistantMessageEvent": {"type": "sparkle_delta"}})
    assert reader.result(LAUNCH, "omp", exit_code=0, killed=None).unread_events == {
        "brand_new_event": 1,
        "message_update/sparkle_delta": 1,
    }


def test_a_tool_call_s_streamed_arguments_are_read_and_not_shown():
    """omp 18.22 sends `tool_stream_update` while the model writes the arguments of an `edit`
    call, in `--mode json` with only these fields; the tool call shows when it starts."""
    event = {"type": "tool_stream_update", "toolCallId": "c1", "toolName": "edit"}
    reader = TraceReader()
    reader.feed(event)
    assert reader.result(LAUNCH, "omp", exit_code=0, killed=None).unread_events == {}
    assert normalize_event(event) == {"type": "skip"}


def test_an_error_omp_retried_past_is_not_the_outcome():
    reader = TraceReader()
    failed = {"role": "assistant", "content": [], "errorStatus": 429, "errorMessage": "rate limit exceeded"}
    reader.feed({"type": "message_end", "message": failed})
    reader.feed({"type": "message_update", "assistantMessageEvent": {"type": "text_end", "content": "done"}})
    reader.feed({"type": "message_end", "message": {"role": "assistant", "content": [{"type": "text", "text": "done"}]}})
    assert reader.result(LAUNCH, "omp", exit_code=0, killed=None).stop == Stop.COMPLETED
    reader.feed({"type": "message_end", "message": failed})
    assert reader.result(LAUNCH, "omp", exit_code=0, killed=None).stop == Stop.RATE_LIMITED


def test_a_provider_error_is_the_launchs_reason():
    reader = TraceReader()
    refused = {"role": "assistant", "content": [], "stopReason": "error", "errorMessage": "403 free tier only in OpenCode"}
    reader.feed({"type": "message_end", "message": refused})
    result = reader.result(LAUNCH, "omp", exit_code=1, killed=None)
    assert result.stop == Stop.ERROR and result.stderr_tail == "403 free tier only in OpenCode"


def test_unread_events_reach_the_journal_summed_over_rounds(tmp_path):
    from contraagent import Task, TaskResult
    from contraagent._internal.contracts.contract import fold_spend
    from contraagent._internal.execution.journal import Journal
    from contraagent.backends import LaunchResult

    first = LaunchResult(label="t", unread_events={"session_settled": 1})
    last = fold_spend(first, LaunchResult(label="t", unread_events={"session_settled": 1, "new_thing": 2}))
    journal = Journal(tmp_path / "j.jsonl", tmp_path / "l.jsonl", run_id="r", run_group="r", unit_of=lambda t: t.unit)
    row = journal.row(TaskResult(task=Task("k", key="t"), ok=False, stop="error", launch_result=last))
    assert row.unread_events == {"session_settled": 2, "new_thing": 2}


def test_a_launch_that_names_no_model_leaves_the_journals_model_empty(tmp_path):
    """The route (`hop 1/1 stub`) is not a model name."""
    from contraagent import Task, TaskResult
    from contraagent._internal.execution.journal import Journal
    from contraagent.backends import LaunchResult

    journal = Journal(tmp_path / "j.jsonl", tmp_path / "l.jsonl", run_id="r", run_group="r", unit_of=lambda t: t.unit)
    result = TaskResult(task=Task("k", key="t"), ok=True, stop="completed", launch_result=LaunchResult(label="t"), route="hop 1/1 stub")
    row = journal.row(result)
    assert row.model == "" and row.route == "hop 1/1 stub"


def recorded_peak(version: str, wire: str) -> int:
    """The largest whole input of one assistant `message_end` of a recording, read apart from the reader."""
    usages = [
        e["message"]["usage"]
        for e in events(version, wire)
        if e.get("type") == "message_end"
        and e.get("message", {}).get("role") == "assistant"
        and isinstance(e["message"].get("usage"), dict)
    ]
    return max(u.get("input", 0) + u.get("cacheRead", 0) + u.get("cacheWrite", 0) for u in usages)


@pytest.mark.parametrize("version", VERSIONS)
@pytest.mark.parametrize(("read", "wire"), [(via_json, "json"), (via_rpc, "rpc")], ids=["json", "rpc"])
def test_a_recorded_launch_reports_its_peak_context(version, read, wire):
    result = read(version)
    assert result.peak_context == recorded_peak(version, wire) >= result.usage.resident > 0


STOP_VERSIONS = sorted(p.parent.name for p in FIXTURES.glob("*/stop.jsonl"))


@pytest.mark.parametrize("version", STOP_VERSIONS)
def test_a_stop_hook_s_objection_is_read_from_the_continued_session(version):
    """`stop.jsonl`: the plugin's stop hook objected once and omp went on in the same session,
    and the task's `Bash(rm:*)` blocked the call. The model may also read the plugin's skill
    after the objection, and fixes the file by writing it again or by editing it (omp 19): each
    call is counted once, whichever calls the model made."""
    result = TraceReader().read((FIXTURES / version / "stop.jsonl").read_bytes()).result(LAUNCH, "omp", exit_code=0, killed=None)
    assert result.stop == Stop.COMPLETED and result.ok
    assert result.hook_errors == [["out.txt: must hold the word BANANA, not APPLE"]]
    started = Counter(e["toolName"] for e in events(version, "stop") if e["type"] == "tool_execution_start")
    assert started["write"] >= 1 and started["write"] + started["edit"] == 2 and started["bash"] == 1
    assert result.tool_uses == started and result.unread_events == {}
    shown = [normalize_event(e) for e in events(version, "stop")]
    said = [e["text"] for e in shown if e["type"] == "session_line" and e["text"].startswith("Stop hook feedback:")]
    assert said == ["Stop hook feedback:\nThe output file does not pass its checks:\n- out.txt: must hold the word BANANA, not APPLE"]
    blocked = [e for e in shown if e["type"] == "tool_execution_end" and e["tool"] == "bash"]
    assert blocked[0]["err"] and "denied by the task's disallowed_tools: Bash(rm:*)" in blocked[0]["out"]


@pytest.mark.parametrize("version", VERSIONS)
def test_max_turns_ends_a_launch_as_the_turn_past_it_begins(version):
    """omp has no turn cap: contraagent counts its turns, and the second `turn_start` is past
    a cap of one, however many tool calls the first turn made in parallel."""
    from contraagent._internal.backends.wire import LimitsWatch
    from contraagent.backends import OmpBackend
    from contraagent.config import Limits

    assert "max_turns" in OmpBackend.watched_limits
    reader = TraceReader()
    watch = LimitsWatch(Limits(max_turns=1), OmpBackend.watched_limits, reader)
    stop = None
    for line in (FIXTURES / version / "json.jsonl").read_bytes().splitlines():
        stop = reader.feed_line(line) or watch()
        if stop is not None:
            break
    assert stop == Stop.MAX_TURNS and sum(reader.tool_uses.values()) == 3 and reader.turns == 1
    result = reader.result(LAUNCH, "omp", exit_code=None, killed=Stop.MAX_TURNS)
    assert result.stop == Stop.MAX_TURNS and result.num_turns == 1


def test_an_edit_shows_the_files_its_input_names():
    """omp 19's edit modes but `replace` and `patch` give an edit one `input` text, which names
    its files in it: the monitor's preview shows them, as it shows the `path` of another call."""
    edits = [normalize_event(e) for e in events("19.2.1", "stop") if e["type"] == "tool_execution_start" and e["toolName"] == "edit"]
    assert [e["cmd"] for e in edits] == ["out.txt"]
    hashline = {"input": "[a.py#12AB]\nPUT 1.=1:\n+[x]\n[b/c.ts#00ff]\nDEL 3\n[a.py#12AB]\nPUT 2:\n+y"}
    patch = {"input": "*** Begin Patch\n*** Update File: src/x.py\n@@\n-a\n+b\n*** Add File: new.md\n+hi\n*** End Patch"}
    # omp 19.6's default: a find body may hold a row that looks like another mode's header
    sloppy = {
        "input": (
            "\n@@:begin\n@@:open src/a.py\n@@:find\n[x]\n\\@@:open no.py\n@@:rep\ny\n"
            '@@:open "b c.md"\n@@:find\n# Title\n@@:rep\n# New\n@@:open src/a.py\n@@:find\nz\n@@:after\nw\n'
            "@@:open all.md all\n@@:find\nq\n@@:rep\nr\n@@:end\n@@:open after.md\n"
        )
    }
    shown = {
        "hashline": hashline,
        "patch": patch,
        "sloppy": sloppy,
        "words": {"input": "In foo.py, rename bar to baz.\nThen stop."},
        "replace": {"path": "p.py", "old_string": "a", "new_string": "b"},
    }
    cmd = {name: normalize_event({"type": "tool_execution_start", "toolName": "edit", "args": args})["cmd"] for name, args in shown.items()}
    assert cmd == {
        "hashline": "a.py, b/c.ts",
        "patch": "src/x.py, new.md",
        "sloppy": "src/a.py, b c.md",
        "words": "In foo.py, rename bar to baz.",
        "replace": "p.py",
    }
