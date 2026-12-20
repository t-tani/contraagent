"""The loops of flow code, and the pass of each, counted as the code runs.

A **loop** is a `for`, `async for` or `while` statement of an `async def` function of
flow code (an async flow), named by
its first line. Its **pass** is one iteration: 1 when the loop is entered, plus 1
each time control goes back to the loop's start (a back edge: the end of the
body, or `continue`), in that frame activation. When a loop goes back to its
start, the passes of the loops inside it are reset: they start again at 1 when
next entered. A comprehension is not a loop: its tasks are a fan-out and have
no pass of their own.

**Static part** (`loops_of(code)`, once per code object). From the function's
source, the `for`, `async for` and `while` statements (not those of nested
functions), each with its span; the region that runs once per pass excludes a
`for`'s iterable (evaluated once, before the first pass) and an `else` clause. From
the bytecode, the instructions a back edge goes to (a loop's **heads**): a `for`'s
`FOR_ITER`, an `async for`'s `GET_ANEXT`, and a `while`'s first instruction of its
test and of its first statement. Comprehension code is skipped. Code with no source
falls back to the bytecode alone: each backward jump target is a loop (a `for` when
the target is a `FOR_ITER` or a `GET_ANEXT`, else a `while`), named by the target's
line; a `while` takes the
smaller line of its target and of its back jumps, which is its `while` line on
every Python version. Targets on one line are one loop. `is_while(file, line)`
says which loops are `while` loops: `max_passes` bounds those only.

**Bounds** (`max_passes(n)`, a decorator). An async flow's function may
carry its own bound: `n` passes for each `while` loop of its code, in every call of
it, in place of the run's `max_passes`. `bound(file, line)` is a loop's own bound, or
None for the run's.

**Runtime part** (`LoopCounter`, `counting`). A `sys.monitoring` tool (the
first free id of 3 and 4, named `contraagent`) receives the `JUMP` events of
the process while a counter is active. A jump that is not a backward jump to a
head of flow code returns `DISABLE`, so each such location reports once and
never again; a back edge to a head adds a pass to its loop for the jumping
frame. The counts belong to the active `LoopCounter` (a context variable) and,
within it, to the flow call whose code is running, and are dropped when that
flow call ends. The tool id is freed when the last counter stops. With no free
tool id nothing is counted and every pass is None.

**Conditions** under which this stays safe, each held by a test (`tests/test_passes.py`):

* Another tool holds ids 3 and 4: nothing is counted, every pass is None, and the run
  goes on as any other.
* `DISABLE` stays on a location after the tool id is freed, on 3.12 to 3.14 alike
  (`clear_tool_id` on 3.14 does not undo it). So the last counter to stop calls
  `sys.monitoring.restart_events()` after freeing the id: a tool that takes the id later
  receives every `JUMP`. It turns the locations every tool disabled back on, once; each
  tool's callback disables them again on their next event, which costs a call per
  location and changes nothing they report.
* The callback finds the jumping frame as its caller's frame (`inspect.currentframe()`
  and its `f_back`), as CPython runs a callback on top of the frame whose event it
  reports, and as coverage.py relies on too. On another implementation (or with no
  `sys.monitoring`) the tool is not taken and nothing is counted.
* The analysis of a code object is kept only while the code object lives (`_codes` holds a
  weak reference to it), so code made anew by `exec` at each call does not make it grow. It
  is kept by the code object itself, not by equal code: two files may hold equal code, which
  compares equal, and each has the loops of its own file.

Cost: about 1 µs per back edge in flow code; nothing per back edge elsewhere
after the first.
"""

from __future__ import annotations

import ast
import contextlib
import dataclasses
import inspect
import sys
import textwrap
import threading
import weakref
from collections.abc import Callable, Generator, Iterator
from contextvars import ContextVar
from dataclasses import dataclass, field
from types import CodeType, FrameType
from typing import Any

from contraagent._internal.dispatch.code import flow_code
from contraagent._internal.dispatch.flowloop import not_flow_code
from contraagent._internal.dispatch.records import Loop
from contraagent._internal.pipeline import code_names
from contraagent._internal.pipeline.code_names import Instruction

#: The tool ids tried, in order: 0, 1, 2 and 5 are the debugger's, coverage's, the profiler's and the optimizer's.
TOOL_IDS = (3, 4)
TOOL_NAME = "contraagent"

