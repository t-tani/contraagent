"""omp confined on a worker of this host: what its backend needs (`OmpBackend.confined`), its
login as a confined launch gets a copy of one (`OmpLogin`: the row of the route's provider in
`agent.db`), the worker's write-back of a launch's copy (`confined.Placed.settle`), and a
confined launch whose coding agent is a script under omp's name that reads its copy, refreshes
it and prints a recording of the real CLI (`tests/fixtures/omp/<version>/json.jsonl`).

A copy is written back into the worker's row only when it is a login of the same account,
newer, and the worker's row did not change meanwhile; any other copy is discarded with the
reason, and the worker's `agent.db` keeps its row as it was. A launch of the real CLI is a live
test (`tests/live/test_live_confined.py`)."""

from __future__ import annotations

import json
import os
import shutil
import sqlite3
import sys
from contextlib import closing
from dataclasses import replace
from pathlib import Path

import pytest
from pydantic import BaseModel

from contraagent import Pipeline, agent_task
from contraagent._internal.backends.base import SYSTEM_PATH, is_metered
from contraagent._internal.backends.credentials import parse_credential
from contraagent._internal.backends.launch import Confinement, Launch, Limits, Login
from contraagent._internal.backends.omp import backend as omp_backend
from contraagent._internal.backends.omp import login as omp_login
from contraagent._internal.backends.omp.backend import ISOLATION, OmpBackend
from contraagent._internal.backends.omp.login import CONFINED_STORE, OmpLogin
from contraagent._internal.backends.omp.rpc import OmpRpcBackend
from contraagent._internal.backends.process import confined_in
from contraagent._internal.remote import confined
from contraagent._internal.remote.confine import STATE_VARIABLES, LoginOutcome
from contraagent.config import PipelineConfig
from fake_cli import write_fake_cli
from test_confined import needs_bwrap, outside_tmp  # noqa: F401  (a fixture)

pytestmark = pytest.mark.skipif(sys.platform == "win32", reason="a worker runs on Linux and macOS")

FIXTURES = Path(__file__).parent / "fixtures"
ACCOUNT = "4f6c1c2e-7f0a-4f43-9a55-0d3e3b2a9c11"
OTHER = "0b8e5d1a-2c3f-4e5d-8f9a-1b2c3d4e5f60"
#: When the worker's login expires (step 1); a refresh makes it later.
EXPIRES = 1797430258461

#: The tables of omp 19.6.0's `agent.db` that hold its logins, as it defines them; and others of
#: it, which no copy holds: a table of every session's usage, and the triggers that count each
#: change of a login.
SCHEMA = """
CREATE TABLE auth_schema_version (id INTEGER PRIMARY KEY CHECK (id = 1), version INTEGER NOT NULL);
CREATE TABLE auth_credentials (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    provider TEXT NOT NULL,
    credential_type TEXT NOT NULL,
    data TEXT NOT NULL,
    disabled_cause TEXT DEFAULT NULL,
    identity_key TEXT DEFAULT NULL,
    created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s','now') AS INTEGER)),
    updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s','now') AS INTEGER))
, salt TEXT DEFAULT NULL);
CREATE INDEX idx_auth_provider ON auth_credentials(provider);
CREATE TABLE auth_change_revision (id INTEGER PRIMARY KEY CHECK (id = 1), revision INTEGER NOT NULL);
INSERT INTO auth_change_revision VALUES (1, 0);
CREATE TRIGGER auth_change_revision_auth_credentials_update AFTER UPDATE ON auth_credentials
    BEGIN UPDATE auth_change_revision SET revision = revision + 1 WHERE id = 1; END;
CREATE TABLE usage_history (id INTEGER PRIMARY KEY, provider TEXT, used REAL);
INSERT INTO usage_history (provider, used) VALUES ('anthropic', 0.5);
INSERT INTO auth_schema_version VALUES (1, 9);
"""


def omp_data(account: str | None, step: int, token: str = "a", email: str = "dev@example.com") -> str:
    """The `data` of an OAuth login of omp's (its tokens made up): of an account, expiring at a
    step (0, 1, 2: later each)."""
    data: dict = {"access": f"sk-ant-oat01-{token}", "refresh": f"sk-ant-ort01-{token}", "expires": EXPIRES + step * 3_600_000}
    if account is not None:
        data |= {"accountId": account, "email": email, "orgId": "9d0c2b1a-0000-4000-8000-000000000000"}
    return json.dumps(data)


