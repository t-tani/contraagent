"""A coding agent that a worker runs: `RemoteBackend`, one `Backend` whose launches run on the
worker's host, the run's checks and records staying in the run's process.

`RemoteBackend.run` takes the launch the runner built, with the run's paths, and gives the
worker the same launch in a copy of its own (`<workspaces>/<workspace>/` on the worker's host):

    cwd/        the task's working directory (empty, but for the input files under it)
    out/        the run's `out/` (the task's output file, and the input files under it)
    calls/      the call file
    roots/<i>/  the run's input roots (the input files under them)
    plugins/<i>/ the plugin directories, whole
    session/    the launch's session directory, when it keeps one
    files/<i>/  any other file the launch names (settings, MCP servers, attached files)

A path of the launch under one of the run's directories becomes the same path under the copy's,
and so does each such path written in the prompt, the call file and the environment. The files
the launch needs go with it, by their content: the plugin directories, the files its settings,
MCP servers and attachments name, the call file, the input files the call file names, and the
task's output file as it is (a task that keeps parts of it, or fills it in, reads it). The
worker's copy of the output file comes back once the worker ends the launch, and only then:
a launch the connection ended itself (at its deadline, on a cancel, at a cut) leaves the run's
files as they were. The run checks the output as for any other launch.

The rows the launch's coding agent emits, the questions it asks and the notices its hooks take
reach the run through the worker (`requests.py`), which the run records as the session it sent
the launch as, in its own logs, as for a launch on its host.

A copy is made afresh for a launch that starts a session; a launch that resumes one (a
correction or a continuation round) runs in the copy of the launch it resumes. A worker removes
its copies as it ends, so a round that resumes a session on a later connection finds no copy:
the worker refuses it (`Outcome.gone`), and the round runs as a session of its own instead, in
a copy made afresh of the working directory as it is, told the task's prompt before the round's
own. What the earlier rounds changed in the lost copy never comes back. Credentials are the
worker's: `ambient` is the login of the worker's host, and a secret's `env:` and `file:` name
the worker's environment and files.
"""

from __future__ import annotations

import dataclasses
import hashlib
import os
import threading
import time
from collections.abc import Callable, Sequence
from pathlib import Path
from typing import Any

from contraagent._internal.backends.base import Backend, safe_label
from contraagent._internal.backends.credentials import Ambient, Credential, CredentialBinding
from contraagent._internal.backends.launch import Launch, LaunchResult, Needs, Stop
from contraagent._internal.backends.transcript import Transcript
from contraagent._internal.contracts.calls import CallFile
from contraagent._internal.contracts.input_file import input_files_of
from contraagent._internal.execution.changes import covered, excluded
from contraagent._internal.platform import envvars
from contraagent._internal.remote import frames
from contraagent._internal.remote.client import Outcome, Reported, WorkerClient
from contraagent._internal.remote.confine import Leaves, Shipped, frame, left_out, read_patterns, ships
from contraagent._internal.remote.mirror import Change, IntoGit, Mirror, Refused, Written, declared_by
from contraagent._internal.remote.requests import Replies
from contraagent._internal.runs.times import now_iso

#: What the backend takes over from the agent's own, as the routing check and the runner read it.
_CAPABILITIES = (
    "binary",
    "native_model_chain",
    "drivable_model_chain",
    "needs_inline_role_file",
    "light_launch",
    "cost_is_session_total",
    "effort_levels",
    "wire",
    "plaintext_stream",
    "signals",
    "watched_limits",
    "stop_hooks_file",
    "catalogue_timeout_s",
)


class _Copy:
    """Where each path of a launch is in its copy on the worker's host (`root`)."""

    def __init__(self, launch: Launch, call: Path | None, root: str) -> None:
        self.root = root
        self.dirs: list[tuple[str, str]] = []  # (the run's directory, its place in the copy), longest first
        self.extra: dict[str, str] = {}  # a file under none of them: its place in the copy

        def add(local: Path | str | None, rel: str) -> None:
            if local is None:
                return
            for form in {os.path.abspath(local), os.path.realpath(local)}:
                self.dirs.append((Path(form).as_posix(), rel))

        add(launch.cwd, "cwd")
        add(launch.out_dir, "out")
        add(call.parent if call is not None else None, "calls")
        for i, d in enumerate(launch.input_roots):
            add(d, f"roots/{i}")
        for i, d in enumerate(launch.plugin_dirs):
            add(d, f"plugins/{i}")
        add(launch.session_dir, "session")
        self.dirs.sort(key=lambda pair: len(pair[0]), reverse=True)

    def rel(self, path: Path | str) -> str:
        """The place of `path` in the copy, relative to its root."""
        text = Path(os.path.abspath(path)).as_posix()
        for local, rel in self.dirs:
            if text == local:
                return rel
            if text.startswith(local + "/"):
                return f"{rel}/{text[len(local) + 1 :]}"
        if text not in self.extra:
            self.extra[text] = f"files/{len(self.extra)}/{Path(text).name}"
        return self.extra[text]

    def remote(self, path: Path | str) -> str:
        return f"{self.root}/{self.rel(path)}"

    def text(self, text: str) -> str:
        """`text` with each of the run's directories in it written as its place in the copy."""
        for local, rel in self.dirs:
            text = text.replace(local, f"{self.root}/{rel}")
        return text


