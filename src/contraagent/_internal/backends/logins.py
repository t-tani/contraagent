"""Logins of the worker's that a confined launch gets a copy of (`Needs.login`, `LoginStore`): a
login kept as a whole file (`LoginFile`: Claude Code's `.credentials.json`, Codex's `auth.json`),
and what every store of one shares: how the worker reads its own login file, and the lock on the
directory that holds it, which every worker of the host takes to write a copy back.

POSIX only (Linux and macOS, where a worker runs), as `platform/beneath.py` is.
"""

from __future__ import annotations

import contextlib
import os
import secrets
import stat
from collections.abc import Generator
from dataclasses import dataclass
from pathlib import Path

from contraagent._internal.platform import beneath
from contraagent._internal.platform.locks import locks

#: The longest login file the worker copies into a state directory and reads back.
LOGIN_LIMIT = 1 << 20

_CLOEXEC: int = getattr(os, "O_CLOEXEC", 0)


def read_own(path: Path, limit: int = LOGIN_LIMIT) -> bytes | None:
    """The worker's own file `path`, a regular file of at most `limit` bytes; None when it is
    missing or not one."""
    try:
        fd = os.open(path, os.O_RDONLY | getattr(os, "O_NONBLOCK", 0) | _CLOEXEC)
    except OSError:
        return None
    with os.fdopen(fd, "rb") as f:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or st.st_size > limit:
            return None
        data = f.read(limit + 1)
    return data if len(data) <= limit else None


@contextlib.contextmanager
def held(path: Path) -> Generator[int]:
    """The directory of the worker's login `path`, open, with the lock every worker of this host
    takes on it to write a copy of that login back; given back as the block ends."""
    directory = os.open(path.parent, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | _CLOEXEC)
    try:
        locks.lock(directory)
        yield directory
    finally:
        os.close(directory)  # and so lets go of the lock


def replace(directory: int, name: str, data: bytes) -> None:
    """Replace the file `name` in the open `directory` with `data`, owner-only: a new file of its
    own, written whole, then renamed over it, so a reader finds the old login or the new one."""
    made = f".{name}.contraagent-{secrets.token_hex(6)}"
    fd = os.open(made, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0), 0o600, dir_fd=directory)
    try:
        with os.fdopen(fd, "wb") as out:
            out.write(data)
            out.flush()
            os.fsync(out.fileno())
        os.replace(made, name, src_dir_fd=directory, dst_dir_fd=directory)
    except BaseException:
        with contextlib.suppress(OSError):
            os.unlink(made, dir_fd=directory)
        raise
    os.fsync(directory)


@dataclass(frozen=True)
class LoginFile:
    """A login kept as one file of the worker's host (`path`, its links resolved as each step
    reads it), of at most `LOGIN_LIMIT` bytes. A launch's copy is the file under the same name
    in its state directory, owner-only: the coding agent's config directory is the state
    directory (`CLAUDE_CONFIG_DIR`, `CODEX_HOME`)."""

    path: Path

    def _real(self) -> Path:
        return Path(os.path.realpath(self.path))

    def read(self) -> bytes:
        data = read_own(self._real())
        if data is None:
            raise FileNotFoundError(f"no login file at {self.path}")
        return data

    def place(self, state: Path, login: bytes) -> None:
        beneath.remove(state, self.path.name)
        beneath.write(state, self.path.name, login, 0o600)

    def read_copy(self, state: Path) -> bytes:
        return beneath.read(state, self.path.name, LOGIN_LIMIT)

    def write_back(self, login: bytes, over: bytes) -> None:
        real = self._real()
        with held(real) as directory:
            if read_own(real) != over:
                raise OSError("it changed while the worker wrote the copy back")
            replace(directory, real.name, login)
