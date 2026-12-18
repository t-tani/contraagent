"""Pipeline configuration: one TOML file.

    [run]                   the run table: the settings of the whole run (see RUN_KEYS):
                            max_concurrent, max_passes, max_run_spend_usd, the run's deadline
                            and how the queue orders for it, the retry and throttle waits,
                            preflight, keep_transcripts, service_cooloff_s
    [run.claim_capacity]    how many running tasks may claim each name: a number, or a
                            table of what one needs of the host (`PerTask`)
    [defaults]              the default of every key of a task table, for each kind whose
                            table gives none (see TASK_KEYS)
    [[defaults.fallbacks]]  the failover chain every kind without its own shares
    [tasks.<kind>]          a task table: one kind's routing and budgets (see profile.TASK_TABLE_KEYS),
                            and optionally its own [[tasks.<kind>.fallbacks]] chain
    [credentials.<name>]    identities a launch may authenticate as (see backends/credentials.py)

Why TOML: the failover chain is an *ordered* list an operator reorders by
hand; array-of-tables with real comments reads that well, and `tomllib`
is in the standard library.

Everything else a domain wants in the file (its own tables) is ignored
here and reachable through `PipelineConfig.raw`.
"""

from __future__ import annotations

import difflib
import math
import re
import tomllib
from collections.abc import Mapping, Sequence
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Literal, TypedDict

from contraagent._internal.backends.credentials import AMBIENT, CredentialError, parse_credentials
from contraagent._internal.backends.launch import (
    SPEND_RANGE,
    TIMEOUT_RANGE,
    Confinement,
    field_problem,
    hidden_problem,
    hide_problems,
    is_spend_cap,
    is_timeout,
)
from contraagent._internal.dispatch.queue import GRACE_S, OVERDUE_S, RETRY_WAIT_S, THROTTLE_S
from contraagent._internal.errors import ContraagentError, did_you_mean
from contraagent._internal.routing.kind_config import (
    MAX_CONTINUATIONS_LIMIT,
    MAX_CORRECTIONS_LIMIT,
    MAX_TURNS_GROWTH_LIMIT,
    SAFETY_STOP_FAILOVER,
    TASK_TABLE_KEYS,
)

#: A tool, or a tool with a pattern of what it is given, as Claude Code writes them: `WebFetch`,
#: `Bash(git push:*)` (`[tasks.<kind>].disallowed_tools`).
TOOL_RULE = re.compile(r"\w+(\(.+\))?")


class ConfigError(ContraagentError, ValueError):
    """A config file exists but cannot be read or is malformed."""


#: The top-level tables of a pipeline config. `[pipeline.<name>]` are the pipeline tables:
#: a pipeline's own, read by its code (`PipelineConfig.table`), their keys never checked.
TABLES = ("run", "defaults", "tasks", "credentials", "workers", "pipeline", "_comment")

#: The routing keys of `[defaults]` and of a task table: where a kind runs.
ROUTING_KEYS = ("agent", "model", "effort", "credential", "model_failover", "fallbacks")

#: The keys of a task table, and of `[defaults]` for every kind without its own, that cap the
#: notices flow code sends a task (`Pending.notify`): the most notices one life of the task holds,
#: and the most characters of one. Whole numbers of 1 or more.
NOTICE_KEYS = ("max_notices", "max_notice_length")

#: The caps of flow code's notices when neither a task table nor `[defaults]` gives them.
MAX_NOTICES = 100
MAX_NOTICE_LENGTH = 4000

#: The keys of a task table beside `TASK_TABLE_KEYS` (and `_comment`).
TASK_ROUTING_KEYS = (*ROUTING_KEYS, "worker", "confinement", "disallowed_tools", "safety_stop_failover")

#: Every key of a task table (`[tasks.<kind>]`, but `_comment`); each is a key of `TaskTable`
#: (`agent_task(table=)`), the kind's default.
TASK_KEYS = (*TASK_ROUTING_KEYS, *TASK_TABLE_KEYS, *NOTICE_KEYS)

#: The keys of the task table of a Python task's kind (`@python_task`): the caps of its rows
#: and of the notices flow code sends it. A Python task runs no coding agent, so the other
#: keys bound nothing of it.
PYTHON_TASK_KEYS = ("max_emitted", *NOTICE_KEYS)

#: The keys of `[defaults]`: every key of a task table, each the default of every kind whose
#: table does not give it (`[[defaults.fallbacks]]`, the failover chain of every kind without its own).
DEFAULTS_KEYS = TASK_KEYS

#: How many `while` passes flow code may make, when the run table gives no `max_passes`.
MAX_PASSES = 10

#: The keys of the run table (`[run]`), each with the value a run takes when the table does not
#: give it (`PipelineConfig.run_table`): the settings of the whole run, not of a kind.
RUN_DEFAULTS: dict[str, Any] = {
    "max_concurrent": 4,
    "max_passes": MAX_PASSES,
    "max_run_spend_usd": None,
    "deadline_s": None,
    "deadline_from": "invocation",
    "grace_s": GRACE_S,
    "slack_s": None,
    "overdue_s": OVERDUE_S,
    "retry_wait_s": RETRY_WAIT_S,
    "throttle_s": THROTTLE_S,
    "claim_capacity": {},
    "service_cooloff_s": None,
    "preflight": "off",
    "keep_transcripts": True,
}
RUN_KEYS = tuple(RUN_DEFAULTS)

#: The keys of the run table that are a number of seconds, 0 or more.
_RUN_SECONDS = ("grace_s", "slack_s", "overdue_s", "retry_wait_s", "throttle_s", "service_cooloff_s")