Pos = tuple[int, int]  # (line, column)


@dataclass(frozen=True)
class _Loop:
    line: int  # its first line: its name
    start: Pos
    end: Pos
    once: tuple[tuple[Pos, Pos], ...]  # spans inside it that do not run once per pass: a `for`'s iterable, an `else`
    inner: tuple[int, ...]  # the lines of the loops inside it
    while_: bool = False  # a `while` loop (`max_passes` bounds these only)
    test: tuple[Pos, Pos] | None = None  # a `while`'s test
    body: int | None = None  # a `while`: the offset of its first statement's first instruction


@dataclass
class _Code:
    """What one code object's loops are."""

    loops: dict[int, _Loop] = field(default_factory=dict)  # by line
    heads: dict[int, int] = field(default_factory=dict)  # instruction offset -> loop line
    ranges: dict[int, tuple[int, int]] = field(default_factory=dict)  # bytecode only: loop line -> (first, last offset)
    positions: list = field(default_factory=list)  # per instruction (offset // 2): (line, end line, col, end col)


_NONE = _Code()


class _ByCode:
    """The analysis of each code object, kept by the object itself while it lives."""

    def __init__(self) -> None:
        self._held: dict[int, tuple[weakref.ref[CodeType], _Code]] = {}

    def __iter__(self) -> Iterator[CodeType]:
        return iter([code for ref, _ in list(self._held.values()) if (code := ref()) is not None])

    def get(self, code: CodeType) -> _Code | None:
        held = self._held.get(id(code))
        return held[1] if held is not None and held[0]() is code else None

    def __setitem__(self, code: CodeType, info: _Code) -> None:
        key = id(code)

        def forget(ref: weakref.ref[CodeType]) -> None:  # runs as the code is freed: it raises nothing
            held = self._held.get(key)
            if held is not None and held[0] is ref:
                self._held.pop(key, None)

        self._held[key] = (weakref.ref(code, forget), info)


_codes = _ByCode()
_whiles: set[tuple[str, int]] = set()  # (file, line) of each `while` loop of the code analysed
_bounds: dict[tuple[str, int], int] = {}  # (file, line) of a `while` loop -> its function's `max_passes(n)`


def is_while(file: str, line: int) -> bool:
    """Whether the loop of flow code at `file:line` is a `while` loop (`max_passes` bounds
    these; a `for` loop ends with its iterable)."""
    return (file, line) in _whiles


def bound(file: str, line: int) -> int | None:
    """The passes the `while` loop at `file:line` may make, when its function carries
    `max_passes(n)`; None: the run's `max_passes`."""
    return _bounds.get((file, line))


def max_passes[F: Callable[..., Any]](n: int, /) -> Callable[[F], F]:
    """A decorator: each `while` loop of the `async def` function it decorates may make `n`
    passes, in every call of it, in place of the run's `max_passes` (`[run] max_passes`). A
    task call, or the creation of a child flow call, in a later pass raises `TooManyPasses`.
    It returns the function itself. Loops with different bounds go in functions of their own
    (`await helper()` runs one in the same flow call). An `n` that is not a positive integer
    raises ValueError; a function that is not an `async def` function, or has no `while` loop
    (a `for` loop ends with its iterable), raises TypeError.

    A pass is one iteration of one loop (`contraagent docs concepts`, pass): 1 as the loop is
    entered, and one more each time it goes back to its start (the end of its body, or
    `continue`), whether or not that iteration created a task. A loop entered again starts
    again at pass 1, and each flow call counts its own: two flow calls of one function share
    no passes. A `for` or `async for` loop and a comprehension have no bound. Passes are
    counted from the loops' back edges as the flow runs (`sys.monitoring`, about 1 µs each);
    when the two monitoring tool ids it can use (3 and 4) are both taken, a frame's pass is
    null and no loop is bounded. A loop of code outside flow code (the standard library,
    contraagent) is not counted."""
    if isinstance(n, bool) or not isinstance(n, int) or n < 1:
        raise ValueError(f"max_passes({n!r}): the passes of a `while` loop are a positive integer")

    def bounded(fn: F) -> F:
        code = getattr(fn, "__code__", None)
        name = getattr(fn, "__qualname__", repr(fn))
        if not isinstance(code, CodeType) or not code.co_flags & inspect.CO_COROUTINE:
            raise TypeError(f"@max_passes({n}) on {name}: only the loops of an async def function are counted {_TOPIC}")
        info = loops_of(code) if flow_code(code.co_filename) else _analyse(code)
        whiles = [loop.line for loop in info.loops.values() if loop.while_]
        if not whiles:
            raise TypeError(f"@max_passes({n}) on {name}: it has no `while` loop to bound; a `for` loop ends with its iterable {_TOPIC}")
        _bounds.update({(code.co_filename, line): n for line in whiles})
        return fn

    return bounded


