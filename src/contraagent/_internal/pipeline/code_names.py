"""What the code of a function names, read from its instructions: the one module that reads them.

A code object's `co_names` holds every name its code uses by name, whatever the use: a global,
an attribute of any value, a name an import binds, and in a class body the names the body binds
itself. Only the instruction that uses a name says which it is. So the name `review` in
`h.review` is no use of a global `review`, nor of `tasks.review` because the code also reads
`tasks.draft`. contraagent reads names from code here and nowhere else:
`tests/test_code_names.py` fails when another module of `_internal` reads `co_names`,
`co_freevars` or `__globals__`, calls `inspect.getclosurevars`, or imports `dis`.

`refs(code, scope)` resolves each instruction of `code` that names something, in the order of
the code, as a `Ref` of one of these kinds:

- `global`: `LOAD_GLOBAL`, and `LOAD_NAME` of a name the code does not bind itself: the module's
  global of that name, else the builtin.
- `class`: `LOAD_NAME` of a name the code binds itself (`STORE_NAME`): a name of a class body,
  or of a module's own code. Its value is not known here.
- `local`: a local name, with what the code last bound to it when that is a value known here
  (a module an import bound, a global, a closure's value).
- `closure`: a name of the closure (`LOAD_DEREF`), with the value its cell holds.
- `import`: `IMPORT_NAME`, with the module the statement binds (the top package for
  `import a.b`, `a.b` for `from a.b import c`, a relative import from the code's package), as
  far as this process has imported it.
- `module`: an attribute read on a module known here (`tasks.review`, `pkg.sub.task`, through a
  local name an import bound, and `IMPORT_FROM`): the value its namespace holds (`vars`, so no
  module `__getattr__` runs), or a submodule this process imported.
- `attribute`: an attribute of any other value (`LOAD_ATTR`, `STORE_ATTR`, `DELETE_ATTR`,
  `LOAD_SUPER_ATTR`): its name alone, for the caller to resolve on what it knows of the value.

Code that runs as part of a task, not on the flow loop, names nothing (`outside`): the
`outside_state=` and `validators=` of a call of `agent_task` or `python_task`, the function given
to `python_task(...)`, a function decorated with `python_task` (by any name the code gives it,
an import inside the function included), and an inner function given by its name to one of
these. `nested(code, outside)` leaves that code out, by the line and column where it starts.

`names_used(code)` is the table of names the instructions index, unresolved: for a digest,
which tells code apart and resolves nothing (`pipeline/digests.py`).
"""

from __future__ import annotations

import ast
import builtins
import dis
import importlib.util
import inspect
import sys
from collections.abc import Mapping
from dataclasses import dataclass, field
from types import CodeType, FunctionType, ModuleType
from typing import Any, Literal

#: One instruction of code, as `instructions` gives it.
Instruction = dis.Instruction

#: A value not known here.
UNKNOWN: Any = type("Unknown", (), {"__repr__": lambda self: "UNKNOWN"})()

Kind = Literal["global", "class", "local", "closure", "import", "module", "attribute"]
Pos = tuple[int, int]  # (line, column)

_GLOBAL_LOADS = frozenset({"LOAD_GLOBAL", "LOAD_NAME", "LOAD_FROM_DICT_OR_GLOBALS"})
_ATTRIBUTES = frozenset({"LOAD_ATTR", "STORE_ATTR", "DELETE_ATTR", "LOAD_SUPER_ATTR"})
_CLOSURE_LOADS = frozenset({"LOAD_DEREF", "LOAD_CLASSDEREF", "LOAD_FROM_DICT_OR_DEREF"})


@dataclass(frozen=True)
class Ref:
    """What one instruction names: its kind (`Kind`), the name, and the value when it is known here."""

    kind: Kind
    name: str
    value: Any = UNKNOWN


@dataclass(frozen=True)
class Scope:
    """The names a code object sees besides its own: its module's globals and package, and the
    values of its closure that are known."""

    globals: Mapping[str, Any]
    package: str | None = None
    closure: Mapping[str, Any] = field(default_factory=dict)


@dataclass(frozen=True)
class Outside:
    """The spans of a function's source that run as part of a task (`task_code`)."""

    spans: tuple[tuple[Pos, Pos], ...] = ()

    def holds(self, ins: Instruction) -> bool:
        start = _start(ins)
        return start is not None and any(a <= start < b for a, b in self.spans)


