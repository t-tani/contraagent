"""Routing plan: config + overrides -> per-kind routing and budgets, and a failover chain.

`RoutingPlan.build` is the entry point. It folds the config file and the
caller's explicit overrides into one `KindConfig` per kind
(`resolve_routing`) and makes one failover breaker per kind (`build_routers`). `preflight()` then
drops the routes that cannot answer before the first task.

    plan = RoutingPlan.build(PipelineConfig.load("pipeline.toml"), kinds, backends)
    plan.preflight("substitute")
    runner = AgentRunner(backends, plan.configs, routers=plan.routers, run_dir=run.dir)

The functions below are the steps `build` runs, usable on their own. Each
takes its inputs as parameters and reaches into no global state.
"""

from __future__ import annotations

import dataclasses
import logging
from collections.abc import Iterable, Mapping
from dataclasses import dataclass, field, replace
from pathlib import Path
from typing import TYPE_CHECKING, Any

from contraagent._internal.backends import Backend, backend_class, known_agents
from contraagent._internal.backends.base import is_metered
from contraagent._internal.backends.credentials import Credential, CredentialError, Pool
from contraagent._internal.dispatch.task import kind_name
from contraagent._internal.errors import ContraagentError, did_you_mean
from contraagent._internal.routing.config import (
    MAX_NOTICE_LENGTH,
    MAX_NOTICES,
    NOTICE_KEYS,
    PYTHON_TASK_KEYS,
    ConfigError,
    PipelineConfig,
)
from contraagent._internal.routing.kind_config import (
    KindConfig,
    configs_from_tables,
    confinement_of,
    context_warn_problems,
    with_context_warn,
)
from contraagent._internal.routing.router import Route, Router, on_credential, parse_chain

if TYPE_CHECKING:
    from contraagent._internal.routing.preflight import PreflightPolicy, PreflightRecord

_logger = logging.getLogger(__name__)

#: The built-in last resort when neither an override nor the config names one.
DEFAULT_AGENT = "claude"
DEFAULT_EFFORT = "medium"


class RoutingError(ContraagentError, ValueError):
    """The routing plan is invalid (unknown kind, unsupported effort, bad chain).
    `errors` holds every problem found, one message each."""

    def __init__(self, *errors: str) -> None:
        super().__init__("\n".join(errors))
        self.errors: list[str] = list(errors)


def _report(errors: list[str] | None, message: str) -> None:
    """Raise `message`, or append it to `errors` when the caller collects them."""
    if errors is None:
        raise RoutingError(message)
    errors.append(message)


@dataclass(frozen=True)
class Overrides:
    """Explicit choices that outrank the config file (e.g. command-line flags).

    Empty means "not passed" — distinguishable from "passed the same value
    the file has", which is what lets a config default exist at all. An
    `agent` or `model` also turns off every kind's failover hops; a
    `credential` is every hop's too, so a 429 never moves a task onto
    another identity.
    """

    agent: str = ""
    model: str = ""
    effort: str = ""
    credential: str = ""

    def run_defaults(self, defaults: Mapping[str, Any]) -> tuple[str, str, str]:
        """(agent, model, effort) for the run: this override, else `[defaults]`, else built-in."""
        return (
            self.agent or str(defaults.get("agent") or "") or DEFAULT_AGENT,
            self.model or str(defaults.get("model") or ""),
            self.effort or str(defaults.get("effort") or "") or DEFAULT_EFFORT,
        )


def check_effort(kind: str, agent: str, effort: str) -> None:
    """Reject an effort the resolved agent's CLI does not accept (`Backend.effort_levels`)."""
    message = effort_problem([kind], agent, effort)
    if message:
        raise RoutingError(message)


def effort_problem(kinds: list[str], agent: str, effort: str) -> str | None:
    """Why `agent` refuses `effort` for `kinds`, or None when it accepts it."""
    cls = backend_class(agent)
    levels = cls.effort_levels if cls is not None else None
    if levels is None or effort in levels:
        return None
    which = f"kind {kinds[0]}" if len(kinds) == 1 else f"kinds {', '.join(sorted(kinds))}"
    return (
        f"effort {effort!r} for {which} on agent {agent} is not accepted{did_you_mean(effort, levels)}; {agent} takes: {', '.join(levels)}"
    )


