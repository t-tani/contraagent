"""A task's spend cap (`max_spend_usd`): the most its launches may cost together, every round
of every hop of every attempt. Each launch asks it first, runs under what the task may still
spend, and is charged what it cost; once the task spent its cap, none launches again."""

import json

import pytest
from pydantic import BaseModel

from contraagent import ConfigError, Pipeline, RoutingError, agent_task
from contraagent._internal.backends.launch import Spend
from contraagent.backends import ClaudeBackend, CodexBackend, OmpBackend, Stop
from contraagent.config import AMBIENT, Limits, PipelineConfig
from contraagent.engine import RoutingPlan
from contraagent.testing import StubAgent, writes
from test_opencode_backend import ZERO_COST, priced_by_login

BUDGET = {"max_turns": 5, "timeout_s": 60}


class Count(BaseModel):
    n: int


def count(**options):
    return agent_task("count", instructions="Count.", output=Count, table={**BUDGET, **options})


def run(tmp_path, task, reply, config: dict | None = None):
    """Run `task` on a stub under Claude Code's name, which reports a resumed session's cost
    so far; the journal's rows and the stub."""
    stub = StubAgent({"count": reply})
    pipeline = Pipeline(PipelineConfig(config or {}), backends=stub.backends(), runs_dir=tmp_path / "runs", cwd=tmp_path)
    report = pipeline.run(lambda: task("a"), run_id="r")
    rows = [json.loads(line) for line in (report.run_dir / "journal.jsonl").read_text().splitlines()]
    return rows, stub


def test_a_spend_gives_each_launch_what_the_task_may_still_spend():
    own = Limits(timeout_s=60, max_budget_usd=2.0)
    spend = Spend(cap=3.0)
    assert spend.admits() and spend.limits(own).max_budget_usd == 2.0
    spend.settle(2.5, 2.0)  # a round may pass its cost cap by what one API call costs
    assert spend.admits() and spend.limits(own).max_budget_usd == pytest.approx(0.5)
    assert spend.reached() == ""
    spend.settle(1.0, 0.5)
    assert not spend.admits() and spend.reached() == "3.5 USD of the task, max_spend_usd 3"
    assert Spend().admits() and Spend().limits(own) is own  # no cap: each launch under its own


def test_a_round_whose_cost_is_not_known_is_charged_the_cost_cap_it_ran_under():
    spend = Spend(cap=3.0)
    spend.settle(None, 2.0)  # a launch killed before its coding agent reported
    assert spend.spent == pytest.approx(2.0)
    spend.settle(None, None)  # one that ran under no cost cap is charged nothing
    assert spend.spent == pytest.approx(2.0)


def test_a_correction_round_launches_only_while_the_task_may_spend(tmp_path):
    # Every round costs 2 and fails its checks; after two rounds the task spent 4 of its 3.
    rows, stub = run(tmp_path, count(max_spend_usd=3, max_corrections=3, retries=0), lambda launch: writes({"n": "many"}, cost_usd=2))
    (row,) = rows
    assert row["stop"] == "invalid_output" and row["rounds"] == 2 and row["cost_usd"] == pytest.approx(4)
    assert [s.launch.limits.max_budget_usd for s in stub.launches] == [3, 1]  # the second has what was left


def test_no_fresh_attempt_follows_once_the_task_spent_its_cap(tmp_path):
    failing = lambda launch: writes({"n": 1}, stop=Stop.ERROR, cost_usd=2)
    rows, _ = run(tmp_path / "a", count(max_spend_usd=5, max_corrections=0, retries=3), failing)
    assert len(rows) == 3  # 2, 4, then 6: the fourth attempt is not made
    rows, _ = run(tmp_path / "b", count(max_corrections=0, retries=3), failing)
    assert len(rows) == 4


