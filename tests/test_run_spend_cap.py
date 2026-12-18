"""A run's run spend cap (`max_run_spend_usd`): the most every launch of the run may cost
together, across every invocation of the run. Each launch round reserves what it may spend
from the run's escrow (`RunSpend`) before it launches, waits while other rounds hold what it
needs, runs under a cost cap no larger than its reservation, and is settled after it. Once the
run spent its cap, no round launches, and the tasks not yet run are deferred (`run_spend`)."""

import json
import os
import random
import sys
import threading
import time

import pytest
from pydantic import BaseModel

from contraagent import (
    ConfigError,
    ContraagentError,
    Pipeline,
    RoutingError,
    Task,
    TaskDeferred,
    agent_task,
    python_task,
)
from contraagent._internal.backends import live_processes, process
from contraagent._internal.backends.launch import Launch, RunSpend, Spend, spending
from contraagent._internal.contracts.calls import cost_words
from contraagent._internal.contracts.contract import run_checked
from contraagent._internal.dispatch.records import Rest
from contraagent._internal.execution.run import Run
from contraagent._internal.execution.schemas import SpendLogRow
from contraagent._internal.routing.config import RUN_KEYS
from contraagent._internal.runs import notices
from contraagent._internal.runs import spend as spend_log
from contraagent._internal.runs.spend import CostTotal
from contraagent.backends import Backend, ClaudeBackend, CodexBackend, LaunchResult, OmpBackend, Stop
from contraagent.config import KindConfig, Limits, PipelineConfig, Route
from contraagent.engine import AgentRunner, RetryingRunner, Router, RoutingPlan, TaskAdapter
from contraagent.monitor import Monitor
from contraagent.testing import StubAgent, writes
from test_opencode_backend import ZERO_COST, priced_by_login

BUDGET = {"max_turns": 5, "timeout_s": 60}


def never() -> bool:
    return False


# --- the escrow ----------------------------------------------------------------


def test_a_round_reserves_what_it_needs_when_it_fits():
    run = RunSpend(cap=10.0)
    assert run.reserve("a", 3.0, never) == 3.0
    assert run.held == {"a": 3.0} and run.free() == pytest.approx(7.0)
    run.settle("a", 1.5)
    assert run.held == {} and run.spent == pytest.approx(1.5) and run.free() == pytest.approx(8.5)


def test_a_round_that_does_not_fit_with_nothing_held_reserves_all_that_is_free():
    run = RunSpend(cap=10.0, spent=8.0)
    assert run.reserve("a", 3.0, never) == pytest.approx(2.0)
    run.settle("a", 2.0)
    # A round with no cost cap of its own does not fit either.
    assert RunSpend(cap=4.0).reserve("b", None, never) == pytest.approx(4.0)


def test_the_run_spent_its_cap_once_nothing_is_free_and_nothing_held():
    run = RunSpend(cap=2.0)
    assert run.reserve("a", 2.0, never) == 2.0
    assert not run.spent_out() and run.reached() == ""  # a round holds a reservation
    run.settle("a", 2.1)  # a round may pass its reservation by what one API call costs
    assert run.spent_out() and run.reserve("b", 0.5, never) is None
    assert run.reached() == "2.1 USD of the run, max_run_spend_usd 2"


def test_without_a_cap_nothing_is_reserved_and_each_round_is_counted(tmp_path):
    log = tmp_path / "spend.jsonl"
    run = RunSpend(log=log)
    assert run.reserve("a", 2.0, never) == 2.0 and run.held == {}
    run.settle("a", 0.75)
    assert run.spent == pytest.approx(0.75) and not run.spent_out()
    assert [{k: v for k, v in r.items() if k != "at"} for r in rows_of(log)] == [{"key": "a", "charged": 0.75}]


def waiting(run: RunSpend, key: str, need: float | None, stopped=never) -> tuple[threading.Thread, list]:
    """A thread that reserves for `key`, and what it got."""
    got: list = []
    thread = threading.Thread(target=lambda: got.append(run.reserve(key, need, stopped)), daemon=True)
    thread.start()
    return thread, got


def test_a_round_waits_while_another_holds_what_it_needs_and_asks_again_once_it_is_settled():
    run = RunSpend(cap=10.0)
    assert run.reserve("a", 6.0, never) == 6.0
    thread, got = waiting(run, "b", 6.0)
    thread.join(0.2)
    assert thread.is_alive() and got == []  # 4 is free, and a holds 6: b waits
    run.settle("a", 5.0)
    thread.join(5)
    assert got == [pytest.approx(5.0)] and run.held == {"b": pytest.approx(5.0)}  # 5 free and nothing held: all of it


def test_a_round_that_waits_finds_the_run_spent_out_once_the_last_reservation_is_settled():
    run = RunSpend(cap=2.0)
    run.reserve("a", 2.0, never)
    thread, got = waiting(run, "b", 1.0)
    thread.join(0.2)
    assert thread.is_alive()
    run.settle("a", 2.0)
    thread.join(5)
    assert got == [None] and run.spent_out()


def test_a_stopped_round_that_waits_is_woken_and_reserves_nothing():
    run = RunSpend(cap=2.0)
    run.reserve("a", 2.0, never)
    stopped = threading.Event()
    thread, got = waiting(run, "b", 1.0, stopped.is_set)
    thread.join(0.2)
    assert thread.is_alive()
    stopped.set()
    run.wake()
    thread.join(5)
    assert got == [None] and run.held == {"a": 2.0}


def test_rounds_on_many_threads_never_hold_more_than_is_free(tmp_path):
    log = tmp_path / "spend.jsonl"
    run = RunSpend(cap=20.0, log=log)
    worst: list[float] = []
    lock = threading.Lock()

    def task(key: str) -> None:
        rng = random.Random(key)
        while (amount := run.reserve(key, rng.choice([0.5, 1.0, 2.5, None]), never)) is not None:
            with lock:
                worst.append(run.spent + sum(run.held.values()))
            time.sleep(rng.random() / 1000)
            run.settle(key, amount * rng.random())  # what a round cost is within its reservation

    threads = [threading.Thread(target=task, args=(f"t{i}",)) for i in range(8)]
    for t in threads:
        t.start()
    for t in threads:
        t.join(30)
    assert not any(t.is_alive() for t in threads)
    assert max(worst) <= 20.0 + 1e-9 and run.spent <= 20.0 + 1e-9 and run.spent_out()
    rows = rows_of(log)
    assert sum(1 for r in rows if "reserved" in r) == sum(1 for r in rows if "charged" in r) == len(worst)
    assert sum(r["charged"] for r in rows if "charged" in r) == pytest.approx(run.spent)


