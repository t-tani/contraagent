"""What flow code reads that the run does not give it, found without running it.

A resume runs the flow again from its start and gives each task it skips the output the run
recorded, so the flow takes the run's path only when it decides from what the run gives it:
the results of its task calls and flow calls, the rows and questions of its tasks, the order of
an `Arrivals`, a deadline, and its own arguments. A call that reads the clock, a file, the
environment or randomness, that waits for a time, or that starts a thread gives another answer
on a resume, or fails on the flow loop, so a resume that decides by it may take another path.
`FlowDecides` in `lean/Contraagent/Pipeline/Pipeline/Promises.lean` assumes that flow code
decides only by what it read from the run; this module finds the calls that break it. A write
is none of these: it gives the flow nothing to decide by, and a side effect belongs in a Python
task for another reason, that a resume runs flow code again.

`flow_reads(roots)` looks at the bytecode of the flow code that runs when the roots run (the
flow and its arguments), and returns each read with its file and line. It starts from the
functions the roots reach other than through the body of a class (`reach.Reach`), and follows a
function only where code it looks at calls it or names it as a value:

- a function the code names: a global, a name it imports, a value of its closure, an attribute
  of a module, a default argument, the function a `functools.partial` or a decorator wraps;
- a method called on a value whose class is known (below), and the method of the same name of
  each class the walk met that derives from that class;
- `__new__`, `__init__` and `__post_init__` of a class of flow code that the code calls, and
  `__call__` of a value of a known class that it calls; `super().name` on the bases of the
  method's class.

A method called on a value whose class is not known is followed by its name: each method of
that name of a class of flow code that the walk met. The special methods (`__enter__`,
`__iter__`, ...) of a class whose values the code holds are followed too, as Python calls them
by syntax. A read found only that way is reported with the call it was reached through
(`Read.through`), as it may be another class's method that runs. A class the code only defines
or stores is no call of its methods.

A name is resolved as the function sees it (`code_names`): a global, a builtin, a value of its
closure, a local name in the order the code binds it (`t = time`; a name a comprehension or a
class body binds shadows the global), an attribute of a module or a class among them
(`time.monotonic`, `datetime.datetime.now`, a submodule), and a module the function imports
itself, relative imports included. A read is one of `READS`: a call of the standard library that
`_table` lists, by the object it names, however the code names it (`from time import monotonic
as now`), and through a `functools.partial` of it. `asyncio.sleep(0)`, `asyncio.timeout(None)`,
`asyncio.wait_for(x, None)`, and `asyncio.wait` and `asyncio.as_completed` with no timeout need
no clock and are none. A module's `__getattr__` is never run, so a name that only it gives is
not known.

The class of a value is known here when the value is (a global, a value of the closure, what a
known value holds in its own namespace), when it is a parameter whose annotation names a class
(an inner function's too, from its source), for `self` and `cls` of a method of a class of flow
code, for an attribute of a value of a known class that the class or a base annotates (a field
of a model), for what a call of a class of flow code makes, and for the event loop
`asyncio.get_running_loop()` and `asyncio.get_event_loop()` give. Each annotation is evaluated
on its own, in its module's globals and the names its `if TYPE_CHECKING:` blocks import from
modules already imported, so a string annotation evaluates and one that does not leaves the
others known; `Optional`, `X | None`, `Annotated`, `ClassVar` and `Final` are read as the class
they hold. A method is resolved on its class, so `path.read_text()` of a `Path` is a read, and
`report.read_text()` of an `InputFile`, contraagent's own and pinned by its hash, is none,
through a subclass too. Of a value whose class is not known (a value the code computes, a union
of two classes), a call of a method of `pathlib.Path` that reads the file system is a read
matched by its name alone (`by_name`): a value of another type with a method of that name is
taken for one.

Not followed: code of contraagent, of the standard library and of an installed package (under
`site-packages`); code that runs as part of a task (`code_names.task_code`: a Python task's own
function, a task's `outside_state` and `validators`, an inner function decorated with
`@python_task`, and a lambda or a function given as `outside_state=`); a function the code
receives as a value it computes (a callback in a list built at run time); a method a library
calls on its own (a pydantic validator); and what a called function of another library reads.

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
import functools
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
import threading
import time
import types
import typing
import uuid
from collections import deque
from collections.abc import Iterator, Sequence
from dataclasses import dataclass, field
from types import BuiltinFunctionType, CodeType, FunctionType, MethodType, ModuleType
from typing import Any

from contraagent._internal.pipeline import code_names
from contraagent._internal.pipeline.code_names import Instruction, Scope
from contraagent._internal.pipeline.reach import Reach, flow_class, followed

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

_UNKNOWN = code_names.UNKNOWN  # a value the code computes: not known here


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
    not resolved to the object it calls. `through`: how the code was reached when only by a
    method's name or by syntax (`flow_reads`), '' when a call resolved to it."""

    file: str
    line: int
    function: str
    what: str
    name: str
    allowed: str = ""
    malformed: str = ""
    by_name: bool = False
    through: str = ""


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
    add("sleep", asyncio, "asyncio", "sleep", "wait_for", "timeout", "timeout_at", "wait", "as_completed")
    add("sleep", time, "time", "sleep")
    add("sleep", asyncio.AbstractEventLoop, "loop", "call_later", "call_at")
    add("thread", threading, "threading", "Thread", "Timer")
    add("thread", concurrent.futures, "concurrent.futures", "ThreadPoolExecutor", "ProcessPoolExecutor")
    add("thread", asyncio, "asyncio", "to_thread")
    add("thread", asyncio.AbstractEventLoop, "loop", "run_in_executor", "call_soon_threadsafe")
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


