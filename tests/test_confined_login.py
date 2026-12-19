"""A confined launch's copy of its login: what Claude Code's `.credentials.json` and Codex's
`auth.json` name (`Backend.read_login`), the worker's write-back of a launch's copy
(`confined.Placed.settle`) on files of each, and a confined launch on a worker of this host whose
coding agent refreshes its copy (`tests/remote/confined_worker.py`, `attempts.py`).

A copy is written back over the worker's login only when it is a login of the same account,
newer; any other copy is discarded with the reason, and the worker's login stays byte for byte
as it was."""

from __future__ import annotations

import base64
import json
import os
import sys
from collections.abc import Callable
from pathlib import Path

import pytest
from pydantic import BaseModel

from contraagent import Pipeline, agent_task
from contraagent._internal.backends.claude.backend import ClaudeBackend
from contraagent._internal.backends.codex.backend import CodexBackend
from contraagent._internal.backends.launch import Login
from contraagent._internal.backends.logins import LOGIN_LIMIT, LoginFile
from contraagent._internal.remote import confined
from contraagent._internal.remote.confine import LoginOutcome
from contraagent._internal.testing.stub import StubAgent
from contraagent.config import PipelineConfig
from test_confined import HERE, needs_bwrap, outside_tmp  # noqa: F401  (a fixture)

pytestmark = pytest.mark.skipif(sys.platform == "win32", reason="a worker runs on Linux and macOS")

ACCOUNT = "4f6c1c2e-7f0a-4f43-9a55-0d3e3b2a9c11"
OTHER = "0b8e5d1a-2c3f-4e5d-8f9a-1b2c3d4e5f60"


def claude_login(account: str | None, expires: int, token: str = "a") -> bytes:
    """A `.credentials.json` of the shape Claude Code 2.1.347 writes (its secrets made up)."""
    oauth: dict = {
        "accessToken": f"sk-ant-oat01-{token}",
        "refreshToken": f"sk-ant-ort01-{token}",
        "expiresAt": expires,
        "refreshTokenExpiresAt": expires + 10**9,
        "scopes": ["user:inference", "user:profile"],
        "subscriptionType": "max",
        "rateLimitTier": "default_claude_max_20x",
        "organizationUuid": "9d0c2b1a-0000-4000-8000-000000000000",
    }
    if account is not None:
        oauth["accountUuid"] = account
    return json.dumps({"claudeAiOauth": oauth}).encode()


def _jwt(claims: dict) -> str:
    body = base64.urlsafe_b64encode(json.dumps(claims).encode()).rstrip(b"=").decode()
    return f"eyJhbGciOiJSUzI1NiJ9.{body}.c2ln"


def codex_login(account: str | None, refreshed: str, token: str = "a", email: str = "dev@example.com") -> bytes:
    """An `auth.json` of the shape Codex 0.162.1 writes for a ChatGPT login (its tokens made up)."""
    tokens: dict = {
        "id_token": _jwt({"email": email, "https://api.openai.com/auth": {"chatgpt_plan_type": "pro"}}),
        "access_token": _jwt({"token": token}),
        "refresh_token": f"rt_{token}",
    }
    if account is not None:
        tokens["account_id"] = account
    return json.dumps({"auth_mode": "chatgpt", "OPENAI_API_KEY": None, "tokens": tokens, "last_refresh": refreshed}).encode()


#: Each coding agent's file, its name, and a login of it: of an account, refreshed at a step
#: (0, 1, 2: later each), with a token.
CLIS: dict[str, tuple[str, Callable[[str | None, int, str], bytes], Callable[[bytes], Login | None]]] = {
    "claude": (
        ".credentials.json",
        lambda account, step, token: claude_login(account, 1797430258461 + step * 3_600_000, token),
        ClaudeBackend(base_env={}).read_login,
    ),
    "codex": (
        "auth.json",
        lambda account, step, token: codex_login(account, f"2026-12-1{step}T14:46:28.755306937Z", token),
        CodexBackend(base_env={}).read_login,
    ),
}


def test_claude_s_login_names_its_account_and_expiry():
    assert ClaudeBackend(base_env={}).read_login(claude_login(ACCOUNT, 5)) == Login(ACCOUNT, 5)
    assert ClaudeBackend(base_env={}).read_login(claude_login(None, 5)) == Login(None, 5)
    for data in (b"{}", b"[]", b"not json", json.dumps({"claudeAiOauth": {"accessToken": "a", "expiresAt": 1}}).encode()):
        assert ClaudeBackend(base_env={}).read_login(data) is None, data
    bad = json.loads(claude_login(ACCOUNT, 5))
    bad["claudeAiOauth"]["expiresAt"] = "soon"
    assert ClaudeBackend(base_env={}).read_login(json.dumps(bad).encode()) is None