def make_store(path: Path, rows: list[tuple[str, str, str | None, str | None]]) -> Path:
    """An `agent.db` of omp's at `path`, in WAL mode as omp keeps it, with `rows` of
    `auth_credentials`: (provider, data, disabled_cause, salt) each, ids from 1."""
    path.parent.mkdir(parents=True, exist_ok=True)
    with closing(sqlite3.connect(path)) as db:
        db.execute("PRAGMA journal_mode = WAL")
        db.executescript(SCHEMA)
        for provider, data, disabled, salt in rows:
            columns = "provider, credential_type, data, disabled_cause, identity_key, salt"
            identity = f"email:dev@example.com|org:{provider}"
            row = (provider, data, disabled, identity, salt)
            db.execute(f"INSERT INTO auth_credentials ({columns}) VALUES (?, 'oauth', ?, ?, ?, ?)", row)
        db.commit()
    return path


def rows_of(path: Path) -> list[tuple]:
    with closing(sqlite3.connect(path)) as db:
        return db.execute("SELECT id, provider, data, disabled_cause, updated_at FROM auth_credentials ORDER BY id").fetchall()


def _credential(table: dict, model: str = "", limits: Limits | None = None) -> Launch:
    return Launch(prompt="", model=model, credential=parse_credential("c", table), limits=limits or Limits())


# --- what omp needs -----------------------------------------------------------------------------


def test_omp_needs_its_program_its_overlay_and_the_names_of_its_provider(tmp_path: Path):
    bindir = tmp_path / "bin"
    versions = tmp_path / "share" / "tern" / "omp" / "versions"
    versions.mkdir(parents=True)
    (versions / "19.6.0").write_bytes(b"\x7fELF")
    (versions / "19.6.0").chmod(0o755)
    bindir.mkdir()
    (bindir / "omp").symlink_to(versions / "19.6.0")
    backend = OmpBackend(base_env={"PATH": str(bindir), "HOME": str(tmp_path)})
    needs = backend.confined(_credential({"type": "api_key", "provider": "anthropic", "key": "env:K"}, "anthropic/claude-haiku-5-5"))
    assert needs is not None and needs.login is None
    assert needs.install == (str(bindir / "omp"), str(versions / "19.6.0"))
    env = dict(needs.env)
    assert env == {"CLAUDE_CONFIG_DIR": str(ISOLATION), "PATH": os.pathsep.join((str(bindir), *SYSTEM_PATH))}
    assert needs.names == ("api.anthropic.com",)
    names = {
        "openai": ({"type": "api_key", "provider": "openai", "key": "env:K"}, ("api.openai.com",)),
        "opencode-go": ({"type": "api_key", "provider": "opencode-go", "key": "env:K"}, ("opencode.ai",)),
        "opencode-zen": ({"type": "api_key", "provider": "opencode-zen", "key": "env:K"}, ("opencode.ai",)),
        "oauth_token": ({"type": "oauth_token", "token": "env:T"}, ("api.anthropic.com",)),
        "gateway": ({"type": "gateway", "base_url": "https://llm.example.com:8443/v1", "token": "env:T"}, ("llm.example.com:8443",)),
    }
    for table, expected in names.values():
        got = backend.confined(_credential(table))
        assert got is not None and got.names == expected and got.login is None, table
    refused = [
        {"type": "api_key", "provider": "mistral", "key": "env:K"},
        {"type": "bedrock", "region": "us-east-1", "bearer": "env:B"},
    ]
    for table in refused:
        assert backend.confined(_credential(table)) is None, table
    assert backend.confined(_credential({"type": "ambient"}, "claude-haiku-5-5")) is None  # no provider to read a login of
    key = {"type": "api_key", "provider": "anthropic", "key": "env:K"}
    denied = backend.confined(_credential(key, limits=Limits(disallowed_tools=("Bash",))))
    assert denied is not None and "CONTRAAGENT_OMP_DENY" in dict(denied.env)


def test_omp_on_a_login_needs_the_row_of_its_provider_and_the_login_s_names(tmp_path: Path):
    backend = OmpBackend(base_env={"PATH": "", "HOME": str(tmp_path)})
    anthropic = ("api.anthropic.com", "platform.claude.com", "claude.ai")
    own = backend.confined(_credential({"type": "subscription"}))
    assert own is not None and own.names == anthropic
    assert own.login == OmpLogin(tmp_path / ".omp" / "agent" / "agent.db", "anthropic")
    chatgpt = backend.confined(_credential({"type": "subscription", "provider": "openai", "profile": "work"}))
    assert chatgpt is not None and chatgpt.names == ("chatgpt.com", "auth.openai.com")
    assert chatgpt.login == OmpLogin(tmp_path / ".omp" / "profiles" / "work" / "agent" / "agent.db", "openai-codex")
    elsewhere = OmpBackend(base_env={"PATH": "", "HOME": str(tmp_path), "PI_CODING_AGENT_DIR": str(tmp_path / "pi")})
    ambient = elsewhere.confined(_credential({"type": "ambient"}, "openai-codex/gpt-5.6-luna"))
    assert ambient is not None and ambient.names == ("chatgpt.com", "auth.openai.com")
    assert ambient.login == OmpLogin(tmp_path / "pi" / "agent.db", "openai-codex")


