"""The facts a run records, one type each, used by every layer that writes or reads them.

A task's result (`TaskResult`), the run's files (`journal.jsonl`, `plan.jsonl`,
`flow_calls.jsonl`, `deferred.jsonl`, `rests.jsonl`, `services.jsonl`) and the monitor's HTTP API all hold
these values; each is defined here once, as a pydantic model, so a file row and an API
response are the same type. Values are frozen. Nothing here imports anything outside the
standard library and pydantic.

* `RecordModel`: the base of every model of a run record: a reader ignores a field it does
  not know.
* `Executor`: who executes a task.
* `Loop`, `Frame`: a flow path (`Origin.flow`, plan and flow call `flow`).
* `Changes`: the files one attempt changed.
* `Raised`: the exception a Python task's function raised, and the line of its source it
  passed through last.
* `TokenUsage`, `OtherModel`, `Hop`: one launch of an attempt on one route.
* `SafetyStop`: a safety classifier that stopped part of a launch, which went on.
* `Window`, `WINDOWS`, `QuotaWindow`, `QuotaReading`: a subscription's utilization, as a
  coding agent reports it, and the windows it is measured over.
* `Rest`, `SkippedHop`, `RestEvent`: a credential that rests on its quota, a hop an
  attempt passed over because of it, and a line of `rests.jsonl`.
* `DeferralCause`: why a task was deferred, as data.
* `TimeBoxRecord`: a time box a flow call entered, as `flow_calls.jsonl` records it.
* `ServiceEvent`: a service's start or stop, a line of `services.jsonl`.
"""

from __future__ import annotations

from collections.abc import Mapping
from datetime import timedelta
from typing import Any, ClassVar, Literal, NamedTuple

from pydantic import AliasChoices, BaseModel, ConfigDict, Field


class RecordModel(BaseModel):
    """The model of a run record, or of a part of one: a reader ignores a field it does not
    know, so this release reads the records a later release of the same run format writes
    (a new field breaks nothing: `docs/compatibility.md`). A model that keeps such a field
    and writes it again says so with `extra="allow"`; no model of a record forbids one.

    A writer still writes only the fields declared: a model dumps nothing else, and a
    misspelled keyword argument or attribute is a type error."""

    model_config: ClassVar[ConfigDict] = ConfigDict(extra="ignore")


#: Who executes a task: a coding agent, or this process in Python (`Task.executor`).
Executor = Literal["agent", "python"]


# --- flow path ---------------------------------------------------------------


class Loop(RecordModel):
    """A `for` or `while` loop of an async flow around a call site, and the pass the call
    site was in."""

    model_config: ClassVar[ConfigDict] = ConfigDict(frozen=True, serialize_by_alias=True)

    line: int = Field(description="the loop's first line, which names it")
    pass_: int | None = Field(
        validation_alias=AliasChoices("pass", "pass_"),
        serialization_alias="pass",
        description="one iteration of this loop, numbered from 1 since the loop was last entered in that frame; null when not counted",
    )


class Frame(RecordModel):
    """One frame of a flow path (outermost first): a call site in flow code where a task
    was created. A comprehension is not a loop."""

    model_config: ClassVar[ConfigDict] = ConfigDict(frozen=True, serialize_by_alias=True)

    function: str = Field(description="`module.qualname`")
    file: str = Field(description="relative to the run's working directory when under it, else as recorded")
    line: int
    loops: tuple[Loop, ...] = Field(
        default=(),
        description="the loops of an async flow whose pass `line` was in, outermost first; empty outside a loop and for any other frame",
    )


# --- changes -----------------------------------------------------------------


class Changes(RecordModel):
    """The files one attempt changed under its task's `changes` patterns, as paths relative
    to its task's working directory (`Task.cwd`, else the run's): those it `created`, `modified` and `deleted`. Of a failed
    attempt's created files, `removed` lists those the runner removed, and `kept` those it
    left in place because the kind keeps them (`keep_failed_changes`)."""

    model_config: ClassVar[ConfigDict] = ConfigDict(extra="allow", frozen=True)

    created: tuple[str, ...] = ()
    modified: tuple[str, ...] = ()
    deleted: tuple[str, ...] = ()
    #: The created files removed because the attempt failed.
    removed: tuple[str, ...] = ()
    #: The created files left in place though the attempt failed: its kind keeps them
    #: (`keep_failed_changes`).
    kept: tuple[str, ...] = ()


