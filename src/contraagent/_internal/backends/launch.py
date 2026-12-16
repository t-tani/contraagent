"""Shared vocabulary for headless coding-agent launches.

Stop, Limits, Spend, Launch, Usage, QuotaRefusal, and LaunchResult are backend-neutral; a launch's
quota readings are `QuotaReading`s and its totals a `TokenUsage` (`dispatch.records`).
Per-CLI argv, env and wire readers live in `backends/<agent>/`; the Backend ABC
and its run template in `backends/base.py`; what every wire reader shares in
`backends/wire.py`; the subprocess loop in `backends/process.py`; the provider
identity in `backends/credentials.py`.
They hold the per-call usage accounting, the stop taxonomy, and the
telemetry record.
"""

from __future__ import annotations

import contextlib
import contextvars
import enum
import hashlib
import json
import math
import sys
from collections.abc import Generator
from dataclasses import dataclass, field, replace
from pathlib import Path
from typing import Any, Literal

from contraagent._internal.backends.credentials import AMBIENT, Credential
from contraagent._internal.dispatch.records import OtherModel, QuotaReading, SafetyStop, TokenUsage
from contraagent._internal.runs.files import append_lines

# A prompt past this size goes over stdin, not argv (`via_stdin`). The size is the one the
# operating system limits: on Linux and macOS the UTF-8 bytes of one argument (Linux takes
# at most 131072 bytes for one, `MAX_ARG_STRLEN`, and all arguments and the environment
# together share `ARG_MAX`); on Windows the UTF-16 code units of the command line, which
# holds at most 32767 of them with the other arguments.
STDIN_THRESHOLD = 16_000 if sys.platform == "win32" else 60_000


class Stop(str, enum.Enum):
    """Why one launch ended: exactly one per launch. A task's result (`TaskResult.stop`)
    holds one of these too, or one of a task's own: `partial` (ok: a Python task's
    placeholder output, or what an agent task wrote before its launch was stopped,
    `agent_task(partial_on=)`), `skipped` (a resume skipped it), `deferred` (not launched),
    `cancelled` (called with `.options(cancellable=True)` and waited for by no flow call
    any longer: not launched, or its launch stopped) or `duplicate_key` (not queued: a task
    with the same key was in flight).

    `completed`: ran to the end (`ok` still decides success). `timeout`: past `Limits.timeout_s`,
    killed. `max_turns`: the coding agent stopped on its turn cap. `budget`: it stopped on
    its cost cap (`max_budget_usd`). `context_budget`: one API call's input passed
    `Limits.context_budget`. `stalled`: no transcript line for `Limits.stall_s`.
    `auth_failed`: a 401 or 403; a retry cannot fix the credential. `api_error`: the agent
    reported an API error (not a 429, a 401 or a refusal). `rate_limited`: a 429 or a
    usage-limit message. `refused`: a safety refusal. `aborted`: stopped in the middle of a
    tool call. `denied`: more permission denials than `Limits.max_denials`, or a tool call
    that needed an approval nobody could give (agy ends its launch there). `error`: a
    nonzero exit with no result (a Python task: it raised). `no_output`: the process ended
    with no result line. `launch_failed`: the program is missing, the launch could not
    be set up, or the operating system refused to start it (`LaunchResult.retryable`
    False: the same command is refused every time). `invalid_output`: the output was
    still off-contract after every round.
    `invalid_input`: an input the task reads is off-contract; nothing was launched.
    `credential_mismatch`: the agent reported another credential than the one chosen.
    """

    COMPLETED = "completed"  # Ran to the end (`ok` still decides success)
    TIMEOUT = "timeout"  # Past `Limits.timeout_s`; the wrapper killed it
    MAX_TURNS = "max_turns"  # CLI stopped on `--max-turns`
    BUDGET = "budget"  # CLI stopped on `--max-budget-usd`
    CONTEXT = "context_budget"  # One call's input passed `Limits.context_budget`
    STALLED = "stalled"  # No stream output for `Limits.stall_s`
    AUTH_FAILED = "auth_failed"  # 401/403 — retrying cannot fix the credential
    API_ERROR = "api_error"  # `is_error` result (minus 429/401/refusal)
    RATE_LIMITED = "rate_limited"  # 429 or usage-limit copy
    REFUSED = "refused"  # Safety refusal
    ABORTED = "aborted"  # Mid-tool abort (`terminal_reason` aborted_*)
    DENIED = "denied"  # Permission denials past `Limits.max_denials`, or an approval nobody could give
    ERROR = "error"  # Nonzero exit with no result text (generic failure)
    NO_OUTPUT = "no_output"  # Process ended with no result line
    LAUNCH_FAILED = "launch_failed"  # Missing binary or broken launch setup
    INVALID_OUTPUT = "invalid_output"  # Output file still off-contract after every resume
    INVALID_INPUT = "invalid_input"  # An input the task reads is off-contract; nothing was launched
    CREDENTIAL_MISMATCH = "credential_mismatch"  # The agent reports a different credential than the one chosen


