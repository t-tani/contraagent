"""Claude Code's event wire, read from recordings of a real Claude Code (`--output-format stream-json`).

`tests/fixtures/claude/<version>/json.jsonl` holds one launch (read a file, run `echo hi`,
reply "done"), slimmed by `fixtures/claude/record.py`; 2.1.347 holds the recorder's other
scenarios (`turns.jsonl`, `killed.jsonl`, `task.jsonl`). A newer Claude Code gets a new
directory recorded the same way; the tests run on every recording. A recording also checks
`READ_FIELDS`: each field it names is on every event of its kind there.
"""

import json
from pathlib import Path

import pytest

from contraagent._internal.backends.claude.wire import StreamReader
from contraagent.backends import Launch, LaunchResult, Stop, normalize_stream_line
from contraagent.config import Limits

FIXTURES = Path(__file__).parent / "fixtures" / "claude"
VERSIONS = sorted(p.parent.name for p in FIXTURES.glob("*/json.jsonl"))
LAUNCH = Launch(prompt="x", label="t", model="claude-haiku-5-5")


def events(version: str) -> list[dict]:
    return [json.loads(line) for line in (FIXTURES / version / "json.jsonl").read_text().splitlines() if line.strip()]


def read(evs: list[dict]) -> LaunchResult:
    reader = StreamReader(Limits())
    reader.read("".join(json.dumps(e) + "\n" for e in evs).encode())
    return reader.result(LAUNCH, "claude", exit_code=0, killed=None)


def changed(evs: list[dict], typ: str, change) -> list[dict]:
    """`evs` with `change(event)` applied to a copy of each event of type `typ`."""
    out = []
    for e in evs:
        e = json.loads(json.dumps(e))
        if e["type"] == typ:
            change(e)
        out.append(e)
    return out


@pytest.mark.parametrize("version", VERSIONS)
def test_a_recorded_launch_reads_whole_and_counts_each_call_once(version):
    result = read(events(version))
    assert result.stop == Stop.COMPLETED and result.ok and not result.hollow and result.result_text == "done"
    assert result.tool_uses == {"Read": 1, "Bash": 1}
    # Claude Code sends one event per content block, each with its message's usage: two messages, two calls.
    assert len(result.usage.calls) == 2 and result.usage.output_total > 0 and result.cost_usd and result.cost_usd > 0
    assert result.session_id and result.cli_version == version and result.init_model == LAUNCH.model
    assert result.quota and result.context_window
    assert result.unread_events == {}, "Claude Code sends events this reader does not read"


@pytest.mark.parametrize("version", VERSIONS)
def test_the_monitor_shows_each_tool_call_of_a_recording(version):
    shown = [e for line in (FIXTURES / version / "json.jsonl").read_text().splitlines() for e in normalize_stream_line("claude", line)]
    starts = [e for e in shown if e["type"] == "tool_execution_start"]
    assert [e["tool"] for e in starts] == ["Read", "Bash"] and starts[1]["cmd"] == "echo hi"
    ends = [e for e in shown if e["type"] == "tool_execution_end"]
    assert len(ends) == 2 and ends[1]["out"] == "hi"


@pytest.mark.parametrize("version", VERSIONS)
def test_a_field_the_reader_reads_that_is_gone_is_an_unread_event(version):
    result = read(changed(events(version), "result", lambda e: e.pop("total_cost_usd")))
    assert result.unread_events == {"result.total_cost_usd": 1}
    assert result.stop == Stop.COMPLETED and result.cost_usd is None


@pytest.mark.parametrize("version", VERSIONS)
def test_a_field_of_another_type_is_an_unread_event(version):
    def nested(e):
        if e["subtype"] == "init":
            e["claude_code_version"] = {"semver": e["claude_code_version"]}

    result = read(changed(events(version), "system", nested))
    assert result.unread_events == {"system/init.claude_code_version": 1}


