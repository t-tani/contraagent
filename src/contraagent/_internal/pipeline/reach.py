"""The task declarations a flow's code can reach, found without running it.

An async flow creates tasks as it runs, so the kinds of a run are known
only at its end. Its code says which it can create: `reachable(flow, ...)`
follows what the code of each function refers to, starting from the roots
(the flow and its arguments), and returns every `AgentTask` and `PythonTask`
it meets, in the order it meets them.

What a function's code refers to: the global names its code (and the code
nested in it: inner functions, lambdas, comprehensions) uses, an attribute
of a module it uses by one of those names (`tasks.review`, read from the
module's namespace, so no module `__getattr__` runs), the values its
closure holds, and its default arguments. Each value found is followed the
same way when it is a function of flow code (`code.flow_code`), a bound
method, a `functools.partial` or `partialmethod`, a wrapper of any code (the
function its `__wrapped__` names: `functools.wraps`, `functools.cache`,
`contextlib.contextmanager`), a class of flow code (the values its body
defines: methods, static and class methods, a property's functions, nested
classes, class attributes; and its bases of flow code), an instance of such a
class (its class), a list, tuple, set or dict (its items), or an
`Implementations` (each of its agent tasks). A class of any other code is not
followed. A Python task's own function is not followed: it runs as a task and
creates none.

`walk(flow, ...)` also returns the functions of flow code whose code it followed, in the
order it met them: those whose reads `reads.py` looks for.

A task declared while the flow runs (inside the flow's body) is not reached;
`Pipeline` routes it when it is created. What is reached is what the flow can
create, not what it creates: a function's default argument and the
declaration its caller passes instead are both reached (`Graph.reached`,
`Graph.declare`).
"""

from __future__ import annotations

import functools
import inspect
import sys
from collections import deque
from types import BuiltinFunctionType, CodeType, FunctionType, MethodType, ModuleType
from typing import Any

from contraagent._internal.dispatch.code import flow_code
from contraagent._internal.pipeline.spec import AgentTask, Implementations, PythonTask, declaration_of


def reachable(*roots: Any) -> list[AgentTask | PythonTask]:
    """The task declarations reachable from `roots`, in the order found (each once)."""
    return walk(*roots)[0]


def walk(*roots: Any) -> tuple[list[AgentTask | PythonTask], list[FunctionType]]:
    """What `roots` reach: the task declarations, and the functions of flow code whose code
    the walk followed (`code.flow_code`), each in the order found, each once."""
    found: list[AgentTask | PythonTask] = []
    functions: list[FunctionType] = []
    seen: set[int] = set()
    keep: list[Any] = []  # what `seen` names stays alive, so an id is not reused
    work: deque[Any] = deque(roots)
    while work:
        obj = work.popleft()
        if id(obj) in seen:
            continue
        seen.add(id(obj))
        keep.append(obj)
        if callable(obj) and not isinstance(obj, (type, AgentTask, PythonTask)):
            work.extend(_wrapped(obj))
        if isinstance(obj, (AgentTask, PythonTask)):
            declared = declaration_of(obj)  # a task with call options is its declaration's
            if declared is obj:
                found.append(obj)
            else:
                work.append(declared)
        elif isinstance(obj, Implementations):
            work.extend(obj.values())
        elif isinstance(obj, FunctionType):
            functions += [obj] if flow_code(obj.__code__.co_filename) else []
            work.extend(_function_refs(obj))
        elif isinstance(obj, MethodType):
            work.append(obj.__func__)
        elif isinstance(obj, (functools.partial, functools.partialmethod)):
            work.extend((obj.func, *obj.args, *obj.keywords.values()))
        elif isinstance(obj, dict):
            work.extend(obj.values())
        elif isinstance(obj, (list, tuple, set, frozenset)):
            work.extend(obj)
        elif isinstance(obj, type):
            if _flow_class(obj):
                work.extend(_class_refs(obj))
        elif isinstance(obj, (staticmethod, classmethod)):
            work.append(obj.__func__)
        elif isinstance(obj, property):
            work.extend(f for f in (obj.fget, obj.fset, obj.fdel) if f is not None)
        elif not isinstance(obj, (ModuleType, BuiltinFunctionType, str, bytes, int, float)) and _flow_class(type(obj)):
            work.append(type(obj))
    return found, functions


def _function_refs(fn: FunctionType) -> list[Any]:
    """What a function of flow code refers to; nothing for any other function."""
    if not flow_code(fn.__code__.co_filename):
        return []
    refs: list[Any] = []
    refs += _code_refs(fn.__code__, fn.__globals__)
    refs += [cell.cell_contents for cell in fn.__closure__ or () if _filled(cell)]
    refs += list(fn.__defaults__ or ())
    refs += list((fn.__kwdefaults__ or {}).values())
    return refs


def _wrapped(obj: Any) -> list[Any]:
    """The function a wrapper wraps (`__wrapped__`, which `functools.wraps` and the decorators of
    the standard library set: `functools.cache`, `contextlib.contextmanager`), read without
    running the wrapper's code; whoever's code the wrapper is."""
    try:
        wrapped = inspect.getattr_static(obj, "__wrapped__", None)
    except Exception:  # an object whose attributes do not read
        return []
    return [wrapped] if wrapped is not None else []


def _code_refs(code: CodeType, globals_: dict[str, Any]) -> list[Any]:
    """The globals `code` and the code nested in it name, and those names' attributes of
    the modules among them (`pkg.sub.task`: `pkg`, then `sub`, then `task`). An attribute is
    read from the module's namespace (`vars`), never through `getattr`: a module's
    `__getattr__` (a name imported when first used, a deprecation warning) does not run
    while the reach is found, and a name it alone gives is not followed."""
    names: dict[str, None] = {}
    stack = [code]
    while stack:
        c = stack.pop()
        names.update(dict.fromkeys(c.co_names))
        stack += [k for k in c.co_consts if isinstance(k, CodeType)]
    refs = [globals_[n] for n in names if n in globals_]
    modules = [m for m in refs if isinstance(m, ModuleType)]
    seen = {id(m) for m in modules}
    while modules:
        module = modules.pop()
        for n in names:
            value = vars(module).get(n)
            if value is None or id(value) in seen:
                continue
            refs.append(value)
            if isinstance(value, ModuleType):
                seen.add(id(value))
                modules.append(value)
    return refs


def _filled(cell: Any) -> bool:
    try:
        cell.cell_contents  # noqa: B018 (an empty cell raises)
    except ValueError:
        return False
    return True


def _class_refs(cls: type) -> list[Any]:
    """What a class of flow code defines (its body's values) and its bases."""
    return [*vars(cls).values(), *cls.__bases__]


def _flow_class(cls: type) -> bool:
    """A class defined in flow code: its module's file is, or, for a module with no
    file (`__main__` of `python -c`), one of the functions its body defines is."""
    module = sys.modules.get(cls.__module__)
    file = getattr(module, "__file__", None)
    if isinstance(file, str):
        return flow_code(file)
    if cls.__module__ == "builtins":
        return False
    return any(isinstance(f, FunctionType) and flow_code(f.__code__.co_filename) for f in map(_unwrap, vars(cls).values()))


def _unwrap(value: Any) -> Any:
    if isinstance(value, (staticmethod, classmethod)):
        return value.__func__
    if isinstance(value, property):
        return value.fget
    return value
