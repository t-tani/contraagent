"""Files beneath a directory that another process writes: a confined launch writes its state
directory and the writable directories of its copy, and the worker reads and writes there after
the launch, outside its confinement.

Each part of a path beneath the directory (`root`, the worker's own) is opened by the
descriptor of the part before it (`dir_fd`), never through a symbolic link (`O_NOFOLLOW`), and
never waiting (`O_NONBLOCK`). A file must be a regular file and a directory a directory: a
FIFO, a socket or a device is refused before it is opened. A read takes at most the bound its
caller gives, and a removal goes through descriptors too. A path that breaks one of these
raises `Unfit`, and nothing outside the directory is read, written or removed.

POSIX only (Linux and macOS, where a worker runs): Windows has no `dir_fd`.
"""

from __future__ import annotations

import contextlib
import errno
import os
import stat
from collections.abc import Callable, Generator
from pathlib import Path

_NOFOLLOW: int = getattr(os, "O_NOFOLLOW", 0)
_DIRECTORY: int = getattr(os, "O_DIRECTORY", 0)
_NONBLOCK: int = getattr(os, "O_NONBLOCK", 0)
_CLOEXEC: int = getattr(os, "O_CLOEXEC", 0)
_DIR = os.O_RDONLY | _DIRECTORY | _NOFOLLOW | _NONBLOCK | _CLOEXEC

#: The answers of `open` at a part that is a symbolic link or of the wrong type (`EMLINK`: the
#: BSDs' answer to `O_NOFOLLOW`; `ENXIO`: a FIFO opened for writing with no reader).
_REFUSED = {errno.ELOOP, errno.EMLINK, errno.ENOTDIR, errno.EISDIR, errno.ENXIO}

#: How many directories deep `remove` goes.
DEPTH = 64


class Unfit(OSError):
    """A path beneath a directory that the worker does not follow: a symbolic link at one of its
    parts, a file that is neither a regular file nor a directory, a file longer than the reader
    takes, or a tree deeper than `DEPTH`."""


def parts(rel: str) -> list[str]:
    """The parts of `rel`, a path beneath a directory: relative, with `/` between its parts, and
    no part empty, `.` or `..`. Raises `ValueError` for any other."""
    out = rel.split("/")
    if rel.startswith("/") or any(p in ("", ".", "..") for p in out):
        raise ValueError(f"not a path beneath a directory: {rel!r}")
    return out


def _refused(exc: OSError, rel: str) -> OSError:
    if exc.errno in _REFUSED:
        return Unfit(f"{rel} is a symbolic link or not a regular file or directory")
    return exc


def _step(fd: int, name: str, rel: str, create: bool) -> int:
    """The descriptor of the directory `name` in the directory `fd`; made, owner-only, when it is
    missing and `create`."""
    try:
        return os.open(name, _DIR, dir_fd=fd)
    except FileNotFoundError:
        if not create:
            raise
    except OSError as exc:
        raise _refused(exc, rel) from None
    with contextlib.suppress(FileExistsError):
        os.mkdir(name, 0o700, dir_fd=fd)
    return _step(fd, name, rel, False)


@contextlib.contextmanager
def directory(root: Path, rel: str = "", *, create: bool = False) -> Generator[int]:
    """A descriptor of the directory `rel` beneath `root` (`root` itself for `''`), each part
    opened by the descriptor of the one before; a missing part is made, owner-only, when
    `create`. Raises `FileNotFoundError` for a missing part otherwise."""
    fd = os.open(root, os.O_RDONLY | _DIRECTORY | _CLOEXEC)
    try:
        done: list[str] = []
        for name in parts(rel) if rel else []:
            done.append(name)
            step = _step(fd, name, "/".join(done), create)
            os.close(fd)
            fd = step
        yield fd
    finally:
        os.close(fd)


def make_dirs(root: Path, rel: str) -> Path:
    """Make the directory `rel` beneath `root`, and each part of it that is missing; its path."""
    with directory(root, rel, create=True):
        return root / rel


def _plain(dfd: int, name: str, rel: str) -> os.stat_result | None:
    """What `lstat` says of `name` in the directory `dfd`, refused unless it is a regular file;
    None when it is missing."""
    try:
        st = os.stat(name, dir_fd=dfd, follow_symlinks=False)
    except FileNotFoundError:
        return None
    if not stat.S_ISREG(st.st_mode):
        raise Unfit(f"{rel} is a symbolic link or not a regular file")
    return st


@contextlib.contextmanager
def opened(root: Path, rel: str) -> Generator[tuple[int, os.stat_result]]:
    """The regular file `rel` beneath `root`, open for reading, and what `fstat` says of it.
    Raises `FileNotFoundError` when it is missing."""
    *above, name = parts(rel)
    with directory(root, "/".join(above)) as dfd:
        if _plain(dfd, name, rel) is None:
            raise FileNotFoundError(errno.ENOENT, "no such file", rel)
        try:
            fd = os.open(name, os.O_RDONLY | _NOFOLLOW | _NONBLOCK | _CLOEXEC, dir_fd=dfd)
        except OSError as exc:
            raise _refused(exc, rel) from None
        try:
            st = os.fstat(fd)
            if not stat.S_ISREG(st.st_mode):
                raise Unfit(f"{rel} is not a regular file")
            yield fd, st
        finally:
            os.close(fd)


def read(root: Path, rel: str, limit: int, start: int = 0) -> bytes:
    """The content of the regular file `rel` beneath `root` from byte `start` on, refused when
    it is longer than `limit` bytes."""
    with opened(root, rel) as (fd, st):
        if start:
            os.lseek(fd, start, os.SEEK_SET)
        return _bounded(fd, st.st_size - start, rel, limit)