_TOPIC = "(contraagent docs tasks, Loops and passes)"


def loops_of(code: CodeType) -> _Code:
    """The loops of an `async def` function's code in flow code; none for any other code."""
    info = _codes.get(code)
    if info is None:
        with not_flow_code():  # contraagent's own work, not the flow step's (`FlowLoop.slow_s`)
            info = _codes[code] = _analyse(code) if code.co_flags & inspect.CO_COROUTINE and flow_code(code.co_filename) else _NONE
            _whiles.update((code.co_filename, loop.line) for loop in info.loops.values() if loop.while_)
    return info


def _analyse(code: CodeType) -> _Code:
    try:
        instructions = code_names.instructions(code)
    except Exception:
        return _NONE
    info = _from_source(code, instructions)
    if info is None:
        info = _from_bytecode(instructions)
    if info.loops:
        info.positions = list(code.co_positions())
    return info


def _span(node: ast.expr | ast.stmt, offset: int) -> tuple[Pos, Pos]:
    end_line = node.end_lineno if node.end_lineno is not None else node.lineno
    end_col = node.end_col_offset if node.end_col_offset is not None else 10**6
    return (node.lineno + offset, node.col_offset), (end_line + offset, end_col)


def _inside(p: tuple[Pos, Pos], span: tuple[Pos, Pos]) -> bool:
    return span[0] <= p[0] and p[1] <= span[1]


def _pos(ins: Instruction) -> tuple[Pos, Pos] | None:
    p = ins.positions
    if p is None or p.lineno is None or p.col_offset is None:
        return None
    return (p.lineno, p.col_offset), (p.end_lineno or p.lineno, p.end_col_offset if p.end_col_offset is not None else p.col_offset)


#: The instruction a `for` loop goes back to: `FOR_ITER`, or `GET_ANEXT` for an `async for`.
_FOR_HEADS = frozenset({"FOR_ITER", "GET_ANEXT"})


def _from_source(code: CodeType, instructions: list[Instruction]) -> _Code | None:
    """Loops and heads from the function's AST; None when its source cannot be read."""
    try:
        lines, first = inspect.getsourcelines(code)
        tree = ast.parse(textwrap.dedent("".join(lines)))
    except (OSError, TypeError, SyntaxError, IndentationError):
        return None
    func = next((n for n in tree.body if isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef))), None)
    if func is None or func.name != code.co_name:
        return None
    # The source is dedented, so its columns are off by the indentation of its first line.
    indent = len(lines[0]) - len(lines[0].lstrip())
    offset = first - 1

    def span(node: ast.expr | ast.stmt) -> tuple[Pos, Pos]:
        (sl, sc), (el, ec) = _span(node, offset)
        return (sl, sc + indent), (el, ec + indent)

    found: list[ast.For | ast.AsyncFor | ast.While] = []
    comprehensions: list[tuple[Pos, Pos]] = []
    stack: list[ast.AST] = list(func.body)
    while stack:
        node = stack.pop()
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef, ast.Lambda)):
            continue  # another code object
        if isinstance(node, (ast.ListComp, ast.SetComp, ast.DictComp, ast.GeneratorExp)):
            comprehensions.append(span(node))
            continue
        if isinstance(node, (ast.For, ast.AsyncFor, ast.While)):
            found.append(node)
        stack.extend(ast.iter_child_nodes(node))
    if not found:
        return _Code()
    spans = {id(n): span(n) for n in found}
    info = _Code()
    for n in found:
        s = spans[id(n)]
        once = [span(n.iter)] if isinstance(n, (ast.For, ast.AsyncFor)) else []
        if n.orelse:
            once.append((span(n.orelse[0])[0], span(n.orelse[-1])[1]))
        inner = tuple(m.lineno + offset for m in found if m is not n and _inside(spans[id(m)], s))
        info.loops[n.lineno + offset] = _Loop(n.lineno + offset, s[0], s[1], tuple(once), inner, isinstance(n, ast.While))

    def in_comprehension(p: tuple[Pos, Pos]) -> bool:
        return any(_inside(p, c) for c in comprehensions)

    def innermost(p: tuple[Pos, Pos], kinds: tuple[type, ...]) -> ast.For | ast.AsyncFor | ast.While | None:
        around = [n for n in found if isinstance(n, kinds) and _inside(p, spans[id(n)])]
        return max(around, key=lambda n: spans[id(n)][0], default=None)

    for ins in instructions:  # a `for` goes back to its FOR_ITER, an `async for` to its GET_ANEXT
        p = _pos(ins)
        if ins.opname not in _FOR_HEADS or p is None or in_comprehension(p):
            continue
        loop = innermost(p, (ast.For,) if ins.opname == "FOR_ITER" else (ast.AsyncFor,))
        if loop is not None:
            info.heads.setdefault(ins.offset, loop.lineno + offset)
    for n in found:  # a `while` goes back to its test or to its first statement
        if not isinstance(n, ast.While):
            continue
        firsts = []
        for part in (n.test, n.body[0]):
            s = span(part)
            at = [ins.offset for ins in instructions if (p := _pos(ins)) is not None and _inside(p, s) and not in_comprehension(p)]
            firsts.append(min(at) if at else None)
            if at:
                info.heads.setdefault(min(at), n.lineno + offset)
        line = n.lineno + offset
        info.loops[line] = dataclasses.replace(info.loops[line], test=span(n.test), body=firsts[1])
    return info


