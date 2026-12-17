"""omp's logins, as a confined launch gets a copy of one (`OmpLogin`, a `LoginStore`).

omp keeps every provider's logins in one SQLite database, `agent.db` of its agent directory: a
row each of `auth_credentials`, whose `data` is the login (an OAuth login's `access`, `refresh`,
`expires`, `accountId`, `email`), beside the usage history and the settings of every session.
So a launch's copy is not the file: it is a new `agent.db` in the launch's state directory that
holds the tables of the logins and the one row of the route's provider, and the worker writes
back only that row's `data`, in one transaction of its own database.

The launch writes its copy, so the worker reads it through no link the launch left
(`platform/beneath.py`), opens it in a private directory of its own, and reads it as a
database it does not trust: checked first, its schema trusted for nothing (SQLite's defensive
mode).
"""

from __future__ import annotations

import contextlib
import json
import os
import sqlite3
import tempfile
import time
from collections.abc import Generator
from contextlib import closing
from dataclasses import dataclass
from pathlib import Path

from contraagent._internal.backends.launch import Login
from contraagent._internal.backends.logins import held
from contraagent._internal.platform import beneath

#: Where a confined launch's omp reads its logins: `agent.db` of its agent directory, which is
#: `agent` of its state directory (`PI_CODING_AGENT_DIR`, `STATE_VARIABLES` of `remote/confine.py`).
CONFINED_STORE = "agent/agent.db"
#: The files SQLite keeps beside a database: a launch's copy is made without them.
_BESIDE = ("-wal", "-shm", "-journal")
#: The tables a copy holds: the logins, and the version of their schema, which omp reads.
TABLES = ("auth_credentials", "auth_schema_version")
#: The longest copy of `agent.db`, and of its write-ahead log, the worker reads back.
STORE_LIMIT = 64 << 20
#: The row of a provider's login omp uses: its first one not disabled (`stored_login_type`).
_ACTIVE = "FROM auth_credentials WHERE provider = ? AND disabled_cause IS NULL ORDER BY id LIMIT 1"


def read_omp_login(data: bytes) -> Login | None:
    """An OAuth login omp keeps (the `data` of its row): its `accountId` with its `email` when it
    has one, as omp tells one login of a provider from another, and its `expires`, which a
    refresh makes later. None for anything else: an API key, or no JSON object with an access
    and a refresh token."""
    try:
        found = json.loads(data)
    except ValueError:
        return None
    if not isinstance(found, dict):
        return None
    tokens = [found.get("access"), found.get("refresh")]
    expires = found.get("expires")
    if not all(isinstance(t, str) and t for t in tokens) or not isinstance(expires, int) or isinstance(expires, bool):
        return None
    account, email = found.get("accountId"), found.get("email")
    if not isinstance(account, str) or not account:
        return Login(None, expires)
    return Login(f"{account} {email}" if isinstance(email, str) and email else account, expires)


def _text(value: object) -> bytes | None:
    return value.encode("utf-8") if isinstance(value, str) else None