def _bounded(fd: int, size: int, rel: str, limit: int) -> bytes:
    """What is left of the open file `fd`, `size` bytes as `fstat` said, refused past `limit`."""
    if size > limit:
        raise Unfit(f"{rel} is longer than {limit} bytes")
    chunks: list[bytes] = []
    got = 0
    while chunk := os.read(fd, min(1 << 20, limit + 1 - got)):
        chunks.append(chunk)
        got += len(chunk)
        if got > limit:
            raise Unfit(f"{rel} is longer than {limit} bytes")
    return b"".join(chunks)


def names(root: Path, rel: str) -> list[str]:
    """The names in the directory `rel` beneath `root`, sorted; none when it is missing."""
    try:
        with directory(root, rel) as fd:
            return sorted(os.listdir(fd))
    except FileNotFoundError:
        return []


def files(root: Path, rel: str, limit: int, keep: Callable[[str], bool]) -> Generator[tuple[str, bytes]]:
    """Each regular file beneath the directory `rel` beneath `root` that `keep` takes, by its path
    from that directory and its content, as `os.walk` orders them (a directory's files, then its
    directories). The walk goes by descriptors: it enters no symbolic link and no other file
    system (a mount), and leaves out what is neither a regular file nor a directory, opening
    none of it. Raises `Unfit` for a file longer than `limit` bytes, or a tree deeper than
    `DEPTH`."""
    with directory(root, rel) as fd:
        yield from _files(fd, "", os.fstat(fd).st_dev, limit, keep, 0)


def _files(dfd: int, prefix: str, dev: int, limit: int, keep: Callable[[str], bool], depth: int) -> Generator[tuple[str, bytes]]:
    if depth >= DEPTH:
        raise Unfit(f"{prefix or '.'} is more than {DEPTH} directories deep")
    below: list[str] = []
    for name in sorted(os.listdir(dfd)):
        try:
            st = os.stat(name, dir_fd=dfd, follow_symlinks=False)
        except FileNotFoundError:
            continue
        if st.st_dev != dev:
            continue
        if stat.S_ISDIR(st.st_mode):
            below.append(name)
        elif stat.S_ISREG(st.st_mode) and keep(prefix + name):
            try:
                fd = os.open(name, os.O_RDONLY | _NOFOLLOW | _NONBLOCK | _CLOEXEC, dir_fd=dfd)
            except OSError as exc:
                raise _refused(exc, prefix + name) from None
            try:
                now = os.fstat(fd)
                if not stat.S_ISREG(now.st_mode) or (now.st_dev, now.st_ino) != (st.st_dev, st.st_ino):
                    raise Unfit(f"{prefix + name} changed while the worker read it")
                yield prefix + name, _bounded(fd, now.st_size, prefix + name, limit)
            finally:
                os.close(fd)
    for name in below:
        try:
            fd = os.open(name, _DIR, dir_fd=dfd)
        except FileNotFoundError:
            continue
        except OSError as exc:
            raise _refused(exc, prefix + name) from None
        try:
            if os.fstat(fd).st_dev == dev:
                yield from _files(fd, f"{prefix}{name}/", dev, limit, keep, depth + 1)
        finally:
            os.close(fd)


def write(root: Path, rel: str, data: bytes, mode: int = 0o600) -> Path:
    """Write `data` to the file `rel` beneath `root`, with `mode`, making the directories above
    it (owner-only); a file there is written over only when it is a regular file of one name
    (not a hard link of another). Its path."""
    *above, name = parts(rel)
    with directory(root, "/".join(above), create=True) as dfd:
        _plain(dfd, name, rel)
        try:
            fd = os.open(name, os.O_WRONLY | os.O_CREAT | _NOFOLLOW | _NONBLOCK | _CLOEXEC, mode, dir_fd=dfd)
        except OSError as exc:
            raise _refused(exc, rel) from None
        with os.fdopen(fd, "wb") as out:
            st = os.fstat(fd)
            if not stat.S_ISREG(st.st_mode) or st.st_nlink != 1:
                raise Unfit(f"{rel} is not a regular file of one name")
            os.ftruncate(fd, 0)
            os.fchmod(fd, mode)
            out.write(data)
    return root / rel


def link(root: Path, rel: str, target: str) -> Path:
    """Make `rel` beneath `root` a symbolic link to `target`, in place of what is there (removed
    as `remove` removes it), making the directories above it (owner-only). Its path."""
    *above, name = parts(rel)
    with directory(root, "/".join(above), create=True) as dfd:
        _remove(dfd, name, rel, 0)
        os.symlink(target, name, dir_fd=dfd)
    return root / rel


def remove(root: Path, rel: str) -> None:
    """Remove `rel` beneath `root` and, for a directory, everything beneath it, by descriptors: a
    symbolic link is removed, never followed. Nothing when it is missing."""
    *above, name = parts(rel)
    try:
        with directory(root, "/".join(above)) as dfd:
            _remove(dfd, name, rel, 0)
    except FileNotFoundError:
        return


def _remove(dfd: int, name: str, rel: str, depth: int) -> None:
    try:
        st = os.stat(name, dir_fd=dfd, follow_symlinks=False)
    except FileNotFoundError:
        return
    if not stat.S_ISDIR(st.st_mode):
        os.unlink(name, dir_fd=dfd)
        return
    if depth >= DEPTH:
        raise Unfit(f"{rel} is more than {DEPTH} directories deep")
    try:
        fd = os.open(name, _DIR, dir_fd=dfd)
    except OSError as exc:
        raise _refused(exc, rel) from None
    try:
        for entry in os.listdir(fd):
            _remove(fd, entry, f"{rel}/{entry}", depth + 1)
    finally:
        os.close(fd)
    os.rmdir(name, dir_fd=dfd)
