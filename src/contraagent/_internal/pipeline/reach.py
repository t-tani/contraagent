"""The task declarations a flow's code can reach, found without running it.

An async flow creates tasks as it runs, so the kinds of a run are known
only at its end. Its code says which it can create: `reachable(flow, ...)`
follows what the code of each function refers to, starting from the roots
(the flow and its arguments), and returns every `AgentTask` and `PythonTask`
it meets, in the order it meets them.

What a function's code refers to, as `code_names` reads it from its instructions: the globals
it loads, an attribute it reads on a module it names (`tasks.review`, `pkg.sub.task`: the
module's namespace is read, so no module `__getattr__` runs), a module it imports itself and
what it takes from one, the values its closure holds, and its default arguments; the same of
the code nested in it (inner functions, lambdas, comprehensions), but of code that runs as part
of a task (`code_names.task_code`). An attribute of any other value (`h.review`) refers to
nothing here, whatever globals or attributes of modules share its name. Each value found is
followed the same way when it is a function of flow code (`code.flow_code`) but of an installed
package (`followed`), a bound method, a
`functools.partial` or `partialmethod`, a wrapper of any code (the function its `__wrapped__`
names: `functools.wraps`, `functools.cache`, `contextlib.contextmanager`), a class of flow code
(the values its body defines: methods, static and class methods, a property's functions,
nested classes, class attributes; and its bases of flow code), an instance of such a class (its
class), a list, tuple, set or dict (its items), or an `Implementations` (each of its agent
tasks). A class of any other code is not followed, nor the code of an installed package: a
declaration it holds is reached as a value, but what its functions create is not. A Python task's own function is not
followed: it runs as a task and creates none.

`Reach` also keeps what the walk met other than through the body of a class: the functions of
flow code (`functions`), the classes of flow code (`classes`) and the classes of the instances
it met (`held`). Those are what `reads.py` starts from: a method is code that runs only when
something calls it, which `reads.py` finds from the code that calls it.

A task declared while the flow runs (inside the flow's body) is not reached;
`Pipeline` routes it when it is created. What is reached is what the flow can
create, not what it creates: a function's default argument and the
declaration its caller passes instead are both reached (`Graph.reached`,
`Graph.declare`), and so is a declaration in the body of a class whose methods
the flow never calls.
"""

from __future__ import annotations

import functools
import inspect
import sys
from collections import deque
from types import BuiltinFunctionType, FunctionType, MethodType, ModuleType
from typing import Any

from contraagent._internal.dispatch.code import flow_code, path_of
from contraagent._internal.pipeline import code_names
from contraagent._internal.pipeline.spec import AgentTask, Implementations, PythonTask, declaration_of


def reachable(*roots: Any) -> list[AgentTask | PythonTask]:
    """The task declarations reachable from `roots`, in the order found (each once)."""
    return walk(*roots)[0]


def walk(*roots: Any) -> tuple[list[AgentTask | PythonTask], list[FunctionType]]:
    """What `roots` reach: the task declarations, and the functions of flow code met other
    than through the body of a class (`Reach.functions`), each in the order found, each once."""
    reach = Reach()
    reach.add(*roots)
    return reach.found, reach.functions


