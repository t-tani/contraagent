"""Run one task on a coding-agent backend, failing over on a rate limit.

`AgentRunner` is the `TaskRunner` (`dispatch/queue.py`) for agent tasks: the
queue holds one and calls `.run()` for each dispatched `Task`. Everything
domain-specific comes from a `TaskAdapter` (`execution/adapter.py`); the
runner owns only the generic loop:

    input check -> pick route -> build Launch -> run (validated) -> classify

`RetryingRunner` wraps it with progress-aware retry, so the queue always
sees one terminal `TaskResult` per `Task`.

Both take `cancel(task)` (`WorkQueue.cancel`): the task's launch stops (`stopped_by`), no
later hop, round or attempt of it launches, and its attempt ends `cancelled` unless it
had already succeeded.

Every launch of a task asks the task's spend cap first (`Spend`, its kind's
`max_spend_usd`), which `RetryingRunner` gives each attempt of the task (`spending`): the
walk before each hop, a pool before each member, `run_checked` before each round. Once the
task spent its cap, no later hop, round or attempt launches.

Every launch round of every task also reserves its share of the run spend cap before it
launches (`RunSpend`, the run's `max_run_spend_usd`, which every task of the runner
shares), in `run_checked`, and is settled after it. Once the run spent its cap, no later
hop, round or attempt of any task launches: a task that launched nothing in its attempt is
deferred (`run_spend`), as the queue defers a task that would start then (`deferral`).
`lean/Contraagent/Execution/Runner.lean` describes the walk and the attempts.
"""

from __future__ import annotations

import contextlib
import json
import logging
import math
import random
import secrets
import signal
import sys
import threading
import time
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass, field, replace
from pathlib import Path
from typing import Any

from contraagent._internal.backends import live_processes, notice_hooks, plugin_files
from contraagent._internal.backends.base import Backend, exit_dir, safe_label
from contraagent._internal.backends.credentials import AMBIENT, Credential, Pool
from contraagent._internal.backends.launch import (
    Launch,
    LaunchResult,
    Limits,
    NotReserved,
    RunSpend,
    Spend,
    SpendNotRecorded,
    Stop,
    spend_in_force,
    spending,
)
from contraagent._internal.backends.process import signal_of, stop_requested, stopped_by
from contraagent._internal.contracts import mcp_server
from contraagent._internal.contracts.calls import CallFile, cost_words, told_asks_words, told_words, unanswered
from contraagent._internal.contracts.contract import Paused, answer_prompt, check_input, fold_spend, record_contracts, run_checked
from contraagent._internal.dispatch.interceptors import ResultEnricher, TaskScope, enriched
from contraagent._internal.dispatch.queue import continuing, going_on
from contraagent._internal.dispatch.records import (
    DeferralCause,
    Hop,
    HopConfinement,
    RefusedRequest,
    Rest,
    SafetyStop,
    SkippedHop,
    TokenUsage,
)
from contraagent._internal.dispatch.task import (
    CANCELLED_REASON,
    STOP_ASKED,
    STOP_CANCELLED,
    STOP_DEFERRED,
    STOP_PARTIAL,
    Deferral,
    Task,
    TaskResult,
    kind_name,
)
from contraagent._internal.execution.adapter import TaskAdapter
from contraagent._internal.execution.changes import ChangesEnricher
from contraagent._internal.execution.services import service_environment
from contraagent._internal.platform import envvars, telemetry
from contraagent._internal.platform.commands import commands
from contraagent._internal.routing.kind_config import KindConfig
from contraagent._internal.routing.pool import CredentialPool, pools_of
from contraagent._internal.routing.quota import CredentialRests
from contraagent._internal.routing.router import Route, Router
from contraagent._internal.runs import emitted, failures, layout, notices
from contraagent._internal.runs.files import write_document

_logger = logging.getLogger(__name__)


def _texts(rests: Sequence[Rest]) -> list[str]:
    """Each rest (a skipped hop's) in one line, once each."""
    out: list[str] = []
    for r in rests:
        line = r.text()
        if line not in out:
            out.append(line)
    return out


def _rest_deferral(rests: Sequence[SkippedHop]) -> Deferral:
    """A task deferred because the credential of every hop it could take rests: `rest`,
    with each hop passed over and its rest."""
    return Deferral("; ".join(_texts(rests)), DeferralCause(cause="rest", rests=tuple(rests)))


def _run_spend_deferral(run: RunSpend) -> Deferral:
    """A task deferred because the run spent its run spend cap: `run_spend`."""
    note = run.reached()
    reason = f"the run spent its run spend cap ({note})" if note else "the run spent its run spend cap"
    return Deferral(reason, DeferralCause(cause="run_spend"))


def _quota_rest(rests: Sequence[Rest]) -> bool:
    """Whether one of `rests` is a quota rest, which ends: a task that has no hop left for
    rests that are all refused credentials (`auth_failed`) fails, as nothing will change in
    the run; with a quota rest among them it is deferred."""
    return any(not r.stop for r in rests)


def _rest_stop(rests: Sequence[Rest]) -> str:
    """The stop a resting hop passes a task on as, choosing the hop after it (`Route.takes`):
    `auth_failed` for a refused credential, `rate_limited` for a quota rest."""
    return Stop.RATE_LIMITED.value if _quota_rest(rests) else Stop.AUTH_FAILED.value


def _tried(tried: Mapping[str, str]) -> str:
    """The pool members that did not run, each with why: `a, b rate limited, c refused`."""
    by: dict[str, list[str]] = {}
    for label, why in tried.items():
        by.setdefault(why, []).append(label)
    return ", ".join(f"{', '.join(labels)} {why}" for why, labels in by.items())


def telemetry_line(task: Task, run_id: str, role: str | None) -> str:
    """The telemetry line of `task` (`contraagent._internal.platform.telemetry`), first in every prompt."""
    return telemetry.line(run_id, kind_name(task.kind), task.unit, task.key, role)


#: Failures another hop cannot fix: nothing was launched (an input is off-contract), or the
#: agent ran as another identity than the one chosen. Every other failure moves the task on,
#: to the next hop for its stop (`Route.takes`).
NO_FAILOVER = frozenset({Stop.INVALID_INPUT.value, Stop.CREDENTIAL_MISMATCH.value})


#: The stops after which no fresh attempt follows (`RetryingRunner`).
NOT_RETRIED = frozenset({Stop.REFUSED.value, Stop.INVALID_INPUT.value, Stop.AUTH_FAILED.value, STOP_CANCELLED})


def _fails_over(result: TaskResult) -> bool:
    """A failed launch moves its task to the next hop, unless another hop cannot fix it
    (`NO_FAILOVER`) or a signal from outside ended it (the run is stopping)."""
    if result.ok or result.stop in NO_FAILOVER:
        return False
    return not _signalled(result.launch_result)


def _waiting(result: TaskResult) -> TaskResult:
    """The attempt's result once its last launch ended: with the stop `asked` when its agent ended
    its turn while the task's life held a question whose answer no session was handed
    (`TaskResult.question`, set by `_run_as`), else as it is (`Execution/Runner.lean`'s
    `AttemptResult.waiting`)."""
    return result if result.question is None else replace(result, ok=False, stop=STOP_ASKED)


def _signalled(o: LaunchResult | None) -> int | None:
    """The signal that ended a launch from outside the runner (teardown, an interrupted
    run), or None: a launch the runner stopped itself (`LaunchResult.killed`) has none."""
    return signal_of(o.exit_code) if o is not None and not o.killed else None


@dataclass
class _Kept:
    """What a task whose attempt waits for an answer (`STOP_ASKED`) keeps for its answer round:
    the session its agent ended its turn in (`paused`, with the `backend`, the `route` and the
    `credential` it ran on, and what a later round of it is told, `told`), None when no session
    was kept; where the attempt's walk stood (`walk`); and the snapshots its attempt's enrichers
    took as it began (`snapshots`), so that they see the attempt whole as it ends."""

    session: _Session | None = None
    walk: _Walk | None = None
    snapshots: list[tuple[Any, Any]] = field(default_factory=list)


def _with_services(paused: Paused) -> Paused:
    """`paused`, its answer round given the address of each service its task holds as the
    round starts (`service_environment`): a restart while the task waited gave a new one."""
    held = service_environment()
    if not held:
        return paused
    return replace(
        paused,
        launch=replace(paused.launch, env={**paused.launch.env, **held}),
        session=replace(paused.session, env={**paused.session.env, **held}),
    )


@dataclass(frozen=True)
class _Session:
    """A session kept for its answer round (`_Kept.session`)."""

    backend: Backend
    route: Route | None
    credential: Credential
    paused: Paused
    told: Callable[[], str]

    def discard(self) -> None:
        """Give the session up: its answer round does not launch (`Paused.discard`)."""
        self.paused.discard(self.backend)


@dataclass(frozen=True)
class _Walk:
    """Where the walk of an attempt stood as its agent ended its turn on a question
    (`STOP_ASKED`): what the attempt goes on from once the answer came. The hop it asked on
    (`route`; None for a kind with no router), to which its answer round is pinned, and the stop
    that moved the task there (`walk`, '' when the breaker picked it); its hops so far, the asking
    hop last (`trail`); the spend of all its launches (`spent`) and of those before the asking hop
    (`before`); the hops passed over (`skipped`); what earlier hops said of the task (`reason`);
    the 429s on the hops the breaker picked (`rate_limits`); and the questions whose answer round
    the attempt gave (`given`), which a turn's end no longer waits for (`calls.unanswered`)."""

    route: Route | None
    walk: str
    trail: tuple[Hop, ...]
    spent: LaunchResult | None
    before: LaunchResult | None
    skipped: tuple[SkippedHop, ...]
    reason: str = ""
    rate_limits: int = 0
    given: frozenset[int] = frozenset()