@dataclass(frozen=True)
class OmpLogin:
    """The login omp keeps for `provider` in `path`, an `agent.db` of the worker's host: the `data`
    of the provider's first row not disabled. One encrypted with a passphrase (`salt`,
    `OMP_AUTH_ENCRYPT`) is not one the worker reads."""

    path: Path
    provider: str

    def _own(self) -> Path:
        real = Path(os.path.realpath(self.path))
        if not real.is_file():
            raise FileNotFoundError(f"no omp store at {self.path}")
        return real

    def read(self) -> bytes:
        try:
            with closing(sqlite3.connect(f"{self._own().as_uri()}?mode=ro", uri=True, timeout=10.0)) as db:
                row = db.execute(f"SELECT data, salt {_ACTIVE}", (self.provider,)).fetchone()
        except sqlite3.Error as exc:
            raise OSError(f"omp's store {self.path} cannot be read: {exc}") from None
        if row is None:
            raise FileNotFoundError(f"no {self.provider} login in {self.path}")
        if row[1] is not None:
            raise OSError(f"the {self.provider} login in {self.path} is encrypted (OMP_AUTH_ENCRYPT)")
        data = _text(row[0])
        if data is None:
            raise OSError(f"the {self.provider} login in {self.path} is not text")
        return data

    def place(self, state: Path, login: bytes) -> None:
        """A new `agent.db`, in place of any a launch before left: the tables of the logins as the
        worker's store defines them, its schema's version, and the provider's row, all its
        columns as the worker holds them."""
        try:
            with closing(sqlite3.connect("file::memory:", uri=True)) as db:
                db.execute("ATTACH DATABASE ? AS own", (f"{self._own().as_uri()}?mode=ro",))
                schema = "SELECT name, sql FROM own.sqlite_master WHERE type = 'table' AND name IN (?, ?)"
                made = dict(db.execute(schema, TABLES).fetchall())
                if TABLES[0] not in made:
                    raise OSError(f"{self.path} keeps no logins")
                for name in TABLES:
                    if name in made:
                        db.execute(made[name])
                one = f"SELECT id {_ACTIVE.replace('FROM ', 'FROM own.', 1)}"
                row = f"SELECT * FROM own.auth_credentials WHERE id = ({one}) AND data = ? AND salt IS NULL"
                copied = db.execute(f"INSERT INTO main.auth_credentials {row}", (self.provider, login.decode("utf-8"))).rowcount
                if copied != 1:
                    raise OSError(f"the {self.provider} login in {self.path} changed while the worker copied it")
                if TABLES[1] in made:
                    db.execute("INSERT INTO main.auth_schema_version SELECT * FROM own.auth_schema_version")
                db.commit()
                db.execute("DETACH DATABASE own")
                image = db.serialize()
        except (sqlite3.Error, UnicodeDecodeError) as exc:
            raise OSError(f"omp's store {self.path} cannot be copied: {exc}") from None
        for beside in ("", *_BESIDE):
            beneath.remove(state, CONFINED_STORE + beside)
        beneath.write(state, CONFINED_STORE, image, 0o600)

    def read_copy(self, state: Path) -> bytes:
        """The `data` of the provider's row in the launch's `agent.db`, with its write-ahead log;
        b'' (not a login) when the copy is not a database omp keeps or holds no such row."""
        image = beneath.read(state, CONFINED_STORE, STORE_LIMIT)
        try:
            log: bytes | None = beneath.read(state, CONFINED_STORE + "-wal", STORE_LIMIT)
        except FileNotFoundError:
            log = None
        with _private(image, log) as copy:
            try:
                return _login_in(copy, self.provider)
            except sqlite3.Error:
                return b""

    def write_back(self, login: bytes, over: bytes) -> None:
        """The provider's row of the worker's `agent.db` gets `login` as its `data`, in one
        transaction that first finds the row still holds `over`."""
        real = self._own()
        try:
            text = login.decode("utf-8")
            with held(real), closing(sqlite3.connect(real, timeout=10.0, isolation_level=None)) as db:
                db.execute("BEGIN IMMEDIATE")
                row = db.execute(f"SELECT id, data, salt {_ACTIVE}", (self.provider,)).fetchone()
                if row is None or row[2] is not None or _text(row[1]) != over:
                    raise OSError("it changed while the worker wrote the copy back")
                db.execute("UPDATE auth_credentials SET data = ?, updated_at = ? WHERE id = ?", (text, int(time.time()), row[0]))
                db.execute("COMMIT")
        except (sqlite3.Error, UnicodeDecodeError) as exc:
            raise OSError(f"omp's store {self.path}: {exc}") from None


@contextlib.contextmanager
def _private(image: bytes, log: bytes | None) -> Generator[Path]:
    """`image` and its write-ahead log `log` as a database in a directory of the worker's own,
    owner-only, removed as the block ends."""
    with tempfile.TemporaryDirectory(prefix="contraagent-omp-login-") as made:
        copy = Path(made) / "agent.db"
        for path, data in ((copy, image), (copy.with_name("agent.db-wal"), log)):
            if data is not None:
                fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
                with os.fdopen(fd, "wb") as out:
                    out.write(data)
        yield copy


def _login_in(copy: Path, provider: str) -> bytes:
    """The `data` of `provider`'s first row not disabled in the database `copy`, read as SQLite
    advises for a database from elsewhere: defensive mode, its schema trusted for nothing, every
    cell's size checked, and the whole checked first; b'' when it holds no such row of text."""
    with closing(sqlite3.connect(copy, isolation_level=None)) as db:
        db.setconfig(sqlite3.SQLITE_DBCONFIG_DEFENSIVE, True)
        db.setconfig(sqlite3.SQLITE_DBCONFIG_TRUSTED_SCHEMA, False)
        db.execute("PRAGMA cell_size_check = ON")
        if db.execute("PRAGMA quick_check").fetchone() != ("ok",):
            return b""
        kind = db.execute("SELECT type, sql FROM sqlite_master WHERE name = ?", (TABLES[0],)).fetchone()
        if kind is None or kind[0] != "table" or not str(kind[1]).upper().startswith("CREATE TABLE"):
            return b""
        row = db.execute(f"SELECT data, salt {_ACTIVE}", (provider,)).fetchone()
    if row is None or row[1] is not None:
        return b""
    return _text(row[0]) or b""