class RemoteBackend(Backend):
    """`inner`'s coding agent, run on `worker`. It answers what the routing check and the runner
    ask as `inner` does, but for what only a launch on the worker's host can tell: the account a
    credential bills (unknown here) and the utilization read before a launch (none)."""

    def __init__(self, inner: Backend, worker: WorkerClient, exclude: Sequence[str] = (), leave: Sequence[Path] = ()) -> None:
        super().__init__(inner.binary, inner._base_env)
        self.inner = inner
        self.worker = worker
        self.exclude = tuple(exclude)
        self.leave = tuple(leave)
        self.name = inner.name
        for attr in _CAPABILITIES:
            setattr(self, attr, getattr(inner, attr))
        self._copies: dict[str, int] = {}
        self._copies_lock = threading.Lock()
        self._mirror = Mirror()
        #: Each copy's changes as the worker last reported them, None after a launch whose end the run gave.
        self._reported: dict[str, list[Reported] | None] = {}
        #: The copy each task's hop runs in, by launch label.
        self._copy_of: dict[str, str] = {}
        #: The launch each resumed session started with, and what its rounds have cost so far, by
        #: launch label: a round whose copy is gone runs as a session of its own from them.
        self._started: dict[str, tuple[Launch, float | None]] = {}

    def argv(self, launch: Launch) -> list[str]:
        return self.inner.argv(launch)

    def env(self, launch: Launch) -> dict[str, str]:
        return self.inner.env(launch)

    def bind_credential(
        self, credential: Credential, model: str = "", *, env: dict[str, str] | None = None, label: str = ""
    ) -> CredentialBinding:
        return self.inner.bind_credential(credential, model, env=None, label=label)

    def resumable(self, launch: Launch) -> Launch:
        return self.inner.resumable(launch)

    def resumed(self, launch: Launch, prior: LaunchResult, prompt: str) -> Launch | None:
        nxt = self.inner.resumed(launch, prior, prompt)
        if nxt is not None:
            self._started[launch.label] = (launch, prior.cost_usd)
        return nxt

    def discard_session(self, launch: Launch, session_id: str) -> None:
        return None  # the session is the worker's, removed with its copy

    def read_models(self) -> dict[str, int | None] | None:
        return self.inner.models()

    def metered(self, credential: Credential, model: str = "") -> bool:
        """As `inner` answers, but for `ambient`, the worker's own login or key, which this host
        cannot read: metered. The worker's launch costs what its own `Backend.run` finds."""
        return isinstance(credential, Ambient) or self.inner.metered(credential, model)

    def confined(self, launch: Launch) -> Needs | None:
        return self.inner.confined(launch)

    def run(self, launch: Launch) -> LaunchResult:
        result, gone = self._on_worker(launch)
        started = self._started.get(launch.label) if gone else None
        if started is None:
            return result
        first, so_far = started  # the copy it resumes in is gone: a session of its own, told what it needs
        alone = dataclasses.replace(
            launch,
            prompt=f"{first.prompt}\n\n{launch.prompt}",
            resume=None,
            preamble=first.preamble,
            context_files=first.context_files,
            prompt_via_stdin=first.prompt_via_stdin,
        )
        result, _ = self._on_worker(alone)
        if self.cost_is_session_total and result.cost_usd is not None and so_far is not None:
            result.cost_usd += so_far  # as a round of the session would report it: the earlier rounds' included
        return result

    def _on_worker(self, launch: Launch) -> tuple[LaunchResult, bool]:
        """Run `launch` on the worker: its result, and whether the worker refused it because the
        copy it resumes in is gone."""
        started_at, t0 = now_iso(), time.monotonic()
        fresh = launch.resume is None
        with self._copies_lock:
            if fresh:
                self._copies[launch.label] = self._copies.get(launch.label, 0) + 1
            workspace = f"{safe_label(launch.label)}-{self._copies.get(launch.label, 1)}"
            self._copy_of[launch.label] = workspace
        call = CallFile.path_of(launch)
        returns: dict[str, Path] = {}

        def build(root: str, put: Callable[[bytes], str]) -> dict[str, Any]:
            copy = _Copy(launch, call, root)
            left = _Left(launch, self.leave, call)
            tree = _tree(launch, self.exclude, left) if fresh else []  # the copy is made now: of the working directory as it is
            fields, before = _frame(launch, call, copy, put, returns, self.inner.name, tree, left)
            if fresh:
                self._mirror.begin(workspace, before.get)
            return fields

        transcript = Transcript(launch)
        try:
            try:
                outcome = self.worker.launch(
                    launch.label,
                    workspace,
                    launch.limits.timeout_s,
                    build,
                    transcript.write,
                    confined=launch.confinement is not None,
                    reply=Replies(launch),
                )
            except Exception as exc:  # a worker that cannot be reached fails the launch, which may fail over
                outcome = Outcome(Stop.LAUNCH_FAILED.value, False, why=f"worker {self.worker.name}: {exc}")
        finally:
            transcript.close()
        if outcome.reported and outcome.result is not None:
            for rel, local in returns.items():
                if rel in outcome.files:
                    _bring_back(local, outcome.files[rel])
            if outcome.gone and not fresh:  # nothing of the lost copy comes back
                self._mirror.copies.pop(workspace, None)
                return dataclasses.replace(outcome.result, label=launch.label, worker=self.worker.name), True
            self._reported[workspace] = outcome.changes
            return dataclasses.replace(outcome.result, label=launch.label, worker=self.worker.name), False
        self._reported[workspace] = None  # nothing of a launch the run ended comes back
        return self._ended_here(launch, outcome, started_at, t0), False

    def settle(self, launch: Launch, kept: bool) -> str:
        """Write back the changes the worker reported of the hop's copy, under the task's
        `changes` patterns, when the hop is kept and its last launch's end was the worker's
        (`Mirror.finish`). A file the write-back would write that changed here since the copy
        was made refuses it, as does, for a kind with a confinement, a change that goes into a
        git directory: the hop fails, and nothing is written."""
        workspace = self._copy_of.pop(launch.label, None)
        if workspace is None:
            return ""
        reported = self._reported.pop(workspace, None)
        cwd = Path(launch.cwd)
        content = {r.path: r.data for r in reported or []}
        done = self._mirror.finish(
            workspace,
            declared_by(launch.changes),
            lambda path: _digest(cwd, path),
            kept and reported is not None,
            False,
            launch.confinement is not None,
            [Change(r.path, r.digest) for r in reported or []],
        )
        if isinstance(done, IntoGit):
            return (
                f"worker {self.worker.name}: the launch changed {', '.join(done.paths)}, in a git directory, where a confined"
                " kind's changes never go; nothing was written back"
            )
        if isinstance(done, Refused):
            return f"worker {self.worker.name}: {done.path} changed here since the copy was made; nothing was written back"
        if isinstance(done, Written):
            escaped = next((ch.path for ch in done.kept if not _inside(cwd, ch.path)), None)
            if escaped is not None:
                return f"worker {self.worker.name}: {escaped} is not in the working directory here; nothing was written back"
            for ch in done.kept:
                _bring_back(cwd / ch.path, content.get(ch.path) if ch.digest is not None else None)
        return ""

    def _ended_here(self, launch: Launch, outcome: Outcome, started_at: str, t0: float) -> LaunchResult:
        """The result of a launch whose end the run gave, not the worker: nothing of it came back."""
        stop = {Stop.TIMEOUT.value: Stop.TIMEOUT, Stop.LAUNCH_FAILED.value: Stop.LAUNCH_FAILED}.get(outcome.stop, Stop.ERROR)
        return LaunchResult(
            label=launch.label,
            agent=self.name,
            stop=stop,
            ok=False,
            killed=stop is not Stop.LAUNCH_FAILED,
            started_at=started_at,
            wall_s=time.monotonic() - t0,
            model=launch.model,
            credential=launch.credential.label,
            worker=self.worker.name,
            stderr_tail=f"worker {self.worker.name}: {outcome.why}",
            retryable=outcome.retryable,
        )


