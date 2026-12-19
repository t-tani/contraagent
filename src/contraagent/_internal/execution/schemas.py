"""pydantic models for the files a run leaves on disk.

Each is generic over the domain; the values a row holds (a hop, a rest, a flow path,
a deferral's cause) are the record types of `dispatch/records.py`.

* `JournalRow` — one line of `runs/<run>/journal.jsonl`, written when a
  task finishes. `extra="allow"`: a domain adds its own columns (counts of
  what the task produced, say) and they round-trip untouched. The monitor
  reads only the fields named here.
* `LaunchRow` — one line of `runs/<run>/launches.jsonl`: one launch, as
  `LaunchResult.as_dict` writes it.
* `PlanRow`, `FlowCallRow`, `DeferredRow` — one line of `plan.jsonl`,
  `flow_calls.jsonl`, `deferred.jsonl`. `RestEvent` and `ServiceEvent`
  (`dispatch/records.py`) are one line of `rests.jsonl` and of `services.jsonl`.
* `EmittedLogRow`, `NoticeLogRow` — one line of a task's emitted rows log,
  `runs/<run>/emitted/<key>.jsonl` (`runs.emitted`), and of its notices log,
  `runs/<run>/notices/<key>.jsonl` (`runs.notices`): each one of the shapes those
  modules write, a model of its own.
* `SpendLogRow` — one line of the run's spend log, `runs/<run>/spend.jsonl`
  (`runs.spend`): a launch round's reservation of the run spend cap, or its cost.
* `RunInfo` — `runs/<run>/run.json`: who drives the run, which run it is, its run format.
* `Cursor` — the resume cursor (`CursorStore`): where a run is, so a resume
  never guesses. `validate_assignment` throughout, because a value of the wrong
  type should fail loudly at write time instead of silently drifting the way an
  untyped dict does.

Each is a `RecordModel`: a reader ignores a field it does not know.

Nothing here knows what a stage or a unit *means*; `CursorStore` can be
given the legal vocabulary and checks it at the one call site that invents
a new value.
"""

from __future__ import annotations

from datetime import datetime
from typing import Annotated, Any, ClassVar, Literal

from pydantic import AliasChoices, ConfigDict, Field, RootModel, field_validator, model_validator

from contraagent._internal.backends.launch import Stop
from contraagent._internal.dispatch.flow import FlowState
from contraagent._internal.dispatch.records import (
    Changes,
    DeferralCause,
    Executor,
    Frame,
    Hop,
    Played,
    QuotaReading,
    Raised,
    RecordModel,
    RefusedRequest,
    SafetyStop,
    SkippedHop,
    TimeBoxRecord,
    TokenUsage,
)
from contraagent._internal.dispatch.task import STOP_CANCELLED, STOP_PARTIAL, STOP_SKIPPED
from contraagent._internal.routing.preflight import PreflightRecord
from contraagent._internal.runs.cancels import CancelCause
from contraagent._internal.runs.notices import Point, Sender
from contraagent._internal.runs.notices import Refusal as NoticeRefusal

# --- journal ---------------------------------------------------------------

#: The `stop` values contraagent writes: every `Stop`, `skipped`, a Python task's `partial`, and
#: `cancelled` (a task called with `.options(cancel_unawaited=True)` that no flow call waited for).
#: The schema lists them as an enum; a row a domain's own code wrote with another value still validates.
JOURNAL_STOPS: tuple[str, ...] = (*(s.value for s in Stop), STOP_SKIPPED, STOP_PARTIAL, STOP_CANCELLED)