def test_the_walk_goes_no_further_once_the_task_spent_its_cap(tmp_path):
    chain = {"tasks": {"count": {"fallbacks": [{"agent": "claude", "model": "m2"}, {"agent": "claude", "model": "m3"}]}}}
    reply = lambda launch: writes({"n": 1}, stop=Stop.ERROR, cost_usd=2)
    rows, stub = run(tmp_path, count(max_spend_usd=3, max_corrections=0, retries=0), reply, chain)
    (row,) = rows
    assert [hop["route"].split()[1] for hop in row["hops"]] == ["1/3", "2/3"]  # the third hop is not launched
    assert row["stop"] == "error" and row["route"].startswith("hop 2/3")
    assert "4 USD of the task, max_spend_usd 3" in row["reason"]
    assert [s.launch.limits.max_budget_usd for s in stub.launches] == [3, 1]


def test_a_launch_the_spend_cap_stopped_says_so(tmp_path):
    reply = lambda launch: writes({"n": 1}, stop=Stop.BUDGET, cost_usd=3.2)
    rows, _ = run(tmp_path, count(max_spend_usd=3, max_budget_usd=5, max_corrections=0, retries=2), reply)
    (row,) = rows
    assert row["stop"] == "budget" and row["reason"].startswith("3.2 USD of the task, max_spend_usd 3")


@pytest.mark.parametrize("value", [0, -1, True, "1", float("inf")])
def test_a_spend_cap_that_is_no_amount_above_0_is_refused(value):
    with pytest.raises(ConfigError, match="max_spend_usd"):
        count(max_spend_usd=value)
    errors: list[str] = []
    PipelineConfig({"tasks": {"count": {"max_spend_usd": value}}}).task_tables(errors)
    assert len(errors) == 1 and "max_spend_usd" in errors[0]


def test_routing_refuses_a_coding_agent_that_reports_no_cost_on_any_hop():
    config = PipelineConfig(
        {
            "defaults": {"agent": "claude"},
            "tasks": {"w": {"fallbacks": [{"agent": "omp", "model": "anthropic/x"}, {"agent": "codex", "model": "gpt-y"}]}},
        }
    )
    backends = {"claude": ClaudeBackend(), "omp": OmpBackend(), "codex": CodexBackend()}
    with pytest.raises(
        RoutingError, match=r"w hop 3/3 codex/gpt-y: the task caps its spend \(max_spend_usd 5\), and codex reports no cost"
    ):
        RoutingPlan.build(config, ["w"], backends, declared={"w": {**BUDGET, "max_spend_usd": 5}})
    RoutingPlan.build(config, ["w"], backends, declared={"w": BUDGET})  # no cap: every hop is fine


#: A kind on opencode whose failover hop is a model opencode's catalogue prices at 0 under
#: the stored ChatGPT login (`priced_by_login`), and the same model with an OpenAI key.
ZERO_HOP = {
    "defaults": {"agent": "opencode", "model": "opencode/gpt-5.6-luna"},
    "tasks": {"w": {"fallbacks": [{"agent": "opencode", "model": "openai/gpt-5.6-luna"}]}},
    "credentials": {"key": {"type": "api_key", "provider": "openai", "key": "env:K"}},
}


#: Why a metered route that reports a cost of 0 is refused, after the zero cost itself.
CHARGED = "; ambient is charged for each call, so what a call cost is not known"