#: What a `timeout_s` that is not one says.
TIMEOUT_RANGE = "is not a number of seconds above 0: every launch has a deadline"


def is_timeout(value: object) -> bool:
    """A `Limits.timeout_s`: a finite number of seconds above 0."""
    return isinstance(value, (int, float)) and not isinstance(value, bool) and 0 < value < math.inf


@dataclass(frozen=True)
class Limits:
    """The budget of one launch: the turn, time, cost and stall caps that stop it.

    `max_turns` caps the launch's turns, a turn being one response of its model
    (`backends.wire`). `timeout_s` / `max_turns` / `max_budget_usd` go to the CLI. `timeout_s` is a
    finite number of seconds above 0: every launch has a deadline.
    `context_budget` (per-call input ceiling: resident + accumulated reads)
    and `stall_s` are enforced by the wrapper watching the stream.
    `context_warn_pct` stops nothing: a launch whose peak context
    (`LaunchResult.peak_context`) passes that % of `context_budget` is
    recorded as warned (`JournalRow.context_warned`); it needs a `context_budget`.
    `disallowed_tools` becomes `--disallowedTools` (patterns like
    `Bash(git push:*)` allowed). Past `max_denials` permission denials the
    wrapper stops: a denied model burns calls working around with
    mkdir/cat/python3 (13 observed).
    """

    timeout_s: float = 600.0
    max_turns: int | None = None
    max_budget_usd: float | None = None
    context_budget: int | None = None
    context_warn_pct: int | None = None
    stall_s: float | None = None
    disallowed_tools: tuple[str, ...] = ()
    # Stop after this many stream `permission_denied` events. None never stops.
    max_denials: int | None = None

    def __post_init__(self) -> None:
        if not is_timeout(self.timeout_s):
            raise ValueError(f"timeout_s = {self.timeout_s!r} {TIMEOUT_RANGE}")
        if self.context_warn_pct is not None:
            if (
                isinstance(self.context_warn_pct, bool)
                or not isinstance(self.context_warn_pct, int)
                or not 1 <= self.context_warn_pct <= 99
            ):
                raise ValueError(f"context_warn_pct = {self.context_warn_pct!r} is not a whole percent from 1 to 99")
            if not self.context_budget:
                raise ValueError("context_warn_pct needs a context_budget: it is a percent of it")

    def reached(self, result: LaunchResult) -> str:
        """What a launch that stopped on one of these caps spent of it, with the cap, for its
        reason (`81 turns, max_turns 80`); '' for another stop. Over folded rounds, each of
        which had the whole budget, it says how many."""
        stop, n = result.stop, result.rounds or 1
        rounds = f" in {n} rounds" if n > 1 else ""
        if stop is Stop.MAX_TURNS and self.max_turns is not None:
            spent = f"{result.num_turns} turns{rounds}, " if result.num_turns is not None else ""
            return f"{spent}max_turns {self.max_turns}"
        if stop is Stop.TIMEOUT:
            return f"{result.wall_s:.0f}s{rounds}, timeout_s {self.timeout_s:g}"
        if stop is Stop.STALLED and self.stall_s is not None:
            return f"no transcript line for stall_s {self.stall_s:g}"
        if stop is Stop.BUDGET and self.max_budget_usd is not None:
            spent = f"{result.cost_usd:.4g} USD{rounds}, " if result.cost_usd is not None else ""
            return f"{spent}max_budget_usd {self.max_budget_usd:g}"
        if stop is Stop.CONTEXT and self.context_budget is not None:
            peak = result.peak_context
            return (f"peak context {peak}, " if peak is not None else "") + f"context_budget {self.context_budget}"
        if stop is Stop.DENIED and self.max_denials is not None:
            return f"{len(result.permission_denials)} permission denials, max_denials {self.max_denials}"
        return ""

    def context_warned(self, peak_context: int | None) -> bool:
        """Whether a launch with this `peak_context` passed `context_warn_pct`% of
        `context_budget`; False without them or without a peak context."""
        if peak_context is None or not self.context_budget or not self.context_warn_pct:
            return False
        return peak_context * 100 > self.context_warn_pct * self.context_budget