class JournalRow(RecordModel):
    """One finished attempt. `key` is the stable `Task.key`, one task; `kind`
    and `unit` are its kind and unit; `executor` says who ran it; `stop` is
    `Stop.value` (or a Python task's completed/error)."""

    model_config: ClassVar[ConfigDict] = ConfigDict(extra="allow")

    ts: str = Field(description="when the attempt ended, ISO 8601, to the millisecond (to the second in a row of an earlier release)")
    run_id: str = ""
    #: The label grouping runs (`Run(run_group=)`); the run id when none was given.
    run_group: str = ""
    key: str
    attempt: int = 0
    kind: str
    executor: Executor = "agent"
    unit: str = ""
    #: The coding agent that ran the launch; empty for a Python task.
    agent: str = ""
    model: str = ""
    #: The `[credentials.<name>]` the launch authenticated as (never a secret).
    credential: str = ""
    worker: str = Field("", description="the worker its last launch ran on (`[workers.<name>]`); empty for the run's host")
    route: str = ""
    hops: list[Hop] = Field(default_factory=list)
    #: The hops passed over without a launch because their credential rested (quota), in
    #: order; not in `hops`, which are launches.
    skipped_hops: list[SkippedHop] = Field(default_factory=list)
    stop: str = Field(json_schema_extra={"enum": list(JOURNAL_STOPS)})
    ok: bool
    wall_s: float = 0.0
    exit_code: int | None = None
    signal: int | None = None
    reason: str = Field(
        "",
        description="why the attempt ended as it did; of one that ended `cancelled`, the reason of the cancel "
        "(`Pending.cancel(reason)`, `unawaited`), as `cancels.jsonl` records it",
    )
    #: The rounds of the session: the first, its correction rounds, its continuation rounds and its
    #: answer rounds (1: on-contract the first time); None with no output contract, no
    #: continuation and no question.
    rounds: int | None = None
    #: The continuation rounds among `rounds`: each went on after a round stopped on `max_turns`.
    continuations: int = 0
    #: The answer rounds among `rounds`: each resumed the session once flow code answered the
    #: question its agent ended its turn on.
    answer_rounds: int = 0
    #: The errors of each round that failed its output checks, in order, cut at 5 each:
    #: each was sent back as the next round; after `invalid_output`, the last is what still stood.
    round_errors: list[list[str]] = Field(default_factory=list)
    #: The corrections its kind allowed, the stop hook's and the resumes in all (`max_corrections`); None
    #: without an output contract, or in a run format before it was recorded.
    max_corrections: int | None = None
    #: What the plugin's stop hook sent back within a launch, before the agent stopped,
    #: one list per objection, cut at 5 each: each is a correction, and none took a correction round.
    hook_errors: list[list[str]] = Field(default_factory=list)
    #: Tokens of every API call of the attempt (its rounds and hops); None for a Python task or a launch that reported none.
    usage: TokenUsage | None = None
    #: What the coding agents reported the attempt cost, in USD (rounds and hops summed); None when no
    #: round reported a cost. With `cost_unknown`, the attempt cost at least this, and how much more is not known.
    cost_usd: float | None = None
    #: How many launch rounds of the attempt reported no cost (an unknown cost): 0 when `cost_usd` is
    #: what the attempt cost.
    cost_unknown: int = 0
    #: What the coding agents reported the attempt's launches on flat-rate logins would cost at their
    #: list prices, in USD (rounds and hops summed): its list-price estimate, never a cost and counted
    #: by no cap. None when no such launch reported one.
    list_price_usd: float | None = None
    #: Utilization readings received during the attempt, oldest first; empty when the agent reports none.
    quota: list[QuotaReading] = Field(default_factory=list)
    #: The queries of the web searches the attempt made, in call order (rounds and hops included).
    web_queries: list[str] = Field(default_factory=list)
    #: Each safety stop of the attempt, in order (rounds and hops included): a safety
    #: classifier stopped part of a launch, and the launch went on (`SafetyStop`).
    safety_stops: list[SafetyStop] = Field(default_factory=list)
    #: The events the coding agent sent that this contraagent could not read, with their
    #: counts (rounds and hops summed), keyed by what was not read (`<type>`,
    #: `<event>.<field>`, `<event>: <error>`): a coding agent of another version than its reader.
    unread_events: dict[str, int] = Field(default_factory=dict)
    #: What of the attempt's tokens could not be read (`LaunchResult.usage_unknown`; over its
    #: rounds and hops, `tokens` when any launch's are unknown, else `calls` when any launch's
    #: are): `calls`, `usage` holds the totals the coding agent printed, and its per-call
    #: figures (`resident`, `peak_context`) stand for one call of those totals; `tokens`, the
    #: tokens of a launch that ran are missing from `usage`. '' when every token was read.
    usage_unknown: Literal["", "calls", "tokens"] = ""
    #: The files the attempt changed under its task's `changes` patterns; None when it declares none.
    changes: Changes | None = None
    #: The kind's `context_budget` the attempt's launches ran under (tokens of one API call's
    #: input); None without one. With `usage.peak_context`: how close the attempt came to it.
    context_budget: int | None = None
    #: The attempt's peak context passed the kind's `context_warn_pct`% of `context_budget`
    #: (the launch was not stopped for it).
    context_warned: bool = False
    #: A digest of what defines the task's work (`Task.fingerprint`): what a resume compares.
    fingerprint: str = ""
    #: The digest of each part of what the fingerprint covers, by the part's name
    #: (`Task.fingerprint_parts`): `definition`, `params`, `outside`, `output_of` (the file it
    #: fills in, as it was when the attempt started), `input_files` (the path and hash of each
    #: input file among its params, which `params` holds too); a run of 0.6 also has `output:<key>` (an
    #: output it read) and `after:<key>` (a task it only waited for). What a resume names when
    #: it runs the task again; empty in a run of an earlier release.
    fingerprint_parts: dict[str, str] = Field(default_factory=dict)
    #: The SHA-256 of the outside state its fingerprint covered when the attempt started
    #: (`agent_task(outside_state=)`); empty for a task that declares none.
    outside: str = ""
    #: Why a resume ran the task again although an earlier attempt of the run had finished it
    #: (its outside state changed, ...); empty when no earlier attempt had.
    rerun: str = ""
    #: For a task that fills in another task's file (`output_of`): the digest of the file as
    #: the attempt left it, which a resume compares the file with; empty for any other task.
    output_of_after: str = ""
    #: For such a task: the file it fills in, as its path under the run directory. A resume
    #: follows what the attempts left in that file, not in another with the same content.
    #: Empty for any other task, and in a row of a release before the path was recorded.
    output_of_file: str = ""
    #: Whether flow code sent the task a notice, an answer included, in the life of the task
    #: that the attempt belongs to (`Pending.notify`; `runs.notices.notified` as the row was
    #: written). The notices of a person do not count. The monitor shows it; no resume reads
    #: it: a finished attempt's result is final, whatever notices and answers it was handed.
    #: False in a row of a release before it was recorded.
    notified: bool = False
    #: The life of the task that the attempt belongs to: the task in this invocation of the run,
    #: as its notices log (`notices/<key>.jsonl`) numbers it when the row is written. Its rows,
    #: questions and notices belong to it. Of a task a resume skips, the ids of the notices flow
    #: code sends again take effect in it (`Pending.notify`). For a task whose kind emits rows or
    #: asks questions, it is also the life of its emitted rows log (`emitted/<key>.jsonl`) that
    #: began in this invocation: a resume that skips the task gives the flow its rows and
    #: questions, and runs the task again when that life has no end, or did not begin. None in a
    #: row of a release before it was recorded.
    life: int | None = None
    #: An id of this attempt's own, which no other attempt has (a uuid4, as hex), made as its row
    #: is: what marks a result an `Arrivals` gave (`arrivals.jsonl`'s `mark`), so that a resume
    #: takes a result from the record only when the task it skips gives the same attempt. A row of
    #: a task taken over from another run (`resumed_from`) keeps the id of the row it copies; empty
    #: in a row of a release before it was recorded.
    attempt_id: str = ""
    #: The flow call that created the task (`Origin.flow_call`); None for a task with no origin.
    flow_call: str | None = None
    #: The attempt was played from a recording (a replay), not launched or called: it spent nothing.
    replayed: bool = False
    #: The recording a replayed attempt played (`Played`): the key it was recorded for, and the
    #: fingerprint and outside state digest it was recorded with, to compare with the row's own.
    #: None for any other attempt.
    played: Played | None = None
    #: For a task this run took over from the run it resumes from (`Pipeline.run(resume_from=)`):
    #: that run's id. The row's stop is `skipped`, and its fingerprint and parts are those of
    #: that run's row, which matched. Empty for any other row.
    resumed_from: str = ""
    raised: Raised | None = Field(
        None,
        description="of a Python task whose function raised: the exception's class and message, and the last line of the "
        "function's body it passed through, in the function's source file as its kind's definition names it (`Raised`); "
        "null for any other attempt, and in a row of a release before it was recorded",
    )


