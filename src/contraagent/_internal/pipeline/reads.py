"""What flow code reads that the run does not give it, found without running it.

A resume runs the flow again from its start and gives each task it skips the output the run
recorded, so the flow takes the run's path only when it decides from what the run gives it:
the results of its task calls and flow calls, the rows and questions of its tasks, the order of
an `Arrivals`, a deadline, and its own arguments. A call that reads the clock, a file, the
environment or randomness, that sleeps, or that starts a thread gives another answer on a
resume, so a resume that decides by it may take another path. `FlowDecides` in
`lean/Contraagent/Pipeline/Pipeline/Promises.lean` assumes that flow code decides only by what
it read from the run; this module finds the calls that break it.

`flow_reads(functions)` looks at the bytecode of each function of flow code that the flow
reaches (`reach.walk`), and of the code nested in it (lambdas, comprehensions, inner functions),
and returns each read with its file and line. A name is resolved as the function sees it: a
global, a builtin, a value of its closure, an attribute of a module or a class among them
(`time.monotonic`, `datetime.datetime.now`), and a module the function imports itself. A read
is one of `READS`: a call of the standard library that `_reads` lists, by the object it names,
however the code names it (`from time import monotonic as now`). The type of a value is known
here when the value is (a global, a value of the closure), when it is a parameter whose
annotation names a class, and for an attribute of a value of a known class that the class
annotates (a field of a model): its method is resolved on its class, so `path.read_text()` of a
`Path` is a read, and `report.read_text()` of an `InputFile`, contraagent's own and pinned by
its hash, is none. Of a value whose type is not known, a call of a method of `pathlib.Path` that
reads the file system is a read matched by its name alone (`by_name`): a value of another type
with a method of that name is taken for one.

Not followed: code of contraagent, of the standard library and of an installed package (under
`site-packages`); a Python task's own function, and a task's `outside_state`, which run as part
of a task (an inner function decorated with `@python_task`, and a lambda given as
`outside_state=`, are left out); a function the code receives as a value it computes (a
callback in a list built at run time); and what a called function of another library reads.

A comment on the read's line, or on the comment lines right above it, allows it:
`# contraagent: allow clock: <reason>`, naming each of `WHAT` it allows, separated by commas,
and the reason after the colon. A comment of that form whose names or reason are missing is
reported as such.
"""

from __future__ import annotations

import ast
import asyncio
import builtins
import concurrent.futures
import datetime
import dis
import glob
import inspect
import io
import linecache
import os
import pathlib
import random
import re
import secrets
import sys
import textwrap
import threading
import time
import types
import typing
import uuid
from collections.abc import Iterator, Sequence
from dataclasses import dataclass
from types import BuiltinFunctionType, CodeType, FunctionType, MethodType, ModuleType
from typing import Any

from contraagent._internal.dispatch.code import flow_code, path_of
from contraagent._internal.pipeline.spec import agent_task, python_task

#: What a read reads, as an allowing comment names it, with what flow code does in its place.
WHAT = {
    "clock": "a time it waits for is a deadline (contraagent.deadline) or a time box, and a time it records comes from a Python task",
    "file": "read the file in a Python task and await its output, or give it to a task as an InputFile",
    "environment": "read it in a Python task, or give it to the flow as an argument",
    "randomness": "choose in a Python task, or with random.Random(seed) of a seed the flow is given",
    "sleep": "wait for a deadline (contraagent.deadline) or give the work a time box",
    "thread": "run the work in a Python task, which runs on a thread of the run's pool",
}

#: The comment that allows a read on its line: `# contraagent: allow clock, file: <reason>`.
ALLOW = re.compile(r"#\s*contraagent:\s*allow\b(?P<rest>.*)$")
_NAMED = re.compile(r"\s*(?P<names>[a-z, ]+?)\s*:\s*(?P<reason>\S.*?)\s*$")