def checked(fn: FunctionType) -> bool:
    """Whether `flow_reads` looks at `fn`: code of flow code that is not of an installed package
    (`reach.followed`)."""
    return followed(fn.__code__.co_filename)


#: A call that needs no clock when one argument is a constant, or absent: the argument's position
#: (None: keyword only), its keyword, and the constant (`asyncio.sleep(0)` yields to the flow loop).
_NO_CLOCK: dict[str, tuple[int | None, str, Any]] = {
    "asyncio.sleep": (0, "delay", 0),
    "asyncio.timeout": (0, "delay", None),
    "asyncio.timeout_at": (0, "when", None),
    "asyncio.wait_for": (1, "timeout", None),
    "asyncio.wait": (None, "timeout", None),
    "asyncio.as_completed": (None, "timeout", None),
}

#: The calls whose result is a value of a known class: the event loop flow code runs on.
_RESULTS: dict[Any, type] = {asyncio.get_running_loop: asyncio.AbstractEventLoop, asyncio.get_event_loop: asyncio.AbstractEventLoop}

#: The special methods Python calls when it makes a class or an instance, not on a value.
_MAKING = frozenset({"__new__", "__init__", "__post_init__"})
_NOT_ON_VALUES = _MAKING | {"__init_subclass__", "__set_name__", "__class_getitem__", "__subclasshook__", "__prepare__"}

_CALLS = frozenset({"CALL", "CALL_KW", "CALL_FUNCTION_EX"})
#: Instructions of a call's arguments that carry the whole call's position (`f(*a, **k)`).
_PLUMBING = frozenset(
    {
        "PUSH_NULL",
        "KW_NAMES",
        "BUILD_MAP",
        "DICT_MERGE",
        "DICT_UPDATE",
        "LIST_EXTEND",
        "BUILD_LIST",
        "BUILD_TUPLE",
        "LIST_TO_TUPLE",
        "CALL_INTRINSIC_1",
    }
)


def flow_reads(roots: Sequence[Any]) -> list[Read]:
    """The reads of the flow code that `roots` reach (`reach.Reach`) and that `checked` holds
    of, of the code nested in them, and of each function their code calls or names, as the module
    docstring says; in the order found, each read once."""
    _NAMESPACES.clear()
    follow = _Follow()
    try:
        follow.run(roots)
    finally:
        _NAMESPACES.clear()
    return follow.out