# --- launches --------------------------------------------------------------


class LaunchUsage(RecordModel):
    """A launch's tokens as `launches.jsonl` records them (`Usage.as_dict`)."""

    n_calls: int = Field(description="API calls the coding agent made")
    resident: int = Field(description="the whole input of the first API call; 0 with no call")
    peak_context: int = Field(description="the whole input of the largest API call; 0 with no call")
    context_total: int = Field(description="every API call's whole input, summed")
    input: int
    cache_read: int
    cache_creation: int
    output_total: int = Field(description="the output tokens of the launch's result")


class LaunchQuota(QuotaReading):
    """The latest quota reading of a launch and its quota refusal, as `launches.jsonl` records
    them in one (`rate_limit`): `status` `quota` for a refusal with no reading."""

    retry_after_s: float | None = Field(None, description="the cool-off the provider stated with a quota refusal, in seconds")


class DeniedCall(RecordModel):
    """A tool call the coding agent refused (`denied`): the tool and the head of its input."""

    tool: str
    input: str = Field(description="the call's input as JSON, cut at 160 characters")


class LaunchConfinement(RecordModel):
    """How a worker confined a launch (`LaunchResult.confinement`)."""

    read: list[str]
    write: list[str]
    network: list[str]
    mount: dict[str, str] = Field(
        default_factory=dict,
        description="the paths of the worker's host the kind mounts, by the path of the working directory each is shown at",
    )
    hide: list[str] = Field(default_factory=list, description="the paths of the worker's host the kind leaves out of those its read shows")
    holes: list[str] = Field(
        default_factory=list, description="the holes of the task call, filled in: each a hidden path and one name, shown all the same"
    )
    add_ons: list[str] = Field(
        default_factory=list,
        description="the add-ons of its coding agent the worker showed, read-only, when its kind asked: each a path of the worker's host",
    )
    digest: str = Field(
        description="the SHA-256 of what the worker enforced: its mounts, Landlock rules, refused system calls, names and variables"
    )
    held: bool = Field(description="each process started inside, and no file the launch could not write changed")
    why: str = Field(description="why the confinement did not hold; empty when it held")
    requests: int = Field(description="the requests its egress answered")
    refused: int = Field(description="the requests its egress refused")
    first_refused: list[RefusedRequest] = Field(description="the first 20 requests its egress refused")
    egress: str = Field(description="the egress's log on the worker's host, one JSON line per request")
    login: str = Field(
        "",
        description=(
            "what the worker did with the launch's copy of its login: `written` over its own, `unchanged`, or kept its own "
            "because the copy is `unfit` (not a regular file it reads), `malformed`, names no account (`unnamed`) or "
            "`other_account`, or is `not_newer`, or because its own is no longer a login (`source`); empty without a copy"
        ),
    )
    login_why: str = Field(
        "", description="why the worker kept its own login, in words; empty when it wrote the copy back or it was unchanged"
    )


class LaunchRow(RecordModel):
    """One line of `runs/<run>/launches.jsonl`: one launch of a coding agent
    (`LaunchResult.as_dict`)."""

    ts: str = Field(description="when the launch started")
    label: str
    wall_s: float
    stop: Stop
    ok: bool
    exit: int | None = Field(description="the coding agent's exit code; null when it did not exit")
    agent: str
    worker: str = Field("", description="the worker that ran it (`[workers.<name>]`); absent for the run's host")
    confinement: LaunchConfinement | None = Field(None, description="how its worker confined it; absent for a launch not confined")
    cli_version: str
    argv: list[str] = Field(description="the command line, a prompt after `-p` cut at 200 characters")
    model: str
    session_id: str
    num_turns: int | None
    duration_api_ms: int | None
    cost_usd: float | None = Field(description="what the launch's rounds reported they cost, summed; null when none reported one")
    cost_unknown: int = Field(0, description="how many of the launch's rounds reported no cost")
    list_price_usd: float | None = Field(
        None,
        description="on a flat-rate login, what the launch's rounds would cost at the coding agent's list prices, summed: "
        "its list-price estimate, never a cost (`cost_usd` is 0); null on a metered credential or when none was reported",
    )
    billing: Literal["metered", "flat-rate"] | None = Field(
        None,
        description="how its credential is billed: `metered`, charged money for each call, or `flat-rate`, a login charged "
        "no money for a call (`cost_usd` is 0); null when no backend judged it (a replayed launch), or when the attempt's "
        "launches were billed apart (each of its journal row's hops holds its own)",
    )
    billing_from: Literal["declared", "agent"] | None = Field(
        None,
        description="where `billing` came from: `declared`, the credential's table, or `agent`, what the coding agent "
        "tells from the host; null with `billing`",
    )
    usage: LaunchUsage
    context_window: int | None
    context_pct: float | None
    rate_limit: LaunchQuota | None
    permission_denials: int = Field(description="tool calls refused")
    denied: list[DeniedCall] = Field(description="the first 10 refused tool calls")
    tool_uses: dict[str, int]
    hollow: bool
    tool_args: dict[str, list] = Field(description="by tool, the first 5 inputs of its calls")
    web_queries: list[str]
    safety_stops: list[SafetyStop] = Field(default_factory=list)
    unread_events: dict[str, int]
    usage_unknown: Literal["", "calls", "tokens"] = Field("", description="what of the launch's tokens could not be read")
    init_model: str
    init_tools: int
    init_errors: list[dict]
    api_retries: int
    retry_errors: dict[str, int]
    result_head: str = Field(description="the final message, cut at 200 characters")
    stderr_tail: str = Field(description="the end of standard error, 300 characters")
    rounds: int | None
    continuations: int = 0
    answer_rounds: int = 0
    round_errors: list[list[str]]
    round_costs: list[float | None]
    unwrapped: bool
    hook_errors: list[list[str]]
    context_budget: int | None
    context_warned: bool


# --- workers ---------------------------------------------------------------