#: The keys that this release does not read and a config file may still give, as 0.14.0 or a
#: build before this release read them, by table (`tasks`, `defaults`, `workers`, `run`): where
#: each went. A file that gives one is refused with that, not with a guess at a near key.
RENAMED_KEYS: dict[str, dict[str, str]] = {
    "tasks": {
        "partial_on": "moved to the declaration, agent_task(partial_on=)",
        "keep_failed_changes": "moved to the declaration, agent_task(keep_failed_changes=)",
        "carry_emitted": 'moved to the declaration, agent_task(on_resume="start_over")',
        "max_asks": "merged into max_emitted, which counts rows and questions together",
    },
    "defaults": {
        **{
            key: "moved to the run table, [run]"
            for key in ("max_passes", "max_run_spend_usd", "deadline_s", "deadline_from", "preflight", "claim_capacity")
        },
        "max_asks": "merged into max_emitted, which counts rows and questions together",
    },
    "workers": {"grace_s": "renamed to timeout_grace_s"},
    "run": {
        "finishing_kinds": "removed: the clean-up that launches past the deadline goes in a shield box, "
        "async with contraagent.time_box(seconds, shield=True)"
    },
}


class TaskTable(TypedDict, total=False):
    """A task table (`[tasks.<kind>]`) as code gives it: the kind's defaults from its
    declaration (`agent_task(table=)`). Each key is the key of the config file's table of the
    same name and takes the same values; the config file's `[tasks.<kind>]` outranks it key by
    key. A key left out is the config file's, else `[defaults]`'s, else the built-in default
    that `contraagent check` names (`max_turns` 50, `timeout_s` 600).

    `agent`: the coding agent the kind runs on, a registered `Backend` name (`"claude"`, `"omp"`).
    `model`: the model, in its coding agent's own name; empty, the agent's default.
    `effort`: the reasoning effort, one of the agent's own levels (`Backend.effort_levels`).
    `credential`: the `[credentials.<name>]` it launches with; `"ambient"`, the host's own setup.
    `model_failover`: hand the same-agent models of its failover chain to the coding agent's own
    flag, so it may change model inside one launch.
    `fallbacks`: its failover chain, hop by hop, each a table as `[[tasks.<kind>.fallbacks]]`
    writes one (`{"agent": "omp", "model": "..."}`); it replaces `[[defaults.fallbacks]]`.
    `worker`: the `[workers.<name>]` its launches run on, on another host or in a container
    (contraagent docs workers, Run a kind on a worker); none: this host.
    `confinement`: what its coding agent may read, write and connect to (`Confinement`); a worker
    confines each of its launches to it, and `contraagent check` refuses a kind with one that
    would run on this host (contraagent docs workers, Confine a kind).
    `disallowed_tools`: tools its launches may not use, in Claude Code's names and patterns
    (`["WebFetch", "Bash(git push:*)"]`).
    `safety_stop_failover`: the parts of a launch (`"response"`, `"tool"`) whose safety stop
    (`SafetyStop`) moves a launch that ended well to the next hop of its failover chain,
    which starts it again; the last hop's result stands. A launch that failed fails over anyway.
    `max_turns`: turns per launch, a turn being one response of the model (default 50).
    `timeout_s`: seconds per launch, above 0 (default 600). `max_budget_usd`: cost per launch,
    as the coding agent reports it. `max_spend_usd`: cost per task, every round of every hop of
    every attempt together: once its launches spent it, none launches again, and the task ends
    on its last launch's result.
    `stall_s`: stop a launch whose transcript is silent this many seconds. `context_budget`: stop
    a launch once one call's input passes this many tokens. `context_warn_pct`: warn once a
    launch's peak context passes this percent of `context_budget` (1 to 99); the launch goes on.
    `max_denials`: stop a launch after this many permission denials.
    `max_concurrent`: tasks of this kind running at once (the run table's `max_concurrent` caps the run).
    `retries`: fresh-session attempts after the first, each after one that made no progress
    (default 2); `retry_backoff_base`: the seconds before the first of them, doubled per attempt.
    `max_corrections`: 0 to 20 (default 3): how many times in all an output that fails its checks
    goes back to the same session with the errors, before the task ends `invalid_output`.
    `max_continuations`: 0 to 10 (default 0): how many times a round of a launch that stopped on
    its `max_turns` goes on in the same session, with the whole budget again.
    `max_turns_growth`: 1 to 10 (default 1): what each fresh attempt multiplies `max_turns` by
    (the n-th has `max_turns * max_turns_growth ** n`, rounded up). At 1 a task whose attempt
    ended on `max_turns` gets no fresh attempt, as the same budget would stop it again.
    `max_emitted`: the most rows and questions together a task of a kind with `emits` or `asks`
    may send in one life, its hops and attempts in one invocation of the run together; past it
    the `emit` and `ask` tools refuse, telling the agent to send no more, and `contraagent.emit`
    raises `EmitRefused` (none: no cap); `agent_task` raises TypeError for it in the `table=` of a
    kind that neither emits nor asks, and `contraagent check` warns of one in such a kind's task
    table. `max_notices`: the most notices one life of a task
    may hold, a person's and flow code's together, past which flow code's are refused
    (`Pending.notify`); `max_notice_length`: the most characters of one notice of flow code.
    Without them, `[defaults]`'s, else 100 and 4000.
    """

    agent: str
    model: str
    effort: str
    credential: str
    model_failover: bool
    fallbacks: Sequence[Mapping[str, Any]]
    worker: str
    confinement: Confinement
    disallowed_tools: Sequence[str]
    safety_stop_failover: Sequence[Literal["response", "tool"]]
    max_turns: int
    timeout_s: float
    max_budget_usd: float
    max_spend_usd: float
    max_emitted: int
    stall_s: float
    context_budget: int
    context_warn_pct: int
    max_denials: int
    max_concurrent: int
    retries: int
    retry_backoff_base: float
    max_corrections: int
    max_continuations: int
    max_turns_growth: float
    max_notices: int
    max_notice_length: int