@dataclass
class _Found:
    """What scanning code found besides its reads, for `_Follow` to follow."""

    named: list[Any] = field(default_factory=list)  # functions and classes the code names or calls
    typed: list[tuple[type, str]] = field(default_factory=list)  # (class, attribute) read on a value of a known class
    unknown: list[tuple[str, str]] = field(default_factory=list)  # (attribute, file:line) read on a value of an unknown class
    held: list[type] = field(default_factory=list)  # classes of the values the code holds


class _Follow:
    """The functions `flow_reads` looks at, and the reads it found in them. A function reached
    by a call resolved to it is looked at before any reached only by a method's name or by
    syntax (`through`), so that a read of code reached both ways is an error."""

    def __init__(self) -> None:
        self.reach = Reach()
        self.out: list[Read] = []
        self._reads: set[tuple[str, int, str]] = set()
        self._done: set[int] = set()  # id of each function looked at: two functions of equal code differ in their closures
        self._queues: tuple[deque[tuple[FunctionType, str]], deque[tuple[FunctionType, str]]] = (deque(), deque())
        self._typed: list[tuple[type, str, str]] = []
        self._unknown: list[tuple[str, str, str]] = []
        self._held: dict[type, str] = {}
        self._tried: set[tuple[int, int]] = set()  # (id of a function, id of the route's access) followed by name

    def run(self, roots: Sequence[Any]) -> None:
        self._push(self.reach.add(*roots), "")
        for cls in self.reach.held:
            self._held.setdefault(cls, "")
        while True:
            self._drain()
            if self._push_all(self._overrides(precise=True)):
                continue
            if self._push_all([*self._overrides(precise=False), *self._by_name(), *self._special()]):
                continue
            return

    def _push(self, functions: Sequence[Any], route: str) -> None:
        for fn in functions:
            if isinstance(fn, FunctionType) and id(fn) not in self._done:
                self._queues[bool(route)].append((fn, route))

    def _push_all(self, items: list[tuple[FunctionType, str]]) -> bool:
        pushed = False
        for fn, route in items:
            if id(fn) not in self._done:
                self._push([fn], route)
                pushed = True
        return pushed

    def _drain(self) -> None:
        while any(self._queues):
            fn, route = (self._queues[0] or self._queues[1]).popleft()
            if id(fn) in self._done:
                continue
            self._done.add(id(fn))
            if not checked(fn):
                continue
            found = _Found()
            for code, line, what, name, by_name in _reads(fn, found):
                if (code.co_filename, line, name) in self._reads:
                    continue
                self._reads.add((code.co_filename, line, name))
                allowed, malformed = _allowed(code.co_filename, line, what)
                self.out.append(Read(code.co_filename, line, code.co_qualname, what, name, allowed, malformed, by_name, route))
            for value in found.named:
                self._push([*self.reach.add(value), value] if isinstance(value, FunctionType) else self.reach.add(value), route)
            self._typed += [(cls, name, route) for cls, name in found.typed]
            self._unknown += [(name, where, route) for name, where in found.unknown]
            for cls in found.held:
                self._held.setdefault(cls, route)
                self.reach.add(cls)

    def _overrides(self, precise: bool) -> list[tuple[FunctionType, str]]:
        """The methods of the classes met that override a method called on a value of a base."""
        out: list[tuple[FunctionType, str]] = []
        for cls, name, route in self._typed:
            if (route == "") != precise:
                continue
            for sub in self.reach.classes:
                if sub is not cls and _subclass(sub, cls) and name in vars(sub):
                    out += [(fn, route) for fn in _functions(vars(sub)[name])]
        return out

    def _by_name(self) -> list[tuple[FunctionType, str]]:
        """Each method of a class met whose name the code reads on a value of an unknown class."""
        out: list[tuple[FunctionType, str]] = []
        for index, (name, where, route) in enumerate(self._unknown):
            for cls in self.reach.classes:
                for fn in _functions(vars(cls).get(name)):
                    if (id(fn), index) in self._tried:
                        continue
                    self._tried.add((id(fn), index))
                    out.append(
                        (
                            fn,
                            route
                            or f"{cls.__qualname__}.{name}, called as .{name} at {where} on a value whose class the check cannot tell",
                        )
                    )
        return out

    def _special(self) -> list[tuple[FunctionType, str]]:
        """The special methods of each class whose values the code holds, which Python calls by
        syntax (`with`, `for`, operators), not by their names."""
        out: list[tuple[FunctionType, str]] = []
        for cls, route in list(self._held.items()):
            for klass in cls.__mro__:
                if not flow_class(klass):
                    continue
                for name, value in vars(klass).items():
                    if name.startswith("__") and name.endswith("__") and name not in _NOT_ON_VALUES:
                        why = route or f"{klass.__qualname__}.{name}, which Python calls by syntax on a value of {cls.__qualname__}"
                        out += [(fn, why) for fn in _functions(value)]
        return out