#: What a spend cap that is not one says.
SPEND_RANGE = "is not a number of USD above 0 (contraagent docs routing, Budgets)"


def is_spend_cap(value: object) -> bool:
    """A `max_spend_usd`: a finite number above 0."""
    return isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value) and value > 0


@dataclass
class Spend:
    """The spend cap of one task (`max_spend_usd`, None for none): the most its launches may
    spend together, every round of every hop of every attempt, and what they spent so far.

    Every launch of the task asks it first (`admits`), runs under the cost cap it gives
    (`limits`: the launch's own `max_budget_usd`, lowered to what the task may still
    spend), and is charged what it cost (`charge`). A coding agent reads its cost after each
    API call and stops past its cap, so the task may go past its cap by what one call costs,
    but no further: a launch is admitted only while the task spent less than its cap. With
    no cap every launch is admitted under its own cost cap. One task's launches run one after
    another, so a `Spend` is used by one thread at a time. A launch that reports no cost is
    charged nothing: a kind with a spend cap runs only on coding agents that report one
    (`Backend.reports_cost`). `lean/Contraagent/Backends/Launch.lean` describes it, and
    `lean/Contraagent/Backends/Launch/Spend.lean` proves that the cap holds.
    """

    cap: float | None = None
    spent: float = 0.0

    def remaining(self) -> float | None:
        """What the task may still spend; None with no cap."""
        return None if self.cap is None else self.cap - self.spent

    def admits(self) -> bool:
        """Whether the task may launch again: with no cap always, else while its launches
        spent less than the cap."""
        left = self.remaining()
        return left is None or left > 0

    def limits(self, own: Limits) -> Limits:
        """The budget of the next launch: `own`, its cost cap lowered to what the task may still
        spend."""
        left = self.remaining()
        if left is None:
            return own
        cap = left if own.max_budget_usd is None else min(own.max_budget_usd, left)
        return replace(own, max_budget_usd=cap)

    def charge(self, cost: float | None) -> None:
        """Add what a launch cost; a launch that reports no cost adds nothing."""
        self.spent += cost or 0.0

    def reached(self) -> str:
        """What the task spent of its cap, with the cap, for the reason of a launch or an attempt
        it ended (`2.04 USD of the task, max_spend_usd 2`); '' while the task may launch."""
        if self.cap is None or self.admits():
            return ""
        return f"{self.spent:.4g} USD of the task, max_spend_usd {self.cap:g}"


_spend: contextvars.ContextVar[Spend | None] = contextvars.ContextVar("contraagent_task_spend", default=None)


@contextlib.contextmanager
def spending(spend: Spend) -> Generator[None]:
    """The attempts made in the block are of one task whose spend is `spend`
    (`RetryingRunner`, which gives every attempt of a task the same one)."""
    token = _spend.set(spend)
    try:
        yield
    finally:
        _spend.reset(token)


def spend_in_force() -> Spend | None:
    """The spend of the task whose attempt this thread makes (`spending`), or None."""
    return _spend.get()


@dataclass(frozen=True)
class Confinement:
    """What a kind's coding agent may read, write and connect to (`agent_task(confinement=)`,
    `[tasks.<kind>.confinement]`); nothing else exists for it. A worker confines each launch of
    the kind, and every process the launch starts, to it (contraagent docs workers).

    `read`: the files of the working directory shown read-only, patterns as `changes` reads them
    (`"tests/**"`, `"!secrets/**"`, `{unit}`, `{key}` and `{kind}` filled in). `write`: the
    directories of the working directory shown writable, relative, with no `..`. `network`: the
    names a launch may connect to, over HTTPS at port 443 and plain HTTP at port 80: a full DNS
    name, `*.` and a name (every name under it), or `*` (any name), each with `:port` to allow
    that port instead (`pypi.org:8443`); the names the route's coding agent uses are added. With
    none of them, a launch sees no file of the working directory, writes only its output and
    connects only to its route's names."""

    read: tuple[str, ...] = ()
    write: tuple[str, ...] = ()
    network: tuple[str, ...] = ()