def _frame(
    launch: Launch,
    call: Path | None,
    copy: _Copy,
    put: Callable[[bytes], str],
    returns: dict[str, Path],
    agent: str,
    tree: Sequence[tuple[str, Path]],
    left: Callable[[str], bool] = lambda source: False,
) -> tuple[dict[str, Any], dict[str, str]]:
    """The launch frame's fields for the copy `copy`: the files the launch needs and those of the
    working directory (`tree`, by their path relative to it), by content (`put`), the launch as
    the worker runs it, and the files to bring back (`returns`); and each file of the working
    directory the copy holds, by its digest (what the copy was made of). No copy holds a file
    `left` leaves out (`_Left`); for a confined launch, every file passes `confine.frame`, and an
    output file it would not ship is not brought back."""
    confined = launch.confinement
    needed: dict[str, tuple[Path, str | None]] = {}  # by its place in the copy: the file and the text it is sent as

    def need(local: Path, text: str | None = None) -> None:
        needed.setdefault(copy.rel(local), (local, text))

    for d in launch.plugin_dirs:
        for f in sorted(Path(d).rglob("*")):
            if f.is_file():
                need(f)
    named = [Path(p) for p in (launch.settings, launch.mcp_config) if p and Path(p).is_file()]
    for f in [*named, *(Path(p) for p in launch.context_files)]:
        if not any(copy.rel(f).startswith(f"plugins/{i}/") for i in range(len(launch.plugin_dirs))):
            need(f)
    if call is not None:
        need(call, copy.text(call.read_text(encoding="utf-8")))
        record = CallFile.read(call)
        for given in input_files_of(record.params):
            path = Path(given["path"])
            local = path if path.is_absolute() else Path(launch.cwd) / path
            if local.is_file():
                need(local)
        if record.output is not None:
            output = Path(record.output.path)
            if output.is_file():
                need(output)
            if record.output.from_ == "file" and (confined is None or ships(left, Shipped(copy.rel(output), _real(output)))):
                returns[copy.rel(output)] = output
    walked = [(rel, Shipped(copy.rel(local), _real(local))) for rel, local in tree]
    candidates = [Shipped(at, _real(local)) for at, (local, _) in needed.items()]
    if confined is None:
        chosen = [f for f in (*candidates, *(s for _, s in walked)) if not left(f.source)]
        of_tree = [(rel, s) for rel, s in walked if not left(s.source)]
    else:
        reads = covered(read_patterns(confined))
        chosen = frame(reads, lambda rel: False, left, confined, walked, candidates)
        kept = set(frame(reads, lambda rel: False, left, confined, walked, ()))
        of_tree = [(rel, s) for rel, s in walked if s in kept]
    local = {**{copy.rel(path): path for _, path in tree}, **{at: path for at, (path, _) in needed.items()}}
    digests: dict[str, str] = {}
    files: list[list[Any]] = []
    for f in chosen:
        if f.copy in digests:
            continue  # an input file under the working directory: in the frame already
        text = needed[f.copy][1] if f.copy in needed else None
        path = local[f.copy]
        digests[f.copy] = put(text.encode("utf-8") if text is not None else path.read_bytes())
        files.append([f.copy, digests[f.copy], path.stat().st_mode & 0o777 if path.exists() else 0o600])
    before = {rel: digests[s.copy] for rel, s in of_tree}
    env = {k: copy.text(v) for k, v in launch.env.items() if k not in (envvars.PYTHON, envvars.BASH)}
    remote = dataclasses.replace(
        launch,
        prompt=copy.text(launch.prompt),
        cwd=Path(copy.remote(launch.cwd)),
        out_dir=Path(copy.remote(launch.out_dir)) if launch.out_dir is not None else None,
        input_roots=tuple(Path(copy.remote(d)) for d in launch.input_roots),
        plugin_dirs=tuple(copy.remote(d) for d in launch.plugin_dirs),
        settings=copy.remote(launch.settings) if launch.settings and Path(launch.settings).is_file() else launch.settings,
        mcp_config=copy.remote(launch.mcp_config) if launch.mcp_config else None,
        context_files=tuple(copy.remote(f) for f in launch.context_files),
        session_dir=Path(copy.remote(launch.session_dir)) if launch.session_dir is not None else None,
        stream_path=None,
        env=env,
    )
    fields = {
        "agent": agent,
        "fresh": launch.resume is None,
        "launch": frames.launch_to_json(remote),
        "files": files,
        "returns": list(returns),
        "dirs": ["cwd", "out", "calls", *(f"roots/{i}" for i in range(len(launch.input_roots))), "session"],
        **({"origin": Path(launch.cwd).resolve().as_posix()} if launch.confinement is not None else {}),
    }
    return fields, before


