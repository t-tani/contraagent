"""The monitor's HTTP contract: one pydantic model per response and per live-feed event.

`Monitor` (core.py) computes its views as plain dicts so a Python caller can
use them without a web stack; the server validates each one against the
model here before it reaches the wire, and FastAPI publishes these models as
the OpenAPI document (`/api/openapi.json`, committed as `openapi.json` next to
this file). A front end built against that document is built against this
module.

Two rules keep the wire stable:

* Responses are serialized with `exclude_unset`: a key the core did not emit
  is not invented on the wire, so an optional field here (a contract
  spec's `status`, `fresh` ...) is absent rather than `null`
  when it does not apply. Readers must treat every non-required field as
  possibly missing.
* Shapes the monitor builds itself forbid unknown keys (`extra="forbid"`),
  so a key added in core.py without being declared here fails the tests
  instead of drifting silently. Shapes that pass a file another component
  wrote straight through (journal rows, plan rows, contract records, task
  definitions) and shapes a domain extends (a panel body, the `task_detail`
  callback's keys, a custom backend's transcript events) allow extra keys, and
  say so. The model of a run record a shape holds (`Frame`, `DeferralCause`,
  `PreflightRecord` ...) is a `RecordModel`: it drops a key it does not know,
  so the monitor reads a run that a later release of its run format wrote.

Bump `API_VERSION` when a field is removed, renamed or changes meaning
(major), or added (minor).
"""

from __future__ import annotations

from typing import Annotated, Any, ClassVar, Literal, get_args

from pydantic import (
    BaseModel,
    ConfigDict,
    Discriminator,
    Field,
    Tag,
    TypeAdapter,
    ValidationError,
    WrapValidator,
    field_validator,
    model_validator,
)

# The record types a run writes are part of this contract: a response holds them as they are.
from contraagent._internal.dispatch.flow import FlowState
from contraagent._internal.dispatch.records import (
    DeferralCause,
    Executor,
    Frame,
    Rest,
    RestEvent,
    SafetyStopPart,
    ServiceStopCause,
    TimeBoxRecord,
    TokenUsage,
)
from contraagent._internal.execution.schemas import JournalRow, PlanRow, QuotaReading
from contraagent._internal.routing.preflight import PreflightRecord
from contraagent._internal.routing.quota import QuotaCap
from contraagent._internal.runs.cancels import CancelCause
from contraagent._internal.runs.notices import NoValue as AnswerNoValue
from contraagent._internal.runs.notices import Outcome as NoticeOutcome
from contraagent._internal.runs.notices import Refusal as NoticeRefusal
from contraagent._internal.runs.notices import Sender as NoticeSender

API_VERSION = "4.0.0"


class Closed(BaseModel):
    """A shape the monitor builds itself: every key is declared here."""

    model_config: ClassVar[ConfigDict] = ConfigDict(extra="forbid")


class Open(BaseModel):
    """A shape that carries keys another component or a domain chose: the declared
    fields are what the monitor and its UI rely on, the rest pass through."""

    model_config: ClassVar[ConfigDict] = ConfigDict(extra="allow")


# --- /api/info -------------------------------------------------------------


class PanelInfo(Closed):
    """A panel a domain registered: its tab label, tooltip and glyph, and what it is
    computed over (`run`: one run, a tab of the run; `trends`: the runs of a period)."""

    name: str
    title: str
    description: str
    icon: str
    scope: Literal["run", "trends"] = "run"
    tab: str = Field("", description="a trends panel's tab of the Trends page, with the panels of the same `tab`; '': on the first tab")


class ExportInfo(Closed):
    """What an export holds (`contraagent monitor export`): the monitor's views of some
    runs, written as files and read without a server."""

    exported_at: str = Field(description="when it was written, ISO 8601")
    runs: list[str] = Field(description="the runs it holds, newest activity first")
    left_out: list[str] = Field(description="the views it does not hold: `transcripts`, `processes`")
    redacted: list[str] = Field(
        description="what was taken out of the views: `paths` (made relative, else `<path>`), `host`, and each key named with --exclude"
    )


class Info(Closed):
    """What the UI shows before a run is picked: the title, the panel tabs to offer,
    and the version of this contract."""

    title: str
    panels: list[PanelInfo]
    api_version: str = Field(description="Version of this API contract (semver)")
    hosts: bool = Field(False, description="the runs come from many hosts (a hub): `/api/hosts` lists them")
    export: ExportInfo | None = Field(None, description="set only in an export: what it holds; a server never sends it")


# --- /api/runs -------------------------------------------------------------


class TaskCounts(Closed):
    """A run's tasks (not attempts) by how they ended. `not_started`: refused for
    an input, or waiting behind a task that failed; `running`: running now (in a
    live run); `waiting`: queued in a live run; `not_run`: deferred, or queued in a
    run that is no longer live (it will not run); `cancelled`: cancelled by flow code
    (`Pending.cancel`), or once no flow call waited for it (called with
    `.options(cancel_unawaited=True)`)."""

    total: int
    done: int
    partial: int = Field(0, description="tasks whose last result was `partial`: ok, the output a placeholder; not in `done`")
    failed: int
    not_started: int
    running: int = 0
    asked: int = Field(
        0, description="queued in a live run, waiting for the answer to a question it asked (plan state `asked`); not in `waiting`"
    )
    waiting: int
    not_run: int = 0
    skipped: int
    cancelled: int = 0


class AccountQuota(Closed):
    """One account's subscription utilization over a run. `last` was taken when the
    account's last session started, so it leaves out that session's own use."""

    credential: str
    account: str = Field("", description="the account the readings are of (`QuotaReading.account`); empty when not known")
    first: QuotaReading
    last: QuotaReading
    rests: list[CredentialRest] = Field(
        default_factory=list,
        description="its rests now (`/api/hosts`): those a live run began and that have not ended, nor passed their `until`",
    )


#: What `cost_unknown` is, wherever a total of costs holds one.
_COST_UNKNOWN = "the launch rounds that reported no cost (an unknown cost): with any, `cost_usd` is a lower bound"


class RunSummary(Closed):
    """One run directory, as the run picker lists it."""

    run: str
    run_group: str = Field(description="the label grouping runs (`Run(run_group=)`); the run id when none was given")
    attempts: int = Field(description="journal rows: finished task attempts")
    ok: int = Field(description="journal rows that passed, not counting `partial` ones")
    partial: int = Field(0, description="journal rows with stop `partial`")
    not_run: int = Field(0, description="journal rows of tasks that never ran: refused for an input (`invalid_input`) or skipped")
    tasks: TaskCounts
    cost_usd: float | None = Field(None, description="what the coding agents reported the run cost, in USD; null when none reported")
    cost_unknown: int = Field(0, description=_COST_UNKNOWN)
    list_price_usd: float | None = Field(
        None,
        description="what the run's launches on flat-rate logins would cost at the coding agents' list prices, in USD: "
        "their list-price estimate, never part of `cost_usd`; null when none reported one",
    )
    tokens: TokenUsage = Field(description="tokens of every attempt, summed")
    quota: list[AccountQuota] = Field(
        default_factory=list, description="per credential (account): the run's first and last utilization reading; highest weekly use first"
    )
    wall_s: int = Field(description="sum of the rows' wall time, rounded to seconds")
    last_ts: str = Field(description="ISO time of the last journal row, else the directory's mtime")
    kinds: dict[str, int] = Field(description="journal rows per task kind")
    running: bool = Field(description="the process that runs it is alive")
    unresponsive: bool = Field(False, description="its host last reported it alive and has stopped reporting (a hub only)")
    host_id: str = Field("", description="the host that drives it; empty when its run.json does not say")
    run_uid: str = Field("", description="the id no other run has, on any host; empty when its run.json does not say")
    started_at: str
    stub: bool = Field(
        False,
        description="a stub run: the stub agent, or a replay's recordings, played its tasks (`Pipeline(stub=)`, `contraagent run --stub`)",
    )
    replay: str = Field(
        "",
        description="a replay: the directory of the recordings it played (`Pipeline(replay=)`), and with `record_missing` "
        "recorded into (then `stub` is false, and each played attempt's journal row says `replayed`); empty otherwise",
    )
    row_extras: list[str] = Field(
        default_factory=list,
        description="the journal columns that are the pipeline's own (`Run(row_extras=)`), in the order they first appear",
    )


class HostSummary(Closed):
    """One host that drives runs."""

    host_id: str
    up: bool = Field(description="its reports keep arriving (a hub: a heartbeat within the TTL; one host: always)")
    last_seen: str = Field(description="when it last reported, ISO 8601; empty when it does not report (one host)")
    interval_s: float | None = Field(description="seconds between its reports; null when it does not report")
    runs: int = Field(description="its runs")
    running: int = Field(description="its runs whose process is alive")
    unresponsive: int = Field(description="its runs last reported alive since it stopped reporting")


