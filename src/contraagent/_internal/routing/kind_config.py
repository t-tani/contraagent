"""Per-kind config: how one kind of task is routed and what it may spend.

A *kind* is whatever label a domain gives a class of task ("triage",
"verify", ...). It is a plain string here; a `str`-valued `enum.Enum`
works too, because its members hash and compare equal to their values.
Each kind carries its own budgets (turn cap, wall clock, cost)
because a run-wide cap would flatten the difference between reading a file
listing and walking a decompiler.
"""

from __future__ import annotations

from collections.abc import Iterable, Mapping
from dataclasses import dataclass, fields, replace
from typing import Any

from contraagent._internal.backends.launch import Confinement, Limits, Stop
from contraagent._internal.contracts.contract import DEFAULT_MAX_CORRECTIONS
from contraagent._internal.dispatch.task import kind_name

#: The budgets of a launch of a kind whose task table gives none (`[tasks.<kind>]`,
#: `agent_task(table=)`): its turns and its seconds. `contraagent check` names each kind that
#: runs on one of them (`default_budgets`).
DEFAULT_MAX_TURNS = 50
DEFAULT_TIMEOUT_S = 600.0

#: The budgets `default_budgets` reports, with their defaults.
DEFAULT_BUDGETS = {"max_turns": DEFAULT_MAX_TURNS, "timeout_s": DEFAULT_TIMEOUT_S}