def _from_bytecode(instructions: list[Instruction]) -> _Code:
    """Loops from backward jumps alone: each target is a loop, named by its line, spanning
    the offsets from it to its last backward jump."""
    line_at: dict[int, int] = {}
    last = 0
    for ins in instructions:
        p = ins.positions
        last = p.lineno if p is not None and p.lineno is not None else last
        line_at[ins.offset] = last
    for_heads = {ins.offset for ins in instructions if ins.opname in _FOR_HEADS}
    opnames = {ins.offset: ins.opname for ins in instructions}
    ends: dict[int, int] = {}
    lines: dict[int, int] = {}
    for ins in instructions:
        if _backward(ins) and opnames.get(int(ins.argval)) != "END_SEND":  # not an `await`'s cleanup
            target = int(ins.argval)
            ends[target] = max(ends.get(target, 0), ins.offset)
            # A `for` goes back to its FOR_ITER, an `async for` to its GET_ANEXT, on its line. A `while` goes back to its
            # test, or (before 3.14) to its body from a copy of the test: the smaller
            # line of target and jump is the `while` line in both.
            here = line_at.get(target, 0)
            lines[target] = here if target in for_heads else min(lines.get(target, here), line_at.get(ins.offset, here))
    info = _Code()
    for target, end in sorted(ends.items()):
        line = lines[target]
        a, b = info.ranges.get(line, (target, end))  # targets on one line are one loop
        info.ranges[line] = (min(a, target), max(b, end))
        info.heads[target] = line
    for line, (a, b) in info.ranges.items():
        inner = tuple(m for m, (c, d) in info.ranges.items() if m != line and a <= c and d <= b)
        info.loops[line] = _Loop(line, (0, 0), (0, 0), (), inner, a not in for_heads)
    return info


def _backward(ins: Instruction) -> bool:
    """A backward jump that may close a loop: not `JUMP_BACKWARD_NO_INTERRUPT`, the send
    loop of `yield from` and `await`."""
    return "JUMP" in ins.opname and ins.opname != "JUMP_BACKWARD_NO_INTERRUPT" and isinstance(ins.argval, int) and ins.argval < ins.offset