def _bring_back(local: Path, data: bytes | None) -> None:
    """The worker's copy of a file, put in the run's place: written whole, or removed."""
    if data is None:
        local.unlink(missing_ok=True)
        return
    local.parent.mkdir(parents=True, exist_ok=True)
    tmp = local.with_name(f".{local.name}.from-worker")
    tmp.write_bytes(data)
    os.replace(tmp, local)


class _Left:
    """What no copy of a launch holds, found by device and inode on the run's host, not by name
    (`confine.left_out`): the config file the run was started with and the runs directory
    (`leave`, as the pipeline gives them), every run's directory in it, its journal, records,
    transcripts, emitted rows and notices, but the launch's own call file (`call`) and the outputs
    of its run (`out/`), which it may be given as input files. Called with a path of the run's
    host, it says whether the file there is left out."""

    def __init__(self, launch: Launch, leave: Sequence[Path], call: Path | None = None) -> None:
        out = launch.out_dir.as_posix() if launch.out_dir is not None else ""
        self.leaves = Leaves(tuple(p.as_posix() for p in leave), call.as_posix() if call is not None else "", out)
        self.own = launch.out_dir.parent.as_posix() if launch.out_dir is not None else ""
        self.ids: dict[str, tuple[int, int] | None] = {}

    def _id(self, path: str) -> tuple[int, int] | None:
        if path not in self.ids:
            self.ids[path] = _file_id(Path(path)) if path else None
        return self.ids[path]

    def same(self, a: str, b: str) -> bool:
        return (i := self._id(a)) is not None and i == self._id(b)

    def under(self, directory: str, path: str) -> bool:
        target = self._id(directory)
        return target is not None and any(self._id(above.as_posix()) == target for above in Path(path).parents)

    def __call__(self, source: str) -> bool:
        return bool(self.leaves.left) and left_out(self.under, self.same, self.leaves, source)

    def directory(self, path: Path) -> bool:
        """Whether the walk of the working directory leaves a directory out whole: the runs
        directory, or its own run's directory (`out/` is sent apart)."""
        ident = self._id(path.as_posix())
        return ident is not None and any(ident == self._id(d) for d in (*self.leaves.left, self.own))


