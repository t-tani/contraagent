"""Scenarios of the attempts of agent tasks, played on `RetryingRunner` and `AgentRunner` and
on the Lean specification.

    uv run python tests/lean/attempt_scenarios.py     # rewrites tests/lean/attempt_scenarios.jsonl

A scenario is a failover chain, what a kind gives its attempts, and some tasks that run one
after the other on the chain's breaker. Each task scripts its attempts, and each attempt its
rounds: how long the launch takes, which routes rest, what a launch on each route gives,
whether the task is cancelled during the launch, whether the run's stop begins during it
(`stop`, which lasts until the attempt ends), and what other tasks do to the breaker meanwhile.
A scenario may give the kind a spend cap (`spendCap`), which every attempt of a task shares,
and each scripted launch its cost. It may give the run a run spend cap
(`runSpendCap`), whose answers the script gives: whether the run spent its cap as each round
begins (`runSpent`), what each round's reservation is granted (`granted`: an amount, or None
when it finds the run spent out), and whether the run spent its cap as each attempt ends
(`runSpentAfter`); `lean/Conformance/Runner.lean` has the fields. `play`
plays one on the code with coding agents, credential rests and a run's escrow (`RunSpend`) that
answer from the script, and returns, for each task, the results the journal gets, the task's
result and the breaker's switches
(`lake exe contraagent-lean attempt`). `tests/lean/attempt_scenarios.jsonl` holds scenarios
(`scenarios`) with what the specification answers for each; `tests/test_lean_scenarios.py`
plays them on the code.
"""

from __future__ import annotations

import importlib.util
import logging
import random
import tempfile
from pathlib import Path
from typing import Any

from contraagent import Task, TaskResult
from contraagent._internal.backends import live_processes
from contraagent._internal.backends.launch import RunGrant, RunSpend
from contraagent._internal.dispatch.records import Rest, SafetyStop
from contraagent.backends import Backend, LaunchResult, QuotaRefusal, Stop
from contraagent.config import KindConfig, Route
from contraagent.engine import AgentRunner, RetryingRunner, Router, TaskAdapter

FILE = Path(__file__).with_name("attempt_scenarios.jsonl")
#: What `lake exe contraagent-lean` is asked to play.
WHAT = "attempt"
#: The scenarios of the committed file: `scenarios(SEED, COUNT)`.
SEED, COUNT = 20261123, 60

#: The stops a failover hop is for; none: every stop.
FOR_STOPS: tuple[list[str], ...] = ([], [], [], ["rate_limited"], ["error"], ["refused", "auth_failed"], ["rate_limited", "timeout"])
#: What a run not spent out has free in a scenario with a run spend cap, between the answers
#: its rounds script: more than every launch of a scenario costs.
PLENTY = 10_000

#: The stops a scripted launch ends on, the likelier first.
STOPS = ("completed", "completed", "completed", "rate_limited", "rate_limited", "error", "auth_failed", "refused", "timeout", "max_turns")


def _result(result: TaskResult) -> dict[str, Any]:
    """The fields of a result that the specification decides. The specification gives a task
    deferred for its rests the hops passed over and no cause, and one deferred for the run spend
    cap the cause `run_spend` beside its hops passed over."""
    rest = result.cause is not None and result.cause.cause == "rest"
    rests = result.cause.rests if result.cause is not None and rest else result.skipped_hops
    return {
        "ok": result.ok,
        "stop": result.stop,
        "route": result.route,
        "hops": [[hop.route, hop.stop, hop.cost_usd or 0] for hop in result.hops],
        "skipped": [[rest.route, "refused" if rest.stop else "quota"] for rest in rests],
        "cause": result.cause.cause if result.cause is not None and not rest else None,
    } | ({"question": result.question} if result.question is not None else {})