class CanaryItem(RecordModel):
    """One item of a worker's canary: what it checks, the mechanism that answers it, the outcomes
    it passes with, the outcome it gave, and whether it passed."""

    item: int
    checks: str
    mechanism: str
    expected: list[str]
    seen: str | None = Field(description="the outcome it gave: `ok`, an errno's name or an HTTP status; null when it gave none")
    passed: bool


class WorkerRow(RecordModel):
    """One line of `runs/<run>/workers.jsonl`: a worker's hello on one connection, what it tells
    of its host and its canary, and whether it confines."""

    ts: str = Field(description="when the run read the hello")
    worker: str = Field(description="the worker (`[workers.<name>]`)")
    connection: int = Field(description="the connection's number: 1 for the first, one more each time the worker is started again")
    os: str = Field(description="its operating system: `linux`, `darwin`, ...")
    kernel: str = Field(description="its kernel's release")
    bwrap: Literal["missing", "setuid", "found"] = Field(description="what it found of bubblewrap on its PATH")
    bwrap_path: str
    bwrap_version: str
    landlock: int | None = Field(description="its Landlock ABI: 0 for none; null when not measured")
    userns: dict[str, str] = Field(description="its settings of user namespaces, by sysctl name, those it could read")
    user: str = Field("", description="the name of the user it runs as, whose rights its launches have; empty when its host names none")
    uid: int | None = Field(None, description="the number of the user it runs as (its effective one); null off POSIX")
    hostname: str = Field("", description="the name of its host, as the worker's Python gives it (`platform.node()`)")
    canary: list[CanaryItem] = Field(description="each item of its canary; empty when none ran")
    note: str = Field(description="why the canary gave no outcome for some items; empty when it gave one for each")
    confines: bool = Field(description="whether it confines launches")
    why: str = Field(description="why it does not confine; empty when it does")


# --- plan, flow calls, deferrals ------------------------------------------


class PlanRow(RecordModel):
    """One line of `runs/<run>/plan.jsonl`: a task a queue accepted, with its dependencies
    and its origin. A task with no origin (built by hand) has an empty `flow` and
    `created_from`, and `flow_call` null; `base_kind` is set only for an implementation kind,
    `credential` and `cwd` only for a task whose call names one."""

    model_config: ClassVar[ConfigDict] = ConfigDict(extra="allow", serialize_by_alias=True)

    ts: str = Field(
        "",
        description="when it was queued, to the millisecond (to the second in a row of an earlier release); "
        "absent for a node rebuilt from the journal",
    )
    key: str
    kind: str
    unit: str = ""
    claims: list[str] = Field(default_factory=list, description="the names it holds while it runs, its kind's `claims` filled in")
    after: list[str] = Field(default_factory=list, description="task keys it waits for")
    priority: float = Field(0.0, description="its task call's `priority`: a tie-breaker in the queue, higher first")
    credential: str = Field(
        "",
        description="the credential its call options name (`.options(credential=)`), which every route of its kind ran it as; "
        "empty when it names none, or a run-wide override outranks it",
    )
    cwd: str = Field(
        "",
        description="the task's working directory, absolute, when its call options name one (`.options(cwd=)`); "
        "empty when they name none: the run's (`run.json` `cwd`)",
    )
    executor: Executor = "agent"
    flow: list[Frame] = Field(default_factory=list, description="the flow path: frames of flow code that created it, outermost first")
    created_from: list[str] = Field(
        default_factory=list,
        description="keys of the results that reached its flow call between that flow call's previous resume "
        "and the one in which it created the task",
    )
    flow_call: str | None = Field(None, description="the id of the flow call that created it; null for a task with no origin")
    given_from: list[str] = Field(
        default_factory=list,
        description="keys of the tasks whose outputs it was given in its params: an output, or one item of an output that "
        "is a list, whose JSON is a value of its params; shown only, never part of its fingerprint",
    )
    input_files: list[dict[str, str]] = Field(
        default_factory=list,
        description="the input files among its params, as its task call hashed them: `param` (its place in the params, "
        "`notes/0`), `root` (its input root, `out` for an output file of the run; absent for a file of the working "
        "directory), `path` (relative to its root, else to the working directory) and `sha256`; absent when it has none",
    )
    base_kind: str = Field(
        "",
        description="an implementation kind's base kind (`agent_task(implementations=)`), its group unless `groups` lists it; else empty",
    )
    max_concurrent: int | None = Field(
        None,
        description="its kind's own cap of tasks running at once (`[tasks.<kind>] max_concurrent`), as the queue read it "
        "when it accepted the task; absent when the kind has none, and in a row of a release before it was recorded",
    )

    def to_dict(self) -> dict[str, Any]:
        """The row as `plan.jsonl` records it: `base_kind`, `credential`, `cwd`, `input_files` and `max_concurrent`
        only when set."""
        unset = {name for name in ("base_kind", "credential", "cwd", "input_files") if not getattr(self, name)}
        if self.max_concurrent is None:
            unset.add("max_concurrent")
        return self.model_dump(mode="json", exclude=unset or None)


class FlowCallRow(RecordModel):
    """One line of `runs/<run>/flow_calls.jsonl`. `event` `start`: `parent`, `function` and
    `flow` (the flow path where the parent created it; empty for a top flow call); `time_box`:
    `time_box`, a time box the flow call's code entered, as it entered it (`contraagent.time_box`),
    so a flow call's rows of this event are its boxes in order; `end`: `state` (`returned`, `raised`,
    `closed`) and `error` (`"<type>: <message>"` or null), for one that `raised`,
    `raised_at` and `raised_by` when known, and for a top flow call `unawaited` when it
    created a task nothing used. A row holds only its event's fields."""

    model_config: ClassVar[ConfigDict] = ConfigDict(serialize_by_alias=True)

    ts: str
    id: str
    event: Literal["start", "time_box", "end"]
    parent: str | None = None
    function: str = ""
    flow: list[Frame] = Field(default_factory=list)
    time_box: TimeBoxRecord | None = None
    state: FlowState | None = None
    error: str | None = None
    raised_at: Frame | None = Field(
        None,
        description="where the exception left the flow call's own code (mostly the `await` that failed); "
        "absent when no frame of flow code is in it",
    )
    raised_by: str | None = Field(
        None,
        description="the key of the failed task the exception is (`TaskFailed.key`, the first one in an exception group), "
        "the same in every flow call it passes through; absent for an exception of flow code's own",
    )
    unawaited: list[str] | None = Field(
        None,
        description="for a top flow call: the keys of the tasks created in it or in the flow calls it started that no flow "
        "call awaited, no task waits for with `after=` and no flow call returned, in creation order; they ran all the same. "
        "Absent when there is none",
    )

    def to_dict(self) -> dict[str, Any]:
        """The row as `flow_calls.jsonl` records it: the fields set."""
        return self.model_dump(mode="json", exclude_unset=True)