def test_codex_s_login_names_its_account_with_its_email_and_its_last_refresh():
    got = CodexBackend(base_env={}).read_login(codex_login(ACCOUNT, "2026-12-10T14:46:28.755306937Z"))
    assert got == Login(f"{ACCOUNT} dev@example.com", 1796913988755)
    assert CodexBackend(base_env={}).read_login(codex_login(None, "2026-12-10T14:46:28Z")) == Login(None, 1796913988000)
    other = CodexBackend(base_env={}).read_login(codex_login(ACCOUNT, "2026-12-10T14:46:28Z", email="other@example.com"))
    assert other is not None and other.account == f"{ACCOUNT} other@example.com"
    key = json.dumps({"auth_mode": "apikey", "OPENAI_API_KEY": "sk-x", "tokens": None, "last_refresh": None}).encode()
    for data in (key, b"{}", b"not json", codex_login(ACCOUNT, "yesterday")):
        assert CodexBackend(base_env={}).read_login(data) is None, data


def _placed(tmp_path: Path, cli: str) -> tuple[confined.Placed, Path, Path, Callable[[str | None, int, str], bytes]]:
    """The worker's login of `cli` (the account, step 1) and a launch's state directory with a copy
    of it."""
    name, login, parse = CLIS[cli]
    own = tmp_path / "own"
    own.mkdir()
    (own / name).write_bytes(login(ACCOUNT, 1, "own"))
    (own / name).chmod(0o600)
    state = tmp_path / "state"
    state.mkdir()
    placed = confined.place_login(LoginFile(own / name), state, parse)
    assert (state / name).read_bytes() == (own / name).read_bytes() and (state / name).stat().st_mode & 0o777 == 0o600
    return placed, own / name, state / name, login


@pytest.mark.parametrize("cli", sorted(CLIS))
def test_a_refreshed_copy_of_the_same_account_is_written_back(tmp_path: Path, cli: str):
    placed, source, copy, login = _placed(tmp_path, cli)
    copy.write_bytes(login(ACCOUNT, 2, "refreshed"))
    assert placed.settle(copy.parent) == (LoginOutcome.WRITTEN, "")
    assert source.read_bytes() == login(ACCOUNT, 2, "refreshed")
    assert source.stat().st_mode & 0o777 == 0o600
    assert sorted(p.name for p in source.parent.iterdir()) == [source.name]  # no file of the replace is left


def _change(case: str, copy: Path, login: Callable[[str | None, int, str], bytes]) -> str:
    """Change a launch's copy as `case` says; the outcome the worker gives it."""
    match case:
        case "other account":
            copy.write_bytes(login(OTHER, 2, "theirs"))
            return "other_account"
        case "older":
            copy.write_bytes(login(ACCOUNT, 0, "old"))
            return "not_newer"
        case "as old":
            copy.write_bytes(login(ACCOUNT, 1, "again"))
            return "not_newer"
        case "no account":
            copy.write_bytes(login(None, 2, "anyone"))
            return "unnamed"
        case "malformed":
            copy.write_bytes(b'{"claudeAiOauth": {}, "tokens": {}}')
            return "malformed"
        case "a link to a newer login":
            theirs = copy.parent.parent / "theirs"
            theirs.write_bytes(login(ACCOUNT, 2, "linked"))
            copy.unlink()
            copy.symlink_to(theirs)
            return "unfit"
        case "a FIFO":
            copy.unlink()
            os.mkfifo(copy)
            return "unfit"
        case "too large":
            copy.write_bytes(login(ACCOUNT, 2, "x" * LOGIN_LIMIT))
            return "unfit"
        case "removed":
            copy.unlink()
            return "unfit"
    return "unchanged"


#: Copies the worker does not write back.
KEPT = [
    "unchanged",
    "other account",
    "older",
    "as old",
    "no account",
    "malformed",
    "a link to a newer login",
    "a FIFO",
    "too large",
    "removed",
]


@pytest.mark.parametrize("case", KEPT)
@pytest.mark.parametrize("cli", sorted(CLIS))
def test_any_other_copy_is_discarded_with_the_reason_and_the_worker_s_login_stays(tmp_path: Path, cli: str, case: str):
    placed, source, copy, login = _placed(tmp_path, cli)
    before = source.read_bytes()
    expected = _change(case, copy, login)
    outcome, why = placed.settle(copy.parent)
    assert outcome.value == expected
    assert source.read_bytes() == before and not source.is_symlink()
    assert sorted(p.name for p in source.parent.iterdir()) == [source.name]
    if expected == "unchanged":
        assert why == ""
    else:
        assert why.startswith(confined._KEPT[outcome]), why
    if expected == "unfit" and case != "removed":
        assert "symbolic link or not a regular file" in why or "longer than" in why, why


