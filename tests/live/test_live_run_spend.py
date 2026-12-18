"""The run spend cap (`Pipeline(max_run_spend_usd=)`) against real coding agents.

A cap of money counts what a credential is charged. A metered credential (an API key, a
gateway, `ambient` when the coding agent finds a key) is charged for each call, and a launch on
one costs what its coding agent reports. A flat-rate login (a subscription, `ambient` when the
coding agent finds a login) is charged nothing for a call: a launch on one costs 0, whatever the
agent reports, and no cap of money refuses or stops it (`Backend.metered`).

On a flat-rate login, each coding agent runs a note task (`a`, which reads its call file and
writes its output) under a run spend cap of half a cent, smaller than what Claude Code, omp and
pi report at list prices for it: it runs to the end, at a cost of 0, under no cost cap, and what
the agent reported is its list-price estimate, apart from the cost. Every kind is accepted
there, one with no cost cap too. This host's routes (`ROUTES`) are logins.

On a metered route that reports what a launch cost, one run of three tasks, one after another,
under the run spend cap: a note task, a count task (`b`, which runs COMMANDS shell commands one
at a time, so that it costs more than the cap leaves it) and a note task again (`c`). The kinds'
own caps are larger than the run's, so each round reserves all that the run has left. The note
task finishes under it; the count task is stopped once it spent what was left (`budget`), and
the run has spent its cap; the queue then defers the last note task (`run_spend`) instead of
starting it. Each launch round reserves before it launches and is charged after it, in
`spend.jsonl`; each runs under its reservation as its cost cap, which the session's first prompt
names (all agents) and which reaches Claude Code as `--max-budget-usd` (on omp, opencode and pi
contraagent holds the cap itself, so no flag shows it). What the run spent is the sum of the
charges, and each charge is what the coding agent reported. A resume with a larger cap runs the
deferred task, on one coding agent: the first of claude, omp, pi and opencode that is selected
and runs on a metered route here. On this host that is opencode on a model of OpenCode Zen,
whose key opencode stores (`CONTRAAGENT_LIVE_OPENCODE_MODEL=opencode/claude-haiku-5-5`).

Which task the cap stops depends on what the coding agent spends: if the first note task costs
more than the whole cap, it is stopped, and both later tasks are deferred. The tests assert
what holds either way: the tasks that ran form a prefix of the three, the last of them names
the cap when it did not finish, and every later one is deferred.

On a metered credential, Codex and agy, which report no cost, are refused under a run spend cap
before anything launches (an `api_key` of an unset variable: nothing is read or spent), and so
is a route that reports a cost of 0 for every call, such as opencode on a free model of OpenCode
Zen (`CONTRAAGENT_LIVE_OPENCODE_MODEL=opencode/deepseek-v4.1-flash-free`).

    CONTRAAGENT_LIVE=1 uv run pytest -m live -n0 -s tests/live/test_live_run_spend.py
    CONTRAAGENT_LIVE=1 CONTRAAGENT_LIVE_AGENTS=opencode CONTRAAGENT_LIVE_OPENCODE_MODEL=opencode/claude-haiku-5-5 \
        uv run pytest -m live -n0 -s tests/live/test_live_run_spend.py

The routes are those of `test_live_notices.py`.
"""

import functools
import json
import os
import shutil
from collections import defaultdict
from pathlib import Path
from typing import Any

import pytest

pytestmark = [
    pytest.mark.live,
    pytest.mark.skipif(
        os.environ.get("CONTRAAGENT_LIVE") != "1", reason="live test: also set CONTRAAGENT_LIVE=1 (it calls real coding agents)"
    ),
]

from pydantic import BaseModel  # noqa: E402

from contraagent import Pipeline, RoutingError, TaskDeferred, TaskFailed, agent_task  # noqa: E402
from contraagent._internal.contracts.calls import cost_words  # noqa: E402
from contraagent._internal.plugins import hooks  # noqa: E402
from contraagent._internal.runs import layout  # noqa: E402
from contraagent.backends import create_backend  # noqa: E402
from contraagent.config import PipelineConfig  # noqa: E402
from contraagent.monitor import Monitor  # noqa: E402
from contraagent.plugins import Plugin, new_plugin  # noqa: E402

