"""`contraagent check` reports what flow code reads that the run does not give it (`pipeline/reads.py`):
each call of the clock, a file, the environment, randomness, a sleep or a thread, with its file and
line, in the flow and in the functions of flow code it reaches; a comment allows one, with a reason.
The flows are files of their own, imported, as a user's are."""

from __future__ import annotations

import contextlib
import importlib
import importlib.util
import io
import sys
import textwrap
from collections.abc import Iterator
from pathlib import Path
from types import ModuleType

import pytest

from contraagent import Pipeline
from contraagent._internal.cli import main
from contraagent._internal.pipeline.reach import walk
from contraagent._internal.pipeline.reads import WHAT, flow_reads
from contraagent.config import PipelineConfig
from contraagent.testing import StubAgent

HEAD = """\
import asyncio
import datetime as dt
import os
import random
import threading
import time
import uuid
from pathlib import Path
from time import monotonic as now

from pydantic import BaseModel

from contraagent import agent_task, python_task


class Out(BaseModel):
    text: str


note = agent_task("note", instructions="Note.", output=Out, table={"max_turns": 3, "timeout_s": 60})
"""


def _module(tmp_path: Path, body: str, name: str = "flows") -> ModuleType:
    """`HEAD` and `body` as a module of its own file, imported."""
    path = tmp_path / f"{name}.py"
    path.write_text(HEAD + textwrap.dedent(body), encoding="utf-8")
    spec = importlib.util.spec_from_file_location(f"{name}_{abs(hash(tmp_path))}", path)
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


def _line(module: ModuleType, text: str) -> int:
    """The line of the module's file that holds `text`."""
    lines = Path(module.__file__ or "").read_text(encoding="utf-8").splitlines()
    return next(n for n, line in enumerate(lines, 1) if text in line)


def _check(module: ModuleType, flow: str = "flow", **kwargs):
    pipeline = Pipeline(PipelineConfig({}), backends=StubAgent().backends(), cwd=Path(module.__file__ or "").parent)
    return pipeline.check(getattr(module, flow), **kwargs)


def _reads(report, warnings: bool = False) -> list[str]:
    """Each read the report's errors (or `warnings`) name: `<line>: <function> <what> (<name>)`,
    or for a read matched by name `<line>: <function> calls <name>`."""
    out = []
    for said in report.warnings if warnings else report.errors:
        if "which a resume may find otherwise" in said:
            where, _, text = said.removeprefix("flow: ").partition(": ")
            out.append(f"{where.rpartition(':')[2]}: {text.partition(', which')[0].partition(' on a value')[0]}")
    return out


def test_each_read_of_an_async_flow_is_an_error_with_its_file_line_and_what_to_do_instead(tmp_path: Path):
    module = _module(
        tmp_path,
        """
        async def flow(units: list[str]):
            started = time.monotonic()
            stamp = dt.datetime.now()
            then = now()
            key = os.environ.get("KEY")
            home = os.getenv("HOME")
            pick = random.choice(units)
            token = uuid.uuid4()
            text = Path("seed").read_text()
            with open("seed") as f:
                f.read()
            await asyncio.sleep(0)
            await asyncio.sleep(0.5)
            thread = threading.Thread(target=print)
            for unit in units:
                await note(unit)
        """,
    )
    report = _check(module, units=["a"])
    lines = {text: _line(module, text) for text in ("time.monotonic", "dt.datetime", "= now()", "os.environ", "os.getenv")}
    lines |= {text: _line(module, text) for text in ("random.choice", "uuid.uuid4", "read_text", "open(", "sleep(0.5)", "threading.Thread")}
    assert _reads(report) == [
        f"{lines['time.monotonic']}: flow reads the clock (time.monotonic)",
        f"{lines['dt.datetime']}: flow reads the clock (datetime.datetime.now)",
        f"{lines['= now()']}: flow reads the clock (time.monotonic)",
        f"{lines['os.environ']}: flow reads the environment (os.environ)",
        f"{lines['os.getenv']}: flow reads the environment (os.getenv)",
        f"{lines['random.choice']}: flow draws a random value (random.choice)",
        f"{lines['uuid.uuid4']}: flow draws a random value (uuid.uuid4)",
        f"{lines['open(']}: flow reads a file (open)",
        f"{lines['sleep(0.5)']}: flow waits for a time (asyncio.sleep)",
        f"{lines['threading.Thread']}: flow starts a thread (threading.Thread)",
    ]
    (error,) = [e for e in report.errors if "(os.getenv)" in e]
    assert error.startswith(f"flow: {module.__file__}:{lines['os.getenv']}: flow reads the environment (os.getenv), which a resume")
    assert f": {WHAT['environment']}; when the path does not depend on it, allow it with " in error
    assert error.endswith("'# contraagent: allow environment: <reason>' on its line (contraagent docs tasks, What flow code keeps to)")
    assert not report.ok and "tasks" in report.topics
    # `Path("seed")` is a value the code computes: its read is matched by name, a warning.
    assert _reads(report, warnings=True) == [f"{lines['read_text']}: flow calls .read_text()"]