@pytest.mark.parametrize("cli", sorted(CLIS))
def test_a_copy_is_not_written_over_a_worker_login_that_is_gone_or_newer(tmp_path: Path, cli: str):
    placed, source, copy, login = _placed(tmp_path, cli)
    copy.write_bytes(login(ACCOUNT, 2, "refreshed"))
    source.write_bytes(login(ACCOUNT, 3, "refreshed on the host"))  # the host refreshed it during the launch
    assert placed.settle(copy.parent)[0] is LoginOutcome.NOT_NEWER
    assert source.read_bytes() == login(ACCOUNT, 3, "refreshed on the host")
    source.unlink()
    assert placed.settle(copy.parent)[0] is LoginOutcome.SOURCE
    assert not source.exists()


def test_a_copy_placed_again_replaces_a_link_a_launch_before_left(tmp_path: Path):
    placed, source, copy, login = _placed(tmp_path, "claude")
    elsewhere = tmp_path / "elsewhere"
    elsewhere.write_text("kept")
    copy.unlink()
    copy.symlink_to(elsewhere)
    confined.place_login(LoginFile(source), copy.parent, placed.parse)
    assert not copy.is_symlink() and copy.read_bytes() == source.read_bytes() and elsewhere.read_text() == "kept"


def test_a_launch_on_a_login_the_worker_lacks_is_refused(tmp_path: Path):
    with pytest.raises(FileNotFoundError, match="no login file at"):
        confined.place_login(LoginFile(tmp_path / "none" / ".credentials.json"), tmp_path, CLIS["claude"][2])


# --- a confined launch that refreshes its copy ------------------------------------------------


class Attempted(BaseModel):
    own: dict[str, str]
    child: dict[str, str]


def _run(tmp_path: Path, cache: Path, refreshed: dict) -> tuple[Path, dict]:
    project = tmp_path / "project"
    (project / "src").mkdir(parents=True)
    (project / "docs").mkdir()
    (project / "docs" / "a.md").write_text("doc")
    (project / "src" / "keep.txt").write_text("keep")
    (tmp_path / "host-secret.txt").write_text("host")
    source = tmp_path / "own" / "login.json"
    source.parent.mkdir()
    source.write_text(json.dumps({"account": "a", "fresh": 1, "token": "own"}))
    worker = ["env", f"XDG_CACHE_HOME={cache}", f"ATTEMPT_LOGIN_SOURCE={source}", sys.executable, str(HERE / "confined_worker.py")]
    config = PipelineConfig(
        {
            "workers": {"box": {"command": worker, "timeout_grace_s": 5, "kill_grace_s": 11}},
            "credentials": {"login": {"type": "subscription"}},
            "tasks": {
                "fix": {"agent": "stub", "worker": "box", "credential": "login", "confinement": {"read": ["docs/**"], "write": ["src"]}}
            },
        }
    )
    env = {"ATTEMPT_HIDDEN": str(tmp_path / "host-secret.txt"), "ATTEMPT_LOGIN": json.dumps(refreshed)}
    pipeline = Pipeline(
        config, runs_dir=tmp_path / "runs", backends=StubAgent().backends(), cwd=project, env=env, progress=lambda line: None
    )
    fix = agent_task(
        "fix", instructions="Fix.", output=Attempted, changes=["src/**"], table={"max_turns": 3, "timeout_s": 60, "max_corrections": 0}
    )

    async def flow():
        await fix("a")

    assert pipeline.run(flow).ok
    row = json.loads(next((tmp_path / "runs").glob("*/launches.jsonl")).read_text().splitlines()[-1])
    return source, row["confinement"]


@needs_bwrap
def test_a_confined_launch_s_refreshed_login_comes_back_to_the_worker(tmp_path: Path, outside_tmp: Path):  # noqa: F811
    source, record = _run(tmp_path, outside_tmp, {"account": "a", "fresh": 2, "token": "refreshed"})
    assert record["held"] and record["login"] == "written" and record["login_why"] == ""
    assert json.loads(source.read_text()) == {"account": "a", "fresh": 2, "token": "refreshed"}


@needs_bwrap
def test_a_confined_launch_that_puts_another_account_in_its_copy_leaves_the_worker_s_login(
    tmp_path: Path,
    outside_tmp: Path,  # noqa: F811
):
    source, record = _run(tmp_path, outside_tmp, {"account": "b", "fresh": 9, "token": "theirs"})
    assert record["held"] and record["login"] == "other_account"
    assert record["login_why"] == "the copy names another account than the worker's own login"
    assert json.loads(source.read_text()) == {"account": "a", "fresh": 1, "token": "own"}
