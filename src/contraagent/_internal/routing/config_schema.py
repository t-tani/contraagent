"""The pipeline config file as pydantic models: the source of its JSON Schema
(`contraagent/docs/schemas/pipeline.schema.json`).

`PipelineConfig` reads the file itself, with messages that name the table and the key;
these models state the same tables and keys (`TABLES`, `RUN_KEYS`, `DEFAULTS_KEYS`,
`TASK_ROUTING_KEYS`, `TASK_TABLE_KEYS`, `NOTICE_KEYS`, the credential types), so an editor or a CI step
can check a file with no contraagent installed.
"""

from __future__ import annotations

from typing import Annotated, Any, Literal, Union

from pydantic import BaseModel, ConfigDict, Field, StrictBool, StrictFloat, StrictInt, TypeAdapter

from contraagent._internal.backends.credentials import AnyCredential
from contraagent._internal.routing.config import MIN_KILL_GRACE_S, WORKER_KILL_AFTER_S, WORKER_TICK_S
from contraagent._internal.routing.kind_config import (
    MAX_CONTINUATIONS_LIMIT,
    MAX_CORRECTIONS_LIMIT,
    MAX_TURNS_GROWTH_LIMIT,
)
from contraagent._internal.routing.preflight import PreflightPolicy

#: A `context_warn_pct`: a whole percent from 1 to 99.
WarnPct = Annotated[StrictInt, Field(ge=1, le=99)]
#: A `timeout_s`: seconds above 0.
Timeout = Union[Annotated[StrictInt, Field(gt=0)], Annotated[StrictFloat, Field(gt=0, allow_inf_nan=False)]]  # noqa: UP007
#: A `max_spend_usd`: USD above 0.
SpendCap = Union[Annotated[StrictInt, Field(gt=0)], Annotated[StrictFloat, Field(gt=0, allow_inf_nan=False)]]  # noqa: UP007
#: A `max_notices` or a `max_notice_length`: a whole number of 1 or more.
NoticeCap = Annotated[StrictInt, Field(ge=1)]
#: A `max_corrections`: the corrections in all, the stop hook's and the resumes.
Corrections = Annotated[StrictInt, Field(ge=0, le=MAX_CORRECTIONS_LIMIT)]
#: A `max_continuations`: the continuation rounds of a launch.
Continuations = Annotated[StrictInt, Field(ge=0, le=MAX_CONTINUATIONS_LIMIT)]
#: A `max_turns_growth`: what each fresh attempt multiplies `max_turns` by.
Growth = Union[  # noqa: UP007
    Annotated[StrictInt, Field(ge=1, le=MAX_TURNS_GROWTH_LIMIT)],
    Annotated[StrictFloat, Field(ge=1, le=MAX_TURNS_GROWTH_LIMIT, allow_inf_nan=False)],
]


class _Table(BaseModel):
    model_config = ConfigDict(extra="forbid", populate_by_name=True)

    comment: Any = Field(None, alias="_comment", description="a comment; never read")


class FallbackTable(_Table):
    """One block of a failover chain, `[[defaults.fallbacks]]` or `[[tasks.<kind>.fallbacks]]`:
    the next hop. Block order is hop order."""

    agent: str = Field(description="a registered coding agent")
    model: str
    credential: str = Field("", description="a `[credentials.<name>]`; without it, the kind's own")
    stops: list[str] | None = Field(
        None,
        description="the stops of an earlier hop's launch this hop is for (`rate_limited`, `refused`, ...); without it, every stop",
    )


class PerTaskTable(_Table):
    """What one running task that claims a name needs of the host (`PerTask`): give one or both."""

    memory_mb: StrictInt | None = Field(None, ge=1)
    cores: StrictInt | None = Field(None, ge=1)


class _Routing(_Table):
    agent: str | None = Field(None, description="a registered coding agent: claude, omp, omp-rpc, opencode, pi, codex, agy")
    model: str | None = None
    effort: str | None = None
    credential: str | None = Field(None, description='a `[credentials.<name>]`; without it, "ambient"')
    worker: str | None = Field(None, description="a `[workers.<name>]` its launches run on; without it, this host")
    model_failover: StrictBool | None = None
    fallbacks: list[FallbackTable] | None = Field(None, description="the failover chain; block order is hop order")


#: A name a launch may connect to (`NETWORK_NAME`).
NetworkName = Annotated[str, Field(pattern=r"^(\*|(\*\.)?[a-z0-9_-]+(\.[a-z0-9_-]+)*)(:[0-9]{1,5})?$")]