#: The keys of a worker's table (`[workers.<name>]`).
WORKER_KEYS = ("command", "exclude", "read", "offer", "network", "timeout_grace_s", "kill_grace_s", "start_timeout_s")
#: How long a worker waits after it asks a launch's process group to stop before it kills the
#: group, and how often it looks at its clock, in seconds (`remote/serve.py`).
WORKER_KILL_AFTER_S = 10.0
WORKER_TICK_S = 0.25
#: The least `kill_grace_s` of a worker's table: the worker's wait before it kills, and two of its
#: looks at its clock. After a lost connection the run waits the lease and `kill_grace_s`, by when
#: the worker, which heard nothing for its lease, has asked the launch's group to stop and killed
#: it; the transport's delay and the drift of the two clocks come on top.
MIN_KILL_GRACE_S = WORKER_KILL_AFTER_S + 2 * WORKER_TICK_S

#: The keys of a kind's confinement (`[tasks.<kind>.confinement]`).
CONFINEMENT_KEYS = ("read", "write", "network", "mount", "hide", "add_ons")

#: A name a confinement or a worker lets a launch connect to: a DNS name in lower case, `*.`
#: and such a name (every name under it), or `*` (any name).
NETWORK_NAME = re.compile(r"(\*|(\*\.)?[a-z0-9_-]+(\.[a-z0-9_-]+)*)(:[0-9]{1,5})?")


@dataclass(frozen=True)
class WorkerSpec:
    """A worker, as its `[workers.<name>]` table gives it: the command that starts it with the
    connection on its stdin and stdout; the paths of a task's working directory its copies leave
    out (`exclude`, patterns as a task's `changes`); how long past a launch's `timeout_s` the run waits for
    the worker's end (`timeout_grace_s`); how long after the run ends a launch itself it waits for the
    worker to say the launch's processes ended before it cuts the connection (`kill_grace_s`);
    and how long the worker may take to answer once its command starts (`start_timeout_s`).
    For the kinds with a confinement it runs: the paths of its host every launch sees read-only
    besides the confinement's (`read`, absolute), the paths of its host a kind's confinement may
    show, by its `read` or its `mount` (`offer`, absolute; a path under one of `read` or
    `offer`), and the names every launch may connect to (`network`)."""

    name: str
    command: tuple[str, ...]
    exclude: tuple[str, ...] = ()
    timeout_grace_s: float = 30.0
    kill_grace_s: float = 30.0
    start_timeout_s: float = 120.0
    read: tuple[str, ...] = ()
    offer: tuple[str, ...] = ()
    network: tuple[str, ...] = ()


def _unknown_keys(where: str, unknown: set[str], allowed, elsewhere: tuple[str, ...] = (), renamed: Mapping[str, str] | None = None) -> str:
    """`elsewhere`: keys of another table, named when an unknown key is close to one of them:
    the run table's in a task table or `[defaults]`, a task table's in another table.
    `renamed`: the keys of this table that this release no longer reads (`RENAMED_KEYS`), each named
    with where it went."""
    named = sorted(k for k in allowed if k != "_comment")
    other = "a [run] key" if set(elsewhere) == set(RUN_KEYS) else "a [tasks.<kind>] key"

    def hint(k: str) -> str:
        if renamed and k in renamed:
            return f" ({renamed[k]})"
        if guess := did_you_mean(k, named):
            return guess
        close = difflib.get_close_matches(k, elsewhere, n=1, cutoff=0.6)
        return f" ({close[0]} is {other})" if close else ""

    keys = ", ".join(f"{k!r}{hint(k)}" for k in sorted(unknown))
    return f"{where} has unknown keys {keys}; expected {', '.join(named)}"


def _bad_names(names: object) -> str:
    """What is wrong with a list of network names (`NETWORK_NAME`); '' when nothing is."""
    if not isinstance(names, list):
        return f"= {names!r} is not a list of names"
    bad = [n for n in names if not isinstance(n, str) or not NETWORK_NAME.fullmatch(n)]
    if bad:
        return (
            f"holds {', '.join(repr(b) for b in bad)}: each is a DNS name in lower case (pypi.org), *. and one (*.github.com), or *,"
            " and may end in :port (pypi.org:8443)"
        )
    return ""


def _host_paths(paths: object) -> bool:
    """Whether `paths` is a list of absolute paths of a worker's host, with no `..`."""
    return isinstance(paths, list) and all(isinstance(p, str) and _host_path(p) for p in paths)


def _host_path(path: str) -> bool:
    """Whether `path` is an absolute path of a worker's host, with no `..`."""
    return path.startswith("/") and ".." not in path.split("/")


def _host_template_problem(path: str) -> str:
    """Why `path` is not a path of a worker's host a confinement may name: absolute, with no `..`
    and no pattern, naming no field but exactly `{unit}`, `{key}` and `{kind}`; '' when it is one."""
    if not path.startswith("/"):
        return "it is not an absolute path of the worker's host"
    if not _host_path(path) or any(c in path for c in "*?["):
        return "a path of the worker's host is a whole path, with no pattern and no .."
    return field_problem(path)