@pytest.mark.parametrize("version", VERSIONS)
def test_an_event_whose_reading_fails_is_skipped_and_counted(version):
    def odd(e):
        e["message"]["usage"]["input_tokens"] = {"total": 2}

    result = read(changed(events(version), "assistant", odd))
    # Three events; the reading fails on the first of each message, whose usage it reads.
    assert result.unread_events == {"assistant.message.usage.input_tokens": 3, "assistant: TypeError": 2}
    # The tool calls of those events were read before their tokens; the result's own facts stand.
    assert result.stop == Stop.COMPLETED and result.tool_uses == {"Read": 1, "Bash": 1} and result.cost_usd


@pytest.mark.parametrize("version", VERSIONS)
def test_a_turn_is_one_response_whatever_its_tool_calls_and_a_subagent_s_are_none(version):
    """The recording's first response asks for two tools, each block its own event."""
    evs = events(version)
    assert read(evs).num_turns == 2
    usage = {"input_tokens": 1, "output_tokens": 1}
    sub = {"type": "assistant", "parent_tool_use_id": "toolu_1", "message": {"id": "sub", "content": [], "usage": usage}}
    assert read([*evs[:-1], sub, evs[-1]]).num_turns == 2


def test_a_boolean_is_not_an_integer():
    usage = {"input_tokens": True, "output_tokens": 1}
    result = read([{"type": "assistant", "message": {"id": "m", "content": [], "usage": usage}}])
    assert result.unread_events == {"assistant.message.usage.input_tokens": 1}


def result_event(evs: list[dict]) -> dict:
    return next(e for e in evs if e["type"] == "result")


@pytest.mark.parametrize("version", VERSIONS)
def test_a_launch_costs_what_its_result_reports_its_subagents_included(version):
    """Claude Code's `total_cost_usd` holds a subagent's cost too
    (https://code.claude.com/docs/en/agent-sdk/cost-tracking): a subagent's response, should
    the stream show one (synthetic: 2.1.347 shows none), adds its tokens and nothing to the cost."""
    evs = events(version)
    assert read(evs).cost_usd == result_event(evs)["total_cost_usd"] > 0
    usage = {"input_tokens": 100, "output_tokens": 10}
    sub = {"type": "assistant", "parent_tool_use_id": "toolu_1", "message": {"id": "sub", "content": [], "usage": usage}}
    result = read([*evs[:-1], sub, evs[-1]])
    assert result.cost_usd == result_event(evs)["total_cost_usd"] and len(result.usage.calls) == 3


def scenario(name: str) -> list[dict]:
    """A scenario of the recorder other than `json` (Claude Code 2.1.347)."""
    return [json.loads(line) for line in (FIXTURES / "2.1.347" / f"{name}.jsonl").read_text().splitlines() if line.strip()]


def test_a_recorded_launch_stopped_by_its_max_turns_costs_what_its_result_reports():
    """Claude Code 2.1.347 ends a launch past `--max-turns` with an `error_max_turns` result
    (not `error_during_execution`), which reports what it spent."""
    evs = scenario("turns")
    res = result_event(evs)
    assert res["subtype"] == "error_max_turns" and res["total_cost_usd"] > 0
    result = read(evs)
    assert result.stop is Stop.MAX_TURNS and result.cost_usd == res["total_cost_usd"] and len(result.usage.calls) == 1


def test_a_recorded_launch_stopped_before_its_result_has_an_unknown_cost():
    """Claude Code 2.1.347, sent SIGTERM (as contraagent stops a launch) once its first
    response arrived, ends with no `result`: its responses show, and its cost is unknown."""
    evs = scenario("killed")
    assert not [e for e in evs if e["type"] == "result"] and [e for e in evs if e["type"] == "assistant"]
    reader = StreamReader(Limits())
    reader.read("".join(json.dumps(e) + "\n" for e in evs).encode())
    result = reader.result(LAUNCH, "claude", exit_code=-15, killed=Stop.TIMEOUT)
    assert result.stop is Stop.TIMEOUT and result.cost_usd is None and len(result.usage.calls) == 1
    assert result.usage.calls[0].context > 0