class ConfinementTable(_Table):
    """`[tasks.<kind>.confinement]`: what the kind's coding agent may read, write and connect to;
    a worker confines each of its launches to it. Each key replaces the declaration's
    (`agent_task(table=)`)."""

    read: list[str] | None = Field(
        None,
        description=(
            "the files of the working directory shown read-only, patterns as `changes` reads them,"
            " and absolute paths of the worker's host shown read-only at the same path; a path may name {unit},"
            " {key} and {kind}"
        ),
    )
    write: list[str] | None = Field(
        None, description="the directories of the working directory shown writable; a path may name {unit}, {key} and {kind}"
    )
    network: list[NetworkName] | None = Field(
        None,
        description=(
            "the names a launch may connect to besides its route's: a DNS name, *. and one, or *;"
            " HTTPS at port 443 and HTTP at 80, or at the port that name:port gives"
        ),
    )
    mount: dict[str, str] | None = Field(
        None,
        description=(
            "paths of the worker's host shown read-only under the working directory: each key the directory of the"
            " working directory it is shown at, each value an absolute path of the worker's host, which may name"
            " {unit}, {key} and {kind}"
        ),
    )
    hide: list[str] | None = Field(
        None,
        description=(
            "absolute paths of the worker's host left out of those read shows, each under a whole path of read; a"
            " hidden path always wins, but for a hole: a path of read that is a hidden path and one field, such as"
            " /srv/project/sessions/{unit}"
        ),
    )
    add_ons: bool | None = Field(
        None,
        description=(
            "whether a launch sees the add-ons of its coding agent on the worker's host (the plugins, skills, agent"
            " definitions, commands and extensions installed into the coding agent's own home), read-only"
        ),
    )


class WorkerTable(_Table):
    """`[workers.<name>]`: a worker, on another host or in a container, that the kinds naming it
    run their launches on."""

    command: list[str] = Field(
        description="the command that starts the worker with the connection on its stdin and stdout, "
        'such as ["ssh", "host", "contraagent", "worker"]'
    )
    exclude: list[str] | None = Field(
        None, description="the paths of a task's working directory its copies leave out, patterns as a task's `changes`"
    )
    read: list[str] | None = Field(
        None, description="absolute paths of the worker's host every confined launch sees read-only, besides its confinement's"
    )
    offer: list[str] | None = Field(
        None,
        description=(
            "absolute paths of the worker's host a kind's confinement may show, by its read or its mount;"
            " a confinement may show a path of read or offer, or one under it"
        ),
    )
    network: list[NetworkName] | None = Field(None, description="the names every confined launch may connect to, besides its confinement's")
    timeout_grace_s: float | None = Field(
        None, ge=0, description="seconds past a launch's timeout_s the run waits for the worker's end (30)"
    )
    kill_grace_s: float | None = Field(
        None,
        ge=MIN_KILL_GRACE_S,
        description=(
            "seconds the run waits for the worker to stop a launch it ended, before it cuts the connection (30); at least"
            f" {MIN_KILL_GRACE_S:g}, the {WORKER_KILL_AFTER_S:g} seconds a worker waits before it kills a launch's processes"
            f" and two of its {WORKER_TICK_S:g}-second looks at its clock"
        ),
    )
    start_timeout_s: float | None = Field(None, ge=0, description="seconds the worker may take to answer once its command starts (120)")


#: A number of seconds of the run table: finite, 0 or more.
Seconds = Union[Annotated[StrictInt, Field(ge=0)], Annotated[StrictFloat, Field(ge=0, allow_inf_nan=False)]]  # noqa: UP007


class RunTable(_Table):
    """`[run]`, the run table: the settings of the whole run, not of a kind."""

    max_concurrent: StrictInt | None = Field(None, ge=1, description="tasks running at once, across kinds (4)")
    max_passes: StrictInt | None = Field(None, ge=1, description="the passes each `while` loop of flow code may make (10)")
    max_run_spend_usd: SpendCap | None = Field(
        None, description="the run spend cap: the most every launch of the run may cost together, across its resumes, in USD"
    )
    deadline_s: Timeout | None = Field(
        None, description="the run's deadline, in seconds from the start it counts from (deadline_from); none without it"
    )
    deadline_from: Literal["invocation", "run", "chain"] | None = Field(
        None,
        description='how the deadlines are fixed, the run\'s and that of every time box of flow code: "invocation", on each '
        'invocation, counted from its start; "run", on the run\'s first invocation, kept across its resumes; or "chain", on '
        'the first invocation of its chain of runs, which a run that resumes from another takes from that run ("invocation")',
    )
    grace_s: Seconds | None = Field(None, description="how long past the deadline the finishing kinds still launch (900)")
    slack_s: Seconds | None = Field(None, description="from how long before the deadline the queue orders for it (a quarter of deadline_s)")
    finishing_kinds: list[str] | None = Field(None, description="the kinds that still launch past the deadline, first as it nears")
    overdue_s: Seconds | None = Field(None, description="how long a task that can start may wait before it comes first (600)")
    retry_wait_s: Seconds | None = Field(
        None, description="the wait before the one retry of a task that ended api_error, no_output or launch_failed (60)"
    )
    throttle_s: Seconds | None = Field(None, description="how long two rate_limited ends in a row halve the tasks running at once (300)")
    claim_capacity: dict[str, Annotated[StrictInt, Field(ge=0)] | PerTaskTable] | None = Field(
        None, description="how many running tasks may claim each name, by the name or an fnmatch pattern"
    )
    service_cooloff_s: Seconds | None = Field(
        None, description="the seconds after a failed start of a service before a task tries it again; none: never in the run"
    )
    preflight: PreflightPolicy | None = Field(None, description='probe every route before the first task ("off")')
    keep_transcripts: StrictBool | None = Field(None, description="write each launch's stream file (true)")