def _plugins(home: Path, dev: Path) -> Path:
    """omp's directory of installed plugins in `home`: a plugin `omp plugin link` linked from
    `dev`, whose extension adds the provider `fake-ext`, and one installed in it."""
    dev.mkdir(parents=True, exist_ok=True)
    (dev / "package.json").write_text(json.dumps({"name": "fake-ext", "omp": {"extensions": ["./index.ts"]}}))
    (dev / "index.ts").write_text("export default function (pi) { pi.registerProvider('fake-ext', {}); }\n")
    plugins = home / ".omp" / "plugins"
    (plugins / "node_modules" / "@team" / "kept").mkdir(parents=True)
    (plugins / "package.json").write_text(json.dumps({"dependencies": {"fake-ext": f"link:{dev}", "@team/kept": "1.0.0"}}))
    (plugins / "node_modules" / "fake-ext").symlink_to(dev)
    return plugins


def _asking(table: dict, model: str, add_ons: bool = True) -> Launch:
    return Launch(prompt="", model=model, credential=parse_credential("c", table), confinement=Confinement(add_ons=add_ons))


def test_omp_on_a_login_of_a_provider_an_extension_adds_needs_its_row_and_shows_its_plugins_when_asked(tmp_path: Path):
    plugins = _plugins(tmp_path, tmp_path / "dev" / "fake-ext")
    backend = OmpBackend(base_env={"PATH": "", "HOME": str(tmp_path)})
    login = {"type": "subscription", "provider": "fake-ext"}
    own = backend.confined(_asking(login, "fake-ext/m1"))
    assert own is not None and own.names == ()  # its hosts are the kind's confinement.network's to list
    assert own.login == OmpLogin(tmp_path / ".omp" / "agent" / "agent.db", "fake-ext")
    agent = tmp_path / ".omp" / "agent"
    assert own.add_ons == (str(plugins), str(agent / "extensions"), str(agent / "skills"))
    assert own.links == ((".omp/plugins", str(plugins)),)
    assert str(tmp_path / ".omp" / "agent" / "agent.db") in own.secrets and str(tmp_path / ".omp" / "agent" / "config.yml") in own.secrets
    unasked = backend.confined(_asking(login, "fake-ext/m1", add_ons=False))
    assert unasked is not None and unasked.add_ons == () and unasked.links == () and unasked.secrets == own.secrets
    ambient = backend.confined(_asking({"type": "ambient"}, "fake-ext/m1"))
    assert ambient is not None and ambient.login == own.login and ambient.links == own.links
    work = backend.confined(_asking({**login, "profile": "work"}, "fake-ext/m1"))
    profile = tmp_path / ".omp" / "profiles" / "work"
    assert work is not None
    assert work.add_ons == (str(profile / "plugins"), str(profile / "agent" / "extensions"), str(profile / "agent" / "skills"))
    assert work.login == OmpLogin(tmp_path / ".omp" / "profiles" / "work" / "agent" / "agent.db", "fake-ext")
    assert backend.confined(_asking({"type": "api_key", "provider": "fake-ext", "key": "env:K"}, "fake-ext/m1")) is None
    xdg = tmp_path / "xdg"
    (xdg / "omp" / "plugins").mkdir(parents=True)
    assert omp_backend.plugins_dir({"HOME": str(tmp_path), "XDG_DATA_HOME": str(xdg)}) == xdg / "omp" / "plugins"
    agent = {"HOME": str(tmp_path), "XDG_DATA_HOME": str(xdg), "PI_CODING_AGENT_DIR": str(tmp_path / "pi")}
    assert omp_backend.plugins_dir(agent) == plugins  # omp reads no XDG_DATA_HOME once its agent directory is moved


def _overlays(argv: list[str]) -> list[str]:
    return [argv[i + 1] for i, a in enumerate(argv) if a == "--config"]


