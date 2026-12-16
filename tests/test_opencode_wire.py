"""opencode's event wire, read from recordings of a real opencode (`opencode run --format json`).

`tests/fixtures/opencode/<version>/json.jsonl` holds one launch, recorded with the same prompt
(read a file, run `echo hi`, reply "done") and slimmed by `fixtures/opencode/record.py`; `task.jsonl`
beside it, one launch that ran a subagent. A newer opencode gets a new directory recorded the same
way; the tests run on every recording. The error
events and the log line are copied from real launches that failed.
"""

import json
from pathlib import Path

import pytest

from contraagent._internal.backends.opencode import catalogue
from contraagent._internal.backends.opencode.wire import EventReader, normalize_event, refusal_in_log
from contraagent.backends import Launch, LimitsWatch, OpencodeBackend, Stop, normalize_stream_line
from contraagent.config import Limits

FIXTURES = Path(__file__).parent / "fixtures" / "opencode"
VERSIONS = sorted(p.parent.name for p in FIXTURES.glob("*/json.jsonl"))
LAUNCH = Launch(prompt="x", label="t", model="opencode/muse-spark-1.3-contributor-free")

#: `opencode run` on a free model whose system prompt was replaced (opencode 1.19.0).
FREE_TIER = {
    "type": "error",
    "sessionID": "ses_1",
    "error": {
        "name": "APIError",
        "data": {"message": "OpenCode's free tier can only be used from within OpenCode.", "statusCode": 403, "isRetryable": False},
    },
}
#: An unknown model name.
UNKNOWN = {
    "type": "error",
    "sessionID": "ses_1",
    "error": {"name": "UnknownError", "data": {"message": "Unexpected server error. Check server logs for details."}},
}
#: opencode's log, on stderr, of a 429 it then retries for as long as the provider asks.
QUOTA_LOG = (
    'timestamp=2026-10-14T14:47:52.409Z level=ERROR run=d94b0775 message="stream error" providerID=opencode-go '
    'modelID=glm-5.3-flash session.id=ses_1 small=false agent=build mode=primary error.error="AI_APICallError: Go usage limit exceeded"'
)


def events(version: str) -> list[dict]:
    return [json.loads(line) for line in (FIXTURES / version / "json.jsonl").read_text().splitlines() if line.strip()]


def read(evs: list[dict], exit_code: int = 0):
    raw = "".join(json.dumps(e) + "\n" for e in evs).encode()
    return EventReader(LAUNCH.model).read(raw).result(LAUNCH, "opencode", exit_code=exit_code, killed=None)


@pytest.mark.parametrize("version", VERSIONS)
def test_a_recorded_launch_reads_whole(version):
    result = read(events(version))
    assert result.stop == Stop.COMPLETED and result.ok
    assert result.result_text.strip(".").lower() == "done"  # the last message only, not what came before a tool call
    assert result.tool_uses == {"read": 1, "bash": 1}
    assert len(result.usage.calls) == 3 and sum(c.output for c in result.usage.calls) > 0
    assert result.session_id.startswith("ses_") and result.num_turns == 3
    assert result.unread_events == {}, "opencode sends events this reader does not know"
    assert json.loads(result.raw_result["tool_args"]["bash"][0])["command"] == "echo hi"


@pytest.mark.parametrize("version", VERSIONS)
def test_the_monitor_shows_each_tool_call_with_its_result(version):
    shown = [ev for line in (FIXTURES / version / "json.jsonl").read_text().splitlines() for ev in normalize_stream_line("opencode", line)]
    starts = [e for e in shown if e["type"] == "tool_execution_start"]
    ends = {e["call"]: e for e in shown if e["type"] == "tool_execution_end"}
    assert [s["tool"] for s in starts] == ["read", "bash"]
    assert starts[0]["cmd"] == "/work/note.txt" and starts[1]["cmd"] == "echo hi"
    assert all(ends[s["call"]]["out"] and not ends[s["call"]]["err"] for s in starts)  # each card gets its result
    assert any(e["type"] == "message_update" and "done" in e["delta"].lower() for e in shown)


def test_an_apply_patch_shows_the_files_its_patch_names():
    """opencode gives some models (GPT's) `apply_patch` in place of `write` and `edit`: its one
    argument is the patch, and the monitor's preview shows the files the patch names."""
    patch = "*** Begin Patch\n*** Update File: notes/a.md\n@@\n-x\n+y\n*** Add File: notes/b.md\n+hi\n*** Delete File: c.md\n*** End Patch"
    state = {"status": "completed", "input": {"patchText": patch}, "output": "Success.", "title": "Success."}
    event = {"type": "tool_use", "sessionID": "s", "part": {"tool": "apply_patch", "callID": "c", "state": state}}
    start, end = normalize_event(event)
    assert (start["tool"], start["cmd"]) == ("apply_patch", "notes/a.md, notes/b.md, c.md")
    assert end["out"] == "Success." and not end["err"]
    state["input"] = {"patchText": "no patch at all\nsecond line"}
    assert normalize_event(event)[0]["cmd"] == "no patch at all"