#: The methods of `pathlib.Path` that read the file system: a read on a value of any type.
PATH_READS = frozenset({"read_text", "read_bytes", "open", "exists", "is_file", "is_dir", "iterdir", "glob", "rglob", "stat"})

_UNKNOWN = object()  # a value the code computes: not known here


@dataclass(frozen=True)
class _Typed:
    """A value of a known class whose value itself is not known: a parameter annotated with the
    class, or a field of a model the class of its owner annotates."""

    cls: type


@dataclass(frozen=True)
class Read:
    """A read of flow code: where (`file`, `line`, the function's qualified name), what it reads
    (`what`, one of `WHAT`), and the name the code reads it by (`name`: `time.monotonic`,
    `.read_text()`). `allowed`: the reason of the comment that allows it, '' when none does.
    `malformed`: a comment of the allowing form on its line that does not read as one.
    `by_name`: matched by a method's name on a value whose type is not known (`PATH_READS`),
    not resolved to the object it calls."""

    file: str
    line: int
    function: str
    what: str
    name: str
    allowed: str = ""
    malformed: str = ""
    by_name: bool = False


def _table() -> list[tuple[Any, str, str]]:
    """The calls of the standard library that read, each with what it reads and its name."""
    found: list[tuple[Any, str, str]] = []

    def add(what: str, owner: Any, prefix: str, *names: str) -> None:
        for name in names:
            value = getattr(owner, name, None)
            if value is not None:
                found.append((value, what, f"{prefix}.{name}" if prefix else name))

    add("clock", time, "time", "time", "time_ns", "monotonic", "monotonic_ns", "perf_counter", "perf_counter_ns")
    add("clock", time, "time", "process_time", "process_time_ns", "thread_time", "thread_time_ns", "localtime", "gmtime", "ctime")
    add("clock", datetime.datetime, "datetime.datetime", "now", "utcnow", "today")
    add("clock", datetime.date, "datetime.date", "today")
    add("file", builtins, "", "open")
    add("file", io, "io", "open", "open_code")
    add("file", os, "os", "open", "listdir", "scandir", "walk", "stat", "lstat", "access", "readlink")
    add("file", os.path, "os.path", "exists", "lexists", "isfile", "isdir", "islink", "getsize", "getmtime", "getatime", "getctime")
    add("file", glob, "glob", "glob", "iglob")
    add("file", pathlib.Path, "pathlib.Path", *sorted(PATH_READS))
    add("environment", os, "os", "environ", "environb", "getenv", "getenvb")
    add("randomness", random, "random", "SystemRandom")
    add("randomness", secrets, "secrets", "token_bytes", "token_hex", "token_urlsafe", "choice", "randbelow", "randbits", "SystemRandom")
    add("randomness", os, "os", "urandom", "getrandom")
    add("randomness", uuid, "uuid", "uuid1", "uuid4")
    add("sleep", asyncio, "asyncio", "sleep")
    add("sleep", time, "time", "sleep")
    add("thread", threading, "threading", "Thread", "Timer")
    add("thread", concurrent.futures, "concurrent.futures", "ThreadPoolExecutor", "ProcessPoolExecutor")
    add("thread", asyncio, "asyncio", "to_thread")
    return found


_READS: list[tuple[Any, str, str]] = []
#: The hidden instance of `random` whose methods the module's functions are (`random.random`).
_RANDOM = getattr(random.random, "__self__", None)
#: Types whose values compare by what they name: a method bound anew at each attribute read.
_BOUND = (BuiltinFunctionType, MethodType)


def read_of(value: Any) -> tuple[str, str] | None:
    """What `value` reads, and its name, when it is a read of `_table` or a function of the
    `random` module; else None."""
    if not _READS:
        _READS.extend(_table())
    if _RANDOM is not None and isinstance(value, _BOUND) and getattr(value, "__self__", None) is _RANDOM:
        return "randomness", f"random.{getattr(value, '__name__', '?')}"
    for known, what, name in _READS:
        if value is known or (isinstance(value, _BOUND) and type(value) is type(known) and value == known):
            return what, name
    return None


