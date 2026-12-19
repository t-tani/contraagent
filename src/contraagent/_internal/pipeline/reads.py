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
reaches (`reach.walk`), of the code nested in it (lambdas, comprehensions, inner functions), and
of each function of flow code that this code names but the walk did not reach (a function it
imports itself, a method of a value of a known class), and returns each read with its file and
line. A name is resolved as the function sees it: a global, a builtin, a value of its closure, a
local name in the order the code binds it (`t = time`; a name a comprehension or a class body
binds shadows the global), an attribute of a module or a class among them (`time.monotonic`,
`datetime.datetime.now`, a submodule), and a module the function imports itself, relative
imports included. A read is one of `READS`: a call of the standard library that `_reads` lists,
by the object it names, however the code names it (`from time import monotonic as now`), and
through a `functools.partial` of it. A module's `__getattr__` is never run, so a name that only it
gives is not known. The type of a value is known here when the value is (a global, a value of the
closure, what a known value holds in its own namespace), when it is a parameter whose annotation
names a class (an inner function's too, from its source), for `self` and `cls` of a method of a
class of flow code, and for an attribute of a value of a known class that the class or a base
annotates (a field of a model). Each annotation is evaluated on its own, in its module's globals
and the names its `if TYPE_CHECKING:` blocks import from modules already imported, so a string
annotation evaluates and one that does not leaves the others known; `Optional`, `X | None`,
`Annotated`, `ClassVar` and `Final` are read as the class they hold. A method is resolved on its
class, so `path.read_text()` of a `Path` is a read, and `report.read_text()` of an `InputFile`,
contraagent's own and pinned by its hash, is none, through a subclass too. Of a value whose type
is not known (a value the code computes, a union of two classes), a call of a method of
`pathlib.Path` that reads the file system is a read matched by its name alone (`by_name`): a
value of another type with a method of that name is taken for one.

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
import functools
import glob
import importlib.util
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
    "clock": "a time it waits for is the deadline of a time box (contraagent.time_box), and a time it records comes from a Python task",
    "file": "read the file in a Python task and await its output, or give it to a task as an InputFile",
    "environment": "read it in a Python task, or give it to the flow as an argument",
    "randomness": "choose in a Python task, or with random.Random(seed) of a seed the flow is given",
    "sleep": "wait for a time box (contraagent.time_box) as a source of contraagent.arrivals, or give the work a time box",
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
    """The reads of `functions` that `checked` holds of, of the code nested in them, and of each
    function of flow code that their code names (`_reads`), in the order of the functions and of
    their lines; each read once."""
    _NAMESPACES.clear()
    out: list[Read] = []
    seen: set[tuple[str, int, str]] = set()
    todo = list(functions)
    done: set[CodeType] = set()
    while todo:
        fn = todo.pop(0)
        if fn.__code__ in done or not checked(fn):
            continue
        done.add(fn.__code__)
        for code, line, what, name, by_name in _reads(fn, todo):
            if (code.co_filename, line, name) in seen:
                continue
            seen.add((code.co_filename, line, name))
            allowed, malformed = _allowed(code.co_filename, line, what)
            out.append(Read(code.co_filename, line, code.co_qualname, what, name, allowed, malformed, by_name))
    _NAMESPACES.clear()
    return out


def _reads(fn: FunctionType, named: list[FunctionType]) -> Iterator[tuple[CodeType, int, str, str, bool]]:
    """Each read of `fn`'s code and of the code nested in it, but a task's own (`_nested`).
    Each function of flow code that the code names goes into `named`: one it imports itself, and
    a method of a value of a known class.
    The nested code sees the values of `fn`'s closure, and `fn`'s parameters of a known class
    that no code of `fn` binds anew, by the names it does not bind itself."""
    code = fn.__code__
    free = dict(zip(code.co_freevars, fn.__closure__ or (), strict=False))
    skipped, nested = _nested(fn)
    parameters = _parameters(fn) | _first(fn)
    yield from _scan(code, fn.__globals__, free, parameters, named)
    rebound = _rebound(code)
    enclosing = {n: _content(c) for n, c in free.items()} | {
        n: v for n, v in parameters.items() if n in code.co_cellvars and n not in rebound
    }
    todo = [(c, enclosing) for c in code.co_consts if isinstance(c, CodeType)]
    while todo:
        code, enclosing = todo.pop(0)
        if (code.co_name, code.co_firstlineno) in skipped:
            continue
        seen = {n: enclosing[n] for n in code.co_freevars if n in enclosing}
        yield from _scan(code, fn.__globals__, {}, seen | nested.get((code.co_name, code.co_firstlineno), {}), named)
        inner = {n: v for n, v in enclosing.items() if n not in code.co_varnames and n not in code.co_cellvars}
        todo += [(c, inner) for c in code.co_consts if isinstance(c, CodeType)]


def _rebound(code: CodeType) -> set[str]:
    """The names of cells that `code`, or the code nested in it, binds (`nonlocal`, or a cell
    of its own after its start)."""
    names: set[str] = set()
    stack = [code]
    while stack:
        c = stack.pop()
        names |= {ins.argval for ins in dis.get_instructions(c) if ins.opname in ("STORE_DEREF", "DELETE_DEREF")}
        stack += [k for k in c.co_consts if isinstance(k, CodeType)]
    return names


def _parameters(fn: FunctionType) -> dict[str, Any]:
    """The parameters of `fn` whose annotation names a class (`Path`, `InputFile`, `X | None`),
    each as a value of that class."""
    annotations = _annotations(fn, fn.__globals__)
    code = fn.__code__
    names = code.co_varnames[: code.co_argcount + code.co_kwonlyargcount]
    return {name: typed for name in names if (typed := _of_type(annotations.get(name))) is not _UNKNOWN}


def _first(fn: FunctionType) -> dict[str, Any]:
    """The first parameter of a method that a class of flow code defines, when its annotation
    does not name a class: `self` as a value of the class, `cls` of a class method as the class
    itself. The class is found by `fn`'s qualified name among the module's globals (not for a
    class defined inside a function)."""
    *path, name = fn.__qualname__.split(".")
    owner: Any = fn.__globals__.get(path[0], _UNKNOWN) if path else _UNKNOWN
    for part in path[1:]:
        owner = vars(owner).get(part, _UNKNOWN) if isinstance(owner, type) else _UNKNOWN
    code = fn.__code__
    if not isinstance(owner, type) or not code.co_argcount:
        return {}
    held = vars(owner).get(name)
    if isinstance(held, classmethod):
        return {code.co_varnames[0]: owner} if inspect.unwrap(held.__func__) is fn else {}
    held_functions = (held.fget, held.fset, held.fdel) if isinstance(held, property) else (held,)
    if isinstance(held, staticmethod) or not any(f is not None and inspect.unwrap(f) is fn for f in held_functions):
        return {}
    return {code.co_varnames[0]: _Typed(owner)}


def _of_type(annotation: Any) -> Any:
    """A value of the class `annotation` names (`Annotated`, `ClassVar` and `Final` read as the
    type they hold), or of the one
    class of a union with None; not known for any other annotation."""
    if typing.get_origin(annotation) in (typing.Annotated, typing.ClassVar, typing.Final):
        annotation = typing.get_args(annotation)[0]
    if isinstance(annotation, type) and not typing.get_args(annotation):
        return _Typed(annotation)
    if typing.get_origin(annotation) in (typing.Union, types.UnionType):
        classes = [a for a in typing.get_args(annotation) if a is not type(None)]
        if len(classes) == 1:
            return _of_type(classes[0])
    return _UNKNOWN


#: The names each module's annotations are evaluated with (`_namespace`), while one `flow_reads` runs.
_NAMESPACES: dict[int, tuple[dict[str, Any], dict[str, Any]]] = {}


def _annotations(owner: Any, globals_: dict[str, Any], locals_: dict[str, Any] | None = None) -> dict[str, Any]:
    """The annotations of a function or of a class itself (not of its bases), each evaluated on
    its own in `_namespace(globals_)`: one that does not evaluate is left out, and the others
    stay known. A string annotation (`from __future__ import annotations`) and a name that
    only `if TYPE_CHECKING:` imports evaluate too."""
    try:
        if sys.version_info >= (3, 14):
            import annotationlib

            raw = annotationlib.get_annotations(owner, format=annotationlib.Format.STRING)
        else:
            raw = inspect.get_annotations(owner)
    except Exception:  # annotations that do not read: none is known
        return {}
    namespace = _namespace(globals_)
    out: dict[str, Any] = {}
    for name, annotation in raw.items():
        if not isinstance(annotation, str):
            out[name] = annotation
            continue
        try:
            out[name] = eval(annotation, namespace, locals_)
        except Exception:
            continue
    return out


def _namespace(globals_: dict[str, Any]) -> dict[str, Any]:
    """The names a module's annotations are evaluated with: its globals, and the names that its
    `if TYPE_CHECKING:` blocks import, taken from the modules this process has already imported
    (nothing is imported here)."""
    held = _NAMESPACES.get(id(globals_))
    if held is not None and held[0] is globals_:
        return held[1]
    checking: dict[str, Any] = {}
    file = globals_.get("__file__")
    try:
        tree = ast.parse("".join(linecache.getlines(file))) if isinstance(file, str) else None
    except (SyntaxError, ValueError):
        tree = None
    for node in tree.body if tree is not None else ():
        if isinstance(node, ast.If) and ast.unparse(node.test) in ("TYPE_CHECKING", "typing.TYPE_CHECKING"):
            for statement in node.body:
                checking |= _bound(statement, globals_.get("__package__"))
    namespace = {**checking, **globals_}
    _NAMESPACES[id(globals_)] = (globals_, namespace)
    return namespace


def _bound(statement: ast.stmt, package: Any) -> dict[str, Any]:
    """The names an `import` statement binds, from the modules already imported; none for another
    statement, and none for a name whose module is not imported."""
    out: dict[str, Any] = {}
    if isinstance(statement, ast.Import):
        for alias in statement.names:
            module = sys.modules.get(alias.name if alias.asname else alias.name.partition(".")[0])
            if module is not None:
                out[alias.asname or alias.name.partition(".")[0]] = module
    elif isinstance(statement, ast.ImportFrom):
        module = _module(statement.module or "", statement.level, package)
        for alias in statement.names:
            value = _attribute(module, alias.name) if module is not _UNKNOWN else _UNKNOWN
            if value is not _UNKNOWN:
                out[alias.asname or alias.name] = value
    return out


def _module(name: str, level: int, package: Any) -> Any:
    """The module `name` names, `level` dots up from `package` for a relative import, when this
    process has imported it; not known otherwise."""
    if level:
        if not isinstance(package, str) or not package:
            return _UNKNOWN
        try:
            name = importlib.util.resolve_name("." * level + name, package)
        except ImportError:
            return _UNKNOWN
    return sys.modules.get(name, _UNKNOWN)


def _scan(
    code: CodeType, globals_: dict[str, Any], free: dict[str, Any], parameters: dict[str, Any], named: list[FunctionType]
) -> Iterator[tuple[CodeType, int, str, str, bool]]:
    """The reads of `code` alone (not of the code nested in it). Each name the code loads is
    resolved as it sees it, and each attribute it reads after it: of a module, of a class, and of
    a value of a known class (`parameters`: the code's own parameters of a known class). A local
    name keeps what the code last bound to it, in the order of the code: a module, a class or a
    value it knows (`t = time`), and what an import binds; a read bound to a local name is
    reported where it is loaded, once. A name that a comprehension binds is the code's own again
    after it."""
    current: Any = _UNKNOWN
    imported: Any = _UNKNOWN  # the module an IMPORT_NAME left for the IMPORT_FROMs after it
    local: dict[str, Any] = dict(parameters)  # what each local name holds; _UNKNOWN once bound to what is not known
    saved: dict[str, Any] = {}  # a local name a comprehension binds, with what it held before
    line = code.co_firstlineno
    instructions = list(dis.get_instructions(code))
    for i, ins in enumerate(instructions):
        line = ins.positions.lineno if ins.positions is not None and ins.positions.lineno else line
        op, arg = ins.opname, ins.argval
        previous = instructions[i - 1].opname if i > 0 else ""
        if op == "LOAD_NAME":  # in a class body: a name the body bound, else a global
            current = local[arg] if arg in local else _global(arg, globals_)
        elif op == "LOAD_GLOBAL":
            current = _global(arg, globals_)
        elif op == "LOAD_DEREF":
            cell = free.get(arg)
            current = _content(cell) if cell is not None else local.get(arg, _UNKNOWN)
        elif op == "LOAD_FAST_AND_CLEAR":
            saved[arg] = local.pop(arg, _UNKNOWN)
            current = _UNKNOWN
            continue
        elif op == "STORE_FAST_LOAD_FAST":
            local[arg[0]] = _UNKNOWN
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
            current = imported = _imported(str(arg), fromlist, level, globals_.get("__package__"))
            continue
        elif op == "IMPORT_FROM":
            current = _attribute(imported, arg) if isinstance(imported, (ModuleType, type)) else _UNKNOWN
            continue
        elif op.startswith(("STORE_FAST", "STORE_DEREF", "STORE_NAME")):
            stored = arg if isinstance(arg, tuple) else (arg,)
            if previous == "SWAP" and stored[0] in saved:  # the end of a comprehension gives the name back
                local[stored[0]] = saved.pop(stored[0])
            elif previous in ("IMPORT_NAME", "IMPORT_FROM") or (len(stored) == 1 and read_of(_unpartial(current)) is None):
                local[stored[0]] = current
            else:
                local.update(dict.fromkeys(stored, _UNKNOWN))
            current = _UNKNOWN
            continue
        else:
            current = _UNKNOWN
            continue
        if current is _UNKNOWN or isinstance(current, (ModuleType, _Typed)):
            continue
        function = current.__func__ if isinstance(current, MethodType) else current
        if isinstance(function, FunctionType) and checked(function):
            named.append(function)
        found = read_of(_unpartial(current))
        if found is None or (found[1] == "asyncio.sleep" and _sleeps_0(instructions, i)):
            continue
        yield code, line, found[0], found[1], False


def _unpartial(value: Any) -> Any:
    """The function a `functools.partial` calls (`partial(time.sleep, 1)` sleeps); any other value
    itself."""
    while isinstance(value, functools.partial):
        value = value.func
    return value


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
    runs; a submodule this process imported counts) or of a class; of a value it knows, what the
    value holds under `name` in its own namespace (`vars`), when that is not None; else, and of a
    value of a known class, its member (`_member`)."""
    if value is _UNKNOWN:
        return _UNKNOWN
    if isinstance(value, ModuleType):
        found = vars(value).get(name, _UNKNOWN)
        return sys.modules.get(f"{value.__name__}.{name}", _UNKNOWN) if found is _UNKNOWN else found
    if isinstance(value, type):
        try:
            return getattr(value, name)
        except Exception:  # a class whose attribute raises: not known
            return _UNKNOWN
    if isinstance(value, _Typed):
        return _member(value.cls, name)
    try:
        held = object.__getattribute__(value, "__dict__").get(name)
    except Exception:  # a value with no namespace of its own
        held = None
    return held if held is not None else _member(type(value), name)


def _member(cls: type, name: str) -> Any:
    """What `name` of a value of `cls` is, read from the class and never from the value: a field
    the class or one of its bases annotates, as a value of its class (`_of_type`); a method, as
    the function the class holds, which `read_of` compares; a property, as a value of the class
    its getter returns. Not known for anything else."""
    try:
        if name in (hints := _class_annotations(cls)):
            return _of_type(hints[name])
        found = inspect.getattr_static(cls, name, _UNKNOWN)
        if isinstance(found, property):
            getter = found.fget
            return _of_type(_annotations(getter, getattr(getter, "__globals__", {})).get("return")) if getter is not None else _UNKNOWN
        if isinstance(found, (FunctionType, BuiltinFunctionType, staticmethod, classmethod)) or inspect.ismethoddescriptor(found):
            return getattr(cls, name)
    except Exception:  # a class whose members do not read: not known
        return _UNKNOWN
    return _UNKNOWN


def _class_annotations(cls: type) -> dict[str, Any]:
    """The annotations of `cls` and of its bases, a class's own over its bases', each evaluated in
    its module (`_annotations`) with the class's namespace."""
    out: dict[str, Any] = {}
    for klass in reversed(cls.__mro__):
        module = sys.modules.get(klass.__module__)
        out |= _annotations(klass, vars(module) if module is not None else {}, dict(vars(klass)))
    return out