NOTHING_OUTSIDE = Outside()


def instructions(code: CodeType) -> list[Instruction]:
    """The instructions of `code` (not of the code nested in it)."""
    return list(dis.get_instructions(code))


def scope_of(fn: FunctionType) -> Scope:
    """What `fn`'s code sees: its module's globals and package, and the values its cells hold."""
    return Scope(fn.__globals__, _package(fn.__globals__), closure_of(fn))


def module_globals(fn: FunctionType) -> dict[str, Any]:
    """The globals of `fn`'s module, as its code sees them."""
    return fn.__globals__


def closure_of(fn: FunctionType) -> dict[str, Any]:
    """Each name of `fn`'s closure whose cell holds a value, with the value."""
    out: dict[str, Any] = {}
    for name, cell in zip(fn.__code__.co_freevars, fn.__closure__ or (), strict=False):
        try:
            out[name] = cell.cell_contents
        except ValueError:  # an empty cell
            continue
    return out


def names_used(code: CodeType) -> tuple[str, ...]:
    """The table of names `code`'s instructions use by name (globals, attributes, imports, a
    class body's names, loaded, stored or deleted alike), as the instructions index it. Beside
    the bytecode, which says how each is used, it tells two code objects apart; it says nothing
    of what a name is, so a reader that resolves names takes `refs`. The kind of a `Ref` and
    whether there is one are no substitute: an attribute of a module counts as `module` only in
    a process that has imported the module, and a stored global is no `Ref`."""
    return code.co_names


def free_names(code: CodeType) -> tuple[str, ...]:
    """The names of `code`'s closure: those it takes from the code around it."""
    return code.co_freevars


def global_value(name: str, globals_: Mapping[str, Any]) -> Any:
    """The global `name` of a module, else the builtin; UNKNOWN when neither is."""
    if name in globals_:
        return globals_[name]
    return vars(builtins).get(name, UNKNOWN)


def module_named(name: str, level: int, package: Any) -> Any:
    """The module `name` names, `level` dots up from `package` for a relative import, when this
    process has imported it; UNKNOWN otherwise."""
    if level:
        if not isinstance(package, str) or not package:
            return UNKNOWN
        try:
            name = importlib.util.resolve_name("." * level + name, package)
        except ImportError:
            return UNKNOWN
    return sys.modules.get(name, UNKNOWN)


def module_attribute(module: ModuleType, name: str) -> Any:
    """What `module` holds under `name` in its namespace, or its submodule `name` that this
    process imported; UNKNOWN for neither. No module `__getattr__` runs."""
    found = vars(module).get(name, UNKNOWN)
    return sys.modules.get(f"{module.__name__}.{name}", UNKNOWN) if found is UNKNOWN else found


def refs(code: CodeType, scope: Scope, outside: Outside = NOTHING_OUTSIDE) -> list[Ref | None]:
    """What each instruction of `code` names, in the order of `instructions(code)`: a `Ref`, or
    None for an instruction that names nothing or runs as part of a task (`outside`)."""
    return _refs(code, scope, outside)[0]