def _installed(filename: str) -> bool:
    path = path_of(filename)
    return path is not None and ("site-packages" in path.parts or "dist-packages" in path.parts)


def checked(fn: FunctionType) -> bool:
    """Whether `flow_reads` looks at `fn`: code of flow code that is not of an installed package."""
    filename = fn.__code__.co_filename
    return flow_code(filename) and not _installed(filename)


def flow_reads(functions: Sequence[FunctionType]) -> list[Read]:
    """The reads of `functions` that `checked` holds of, and of the code nested in them, in
    the order of the functions and of their lines; each read once."""
    out: list[Read] = []
    seen: set[tuple[str, int, str]] = set()
    for fn in functions:
        if not checked(fn):
            continue
        for code, line, what, name, by_name in _reads(fn):
            if (code.co_filename, line, name) in seen:
                continue
            seen.add((code.co_filename, line, name))
            allowed, malformed = _allowed(code.co_filename, line, what)
            out.append(Read(code.co_filename, line, code.co_qualname, what, name, allowed, malformed, by_name))
    return out


def _reads(fn: FunctionType) -> Iterator[tuple[CodeType, int, str, str, bool]]:
    """Each read of `fn`'s code and of the code nested in it, but a task's own (`_task_codes`)."""
    free = dict(zip(fn.__code__.co_freevars, fn.__closure__ or (), strict=False))
    skipped = _task_codes(fn)
    yield from _scan(fn.__code__, fn.__globals__, free, _parameters(fn))
    todo = [c for c in fn.__code__.co_consts if isinstance(c, CodeType)]
    while todo:
        code = todo.pop(0)
        if (code.co_name, code.co_firstlineno) in skipped:
            continue
        yield from _scan(code, fn.__globals__, free, {})
        todo += [c for c in code.co_consts if isinstance(c, CodeType)]


def _parameters(fn: FunctionType) -> dict[str, Any]:
    """The parameters of `fn` whose annotation names a class (`Path`, `InputFile`, `X | None`),
    each as a value of that class."""
    try:
        annotations = inspect.get_annotations(fn, eval_str=True)
    except Exception:  # an annotation that does not evaluate: none of them is known
        return {}
    code = fn.__code__
    names = code.co_varnames[: code.co_argcount + code.co_kwonlyargcount]
    return {name: typed for name in names if (typed := _of_type(annotations.get(name))) is not _UNKNOWN}


def _of_type(annotation: Any) -> Any:
    """A value of the class `annotation` names, or of the one class of a union with None; not
    known for any other annotation."""
    if isinstance(annotation, type) and not typing.get_args(annotation):
        return _Typed(annotation)
    if typing.get_origin(annotation) in (typing.Union, types.UnionType):
        classes = [a for a in typing.get_args(annotation) if a is not type(None)]
        if len(classes) == 1 and isinstance(classes[0], type):
            return _Typed(classes[0])
    return _UNKNOWN