def test_an_error_event_names_the_stop_and_its_cause():
    refused = read([FREE_TIER], exit_code=1)
    assert refused.stop == Stop.AUTH_FAILED and not refused.ok
    assert "free tier" in refused.stderr_tail
    assert read([UNKNOWN], exit_code=1).stop == Stop.API_ERROR
    quota = {**FREE_TIER, "error": {"name": "APIError", "data": {"message": "Too Many Requests", "statusCode": 429}}}
    limited = read([quota], exit_code=1)
    assert limited.stop == Stop.RATE_LIMITED and limited.quota_refusal is not None
    said = "error: OpenCode's free tier can only be used from within OpenCode."
    assert normalize_event(FREE_TIER) == {"type": "session_line", "text": said}


def test_nothing_read_is_a_failed_launch():
    assert read([], exit_code=1).stop == Stop.ERROR
    assert read([], exit_code=0).stop == Stop.LAUNCH_FAILED
    started = {"type": "step_start", "sessionID": "ses_1", "part": {"type": "step-start"}}
    assert read([started], exit_code=0).stop == Stop.NO_OUTPUT


def test_an_unknown_event_is_counted():
    reader = EventReader()
    reader.feed({"type": "compaction", "sessionID": "s"})
    assert reader.unread == {"compaction": 1}


def test_a_quota_refusal_is_read_from_the_log():
    assert refusal_in_log(QUOTA_LOG) == "AI_APICallError: Go usage limit exceeded"
    assert refusal_in_log(QUOTA_LOG.replace("Go usage limit exceeded", "Overloaded")) is None
    assert refusal_in_log('level=ERROR message=process error="rate limit"') is None  # not an API call's error


@pytest.mark.parametrize("version", VERSIONS)
def test_a_recorded_launch_reports_its_peak_context(version):
    """The largest `step_finish`'s whole input: fresh input, cache read and cache write."""
    result = read(events(version))
    tokens = [e["part"]["tokens"] for e in events(version) if e.get("type") == "step_finish"]
    want = max(t["input"] + t["cache"]["read"] + t["cache"]["write"] for t in tokens)
    assert result.peak_context == want >= result.usage.resident > 0


def test_a_launch_on_a_model_the_catalogue_prices_at_0_has_an_unknown_cost():
    """The recording of 1.19.0 ran GPT-5.6 Luna through opencode's own OpenAI login (a ChatGPT
    plan), and opencode's catalogue there prices that model at 0 (`models-verbose.txt`): each
    call reports a cost of 0, whatever it used. That is no cost of 0 but an unknown one, and no
    cost cap could count it (`OpencodeBackend.zero_cost_problem`)."""
    evs = events("1.19.0")
    assert all(e["part"]["cost"] == 0 for e in evs if e["type"] == "step_finish")
    result = read(evs)
    assert result.cost_usd is None and all(c.input + c.output > 0 for c in result.usage.calls) and len(result.usage.calls) == 3
    assert "openai/gpt-5.6-luna" in catalogue.parse((FIXTURES / "1.19.0" / "models-verbose.txt").read_text()).unpriced


def priced(evs: list[dict], *costs: object) -> list[dict]:
    """`evs` with each `step_finish` reporting the next of `costs`."""
    left = iter(costs)
    return [{**e, "part": {**e["part"], "cost": next(left)}} if e["type"] == "step_finish" else e for e in evs]


@pytest.mark.parametrize("version", VERSIONS)
def test_a_launch_whose_calls_report_their_costs_costs_their_sum(version):
    result = read(priced(events(version), 0.001, 0.002, 0.0005))
    assert result.cost_usd == 0.0035 and result.num_turns == 3


@pytest.mark.parametrize("version", VERSIONS)
def test_a_call_that_used_no_tokens_and_reports_0_costs_0(version):
    evs = priced(events(version), 0.001, 0, 0.002)
    idle = {"total": 0, "input": 0, "output": 0, "reasoning": 0, "cache": {"write": 0, "read": 0}}
    second = [i for i, e in enumerate(evs) if e["type"] == "step_finish"][1]
    evs[second] = {**evs[second], "part": {**evs[second]["part"], "tokens": idle}}
    assert read(evs).cost_usd == 0.003


@pytest.mark.parametrize(("cost", "unread"), [(0, {}), ("0.002", {"step_finish.part.cost": 1}), (None, {"step_finish.part.cost": 1})])
def test_a_call_that_used_tokens_and_reports_no_cost_or_0_makes_the_launch_s_cost_unknown(cost, unread):
    result = read(priced(events("1.19.0"), 0.001, cost, 0.002))
    assert result.cost_usd is None and result.unread_events == unread and result.ok