class Raised(RecordModel):
    """The exception a Python task's function raised in one attempt: its class (`type`, with
    its module unless a builtin) and message, and the last line of the function's own body
    the exception passed through (`file`, `line`): the line that raised it, or the call that
    led to the line that did. `file` is the function's source file as its kind's definition
    names it (relative to the run's working directory when under it); empty, with `line`
    None, when no frame of the function is known (a function without source)."""

    model_config: ClassVar[ConfigDict] = ConfigDict(extra="allow", frozen=True)

    type: str
    message: str = ""
    file: str = ""
    line: int | None = None


class Played(RecordModel):
    """The recording a replayed attempt played: the `key` it was recorded for, and the
    `fingerprint` and `outside` state digest it was recorded with (empty when the recording
    holds none). A replay plays a recording by its key: compared with the task's own
    fingerprint, these say whether the task's work was what the recording did."""

    model_config: ClassVar[ConfigDict] = ConfigDict(extra="allow", frozen=True)

    key: str
    fingerprint: str = ""
    outside: str = ""


# --- hop ---------------------------------------------------------------------


class TokenUsage(RecordModel):
    """Tokens summed over API calls: an attempt's (its rounds and hops, in `JournalRow.usage`)
    or one hop's (`Hop.usage`)."""

    model_config: ClassVar[ConfigDict] = ConfigDict(extra="allow")

    input: int = 0
    output: int = 0
    #: Input served from the prompt cache.
    cache_read: int = 0
    #: Input written to the prompt cache.
    cache_creation: int = 0
    #: API calls the coding agent made.
    calls: int = 0
    #: The whole input of the attempt's first API call (cache included): what the coding agent
    #: loads before the task starts (system prompt, tools, the prompt). None when no call was read.
    resident: int | None = None
    #: The peak context: the whole input of the largest API call (cache read and cache write
    #: included), the largest over every hop and round summed here. None when no call was read.
    peak_context: int | None = None
    #: The context window of the model whose call is the peak context, as the coding agent
    #: reports it (`LaunchResult.context_window`); None when it reports none.
    context_window: int | None = None


class OtherModel(RecordModel):
    """What a hop spent on a model other than its own (`Hop.other_models`)."""

    model_config: ClassVar[ConfigDict] = ConfigDict(extra="allow", frozen=True)

    #: Part of the hop's `cost_usd`; None when the coding agent reported none.
    cost_usd: float | None = None
    input: int = 0
    output: int = 0
    cache_read: int = 0
    cache_creation: int = 0

    def plus(self, other: OtherModel) -> OtherModel:
        """This spend and `other`'s, summed: the costs reported, None when neither reported one."""
        known = [c for c in (self.cost_usd, other.cost_usd) if c is not None]
        return OtherModel(
            cost_usd=sum(known) if known else None,
            input=self.input + other.input,
            output=self.output + other.output,
            cache_read=self.cache_read + other.cache_read,
            cache_creation=self.cache_creation + other.cache_creation,
        )


class RefusedRequest(RecordModel):
    """A request a confined launch's egress refused (`403`)."""

    name: str
    port: int
    why: Literal["method", "name", "unresolved", "address"] = Field(
        description="not a request it takes, a name not listed, a name that resolves to nothing, or one with an address it refuses"
    )


class HopConfinement(RecordModel):
    """How its worker confined a hop's launch: whether the confinement held, the requests its
    egress answered and refused, and the first of those it refused (`launches.jsonl` holds the
    rest of the record, `LaunchConfinement`)."""

    held: bool
    requests: int
    refused: int
    first_refused: list[RefusedRequest] = Field(default_factory=list)