class Hosts(Closed):
    """The hosts, and each account's utilization over every run of every host."""

    hosts: list[HostSummary]
    quota: list[AccountQuota] = Field(
        default_factory=list,
        description="per credential (account): its first and last utilization reading over every run; highest weekly use first",
    )


# --- /api/trends -------------------------------------------------------------


class TrendPeriod(Closed):
    """The period: days `from`..`to`, both included, in the time zone `tz` (an IANA name)."""

    model_config: ClassVar[ConfigDict] = ConfigDict(extra="forbid", populate_by_name=True)

    from_: str = Field(alias="from", description="the first day, YYYY-MM-DD")
    to: str = Field(description="the last day, YYYY-MM-DD")
    tz: str
    days: list[str] = Field(description="every day of the period, in order")


class TrendTotals(Closed):
    """The period's runs and attempts, summed."""

    runs: int = Field(description="runs with an attempt in the period, or started in it")
    attempts: int
    ok: int = Field(description="attempts that passed, not counting `partial` ones")
    partial: int = Field(0, description="attempts with stop `partial`: ok, counted apart from `ok`")
    cost_usd: float | None = Field(description="what the coding agents reported; null when no attempt reported a cost")
    cost_unknown: int = Field(0, description=_COST_UNKNOWN)
    wall_s: float
    tokens: TokenUsage


class TrendDay(Closed):
    """One day: its attempts (by when they ended), and its cost per group (`Monitor(groups=)`; a kind in none is its own)."""

    day: str
    cost_usd: dict[str, float] = Field(description="group -> cost, USD; a group with no cost reported is absent")
    attempts: int
    ok: int = Field(description="attempts that passed, not counting `partial` ones")
    partial: int = Field(0, description="attempts with stop `partial`: ok, counted apart from `ok`")


class TrendKind(Closed):
    """One kind over the period. A task is one key of one run; its last attempt in the period says how it ended."""

    kind: str
    group: str
    executor: Executor
    tasks: int
    tasks_ok: int = Field(description="tasks whose last attempt passed, not counting `partial` ones")
    tasks_partial: int = Field(0, description="tasks whose last attempt was `partial`")
    attempts: int
    ok: int = Field(description="attempts that passed, not counting `partial` ones")
    partial: int = Field(0, description="attempts with stop `partial`: ok, counted apart from `ok`")
    wall_s: float = Field(description="every attempt's wall time, summed")
    wall_s_median: float = Field(description="the median attempt's wall time")
    cost_usd: float | None
    cost_unknown: int = Field(0, description=_COST_UNKNOWN)
    tokens: TokenUsage


class TrendStop(Closed):
    """Attempts that ended on one `stop`, and by which kinds."""

    stop: str
    attempts: int
    kinds: dict[str, int]


class TrendDenial(Closed):
    """Tool calls the coding agent's permissions refused, of one tool (`launches.jsonl` `denied`)."""

    tool: str
    count: int
    kinds: dict[str, int]


class TrendSafetyStop(Closed):
    """Safety stops of one part, by one model (journal `safety_stops`): a safety classifier
    stopped part of a launch, which went on (`SafetyStop`)."""

    part: SafetyStopPart
    model: str = Field(description="the model whose safeguards stopped it, as the coding agent names it; empty when not said")
    count: int
    kinds: dict[str, int]


class TrendQuota(Closed):
    """One account's utilization of one window over the period: each day's and each hour's highest reading.
    A credential whose token was replaced has one entry per account."""

    credential: str
    account: str = Field("", description="the account the readings are of (`QuotaReading.account`); empty when not known")
    window: str = Field(description="`five_hour`, `seven_day`, or another window a reading names (`seven_day_opus`)")
    daily_peak: list[float | None] = Field(description="per day of `period.days`; null when no reading arrived that day")
    hourly_peak: list[float | None] = Field(
        description="per hour from the period's first instant (the first day's midnight in `tz`); null when no reading arrived in it"
    )


class TrendRest(RestEvent):
    """A start or end of a credential's rest (a `rests.jsonl` row), with its run."""

    run: str


class TrendDeferral(Closed):
    """A deferred task (`deferred.jsonl`), with its run; `cause` is `DeferralCause.cause`."""

    run: str
    ts: str
    key: str
    kind: str
    cause: str
    reason: str


class TrendRun(Closed):
    """One run of the period: its attempts in the period."""

    run: str
    run_group: str
    host_id: str
    started_at: str
    finished_at: str
    last_ts: str = Field(description="when its last attempt in the period ended; empty when it has none")
    attempts: int
    ok: int = Field(description="attempts that passed, not counting `partial` ones")
    partial: int = Field(0, description="attempts with stop `partial`: ok, counted apart from `ok`")
    cost_usd: float | None
    cost_unknown: int = Field(0, description=_COST_UNKNOWN)
    wall_s: float
    stub: bool


class TrendStarts(Closed):
    """Run starts by weekday (`weekdays`, Monday first) and hour (`hours`) in the period's time zone: `counts[weekday][hour]`."""

    weekdays: list[str]
    hours: list[int]
    counts: list[list[int]]


class Trends(Closed):
    """What the runs of a period add up to (`Monitor.trends`). `bodies`: the same numbers as
    panel bodies (`{"type": "blocks", ...}`), in English, for a page with no words of its own;
    `panels`: the trend panels a domain registered (`Panel(scope="trends")`)."""

    period: TrendPeriod
    totals: TrendTotals
    daily: list[TrendDay]
    kinds: list[TrendKind]
    models: list[ModelUsage]
    stops: list[TrendStop]
    denials: list[TrendDenial]
    safety_stops: list[TrendSafetyStop]
    quota: list[TrendQuota]
    rests: list[TrendRest]
    deferred: list[TrendDeferral]
    deferred_causes: dict[str, int]
    runs: list[TrendRun]
    starts: TrendStarts
    bodies: dict[str, dict[str, Any]]
    panels: list[PanelInfo]


# --- journal ---------------------------------------------------------------


class JournalPage(Closed):
    """Journal rows after a line offset; pass `total` back as `since` to get only newer rows."""

    entries: list[JournalRow]
    total: int


# --- plan ------------------------------------------------------------------

#: `failed`: ran and failed. `partial`: its last result was `partial` (ok, its output a
#: placeholder a resume makes again). `blocked`: did not start (refused for a missing or
#: off-contract input, or waiting behind a failed or blocked task). `cancelled`: the run
#: cancelled it, flow code's `Pending.cancel`, or called with `.options(cancel_unawaited=True)` and
#: waited for by no flow call any longer, and the cancel holds in every later invocation
#: (`cancels.jsonl`, cause `flow`), whatever its last attempt ended with; or its last result was
#: `cancelled`, as a cancel that a resume runs again ends it (cause `redone`). `asked`: in a live run, queued
#: and waiting for the answer to a question it asked (its run stopped `asked`): a question of
#: its current life, asked after its last journal row, to which its notices log holds no answer.
TaskState = Literal["pending", "running", "asked", "done", "partial", "failed", "skipped", "blocked", "cancelled"]


class ArrivalDeadline(Closed):
    """A time box's deadline an `Arrivals` gave the flow code: the box by its flow call and its number there."""

    call: str = Field(description="the id of the flow call whose code entered the time box (`contraagent.time_box`), or took the run's box")
    number: int = Field(description="the number of the time box among the boxes of that flow call, from 0")


class ArrivalOrderItem(Closed):
    """An item an `Arrivals` gave the flow code (`arrivals.jsonl`): a row a task emitted, a question
    it asked, the outcome of a notice flow code sent the task, the task's result, or a time box's deadline."""

    key: str = Field(description="the key of the task the item is of; empty for a time box's deadline, which is of no task")
    row: int | None = Field(
        None, description="the number of the row the task emitted, from 0; null for the task's result and any other item"
    )
    notice: int | None = Field(
        None,
        description="of the outcome of a notice flow code sent the task, the notice's place among the notices flow code "
        "sent the task in the invocation, from 0; null for any other item",
    )
    ask: int | None = Field(
        None, description="of a question the task asked, its number among the questions of its life, from 0; null for any other item"
    )
    deadline: ArrivalDeadline | None = Field(
        None, description="of a time box's deadline (`contraagent.time_box`), which box; null for any other item"
    )
    mark: str | int | None = Field(
        None,
        description="what the item is of: of a result, the `attempt_id` of its journal row; of a row or a question, the "
        "life of the task's emitted rows it is in; of an outcome, the ticket of its notice: its number in the task's notices "
        "log, or the refusal it got as it was sent; of a time box's deadline, the box's number; null when the run knew none",
    )