def _subclass(sub: type, cls: type) -> bool:
    try:
        return issubclass(sub, cls)
    except TypeError:
        return False


def _functions(value: Any) -> list[FunctionType]:
    """The functions a value of a class's body runs when called or read: a function, a static or
    class method's, a property's."""
    if isinstance(value, (staticmethod, classmethod)):
        value = value.__func__
    if isinstance(value, property):
        return [f for f in (value.fget, value.fset, value.fdel) if isinstance(f, FunctionType)]
    return [value] if isinstance(value, FunctionType) else []


def _reads(fn: FunctionType, found: _Found) -> Iterator[tuple[CodeType, int, str, str, bool]]:
    """Each read of `fn`'s code and of the flow code nested in it (`code_names.nested`), and into
    `found` what the code calls and names. The nested code sees the values of `fn`'s closure, and
    `fn`'s parameters of a known class that no code of `fn` binds anew, by the names it does not
    bind itself."""
    code = fn.__code__
    scope = code_names.scope_of(fn)
    outside = code_names.task_code(fn)
    inner = _inner_parameters(fn)
    parameters = _parameters(fn) | _first(fn)
    yield from _scan(code, scope, parameters, found, outside)
    rebound = _rebound(code)
    enclosing = dict(scope.closure) | {n: v for n, v in parameters.items() if n in code.co_cellvars and n not in rebound}
    todo = [(c, at, enclosing) for c, at in code_names.nested(code, outside)]
    while todo:
        nested_code, at, enclosing = todo.pop(0)
        seen = {n: enclosing[n] for n in code_names.free_names(nested_code) if n in enclosing}
        own = inner.get(at, {}) if at is not None else {}
        yield from _scan(nested_code, Scope(scope.globals, scope.package, seen), own, found, outside)
        keep = {n: v for n, v in enclosing.items() if n not in nested_code.co_varnames and n not in nested_code.co_cellvars}
        todo += [(c, a, keep) for c, a in code_names.nested(nested_code, outside)]


def _rebound(code: CodeType) -> set[str]:
    """The names of cells that `code`, or the code nested in it, binds (`nonlocal`, or a cell
    of its own after its start)."""
    names: set[str] = set()
    stack = [code]
    while stack:
        c = stack.pop()
        names |= {ins.argval for ins in code_names.instructions(c) if ins.opname in ("STORE_DEREF", "DELETE_DEREF")}
        stack += [k for k, _ in code_names.nested(c)]
    return names


def _globals_of(fn: Any) -> dict[str, Any]:
    return code_names.module_globals(fn) if isinstance(fn, FunctionType) else {}


def _parameters(fn: FunctionType) -> dict[str, Any]:
    """The parameters of `fn` whose annotation names a class (`Path`, `InputFile`, `X | None`),
    each as a value of that class."""
    annotations = _annotations(fn, _globals_of(fn))
    code = fn.__code__
    names = code.co_varnames[: code.co_argcount + code.co_kwonlyargcount]
    return {name: typed for name in names if (typed := _of_type(annotations.get(name))) is not _UNKNOWN}