def check_task_tables(
    tables: Mapping[str, dict[str, Any]], kinds: Iterable[Any], bases: Mapping[str, str] | None = None, python: Iterable[str] = ()
) -> list[str]:
    """`[tasks.<name>]` tables naming no kind of this run, nor the base kind of one
    (`bases`, as `RoutingPlan.build` takes them), said out loud. A table naming one of the
    run's Python task kinds (`python`) is read for the keys of `PYTHON_TASK_KEYS` only: each
    other key it gives is said out loud, as it bounds no Python task.

    Not an error: one config file often serves several flows. But a table nothing
    reads is also what a typo looks like, so each one is logged as a warning.
    """
    known = {kind_name(k) for k in kinds} | {b for b in (bases or {}).values() if b}
    for name in sorted(set(tables) & (set(python) - known)):
        if ignored := sorted(set(tables[name]) - set(PYTHON_TASK_KEYS)):
            _logger.warning(
                f"[config] [tasks.{name}] names a Python task, which reads only {', '.join(PYTHON_TASK_KEYS)}; "
                f"{', '.join(ignored)} ignored. Bound Python tasks with a claim and its claim_capacity "
                "(contraagent docs tasks, Concurrency)"
            )
    unknown = sorted(set(tables) - known - set(python))
    for name in unknown:
        guess = did_you_mean(name, known) or " (a typo?)"
        _logger.warning(f"[config] [tasks.{name}] is not a kind of this run (kinds: {', '.join(sorted(known))}); ignored{guess}")
    return unknown


#: The keys of `[defaults]` that `resolved_task_tables` leaves to another step.
_ROUTED_ELSEWHERE = ("agent", "model", "effort", "credential", "worker", "fallbacks", "context_warn_pct")


def resolved_task_tables(
    file_tables: Mapping[str, dict[str, Any]],
    kinds: Iterable[Any],
    declared: Mapping[str, Mapping[str, Any]],
    bases: Mapping[str, str],
    defaults: Mapping[str, Any] | None = None,
) -> dict[str, dict[str, Any]]:
    """Each kind's task table, key by key, lowest first: `[defaults]` (`defaults`, but the keys
    of where a kind runs, which `resolve_routing` folds in under the overrides, its failover chain,
    which `build_routers` takes, and `context_warn_pct`, which `with_context_warn` gives only a kind
    with a `context_budget`), what its code declares (`declared`), the config file's table of its
    base kind (`bases`: an implementation kind's, `agent_task(implementations=)`), the config
    file's table of the kind itself. A key the kind's own table gives replaces the base kind's
    whole (`fallbacks` too), but `confinement`, whose `read`, `write` and `network` each replace
    the one below. The config file's other tables are kept as they are; a kind with an empty
    table has none."""
    names = {*map(kind_name, kinds), *file_tables}
    below = {key: value for key, value in (defaults or {}).items() if key not in _ROUTED_ELSEWHERE}
    tables = {}
    for name in names:
        layers = [
            below,
            declared.get(name, {}),
            file_tables.get(bases[name], {}) if bases.get(name) else {},
            file_tables.get(name, {}),
        ]
        table = {key: value for layer in layers for key, value in layer.items()}
        confinements = [layer["confinement"] for layer in layers if "confinement" in layer]
        if confinements:
            table["confinement"] = {key: value for c in confinements for key, value in c.items()}
        tables[name] = table
    return {name: table for name, table in tables.items() if table}