def test_routing_refuses_a_metered_route_that_reports_a_cost_of_0_under_a_spend_cap_or_a_cost_cap(tmp_path):
    """The stored login of `openai` is a key (metered) on which opencode's catalogue prices the
    model at 0 (as a free model, or a gateway's unknown model): each call's cost is unknown."""
    backend, _ = priced_by_login(tmp_path, stored="api")
    backends = {"opencode": backend}
    with pytest.raises(RoutingError) as raised:
        RoutingPlan.build(PipelineConfig(ZERO_HOP), ["w"], backends, declared={"w": {**BUDGET, "max_spend_usd": 5}})
    assert raised.value.errors == [
        f"w hop 2/2 opencode/openai/gpt-5.6-luna: the task caps its spend (max_spend_usd 5), and {ZERO_COST}{CHARGED}"
    ]
    # A launch's cost cap does not hold there either: a launch under one ends at its first call, whose cost is not known.
    with pytest.raises(RoutingError) as raised:
        RoutingPlan.build(PipelineConfig(ZERO_HOP), ["w"], backends, declared={"w": {**BUDGET, "max_budget_usd": 5}})
    capped = "the task caps a launch's cost (max_budget_usd 5)"
    assert raised.value.errors == [f"w hop 2/2 opencode/openai/gpt-5.6-luna: {capped}, and {ZERO_COST}{CHARGED}"]
    RoutingPlan.build(PipelineConfig(ZERO_HOP), ["w"], backends, declared={"w": BUDGET})  # no cap: every hop is fine
    keyed = {**ZERO_HOP, "tasks": {"w": {"fallbacks": [{"agent": "opencode", "model": "openai/gpt-5.6-luna", "credential": "key"}]}}}
    RoutingPlan.build(PipelineConfig(keyed), ["w"], backends, declared={"w": {**BUDGET, "max_spend_usd": 5}})  # the list price


@pytest.mark.parametrize("cap", [{"max_spend_usd": 5}, {"max_budget_usd": 5}, {}])
def test_a_route_on_a_flat_rate_login_that_reports_a_cost_of_0_is_accepted_under_every_cap(tmp_path, cap):
    """opencode's ChatGPT login prices every OpenAI model at 0, and charges no money for a call:
    the launch costs 0, so no cap of money refuses the route, the run's either."""
    backend, _ = priced_by_login(tmp_path)
    assert not backend.metered(AMBIENT, "openai/gpt-5.6-luna") and backend.zero_cost_problem(AMBIENT, "openai/gpt-5.6-luna")
    config = PipelineConfig({"run": {"max_run_spend_usd": 5}, "defaults": {"agent": "opencode", "model": "openai/gpt-5.6-luna"}})
    RoutingPlan.build(config, ["w"], {"opencode": backend}, declared={"w": {**BUDGET, **cap}})


def test_check_reports_a_metered_route_that_reports_a_cost_of_0_under_a_spend_cap_or_a_cost_cap(tmp_path):
    backend, _ = priced_by_login(tmp_path, stored="api")
    task = count(max_spend_usd=1)
    config = PipelineConfig({"defaults": {"agent": "opencode", "model": "openai/gpt-5.6-luna"}})
    report = Pipeline(config, backends={"opencode": backend}, cwd=tmp_path).check(lambda: task("a"))
    refusal = f"routing: count hop 1/1 opencode/openai/gpt-5.6-luna: the task caps its spend (max_spend_usd 1), and {ZERO_COST}{CHARGED}"
    assert not report.ok and refusal in report.errors, report.errors
    assert not Pipeline(config, backends={"opencode": backend}, cwd=tmp_path).check(lambda: count(max_budget_usd=1)("a")).ok
    assert Pipeline(config, backends={"opencode": backend}, cwd=tmp_path).check(lambda: count()("a")).ok
    flat, _ = priced_by_login(tmp_path / "login")  # the ChatGPT login: flat-rate
    assert Pipeline(config, backends={"opencode": flat}, cwd=tmp_path).check(lambda: task("a")).ok