def play(scenario: dict[str, Any]) -> list[dict[str, Any]]:
    """Play `scenario` on a `RetryingRunner` over an `AgentRunner`: for each task, the results
    the journal got, the task's result, and the breaker's switches after it."""
    clock = [0]
    routes = [Route(r["agent"], r["model"], stops=tuple(r["stops"])) for r in scenario["routes"]]
    place = {r.model: i for i, r in enumerate(routes)}  # a route by its model, which no two share
    router = Router(routes[0], tuple(routes[1:]), probe_interval_s=scenario["probeIntervalS"], clock=lambda: clock[0])
    walk: dict[str, Any] = {"attempts": [], "attempt": 0, "rounds": [], "launched": 0, "task": None}  # the task and the attempt in play

    def script() -> dict[str, Any] | None:
        rounds = walk["rounds"]
        return rounds[walk["launched"]] if walk["launched"] < len(rounds) else None

    class Escrow(RunSpend):
        """The run's escrow, set to give what the script answers: before each round, spent out
        or not as the round scripts (`runSpent`), before an attempt's first round and as each
        round settles, for the round after it; at the round's reservation, what the round
        scripts it is granted (`granted`, `RunSpend.try_reserve`); and as an attempt ends,
        spent out or not as the attempt scripts (`runSpentAfter`). The run keeps a cap, so
        that each round reserves; one not spent out has `PLENTY` free. A round after those
        scripted finds the run not spent out and is granted what it needs, or `PLENTY`."""

        def spent_out_if(self, spent: bool) -> None:
            if scenario["runSpendCap"]:
                with self._changed:
                    self.cap = self.spent + (0 if spent else PLENTY)

        def begins(self, round_: dict[str, Any] | None) -> None:
            self.spent_out_if(round_ is not None and round_["runSpent"])

        def try_reserve(self, key: str, need: float | None) -> RunGrant:
            round_ = script()
            if scenario["runSpendCap"]:
                with self._changed:
                    granted = round_["granted"] if round_ is not None else PLENTY
                    self.cap = self.spent + (granted if granted is not None else 0)
            return super().try_reserve(key, need)

        def settle(self, key: str, cost: float | None, billing: Any = None) -> None:
            super().settle(key, cost, billing)
            self.begins(script())  # the next round of the attempt in play

    def attempt_script(number: int) -> dict[str, Any]:
        attempts = walk["attempts"]
        return attempts[number] if number < len(attempts) else {"wait": 0, "rounds": [], "runSpentAfter": False}

    escrow = Escrow()

    class Agent(Backend):
        """A coding agent whose launches end as the round in play says."""

        drivable_model_chain = False

        def __init__(self, name: str) -> None:
            super().__init__()
            self.name = self.binary = name

        def argv(self, launch: Any) -> list[str]:
            return [self.name]

        def env(self, launch: Any) -> dict[str, str]:
            return {}

        def run(self, launch: Any) -> LaunchResult:
            round_ = script()
            walk["launched"] += 1
            if round_ is None:
                return LaunchResult(label=launch.label, agent=self.name, stop=Stop.ERROR, ok=False, model=launch.model, cost_usd=0.0)
            given = round_["launch"][place[launch.model]]
            walk["asked"] = given["asked"]  # what `_unanswered` finds as the agent ends its turn
            clock[0] += round_["took"]
            for call in round_["meanwhile"]:  # other tasks, on the same breaker
                if call["op"] == "rate_limited":
                    router.rate_limited(routes[call["route"]], call["retryAfterS"], started=clock[0] - call["startedAgo"])
                elif call["op"] == "succeeded":
                    router.succeeded(routes[call["route"]], started=clock[0] - call["startedAgo"])
                else:
                    router.pick()
            if round_["cancel"]:
                runner.cancel(walk["task"])
            if round_["stop"]:  # the run's stop begins during the launch
                live_processes.refuse_launches()
            stop = Stop(given["stop"])
            return LaunchResult(
                label=launch.label,
                agent=self.name,
                stop=stop,
                ok=stop == Stop.COMPLETED,
                model=launch.model,
                exit_code=-15 if given["signalled"] else None,
                quota_refusal=QuotaRefusal(retry_after_s=given["retryAfterS"]) if stop == Stop.RATE_LIMITED else None,
                safety_stops=[SafetyStop(part="response")] if given["safetyStop"] else [],
                cost_usd=float(given["cost"]),
            )

    class Rests:
        """Credential rests that answer as the round in play says, by the route's model."""

        def rests(self, name: str, kind: str = "", account: Any = None, agent: str = "", model: str = "") -> list[Rest]:
            round_ = script()
            why = round_["rests"][place[model]] if round_ is not None else None
            if why is None:
                return []
            if why == "refused":
                return [Rest(credential=name, stop="auth_failed", agent=agent, model=model)]
            return [Rest(credential=name, rule="scripted")]

        def resting_members(self, *args: Any, **kwargs: Any) -> set[str]:
            return set()

        def observe(self, reading: Any) -> None:
            return None

        def refuse(self, name: str, agent: str, model: str) -> None:
            return None

    class Begun:
        """The runner, each of whose attempts begins after its script's wait and reads its
        script's rounds."""

        def config(self, task: Task) -> KindConfig:
            return runner.config(task)

        def run(self, task: Task) -> TaskResult:
            attempt = attempt_script(walk["attempt"])
            clock[0] += attempt["wait"]
            walk.update(rounds=attempt["rounds"], launched=0, task=task)
            escrow.begins(script())
            try:
                return runner.run(task)
            finally:
                walk["attempt"] += 1
                escrow.spent_out_if(attempt["runSpentAfter"])  # as the attempt ends
                live_processes.allow_launches()  # a stop lasts for the attempt it began in

    class Unhurried(RetryingRunner):
        """A fresh attempt follows at once."""

        backoff = staticmethod(lambda base, attempt: 0.0)

    kind = KindConfig(
        agent=routes[0].agent,
        model=routes[0].model,
        max_turns=3,
        timeout_s=10,
        retries=scenario["retries"],
        max_turns_growth=1.0 if scenario["sameTurnCap"] else 2.0,
        safety_stop_failover=("response",),
        max_spend_usd=scenario["spendCap"],
    )
    answers = []
    quiet = logging.getLogger("contraagent")
    level = quiet.level
    quiet.setLevel(logging.CRITICAL)  # each failover is a warning
    try:
        with tempfile.TemporaryDirectory() as run_dir:
            runner = AgentRunner(
                {name: Agent(name) for name in dict.fromkeys(r.agent for r in routes)},
                {"k": kind},
                run_dir=run_dir,
                adapter=TaskAdapter(),
                routers={"k": router},
                cwd=run_dir,
                rests=Rests(),  # pyright: ignore[reportArgumentType]
            )
            runner._run_spend = escrow
            runner._asks = lambda launch: True  # pyright: ignore[reportAttributeAccessIssue]
            runner._unanswered = lambda launch, given: walk.get("asked")  # pyright: ignore[reportAttributeAccessIssue]
            journal: list[dict[str, Any]] = []
            retrying = Unhurried(Begun(), on_attempt=lambda result: journal.append(_result(result)))  # pyright: ignore[reportArgumentType]
            for number, task_script in enumerate(scenario["tasks"]):
                journal.clear()
                walk.update(attempts=task_script["attempts"], attempt=0)
                result = retrying.run(Task("k", key=f"t{number}"))
                answers.append(
                    {"journaled": list(journal), "result": _result(result), "switches": [list(pair) for pair in router.history()]}
                )
    finally:
        quiet.setLevel(level)
    return answers