def notice_caps(config: PipelineConfig, kind: str, declared: Mapping[str, Any] | None = None, base_kind: str = "") -> tuple[int, int]:
    """The caps of the notices flow code sends a task of `kind` (`Pending.notify`): the most
    notices one life of the task holds, with a person's (`max_notices`), and the most characters
    of one (`max_notice_length`). Each is the kind's task table's as a run resolves it (what an
    agent task's code declares, `declared`, under the config file's table of its base kind and
    of the kind itself, `resolved_task_tables`; of a Python task, the config file's table), else
    `[defaults]`'s, else `MAX_NOTICES` and `MAX_NOTICE_LENGTH`. A malformed value is left out
    here; the routing plan reports it."""
    defaults = config.defaults([])
    tables = resolved_task_tables(config.task_tables([]), [kind], {kind: declared or {}}, {kind: base_kind} if base_kind else {})
    table = tables.get(kind, {})
    count, length = (table[key] if table.get(key) is not None else defaults.get(key) for key in NOTICE_KEYS)
    return (count if isinstance(count, int) else MAX_NOTICES, length if isinstance(length, int) else MAX_NOTICE_LENGTH)


def resolve_routing(
    configs: Mapping[str, Any],
    tables: Mapping[str, dict[str, Any]],
    defaults: Mapping[str, Any],
    backends: Mapping[str, Backend],
    overrides: Overrides = Overrides(),
    requirements: Mapping[str, Iterable[str]] | None = None,
    errors: list[str] | None = None,
    *,
    light: Iterable[str] = (),
) -> dict[str, Any]:
    """Fold the routing defaults and each kind's task table into its config.
    With `errors`, an effort the agent does not accept is appended there instead of raised.
    `light`: the kinds declared with no tools (`agent_task(tools=())`).

    Precedence, highest first, for agent, model, effort and credential:

      1. `overrides`       — an explicit override
      2. [tasks.<kind>]    — this kind's own task table
      3. [defaults]        — the run-wide default
      4. the built-in last resort (claude / no model / medium / ambient)

    A kind that names an agent this process has no backend for keeps the
    resolved default and says so, rather than becoming un-runnable.
    """
    run_agent, run_model, run_effort = overrides.run_defaults(defaults)
    light = set(light)
    out = dict(configs)
    efforts: dict[tuple[str, str], list[str]] = {}  # (agent, effort) -> kinds, checked once each
    for kind, rc in configs.items():
        name = kind_name(kind)
        table = tables.get(name, {})
        agent = overrides.agent or str(table.get("agent") or "") or run_agent
        if agent not in backends:
            # Never another agent in its place: a kind runs where the config says, or not at all.
            known = tuple(dict.fromkeys((*known_agents(), *backends)))
            if agent in known:
                problem = f"kind {name} runs on agent {agent}, which has no backend in this run; backends: {', '.join(backends)}"
            else:
                problem = f"kind {name} names unknown agent {agent!r}{did_you_mean(agent, known)}; known: {', '.join(known)}"
            _report(errors, problem)
        effort = overrides.effort or str(table.get("effort") or "") or run_effort
        efforts.setdefault((agent, effort), []).append(name)
        # KindConfig is frozen: the table is a replacement, not a patch.
        rest = {  # budgets, retries, model_failover ...
            k: v
            for k, v in table.items()
            if k in KindConfig.__dataclass_fields__
            and k not in ("agent", "model", "effort", "settings", "credential", "worker", "requires", "light")
        }
        if "disallowed_tools" in rest:  # a list in TOML and in a declaration; the config holds a tuple
            rest["disallowed_tools"] = tuple(rest["disallowed_tools"])
        if "confinement" in rest:  # a table in TOML and in a declaration; the config holds a `Confinement`
            rest["confinement"] = confinement_of(rest["confinement"])
        credential = overrides.credential or str(table.get("credential") or "") or str(defaults.get("credential") or "") or "ambient"
        out[kind] = dataclasses.replace(
            rc,
            agent=agent,
            model=overrides.model or str(table.get("model") or "") or run_model,
            effort=effort,
            credential=credential,
            worker=str(table.get("worker") or "") or str(defaults.get("worker") or ""),
            requires=tuple((requirements or {}).get(name, ())),
            light=name in light,
            **rest,
        )
    for (agent, effort), names in efforts.items():
        message = effort_problem(names, agent, effort)
        if message:
            _report(errors, message)
    return out