def test_check_shows_how_each_credential_is_billed_and_warns_of_a_flat_rate_guess_with_a_cap_or_without(tmp_path):
    """opencode takes `ambient` for its ChatGPT login: flat-rate, from what it found. Each launch
    then records a cost of 0, so that is a warning until a table declares it, under a cap of money
    or under none; the kind's line says which it is, and why."""
    backend, _ = priced_by_login(tmp_path)
    defaults = {"agent": "opencode", "model": "openai/gpt-5.6-luna"}

    def check(config: dict, **cap):
        return Pipeline(PipelineConfig(config), backends={"opencode": backend}, cwd=tmp_path).check(lambda: count(**cap)("a"))

    guessed = check({"defaults": defaults}, max_spend_usd=1)
    assert guessed.ok and guessed.routes["count"].endswith("; billing: flat-rate (as opencode tells)")
    (warning,) = [w for w in guessed.warnings if "flat-rate" in w]
    assert warning == (
        "routing: credential ambient: opencode takes it for a flat-rate login on this host, so each launch records a cost of 0, "
        'and no cap of money bounds it; to declare it, add [credentials.host] with type = "ambient" and billing = "flat-rate", '
        'and set [defaults] credential = "host" (contraagent docs routing, Budgets)'
    )
    uncapped = check({"defaults": defaults})  # no cap of money: the costs still read 0
    assert uncapped.ok and uncapped.routes["count"].endswith("; billing: flat-rate (as opencode tells)")
    (warning,) = [w for w in uncapped.warnings if "flat-rate" in w]
    assert "each launch records a cost of 0;" in warning and "no cap of money" not in warning
    printed = str(uncapped).splitlines()  # as `contraagent check` prints it
    assert "  count: opencode/openai/gpt-5.6-luna " in printed[1] and printed[1].endswith("; billing: flat-rate (as opencode tells)")
    assert f"  warning: {warning}" in printed
    host = {"credentials": {"host": {"type": "ambient", "billing": "flat-rate"}}, "defaults": {**defaults, "credential": "host"}}
    declared = check(host, max_spend_usd=1)
    assert declared.ok and not [w for w in declared.warnings if "billing" in w]
    assert declared.routes["count"].endswith("; billing: flat-rate (declared)")
    named = check({**host, "credentials": {"host": {"type": "ambient"}}})  # a table that declares no billing: the fix names it
    (warning,) = [w for w in named.warnings if "flat-rate" in w]
    assert warning.startswith("routing: credential host: opencode takes it for a flat-rate login on this host, ")
    assert warning.endswith('to declare it, add billing = "flat-rate" to [credentials.host] (contraagent docs routing, Budgets)')
    mixed = {
        "credentials": {"key": {"type": "api_key", "provider": "openai", "key": "env:NO_SUCH_KEY", "billing": "metered"}},
        "defaults": defaults,
        "tasks": {"count": {"fallbacks": [{"agent": "opencode", "model": "openai/gpt-5.6-luna", "credential": "key"}]}},
    }
    many = {**mixed, "tasks": {"count": mixed["tasks"]["count"], "other": {"fallbacks": [{"agent": "opencode", "model": "m2"}]}}}
    other = agent_task("other", instructions="Count.", output=Count, table=BUDGET)
    several = Pipeline(PipelineConfig(many), backends={"opencode": backend}, cwd=tmp_path).check(lambda: [count()("a"), other("b")])
    # One credential that two kinds and three routes take for a login: one warning.
    assert len([w for w in several.warnings if "for a flat-rate login" in w]) == 1, several.warnings
    each = check(mixed).routes["count"]  # hops billed apart: each with its own
    assert each.endswith(
        "; billing: opencode/openai/gpt-5.6-luna flat-rate (as opencode tells), opencode/openai/gpt-5.6-luna@key metered (declared)"
    ), each
    metered = {"credentials": {"host": {"type": "ambient", "billing": "metered"}}, "defaults": {**defaults, "credential": "host"}}
    refused = check(metered, max_spend_usd=1)  # each call reports 0 on a credential declared metered: its cost is not known
    assert not refused.ok and any("host is charged for each call" in e for e in refused.errors), refused.errors


def test_check_shows_the_kind_s_spend_cap(tmp_path):
    task = count(max_spend_usd=4)
    report = Pipeline(PipelineConfig({}), backends=StubAgent().backends(), cwd=tmp_path).check(lambda: task("a"))
    assert report.ok and " max_spend_usd=4" in report.routes["count"]