@dataclass(frozen=True)
class Needs:
    """What a coding agent needs to run confined (`Backend.confined`): the paths of its install
    on the worker's host, shown read-only; the variables it adds; the names its route uses
    (the model's API, the login's); and, for a launch on a login of the worker's
    (`subscription`, `ambient`), the path of that login's file on the worker's host (`login`, ''
    for none). The launch gets a copy of the file under the same name in its state directory,
    and the worker writes a refreshed copy back as `Backend.read_login` lets it."""

    install: tuple[str, ...] = ()
    env: tuple[tuple[str, str], ...] = ()
    names: tuple[str, ...] = ()
    login: str = ""


@dataclass(frozen=True)
class Login:
    """What a login file of a coding agent names (`Backend.read_login`): the account it signs in
    as (None when the file names none) and when it was last refreshed or expires, as a number
    that a refresh makes larger (milliseconds since the epoch)."""

    account: str | None
    fresh: int


@dataclass(frozen=True)
class Launch:
    """One backend invocation's launch options. Immutable.

    `role` is the role the coding agent runs as (`agents/<role>.md` in a
    plugin): Claude Code gets it as `--agent <role>`, omp as an attached file.
    `tools` None keeps the CLI default; a tuple narrows via `--tools`
    (empty tuple = no tools). `settings` is a file path or JSON string;
    `setting_sources` None means the backend's own default (Claude Code: `""`,
    no settings files: a role comes from the plugin, not `.claude/agents/`). `stream_path` keeps raw stream-json lines for
    later inspection. `permission_prompts="none"` (default, CLI >= 2.1.259)
    tells the model not to retry denied calls under headless `-p`.
    `prompt_via_stdin` None sends over stdin past `STDIN_THRESHOLD`, counted as the
    operating system counts a command line (`via_stdin`). `session_id`
    pins the UUID so records and sessions can be joined. `fallback_model`
    covers overload.

    `resume` continues an earlier session instead of starting one: a
    session id for claude (`--resume`), and for omp the id when known,
    else the lone session under `session_dir` (`--continue`). omp prints
    no session id in text mode, so a launch that may need resuming gets
    its own `session_dir` and the directory is the handle.

    `out_dir` is the run's `out/`, where the agent writes its output files: a coding agent
    that writes only under its working directory by default is allowed to write there too when
    it is outside `cwd` (`writable_out`): Codex's sandbox takes it as a writable root,
    Claude Code and agy as `--add-dir`, opencode as an allowed `external_directory`. None: no
    such directory.

    `changes` are the task's `changes` patterns, relative to `cwd`: the files the task may
    change beside its output. A backend that runs the agent in a copy of `cwd` (a worker's)
    brings back the changes under them (`Backend.settle`); the others leave them to the
    run's own record of changes.

    `input_roots` are the directories of the run's input roots (`Pipeline(input_roots=)`),
    where the agent reads the input files its call file names by their absolute paths: a
    coding agent that reads only under its working directory by default is allowed to read
    each one outside `cwd` too (`readable_roots`): Claude Code and agy take it as `--add-dir`,
    opencode as an allowed `external_directory`. Codex's sandbox reads every directory.

    `confinement` is its kind's, as declared: a launch with one runs only on a worker that
    confines it. None: the launch is not confined.
    """

    prompt: str
    label: str = ""
    role: str | None = None
    model: str = ""
    effort: str | None = None
    system_prompt: str | None = None
    append_system_prompt: str | None = None
    tools: tuple[str, ...] | None = None
    allowed_tools: tuple[str, ...] = ()
    json_schema: dict[str, Any] | None = None
    settings: str | None = None
    setting_sources: str | None = None
    mcp_config: str | None = None
    strict_mcp: bool = True
    persist_session: bool = False
    exclude_dynamic_sections: bool = False
    limits: Limits = field(default_factory=Limits)
    credential: Credential = AMBIENT
    cwd: Path = field(default_factory=Path.cwd)
    env: dict[str, str] = field(default_factory=dict)
    stream_path: Path | None = None
    permission_prompts: str | None = "none"
    permission_mode: str | None = None
    prompt_via_stdin: bool | None = None
    plugin_dirs: tuple[str, ...] = ()
    preamble: str | None = None
    context_files: tuple[str, ...] = ()
    session_id: str | None = None
    fallback_model: str | None = None
    resume: str | None = None
    session_dir: Path | None = None
    out_dir: Path | None = None
    input_roots: tuple[Path, ...] = ()
    changes: tuple[str, ...] = ()
    confinement: Confinement | None = None


