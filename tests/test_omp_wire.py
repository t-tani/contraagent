"""omp's event wire, read from recordings of a real omp: `--mode json` lines and RPC frames.

`tests/fixtures/omp/<version>/` holds one launch per wire, recorded with the same prompt
(read a file, run `echo hi`, one `web_search`, reply "done") and slimmed (long strings cut,
paths replaced) by `fixtures/omp/record.py`, and `stop.jsonl`, a launch whose plugin's stop
hook objected once and whose task denied a command. A newer omp gets a new directory recorded the
same way; the tests run on every recording. `task.jsonl` and `background.jsonl` (omp 19.6.0)
are launches that ran one subagent, in the `task` call and in the background.
"""

import json
from collections import Counter
from pathlib import Path

import pytest

from contraagent._internal.backends.omp.rpc import RpcReader
from contraagent._internal.backends.omp.wire import TraceReader, normalize_event
from contraagent.backends import Launch, LimitsWatch, OmpBackend, Stop
from contraagent.config import Limits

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


def read_events(evs: list[dict]):
    return TraceReader().read("".join(json.dumps(e) + "\n" for e in evs).encode()).result(LAUNCH, "omp", exit_code=0, killed=None)


def is_call(e: dict) -> bool:
    return e.get("type") == "message_end" and e["message"].get("role") == "assistant"


def call_costs(evs: list[dict]) -> list[float]:
    return [e["message"]["usage"]["cost"]["total"] for e in evs if is_call(e)]


def with_usage(evs: list[dict], index: int, **fields) -> list[dict]:
    """`evs` with the `index`th assistant call's usage updated by `fields` (`cost`: its total)."""
    out, calls = [], 0
    for e in evs:
        e = json.loads(json.dumps(e))
        if is_call(e):
            if calls == index:
                usage = e["message"]["usage"]
                if "cost" in fields:
                    usage["cost"]["total"] = fields.pop("cost")
                usage.update(fields)
            calls += 1
        out.append(e)
    return out


@pytest.mark.parametrize("version", VERSIONS)
def test_a_launch_costs_the_sum_of_its_calls(version):
    evs = events(version, "json")
    assert via_json(version).cost_usd == round(sum(call_costs(evs)), 6)