class ArrivalOrder(Closed):
    """The arrival order of one `Arrivals` of a flow call (`contraagent.arrivals`): the items it gave,
    in the order it gave them, as the run recorded it (`arrivals.jsonl`) and a resume follows it."""

    number: int = Field(description="its number among the `Arrivals` its flow call created, from 0")
    items: list[ArrivalOrderItem] = Field(description="the items it gave, in order")
    chosen_anew: int | None = Field(
        None,
        description="the place, from 0, of the first item that a resume chose anew in the order the items arrived, "
        "because the recorded item at that place could not come from the tasks it skipped; null when no resume did",
    )


class FlowCallNode(Closed):
    """One flow call (`flow_calls.jsonl`): one run of an async flow (the top flow, or an asyncio Task
    its code created), or the flow itself."""

    id: str = Field(description="`0` for the top flow, `<parent>.<n>` for a child")
    parent: str | None = Field(description="the parent flow call's id; null for a top flow")
    function: str = Field(description="`module.qualname` of the async def function (or of a flow that does not wait)")
    flow: list[Frame] = Field(
        default_factory=list, description="the flow path where the parent created it, with its loops' passes; empty for a top flow"
    )
    state: FlowState
    error: str | None = Field(None, description="`<type>: <message>` of what it raised (or what cancelling it raised); else null")
    raised_at: Frame | None = Field(
        None,
        description="for one that raised: where the exception left its own code (mostly the `await` that failed), "
        "its file as `flow` gives it; else null",
    )
    raised_by: str | None = Field(
        None,
        description="for one that raised: the key of the failed task the exception is, the same in every flow call "
        "it passes through; null for an exception of flow code's own",
    )
    time_boxes: list[TimeBoxRecord] = Field(
        default_factory=list,
        description="the time boxes its code entered (`async with contraagent.time_box(seconds)`), in that order, each "
        "with its number and the deadline it fixed; empty for none",
    )
    unawaited: list[str] = Field(
        default_factory=list,
        description="for a top flow call that ended: the keys of the tasks created in it or in the flow calls it started "
        "that nothing awaited, waited for with `after=` or returned; they ran all the same",
    )
    arrivals: list[ArrivalOrder] = Field(
        default_factory=list,
        description="the arrival order of each `Arrivals` its code created that gave an item the run recorded, by number",
    )


class PlanNode(PlanRow):
    """A queued task (a `plan.jsonl` row, passed through) with its state and
    layout. The journal fields (`wall_s` .. `attempts`) appear once it finished.
    The origin fields (`flow` .. `flow_call`) say where the flow created it."""

    state: TaskState
    level: int = Field(description="depth in the dependency graph, 0 for a task that waits for nothing")
    group: str
    wall_s: float = 0.0
    stop: str = ""
    route: str = ""
    attempts: int = 1
    deferred: str = Field(
        "",
        description="why the queue deferred it, never launched (`deferred.jsonl`): a deadline, a resting credential; empty when it was not",
    )
    deferred_cause: DeferralCause | None = Field(
        None, description="the same as data; null when it was not deferred, or the run recorded no cause"
    )
    deferred_at: str = Field("", description="when the queue deferred it (`deferred.jsonl`), ISO 8601; empty when it was not")
    cancelled: str = Field(
        "",
        description="why the run cancelled it (`cancels.jsonl`): the reason flow code gave (`Pending.cancel`), or `unawaited` "
        "(called with `.options(cancel_unawaited=True)`, and no flow call waited for it any longer); empty when it was not",
    )
    cancelled_cause: CancelCause | None = Field(
        None,
        description="the cause of that cancel (`cancels.jsonl`), what a resume does with it: `flow`, it holds in every later "
        "invocation; `redone`, its flow call had received a result that a resume redoes (a deferral, a failure) before it, so "
        "it held in its invocation only, and a resume runs the task again; null when it was not cancelled",
    )
    rerun: str = Field(
        "",
        description="why a resume ran it again although an earlier attempt of the run had finished it "
        "(its outside state changed, ...), from its last journal row; empty when no earlier attempt had",
    )


class CredentialRest(Rest):
    """A rest of one credential (`rests.jsonl`): why it began, when, and when it ended."""

    since: str = Field(description="when it began resting, ISO 8601")
    ended: str = Field("", description="when it was found not resting again, ISO 8601; empty while it rests (or the run ended first)")


class ServiceSpan(Closed):
    """One start of the service a claim name stands for (`services.jsonl`), with its stop."""

    name: str = Field(description="the claim name the service stands for")
    started_at: str = Field(description="when its start ended, ISO 8601")
    key: str = Field("", description="the task whose claim started it")
    address: str | None = Field(None, description="what it gave its tasks to reach it; null for none")
    start_s: float = Field(0.0, description="how long its start took, in seconds")
    start_error: str = Field("", description="the exception of a start that failed (the service did not start); empty when it started")
    stopped_at: str = Field("", description="when it stopped, ISO 8601; empty while it is up, or when the run ended with no stop recorded")
    stop_cause: ServiceStopCause | None = Field(None, description="why it stopped; null while it is up")
    stop_error: str = Field("", description="the exception its stop raised; empty when the stop went well")


class PlanGroup(Closed):
    """A group: a column of the pipeline view (a kind, the kinds `Monitor(groups=)` puts
    together, or the implementation kinds of a base kind), its members counted by state."""

    id: str
    label: str
    total: int
    done: int
    partial: int = 0
    failed: int
    running: int
    asked: int = 0
    pending: int
    skipped: int
    blocked: int
    cancelled: int = 0


class ModelUsage(Closed):
    """What a run's agent sessions spent on one model of one coding agent, from each
    journal row's hops (a failover's hops on two models count apart), a hop's spend on
    other models (`Hop.other_models`) on each of them. Python tasks have no model and are
    not counted."""

    agent: str
    model: str
    sessions: int = Field(
        description="hops: agent sessions launched on it (pool members tried on one hop count once); 0 for an other model only"
    )
    calls: int = Field(0, description="API calls")
    input: int = 0
    output: int = 0
    cache_read: int = 0
    cache_creation: int = 0
    cost_usd: float | None = Field(None, description="what the coding agent reported; null when no session on it reported a cost")
    cost_unknown: int = Field(0, description=_COST_UNKNOWN)
    wall_s: float = 0.0
    peak_context: int | None = Field(
        None, description="peak context: the largest input of one API call of a session on it (tokens); null when none reported one"
    )
    context_window: int | None = Field(
        None, description="its context window (tokens of one API call's input) as the coding agent reported it; null when none did"
    )


class RunSpendCap(Closed):
    """A run's run spend cap and what the run spent of it."""

    max_run_spend_usd: float = Field(
        description="the run spend cap of the run's latest invocation (`run.json`): "
        "the most every launch of the run may cost together, in USD"
    )
    spent_usd: float = Field(
        description="what every launch of the run cost, every invocation's and every run's it resumes from (`resume_from`), "
        "as its spend log counts it (`spend.jsonl`, its `charged` rows), in USD"
    )
    unknown_usd: float = Field(
        0.0,
        description="of `spent_usd`, what the launch rounds whose cost was not known were counted at, each its reservation "
        "(`spend.jsonl`, its `charged` rows marked `unknown`), in USD",
    )


class Plan(Closed):
    """The queued tasks, their groups, and the flow calls that created them. A run with
    no `flow_calls.jsonl` (its tasks queued by hand, not by a flow) has no flow call."""

    nodes: list[PlanNode]
    groups: list[PlanGroup]
    flow_calls: list[FlowCallNode] = Field(default_factory=list, description="in start order")
    quota_caps: list[QuotaCap] = Field(default_factory=list, description="the run's credentials that have quota caps (`run.json`)")
    quota_rule: str = Field("", description="`module.qualname` of the run's quota rule (`Pipeline(quota_rule=)`); empty for none")
    rests: list[CredentialRest] = Field(
        default_factory=list, description="each rest of a credential in the run (`rests.jsonl`), in start order"
    )
    models: list[ModelUsage] = Field(default_factory=list, description="each model the run's agent sessions ran on, in order of first use")
    services: list[ServiceSpan] = Field(
        default_factory=list, description="each start of a service of the run (`services.jsonl`), with its stop, in start order"
    )
    preflight: PreflightRecord | None = Field(
        None, description="what the run's preflight did (`run.json`); null when its run.json records none"
    )
    run_spend: RunSpendCap | None = Field(None, description="the run's run spend cap and what the run spent of it; null when it has none")


# --- forecast ----------------------------------------------------------------


