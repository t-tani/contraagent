"""What names a function, and what identifies a function or a value, the same way in every
process.

`function_name` is a function's `module.qualname`, as a definition and `run.json` show it:
the name of the function a `functools.partial` calls, never `functools.partial` itself.

A name does not tell apart two partials of one function, two closures of one factory, two
lambdas of one module or two objects of one class, so a digest takes `function_identity`: the
name alone for a function its module gives back by that name (`found_by_name`), else the
name with what the name does not determine: a partial's function and arguments; a function's
bytecode and constants, what its closure holds and its defaults; a bound method's object; a
callable object's attributes. A function without source is identified by its bytecode,
constants and parameters (`code_identity`).

Each is JSON data (`stable`), never a `repr` that holds a memory address, which differs in
every process: a digest of it made in the next process is the same.
"""

from __future__ import annotations

import dataclasses
import enum
import functools
import inspect
import json
import re
import sys
from collections.abc import Callable, Mapping
from pathlib import PurePath
from types import BuiltinFunctionType, CodeType, FunctionType, MethodType, ModuleType
from typing import Any

from pydantic import BaseModel

#: How deep `stable` follows the values a value holds; past it, a value is its type's name.
_DEPTH = 8
_ADDRESS = re.compile(r"0x[0-9a-fA-F]{4,}")


def function_name(fn: Callable[..., Any]) -> str:
    """`module.qualname` of `fn`: of the function a `functools.partial` calls and of the one a
    decorator wrapped (`__wrapped__`); a callable object's class's."""
    while isinstance(fn, functools.partial):
        fn = fn.func
    fn = inspect.unwrap(fn)
    named: Any = fn if hasattr(fn, "__qualname__") else type(fn)
    return f"{getattr(named, '__module__', None) or ''}.{named.__qualname__}".lstrip(".")


def found_by_name(obj: Any) -> bool:
    """Whether `obj`'s module, as it is loaded, gives `obj` back by its qualname, as an import
    in another process looks it up. Not for what a function defines (`<locals>`), a lambda, a
    model that `create_model` made, nor an object whose name its module binds again to
    another."""
    found: Any = sys.modules.get(getattr(obj, "__module__", None) or "")
    try:
        for part in obj.__qualname__.split("."):
            found = getattr(found, part)
    except Exception:
        return False
    return found is obj


def function_identity(fn: Callable[..., Any]) -> Any:
    """What identifies `fn` in a digest: its `function_name` alone for a function its module
    gives back by that name, else that name with what it does not determine."""
    found = stable(fn)
    return found["function"] if isinstance(found, dict) and found.keys() == {"function"} else found


def code_identity(fn: Callable[..., Any]) -> Any:
    """What identifies a function that has no source: its bytecode and constants, those of the
    functions it defines alike, and its parameters with their defaults. A callable without
    bytecode: its `function_identity`."""
    code = getattr(inspect.unwrap(fn), "__code__", None)
    if not isinstance(code, CodeType):
        return function_identity(fn)
    try:
        parameters = [_parameter(p) for p in inspect.signature(fn).parameters.values()]
    except (TypeError, ValueError):
        parameters = []
    return {"code": stable(code), "parameters": parameters}


def stable(value: Any) -> Any:
    """`value` as JSON data that is the same in every process: a container by its items (a
    set's in a fixed order), a class by its name, a function as `function_identity` says, a
    pydantic model or a dataclass by its fields, another object by its attributes, else by its
    `repr` when that holds no memory address, else by its type."""
    return _stable(value, ())