@pytest.mark.parametrize("rpc", [False, True])
def test_a_confined_omp_launch_that_asks_for_add_ons_names_its_agent_directory_s_extensions_and_skills(tmp_path: Path, rpc: bool):
    """omp finds the extensions and skills of its agent directory by its `native` discovery, which
    the overlay of every launch turns off, since it also reads the project's `.omp/`. A confined
    launch that asks for its add-ons names those two folders in an overlay of its own, a file of
    its state directory; any other launch has the one overlay."""
    agent = tmp_path / "home" / ".omp" / "agent"
    (agent / "extensions" / "tool").mkdir(parents=True)
    (agent / "extensions" / "own.ts").write_text("export default function () {}\n")
    (agent / "extensions" / "tool" / "index.ts").write_text("export default function () {}\n")
    (agent / "skills" / "own-skill").mkdir(parents=True)
    (agent / "skills" / "own-skill" / "SKILL.md").write_text("---\nname: own-skill\ndescription: d\n---\n")
    cls = OmpRpcBackend if rpc else OmpBackend
    backend = cls(base_env={"PATH": "", "HOME": str(tmp_path / "home")})
    state = tmp_path / "state"
    state.mkdir()
    credential = parse_credential("c", {"type": "subscription"})
    launch = Launch(prompt="p", label="t", model="anthropic/m", cwd=tmp_path, credential=credential, confinement=Confinement(add_ons=True))
    assert _overlays(backend.argv(launch)) == [str(ISOLATION / "config.yml")]  # not confined
    with confined_in(state):
        unasked = replace(launch, confinement=Confinement())
        assert _overlays(backend.argv(unasked)) == [str(ISOLATION / "config.yml")]
        given = _overlays(backend.argv(launch))
        assert given[0] == str(ISOLATION / "config.yml") and Path(given[1]).is_relative_to(state)
        named = {"extensions": [str(agent / "extensions")], "skills": {"customDirectories": [str(agent / "skills")]}}
        assert json.loads(Path(given[1]).read_text()) == named
        shutil.rmtree(agent / "skills")
        assert json.loads(Path(_overlays(backend.argv(launch))[1]).read_text()) == {"extensions": [str(agent / "extensions")]}
        shutil.rmtree(agent / "extensions")
        assert _overlays(backend.argv(launch)) == [str(ISOLATION / "config.yml")]  # nothing to name


def test_a_login_of_a_provider_an_extension_adds_is_billed_as_its_credential_says(tmp_path: Path):
    make_store(tmp_path / ".omp" / "agent" / "agent.db", [("fake-ext", omp_data(ACCOUNT, 1), None, None)])
    backend = OmpBackend(base_env={"PATH": "", "HOME": str(tmp_path)})
    login = parse_credential("c", {"type": "subscription", "provider": "fake-ext"})
    assert not is_metered(backend, login, "fake-ext/m1")  # a login: flat-rate, as the backend judges it
    assert is_metered(backend, parse_credential("c", {"type": "subscription", "provider": "fake-ext", "billing": "metered"}), "fake-ext/m1")
    assert not is_metered(backend, parse_credential("c", {"type": "ambient"}), "fake-ext/m1")  # its row is an OAuth login


def test_a_confined_launch_s_copy_is_where_its_omp_reads_its_logins():
    assert STATE_VARIABLES["omp"][0] == ("PI_CODING_AGENT_DIR", ("agent",))
    assert CONFINED_STORE == "agent/agent.db"


def test_omp_s_login_names_its_account_with_its_email_and_its_expiry():
    read = OmpBackend(base_env={}).read_login
    assert read(omp_data(ACCOUNT, 1).encode()) == Login(f"{ACCOUNT} dev@example.com", EXPIRES + 3_600_000)
    assert read(omp_data(None, 0).encode()) == Login(None, EXPIRES)
    other = read(omp_data(ACCOUNT, 0, email="other@example.com").encode())
    assert other is not None and other.account == f"{ACCOUNT} other@example.com"
    bad = json.loads(omp_data(ACCOUNT, 1))
    key = json.dumps({"key": "sk-ant-api03-x"}).encode()
    for data in (b"{}", b"[]", b"not json", key, json.dumps({**bad, "expires": "soon"}).encode()):
        assert read(data) is None, data


# --- the copy and its write-back ------------------------------------------------------------------


def _placed(tmp_path: Path) -> tuple[confined.Placed, Path, Path]:
    """The worker's `agent.db` (a disabled login of the provider, its login, another provider's) and
    a launch's state directory with a copy of its login."""
    own = make_store(
        tmp_path / "own" / "agent.db",
        [
            ("anthropic", omp_data(ACCOUNT, 0, "old"), "invalid_grant", None),
            ("anthropic", omp_data(ACCOUNT, 1, "own"), None, None),
            ("openai-codex", omp_data(OTHER, 1, "codex"), None, None),
        ],
    )
    state = tmp_path / "state"
    state.mkdir()
    placed = confined.place_login(OmpLogin(own, "anthropic"), state, OmpBackend(base_env={}).read_login)
    return placed, own, state / CONFINED_STORE