def test_a_spend_gives_a_round_the_smallest_of_its_own_cap_what_the_task_may_spend_and_its_reservation():
    own = Limits(timeout_s=60, max_budget_usd=2.0)
    assert Spend(run=RunSpend(cap=10.0), key="a").reserve(own) == Limits(timeout_s=60, max_budget_usd=2.0)
    assert Spend(cap=1.0, run=RunSpend(cap=10.0), key="a").reserve(own) == Limits(timeout_s=60, max_budget_usd=1.0)
    assert Spend(cap=5.0, run=RunSpend(cap=1.5), key="a").reserve(own) == Limits(timeout_s=60, max_budget_usd=1.5)
    assert Spend(run=RunSpend(cap=3.0), key="a").reserve(Limits(timeout_s=60)) == Limits(timeout_s=60, max_budget_usd=3.0)
    assert Spend(run=RunSpend(), key="a").reserve(Limits(timeout_s=60)) == Limits(timeout_s=60)  # no cap: none
    spent = RunSpend(cap=1.0, spent=1.0)
    assert Spend(run=spent, key="a").reserve(own) is None and Spend(run=spent, key="a").run_spent_out()


# --- the spend log -------------------------------------------------------------


def rows_of(log) -> list[dict]:
    return [json.loads(line) for line in log.read_text().splitlines()]


def write_rows(log, *rows) -> None:
    log.parent.mkdir(parents=True, exist_ok=True)
    log.write_text("".join(json.dumps(r) + "\n" if isinstance(r, dict) else r + "\n" for r in rows))


def test_the_log_sums_the_charges_and_names_each_reservation_with_no_charge_after_it(tmp_path):
    log = tmp_path / "spend.jsonl"
    write_rows(
        log,
        {"key": "a", "reserved": 2, "at": ""},
        {"key": "a", "charged": 1.25, "at": ""},
        {"key": "b", "charged": 0.5, "at": ""},  # a round of a run with no cap
        {"key": "a", "reserved": 1.5, "at": ""},  # the end of the invocation cut this round
        "not json",
        {"key": "c", "reserved": -1, "at": ""},
        {"key": "c", "reserved": 1, "charged": 1, "at": ""},
    )
    found = spend_log.read(log)
    assert found.spent == pytest.approx(1.75) and found.open == [("a", 1.5)] and found.unread == [5, 6, 7]
    after = spend_log.charge_open(log, found)
    assert after.spent == pytest.approx(3.25) and after.open == []
    last = json.loads(log.read_text().splitlines()[-1])
    assert last["key"] == "a" and last["charged"] == 1.5
    again = spend_log.read(log)
    assert again.spent == pytest.approx(3.25) and again.open == []  # charged once: the next resume counts it the same


def test_the_log_reads_a_null_amount_as_absent_as_its_schema_does(tmp_path):
    log = tmp_path / "spend.jsonl"
    rows = [
        {"key": "a", "reserved": 2, "charged": None, "at": ""},
        {"key": "a", "reserved": None, "charged": 1.5, "at": ""},
        {"key": "b", "reserved": 1},  # no `at`: the reader reads it, as the other logs' readers do
        {"key": "c", "reserved": None, "charged": None, "at": ""},
        {"key": "c", "reserved": 1, "charged": 1, "at": ""},
    ]
    write_rows(log, *rows)
    assert spend_log.read(log) == spend_log.Spent(1.5, [("b", 1.0)], [4, 5])

    def valid(row: dict) -> bool:
        try:
            SpendLogRow.model_validate({"at": "", **row})
        except ValueError:
            return False
        return True

    assert [valid(row) for row in rows] == [True, True, True, False, False]  # the lines the reader reads, and only these
    schema = SpendLogRow.model_json_schema()
    assert "at" in schema["required"]  # every log's schema requires its time, which no reader needs
    # The schema says what the model's validator says: one of the two amounts is a number.
    assert schema["oneOf"] == [
        {"properties": {"reserved": {"type": "number"}}, "required": ["reserved"]},
        {"properties": {"charged": {"type": "number"}}, "required": ["charged"]},
    ]


def test_the_log_counts_apart_what_it_charged_rounds_whose_cost_is_not_known(tmp_path):
    log = tmp_path / "spend.jsonl"
    spend_log.charged(log, "a", 1.0)
    spend_log.charged(log, "b", 2.0, unknown=True)
    spend_log.reserved(log, "c", 0.5)
    with log.open("a") as f:  # only true marks a charge so
        f.write(json.dumps({"key": "d", "charged": 0.25, "unknown": "yes", "at": ""}) + "\n")
    found = spend_log.read(log)
    assert (found.spent, found.unknown) == (pytest.approx(3.25), pytest.approx(2.0))
    opened = spend_log.charge_open(log, found)  # the cut round of c: a charge of unknown cost
    assert (opened.spent, opened.unknown) == (pytest.approx(3.75), pytest.approx(2.5)) and spend_log.read(log) == opened


def test_a_total_of_costs_is_known_only_when_every_round_reported_one():
    known, unknown = CostTotal.of(0.5), CostTotal.of(None)
    assert (known.reported, unknown.reported) == (0.5, None) and (known.unknown, unknown.unknown) == (0, 1)
    assert CostTotal.sum([known, unknown, known]) == CostTotal(1.0, 1)
    assert CostTotal.sum([unknown, unknown]) == CostTotal(None, 2) and CostTotal.sum([]).reported is None
    assert CostTotal.sum([known, known]).reported == 1.0
    assert CostTotal.read({"cost_usd": 0.1234567, "cost_unknown": 2}).fields() == {"cost_usd": 0.123457, "cost_unknown": 2}
    assert CostTotal.read({"cost_usd": -1, "cost_unknown": True}) == CostTotal()  # no amount, no count


def test_a_charge_closes_the_last_open_reservation_of_its_task(tmp_path):
    # An earlier invocation was cut and its reservation never charged; this one reserved and was charged.
    log = tmp_path / "spend.jsonl"
    write_rows(log, {"key": "a", "reserved": 3}, {"key": "a", "reserved": 1}, {"key": "a", "charged": 0.5})
    assert spend_log.read(log).open == [("a", 3.0)]
    assert spend_log.read(tmp_path / "absent.jsonl") == spend_log.Spent(0.0, [], [])


def test_a_run_opens_with_what_its_earlier_invocations_spent_a_cut_launch_at_its_reservation(tmp_path):
    log = tmp_path / "runs" / "r" / "spend.jsonl"
    write_rows(log, {"key": "a", "charged": 1.0}, {"key": "b", "reserved": 2.5})
    lines: list[str] = []
    with Run("r", tmp_path / "runs", progress=lines.append) as run:
        assert run._spend.spent == pytest.approx(3.5) and run._spend.cap is None
    assert [{k: v for k, v in r.items() if k != "at"} for r in rows_of(log)][-1] == {"key": "b", "charged": 2.5, "unknown": True}
    log.write_text(log.read_text() + "{broken\n")
    with Run("r", tmp_path / "runs", progress=lines.append) as run:
        assert run._spend.spent == pytest.approx(3.5)
    assert any("spend.jsonl line 4 does not read" in line for line in lines)


# --- the round loop ----------------------------------------------------------


class Count(BaseModel):
    n: int