ROUTES: dict[str, dict[str, Any]] = {
    "claude": {"agent": "claude", "model": "claude-haiku-5-5", "effort": "low"},
    "omp": {"agent": "omp", "model": "anthropic/claude-haiku-5-5", "effort": "low"},
    "pi": {"agent": "pi", "model": "openai/gpt-5.6-luna", "effort": "low", "credential": "chatgpt"},
    "opencode": {"agent": "opencode", "model": os.environ.get("CONTRAAGENT_LIVE_OPENCODE_MODEL", "openai/gpt-5.6-luna")},
    "codex": {"agent": "codex", "model": "gpt-5.6-luna", "effort": "low"},
    "agy": {"agent": "agy", "model": os.environ.get("CONTRAAGENT_LIVE_AGY_MODEL", "gemini-4-neon-low")},
}
AGENTS = [a for a in os.environ.get("CONTRAAGENT_LIVE_AGENTS", ",".join(ROUTES)).split(",") if a in ROUTES]
#: The coding agents that report what a launch cost, and those that report none. Of the first,
#: a metered route that reports a cost of 0 for every call (`zero_cost`) is refused under a spend cap.
PRICED = ("claude", "omp", "pi", "opencode")
UNPRICED = ("codex", "agy")
#: The coding agents that report a list price on a login: its list-price estimate (opencode too,
#: on a model its catalogue prices for the login).
ESTIMATED = ("claude", "omp", "pi")
#: A metered credential of each coding agent that reports no cost: a key of a variable that is
#: not set, refused before anything reads it.
KEYS = {"codex": "openai_key", "agy": "gemini_key"}

CONFIG = """
[credentials.chatgpt]
type = "subscription"
provider = "openai"

[credentials.openai_key]
type = "api_key"
provider = "openai"
key = "env:CONTRAAGENT_LIVE_NO_KEY"

[credentials.gemini_key]
type = "api_key"
provider = "google"
key = "env:CONTRAAGENT_LIVE_NO_KEY"
"""

#: The run spend cap, in USD: more than a note task costs, less than a note and a count task.
CAP = 0.005
#: The cost cap of a note task's launch (`max_budget_usd`) and the spend cap of a count task
#: (`max_spend_usd`): both above CAP, so under it each round reserves all the run has left.
NOTE_BUDGET = 0.02
COUNT_SPEND = 0.03
#: The run spend cap of the resume: room for the tasks the first invocation did not finish.
RESUME_CAP = 0.05
#: The shell commands a count task runs, one tool call each.
COMMANDS = 48
UNITS = ("a", "b", "c")

NOTE = """---
name: worker
description: Writes the word its call file asks for into the output file.
tools: Read, Write
---

1. Read the call file the prompt names.
2. Write the output file exactly as the call's `output` describes: `unit` is the call's unit,
   and `word` is `ready`.
3. Stop.
"""

COUNT = f"""---
name: worker
description: Runs {COMMANDS} shell commands one at a time, then writes how many it ran.
tools: Read, Write, Bash
---

1. Read the call file the prompt names.
2. Run the shell command `echo step-N` for each N from 1 to {COMMANDS}, in that order. Each
   command is its own tool call, one after another, never two at once, and none is left out.
3. Write the output file exactly as the call's `output` describes: `ran` is how many commands
   you ran.
4. Stop.
"""


class Note(BaseModel):
    unit: str
    word: str


class Ran(BaseModel):
    ran: int


LIVE_DIR = Path(os.environ.get("CONTRAAGENT_LIVE_DIR") or Path(__file__).resolve().parents[2] / "live-demo") / "run_spend"


def only(agent: str) -> None:
    if agent not in AGENTS:
        pytest.skip(f"{agent} is not in CONTRAAGENT_LIVE_AGENTS")


def credential(ws: Path, agent: str):
    route = ROUTES[agent]
    return PipelineConfig.load(ws / "pipeline.toml").credentials()[route.get("credential", "ambient")]