def test_a_plain_flow_and_the_functions_flow_code_reaches_are_checked_and_a_task_s_own_code_is_not(tmp_path: Path):
    """A plain flow too; a helper it calls, a method of its class and code of another module of
    flow code; not a Python task's function, nor a task's `outside_state`, nor an inner Python
    task or a lambda given as `outside_state=`."""
    helpers = _module(
        tmp_path,
        """
        def listed(folder):
            return [p.name for p in Path(folder).iterdir()]
        """,
        name="helpers",
    )
    sys.modules["helpers"] = helpers
    module = _module(
        tmp_path,
        """
        import helpers

        def digest(unit, params):
            return Path("state.json").read_text()

        tracked = agent_task("tracked", instructions="T.", output=Out, outside_state=digest, table={"max_turns": 3, "timeout_s": 60})

        @python_task
        def count(unit: str) -> int:
            return len(Path(unit).read_text())

        class Picker:
            def pick(self, units):
                return [u for u in units if os.path.exists(u)]

        def flow(units: list[str]):
            for unit in Picker().pick(units) + (helpers.listed("data") if "all" in units else []):
                note(unit)
            count("a")
            tracked("a")

            @python_task
            def inner(unit: str) -> str:
                return Path(unit).read_text()

            inner("b")
            agent_task("later", instructions="L.", output=Out, outside_state=lambda u, p: os.stat(u))
        """,
    )
    try:
        report = _check(module, units=["a"])
    finally:
        del sys.modules["helpers"]
    assert _reads(report) == [f"{_line(module, 'os.path.exists')}: Picker.pick reads a file (os.path.exists)"], report.errors
    assert _reads(report, warnings=True) == [f"{_line(helpers, 'iterdir')}: listed calls .iterdir()"], report.warnings
    assert any(f"{helpers.__file__}:" in w for w in report.warnings)


def test_a_comment_allows_a_read_with_a_reason_and_one_that_does_not_read_as_one_allows_nothing(tmp_path: Path):
    module = _module(
        tmp_path,
        """
        async def flow(units: list[str]):
            started = time.monotonic()  # contraagent: allow clock: the time goes only into a log line
            # contraagent: allow file, environment: the seed file does not change while the run lasts
            seed = Path(os.environ["SEED_FILE"]).read_text()
            late = time.time()  # contraagent: allow clok: a name it does not know
            later = time.time()  # contraagent: allow clock
            other = time.time()  # contraagent: allow file: names another read
            await note("a")
        """,
    )
    report = _check(module, units=["a"])
    late, later, other = (_line(module, text) for text in ("late = ", "later = ", "other = "))
    assert _reads(report) == [
        f"{late}: flow reads the clock (time.time)",
        f"{later}: flow reads the clock (time.time)",
        f"{other}: flow reads the clock (time.time)",
    ]
    # `flow: <file>:<line>: ...`, read from the right: a file on Windows starts with its drive, `C:`
    by_line = {int(e.removeprefix("flow: ").partition(": ")[0].rpartition(":")[2]): e for e in report.errors if "which a resume" in e}
    assert "the comment there does not allow it: it names clok, which is none of clock, file, environment" in by_line[late]
    assert "the comment there does not allow it: it gives no reason after the names of what it allows" in by_line[later]
    assert "the comment there" not in by_line[other]  # a comment that allows another read is no mistake


def test_code_of_an_installed_package_is_not_checked(tmp_path: Path):
    folder = tmp_path / "site-packages"
    folder.mkdir()
    installed = _module(folder, "def reads():\n    return time.time()\n", name="installed")
    module = _module(tmp_path, "async def flow():\n    installed.reads()\n    await note('a')\n")
    module.installed = installed
    assert _reads(_check(module)) == []
    assert [r.name for r in flow_reads([installed.reads])] == []