class DeferredRow(RecordModel):
    """One line of `runs/<run>/deferred.jsonl`: a task the queue deferred, never launched;
    why in one line (`reason`) and as data (`cause`)."""

    ts: str = Field(description="when the queue deferred it, ISO 8601, to the millisecond (to the second in a row of an earlier release)")
    key: str
    kind: str = ""
    unit: str = ""
    reason: str = ""
    cause: DeferralCause | None = None

    @field_validator("cause", mode="before")
    @classmethod
    def _no_cause(cls, v: object) -> object:
        return None if v == {} else v

    def to_dict(self) -> dict[str, Any]:
        """The row as `deferred.jsonl` records it: the cause's fields that are set, `{}` for none."""
        return {**self.model_dump(mode="json", exclude={"cause"}), "cause": self.cause.to_dict() if self.cause is not None else {}}


# --- emitted rows and notices ----------------------------------------------


def _at() -> Any:
    """The field of when a line of a task's emitted rows log or notices log was written."""
    return Field(description="when the line was written, in ISO 8601")


class LifeBegan(RecordModel):
    """The task's life began in its emitted rows log, as the task first started in an invocation
    of the run: it is the current life until the next such line. As a resume starts the task
    again, it may begin with a copy of each row of the life before it, each with `from`."""

    life: int = Field(ge=0, description="the life's number, as the task's notices log numbers it as the task starts (numbers may skip)")
    began: Literal[True]
    fingerprint: str | None = Field(
        None,
        description="the task's fingerprint as it started the life; a later life copies this one's rows only when its "
        "task starts with the same fingerprint (absent: none copies them)",
    )
    at: str = _at()


class RowEmitted(RecordModel):
    """A row the task emitted into a life, checked against the model its kind declares
    (`agent_task(emits=)`, `@python_task(emits=)`); final once written. A row copied
    into a new life from the life before it, as a resume started the task again, keeps the number, the attempt, the session and the
    JSON it had there, and names that life (`from`)."""

    model_config: ClassVar[ConfigDict] = ConfigDict(extra="ignore", serialize_by_alias=True)

    life: int = Field(ge=0, description="the life it was emitted into")
    seq: int = Field(ge=0, description="its number in the life, from 0, in the order emitted")
    attempt: int = Field(ge=0, description="the attempt of the task that emitted it, from 0")
    session: str = Field(description="the session that emitted it: of an agent task, one session of its coding agent")
    row: dict[str, Any] = Field(description="the row's JSON, an instance of the model its kind declares")
    carried_from: int | None = Field(
        None,
        ge=0,
        validation_alias=AliasChoices("from", "carried_from"),
        serialization_alias="from",
        description="of a row copied from an earlier life, the life it was copied from, where a session emitted it; "
        "absent: a session emitted it here",
    )
    at: str = _at()


class LifeEnded(RecordModel):
    """The life ended, as the task ended or was deferred, before its result reached the flow. A
    life with no such line was cut by the end of the run's process: a resume does not skip its
    task, since it cannot tell how many rows to give the flow."""

    life: int = Field(ge=0, description="the life that ended")
    ended: Literal[True]
    count: int = Field(ge=0, description="how many rows the life holds")
    at: str = _at()


class QuestionAsked(RecordModel):
    """A question the task's coding agent asked flow code in a life, through the `ask` tool,
    checked against the model its kind declares (`agent_task(asks=)`). A question with the JSON of
    one the life holds is not written again: the tool waits for the answer to that one."""

    life: int = Field(ge=0, description="the life it was asked in")
    asked: Literal[True]
    number: int = Field(ge=0, description="its number among the questions of the life, from 0, apart from the rows")
    attempt: int = Field(ge=0, description="the attempt of the task that asked it, from 0")
    session: str = Field(description="the session of its coding agent that asked it")
    question: dict[str, Any] = Field(description="the question's JSON, an instance of the model its kind declares")
    at: str = _at()


class EmittedLogRow(RootModel[LifeBegan | RowEmitted | LifeEnded | QuestionAsked]):
    """One line of `runs/<run>/emitted/<key>.jsonl`, the rows the task of `<key>` emitted while
    it ran and the questions its coding agent asked (`<key>` as a file name:
    `runs.layout.file_name`): a life began, a row, a life ended, or a question. A reader passes
    over a line of another shape."""


class CheckpointLogRow(RecordModel):
    """One line of `runs/<run>/checkpoints/<key>.jsonl`, the value of a checkpoint of the Python task
    of `<key>` (`contraagent.checkpoint(name, fn)`): what `fn` returned, which every later call of
    the name by a run of the task with the same fingerprint returns from the record, without
    calling `fn` (`<key>` as a file name: `runs.layout.file_name`). The first line of a name and a
    fingerprint is the value; a reader passes over a line of another shape."""

    name: str = Field(description="the checkpoint's name, as the task's function gave it")
    fingerprint: str = Field(description="the fingerprint of the task as it ran (`Task.fingerprint`)")
    value: Any = Field(description="the value, as JSON: what `fn` returned")
    attempt: int = Field(ge=0, description="the attempt of the task that recorded it, from 0")
    session: str = Field(description="the session of the attempt that recorded it")
    at: str = _at()


#: Why a refused notice of flow code was not sent (`runs.notices.Refusal`).
_NOTICE_REFUSALS = (
    "`ended`: the task's current life ended; `full`: it holds `max_notices` notices; `long`: past `max_notice_length`; "
    "`reused`: flow code sent the life a notice of the same id with another text"
)