def _scan(
    code: CodeType, globals_: dict[str, Any], free: dict[str, Any], parameters: dict[str, Any]
) -> Iterator[tuple[CodeType, int, str, str, bool]]:
    """The reads of `code` alone (not of the code nested in it). Each name the code loads is
    resolved as it sees it, and each attribute it reads after it: of a module, of a class, and of
    a value of a known class (`parameters`: the code's own parameters of a known class)."""
    current: Any = _UNKNOWN
    imported: Any = _UNKNOWN  # the module an IMPORT_NAME left for the IMPORT_FROMs after it
    local: dict[str, Any] = dict(parameters)  # a local name of a known value or class, until the code binds it anew
    line = code.co_firstlineno
    instructions = list(dis.get_instructions(code))
    for i, ins in enumerate(instructions):
        line = ins.positions.lineno if ins.positions is not None and ins.positions.lineno else line
        op, arg = ins.opname, ins.argval
        if op in ("LOAD_GLOBAL", "LOAD_NAME"):
            current = _global(arg, globals_)
        elif op == "LOAD_DEREF":
            cell = free.get(arg)
            current = _content(cell) if cell is not None else _UNKNOWN
        elif op == "STORE_FAST_LOAD_FAST":
            local.pop(arg[0], None)
            current = local.get(arg[1], _UNKNOWN)
        elif "LOAD_FAST" in op:  # LOAD_FAST, LOAD_FAST_BORROW, LOAD_FAST_LOAD_FAST, ...
            current = local.get(arg[-1] if isinstance(arg, tuple) else arg, _UNKNOWN)
        elif op == "LOAD_ATTR":
            if current is _UNKNOWN:  # of a value whose type is not known: a path's read, by its name
                if arg in PATH_READS:
                    yield code, line, "file", f".{arg}()", True
                continue
            current = _attribute(current, arg)
        elif op == "IMPORT_NAME":
            fromlist = instructions[i - 1].argval if i > 0 else None
            level = instructions[i - 2].argval if i > 1 else 0
            current = imported = _imported(str(arg), fromlist, level)
            continue
        elif op == "IMPORT_FROM":
            current = _attribute(imported, arg) if isinstance(imported, (ModuleType, type)) else _UNKNOWN
            continue
        elif op.startswith("STORE_FAST"):
            stored = arg if isinstance(arg, tuple) else (arg,)
            if i > 0 and instructions[i - 1].opname in ("IMPORT_NAME", "IMPORT_FROM"):
                local[stored[0]] = current
            else:
                for name in stored:
                    local.pop(name, None)
            current = _UNKNOWN
            continue
        else:
            current = _UNKNOWN
            continue
        if current is _UNKNOWN or isinstance(current, (ModuleType, _Typed)):
            continue
        found = read_of(current)
        if found is None or (found[1] == "asyncio.sleep" and _sleeps_0(instructions, i)):
            continue
        yield code, line, found[0], found[1], False


def _global(name: str, globals_: dict[str, Any]) -> Any:
    if name in globals_:
        return globals_[name]
    return vars(builtins).get(name, _UNKNOWN)


def _content(cell: Any) -> Any:
    try:
        return cell.cell_contents
    except ValueError:  # an empty cell
        return _UNKNOWN


def _attribute(value: Any, name: str) -> Any:
    """The attribute `name` of a module (read from its namespace, so no module `__getattr__`
    runs) or of a class; of a value of a known class, its member (`_member`)."""
    if value is _UNKNOWN:
        return _UNKNOWN
    if isinstance(value, ModuleType):
        return vars(value).get(name, _UNKNOWN)
    if isinstance(value, type):
        try:
            return getattr(value, name)
        except Exception:  # a class whose attribute raises: not known
            return _UNKNOWN
    return _member(value.cls if isinstance(value, _Typed) else type(value), name)


def _member(cls: type, name: str) -> Any:
    """What `name` of a value of `cls` is, read from the class and never from the value: a field
    the class annotates, as a value of its class (`_of_type`); a method, as the function the class
    holds, which `read_of` compares; a property, as a value of the class its getter returns. Not
    known for anything else."""
    try:
        if name in (hints := _hints(cls)):
            return _of_type(hints[name])
        found = inspect.getattr_static(cls, name, _UNKNOWN)
        if isinstance(found, property):
            return _of_type(_hints(found.fget).get("return")) if found.fget is not None else _UNKNOWN
        if isinstance(found, (FunctionType, BuiltinFunctionType, staticmethod, classmethod)) or inspect.ismethoddescriptor(found):
            return getattr(cls, name)
    except Exception:  # a class whose members do not read: not known
        return _UNKNOWN
    return _UNKNOWN