class ForecastEntry(Closed):
    """The tasks of one tail key in the earlier run the forecast reads, and how many of them
    this run has created. A tail key is the flow path's function names, the kind, and the
    passes of the loops around it, each capped at 3."""

    kind: str = Field(description="the kind of the earlier run's first task of it")
    group: str = Field(description="the group its kind is drawn in (`PlanGroup.id`)")
    flow: list[str] = Field(description="the function names of its flow path, outermost first")
    passes: list[int | None] = Field(
        description="the passes of the loops around it, outermost first, each capped at 3 (3: the third pass and later); "
        "null for a loop whose pass was not recorded"
    )
    expected: int = Field(description="the tasks of it the earlier run created")
    created: int = Field(description="the tasks of it this run has created")
    remaining: int = Field(description="`expected` less `created`, never below 0")
    wall_s: float = Field(description="the wall time of the `remaining` tasks, at the earlier run's mean per task (every attempt counted)")
    cost_usd: float | None = Field(
        description="the cost of the `remaining` tasks in USD, at the earlier run's mean per task; null when the earlier run reported none"
    )


class Forecast(Closed):
    """The tasks the run is expected to create and has not yet, with their wall time and
    cost, from the run of the same flow that finished last before it started (`run.json`
    `flow`). A display only: the schedule never reads it, and a run that creates fewer or
    more tasks than the earlier run is no error."""

    flow: str = Field(description="`module.qualname` of the run's top flow (`run.json` `flow`); empty for a run of an earlier release")
    earlier_run: str = Field(description="the run it reads; empty when no run of the same flow finished before this one started")
    earlier_finished_at: str = Field(description="when the earlier run finished, ISO 8601; empty when there is none")
    entries: list[ForecastEntry] = Field(description="by tail key, in the order the earlier run created the first task of each")
    remaining: int = Field(description="the entries' `remaining`, summed")
    wall_s: float = Field(description="the entries' `wall_s`, summed")
    cost_usd: float | None = Field(description="the entries' `cost_usd`, summed; null when none has one")


# --- outputs (contracts) -----------------------------------------------------


class FileView(Closed):
    """A contract's file as it is now. `content` is the parsed JSON (for rows, the list of
    the lines that parse), else the text (cut at 20 000 characters, `truncated`), else null
    when unreadable."""

    exists: bool
    size: int = 0
    mtime: str = ""
    truncated: bool = False
    content: Any = None


class ContractField(Closed):
    """One top-level field of the model a contract file must satisfy."""

    name: str
    type: str = Field(description="JSON-schema type, `list[...]`, a `$ref` name, or `a|b` for a union")
    required: bool


ContractStatus = Literal["valid", "invalid", "refused", "pending", "failed", "running"]


class ContractSpec(Open):
    """One declared `OutputContract` / `InputContract` (its record, passed through,
    minus the raw JSON schema, which `fields` summarizes). `status`, `rounds`
    and `errors` are on outputs only."""

    io: Literal["output", "input"]
    path: str
    producer: str | None = Field(None, description="input: the key of the task whose output it is")
    format: Literal["json", "text", "jsonl"] | None = Field(
        None, description="what the file holds: one JSON document, any text, or rows (JSON Lines, `fields` those of one line)"
    )
    schema_name: str
    schema_ref: str = ""
    fresh: bool | None = None
    required: bool | None = None
    validators: list[str] = Field(default_factory=list)
    preserve: list[str] = Field(
        default_factory=list, description="output: JSON pointers to the parts of the file the task keeps as they were (`*`: every member)"
    )
    file: FileView
    fields: list[ContractField]
    status: ContractStatus | None = None
    rounds: int | None = Field(
        None,
        description="rounds of checks it took to pass, the first and each correction round (not the continuation rounds "
        "and the answer rounds), when the journal recorded it",
    )
    errors: list[str] = Field(default_factory=list)


class ContractRecord(Open):
    """What one task declared it reads and leaves behind (`contracts/<key>.json`)."""

    key: str
    kind: str = ""
    unit: str = ""
    executor: Executor = "agent"
    params: dict[str, str | int | float | bool] = Field(
        default_factory=dict, description="the task's params that are strings, numbers or booleans"
    )
    outputs: list[ContractSpec] = Field(default_factory=list)
    inputs: list[ContractSpec] = Field(
        default_factory=list,
        description="its input contracts (`InputContract`, from a `TaskAdapter` of the engine), checked before it starts",
    )


class OutputTally(Closed):
    valid: int
    invalid: int
    refused: int
    pending: int
    failed: int
    running: int


class Outputs(Closed):
    contracts: list[ContractRecord]
    tally: OutputTally = Field(description="output contracts per status")


# --- definitions -----------------------------------------------------------


class DefinitionFile(Open):
    """One file that defines a task: its instructions (a task without a plugin), the role's agent file, a skill, the schema ..."""

    path: str
    part: str
    text: str


class TaskDefinition(Open):
    """What defined one kind of task in this run (`definitions/<kind>.json`).
    Beyond `kind`, the keys are the task adapter's choice; these are the ones
    the bundled adapters write."""

    kind: str
    role: str | None = None
    plugin_dirs: list[str] = Field(default_factory=list)
    files: list[DefinitionFile] = Field(default_factory=list)
    plugin: bool | None = None
    name: str | None = None
    root: str | None = None
    params: str | None = None
    requires: list[str] = Field(default_factory=list)
    output: str | None = None
    output_from: Literal["file", "message"] | None = Field(
        None, description="agent task: `file`, the agent writes its output; `message`, its final message is the output"
    )
    validators: list[str] = Field(default_factory=list)
    preserve: list[str] = Field(
        default_factory=list, description="agent task: JSON pointers to the parts of its output file it keeps (`agent_task(preserve=)`)"
    )
    output_of: str | None = Field(None, description="agent task: the kind whose output file it writes (`agent_task(output_of=)`)")
    base_kind: str | None = Field(None, description="agent task: an implementation kind's base kind (`agent_task(implementations=)`)")
    tools: list[str] | None = Field(
        None, description="agent task: `[]`, a light launch with no tools (`agent_task(tools=())`); null, the tools its role allows"
    )
    executor: Executor | None = None
    function: str | None = Field(None, description="Python task: `module.qualname` of its function")
    signature: str | None = Field(None, description="Python task: the function's signature")
    doc: str | None = Field(None, description="Python task: the function's docstring")
    file: str | None = Field(None, description="Python task: the source file, relative to the run's working directory when inside it")
    line: int | None = Field(None, description="Python task: the function's first line in `file`")
    retries: int | None = Field(
        None,
        description="Python task: the fresh attempts after the first, each after an exception of `retry_on` (`@python_task(retries=)`)",
    )
    retry_on: list[str] | None = Field(None, description="Python task: the exception classes that give an attempt a fresh one")


# --- cursor ----------------------------------------------------------------


class StageEntry(Closed):
    """One transition of the cursor (`HistoryEntry`), its time as `datetime.isoformat` gives it."""

    name: str
    at: str


class UnitPosition(Closed):
    """One unit's place in the per-unit step sequence; `inflight` are the work
    items dispatched but not yet recorded."""

    stage: str | None
    step: str | None
    completed: list[str]
    loop_pass: int
    inflight: list[str]


class CursorView(Closed):
    """The run's resume cursor. The REST endpoint answers `{}` (every field
    absent) for a run that keeps none; the live feed sends `null`."""

    stage: str | None = None
    completed_stages: list[str] = Field(default_factory=list)
    history: list[StageEntry] = Field(default_factory=list)
    updated_at: str = ""
    units: dict[str, UnitPosition] = Field(default_factory=dict)
    markers: dict[str, list[dict[str, Any]]] = Field(default_factory=dict, description="free-form event lists by name")


# --- procs -----------------------------------------------------------------


class _Process(Closed):
    """What every process in the tree carries. `ProcNode` and `AgentProcess`
    differ only in whether the launch fields are required; as siblings they
    say so without a subclass narrowing its parent's optional fields, which
    type checkers reject."""

    pid: int
    age_s: int
    cmd: str = Field(description="the first three words of the command line")
    full_cmd: str
    children: list[ProcNode] = Field(default_factory=list)


class ProcNode(_Process):
    """A process in the run's tree (three levels deep at most). The launch fields
    are set on the topmost process of an agent launch."""

    key: str | None = None
    kind: str | None = None
    unit: str | None = None
    role: str | None = Field(None, description="the role it runs as, from the prompt's TELEMETRY line")
    model: str | None = None
    plugin: str | None = None