class QuestionNamed(RecordModel):
    """The question an answer answers: the life of the task it was asked in, and its number among
    the questions of that life (an `asked` line of `emitted/<key>.jsonl`)."""

    life: int = Field(ge=0, description="the life of the task the question was asked in")
    number: int = Field(ge=0, description="the question's number in that life")


class NoticePosition(RecordModel):
    """The id a notice of flow code has when flow code names none: the flow call that sent it and
    its number among the notices that flow call sent to the task."""

    call: str = Field(description="the flow call that sent it, by its number (as `flow_calls.jsonl` numbers it)")
    number: int = Field(ge=0, description="its number among the notices that flow call sent to the task, from 0")


class NoticeSent(RecordModel):
    """A notice sent to the task, numbered from 0 by its place among the `sent` lines."""

    sent: str = Field(
        description="the notice's text; of an answer, its JSON, or `no_reader` or `no_answer` when the run sent it with no value"
    )
    sender: Sender = Field(
        "person", description="who sent it: `person` (`contraagent notice send`) or `flow` (`Pending.notify`, `Ask.answer`)"
    )
    answers: QuestionNamed | None = Field(None, description="of an answer, the question it answers; absent for any other notice")
    id: str | NoticePosition | None = Field(
        None,
        description="of a notice of flow code (`Pending.notify`), its id, which takes effect once in a life: the name flow "
        "code gave it, or its position; absent for a person's notice and an answer",
    )
    at: str = _at()


class NoticesHanded(RecordModel):
    """A session of the task was handed notices: once a hook of its coding agent took them, or
    its Python function asked."""

    handed: list[int] = Field(description="the numbers of the notices handed, in the order sent")
    session: str = Field(description="the session that was handed them: of an agent task, one session of its coding agent")
    point: Point = Field(
        description="where: `start` and `resume` with a round's prompt, `turn` after a turn's tool calls, "
        "`final` as the agent would stop, `read` as a Python task read them (`contraagent.notices()`)"
    )
    at: str = _at()


class NoticeRefused(RecordModel):
    """A notice of flow code that was not sent: neither numbered nor handed. A person's refused
    notice is not recorded, since the command tells the person."""

    refused: NoticeRefusal = Field(description=f"why: {_NOTICE_REFUSALS}")
    text: str = Field(description="the notice's text; of a text longer than `max_notice_length`, its first `max_notice_length` characters")
    length: int | None = Field(
        None, ge=0, description="the whole text's length in characters, when `text` holds only its first characters; absent otherwise"
    )
    answers: QuestionNamed | None = Field(None, description="of a refused answer, the question it answered; absent otherwise")
    id: str | NoticePosition | None = Field(None, description="the id of the notice, as a `sent` line's; absent for an answer")
    at: str = _at()


class AnswerHanded(RecordModel):
    """The `ask` tool handed a session of the task the answer to its question: the first time that
    session asked for it once the answer was sent."""

    answered: int = Field(ge=0, description="the number of the notice that is the answer")
    session: str = Field(description="the session of its coding agent that was handed it")
    at: str = _at()


class NoticesClosed(RecordModel):
    """The task's current life ended, as the task ended, was deferred, or was
    cancelled while it ran: nothing is sent or handed in it after."""

    closed: Literal[True]
    at: str = _at()


class NoticesReopened(RecordModel):
    """A new life of the task began, as the task was queued again after its last life ended: by a
    resume, or by a run that resumes from another and copied its log. A line's life is the number
    of these lines before it; the emitted rows log names its lives by these numbers."""

    reopened: Literal[True]
    at: str = _at()


class NoticeLogRow(RootModel[NoticeSent | NoticesHanded | NoticeRefused | NoticesClosed | NoticesReopened | AnswerHanded]):
    """One line of `runs/<run>/notices/<key>.jsonl`, the notices of the task of `<key>` (`<key>`
    as a file name: `runs.layout.file_name`): a notice sent (an answer to a question too), a
    handing, a refused notice of flow code, a life that ended or began, or an answer handed. A
    reader passes over a line of another shape."""


# --- the spend log -----------------------------------------------------------

#: An amount of USD in the spend log: a finite number of 0 or more.
_Usd = Annotated[float, Field(ge=0, allow_inf_nan=False)]


class SpendLogRow(RecordModel):
    """One line of `runs/<run>/spend.jsonl`, the run's spend log (`runs.spend`): a launch round of
    the task `key` reserved what it may spend of the run spend cap before it launched
    (`reserved`), or a round ended and was charged what it cost (`charged`); a line holds one of the
    two, and the other is absent or null. A charge closes the last reservation of its task that
    is still open; as a resume opens the run, each reservation with no charge after it, of a
    launch the end of an earlier invocation cut, is charged at its amount. What the run spent is
    the `charged` lines together. A reader passes over a line of another shape."""

    # What `_one` checks, said in the schema too: one of the two amounts is a number.
    model_config: ClassVar[ConfigDict] = ConfigDict(
        json_schema_extra={
            "oneOf": [
                {"properties": {"reserved": {"type": "number"}}, "required": ["reserved"]},
                {"properties": {"charged": {"type": "number"}}, "required": ["charged"]},
            ]
        }
    )

    key: str = Field(min_length=1, description="the key of the task whose round it is")
    reserved: _Usd | None = Field(None, description="the amount reserved, in USD: the round's cost cap is no larger")
    charged: _Usd | None = Field(
        None,
        description="what the round was charged, in USD: its own cost as the coding agent reports it, or, when its "
        "cost is not known (`unknown`), its reservation, 0 when it held none",
    )
    unknown: bool = Field(
        False,
        description="on a `charged` line, true when the round's cost is not known: its coding agent reported none, "
        "raised, or was killed before it reported, or the end of an invocation cut the round; absent otherwise",
    )
    billing: Literal["metered", "flat-rate"] | None = Field(
        None,
        description="on a `charged` line, how the round's credential is billed, as its launch recorded it: `metered`, "
        "charged money for each call, or `flat-rate`, a login charged no money for a call (`charged` is then 0); absent "
        "when its launch returned no result (it raised, or the end of an invocation cut it)",
    )
    billing_from: Literal["declared", "agent"] | None = Field(
        None,
        description="where `billing` came from: `declared`, the credential's table, or `agent`, what the coding agent "
        "tells from its host; absent with `billing`",
    )
    at: str = _at()

    @model_validator(mode="after")
    def _one(self) -> SpendLogRow:
        if (self.reserved is None) == (self.charged is None):
            raise ValueError("a line of the spend log holds `reserved` or `charged`, one of the two")
        return self