def test_check_prints_each_read_and_fails(tmp_path: Path):
    module = _module(tmp_path, "def flow():\n    note(str(time.time()))\n")
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        code = main(["check", f"{module.__file__}:flow", "--stub"])
    assert code == 1
    line = _line(module, "time.time()")
    assert f"  error: flow: {module.__file__}:{line}: flow reads the clock (time.time), which a resume may find" in out.getvalue()
    assert "  read: (contraagent docs tasks, What flow code keeps to)" in out.getvalue()


@pytest.mark.parametrize(
    ("body", "reads"),
    [
        ("import time as t\nreturn t.perf_counter()", ["time.perf_counter"]),
        ("from os import path\nreturn path.isdir('x')", ["os.path.isdir"]),
        ("from datetime import date\nreturn date.today()", ["datetime.date.today"]),
        ("return random.Random(7).random()", []),
        ("return [p.stat() for p in units]", [".stat()"]),
        ("return [p.stat() for p in map(Path, units)]", [".stat()"]),
        ("return sorted(units, key=lambda u: random.random())", ["random.random"]),
        ("return units", []),
    ],
)
def test_names_resolve_as_the_code_sees_them(tmp_path: Path, body: str, reads: list[str]):
    """A module the function imports itself, a name of the module's own imports, a seeded
    `random.Random` (no read), a method of a path on a value of any type, a lambda's code."""
    module = _module(tmp_path, "def helper(units):\n" + textwrap.indent(body, "    ") + "\n")
    assert [r.name for r in flow_reads([module.helper])] == reads


THREE = """
from contraagent import InputFile

SEED = Path("seed")


class Draft(BaseModel):
    file: InputFile
    title: str


def resolved(path: Path, maybe: Path | None):
    return SEED.read_text(), path.exists(), maybe.read_bytes(), os.path.isfile("x")


def by_name(value, items):
    return value.read_text(), [i.is_file() for i in items]


def own(report: InputFile, draft: Draft):
    return report.read_text(), draft.file.read_bytes(), draft.title.strip()
"""


def test_a_read_resolved_to_its_call_is_an_error(tmp_path: Path):
    """A global `Path`, a parameter annotated `Path` or `Path | None`, a function of `os.path`:
    each is resolved to the method or the function it calls, which the table names."""
    module = _module(tmp_path, THREE)
    reads = flow_reads([module.resolved])
    assert [(r.name, r.by_name) for r in reads] == [
        ("pathlib.Path.read_text", False),
        ("pathlib.Path.exists", False),
        ("pathlib.Path.read_bytes", False),
        ("os.path.isfile", False),
    ]


def test_a_read_matched_by_a_method_s_name_on_a_value_of_unknown_type_is_a_warning_that_says_so(tmp_path: Path):
    module = _module(tmp_path, THREE + "\n\nasync def flow(value, items):\n    by_name(value, items)\n    await note('a')\n")
    reads = flow_reads([module.by_name])
    assert [(r.name, r.by_name) for r in reads] == [(".read_text()", True), (".is_file()", True)]
    report = _check(module, value="v", items=[])
    assert not [e for e in report.errors if "which a resume" in e], report.errors
    warning = next(w for w in report.warnings if "calls .read_text()" in w)
    assert warning.startswith(f"flow: {module.__file__}:{_line(module, 'value.read_text()')}: by_name calls .read_text() on a value")
    assert "whose type the check cannot tell, matched by its name as a method of pathlib.Path that reads a file" in warning
    assert "when it is no path, give it as a parameter annotated with its type, or allow it with '# contraagent: allow file: " in warning


def test_a_read_through_contraagent_s_own_type_is_none_where_the_type_is_known(tmp_path: Path):
    """An `InputFile` is pinned by its hash: a parameter annotated `InputFile`, and a field of a
    model that the model annotates `InputFile`, are read through `InputFile`'s methods, which
    read nothing the run does not give the flow; so is any method of a known type the table
    does not name (`str.strip`)."""
    module = _module(tmp_path, THREE)
    assert flow_reads([module.own]) == []