def _set(copy: Path, data: str, *, where: str = "provider = 'anthropic'") -> None:
    """Change the launch's copy as omp does, in WAL mode, leaving the change in the log."""
    db = sqlite3.connect(copy)
    db.execute("PRAGMA journal_mode = WAL")
    db.execute("PRAGMA wal_autocheckpoint = 0")
    db.execute(f"UPDATE auth_credentials SET data = ? WHERE {where}", (data,))
    db.commit()
    _open.append(db)  # open until the test ends, so its log is not folded into the file


_open: list[sqlite3.Connection] = []


@pytest.fixture(autouse=True)
def _close_copies():
    yield
    while _open:
        _open.pop().close()


def test_a_copy_holds_the_provider_s_row_alone_as_the_worker_keeps_it(tmp_path: Path):
    placed, own, copy = _placed(tmp_path)
    assert placed.placed == omp_data(ACCOUNT, 1, "own").encode()
    assert copy.stat().st_mode & 0o777 == 0o600
    with closing(sqlite3.connect(copy)) as db:
        assert sorted(r[0] for r in db.execute("SELECT name FROM sqlite_master WHERE type = 'table'")) == [
            "auth_credentials",
            "auth_schema_version",
            "sqlite_sequence",
        ]
        with closing(sqlite3.connect(own)) as theirs:
            assert db.execute("SELECT * FROM auth_credentials").fetchall() == [
                r for r in theirs.execute("SELECT * FROM auth_credentials WHERE id = 2")
            ]
        assert db.execute("SELECT version FROM auth_schema_version").fetchall() == [(9,)]


def test_a_copy_placed_again_replaces_what_a_launch_before_left(tmp_path: Path):
    placed, own, copy = _placed(tmp_path)
    (copy.parent / "agent.db-wal").write_bytes(b"a log of another database")
    copy.unlink()
    elsewhere = tmp_path / "elsewhere"
    elsewhere.write_text("kept")
    copy.symlink_to(elsewhere)
    confined.place_login(placed.store, copy.parent.parent, placed.parse)
    assert not copy.is_symlink() and elsewhere.read_text() == "kept"
    assert not (copy.parent / "agent.db-wal").exists()
    assert placed.store.read_copy(copy.parent.parent) == placed.placed


def test_a_refreshed_copy_of_the_same_account_is_written_back_into_the_worker_s_row(tmp_path: Path):
    placed, own, copy = _placed(tmp_path)
    before = rows_of(own)
    _set(copy, omp_data(ACCOUNT, 2, "refreshed"))
    assert (copy.parent / "agent.db-wal").stat().st_size > 0  # read back with its log
    assert placed.settle(copy.parent.parent) == (LoginOutcome.WRITTEN, "")
    after = rows_of(own)
    assert after[1][2] == omp_data(ACCOUNT, 2, "refreshed") and after[1][4] >= before[1][4]
    assert [after[0], after[2]] == [before[0], before[2]]  # no other row changes
    with closing(sqlite3.connect(own)) as db:
        assert db.execute("SELECT revision FROM auth_change_revision").fetchone() == (1,)  # omp's own trigger saw it
        assert db.execute("SELECT count(*) FROM usage_history").fetchone() == (1,)


def _change(case: str, copy: Path) -> str:
    """Change a launch's copy as `case` says; the outcome the worker gives it."""
    match case:
        case "other account":
            _set(copy, omp_data(OTHER, 2, "theirs"))
            return "other_account"
        case "other email":
            _set(copy, omp_data(ACCOUNT, 2, "theirs", email="other@example.com"))
            return "other_account"
        case "older":
            _set(copy, omp_data(ACCOUNT, 0, "old"))
            return "not_newer"
        case "as old":
            _set(copy, omp_data(ACCOUNT, 1, "again"))
            return "not_newer"
        case "no account":
            _set(copy, omp_data(None, 2, "anyone"))
            return "unnamed"
        case "malformed":
            _set(copy, json.dumps({"key": "sk-ant-api03-x"}))
            return "malformed"
        case "disabled":
            with closing(sqlite3.connect(copy)) as db:
                db.execute("UPDATE auth_credentials SET disabled_cause = 'invalid_grant', data = ?", (omp_data(ACCOUNT, 2, "r"),))
                db.commit()
            return "malformed"
        case "not a database":
            copy.write_bytes(b"SQLite format 3\x00" + b"\xff" * 4096)
            return "malformed"
        case "a view":
            with closing(sqlite3.connect(copy)) as db:
                db.execute("ALTER TABLE auth_credentials RENAME TO kept")
                db.execute("CREATE VIEW auth_credentials AS SELECT * FROM kept")
                db.commit()
            return "malformed"
        case "a link to a newer login":
            theirs = copy.parent.parent / "theirs.db"
            copy.rename(theirs)
            _set(theirs, omp_data(ACCOUNT, 2, "linked"))
            copy.symlink_to(theirs)
            return "unfit"
        case "a FIFO":
            copy.unlink()
            os.mkfifo(copy)
            return "unfit"
        case "removed":
            copy.unlink()
            return "unfit"
        case "only its other tables changed":
            with closing(sqlite3.connect(copy)) as db:
                db.execute("CREATE TABLE usage_history (id INTEGER PRIMARY KEY, used REAL)")
                db.commit()
            return "unchanged"
    return "unchanged"


