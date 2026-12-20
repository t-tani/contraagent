"""What names a function the same way in every process, and whether that name gives it back.

`function_name` is a function's `module.qualname`, as a definition and `run.json` show it:
the name of the function a `functools.partial` calls, never `functools.partial` itself.
`found_by_name` says whether that name identifies the function: whether its module, as it is
loaded, gives it back by its qualname, as an import in another process looks it up. A digest
of a definition tells apart what the name does not (`pipeline/digests.py`).
"""

from __future__ import annotations

import functools
import inspect
import sys
from collections.abc import Callable
from typing import Any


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