#: A package of flow code that names its reads in each way flow code does (`NAMING`).
PACKAGE = {
    "__init__.py": """\
from time import monotonic as mono

from .clocks import stamp
""",
    "clocks.py": """\
import time

now = time.time


def stamp():
    return time.time()
""",
    "stars.py": """\
from time import sleep
from time import time as wall

__all__ = ["sleep", "wall"]
""",
    "lazy.py": """\
def __getattr__(name):
    import time

    return time.time
""",
    "models.py": """\
from __future__ import annotations

import os
import pathlib
import typing
from dataclasses import dataclass

from pydantic import BaseModel

from contraagent import InputFile

if typing.TYPE_CHECKING:
    from pathlib import Path


@dataclass
class Spec:
    root: Path
    doc: InputFile


class Typed(BaseModel):
    model_config = {"arbitrary_types_allowed": True}
    doc: InputFile
    maybe: typing.Optional[pathlib.Path] = None
    tagged: typing.Annotated[pathlib.Path, "a path"] = pathlib.Path(".")


class Store:
    cache: Path

    def __init__(self, root: pathlib.Path) -> None:
        self.cache = root
        self.extra = pathlib.Path(root)

    def load(self) -> str:
        return self.cache.read_text()


class Notes(InputFile):
    def body(self) -> str:
        return self.read_text()


class Ledger:
    def total(self) -> int:
        return len(self.entries())

    def entries(self) -> list[str]:
        return os.listdir(".")
""",
    "flows.py": """\
from __future__ import annotations

import contextlib
import functools
import os.path as osp
import pathlib
import time
from typing import TYPE_CHECKING, Optional

from contraagent import InputFile

from . import clocks, lazy
from . import mono as package_mono
from .models import Ledger, Notes, Spec, Store, Typed
from .stars import *  # noqa: F403

if TYPE_CHECKING:
    from pathlib import Path


def relative_module():
    return clocks.stamp(), package_mono()


def relative_in_function():
    from . import clocks as c
    from .clocks import now as n

    first = c.now()
    return first, n()


def reexport_in_function():
    from . import mono, stamp

    return mono(), stamp()


def os_path_alias():
    import os.path as p

    return osp.exists("x"), p.isdir("x")


tick = time.monotonic
stamp_name = time.time
stamp_name = str


def module_alias():
    return tick(), stamp_name(1)


def local_alias():
    t = time
    return t.time()


def star():
    return wall(), sleep(1)  # noqa: F405


@functools.cache
def cached():
    return time.time()


@contextlib.contextmanager
def opened():
    yield open("x")


def logged(fn):
    @functools.wraps(fn)
    def wrapper(*args):
        return fn(*args)

    return wrapper


@logged
def wrapped():
    import os

    return os.getenv("X")


def sleeper(seconds):
    time.sleep(seconds)


delayed = functools.partial(sleeper, 1)
nap = functools.partial(time.sleep, 1)


def decorated():
    with opened():
        return cached(), wrapped(), delayed(), nap()


class Tools:
    ROOT = pathlib.Path(".")

    @staticmethod
    def listed():
        import os

        return os.listdir(".")

    @classmethod
    def rooted(cls):
        return cls.ROOT.exists()


def static_and_class():
    return Tools.listed(), Tools.rooted()


class Worker:
    path: pathlib.Path

    def open(self):
        return self

    def run(self):
        self.open()
        return self.path.read_text()


def through_self():
    return Worker().run()


def fields(spec: Spec, typed: Typed):
    return spec.root.exists(), spec.doc.read_text(), typed.doc.read_bytes(), typed.maybe.is_file(), typed.tagged.stat()


def nested():
    def inner(p: pathlib.Path):
        return p.read_bytes()

    return inner, lambda: time.time()


def comprehension(path: pathlib.Path, names: list[str]):
    return [path.exists() for _ in names], [path.read_text() for path in names], path.is_dir()


def shadow(clock_object, opener):
    time = clock_object
    open = opener
    return time.time(), open("x")


def class_body():
    class Local:
        time = None
        stamp = time.time()

    return Local


def checking_types(path: Path, doc: InputFile):
    return path.read_text(), doc.read_text()


def optional(a: Optional[pathlib.Path], b: pathlib.Path | None, c: pathlib.Path | InputFile):
    return a.exists(), b.exists(), c.read_text()


def subclass(notes: Notes):
    return notes.read_text(), notes.body()


def module_getattr():
    return lazy.now()


STORE = Store(pathlib.Path("."))


def instance_attribute():
    return STORE.cache.exists(), STORE.extra.is_dir()


def annotated_only(ledger: Ledger):
    return ledger.total()


def cell_parameter(path: pathlib.Path):
    def inner():
        return path.exists()

    return path.read_text(), inner
""",
}