def _refs(code: CodeType, scope: Scope, outside: Outside) -> tuple[list[Ref | None], dict[str, Any], list[CodeType]]:
    """`refs`, the known value each local name of `code` holds at its end, and the code nested in
    it that is not `outside`."""
    instructions_ = instructions(code)
    inner = [
        ins.argval for ins in instructions_ if ins.opname == "LOAD_CONST" and isinstance(ins.argval, CodeType) and not outside.holds(ins)
    ]
    own = {ins.argval for ins in instructions_ if ins.opname in ("STORE_NAME", "DELETE_NAME")}
    bound: dict[str, Any] = {}  # local names, with the known value the code last bound to each
    out: list[Ref | None] = []
    current: Any = UNKNOWN  # the value the last instruction left, when known here
    imported: Any = UNKNOWN  # the module an IMPORT_NAME left for the IMPORT_FROMs after it
    for i, ins in enumerate(instructions_):
        op, arg = ins.opname, ins.argval
        ref: Ref | None = None
        if op in _GLOBAL_LOADS and not (op == "LOAD_NAME" and arg in own):
            ref = Ref("global", arg, global_value(arg, scope.globals))
        elif op == "LOAD_NAME":
            ref = Ref("class", arg, bound.get(arg, UNKNOWN))
        elif op in _CLOSURE_LOADS:
            ref = Ref("closure", arg, scope.closure.get(arg, bound.get(arg, UNKNOWN)))
        elif "LOAD_FAST" in op and op != "LOAD_FAST_AND_CLEAR":
            name = arg[-1] if isinstance(arg, tuple) else arg
            ref = Ref("local", name, bound.get(name, UNKNOWN))
        elif op == "STORE_FAST_LOAD_FAST":
            bound.pop(arg[0], None)
            ref = Ref("local", arg[1], bound.get(arg[1], UNKNOWN))
        elif op == "IMPORT_NAME":
            fromlist = instructions_[i - 1].argval if i > 0 else None
            level = instructions_[i - 2].argval if i > 1 else 0
            name = str(arg) if fromlist or level else str(arg).partition(".")[0]
            imported = module_named(name, level or 0, scope.package)
            ref = Ref("import", str(arg), imported)
        elif op == "IMPORT_FROM":
            ref = Ref("module", arg, module_attribute(imported, arg) if isinstance(imported, ModuleType) else UNKNOWN)
        elif op == "LOAD_ATTR" and isinstance(current, ModuleType):
            ref = Ref("module", arg, module_attribute(current, arg))
        elif op in _ATTRIBUTES:
            ref = Ref("attribute", arg)
        elif op.startswith(("STORE_FAST", "STORE_DEREF", "STORE_NAME")):
            names = arg if isinstance(arg, tuple) else (arg,)
            for name in names:
                bound.pop(name, None)
            if len(names) == 1 and current is not UNKNOWN:
                bound[names[0]] = current
        if ref is not None and outside.holds(ins):
            ref = None
        out.append(ref)
        current = ref.value if ref is not None else UNKNOWN
    return out, bound, inner


def nested(code: CodeType, outside: Outside = NOTHING_OUTSIDE) -> list[tuple[CodeType, Pos | None]]:
    """The code nested in `code` itself (inner functions, lambdas, comprehensions, class bodies),
    each with the line and column where it starts in the source; none that runs as part of a
    task (`outside`)."""
    out: list[tuple[CodeType, Pos | None]] = []
    for ins in instructions(code):
        if ins.opname == "LOAD_CONST" and isinstance(ins.argval, CodeType) and not outside.holds(ins):
            out.append((ins.argval, _start(ins)))
    known = {id(c) for c, _ in out}
    out += [(c, None) for c in code.co_consts if isinstance(c, CodeType) and id(c) not in known]
    return out


def flow_refs(fn: FunctionType) -> list[tuple[CodeType, Ref]]:
    """Each reference of `fn`'s code and of the flow code nested in it (`nested`), with the code
    it is in. The code nested in a function sees the values the function's own names hold as far
    as they are known here: a module it imports, its closure's values."""
    found = _flow_refs(fn, NOTHING_OUTSIDE)
    if any(_makes_tasks(ref.value) for _, ref in found):  # only such code holds code that runs as a task
        found = _flow_refs(fn, task_code(fn))
    return found


def _flow_refs(fn: FunctionType, outside: Outside) -> list[tuple[CodeType, Ref]]:
    scope = scope_of(fn)
    out: list[tuple[CodeType, Ref]] = []
    todo: list[tuple[CodeType, dict[str, Any]]] = [(fn.__code__, dict(scope.closure))]
    while todo:
        code, closure = todo.pop()
        found, bound, inner = _refs(code, Scope(scope.globals, scope.package, closure), outside)
        out += [(code, ref) for ref in found if ref is not None]
        todo += [(c, closure | bound) for c in inner]
    return out


def _makes_tasks(value: Any) -> bool:
    from contraagent._internal.pipeline.spec import agent_task, python_task

    return value is agent_task or value is python_task