# --- the cancels log ---------------------------------------------------------


class CancelsLogRow(RecordModel):
    """One line of `runs/<run>/cancels.jsonl`, the run's cancels log (`runs.cancels`): the run
    cancelled the task of `key` for `reason`, flow code's (`Pending.cancel(reason)`) or `unawaited`
    (a task called with `.options(cancel_unawaited=True)` that no flow call waits for any more), of
    `cause`. The run appends it before it tells the queue. A line of cause `flow` holds in every
    later invocation of the run, which cancels the task of the key as it is queued, so it never
    starts again: the log holds one such line of a key at most, and a reader takes a key's first
    one. A line of cause `redone` holds in its invocation only, and a resume runs the task again;
    the log holds one line of a key in each invocation at most. A reader passes over a line of
    another shape."""

    key: str = Field(min_length=1, description="the key of the task cancelled")
    reason: str = Field(min_length=1, description="why: the reason flow code gave, or `unawaited`")
    cause: CancelCause = Field(
        description="what a resume does with the cancel, by one rule for a `Pending.cancel` and an `unawaited` cancel alike: "
        "`redone`, the flow call that made the cancel had received a result that a resume redoes, a deferred, failed or "
        'partial result, the result of a task declared `on_resume="run_again"`, or the cancel of another task of this cause, '
        "so the cancel holds in its invocation only and a resume runs the task again; `flow`, every other cancel, which holds "
        "in every later invocation. The flow call that makes a `Pending.cancel` is the one whose code calls it; those that make "
        "an `unawaited` cancel created the task or waited for it"
    )
    at: str = Field(description="when the line was written, in ISO 8601")


# --- the arrivals log --------------------------------------------------------


class NoticeMarked(RecordModel):
    """The mark of the outcome of a notice in the arrivals log: the ticket of the notice it is of."""

    notice: Annotated[int, Field(ge=0)] | NoticeRefusal = Field(
        description="the number of the notice in its task's notices log, from 0, or the refusal it got as it was sent, "
        f"which is its outcome ({_NOTICE_REFUSALS})"
    )


class DeadlineMarked(RecordModel):
    """The mark of a time box's deadline in the arrivals log: the box's number."""

    deadline: int = Field(ge=0, description="the number of the time box among the boxes of its flow call, from 0")


class DeadlineNamed(RecordModel):
    """A time box's deadline in the arrivals log, by the flow call of the box and its number there."""

    call: str = Field(
        min_length=1,
        description="the id of the flow call whose code entered the time box (`contraagent.time_box`), or took the run's "
        "box (`contraagent.time_box()`)",
    )
    number: int = Field(ge=0, description="the number of the time box among the boxes of that flow call, from 0")


class ArrivalsLogRow(RecordModel):
    """One line of `runs/<run>/arrivals.jsonl`, the run's arrivals log (`runs.arrivals`): the
    `Arrivals` that the flow call `call` created as its `arrivals`-th gave the flow code an item
    at the place `place` of the items it gave, while it did not follow its record. A reader
    applies the lines of one `Arrivals` in order, each cutting the record to its place and then
    appending its item; the record is what a resume follows. A line holds at most one of
    `notice`, `ask` and `deadline` (a time box's deadline), with a `row` that is null, and a
    deadline's has the empty key.
    A reader passes over a line of another shape."""

    call: str = Field(min_length=1, description="the id of the flow call that created the `Arrivals`")
    arrivals: int = Field(ge=0, description="the number of the `Arrivals` among those its flow call created, from 0")
    place: int = Field(ge=0, description="the place of the item among the items the `Arrivals` gave, from 0")
    key: str = Field(description="the key of the task the item is of; empty for a time box's deadline, which is of no task")
    row: int | None = Field(
        ge=0,
        description="the number of the row the task emitted, from 0, for a row; null for the task's result, an outcome, a "
        "question and a deadline",
    )
    notice: int | None = Field(
        None,
        ge=0,
        description="of the outcome of a notice flow code sent the task (`Pending.notify`), the notice's place among the "
        "notices flow code sent the task in the invocation, from 0; absent for any other item",
    )
    ask: int | None = Field(
        None,
        ge=0,
        description="of a question the task asked (read with `async for` over its `Pending`), its number among the questions "
        "of its life, from 0; "
        "absent for any other item",
    )
    deadline: DeadlineNamed | None = Field(
        None,
        description="of a time box's deadline (`contraagent.time_box`), the box by its flow call and its number; absent for any other item",
    )
    mark: str | Annotated[int, Field(ge=0)] | NoticeMarked | DeadlineMarked | None = Field(
        description="what the item is of: of a result, the `attempt_id` of the journal row the run made of its attempt (of "
        "a task a resume skipped, of its last journal row), a string; of a row or a question, the life of the task it "
        "is in, a number; of an outcome, the ticket of its notice: its number in the task's notices log, "
        'as `{"notice": n}`, or the refusal it got as it was sent, as `{"notice": "ended"}`; of a time box\'s deadline, the box\'s number, '
        'as `{"deadline": n}`; null when the run knew none. A resume takes the item from the record only when the task it '
        "skips gives that attempt, or that life, an outcome once the run gave it and its notice has that ticket, and a "
        "deadline once the run gave it or as the record names it",
    )
    at: str = Field(description="when the line was written, in ISO 8601")


