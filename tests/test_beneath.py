"""The worker reads and writes what a confined launch wrote (its state directory, kept for the
rounds that resume it, and the writable directories of its copy) outside the confinement, so it
follows no link the launch left there, opens no FIFO or device, never waits, and reads up to a
bound (`platform/beneath.py`). Each test plants what a launch could plant and calls the worker's
own code. And a launch that moves a file it could not write breaks only its own copy: the worker
goes on confining."""

from __future__ import annotations

import dataclasses
import hashlib
import os
import sys
from pathlib import Path
from types import SimpleNamespace

import pytest

from contraagent._internal.backends.claude.backend import ClaudeBackend
from contraagent._internal.backends.codex.backend import CodexBackend
from contraagent._internal.backends.credentials import CredentialBinding
from contraagent._internal.backends.launch import Confinement, Needs
from contraagent._internal.backends.process import confined_in
from contraagent._internal.platform import beneath
from contraagent._internal.remote import bwrap, confine, confined
from contraagent._internal.remote.confine import ConfineInput, Plan, host_path
from contraagent._internal.remote.egress import Egress

pytestmark = pytest.mark.skipif(sys.platform == "win32", reason="a worker runs on Linux and macOS")


# --- the helper ----------------------------------------------------------------------------------


def test_no_part_of_a_path_is_followed_through_a_link(tmp_path: Path):
    root, elsewhere = tmp_path / "root", tmp_path / "elsewhere"
    root.mkdir()
    (elsewhere / "d").mkdir(parents=True)
    (elsewhere / "d" / "f").write_text("the worker's own")
    (root / "d").symlink_to(elsewhere / "d")
    (root / "f").symlink_to(elsewhere / "d" / "f")
    for rel in ("d/f", "f"):
        with pytest.raises(beneath.Unfit):
            beneath.read(root, rel, 100)
        with pytest.raises(beneath.Unfit):
            beneath.write(root, rel, b"over")
    assert (elsewhere / "d" / "f").read_text() == "the worker's own"


def test_a_fifo_is_refused_without_waiting(tmp_path: Path):
    os.mkfifo(tmp_path / "fifo")
    with pytest.raises(beneath.Unfit):
        beneath.read(tmp_path, "fifo", 100)
    with pytest.raises(beneath.Unfit):
        beneath.write(tmp_path, "fifo", b"x")


def test_a_file_longer_than_the_bound_is_refused(tmp_path: Path):
    (tmp_path / "big").write_bytes(b"x" * 101)
    assert beneath.read(tmp_path, "big", 101) == b"x" * 101
    with pytest.raises(beneath.Unfit):
        beneath.read(tmp_path, "big", 100)


def test_a_hard_link_to_another_file_is_not_written_over(tmp_path: Path):
    (tmp_path / "own").write_text("the worker's own")
    os.link(tmp_path / "own", tmp_path / "linked")
    with pytest.raises(beneath.Unfit):
        beneath.write(tmp_path, "linked", b"over")
    assert (tmp_path / "own").read_text() == "the worker's own"


def test_a_removal_removes_a_link_and_never_what_it_leads_to(tmp_path: Path):
    root, elsewhere = tmp_path / "root", tmp_path / "elsewhere"
    (root / "tree" / "sub").mkdir(parents=True)
    (elsewhere / "keep").mkdir(parents=True)
    (elsewhere / "keep" / "f").write_text("kept")
    (root / "tree" / "sub" / "link").symlink_to(elsewhere / "keep")
    (root / "tree" / "f").write_text("gone")
    beneath.remove(root, "tree")
    beneath.remove(root, "tree")  # nothing when it is missing
    assert not (root / "tree").exists() and (elsewhere / "keep" / "f").read_text() == "kept"
    (root / "above").symlink_to(elsewhere)
    with pytest.raises(beneath.Unfit):
        beneath.remove(root, "above/keep")
    assert (elsewhere / "keep" / "f").read_text() == "kept"


def test_a_path_that_leaves_the_directory_is_refused(tmp_path: Path):
    for rel in ("../x", "/etc/passwd", "a//b", "./a"):
        with pytest.raises(ValueError, match="not a path beneath"):
            beneath.read(tmp_path, rel, 100)


# --- the worker's own file operations in what a launch wrote ------------------------------------