def _confinement_problems(value: object) -> list[str]:
    """What is wrong with a `[tasks.<kind>.confinement]` table: its keys, `read` patterns as
    `changes` takes them and absolute paths of the worker's host, `write` directories inside the
    working directory, `network` names, `mount` paths of the working directory, none under another
    and naming no field, each with an absolute path of the worker's host, and `hide` paths of the
    worker's host (`hide_problems`). A path but a mount's key and a hidden path may name exactly
    `{unit}`, `{key}` and `{kind}`."""
    if not isinstance(value, dict):
        return [f"= {value!r} is not a table of {', '.join(CONFINEMENT_KEYS)}"]
    out = []
    if unknown := set(value) - set(CONFINEMENT_KEYS) - {"_comment"}:
        out.append(f"has unknown keys {', '.join(repr(k) for k in sorted(unknown))}; expected {', '.join(CONFINEMENT_KEYS)}")
    for key, example in (("read", '"tests/**"'), ("write", '"src"')):
        given = value.get(key, [])
        if not isinstance(given, list) or not all(isinstance(g, str) and g for g in given):
            out.append(f"{key} = {given!r} is not a list of paths, such as [{example}]")
            continue
        for path in given:
            if key == "read" and path.startswith("!/"):
                problem = "a path of the worker's host is left out by hide, not by ! in read"
            elif key == "read" and path.startswith("/"):
                problem = _host_template_problem(path)
            else:
                problem = _path_problem(path, pattern=key == "read")
            if problem:
                out.append(f"{key} holds {path!r}: {problem}")
    if bad := _bad_names(value.get("network", [])):
        out.append(f"network {bad}")
    if not isinstance(value.get("add_ons", False), bool):
        out.append(f"add_ons = {value['add_ons']!r} is not true or false")
    hide = value.get("hide", [])
    if not isinstance(hide, list) or not all(isinstance(h, str) and h for h in hide):
        out.append(f'hide = {hide!r} is not a list of paths of the worker\'s host, such as ["/srv/project/sessions"]')
        hide = []
    for h in hide:
        if problem := hidden_problem(h):
            out.append(f"hide holds {h!r}: {problem}")
    out += _mount_problems(value.get("mount", {}))
    read, mount = value.get("read", []), value.get("mount", {})
    if not out and isinstance(read, list) and isinstance(mount, dict):
        out += hide_problems(read, hide, list(mount.values()))
    return out


def _mount_problems(mount: object) -> list[str]:
    """What is wrong with a confinement's `mount`: each key a directory of the working directory
    (as `write` takes one), none the working directory itself nor under another key, and each
    value an absolute path of the worker's host."""
    example = '{ "vendor/lib" = "/opt/libs/lib" }'
    if not isinstance(mount, dict) or not all(isinstance(k, str) and isinstance(v, str) for k, v in mount.items()):
        return [f"mount = {mount!r} is not a table of paths of the working directory and paths of the worker's host, such as {example}"]
    out = []
    for at, source in mount.items():
        if problem := _path_problem(at, pattern=False) or ("it is the working directory" if not _segments(at) else ""):
            out.append(f"mount holds {at!r}: {problem}")
        elif "{" in at or "}" in at:
            out.append(f"mount holds {at!r}: a mount's path of the working directory names no field, so the check can compare it")
        elif other := next((o for o in mount if o != at and _segments(o) and _segments(o) == _segments(at)[: len(_segments(o))]), None):
            out.append(f"mount holds {at!r}: it is under {other!r}, which another mount shows")
        if problem := _host_template_problem(source):
            out.append(f"mount holds {at!r} = {source!r}: {problem}")
    return out


def _segments(path: str) -> list[str]:
    """A relative path's segments, without the empty ones and `.`."""
    return [s for s in re.split(r"[/\\]", path) if s not in ("", ".")]


def _path_problem(path: str, *, pattern: bool) -> str:
    """Why a `read` pattern (`pattern`) or a `write` directory is not one; '' when it is."""
    text = path.removeprefix("!") if pattern else path
    if problem := field_problem(text):
        return problem
    if text.startswith(("/", "\\")) or re.match(r"[A-Za-z]:", text) or ".." in re.split(r"[/\\]", text):
        return "it is not inside the working directory"
    if not pattern and (text.startswith("!") or any(c in text for c in "*?[")):
        return "a write entry is a directory, not a pattern"
    return ""


#: What a `context_warn_pct` that is not one says.
WARN_PCT_RANGE = "is not a whole percent from 1 to 99"

#: How the deadlines are fixed (`[run] deadline_from`), the run's and every time box's: on
#: each invocation, on the run's first invocation, or on the first invocation of its chain of runs.
DEADLINE_FROM = ("invocation", "run", "chain")

#: What a `deadline_s` or a `deadline_from` that is not one says.
DEADLINE_S_RANGE = "is not a finite number of seconds above 0"
DEADLINE_FROM_RANGE = 'is not "invocation", "run" or "chain"'


CORRECTIONS_RANGE = (
    f"is not a whole number from 0 to {MAX_CORRECTIONS_LIMIT} (contraagent docs contracts, Checked twice, by the same rules)"
)


def _is_corrections(value: object) -> bool:
    """A `max_corrections`: an int from 0 to `MAX_CORRECTIONS_LIMIT`."""
    return isinstance(value, int) and not isinstance(value, bool) and 0 <= value <= MAX_CORRECTIONS_LIMIT


CONTINUATIONS_RANGE = f"is not a whole number from 0 to {MAX_CONTINUATIONS_LIMIT} (contraagent docs routing, Budgets)"
GROWTH_RANGE = f"is not a number from 1 to {MAX_TURNS_GROWTH_LIMIT:g} (contraagent docs routing, Budgets)"


def _is_continuations(value: object) -> bool:
    """A `max_continuations`: an int from 0 to `MAX_CONTINUATIONS_LIMIT`."""
    return isinstance(value, int) and not isinstance(value, bool) and 0 <= value <= MAX_CONTINUATIONS_LIMIT


EMITTED_RANGE = "is not a whole number of 1 or more (contraagent docs routing, Budgets)"


def _is_emitted_cap(value: object) -> bool:
    """A `max_emitted`: an int of 1 or more."""
    return isinstance(value, int) and not isinstance(value, bool) and value >= 1


NOTICE_CAP_RANGE = "is not a whole number of 1 or more (contraagent docs tasks, Notices from flow code)"


def _is_whole_cap(value: object) -> bool:
    """A cap that counts: an int of 1 or more (`max_notices`, `max_notice_length`)."""
    return isinstance(value, int) and not isinstance(value, bool) and value >= 1


def _is_growth(value: object) -> bool:
    """A `max_turns_growth`: a number from 1 to `MAX_TURNS_GROWTH_LIMIT`."""
    return isinstance(value, (int, float)) and not isinstance(value, bool) and 1 <= value <= MAX_TURNS_GROWTH_LIMIT


def is_deadline_s(value: object) -> bool:
    """A run's `deadline_s`: a finite number of seconds above 0."""
    return isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value) and value > 0


