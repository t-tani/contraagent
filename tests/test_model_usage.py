"""What each model was used for: every hop records its own tokens, cost and time, and the
monitor sums them per model (`Plan.models`)."""

import threading

from contraagent import OtherModel, Task
from contraagent._internal.execution.journal import Journal
from contraagent._internal.monitor.aggregate import model_usage
from contraagent.backends import Backend, CallUsage, LaunchResult, Stop
from contraagent.config import KindConfig, Route
from contraagent.engine import AgentRunner, Router, TaskAdapter


class Agent(Backend):
    """Answers per model: `m1` is rate limited after spending, `m2` completes."""

    drivable_model_chain = False

    def __init__(self, name):
        super().__init__()
        self.name = self.binary = name
        self._lock = threading.Lock()

    def argv(self, launch):
        return [self.name]

    def env(self, launch):
        return {}

    def run(self, launch):
        limited = launch.model == "m1"
        result = LaunchResult(
            label=launch.label,
            agent=self.name,
            stop=Stop.RATE_LIMITED if limited else Stop.COMPLETED,
            ok=not limited,
            model=launch.model,
            wall_s=2.0 if limited else 5.0,
            cost_usd=0.01 if limited else 0.04,
        )
        size = 100 if limited else 1000
        result.usage.calls = [CallUsage(launch.model, size, 10 * size, size // 2, size // 10)]
        result.usage.output_total = size // 10
        return result


def test_each_hop_of_a_failover_keeps_its_own_spend(tmp_path):
    router = Router(Route("claude", "m1"), (Route("omp", "m2"),), probe_interval_s=900)
    runner = AgentRunner(
        {"claude": Agent("claude"), "omp": Agent("omp")},
        {"k": KindConfig(agent="claude", model="m1", max_turns=3, timeout_s=10)},
        run_dir=tmp_path,
        adapter=TaskAdapter(),
        routers={"k": router},
        cwd=tmp_path,
    )
    result = runner.run(Task("k", key="t"))
    assert result.ok
    first, second = result.hops
    assert (first.agent, first.model, second.agent, second.model) == ("claude", "m1", "omp", "m2")
    assert first.usage is not None and first.usage.model_dump(exclude_unset=True) == {
        "input": 100,
        "output": 10,
        "cache_read": 1000,
        "cache_creation": 50,
        "calls": 1,
        "peak_context": 1150,
        "context_window": None,
    }
    assert second.usage is not None and second.usage.model_dump(exclude_unset=True) == {
        "input": 1000,
        "output": 100,
        "cache_read": 10000,
        "cache_creation": 500,
        "calls": 1,
        "peak_context": 11500,
        "context_window": None,
    }
    assert (first.cost_usd, second.cost_usd) == (0.01, 0.04)

    journal = Journal(tmp_path / "journal.jsonl", tmp_path / "launches.jsonl", run_id="r", run_group="r", unit_of=lambda t: t.unit)
    row = journal.append(result).model_dump()
    assert row["usage"]["input"] == 1100  # the attempt holds both hops' tokens
    assert row["usage"]["peak_context"] == 11500  # and the larger of their peak contexts
    models = model_usage([row])
    assert [(m["agent"], m["model"]) for m in models] == [("claude", "m1"), ("omp", "m2")]
    assert [(m["sessions"], m["input"], m["cache_read"], m["output"], m["calls"]) for m in models] == [
        (1, 100, 1000, 10, 1),
        (1, 1000, 10000, 100, 1),
    ]
    assert [m["cost_usd"] for m in models] == [0.01, 0.04]
    assert [m["wall_s"] for m in models] == [2.0, 5.0]
    assert [m["peak_context"] for m in models] == [1150, 11500]


def test_the_summary_is_in_first_use_order_and_leaves_python_rows_and_unlaunched_hops_out():
    def hop(agent, model, *, cost=None, wall=1.0, usage=None):
        return {"agent": agent, "model": model, "cost_usd": cost, "wall_s": wall, "usage": usage}

    rows = [
        {"executor": "agent", "agent": "omp", "hops": [hop("omp", "glm", wall=3.0, usage={"input": 5, "calls": 1})]},
        {"executor": "python", "agent": "", "hops": []},
        {"executor": "agent", "agent": "claude", "hops": [hop("claude", "haiku", cost=0.5, wall=2.0, usage={"output": 7, "calls": 2})]},
        {"executor": "agent", "agent": "omp", "hops": [hop("omp", "glm", cost=0.25, wall=1.0, usage={"input": 1, "calls": 1})]},
        # a row of one hop with no tokens of its own: the row's are the hop's
        {"executor": "agent", "agent": "claude", "hops": [{"model": "haiku", "wall_s": 1.0}], "usage": {"input": 9, "calls": 1}},
        # refused before a launch: no hop, nothing counted
        {"executor": "agent", "agent": "claude", "model": "haiku", "hops": []},
    ]
    models = model_usage(rows)
    assert [(m["agent"], m["model"]) for m in models] == [("omp", "glm"), ("claude", "haiku")]
    glm, haiku = models
    assert (glm["sessions"], glm["input"], glm["calls"], glm["cost_usd"], glm["wall_s"]) == (2, 6, 2, 0.25, 4.0)
    assert [haiku[k] for k in ("sessions", "input", "output", "calls", "cost_usd", "wall_s")] == [2, 9, 7, 3, 0.5, 3.0]
    assert model_usage([{"executor": "agent", "hops": [hop("claude", "x")]}])[0]["cost_usd"] is None  # no cost reported: none


def test_a_hop_s_spend_on_other_models_counts_on_each_of_them():
    hop = {
        "agent": "claude", "model": "big", "cost_usd": 0.1, "wall_s": 4.0, "usage": {"input": 10, "output": 5, "calls": 2},
        "other_models": {"small": {"cost_usd": 0.03, "input": 1200, "output": 100, "cache_read": 0, "cache_creation": 0}},
    }  # fmt: skip
    models = model_usage([{"executor": "agent", "hops": [hop]}, {"executor": "agent", "hops": [hop]}])
    assert [(m["model"], m["sessions"], m["input"], m["output"], m["calls"], m["cost_usd"], m["wall_s"]) for m in models] == [
        ("big", 2, 20, 10, 4, 0.14, 8.0),  # the hop's cost less what it spent on the other model
        ("small", 0, 2400, 200, 0, 0.06, 0.0),  # called by the sessions on `big`: no session, no time
    ]
    assert [m["peak_context"] for m in models] == [None, None]  # no hop reported one


def test_claude_code_s_model_usage_less_the_launch_s_own_model():
    from contraagent._internal.backends.claude.wire import other_models

    used = {
        "big-1": {"inputTokens": 8, "outputTokens": 900, "costUSD": 0.05},
        "small-1": {"inputTokens": 1200, "outputTokens": 100, "cacheReadInputTokens": 3, "costUSD": 0.01},
    }
    small = OtherModel(cost_usd=0.01, input=1200, output=100, cache_read=3, cache_creation=0)
    assert other_models(used, "big-1") == {"small-1": small}
    assert other_models(used, "big") == {"small-1": small}  # an alias: its own is the one that wrote the most
    assert other_models({"big-1": used["big-1"]}, "big-1") == {}
    assert other_models(None, "big-1") == {}


def test_the_rounds_of_a_session_hold_its_spend_on_other_models():
    from contraagent._internal.contracts.contract import fold_spend

    def launch(cost, small):
        return LaunchResult(label="t", cost_usd=cost, other_models={"small": OtherModel(cost_usd=small, input=10)})

    # A coding agent that reports each launch's own spend: the rounds add up.
    assert fold_spend(launch(0.1, 0.01), launch(0.2, 0.02), resumed=True).other_models == {"small": OtherModel(cost_usd=0.03, input=20)}
    # One that reports the session's so far: the last round's stands.
    folded = fold_spend(launch(0.1, 0.01), launch(0.3, 0.03), resumed=True, session_total=True)
    assert folded.other_models == {"small": OtherModel(cost_usd=0.03, input=10)}


def test_the_monitor_s_plan_carries_the_models(tmp_path):
    from pydantic import BaseModel

    from contraagent import Pipeline, agent_task
    from contraagent.config import PipelineConfig
    from contraagent.monitor import Monitor
    from contraagent.monitor.api import Plan
    from contraagent.testing import StubAgent, writes

    class Note(BaseModel):
        note: str

    note = agent_task("note", instructions="x", output=Note, table={"max_turns": 3, "timeout_s": 60, "agent": "claude", "model": "haiku"})
    stub = StubAgent({"note": writes({"note": "n"}, cost_usd=0.02)})
    pipeline = Pipeline(PipelineConfig({}), runs_dir=tmp_path, backends=stub.backends(), cwd=tmp_path)
    report = pipeline.run(lambda: [note(u) for u in "ab"], run_id="r")
    assert report.ok, report.failed
    plan = Plan.model_validate(Monitor(tmp_path).plan("r"))
    [m] = plan.models
    assert (m.agent, m.model, m.sessions, m.cost_usd) == ("claude", "haiku", 2, 0.04)


def test_claude_code_s_context_window_is_its_own_model_s():
    from contraagent._internal.backends.claude.wire import context_window

    used = {
        "big-1": {"outputTokens": 900, "contextWindow": 1_000_000},
        "small-1": {"outputTokens": 100, "contextWindow": 200_000},
    }
    assert context_window(used, "big-1") == 1_000_000
    assert context_window(used, "big") == 1_000_000  # an alias: its own is the one that wrote the most
    assert context_window(used, "small-1") == 200_000
    assert context_window({"big-1": {"outputTokens": 9}}, "big-1") is None  # a result that reports none
    assert context_window(None, "big-1") is None