def _first(fn: FunctionType) -> dict[str, Any]:
    """The first parameter of a method that a class of flow code defines, when its annotation
    does not name a class: `self` as a value of the class, `cls` of a class method as the class
    itself. The class is found by `fn`'s qualified name among the module's globals (not for a
    class defined inside a function)."""
    *path, name = fn.__qualname__.split(".")
    owner: Any = _globals_of(fn).get(path[0], _UNKNOWN) if path else _UNKNOWN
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


def _inner_parameters(fn: FunctionType) -> dict[tuple[int, int], dict[str, Any]]:
    """The parameters of each inner function of `fn` whose annotation names a class (`_of_type`),
    by the line and column where the function starts. Found in `fn`'s source; none when it has
    no source."""
    tree, line_offset = code_names.source_tree(fn)
    out: dict[tuple[int, int], dict[str, Any]] = {}
    namespace = _namespace(_globals_of(fn))
    for node in ast.walk(tree) if tree is not None else ():
        if not isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef, ast.Lambda)):
            continue
        typed: dict[str, Any] = {}
        arguments = node.args
        for argument in (*arguments.posonlyargs, *arguments.args, *arguments.kwonlyargs):
            if argument.annotation is None:
                continue
            try:
                value = eval(ast.unparse(argument.annotation), namespace)
            except Exception:
                continue
            if (known := _of_type(value)) is not _UNKNOWN:
                typed[argument.arg] = known
        out[(node.lineno + line_offset, node.col_offset)] = typed
    return out


def _scan(
    code: CodeType, scope: Scope, parameters: dict[str, Any], found: _Found, outside: code_names.Outside
) -> Iterator[tuple[CodeType, int, str, str, bool]]:
    """The reads of `code` alone (not of the code nested in it), and into `found` what it calls
    and names. Each name the code loads is resolved as it sees it (`code_names.refs`), and each
    attribute it reads after it: of a module, of a class, and of a value of a known class
    (`parameters`: the code's own parameters of a known class). A local name keeps what the code
    last bound to it, in the order of the code: a module, a class or a value it knows
    (`t = time`), and what an import binds; a read bound to a local name is reported where it is
    loaded, once. A name that a comprehension binds is the code's own again after it. A call
    gives a value of a class of flow code it calls, or of `_RESULTS`."""
    current: Any = _UNKNOWN
    local: dict[str, Any] = dict(parameters)  # what each local name holds; _UNKNOWN once bound to what is not known
    saved: dict[str, Any] = {}  # a local name a comprehension binds, with what it held before
    line = code.co_firstlineno
    instructions = code_names.instructions(code)
    refs = code_names.refs(code, scope, outside)
    after: list[Any] = []  # the value each instruction left, as far as it is known
    super_class: Any = _UNKNOWN  # the class of the method a `super()` names (`__class__`)
    for i, (ins, ref) in enumerate(zip(instructions, refs, strict=True)):
        line = ins.positions.lineno if ins.positions is not None and ins.positions.lineno else line
        op, arg = ins.opname, ins.argval
        previous = instructions[i - 1].opname if i > 0 else ""
        loaded = False  # whether `current` is a value the code just named, to compare with the reads
        if outside.holds(ins):
            current = _UNKNOWN
        elif op == "LOAD_FAST_AND_CLEAR":
            saved[arg] = local.pop(arg, _UNKNOWN)
            current = _UNKNOWN
        elif op == "STORE_FAST_LOAD_FAST":
            local[arg[0]] = _UNKNOWN
            current, loaded = local.get(arg[1], _UNKNOWN), True
        elif op.startswith(("STORE_FAST", "STORE_DEREF", "STORE_NAME")):
            stored = arg if isinstance(arg, tuple) else (arg,)
            if previous == "SWAP" and stored[0] in saved:  # the end of a comprehension gives the name back
                local[stored[0]] = saved.pop(stored[0])
            elif previous in ("IMPORT_NAME", "IMPORT_FROM") or (len(stored) == 1 and read_of(_unpartial(current)) is None):
                local[stored[0]] = current
            else:
                local.update(dict.fromkeys(stored, _UNKNOWN))
            current = _UNKNOWN
        elif op in _CALLS:
            current = _called(after, _callee(instructions, i), found)
        elif ref is None:
            current = _UNKNOWN
        elif ref.kind in ("import", "module") and op in ("IMPORT_NAME", "IMPORT_FROM"):
            current = ref.value
        elif ref.kind in ("global", "module"):
            current, loaded = ref.value, True
        elif ref.kind in ("local", "class"):
            current, loaded = local.get(ref.name, ref.value), True
        elif ref.kind == "closure":
            current, loaded = ref.value if ref.value is not _UNKNOWN else local.get(ref.name, _UNKNOWN), True
            super_class = current if ref.name == "__class__" else super_class
        elif op == "LOAD_SUPER_ATTR":
            current, loaded = _super_member(super_class, arg, found, line, code), True
        elif op == "LOAD_ATTR":
            if current is _UNKNOWN:  # of a value whose type is not known: a path's read, by its name
                found.unknown.append((arg, f"{code.co_filename}:{line}"))
                if arg in PATH_READS:
                    yield code, line, "file", f".{arg}()", True
            else:
                _note_attribute(current, arg, "fget", found)
                current, loaded = _attribute(current, arg), True
        else:  # STORE_ATTR, DELETE_ATTR: the receiver is the value the code named last
            if current is _UNKNOWN:
                found.unknown.append((arg, f"{code.co_filename}:{line}"))
            else:
                _note_attribute(current, arg, "fset" if op == "STORE_ATTR" else "fdel", found)
            current = _UNKNOWN
        after.append(current)
        if not loaded or current is _UNKNOWN or isinstance(current, ModuleType):
            continue
        if isinstance(current, _Typed) or (not isinstance(current, type) and flow_class(type(current))):
            cls = current.cls if isinstance(current, _Typed) else type(current)
            if flow_class(cls):
                found.held.append(cls)
            continue
        function = current.__func__ if isinstance(current, MethodType) else current
        if isinstance(function, FunctionType) and checked(function):
            found.named.append(function)
        elif isinstance(current, type) and flow_class(current):
            found.named.append(current)
        read = read_of(_unpartial(current))
        if read is None or _needs_no_clock(read[1], instructions, i):
            continue
        yield code, line, read[0], read[1], False