@dataclass(frozen=True)
class _Going:
    """An attempt that goes on once its answer came: the result it stopped `asked` with
    (`waited`), the session it kept for its answer round (None when none was kept) and where its
    walk stood (`walk`)."""

    waited: TaskResult
    session: _Session | None
    walk: _Walk

    @property
    def question(self) -> int:
        return self.waited.question if self.waited.question is not None else 0

    @property
    def prompt(self) -> str:
        """What the answer round says to the session (`answer_prompt`)."""
        return answer_prompt(self.question)

    @property
    def given(self) -> frozenset[int]:
        """The questions whose answer round the attempt gave, this one's included."""
        return self.walk.given | {self.question}


#: How many of the requests its egress refused a hop records (`launches.jsonl` holds 20).
HOP_REFUSED = 5


def _confinement(o: LaunchResult | None) -> HopConfinement | None:
    """How its worker confined a launch, as its hop records it; None for one not confined."""
    record = o.confinement if o is not None else None
    if not record:
        return None
    first = [RefusedRequest.model_validate(r) for r in record.get("first_refused", [])[:HOP_REFUSED]]
    return HopConfinement(
        held=bool(record.get("held")), requests=int(record.get("requests", 0)), refused=int(record.get("refused", 0)), first_refused=first
    )


def _hop(label: str, result: TaskResult, limits: Limits) -> Hop:
    """One launch on one route under `limits`: where it ran, how it ended (its launch's stop:
    `timeout` for a partial result too), its budget and what it spent. Taken before the hops
    after it fold their spend into the attempt's, so each hop holds its own (its rounds,
    and pool members tried on it, included)."""
    o = result.launch_result
    totals = o.usage.totals(o.context_window) if o is not None else None
    # Resident is the attempt's (its first call's), not a hop's.
    hop_usage = TokenUsage.model_validate(totals.model_dump(exclude={"resident"})) if totals is not None else None
    return Hop(
        route=label,
        agent=o.agent if o else "",
        model=o.model if o else "",
        credential=o.credential if o else "",
        worker=o.worker if o else "",
        confinement=_confinement(o),
        stop=o.stop.value if o is not None else result.stop,
        wall_s=round(result.wall_s, 1),  # this hop, pool members tried on it included
        num_turns=o.num_turns if o else None,
        max_turns=limits.max_turns,
        timeout_s=limits.timeout_s,
        cost_usd=o.cost_usd if o else None,
        cost_unknown=o.cost_unknown if o else 0,
        list_price_usd=o.list_price_usd if o else None,
        billing=o.billing if o else None,
        billing_from=o.billing_from if o else None,
        usage=hop_usage,
        other_models=dict(o.other_models) if o is not None else {},
    )