class AgentProcess(_Process):
    """One live agent launch: the topmost process of a coding-agent CLI, found by its
    `CONTRAAGENT_*` environment; for a launch on a worker, the topmost process the worker
    reports, on the worker's host (`worker`); or, for an agent behind a library-call
    backend (no child process), the run's own process, from its in-flight marker, with
    empty `cmd`, `full_cmd`, `role`, `model` and `plugin`."""

    key: str
    kind: str
    unit: str
    role: str = Field(description="the role it runs as, from the prompt's TELEMETRY line; empty when none")
    model: str
    plugin: str
    worker: str = Field(
        "",
        description="the worker that runs it (`[workers.<name>]`), whose host's processes `pid` and `children` are, "
        "as the worker last reported them; empty for this host",
    )
    started_at: str = Field(
        "",
        description="when the task's attempt started (its in-flight marker), ISO 8601, to the millisecond (to the second "
        "for a run of an earlier release); empty when no marker holds it",
    )


class InflightPythonTask(Closed):
    """A Python task running inside the run's own process."""

    key: str
    kind: str
    unit: str
    pid: int
    age_s: int
    started_at: str = Field(
        "",
        description="when the task's attempt started (its in-flight marker), ISO 8601, to the millisecond (to the second "
        "for a run of an earlier release); empty when no marker holds it",
    )


class Procs(Closed):
    """The run's live processes. Everything but the run's own fields is empty when it is not alive."""

    run: str
    alive: bool
    pid: int | None
    argv: list[str]
    started_at: str
    max_workers: int | None
    run_group: str
    launches: list[AgentProcess]
    tree: list[ProcNode]
    python_tasks: list[InflightPythonTask]


# --- one task --------------------------------------------------------------


class TaskLaunch(Closed):
    """A live launch of the task (a child process, a launch on a worker as the worker reports it, or an
    in-process marker with empty plugin/model/role/cmd)."""

    key: str | None
    kind: str | None
    unit: str | None
    pid: int | None
    age_s: int | None
    plugin: str | None
    model: str | None
    role: str | None
    cmd: str = Field(description="the full command line, cut at 600 characters")
    worker: str = Field("", description="the worker that runs it, on whose host `pid` is; empty for this host")


#: How a task is joined to an earlier one, by the plan row of the later: `given_from`, it was
#: given the earlier one's output in its params; `after`, it waits for the earlier one and
#: was not given its output (order only); `created_from`, its flow call created it after the
#: earlier one's result reached it.
Lineage = Literal["given_from", "after", "created_from"]


class UpstreamTask(Closed):
    """An earlier task: one this task was given from, waits for, or was created from."""

    key: str
    kind: str
    unit: str
    executor: Executor
    outputs: list[ContractSpec]
    lineage: list[Lineage] = Field(
        default_factory=list, description="how this task is joined to it, in the order `given_from`, `after`, `created_from`"
    )


class DownstreamTask(Closed):
    """A later task: one given from this task, waiting for it, or created from it."""

    key: str
    kind: str
    unit: str
    executor: Executor
    lineage: list[Lineage] = Field(
        default_factory=list, description="how it is joined to this task, in the order `given_from`, `after`, `created_from`"
    )


#: An input file's check as the task was about to start: `passed`, it had the content its
#: task call hashed; `refused`, it did not (it was gone or changed: the task did not start,
#: `invalid_input`); `not_checked`, the task has not started.
InputFileCheck = Literal["passed", "refused", "not_checked"]


class TaskInputFile(Closed):
    """An input file among the task's params (`plan.jsonl` `input_files`): its place in the
    params, its input root, its path and the SHA-256 of its content taken at the task call,
    the task whose output file it is, and its check as the task was about to start."""

    param: str = Field(description="its place in the params: the param's name, then a list's index or a field's name (`notes/0`)")
    root: str | None = Field(
        None,
        description="its input root (`InputFile.root`): a name of the run's `input_roots`, or `out` for an output file of "
        "the run; null for a file of the task's working directory",
    )
    path: str = Field(description="as the params hold it: relative to its input root, else to the task's working directory")
    sha256: str
    writer: str | None = Field(None, description="the key of the task it was given from whose output file it is; null for another file")
    check: InputFileCheck
    reason: str = Field("", description="for one `refused`: why, as the refusal names it; else empty")


class TaskIO(Closed):
    """The task's params, what it reads and leaves behind, and its neighbours in the plan."""

    params: dict[str, Any]
    inputs: list[ContractSpec] = Field(description="its input contracts (`ContractRecord.inputs`)")
    input_files: list[TaskInputFile] = Field(default_factory=list, description="the input files among its params")
    outputs: list[ContractSpec]
    executor: Executor
    upstream: list[UpstreamTask]
    downstream: list[DownstreamTask]


class EmittedRow(Closed):
    """A row the task emitted (`emitted/<key>.jsonl`): its number in its life, the attempt and
    the session that emitted it, when, and its JSON; of a row copied into its life from an earlier
    one, the life a session emitted it in."""

    seq: int = Field(description="its number in its life, from 0, in the order emitted; a question is numbered apart (`TaskAsk.number`)")
    attempt: int = Field(description="the attempt of the task that emitted it, from 0")
    session: str = Field(description="the session that emitted it: of an agent task, one session of its coding agent")
    at: str = Field(description="when it was written into its life (ISO 8601); empty when its line records no time")
    row: Any = Field(description="the row's JSON, an instance of the model its kind declares")
    carried_from: int | None = Field(
        None,
        description="of a row copied into this life from an earlier one as the task started again, the life it came from; "
        "null for a row a session emitted into this life",
    )


class EmittedLife(Closed):
    """The rows the task emitted in one of its lives: the task in one invocation of the run,
    every attempt of it in that invocation included. A life's questions are `TaskAsk`s and its
    notices `TaskNotice`s, which name it by the same number."""

    life: int = Field(description="the life's number, from 0, as the task's notices log numbers it (numbers may skip)")
    rows: list[EmittedRow] = Field(description="its rows, in the order emitted")
    ended: bool = Field(
        description="the life ended, as the task ended or was deferred; false while the task runs in it, "
        "and for a life the end of the run's process cut"
    )
    count: int | None = Field(description="how many rows the life holds, as its end counted them; null while it has not ended")


class NoticeHanding(Closed):
    """One time a session of the task was handed a notice."""

    session: str = Field(description="the session: of an agent task, one session of its coding agent; of a Python task, an attempt")
    point: str = Field(
        description="where: `start` and `resume` with a round's prompt, `turn` after a turn's tool calls, "
        "`final` as the agent would stop, `read` as a Python task read them (`contraagent.notices()`); "
        "a later release may add another"
    )
    at: str = Field(description="when (ISO 8601)")


class NoticePosition(Closed):
    """The id a notice of flow code has when flow code names none: the flow call that sent it
    and its number among the notices that flow call sent to the task."""

    call: str = Field(description="the flow call that sent it (`FlowCallNode.id`); empty for one sent outside every flow call")
    number: int = Field(description="its number among the notices that flow call sent to the task, from 0")


class TaskNotice(Closed):
    """A notice sent to the task (`notices/<key>.jsonl`), or one of flow code that was
    refused; in the order of the log. An answer to a question is not one: it is the
    question's (`TaskAsk.answer`)."""

    number: int | None = Field(description="its number, from 0 in the order sent; null for a refused one")
    text: str = Field(description="its text; of a refused one longer than the cap, its first characters (`length`)")
    sender: NoticeSender = Field(description="who sent it: `person` (`contraagent notice send`) or `flow` (`Pending.notify`)")
    id: str | NoticePosition | None = Field(
        None,
        description="of a notice of flow code, its id: the name flow code gave it (`Pending.notify(id=)`), else its position; "
        "null for a person's notice",
    )
    life: int = Field(description="the life of the task it was sent or refused in, from 0 (`EmittedLife.life`)")
    at: str = Field(description="when it was sent or refused (ISO 8601); empty when its line records no time")
    handed: list[NoticeHanding] = Field(default_factory=list, description="each session it was handed to, in the order handed")
    refused: NoticeRefusal | None = Field(
        None,
        description="why it was not sent: `ended`, the task's life had ended; `full`, the life held `max_notices` notices; "
        "`long`, it was longer than `max_notice_length`; `reused`, the life held a notice of its id with another text; "
        "null for a notice sent",
    )
    length: int | None = Field(None, description="a refused text's whole length in characters, when `text` holds only its first ones")
    outcome: NoticeOutcome | None = Field(
        None,
        description="of a notice of flow code, what became of it, as `await sent` gives it (`SentNotice`): `handed` once a session "
        "of the task took it, `untaken` once its life ended before any session took it, or its refusal; null while neither "
        "happened, and for a person's notice",
    )


class AnswerHanding(Closed):
    """One time a session of the task was handed an answer, as its `ask` tool asked for it (an
    `answered` row)."""

    session: str = Field(description="the session: one session of the task's coding agent")
    at: str = Field(description="when (ISO 8601); empty when its line records no time")