def _note_attribute(receiver: Any, name: str, accessor: str, found: _Found) -> None:
    """Note an attribute read or written on a value whose class is known: the method of that
    name of a class that derives from it (`found.typed`), and a property's function."""
    cls = receiver.cls if isinstance(receiver, _Typed) else receiver if isinstance(receiver, type) else type(receiver)
    if isinstance(receiver, _Typed):
        found.typed.append((cls, name))
    try:
        held = inspect.getattr_static(cls, name, None) if not isinstance(receiver, type) else None
    except Exception:
        held = None
    if isinstance(held, property) and isinstance(getattr(held, accessor), FunctionType):
        found.named.append(getattr(held, accessor))


def _super_member(owner: Any, name: str, found: _Found, line: int, code: CodeType) -> Any:
    """What `super().name` gives in a method of `owner`: the member of the first base after it
    that defines `name`; not known when `owner` is not."""
    if not isinstance(owner, type):
        found.unknown.append((name, f"{code.co_filename}:{line}"))
        return _UNKNOWN
    for klass in owner.__mro__[1:]:
        if name in vars(klass):
            value = vars(klass)[name]
            found.named += _functions(value)
            return value.__func__ if isinstance(value, (staticmethod, classmethod)) else value
    return _UNKNOWN


def _callee(instructions: list[Instruction], at: int) -> int | None:
    """The instruction that left the callable of the call at `at`: the last one before it that
    starts where the call starts, but the instructions that pass its arguments. None when the
    positions do not tell (code compiled without them)."""
    start = _start(instructions[at])
    if start is None:
        return None
    for j in range(at - 1, -1, -1):
        ins = instructions[j]
        here = _start(ins)
        if here is None or here < start:
            return None
        if here != start or ins.opname in _PLUMBING or (j == at - 1 and instructions[at].opname == "CALL_KW"):
            continue
        return j
    return None