@functools.cache
def metered(ws: Path, agent: str) -> bool:
    """Whether `agent`'s route is charged for each call on this host (`Backend.metered`)."""
    return create_backend(agent).metered(credential(ws, agent), ROUTES[agent]["model"])


@functools.cache
def zero_cost(ws: Path, agent: str) -> str | None:
    """Why `agent`'s metered route reports a cost of 0 for every call on this host, as its backend
    says (`Backend.zero_cost_problem`: opencode's catalogue for the route's credential); None when
    the route reports what each call cost, or is a flat-rate login."""
    return create_backend(agent).zero_cost_problem(credential(ws, agent), ROUTES[agent]["model"]) if metered(ws, agent) else None


def spends(ws: Path, agent: str) -> None:
    """Skip unless `agent` is selected and its route is metered and reports what each call cost."""
    only(agent)
    if not metered(ws, agent):
        pytest.skip(f"{agent} runs {ROUTES[agent]['model']} on a flat-rate login here: its launches cost 0")
    if zero_cost(ws, agent):
        pytest.skip(f"{agent} reports a cost of 0 for every call of {ROUTES[agent]['model']} here: a run spend cap refuses it")


@pytest.fixture(scope="module")
def ws() -> Path:
    if LIVE_DIR.exists():
        shutil.rmtree(LIVE_DIR)
    LIVE_DIR.mkdir(parents=True)
    (LIVE_DIR / ".gitignore").write_text("*\n!.gitignore\n")
    for name, role in (("note", NOTE), ("count", COUNT)):
        plugin = LIVE_DIR / "plugins" / name
        new_plugin(plugin)
        (plugin / "agents" / "worker.md").write_text(role)  # the role new_plugin made
        hooks.write(Plugin.load(plugin))
    (LIVE_DIR / "pipeline.toml").write_text(CONFIG)
    return LIVE_DIR


def kinds(ws: Path, agent: str, **over: str):
    """The note and the count kind on `agent`'s route, with `over` over it."""
    route = {**ROUTES[agent], **over}
    note = agent_task(
        f"note_{agent}", plugin=ws / "plugins" / "note", output=Note,
        table={"max_turns": 8, "timeout_s": 300, "max_budget_usd": NOTE_BUDGET, "retries": 0, **route},
    )  # fmt: skip
    count = agent_task(
        f"count_{agent}", plugin=ws / "plugins" / "count", output=Ran,
        table={"max_turns": COMMANDS + 8, "timeout_s": 600, "max_spend_usd": COUNT_SPEND, "retries": 0, **route},
    )  # fmt: skip
    return note, count


async def three(note, count) -> dict[str, str]:
    """A note, a count and a note again, one after another: how each ended."""
    ends: dict[str, str] = {}
    for unit, task in zip(UNITS, (note, count, note), strict=True):
        try:
            await task(unit)
            ends[unit] = "completed"
        except TaskDeferred:
            ends[unit] = "deferred"
        except TaskFailed:
            ends[unit] = "failed"
    return ends