def _file_id(path: Path) -> tuple[int, int] | None:
    """A file's device and inode, every link followed; None when there is none."""
    try:
        st = os.stat(path)
    except OSError:
        return None
    return st.st_dev, st.st_ino


def _tree(launch: Launch, exclude: Sequence[str], left: _Left | None = None) -> list[tuple[str, Path]]:
    """The files of the task's working directory a copy may be made of, each by its path relative
    to it: each of its files but those `exclude` leaves out, the runs directory and the run's own
    directory (`_Left.directory`: `out/` is sent apart) and symbolic links. `_frame` picks among
    them."""
    cwd = Path(launch.cwd)
    leave = [f"!{p}" for p in exclude]
    left = left if left is not None else _Left(launch, ())
    out: list[tuple[str, Path]] = []
    for top, dirs, names in os.walk(cwd):
        here = Path(top)
        dirs[:] = [
            d
            for d in sorted(dirs)
            if not (here / d).is_symlink() and not left.directory(here / d) and not excluded(leave, (here / d).relative_to(cwd).as_posix())
        ]
        for name in sorted(names):
            path = here / name
            rel = path.relative_to(cwd).as_posix()
            if not path.is_symlink() and path.is_file() and not excluded(leave, rel):
                out.append((rel, path))
    return out


def _real(path: Path) -> str:
    """A path of the run's host with every symbolic link followed: where the run reads it from."""
    return Path(os.path.realpath(path)).as_posix()


def _digest(cwd: Path, path: str) -> str | None:
    """The SHA-256 of a file of the working directory here, None where there is no file."""
    try:
        return hashlib.sha256((cwd / path).read_bytes()).hexdigest()
    except (FileNotFoundError, IsADirectoryError, NotADirectoryError):
        return None


def _inside(cwd: Path, path: str) -> bool:
    """Whether `path` stays in the working directory once every symbolic link is followed."""
    return (cwd / path).resolve().is_relative_to(cwd.resolve())