class Hop(RecordModel):
    """One launch of an attempt on one route of its failover chain: where it ran and how
    it ended."""

    model_config: ClassVar[ConfigDict] = ConfigDict(extra="allow", frozen=True)

    #: The route's label in its chain (`Route.label`).
    route: str = ""
    #: The coding agent that ran the launch.
    agent: str = ""
    model: str = ""
    #: The `[credentials.<name>]` this hop authenticated as (a hop may change it).
    credential: str = ""
    #: The worker it ran on (`[workers.<name>]`); "" for this host.
    worker: str = ""
    #: How its worker confined it; None for a launch not confined.
    confinement: HopConfinement | None = None
    stop: str = ""
    wall_s: float = 0.0
    #: The turns the hop's launch made (its rounds' summed); None when its reader could not count them.
    num_turns: int | None = None
    #: The budget the hop's launch ran under, each round of it: its turn cap and its deadline.
    max_turns: int | None = None
    timeout_s: float | None = None
    #: What the coding agent reported this hop cost, in USD (its rounds summed); None when no
    #: round reported a cost. With `cost_unknown`, the hop cost at least this.
    cost_usd: float | None = None
    #: How many of the hop's launch rounds reported no cost (an unknown cost); 0 when `cost_usd`
    #: is what the hop cost.
    cost_unknown: int = 0
    #: What the coding agent reported the hop's launch would cost at its list prices, in USD,
    #: on a flat-rate login (its rounds summed): its list-price estimate, never a cost
    #: (`LaunchResult.list_price_usd`). None on a metered credential, or when none was reported.
    list_price_usd: float | None = None
    #: How the hop's credential is billed: `metered`, or `flat-rate`, a login whose `cost_usd` is
    #: 0 (`LaunchResult.billing`); None when no backend judged it.
    billing: Literal["metered", "flat-rate"] | None = None
    #: Where `billing` came from: `declared`, the credential's table, or `agent`, what the coding
    #: agent tells from the host (`LaunchResult.billing_from`).
    billing_from: Literal["declared", "agent"] | None = None
    #: This hop's tokens (its rounds, and pool members tried on it, summed); None when it
    #: reported no API call. The attempt's `usage` is every hop's.
    usage: TokenUsage | None = None
    #: What the hop spent on models other than `model`, by model (Claude Code summarizes a
    #: fetched page on a smaller one); their cost is in `cost_usd`, their tokens not in `usage`.
    other_models: dict[str, OtherModel] = Field(default_factory=dict)


#: The part of a launch a safety stop stopped (`SafetyStop.part`): a response of the
#: launch's own model, a request of a model that a tool calls, or one the coding agent
#: counted in words its reader does not recognize.
SafetyStopPart = Literal["response", "tool", "unread"]


class SafetyStop(RecordModel):
    """A safety classifier that stopped part of a launch while the launch went on (Claude
    Code reports them). `response`: it stopped a response of the launch's own model, whose
    unfinished tool calls did not run; the coding agent tells the model and goes on.
    `tool`: it refused a request of a model that a tool calls (Claude Code's `WebFetch`
    summarizes a page on a smaller model), and the tool call ended in an error. `unread`:
    the coding agent counted one whose words its reader does not recognize. The launch
    ends as it would have (`completed`, often); a refusal that ends the launch is stop
    `refused` instead."""

    model_config: ClassVar[ConfigDict] = ConfigDict(extra="allow", frozen=True)

    part: SafetyStopPart
    #: When it was seen; empty when the coding agent's event carries no time.
    ts: str = ""
    #: The model whose safeguards stopped it, as the coding agent names it (`Sonnet 5.5`); empty when not said.
    model: str = ""
    #: The classifier's category (`cyber`); empty when not said.
    category: str = ""
    #: The tool whose call it stopped: the tool that ended in an error (`tool`), or the
    #: first tool call the stopped response left unfinished (`response`); empty when none.
    tool: str = ""
    #: The provider's ids of the stopped request and message, for its support; empty when not said.
    request_id: str = ""
    message_id: str = ""


# --- quota -------------------------------------------------------------------

#: A subscription's window that a quota cap names and every coding agent's reading gives:
#: the 5-hour and the weekly one. A reading may name others (`QuotaReading.windows`: a
#: model's own week, `seven_day_opus`), which no cap names.
Window = Literal["five_hour", "seven_day"]


