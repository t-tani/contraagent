"""The `Backend` interface: one headless coding-agent CLI behind argv, env and `run`.

`Backend.run` is one template for every CLI: prepare the launch, check the binary, take
the readings the agent offers before a launch (`usage_reading`), run the process while
its reader (`fold`, an `EventFold` of `wire.py`) reads every line as it arrives and a
`LimitsWatch` ends it on the budgets the CLI cannot enforce, fold what was read into a
`LaunchResult`, stamp it (argv, credential, start, wall time, CLI version, context
window), take a second look at stderr (`reclassify`) and check the credential the agent
reports (`attest`). A backend supplies its argv, env and reader; one that does not drive
a plain process (the omp RPC exchange) overrides `exchange` alone. A backend that plays
replies instead of running a CLI (`contraagent.testing.StubAgent`) overrides `run`.
"""

from __future__ import annotations

import abc
import atexit
import dataclasses
import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse
from collections.abc import Callable
from pathlib import Path
from types import ModuleType
from typing import Any, Protocol

from contraagent._internal.backends.credentials import Ambient, Credential, CredentialBinding, CredentialError, OAuthToken, Subscription
from contraagent._internal.backends.launch import Launch, LaunchResult, Login, Needs, Stop
from contraagent._internal.backends.process import (
    LaunchError,
    NotStarted,
    Sink,
    SpawnRefused,
    confined_state,
    run_process,
    write_launch_marker,
)
from contraagent._internal.backends.refusal import Signals, quota_refusal
from contraagent._internal.backends.wire import EventFold, LimitsWatch
from contraagent._internal.dispatch.records import QuotaReading
from contraagent._internal.platform import beneath
from contraagent._internal.platform.commands import commands
from contraagent._internal.runs.times import now_iso

#: Variables that tie a process to a Claude Code session that started contraagent
#: (a coding agent running the pipeline): its id, its messaging socket and token.
#: Left in place, a task agent joins that session (a Claude child uses no tools
#: and returns raw tool-call text as its body, observed live). Removed from every launch.
PARENT_SESSION_ENV = (
    "CLAUDE_CODE_SESSION_ID",
    "CLAUDE_CODE_BRIDGE_SESSION_ID",
    "CLAUDE_CODE_CHILD_SESSION",
    "CLAUDE_CODE_SESSION_ATTENDED",
    "CLAUDE_CODE_MESSAGING_SOCKET",
    "CLAUDE_CODE_MESSAGING_TOKEN",
    "CLAUDE_CODE_ENTRYPOINT",
    "CLAUDE_CODE_EXECPATH",
    "CLAUDECODE",
    "CLAUDE_EFFORT",
    "AI_AGENT",
    "CLAUDE_PID",
)

#: The folder of a confined launch's state directory that holds the files its backend makes
#: for it (`Backend.scratch`).
CONFINED_SCRATCH = ".contraagent"

#: The directories of programs that a confined launch's `PATH` names after its coding agent's:
#: each is under a system directory that a worker shows read-only.
SYSTEM_PATH = ("/usr/local/bin", "/usr/bin", "/bin")


@dataclasses.dataclass(frozen=True)
class Installed:
    """Where a coding agent's program is on this host, as a confined launch needs it shown
    (`installed`): the files and directories (`paths`), and the directories its `PATH` names."""

    paths: tuple[str, ...] = ()
    path: tuple[str, ...] = ()

    def env(self) -> tuple[tuple[str, str], ...]:
        """The `PATH` of a confined launch: the program's directories, then the system's."""
        return (("PATH", os.pathsep.join(dict.fromkeys((*self.path, *SYSTEM_PATH)))),)


def _interpreter(script: Path, path: str | None) -> Path | None:
    """The program a script's `#!` line names, found on `path` for `#!/usr/bin/env <name>`;
    None for a file that is no script, or a program not found."""
    try:
        with open(script, "rb") as f:
            line = f.readline(256)
    except OSError:
        return None
    if not line.startswith(b"#!"):
        return None
    words = line[2:].decode(errors="replace").split()
    if not words:
        return None
    if Path(words[0]).name == "env":
        name = next((w for w in words[1:] if not w.startswith("-")), None)
        found = shutil.which(name, path=path) if name else None
        return Path(found) if found else None
    return Path(words[0])


def url_names(url: Callable[[], str]) -> tuple[str, ...]:
    """The name of the host the URL `url()` gives, as a confined launch's egress lists it: with
    its port (`name:port`) when the URL names one, so the egress lets that port through; none
    when the URL cannot be read on this host (an `env:` one it does not set) or names no host."""
    try:
        parts = urllib.parse.urlsplit(url())
        host, port = parts.hostname, parts.port
    except (CredentialError, ValueError):
        return ()
    if not host:
        return ()
    return (f"{host}:{port}",) if port is not None else (host,)