def build_routers(
    configs: Mapping[str, Any],
    tables: Mapping[str, dict[str, Any]],
    config: PipelineConfig,
    backends: Mapping[str, Backend],
    overrides: Overrides = Overrides(),
    errors: list[str] | None = None,
) -> dict[str, Any]:
    """One failover breaker per kind that has a chain.

    A breaker per kind, not per run: one kind's model answering 429 says
    nothing about another's, and a shared breaker would walk a healthy task
    onto a hop that was never rate limited. A kind that names
    `[[tasks.<kind>.fallbacks]]` uses exactly those; the rest share the
    run-wide `[[defaults.fallbacks]]`. Hops naming an agent with no backend
    here are dropped with a line. An `overrides` agent or model leaves every
    kind without a chain: it names where every kind runs, and a hop would run
    it elsewhere. The chains are still checked. An `overrides` credential
    replaces each hop's own.
    """
    # A name no coding agent answers to is a config error; a known name with no backend in
    # *this* run (omp-only host, say) is dropped below with a line, not an error.
    known = tuple(dict.fromkeys((*known_agents(), *backends)))
    try:
        global_chain = parse_chain(config.fallbacks(), f"{config.source} [[defaults.fallbacks]]:", known_agents=known)
    except ValueError as exc:  # a ConfigError too: the chain is not an array of tables
        _report(errors, str(exc))
        global_chain = ()
    routers: dict[str, Any] = {}
    pinned = overrides.agent or overrides.model
    ignored: list[str] = []
    for kind, rc in configs.items():
        name = kind_name(kind)
        table = tables.get(name) or {}
        own = "fallbacks" in table
        if own:
            try:
                chain = parse_chain(table["fallbacks"], f"{config.source} [[tasks.{name}.fallbacks]]:", known_agents=known)
            except ValueError as exc:
                _report(errors, str(exc))
                chain = ()
        else:
            chain = global_chain
        if pinned:
            if chain:
                ignored.append(name)
            continue
        dropped = [r for r in chain if r.agent not in backends]
        if dropped:
            _logger.warning(f"[route] {name}: dropping hop(s) {', '.join(str(r) for r in dropped)} — no such backend in this run")
        # A hop that names no credential keeps the kind's own; an overriding credential is every hop's.
        usable = tuple(replace(r, credential=overrides.credential or r.credential or rc.credential) for r in chain if r.agent in backends)
        router = Router(Route(agent=rc.agent, model=rc.model or overrides.model or "", credential=rc.credential), usable)
        if len(router.routes) == 1:
            if chain:
                _logger.warning(f"[route] {name}: no hop differs from its primary; a 429 ends the task")
            continue
        routers[kind] = router
    if ignored:
        what = ", ".join(f"{k}={v}" for k, v in (("agent", overrides.agent), ("model", overrides.model)) if v)
        _logger.warning(f"[route] {', '.join(sorted(ignored))}: no failover hops; the override {what} names where every kind runs")
    return routers


def check_workers(configs: Mapping[str, Any], workers: Mapping[str, Any], errors: list[str] | None = None) -> None:
    """Each kind's worker is one of `[workers.<name>]`."""
    for kind, rc in configs.items():
        if not rc.worker:
            continue
        name = kind_name(kind)
        if rc.worker not in workers:
            known = f"; workers: {', '.join(workers)}" if workers else ""
            _report(errors, f"kind {name} runs on worker {rc.worker!r}, which no [workers.{rc.worker}] table gives{known}")