class WindowSpec(NamedTuple):
    """What one `Window` is: its name in a sentence, and how long a reading of it stands
    when the reading names no reset."""

    words: str
    length: timedelta


#: Every `Window`, in order: the one table routing, the trends and `Rest` read.
WINDOWS: dict[Window, WindowSpec] = {
    "five_hour": WindowSpec("5-hour", timedelta(hours=5)),
    "seven_day": WindowSpec("weekly", timedelta(days=7)),
}


_SPECS: dict[str, WindowSpec] = {name: spec for name, spec in WINDOWS.items()}


def window_spec(name: str) -> WindowSpec | None:
    """The `WINDOWS` entry of a window named `name`; None for another window (`seven_day_opus`)."""
    return _SPECS.get(name)


def window_words(name: str) -> str:
    """A window's name in a sentence (`5-hour`, `weekly`); another window keeps its own name."""
    spec = window_spec(name)
    return spec.words if spec is not None else name


class QuotaWindow(RecordModel):
    """One window of a reading: its utilization (%) and when it resets (ISO 8601)."""

    model_config: ClassVar[ConfigDict] = ConfigDict(extra="allow", frozen=True)

    pct: float | None = None
    resets_at: str | None = None


class QuotaReading(RecordModel):
    """A subscription's utilization during a launch, from one of these sources:

    * Claude Code: in its stream, when a session starts or resumes;
    * Codex: in its stream, with each API call of a ChatGPT login;
    * omp (`omp`, `omp-rpc`): at each launch, what the account's latest request reported
      (`omp usage --json`, read before the launch: `Backend.usage_reading`);
    * opencode and pi: for an OpenCode Go model only, OpenCode's usage endpoint, read by
      contraagent before each launch (`Backend.usage_reading`); the agents report none;
    * agy: at each launch of a Google login, the plan's usage for the group of models the
      launch's model is in (`agy -p /usage`, read before the launch: `Backend.usage_reading`).

    Account-wide: it includes whatever else used the same account, parallel tasks too.
    `LaunchResult.quota` holds a launch's, the journal's `quota` an attempt's that give a
    5-hour or weekly utilization."""

    model_config: ClassVar[ConfigDict] = ConfigDict(extra="allow", frozen=True)

    #: When this process received the reading (UTC ISO 8601). The utilization is
    #: account-wide, as of the API call it came with.
    observed_at: str | None = None
    #: The `[credentials.<name>]` of the session that reported it: whose account the
    #: utilization is (filled in by the runner, which knows the credential). Readings of
    #: different credentials do not compare.
    credential: str = ""
    five_hour_pct: float | None = None
    five_hour_resets_at: str | None = None
    seven_day_pct: float | None = None
    seven_day_resets_at: str | None = None
    status: str = ""
    #: Which account reported it: a 12-hex-digit digest that tells accounts apart and reveals
    #: none; '' when not known. One credential can stand
    #: for two accounts (`ambient` on two coding agents, a replaced token): their readings do
    #: not compare.
    account: str = ""
    #: The window `status` and `threshold_pct` are about (`five_hour`, `seven_day`, ...):
    #: Claude Code's `rateLimitType`.
    status_window: str = ""
    #: The utilization (%) past which `status` warns (Claude Code's `surpassedThreshold`).
    threshold_pct: float | None = None
    #: Usage past the limit, billed as extra: its status (`allowed`, `rejected`, ...), why it
    #: is off, and whether this request used it (Claude Code's `overageStatus`,
    #: `overageDisabledReason`, `isUsingOverage`).
    overage_status: str = ""
    overage_disabled_reason: str = ""
    using_overage: bool | None = None
    #: Every window the reading names, by its name (`five_hour`, `seven_day`, a model's own
    #: such as `seven_day_opus`): its utilization (%) and its reset. `five_hour_pct` and
    #: `seven_day_pct` are two of them.
    windows: dict[str, QuotaWindow] = Field(default_factory=dict)
    #: What else the coding agent sent with the reading, by its own name: a newer field
    #: this reader does not name yet.
    extra: dict[str, Any] = Field(default_factory=dict)

    @classmethod
    def from_windows(cls, windows: Mapping[str, QuotaWindow], **fields: Any) -> QuotaReading:
        """A reading of `windows` (by name), its `five_hour_*` and `seven_day_*` fields
        taken from those two; `fields`: the rest."""
        five, week = windows.get("five_hour"), windows.get("seven_day")
        return cls(
            five_hour_pct=five.pct if five is not None else None,
            five_hour_resets_at=five.resets_at if five is not None else None,
            seven_day_pct=week.pct if week is not None else None,
            seven_day_resets_at=week.resets_at if week is not None else None,
            windows=dict(windows),
            **fields,
        )

    def named_windows(self) -> dict[str, QuotaWindow]:
        """Every window the reading gives a utilization or a reset for, by name: each
        window of its fields (`five_hour`, `seven_day`), then those of `windows` (which win
        for the same name)."""
        named: dict[str, QuotaWindow] = {
            w: QuotaWindow(pct=getattr(self, f"{w}_pct"), resets_at=getattr(self, f"{w}_resets_at")) for w in WINDOWS
        }
        named.update(self.windows)
        return {k: v for k, v in named.items() if v.pct is not None or v.resets_at}