class Reach:
    """What a set of roots reaches, added to as the caller finds more roots (`add`).

    `found`: the task declarations, through the body of a class too. `functions`: the
    functions of flow code met other than through the body of a class: a root, a value a root
    holds, and what their code refers to. `classes`: the classes of flow code met that way (a
    class the code names, the class of an instance met, their bases). `held`: the classes of
    flow code of the instances met that way. Each in the order found, each once."""

    def __init__(self) -> None:
        self.found: list[AgentTask | PythonTask] = []
        self.functions: list[FunctionType] = []
        self.classes: list[type] = []
        self.held: list[type] = []
        self._seen: dict[int, bool] = {}  # id -> met other than through the body of a class
        self._keep: list[Any] = []  # what `_seen` names stays alive, so an id is not reused

    def add(self, *roots: Any) -> list[FunctionType]:
        """Walk from `roots`; the functions this adds to `functions`, in the order found."""
        start = len(self.functions)
        work: deque[tuple[Any, bool]] = deque((root, False) for root in roots)
        while work:
            obj, member = work.popleft()
            was = self._seen.get(id(obj))
            if was is not None and (was or member):
                continue
            self._seen[id(obj)] = not member
            self._keep.append(obj)
            work.extend((ref, member) for ref in self._note(obj, member, first=was is None))
            if isinstance(obj, type) and flow_class(obj):  # its body's values are a class's members
                work.extend((value, True) for value in vars(obj).values())
        return self.functions[start:]

    def _note(self, obj: Any, member: bool, first: bool) -> list[Any]:
        """Note `obj` where it belongs, and return what the walk follows from it (but the
        values of a class's body)."""
        refs = _wrapped(obj) if callable(obj) and not isinstance(obj, (type, AgentTask, PythonTask)) else []
        if isinstance(obj, (AgentTask, PythonTask)):
            declared = declaration_of(obj)  # a task with call options is its declaration's
            if declared is not obj:
                return [declared]
            if first:
                self.found.append(obj)
            return []
        if isinstance(obj, Implementations):
            return [*refs, *obj.values()]
        if isinstance(obj, FunctionType):
            if not member and followed(obj.__code__.co_filename):
                self.functions.append(obj)
            return [*refs, *_function_refs(obj)]
        if isinstance(obj, MethodType):
            return [*refs, obj.__func__]
        if isinstance(obj, (functools.partial, functools.partialmethod)):
            return [*refs, obj.func, *obj.args, *obj.keywords.values()]
        if isinstance(obj, dict):
            return [*refs, *obj.values()]
        if isinstance(obj, (list, tuple, set, frozenset)):
            return [*refs, *obj]
        if isinstance(obj, type):
            if not flow_class(obj):
                return refs
            if not member:
                self.classes.append(obj)
            return [*refs, *obj.__bases__]
        if isinstance(obj, (staticmethod, classmethod)):
            return [*refs, obj.__func__]
        if isinstance(obj, property):
            return [*refs, *(f for f in (obj.fget, obj.fset, obj.fdel) if f is not None)]
        if not isinstance(obj, (ModuleType, BuiltinFunctionType, str, bytes, int, float)) and flow_class(type(obj)):
            if not member and type(obj) not in self.held:
                self.held.append(type(obj))
            return [*refs, type(obj)]
        return refs


def followed(filename: str) -> bool:
    """Whether the walk follows code of `filename`: flow code (`code.flow_code`) but an
    installed package's (under `site-packages`), which a flow uses as a library."""
    if not flow_code(filename):
        return False
    path = path_of(filename)
    return path is None or not ("site-packages" in path.parts or "dist-packages" in path.parts)


def _function_refs(fn: FunctionType) -> list[Any]:
    """What a function the walk follows (`followed`) refers to (`code_names.flow_refs`, its
    closure's values and its default arguments); nothing for any other function."""
    if not followed(fn.__code__.co_filename):
        return []
    refs: list[Any] = []
    seen: set[int] = set()
    for _, ref in code_names.flow_refs(fn):
        if ref.value is not code_names.UNKNOWN and id(ref.value) not in seen:
            seen.add(id(ref.value))
            refs.append(ref.value)
    refs += code_names.closure_of(fn).values()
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


def flow_class(cls: type) -> bool:
    """A class defined in code the walk follows (`followed`): its module's file is, or, for a
    module with no file (`__main__` of `python -c`), one of the functions its body defines is."""
    module = sys.modules.get(cls.__module__)
    file = getattr(module, "__file__", None)
    if isinstance(file, str):
        return followed(file)
    if cls.__module__ == "builtins":
        return False
    return any(isinstance(f, FunctionType) and followed(f.__code__.co_filename) for f in map(_unwrap, vars(cls).values()))


def _unwrap(value: Any) -> Any:
    if isinstance(value, (staticmethod, classmethod)):
        return value.__func__
    if isinstance(value, property):
        return value.fget
    return value