def check_credentials(
    configs: Mapping[str, Any],
    routers: Mapping[str, Any],
    credentials: Mapping[str, Any],
    backends: Mapping[str, Backend],
    errors: list[str] | None = None,
    cwd: Path | None = None,
    run_cap: float | None = None,
) -> None:
    """Every route of every kind must be able to launch on its credential, and that
    credential must be one the kind may use. With `errors`, every refusal is
    appended there (one per route) instead of the first raised. `cwd` is the directory
    the launches run in (the run's working directory), whose files an agent may read
    a credential from (omp's `.env`). `run_cap`: the run spend cap (`max_run_spend_usd`).
    The money caps refuse only a route on a metered credential (`Backend.metered`;
    `_money_problem`): under a run spend cap, one whose coding agent reports no cost, or a cost
    of 0 for every call (`Backend.zero_cost_problem`), or of a kind with no cost cap to reserve,
    is refused; the second is refused for a kind with a `max_spend_usd` or a `max_budget_usd`
    too, and the first for a kind with a `max_spend_usd`. A flat-rate login costs 0.

    Checked for the primary and for every failover hop: a 429 must never move a
    task onto an identity it is not allowed to run under. For a kind that
    `requires` traits, the coding agent must also guarantee that nothing it loads
    by default is used instead (`CredentialBinding.isolated`).
    """
    for kind, rc in configs.items():
        name = kind_name(kind)
        router = routers.get(kind)
        routes = router.routes if router is not None else (Route(rc.agent, rc.model, rc.credential),)
        for i, route in enumerate(routes):
            problem = _route_problem(rc, route, credentials, backends, cwd, run_cap)
            if problem:
                _report(errors, f"{name} hop {i + 1}/{len(routes)} {route}: {problem}")


def call_credential_problems(
    rc: KindConfig,
    router: Router | None,
    credential: str,
    credentials: Mapping[str, Any],
    backends: Mapping[str, Backend],
    overrides: Overrides = Overrides(),
    cwd: Path | None = None,
    run_cap: float | None = None,
) -> list[str]:
    """Why a task of config `rc` cannot run as `credential`, the credential its task call
    names (`AgentTask.__call__`), in `cwd`, the working directory of its call options
    (`.options(cwd=)`), in a run whose run spend cap is `run_cap` (None: none), one message
    per refused route; empty when it can.

    The call's credential is every route's of the kind (`on_credential`), so each route is
    checked as `check_credentials` checks a kind's: the credential exists, carries the
    traits the task requires, and the route's coding agent can use it with its model in
    `cwd`. An `overrides` credential outranks the call's: then only the name is checked.
    With `credential` empty, the kind's own routes are checked in `cwd`: an agent reads
    files of its working directory (omp's `.env`) that can undo a credential's isolation."""
    routes = router.routes if router is not None else (Route(rc.agent, rc.model, rc.credential),)
    if credential:
        if credential not in credentials:
            return [f"no [credentials.{credential}]{did_you_mean(credential, credentials)}; defined: {', '.join(sorted(credentials))}"]
        if overrides.credential:
            return []
        routes = on_credential(routes, credential)
    out: list[str] = []
    for i, route in enumerate(routes):
        problem = _route_problem(rc, route, credentials, backends, cwd, run_cap)
        if problem:
            out.append(f"hop {i + 1}/{len(routes)} {route}: {problem}")
    return out


def _route_problem(
    rc,
    route: Route,
    credentials: Mapping[str, Any],
    backends: Mapping[str, Backend],
    cwd: Path | None = None,
    run_cap: float | None = None,
) -> str | None:
    """Why `route` cannot carry a task of config `rc` launched in `cwd`, in a run whose run
    spend cap is `run_cap` (None: none), or None."""
    cred = credentials.get(route.credential or rc.credential)
    if cred is None:
        return f"no [credentials.{route.credential or rc.credential}]; defined: {', '.join(sorted(credentials))}"
    missing = sorted(set(rc.requires) - set(cred.traits))
    if missing:
        return f"the task requires {', '.join(missing)}; credential {cred.label} carries {', '.join(sorted(cred.traits)) or 'no traits'}"
    backend = backends.get(route.agent)
    if backend is None:
        return None
    if rc.light and not backend.light_launch:
        return f"the task has no tools (tools=()), and {route.agent} cannot launch without them and its own system prompt"
    if rc.disallowed_tools and (why := backend.tool_deny_problem(tuple(rc.disallowed_tools))):
        return f"the task denies {', '.join(rc.disallowed_tools)}, and {why}"
    for member in [credentials[m] for m in cred.members] if isinstance(cred, Pool) else [cred]:
        try:
            binding = backend._bind_credential_in(cwd if cwd is not None else Path.cwd(), member, route.model, label="check")
        except CredentialError as exc:
            return str(exc)
        if rc.requires and not binding.isolated:
            return (
                f"the task requires {', '.join(rc.requires)}, and {route.agent} cannot guarantee it uses only "
                f"{member.label}: {binding.isolation}"
            )
        if (why := _money_problem(rc, run_cap, backend, route, member)) is not None:
            return why
    return None