def installed(binary: str, path: str | None) -> Installed:
    """Where `binary` is installed on this host, found on `path` as a launch finds it: the file
    found under its name (`~/.local/bin/claude`) and the file it leads to; for a script, the
    package it is part of (the nearest directory above it with a `package.json`, as npm
    installs one) and the program its `#!` line names (`node`). Nothing when it is not found:
    a host that does not have it shows nothing of it."""
    found = shutil.which(binary, path=path) if not os.path.isabs(binary) else binary
    if not found or not os.path.exists(found):
        return Installed()
    named = Path(os.path.abspath(found))
    real = Path(os.path.realpath(named))
    paths = [str(named), str(real)]
    dirs = [str(named.parent)]
    interpreter = _interpreter(real, path)
    if interpreter is not None:
        package = next((d for d in real.parents if (d / "package.json").is_file()), None)
        if package is not None:
            paths.append(str(package))
        run = Path(os.path.realpath(interpreter))
        paths += [str(interpreter), str(run)]
        dirs.append(str(interpreter.parent))
    return Installed(tuple(dict.fromkeys(paths)), tuple(dict.fromkeys(dirs)))


def temp_root() -> Path:
    """This user's directory for temporary files, `<temp dir>/contraagent-<uid>` (the temp dir
    is `tempfile.gettempdir()`: `$TMPDIR` or `/tmp`): every temporary directory contraagent
    makes goes there, never in the temporary directory itself.

    It is owner-only (0700), opened without following a symlink, and refused when it is a
    symlink, not a directory, or another user's; one of ours that others can reach is made
    owner-only again. A refusal is a `PermissionError` naming the path."""
    tmp = Path(tempfile.gettempdir())
    if sys.platform == "win32":  # no uids; the temp dir is the user's own (%TEMP%)
        root = tmp / "contraagent"
        root.mkdir(exist_ok=True)
        return root
    uid = os.getuid()
    return _own_dir(tmp / f"contraagent-{uid}", uid)


def _own_dir(path: Path, uid: int) -> Path:
    """Make or check this user's directory (0700): never through a symlink, never another user's."""
    assert sys.platform != "win32"
    try:
        os.mkdir(path, 0o700)
    except FileExistsError:
        pass
    try:
        fd = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    except OSError as exc:
        raise PermissionError(f"refusing {path}: a symlink or not a directory ({exc.strerror})") from exc
    try:
        st = os.fstat(fd)
        if st.st_uid != uid:
            raise PermissionError(f"refusing {path}: owned by uid {st.st_uid}, not {uid}")
        if stat.S_IMODE(st.st_mode) != 0o700:
            os.fchmod(fd, 0o700)
    finally:
        os.close(fd)
    return path


def temp_dir(prefix: str) -> Path:
    """A new owner-only directory under `temp_root()` named `<prefix><random>`; the caller removes it."""
    return Path(tempfile.mkdtemp(prefix=prefix, dir=temp_root()))


#: The directories `exit_dir` made, with the pid that made them: a forked child removes none of its parent's.
_exit_dirs: list[tuple[int, Path]] = []
_exit_dirs_lock = threading.Lock()
_exit_registered = False


def exit_dir(prefix: str, parent: Path | None = None) -> Path:
    """A new owner-only directory named `<prefix><random>`, in `parent` (default `temp_root()`),
    that this process removes as it ends (`remove_exit_dirs`): at the interpreter's exit, and
    before a SIGTERM ends it by its default action, where no `atexit` runs. For what a secret
    may be written to: it outlives no process that can remove it."""
    global _exit_registered
    path = Path(tempfile.mkdtemp(prefix=prefix, dir=parent or temp_root()))
    with _exit_dirs_lock:
        if not _exit_registered:
            atexit.register(remove_exit_dirs)
            _exit_registered = True
        _exit_dirs.append((os.getpid(), path))
    return path


def remove_exit_dirs() -> None:
    """Remove every directory `exit_dir` made in this process. Never raises."""
    with _exit_dirs_lock:
        ours = [path for pid, path in _exit_dirs if pid == os.getpid()]
        _exit_dirs.clear()
    for path in ours:
        shutil.rmtree(path, ignore_errors=True)


def safe_label(label: str) -> str:
    """A launch label as one path component: anything but letters, digits and `-_.` replaced by `_`."""
    return "".join(ch if ch.isalnum() or ch in "-_." else "_" for ch in label) or "launch"


#: Where a pipeline author reads which tools and patterns each coding agent can deny
#: (`Backend.tool_deny_problem`).
DENY_POINTER = "(contraagent docs agents, What each one does)"


class ModelChains(Protocol):
    """What `Backend.model_chains` reports: an agent's own model-level failover
    configuration, as far as a preflight needs to describe it."""

    def describe(self, model: str) -> str:
        """One line saying what the agent does after `model` is refused, and where that is set."""
        ...