class TaskAnswer(Closed):
    """The answer to a question (`notices/<key>.jsonl`): flow code's, the run's with no value,
    or one refused."""

    number: int | None = Field(description="its number among the task's notices, from 0; null for a refused one")
    value: Any = Field(
        None, description="flow code's answer, an instance of the model its kind is answered with; null for an answer with no value"
    )
    no_value: AnswerNoValue | None = Field(
        None,
        description="why the run sent it with no value: `no_reader`, no flow call read the task's questions as it came; "
        "`no_answer`, nothing else would answer it; null for flow code's answer",
    )
    at: str = Field(description="when it was sent or refused (ISO 8601); empty when its line records no time")
    handed: list[AnswerHanding] = Field(default_factory=list, description="each session it was handed to, in the order handed")
    refused: NoticeRefusal | None = Field(
        None, description="why it was not sent: `ended`, the life that asked had ended; null for an answer sent"
    )


class TaskAsk(Closed):
    """A question the task's coding agent asked flow code (an `asked` row of
    `emitted/<key>.jsonl`), with its answer."""

    life: int = Field(description="the life of the task it was asked in, from 0 (`EmittedLife.life`)")
    number: int = Field(description="its number among the questions of its life, from 0, in the order asked")
    after: int = Field(
        description="how many rows of its life the task emitted before it: its place among them, in the order the task sent them"
    )
    attempt: int = Field(description="the attempt of the task that asked it, from 0")
    session: str = Field(description="the session that asked it: one session of the task's coding agent")
    at: str = Field(description="when it was asked (ISO 8601); empty when its line records no time")
    question: Any = Field(description="the question's JSON, an instance of the model its kind asks with")
    answer: TaskAnswer | None = Field(None, description="its answer; null while none was sent")


class TaskDetail(Open):
    """One task, by its key. Open: the `task_detail` callback merges its own keys
    in (a failing one leaves `task_detail_error` instead)."""

    key: str = Field(description="the task key asked for")
    rows: list[JournalRow]
    launches: list[TaskLaunch] = Field(description="its launches running now; empty once it has finished (finished attempts are `rows`)")
    definition: TaskDefinition | None
    io: TaskIO
    stream: str | None = Field(description="the transcript's task key for /stream and /events/stream, null when it has none")
    row_extras: list[str] = Field(
        default_factory=list,
        description="the columns of `rows` that are the pipeline's own (`Run(row_extras=)`), in the order they first appear",
    )
    emitted: list[EmittedLife] = Field(
        default_factory=list, description="the rows it emitted, by life; empty for a task whose kind emits none (the run feed's `emitted`)"
    )
    notices: list[TaskNotice] = Field(
        default_factory=list,
        description="the notices sent to it and those of flow code refused, in the order of the log, but the answers "
        "(the run feed's `notices`)",
    )
    asks: list[TaskAsk] = Field(
        default_factory=list,
        description="the questions it asked, in the order of the log, each with its answer and its place among the rows of "
        "its life (`after`); empty for a task whose kind asks none (the run feed's `asks`)",
    )
    task_detail_error: str | None = None


# --- transcript ------------------------------------------------------------
#
# What `contraagent.backends.normalize_stream_line` emits: the
# renderable events of each transcript line, the same vocabulary for every backend
# (`backends/<agent>/wire.py`). Fields are as wide as
# the normalizers make them (a tool name the agent did not send is null).


class TranscriptEvent(Open):
    """Normalizers may add keys; the declared ones are what the UI renders."""


class LaunchEvent(TranscriptEvent):
    """Head of one invocation: the exact argv, cwd and the submitted prompt."""

    type: Literal["launch"]
    ts: float | None = Field(None, description="Unix time the launch started")
    argv: list[str]
    cwd: str
    prompt: str = Field(description="cut at 200 000 characters")
    prompt_truncated: int = Field(0, description="characters of the prompt not shown")


class MessageUpdateEvent(TranscriptEvent):
    """A piece of assistant prose: `ev` is `text_delta` or `thinking_delta` (omp may send its other delta kinds)."""

    type: Literal["message_update"]
    ev: str
    delta: str


class ToolStartEvent(TranscriptEvent):
    """A tool call starting (or omp's progress update for it). `call` pairs it with its end event."""

    type: Literal["tool_execution_start", "tool_execution_update"]
    tool: str | None
    cmd: str = Field(description="a one-line preview: the command, pattern, path, URL or query")
    intent: str
    call: str
    web_query: str | None = Field(None, description="the query, when the call is a web search")
    web_fetch: str | None = Field(None, description="the URL, when the call reads a web page")


class ToolEndEvent(TranscriptEvent):
    """A tool call's result. `tool` is empty for claude, which names only the call id."""

    type: Literal["tool_execution_end"]
    tool: str | None
    out: str
    err: bool
    call: str


class ToolCallEchoEvent(TranscriptEvent):
    """omp: a tool call carried on a message or turn (`acall`)."""

    type: Literal["acall"]
    tool: str | None
    cmd: str
    call: str
    intent: str
    web_query: str | None = Field(None, description="the query, when the call is a web search")
    web_fetch: str | None = Field(None, description="the URL, when the call reads a web page")


class ToolResultEchoEvent(TranscriptEvent):
    """omp: a tool result carried as a `toolResult` message (`aresult`)."""

    type: Literal["aresult"]
    tool: str | None
    call: str
    out: str
    err: bool


class MessageEvent(TranscriptEvent):
    """omp: a whole message or a turn's closing thinking. Either `role` + `text`, or `thinking`."""

    type: Literal["message_start", "message_end", "turn_end"]
    role: str | None = None
    text: str | None = None
    thinking: str | None = None


class SessionLineEvent(TranscriptEvent):
    """A session line: a line about the coding agent's session, not its conversation (its
    start, a retry, a rate-limit status, an error, a hook's feedback, a custom message)."""

    type: Literal["session_line"]
    text: str


class RetryEvent(TranscriptEvent):
    """omp: the agent retrying after a provider error."""

    type: Literal["auto_retry_start"]
    attempt: int | None = None
    err: str = ""


class OtherEvent(TranscriptEvent):
    """Any other event: omp's bare lifecycle markers (`agent_start`, `agent_end`,
    `turn_start`, `auto_retry_end`) and whatever a custom backend's registered
    normalizer emits, including a known `type` whose fields do not match above."""

    type: str


_EVENT_MODELS: dict[str, type[TranscriptEvent]] = {}
for _m in (
    LaunchEvent,
    MessageUpdateEvent,
    ToolStartEvent,
    ToolEndEvent,
    ToolCallEchoEvent,
    ToolResultEchoEvent,
    MessageEvent,
    SessionLineEvent,
    RetryEvent,
):
    for _t in get_args(_m.model_fields["type"].annotation):  # the Literal's values
        _EVENT_MODELS[_t] = _m


def _event_tag(v: Any) -> str:
    if isinstance(v, BaseModel):
        return "other" if isinstance(v, OtherEvent) else type(v).__name__
    t = v.get("type") if isinstance(v, dict) else None
    m = _EVENT_MODELS.get(t) if isinstance(t, str) else None
    return m.__name__ if m else "other"


def _lenient(v: Any, handler):
    """A transcript is an agent's raw output through a normalizer this process may
    not own: an event that does not fit its declared model is passed on as
    `OtherEvent` rather than failing the whole page."""
    try:
        return handler(v)
    except ValidationError:
        return OtherEvent.model_validate(v)


AnyTranscriptEvent = Annotated[
    Annotated[LaunchEvent, Tag("LaunchEvent")]
    | Annotated[MessageUpdateEvent, Tag("MessageUpdateEvent")]
    | Annotated[ToolStartEvent, Tag("ToolStartEvent")]
    | Annotated[ToolEndEvent, Tag("ToolEndEvent")]
    | Annotated[ToolCallEchoEvent, Tag("ToolCallEchoEvent")]
    | Annotated[ToolResultEchoEvent, Tag("ToolResultEchoEvent")]
    | Annotated[MessageEvent, Tag("MessageEvent")]
    | Annotated[SessionLineEvent, Tag("SessionLineEvent")]
    | Annotated[RetryEvent, Tag("RetryEvent")]
    | Annotated[OtherEvent, Tag("other")],
    Discriminator(_event_tag),
    WrapValidator(_lenient),
]


def _any_of_items(schema: dict) -> None:
    """`OtherEvent` matches any event, so the item schema is `anyOf` (match the
    first model whose `type` fits), not the `oneOf` the tagged union implies."""
    items = schema.get("items", {})
    if "oneOf" in items:
        items["anyOf"] = items.pop("oneOf")
        items["description"] = (
            "Dispatch on `type`; an event whose `type` is none of the literals above, or whose fields do not fit, is an OtherEvent."
        )