#: Each function of `PACKAGE`'s `flows.py`, with the reads that the check finds from it:
#: (function, name, matched by name). A read resolved to its call is an error; one matched by
#: a method's name is a warning; a read through contraagent's own type is none.
NAMING = {
    "relative_module": [("relative_module", "time.monotonic", False), ("stamp", "time.time", False)],
    "relative_in_function": [("relative_in_function", "time.time", False), ("relative_in_function", "time.time", False)],
    "reexport_in_function": [("reexport_in_function", "time.monotonic", False), ("stamp", "time.time", False)],
    "os_path_alias": [("os_path_alias", "os.path.exists", False), ("os_path_alias", "os.path.isdir", False)],
    "module_alias": [("module_alias", "time.monotonic", False)],
    "local_alias": [("local_alias", "time.time", False)],
    "star": [("star", "time.sleep", False), ("star", "time.time", False)],
    "decorated": [
        ("cached", "time.time", False),
        ("decorated", "time.sleep", False),
        ("opened", "open", False),
        ("sleeper", "time.sleep", False),
        ("wrapped", "os.getenv", False),
    ],
    "static_and_class": [("Tools.listed", "os.listdir", False), ("Tools.rooted", "pathlib.Path.exists", False)],
    "through_self": [("Worker.run", "pathlib.Path.read_text", False)],
    "fields": [("fields", "pathlib.Path.exists", False), ("fields", "pathlib.Path.is_file", False), ("fields", "pathlib.Path.stat", False)],
    "nested": [("nested.<locals>.<lambda>", "time.time", False), ("nested.<locals>.inner", "pathlib.Path.read_bytes", False)],
    "comprehension": [
        ("comprehension", ".read_text()", True),
        ("comprehension", "pathlib.Path.exists", False),
        ("comprehension", "pathlib.Path.is_dir", False),
    ],
    "shadow": [],
    "class_body": [],
    "checking_types": [("checking_types", "pathlib.Path.read_text", False)],
    "optional": [("optional", ".read_text()", True), ("optional", "pathlib.Path.exists", False)],
    "subclass": [],
    "module_getattr": [],
    "instance_attribute": [
        ("instance_attribute", "pathlib.Path.exists", False),
        ("instance_attribute", "pathlib.Path.is_dir", False),
    ],
    "annotated_only": [("Ledger.entries", "os.listdir", False)],
    "cell_parameter": [
        ("cell_parameter", "pathlib.Path.read_text", False),
        ("cell_parameter.<locals>.inner", "pathlib.Path.exists", False),
    ],
}


@pytest.fixture(scope="module")
def naming(tmp_path_factory: pytest.TempPathFactory) -> Iterator[ModuleType]:
    """`PACKAGE` as a package of its own on the import path, its `flows` imported."""
    root = tmp_path_factory.mktemp("naming")
    name = f"naming_{abs(hash(root))}"
    (root / name).mkdir()
    for file, text in PACKAGE.items():
        (root / name / file).write_text(text, encoding="utf-8")
    sys.path.insert(0, str(root))
    try:
        yield importlib.import_module(f"{name}.flows")
    finally:
        sys.path.remove(str(root))
        for module in [m for m in sys.modules if m == name or m.startswith(f"{name}.")]:
            del sys.modules[module]


@pytest.mark.parametrize("case", list(NAMING))
def test_each_way_flow_code_names_a_read_resolves_as_the_code_sees_it(naming: ModuleType, case: str):
    """Relative imports and a package's re-exports, `import a.b as c`, aliases, star imports,
    decorators and partials, static and class methods, `self` and `cls`, fields, nested code,
    comprehensions, shadowing names, `TYPE_CHECKING` imports and string annotations, unions with
    None, subclasses of contraagent's types, a module `__getattr__`, and an instance of a class of
    another module: each read is found once, by the object it calls when the check can resolve
    it, and nothing that is no read is reported."""
    _, functions = walk(getattr(naming, case))
    reads = [(r.function, r.name, r.by_name) for r in flow_reads(functions)]
    assert sorted(reads) == NAMING[case]


MEMBERS = """
class Store:
    def first(self):
        return Path("a").read_text()

    def second(self):
        return os.listdir(".")

    def third(self):
        return time.time()

    def used(self):
        return os.path.exists("x")


KINDS = {"store": Store}


async def typed(store: Store):
    store.used()
    await note("a")


async def untyped(value):
    value.used()
    await note("a")


async def stored():
    await note(str(len(KINDS)))
"""