def _round(rng: random.Random, n: int, calm: bool) -> dict[str, Any]:
    """One round of an attempt on a chain of `n` routes."""
    return {
        "took": rng.choice([0, 1, 5, 60]),
        "rests": [None if calm or rng.random() < 0.8 else rng.choice(["quota", "refused"]) for _ in range(n)],
        "launch": [
            {
                "stop": (stop := rng.choice(STOPS)),
                "signalled": stop != "completed" and rng.random() < 0.08,
                "safetyStop": rng.random() < 0.1,
                "retryAfterS": rng.choice([None, None, 0, 30, 5000]),
                "cost": rng.choice([0, 1, 1, 2, 5]),
                # A question of the session with no answer as the agent ends its turn (`Launched.asked`).
                "asked": rng.choice([0, 2]) if stop == "completed" and rng.random() < 0.15 else None,
            }
            for _ in range(n)
        ],
        "cancel": rng.random() < 0.04,
        "stop": rng.random() < 0.04,
        "meanwhile": [
            {
                "op": rng.choice(["rate_limited", "rate_limited", "succeeded", "pick"]),
                "route": rng.randrange(n),
                "retryAfterS": rng.choice([None, 0, 30]),
                "startedAgo": rng.choice([0, 1, 30, 2000]),
            }
            for _ in range(rng.choice([0, 0, 0, 1, 2]))
        ],
    }