class StreamPage(Closed):
    """A page of one transcript. `total` is the file's line count. The tail page
    (`since=0` alone) holds the last lines, `behind` of them before it. A page from
    `since` up to `until` holds the lines between them (line 0 included), at most
    1500 events: `end` says where it stopped, and the rest is asked for from `end`."""

    events: list[AnyTranscriptEvent] = Field(json_schema_extra=_any_of_items)
    total: int
    behind: int = Field(description="the lines before the tail page; 0 for any other page")
    end: int = Field(description="the line offset after the last line the page read: where the next page starts")


# --- panel bodies ------------------------------------------------------------
#
# What a panel returns: a typed body, drawn with the monitor's tiles, table and
# charts, or any other JSON object, shown as a JSON tree. A body is typed by its
# `type`; one of these types that does not validate is an error, never a JSON tree.

#: A status a value or a row is in: the monitor's status colours (`Tone` in the UI).
Tone = Literal["failed", "attention", "done", "running", "muted", "neutral"]
#: Every `Tone`, in order.
TONES: tuple[str, ...] = get_args(Tone)

#: How a number is written. `usd`: dollars; `pct`: a fraction (0.97 is 97%); `duration`:
#: seconds; `tokens`: a count of tokens (1.2k); `datetime`: an ISO 8601 time; `number`: as is.
ValueFormat = Literal["usd", "pct", "duration", "tokens", "datetime", "number"]


class _Body(Closed):
    title: str | None = Field(default=None, description="a heading over the body")
    collapsed: bool = Field(default=False, description="shown folded, under its title")
    anchor: str | None = Field(
        default=None, min_length=1, description="a name a tree node's link leads to: the body is scrolled into view (`TreeLink.anchor`)"
    )


class PanelTile(Closed):
    """A figure as a tile (`cae-stat-tiles`). `sub`: lines under the value, each a row of facts."""

    id: str
    label: str
    value: int | float | str = Field(description="a number as given (an integer stays one), or text already formatted")
    tone: Tone | None = None
    tip: str | None = None
    sub: list[list[str]] = Field(default_factory=list)


class TilesBody(_Body):
    type: Literal["tiles"] = "tiles"
    tiles: list[PanelTile]


class TableColumn(Closed):
    """A column of a table body: `id` names the key of each row it shows. `bar`: a bar in
    the cell, as long as the value against the column's largest. `link`: the key of each
    row that holds the URL the cell leads to (http or https; any other is no link)."""

    id: str
    label: str
    align: Literal["start", "end"] | None = None
    format: ValueFormat | None = None
    bar: bool = False
    link: str | None = Field(default=None, min_length=1, description="the key of the row that holds the cell's URL")
    tip: str | None = None


class TableBody(_Body):
    """Rows of values, one key per column; a row's `_tone` is its status (a `Tone`)."""

    type: Literal["table"] = "table"
    columns: list[TableColumn]
    rows: list[dict[str, Any]]

    @field_validator("rows")
    @classmethod
    def _tones_known(cls, rows: list[dict[str, Any]]) -> list[dict[str, Any]]:
        for i, row in enumerate(rows):
            tone = row.get("_tone")
            if tone is not None and tone not in TONES:
                raise ValueError(f"rows[{i}]._tone is {tone!r}; a tone is one of {', '.join(TONES)}")
        return rows


class ChartSeries(Closed):
    """One series: a value per label of the chart's `x`; null where it has none."""

    name: str
    values: list[float | None]


class ColumnsBody(_Body):
    """Vertical bars, one group per label of `x`; `stacked` puts the series of a label on one bar."""

    type: Literal["columns"] = "columns"
    x: list[str]
    series: list[ChartSeries]
    unit: ValueFormat | None = None
    stacked: bool = False


class LinesBody(_Body):
    type: Literal["lines"] = "lines"
    x: list[str]
    series: list[ChartSeries]
    unit: ValueFormat | None = None


class HeatmapBody(_Body):
    """A value per row (`y`) and column (`x`): `values[row][column]`, null where there is none."""

    type: Literal["heatmap"] = "heatmap"
    x: list[str]
    y: list[str]
    values: list[list[float | None]]
    unit: ValueFormat | None = None


class HBar(Closed):
    label: str
    value: float
    tone: Tone | None = None


class HBarsBody(_Body):
    """Horizontal bars, one per label, in the order given."""

    type: Literal["hbars"] = "hbars"
    bars: list[HBar]
    unit: ValueFormat | None = None


class NoteBody(_Body):
    """Text beside the figures: what a part shows, how to read a number. `text` is
    markdown (paragraphs, lists, emphasis, code, http(s) links; any markup in it is shown
    as text). `tone` marks a note that warns (`attention`) or reports a failure (`failed`)."""

    type: Literal["note"] = "note"
    text: str
    tone: Tone | None = None


class EmbedBody(_Body):
    """A page of its own, shown in a frame: one of the monitor's apps (`Monitor(apps=)`)
    by a path relative to the monitor (`apps/<name>/?run=<id>`, no leading `/`, so it
    holds behind any base path), or an http(s) URL. The frame's URL gets `theme`, `dark`
    or `light` as the monitor is shown. `height` is the frame's height in pixels; None:
    the height of the screen under the monitor's header."""

    type: Literal["embed"] = "embed"
    url: str = Field(description="a path relative to the monitor (apps/<name>/...), or an http(s) URL")
    height: int | None = Field(default=None, ge=100, description="the frame's height in pixels; null: the screen's under the header")

    @field_validator("url")
    @classmethod
    def _url(cls, url: str) -> str:
        scheme = url.split(":", 1)[0].lower() if ":" in url.split("/", 1)[0] else ""
        if scheme in ("http", "https") or (not scheme and url and not url.startswith("/")):
            return url
        raise ValueError(f"{url!r}: a path relative to the monitor (apps/<name>/), with no leading /, or an http(s) URL")


class GridCell(Closed):
    """One cell of a status grid: the state it is in, in words, and that state's tone.
    `tip` adds a fact about this cell to its tooltip (a run's id, a count)."""

    label: str = Field(min_length=1)
    tone: Tone
    tip: str | None = None


class StatusGridBody(_Body):
    """A state per row (`y`) and column (`x`): `cells[row][column]`, null where there is
    none. Each cell is coloured by its tone and named by its label (in the legend, the
    tooltip and the table): the states of hourly cycles by day, say."""

    type: Literal["status_grid"] = "status_grid"
    x: list[str]
    y: list[str]
    cells: list[list[GridCell | None]]

    @model_validator(mode="after")
    def _shaped(self) -> StatusGridBody:
        if len(self.cells) != len(self.y):
            raise ValueError(f"cells has {len(self.cells)} rows; y has {len(self.y)}")
        for i, row in enumerate(self.cells):
            if len(row) != len(self.x):
                raise ValueError(f"cells[{i}] has {len(row)} cells; x has {len(self.x)}")
        return self


#: The most lines of a code body the monitor shows; it shows that it cut the rest, and Copy copies the whole text.
CODE_LINES = 5000
#: The most characters of a code body the monitor shows, at the end of a line.
CODE_CHARACTERS = 500_000

#: The languages a code body is highlighted in, by name; each also by its usual file
#: extensions and short names (`py`, `js`, `ts`, `h`, `hpp`, `rs`, `sh`, `bash`, `yml`, `html`,
#: `svg`, `patch`, ...). Any other name is shown as plain text.
LANGUAGES = ("python", "json", "javascript", "typescript", "c", "cpp", "java", "go", "rust", "shell", "toml", "yaml", "sql", "xml", "diff")


class CodeBody(_Body):
    """A text shown as code: highlighted by its `language` (one of `LANGUAGES`, a file's
    extension such as `py`, or anything else for plain text), with line numbers from
    `start`. `highlight` marks lines in those numbers: a line (`7`) or a range of lines,
    both included (`[10, 14]`). `path` names the file over it. Long lines scroll sideways
    unless `wrap`. The monitor shows the first `CODE_LINES` lines (and at most
    `CODE_CHARACTERS` characters) and says how many it left out."""

    type: Literal["code"] = "code"
    text: str
    language: str = Field(default="", description="a name of `LANGUAGES` or a file extension; '': plain text")
    start: int = Field(default=1, ge=0, description="the number of the first line")
    highlight: list[int | tuple[int, int]] = Field(default_factory=list, description="lines marked: a line, or a range, both ends included")
    path: str | None = Field(default=None, description="the file the text is, named over it")
    wrap: bool = Field(default=False, description="long lines wrap; otherwise they scroll sideways")

    @model_validator(mode="after")
    def _lines(self) -> CodeBody:
        for i, mark in enumerate(self.highlight):
            first, last = (mark, mark) if isinstance(mark, int) else mark
            if first > last:
                raise ValueError(f"highlight[{i}] is {first} to {last}: a range goes from its first line to its last")
            if first < self.start:
                raise ValueError(f"highlight[{i}] starts at line {first}, before the first line ({self.start})")
        return self