def test_a_method_is_checked_only_where_code_calls_it(tmp_path: Path):
    """Of a class with many methods, only the one the flow calls is checked: an error on a value
    of a known class, and a warning that names the call on a value whose class the check cannot
    tell, as it may be another class's method of that name. A class the code only stores is no
    call of its methods."""
    module = _module(tmp_path, MEMBERS)
    reads = [(r.function, r.name, r.through) for r in flow_reads([module.typed, module.Store()])]
    assert reads == [("Store.used", "os.path.exists", "")]
    (read,) = flow_reads([module.untyped, module.Store()])
    assert (read.function, read.name, read.by_name) == ("Store.used", "os.path.exists", False)
    where = f"{module.__file__}:{_line(module, 'value.used()')}"
    assert read.through == f"Store.used, called as .used at {where} on a value whose class the check cannot tell"
    assert flow_reads([module.stored]) == []
    assert _reads(_check(module, "typed", store=module.Store())) == [
        f"{_line(module, 'os.path.exists')}: Store.used reads a file (os.path.exists)"
    ]
    report = _check(module, "untyped", value=module.Store())
    assert _reads(report) == [] and _reads(_check(module, "stored")) == []
    (warning,) = [w for w in report.warnings if "which a resume" in w]
    assert f"Store.used reads a file (os.path.exists), in code reached only through {read.through}, which a resume" in warning
    assert "; when that call never reaches it, give the value there a type the check can tell" in warning


def test_a_class_s_methods_run_where_code_makes_a_value_of_it_calls_a_base_or_uses_its_syntax(tmp_path: Path):
    """A call of a class runs its `__init__`, and `super().__init__()` the base's; a method called
    on a value of a base runs a subclass's override among the classes the flow reaches; a special
    method runs by syntax (`with`), so a read there is a warning that says so."""
    module = _module(
        tmp_path,
        """
        class Base:
            def __init__(self):
                self.root = Path(".")

            def run(self):
                return 1


        class Sub(Base):
            def __init__(self):
                super().__init__()
                self.seed = os.getenv("SEED")

            def run(self):
                return time.time()


        class Resource:
            def __enter__(self):
                return open("x")

            def __exit__(self, *exc):
                return None

            def unused(self):
                return os.listdir(".")


        def made():
            return Sub().run()


        def overridden(base: Base, kinds=(Sub,)):
            return base.run()


        def entered():
            with Resource():
                pass
        """,
    )
    assert sorted((r.function, r.name, r.through) for r in flow_reads([module.made])) == [
        ("Sub.__init__", "os.getenv", ""),
        ("Sub.run", "time.time", ""),
    ]
    assert [(r.function, r.name, r.through) for r in flow_reads([module.overridden])] == [("Sub.run", "time.time", "")]
    (read,) = flow_reads([module.entered])
    assert (read.function, read.name) == ("Resource.__enter__", "open")
    assert read.through == "Resource.__enter__, which Python calls by syntax on a value of Resource"


@pytest.mark.parametrize(
    ("body", "reads"),
    [
        ("await asyncio.wait_for(aw, 5)", ["asyncio.wait_for"]),
        ("await asyncio.wait_for(aw, None)", []),
        ("await asyncio.wait_for(aw, timeout=None)", []),
        ("async with asyncio.timeout(5):\n    await aw", ["asyncio.timeout"]),
        ("async with asyncio.timeout(None):\n    await aw", []),
        ("await asyncio.wait([aw])", []),
        ("await asyncio.wait([aw], timeout=1)", ["asyncio.wait"]),
        ("loop = asyncio.get_running_loop()\nloop.call_later(1, print)", ["loop.call_later"]),
        ("await asyncio.get_running_loop().run_in_executor(None, print)", ["loop.run_in_executor"]),
        ("await asyncio.sleep(0)", []),
        ("Path('x').write_text('y')", []),
    ],
)
def test_a_wait_for_a_time_or_a_thread_of_the_event_loop_is_found_and_a_write_is_no_read(tmp_path: Path, body: str, reads: list[str]):
    """What needs the clock or a thread on the flow loop, which refuses it as it runs: a timeout
    (but `None`, and no timeout given), a timer or an executor of the running loop. A write gives
    the flow nothing to decide by, so it is no read."""
    module = _module(tmp_path, "async def helper(aw):\n" + textwrap.indent(body, "    ") + "\n")
    assert [r.name for r in flow_reads([module.helper])] == reads