def _imported(name: str, fromlist: Any, level: Any, package: Any) -> Any:
    """The module an `import` in the code binds, as far as this process has imported it: the top
    package for `import a.b`, `a.b` for `from a.b import c`, and for a relative import the module
    it names from the code's own package."""
    return _module(name if fromlist or level else name.partition(".")[0], level or 0, package)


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


def _nested(fn: FunctionType) -> tuple[set[tuple[str, int]], dict[tuple[str, int], dict[str, Any]]]:
    """Of the code nested in `fn`, by its name and first line: the code that runs as part of a
    task, not as flow code (an inner function decorated with `python_task`, and a lambda given as
    a task's `outside_state=`); and the parameters of each inner function whose annotation names
    a class (`_of_type`). Found in `fn`'s source; none when it has no source."""
    try:
        lines, first = inspect.getsourcelines(fn)
        tree = ast.parse(textwrap.dedent("".join(lines)))
    except (OSError, TypeError, SyntaxError, IndentationError):
        return set(), {}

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

    def typed(arguments: ast.arguments) -> dict[str, Any]:
        out: dict[str, Any] = {}
        for argument in (*arguments.posonlyargs, *arguments.args, *arguments.kwonlyargs):
            if argument.annotation is None:
                continue
            try:
                value = eval(ast.unparse(argument.annotation), _namespace(fn.__globals__))
            except Exception:
                continue
            if (known := _of_type(value)) is not _UNKNOWN:
                out[argument.arg] = known
        return out

    skipped: set[tuple[str, int]] = set()
    parameters: dict[tuple[str, int], dict[str, Any]] = {}
    outer = tree.body[0] if tree.body else None
    for node in ast.walk(tree):
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)) and node is not outer:
            at = (node.name, (node.decorator_list[0] if node.decorator_list else node).lineno + first - 1)
            if any(names(d, python_task) for d in node.decorator_list):
                skipped.add(at)
            parameters[at] = typed(node.args)
        elif isinstance(node, ast.Call) and names(node.func, agent_task, python_task):
            skipped.update(
                ("<lambda>", k.value.lineno + first - 1)
                for k in node.keywords
                if k.arg == "outside_state" and isinstance(k.value, ast.Lambda)
            )
    return skipped, parameters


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