def count(**options):
    return agent_task("count", instructions="Count.", output=Count, table={**BUDGET, **options})


def costs(cost: float, value: object = None):
    """A reply that writes `value` (`{"n": 1}` by default) and costs `cost`, or the round's cost
    cap when that is lower."""

    def reply(launch):
        cap = launch.launch.limits.max_budget_usd
        return writes(value if value is not None else {"n": 1}, cost_usd=min(cost, cap) if cap is not None else cost)

    return reply


def pipeline(tmp_path, stub, config: dict | None = None, **options) -> Pipeline:
    """A pipeline whose `options` of the run table (`RUN_KEYS`) go into the config's `[run]`."""
    run = {key: options.pop(key) for key in list(options) if key in RUN_KEYS}
    config = {**(config or {}), "run": run}
    return Pipeline(config, backends=stub.backends(), runs_dir=tmp_path / "runs", cwd=tmp_path, **options)


def journal(report) -> list[dict]:
    path = report.run_dir / "journal.jsonl"
    return [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []


def test_a_round_runs_under_the_smallest_of_its_own_cap_the_task_s_and_what_it_reserved(tmp_path):
    stub = StubAgent({"count": costs(1.0)})
    task = count(max_budget_usd=2, max_spend_usd=5)
    report = pipeline(tmp_path / "a", stub, max_run_spend_usd=1.5).run(lambda: task("a"), run_id="r")
    assert report.ok and [s.launch.limits.max_budget_usd for s in stub.launches] == [1.5]
    stub = StubAgent({"count": costs(0.5)})
    pipeline(tmp_path / "b", stub, max_run_spend_usd=10).run(lambda: count(max_budget_usd=2, max_spend_usd=1)("a"), run_id="r")
    assert [s.launch.limits.max_budget_usd for s in stub.launches] == [1]


def test_a_session_is_told_its_cost_cap_in_its_first_prompt_only(tmp_path):
    reply = [writes({"n": "many"}, cost_usd=0.5), writes({"n": 1}, cost_usd=0.5)]
    stub = StubAgent({"count": reply})
    pipeline(tmp_path, stub, max_run_spend_usd=10).run(lambda: count(max_budget_usd=2, max_corrections=1)("a"), run_id="r")
    first, correction = stub.launches
    assert cost_words(2.0) in first.launch.prompt and "may spend at most" not in correction.launch.prompt
    stub = StubAgent({"count": writes({"n": 1})})
    report = pipeline(tmp_path / "none", stub).run(lambda: count()("a"), run_id="r")
    assert "may spend at most" not in stub.launches[0].launch.prompt  # no cost cap: nothing said
    assert report.summary["max_run_spend_usd"] is None and "run_spend" not in Monitor(tmp_path / "none" / "runs").plan("r")


def test_a_correction_round_does_not_launch_once_the_run_spent_its_cap(tmp_path):
    # Each round fails its checks: the first costs 1.5 of the run's 2.5, the second all that is left.
    stub = StubAgent({"count": costs(2.0, value={"n": "many"})})
    task = count(max_budget_usd=2, max_corrections=3, retries=2)
    report = pipeline(tmp_path, stub, max_run_spend_usd=2.5).run(lambda: task("a"), run_id="r")
    (row,) = journal(report)  # no fresh attempt follows either
    assert row["stop"] == "invalid_output" and row["rounds"] == 2
    assert [s.launch.limits.max_budget_usd for s in stub.launches] == [2, pytest.approx(0.5)]
    assert report.summary["run_spent_usd"] == pytest.approx(2.5) and report.summary["max_run_spend_usd"] == 2.5


def test_a_correction_the_run_spend_cap_refuses_keeps_the_errors_and_names_the_cap(tmp_path):
    stub = StubAgent({"count": costs(2.0, value={"n": "many"})})
    task = count(max_budget_usd=2, max_corrections=3, retries=2)
    report = pipeline(tmp_path, stub, max_run_spend_usd=2.5).run(lambda: task("a"), run_id="r")
    (row,) = journal(report)
    errors, note = row["reason"].split("; no later round launches: ")
    assert "Input should be a valid integer" in errors and note == "2.5 USD of the run, max_run_spend_usd 2.5"


def test_an_attempt_on_one_route_after_which_the_run_spent_its_cap_names_the_cap(tmp_path):
    stub = StubAgent({"count": lambda launch: writes({"n": 1}, stop=Stop.ERROR, cost_usd=2)})
    report = pipeline(tmp_path, stub, max_run_spend_usd=2).run(lambda: count(max_budget_usd=2, retries=2)("a"), run_id="r")
    (row,) = journal(report)  # no fresh attempt
    assert row["stop"] == "error" and row["reason"].endswith("no fresh attempt follows: 2 USD of the run, max_run_spend_usd 2")
    # With no attempt left, the cap ended nothing: the reason does not name it.
    stub = StubAgent({"count": lambda launch: writes({"n": 1}, stop=Stop.ERROR, cost_usd=2)})
    report = pipeline(tmp_path / "last", stub, max_run_spend_usd=2).run(lambda: count(max_budget_usd=2, retries=0)("a"), run_id="r")
    (row,) = journal(report)
    assert "max_run_spend_usd" not in row["reason"]


def test_a_later_round_whose_reservation_is_not_written_ends_the_launch_on_the_rounds_that_ran(tmp_path, monkeypatch):
    stub = StubAgent({"count": writes({"n": "many"}, cost_usd=0.5)})
    task = count(max_budget_usd=2, max_corrections=2, retries=0)
    real, calls = spend_log.reserved, []

    def second_fails(log, key, amount):
        calls.append(key)
        if len(calls) == 2:
            raise OSError(28, "No space left on device")
        real(log, key, amount)

    monkeypatch.setattr(spend_log, "reserved", second_fails)
    report = pipeline(tmp_path, stub, max_run_spend_usd=10).run(lambda: task("a"), run_id="r")
    (row,) = journal(report)  # not `launch_failed`, which the queue would launch again
    assert row["stop"] == "invalid_output" and row["rounds"] == 1 and row["cost_usd"] == pytest.approx(0.5)
    assert "Input should be a valid integer" in row["reason"]
    assert row["reason"].endswith("no later round launches: the run's spend log could not be written: [Errno 28] No space left on device")
    assert len(stub.launches) == 1 and report.summary["run_spent_usd"] == pytest.approx(0.5)

    # A first round whose reservation is not written launches nothing: `launch_failed`.
    def full(log, key, amount):
        raise OSError(28, "No space left on device")

    monkeypatch.setattr(spend_log, "reserved", full)
    stub = StubAgent({"count": writes({"n": 1})})
    first = pipeline(tmp_path / "first", stub, max_run_spend_usd=10, retry_wait_s=0)
    report = first.run(lambda: count(max_budget_usd=2, retries=0)("a"), run_id="r")
    assert {row["stop"] for row in journal(report)} == {"launch_failed"} and stub.launches == []


def test_no_later_hop_launches_once_the_run_spent_its_cap(tmp_path):
    chain = {"tasks": {"count": {"fallbacks": [{"agent": "claude", "model": "m2"}]}}}
    stub = StubAgent({"count": lambda launch: writes({"n": 1}, stop=Stop.ERROR, cost_usd=2)})
    report = pipeline(tmp_path, stub, chain, max_run_spend_usd=2).run(lambda: count(max_budget_usd=2, retries=0)("a"), run_id="r")
    (row,) = journal(report)
    assert [hop["route"].split()[1] for hop in row["hops"]] == ["1/2"] and row["stop"] == "error"
    assert "no later hop launches: 2 USD of the run, max_run_spend_usd 2" in row["reason"]


async def three(task):
    for unit in ("a", "b", "c"):
        try:
            await task(unit)
        except TaskDeferred:
            pass


def test_a_task_that_would_start_after_the_run_spent_its_cap_is_deferred_and_runs_on_a_resume(tmp_path):
    stub = StubAgent({"count": costs(2.0)})
    task = count(max_budget_usd=2)
    report = pipeline(tmp_path, stub, max_run_spend_usd=3).run(three, task, run_id="r")
    # a reserves 2 and spends it; b reserves the 1 left and spends it; c finds the run spent out.
    assert [s.launch.limits.max_budget_usd for s in stub.launches] == [2, 1]
    assert [r["key"] for r in journal(report)] == ["count-a", "count-b"] and report.summary["deferred"] == ["count-c"]
    assert report.results["count-c"].cause is not None and report.results["count-c"].cause.cause == "run_spend"
    assert "the run spent its run spend cap (3 USD of the run, max_run_spend_usd 3)" in report.results["count-c"].reason
    (deferred,) = [json.loads(line) for line in (report.run_dir / "deferred.jsonl").read_text().splitlines()]
    assert deferred["key"] == "count-c" and deferred["cause"] == {"cause": "run_spend"}
    assert report.summary["run_spent_usd"] == pytest.approx(3)
    assert json.loads((report.run_dir / "run.json").read_text())["max_run_spend_usd"] == 3
    assert Monitor(tmp_path / "runs").plan("r")["run_spend"] == {"max_run_spend_usd": 3, "spent_usd": pytest.approx(3), "unknown_usd": 0}
    # The same cap on a resume: the earlier invocation spent it, so c is deferred again.
    again = pipeline(tmp_path, stub, max_run_spend_usd=3).run(three, task, run_id="r", resume=True)
    assert again.summary["deferred"] == ["count-c"] and len(stub.launches) == 2
    # A larger cap: c runs, under what is left of it.
    more = pipeline(tmp_path, stub, max_run_spend_usd=4).run(three, task, run_id="r", resume=True)
    assert more.ok and more.summary["deferred"] == [] and stub.launches[-1].launch.limits.max_budget_usd == pytest.approx(1)
    assert more.summary["run_spent_usd"] == pytest.approx(4)


tallied: list[str] = []


@python_task
def tally(unit: str) -> str:
    tallied.append(unit)
    return unit


def test_a_python_task_that_would_start_after_the_run_spent_its_cap_is_deferred(tmp_path):
    tallied.clear()

    async def flow():
        await count(max_budget_usd=2)("a")  # spends the whole cap
        try:
            await tally("x")
        except TaskDeferred:
            pass

    report = pipeline(tmp_path, StubAgent({"count": costs(2.0)}), max_run_spend_usd=2).run(flow, run_id="r")
    assert tallied == [] and report.summary["deferred"] == ["python:tally-x"]
    assert report.results["python:tally-x"].cause is not None and report.results["python:tally-x"].cause.cause == "run_spend"


def test_a_resume_counts_a_launch_the_earlier_invocation_s_end_cut_at_its_reservation(tmp_path):
    stub = StubAgent({"count": costs(1.0)})
    task = count(max_budget_usd=2)
    first = pipeline(tmp_path, stub, max_run_spend_usd=10).run(lambda: task("a"), run_id="r")
    log = first.run_dir / "spend.jsonl"
    assert [{k: v for k, v in r.items() if k != "at"} for r in rows_of(log)] == [
        {"key": "count-a", "reserved": 2},
        {"key": "count-a", "charged": 1.0, "billing": "metered", "billing_from": "agent"},
    ]
    with log.open("a") as f:  # a launch of task x reserved, and the invocation ended before it was charged
        f.write(json.dumps({"key": "count-x", "reserved": 2.5, "at": ""}) + "\n")
    again = pipeline(tmp_path, stub, max_run_spend_usd=10).run(lambda: task("a"), run_id="r", resume=True)
    assert again.summary["run_spent_usd"] == pytest.approx(3.5)
    assert {k: v for k, v in rows_of(log)[-1].items() if k != "at"} == {"key": "count-x", "charged": 2.5, "unknown": True}


def test_a_resume_whose_charges_a_full_disk_cut_leaves_the_rest_for_the_next_one(tmp_path, monkeypatch):
    """Two reservations of one task that no charge settles (a charge a full disk refused while the
    run went on leaves a reservation open): a resume that writes only the first of its charges
    leaves the next resume to count the other one, at its own amount, so every reservation is
    counted once."""
    log = tmp_path / "spend.jsonl"
    spend_log.reserved(log, "k", 1.0)
    spend_log.reserved(log, "k", 2.0)
    found = spend_log.read(log)
    assert found.open == [("k", 1.0), ("k", 2.0)]
    real = spend_log.append_lines

    def first_only(path, rows, **kwargs):
        real(path, rows[:1], **kwargs)
        raise OSError(28, "No space left on device")

    monkeypatch.setattr(spend_log, "append_lines", first_only)
    with pytest.raises(OSError):
        spend_log.charge_open(log, found)
    monkeypatch.setattr(spend_log, "append_lines", real)
    again = spend_log.read(log)
    assert again.spent + sum(amount for _, amount in again.open) == pytest.approx(3.0)
    assert spend_log.charge_open(log, again).spent == pytest.approx(3.0)


def test_a_resume_that_cannot_charge_a_cut_launch_runs_no_task(tmp_path, monkeypatch):
    stub = StubAgent({"count": costs(1.0)})
    task = count(max_budget_usd=2)
    first = pipeline(tmp_path, stub, max_run_spend_usd=10).run(lambda: task("a"), run_id="r")
    log = first.run_dir / "spend.jsonl"
    with log.open("a") as f:  # count-b reserved 2.5, and the end of the invocation cut its launch
        f.write(json.dumps({"key": "count-b", "reserved": 2.5, "at": ""}) + "\n")
    before = log.read_text()

    def full(log, found):
        raise OSError(28, "No space left on device")

    with monkeypatch.context() as m:  # a full disk as the next invocation, with no cap, opens the run
        m.setattr(spend_log, "charge_open", full)
        with pytest.raises(ContraagentError, match=r"spend\.jsonl.*1 launch an earlier invocation's end cut.*No space left"):
            pipeline(tmp_path, stub).run(lambda: [task("a"), task("b")], run_id="r", resume=True)
    assert len(stub.launches) == 1 and log.read_text() == before  # no task ran, and the log is as it was
    again = pipeline(tmp_path, stub, max_run_spend_usd=10).run(lambda: [task("a"), task("b")], run_id="r", resume=True)
    assert again.summary["run_spent_usd"] == pytest.approx(1 + 2.5 + 1)  # the cut launch is counted, once
    third = pipeline(tmp_path, stub, max_run_spend_usd=10).run(lambda: [task("a"), task("b")], run_id="r", resume=True)
    assert third.summary["run_spent_usd"] == pytest.approx(1 + 2.5 + 1)


def units(task, *names):
    """A flow that awaits `task` of each unit in turn, and goes on past a deferral."""

    async def flow():
        for unit in names:
            try:
                await task(unit)
            except TaskDeferred:
                pass

    return flow


def test_a_chain_of_runs_that_resume_from_one_another_shares_one_run_spend_cap(tmp_path):
    """`r1` spends 1, and a launch the end of its invocation cut reserved 0.5; `r2`, resumed from
    `r1`, counts both, and spends 1; `r3`, resumed from `r2`, finds the chain spent its cap of 2.5,
    which no run reached alone, and defers its task (`run_spend`). `r4`, with a larger cap, runs
    it. Each run's spend log holds what the runs before it charged once, so what each reports is
    the chain's, and no charge counts twice."""
    stub = StubAgent({"count": costs(1.0)})
    task = count(max_budget_usd=2)
    first = pipeline(tmp_path, stub, max_run_spend_usd=2.5).run(units(task, "a"), run_id="r1")
    with (first.run_dir / "spend.jsonl").open("a") as f:  # a launch of task x reserved, and the end cut it
        f.write(json.dumps({"key": "count-x", "reserved": 0.5, "at": ""}) + "\n")
    second = pipeline(tmp_path, stub, max_run_spend_usd=2.5).run(units(task, "a", "b"), run_id="r2", resume_from="r1")
    third = pipeline(tmp_path, stub, max_run_spend_usd=2.5).run(units(task, "a", "b", "c"), run_id="r3", resume_from="r2")
    assert [launch.key for launch in stub.launches] == ["count-a", "count-b"]
    assert [r.summary["run_spent_usd"] for r in (first, second, third)] == [pytest.approx(1), pytest.approx(2.5), pytest.approx(2.5)]
    assert third.summary["deferred"] == ["count-c"] and third.results["count-c"].cause.cause == "run_spend"
    assert "the run spent its run spend cap (2.5 USD of the run, max_run_spend_usd 2.5)" in third.results["count-c"].reason
    # What each run launched itself stays below the cap: 1, then 1, then nothing.
    own = [sum(r.get("cost_usd") or 0 for r in journal(report) if not r.get("resumed_from")) for report in (first, second, third)]
    assert own == [pytest.approx(1), pytest.approx(1), 0]
    monitor = Monitor(tmp_path / "runs")
    assert monitor.plan("r3")["run_spend"] == {"max_run_spend_usd": 2.5, "spent_usd": pytest.approx(2.5), "unknown_usd": pytest.approx(0.5)}
    assert monitor.plan("r1")["run_spend"]["spent_usd"] == pytest.approx(1)  # the earlier run is left as it was
    charged = [r for r in rows_of(third.run_dir / "spend.jsonl") if "charged" in r]
    assert sorted((r["key"], r["charged"]) for r in charged) == [("count-a", 1.0), ("count-b", 1.0), ("count-x", 0.5)]
    # A later run of the chain under a larger cap goes on, under what is left of it.
    more = pipeline(tmp_path, stub, max_run_spend_usd=3.5).run(units(task, "a", "b", "c"), run_id="r4", resume_from="r3")
    assert more.ok and more.summary["deferred"] == [] and [launch.key for launch in stub.launches][-1] == "count-c"
    assert stub.launches[-1].launch.limits.max_budget_usd == pytest.approx(1) and more.summary["run_spent_usd"] == pytest.approx(3.5)
    assert monitor.plan("r4")["run_spend"]["spent_usd"] == pytest.approx(3.5)


# --- the runner: waiting, the first round, a cancel ----------------------------


class Priced(Backend):
    """A coding agent each of whose launches costs `cost` and records its cost cap."""

    drivable_model_chain = False

    def __init__(self, cost: float | None = 1.0):
        super().__init__()
        self.name = self.binary = "claude"
        self.cost = cost
        self.caps: list[float | None] = []

    def argv(self, launch):
        return ["claude"]

    def env(self, launch):
        return {}

    def run(self, launch):
        self.caps.append(launch.limits.max_budget_usd)
        return LaunchResult(label=launch.label, agent=self.name, stop=Stop.COMPLETED, ok=True, model=launch.model, cost_usd=self.cost)


def runner(tmp_path, agent: Backend, run_spend: RunSpend, router: Router | None = None, **rc) -> AgentRunner:
    cfg = {"k": KindConfig(agent=agent.name, model="m1", max_turns=2, timeout_s=10, max_budget_usd=2.0, retry_backoff_base=0.0, **rc)}
    made = AgentRunner(
        {agent.name: agent}, cfg, run_dir=tmp_path, adapter=TaskAdapter(), routers={"k": router} if router else {}, cwd=tmp_path
    )
    made._run_spend = run_spend
    return made


def in_thread(fn, *args) -> tuple[threading.Thread, list]:
    got: list = []
    thread = threading.Thread(target=lambda: got.append(fn(*args)), daemon=True)
    thread.start()
    return thread, got


def test_a_task_whose_first_round_waits_and_finds_the_run_spent_out_is_deferred_with_nothing_launched(tmp_path):
    run_spend = RunSpend(cap=2.0)
    run_spend.reserve("other", 2.0, never)  # another task's round holds all of it
    agent = Priced()
    retrying = RetryingRunner(runner(tmp_path, agent, run_spend, retries=2))
    thread, got = in_thread(retrying.run, Task("k", key="t"))
    thread.join(0.3)
    assert thread.is_alive() and agent.caps == []  # it waits to reserve, launching nothing
    run_spend.settle("other", 2.0)
    thread.join(5)
    (result,) = got
    assert result.stop == "deferred" and result.cause is not None and result.cause.cause == "run_spend" and agent.caps == []


def test_a_task_whose_first_round_waits_runs_under_what_is_left_once_the_other_is_settled(tmp_path):
    run_spend = RunSpend(cap=3.0)
    run_spend.reserve("other", 2.0, never)
    agent = Priced(cost=0.5)
    thread, got = in_thread(runner(tmp_path, agent, run_spend).run, Task("k", key="t"))
    thread.join(0.3)
    assert thread.is_alive()  # it needs 2, and 1 is free
    run_spend.settle("other", 1.5)
    thread.join(5)
    assert got[0].ok and agent.caps == [pytest.approx(1.5)] and run_spend.spent == pytest.approx(2.0)


def test_a_cancel_ends_the_wait_of_a_round_and_the_task_is_cancelled(tmp_path):
    run_spend = RunSpend(cap=2.0)
    run_spend.reserve("other", 2.0, never)
    agent = Priced()
    made = runner(tmp_path, agent, run_spend)
    task = Task("k", key="t")
    thread, got = in_thread(made.run, task)
    thread.join(0.3)
    assert thread.is_alive()
    made.cancel(task)
    thread.join(5)
    assert got[0].stop == "cancelled" and got[0].cause is None and agent.caps == [] and run_spend.held == {"other": 2.0}


def test_the_queue_is_told_to_defer_a_task_once_the_run_spent_its_cap(tmp_path):
    run_spend = RunSpend(cap=1.0)
    made = runner(tmp_path, Priced(), run_spend)
    assert made.deferral(Task("k", key="t")) is None
    run_spend.settle("other", 1.0)
    deferral = made.deferral(Task("k", key="t"))
    assert deferral is not None and deferral.cause.cause == "run_spend"
    assert deferral.reason == "the run spent its run spend cap (1 USD of the run, max_run_spend_usd 1)"


def test_a_walk_that_finds_the_run_spent_out_before_a_hop_ends_on_the_hop_that_ran(tmp_path):
    run_spend = RunSpend(cap=1.0)

    class Failing(Priced):
        def run(self, launch):
            self.caps.append(launch.limits.max_budget_usd)
            return LaunchResult(label=launch.label, agent=self.name, stop=Stop.ERROR, ok=False, model=launch.model, cost_usd=1.0)

    agent = Failing()
    chain = Router(Route("claude", "m1"), (Route("claude", "m2"),))
    result = runner(tmp_path, agent, run_spend, chain).run(Task("k", key="t"))
    assert result.stop == "error" and agent.caps == [1.0] and len(result.hops) == 1
    assert result.reason.endswith("no later hop launches: 1 USD of the run, max_run_spend_usd 1")


class RefusedPrimary:
    """Credential rests in which the credential of the chain's first route was refused."""

    def rests(self, name, kind="", account=None, agent="", model=""):
        return [Rest(credential=name, stop="auth_failed", agent=agent, model=model)] if model == "m1" else []

    def resting_members(self, *args, **kwargs):
        return set()

    def observe(self, reading):
        return None

    def refuse(self, name, agent, model):
        return None


def test_a_task_deferred_for_the_run_spend_cap_keeps_the_hops_it_passed_over(tmp_path):
    run_spend = RunSpend(cap=2.0)
    run_spend.reserve("other", 2.0, never)  # the run is not spent out as the walk begins
    agent = Priced()
    made = runner(tmp_path, agent, run_spend, Router(Route("claude", "m1"), (Route("claude", "m2"),)))
    made.rests = RefusedPrimary()  # pyright: ignore[reportAttributeAccessIssue]
    thread, got = in_thread(made.run, Task("k", key="t"))
    thread.join(0.3)
    assert thread.is_alive()  # passed over m1, it waits to reserve for m2
    run_spend.settle("other", 2.0)
    thread.join(5)
    (result,) = got
    assert result.stop == "deferred" and result.cause is not None and result.cause.cause == "run_spend" and agent.caps == []
    assert [(hop.route, hop.stop) for hop in result.skipped_hops] == [("hop 1/2 claude/m1", "auth_failed")]


class Turns(Priced):
    """A coding agent each of whose launches stops on its turn cap."""

    def run(self, launch):
        self.caps.append(launch.limits.max_budget_usd)
        return LaunchResult(label=launch.label, agent=self.name, stop=Stop.MAX_TURNS, ok=False, model=launch.model, cost_usd=self.cost)


def test_a_later_round_whose_notices_cannot_be_read_gives_its_reservation_back(tmp_path, monkeypatch):
    run_spend = RunSpend(cap=10.0, log=tmp_path / "spend.jsonl")
    made = runner(tmp_path, Turns(cost=0.5), run_spend, max_continuations=1)
    real = notices.take

    def take(log, session, point):
        if point == "resume":
            raise RuntimeError("the notices do not read")
        return real(log, session, point)

    monkeypatch.setattr(notices, "take", take)
    with pytest.raises(RuntimeError, match="do not read"):
        made.run(Task("k", key="t"))
    assert run_spend.held == {} and run_spend.spent == pytest.approx(0.5)
    assert spend_log.read(run_spend.log).open == []  # a resume does not count the round that never launched


class Raising(Priced):
    """A coding agent whose launch raises once its process ran."""

    def run(self, launch):
        self.caps.append(launch.limits.max_budget_usd)
        raise RuntimeError("the transcript does not read")


def test_a_round_whose_coding_agent_raised_is_charged_its_reservation(tmp_path):
    run_spend = RunSpend(cap=10.0, log=tmp_path / "spend.jsonl")
    made = runner(tmp_path, Raising(), run_spend)
    spend = Spend()
    with spending(spend), pytest.raises(RuntimeError):
        made.run(Task("k", key="t"))
    assert run_spend.held == {} and run_spend.spent == pytest.approx(2.0)  # its cost is not known: at most its reservation
    assert spend.spent == pytest.approx(2.0)  # and the task the cost cap it ran under, its reservation
    assert [{k: v for k, v in r.items() if k != "at"} for r in rows_of(run_spend.log)] == [
        {"key": "t", "reserved": 2.0},
        {"key": "t", "charged": 2.0, "unknown": True},
    ]
    uncapped = RunSpend()  # with no cap the round held nothing: it is charged nothing
    with pytest.raises(RuntimeError):
        runner(tmp_path, Raising(), uncapped).run(Task("k", key="u"))
    assert uncapped.spent == 0


def test_a_round_whose_coding_agent_reported_no_cost_is_charged_its_reservation(tmp_path):
    # As a Claude Code launch killed before its `result`: the round's cost is not known, not 0.
    run_spend = RunSpend(cap=10.0, log=tmp_path / "spend.jsonl")
    spend = Spend()
    with spending(spend):
        result = runner(tmp_path, Priced(cost=None), run_spend).run(Task("k", key="t"))
    assert run_spend.spent == pytest.approx(2.0) and spend.spent == pytest.approx(2.0)
    assert [{k: v for k, v in r.items() if k != "at"} for r in rows_of(run_spend.log)] == [
        {"key": "t", "reserved": 2.0},
        {"key": "t", "charged": 2.0, "unknown": True},
    ]
    assert spend_log.read(run_spend.log).unknown == pytest.approx(2.0)
    o = result.launch_result
    assert o is not None and o.cost_usd is None and o.cost_unknown == 1
    assert [(h.cost_usd, h.cost_unknown) for h in result.hops] == [(None, 1)]
    uncapped = RunSpend(log=tmp_path / "uncapped.jsonl")  # with no cap the round held nothing: it is charged 0
    runner(tmp_path, Priced(cost=None), uncapped).run(Task("k", key="u"))
    assert uncapped.spent == 0
    assert [{k: v for k, v in r.items() if k != "at"} for r in rows_of(uncapped.log)] == [{"key": "u", "charged": 0.0, "unknown": True}]


class NotSpawned(Backend):
    """A coding agent whose launches go through `run_process`, which refuses them before any
    process starts while the run is stopping."""

    drivable_model_chain = False

    def __init__(self) -> None:
        super().__init__()
        self.name = self.binary = "claude"
        self.started = 0

    def argv(self, launch):
        return [sys.executable, "-c", "pass"]

    def env(self, launch):
        return {}

    def run(self, launch):
        process.run_process(self.argv(launch), {}, launch)
        self.started += 1
        raise AssertionError("the run is stopping: no process starts")


def test_a_round_whose_launch_started_no_process_is_charged_nothing(tmp_path):
    # A launch refused before its process started ran nothing: a known 0, not its reservation.
    run_spend = RunSpend(cap=10.0, log=tmp_path / "spend.jsonl")
    spend = Spend(run=run_spend, key="t")
    launch = Launch(prompt="p", cwd=str(tmp_path), limits=Limits(max_budget_usd=4.0))
    agent = NotSpawned()
    live_processes.refuse_launches()
    try:
        with pytest.raises(process.NotStarted):
            run_checked(agent, launch, [], 0, spend=spend)
    finally:
        live_processes.allow_launches()
    assert agent.started == 0 and run_spend.held == {} and run_spend.spent == 0 and spend.spent == 0
    assert [{k: v for k, v in r.items() if k != "at"} for r in rows_of(run_spend.log)] == [
        {"key": "t", "reserved": 4.0},
        {"key": "t", "charged": 0.0},
    ]
    assert spend_log.read(run_spend.log).spent == 0


def test_once_the_run_is_stopping_no_later_hop_and_no_fresh_attempt_launches_and_a_refused_launch_costs_nothing(tmp_path):
    # Claude Code's own `run`: a launch refused before its process started is `launch_failed`, of cost 0.
    bindir = tmp_path / "bin"
    bindir.mkdir()
    script = bindir / "claude"
    script.write_text(f"#!{sys.executable}\nimport sys; sys.exit(1)\n")
    script.chmod(0o755)
    agent = ClaudeBackend(base_env={"PATH": f"{bindir}{os.pathsep}{os.environ.get('PATH', '')}"})
    run_spend = RunSpend(cap=100.0, log=tmp_path / "spend.jsonl")
    router = Router(Route("claude", "m1"), (Route("claude", "m2"),))
    live_processes.refuse_launches()
    try:
        result = RetryingRunner(runner(tmp_path, agent, run_spend, router=router, retries=2)).run(Task("k", key="t"))
    finally:
        live_processes.allow_launches()
    assert result.stop == Stop.LAUNCH_FAILED.value and not result.retryable
    assert len(result.hops) == 1  # one launch: no later hop, no fresh attempt
    charged = [r for r in rows_of(run_spend.log) if "charged" in r]
    assert [(r["charged"], r.get("unknown", False)) for r in charged] == [(0.0, False)]
    assert run_spend.spent == 0 and result.launch_result is not None and result.launch_result.cost_usd == 0


# --- the config and the refusals --------------------------------------------


@pytest.mark.parametrize("value", [0, -1, True, "1", float("inf")])
def test_a_run_spend_cap_that_is_no_amount_above_0_is_refused(value):
    errors: list[str] = []
    assert PipelineConfig({"run": {"max_run_spend_usd": value}}).run_table(errors)["max_run_spend_usd"] is None
    assert len(errors) == 1 and "[run].max_run_spend_usd" in errors[0]


def test_the_run_table_holds_the_cap():
    assert PipelineConfig({"run": {"max_run_spend_usd": 5}}).run_table()["max_run_spend_usd"] == 5
    assert PipelineConfig().run_table()["max_run_spend_usd"] is None
    with pytest.raises(ConfigError, match=r"unknown keys 'max_run_spend' \(did you mean max_run_spend_usd\?\)"):
        PipelineConfig({"run": {"max_run_spend": 5}}).run_table()
    with pytest.raises(ConfigError, match=r"'max_run_spend_usd' \(moved to the run table, \[run\]\)"):
        PipelineConfig({"defaults": {"max_run_spend_usd": 5}}).defaults()


def test_routing_refuses_a_coding_agent_that_reports_no_cost_for_every_kind_under_a_run_spend_cap():
    config = PipelineConfig(
        {
            "run": {"max_run_spend_usd": 5},
            "defaults": {"agent": "claude"},
            "tasks": {"w": {"fallbacks": [{"agent": "codex", "model": "gpt-y"}]}},
        }
    )
    backends = {"claude": ClaudeBackend(), "omp": OmpBackend(), "codex": CodexBackend()}
    declared = {"w": {**BUDGET, "max_budget_usd": 1}}
    with pytest.raises(RoutingError, match=r"w hop 2/2 codex/gpt-y: the run caps its spend \(max_run_spend_usd 5\), and codex reports"):
        RoutingPlan.build(config, ["w"], backends, declared=declared)
    unchecked = PipelineConfig({"defaults": {"agent": "claude"}, "tasks": {"w": {"fallbacks": [{"agent": "codex", "model": "gpt-y"}]}}})
    RoutingPlan.build(unchecked, ["w"], backends, declared=declared)  # no cap: every hop is fine


def test_routing_refuses_a_metered_route_that_reports_a_cost_of_0_for_every_kind_under_a_run_spend_cap(tmp_path):
    """opencode on a model its catalogue prices at 0 for the key it stores (`priced_by_login`):
    the kind's own route, and the route of a task call that names such a credential."""
    backend, _ = priced_by_login(tmp_path, stored="api")
    credentials = {"key": {"type": "api_key", "provider": "openai", "key": "env:K"}}
    defaults = {"agent": "opencode", "model": "openai/gpt-5.6-luna"}
    declared = {"w": {**BUDGET, "max_budget_usd": 1}}
    refusal = (
        f"the run caps its spend (max_run_spend_usd 5), and {ZERO_COST}; ambient is charged for each call, so what a call cost is not known"
    )
    ambient = PipelineConfig({"run": {"max_run_spend_usd": 5}, "defaults": defaults, "credentials": credentials})
    with pytest.raises(RoutingError) as raised:
        RoutingPlan.build(ambient, ["w"], {"opencode": backend}, declared=declared)
    assert raised.value.errors == [f"w hop 1/1 opencode/openai/gpt-5.6-luna: {refusal}"]
    keyed = PipelineConfig({"run": {"max_run_spend_usd": 5}, "defaults": {**defaults, "credential": "key"}, "credentials": credentials})
    plan = RoutingPlan.build(keyed, ["w"], {"opencode": backend}, declared=declared)  # an OpenAI key: the list price
    assert plan.call_problems("w", "key") == []
    assert plan.call_problems("w", "ambient") == [f"hop 1/1 opencode/openai/gpt-5.6-luna: {refusal}"]


#: A config whose kinds run on a subscription: a flat-rate login, charged no money for a call.
FLAT = {"credentials": {"plan": {"type": "subscription"}}, "defaults": {"credential": "plan"}}


@pytest.mark.parametrize("cap", [{"max_budget_usd": 0.5}, {"max_spend_usd": 0.5}, {}])
def test_a_kind_on_a_flat_rate_login_runs_under_every_money_cap_and_its_spend_stays_0(tmp_path, cap):
    """A launch on a subscription costs 0: under a run spend cap, a kind with a cost cap, a spend
    cap or neither is accepted; its round reserves 0 and runs under no cost cap; what the coding
    agent reported, more than every cap, is its list-price estimate, apart from the cost."""
    stub = StubAgent({"count": writes({"n": 1}, cost_usd=2.0)})
    report = pipeline(tmp_path, stub, FLAT, max_run_spend_usd=1).run(lambda: count(**cap)("a"), run_id="r")
    assert report.ok
    (launch,) = stub.launches
    assert launch.launch.limits.max_budget_usd is None and "may spend at most" not in launch.launch.prompt
    (row,) = journal(report)
    assert (row["cost_usd"], row["cost_unknown"], row["list_price_usd"]) == (0.0, 0, 2.0)
    assert (row["hops"][0]["cost_usd"], row["hops"][0]["list_price_usd"]) == (0.0, 2.0)
    assert (report.summary["run_spent_usd"], report.summary["cost_usd"], report.summary["list_price_usd"]) == (0.0, 0.0, 2.0)
    rows = [json.loads(line) for line in (report.run_dir / "spend.jsonl").read_text().splitlines()]
    assert [(r.get("reserved"), r.get("charged")) for r in rows] == [(0.0, None), (None, 0.0)]
    (launched,) = [json.loads(line) for line in (report.run_dir / "launches.jsonl").read_text().splitlines()]
    assert (launched["cost_usd"], launched["list_price_usd"]) == (0.0, 2.0)
    assert (launched["billing"], launched["billing_from"], row["hops"][0]["billing"]) == ("flat-rate", "agent", "flat-rate")
    assert Monitor(tmp_path / "runs").runs()[0]["list_price_usd"] == 2.0


def test_a_kind_whose_hops_are_metered_and_flat_rate_counts_only_the_metered_cost(tmp_path):
    """A metered hop's 429 fails the task over to a subscription: the run is charged the first
    hop's cost, and the second's report is its estimate."""
    stub = StubAgent({"count": [writes(None, stop=Stop.RATE_LIMITED, cost_usd=0.25), writes({"n": 1}, cost_usd=0.75)]})
    config = {
        "credentials": FLAT["credentials"],
        "tasks": {"count": {"fallbacks": [{"agent": "claude", "model": "m", "credential": "plan"}]}},
    }
    report = pipeline(tmp_path, stub, config, max_run_spend_usd=1).run(lambda: count(max_budget_usd=0.5)("a"), run_id="r")
    assert report.ok
    first, second = (s.launch.limits.max_budget_usd for s in stub.launches)
    assert first == 0.5 and second is None
    (row,) = journal(report)
    assert (row["cost_usd"], row["list_price_usd"]) == (0.25, 0.75) and report.summary["run_spent_usd"] == 0.25


def test_each_hop_its_launch_row_its_charge_and_the_monitor_record_its_billing_and_where_it_came_from(tmp_path):
    """A host declared metered fails over to a subscription that the coding agent takes for a
    flat-rate login: each hop says which it was and whether a table declared it, and so do the
    monitor's hops and each round's `charged` row of the spend log, with no cap of money, so a
    cost of 0 shows why it is 0. The attempt's launch row, both hops folded, says neither."""
    stub = StubAgent({"count": [writes(None, stop=Stop.RATE_LIMITED, cost_usd=0.25), writes({"n": 1}, cost_usd=0.75)]})
    config = {
        "credentials": {"host": {"type": "ambient", "billing": "metered"}, **FLAT["credentials"]},
        "defaults": {"credential": "host"},
        "tasks": {"count": {"fallbacks": [{"agent": "claude", "model": "m", "credential": "plan"}]}},
    }
    report = pipeline(tmp_path, stub, config).run(lambda: count()("a"), run_id="r")
    assert report.ok
    billed = [("metered", "declared", 0.25), ("flat-rate", "agent", 0.0)]
    (row,) = journal(report)
    assert [(h["billing"], h["billing_from"], h["cost_usd"]) for h in row["hops"]] == billed
    (launched,) = [json.loads(line) for line in (report.run_dir / "launches.jsonl").read_text().splitlines()]
    assert (launched["billing"], launched["billing_from"], launched["cost_usd"]) == (None, None, 0.25)  # the attempt's, billed apart
    (shown,) = Monitor(tmp_path / "runs").task_detail("r", row["key"])["rows"]
    assert [(h["billing"], h["billing_from"], h["cost_usd"]) for h in shown["hops"]] == billed
    charges = [json.loads(line) for line in (report.run_dir / "spend.jsonl").read_text().splitlines()]
    assert [(c["billing"], c["billing_from"], c["charged"]) for c in charges] == billed
    assert all(SpendLogRow.model_validate(c) for c in charges)


def test_a_kind_with_no_cost_cap_is_refused_under_a_run_spend_cap_on_a_metered_route(tmp_path):
    with pytest.raises(RoutingError, match="w hop 1/1 claude: .* and the kind has neither max_spend_usd nor max_budget_usd") as raised:
        RoutingPlan.build(PipelineConfig({"run": {"max_run_spend_usd": 5}}), ["w"], {"claude": ClaudeBackend()}, declared={"w": BUDGET})
    assert "one at a time" in str(raised.value)
    RoutingPlan.build(
        PipelineConfig({"run": {"max_run_spend_usd": 5}}),
        ["w"],
        {"claude": ClaudeBackend()},
        declared={"w": {**BUDGET, "max_spend_usd": 2}},
    )
    task = count()
    stub = StubAgent()
    report = Pipeline({"run": {"max_run_spend_usd": 5}}, backends=stub.backends(), cwd=tmp_path).check(lambda: task("a"))
    assert not report.ok and any("count hop 1/1" in e and "neither max_spend_usd nor max_budget_usd" in e for e in report.errors)
    assert (
        Pipeline({"run": {"max_run_spend_usd": 5}}, backends=stub.backends(), cwd=tmp_path).check(lambda: count(max_budget_usd=1)("a")).ok
    )
    with pytest.raises(RoutingError, match="count hop 1/1 .* neither max_spend_usd nor max_budget_usd"):
        Pipeline({"run": {"max_run_spend_usd": 5}}, backends=stub.backends(), runs_dir=tmp_path / "runs", cwd=tmp_path).run(
            lambda: task("a"), run_id="r"
        )
    assert stub.launches == []