def writable_out(launch: Launch) -> Path | None:
    """The launch's `out_dir`, every symbolic link followed, when it is a directory outside
    its `cwd`: the one directory beside `cwd` its agent must be allowed to write in. None when
    there is none, or it is inside `cwd`."""
    if launch.out_dir is None:
        return None
    out = Path(launch.out_dir).resolve()
    if not out.is_dir() or out.is_relative_to(Path(launch.cwd).resolve()):
        return None
    return out


def readable_roots(launch: Launch) -> list[Path]:
    """The launch's `input_roots`, every symbolic link followed, that are directories outside
    its `cwd` and its `writable_out`: the directories beside them its agent must be allowed to
    read in."""
    cwd = Path(launch.cwd).resolve()
    out = writable_out(launch)
    found: list[Path] = []
    for root in launch.input_roots:
        d = Path(root).resolve()
        if d.is_dir() and not d.is_relative_to(cwd) and not (out is not None and d.is_relative_to(out)) and d not in found:
            found.append(d)
    return found


@dataclass
class CallUsage:
    """One API call's token counts. Same `message.id` stream lines count once."""

    model: str
    input: int
    cache_read: int
    cache_creation: int
    output: int

    @property
    def context(self) -> int:
        """Whole input sent to the model on this call (resident + reads)."""
        return self.input + self.cache_read + self.cache_creation


@dataclass
class Usage:
    """A launch's API calls as its coding agent reported them (`CallUsage`, one per call),
    and the output total of its result; `totals()` sums them as a `TokenUsage`.

    `resident` is the first call's input (what was loaded before the task
    started); `peak_context` the largest input of one call (context at its most grown).
    A call's input is `CallUsage.context`: fresh input, cache read and cache write.

    The stream's `assistant` `output_tokens` are running fragments (live
    reading: 7 streamed vs 271 in result for one launch). Output totals
    come from the result's `usage`; per-call inputs come from the stream.
    """

    calls: list[CallUsage] = field(default_factory=list)
    output_total: int = 0

    @property
    def resident(self) -> int:
        return self.calls[0].context if self.calls else 0

    @property
    def peak_context(self) -> int:
        return max((c.context for c in self.calls), default=0)

    @property
    def context_total(self) -> int:
        """All calls' inputs summed (rereads included)."""
        return sum(c.context for c in self.calls)

    def totals(self, context_window: int | None = None) -> TokenUsage | None:
        """The calls summed: the output the larger of the calls' and the result's total;
        `resident` and `peak_context` None without a call; `context_window` the one the
        coding agent reported (`LaunchResult.context_window`). None when the launch
        reported no API call and no output."""
        if not (self.calls or self.output_total):
            return None
        return TokenUsage(
            input=sum(c.input for c in self.calls),
            output=max(sum(c.output for c in self.calls), self.output_total),
            cache_read=sum(c.cache_read for c in self.calls),
            cache_creation=sum(c.cache_creation for c in self.calls),
            calls=len(self.calls),
            resident=self.resident if self.calls else None,
            peak_context=self.peak_context if self.calls else None,
            context_window=context_window,
        )

    def as_dict(self) -> dict[str, Any]:
        """The usage as `launches.jsonl` records it: the totals, with the result's own
        output total (`output_total`) and every call's input summed (`context_total`)."""
        t = self.totals() or TokenUsage()
        return {
            "n_calls": t.calls,
            "resident": t.resident or 0,
            "peak_context": t.peak_context or 0,
            "context_total": self.context_total,
            "input": t.input,
            "cache_read": t.cache_read,
            "cache_creation": t.cache_creation,
            "output_total": self.output_total,
        }