class Backend(abc.ABC):
    """One headless CLI. Subclasses define argv, env, and how to run."""

    name: str = ""
    binary: str = ""
    # True when this agent can retry a different model inside one launch —
    # model-level failover, a different axis from the Router's agent-level
    # one. The two compose rather than compete: the agent exhausts its own
    # models first, and only a refusal that survives reaches the Router.
    native_model_chain: bool = False
    # True when `native_model_chain` can be driven per launch, which is
    # what decides whether the caller fills it in. Claude Code takes
    # --fallback-model on argv, so yes. omp's equivalent
    # (retry.fallbackChains, default on) lives in its own config file and
    # is the operator's to set, so the caller reads and reports it
    # instead of writing it.
    drivable_model_chain: bool = False
    # True when this agent needs the task's role file (`agents/<role>.md`)
    # inlined into the prompt/context files rather than resolved via its own
    # --agent flag. Only omp today: it has no named-agent mechanism of its
    # own, so the caller attaches the file directly.
    needs_inline_role_file: bool = False
    # True when this agent runs a light launch as asked: `Launch.tools == ()` turns
    # every tool off, `Launch.system_prompt` replaces its own system prompt, and it
    # loads no settings, skills or MCP servers it was not given. A kind declared with
    # `agent_task(tools=())` is refused on an agent without it (routing).
    light_launch: bool = False
    # True when the cost a resumed launch reports (`LaunchResult.cost_usd`) is the
    # session's so far, the earlier launches of the session included, not that launch's
    # alone. A correction round resumes the session, so its cost replaces the rounds' total
    # rather than adding to it (`contracts.fold_spend`). Measured per CLI: Claude Code's
    # `total_cost_usd` is the session's; omp reports each launch's own.
    cost_is_session_total: bool = False
    # The reasoning-depth values this CLI accepts for `Launch.effort`, read off
    # the installed CLI rather than guessed (`claude --help | grep effort`,
    # `omp --help | grep thinking`). The vocabularies differ, so a value valid
    # for one aborts the other; re-check after a CLI upgrade. None: not checked.
    effort_levels: tuple[str, ...] | None = None
    #: The module that reads this agent's wire (`<agent>/wire.py`): the monitor renders its
    #: stream files with that module's `normalize_event` (`streams.py`). None: no stream format.
    wire: ModuleType | None = None
    #: True when a line of its stream that is not JSON is the agent's own plain-text narration
    #: (omp's text mode), rendered with the wire's `normalize_text_line`.
    plaintext_stream: bool = False
    #: How this agent's wire words a refusal; `reclassify` reads stderr with it.
    signals: Signals = Signals(stderr_stops=frozenset())
    #: The `Limits` fields this agent leaves to the wrapper (`LimitsWatch`): `context_budget`,
    #: `max_budget_usd`, `max_turns`. The others it is given on its command line or has none of.
    watched_limits: frozenset[str] = frozenset()
    #: Whether the coding agent reports what a launch cost (`LaunchResult.cost_usd`). Under a
    #: spend cap (`max_spend_usd`) or a run spend cap (`max_run_spend_usd`), a route of one that
    #: does not (codex, agy) on a metered credential (`metered`) is refused before anything
    #: launches, and so is a metered route on which it reports a cost of 0 for every call
    #: (`zero_cost_problem`): none of their launches' costs could be counted. On a flat-rate
    #: login a launch costs 0, whatever the coding agent reports. One that reports a cost may still report none for one launch (an
    #: unknown cost): a launch that was killed or crashed, that ran a model with no price, or
    #: whose subagents' spend the wire does not show. A spend cap charges such a launch the
    #: cost cap it ran under, and a run spend cap its reservation.
    reports_cost: bool = True
    #: A plugin's rendered hooks file (`contraagent plugin render`) whose Stop hooks this agent
    #: runs as Claude Code does: one that exits 2 sends its words back and the agent continues
    #: in the same session. None: a stop hook does not continue this agent's session.
    stop_hooks_file: str | None = None
    #: How long the agent may take to list its models (`read_models`), in seconds.
    catalogue_timeout_s: float = 30.0

    def __init__(self, binary: str = "", base_env: dict[str, str] | None = None):
        if binary:
            self.binary = binary
        self._base_env = dict(os.environ if base_env is None else base_env)

    def base_path(self) -> str | None:
        """PATH the child binary is resolved against."""
        return self._base_env.get("PATH")

    @classmethod
    def tool_deny_problem(cls, denied: tuple[str, ...]) -> str | None:
        """Why this coding agent cannot keep a launch from the tools `denied`
        (`Limits.disallowed_tools`, Claude Code's names and patterns: `WebFetch`,
        `Bash(rm:*)`), or None when it can. The routing check refuses a route whose
        agent cannot (`[tasks.<kind>].disallowed_tools`). By default it cannot."""
        return f"{cls.name} has no way to deny a tool {DENY_POINTER}" if denied else None

    def metered(self, credential: Credential, model: str = "") -> bool:
        """Whether a launch of `model` as `credential` is charged money for each call: an API
        key, a gateway, a cloud account, an `ambient` credential that finds a key. Such a launch
        costs what its coding agent reports, or an unknown cost, and the money caps
        (`max_budget_usd`, `max_spend_usd`, `max_run_spend_usd`) count it. False for a
        flat-rate login (a `subscription`, an `ambient` credential that finds a login), which is
        charged no money for a call: a launch on one costs 0, what its coding agent reports at
        list prices is its list-price estimate (`LaunchResult.list_price_usd`), no money cap
        refuses its route or stops it, and the quota caps bound its use.

        Read from local state only (a login file, the environment), as `account` is, each time
        a route is checked and a launch runs. The default: a `subscription` and an
        `oauth_token` are flat-rate, any other credential is metered, `ambient` included, for
        its coding agent's login cannot be told here. Each built-in coding agent finds what
        `ambient` uses as it does at a launch. A credential whose table declares its `billing`
        is what it declares, whatever this answers: this decides only when it declares none."""
        return not isinstance(credential, (Subscription, OAuthToken))

    def zero_cost_problem(self, credential: Credential, model: str) -> str | None:
        """Why a launch of `model` as `credential` reports a cost of 0 for every API call,
        whatever the call used, or a cost the agent's price table does not give, or None when
        its calls report what they cost or the agent cannot tell (the default). On a metered
        credential (`metered`) each such call has an unknown cost, and so has each launch, so
        the routing check refuses such a route for a kind with a `max_spend_usd` or a
        `max_budget_usd`, and for every kind under a run spend cap (`max_run_spend_usd`), before
        anything launches: a launch under a cost cap ends the moment its spend's cost is not
        known (`LimitsWatch`). A route this lets through may still report no cost for one
        launch's calls (a model the agent's prices leave out): that launch ends there, its cost
        is unknown, and the caps charge it as `reports_cost` says. On a flat-rate login it is
        not asked: a launch there costs 0, whatever its coding agent reports.

        Asked of each route under a cap as a run is routed and by `contraagent check`: an
        answer comes from local state, or from a read the backend keeps (its catalogue,
        `models`). opencode's says that its model catalogue prices the model at 0 for the
        credential's login; Claude Code's, that the model is not one of Claude's, whose prices
        Claude Code's own table gives."""
        return None

    @abc.abstractmethod
    def argv(self, launch: Launch) -> list[str]:
        """Build the child argv. Variable-length options go last."""

    @abc.abstractmethod
    def env(self, launch: Launch) -> dict[str, str]:
        """Build the child environment over the captured base.

        May raise `CredentialError` for a credential that cannot be used:
        `run()` maps it to LAUNCH_FAILED. Never falls back to another one.
        """

    # --- one launch ---------------------------------------------------------

    def prepare(self, launch: Launch) -> Launch:
        """`launch` as this agent runs it (codex writes attached files into the prompt). May
        raise `OSError` for a file it cannot read: the launch fails. Default: as it is."""
        return launch

    def fold(self, launch: Launch) -> EventFold:
        """A new reader of this agent's wire for `launch`. A backend that runs a CLI supplies
        one; one that overrides `run` needs none."""
        raise NotImplementedError(f"{type(self).__name__} supplies no reader (fold) and does not override run")

    def usage_reading(self, launch: Launch) -> QuotaReading | None:
        """The utilization of the account `launch` bills, read before it starts, where the agent
        reports it outside its stream (omp's `omp usage`, OpenCode Go's usage endpoint); first in
        `LaunchResult.quota`. Default: none."""
        return None

    def watch_stderr(self, launch: Launch) -> Sink | None:
        """A reader of stderr, one line at a time, for a CLI that reports something only there
        (opencode's log of a refusal it keeps retrying); a `Stop` it returns ends the launch.
        Default: none."""
        return None

    def exchange(
        self, launch: Launch, argv: list[str], env: dict[str, str], fold: EventFold, watch: LimitsWatch
    ) -> tuple[bytes, str, int | None, Stop | None]:
        """Run the process to its end, each stdout line to `fold` and then `watch`; their first
        `Stop` ends it. Returns stdout, the stderr tail, the exit status and the kill reason.
        Raises `LaunchError` when the process cannot start."""

        def sink(raw: bytes) -> Stop | None:
            return fold.feed_line(raw) or watch()

        return run_process(argv, env, launch, sink=sink, stderr_sink=self.watch_stderr(launch))

    def mark_launch(self, launch: Launch) -> None:
        """Write the `launch` marker at the head of what `launch` adds to its stream file: its
        command line (`argv(launch)`) and its prompt, where the monitor splits a task's
        transcript into its launches. `run` writes it for a process; a backend that overrides
        `run` writes it once per launch, before its first event."""
        write_launch_marker(self.argv(launch), launch)

    def run(self, launch: Launch) -> LaunchResult:
        """Run one launch to completion and return its LaunchResult (the template above). On a
        flat-rate login (as the credential's `billing` declares, else as `metered` tells) the
        launch runs under no cost cap, and costs 0: what its coding agent reported is its
        list-price estimate (`LaunchResult.as_flat_rate`). The result records which it was, and
        whether declared (`LaunchResult.bill`)."""
        started_at = now_iso()
        t0 = time.monotonic()
        metered = is_metered(self, launch.credential, launch.model)
        if not metered and launch.limits.max_budget_usd is not None:
            launch = dataclasses.replace(launch, limits=dataclasses.replace(launch.limits, max_budget_usd=None))
        reading = self.usage_reading(launch)
        result = self._run(launch, started_at, t0)
        if reading is not None:
            result.quota.insert(0, reading)
        result.bill(metered, declared=launch.credential.billing is not None)
        return result

    def _run(self, launch: Launch, started_at: str, t0: float) -> LaunchResult:
        argv: list[str] = []
        try:
            try:
                launch = self._as_launched(launch)
            except OSError as exc:
                return self.launch_failed(launch, f"attached file: {exc}", started_at=started_at, t0=t0)
            argv = self.argv(launch)
            env = self.env(launch)
        except OSError as exc:  # a text file of the launch (`_text_file`) that cannot be written
            return self.launch_failed(launch, f"launch file: {exc}", argv=argv, started_at=started_at, t0=t0)
        except CredentialError as exc:
            return self.launch_failed(launch, f"credential: {exc}", argv=argv, started_at=started_at, t0=t0)
        if not shutil.which(self.binary, path=self.base_path()):
            return self.launch_failed(launch, f"{self.binary} not on PATH", argv=argv, started_at=started_at, t0=t0)
        fold = self.fold(launch)
        try:
            _, stderr, exit_code, killed = self.exchange(launch, argv, env, fold, LimitsWatch(launch.limits, self.watched_limits, fold))
        except LaunchError as exc:
            started = not isinstance(exc, NotStarted)
            failed = self.launch_failed(launch, str(exc), argv=argv, started_at=started_at, t0=t0, started=started)
            # A command the operating system refuses fails the same way on every launch.
            failed.retryable = not isinstance(exc, SpawnRefused)
            return failed
        result = fold.result(launch, self.name, exit_code=exit_code, killed=killed)
        result.killed = killed is not None
        result.argv = argv
        result.credential = launch.credential.label
        result.started_at = started_at
        result.wall_s = time.monotonic() - t0
        result.cli_version = result.cli_version or self.version()
        if result.context_window is None and result.model:
            result.context_window = self.context_window(result.model)
        # What the reader took from the wire (a provider's words) stays, with stderr after it.
        result.stderr_tail = "\n".join(x for x in (result.stderr_tail, stderr) if x)[-2000:]
        self.reclassify(result, stderr)
        apply_attestation(self, result, launch)
        return result

    def launch_failed(
        self,
        launch: Launch,
        why: str,
        *,
        argv: list[str] | None = None,
        started_at: str = "",
        t0: float | None = None,
        started: bool = False,
    ) -> LaunchResult:
        """The result of a launch that failed before its coding agent ran to an end: `why` is
        its reason. One that started no process (`started` False: a missing program, a launch
        that could not be set up, one refused before its process started) cost nothing, and
        its cost is 0; one whose process started may have run its coding agent, and its cost
        is not known (None)."""
        return LaunchResult(
            label=launch.label,
            agent=self.name,
            stop=Stop.LAUNCH_FAILED,
            ok=False,
            started_at=started_at,
            wall_s=time.monotonic() - t0 if t0 is not None else 0.0,
            cli_version=self.version(),
            argv=list(argv or []),
            model=launch.model,
            credential=launch.credential.label,
            stderr_tail=why,
            cost_usd=None if started else 0.0,
        )

    # --- what the CLI says about itself ---------------------------------------

    def version(self) -> str:
        """The version `<binary> --version` prints (its first `1.2.3`-like word), asked once;
        '' when the binary is missing or prints none."""
        return self._once("_version", lambda: cli_version(self.binary, self._base_env))

    def run_catalogue(self, *args: str, env: dict[str, str] | None = None) -> str | None:
        """What `<binary> <args>` prints when it lists the agent's models, within
        `catalogue_timeout_s`; None when the binary is missing, fails or takes longer.
        Its output goes to a file, not a pipe: a CLI that exits before a pipe drains (opencode,
        whose list is longer than a pipe holds, under load) would leave a list cut short,
        read as models that are not there."""
        return self._run_catalogue_in(None, *args, env=env)

    def _run_catalogue_in(self, cwd: Path | None, *args: str, env: dict[str, str] | None = None) -> str | None:
        """`run_catalogue` with the agent run in `cwd` (None: this process's directory)."""
        if not shutil.which(self.binary, path=self.base_path()):
            return None
        with tempfile.TemporaryFile() as out:
            try:
                proc = subprocess.run(
                    commands.resolve([self.binary, *args], self.base_path()),
                    stdout=out,
                    stderr=subprocess.DEVNULL,
                    timeout=self.catalogue_timeout_s,
                    env={**self._base_env, **(env or {}), "NO_COLOR": "1"},
                    stdin=subprocess.DEVNULL,
                    cwd=cwd,
                )
            except (OSError, subprocess.SubprocessError):
                return None
            if proc.returncode != 0:
                return None
            out.seek(0)
            return out.read().decode("utf-8", "replace")

    # --- scratch directories ------------------------------------------------

    def scratch_parent(self) -> Path | None:
        """Where this backend's scratch root is made; None: `temp_root()`."""
        return None

    def scratch(self, label: str, which: str, create: bool = True) -> Path:
        """A directory per launch label and purpose (a resumed launch keeps its label, and so
        its directory), under one root this process removes as it ends (`exit_dir`); for a
        confined launch, under its state directory (`confined_in`), the one directory of the
        worker's host it sees and writes, removed with its copy; the launch writes it too, so
        its directories are made through no link the launch left (`beneath`)."""
        state = confined_state()
        if state is not None:
            rel = f"{CONFINED_SCRATCH}/{safe_label(label)}/{which}"
            return beneath.make_dirs(state, rel) if create else state / rel
        d = self._once("_scratch_root", self._make_scratch_root) / safe_label(label) / which
        if create:
            d.mkdir(parents=True, exist_ok=True)
        return d

    def _text_file(self, launch: Launch, name: str, text: str) -> Path:
        """`text` in the file `name` of the launch's scratch directory (`scratch`), readable and
        writable by this user alone (0600), written again for each launch of the label. For a
        text the coding agent reads from a file: its command line and its environment hold
        the path alone, whatever the size of the text (Linux takes at most 131072 bytes for
        one argument or variable, `MAX_ARG_STRLEN`). A confined launch's is written through no
        link the launch left in its state directory (`beneath`)."""
        state = confined_state()
        if state is not None:
            return beneath.write(state, f"{CONFINED_SCRATCH}/{safe_label(launch.label)}/texts/{name}", text.encode("utf-8"))
        f = self.scratch(launch.label, "texts") / name
        fd = os.open(f, os.O_WRONLY | os.O_CREAT | os.O_TRUNC | getattr(os, "O_NOFOLLOW", 0), 0o600)
        if sys.platform != "win32":
            os.fchmod(fd, 0o600)  # a file a launch before it made keeps its own mode otherwise
        with open(fd, "w", encoding="utf-8", newline="\n") as out:
            out.write(text)
        return f

    def _as_launched(self, launch: Launch) -> Launch:
        """`launch` as `run` builds the command from it and runs it: `prepare`'s. A backend whose
        agent takes `Launch.preamble` in its prompt overrides it with `preamble_in_prompt`."""
        return self.prepare(launch)

    def _make_scratch_root(self) -> Path:
        parent = self.scratch_parent()
        if parent is None:
            return exit_dir(f"{self.name}-")
        parent.mkdir(parents=True, exist_ok=True)
        return exit_dir(f"contraagent-{self.name}-", parent)

    def _once[T](self, name: str, make: Callable[[], T]) -> T:
        """The value `make()` gives, made once per backend and kept as `name`: launches on
        worker threads that ask together wait for the one that makes it. The value and a
        lock of its own are kept in `vars(self)`, since a subclass need not call
        `Backend.__init__`; `dict.setdefault` is atomic, so every thread gets the same lock."""
        own: dict[str, Any] = vars(self)
        with own.setdefault(f"{name}_lock", threading.Lock()):
            if name not in own:
                own[name] = make()
            return own[name]

    def bind_credential(
        self, credential: Credential, model: str = "", *, env: dict[str, str] | None = None, label: str = ""
    ) -> CredentialBinding:
        """How this agent authenticates as `credential` for a launch of `model`.

        Raises `CredentialError` when it cannot (an unsupported type, a provider
        the model does not use). With `env` None this is a check only and no
        secret is read; with the parent environment the secrets are resolved.
        `label` keys any per-launch state (an isolated config directory). The
        default supports only `ambient`: whatever the agent loads by itself.
        """
        if isinstance(credential, Ambient):
            return CredentialBinding(isolation="ambient: whatever the agent loads by default")
        raise CredentialError(f"{self.name} cannot use {credential.type} credentials")

    def account(self, credential: Credential, model: str = "") -> str:
        """The account a launch of `model` as `credential` bills, as a 12-hex-digit digest: the
        same value for the same account, never the secret or anything it can be turned
        back into. '' when this agent cannot tell (the default). Read from local state only
        (a login file, the credential's own secret), except where the agent offers no other
        way; cheap enough to ask once per credential per run."""
        return ""

    # contraagent asks these two for a launch in a known directory (`Launch.cwd`, the run's
    # or a task call's working directory). An agent that reads files of its working
    # directory at start (omp's `.env`) overrides them; every other agent answers as its
    # `bind_credential` and `account` do, which a custom backend overrides.

    def _bind_credential_in(
        self, cwd: Path, credential: Credential, model: str = "", *, env: dict[str, str] | None = None, label: str = ""
    ) -> CredentialBinding:
        """`bind_credential` for a launch that runs in `cwd`."""
        return self.bind_credential(credential, model, env=env, label=label)

    def _account_in(self, cwd: Path, credential: Credential, model: str = "") -> str:
        """`account` for a launch that runs in `cwd`."""
        return self.account(credential, model)

    def attest(self, launch_result: LaunchResult, credential: Credential) -> str | None:
        """After a launch: a reason when the agent reports using a different credential than
        `credential`, else None. Default: the agent reports nothing to check against."""
        return None

    def read_models(self) -> dict[str, int | None] | None:
        """The agent's own model catalogue, read once (`models`): each provider-qualified
        model id it lists, with the context window it lists for that model (tokens; None
        where it lists none). None when the agent publishes no catalogue or it cannot be
        read, never an exception. Default: no catalogue.

        Implementations own their own CLI's output format, which is the whole reason this
        lives on the backend: the list omp prints is omp's, and a caller that parsed it
        would be omp-specific by accident."""
        return None

    def models(self) -> dict[str, int | None] | None:
        """`read_models()`, read on the first call and kept for the backend's life: one
        local read per backend per run, however many launches ask."""
        return self._once("_models", self.read_models)

    def catalogue(self) -> set[str] | None:
        """Provider-qualified model ids this agent advertises (`models`), or None.

        The cheap half of a preflight: a model name that is not in the
        agent's own list is a typo, and finding that out from the list
        costs one local read instead of one failed launch. None means
        "this agent publishes no list" — a different answer from an empty
        set, and the caller falls back to probing.
        """
        listed = self.models()
        return set(listed) if listed is not None else None

    def _catalogue_in(self, cwd: Path) -> set[str] | None:
        """`catalogue` as the agent lists it when it runs in `cwd`, the directory its
        launches run in. An agent whose list depends on files of its working directory
        (omp's `.env`) overrides it; every other agent answers as its `catalogue` does."""
        return self.catalogue()

    def context_window(self, model: str) -> int | None:
        """The context window the agent's catalogue (`models`) lists for `model`, the
        model a launch ran on as it was launched (`window_of`); None when it lists none.
        Fills `LaunchResult.context_window` when the launch's stream reports none."""
        return window_of(self.models() or {}, model)

    def resumable(self, launch: Launch) -> Launch:
        """`launch`, adjusted so the session it starts can be resumed.

        Called before the first launch of a run that may need a second
        round. Default: an omp-style per-launch `session_dir` — omp prints
        no session id in text mode, so the directory is the only handle,
        and a fresh one per launch keeps `--continue` from picking up a
        concurrent task's session.
        """
        if launch.session_dir is not None:
            return launch
        return dataclasses.replace(launch, session_dir=temp_dir(f"{self.name}-session-"))

    def resumed(self, launch: Launch, prior: LaunchResult, prompt: str) -> Launch | None:
        """The launch that sends `prompt` as the next message of `prior`'s session.

        None when the session cannot be found again. The task context
        (preamble, attached files) was delivered in the first round and is
        already in the transcript, so it is not sent twice.
        """
        if launch.session_dir is None and not prior.session_id:
            return None
        return dataclasses.replace(
            launch, prompt=prompt, resume=prior.session_id or "", preamble=None, context_files=(), prompt_via_stdin=None
        )

    def settle(self, launch: Launch, kept: bool) -> str:
        """The hop that `launch` started has ended, its result kept (`kept`: ok, or its kind keeps
        a failed attempt's changes) or not. A backend whose launches run in a copy of the
        working directory (a worker's) writes back the changes under `Launch.changes` of a kept
        hop here. Returns why the hop fails (a change it could not write back), '' when it does
        not. Default: nothing to settle."""
        return ""

    def confined(self, launch: Launch) -> Needs | None:
        """What the coding agent needs to run `launch` confined on a worker (`Launch.confinement`,
        contraagent docs workers): its install, its variables and the names its route uses, for
        `launch`'s model and credential. None: it cannot run confined, and `contraagent check`
        refuses a kind with a confinement that has a route on it. Default: None."""
        return None

    def read_login(self, data: bytes) -> Login | None:
        """What the login `data` names (`Needs.login`, `LoginStore.read`): the account it signs in
        as and when it was last refreshed. None when `data` is not a login of this coding agent:
        the worker then keeps its own login and does not write a launch's copy back. Default:
        None."""
        return None

    def discard_session(self, launch: Launch, session_id: str) -> None:
        """Delete a session `resumable` kept only so it could be resumed.

        `launch` is the caller's, from before `resumable`. Default no-op:
        omp's session lives in a scratch `session_dir` the caller removes.
        """
        return None

    def model_chains(self, cwd: Path | None = None) -> ModelChains | None:
        """This agent's own model-level failover chain, if it has one.

        None means the agent has nothing to report — most agents drive
        model failover through `native_model_chain`/`drivable_model_chain`
        instead, with no separate config to read. omp is the one
        exception: its `retry.fallbackChains` lives in its own config
        file, so it overrides this to read and describe it.
        """
        return None

    def reclassify(self, launch_result: LaunchResult, stderr: str) -> None:
        """Second look at a launch's result, now that its stderr is whole.

        CLIs do not agree on where they report a refusal: omp's text mode prints `429 Go
        usage limit exceeded` only on stderr and exits 1, and a CLI that dies at start prints
        only there. `signals.quota` matches the forms a refusal takes, never a single word, as
        stderr may also hold a traceback or a path. A failed launch (`signals.stderr_stops`) whose stderr words a quota
        refusal (`signals.quota`) is `rate_limited`, which is in the failover path; read from
        stdout alone it is an ordinary error, and a run keeps launching into a blown quota.
        """
        sig = self.signals
        if launch_result.stop not in sig.stderr_stops or not sig.quota_in(stderr):
            return
        launch_result.stop = Stop.RATE_LIMITED
        launch_result.ok = False
        if launch_result.quota_refusal is None:
            launch_result.quota_refusal = quota_refusal(stderr)