def _stable(value: Any, held: tuple[int, ...]) -> Any:
    if value is None or isinstance(value, (bool, int, float, str)):
        return value
    if id(value) in held:  # a value that holds itself, as a closure that calls itself does
        return {"again": held.index(id(value))}
    if isinstance(value, CodeType):  # code holds no cycle, and every level of it counts
        return _code(value)
    if len(held) >= _DEPTH:
        return {"object": function_name(type(value))}
    held = (*held, id(value))
    if isinstance(value, bytes):
        return {"bytes": value.hex()}
    if isinstance(value, list):
        return [_stable(v, held) for v in value]
    if isinstance(value, tuple):
        return {"tuple": [_stable(v, held) for v in value]}
    if isinstance(value, (set, frozenset)):  # a set's order follows hashes, which differ by process
        return {"set": sorted((_stable(v, held) for v in value), key=_order)}
    if isinstance(value, Mapping):
        return {"dict": [[_stable(k, held), _stable(v, held)] for k, v in value.items()]}
    if isinstance(value, type):
        return {"type": function_name(value)}
    if isinstance(value, ModuleType):
        return {"module": value.__name__}
    if isinstance(value, enum.Enum):
        return {"enum": f"{function_name(type(value))}.{value.name}"}
    if isinstance(value, PurePath):
        return {"path": value.as_posix()}
    if isinstance(value, BaseModel):
        return {"object": function_name(type(value)), "state": _stable(dict(value), held)}
    if dataclasses.is_dataclass(value):
        fields = {f.name: getattr(value, f.name, None) for f in dataclasses.fields(value)}
        return {"object": function_name(type(value)), "state": _stable(fields, held)}
    if isinstance(value, (functools.partial, MethodType, FunctionType, BuiltinFunctionType)):
        return _function(value, held)
    state = getattr(value, "__dict__", None)
    if isinstance(state, dict) and state:
        return {"object": function_name(type(value)), "state": _stable(state, held)}
    try:
        text = repr(value)
    except Exception:
        text = ""
    if not text or _ADDRESS.search(text):
        return {"object": function_name(type(value))}
    return {"object": function_name(type(value)), "repr": text}


def _function(fn: Any, held: tuple[int, ...]) -> Any:
    if isinstance(fn, functools.partial):
        keywords = {k: _stable(v, held) for k, v in sorted(fn.keywords.items())}
        return {"partial": _stable(fn.func, held), "args": [_stable(a, held) for a in fn.args], "keywords": keywords}
    found: dict[str, Any] = {"function": function_name(fn)}
    if found_by_name(fn):  # its name says which function it is
        return found
    inner = inspect.unwrap(fn)
    if inner is not fn:
        return _stable(inner, held)
    if isinstance(fn, MethodType):
        return {"method": _stable(fn.__func__, held), "self": _stable(fn.__self__, held)}
    if isinstance(fn, BuiltinFunctionType):
        owner = getattr(fn, "__self__", None)
        if owner is not None and not isinstance(owner, ModuleType):  # a method of an object: `items.append`
            found["self"] = _stable(owner, held)
        return found
    found["code"] = _code(fn.__code__)
    if fn.__closure__:
        found["closure"] = [_cell(cell, held) for cell in fn.__closure__]
    if fn.__defaults__:
        found["defaults"] = [_stable(d, held) for d in fn.__defaults__]
    if fn.__kwdefaults__:
        found["kwdefaults"] = {k: _stable(v, held) for k, v in sorted(fn.__kwdefaults__.items())}
    return found


def _cell(cell: Any, held: tuple[int, ...]) -> Any:
    try:
        contents = cell.cell_contents
    except ValueError:  # a variable the enclosing function has not bound yet
        return {"empty": True}
    return _stable(contents, held)


def _code(code: CodeType) -> Any:
    return {
        "bytecode": code.co_code.hex(),
        "consts": [_code(c) if isinstance(c, CodeType) else stable(c) for c in code.co_consts],
        "arguments": [code.co_argcount, code.co_posonlyargcount, code.co_kwonlyargcount],
        "flags": code.co_flags,
    }


def _parameter(p: inspect.Parameter) -> Any:
    found: dict[str, Any] = {"name": p.name, "kind": p.kind.name}
    if p.default is not p.empty:
        found["default"] = stable(p.default)
    if p.annotation is not p.empty:
        found["annotation"] = stable(p.annotation)
    return found


def _order(value: Any) -> str:
    return json.dumps(value, sort_keys=True, ensure_ascii=False)