class AgentRunner:
    """One task to completion. Stateless across calls; safe from threads."""

    #: Class-level fallbacks so a stub built without `__init__` still works.
    scopes: Sequence[TaskScope] = ()
    enrichers: Sequence[ResultEnricher] = ()

    def __init__(
        self,
        backends: Backend | Mapping[str, Backend],
        configs: Mapping[str, KindConfig],
        *,
        run_dir: Path | str,
        run_id: str = "",
        adapter: TaskAdapter | None = None,
        routers: Mapping[str, Router] | None = None,
        model: str = "",
        model_failover: bool = False,
        credentials: Mapping[str, Credential] | None = None,
        env: Mapping[str, str] | None = None,
        keep_transcripts: bool = False,
        cwd: Path | str | None = None,
        input_roots: Mapping[str, Path] | None = None,
        scopes: Sequence[TaskScope] = (),
        enrichers: Sequence[ResultEnricher] = (),
        rests: CredentialRests | None = None,
        on_worker: Callable[[str, Backend], Backend] | None = None,
    ):
        """
        `backends`: every coding agent a kind or a route may name, keyed by
        agent name (one `Backend` is shorthand for `{backend.name: backend}`).
        `configs`: one `KindConfig` per kind (`RoutingPlan.configs`).
        `routers`: one failover breaker per kind (`RoutingPlan.routers`). A kind
        with no entry never fails over: a task nobody configured a chain for
        should end on a 429 rather than wander.
        `run_dir` / `run_id`: where streams and records go, and the run the
        launches are attributed to (`Run.agent_runner()` fills both).
        `credentials`: the identities a kind or a route may name, by name
        (`RoutingPlan.credentials`); `ambient` is always there.
        `model`, `model_failover`, `env`: run-wide launch defaults a kind's own
        config outranks.
        `input_roots`: the run's input roots by name (`Pipeline(input_roots=)`), each
        directory absolute: every launch is allowed to read them (`Launch.input_roots`).
        `rests`: the run's credential rests (`CredentialRests`): a hop whose credential rests is
        skipped without a launch, a pool's resting members too, and a task with no hop
        left is deferred, or fails `auth_failed` when every one was refused. Each launch's
        utilization readings are told to it, and each launch refused for its credential.
        `on_worker(worker, backend)`: `backend`'s coding agent, run on the worker of that name, for a
        kind whose config names one (`KindConfig.worker`).
        `scopes` / `enrichers`: wrap each dispatch (`TaskScope`, `ResultEnricher`). The
        task's changes (`TaskAdapter.changes`) are recorded by a built-in enricher that
        runs before them, so theirs see `TaskResult.changes`.
        """
        if isinstance(backends, Backend):
            backends = {backends.name: backends}
        if not backends:
            raise ValueError("AgentRunner needs at least one backend")
        # Resolved per task rather than held as one "current" backend: tasks
        # fan out across threads, and a fallback route varies it per task.
        self.backends: dict[str, Backend] = dict(backends)
        self.configs: Mapping[str, KindConfig] = configs
        self.routers: dict[str, Router] = dict(routers or {})
        self.adapter: TaskAdapter = adapter or TaskAdapter()
        self.run_id = run_id
        self.run_dir: Path = Path(run_dir)
        (self.run_dir / "streams").mkdir(parents=True, exist_ok=True)
        self.model = model
        self.model_failover = model_failover
        self.credentials: dict[str, Credential] = {"ambient": AMBIENT, **(credentials or {})}
        # Pool state is run-wide, like a Router: every worker thread shares it.
        self.pools: dict[str, CredentialPool] = pools_of(self.credentials)
        self.env: dict[str, str] = dict(env or {})
        self.keep_transcripts = keep_transcripts
        self.cwd: Path = Path(cwd) if cwd else Path.cwd()
        self.input_roots: dict[str, Path] = {name: Path(d) for name, d in (input_roots or {}).items()}
        self.scopes = tuple(scopes)
        self.enrichers = tuple(enrichers)
        self.rests = rests
        #: The run's spend and its run spend cap (`RunSpend`), which every launch round of every
        #: task reserves from and is settled with; the run that makes the runner sets it
        #: (`Run.agent_runner`), else it has no cap and records nothing.
        self._run_spend = RunSpend()
        self.on_worker = on_worker
        self._changes = ChangesEnricher(self.adapter.changes, self.cwd, keep=self._keeps_failed_changes)
        self._defined: set[str] = set()
        #: Where a record that cannot be written is reported; the run that makes the runner sets it.
        self._report: failures.RecordFailed | None = None
        # The account each coding agent bills as each credential for a model in a directory, asked once a run.
        self._accounts: dict[tuple[str, str, str, Path], str] = {}
        self._accounts_lock = threading.Lock()
        # (kind, a task call's credential) -> (the kind's router it was made from, its own router).
        self._call_routers: dict[tuple[str, str], tuple[Router | None, Router | None]] = {}
        self._call_routers_lock = threading.Lock()
        # The stop mark of each task running or cancelled, by `Task.id` (`cancel`). A mark that
        # is set stays: a later attempt of the same task is refused too.
        self._stops: dict[str, threading.Event] = {}
        self._stops_lock = threading.Lock()
        # Where the MCP servers of the launches that emit rows or ask go (`_emitting`), made at the first.
        self._mcp_dir: Path | None = None
        self._mcp_dir_lock = threading.Lock()
        # By task id: what a task whose attempt waits for an answer keeps for its answer round.
        self._kept: dict[str, _Kept] = {}
        self._kept_lock = threading.Lock()

    # --- configuration -----------------------------------------------------

    def config(self, task: Task) -> KindConfig:
        """Per-kind config. A kind with none raises: a silent default would be
        a task launched with a budget nobody chose."""
        rc = self.configs.get(task.kind)
        if rc is None:
            raise KeyError(f"no [tasks.{kind_name(task.kind)}] in the config: every kind needs agent/model routing and budgets")
        return replace(rc, credential=task.credential) if task.credential and task.credential != rc.credential else rc

    def _keeps_failed_changes(self, task: Task) -> bool:
        rc = self.configs.get(task.kind)
        return rc is not None and rc.keep_failed_changes

    def router_for(self, task: Task) -> Router | None:
        """The kind's failover breaker; for a task whose call names a credential
        (`Task.credential`), one of the kind and that credential, over the kind's routes each
        on it (`Router.on_credential`), made once a run. None: the task has a single route."""
        router = self.routers.get(task.kind)
        if router is None or not task.credential or all(r.credential == task.credential for r in router.routes):
            return router
        with self._call_routers_lock:
            base, own = self._call_routers.get((task.kind, task.credential), (None, None))
            if base is not router:  # a kind routed again (`Pipeline`) gets a breaker of its new chain
                own = router.on_credential(task.credential)
                own = own if len(own.routes) > 1 else None
                self._call_routers[(task.kind, task.credential)] = (router, own)
            return own

    def backend_for_route(self, task: Task, route: Route | None) -> Backend:
        """The coding agent for this task on `route` (None: the kind's own).

        A route naming an agent with no backend here falls back to the kind's
        backend; a kind naming one falls back to the first backend given. A kind
        on a worker gets that backend's coding agent run on the worker (`on_worker`).
        """
        if route is not None and route.agent in self.backends:
            backend = self.backends[route.agent]
        else:
            named = self.backends.get(self.config(task).agent)
            backend = named if named is not None else next(iter(self.backends.values()))
        worker = self.config(task).worker
        if worker and self.on_worker is not None:
            return self.on_worker(worker, backend)
        return backend

    def launch(
        self, task: Task, route: Route | None = None, backend: Backend | None = None, credential: Credential | None = None
    ) -> Launch:
        """Build the backend launch: role, model, limits, prompt."""
        rc = self.config(task)
        be = backend or self.backend_for_route(task, route)
        role = self.adapter.role(task)
        # Precedence, highest first: the active failover route, the kind's own
        # model, then the run-wide model.
        model = route.model if route is not None and route.model else (rc.model or self.model)
        credential = credential or self.credential_for(task, route)
        plugin_dirs = self.adapter.plugin_dirs(task)
        tools = self.adapter.tools(task)
        settings = rc.settings if rc.settings and Path(rc.settings).exists() else None
        if tools == ():  # a light launch loads no settings: they could only add hooks to a launch with no tools
            settings = None
        bash = commands.bash()
        env = {
            envvars.PYTHON: sys.executable,
            **({envvars.BASH: bash} if bash and bash != "bash" else {}),
            **self.env,
            **self.adapter.env(task),
            **service_environment(),
            envvars.RUN: self.run_id,
            envvars.TASK: task.key,
            envvars.KIND: kind_name(task.kind),
            envvars.UNIT: task.unit,
        }
        prompt = f"{telemetry_line(task, self.run_id, role)}\n\n{self.adapter.prompt(task, be)}"
        return Launch(
            prompt=prompt,
            label=task.key,
            role=role,
            model=model,
            effort=rc.effort,
            fallback_model=self._model_chain(task, route, be),
            settings=settings or (self.adapter.settings_path(task) if tools != () else None),
            mcp_config=self.adapter.mcp_config_path(task),
            tools=tools,
            system_prompt=self.adapter.system_prompt(task),
            exclude_dynamic_sections=rc.exclude_dynamic_sections,
            limits=self.limits(task),
            credential=credential,
            env=env,
            cwd=self._cwd_of(task),
            out_dir=(self.run_dir / layout.OUT).resolve(),
            input_roots=tuple(self.input_roots.values()),
            preamble=task.params.get("preamble"),
            context_files=self.adapter.context_files(task, be),
            plugin_dirs=plugin_dirs,
            stream_path=self.run_dir / layout.stream(task.key) if self.keep_transcripts else None,
            changes=tuple(self.adapter.changes(task)),
            confinement=None if rc.confinement is None else self.adapter.confinement(task, rc.confinement),
        )

    def limits(self, task: Task) -> Limits:
        """The budget of each launch of `task`: its kind's, its `max_turns` grown by
        `max_turns_growth` for each fresh attempt before this one (`Task.attempt`)."""
        kc = self.config(task)
        limits = kc.limits()
        if kc.max_turns_growth == 1 or not task.attempt:
            return limits
        return replace(limits, max_turns=math.ceil(kc.max_turns * kc.max_turns_growth**task.attempt))

    def _cwd_of(self, task: Task) -> Path:
        """The task's working directory: its own (`Task.cwd`), else the runner's."""
        return task.cwd or self.cwd

    def credential_for(self, task: Task, route: Route | None) -> Credential:
        """The identity this task launches as on `route`: the route's, else the kind's.
        An unknown name raises: launching under a different identity is never a fallback."""
        name = self._credential_name(task, route)
        cred = self.credentials.get(name)
        if cred is None:
            raise KeyError(f"no credential {name!r}; known: {', '.join(sorted(self.credentials))}")
        return cred

    def _credential_name(self, task: Task, route: Route | None) -> str:
        return (route.credential if route is not None and route.credential else "") or self.config(task).credential or "ambient"

    def account_of(self, backend: Backend, credential: Credential, model: str) -> str:
        """The account `backend` bills as `credential` for `model` (`Backend.account`), for a
        launch in the runner's `cwd`, asked once a run; '' when it cannot tell."""
        return self._account_in(self.cwd, backend, credential, model)

    def _account_in(self, cwd: Path, backend: Backend, credential: Credential, model: str) -> str:
        """`account_of` for a launch in `cwd`: an agent can read the key it bills from a file
        of its working directory (omp's `.env`)."""
        key = (backend.name, credential.label, model, Path(cwd))
        with self._accounts_lock:
            if key in self._accounts:
                return self._accounts[key]
        try:
            found = backend._account_in(Path(cwd), credential, model)
        except Exception:  # an account that cannot be told only loses the distinction
            found = ""
        with self._accounts_lock:
            return self._accounts.setdefault(key, found)

    def _model_on(self, task: Task, route: Route | None) -> str:
        """The model a launch of this task on `route` runs on (`launch`)."""
        return (route.model if route is not None and route.model else "") or self.config(task).model or self.model

    def _accounts_on(self, task: Task, route: Route | None) -> Callable[[str], str]:
        """`account(credential)` for a launch of this task on `route` (`CredentialRests.rests`)."""
        backend = self.backend_for_route(task, route)
        model = self._model_on(task, route)
        cwd = self._cwd_of(task)

        def account(name: str) -> str:
            cred = self.credentials.get(name)
            return self._account_in(cwd, backend, cred, model) if cred is not None else ""

        return account

    def _rest(self, task: Task, route: Route | None) -> list[Rest]:
        """Why `route`'s credential rests for this task now (`CredentialRests`), judged by the
        readings of the account a launch on it bills; empty when it does not."""
        if self.rests is None:
            return []
        return self.rests.rests(
            self._credential_name(task, route),
            kind_name(task.kind),
            self._accounts_on(task, route),
            self.backend_for_route(task, route).name,
            self._model_on(task, route),
        )

    def _usable(self, task: Task, route: Route, router: Router, skipped: list[SkippedHop], stop: str = "") -> Route | None:
        """`route`, or the first hop after it whose credential does not rest; None when every
        one rests. A hop after a resting one is for `stop`, the stop that moved the task to
        `route`, or for the rest's own (`_rest_stop`). Each hop passed over is added to
        `skipped`: its label and model, and why its credential rests. Stateless for the
        router: a rest is the credential's, not a hop's 429."""
        here: Route | None = route
        while here is not None:
            why = self._rest(task, here)
            if not why:
                return here
            skipped += [r.skipped(router.label_of(here), here.model) for r in why]
            here = router.next_route_after(here, stop or _rest_stop(why))
        return None

    def _passed_over(self, task: Task, skipped: Sequence[SkippedHop]) -> TaskResult:
        """The result of a task that launched nothing, every hop it could take resting:
        deferred when one of the rests is a quota rest, else (its credentials were refused)
        failed `auth_failed`, with the hops it passed over."""
        if _quota_rest(skipped):
            return TaskResult.deferred(task, _rest_deferral(skipped))
        result = self._refuse(task, Stop.AUTH_FAILED, "; ".join(_texts(skipped)))
        return replace(result, skipped_hops=tuple(skipped))

    def run_spent(self) -> Deferral | None:
        """The deferral of every task the queue would start once the run spent its run spend
        cap (`run_spend`), a Python task's too; None while it did not."""
        return _run_spend_deferral(self._run_spend) if self._run_spend.spent_out() else None

    def deferral(self, task: Task) -> Deferral | None:
        """Why this task cannot launch now: the run spent its run spend cap (`run_spend`), or
        every hop it could take, from the one its kind's router picks on, is on a resting
        credential. None when neither holds."""
        spent = self.run_spent()
        if spent is not None:
            return spent
        if self.rests is None:
            return None
        router = self.router_for(task)
        if router is None:
            why = self._rest(task, None)
            return _rest_deferral([SkippedHop(**r.to_dict()) for r in why]) if _quota_rest(why) else None
        route = router.pick(probe=False)  # a look: the task launches nothing here
        if route is None:  # every hop rate limited: the launch says so
            return None
        skipped: list[SkippedHop] = []
        if self._usable(task, route, router, skipped) is not None or not _quota_rest(skipped):
            return None  # a hop to launch on, or only refused credentials: the run fails the task
        return _rest_deferral(skipped)

    def _model_chain(self, task: Task, route: Route | None, backend: Backend) -> str | None:
        """The same-agent remainder to hand the agent's own failover flag, when asked.

        Opt-in per kind or per run: a task silently re-running on another
        model is a change of mind the operator did not ask for, and the
        journal would name a model nobody chose. Cross-agent hops are the
        Router's, and handing those to a same-CLI flag would fail at argv.
        """
        if not backend.drivable_model_chain or route is None:
            return None
        if not (self.model_failover or self.config(task).model_failover):
            return None
        router = self.router_for(task)
        same = router.same_agent_after(route) if router is not None else ()
        return (",".join(r.model for r in same if r.model) or None) if same else None

    # --- execution ---------------------------------------------------------

    def run(self, task: Task) -> TaskResult:
        """Run one task, failing over on a 429 and on any other failure. A launch whose peak context passed its kind's
        `context_warn_pct` is noted (`TaskResult.notes["context_warned"]`). An attempt that did not
        end well ends `cancelled` once its task was cancelled, and is not retryable once the run's
        stop began (`live_processes.launches_refused`): no fresh attempt follows it.

        Brackets the whole dispatch (every failover hop) with every
        `TaskScope`, entered in order and exited in reverse; each
        `ResultEnricher` snapshots once before and enriches once after, the
        built-in one that records the task's changes first.

        An attempt that ends with the stop `asked` is not over: its enrichers do not see it,
        and its session and where its walk stood are kept. Once the answer came, the queue runs
        the task again with that result: the attempt's walk then goes on, its next round pinned
        to the hop it asked on, an answer round of the same session, and its enrichers see it
        whole, from the snapshots taken as it began. When the session cannot go on (its coding agent cannot resume it, its credential
        rests now, or the session was not kept), a fresh session goes on with it, told the
        rows, the questions and the answers of the task's current life, as a fresh hop is; on
        the next hop when that hop's credential rests now.
        """
        waited = going_on()
        kept = self._take_kept(task) if waited is not None else None
        if kept is not None and kept.snapshots:
            snapshots = kept.snapshots
        else:
            snapshots = [(e, e.snapshot(task)) for e in (self._changes, *self.enrichers)]
        mark = self._stop_mark(task)
        # Every attempt of a task shares its spend (`RetryingRunner`); an attempt made on its own has one of its own.
        spend = spend_in_force()
        if spend is None:
            spend = Spend(cap=self.config(task).max_spend_usd)
        if spend.run is None:  # its launch rounds reserve from the run's spend
            spend.run, spend.key = self._run_spend, task.key
        try:
            with contextlib.ExitStack() as stack:
                stack.enter_context(failures.reported_to(self._report))
                stack.enter_context(stopped_by(mark))
                for scope in self.scopes:
                    stack.enter_context(scope(task))
                result = self._run(task, spend, waited, kept)
            if mark.is_set() and not result.ok:  # its launch was stopped, or never started
                result = replace(result, stop=STOP_CANCELLED, reason=CANCELLED_REASON, retryable=False, cause=None)
            elif not result.ok and live_processes.launches_refused():  # the run is stopping: no fresh attempt follows
                result = replace(result, retryable=False)
        finally:
            if not mark.is_set():
                with self._stops_lock:
                    self._stops.pop(task.id, None)
        if result.stop == STOP_ASKED:  # not over: its enrichers see it as it ends
            with self._kept_lock:
                self._kept.setdefault(task.id, _Kept()).snapshots = snapshots
            return result
        self._discard_kept(task)  # a session a launch kept whose attempt did not end there
        return self._ended(task, snapshots, result)

    def _ended(self, task: Task, snapshots: list[tuple[Any, Any]], result: TaskResult) -> TaskResult:
        """The result of an attempt of `task` that ended with `result`: seen by its enrichers,
        from the snapshots they took as it began, and with a note of a launch whose peak context
        passed its kind's `context_warn_pct`."""
        result = enriched(snapshots, task, result)
        o = result.launch_result
        if o is not None and o.context_warned:
            warned = {
                "peak_context": o.peak_context,
                "context_budget": o.context_budget,
                "context_warn_pct": self.config(task).context_warn_pct,
            }
            result = replace(result, notes={**result.notes, "context_warned": warned})
        return result

    def cancel(self, task: Task) -> None:
        """Stop `task` (`WorkQueue.cancel`): the launch it runs stops within a second, through
        `run_process` (a backend that runs its process otherwise may run to its end), and none
        of it launches after; its attempt ends `cancelled`, unless it had already succeeded.
        A round of it that waits to reserve its share of the run spend cap (`RunSpend.reserve`)
        is woken, and launches nothing. From any thread. An attempt that stopped `asked` before
        the cancel came ends through `end_asked`."""
        self._stop_mark(task).set()
        self._run_spend.wake()

    def end_asked(self, task: Task, asked: TaskResult) -> TaskResult:
        """End the attempt of `task` that stopped `asked` (`asked`, the result it stopped with),
        which the queue cancels (`WorkQueue.cancel`): no round of it launches, the session it
        kept for its answer round is discarded, and its result is `cancelled`, with the launches
        of the attempt so far. Its enrichers see it whole, from the snapshots they took as it
        began, as they see any attempt that ends: the built-in one records the task's changes,
        or removes the files of a failed attempt."""
        kept = self._take_kept(task)
        if kept is not None and kept.session is not None:
            kept.session.discard()
        with self._stops_lock:
            self._stops.pop(task.id, None)
        result = replace(asked, ok=False, stop=STOP_CANCELLED, reason=CANCELLED_REASON, retryable=False, cause=None, question=None)
        return self._ended(asked.task, kept.snapshots, result) if kept is not None and kept.snapshots else result

    def _take_kept(self, task: Task) -> _Kept | None:
        """What the task kept for its answer round, taken: no other run of it finds it."""
        with self._kept_lock:
            return self._kept.pop(task.id, None)

    def _keep_session(self, task: Task, session: _Session) -> None:
        """Keep `session` for the task's answer round, in place of one it kept before."""
        with self._kept_lock:
            kept = self._kept.setdefault(task.id, _Kept())
            earlier, kept.session = kept.session, session
        if earlier is not None:
            earlier.discard()

    def _keep_walk(self, task: Task, walk: _Walk) -> None:
        """Keep where the walk of the task's attempt stood as it asked, for its answer round."""
        with self._kept_lock:
            self._kept.setdefault(task.id, _Kept()).walk = walk

    def _discard_kept(self, task: Task) -> None:
        """Give up what the task kept for its answer round: its session is discarded."""
        kept = self._take_kept(task)
        if kept is not None and kept.session is not None:
            kept.session.discard()

    def _discard_sessions(self) -> None:
        """Discard every session kept for an answer round: the run ends, and no task that
        waits for an answer goes on in it (`Run.close`)."""
        with self._kept_lock:
            kept, self._kept = list(self._kept.values()), {}
        for k in kept:
            if k.session is not None:
                k.session.discard()

    def _stop_mark(self, task: Task) -> threading.Event:
        with self._stops_lock:
            return self._stops.setdefault(task.id, threading.Event())

    def _record_contracts(self, task: Task) -> None:
        outs, ins = list(self.adapter.output_contracts(task)), list(self.adapter.input_contracts(task))
        record_contracts(self.run_dir, task, outs, ins, self._cwd_of(task))
        self._record_definition(task)

    def _record_definition(self, task: Task) -> None:
        """Snapshot what defines this kind of task, once per kind per run, to
        `definitions/<kind>.json`: the monitor shows the definition the run actually used."""
        kind = kind_name(task.kind)
        if kind in self._defined:
            return
        self._defined.add(kind)
        path = self.run_dir / layout.entry(layout.DEFINITIONS, layout.file_name(kind))
        try:
            body = {"kind": kind, **(self.adapter.definition(task) or {})}
            path.parent.mkdir(parents=True, exist_ok=True)
            write_document(path, json.dumps(body, default=str))
        except Exception as exc:  # a definition the monitor cannot show must not fail a launch
            failures.reporter()(layout.DEFINITIONS, exc, kind, path)

    def _refuse(self, task: Task, stop: Stop, reason: str) -> TaskResult:
        launch_result = LaunchResult(
            label=task.key,
            agent=self.backend_for_route(task, None).name,
            stop=stop,
            ok=False,
            model=self.model or self.config(task).model,
            credential=self.config(task).credential,
            stderr_tail=reason[:400],
        )
        return TaskResult(task=task, launch_result=launch_result, ok=False, stop=stop.value, reason=reason[:240])

    def _run(self, task: Task, spend: Spend, waited: TaskResult | None = None, kept: _Kept | None = None) -> TaskResult:
        """The attempt of `task`; with `waited`, the `asked` result it goes on from (`going_on`),
        and what it `kept` for its answer round: its walk goes on from where it stood."""
        if waited is None:
            return self._fresh(task, spend)
        walk = kept.walk if kept is not None else None
        if walk is None:  # nothing kept of its walk: its hops and spend go on, on the hop the breaker picks
            walk = _Walk(None, "", tuple(waited.hops), waited.launch_result, None, tuple(waited.skipped_hops))
        going = _Going(waited, kept.session if kept is not None else None, walk)
        router = self.router_for(task)
        return self._alone(task, spend, going) if router is None else self._run_with_failover(task, router, spend, going)

    def _fresh(self, task: Task, spend: Spend) -> TaskResult:
        """The attempt of `task` on fresh sessions: its inputs checked, then a launch on the
        route its router picks, failing over (`_run_with_failover`)."""
        self._record_contracts(task)
        missing = self.adapter.missing_params(task)
        if missing:
            return self._refuse(task, Stop.LAUNCH_FAILED, f"missing required params: {', '.join(missing)}")
        cwd = self._cwd_of(task)
        if task.cwd is not None and not cwd.is_dir():
            # Refused before launch: the directory its call options name is not there.
            return self._refuse(task, Stop.INVALID_INPUT, f"invalid input: working directory {cwd.as_posix()} is not a directory")
        bad: list[str] = []
        for contract in self.adapter.input_contracts(task):
            bad += check_input(contract, cwd)
        if bad:
            # Refused before launch: an input the task would read is off-contract.
            return self._refuse(task, Stop.INVALID_INPUT, f"invalid input: {'; '.join(bad)}")
        router = self.router_for(task)
        if router is None:
            return self._alone(task, spend)
        return self._run_with_failover(task, router, spend)

    def _alone(self, task: Task, spend: Spend, going: _Going | None = None) -> TaskResult:
        """The attempt of `task` whose kind has no router: one launch, on no route. With
        `going`, the attempt goes on once its answer came: the launch is the answer round of the
        session it kept, or a fresh session's (`_launch_on`), after the attempt's launches so far.
        A spend cap that is spent, or a credential that rests, keeps it from launching, as it
        keeps a hop of a walk (`_spent_out`, `_passed_over`; `_unanswered_end`,
        `_answer_passed_over` for an attempt that goes on)."""
        session = going.session if going is not None else None
        if not spend.admits() or spend.run_spent_out():
            if going is None:
                return self._spent_out(task, spend, None, None, [], [])
            return self._unanswered_end(going.waited, session, spend.reached(), going.walk.skipped)
        rest = self._rest(task, None)
        if rest:
            skipped = [SkippedHop(**r.to_dict()) for r in rest]
            return self._passed_over(task, skipped) if going is None else self._answer_passed_over(task, going.waited, session, skipped)
        given = going.given if going is not None else frozenset()
        result, resumed = self._launch_on(task, None, spend, given, session, going.prompt if going is not None else "")
        if result.stop == STOP_DEFERRED:  # nothing launched: the run spent its run spend cap
            return result if going is None else self._unanswered_end(going.waited, None, spend.reached(), going.walk.skipped)
        w = going.walk if going is not None else _Walk(None, "", (), None, None, ())
        o = result.launch_result
        # The asking session's hop goes on in its answer round: its launch holds the session's rounds.
        trail, spent = (list(w.trail[:-1]), w.before) if resumed and o is not None else (list(w.trail), w.spent)
        if o is not None:
            label = Route(o.agent, o.model, o.credential).label(1, 1)
            trail.append(_hop(label, result, self.limits(task)))
            result = replace(result, route=label)
        before = spent
        if o is not None and spent is not None:
            fold_spend(spent, o)  # the attempt's launches before it spent too
        result = replace(
            result,
            launch_result=o if o is not None else spent,
            hops=tuple(trail),
            skipped_hops=w.skipped,
            wall_s=round(sum(h.wall_s for h in trail), 1) if trail else result.wall_s,
        )
        if result.question is not None:
            self._keep_walk(task, _Walk(None, "", tuple(trail), o, before, w.skipped, given=given))
        return _waiting(result)

    def _launch_on(
        self, task: Task, route: Route | None, spend: Spend, given: frozenset[int], session: _Session | None, prompt: str
    ) -> tuple[TaskResult, bool]:
        """One launch of `task`'s attempt on `route`, and whether it was an answer round: that
        of `session`, the session the attempt kept as its agent ended its turn on a question,
        resumed with `prompt`, when it ran on `route` and goes on (`_goes_on`); else a fresh
        session's, told the rows, the questions and the answers of the task's life
        (`_emitting`), the kept session discarded. `given`: the questions whose answer round the
        attempt gave (`_Walk.given`). An answer round on a member of a credential pool that
        answers 429, or whose credential is refused, is one member of the hop's walk of its pool
        (`_run_pooled`), as in any round of the hop: the member cools down or rests, and the
        pool's next member goes on in a fresh session."""
        if session is not None and session.route == route and self._goes_on(task, session, prompt):
            result = self._run_as(task, route, session.credential, spend, session, prompt, given=given)
            pool = self._pool_on(task, route)
            if pool is not None and result.stop in (Stop.RATE_LIMITED, Stop.AUTH_FAILED):
                result = self._run_pooled(task, route, pool, spend, given, ran=(session.credential, result))
            return result, True
        if session is not None:
            session.discard()
            _logger.info(f"[answer] {task.key}: its session cannot go on; a fresh session is told its questions and answers")
        return self._run_once(task, route, spend, given), False

    def _goes_on(self, task: Task, session: _Session, prompt: str) -> bool:
        """Whether `session` goes on in an answer round with `prompt`: its credential does not
        rest (a pool member's may rest while its pool does not) and its coding agent can resume
        it (`Backend.resumed`)."""
        if self.rests is not None and self.rests.rests(
            session.credential.label,
            kind_name(task.kind),
            self._accounts_on(task, session.route),
            session.backend.name,
            self._model_on(task, session.route),
        ):
            return False
        return session.paused.resumes(session.backend, prompt)

    @staticmethod
    def _unanswered_end(waited: TaskResult, session: _Session | None, note: str, skipped: Sequence[SkippedHop]) -> TaskResult:
        """The result of an attempt that goes on once its answer came when the task spent its
        spend cap, or the run its run spend cap, before its next round launched: `waited`, the
        result it asked with, with its hops and the spend of its launches, as `budget`, its
        reason naming the cap; `session`, its answer round's, discarded."""
        if session is not None:
            session.discard()
        reason = "; ".join(r for r in (waited.reason, f"no answer round launches: {note}" if note else "") if r)
        return replace(waited, ok=False, stop=Stop.BUDGET.value, reason=reason, question=None, skipped_hops=tuple(skipped))

    def _answer_passed_over(self, task: Task, waited: TaskResult, session: _Session | None, skipped: Sequence[SkippedHop]) -> TaskResult:
        """The result of an attempt that goes on once its answer came when every hop it could
        take rests: deferred when one of the rests is a quota rest, as a walk that launched
        nothing is; else (its credentials were refused) `waited`, the result it asked with, with
        its hops and its spend, failed `auth_failed`. `session`, its answer round's, discarded."""
        if session is not None:
            session.discard()
        if _quota_rest(skipped):
            return replace(TaskResult.deferred(task, _rest_deferral(skipped)), skipped_hops=tuple(skipped))
        reason = "; ".join(_texts(skipped))[:240]
        return replace(waited, ok=False, stop=Stop.AUTH_FAILED.value, reason=reason, question=None, skipped_hops=tuple(skipped))

    def _spent_out(
        self,
        task: Task,
        spend: Spend,
        last: TaskResult | None,
        ran: tuple[TaskResult, str] | None,
        trail: Sequence[Hop],
        skipped: Sequence[SkippedHop],
    ) -> TaskResult:
        """The attempt's result when the task spent its spend cap before a hop
        (`Spend.admits`), or the run spent its run spend cap (`RunSpend.spent_out`): that of its
        last launch, on the route of that launch; when it launched nothing, `budget` for the
        task's cap, deferred (`run_spend`) for the run's, with the hops it passed over either way
        (`Walk.spentOut`, `Walk.runSpentOut` in `Runner.lean`)."""
        note = spend.reached()
        if last is None:
            if spend.admits():  # the run's cap: the task runs on a resume
                return replace(TaskResult.deferred(task, _run_spend_deferral(self._run_spend)), skipped_hops=tuple(skipped))
            return replace(self._refuse(task, Stop.BUDGET, note), hops=tuple(trail), skipped_hops=tuple(skipped))
        route = trail[-1].route if trail else last.route
        reason = "; ".join(r for r in (last.reason, f"no later hop launches: {note}" if note else "") if r)
        return self._own(replace(last, route=route, reason=reason), ran)

    def _run_with_failover(self, task: Task, router: Router, spend: Spend, going: _Going | None = None) -> TaskResult:
        """Walk `router`'s chain: a 429 moves the shared breaker for every task; any
        other failure (`_fails_over`) moves only this task to the next hop for its stop
        (`Route.takes`). A hop refused for its credential (`auth_failed`) after a hop that
        ran does not end the attempt on its own stop: the attempt ends on the stop of the
        last hop that ran (`_own`). Each hop first asks the task's spend cap and the run's: once
        the task spent its own or the run its run spend cap, the attempt ends (`_spent_out`),
        as it does when the hop's first round finds the run spent out. Once the task was
        cancelled, or the run's stop began (`live_processes.launches_refused`), no later hop
        launches: the attempt ends on its last launch, and with the run stopping no fresh
        attempt follows (`run`).

        With `going`, the attempt goes on once its answer came, and its walk from where it stood
        (`_Walk`): its next round is pinned to the hop it asked on, and is the answer round of
        the session it kept, or a fresh session's when that session cannot go on
        (`_launch_on`). It asks the rests, the spend caps and the breaker as any round of the
        walk does: a hop whose credential rests now is passed over, the attempt going on as a
        fresh session on the next, and the round's 429 or success reaches the breaker. Until
        that round launches, a spent cap ends the attempt on the result it asked with
        (`_unanswered_end`), as does a cancel, and every hop resting defers it
        (`_answer_passed_over`)."""
        w = going.walk if going is not None else _Walk(None, "", (), None, None, ())
        hops = w.rate_limits
        prior_reason = w.reason  # what an earlier hop already said about this task
        pinned = w.route  # this task's own walk after a failure other than a 429, or its answer round's hop
        walk = w.walk  # the stop that moved this task to `pinned`
        trail: list[Hop] = list(w.trail)
        spent: LaunchResult | None = w.spent  # the hops so far: their tokens and cost
        skipped: list[SkippedHop] = list(w.skipped)  # the hops passed over without a launch (a resting credential)
        last: TaskResult | None = None
        ran: tuple[TaskResult, str] | None = None  # the last hop not refused for its credential, and its label
        given = going.given if going is not None else frozenset()
        session = going.session if going is not None else None  # its answer round's, until a round launches
        waited = going.waited if going is not None else None  # the attempt as it asked, until a round launches
        while True:
            if not spend.admits() or spend.run_spent_out():  # the task or the run spent its cap: no later hop launches
                if waited is not None:
                    return self._unanswered_end(waited, session, spend.reached(), skipped)
                return self._spent_out(task, spend, last, ran, trail, skipped)
            if waited is not None and stop_requested():  # cancelled: its answer round does not launch
                if session is not None:
                    session.discard()
                return replace(waited, ok=False, stop=STOP_CANCELLED, reason=CANCELLED_REASON, retryable=False, question=None)
            if last is not None and (stop_requested() or live_processes.launches_refused()):
                return self._own(last, ran)  # cancelled, or the run is stopping: no later hop launches
            route = pinned if pinned is not None else router.pick()
            if route is not None and self.rests is not None:
                seen = len(skipped)
                usable = self._usable(task, route, router, skipped, walk)
                notes = _texts(skipped[seen:])
                if usable is None:
                    if waited is not None:  # every hop rests: deferred, or failed on refused credentials
                        return self._answer_passed_over(task, waited, session, skipped)
                    if last is None:  # nothing launched: deferred, or failed on refused credentials
                        return self._passed_over(task, skipped)
                    reason = "; ".join([prior_reason, *notes] if prior_reason else notes)
                    return self._own(replace(last, reason=reason, skipped_hops=tuple(skipped)), ran)
                if usable != route:
                    prior_reason = "; ".join([prior_reason, *notes] if prior_reason else notes)
                    _logger.info(f"[route] {task.key}: {notes[-1]}; on {router.label_of(usable)}")
                    route = pinned = usable
            if route is None:
                # Every hop refused and the chain is spent: a plain error, not
                # a silent stall.
                if session is not None:
                    session.discard()
                result = self._refuse(task, Stop.RATE_LIMITED, "all hops rate limited")
                return replace(result, reason=f"{kind_name(task.kind)}: all {len(router.routes)} hops rate limited", hops=tuple(trail))
            label = router.label_of(route)
            if not trail and pinned is None and route != router.routes[0]:
                # Not this task's 429: the kind's breaker is still open after another task's.
                _logger.info(f"[route] {task.key}: starting on {label}; {router.label_of(router.routes[0])} rests after a 429")
            started = router.now()
            result, resumed = self._launch_on(task, route, spend, given, session, going.prompt if going is not None else "")
            stopping = live_processes.launches_refused()  # the run's stop began: no later hop
            session = None
            if result.stop == STOP_DEFERRED:  # nothing launched on the hop: the run spent its run spend cap
                if waited is not None:
                    return self._unanswered_end(waited, None, spend.reached(), skipped)
                return self._spent_out(task, spend, last, ran, trail, skipped)
            if resumed and result.launch_result is not None:
                # The asking session's hop goes on in its answer round: its launch holds the session's rounds.
                trail.pop()
                spent = w.before
            waited = None
            trail.append(_hop(label, result, self.limits(task)))
            stopped = self._safety_failover(task, result)  # before the fold: this hop's own
            refused = result.stop == Stop.AUTH_FAILED and ran is not None
            before = spent  # the hops before this one
            # Tokens and cost of the hops before this one belong to the attempt too.
            if result.launch_result is None:
                if spent is not None:  # it launched nothing: the spend of the hops before it stands
                    result = replace(result, launch_result=spent)
            elif refused and spent is not None:
                fold_spend(result.launch_result, spent)  # into the launch of the hop that ran, which the attempt keeps
            else:
                if spent is not None:
                    fold_spend(spent, result.launch_result)
                spent = result.launch_result
            own_reason = result.reason
            asked = result.question  # kept only by an attempt that ends on this launch (`_waiting`)
            # The attempt's time is every hop's, not only the last one's: a model
            # switch after a rate limit still spent the time before it.
            result = last = replace(
                result,
                skipped_hops=tuple(skipped),
                hops=tuple(trail),
                wall_s=round(sum(h.wall_s for h in trail), 1),
                reason=prior_reason or result.reason,
                question=None,
            )
            if not refused and result.stop != Stop.AUTH_FAILED:
                ran = (result, label)
            # A safety stop moves the task to a hop for refusals.
            stop = Stop.REFUSED.value if stopped else result.stop
            if stopped and router.next_route_after(route, stop) is None:
                stopped = []  # the chain is spent: the launch's result stands
            if result.stop != Stop.RATE_LIMITED and not stopping and (_fails_over(result) or stopped):
                nxt_route = router.next_route_after(route, stop)
                if nxt_route is None:
                    return self._own(replace(result, route=label), ran)
                what = (
                    "safeguard refusal"
                    if result.stop == Stop.REFUSED
                    else f"{stopped[0].part} safety stop" + (f" by {stopped[0].model}" if stopped[0].model else "")
                    if stopped
                    else result.stop
                )
                prior_reason = (
                    f"{what} on {label}" + (f" ({own_reason})" if own_reason else "") + f"; failing over to {router.label_of(nxt_route)}"
                )
                _logger.warning(f"[switch] {task.key}: {prior_reason}")
                last = replace(result, reason=prior_reason)
                pinned, walk = nxt_route, stop
                continue
            if result.stop != Stop.RATE_LIMITED:
                if result.ok:  # a launch a signal ended, or one as another credential, says nothing of the route
                    router.succeeded(route, started=started)
                reason = f"{prior_reason}; ran on {label}" if prior_reason else result.reason
                if asked is not None:  # its walk goes on from this hop once the answer came
                    self._keep_walk(task, _Walk(route, walk, tuple(trail), spent, before, tuple(skipped), prior_reason, hops, given))
                return _waiting(replace(result, route=label, reason=reason, question=asked))
            hops += 1
            nxt = router.rate_limited(
                route,
                (
                    result.launch_result.quota_refusal.retry_after_s
                    if result.launch_result is not None and result.launch_result.quota_refusal is not None
                    else None
                ),
                started=started,
            )
            if pinned is not None:
                # On its own walk the task goes on by itself: the breaker moves on a 429 of
                # the hop it is on, and that is not this task's hop.
                nxt_route = router.next_route_after(route, Stop.RATE_LIMITED.value)
                if nxt_route is None:
                    return self._own(replace(result, route=label, reason=f"rate limited on {label}; no hop left after it"), ran)
                prior_reason = f"rate limited on {label}; failing over to {router.label_of(nxt_route)}"
                _logger.warning(f"[switch] {task.key}: {prior_reason}")
                last = replace(result, reason=prior_reason)
                pinned, walk = nxt_route, Stop.RATE_LIMITED.value
                continue
            if not nxt or hops >= len(router.routes):
                reason = f"rate limited on {label} and {nxt}" if nxt else f"rate limited on {label}; no hop left of {len(router.routes)}"
                return replace(result, route=label, reason=reason)
            prior_reason = f"rate limited on {label}; failing over to {nxt}"
            _logger.warning(f"[switch] {task.key}: {prior_reason}")
            last = replace(result, reason=prior_reason)

    @staticmethod
    def _own(result: TaskResult, ran: tuple[TaskResult, str] | None) -> TaskResult:
        """The attempt's result when its chain ends on `result`: the result of `ran`, the
        last hop that ran, when `result` is a hop refused for its credential after it; its
        stop is the attempt's own, and every hop, the spend and the reason stay the attempt's.
        Else `result`."""
        if result.stop != Stop.AUTH_FAILED or ran is None:
            return result
        own, label = ran
        refused = [h.route for h in result.hops if h.stop == Stop.AUTH_FAILED.value]
        note = f"{Stop.AUTH_FAILED.value} on {', '.join(refused)}" if refused else ""
        return replace(
            own,
            hops=result.hops,
            skipped_hops=result.skipped_hops,
            wall_s=result.wall_s,
            route=label,
            reason="; ".join(r for r in (result.reason, note) if r),
        )

    def _safety_failover(self, task: Task, result: TaskResult) -> list[SafetyStop]:
        """The safety stops of `result`'s launch, which ended well, that move it to the next
        hop (its kind's `safety_stop_failover`); an `unread` one, of no known part, moves it
        when any part does. Empty for a launch that failed: it fails over anyway."""
        parts = self.config(task).safety_stop_failover
        o = result.launch_result
        if not parts or not result.ok or o is None:
            return []
        return [s for s in o.safety_stops if s.part in parts or s.part == "unread"]

    def _run_once(self, task: Task, route: Route | None, spend: Spend, given: frozenset[int] = frozenset()) -> TaskResult:
        """One launch on one route; on a pool credential, as many as it takes to find a
        member that is not rate limited (`_run_pooled`). `given`: as `_run_as` takes it."""
        try:
            credential = self.credential_for(task, route)
        except KeyError as exc:
            return self._refuse(task, Stop.LAUNCH_FAILED, str(exc))
        pool = self.pools.get(credential.label) if isinstance(credential, Pool) else None
        if pool is not None:
            return self._run_pooled(task, route, pool, spend, given)
        return self._run_as(task, route, credential, spend, given=given)

    def _pool_on(self, task: Task, route: Route | None) -> CredentialPool | None:
        """The credential pool `task` launches as on `route`; None when its credential is no
        pool, or is unknown."""
        try:
            credential = self.credential_for(task, route)
        except KeyError:
            return None
        return self.pools.get(credential.label) if isinstance(credential, Pool) else None

    def _run_pooled(
        self,
        task: Task,
        route: Route | None,
        pool: CredentialPool,
        spend: Spend,
        given: frozenset[int] = frozenset(),
        ran: tuple[Credential, TaskResult] | None = None,
    ) -> TaskResult:
        """Walk the pool's members on this route: a member that answers 429 cools down, one
        refused for its credential (`auth_failed`) rests on the route for the run, and the
        next one launches at once. With every member cooling or resting the result is the
        last member's, and the route's own failover (the Router) takes over. A member after
        the first launches only while the task's spend cap admits it and the run did not spend
        its run spend cap; a member whose first round finds the run spent out launches nothing
        (`deferred`), and the pool ends on the member before it, if one launched. `ran`: a
        member that launched on the route already, the answer round of the session kept on it
        (`_launch_on`), and its result, from which the walk goes on as from a member it
        launched."""
        tried: dict[str, str] = {}  # each member that launched and did not run: its label, and `rate limited` or `refused`
        last: TaskResult | None = None
        spent = 0.0  # time on members that did not run, counted in the result
        model = self._model_on(task, route)
        # Members resting on their quota or refused on this route are passed over like those that answered 429.
        resting = (
            self.rests.resting_members(
                pool.name, kind_name(task.kind), self._accounts_on(task, route), self.backend_for_route(task, route).name, model
            )
            if self.rests is not None
            else set()
        )
        while True:
            if ran is not None:
                member, last = ran
                ran = None
            else:
                if last is not None and (not spend.admits() or spend.run_spent_out()):  # no other member launches
                    return replace(last, reason="; ".join(r for r in (last.reason, spend.reached()) if r)[:240])
                member = pool.pick(model, exclude=[*tried, *resting])
                if member is None:
                    if last is None:
                        last = self._refuse(task, Stop.RATE_LIMITED, f"every member of pool {pool.name} is cooling down")
                    if tried:
                        reason = (f"pool {pool.name}: {_tried(tried)}" + (f"; {last.reason}" if last.reason else ""))[:240]
                        last = replace(last, reason=reason)
                    return last
                prior = last.launch_result if last is not None else None
                this = self._run_as(task, route, member, spend, given=given)
                if this.stop == STOP_DEFERRED:  # nothing launched: the run spent its run spend cap
                    return this if last is None else replace(last, reason="; ".join(r for r in (last.reason, spend.reached()) if r)[:240])
                last = replace(this, wall_s=this.wall_s + spent)
                if prior is not None and last.launch_result is not None:
                    fold_spend(prior, last.launch_result)  # members that did not run spent tokens too
            if last.stop not in (Stop.RATE_LIMITED, Stop.AUTH_FAILED):
                if tried:
                    note = f"pool {pool.name}: {_tried(tried)}, ran on {member.label}"
                    last = replace(last, reason=f"{note}; {last.reason}" if last.reason else note)
                return last
            if last.stop == Stop.RATE_LIMITED:
                refusal = last.launch_result.quota_refusal if last.launch_result is not None else None
                pool.rate_limited(member, model, refusal.retry_after_s if refusal is not None else None)
                tried[member.label] = "rate limited"
            else:  # `_run_as` rested it on this route
                tried[member.label] = "refused"
            spent = last.wall_s

    def _noticed(self, task: Task, launch: Launch) -> tuple[Launch, Callable[[], str]]:
        """`launch` as a fresh session of `task`'s coding agent, which the task's notices reach
        (`runs.notices`): the session's id, its mark and the task's notices log in its
        environment, contraagent's notice hooks after its plugins and what its prompt tells of
        notices (but in a light launch, which loads no plugin), and the notices sent so far
        after its prompt. With it, what a later round of the session is told: the notices it
        was not handed yet."""
        log = notices.path_of(self.run_dir, task.key).resolve()
        session, mark = f"{task.attempt}.{secrets.token_hex(3)}", secrets.token_hex(4)

        def handed(point: notices.Point) -> str:
            try:
                return notices.words(notices.take(log, session, point), mark)
            except OSError as exc:  # a log that cannot be read or written must not fail the launch
                failures.reporter()(layout.NOTICES, exc, task.key, log)
                return ""

        light = launch.tools == ()  # it loads no hook: only what was sent before it reaches it
        told = [launch.prompt] if light else [launch.prompt, notices.told_of(mark)]
        if words := handed("start"):
            told.append(words)
        launch = replace(
            launch,
            env={**launch.env, envvars.NOTICES: str(log), envvars.SESSION: session, envvars.NOTICE_MARK: mark},
            plugin_dirs=launch.plugin_dirs if light else (*launch.plugin_dirs, str(notice_hooks.PLUGIN)),
            prompt="\n\n".join(told),
        )
        return launch, lambda: handed("resume")

    def _emitting(self, task: Task, launch: Launch) -> Launch:
        """`launch`, a fresh session of `task`'s coding agent (`_noticed`), as one that emits
        the task's rows or asks flow code questions, when its call file says the task does
        (`CallFile.emits`, `CallFile.asks`) and it is no light launch: contraagent's own MCP
        server among its MCP servers, after the others, started for this session and attempt
        (`mcp_server.server_table`), its tools allowed (`Launch.allowed_tools`: `emit`, `ask`
        or both), and after its prompt what the task did so far in its current life, so that
        the new session does none of it again: the rows it emitted (`runs.emitted.told`), the
        latest that fit and where the rest are (`told_words`), and the questions it asked with
        the answers handed to them (`told_asks_words`). Any other launch as it is. The
        servers are written to a file of the task's own in an owner-only temporary directory,
        as `Pipeline(mcp_servers=)` writes them, since another server's arguments may hold a
        secret."""
        path = CallFile.path_of(launch)
        if path is None or launch.tools == ():
            return launch
        try:
            call = CallFile.read(path)
        except (OSError, ValueError):  # the adapter's call file: the launch reports what is wrong with it
            return launch
        if call.emits is None and call.asks is None:
            return launch
        servers = plugin_files.mcp_servers(launch.mcp_config) if launch.mcp_config else {}
        python = launch.env.get(envvars.PYTHON) or sys.executable
        servers[mcp_server.SERVER] = mcp_server.server_table(python, path, launch.env[envvars.SESSION], task.attempt)
        with self._mcp_dir_lock:
            if self._mcp_dir is None:
                self._mcp_dir = exit_dir("mcp-")
            config = self._mcp_dir / f"{safe_label(task.key)}.emit.mcp.json"
        plugin_files.write_mcp_servers(config, servers)
        allowed = [mcp_server.EMIT_TOOL] if call.emits is not None else []
        told: list[str] = []
        if call.emits is not None:
            log = Path(call.emits.log)
            try:
                told.append(told_words(emitted.told(log)))
            except OSError as exc:  # a log that cannot be read must not fail the launch
                failures.reporter()(layout.EMITTED, exc, task.key, log)
        if call.asks is not None:
            allowed.append(mcp_server.ASK_TOOL)
            log = Path(call.asks.log)
            try:
                asked = emitted.told_asks(log)
                answers = notices.told_answers(call.asks.notices, asked[0].life) if asked else []
                told.append(told_asks_words(asked, answers))
            except OSError as exc:  # a log that cannot be read must not fail the launch
                failures.reporter()(layout.EMITTED, exc, task.key, log)
        words = "\n\n".join(w for w in told if w)
        return replace(
            launch,
            mcp_config=str(config),
            allowed_tools=(*launch.allowed_tools, *allowed),
            prompt=f"{launch.prompt}\n\n{words}" if words else launch.prompt,
        )

    def _run_as(
        self,
        task: Task,
        route: Route | None,
        credential: Credential,
        spend: Spend,
        session: _Session | None = None,
        prompt: str = "",
        *,
        given: frozenset[int] = frozenset(),
    ) -> TaskResult:
        """One launch on one route as one credential. `ok`/`stop` come straight from the
        backend's `LaunchResult`, but for a launch stopped on one of its kind's `partial_on`
        whose outputs passed every check (`CheckedLaunch.partial`): ok, stop `partial`, its
        reason the launch's stop (`timeout`, `stalled`). A domain's own progress verdict is a
        `ResultEnricher`'s job. When its first round reserves nothing of the run spend cap
        (`NotReserved`), nothing launched: the result is deferred (`run_spend`); when that
        round's reservation could not be written to the run's spend log (`SpendNotRecorded`),
        it is `launch_failed`. A later round that a spend cap or the spend log kept back ends
        the launch on the rounds that ran, its reason saying why (`no later round launches:
        ...`, `CheckedLaunch.unlaunched`). With `session`, the launch is that session's answer
        round, resumed with `prompt` (`_launch_on`). A launch whose agent ended its turn while the
        task's life held a question whose answer no session was handed, but for those in `given`
        (`_unanswered`), keeps its session for its answer round (`_keep_session`)."""
        paused = _with_services(session.paused) if session is not None else None
        if session is None or paused is None:
            backend = self.backend_for_route(task, route)
            launch, told = self._noticed(task, self.launch(task, route, backend, credential))
            launch = self._emitting(task, launch)
        else:
            backend, launch, told = session.backend, paused.launch, session.told
        asks = self._asks(launch)
        contracts = self.adapter.output_contracts(task)
        # With declared outputs the launch is resumed until every one holds,
        # or the kind's `max_corrections` are spent (then INVALID_OUTPUT, not ok).
        kc = self.config(task)
        try:
            checked = run_checked(
                backend,
                launch,
                contracts,
                kc.max_corrections,
                partial_on=kc.partial_stops,
                max_continuations=kc.max_continuations,
                spend=spend,
                told=told,
                cost_words=cost_words,
                asked=(lambda: self._unanswered(launch, given)) if asks else None,
                going_on=paused,
                prompt=prompt,
            )
        except NotReserved:
            return TaskResult.deferred(task, _run_spend_deferral(self._run_spend))
        except SpendNotRecorded as exc:
            return TaskResult.launch_failed(task, f"the run's spend log could not be written: {exc}"[:240])
        launch_result = checked.result
        if checked.paused is not None:  # its attempt goes on in this session once the answer comes
            self._keep_session(task, _Session(backend, route, credential, checked.paused, told))
        max_corrections = kc.max_corrections if contracts else None
        for i, reading in enumerate(launch_result.quota):  # whose account each quota reading is
            reading = launch_result.quota[i] = reading.model_copy(
                update={
                    "credential": reading.credential or launch_result.credential or credential.label,
                    "account": reading.account or self._account_in(Path(launch.cwd), backend, credential, launch.model),
                }
            )
            if self.rests is not None:
                self.rests.observe(reading)
        if launch_result.stop == Stop.AUTH_FAILED and self.rests is not None:
            # Refused for its credential: every later launch there would be refused too.
            rest = self.rests.refuse(credential.label, backend.name, launch.model)
            if rest is not None:
                _logger.warning(f"[rest] {rest.text()}; no task of this run launches there again")
        launch_result.context_budget = launch.limits.context_budget
        launch_result.context_warned = launch_result.context_warned or launch.limits.context_warned(launch_result.peak_context)
        reason = (launch_result.stderr_tail or "")[-200:].strip()
        # A launch the task's spend cap, or the run's, stopped says so: its cost cap was what was left.
        reached = (spend.reached() if launch_result.stop is Stop.BUDGET else "") or launch.limits.reached(launch_result)
        if reached:
            reason = f"{reached}: {reason}" if reason else reached
        if launch_result.stop == Stop.INVALID_OUTPUT and launch_result.round_errors:
            reason = "; ".join(launch_result.round_errors[-1])[:240]
        if launch_result.stop == Stop.REFUSED and launch_result.result_text:
            # A refusal is reported as the API error text in the result line,
            # not on stderr.
            reason = launch_result.result_text.strip()[:240]
        if checked.unlaunched:  # a spend cap, or the spend log, kept the session's next round back
            reason = "; ".join(r for r in (reason, f"no later round launches: {checked.unlaunched}") if r)
        # A signal-terminated process (exit code 128+N) is almost always
        # external (teardown, an interrupted run), not the task's own logic.
        sig = _signalled(launch_result)
        if sig is not None and not checked.partial:
            note = f"terminated by {signal.Signals(sig).name}"
            reason = f"{note}: {reason}" if reason else note
        # A backend that ran the hop in a copy of the working directory writes back its changes now,
        # the hop's verdict known; a change it cannot write back fails a hop that went well.
        unsettled = backend.settle(launch, checked.partial or launch_result.ok or kc.keep_failed_changes)
        if unsettled and (checked.partial or launch_result.ok):
            return TaskResult(
                task=task,
                launch_result=launch_result,
                ok=False,
                wall_s=launch_result.wall_s,
                stop=Stop.ERROR.value,
                reason=unsettled[:240],
                rounds=launch_result.rounds,
                round_errors=tuple(tuple(errors) for errors in launch_result.round_errors),
                max_corrections=max_corrections,
            )
        if checked.partial:
            # Stopped for its time, and what it wrote passed every check: kept, as a partial result.
            return TaskResult(
                task=task,
                launch_result=launch_result,
                ok=True,
                wall_s=launch_result.wall_s,
                stop=STOP_PARTIAL,
                reason=launch_result.stop.value,
                rounds=launch_result.rounds,
                round_errors=tuple(tuple(errors) for errors in launch_result.round_errors),
                max_corrections=max_corrections,
            )
        return TaskResult(
            task=task,
            launch_result=launch_result,
            ok=launch_result.ok,
            wall_s=launch_result.wall_s,
            stop=launch_result.stop.value,
            reason=reason,
            rounds=launch_result.rounds,
            round_errors=tuple(tuple(errors) for errors in launch_result.round_errors),
            max_corrections=max_corrections,
            retryable=launch_result.retryable,
            question=checked.asked,
        )

    @staticmethod
    def _asks(launch: Launch) -> bool:
        """Whether the agent of `launch` may ask flow code questions: its `ask` tool is allowed
        (`_emitting`). Only then does the runner look for a question with no answer as the agent
        ends its turn (`_unanswered`), and keep its session resumable."""
        return mcp_server.ASK_TOOL in launch.allowed_tools

    @staticmethod
    def _unanswered(launch: Launch, given: frozenset[int]) -> int | None:
        """As the agent of `launch` ended its turn: the first question of its task's current life
        of emitted rows, whichever session asked it, whose answer no session of the life was
        handed, but for those in `given`, the questions whose answer round the attempt gave
        (`calls.unanswered`). None when there is none, or when its call file cannot be read."""
        path = CallFile.path_of(launch)
        if path is None:
            return None
        try:
            call = CallFile.read(path)
        except (OSError, ValueError):
            return None
        return unanswered(call, given)