# --- rest --------------------------------------------------------------------


class Rest(RecordModel):
    """Why credential `credential` rests: past the cap of one window (`window` `five_hour`
    or `seven_day`, its reading `pct`, the cap `cap`), or by the quota rule (`rule`, what it
    said, `reading`, the reading it judged; `window` empty), or because a launch as it was
    refused (`stop` `auth_failed`: a 401 or 403), on that launch's coding agent `agent` and
    model `model` only, for the rest of the run. `until`, ISO 8601: when the
    window resets, for a cap; for the rule, the end it gave, else when the reading it judged
    stops standing (its earliest reset); empty when unknown, and for a refused credential."""

    model_config: ClassVar[ConfigDict] = ConfigDict(extra="allow", frozen=True)

    credential: str
    window: Literal["", Window] = ""
    pct: float | None = None
    cap: float | None = None
    rule: str = ""
    until: str = ""
    #: The account whose reading it is (`QuotaReading.account`); '' when not known.
    account: str = ""
    #: The reading the quota rule judged: `{observed_at, windows: {<window>: {pct, resets_at}}}`;
    #: None for a cap's rest.
    reading: dict[str, Any] | None = None
    #: `auth_failed` for a credential a launch was refused as; '' for a quota rest.
    stop: Literal["", "auth_failed"] = ""
    #: The coding agent a refused credential rests on; '' for a quota rest, which holds on every one.
    agent: str = ""
    #: The model a refused credential rests on; '' for a quota rest, which holds on every one.
    #: A skipped hop's is the hop's model.
    model: str = ""

    def text(self) -> str:
        """The rest in one line, for logs and the CLI: `personal rests: 5-hour usage 93%, max 90%`,
        `personal rests on claude/m1: authentication failed (auth_failed)`."""
        if self.stop:
            return f"{self.credential} rests on {self.agent}/{self.model}: authentication failed ({self.stop})"
        if self.rule:
            return f"{self.credential} rests: {self.rule}"
        return f"{self.credential} rests: {window_words(self.window)} usage {self.pct or 0:.0f}%, max {self.cap or 0:g}%"

    def to_dict(self) -> dict[str, Any]:
        """The rest as `rests.jsonl` and a deferral's cause record it: a cap's rest names no
        reading, a quota rest no stop, coding agent or model."""
        empty = {k for k in ("stop", "agent", "model") if not getattr(self, k)}
        return self.model_dump(mode="json", exclude=empty | ({"reading"} if self.reading is None else set()))

    def skipped(self, route: str, model: str) -> SkippedHop:
        """The hop `route` (its label) on `model` passed over because of this rest."""
        return SkippedHop.model_validate({**self.to_dict(), "route": route, "model": model})


class SkippedHop(Rest):
    """A hop of the failover chain an attempt passed over without a launch, because its
    credential rested: its route label and model (`model`), and the rest."""

    route: str = ""


class RestEvent(Rest):
    """One line of `rests.jsonl`: `event` `start` when the credential began resting (with
    its rest), `end` when it was found not resting again (with the rest that ended)."""

    ts: str
    event: Literal["start", "end"]