class DeadlinesLogRow(RecordModel):
    """One line of `runs/<run>/deadlines.jsonl`, the run's deadlines log (`runs.arrivals`): the code
    of the flow call `call` entered its `number`-th time box (`contraagent.time_box`), whose
    deadline is `time` by the wall clock. The run appends it before the box exists, and none for a
    box whose deadline a resume kept; a reader takes the first line of a box. A resume gives a box
    entered again that deadline only when `[run] deadline_from` is `"run"` or `"chain"`, and a run
    that resumes from another copies the log only when it is `"chain"`. A reader passes over a line
    of another shape."""

    call: str = Field(min_length=1, description="the id of the flow call whose code entered the time box")
    number: int = Field(ge=0, description="the number of the time box among the boxes of its flow call, from 0")
    time: str = Field(description="the box's deadline, in ISO 8601 with microseconds, in UTC")
    at: str = Field(description="when the line was written, in ISO 8601")


# --- run.json --------------------------------------------------------------


class RunInfo(RecordModel):
    """`runs/<run>/run.json`: who drives the run (`pid`, `start_ticks`, `host_id`), which run
    it is (`run_id`, `run_uid`), its run format, and what the run recorded about itself since.
    `Run.update_info` may add fields of a caller's own."""

    model_config = ConfigDict(extra="allow")

    format: int = Field(1, ge=1, description="the run format of the run directory; a run.json without it is of run format 1")
    run_id: str
    run_uid: str = Field(description="the id no other run has, on any host; kept when the run is resumed")
    host_id: str = Field(description="the host that drives the run (`CONTRAAGENT_HOST_ID`, else the host name)")
    run_group: str
    pid: int
    start_ticks: int | None = Field(
        description="the start of `pid` as the host's OS records it: on Linux clock ticks after boot "
        "(`/proc/<pid>/stat`), on macOS and Windows microseconds after the epoch; compared only "
        "for equality on this host, so a recycled pid is not taken for the run's process"
    )
    argv: list[str]
    cwd: str = Field(description="the run's working directory, absolute")
    input_roots: dict[str, str] | None = Field(
        None,
        description="the run's input roots (`Pipeline(input_roots=)`, `--input-root`): each name and its directory, "
        "absolute; absent when it names none",
    )
    started_at: str = Field(description="when the latest run start began")
    first_started_at: str | None = Field(
        None,
        description='when the run\'s first run start began, kept by every later one (`[run] deadline_from = "run"` '
        "counts the run's deadline from it); absent in a run of an earlier release",
    )
    chain_started_at: str | None = Field(
        None,
        description="when the first run start of the run's chain of runs began, kept by every later one "
        '(`[run] deadline_from = "chain"` counts the run\'s deadline from it): a run that resumes from another '
        "(`resumed_from`) begins with that run's, and a run that resumes from none with its own first start; absent in a "
        "run of an earlier release",
    )
    finished_at: str | None = Field(None, description="when the run finished; absent while it runs or after it was killed")
    stub: bool | None = Field(None, description="true for a stub run")
    replay: str | None = Field(None, description="the recordings directory a replay plays")
    resumed_from: dict[str, str] | None = Field(
        None,
        description="the run this run resumes from (`Pipeline.run(resume_from=)`, `--resume-from`): its `run_id` and "
        "`run_uid`; absent for a run that resumes from none",
    )
    max_workers: int | None = Field(None, description="how many tasks run at once")
    quota_caps: dict[str, dict[Literal["five_hour_pct", "seven_day_pct"], float]] | None = Field(
        None, description="by credential, the quota caps of each that has one"
    )
    quota_rule: str | None = Field(None, description="the quota rule's `module.qualname`; empty without one")
    flow: str | None = Field(
        None,
        description="`module.qualname` of the run's top flow (`Pipeline.run(flow)`): the runs of one flow, which the monitor's "
        "forecast compares; absent in a run of an earlier release",
    )
    preflight: PreflightRecord | None = Field(None, description="what the run's preflight did")
    max_run_spend_usd: float | None = Field(
        None,
        description="the run spend cap of its latest invocation (`[run] max_run_spend_usd`): "
        "the most every launch of the run may cost together, in USD; null for none, absent in a run of an earlier release",
    )


# --- resume cursor ---------------------------------------------------------


class HistoryEntry(RecordModel):
    """One transition, run- and unit-level alike: `{name, at}`."""

    model_config: ClassVar[ConfigDict] = ConfigDict(validate_assignment=True)

    name: str
    at: datetime


class Inflight(RecordModel):
    """Work items dispatched but not yet recorded, and who dispatched them.

    `pid`/`start_ticks` identify the dispatching process, not just a
    timestamp: `CursorStore.set_inflight` uses them to tell "the prior
    dispatcher is still alive" from "that process is gone" as a verifiable
    fact rather than a guess about how long a launch should take.
    """

    model_config: ClassVar[ConfigDict] = ConfigDict(validate_assignment=True)

    item_ids: list[str] = Field(default_factory=list)
    since: datetime
    pid: int | None = None
    #: The start of `pid` as the OS records it (`RunInfo.start_ticks`).
    start_ticks: int | None = None


class UnitCursor(RecordModel):
    """One unit's position in the per-unit step sequence.

    `stage` is the run stage that was active the last time this unit's step
    advanced: the run's stage can move on while a unit mid-fan-out has not
    been touched, and comparing the two is how a reader tells a unit is
    lagging rather than done. `completed` lists the steps already applied.
    `loop_pass` is the pass number of a loop inside the step (0 until a loop records one).
    """

    model_config: ClassVar[ConfigDict] = ConfigDict(validate_assignment=True)

    stage: str | None = None
    step: str | None = None
    completed: list[str] = Field(default_factory=list)
    loop_pass: int = 0
    inflight: Inflight | None = None
    history: list[HistoryEntry] = Field(default_factory=list)


class Cursor(RecordModel):
    """The run's one resume cursor.

    `markers` is a free-form store of event lists keyed by name (a stall, a
    skipped step, a reroute): no closed vocabulary, so values stay
    `list[dict]` rather than per-key models.
    """

    model_config: ClassVar[ConfigDict] = ConfigDict(validate_assignment=True)

    schema_version: str
    run: str
    stage: str | None = None
    completed_stages: list[str] = Field(default_factory=list)
    history: list[HistoryEntry] = Field(default_factory=list)
    units: dict[str, UnitCursor] = Field(default_factory=dict)
    markers: dict[str, list[dict[str, Any]]] = Field(default_factory=dict)
    updated_at: datetime