def subagent(child: str, *, background: bool = False) -> dict:
    """A `task` tool call that ran a subagent in session `child` (opencode 1.19.0,
    `src/tool/task.ts`: the state's `metadata`)."""
    metadata = {"parentSessionId": "ses_1", "sessionId": child, "model": {"modelID": "m", "providerID": "p"}}
    metadata |= {"background": True, "jobId": child} if background else {}
    state = {"status": "completed", "input": {"description": "look", "prompt": "Look."}, "output": "done", "metadata": metadata}
    return {"type": "tool_use", "sessionID": "ses_1", "part": {"type": "tool", "tool": "task", "callID": "c", "state": state}}


def step_finish(session: str, cost: float, reason: str = "stop") -> dict:
    tokens = {"total": 110, "input": 100, "output": 10, "reasoning": 0, "cache": {"write": 0, "read": 0}}
    return {"type": "step_finish", "sessionID": session, "part": {"reason": reason, "tokens": tokens, "cost": cost}}


def test_a_recorded_subagent_s_calls_do_not_show_and_make_the_launch_s_cost_unknown():
    """The recording of 1.19.0's `task` scenario ran one subagent in a session of its own, and
    `opencode run` printed no event of that session: the stream shows the launch's own two
    calls only. Even when those report a price, the launch's cost is unknown."""
    evs = [json.loads(line) for line in (FIXTURES / "1.19.0" / "task.jsonl").read_text().splitlines()]
    (call,) = [e for e in evs if e["type"] == "tool_use"]
    child = call["part"]["state"]["metadata"]["sessionId"]
    assert child != call["sessionID"] and {e["sessionID"] for e in evs} == {call["sessionID"]}
    for result in (read(evs), read(priced(evs, 0.001, 0.002))):
        assert result.cost_usd is None and result.ok and result.result_text.strip(".").lower() == "done"
        assert result.tool_uses == {"task": 1} and len(result.usage.calls) == 2 and result.num_turns == 2
        assert all(c.input + c.output > 0 for c in result.usage.calls)


def test_a_cost_cap_ends_a_launch_at_the_end_of_the_step_whose_subagent_did_not_show():
    # Its subagent's spend is not known from there on: nothing bounds what the launch spends.
    evs = [json.loads(line) for line in (FIXTURES / "1.19.0" / "task.jsonl").read_text().splitlines()]
    (call,) = [n for n, e in enumerate(evs) if e["type"] == "tool_use"]
    at = next(n for n, e in enumerate(evs) if n > call and e["type"] == "step_finish")

    def stops_at(limits: Limits) -> int | None:
        fold = EventReader(LAUNCH.model)
        watch = LimitsWatch(limits, OpencodeBackend.watched_limits, fold)
        return next((n for n, e in enumerate(evs) if fold.feed_line(json.dumps(e)) or watch()), None)

    assert stops_at(Limits(max_budget_usd=50.0)) == at and stops_at(Limits()) is None
    shown = [
        {"type": "step_start", "sessionID": "ses_1", "part": {}},
        {"type": "step_start", "sessionID": "ses_child", "part": {}},
        step_finish("ses_child", 0.004),
        subagent("ses_child"),
        step_finish("ses_1", 0.001, "tool-calls"),
    ]
    fold = EventReader(LAUNCH.model)
    watch = LimitsWatch(Limits(max_budget_usd=50.0), OpencodeBackend.watched_limits, fold)
    assert not any(fold.feed_line(json.dumps(e)) or watch() for e in shown)  # a subagent whose calls showed


def test_a_subagent_in_the_background_makes_the_launch_s_cost_unknown():
    """A `task` call that runs its subagent in the background (synthetic: no recording has one)."""
    evs = [{"type": "step_start", "sessionID": "ses_1", "part": {}}, subagent("ses_child", background=True)]
    result = read([*evs, step_finish("ses_1", 0.001, "tool-calls"), step_finish("ses_1", 0.002)])
    assert result.cost_usd is None and result.tool_uses == {"task": 1} and result.ok


def test_a_subagent_whose_calls_the_wire_shows_adds_them_and_no_turn():
    """Synthetic: `opencode run` 1.19.0 prints no event of another session, and the reader
    counts them should a later one print them."""
    evs = [
        {"type": "step_start", "sessionID": "ses_1", "part": {}},
        subagent("ses_child"),
        {"type": "step_start", "sessionID": "ses_child", "part": {}},
        {"type": "text", "sessionID": "ses_child", "part": {"messageID": "mc", "text": "the child's answer"}},
        step_finish("ses_child", 0.004),
        step_finish("ses_1", 0.001, "tool-calls"),
        {"type": "text", "sessionID": "ses_1", "part": {"messageID": "m", "text": "done"}},
        step_finish("ses_1", 0.002),
    ]
    result = read(evs)
    assert result.cost_usd == 0.007 and len(result.usage.calls) == 3 and result.num_turns == 2
    assert result.result_text == "done" and result.session_id == "ses_1"


def test_a_launch_that_reports_no_call_has_no_peak_context():
    assert read([{"type": "text", "sessionID": "ses_1", "part": {"messageID": "m", "text": "done"}}]).peak_context is None