def backoff_s(base: float, attempt: int) -> float:
    """The wait before the attempt after `attempt` (from 0): up to `base` seconds, doubled per
    attempt, with full jitter, so tasks that failed together do not all retry together."""
    return random.uniform(0, base * 2**attempt)


class RetryingRunner:
    """Wraps an `AgentRunner` so the queue sees one terminal `TaskResult` per `Task`.

    A failure *without* progress gets a fresh attempt, after full-jitter exponential
    backoff, up to the kind's `KindConfig.retries` of them after the first (`retries=2`:
    3 attempts at most); a safeguard refusal is not
    retried (the hop walk already tried every route), nor a task refused for its credential
    (`auth_failed`: the credential rests for the run), nor one stopped on its turn cap when
    its kind gives the next attempt no more turns (`max_turns` with `max_turns_growth` 1: the
    same budget stops it in the same place), nor a result that is not retryable
    (`TaskResult.retryable`: a command the operating system refused to start, or an attempt
    that ended once the run's stop began, `AgentRunner.run`), nor one after which the task
    spent its spend cap (`max_spend_usd`): every attempt of a task shares one `Spend`
    (`spending`), nor one after which the run spent its run spend cap
    (`max_run_spend_usd`). This sits beside the queue's own `retry_on`, which covers a launch
    that never ran.

    An attempt that ends with the stop `asked` is no end: no fresh attempt follows it, nothing of
    it is recorded, and its result goes to the queue, which holds the task until its answer
    comes. The queue then runs the task again with that result: the attempt goes on, as the
    runner's `run` of the same attempt (`Task.attempt`), and the attempts after it are those
    that would have followed it; the task's `Spend` and notes go on.

    `max_concurrent_overrides` sizes a per-kind budget for one queue without
    mutating the shared `AgentRunner`. `on_attempt` sees the result of every attempt that a
    fresh attempt follows, as it follows, so a retried-then-completed task still leaves its full
    trail in the journal; the result `run` returns is its caller's to record (`Run.queue`'s
    queue journals it as it ends the task, so the journal holds the tasks' rows in the order the
    queue ended them). `on_exhausted` is told when the last attempt also failed.
    """

    #: The wait before a fresh attempt (`backoff_s`).
    backoff: Callable[[float, int], float] = staticmethod(backoff_s)

    def __init__(
        self,
        runner: AgentRunner,
        max_concurrent_overrides: dict[str, Any] | None = None,
        on_attempt: Callable[[TaskResult], None] | None = None,
        on_exhausted: Callable[[Task, TaskResult], None] | None = None,
    ):
        self._runner = runner
        self._overrides = max_concurrent_overrides or {}
        self._on_attempt = on_attempt
        self._on_exhausted = on_exhausted
        # By task id: the `Spend` and the notes of a task whose attempt waits for its answer.
        self._waiting: dict[str, tuple[Spend, dict[str, Any]]] = {}
        self._waiting_lock = threading.Lock()

    def config(self, task: Task) -> KindConfig:
        rc = self._runner.config(task)
        override = self._overrides.get(task.kind)
        return replace(rc, max_concurrent=override) if override is not None else rc

    def deferral(self, task: Task) -> Deferral | None:
        return self._runner.deferral(task)

    def run_spent(self) -> Deferral | None:
        """The deferral of every task the queue would start once the run spent its run spend
        cap, a Python task's too (`AgentRunner.run_spent`); None while it did not."""
        return self._runner.run_spent()

    def cancel(self, task: Task) -> None:
        """Stop `task` (`AgentRunner.cancel`): no fresh attempt follows."""
        self._runner.cancel(task)

    def end_asked(self, task: Task, asked: TaskResult) -> TaskResult:
        """End the attempt of `task` that stopped `asked` (`AgentRunner.end_asked`): no fresh
        attempt follows, and what the task kept for its answer round is given up."""
        with self._waiting_lock:
            self._waiting.pop(task.id, None)
        return self._runner.end_asked(task, asked)

    def run(self, task: Task) -> TaskResult:
        rc = self._runner.config(task)
        attempts = 1 + max(0, rc.retries)
        last: TaskResult | None = None
        waited = going_on()  # the attempt that goes on, once its answer came
        with self._waiting_lock:
            kept = self._waiting.pop(task.id, None) if waited is not None else None
        # Every attempt's launches together, the run's added by the runner; every attempt's notes.
        spend, notes = kept if kept is not None else (Spend(cap=rc.max_spend_usd), {})
        first = waited.task.attempt if waited is not None else 0
        for attempt in range(first, max(attempts, first + 1)):
            task = replace(task, attempt=attempt)
            with spending(spend), continuing(waited if attempt == first else None):
                last = self._runner.run(task)
            if last.stop == STOP_ASKED:  # no end: it goes on once its answer comes (`going_on`)
                notes.update(last.notes)
                with self._waiting_lock:
                    self._waiting[task.id] = (spend, notes)
                return replace(last, notes=dict(notes))
            same_cap = last.stop == Stop.MAX_TURNS and rc.max_turns_growth == 1
            again = not (last.ok or last.stop in NOT_RETRIED or same_cap or not last.retryable) and attempt + 1 < attempts
            if not spend.admits() or spend.run_spent_out():  # the task or the run spent its cap: no fresh attempt follows
                note = spend.reached()
                if again and last.stop != STOP_DEFERRED and note not in last.reason:  # the cap is why none follows
                    last = replace(last, reason="; ".join(r for r in (last.reason, f"no fresh attempt follows: {note}") if r))
                last = replace(last, retryable=False)
            notes.update(last.notes)
            last = replace(last, notes=dict(notes))
            if last.stop == STOP_DEFERRED:  # nothing launched: not an attempt, nothing to journal
                return last
            # A refusal was already tried on every route; an off-contract input is the same
            # file on the next attempt; a refused credential rests for the run; the same turn
            # cap stops the same work again. None is worth another launch.
            if last.ok or last.stop in NOT_RETRIED or same_cap or not last.retryable or attempt + 1 >= attempts:
                break
            # A fresh attempt follows: this one is recorded here. The one returned is its
            # caller's to record (the queue journals it as it ends the task, `Run.queue`).
            if self._on_attempt is not None:
                try:
                    self._on_attempt(last)
                except Exception:  # a journal write must never turn into
                    # "the launch failed", which the queue would retry and re-run a
                    # completed task.
                    _logger.warning("[error] %s: on_attempt raised; the attempt's result stands", task.key, exc_info=True)
            time.sleep(self.backoff(rc.retry_backoff_base, attempt))
        assert last is not None
        if not last.ok and last.stop != STOP_CANCELLED and self._on_exhausted is not None:
            self._on_exhausted(task, last)
        return last