def _hints(owner: Any) -> dict[str, Any]:
    """The annotations of a class or a function, evaluated; none when they do not evaluate."""
    try:
        return typing.get_type_hints(owner)
    except Exception:
        return {}


def _imported(name: str, fromlist: Any, level: Any) -> Any:
    """The module an `import` in the code binds, as far as this process has imported it: the top
    package for `import a.b`, `a.b` for `from a.b import c`; a relative import is not known."""
    if level:
        return _UNKNOWN
    module = sys.modules.get(name if fromlist else name.partition(".")[0])
    return module if module is not None else _UNKNOWN


def _sleeps_0(instructions: list[dis.Instruction], at: int) -> bool:
    """Whether the `asyncio.sleep` loaded at `at` is called with the one argument 0, which yields
    to the flow loop and needs no clock."""
    after = [ins for ins in instructions[at + 1 : at + 4] if ins.opname != "PUSH_NULL"][:2]
    return (
        len(after) == 2
        and after[0].opname in ("LOAD_CONST", "LOAD_SMALL_INT")
        and after[0].argval == 0
        and not isinstance(after[0].argval, bool)
        and after[1].opname == "CALL"
        and after[1].arg == 1
    )


def _task_codes(fn: FunctionType) -> set[tuple[str, int]]:
    """The code nested in `fn` that runs as part of a task, not as flow code, by its name and
    first line: an inner function decorated with `python_task`, and a lambda given as a task's
    `outside_state=`. Found in `fn`'s source; none when it has no source."""
    try:
        lines, first = inspect.getsourcelines(fn)
        tree = ast.parse(textwrap.dedent("".join(lines)))
    except (OSError, TypeError, SyntaxError, IndentationError):
        return set()

    def names(node: ast.expr, *targets: Any) -> bool:
        """Whether `node` (a decorator, a callee) names one of `targets`, or calls one."""
        if isinstance(node, ast.Call):
            node = node.func
        parts: list[str] = []
        while isinstance(node, ast.Attribute):
            parts.insert(0, node.attr)
            node = node.value
        if not isinstance(node, ast.Name):
            return False
        value = _global(node.id, fn.__globals__)
        for part in parts:
            value = _attribute(value, part) if value is not _UNKNOWN else _UNKNOWN
        return any(value is t for t in targets)

    skipped: set[tuple[str, int]] = set()
    for node in ast.walk(tree):
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)) and node.decorator_list:
            if any(names(d, python_task) for d in node.decorator_list):
                skipped.add((node.name, node.decorator_list[0].lineno + first - 1))
        elif isinstance(node, ast.Call) and names(node.func, agent_task, python_task):
            skipped.update(
                ("<lambda>", k.value.lineno + first - 1)
                for k in node.keywords
                if k.arg == "outside_state" and isinstance(k.value, ast.Lambda)
            )
    return skipped


def _allowed(filename: str, line: int, what: str) -> tuple[str, str]:
    """The reason of the comment that allows a read of `what` at `line`: on that line, or on the
    comment lines right above it; and what is wrong with a comment of the allowing form there
    that does not read as one. ('', '') when there is none."""
    candidates = [linecache.getline(filename, line)]
    above = line - 1
    while above > 0 and (text := linecache.getline(filename, above)).lstrip().startswith("#"):
        candidates.append(text)
        above -= 1
    malformed = ""
    for text in candidates:
        found = ALLOW.search(text)
        if found is None:
            continue
        named = _NAMED.match(found.group("rest"))
        if named is None:
            malformed = "it gives no reason after the names of what it allows"
            continue
        allows = [n.strip() for n in named.group("names").split(",") if n.strip()]
        unknown = [n for n in allows if n not in WHAT]
        if unknown:
            malformed = f"it names {', '.join(unknown)}, which is none of {', '.join(WHAT)}"
            continue
        if what in allows:
            return named.group("reason"), ""
    return "", malformed