def _run_spend(rng: random.Random, scenario: dict[str, Any]) -> dict[str, Any]:
    """`scenario`, in some cases under a run spend cap: now and then a round finds the run spent
    out as it begins, or at its reservation, which is else granted an amount, and an attempt
    ends with the run spent out. With no cap, no round or attempt finds it spent out and
    `granted` is None."""
    capped = rng.random() < 0.4
    for task in scenario["tasks"]:
        for attempt in task["attempts"]:
            for round_ in attempt["rounds"]:
                round_["runSpent"] = capped and rng.random() < 0.1
                round_["granted"] = rng.choice([1, 2, 5]) if capped and rng.random() >= 0.2 else None
            attempt["runSpentAfter"] = capped and rng.random() < 0.15
    return {**scenario, "runSpendCap": capped}


def scenario(rng: random.Random) -> dict[str, Any]:
    """A random scenario: a chain of one to four routes, some of them for some stops only,
    and one to six tasks of up to three attempts, with rate limits, failures, refused
    credentials, safety stops, resting credentials, cancels, and other tasks' 429s, and, in
    some, a spend cap that the launches' costs reach. An attempt scripts its first rounds; in
    a round after them no route rests and every launch ends `error`, at no cost. The run
    spend cap is drawn from a generator of its own (`_run_spend`)."""
    n = rng.randint(1, 4)
    routes = [
        {
            "agent": rng.choice(["claude", "omp"]),
            "model": f"m{i}",
            "stops": [] if i == 0 else rng.choice(FOR_STOPS),
        }
        for i in range(n)
    ]
    retries = rng.choice([0, 1, 2])
    calm = rng.random() < 0.4  # no credential rests in the whole scenario
    tasks = [
        {
            "attempts": [
                {"wait": rng.choice([0, 1, 20, 1000, 8000]), "rounds": [_round(rng, n, calm) for _ in range(rng.randint(1, 4))]}
                for _ in range(retries + 1)
            ]
        }
        for _ in range(rng.randint(1, 6))
    ]
    probe = rng.choice([10, 900])
    return {
        "routes": routes,
        "probeIntervalS": probe,
        "retries": retries,
        "sameTurnCap": rng.random() < 0.7,
        "spendCap": rng.choice([None, None, 1, 3, 6]),
        "tasks": tasks,
    }


def scenarios(seed: int, count: int) -> list[dict[str, Any]]:
    rng, spending = random.Random(seed), random.Random(seed + 1)
    return [_run_spend(spending, scenario(rng)) for _ in range(count)]


def _exe() -> Any:
    spec = importlib.util.spec_from_file_location("lean_exe", Path(__file__).with_name("exe.py"))
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


if __name__ == "__main__":
    _exe().rewrite(FILE, WHAT, scenarios(SEED, COUNT))