def _called(after: list[Any], callee: int | None, found: _Found) -> Any:
    """What a call gives, as far as it is known, and into `found` what it calls besides the
    callable itself: a class of flow code gives a value of it, through its `__new__`, `__init__`
    and `__post_init__`; a value of a known class runs its `__call__`."""
    value = after[callee] if callee is not None else _UNKNOWN
    if isinstance(value, type):
        if not flow_class(value):
            return _UNKNOWN
        for name in _MAKING:
            found.named += _functions(inspect.getattr_static(value, name, None))
        found.held.append(value)
        return _Typed(value)
    if isinstance(value, _Typed) or (value is not _UNKNOWN and flow_class(type(value))):
        cls = value.cls if isinstance(value, _Typed) else type(value)
        found.named += _functions(inspect.getattr_static(cls, "__call__", None))
        return _UNKNOWN
    try:
        return _Typed(_RESULTS[value]) if value in _RESULTS else _UNKNOWN
    except TypeError:  # a value that does not hash
        return _UNKNOWN


def _needs_no_clock(name: str, instructions: list[Instruction], at: int) -> bool:
    """Whether the call of `name` loaded at `at` needs no clock (`_NO_CLOCK`): its argument is
    the constant there, or absent."""
    if name not in _NO_CLOCK:
        return False
    position, keyword, constant = _NO_CLOCK[name]
    start = _start(instructions[at])
    call = next(
        (k for k in range(at + 1, len(instructions)) if instructions[k].opname in _CALLS and _start(instructions[k]) == start),
        None,
    )
    if call is None or start is None or instructions[call].opname == "CALL_FUNCTION_EX":
        return False
    kwnames: tuple[Any, ...] = ()
    before = call - 1
    if instructions[call].opname == "CALL_KW" or instructions[before].opname == "KW_NAMES":
        kwnames = tuple(instructions[before].argval)
        before -= 1
    count = (instructions[call].arg or 0) - len(kwnames)
    if keyword in kwnames:
        if kwnames[-1] != keyword:
            return False
        value = instructions[before]
    elif position is None or count <= position:
        return position is None  # a keyword-only timeout that is not given
    elif kwnames or count != position + 1:
        return False
    else:
        value = instructions[before]
    if value.opname not in ("LOAD_CONST", "LOAD_SMALL_INT") or isinstance(value.argval, bool):
        return False
    return value.argval is None if constant is None else value.argval == constant


def _start(ins: Instruction) -> tuple[int, int] | None:
    p = ins.positions
    if p is None or p.lineno is None or p.col_offset is None:
        return None
    return p.lineno, p.col_offset


def _unpartial(value: Any) -> Any:
    """The function a `functools.partial` calls (`partial(time.sleep, 1)` sleeps); any other value
    itself."""
    while isinstance(value, functools.partial):
        value = value.func
    return value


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
        module = code_names.module_named(statement.module or "", statement.level, package)
        for alias in statement.names:
            value = _attribute(module, alias.name) if module is not _UNKNOWN else _UNKNOWN
            if value is not _UNKNOWN:
                out[alias.asname or alias.name] = value
    return out


def _attribute(value: Any, name: str) -> Any:
    """The attribute `name` of a module (read from its namespace, so no module `__getattr__`
    runs; a submodule this process imported counts) or of a class; of a value it knows, what the
    value holds under `name` in its own namespace (`vars`), when that is not None; else, and of a
    value of a known class, its member (`_member`)."""
    if value is _UNKNOWN:
        return _UNKNOWN
    if isinstance(value, ModuleType):
        return code_names.module_attribute(value, name)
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
            return _of_type(_annotations(getter, _globals_of(getter)).get("return")) if getter is not None else _UNKNOWN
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