NO_TOKENS = {"input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0, "totalTokens": 0}


@pytest.mark.parametrize("version", VERSIONS)
@pytest.mark.parametrize(
    "fields",
    [
        {"tokensMissing": True},  # the provider gave no token counts: omp's cost is not known
        {"cost": 0},  # 0 for a call that used tokens: a model omp's catalogue has no price for
        {"cost": "0.002"},
    ],
    ids=["tokens-missing", "zero", "not-a-number"],
)
def test_a_call_whose_cost_is_not_known_makes_the_launch_s_cost_unknown(version, fields):
    result = read_events(with_usage(events(version, "json"), 0, **fields))
    assert result.cost_usd is None and result.ok and len(result.usage.calls) == 2


@pytest.mark.parametrize("version", VERSIONS)
def test_a_call_that_used_no_tokens_and_reports_0_costs_0(version):
    evs = events(version, "json")
    assert read_events(with_usage(evs, 0, cost=0, **NO_TOKENS)).cost_usd == round(call_costs(evs)[1], 6)


def usage(cost: float, **fields) -> dict:
    """An omp `Usage` (omp 19.6.0, `packages/catalog/src/types.ts`)."""
    return {"input": 900, "output": 90, "cacheRead": 0, "cacheWrite": 0, "totalTokens": 990, "cost": {"total": cost}, **fields}


def task_end(details: dict | None) -> dict:
    """The end of a `task` call (synthetic: omp 19.6.0, `src/task/task-details.ts`), for the
    results no recording has."""
    result: dict = {"content": [{"type": "text", "text": "Spawned."}]}
    if details is not None:
        result["details"] = details
    return {"type": "tool_execution_end", "toolCallId": "t1", "toolName": "task", "result": result, "isError": False}


def with_task(version: str, details: dict | None):
    evs = events(version, "json")
    return read_events([*evs[:-1], task_end(details), evs[-1]]), sum(call_costs(evs))


def task_details(evs: list[dict]) -> dict:
    (end,) = [e for e in evs if e["type"] == "tool_execution_end" and e["toolName"] == "task"]
    return end["result"]["details"]


def test_a_recorded_subagent_s_cost_is_in_its_task_call_s_result():
    """omp 19.6.0 ran the `task` recording's subagent in the call (a project agent that blocks):
    the call's result gives what it used, summed over the call's spawns (`details.usage`) and
    for each (`details.results[].usage`). The launch costs its own calls and that; its calls
    are its own, as the result gives the subagent's tokens summed, not by call."""
    evs = events("19.6.0", "task")
    details = task_details(evs)
    (spawn,) = details["results"]
    assert "async" not in details and spawn["usage"] == details["usage"] and details["usage"]["cost"]["total"] > 0
    result = read_events(evs)
    assert result.cost_usd == round(sum(call_costs(evs)) + details["usage"]["cost"]["total"], 6)
    assert result.ok and result.tool_uses == {"task": 1} and len(result.usage.calls) == len(call_costs(evs)) == 2


def stops_at(evs: list[dict], fold, limits: Limits, watched: frozenset[str]) -> int | None:
    """The place of the event after which a `LimitsWatch` of `limits` ends the launch, or None."""
    watch = LimitsWatch(limits, watched, fold)
    for n, e in enumerate(evs):
        if fold.feed_line(json.dumps(e)) or watch():
            return n
    return None


def test_a_cost_cap_ends_a_launch_the_moment_a_subagent_runs_on_in_the_background():
    # Past that point nothing bounds what the launch spends: a blocking subagent's cost comes with its call's end.
    evs = events("19.6.0", "background")
    (at,) = [n for n, e in enumerate(evs) if e["type"] == "tool_execution_end" and e["toolName"] == "task"]
    assert stops_at(evs, TraceReader(), Limits(max_budget_usd=50.0), OmpBackend.watched_limits) == at
    assert stops_at(evs, TraceReader(), Limits(), OmpBackend.watched_limits) is None
    blocking = events("19.6.0", "task")
    assert stops_at(blocking, TraceReader(), Limits(max_budget_usd=50.0), OmpBackend.watched_limits) is None


def test_a_recorded_subagent_in_the_background_makes_the_launch_s_cost_unknown():
    """omp 19.6.0's `-p` ran the `background` recording's subagent in the background: the `task`
    call's result says so (`details.async`) and gives no usage, and the agent then waited for it
    with the `wait` tool, whose result gives none either. The launch's own calls report their
    costs, and its cost is unknown."""
    evs = events("19.6.0", "background")
    details = task_details(evs)
    assert details["async"]["state"] == "running" and "usage" not in details and details["results"] == []
    (wait,) = [e for e in evs if e["type"] == "tool_execution_end" and e["toolName"] == "wait"]
    assert [job["status"] for job in wait["result"]["details"]["jobs"]] == ["completed"] and "usage" not in json.dumps(wait)
    assert all(cost > 0 for cost in call_costs(evs))
    result = read_events(evs)
    assert result.cost_usd is None and result.ok and result.tool_uses == {"task": 1, "wait": 1}
    assert len(result.usage.calls) == len(call_costs(evs)) == 3


@pytest.mark.parametrize("version", VERSIONS)
def test_a_task_call_s_result_with_no_sum_costs_the_sum_of_its_spawns(version):
    spawns = [{"id": "a", "usage": usage(0.01)}, {"id": "b", "usage": usage(0.02)}]
    result, own = with_task(version, {"results": spawns, "totalDurationMs": 1})
    assert result.cost_usd == round(own + 0.03, 6) and len(result.usage.calls) == 2


@pytest.mark.parametrize("version", VERSIONS)
@pytest.mark.parametrize(
    "details",
    [
        {"results": [], "totalDurationMs": 1},
        {"results": [{"id": "a"}], "totalDurationMs": 1},
        {"results": [{"id": "a", "usage": usage(0.01, tokensMissing=True)}], "totalDurationMs": 1},
        {"results": [], "totalDurationMs": 1, "usage": usage(0)},
        None,
    ],
    ids=["no-spawn", "no-usage", "tokens-missing", "zero", "no-details"],
)
def test_a_subagent_whose_cost_its_task_call_does_not_give_makes_the_launch_s_cost_unknown(version, details):
    result, _ = with_task(version, details)
    assert result.cost_usd is None and result.ok


@pytest.mark.parametrize("version", VERSIONS)
def test_max_budget_usd_ends_a_launch_on_the_costs_it_knows_and_at_a_call_whose_cost_it_does_not(version):
    """omp has no cost cap: contraagent sums the costs reported so far, and ends the launch at
    the first call whose cost is not known, past which nothing bounds what it spends."""
    assert "max_budget_usd" in OmpBackend.watched_limits
    known = events(version, "json")
    calls = [i for i, e in enumerate(known) if is_call(e)]
    budget = sum(call_costs(known)[:2]) - call_costs(known)[1] / 2

    def stops(evs: list[dict]) -> list[Stop | None]:
        reader = TraceReader()
        watch = LimitsWatch(Limits(max_budget_usd=budget), OmpBackend.watched_limits, reader)
        return [reader.feed_line(json.dumps(e)) or watch() for e in evs]

    assert stops(known)[calls[0]] is None and stops(known)[calls[1]] == Stop.BUDGET
    assert stops(with_usage(known, 0, tokensMissing=True))[calls[0]] == Stop.BUDGET