def _money_problem(rc: KindConfig, run_cap: float | None, backend: Backend, route: Route, member: Credential) -> str | None:
    """Why the money caps that hold on a task of config `rc`, in a run whose run spend cap is
    `run_cap`, refuse `route` on credential `member`, or None. Only a metered credential
    (`is_metered`: its `billing`, else `Backend.metered`) is refused: a launch on a flat-rate
    login costs 0, whatever its coding agent reports. On a metered one, a spend cap or a run spend cap needs a coding agent that
    reports a cost (`Backend.reports_cost`); any money cap, one whose calls do not report a cost
    of 0 (`Backend.zero_cost_problem`), for such a cost is not known to be what the call was
    charged; and a run spend cap, a cost cap of the kind's to reserve. `moneyProblem` in
    `lean/Contraagent/Routing/Plan.lean` describes it, and `routeMoneyProblem` the members of a
    pool that `_route_problem` asks it of."""
    cap = _spend_cap(rc, run_cap)
    capped = cap or (f"the task caps a launch's cost (max_budget_usd {rc.max_budget_usd:g})" if rc.max_budget_usd is not None else "")
    if not capped and run_cap is None:
        return None
    if not is_metered(backend, member, route.model):
        return None
    charged = f"{member.label} is charged for each call"
    if cap and not backend.reports_cost:
        return f"{cap}, and {route.agent} reports no cost to count it by; {charged}"
    if capped and (why := backend.zero_cost_problem(member, route.model)):
        return f"{capped}, and {why}; {charged}, so what a call cost is not known"
    if run_cap is not None and rc.max_spend_usd is None and rc.max_budget_usd is None:
        return (
            f"the run caps its spend (max_run_spend_usd {run_cap:g}), and the kind has neither max_spend_usd nor max_budget_usd: "
            f"{charged}, so each launch round on it would reserve all the run may still spend, and the run's launches would "
            "run one at a time; set one in the kind's [tasks.<kind>] table, or agent_task(table={'max_budget_usd': ...}) "
            "(contraagent docs routing, Budgets)"
        )
    return None


def _spend_cap(rc: KindConfig, run_cap: float | None) -> str:
    """The spend cap that holds on a task of config `rc` in a run whose run spend cap is
    `run_cap`, in words: the task's (`max_spend_usd`), else the run's; '' when neither does. A
    metered route that reports no cost, or a cost of 0 for every call, is refused under one."""
    if rc.max_spend_usd is not None:
        return f"the task caps its spend (max_spend_usd {rc.max_spend_usd:g})"
    if run_cap is not None:
        return f"the run caps its spend (max_run_spend_usd {run_cap:g})"
    return ""