def around(info: _Code, f: FrameType) -> list[tuple[int, int]]:
    """The loops of `info` whose pass `f` is in, outermost first: (line, 1 when `f` is in a
    `while`'s test after its body, which comes before the back edge, else 0)."""
    if info.ranges:
        return [(line, 0) for line, (a, b) in sorted(info.ranges.items(), key=lambda kv: kv[1][0]) if a <= f.f_lasti <= b]
    p = info.positions[f.f_lasti // 2] if 0 <= f.f_lasti // 2 < len(info.positions) else None
    if p is not None and p[0] is not None and p[2] is not None:
        here: tuple[Pos, Pos] = ((p[0], p[2]), (p[1] or p[0], p[3] if p[3] is not None else p[2]))
    else:
        line = f.f_lineno or 0
        here = ((line, 0), (line, 0))
    out = []
    for loop in info.loops.values():
        if _inside(here, (loop.start, loop.end)) and not any(_inside(here, s) for s in loop.once):
            out.append(loop)
    # A `while`'s test is compiled again after its body on some versions: evaluated there,
    # it belongs to the next pass, though the back edge that counts it comes after it.
    return [
        (loop.line, int(loop.test is not None and loop.body is not None and f.f_lasti > loop.body and _inside(here, loop.test)))
        for loop in sorted(out, key=lambda loop: loop.start)
    ]


# --- counting ----------------------------------------------------------------------


class LoopCounter:
    """The passes of the loops of flow code, per frame, for one run.

    `current()` names the flow call whose code is running (its counts are dropped with
    `drop(call)` when it ends). `loops(frame)`: the loops whose pass the frame is in,
    outermost first, with their passes (None while nothing is counted).
    """

    def __init__(self, current: Callable[[], object] = lambda: None) -> None:
        self._current = current
        self._counts: dict[FrameType, dict[int, int]] = {}
        self._frames: dict[object, list[FrameType]] = {}
        self.active = False

    def loops(self, f: FrameType) -> tuple[Loop, ...]:
        info = loops_of(f.f_code)
        if not info.loops:
            return ()
        counts = self._counts.get(f, {})
        return tuple(Loop(line=line, pass_=counts.get(line, 1) + ahead if self.active else None) for line, ahead in around(info, f))

    def drop(self, call: object) -> None:
        """Forget the counts of the frames of flow call `call`."""
        for f in self._frames.pop(call, ()):
            self._counts.pop(f, None)

    def clear(self) -> None:
        self._counts.clear()
        self._frames.clear()

    def _back_edge(self, f: FrameType, info: _Code, line: int) -> None:
        counts = self._counts.get(f)
        if counts is None:
            counts = self._counts[f] = {}
            self._frames.setdefault(self._current(), []).append(f)
        counts[line] = counts.get(line, 1) + 1
        for inner in info.loops[line].inner:
            counts.pop(inner, None)


_active: ContextVar[LoopCounter | None] = ContextVar("contraagent_loop_counter", default=None)
_lock = threading.Lock()
_users = 0
_tool: int | None = None


@contextlib.contextmanager
def counting(counter: LoopCounter) -> Generator[LoopCounter]:
    """Count the passes of the flow code this thread runs into `counter` until the block ends."""
    _acquire()
    token = _active.set(counter)
    counter.active = _tool is not None
    try:
        yield counter
    finally:
        _active.reset(token)
        counter.active = False
        counter.clear()
        _release()


def _monitoring() -> Any:
    """`sys.monitoring` where the callback can find the jumping frame (CPython); None
    elsewhere, and nothing is counted."""
    return getattr(sys, "monitoring", None) if sys.implementation.name == "cpython" else None


def _acquire() -> None:
    global _users, _tool
    with _lock:
        _users += 1
        if _users > 1:
            return
        mon = _monitoring()
        if mon is None:
            return
        for tool in TOOL_IDS:
            try:
                mon.use_tool_id(tool, TOOL_NAME)
            except ValueError:  # in use by another tool
                continue
            mon.register_callback(tool, mon.events.JUMP, _on_jump)
            mon.set_events(tool, mon.events.JUMP)
            _tool = tool
            return


def _release() -> None:
    global _users, _tool
    with _lock:
        _users -= 1
        if _users > 0 or _tool is None:
            return
        mon = sys.monitoring
        mon.set_events(_tool, 0)
        mon.register_callback(_tool, mon.events.JUMP, None)
        mon.free_tool_id(_tool)
        mon.restart_events()  # the locations this tool disabled: on again for the id's next holder
        _tool = None


def _on_jump(code: CodeType, src: int, dst: int) -> object:
    info = _codes.get(code)
    if info is None:
        info = loops_of(code)
    line = info.heads.get(dst) if dst < src else None
    if line is None:
        return sys.monitoring.DISABLE  # never a back edge of flow code: not reported again
    counter = _active.get()
    here = inspect.currentframe()
    if counter is not None and here is not None and here.f_back is not None:
        counter._back_edge(here.f_back, info, line)  # CPython runs the callback on top of the jumping frame
    return None
