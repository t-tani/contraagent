"""Scenarios of the caps of money: which routes they refuse before anything launches, and what a
launch round reserves, runs under and is charged, played on `routing/plan.py`, on `Spend` of
`backends/launch.py`, on a round of `contracts/contract.py` and on the Lean specification.

    uv run python tests/lean/money_scenarios.py     # rewrites tests/lean/money_scenarios.jsonl

A scenario is a kind's `max_spend_usd` and `max_budget_usd` and the run spend cap, each or none;
whether the route's coding agent reports a cost; the credentials the route launches with, its own
or a pool's members, each with the billing its table declares (`billing`), or none, and what its
backend says of it: whether it is metered (`Backend.metered`, `judged`), which the declaration
outranks (`is_metered`), and whether each call on it reports a cost of 0
(`Backend.zero_cost_problem`);
and a few launch rounds, each on one of those credentials, with what its task and the run spent
before it and what its coding agent reported, or none. `lean/Conformance/Plan.lean` has its fields.
`play` returns why the caps refuse the route on each credential (`_money_problem`) and the route
itself (`_route_problem`, the first member refused, by its label); and of each round what it
holds of the run spend cap once it reserved (`Spend.reserve`), and, when it launches, the cost cap
it runs under, the cost it reports (`Backend.run`) and what its task and the run spent once it is
settled (`_round`), as the specification writes them (`lake exe contraagent-lean money`).
`tests/lean/money_scenarios.jsonl` holds scenarios (`scenarios`) with what the specification
answers for each; `tests/test_lean_scenarios.py` plays them on the code.

The scenario's backend answers what the scenario says, and passes every other check of
`_route_problem`, so a refusal there is one of the caps of money. Every amount is a whole number
of quarters of a USD, as in `spend_scenarios.py`: a float holds each exactly, and each sum and
difference of them that a scenario reaches.
"""

from __future__ import annotations

import importlib.util
import random
import re
from pathlib import Path
from typing import Any

from contraagent._internal.backends.base import Backend, is_metered
from contraagent._internal.backends.credentials import Ambient, Credential, CredentialBinding, Pool
from contraagent._internal.backends.launch import Launch, LaunchResult, Limits, RunSpend, Spend
from contraagent._internal.contracts.contract import _round
from contraagent._internal.routing.kind_config import KindConfig
from contraagent._internal.routing.plan import _money_problem, _route_problem
from contraagent._internal.routing.router import Route

FILE = Path(__file__).with_name("money_scenarios.jsonl")
WHAT = "money"
SEED, COUNT = 20261217, 300

#: Quarters of a USD in one USD: what a scenario's number is in the code.
QUARTERS = 4
#: The key of the task of every round.
KEY = "t"
#: What the scenario's backend says of a credential whose calls report a cost of 0.
ZERO = "each call reports a cost of 0"
#: The label of the credential that is refused, in a refusal of a cap of money.
CHARGED = re.compile(r"(\S+) is charged for each call")


def _usd(quarters: int | None) -> float | None:
    return None if quarters is None else quarters / QUARTERS


def _quarters(usd: float | None) -> int | None:
    """`usd` as the whole number of quarters the specification writes."""
    if usd is None:
        return None
    quarters = usd * QUARTERS
    assert quarters.is_integer(), f"the code answers {usd} USD, which is no whole number of quarters"
    return int(quarters)


class _Said(Backend):
    """A coding agent's backend that says of each credential what the scenario says of it, binds
    every credential apart, and whose launch reports what the coding agent of the round reported
    (`agent`)."""

    name = "said"

    def __init__(self, reports_cost: bool, members: list[dict[str, Any]]) -> None:
        super().__init__(base_env={})
        self.reports_cost = reports_cost
        self.members = {member["label"]: member for member in members}
        self.agent: float | None = None

    def argv(self, launch: Launch) -> list[str]:
        return []

    def env(self, launch: Launch) -> dict[str, str]:
        return {}

    def bind_credential(
        self, credential: Credential, model: str = "", *, env: dict[str, str] | None = None, label: str = ""
    ) -> CredentialBinding:
        return CredentialBinding(isolated=True, isolation="the scenario's credentials are apart")

    def metered(self, credential: Credential, model: str = "") -> bool:
        return self.members[credential.label]["judged"]

    def zero_cost_problem(self, credential: Credential, model: str) -> str | None:
        return ZERO if self.members[credential.label]["zeroCost"] else None

    def _run(self, launch: Launch, started_at: str, t0: float) -> LaunchResult:
        return LaunchResult(label=launch.label, agent=self.name, cost_usd=self.agent)


def _credential(member: dict[str, Any]) -> Credential:
    """The credential of `member`, with the billing its table declares."""
    return Ambient(name=member["label"], billing=member.get("billing"))


def _member(rng: random.Random, i: int) -> dict[str, Any]:
    """A random credential: what its backend says of it, and now and then a billing its table declares."""
    member: dict[str, Any] = {"label": f"m{i}", "judged": rng.random() < 0.5, "zeroCost": rng.random() < 0.3}
    if rng.random() < 0.4:
        member["billing"] = rng.choice(["metered", "flat-rate"])
    return member