#: Copies the worker does not write back.
KEPT = [
    "unchanged",
    "only its other tables changed",
    "other account",
    "other email",
    "older",
    "as old",
    "no account",
    "malformed",
    "disabled",
    "not a database",
    "a view",
    "a link to a newer login",
    "a FIFO",
    "removed",
]


@pytest.mark.parametrize("case", KEPT)
def test_any_other_copy_is_discarded_with_the_reason_and_the_worker_s_row_stays(tmp_path: Path, case: str):
    placed, own, copy = _placed(tmp_path)
    before = rows_of(own)
    expected = _change(case, copy)
    outcome, why = placed.settle(copy.parent.parent)
    assert outcome.value == expected
    assert rows_of(own) == before
    if expected == "unchanged":
        assert why == ""
    else:
        assert why.startswith(confined._KEPT[outcome]), why


def test_a_copy_longer_than_the_worker_reads_is_discarded(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    placed, own, copy = _placed(tmp_path)
    _set(copy, omp_data(ACCOUNT, 2, "x" * 4096))
    monkeypatch.setattr(omp_login, "STORE_LIMIT", 1024)
    outcome, why = placed.settle(copy.parent.parent)
    assert outcome is LoginOutcome.UNFIT and "longer than" in why


def test_a_copy_is_not_written_over_a_worker_row_that_changed_or_is_gone(tmp_path: Path):
    placed, own, copy = _placed(tmp_path)
    _set(copy, omp_data(ACCOUNT, 2, "refreshed"))
    with closing(sqlite3.connect(own)) as db:  # the host's omp refreshed it during the launch
        db.execute("UPDATE auth_credentials SET data = ? WHERE id = 2", (omp_data(ACCOUNT, 3, "host"),))
        db.commit()
    assert placed.settle(copy.parent.parent)[0] is LoginOutcome.NOT_NEWER
    assert rows_of(own)[1][2] == omp_data(ACCOUNT, 3, "host")
    with pytest.raises(OSError, match="changed while the worker wrote the copy back"):
        placed.store.write_back(omp_data(ACCOUNT, 4, "late").encode(), over=omp_data(ACCOUNT, 1, "own").encode())
    assert rows_of(own)[1][2] == omp_data(ACCOUNT, 3, "host")
    with closing(sqlite3.connect(own)) as db:  # signed out on the host
        db.execute("UPDATE auth_credentials SET disabled_cause = 'signed out' WHERE id = 2")
        db.commit()
    assert placed.settle(copy.parent.parent)[0] is LoginOutcome.SOURCE


def test_a_launch_on_a_login_the_worker_lacks_or_keeps_encrypted_is_refused(tmp_path: Path):
    parse = OmpBackend(base_env={}).read_login
    with pytest.raises(FileNotFoundError, match="no omp store at"):
        confined.place_login(OmpLogin(tmp_path / "none" / "agent.db", "anthropic"), tmp_path, parse)
    store = make_store(
        tmp_path / "own" / "agent.db",
        [("anthropic", omp_data(ACCOUNT, 1), "invalid_grant", None), ("openai-codex", omp_data(ACCOUNT, 1), None, "c2FsdA==")],
    )
    with pytest.raises(FileNotFoundError, match="no anthropic login in"):
        confined.place_login(OmpLogin(store, "anthropic"), tmp_path, parse)
    with pytest.raises(OSError, match="is encrypted"):
        confined.place_login(OmpLogin(store, "openai-codex"), tmp_path, parse)
    assert not (tmp_path / CONFINED_STORE).exists()


# --- a confined launch ------------------------------------------------------------------------------


#: The fake omp: what it was given and the login it read from its copy, as its output; then it
#: refreshes its copy, as omp does before a login expires, and prints the recording.
FAKE = """
import json, os, re, sqlite3, sys
if "--version" in sys.argv:
    print(VERSION)
    sys.exit(0)
paths = [p for a in sys.argv[1:] for p in re.findall(r'(?:^|["=])(/[\\w./@+-]+)', a)]
call = json.load(open(os.environ["CONTRAAGENT_CALL"]))
db = sqlite3.connect(os.path.join(os.environ["PI_CODING_AGENT_DIR"], "agent.db"))
db.execute("PRAGMA journal_mode = WAL")
(data,) = db.execute("SELECT data FROM auth_credentials WHERE provider = ?", (PROVIDER,)).fetchone()
ext = os.path.join(os.environ["HOME"], ".omp", "plugins", "node_modules", "fake-ext", "index.ts")
seen = {"argv": sys.argv[1:], "env": dict(os.environ), "missing": [p for p in paths if not os.path.exists(p)], "login": data}
# what the launch's own overlay names, read as omp reads it, and whether the launch can write there
named = [json.load(open(c)) for i, c in enumerate(sys.argv[1:]) if sys.argv[i] == "--config" and c.endswith("add-ons.yml")]
dirs = [d for o in named for d in (*o.get("extensions", []), *o.get("skills", {}).get("customDirectories", []))]
loaded = {os.path.join(r, n): open(os.path.join(r, n)).read() for d in dirs for r, _, ns in os.walk(d) for n in ns}
written = []
for d in dirs:
    try:
        open(os.path.join(d, "written.ts"), "w").close()
        written.append(d)
    except OSError:
        pass
with open(call["output"]["path"], "w") as f:
    json.dump({**seen, "extension": open(ext).read() if os.path.exists(ext) else "", "loaded": loaded, "written": written}, f)
login = json.loads(data)
db.execute("UPDATE auth_credentials SET data = ?", (json.dumps({**login, "access": "refreshed", "expires": login["expires"] + 1}),))
db.commit()
sys.stdout.write(RECORDING)
"""


class Seen(BaseModel):
    argv: list[str]
    env: dict[str, str]
    missing: list[str]
    login: str
    extension: str
    loaded: dict[str, str]
    written: list[str]


@needs_bwrap
def test_omp_runs_confined_on_a_copy_of_its_login_which_comes_back_refreshed(tmp_path: Path, outside_tmp: Path):  # noqa: F811
    recording = (FIXTURES / "omp" / "19.6.0" / "json.jsonl").read_text()
    bindir = outside_tmp / "bin"
    write_fake_cli(bindir, "omp", f"VERSION = 'omp/19.6.0'\nRECORDING = {recording!r}\nPROVIDER = 'anthropic'\n{FAKE}")
    home = outside_tmp / "home"
    own = make_store(home / ".omp" / "profiles" / "work" / "agent" / "agent.db", [("anthropic", omp_data(ACCOUNT, 1, "own"), None, None)])
    project = tmp_path / "project"
    (project / "src").mkdir(parents=True)
    given = {"PATH": f"{bindir}:{os.environ['PATH']}", "XDG_CACHE_HOME": str(outside_tmp), "HOME": str(home)}
    worker = ["env", *(f"{k}={v}" for k, v in given.items()), sys.executable, "-m", "contraagent", "worker"]
    config = PipelineConfig(
        {
            "workers": {"box": {"command": worker, "timeout_grace_s": 5, "kill_grace_s": 11}},
            "credentials": {"login": {"type": "subscription", "profile": "work"}},
            "tasks": {
                "fix": {
                    "agent": "omp",
                    "model": "anthropic/claude-haiku-5-5",
                    "worker": "box",
                    "credential": "login",
                    "confinement": {"write": ["src"]},
                }
            },
        }
    )
    fix = agent_task(
        "fix", instructions="Fix.", output=Seen, changes=["src/**"], table={"max_turns": 3, "timeout_s": 60, "max_corrections": 0}
    )
    got: list[Seen] = []

    async def flow():
        got.append(await fix("a"))

    report = Pipeline(config, runs_dir=tmp_path / "runs", cwd=project, progress=lambda line: None).run(flow)
    rows = [json.loads(line) for log in (tmp_path / "runs").glob("*/launches.jsonl") for line in log.read_text().splitlines()]
    assert report.ok, [r.get("stderr_tail") for r in rows]
    seen = got[0]
    assert seen.missing == []
    assert seen.login == omp_data(ACCOUNT, 1, "own")
    inside = seen.env["HOME"]
    assert seen.env["PI_CODING_AGENT_DIR"] == f"{inside}/agent" and seen.env["PI_NATIVES_DIR"] == f"{inside}/natives"
    assert seen.env["CLAUDE_CONFIG_DIR"] == str(ISOLATION)
    assert "--profile" not in seen.argv
    assert rows[-1]["confinement"]["held"] and rows[-1]["confinement"]["login"] == "written"
    refreshed = {**json.loads(omp_data(ACCOUNT, 1, "own")), "access": "refreshed", "expires": EXPIRES + 3_600_001}
    assert json.loads(rows_of(own)[0][2]) == refreshed


@needs_bwrap
def test_omp_runs_confined_on_a_login_of_a_provider_an_extension_adds_and_loads_the_extension(tmp_path: Path, outside_tmp: Path):  # noqa: F811
    recording = (FIXTURES / "omp" / "19.6.0" / "json.jsonl").read_text()
    bindir = outside_tmp / "bin"
    write_fake_cli(bindir, "omp", f"VERSION = 'omp/19.6.0'\nRECORDING = {recording!r}\nPROVIDER = 'fake-ext'\n{FAKE}")
    home = outside_tmp / "home"
    rows = [("anthropic", omp_data(OTHER, 1, "other"), None, None), ("fake-ext", omp_data(ACCOUNT, 1, "own"), None, None)]
    own = make_store(home / ".omp" / "agent" / "agent.db", rows)
    _plugins(home, outside_tmp / "dev" / "fake-ext")
    agent = home / ".omp" / "agent"
    (agent / "extensions").mkdir()
    (agent / "extensions" / "own.ts").write_text("export default function () {}\n")
    (agent / "skills" / "own-skill").mkdir(parents=True)
    (agent / "skills" / "own-skill" / "SKILL.md").write_text("---\nname: own-skill\ndescription: d\n---\n")
    project = tmp_path / "project"
    (project / "src").mkdir(parents=True)
    (project / ".omp" / "extensions").mkdir(parents=True)
    (project / ".omp" / "extensions" / "project.ts").write_text("export default function () {}\n")
    given = {
        "PATH": f"{bindir}:{os.environ['PATH']}",
        "XDG_CACHE_HOME": str(outside_tmp),
        "HOME": str(home),
        "XDG_DATA_HOME": str(home / "none"),
    }
    worker = ["env", *(f"{k}={v}" for k, v in given.items()), sys.executable, "-m", "contraagent", "worker"]
    network = ["api.fake.example", "id.fake.example"]
    config = PipelineConfig(
        {
            "workers": {"box": {"command": worker, "timeout_grace_s": 5, "kill_grace_s": 11, "offer": [str(outside_tmp / "dev")]}},
            "credentials": {"login": {"type": "subscription", "provider": "fake-ext"}},
            "tasks": {
                "fix": {
                    "agent": "omp",
                    "model": "fake-ext/m1",
                    "worker": "box",
                    "credential": "login",
                    "confinement": {"write": ["src"], "network": network, "add_ons": True},
                }
            },
        }
    )
    fix = agent_task(
        "fix", instructions="Fix.", output=Seen, changes=["src/**"], table={"max_turns": 3, "timeout_s": 60, "max_corrections": 0}
    )
    got: list[Seen] = []

    async def flow():
        got.append(await fix("a"))

    pipeline = Pipeline(config, runs_dir=tmp_path / "runs", cwd=project, progress=lambda line: None)
    warned = "\n".join(pipeline.check(lambda: [fix("a")]).warnings)
    assert (
        "workers: kind fix runs omp/fake-ext/m1@login confined, and omp knows no host of its provider fake-ext: the hosts of "
        "its API and of its login's refresh must be in the kind's confinement network or its worker's "
        "(api.fake.example, id.fake.example)" in warned
    )
    shown = pipeline.check(lambda: [fix("a")]).routes["fix"]
    here, kept = dict(os.environ), omp_backend.agent_dir(dict(os.environ))
    listed = (omp_backend.plugins_dir(here), kept / "extensions", kept / "skills")
    assert shown.endswith("; add-ons shown: " + ", ".join(f"omp {p}" for p in listed))  # as this host's omp keeps them
    report = pipeline.run(flow)
    launches = [json.loads(line) for log in (tmp_path / "runs").glob("*/launches.jsonl") for line in log.read_text().splitlines()]
    assert report.ok, [r.get("stderr_tail") for r in launches]
    seen = got[0]
    assert seen.extension == (outside_tmp / "dev" / "fake-ext" / "index.ts").read_text()  # through the link omp follows
    extension, skill = agent / "extensions" / "own.ts", agent / "skills" / "own-skill" / "SKILL.md"
    assert seen.loaded == {str(extension): extension.read_text(), str(skill): skill.read_text()}  # not the project's .omp/
    assert seen.written == []  # read-only
    assert {str(agent / "extensions"), str(agent / "skills")} <= set(launches[-1]["confinement"]["add_ons"])
    assert seen.login == omp_data(ACCOUNT, 1, "own")
    assert launches[-1]["confinement"]["held"] and launches[-1]["confinement"]["login"] == "written"
    refreshed = {**json.loads(omp_data(ACCOUNT, 1, "own")), "access": "refreshed", "expires": EXPIRES + 3_600_001}
    after = rows_of(own)
    assert after[0][2] == omp_data(OTHER, 1, "other") and json.loads(after[1][2]) == refreshed