def lines(path: Path) -> list[dict]:
    return [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []


def keys(agent: str) -> dict[str, str]:
    """Each unit's task key."""
    return {"a": f"note_{agent}-a", "b": f"count_{agent}-b", "c": f"note_{agent}-c"}


def kept(run_dir: Path, agent: str) -> dict[str, Any]:
    """What the run's files hold now: its spend log, journal, deferrals, launches, and each
    task's launch markers (one per round, in order)."""
    return {
        "spend": lines(run_dir / layout.SPEND),
        "journal": lines(run_dir / layout.JOURNAL),
        "deferred": lines(run_dir / layout.DEFERRED),
        "launches": lines(run_dir / layout.LAUNCHES),
        "markers": {key: [e for e in lines(run_dir / layout.stream(key)) if e.get("type") == "launch"] for key in keys(agent).values()},
    }


@pytest.fixture(scope="module")
def runs(ws) -> dict[str, dict[str, Any]]:
    """Each coding agent's run, made the first time a test asks for it."""
    return {}


def spent_run(ws: Path, runs: dict[str, dict[str, Any]], agent: str) -> dict[str, Any]:
    """`agent`'s run of `three` under CAP: its report and its files as the run left them."""
    if agent not in runs:
        note, count = kinds(ws, agent)
        pipeline = Pipeline(_with_run(ws / "pipeline.toml", max_run_spend_usd=CAP), runs_dir=ws / "runs", cwd=ws, progress=print)
        report = pipeline.run(three, note, count, run_id=f"spend-{agent}")
        files = kept(report.run_dir, agent)
        print(f"\n  {agent}: ends={report.value} summary run_spent_usd={report.summary.get('run_spent_usd')}")
        for row in files["spend"]:
            print(f"    spend {row}")
        for row in files["journal"]:
            print(f"    journal {row['key']}: {row['stop']} cost={row.get('cost_usd')} rounds={row.get('rounds')} reason={row['reason']!r}")
        runs[agent] = {"report": report, **files}
    return runs[agent]


def needs(agent: str):
    """What a round of a task may spend before the run's cap (`Spend.need`): a note's launch cost
    cap, or what a count task may still spend of its spend cap."""
    k = keys(agent)

    def need(key: str, task_spent: float) -> float:
        return NOTE_BUDGET if key in (k["a"], k["c"]) else COUNT_SPEND - task_spent

    return need


def rounds(spend: list[dict], cap: float, spent: float, need) -> dict[str, list[float]]:
    """Check the spend log of tasks that ran one after another: each round's reservation, then
    its charge; a reservation of what the round may spend when it fits in what the run has left,
    else all that is left. Each task's reservations, in order."""
    assert len(spend) % 2 == 0, spend
    task_spent: dict[str, float] = defaultdict(float)
    reserved: dict[str, list[float]] = defaultdict(list)
    for before, after in zip(spend[::2], spend[1::2], strict=True):
        # A charge also says how its round was billed (`billing`, `billing_from`).
        assert set(before) == {"key", "reserved", "at"} and set(after) == {"key", "charged", "billing", "billing_from", "at"}, (
            before,
            after,
        )
        assert before["key"] == after["key"]
        key = before["key"]
        assert before["reserved"] == pytest.approx(min(need(key, task_spent[key]), cap - spent)), (before, spent)
        reserved[key].append(before["reserved"])
        spent += after["charged"]
        task_spent[key] += after["charged"]
    return reserved


def budget_flag(argv: list[str]) -> float:
    return float(argv[argv.index("--max-budget-usd") + 1])


@pytest.mark.parametrize("agent", PRICED)
def test_each_round_reserves_before_it_launches_runs_under_its_reservation_and_is_charged_its_cost(ws, runs, agent):
    spends(ws, agent)
    run = spent_run(ws, runs, agent)
    report, spend = run["report"], run["spend"]
    assert spend, "no round reserved"
    reserved = rounds(spend, CAP, 0.0, needs(agent))
    assert spend[0]["reserved"] == pytest.approx(CAP)  # the first round: all of the cap
    for key, amounts in reserved.items():
        markers = run["markers"][key]
        assert len(markers) == len(amounts), (key, len(markers), amounts)
        # The session's first prompt names its cost cap: what its first round reserved.
        assert cost_words(amounts[0]) in markers[0]["prompt"], markers[0]["prompt"][-300:]
        assert not any("may spend at most" in m["prompt"] for m in markers[1:])
        if agent == "claude":  # each round's reservation reaches Claude Code as its own cap
            assert [budget_flag(m["argv"]) for m in markers] == pytest.approx(amounts)
    # Each charge is what the coding agent reported for the round; the run spent their sum.
    charged: dict[str, float] = defaultdict(float)
    for row in spend[1::2]:
        charged[row["key"]] += row["charged"]
    journal = {row["key"]: row for row in run["journal"]}
    assert set(journal) == set(charged)
    for key, cost in charged.items():
        assert journal[key]["cost_usd"] == pytest.approx(cost, abs=1e-6), key
    by_round = [c for launch in run["launches"] for c in launch["round_costs"]]
    assert by_round == pytest.approx([row["charged"] for row in spend[1::2]], abs=1e-6)
    # Each charge says how its round was billed, as the launch's row does: metered here.
    assert {(row.get("billing"), row.get("billing_from")) for row in spend[1::2]} <= {("metered", "declared"), ("metered", "agent")}
    total = sum(charged.values())
    assert report.summary["run_spent_usd"] == pytest.approx(total, abs=1e-6)
    assert report.summary["max_run_spend_usd"] == CAP
    assert Monitor(ws / "runs").plan(f"spend-{agent}")["run_spend"] == {
        "max_run_spend_usd": CAP,
        "spent_usd": pytest.approx(total, abs=1e-6),
        "unknown_usd": pytest.approx(sum(row["charged"] for row in spend[1::2] if row.get("unknown")), abs=1e-6),
    }
    print(f"\n  {agent}: {len(spend) // 2} rounds, reserved {dict(reserved)}, charged {dict(charged)}, run spent {total:.6f} USD")


@pytest.mark.parametrize("agent", PRICED)
def test_once_the_run_spent_its_cap_the_tasks_after_are_deferred(ws, runs, agent):
    spends(ws, agent)
    run = spent_run(ws, runs, agent)
    report, k = run["report"], keys(agent)
    ends = [report.value[u] for u in UNITS]
    ran = [u for u in UNITS if report.value[u] != "deferred"]
    late = [u for u in UNITS if report.value[u] == "deferred"]
    assert ran and late and ends == [report.value[u] for u in ran] + ["deferred"] * len(late), ends
    assert report.summary["run_spent_usd"] >= CAP  # what spent the cap out
    assert report.summary["deferred"] == [k[u] for u in late]
    for u in late:
        result = report.results[k[u]]
        assert result.cause is not None and result.cause.cause == "run_spend", result
        assert "the run spent its run spend cap (" in result.reason and f"max_run_spend_usd {CAP:g})" in result.reason, result.reason
        assert not run["markers"][k[u]]  # it never launched
    assert [(row["key"], row["cause"]) for row in run["deferred"]] == [(k[u], {"cause": "run_spend"}) for u in late]
    journal = {row["key"]: row for row in run["journal"]}
    assert set(journal) == {k[u] for u in ran}
    *before, last = (journal[k[u]] for u in ran)
    assert all(row["ok"] for row in before), before
    if not last["ok"]:  # the cap stopped it: the reason names the run's cap
        assert last["stop"] in ("budget", "invalid_output"), last
        assert f"USD of the run, max_run_spend_usd {CAP:g}" in last["reason"], last["reason"]
    print(f"\n  {agent}: ends {report.value}; the last that ran: {last['stop']} {last['reason']!r}")


def _resumer(ws: Path) -> str | None:
    return next((a for a in PRICED if a in AGENTS and metered(ws, a) and not zero_cost(ws, a)), None)


def test_a_run_resumed_from_another_counts_what_it_spent_and_a_larger_cap_runs_the_deferred_tasks(ws, runs):
    """A run that resumes from the spent run, under the same cap, finds the chain spent it out and
    launches nothing; a run that resumes from that one under a larger cap runs the deferred tasks,
    and counts the first run's spend with its own, once."""
    agent = _resumer(ws)
    if agent is None:
        pytest.skip("no coding agent whose route is metered and reports a cost is in CONTRAAGENT_LIVE_AGENTS")
    first = spent_run(ws, runs, agent)
    k = keys(agent)
    late = [u for u in UNITS if first["report"].value[u] == "deferred"]
    assert late, first["report"].value
    spent = first["report"].summary["run_spent_usd"]
    note, count = kinds(ws, agent)
    same = Pipeline(_with_run(ws / "pipeline.toml", max_run_spend_usd=CAP), runs_dir=ws / "runs", cwd=ws, progress=print)
    held = same.run(three, note, count, run_id=f"spend-{agent}-held", resume_from=f"spend-{agent}")
    assert held.summary["deferred"] == [k[u] for u in late], held.summary
    assert held.summary["run_spent_usd"] == pytest.approx(spent, abs=1e-6)
    assert lines(held.run_dir / layout.SPEND) == first["spend"]  # it launched nothing
    larger = Pipeline(_with_run(ws / "pipeline.toml", max_run_spend_usd=RESUME_CAP), runs_dir=ws / "runs", cwd=ws, progress=print)
    more = larger.run(three, note, count, run_id=f"spend-{agent}-more", resume_from=f"spend-{agent}-held")
    spend = lines(more.run_dir / layout.SPEND)
    print(f"\n  {agent} resumed from: ends={more.value} summary run_spent_usd={more.summary['run_spent_usd']}")
    assert spend[: len(first["spend"])] == first["spend"]  # the chain's spend log, then its own rounds
    assert more.summary["deferred"] == [] and more.summary["max_run_spend_usd"] == RESUME_CAP
    for u in late:
        assert more.results[k[u]].stop != "deferred", more.value
    for u in UNITS:
        if first["report"].value[u] == "completed":
            assert more.results[k[u]].stop == "skipped"
    total = sum(row["charged"] for row in spend if "charged" in row)
    own = sum(row["charged"] for row in spend[len(first["spend"]) :] if "charged" in row)
    assert more.summary["run_spent_usd"] == pytest.approx(total, abs=1e-6) == pytest.approx(spent + own, abs=1e-6)
    assert Monitor(ws / "runs").plan(f"spend-{agent}-more")["run_spend"]["spent_usd"] == pytest.approx(total, abs=1e-6)


def test_a_resume_with_a_larger_cap_runs_the_deferred_tasks(ws, runs):
    agent = _resumer(ws)
    if agent is None:
        pytest.skip("no coding agent whose route is metered and reports a cost is in CONTRAAGENT_LIVE_AGENTS")
    first = spent_run(ws, runs, agent)
    k = keys(agent)
    late = [u for u in UNITS if first["report"].value[u] == "deferred"]
    assert late, first["report"].value
    spent = first["report"].summary["run_spent_usd"]
    note, count = kinds(ws, agent)
    pipeline = Pipeline(_with_run(ws / "pipeline.toml", max_run_spend_usd=RESUME_CAP), runs_dir=ws / "runs", cwd=ws, progress=print)
    again = pipeline.run(three, note, count, run_id=f"spend-{agent}", resume=True)
    files = kept(again.run_dir, agent)
    spend = files["spend"][len(first["spend"]) :]
    print(f"\n  {agent} resumed: ends={again.value} summary run_spent_usd={again.summary['run_spent_usd']}")
    for row in spend:
        print(f"    spend {row}")
    assert again.summary["deferred"] == [] and again.summary["max_run_spend_usd"] == RESUME_CAP
    for u in late:  # each deferred task ran, the deferred note tasks to the end
        assert again.value[u] != "deferred", again.value
        assert again.results[k[u]].stop != "deferred"
        if k[u].startswith("note_"):
            assert again.value[u] == "completed", (u, again.results[k[u]].reason)
    for u in UNITS:  # a task the first invocation finished is not run again
        if first["report"].value[u] == "completed":
            assert again.results[k[u]].stop == "skipped"
    # The resume counts what the first invocation spent, and its rounds reserve from what is left.
    reserved = rounds(spend, RESUME_CAP, spent, needs(agent))
    for key, amounts in reserved.items():
        markers = files["markers"][key][len(first["markers"][key]) :]
        assert cost_words(amounts[0]) in markers[0]["prompt"], markers[0]["prompt"][-300:]
        if agent == "claude":
            assert [budget_flag(m["argv"]) for m in markers] == pytest.approx(amounts)
    total = sum(row["charged"] for row in files["spend"] if "charged" in row)
    assert again.summary["run_spent_usd"] == pytest.approx(total, abs=1e-6)
    assert again.summary["run_spent_usd"] == pytest.approx(spent + sum(row["charged"] for row in spend[1::2]), abs=1e-6)
    print(f"  {agent}: the resume spent {again.summary['run_spent_usd'] - spent:.6f} USD; the run {again.summary['run_spent_usd']:.6f} USD")


@pytest.mark.parametrize("agent", UNPRICED)
def test_a_coding_agent_that_reports_no_cost_is_refused_under_a_run_spend_cap_on_a_key(ws, agent):
    only(agent)
    note, _ = kinds(ws, agent, credential=KEYS[agent])
    refusal = (
        f"the run caps its spend (max_run_spend_usd {CAP:g}), and {agent} reports no cost to count it by; "
        f"{KEYS[agent]} is charged for each call"
    )
    uncapped = Pipeline(ws / "pipeline.toml", runs_dir=ws / "runs", cwd=ws, progress=print).check(lambda: note("a"))
    assert uncapped.ok, uncapped.errors  # the kind is refused for the cap alone
    pipeline = Pipeline(_with_run(ws / "pipeline.toml", max_run_spend_usd=CAP), runs_dir=ws / "runs", cwd=ws, progress=print)
    checked = pipeline.check(lambda: note("a"))
    assert not checked.ok and [e for e in checked.errors if refusal in e], checked.errors
    with pytest.raises(RoutingError) as raised:
        pipeline.run(lambda: note("a"), run_id=f"refused-{agent}")
    assert [e for e in raised.value.errors if refusal in e and f"note_{agent} hop 1/1" in e], raised.value.errors
    run_dir = ws / "runs" / f"refused-{agent}"
    for log in (layout.LAUNCHES, layout.JOURNAL, layout.SPEND):  # nothing launched
        assert not lines(run_dir / log), log
    assert not list((run_dir / layout.STREAMS).glob("*")) if (run_dir / layout.STREAMS).exists() else True
    print(f"\n  {agent}: {raised.value.errors}")


@pytest.mark.parametrize("agent", PRICED)
def test_a_metered_route_that_reports_a_cost_of_0_is_refused_under_a_spend_cap(ws, agent):
    """opencode on a free model of OpenCode Zen, whose key it stores, as Codex and agy on a key:
    refused for a kind with a spend cap (`max_spend_usd`), for a kind that caps a launch's cost
    (`max_budget_usd`), and for every kind under a run spend cap, before anything launches; a kind
    with no cost cap, in a run with no run spend cap, is accepted."""
    only(agent)
    if not metered(ws, agent):
        pytest.skip(f"{agent} runs {ROUTES[agent]['model']} on a flat-rate login here: its launches cost 0")
    why = zero_cost(ws, agent)
    if why is None:
        pytest.skip(f"{agent} reports what each call of {ROUTES[agent]['model']} cost here")
    route = ROUTES[agent]
    assert why.startswith(f"{agent} reports a cost of 0 for each call of {route['model']} as credential "), why
    note, count = kinds(ws, agent)
    free = agent_task(
        f"free_{agent}", plugin=ws / "plugins" / "note", output=Note, table={"max_turns": 8, "timeout_s": 300, "retries": 0, **route}
    )
    uncapped = Pipeline(ws / "pipeline.toml", runs_dir=ws / "runs", cwd=ws, progress=print)
    checked = uncapped.check(lambda: free("a"))  # no cost cap
    assert checked.ok, checked.errors
    checked = uncapped.check(lambda: note("a"))  # a `max_budget_usd` alone
    assert not checked.ok and [e for e in checked.errors if "max_budget_usd" in e and why in e], checked.errors
    checked = uncapped.check(lambda: count("a"))  # the kind's spend cap
    own = f"the task caps its spend (max_spend_usd {COUNT_SPEND:g}), and {why}"
    assert not checked.ok and [e for e in checked.errors if own in e], checked.errors
    refusal = f"the run caps its spend (max_run_spend_usd {CAP:g}), and {why}"
    pipeline = Pipeline(_with_run(ws / "pipeline.toml", max_run_spend_usd=CAP), runs_dir=ws / "runs", cwd=ws, progress=print)
    checked = pipeline.check(lambda: note("a"))
    assert not checked.ok and [e for e in checked.errors if refusal in e], checked.errors
    with pytest.raises(RoutingError) as raised:
        pipeline.run(lambda: note("a"), run_id=f"zero-{agent}")
    assert [e for e in raised.value.errors if refusal in e and f"note_{agent} hop 1/1" in e], raised.value.errors
    run_dir = ws / "runs" / f"zero-{agent}"
    for log in (layout.LAUNCHES, layout.JOURNAL, layout.SPEND):  # nothing launched
        assert not lines(run_dir / log), log
    assert not list((run_dir / layout.STREAMS).glob("*")) if (run_dir / layout.STREAMS).exists() else True
    print(f"\n  {agent}: {raised.value.errors}")


@pytest.mark.parametrize("agent", list(ROUTES))
def test_a_route_on_a_flat_rate_login_runs_under_every_money_cap_and_costs_0(ws, agent):
    """On a subscription's login, every kind is accepted under a run spend cap, a kind with a spend
    cap, a cost cap or neither; the note task runs to the end under a run spend cap smaller than
    what Claude Code reports for it at list prices, reserves 0, runs under no cost cap and costs 0,
    and what its coding agent reported is its list-price estimate."""
    only(agent)
    if metered(ws, agent):
        pytest.skip(f"{agent} runs {ROUTES[agent]['model']} on a metered credential here")
    note, count = kinds(ws, agent)
    free = agent_task(
        f"free_{agent}",
        plugin=ws / "plugins" / "note",
        output=Note,
        table={"max_turns": 8, "timeout_s": 300, "retries": 0, **ROUTES[agent]},
    )
    pipeline = Pipeline(_with_run(ws / "pipeline.toml", max_run_spend_usd=CAP), runs_dir=ws / "runs", cwd=ws, progress=print)
    for task in (note, count, free):
        checked = pipeline.check(lambda task=task: task("a"))
        assert checked.ok, checked.errors
    report = pipeline.run(lambda: note("a"), run_id=f"flat-{agent}")
    run = kept(report.run_dir, agent)
    key = keys(agent)["a"]
    (row,) = run["journal"]
    print(f"\n  {agent}: {row['stop']} cost={row['cost_usd']} list_price={row.get('list_price_usd')} spend={run['spend']}")
    assert report.ok and row["ok"] and row["cost_usd"] == 0.0 and row["cost_unknown"] == 0, row
    estimate = row.get("list_price_usd")
    # opencode reports a list price where its catalogue prices the model (a Go model; not an
    # OpenAI model on its ChatGPT login, priced at 0: no estimate).
    priced = agent in ESTIMATED or (
        agent == "opencode" and create_backend(agent).zero_cost_problem(credential(ws, agent), ROUTES[agent]["model"]) is None
    )
    assert (estimate is not None and estimate > 0) if priced else estimate is None, row
    assert all(launch["cost_usd"] == 0.0 for launch in run["launches"])
    estimates = [launch["list_price_usd"] for launch in run["launches"] if launch.get("list_price_usd") is not None]
    assert sum(estimates) == pytest.approx(estimate, abs=1e-6) if estimate is not None else not estimates
    assert [(r.get("reserved"), r.get("charged")) for r in run["spend"]] == [(0.0, None), (None, 0.0)] * len(run["spend"][::2])
    # Each charge of 0 says that its round ran on a flat-rate login, and where that came from.
    assert all(r["billing"] == "flat-rate" and r["billing_from"] in ("declared", "agent") for r in run["spend"][1::2]), run["spend"]
    assert report.summary["run_spent_usd"] == 0.0 and report.summary["list_price_usd"] == estimate
    for marker in run["markers"][key]:
        assert "may spend at most" not in marker["prompt"] and "--max-budget-usd" not in marker["argv"]


def _with_run(path: Path, **run: Any) -> PipelineConfig:
    """The config file at `path` with the run table `run` (`[run]`)."""
    config = PipelineConfig.load(path)
    return PipelineConfig({**config.raw, "run": run}, config.path)