def task_code(fn: FunctionType) -> Outside:
    """The spans of `fn`'s source that run as part of a task: the `outside_state=` and
    `validators=` of a call of `agent_task` or `python_task`, the function given to
    `python_task(...)`, a function `python_task` decorates, and an inner function of `fn` that
    one of these names. None when `fn` has no source."""
    if not any(_makes_tasks(ref.value) for _, ref in _flow_refs(fn, NOTHING_OUTSIDE)):
        return NOTHING_OUTSIDE
    tree, line_offset = source_tree(fn)
    if tree is None:
        return NOTHING_OUTSIDE
    from contraagent._internal.pipeline.spec import agent_task, python_task

    globals_ = fn.__globals__
    package = _package(globals_)
    imports = _imports(tree, package)
    outer: ast.stmt | None = tree.body[0] if tree.body else None
    while isinstance(outer, ast.If) and outer.body:  # the block an indented function is parsed in
        outer = outer.body[0]

    def value(node: ast.expr) -> Any:
        parts: list[str] = []
        while isinstance(node, ast.Attribute):
            parts.insert(0, node.attr)
            node = node.value
        if not isinstance(node, ast.Name):
            return UNKNOWN
        found = imports.get(node.id, UNKNOWN)
        found = global_value(node.id, globals_) if found is UNKNOWN else found
        for part in parts:
            found = module_attribute(found, part) if isinstance(found, ModuleType) else inspect.getattr_static(found, part, UNKNOWN)
        return found

    def is_(node: ast.expr, target: Any) -> bool:
        return value(node.func if isinstance(node, ast.Call) else node) is target

    defs: dict[str, list[ast.FunctionDef | ast.AsyncFunctionDef]] = {}
    for node in ast.walk(tree):
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)) and node is not outer:
            defs.setdefault(node.name, []).append(node)
    spans: list[ast.AST] = []
    for node in ast.walk(tree):
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)) and node is not outer:
            if any(is_(d, python_task) for d in node.decorator_list):
                spans.append(node)
        elif isinstance(node, ast.Call):
            callee = value(node.func)
            given: list[ast.expr] = []
            if callee is agent_task or callee is python_task:
                given = [k.value for k in node.keywords if k.arg in ("outside_state", "validators")]
                given += node.args[:1] if callee is python_task else []
            elif isinstance(node.func, ast.Call) and value(node.func.func) is python_task:  # python_task(kind=...)(fn)
                given = node.args[:1]
            spans += given
            spans += [d for g in given for n in ast.walk(g) if isinstance(n, ast.Name) for d in defs.get(n.id, ())]
    return Outside(tuple(_span(n, line_offset) for n in spans))


def source_tree(fn: FunctionType) -> tuple[ast.Module | None, int]:
    """`fn`'s source parsed, with what to add to a line of the tree to get the file's; its
    columns are the file's."""
    try:
        lines, first = inspect.getsourcelines(fn)
    except (OSError, TypeError):
        return None, 0
    source = "".join(lines)
    offset = first - 1
    if source[:1].isspace():  # an indented function: parsed inside a block, columns kept
        source, offset = "if 1:\n" + source, first - 2
    try:
        return ast.parse(source), offset
    except (SyntaxError, ValueError):
        return None, 0


def _imports(tree: ast.Module, package: str | None) -> dict[str, Any]:
    """The names the imports inside a function bind, from the modules this process imported."""
    out: dict[str, Any] = {}
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            for alias in node.names:
                top = alias.name if alias.asname else alias.name.partition(".")[0]
                out[alias.asname or top] = module_named(top, 0, package)
        elif isinstance(node, ast.ImportFrom):
            module = module_named(node.module or "", node.level, package)
            for alias in node.names:
                found = module_attribute(module, alias.name) if isinstance(module, ModuleType) else UNKNOWN
                out[alias.asname or alias.name] = found
    return out


def _span(node: ast.AST, line_offset: int) -> tuple[Pos, Pos]:
    line, col = getattr(node, "lineno", 0), getattr(node, "col_offset", 0)
    end_line, end_col = getattr(node, "end_lineno", None) or line, getattr(node, "end_col_offset", None)
    return (line + line_offset, col), (end_line + line_offset, end_col if end_col is not None else 10**6)


def _start(ins: Instruction) -> Pos | None:
    p = ins.positions
    if p is None or p.lineno is None or p.col_offset is None:
        return None
    return p.lineno, p.col_offset


def _package(globals_: Mapping[str, Any]) -> str | None:
    package = globals_.get("__package__")
    return package if isinstance(package, str) else None