@dataclass
class RoutingPlan:
    """How every kind of a run launches: its `KindConfig` and its failover `Router`.

    `configs` and `routers` are what an `AgentRunner` takes. A kind with no entry in
    `routers` has no failover chain and ends on its first 429.
    """

    config: PipelineConfig
    backends: Mapping[str, Backend]
    configs: dict[str, KindConfig] = field(default_factory=dict)
    routers: dict[str, Router] = field(default_factory=dict)
    overrides: Overrides = Overrides()
    #: `[credentials.<name>]` by name, `ambient` included: what an `AgentRunner` takes as `credentials`.
    credentials: dict[str, Credential] = field(default_factory=dict)
    #: The run's working directory (`Pipeline(cwd=)`), where its launches run unless a task
    #: call names its own; None: this process's current directory. The credential checks
    #: and the preflight's probes run there.
    _cwd: Path | None = field(default=None, init=False, repr=False, compare=False)
    #: The run spend cap (`max_run_spend_usd`) the plan was built under; None: none. The
    #: credential checks of a task call (`call_problems`) hold the routes to it.
    _run_cap: float | None = field(default=None, init=False, repr=False, compare=False)

    @classmethod
    def build(
        cls,
        config: PipelineConfig,
        kinds: Iterable[Any],
        backends: Mapping[str, Backend],
        overrides: Overrides = Overrides(),
        *,
        declared: Mapping[str, Mapping[str, Any]] | None = None,
        bases: Mapping[str, str] | None = None,
        requirements: Mapping[str, Iterable[str]] | None = None,
        light: Iterable[str] = (),
        all_kinds: bool = True,
    ) -> RoutingPlan:
        """Resolve every kind in `kinds` against `config` and `overrides`.

        `declared` is each kind's settings as its code declares them: its task table
        (`agent_task(table=)`, the keys a `[tasks.<kind>]` table takes), which the config
        file's table outranks, and its `partial_on` and `keep_failed_changes`, which only
        its declaration gives.
        `bases` maps an implementation kind to its base kind (`agent_task(implementations=)`):
        the config file's `[tasks.<base kind>]` table is its too, below its own (`resolved_task_tables`).
        A kind whose budgets (`max_turns`, `timeout_s`) neither sets runs on the defaults
        (`DEFAULT_MAX_TURNS`, `DEFAULT_TIMEOUT_S`; `default_budgets`). `requirements` are the
        traits each kind's credential must carry (`agent_task(requires=...)`).
        `light` names the kinds with no tools (`agent_task(tools=())`): a route whose
        coding agent cannot launch them so (`Backend.light_launch`) is refused, failover
        hops included.
        With `all_kinds` (the default) `kinds` are every kind of the run, and a task
        table naming none of them is logged (`check_task_tables`); False for a plan of
        some kinds only (an async flow creates kinds as it runs).
        On a metered credential (`Backend.metered`), a route whose coding agent reports no
        cost, or a cost of 0 for every call (`Backend.zero_cost_problem`), is refused for a kind
        with `max_spend_usd`, and under a run spend cap (`[run] max_run_spend_usd`) for
        every kind; the latter for a kind with a `max_budget_usd` too; under a run spend cap so
        is a route of a kind with neither `max_spend_usd` nor `max_budget_usd`: each launch
        round on it would reserve all the run may still spend. A route on a flat-rate login is
        refused by no money cap: its launches cost 0.
        """
        return cls._build(
            config,
            kinds,
            backends,
            overrides,
            declared=declared,
            bases=bases,
            requirements=requirements,
            light=light,
            all_kinds=all_kinds,
            cwd=None,
        )

    @classmethod
    def _build(
        cls,
        config: PipelineConfig,
        kinds: Iterable[Any],
        backends: Mapping[str, Backend],
        overrides: Overrides = Overrides(),
        *,
        declared: Mapping[str, Mapping[str, Any]] | None = None,
        bases: Mapping[str, str] | None = None,
        requirements: Mapping[str, Iterable[str]] | None = None,
        light: Iterable[str] = (),
        all_kinds: bool = True,
        cwd: Path | None,
    ) -> RoutingPlan:
        """`build` for a run whose working directory is `cwd` (`Pipeline(cwd=)`; None: this
        process's current directory): its credential checks, its `call_problems` and its
        `preflight` run there, as its launches do, under the run spend cap of the config's run
        table (`[run] max_run_spend_usd`)."""
        kinds = list(kinds)
        errors: list[str] = []  # every problem, reported together
        config.unknown_tables(errors)
        defaults = config.defaults(errors)
        run = config.run_table(errors)
        file_tables = config.task_tables(errors)
        if all_kinds:
            check_task_tables(file_tables, kinds, bases)
        tables = resolved_task_tables(file_tables, kinds, declared or {}, bases or {}, defaults)
        configs = with_context_warn(configs_from_tables(kinds, tables), defaults.get("context_warn_pct"))
        errors += context_warn_problems(configs)
        run_cap = float(run["max_run_spend_usd"]) if run["max_run_spend_usd"] is not None else None
        configs = resolve_routing(configs, tables, defaults, backends, overrides, requirements, errors, light=light)
        try:
            check_workers(configs, config.workers(), errors)
        except ConfigError as exc:
            _report(errors, str(exc))
        routers = build_routers(configs, tables, config, backends, overrides, errors)
        credentials = config.credentials()
        check_credentials(configs, routers, credentials, backends, errors, cwd, run_cap)
        if errors:
            raise RoutingError(*errors)
        plan = cls(config=config, backends=backends, configs=configs, routers=routers, overrides=overrides, credentials=credentials)
        plan._cwd = cwd
        plan._run_cap = run_cap
        return plan

    def call_problems(self, kind: str, credential: str) -> list[str]:
        """Why a task of `kind` cannot run as `credential`, the credential its task call
        names; empty when it can (`call_credential_problems`)."""
        return self._call_problems(kind, credential, None)

    def _call_problems(self, kind: str, credential: str, cwd: Path | None) -> list[str]:
        """`call_problems` for a task call that names `credential` (empty: none) and `cwd`
        (None: none, so the run's working directory)."""
        return call_credential_problems(
            self.configs[kind],
            self.routers.get(kind),
            credential,
            self.credentials,
            self.backends,
            self.overrides,
            cwd or self._cwd,
            self._run_cap,
        )

    def preflight(self, policy: PreflightPolicy) -> PreflightRecord:
        """Probe every route once, drop the ones that cannot answer, and apply `policy` to
        each kind left with no route (`substitute`, `stop` or `off`, as
        the run table's `preflight`); returns what was done. A kind on a worker is not probed: its
        coding agent is on the worker's host.

        A kind moved onto another route (`substitute`) is logged and recorded: a kind
        silently running somewhere other than where it was configured is the failure
        this check exists to prevent. `stop` raises `PreflightStopped` instead.
        """
        from contraagent._internal.routing.preflight import apply_preflight

        here = {kind: rc for kind, rc in self.configs.items() if not rc.worker}  # a worker's kinds: their first launch
        routers, record = apply_preflight(
            here,
            {kind: r for kind, r in self.routers.items() if kind in here},
            self.backends,
            self.credentials,
            policy=policy,
            model_failover=bool(self.config.defaults().get("model_failover")),
            cwd=self._cwd,
        )
        self.routers = {**{kind: r for kind, r in self.routers.items() if kind not in here}, **routers}
        self.configs = {**self.configs, **here}  # a kind `substitute` moved
        return record

    def routes(self) -> dict[str, str]:
        """How each kind will run, one line each, by kind name: coding agent/model,
        effort, budgets, credential and requirements, then its failover hops."""
        out = {}
        for kind, rc in sorted(self.configs.items(), key=lambda kv: kind_name(kv[0])):
            line = f"{rc.agent}/{rc.model or '(the agent default model)'} effort={rc.effort}"
            line += f" max_turns={rc.max_turns} timeout_s={rc.timeout_s:g}"
            line += f" max_budget_usd={rc.max_budget_usd:g}" if rc.max_budget_usd is not None else ""
            line += f" max_spend_usd={rc.max_spend_usd:g}" if rc.max_spend_usd is not None else ""
            line += f" max_continuations={rc.max_continuations}" if rc.max_continuations else ""
            line += f" max_turns_growth={rc.max_turns_growth:g}" if rc.max_turns_growth != 1 else ""
            line += f" credential={rc.credential}" if rc.credential != "ambient" else ""
            line += f" requires={','.join(rc.requires)}" if rc.requires else ""
            router = self.routers.get(kind)
            line += "; on a 429: " + " then ".join(str(r) for r in router.routes[1:]) if router is not None else ""
            out[kind_name(kind)] = line
        return out

    def log(self) -> None:
        """How each kind will run, one `[route]` line each (INFO).

        A run that quietly launched a different model than planned is
        indistinguishable from one that did what it was told, so the plan is
        logged rather than inferred later from the journal.
        """
        for name, line in self.routes().items():
            _logger.info(f"[route] {name}: {line}")