def _state(tmp_path: Path) -> Path:
    state = tmp_path / "s" / "fix-a-1"
    state.mkdir(parents=True)
    return state


def test_a_later_round_s_text_is_written_through_no_link_the_launch_left(tmp_path: Path):
    state, elsewhere = _state(tmp_path), tmp_path / "worker-own"
    elsewhere.mkdir()
    (state / ".contraagent").symlink_to(elsewhere)  # what round 1's agent leaves in its HOME
    with confined_in(state), pytest.raises(beneath.Unfit):
        ClaudeBackend()._text_file(SimpleNamespace(label="fix-a"), "system-prompt.md", "TEXT")
    assert not list(elsewhere.rglob("*"))


def test_a_text_written_over_a_fifo_the_launch_left_is_refused_without_waiting(tmp_path: Path):
    state = _state(tmp_path)
    (state / ".contraagent" / "fix-a" / "texts").mkdir(parents=True)
    os.mkfifo(state / ".contraagent" / "fix-a" / "texts" / "system-prompt.md")
    with confined_in(state), pytest.raises(beneath.Unfit):
        ClaudeBackend()._text_file(SimpleNamespace(label="fix-a"), "system-prompt.md", "TEXT")


def test_codex_s_skills_are_made_again_through_no_link_the_launch_left(tmp_path: Path):
    state, elsewhere = _state(tmp_path), tmp_path / "worker-home"
    (elsewhere / "skills" / "precious").mkdir(parents=True)
    (elsewhere / "skills" / "precious" / "SKILL.md").write_text("the worker user's own")
    (state / ".agents").symlink_to(elsewhere)
    with confined_in(state), pytest.raises(beneath.Unfit):
        CodexBackend().skill_home(SimpleNamespace(plugin_dirs=(), label="fix-a", confinement=None))
    assert (elsewhere / "skills" / "precious" / "SKILL.md").read_text() == "the worker user's own"


def test_codex_s_skills_are_linked_in_the_state_directory(tmp_path: Path):
    state, plugin = _state(tmp_path), tmp_path / "plugin"
    (plugin / "skills" / "review").mkdir(parents=True)
    (plugin / "skills" / "review" / "SKILL.md").write_text("review")
    (state / ".agents" / "skills" / "stale").mkdir(parents=True)
    with confined_in(state):
        home = CodexBackend().skill_home(SimpleNamespace(plugin_dirs=(str(plugin),), label="fix-a", confinement=None))
    assert home == state and sorted(p.name for p in (state / ".agents" / "skills").iterdir()) == ["review"]
    assert (state / ".agents" / "skills" / "review" / "SKILL.md").read_text() == "review"


class _KeyFile:
    def bind_credential(self, credential, model="", *, env=None, label=""):
        return CredentialBinding(env={"GOOGLE_APPLICATION_CREDENTIALS": env["KEY_FILE"]})


def test_a_key_file_is_copied_through_no_link_the_launch_left(tmp_path: Path):
    state, victim, key = _state(tmp_path), tmp_path / "worker-file", tmp_path / "key.json"
    (state / ".credentials").mkdir()
    key.write_text('{"type": "service_account"}')
    victim.write_text("the worker's own file")
    (state / ".credentials" / "key.json").symlink_to(victim)
    launch = SimpleNamespace(credential=SimpleNamespace(model_copy=lambda update: None), model="", label="fix-a")
    with pytest.raises(beneath.Unfit):
        confined.credential_env(_KeyFile(), "claude", launch, state, {"KEY_FILE": str(key)})
    assert victim.read_text() == "the worker's own file"


def test_a_key_file_is_copied_owner_only(tmp_path: Path):
    state, key = _state(tmp_path), tmp_path / "key.json"
    key.write_text('{"type": "service_account"}')
    launch = SimpleNamespace(credential=SimpleNamespace(model_copy=lambda update: None), model="", label="fix-a")
    env = confined.credential_env(_KeyFile(), "claude", launch, state, {"KEY_FILE": str(key)})
    copy = state / ".credentials" / "key.json"
    assert env == (("GOOGLE_APPLICATION_CREDENTIALS", str(copy)),) and copy.read_text() == key.read_text()
    assert copy.stat().st_mode & 0o777 == 0o600 and copy.parent.stat().st_mode & 0o777 == 0o700


# --- what a launch's record says once it ended ----------------------------------------------------