def is_metered(backend: Backend, credential: Credential, model: str = "") -> bool:
    """Whether a launch of `model` as `credential` on `backend` is charged money for each call:
    what the credential's table declares (`billing`), else what the backend tells from the host
    (`Backend.metered`). A declaration wins, so a wrong guess of the backend can be corrected in
    the config. `isMetered` in `lean/Contraagent/Backends/Launch.lean` describes it."""
    if credential.billing is not None:
        return credential.billing == "metered"
    return backend.metered(credential, model)


def preamble_in_prompt(launch: Launch) -> Launch:
    """`launch` with its preamble at the head of its prompt, a blank line between them, for an
    agent whose command line would otherwise hold it: the preamble then goes with the prompt,
    over stdin past `STDIN_THRESHOLD` (`via_stdin`), in the launch's one first message."""
    if not launch.preamble:
        return launch
    return dataclasses.replace(launch, prompt=f"{launch.preamble}\n\n{launch.prompt}", preamble=None)


def context_in_prompt(launch: Launch, *, append: bool = True) -> Launch:
    """`launch` with its preamble and its attached files written into its prompt, each file
    as `<file path="...">` and its text, for an agent that attaches no file (Codex, agy).
    With `append`, `Launch.append_system_prompt` goes at the head of the prompt too, on the
    first launch of a session (a resumed session holds it already), for an agent with no
    file for added instructions. Raises `OSError` for a file it cannot read."""
    added = launch.append_system_prompt if append and not launch.resume else None
    if not launch.preamble and not launch.context_files and added is None:
        return launch
    parts = [x for x in (added, launch.preamble) if x]
    for f in launch.context_files:
        parts.append(f'<file path="{f}">\n{Path(f).read_text(encoding="utf-8")}\n</file>')
    parts.append(launch.prompt)
    return dataclasses.replace(
        launch,
        prompt="\n\n".join(parts),
        preamble=None,
        context_files=(),
        append_system_prompt=None if append else launch.append_system_prompt,
    )


