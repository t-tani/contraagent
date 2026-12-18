"""Shared vocabulary for headless coding-agent launches.

Stop, Limits, Spend, RunSpend, RunGrant, Launch, Usage, QuotaRefusal, and LaunchResult
are backend-neutral; a launch's quota readings are `QuotaReading`s and its totals a
`TokenUsage` (`dispatch.records`).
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
import glob
import hashlib
import json
import math
import string
import sys
import threading
from collections.abc import Callable, Generator, Mapping, Sequence
from dataclasses import dataclass, field, replace
from pathlib import Path
from typing import Any, Literal, Protocol

from contraagent._internal.backends.credentials import AMBIENT, Credential
from contraagent._internal.dispatch.records import OtherModel, QuotaReading, SafetyStop, TokenUsage
from contraagent._internal.runs import failures, layout
from contraagent._internal.runs import spend as spend_log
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
    `cancelled` (called with `.options(cancel_unawaited=True)` and waited for by no flow call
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
            least = "at least " if result.cost_unknown else ""
            spent = f"{least}{result.cost_usd:.4g} USD{rounds}, " if result.cost_usd is not None else "spend of unknown cost, "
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


@dataclass(frozen=True)
class RunGrant:
    """What a launch round's reservation under the run spend cap answers (`RunSpend.try_reserve`).
    `granted`: the round may launch and cost `amount`, which it now holds; None with no cap,
    which holds nothing. `waits`: it does not fit while other rounds hold reservations, and asks
    again once one of them is settled. `spent_out`: the run spent its cap, and no round holds a
    reservation that could be settled."""

    answer: Literal["granted", "waits", "spent_out"]
    amount: float | None = None


class RunSpend:
    """The run spend cap of a run (`max_run_spend_usd`, None for none) held in escrow: the most
    every launch of the run may cost together, across every invocation of it (its resumes),
    what they spent (`spent`, the earlier invocations' included) and what the launch rounds
    under way hold (`held`, by task key). What the run may still give is `free`: `cap`, less
    `spent`, less what is held. Every task of an invocation shares one.

    Each launch round of a task first reserves what it may spend (`reserve`), runs under a cost
    cap no larger, and is settled after it (`settle`): its reservation removed, its cost added
    to `spent`; a round whose cost is not known (its coding agent reported none, raised, or was
    killed before it reported) adds its reservation, the most it could cost but for one API
    call or one subagent it waited for. A round whose launch started no process (`process.NotStarted`: the run is stopping,
    its task was cancelled, or its command could not start) cost nothing, and is settled at 0.
    A round reserves `need` when it fits in `free`; else, while another round holds
    a reservation, it waits until one is settled and asks again; else, with nothing held, all
    of `free` when there is some. With `free` 0 or less and nothing held the run spent its cap
    (`spent_out`), and no round of the invocation launches again. A coding agent reads its cost
    after each API call and stops past its cost cap, and a launch under a cost cap stops the
    moment some of its spend's cost is not known (`wire.LimitsWatch`), so each round may pass
    its reservation by what one API call of its own model costs, or one subagent it waits for,
    whose cost comes as that subagent ends, and the run its cap by that much for each round that
    held one at once.

    With no cap nothing is reserved, and each round is still settled: `spent` counts it. `log`:
    the run's spend log (`runs.spend`), which gets each reservation before its launch and each
    charge after it; None writes nothing. A charge that cannot be written is reported
    (`runs.failures`) and the round goes on; a reservation that cannot be is given back
    (`reserve`). The runner's threads share it: every method is thread-safe.
    `lean/Contraagent/Backends/Launch.lean` describes it.
    """

    def __init__(self, cap: float | None = None, spent: float = 0.0, log: Path | None = None) -> None:
        self.cap = cap
        self.spent = spent
        self.log = log
        #: The reservation of each round under way, by its task's key: a task launches one round at a time.
        self.held: dict[str, float] = {}
        self._changed = threading.Condition()

    def _free(self) -> float | None:
        return None if self.cap is None else self.cap - self.spent - sum(self.held.values())

    def free(self) -> float | None:
        """What the run may still give: `cap - spent - held`; None with no cap."""
        with self._changed:
            return self._free()

    def spent_out(self) -> bool:
        """Whether the run spent its cap: `free` is 0 or less and no round holds a reservation.
        Once it is, it stays so for the invocation: no round is under way to be settled."""
        with self._changed:
            free = self._free()
            return free is not None and free <= 0 and not self.held

    def try_reserve(self, key: str, need: float | None) -> RunGrant:
        """Reserve what the next launch round of task `key` may spend, if the run can give it
        now; this neither waits nor records the reservation (`reserve` does both). With no cap:
        granted with no amount, and nothing held. With nothing `free`: `waits` while another
        round holds a reservation, else `spent_out`. Else `need` is held and granted when it
        fits in `free`; when it does not, the round `waits` while another round holds a
        reservation, and with nothing held all of `free` is held and granted. A `need` of None
        (no cost cap of the task or the launch) does not fit. `key` holds no reservation as it
        asks: a task launches one round at a time. `RunSpend.reserve` in
        `lean/Contraagent/Backends/Launch.lean` describes it."""
        with self._changed:
            free = self._free()
            if free is None:
                return RunGrant("granted")
            if free <= 0:
                return RunGrant("waits" if self.held else "spent_out")
            if need is not None and need <= free:
                amount = need
            elif self.held:
                return RunGrant("waits")
            else:
                amount = free
            self.held[key] = amount
            return RunGrant("granted", amount)

    def reserve(self, key: str, need: float | None, stopped: Callable[[], bool]) -> float | None:
        """Reserve what the next launch round of task `key` may spend, and record it before the
        round launches: what `try_reserve` grants, asked again each time a reservation is
        settled (`settle`, or `wake`) while it answers `waits`. So with nothing `free`, the round
        waits while another round holds a reservation; with nothing held, the run spent its cap.
        Else it reserves `need` when that fits in `free`; when it does not, it waits while
        another round holds a reservation, and with nothing held reserves all of `free`. A
        `need` of None (no cost cap of the task or the launch) does not fit. The amount
        reserved, or None when the round launches nothing: the run spent its cap, or
        `stopped()` held as it waited. With no cap, nothing is reserved: `need`, or `math.inf`
        for none. A reservation whose row cannot be written is given back, and
        `SpendNotRecorded` raised: the round must not launch, for a resume would not count it."""
        with self._changed:
            while (grant := self.try_reserve(key, need)).answer == "waits":
                if stopped():
                    return None
                self._changed.wait()
        if grant.answer == "spent_out":
            return None
        amount = grant.amount
        if amount is None:  # no cap
            return need if need is not None else math.inf
        if self.log is not None:
            try:
                spend_log.reserved(self.log, key, amount)
            except OSError as exc:
                with self._changed:
                    self.held.pop(key, None)
                    self._changed.notify_all()
                failures.reporter()(layout.SPEND, exc, key, self.log)
                raise SpendNotRecorded(str(exc)) from exc
        return amount

    def settle(self, key: str, cost: float | None, billing: spend_log.Billing | None = None) -> None:
        """After a launch round of task `key` that reported `cost`, None when its cost is not
        known: remove its reservation, if it held one, add what the round is charged to `spent`,
        record the charge, with how the round's credential is billed (`billing`, when its launch
        said), and wake the rounds that wait (`reserve`). The round is charged
        `cost`, or, when its cost is not known, its reservation, 0 when it held none (a run with
        no cap): its launch ran under a cost cap no larger, as a launch the end of an invocation
        cut did, which a resume counts at its reservation (`runs.spend`)."""
        with self._changed:
            charge = cost if cost is not None else self.held.get(key, 0.0)
            self.held.pop(key, None)
            self.spent += charge
            self._changed.notify_all()
        if self.log is None:
            return
        try:
            spend_log.charged(self.log, key, charge, unknown=cost is None, billing=billing)
        except OSError as exc:  # the round goes on; a resume reads what was written
            failures.reporter()(layout.SPEND, exc, key, self.log)

    def wake(self) -> None:
        """Wake every round that waits to reserve, to ask again: one whose task was stopped
        (`AgentRunner.cancel`) then launches nothing."""
        with self._changed:
            self._changed.notify_all()

    def reached(self) -> str:
        """What the run spent of its cap, with the cap, for the reason of a task it ended or
        deferred (`20.3 USD of the run, max_run_spend_usd 20`); '' while it did not spend it."""
        if self.cap is None or not self.spent_out():
            return ""
        return f"{self.spent:.4g} USD of the run, max_run_spend_usd {self.cap:g}"


class NotReserved(Exception):
    """The first round of a launch reserved nothing of the run spend cap (`Spend.reserve`), so
    nothing was launched: the run spent its cap, or the task was stopped as the round waited."""


class SpendNotRecorded(Exception):
    """A launch round's reservation of the run spend cap could not be written to the run's
    spend log (`RunSpend.reserve`), so the round did not launch."""


@dataclass
class Spend:
    """The spend cap of one task (`max_spend_usd`, None for none): the most its launches may
    spend together, every round of every hop of every attempt, and what they spent so far.

    Every launch of the task asks it first (`admits`), runs under the cost cap it gives
    (`limits`: the launch's own `max_budget_usd`, lowered to what the task may still spend),
    and is charged what it cost (`settle`). A coding agent reads its cost after each API
    call and stops past its cap, and a launch under a cost cap stops the moment some of its
    spend's cost is not known (`wire.LimitsWatch`), so the task may go past its cap by what
    one API call of the launch's own model costs, or one subagent it waits for, but no
    further: a launch is admitted only while the task spent less than its cap. With no cap
    every launch is admitted under its own cost cap. One task's launches run one after
    another, so a `Spend` is used by one thread at a time. A launch round whose cost is not
    known (its coding agent reported none, raised, or was killed before it reported) is
    charged the cost cap it ran under, the most it could cost but for one API call or one
    subagent, and nothing when it ran under none; a kind with a spend cap runs only on
    routes whose coding agent reports a cost (`Backend.reports_cost`,
    `Backend.zero_cost_problem`). `lean/Contraagent/Backends/Launch.lean` describes it, and
    `lean/Contraagent/Backends/Launch/Spend.lean` proves that the cap holds.

    `run` is the run's escrow (`RunSpend`) and `key` the task's key in it: each launch round
    reserves its share of the run spend cap first (`reserve`) and is settled after it
    (`settle`). None: the rounds reserve nothing, and nothing records them.
    """

    cap: float | None = None
    spent: float = 0.0
    run: RunSpend | None = None
    key: str = ""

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

    def need(self, own: Limits) -> float | None:
        """What the next launch round under `own` may spend: the smaller of what the task may
        still spend and the launch's own `max_budget_usd`, never below 0; None when neither is set."""
        caps = [c for c in (self.remaining(), own.max_budget_usd) if c is not None]
        return max(0.0, min(caps)) if caps else None

    def reserve(self, own: Limits, stopped: Callable[[], bool] = lambda: False, *, metered: bool = True) -> Limits | None:
        """The budget of the next launch round: `limits(own)`, its cost cap lowered to what the
        round reserved of the run spend cap (`RunSpend.reserve`, which may wait). None when the
        round launches nothing: the run spent its run spend cap, or `stopped()` held as the
        round waited. With no run spend cap nothing is reserved: `limits(own)`. A round on a
        flat-rate login (`metered` False, `Backend.metered`) costs 0: it runs under no cost cap
        and reserves 0, so it launches while the run has something left, as any round does.
        `Spend.reserve` and `Spend.costCap` in `lean/Contraagent/Backends/Launch.lean` describe
        it."""
        if not metered:
            own = replace(own, max_budget_usd=None)
            if self.run is None or self.run.cap is None:
                return own
            return own if self.run.reserve(self.key, 0.0, stopped) is not None else None
        limits = self.limits(own)
        if self.run is None or self.run.cap is None:
            return limits
        amount = self.run.reserve(self.key, self.need(own), stopped)
        if amount is None:
            return None
        cap = amount if limits.max_budget_usd is None else min(limits.max_budget_usd, amount)
        return replace(limits, max_budget_usd=cap)

    def settle(self, cost: float | None, cap: float | None, billing: spend_log.Billing | None = None) -> None:
        """After a launch round that reported `cost`, None when its cost is not known, and ran
        under the cost cap `cap` (its `max_budget_usd`, None for none): charge the task `cost`,
        or, when it is not known, `cap`, 0 with none; and settle the round with the run
        (`RunSpend.settle`), which charges an unknown cost the round's reservation and records
        how the round's credential is billed (`billing`, when its launch said)."""
        self.spent += cost if cost is not None else (cap if cap is not None else 0.0)
        if self.run is not None:
            self.run.settle(self.key, cost, billing)

    def run_spent_out(self) -> bool:
        """Whether the run spent its run spend cap (`RunSpend.spent_out`)."""
        return self.run is not None and self.run.spent_out()

    def reached(self) -> str:
        """What the task spent of its cap, with the cap, for the reason of a launch or an attempt
        it ended (`2.04 USD of the task, max_spend_usd 2`); else what the run spent of its run
        spend cap, once it spent it (`RunSpend.reached`); '' while the task may launch."""
        if self.cap is not None and not self.admits():
            return f"{self.spent:.4g} USD of the task, max_spend_usd {self.cap:g}"
        return self.run.reached() if self.run is not None else ""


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
    (`"tests/**"`, `"!secrets/**"`), and paths of the worker's host shown read-only at the same
    path, absolute (`"/srv/datasets/images"`). The directories above a path of the host shown, up
    to the worker's `read` or `offer` that holds it, can be listed, and name only what is shown
    in them. `write`: the directories of the working directory shown writable, relative, with no
    `..`. `network`: the names a launch may connect to, over HTTPS at port 443 and plain HTTP at
    port 80: a full DNS name, `*.` and a name (every name under it), or `*` (any name), each with
    `:port` to allow that port instead (`pypi.org:8443`); the names the route's coding agent
    uses are added. `mount`: paths of the worker's host shown read-only under the working
    directory, each by the relative path it is shown at (`{"vendor/lib": "/opt/libs/lib"}`); a
    launch sees the host's path at its own path too. A path of the worker's host, in `read` or
    `mount`, must be one its worker offers (its `read` or `offer`, or a path under one).
    `hide`: paths of the worker's host left out of those `read` shows, each under a whole path of
    the host `read` names and written as the host spells it; a hidden path always wins, but for a
    hole: a path of `read` that is a hidden path and one field (`"/srv/project/sessions/{unit}"`)
    shows that one entry of it, in a hidden path that holds no other. No other path of the host
    `read` or `mount` shows lies in a hidden path, and no path with a field has its declared
    parent in or above one, so a value of a task call never decides whether a hidden path is
    shown; a mount's path holds no hidden path and is never a hole. Building a confinement that
    breaks this raises `ValueError`. A task call fills each hole in (`TaskAdapter.confinement`),
    and the run hands the worker the filled holes apart from `read`: the worker shows a path in a
    hidden one only as a hole the run's filling of the declaration made.
    `add_ons`: whether a launch sees the add-ons of its coding agent on the worker's host (the
    plugins, skills, agent definitions, commands and extensions a user installed into the coding
    agent's own home), read-only, where the coding agent looks for them; never a file that holds
    a secret, nor an MCP server of the coding agent's own config. With none of them, a launch
    sees no file of the working directory, writes only its output and connects only to its
    route's names.

    Each path, but a mount's path in the working directory and a hidden one, may name `{unit}`,
    `{key}` and `{kind}`, each exactly so, as `changes` does: a launch sees it filled in with its
    task call's values (`"/srv/sessions/{unit}"`). A value fills a field only when it is a name of
    one segment, not empty, not dots alone, with no `/`, `\\` or control character, so the path
    stays under the part before its first field; a task call whose value does not fit is
    refused."""

    read: tuple[str, ...] = ()
    write: tuple[str, ...] = ()
    network: tuple[str, ...] = ()
    mount: Mapping[str, str] = field(default_factory=dict)
    hide: tuple[str, ...] = ()
    add_ons: bool = False
    #: The holes a task call filled in (`fill_confinement`), each a hidden path and one name, which
    #: the run hands its worker apart from `read` (`holes_of`); none in a declaration, and none a
    #: caller can give.
    _holes: tuple[str, ...] = field(default=(), init=False, repr=False)

    def __post_init__(self) -> None:
        if problems := hide_problems(self.read, self.hide, tuple(self.mount.values())):
            raise ValueError(f"the confinement's {problems[0]}")


#: The fields a path of a confinement may name, each exactly so: no format spec, no conversion.
FIELDS = ("unit", "key", "kind")


def fillable(value: str) -> bool:
    """Whether a value of the task call may fill a field of a confinement's path (`fill_path`): a
    name of one segment, not empty, not dots alone (`.`, `..`), with no `/`, `\\`, control
    character (C0, DEL, C1) or lone surrogate, so the path it fills in stays under the part of the
    path before the field."""
    return (
        bool(value)
        and set(value) != {"."}
        and all(c not in "/\\" and " " <= c and not "\x7f" <= c <= "\x9f" and not "\ud800" <= c <= "\udfff" for c in value)
    )


def field_problem(template: str) -> str:
    """Why a path of a confinement is no template: a field other than `{unit}`, `{key}` and
    `{kind}`, or one with a format spec or a conversion (`{unit:.2}`, `{unit!r}`), which would
    change what a value fills in; a brace that opens no field. '' when it is one."""
    try:
        parts = list(string.Formatter().parse(template))
    except ValueError as exc:
        return str(exc)
    for _, name, spec, conversion in parts:
        if name is None:
            continue
        if name not in FIELDS:
            return f"it names {name or 'an empty field'}; it may name unit, key and kind"
        if spec or conversion:
            return f"{{{name}}} takes no format spec or conversion: a field is exactly {{unit}}, {{key}} or {{kind}}"
    return ""


def fields_of(template: str) -> list[str]:
    """The fields a path of a confinement names, in its order."""
    return [f for _, f, _, _ in string.Formatter().parse(template) if f is not None]


def _parts(path: str) -> list[str]:
    """A path's segments, without the empty ones and `.`."""
    return [s for s in path.split("/") if s not in ("", ".")]


def hidden_problem(path: str) -> str:
    """Why `path` is not a path of the worker's host a confinement may hide: absolute and whole,
    written as the host spells it (no empty, `.` or `..` segment, no `/` at its end), with no
    pattern and no field; '' when it is one."""
    if not path.startswith("/") or path == "/":
        return "it is not an absolute path of the worker's host below its root"
    if any(seg in ("", ".", "..") for seg in path.split("/")[1:]) or any(c in path for c in "*?[{}"):
        return (
            "a hidden path is a whole path of the worker's host as the host spells it: no pattern, no field, no .., no // and"
            " no / at its end"
        )
    return ""


def is_hole(template: str, hidden: str) -> bool:
    """Whether a path of a confinement's `read` is a hole of a hidden path: the hidden path, then
    one segment that is exactly a field (`"/srv/project/sessions/{unit}"`)."""
    parts = _parts(template)
    return parts[:-1] == _parts(hidden) and len(parts) > 0 and parts[-1] in ("{unit}", "{key}", "{kind}")


def clear_of_hide(path: str, hide: Sequence[str], *, mount: bool) -> str:
    """Why a path of the worker's host that a confinement shows (of `read`, or a mount's when
    `mount`) could show what `hide` hides, whatever the values of a task call; '' when it cannot.
    A whole path lies in no hidden path, and a mount's holds none either (a mount shows its path
    whole; a path of `read` that holds one is shown entry by entry). A path with a field has its
    declared parent apart from every hidden path, but for a path of `read` that is a hole of a
    hidden path that holds no other (`is_hole`)."""
    parts = _parts(path)
    parent = parts[: next((n for n, seg in enumerate(parts) if "{" in seg), len(parts))]
    whole = len(parent) == len(parts)
    for text in hide:
        h = _parts(text)
        if whole:
            if parent[: len(h)] == h:
                return f"it lies in {text!r}, which hide hides, and a hidden path always wins"
            if mount and h[: len(parent)] == parent:
                return f"it holds {text!r}, which hide hides, and a mount shows its path whole"
            continue
        if parent[: len(h)] != h and h[: len(parent)] != parent:
            continue
        if mount:
            return f"a value of the task call could fill it in to show part of {text!r}, which hide hides; a mount is never a hole"
        if not is_hole(path, text):
            return (
                f"a value of the task call could fill it in to show part of {text!r}, which hide hides; a path with a field may lie "
                f"in a hidden path only as that path and one field, such as '{text}/{{unit}}'"
            )
        if other := next((o for o in hide if _parts(o) != h and _parts(o)[: len(h)] == h), None):
            return f"it is a hole in {text!r}, which holds {other!r}, also hidden"
    return ""


def hide_problems(read: Sequence[str], hide: Sequence[str], sources: Sequence[str]) -> list[str]:
    """What is wrong with what a confinement hides (`hide`) against what it shows (`read` and the
    mounts' paths of the host `sources`): each hidden path is one (`hidden_problem`) and lies under
    a whole path of the host `read` shows, and each path of the host `read` and the mounts show
    keeps clear of every hidden path (`clear_of_hide`)."""
    if not hide:
        return []
    out = [f"hide holds {h!r}: {problem}" for h in hide if (problem := hidden_problem(h))]
    if out:
        return out
    whole = [_parts(r) for r in read if r.startswith("/") and "{" not in r]
    for h in hide:
        if not any(_parts(h)[: len(w)] == w and _parts(h) != w for w in whole):
            out.append(f"hide holds {h!r}: no whole path of the worker's host in read holds it")
    out += [f"read holds {r!r}: {problem}" for r in read if r.startswith("/") and (problem := clear_of_hide(r, hide, mount=False))]
    out += [f"mount holds {m!r}: {problem}" for m in sources if (problem := clear_of_hide(m, hide, mount=True))]
    return out


def holes_of(c: Confinement) -> tuple[str, ...]:
    """The holes a task call filled in of a confinement (`fill_confinement`), or that its worker
    was handed with it (`holding`); none for a declaration."""
    return c._holes


def holding(c: Confinement, holes: Sequence[str]) -> Confinement:
    """A copy of `c` with the holes a task call filled in (`holes_of`): what `fill_confinement`
    makes, and what a worker reads of the launch frame the run filled it in for."""
    out = replace(c)
    object.__setattr__(out, "_holes", tuple(holes))
    return out


def fill_path(template: str, values: Mapping[str, str], escape: Callable[[str], str] = str) -> str | None:
    """A path of a confinement with the task call's values (`values`, by field) filled in, each
    escaped by `escape` (a pattern's are, as `changes` escapes them); None when it is no template
    (`field_problem`) or a value of a field it names does not fit (`fillable`)."""
    if field_problem(template) or not all(fillable(values[f]) for f in fields_of(template)):
        return None
    return template.format(**{name: escape(value) for name, value in values.items()})


def fill_confinement(confinement: Confinement, *, unit: str, key: str, kind: str) -> Confinement:
    """The confinement of one task call: each path but a mount's path in the working directory
    and a hidden one with `{unit}` (the call's unit, else its key), `{key}` and `{kind}` filled in
    (`fill_path`), a value in a pattern of the working directory escaped as `changes` escapes it,
    and each hole of `read` (`is_hole`), filled in, taken out of `read` and kept apart
    (`holes_of`), which the run hands the worker: the worker shows a path in a hidden one only as a
    hole the declaration made so. Raises `ValueError` for a path that is no
    template or a value that does not fit."""
    values = {"unit": unit, "key": key, "kind": kind}

    def one(path: str, pattern: bool) -> str:
        filled = fill_path(path, values, glob.escape if pattern else str)
        if filled is None:
            if problem := field_problem(path):
                raise ValueError(f"the confinement's path {path!r}: {problem}")
            name = next(f for f in fields_of(path) if not fillable(values[f]))
            raise ValueError(
                f"{{{name}}} is {values[name]!r}, which cannot fill in the confinement's path {path!r}: a value there is a"
                " name of one segment, not empty, not dots alone, with no / or \\ or control character"
            )
        return filled

    read: list[str] = []
    holes: list[str] = []
    for r in confinement.read:
        hole = r.startswith("/") and any(is_hole(r, h) for h in confinement.hide)
        (holes if hole else read).append(one(r, pattern=not r.startswith("/")))
    write = tuple(one(w, pattern=False) for w in confinement.write)
    mount = {at: one(source, pattern=False) for at, source in confinement.mount.items()}
    return holding(replace(confinement, read=tuple(read), write=write, mount=mount), holes)


class LoginStore(Protocol):
    """Where a coding agent keeps a login on the worker's host (`Needs.login`), and how a confined
    launch on it gets a copy of it in its state directory and gives the copy back. A login is the
    bytes `Backend.read_login` reads: a whole file (Claude Code's `.credentials.json`, Codex's
    `auth.json`) or one entry of a store (omp's `agent.db`).

    `read()`: the worker's login; raises `OSError` when the worker has none it reads, and the
    worker then refuses the launch. `place(state, login)`: put a copy of `login` where the coding
    agent of a launch whose state directory is `state` reads its login. `read_copy(state)`: that
    copy once the launch ended; raises `OSError` or `ValueError` when it is not one the worker
    reads. `write_back(login, over)`: put `login` in place of the worker's login, if that is still
    `over`, as one change that a reader sees whole or not at all, holding the lock every worker
    of the host takes for that login; raises `OSError` when it cannot. The launch writes its
    state directory, so `place` and `read_copy` go through no link it left there
    (`platform/beneath.py`)."""

    def read(self) -> bytes: ...

    def place(self, state: Path, login: bytes) -> None: ...

    def read_copy(self, state: Path) -> bytes: ...

    def write_back(self, login: bytes, over: bytes) -> None: ...


@dataclass(frozen=True)
class Needs:
    """What a coding agent needs to run confined (`Backend.confined`): the paths of its install
    on the worker's host, shown read-only; the variables it adds; the names its route uses
    (the model's API, the login's); for a launch on a login of the worker's (`subscription`,
    `ambient`), where that login is kept (`login`, None for none); the files of the worker's
    host that hold the coding agent's secrets (`secrets`: its logins, settings and config
    files), which no launch is shown, and the worker refuses a launch whose confinement or
    worker would show one; and, when the launch's kind asks for its add-ons
    (`Confinement.add_ons`), the directories of the worker's host where the coding agent keeps
    them (`add_ons`), never one that holds a secret, with the links its state directory holds
    to them (`links`: each a path relative to the state directory and the path of the worker's
    host it leads to), which the worker makes before each launch in place of what is there.
    The worker shows each add-on directory read-only at its own path, with each path a link in
    it leads to that the worker's `read` or `offer` holds. The launch gets a copy of the login
    in its state directory, and the worker writes a refreshed copy back as
    `Backend.read_login` lets it."""

    install: tuple[str, ...] = ()
    env: tuple[tuple[str, str], ...] = ()
    names: tuple[str, ...] = ()
    login: LoginStore | None = None
    secrets: tuple[str, ...] = ()
    add_ons: tuple[str, ...] = ()
    links: tuple[tuple[str, str], ...] = ()


@dataclass(frozen=True)
class Login:
    """What a login of a coding agent names (`Backend.read_login`): the account it signs in as
    (None when it names none) and when it was last refreshed or expires, as a number that a
    refresh makes larger (milliseconds since the epoch)."""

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

    `allowed_tools` are tools the launch may use without asking, in Claude Code's names: Claude
    Code takes them as `--allowedTools`, and opencode allows the permission of each MCP tool
    among them, `mcp__<server>__<tool>` (`allowed_mcp_tools`). A run allows contraagent's own
    `emit` tool so (`mcp__contraagent__emit`) in a launch of a task that emits rows. Codex
    needs none of them: under `codex exec` nobody can approve an MCP tool call, so it approves
    every tool of the launch's MCP servers beforehand, but those `Limits.disallowed_tools`
    denies (`denied_mcp_tools`).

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


def allowed_mcp_tools(launch: Launch, server: str) -> list[str]:
    """The tools of the MCP server `server` that `launch.allowed_tools` allows (`server_tools`)."""
    return server_tools(launch.allowed_tools, server)


def denied_mcp_tools(launch: Launch, server: str) -> list[str]:
    """The tools of the MCP server `server` that `launch.limits.disallowed_tools` denies (`server_tools`)."""
    return server_tools(launch.limits.disallowed_tools, server)


def server_tools(names: tuple[str, ...], server: str) -> list[str]:
    """The tools of the MCP server `server` among `names`, Claude Code's tool names, by the
    server's own names: `mcp__<server>__<tool>` as `<tool>`; `*` for `mcp__<server>` alone or
    `mcp__<server>__*`, every tool of it."""
    whole, prefix = f"mcp__{server}", f"mcp__{server}__"
    named = ("*" if t == whole else t.removeprefix(prefix) for t in names if t == whole or t.startswith(prefix))
    return list(dict.fromkeys(named))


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
    #: The answer rounds among `rounds`: each resumed the session once flow code answered the
    #: question its agent ended its turn on (`run_checked(going_on=)`).
    answer_rounds: int = 0
    #: How many launch rounds folded into this result reported no cost (an unknown cost; over
    #: folded rounds and hops, theirs summed): 0 when `cost_usd` is what they cost, else they
    #: cost at least `cost_usd`, and how much more is not known (`runs.spend.CostTotal`). A
    #: backend's `run` leaves it 0, and says that its round's cost is not known by `cost_usd`
    #: None; `run_checked` counts each round it launched.
    cost_unknown: int = 0
    #: What the coding agent reported the launch would cost at its list prices, in USD, when it
    #: ran on a flat-rate login (`Backend.metered` False), which charges no money per call: its
    #: list-price estimate, never a cost (`cost_usd` is then 0) and counted by no cap. None on a
    #: metered credential, or when the coding agent reported none (`as_flat_rate`).
    list_price_usd: float | None = None
    #: How the launch's credential is billed: `metered`, charged money for each call, or
    #: `flat-rate`, a login charged no money for a call (`cost_usd` is then 0). None for a launch
    #: whose backend judged nothing (a replayed one, or one its worker never returned), and for
    #: launches folded together that were billed apart (`fold_spend`: a failover from a metered
    #: hop to a flat-rate one, whose `Hop` each holds its own).
    billing: Literal["metered", "flat-rate"] | None = None
    #: Where `billing` came from: `declared`, the credential's table (`Credential.billing`), or
    #: `agent`, what the coding agent tells from the host (`Backend.metered`); None with `billing`.
    billing_from: Literal["declared", "agent"] | None = None

    def bill(self, metered: bool, declared: bool) -> None:
        """Record how the launch is billed (`billing`, `billing_from`), as its credential's table
        declared it (`declared`) or else its coding agent told: on a flat-rate login (`metered`
        False) also `as_flat_rate`."""
        self.billing = "metered" if metered else "flat-rate"
        self.billing_from = "declared" if declared else "agent"
        if not metered:
            self.as_flat_rate()

    def as_flat_rate(self) -> None:
        """Make this the result of a launch on a flat-rate login, which charges no money per
        call (`Backend.metered` False): what the coding agent reported it cost becomes its
        list-price estimate (`list_price_usd`), and its cost, its other models' included, a
        known 0. `charged` in `lean/Contraagent/Backends/Launch.lean` describes the cost."""
        self.list_price_usd = self.cost_usd
        self.cost_usd = 0.0
        self.other_models = {m: o.model_copy(update={"cost_usd": 0.0}) for m, o in self.other_models.items()}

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
            "cost_unknown": self.cost_unknown,
            "list_price_usd": self.list_price_usd,
            "billing": self.billing,
            "billing_from": self.billing_from,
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
            "answer_rounds": self.answer_rounds,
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