def _jail(tmp_path: Path, files: dict[str, str]) -> confined.Confined:
    """A launch's confinement whose copy holds `files`, none of which it may write."""
    place, state = tmp_path / "w", tmp_path / "s"
    state.mkdir()
    for rel, text in files.items():
        (place / rel).parent.mkdir(parents=True, exist_ok=True)
        (place / rel).write_text(text)
    fixed = {rel: hashlib.sha256(text.encode()).hexdigest() for rel, text in files.items()}
    inodes = confined.inodes_of(place, fixed)
    assert isinstance(inodes, dict)
    given = ConfineInput(agent="claude", copy=("h", "w", "1"), state=("h", "s", "1"), socket=("h", "e", "1.sock"), home=("h",))
    plan = confine.compile(confine.MECHANISMS, dataclasses.replace(given, needs=Needs()))
    assert isinstance(plan, Plan)
    given = dataclasses.replace(given, state=host_path(str(state)))
    egress = Egress(tmp_path / "e.sock", ())
    log = tmp_path / "egress.jsonl"
    return confined.Confined(plan, given, egress, "bwrap", bwrap.Host((), ()), place, fixed, log, Confinement(), inodes)


def test_the_mark_is_read_through_no_link_the_launch_left(tmp_path: Path):
    jail = _jail(tmp_path, {})
    jail.started = 1
    secret = tmp_path / "worker-secret"
    secret.write_text("WORKER-SECRET")
    (jail.state / bwrap.MARK).symlink_to(secret)  # the launch replaced enter.py's `ok` with a link
    record, why = jail.finish()
    assert why.startswith("the confinement did not start") and "WORKER-SECRET" not in why
    assert not record["held"]


def test_a_launch_that_started_no_process_under_its_plan_did_not_hold(tmp_path: Path):
    """A backend that ran its agent without the plan's command (`Confined.wrap`) ran it with the
    worker's own rights: nothing says the confinement held."""
    record, why = _jail(tmp_path, {}).finish()
    assert why == "no process of the launch started under its plan" and not record["held"]


def test_a_launch_whose_processes_got_past_enter_held(tmp_path: Path):
    jail = _jail(tmp_path, {"cwd/src/keep.txt": "keep"})
    jail.started = 1
    (jail.state / bwrap.MARK).write_text("ok")
    record, why = jail.finish()
    assert why == "" and record["held"]


def test_a_launch_that_renames_a_directory_above_a_read_only_file_breaks_only_its_own_copy(tmp_path: Path):
    """The read-only file moved with its directory, and a new file took its path: the launch
    fails, and the worker goes on confining (no `broken:`)."""
    jail = _jail(tmp_path, {"cwd/src/keep.txt": "keep"})
    jail.started = 1
    (jail.state / bwrap.MARK).write_text("ok")
    (jail.place / "cwd" / "src").rename(jail.place / "cwd" / "moved")
    (jail.place / "cwd" / "src").mkdir()
    (jail.place / "cwd" / "src" / "keep.txt").write_text("other")
    assert jail.why() == "the launch moved or removed cwd/src/keep.txt, which it could not write, and so broke its own copy"
    (jail.place / "cwd" / "src" / "keep.txt").unlink()
    (jail.place / "cwd" / "src" / "keep.txt").symlink_to(jail.place / "cwd" / "moved" / "keep.txt")
    assert jail.why().startswith("the launch moved or removed cwd/src/keep.txt")


def test_a_read_only_file_whose_content_changed_at_its_path_breaks_the_worker(tmp_path: Path):
    jail = _jail(tmp_path, {"cwd/src/keep.txt": "keep"})
    jail.started = 1
    (jail.state / bwrap.MARK).write_text("ok")
    with open(jail.place / "cwd" / "src" / "keep.txt", "w") as f:  # the same file, written through
        f.write("changed")
    assert jail.why() == "broken: cwd/src/keep.txt, which the launch could not write, changed"


# --- what the worker reads of a copy after a launch, and makes of it for the next ------------------


def _off_thread(call, timeout: float = 10.0):
    """`call()` on a thread, failing the test when it waits longer than `timeout` (a FIFO)."""
    import threading

    got: list[object] = []
    thread = threading.Thread(target=lambda: got.append(call()), daemon=True)
    thread.start()
    thread.join(timeout)
    assert got, "the worker waited"
    return got[0]