def _problem(reason: str | None) -> str | None:
    """Which refusal of the caps of money `reason` is, as the specification names it."""
    if reason is None:
        return None
    if "reports no cost to count it by" in reason:
        return "noCost"
    if ZERO in reason:
        return "zeroCost"
    if "neither max_spend_usd nor max_budget_usd" in reason:
        return "uncapped"
    raise AssertionError(f"a refusal of no cap of money: {reason}")


def _route(reason: str | None) -> dict[str, Any] | None:
    """The refusal of the route: the label of the credential refused, and why."""
    if reason is None:
        return None
    named = CHARGED.search(reason)
    assert named is not None, f"a refusal that names no credential: {reason}"
    return {"member": named.group(1), "problem": _problem(reason)}


def _rounds(scenario: dict[str, Any], rc: KindConfig, run_cap: float | None, backend: _Said, route: Route) -> list[dict[str, Any]]:
    """Each round: what it holds of the run spend cap once it reserved, and, when it launches, its
    cost cap, the cost it reports and what its task and the run spent once it is settled."""
    played: list[dict[str, Any]] = []
    for round_ in scenario["rounds"]:
        credential = _credential(scenario["members"][round_["member"]])
        run = RunSpend(run_cap, _usd(round_["runSpent"]) or 0.0)
        spend = Spend(cap=rc.max_spend_usd, spent=_usd(round_["taskSpent"]) or 0.0, run=run, key=KEY)
        limits = spend.reserve(Limits(max_budget_usd=rc.max_budget_usd), metered=is_metered(backend, credential, route.model))
        held = _quarters(run.held.get(KEY))
        if limits is None:
            played.append({"launches": False, "held": held})
            continue
        backend.agent = _usd(round_.get("agent"))
        ran, _ = _round(backend, Launch(prompt="", label=KEY, model=route.model, credential=credential, limits=limits), spend)
        played.append(
            {
                "launches": True,
                "held": held,
                "costCap": _quarters(limits.max_budget_usd),
                "charged": _quarters(ran.cost_usd),
                "taskSpent": _quarters(spend.spent),
                "runSpent": _quarters(run.spent),
            }
        )
    return played


def play(scenario: dict[str, Any]) -> dict[str, Any]:
    """Why the caps refuse the route on each credential and the route itself, and what each round
    reserves, runs under and is charged."""
    members = scenario["members"]
    backend = _Said(scenario["reportsCost"], members)
    credentials: dict[str, Credential] = {member["label"]: _credential(member) for member in members}
    if scenario["pool"]:
        credentials["pool"] = Pool(name="pool", members=tuple(member["label"] for member in members))
    rc = KindConfig(
        credential="pool" if scenario["pool"] else members[0]["label"],
        max_spend_usd=_usd(scenario.get("maxSpendUsd")),
        max_budget_usd=_usd(scenario.get("maxBudgetUsd")),
    )
    route = Route(agent=backend.name, model="model")
    run_cap = _usd(scenario.get("runCap"))
    return {
        "members": [_problem(_money_problem(rc, run_cap, backend, route, credentials[member["label"]])) for member in members],
        "route": _route(_route_problem(rc, route, credentials, {backend.name: backend}, Path.cwd(), run_cap)),
        "rounds": _rounds(scenario, rc, run_cap, backend, route),
    }


def scenario(rng: random.Random) -> dict[str, Any]:
    """A random scenario. Each cap is none now and then; the coding agent reports a cost most
    often; one to three credentials, a pool when there are more than one and now and then of one,
    each declaring its billing now and then, said metered or not by its backend and reporting 0 or
    not; and up to three rounds. A round's task has spent
    less than its spend cap, for a task launches only then (`Spend.admits`); the run has spent
    anything up to past its cap; and the coding agent reported no cost now and then."""
    made: dict[str, Any] = {"reportsCost": rng.random() < 0.7}
    for name, most in (("maxSpendUsd", 12), ("maxBudgetUsd", 8), ("runCap", 24)):
        if rng.random() < 0.6:
            made[name] = rng.randint(1, most)
    count = rng.randint(1, 3)
    made["members"] = [_member(rng, i) for i in range(count)]
    made["pool"] = count > 1 or rng.random() < 0.3
    rounds = []
    for _ in range(rng.randint(0, 3)):
        round_: dict[str, Any] = {
            "member": rng.randrange(count),
            "taskSpent": rng.randrange(made["maxSpendUsd"]) if "maxSpendUsd" in made else rng.randint(0, 6),
            "runSpent": rng.randint(0, made.get("runCap", 8) + 2),
        }
        if rng.random() < 0.75:
            round_["agent"] = rng.randint(0, 10)
        rounds.append(round_)
    made["rounds"] = rounds
    return made


def scenarios(seed: int, count: int) -> list[dict[str, Any]]:
    rng = random.Random(seed)
    return [scenario(rng) for _ in range(count)]


def _exe() -> Any:
    spec = importlib.util.spec_from_file_location("lean_exe", Path(__file__).with_name("exe.py"))
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


if __name__ == "__main__":
    _exe().rewrite(FILE, WHAT, scenarios(SEED, COUNT))