#: What a number of seconds of the run table that is not one says.
SECONDS_RANGE = "is not a finite number of seconds, 0 or more"


def _is_seconds(value: object) -> bool:
    """A number of seconds of the run table: finite, 0 or more."""
    return isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value) and value >= 0


def _is_warn_pct(value: object) -> bool:
    """A `context_warn_pct`: an int from 1 to 99."""
    return isinstance(value, int) and not isinstance(value, bool) and 1 <= value <= 99


def _problem(errors: list[str] | None, message: str) -> None:
    if errors is None:
        raise ConfigError(message)
    errors.append(message)


def _section(data: dict[str, Any], name: str) -> dict[str, Any]:
    value = data.get(name)
    return value if isinstance(value, dict) else {}


def _as_bool(src, where: str, value) -> bool:
    if isinstance(value, bool):
        return value
    raise ConfigError(f"{src}: {where}.model_failover = {value!r} is not a boolean; write true or false")


@dataclass(frozen=True)
class PerTask:
    """A claim capacity sized by the host: how much of it one running task that claims the
    name needs. `memory_mb`: memory in MB; `cores`: CPU cores. Give one or both, each a
    positive integer; a mistake raises `ConfigError`.

    `memory_mb` is the most memory the task takes, its coding agent and every process
    it starts included. Each time the queue tries to start a task that claims the name,
    the task may start when the memory holds it and fewer tasks hold the name than the
    usable cores divided by `cores`. One may start anyway while no running task holds
    memory by a `PerTask` claim (the memory) and while no task holds the name (the cores),
    so a run always goes on. Each running task with a `PerTask` claim holds its
    `memory_mb` (of all its `PerTask` names, added up) until it ends, or what its
    processes take when that is more. The memory holds a new task when two conditions
    hold. First, the holds, the new task's `memory_mb` and the memory other work took
    fit in the baseline, the free memory read while no such task runs. Second, the free
    memory now holds the new task's `memory_mb` and what the running tasks hold but have
    not taken yet. Free memory is what the OS reports as available (on Linux
    `MemAvailable` of `/proc/meminfo`); where it reports none, memory does not limit the
    name. What a task's processes take is the memory that the processes of its coding
    agents' process groups do not share with other processes; a Python task runs inside
    this interpreter, and a process can leave its agent's group, so what they take counts
    as other work's while the task's `memory_mb` stays held. A `memory_mb` larger than a task takes holds back
    other tasks. A pattern with a `PerTask` counts the cores for each name it matches on
    its own; the memory is the host's, shared by every `PerTask` name.
    """

    memory_mb: int | None = None
    cores: int | None = None

    def __post_init__(self) -> None:
        problem = per_task_problem(self.memory_mb, self.cores)
        if problem:
            raise ConfigError(f"PerTask: {problem}")


def per_task_problem(memory_mb: object, cores: object) -> str | None:
    """What is wrong with a `PerTask`'s fields, or None."""
    if memory_mb is None and cores is None:
        return "give memory_mb, cores, or both"
    for name, value in (("memory_mb", memory_mb), ("cores", cores)):
        if value is not None and (isinstance(value, bool) or not isinstance(value, int) or value < 1):
            return f"{name} = {value!r} is not a positive integer"
    return None