class TreeLink(Closed):
    """Where a tree node leads, in the monitor: a run panel's tab (`panel`, its name), a
    task (`task`, its key), each in `run` (default: the run shown), or a body of the same
    panel (`anchor`, its `anchor`). Exactly one of `panel`, `task` and `anchor`."""

    panel: str | None = Field(default=None, min_length=1)
    task: str | None = Field(default=None, min_length=1, description="a task's key")
    run: str | None = Field(default=None, min_length=1, description="the run of `panel` or `task`; a trends panel names it")
    anchor: str | None = Field(default=None, min_length=1)

    @model_validator(mode="after")
    def _one(self) -> TreeLink:
        named = [k for k in ("panel", "task", "anchor") if getattr(self, k) is not None]
        if len(named) != 1:
            raise ValueError(f"a link names one of panel, task and anchor; this one names {', '.join(named) or 'none'}")
        if self.run is not None and self.anchor is not None:
            raise ValueError("an anchor is in the same panel: it takes no run")
        return self


class TreeNode(Closed):
    """One node of a tree: its `name`, and `children` under it. `id` names it (default: the
    names from the top, joined by `/`). `icon` is `directory` for a node with children and
    `file` for one without, unless given. `badge` is a word beside the name, coloured by
    `tone`. A node shows its `code` beside the tree when
    it is selected, or leads elsewhere by its `link`; not both. `open`: its children are
    shown at first."""

    name: str = Field(min_length=1)
    id: str | None = Field(default=None, min_length=1)
    icon: Literal["file", "directory"] | None = None
    badge: str | None = None
    tone: Tone | None = None
    open: bool = True
    children: list[TreeNode] = Field(default_factory=list)
    code: CodeBody | None = None
    link: TreeLink | None = None

    @model_validator(mode="after")
    def _one_use(self) -> TreeNode:
        if self.code is not None and self.link is not None:
            raise ValueError(f"node {self.name!r} has code and a link: a node shows its code or leads elsewhere, not both")
        if self.icon == "file" and self.children:
            raise ValueError(f"node {self.name!r} is a file with children; a node with children is a directory")
        return self


class TreeBody(_Body):
    """A tree of nodes, folded and opened by the reader: files and directories, say. A
    node's `code` is shown beside the tree when the node is selected, with no request
    of its own: a panel of files returns their texts with the tree. `selected` is the
    node selected first (its `id`; default: the first node with code)."""

    type: Literal["tree"] = "tree"
    nodes: list[TreeNode]
    selected: str | None = None

    @model_validator(mode="after")
    def _ids(self) -> TreeBody:
        seen: set[str] = set()

        def walk(nodes: list[TreeNode], parent: str) -> None:
            for n in nodes:
                key = n.id or (f"{parent}/{n.name}" if parent else n.name)
                if key in seen:
                    raise ValueError(f"two nodes have the id {key!r}; give one an id of its own")
                seen.add(key)
                walk(n.children, f"{parent}/{n.name}" if parent else n.name)

        walk(self.nodes, "")
        if self.selected is not None and self.selected not in seen:
            raise ValueError(f"selected is {self.selected!r}; no node has that id")
        return self


class BlocksBody(_Body):
    """Bodies one under another: a panel of several parts."""

    type: Literal["blocks"] = "blocks"
    blocks: list[PanelBody]


#: The `type` of each typed body.
PANEL_TYPES = ("tiles", "table", "columns", "lines", "heatmap", "hbars", "status_grid", "note", "code", "tree", "embed", "blocks")


def _panel_kind(v: Any) -> str:
    t = v.get("type") if isinstance(v, dict) else getattr(v, "type", None)
    return t if t in PANEL_TYPES else "untyped"


#: What a panel returns: a typed body, or any JSON object (shown as a JSON tree).
PanelBody = Annotated[
    Annotated[TilesBody, Tag("tiles")]
    | Annotated[TableBody, Tag("table")]
    | Annotated[ColumnsBody, Tag("columns")]
    | Annotated[LinesBody, Tag("lines")]
    | Annotated[HeatmapBody, Tag("heatmap")]
    | Annotated[HBarsBody, Tag("hbars")]
    | Annotated[StatusGridBody, Tag("status_grid")]
    | Annotated[NoteBody, Tag("note")]
    | Annotated[CodeBody, Tag("code")]
    | Annotated[TreeBody, Tag("tree")]
    | Annotated[EmbedBody, Tag("embed")]
    | Annotated[BlocksBody, Tag("blocks")]
    | Annotated[dict[str, Any], Tag("untyped")],
    Discriminator(_panel_kind),
]
TreeNode.model_rebuild()
BlocksBody.model_rebuild()

_PANEL_BODY = TypeAdapter(PanelBody)


def panel_data(value: Any) -> Any:
    """A panel's body as the monitor serves it, a run panel's and a trends panel's alike:
    checked against `PanelBody` (a typed body that does not validate raises, it is never
    shown as a JSON tree), then as JSON data."""
    return _PANEL_BODY.dump_python(_PANEL_BODY.validate_python(value), mode="json", exclude_unset=True)


# --- live feeds (Server-Sent Events) -------------------------------------
#
# `/events?run=` and `/events/stream?run=&key=` send `text/event-stream`
# messages: `event: <name>` plus one `data:` line of JSON. Each model below is
# one message, `event` being the SSE event name and `data` the parsed JSON.


class JournalMessage(Closed):
    """One journal row, sent once per row: the whole journal on connect, then each new row."""

    event: Literal["journal"]
    data: JournalRow


class ProcsMessage(Closed):
    """The live processes, sent when a launch starts or ends (not on every age tick)."""

    event: Literal["procs"]
    data: Procs


class PlanMessage(Closed):
    event: Literal["plan"]
    data: Plan


class OutputsMessage(Closed):
    event: Literal["outputs"]
    data: Outputs


class ForecastMessage(Closed):
    """The forecast, sent when it changed: a task the run creates takes one off it."""

    event: Literal["forecast"]
    data: Forecast


class CursorMessage(Closed):
    """The resume cursor, or null for a run that keeps none."""

    event: Literal["cursor"]
    data: CursorView | None


class PanelMessage(Closed):
    """A domain panel's body (`PanelBody`), sent when it changed. `{"error": ...}`
    when the panel raised."""

    event: str = Field(pattern=r"^panel:.+$", description="`panel:<name>`, one per run panel in /api/info `panels`")
    data: PanelBody


class TaskEmitted(Closed):
    """Rows one task emitted, under their lives."""

    key: str = Field(description="the task's key")
    lives: list[EmittedLife]


class TaskNotices(Closed):
    """Every notice of one task, in the order of its log."""

    key: str = Field(description="the task's key")
    notices: list[TaskNotice]


class TaskAsks(Closed):
    """Every question of one task, each with its answer."""

    key: str = Field(description="the task's key")
    asks: list[TaskAsk]


class EmittedMessage(Closed):
    """A task's emitted rows: on connect every row of each task that emits rows, then the
    rows each one emits after the previous message of it, under their lives, with each
    life's `ended` and `count` as they are then. A reader adds each row it does not hold
    (by `life` and `seq`) to its life, and loses none when a connection starts over."""

    event: Literal["emitted"]
    data: TaskEmitted


class NoticesMessage(Closed):
    """A task's notices, whole: on connect those of each task sent any, then a task's again
    each time they changed (a notice sent or refused, or handed to a session)."""

    event: Literal["notices"]
    data: TaskNotices


class AsksMessage(Closed):
    """A task's questions with their answers, whole: on connect those of each task that asked
    any, then a task's again each time they changed (a question asked, or an answer sent,
    refused or handed to a session)."""

    event: Literal["asks"]
    data: TaskAsks


class FeedReady(Closed):
    journal: int = Field(description="journal rows sent before this message")


class ReadyMessage(Closed):
    """Sent once per connection, after the first round of messages: the journal
    replayed so far and the current value of every other view. A row that
    arrives after it is new, not part of the replay."""

    event: Literal["ready"]
    data: FeedReady


class StreamMessage(Closed):
    """`/events/stream`: the first message is the transcript's tail page, then each
    message carries only the events after the previous one."""

    event: Literal["stream"]
    data: StreamPage


#: One message of `/events?run=`.
RunEvent = (
    JournalMessage
    | ProcsMessage
    | PlanMessage
    | OutputsMessage
    | ForecastMessage
    | CursorMessage
    | EmittedMessage
    | NoticesMessage
    | AsksMessage
    | PanelMessage
    | ReadyMessage
)

# Models that name a later one are built now, in this module's names.
for _model in (AccountQuota, RunSummary, Hosts, Trends, _Process):
    _model.model_rebuild()