class ResumeById:
    """Session resume for an agent that reports its session's id (Claude Code, Codex): the
    session only has to be kept, and a resume names it."""

    def resumable(self, launch: Launch) -> Launch:
        """The agent reports its session id; it only has to keep the session where a resume
        finds it (`persist_session`)."""
        return dataclasses.replace(launch, persist_session=True)

    def resumed(self, launch: Launch, prior: LaunchResult, prompt: str) -> Launch | None:
        if not prior.session_id or not launch.persist_session:
            return None
        return dataclasses.replace(
            launch, prompt=prompt, resume=prior.session_id, session_id=None, preamble=None, context_files=(), prompt_via_stdin=None
        )


_VERSION_RE = re.compile(r"\d+(?:\.\d+)+[\w.+-]*")


def cli_version(binary: str, env: dict[str, str]) -> str:
    """The first `1.2.3`-like word `<binary> --version` prints (`2.1.296 (Claude Code)`,
    `codex-cli 0.162.1`, `omp/18.9.1`); '' when it is missing or prints none."""
    exe = shutil.which(binary, path=env.get("PATH"))
    if not exe:
        return ""
    try:
        p = subprocess.run(
            [exe, "--version"],
            capture_output=True,
            text=True,
            timeout=30,
            env=env,
            stdin=subprocess.DEVNULL,
            encoding="utf-8",
            errors="replace",
        )
    except (OSError, subprocess.SubprocessError):
        return ""
    m = _VERSION_RE.search(p.stdout or "")
    return m.group(0) if m else ""