#: The sources of an account digest: an Anthropic account's UUID (a Claude Code login,
#: omp's usage report), or the secret a credential authenticates with (a token, a key).
ACCOUNT_UUID = "anthropic-account"
ACCOUNT_SECRET = "secret"


def account_digest(kind: str, value: str) -> str:
    """A short digest that tells an account apart and cannot be turned back into `value`:
    SHA-256 over a fixed prefix, the source's `kind` (`ACCOUNT_UUID`, `ACCOUNT_SECRET`) and
    the value, cut to 12 hex digits. A UUID and a token of one account give different
    digests: an account is compared only with one from the same source. '' for an empty
    value."""
    if not value:
        return ""
    return hashlib.sha256(f"contraagent account\0{kind}\0{value}".encode()).hexdigest()[:12]


@dataclass(frozen=True)
class QuotaRefusal:
    """A launch refused for its quota (a 429, `Stop.RATE_LIMITED`): the cool-off the
    provider stated, in seconds, or None. A blown opencode-go quota answers
    `retry-after-ms=313534000`; honouring it is the difference between one 429 and a launch
    per probe until the quota returns."""

    retry_after_s: float | None = None


#: Web search queries kept per launch (`LaunchResult.web_queries`).
WEB_QUERIES_MAX = 50


def note_web_query(queries: list[str], query: object) -> None:
    """Append one web search's query, whitespace folded and cut at 200 characters,
    while `queries` holds fewer than `WEB_QUERIES_MAX`."""
    text = " ".join(str(query or "").split())[:200]
    if text and len(queries) < WEB_QUERIES_MAX:
        queries.append(text)