def test_the_changes_walk_enters_no_link_and_opens_no_fifo(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    from contraagent._internal.remote import serve

    place, own = tmp_path / "w", tmp_path / "worker-own"
    (place / "cwd" / "src").mkdir(parents=True)
    (own / "d").mkdir(parents=True)
    (own / "secret.txt").write_text("WORKER-SECRET")
    (own / "d" / "inner.txt").write_text("WORKER-SECRET")
    (place / "cwd" / "src" / "a.py").write_text("a")
    (place / "cwd" / "src" / "kept.py").symlink_to(own / "secret.txt")  # was a file the run sent
    (place / "cwd" / "src" / "d").symlink_to(own / "d")
    os.mkfifo(place / "cwd" / "src" / "pipe")
    made = {"src/kept.py": "x"}
    changes = _off_thread(lambda: serve._changes(place, "cwd", ("src/**",), made))
    assert [c[0] for c in changes] == ["src/a.py", "src/kept.py"] and changes[1][1] is None  # the link is no file: removed
    assert "WORKER-SECRET" not in repr(changes)
    monkeypatch.setattr(serve, "MAX_OUTPUT", 0)
    with pytest.raises(beneath.Unfit, match="longer than"):
        serve._changes(place, "cwd", ("src/**",), made)


def test_the_changes_walk_starts_at_no_link(tmp_path: Path):
    from contraagent._internal.remote import serve

    place, own = tmp_path / "w", tmp_path / "worker-own"
    (own / "sub").mkdir(parents=True)
    (own / "sub" / "x.py").write_text("WORKER-SECRET")
    place.mkdir()
    (place / "cwd").symlink_to(own)  # a working directory below a writable one, replaced by a link
    with pytest.raises(beneath.Unfit):
        serve._changes(place, "cwd/sub", ("**",), {})


def test_a_plan_mounts_no_writable_directory_a_launch_of_an_earlier_round_made_a_link(tmp_path: Path):
    """bubblewrap would mount what the link leads to, a directory of the worker's, writable."""
    from contraagent._internal.backends.launch import Launch
    from contraagent._internal.remote.confine import Bwrap, Hello

    place, state, own = tmp_path / "w", tmp_path / "s", tmp_path / "worker-own"
    (place / "cwd").mkdir(parents=True)
    own.mkdir()
    (place / "cwd" / "src").symlink_to(own)
    launch = Launch(prompt="p", label="fix-a", cwd=place / "cwd", confinement=Confinement(write=("src",)))
    worker = confined.Worker(tmp_path, tmp_path / "records.json", Hello("linux", Bwrap.FOUND), bwrap.Host((), ()), "bwrap")
    made = confined.confine(worker, "claude", launch, Needs(), place, state, tmp_path / "e.sock", tmp_path / "egress.jsonl", {})
    assert isinstance(made, str) and made.startswith("its copy is not as the worker made it")
    assert not any(own.iterdir())


def test_codex_s_rollout_is_found_and_read_through_no_link_the_launch_left(tmp_path: Path):
    from contraagent._internal.backends.codex.wire import RolloutTail, find_rollout

    state, own = tmp_path / "s", tmp_path / "worker-own"
    (own / "12" / "16").mkdir(parents=True)
    (own / "12" / "16" / "rollout-1-t1.jsonl").write_text('{"WORKER-SECRET": 1}\n')
    (state / "sessions").mkdir(parents=True)
    (state / "sessions" / "2026").symlink_to(own)
    assert find_rollout(state, "t1", written=True) is None
    assert find_rollout(state, "t1") is not None  # a host's own codex home is followed as before
    day = state / "sessions" / "2027" / "01" / "02"
    day.mkdir(parents=True)
    (day / "rollout-1-t2.jsonl").symlink_to(own / "12" / "16" / "rollout-1-t1.jsonl")
    os.mkfifo(day / "rollout-1-t3.jsonl")
    assert find_rollout(state, "t2", written=True) is None and find_rollout(state, "t3", written=True) is None
    tail = RolloutTail(state, written=True)
    tail.path = day / "rollout-1-t3.jsonl"  # as found while it was a file, then made a FIFO
    _off_thread(lambda: tail.read("t3", ended=True))
    assert tail.unfit and "WORKER-SECRET" not in repr(tail.rollout)