#: The reasoning suffix a model selector may carry (`model:high`), dropped by `window_of`.
_THINKING_SUFFIXES = frozenset({"off", "minimal", "low", "medium", "high", "xhigh", "max"})


def window_of(windows: dict[str, int | None], model: str) -> int | None:
    """The context window `windows` (`Backend.models`) lists for `model`: its
    provider-qualified id, the same with a reasoning suffix (`:high`) dropped, or a bare
    id that every provider listing it gives one window. None when none is listed."""
    if model in windows:
        return windows[model]
    head, sep, tail = model.rpartition(":")
    if sep and tail in _THINKING_SUFFIXES and head in windows:
        return windows[head]
    if "/" in model:
        return None
    found = {w for key, w in windows.items() if key.rpartition("/")[2] == model}
    return found.pop() if len(found) == 1 else None


def apply_attestation(backend: Backend, launch_result: LaunchResult, launch: Launch) -> None:
    """Fail a launch whose agent reports a different credential than the one chosen.

    The call has already been made by then; what this prevents is the result
    being used as if it had been made under the chosen contract.
    """
    reason = backend.attest(launch_result, launch.credential)
    if reason:
        launch_result.stop = Stop.CREDENTIAL_MISMATCH
        launch_result.ok = False
        launch_result.stderr_tail = f"credential mismatch: {reason}\n{launch_result.stderr_tail}"[-2000:]