@dataclass(frozen=True)
class KindConfig:
    """One kind's resolved routing and budgets. Backend-neutral settings stay here.

    `agent`: the coding agent (a registered `Backend` name) the kind runs on.
    """

    agent: str = "claude"
    model: str = ""
    effort: str | None = None
    # Model-level failover is opt-in per kind: hand the agent the chain's
    # same-agent remainder so it can retry a different model inside one
    # launch. Off by default: a task silently re-running on another model
    # is a change of mind the operator did not ask for.
    model_failover: bool = False
    max_turns: int = DEFAULT_MAX_TURNS
    timeout_s: float = DEFAULT_TIMEOUT_S
    max_budget_usd: float | None = None
    stall_s: float | None = None
    max_concurrent: int | None = None
    settings: str = ""
    context_budget: int | None = None
    #: Warn (`JournalRow.context_warned`, a queue `note`) when a launch's peak context passes
    #: this % of `context_budget`; it does not stop the launch. Needs a `context_budget`.
    context_warn_pct: int | None = None
    max_denials: int | None = None
    disallowed_tools: tuple[str, ...] = ()
    exclude_dynamic_sections: bool = False
    #: The `[credentials.<name>]` this kind launches with ("ambient": the agent's own default).
    credential: str = "ambient"
    #: Traits its credential must carry (`agent_task(requires=...)`), e.g. ("zdr",).
    requires: tuple[str, ...] = ()
    #: A light launch (`agent_task(tools=())`): every route's coding agent must run one (`Backend.light_launch`).
    light: bool = False
    # Retry policy for a dispatch that comes back without progress (see
    # `RetryingRunner`): the fresh attempts after the first, and the base of the
    # exponential backoff.
    retries: int = 2
    retry_backoff_base: float = 2.0
    #: The stops after which a launch's output, when it passes every check, is kept as a
    #: partial result (`agent_task(partial_on=)`, its declaration's alone): some of `PARTIAL_STOPS`.
    partial_on: tuple[str, ...] = ()
    #: The parts whose safety stop moves a launch that ended well to the kind's next hop
    #: (`SafetyStop.part`): some of `SAFETY_STOP_FAILOVER`.
    safety_stop_failover: tuple[str, ...] = ()
    #: Leave the files a failed attempt created under its task's `changes` patterns in place
    #: (`Changes.kept`) instead of removing them (`Changes.removed`); its declaration's alone
    #: (`agent_task(keep_failed_changes=)`).
    keep_failed_changes: bool = False
    #: The corrections: how many times in all an output that fails its checks goes back to
    #: the same session with the errors, by the stop hook within a round or by a resume
    #: (`run_until_valid(max_corrections=)`).
    max_corrections: int = DEFAULT_MAX_CORRECTIONS
    #: The continuation rounds of a launch: how many times a round that stopped on its turn
    #: cap is resumed in the same session with the whole budget again (`run_checked`).
    max_continuations: int = 0
    #: What each fresh attempt multiplies `max_turns` by: the n-th fresh attempt has
    #: `max_turns * max_turns_growth ** n` turns, rounded up (`AgentRunner.limits`). At 1 an
    #: attempt that ended on `max_turns` gets no fresh attempt (`RetryingRunner`).
    max_turns_growth: float = 1.0
    #: The spend cap of each task of the kind: the most its launches may cost together, every
    #: round of every hop of every attempt (`Spend`). None: no cap.
    max_spend_usd: float | None = None
    #: The `[workers.<name>]` this kind's launches run on; "" for this host.
    worker: str = ""
    #: The most rows a task of the kind may emit in one life (`agent_task(emits=)`,
    #: `runs.emitted.emit`): every hop and attempt of it in one invocation of the run. None: no cap.
    max_emitted: int | None = None
    #: The most questions a task of the kind may ask in one life (`agent_task(asks=)`,
    #: `runs.emitted.ask`): every hop and attempt of it in one invocation of the run. None: no cap.
    max_asks: int | None = None
    #: Whether a task of the kind that starts again in a later invocation of the run goes on from
    #: the rows it emitted in a life the run's end cut (`agent_task(carry_emitted=)`,
    #: `runs.emitted.carry`): its new life begins with copies of them, when its fingerprint is the
    #: one that life began with. A kind with `changes` or `rerun_on_resume` never carries.
    carry_emitted: bool = True
    #: What the kind's coding agent may read, write and connect to (`agent_task(table=)`,
    #: `[tasks.<kind>.confinement]`): a worker confines each of its launches to it. None: not confined.
    confinement: Confinement | None = None

    @property
    def partial_stops(self) -> frozenset[Stop]:
        """`partial_on` as stops (`run_checked(partial_on=)`)."""
        return frozenset(Stop(s) for s in self.partial_on)

    @classmethod
    def build(cls, defaults: dict[str, Any], overrides: dict[str, Any] | None) -> KindConfig:
        """Merge defaults with per-kind overrides. Unknown keys are dropped."""
        d = dict(defaults)
        d.update({k: v for k, v in (overrides or {}).items() if k in cls.__dataclass_fields__})
        d["disallowed_tools"] = tuple(d.get("disallowed_tools") or ())
        d["requires"] = tuple(d.get("requires") or ())
        d["partial_on"] = tuple(d.get("partial_on") or ())
        d["safety_stop_failover"] = tuple(d.get("safety_stop_failover") or ())
        d["confinement"] = confinement_of(d.get("confinement"))
        return cls(**d)

    def limits(self) -> Limits:
        return Limits(
            timeout_s=self.timeout_s,
            max_turns=self.max_turns,
            max_budget_usd=self.max_budget_usd,
            context_budget=self.context_budget,
            context_warn_pct=self.context_warn_pct,
            stall_s=self.stall_s,
            disallowed_tools=self.disallowed_tools,
            max_denials=self.max_denials,
        )

    def with_(self, **changes: Any) -> KindConfig:
        return replace(self, **changes)


def confinement_of(table: Any) -> Confinement | None:
    """A task table's `confinement` (a table of `read`, `write`, `network` and `hide`, each a list,
    `mount`, a table, and `add_ons`, a boolean) as the kind's `Confinement`; None for none."""
    if table is None or isinstance(table, Confinement):
        return table
    lists = {key: tuple(table.get(key, ())) for key in ("read", "write", "network", "hide")}
    return Confinement(**lists, mount=dict(table.get("mount", {})), add_ons=bool(table.get("add_ons", False)))


#: The stops a kind may keep a partial result after (`partial_on`): those the runner itself
#: ends a launch on for time, with no word from the agent that it is done or why not.
PARTIAL_STOPS: tuple[str, ...] = (Stop.TIMEOUT.value, Stop.STALLED.value)