def test_a_recorded_subagent_s_cost_is_in_the_result_s_and_its_responses_do_not_show():
    """Claude Code 2.1.347's `task` recording: the stream shows the `Agent` call and the prompt
    it gave the subagent, none of the subagent's responses; the result's `total_cost_usd` and
    `modelUsage` hold the subagent's spend, its `usage` the launch's own responses'. The
    launch's cost is the result's; its calls are its own."""
    evs = scenario("task")
    res = result_event(evs)
    assert not [e for e in evs if e["type"] == "assistant" and e.get("parent_tool_use_id")]
    assert res["subagent_stats"]["completed"] == 1
    (model,) = res["modelUsage"].values()
    assert model["costBasis"] == "list" and model["costUSD"] == res["total_cost_usd"] > 0
    assert model["cacheCreationInputTokens"] > res["usage"]["cache_creation_input_tokens"]
    result = read(evs)
    assert result.ok and result.result_text == "done" and result.tool_uses == {"Agent": 1}
    assert result.cost_usd == res["total_cost_usd"] and len(result.usage.calls) == 2
    assert sum(c.cache_creation for c in result.usage.calls) == res["usage"]["cache_creation_input_tokens"]


@pytest.mark.parametrize("version", VERSIONS)
def test_a_launch_that_sent_no_result_has_an_unknown_cost(version):
    result = read([e for e in events(version) if e["type"] != "result"])
    assert result.cost_usd is None and len(result.usage.calls) == 2


def crashed(e: dict) -> None:
    """A crash's result: `error_during_execution`, every cost field 0
    (https://code.claude.com/docs/en/agent-sdk/cost-tracking, "Recover totals after a session crash")."""
    e.update(subtype="error_during_execution", is_error=True, total_cost_usd=0)
    for u in e["modelUsage"].values():
        u["costUSD"] = 0


@pytest.mark.parametrize("version", VERSIONS)
def test_a_result_that_reports_0_for_responses_that_used_tokens_has_an_unknown_cost(version):
    assert read(changed(events(version), "result", crashed)).cost_usd is None
    # A launch that used no tokens costs 0.
    idle = [e for e in changed(events(version), "result", crashed) if e["type"] != "assistant"]
    assert read(idle).cost_usd == 0


@pytest.mark.parametrize("version", VERSIONS)
def test_a_model_whose_price_claude_code_does_not_know_has_an_unknown_cost(version):
    """`modelUsage[<model>].costBasis` `unknown`: the price table does not know the model (Claude Code 2.1.246+)."""

    def unpriced(e):
        for u in e["modelUsage"].values():
            u["costBasis"] = "unknown"

    assert read(changed(events(version), "result", unpriced)).cost_usd is None


def test_a_model_whose_name_is_not_one_of_claude_s_is_refused_under_a_cap():
    """Claude Code says a model's `costBasis` only as the launch ends, so a route whose model its
    own price table may not know is refused before it launches: a model that is not Claude's,
    or one an alias points to here."""
    from contraagent.backends import ClaudeBackend
    from contraagent.config import Ambient

    plain = ClaudeBackend(base_env={})
    for model in ("", "sonnet", "opus[1m]", "opusplan", "claude-haiku-5-5", "us.anthropic.claude-sonnet-4-5-v1:0"):
        assert plain.zero_cost_problem(Ambient(), model) is None, model
    why = plain.zero_cost_problem(Ambient(), "glm-4.6")
    assert why is not None and "glm-4.6" in why and "costBasis unknown" in why
    pointed = ClaudeBackend(base_env={"ANTHROPIC_DEFAULT_SONNET_MODEL": "glm-4.6", "ANTHROPIC_MODEL": "kimi-k2"})
    assert pointed.zero_cost_problem(Ambient(), "sonnet") == why and pointed.zero_cost_problem(Ambient(), "opus") is None
    assert "kimi-k2" in (pointed.zero_cost_problem(Ambient(), "") or "")


@pytest.mark.parametrize("version", VERSIONS)
def test_a_cost_that_is_no_number_is_unknown(version):
    result = read(changed(events(version), "result", lambda e: e.update(total_cost_usd="0.0018")))
    assert result.cost_usd is None and result.unread_events == {"result.total_cost_usd": 1}