class _TaskRouting(_Routing):
    confinement: ConfinementTable | None = None
    disallowed_tools: list[str] | None = Field(None, description='tools its launches may not use: "WebFetch", "Bash(git push:*)"')
    safety_stop_failover: list[Literal["response", "tool"]] | None = Field(
        None,
        description="the parts of a launch whose safety stop moves a launch that ended well to the next hop of the chain",
    )


class TaskTable(_TaskRouting):
    """`[tasks.<kind>]`, a task table: one kind's routing, budgets and failover chain. Of a
    Python task's kind, only `max_emitted`, `max_notices` and `max_notice_length` are read."""

    max_turns: StrictInt | None = Field(None, description="turns per launch, a turn being one response of the model (50)")
    timeout_s: Timeout | None = Field(None, description="seconds per launch (600)")
    max_budget_usd: StrictInt | StrictFloat | None = None
    max_spend_usd: SpendCap | None = Field(
        None, description="the most a task's launches may cost together, every round of every hop of every attempt, in USD"
    )
    max_emitted: Annotated[StrictInt, Field(ge=1)] | None = Field(
        None, description="the most rows a task of a kind that emits rows (`agent_task(emits=)`) may emit, its hops and attempts together"
    )
    max_asks: Annotated[StrictInt, Field(ge=1)] | None = Field(
        None,
        description="the most questions a task of a kind that asks them (`agent_task(asks=)`) may ask, its hops and attempts together",
    )
    stall_s: StrictInt | StrictFloat | None = None
    context_budget: StrictInt | None = None
    context_warn_pct: WarnPct | None = None
    max_denials: StrictInt | None = None
    max_concurrent: StrictInt | None = None
    retries: StrictInt | None = None
    retry_backoff_base: StrictInt | StrictFloat | None = None
    max_corrections: Corrections | None = None
    max_continuations: Continuations | None = None
    max_turns_growth: Growth | None = None
    max_notices: NoticeCap | None = Field(None, description="the most notices flow code may send one life of a task, with a person's")
    max_notice_length: NoticeCap | None = Field(None, description="the most characters of one notice flow code sends")


class DefaultsTable(TaskTable):
    """`[defaults]`: the default of every key of a task table, for each kind whose table does not
    give it; `[[defaults.fallbacks]]` is the failover chain of every kind without its own."""


class PipelineFile(_Table):
    """A pipeline config file (`pipeline.toml`)."""

    run: RunTable | None = None
    defaults: DefaultsTable | None = None
    tasks: dict[str, TaskTable] | None = Field(None, description="the task tables, by kind")
    credentials: dict[str, AnyCredential] | None = Field(
        None, description="identities a launch may authenticate as, by name; `ambient` is built in"
    )
    workers: dict[str, WorkerTable] | None = Field(None, description="the workers the kinds that name one run their launches on, by name")
    pipeline: dict[str, dict[str, Any]] | None = Field(None, description="the pipeline tables: a pipeline's own, never checked")


def _no_null(node: Any) -> Any:
    """`node` without `null`, which TOML cannot write: an optional key is one left out."""
    if isinstance(node, list):
        return [_no_null(n) for n in node]
    if not isinstance(node, dict):
        return node
    out = {k: _no_null(v) for k, v in node.items() if not (k == "default" and v is None)}
    options = [o for o in out.get("anyOf", ()) if o != {"type": "null"}]
    if "anyOf" in out and len(options) == 1:
        del out["anyOf"]
        out = {**options[0], **out}
    elif "anyOf" in out:
        out["anyOf"] = options
    return out


def config_schema() -> dict:
    """The JSON Schema of a pipeline config file. A credential table takes its name from
    the table, so its schema has no `name`, and it must give its `type`."""
    schema = _no_null(PipelineFile.model_json_schema(by_alias=True))
    schema["$schema"] = "https://json-schema.org/draft/2020-12/schema"
    credential_types = TypeAdapter(AnyCredential).json_schema()["$defs"]
    for name, definition in schema["$defs"].items():
        if name in credential_types:
            definition["properties"].pop("name", None)
            definition["required"] = sorted({*definition.get("required", ()), "type"})
    return schema