@dataclass
class LaunchResult:
    """The result of one launch (one `Backend.run`).

    `ok` means "ran to the end and is not hollow". The only
    `COMPLETED`-yet-not-ok shape is hollow: the agent ended after one turn
    without calling a tool, having written tool calls out as text instead
    (`Bash(...)`, `Write(...)`), so nothing it describes was done: the answer's
    first line is such a call, or most of its lines are. A call quoted inside a
    sentence does not make a launch hollow. A launch whose
    final message is its output (`OutputContract.from_message`) and passes its
    checks is not hollow: `run_until_valid` clears it.
    """

    label: str
    #: The coding agent that ran it (its registered `Backend` name).
    agent: str = ""
    stop: Stop = Stop.LAUNCH_FAILED
    ok: bool = False
    started_at: str = ""
    wall_s: float = 0.0
    exit_code: int | None = None
    #: True when contraagent stopped the process, for `stop` (a budget, a refused
    #: credential): a signal in `exit_code` is then its own, not one from outside the run.
    killed: bool = False
    cli_version: str = ""
    argv: list[str] = field(default_factory=list)
    model: str = ""
    credential: str = "ambient"
    api_key_source: str = ""
    session_id: str = ""
    num_turns: int | None = None
    duration_api_ms: int | None = None
    result_text: str = ""
    structured_output: dict[str, Any] | list[Any] | None = None
    cost_usd: float | None = None
    usage: Usage = field(default_factory=Usage)
    #: What the launch spent on models other than its own, by model, as the coding agent
    #: reports it. Their cost is in `cost_usd`; their tokens are not in `usage`.
    other_models: dict[str, OtherModel] = field(default_factory=dict)
    #: Every quota reading the launch received, oldest first (Claude Code sends one when a
    #: session starts or resumes; omp's is read at the launch's start).
    quota: list[QuotaReading] = field(default_factory=list)
    #: Set when the launch was refused for its quota, with the cool-off the provider stated.
    quota_refusal: QuotaRefusal | None = None
    permission_denials: list[dict[str, Any]] = field(default_factory=list)
    tool_uses: dict[str, int] = field(default_factory=dict)
    #: The queries of the web searches the agent made (Claude Code `WebSearch`, omp
    #: `web_search`), in call order; kept without a transcript too.
    web_queries: list[str] = field(default_factory=list)
    hollow: bool = False
    #: Each safety stop of the launch, in order (`SafetyStop`): a safety classifier stopped
    #: part of it, and it went on. Claude Code reports them; other coding agents none.
    safety_stops: list[SafetyStop] = field(default_factory=list)
    #: The events the backend's reader could not read, with their counts, keyed by what
    #: was not read (`<type>`, `<event>.<field>`, `<event>: <error>`; `backends.wire`): a
    #: coding agent of another version than the reader.
    unread_events: dict[str, int] = field(default_factory=dict)
    # From `system/init`: resolved model (`--agent`/fallback may change it),
    # tool count, load failures.
    init_model: str = ""
    init_tools: int = 0
    init_errors: list[dict[str, Any]] = field(default_factory=list)
    # From `system/api_retry`: retry count and per-cause classification.
    api_retries: int = 0
    retry_errors: dict[str, int] = field(default_factory=dict)
    stderr_tail: str = ""
    raw_result: dict[str, Any] = field(default_factory=dict)
    # Output-file contract (`contraagent._internal.contracts.contract`): rounds spent (1 when
    # the first answer was on-contract; None when the launch carried no
    # contract and no continuation), and the errors of each round that failed its checks, in
    # order: each was sent back as the next round, and when the launch
    # ended `INVALID_OUTPUT` the last is what still stood.
    rounds: int | None = None
    round_errors: list[list[str]] = field(default_factory=list)
    #: The continuation rounds among `rounds`: each resumed the session after a round that
    #: stopped on its turn cap (`run_checked(max_continuations=)`).
    continuations: int = 0
    #: What each round cost on its own, in order (None for a round that reported no cost):
    #: `cost_usd` is their sum. Empty without a contract.
    round_costs: list[float | None] = field(default_factory=list)
    #: True when the output was taken out of a final message that wrapped it
    #: (`OutputContract.unwrap`); the whole message is kept beside the output file.
    unwrapped: bool = False
    #: What the plugin's stop hook sent back within the launch, before the agent
    #: stopped: one list of errors per time it objected, each a correction.
    hook_errors: list[list[str]] = field(default_factory=list)
    #: The `Limits.context_budget` the launch ran under, and whether its peak context passed
    #: `Limits.context_warn_pct`% of it (`Limits.context_warned`; over folded rounds and
    #: hops, whether any did). Set by the runner, which knows the limits.
    context_budget: int | None = None
    context_warned: bool = False
    #: The context window of the model the launch ran on (tokens of one API call's input),
    #: as the coding agent reports it: in its stream, else in its model catalogue for the
    #: model as launched (`Backend.context_window`); None when it reports none. Over folded
    #: rounds and hops, the window of the launch whose call is the peak context (`fold_spend`).
    context_window: int | None = None
    #: False when another attempt cannot end otherwise: the stub agent's example
    #: that failed its checks would be written again, and a command the operating system
    #: refused to start would be refused again (`TaskResult.retryable`).
    retryable: bool = True
    #: What of the launch's tokens its reader could not read ('' when it read all the coding
    #: agent reports). `calls`: the tokens of each API call are unknown, and `usage` holds one
    #: call with the totals the agent printed (its input is then an upper bound of
    #: `peak_context`); for a resumed session they may also count its earlier launches. `tokens`: the launch ran and
    #: no tokens could be read, so `usage` is empty. Codex writes each call's tokens, the
    #: context window and the plan's usage only in its rollout file (`CodexBackend`).
    usage_unknown: Literal["", "calls", "tokens"] = ""
    #: The worker that ran it (`[workers.<name>]`); "" for this host.
    worker: str = ""
    #: How its worker confined it (`Launch.confinement`); None for a launch not confined. Its
    #: keys: the confinement's `read`, `write` and `network`; `digest`, the SHA-256 of what the
    #: worker enforced (its mounts, Landlock rules, refused system calls, names and variables);
    #: `held`, whether the confinement held, and `why` not when it did not; `requests` and
    #: `refused`, how many requests its egress answered and refused; `first_refused`, the first
    #: 20 refused (`name`, `port`, `why`); `egress`, the egress's log on the worker's host.
    confinement: dict[str, Any] | None = None

    @property
    def peak_context(self) -> int | None:
        """The launch's peak context: the largest input of one API call, its fresh input,
        cache read and cache write summed (`CallUsage.context`, as `Usage.resident` is the
        first call's). Over the rounds and hops `fold_spend` carried in, the largest of
        them. None when the coding agent's stream reported no API call."""
        return self.usage.peak_context if self.usage.calls else None

    @property
    def context_pct(self) -> float | None:
        """The peak context as % of `context_window`; None when either is unknown."""
        peak = self.peak_context
        if peak is None or not self.context_window:
            return None
        return round(100.0 * peak / self.context_window, 1)

    def as_dict(self) -> dict[str, Any]:
        d = {
            "ts": self.started_at,
            "label": self.label,
            "wall_s": round(self.wall_s, 1),
            "stop": self.stop.value,
            "ok": self.ok,
            "exit": self.exit_code,
            "agent": self.agent,
            **({"worker": self.worker} if self.worker else {}),
            **({"confinement": self.confinement} if self.confinement is not None else {}),
            "cli_version": self.cli_version,
            "argv": _short_argv(self.argv),
            "model": self.model,
            "session_id": self.session_id,
            "num_turns": self.num_turns,
            "duration_api_ms": self.duration_api_ms,
            "cost_usd": self.cost_usd,
            "usage": self.usage.as_dict(),
            "context_window": self.context_window,
            "context_pct": self.context_pct,
            "rate_limit": self._rate_limit(),
            "permission_denials": len(self.permission_denials),
            # What was denied (tool + input head): finds allow-list holes in logs.
            "denied": [
                {"tool": str(d.get("tool_name") or ""), "input": json.dumps(d.get("tool_input") or {}, ensure_ascii=False)[:160]}
                for d in self.permission_denials[:10]
            ],
            "tool_uses": dict(self.tool_uses),
            "hollow": self.hollow,
            "tool_args": {k: list(v)[:5] for k, v in (self.raw_result.get("tool_args") or {}).items()}
            if isinstance(self.raw_result, dict)
            else {},
            "web_queries": list(self.web_queries),
            "safety_stops": [s.model_dump(mode="json", exclude_defaults=True) for s in self.safety_stops],
            "unread_events": dict(self.unread_events),
            "usage_unknown": self.usage_unknown,
            "init_model": self.init_model,
            "init_tools": self.init_tools,
            "init_errors": self.init_errors,
            "api_retries": self.api_retries,
            "retry_errors": dict(self.retry_errors),
            "result_head": self.result_text[:200],
            "stderr_tail": self.stderr_tail[-300:],
            "rounds": self.rounds,
            "continuations": self.continuations,
            "round_errors": [errors[:10] for errors in self.round_errors],
            "round_costs": list(self.round_costs),
            "unwrapped": self.unwrapped,
            "hook_errors": [errors[:10] for errors in self.hook_errors],
            "context_budget": self.context_budget,
            "context_warned": self.context_warned,
        }
        return d

    def _rate_limit(self) -> dict[str, Any] | None:
        """The latest quota reading and the quota refusal, as `launches.jsonl` records them
        in one: the reading's fields with the refusal's `retry_after_s`; `status` `quota`
        for a refusal with no reading."""
        reading = self.quota[-1] if self.quota else None
        if reading is None and self.quota_refusal is None:
            return None
        r = reading or QuotaReading(status="quota")
        return {
            "status": r.status,
            "five_hour_pct": r.five_hour_pct,
            "five_hour_resets_at": r.five_hour_resets_at,
            "seven_day_pct": r.seven_day_pct,
            "seven_day_resets_at": r.seven_day_resets_at,
            "retry_after_s": self.quota_refusal.retry_after_s if self.quota_refusal is not None else None,
            "observed_at": r.observed_at,
            "credential": r.credential,
            "account": r.account,
            "status_window": r.status_window,
            "threshold_pct": r.threshold_pct,
            "overage_status": r.overage_status,
            "overage_disabled_reason": r.overage_disabled_reason,
            "using_overage": r.using_overage,
            "windows": {k: w.model_dump(mode="json") for k, w in r.windows.items()},
            "extra": dict(r.extra),
        }

    def record(self, path: Path) -> None:
        """Append the telemetry line. Creates parent dirs."""
        path = Path(path)
        path.parent.mkdir(parents=True, exist_ok=True)
        append_lines(path, [json.dumps(self.as_dict(), ensure_ascii=False)])


def _short_argv(argv: list[str]) -> list[str]:
    """Prompt bodies truncate to 200 chars (the element after `-p`)."""
    out = list(argv)
    for i, a in enumerate(out[:-1]):
        if a == "-p" and len(out[i + 1]) > 200:
            out[i + 1] = out[i + 1][:200] + "…"
    return out