@dataclass(frozen=True)
class PipelineConfig:
    raw: dict[str, Any] = field(default_factory=dict)
    path: Path | None = None

    @classmethod
    def load(cls, path: str | Path) -> PipelineConfig:
        """Parse `path`. A missing file reads as empty; an unparsable one raises."""
        p = Path(path)
        try:
            raw = tomllib.loads(p.read_text(encoding="utf-8"))
        except FileNotFoundError:
            return cls({}, p)
        except (OSError, tomllib.TOMLDecodeError) as exc:
            raise ConfigError(f"{p}: {exc}") from exc
        return cls(raw, p)

    @property
    def source(self) -> str:
        """The file it was read from, as messages name it (`<config>` when built in code)."""
        return str(self.path) if self.path else "<config>"

    def unknown_tables(self, errors: list[str] | None = None) -> None:
        """A top-level table this file does not define (`[defaults]`, `[tasks.*]`,
        `[credentials.*]`, `[pipeline.*]`), or a value under `pipeline` that is not a table,
        raises, or with `errors` is appended there."""
        unknown = set(self.raw) - set(TABLES)
        if unknown:
            found = _unknown_keys("the file", unknown, TABLES)
            _problem(errors, f"{self.source}: {found}; a pipeline's own table goes under [pipeline.<name>]")
        if "pipeline" not in self.raw:
            return
        tables = self.raw["pipeline"]
        if not isinstance(tables, dict):
            _problem(errors, f"{self.source}: pipeline = {tables!r} is not a table; write [pipeline.<name>]")
            return
        for name, value in tables.items():
            if not isinstance(value, dict):
                _problem(errors, f"{self.source}: pipeline.{name} = {value!r} is not a table; write [pipeline.{name}]")

    def defaults(self, errors: list[str] | None = None) -> dict[str, Any]:
        """`[defaults]`: the default of every key of a task table, checked as a task table is
        (`task_tables`), for each kind whose task table does not give the key. Its failover chain,
        `[[defaults.fallbacks]]`, is read by `fallbacks()`. A malformed or unknown key raises; with
        `errors`, it is appended there and the rest still read."""
        entry = {key: value for key, value in _section(self.raw, "defaults").items() if key != "fallbacks"}
        return self._task_table("defaults", entry, errors)

    def run_table(self, errors: list[str] | None = None) -> dict[str, Any]:
        """`[run]`, the run table: the settings of the whole run, each key of `RUN_KEYS`, a key
        the table does not give at its default (`RUN_DEFAULTS`). A program gives them in the
        same shape, `Pipeline(config={"run": {...}})`; `contraagent run --preflight`,
        `--deadline-s` and `--deadline-from` replace the file's.

        `max_concurrent` (4): tasks running at once, across kinds; a kind's own `max_concurrent`
        (`[tasks.<kind>]`, `[defaults]`) caps it further.
        `max_passes` (10): how many passes a `while` loop of flow code may make: a task call, or
        the creation of a child flow call, in a later pass raises `TooManyPasses`. An `async def`
        function's `@max_passes(n)` bounds its own `while` loops in place of it.
        `max_run_spend_usd` (none): the run spend cap, USD above 0: the most every launch of the
        run may cost together, across every invocation of the run and every run it resumes
        from, as the coding agents report it. Each launch round reserves what it may spend
        first, and waits while other launches hold what it needs; once the run spent its cap no
        launch begins, and the tasks not yet run are deferred (`run_spend`), to run on a resume
        with a larger cap or none. A resume counts what the earlier invocations spent
        (`spend.jsonl`), and a run resumed from another (`resume_from`) what that run spent,
        which it copies; the cap is this invocation's, and what was spent stays spent. A launch
        on a flat-rate login (a subscription) costs 0 and reserves 0. On a metered credential
        (a key, a gateway), a kind needs a `max_spend_usd` or a `max_budget_usd`, and runs only
        on routes that report what each call cost: not on a coding agent that reports no cost,
        nor on one that reports 0 for every call of the route's model (a credential's
        `billing`, else `Backend.metered`; `contraagent docs routing`, Budgets).
        `deadline_s` (none): the run's deadline, in seconds above 0 from the start that
        `deadline_from` names. Past it no task launches, and flow code that awaits one receives
        `TaskDeferred`; only the tasks of a shield box (`contraagent.time_box(seconds,
        shield=True)`), the flow's clean-up, still launch, until `grace_s` (900) seconds after
        the later of the deadline and the start of the invocation, so an invocation that begins
        past the deadline launches them for a whole `grace_s`. The deadline is the run's time
        box, the outermost box of every time box of flow code: flow code takes it with
        `contraagent.time_box()` at the top level, and reads it as an item of an `Arrivals`.
        `deadline_from` (`"invocation"`): how the deadlines are fixed, the run's and that of
        every time box of flow code. `"invocation"`: on each invocation, so a resume has the
        whole `deadline_s` again, counted from its start (`run.json` `started_at`), and each box
        counts again from when the resume enters it; `"run"`: on the run's first invocation, so
        the deadlines hold across its resumes: the run's counts from its first start (`run.json`
        `first_started_at`), and a box keeps the deadline it got as the first invocation entered
        it (`deadlines.jsonl`); `"chain"`: on the first invocation of its chain of runs, which a
        run that resumes from another (`resume_from`) takes from that run, so the deadlines hold
        across every run of the chain (`run.json` `chain_started_at`).
        `slack_s` (a quarter of `deadline_s`): from `deadline_s - slack_s` on the tasks are
        ordered for the deadline: the shortest remaining work first.
        `overdue_s` (600): how long a task that can start may wait before it comes first.
        `retry_wait_s` (60): the wait before the one retry of a task that ended `api_error`,
        `no_output` or `launch_failed`. `throttle_s` (300): how long two `rate_limited` ends in
        a row halve the tasks running at once.
        `claim_capacity` (none), the table `[run.claim_capacity]`: how many running tasks may
        claim each name at once, by the name or an `fnmatch` pattern (`"heavy*" = 2`: each name
        it matches, two tasks at a time), each a non-negative integer or a table of what one
        task needs of the host (`index = { memory_mb = 1500, cores = 1 }`, a `PerTask`); a name
        no entry gives is claimed by one at a time. A name's own entry outranks a pattern, and
        the longest matching pattern outranks the others; a pattern gives each name its own
        capacity, so a limit that many tasks share needs one name they all claim. A capacity of
        0 starts no task that claims the name.
        `service_cooloff_s` (none): the seconds after a failed start of a service before the
        first task that claims its name tries the start again; none, never in the run.
        `preflight` (`"off"`): before the first task, probe every route once (a launch each, so
        it spends a little), drop the ones that cannot answer, and for a kind left with no
        route `"substitute"` (run it on the first route that answered, of its own credential),
        `"stop"` (raise `PreflightStopped`; nothing launches), or `"off"` (no probe). `run.json`
        records what it did (`preflight`, a `PreflightRecord`).
        `keep_transcripts` (true): write each launch's stream file (`streams/<key>.stream.jsonl`).
        Each other number of seconds is 0 or more.

        A malformed or unknown key raises; with `errors`, it is appended there and the rest
        still read, at its default."""
        entry = _section(self.raw, "run")
        where = f"{self.source}: [run]"
        if "run" in self.raw and not isinstance(self.raw["run"], dict):
            _problem(errors, f"{self.source}: run = {self.raw['run']!r} is not a table; write [run]")
        if unknown := set(entry) - set(RUN_KEYS) - {"_comment"}:
            _problem(errors, f"{self.source}: {_unknown_keys('[run]', unknown, RUN_KEYS, tuple(TASK_KEYS), RENAMED_KEYS['run'])}")
        out = dict(RUN_DEFAULTS)
        for key in ("max_concurrent", "max_passes"):
            value = entry.get(key)
            if value is None:
                continue
            if isinstance(value, bool) or not isinstance(value, int) or value < 1:
                _problem(errors, f"{where}.{key} = {value!r} is not a positive integer")
            else:
                out[key] = value
        checks = (
            ("max_run_spend_usd", is_spend_cap, SPEND_RANGE),
            ("deadline_s", is_deadline_s, DEADLINE_S_RANGE),
            ("deadline_from", lambda v: v in DEADLINE_FROM, DEADLINE_FROM_RANGE),
            *((key, _is_seconds, SECONDS_RANGE) for key in _RUN_SECONDS),
            ("keep_transcripts", lambda v: isinstance(v, bool), "is not a boolean; write true or false"),
        )
        for key, holds, says in checks:
            value = entry.get(key)
            if value is None:
                continue
            if holds(value):
                out[key] = value
            else:
                _problem(errors, f"{where}.{key} = {value!r} {says}")
        if entry.get("preflight") is not None:
            from contraagent._internal.routing.preflight import check_policy

            try:
                out["preflight"] = check_policy(entry["preflight"], f"{where}.preflight")
            except ValueError as exc:
                _problem(errors, str(exc))
        out["claim_capacity"] = self._claim_capacity(entry.get("claim_capacity", {}), errors)
        return out

    def _claim_capacity(self, entry: object, errors: list[str] | None) -> dict[str, int | PerTask]:
        """`[run.claim_capacity]`, each entry a non-negative integer or a `PerTask` (`run_table`)."""
        if not isinstance(entry, dict):
            _problem(errors, f"{self.source}: [run].claim_capacity must be a table of name = capacity")
            return {}
        where = f"{self.source}: [run.claim_capacity]"
        out: dict[str, int | PerTask] = {}
        for name, value in entry.items():
            if isinstance(value, dict):
                if unknown := set(value) - {"memory_mb", "cores"}:
                    _problem(errors, f"{where} {_unknown_keys(repr(name), unknown, ('memory_mb', 'cores'))}")
                elif problem := per_task_problem(value.get("memory_mb"), value.get("cores")):
                    _problem(errors, f"{where} {name!r}: {problem}")
                else:
                    out[name] = PerTask(memory_mb=value.get("memory_mb"), cores=value.get("cores"))
            elif isinstance(value, bool) or not isinstance(value, int) or value < 0:
                _problem(errors, f"{where} {name!r} = {value!r} is not a non-negative integer or a table of memory_mb and cores")
            else:
                out[name] = value
        return out

    def task_tables(self, errors: list[str] | None = None) -> dict[str, dict[str, Any]]:
        """`[tasks.<kind>]`, the task tables: routing keys, budgets and the kind's own `fallbacks`.

        A malformed table raises `ConfigError`; with `errors`, every problem is
        appended there instead and what is well-formed still read, so one pass
        reports them all.
        """
        out: dict[str, dict[str, Any]] = {}
        for kind, entry in _section(self.raw, "tasks").items():
            table = self._task_table(f"tasks.{kind}", entry, errors)
            if table:
                out[kind] = table
        return out

    def _task_table(self, path: str, entry: object, errors: list[str] | None) -> dict[str, Any]:
        """The checked keys of the task table at `path` (`tasks.<kind>`, or `defaults`)."""
        routing = ("agent", "model", "effort", "credential", "worker")
        allowed = set(TASK_KEYS) | {"_comment"}
        named = ", ".join(sorted(allowed - {"_comment"}))
        if not isinstance(entry, dict):
            _problem(errors, f"{self.source}: [{path}] must be a table with any of {named}")
            return {}
        unknown = set(entry) - allowed
        if unknown:
            renamed = RENAMED_KEYS[path.split(".", 1)[0]]
            _problem(errors, f"{self.source}: {_unknown_keys(f'[{path}]', unknown, allowed - {'_comment'}, RUN_KEYS, renamed)}")
        table = {k: entry[k] for k in routing if entry.get(k) not in (None, "")}
        if entry.get("model_failover") is not None:
            table["model_failover"] = _as_bool(self.source, f"[{path}]", entry["model_failover"])
        for key in NOTICE_KEYS:
            val = entry.get(key)
            if val is None:
                continue
            if _is_whole_cap(val):
                table[key] = val
            else:
                _problem(errors, f"{self.source}: [{path}].{key} = {val!r} {NOTICE_CAP_RANGE}")
        for key, want in TASK_TABLE_KEYS.items():
            val = entry.get(key)
            if val is None:
                continue
            wants = want if isinstance(want, tuple) else (want,)
            if isinstance(val, bool) or not isinstance(val, wants):
                _problem(
                    errors,
                    f"{self.source}: [{path}].{key} = {val!r} is not a number (wanted {' or '.join(w.__name__ for w in wants)})",
                )
                continue
            table[key] = val
        if "timeout_s" in table and not is_timeout(table["timeout_s"]):
            _problem(errors, f"{self.source}: [{path}].timeout_s = {table.pop('timeout_s')!r} {TIMEOUT_RANGE}")
        if "context_warn_pct" in table and not _is_warn_pct(table["context_warn_pct"]):
            _problem(errors, f"{self.source}: [{path}].context_warn_pct = {table.pop('context_warn_pct')!r} {WARN_PCT_RANGE}")
        if "max_spend_usd" in table and not is_spend_cap(table["max_spend_usd"]):
            _problem(errors, f"{self.source}: [{path}].max_spend_usd = {table.pop('max_spend_usd')!r} {SPEND_RANGE}")
        if "max_emitted" in table and not _is_emitted_cap(table["max_emitted"]):
            _problem(errors, f"{self.source}: [{path}].max_emitted = {table.pop('max_emitted')!r} {EMITTED_RANGE}")
        if "max_corrections" in table and not _is_corrections(table["max_corrections"]):
            _problem(errors, f"{self.source}: [{path}].max_corrections = {table.pop('max_corrections')!r} {CORRECTIONS_RANGE}")
        if "max_continuations" in table and not _is_continuations(table["max_continuations"]):
            _problem(errors, f"{self.source}: [{path}].max_continuations = {table.pop('max_continuations')!r} {CONTINUATIONS_RANGE}")
        if "max_turns_growth" in table and not _is_growth(table["max_turns_growth"]):
            _problem(errors, f"{self.source}: [{path}].max_turns_growth = {table.pop('max_turns_growth')!r} {GROWTH_RANGE}")
        denied = entry.get("disallowed_tools")
        if denied is not None:
            ok = isinstance(denied, list)
            bad = [d for d in denied if not isinstance(d, str) or not TOOL_RULE.fullmatch(d.strip())] if ok else [denied]
            if bad:
                _problem(
                    errors,
                    f"{self.source}: [{path}].disallowed_tools must be a list of tools or tool patterns "
                    f'("WebFetch", "Bash(git push:*)"), not {", ".join(repr(b) for b in bad)}',
                )
            else:
                table["disallowed_tools"] = [d.strip() for d in denied]
        failover = entry.get("safety_stop_failover")
        if failover is not None:
            bad = [p for p in failover if p not in SAFETY_STOP_FAILOVER] if isinstance(failover, list) else [failover]
            if bad:
                _problem(
                    errors,
                    f"{self.source}: [{path}].safety_stop_failover must be a list of "
                    f"{' and '.join(repr(p) for p in SAFETY_STOP_FAILOVER)}, not {', '.join(repr(b) for b in bad)}",
                )
            else:
                table["safety_stop_failover"] = list(dict.fromkeys(failover))
        confinement = entry.get("confinement")
        if confinement is not None:
            found = _confinement_problems(confinement)
            for problem in found:
                _problem(errors, f"{self.source}: [{path}.confinement] {problem}")
            if not found:
                table["confinement"] = {
                    key: dict(confinement[key]) if key == "mount" else confinement[key] if key == "add_ons" else list(confinement[key])
                    for key in CONFINEMENT_KEYS
                    if key in confinement
                }
        fb = entry.get("fallbacks")
        if fb is not None:
            if not isinstance(fb, list):
                _problem(errors, f"{self.source}: [{path}].fallbacks must be an array of tables, written [[{path}.fallbacks]]")
            else:
                table["fallbacks"] = fb
        return table

    def fallbacks(self) -> list[dict[str, Any]]:
        """`[[defaults.fallbacks]]`, in file order (raw tables; `router.parse_chain` validates)."""
        entries = _section(self.raw, "defaults").get("fallbacks")
        if entries is None:
            return []
        if not isinstance(entries, list):
            raise ConfigError(f"{self.source}: [defaults].fallbacks must be an array of tables, written [[defaults.fallbacks]]")
        return [e for e in entries if isinstance(e, dict)]

    def credentials(self) -> dict[str, Any]:
        """`[credentials.<name>]`, parsed, plus the built-in `ambient` (whatever each
        coding agent loads by default)."""
        tables = _section(self.raw, "credentials")
        for name, entry in tables.items():
            if name == "ambient":
                raise ConfigError(f"{self.source}: [credentials.ambient] is built in; pick another name")
            if not isinstance(entry, dict):
                raise ConfigError(f"{self.source}: [credentials.{name}] must be a table with a type")
        try:
            return {"ambient": AMBIENT, **parse_credentials(tables)}
        except CredentialError as exc:
            raise ConfigError(f"{self.source}: {exc}") from None

    def workers(self) -> dict[str, WorkerSpec]:
        """`[workers.<name>]`, each a worker the kinds that name it run on (`[tasks.<kind>].worker`)."""
        out: dict[str, WorkerSpec] = {}
        for name, entry in _section(self.raw, "workers").items():
            where = f"{self.source}: [workers.{name}]"
            if not isinstance(entry, dict):
                raise ConfigError(f"{where} must be a table with a command")
            unknown = set(entry) - set(WORKER_KEYS) - {"_comment"}
            if unknown:
                raise ConfigError(f"{where}: {_unknown_keys(f'[workers.{name}]', unknown, WORKER_KEYS, renamed=RENAMED_KEYS['workers'])}")
            command = entry.get("command")
            if not isinstance(command, list) or not command or not all(isinstance(c, str) and c for c in command):
                example = '["ssh", "host", "contraagent", "worker"]'
                raise ConfigError(f"{where}.command must be a list of the command's words, such as {example}")
            exclude = entry.get("exclude", [])
            if not isinstance(exclude, list) or not all(isinstance(e, str) and e for e in exclude):
                raise ConfigError(f'{where}.exclude must be a list of patterns, such as [".git", "node_modules"]')
            read = entry.get("read", [])
            if not _host_paths(read):
                raise ConfigError(f'{where}.read must be a list of absolute paths of the worker\'s host, such as ["/opt/toolchains"]')
            offer = entry.get("offer", [])
            if not _host_paths(offer):
                raise ConfigError(f'{where}.offer must be a list of absolute paths of the worker\'s host, such as ["/srv/datasets"]')
            network = entry.get("network", [])
            if bad := _bad_names(network):
                raise ConfigError(f"{where}.network {bad}")
            times: dict[str, float] = {}
            for key in WORKER_KEYS[5:]:
                value = entry.get(key)
                if value is None:
                    continue
                if isinstance(value, bool) or not isinstance(value, (int, float)) or value < 0:
                    raise ConfigError(f"{where}.{key} = {value!r} is not a number of seconds, 0 or more")
                if key == "kill_grace_s" and value < MIN_KILL_GRACE_S:
                    raise ConfigError(
                        f"{where}.kill_grace_s = {value!r} is shorter than a worker takes to stop a launch: it waits"
                        f" {WORKER_KILL_AFTER_S:g} seconds before it kills a launch's processes, and looks at its clock every"
                        f" {WORKER_TICK_S:g} seconds, so kill_grace_s is at least {MIN_KILL_GRACE_S:g}"
                    )
                times[key] = float(value)
            out[name] = WorkerSpec(
                name, tuple(command), tuple(exclude), read=tuple(read), offer=tuple(offer), network=tuple(network), **times
            )
        return out

    def table(self, name: str) -> dict[str, Any]:
        """`[pipeline.<name>]`: a pipeline table, the pipeline's own settings in this file,
        as parsed; contraagent never checks its keys. Empty when the file has none; a
        `pipeline.<name>` that is not a table raises `ConfigError`."""
        value = _section(self.raw, "pipeline").get(name, {})
        if not isinstance(value, dict):
            raise ConfigError(f"{self.source}: pipeline.{name} = {value!r} is not a table; write [pipeline.{name}]")
        return value