#: The parts of a launch whose safety stop a kind may fail over on (`safety_stop_failover`).
SAFETY_STOP_FAILOVER: tuple[str, ...] = ("response", "tool")


#: The numeric keys of a task table (`[tasks.<kind>]`), with the type each
#: must hold; the routing keys (agent, model, ...) are checked in `config.py`.
#: Listed explicitly so a typo is an error rather than a key `build` drops.
TASK_TABLE_KEYS: dict[str, type | tuple[type, ...]] = {
    "max_turns": int,
    "timeout_s": (int, float),
    "max_budget_usd": (int, float),
    "max_spend_usd": (int, float),
    "max_emitted": int,
    "max_asks": int,
    "stall_s": (int, float),
    "context_budget": int,
    "context_warn_pct": int,
    "max_denials": int,
    "max_concurrent": int,
    "retries": int,
    "retry_backoff_base": (int, float),
    "max_corrections": int,
    "max_continuations": int,
    "max_turns_growth": (int, float),
}

#: The most corrections a kind may allow (`max_corrections`): each is more work in the
#: same session, its context growing, and an output still wrong after this many is
#: not converging.
MAX_CORRECTIONS_LIMIT = 20

#: The most continuation rounds a kind may allow (`max_continuations`): a launch that
#: reaches its turn cap this many times over needs another budget, not more rounds.
MAX_CONTINUATIONS_LIMIT = 10

#: The most a kind's `max_turns` may grow by on each fresh attempt (`max_turns_growth`).
MAX_TURNS_GROWTH_LIMIT = 10.0

assert set(TASK_TABLE_KEYS) <= {f.name for f in fields(KindConfig)}


def configs_from_tables(kinds, tables: dict[str, dict[str, Any]] | None = None) -> dict[str, Any]:
    """Per-kind KindConfig from the config's `[tasks.<kind>]` tables. A key no table gives
    takes the field's default (`DEFAULT_MAX_TURNS`, `DEFAULT_TIMEOUT_S`, ...)."""
    tables = tables or {}
    return {k: KindConfig.build({}, tables.get(kind_name(k))) for k in kinds}


def with_context_warn(configs: dict[str, Any], default_pct: int | None) -> dict[str, Any]:
    """Give `[defaults].context_warn_pct` to each kind that has a `context_budget` and no
    `context_warn_pct` of its own."""
    if default_pct is None:
        return configs
    return {k: c.with_(context_warn_pct=default_pct) if c.context_budget and c.context_warn_pct is None else c for k, c in configs.items()}


def context_warn_problems(configs: dict[str, Any]) -> list[str]:
    """One message per kind with a `context_warn_pct` but no `context_budget` to be a percent of."""
    return sorted(
        f"kind {kind_name(k)} has context_warn_pct = {c.context_warn_pct} but no context_budget: "
        f'set context_budget in [tasks.{kind_name(k)}], or agent_task({kind_name(k)!r}, table={{"context_budget": ...}})'
        for k, c in configs.items()
        if c.context_warn_pct is not None and not c.context_budget
    )


def default_budgets(kinds: Iterable[Any], tables: Mapping[str, Mapping[str, Any]]) -> list[str]:
    """One line per kind whose task table, as a run resolves it (`tables`), gives no `max_turns`
    or no `timeout_s`, so that its launches run on the default (`DEFAULT_BUDGETS`), saying how
    to give it one. The question is "did a table say so", not "does the value look like a
    default": a value of 50 set on purpose is not reported."""
    out = []
    for k in kinds:
        name = kind_name(k)
        lacking = {key: value for key, value in DEFAULT_BUDGETS.items() if key not in tables.get(name, {})}
        if lacking:
            given = ", ".join(f"{key} = {value:g}" for key, value in lacking.items())
            example = ", ".join(f'"{key}": ...' for key in lacking)
            out.append(f"kind {name} runs on the default {given}: set it in [tasks.{name}], or agent_task({name!r}, table={{{example}}})")
    return sorted(out)