# --- deferral ----------------------------------------------------------------


class DeferralCause(RecordModel):
    """Why a task was deferred, as data (`Deferral.cause`). `cause`: `deadline`,
    `grace_window` (a task of a shield box past the run's grace window), `cannot_finish` (`need_s`, `left_s`),
    `dependency_not_queued` (a task it comes after was never queued), `no_capacity` (a claim
    capacity or its kind's cap is 0), `dependency_cycle` (the tasks it comes after wait for
    each other, or for it), `dependency_deferred` (written by releases before 0.7: a task
    whose output it read was deferred, `dependency`), `rest` (the credential of every hop it could take rests:
    `rests`), `run_spend` (the run spent its run spend cap, `max_run_spend_usd`), or a runner's
    own name. A field a cause does not have is left unset, and `deferred.jsonl` records only
    the fields set."""

    model_config: ClassVar[ConfigDict] = ConfigDict(frozen=True)

    cause: str
    need_s: float | None = Field(default=None, description="`cannot_finish`: the work it needed, in seconds")
    left_s: float | None = Field(default=None, description="`cannot_finish`: the time left before the deadline, in seconds")
    time_box: str | None = Field(
        default=None,
        description="`deadline`, `grace_window`, `cannot_finish`: the time box whose deadline it is, `<flow call>#<number>` "
        "(`TimeBox.name`), which catches the deferral; null for the run's",
    )
    rests: tuple[SkippedHop, ...] = Field(default=(), description="`rest`: each hop passed over and why its credential rests")
    dependency: str | None = Field(
        default=None, description="`dependency_deferred` (releases before 0.7): the key of the deferred task whose output it read"
    )

    def to_dict(self) -> dict[str, Any]:
        """The cause as `deferred.jsonl` records it: the fields set."""
        return self.model_dump(mode="json", exclude_unset=True)


# --- time box ----------------------------------------------------------------


class TimeBoxRecord(RecordModel):
    """A time box that the code of a flow call entered (`contraagent.time_box`, `TimeBox`), as
    `flow_calls.jsonl` records it."""

    model_config: ClassVar[ConfigDict] = ConfigDict(frozen=True)

    number: int = Field(ge=0, description="its number among the time boxes of its flow call, from 0")
    deadline: str = Field(description="when it passes, fixed as the flow call entered it (UTC ISO 8601)")
    deadline_s: float = Field(description="the seconds it was made with")
    shield: bool = Field(
        default=False,
        description="a shield box (`time_box(seconds, shield=True)`): its tasks launch past the deadlines of the boxes "
        "outside it, up to its own and the end of the run's grace window",
    )
    expired: bool = Field(
        default=False,
        description="it caught the deferral of a task it deferred, which ended its block; the box's row is written again then",
    )


# --- service -----------------------------------------------------------------

#: Why a service stopped: the run ended (`run_end`), the run was stopped by a signal
#: (`interrupted`), or a Python task restarted it (`restart`), which starts it again.
ServiceStopCause = Literal["run_end", "interrupted", "restart"]


class ServiceEvent(RecordModel):
    """One line of `services.jsonl`: the service a claim name stands for started (`event`
    `start`) or stopped (`stop`). A start with an `error` did not start; a stop with an
    `error` raised while it stopped, and the service counts as stopped."""

    model_config: ClassVar[ConfigDict] = ConfigDict(extra="allow", frozen=True)

    ts: str = Field(description="when the start or the stop ended (UTC ISO 8601)")
    event: Literal["start", "stop"]
    name: str = Field(description="the claim name the service stands for")
    key: str | None = Field(default=None, description="`start`: the task whose claim started it, or the Python task that restarted it")
    address: str | None = Field(default=None, description="`start`: what the service gave its tasks to reach it; null for none")
    cause: ServiceStopCause | None = Field(default=None, description="`stop`: why it stopped")
    error: str | None = Field(
        default=None, description="the exception of a start that failed or a stop that raised; null when it went well"
    )
    wall_s: float = Field(default=0.0, description="how long the start or the stop took, in seconds")
