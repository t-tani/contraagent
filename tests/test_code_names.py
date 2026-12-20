"""What code names is read from its instructions, in one module (`pipeline/code_names.py`).

A code object's `co_names` holds globals, attributes, imported names and a class body's names
alike, so a name read from it is taken for the wrong one: an attribute `h.review` for the task
`review`. Each case here is one way such a name was taken for another, in what a flow reaches
(`reach.py`), in what flow code reads (`reads.py`) and in the loops of flow code (`loops.py`).
The last test holds every other module of `_internal` to reading names through the one module."""

from __future__ import annotations

import ast
import importlib.util
import sys
import textwrap
from pathlib import Path
from types import ModuleType

import pytest

from contraagent import Pipeline
from contraagent._internal.pipeline.reach import reachable, walk
from contraagent._internal.pipeline.reads import flow_reads
from contraagent.testing import StubAgent

TASKS = """\
from pydantic import BaseModel

from contraagent import agent_task


class Out(BaseModel):
    text: str


draft = agent_task("draft", instructions="Draft.", output=Out, table={"max_turns": 3, "timeout_s": 60})
review = agent_task("review", instructions="Review.", output=Out, table={"max_turns": 3, "timeout_s": 60})
"""

HELPERS = """\
from pathlib import Path


def landed(unit: str) -> bool:
    return Path(unit).exists()


def label(unit: str) -> str:
    return unit.upper()
"""


def _module(folder: Path, name: str, text: str) -> ModuleType:
    """`text` as the module `name` of its own file in `folder`, imported under that name."""
    folder.mkdir(parents=True, exist_ok=True)
    path = folder / f"{name}.py"
    path.write_text(textwrap.dedent(text), encoding="utf-8")
    spec = importlib.util.spec_from_file_location(name, path)
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


@pytest.fixture
def modules(tmp_path: Path):
    """Modules of flow code under names of their own, removed after the test."""
    made: list[str] = []

    def make(name: str, text: str, folder: str = "") -> ModuleType:
        made.append(name)
        return _module(tmp_path / folder, name, text)

    yield make
    for name in made:
        sys.modules.pop(name, None)


def _kinds(*roots) -> list[str]:
    return sorted(t.kind for t in reachable(*roots))


def test_an_attribute_is_no_global_nor_an_attribute_of_another_module(modules):
    """`h.review` is an attribute of the argument: neither the global `review` nor `tasks.review`,
    though the code reads `tasks.draft` of that module."""
    modules("cn_tasks", TASKS)
    flows = modules(
        "cn_flows",
        """
        import cn_tasks as tasks
        from cn_tasks import review


        class Handle:
            review = False


        async def by_attribute(h: Handle):
            if h.review:
                pass
            await tasks.draft("u")


        def check(text: str) -> bool:
            return bool(text)


        async def by_global(h: Handle):
            check("x")
            await tasks.draft("u")
        """,
    )
    assert _kinds(flows.by_attribute, flows.Handle()) == ["draft"]
    assert _kinds(flows.by_global, flows.Handle()) == ["draft"]
    assert flows.review is not None  # the module's global of that name stays unreached


def test_a_global_function_of_an_attribute_s_name_is_not_followed(modules):
    """`h.landed` is no call of the helper module's `landed`, nor of a global `landed`."""
    modules("cn_helpers", HELPERS)
    flows = modules(
        "cn_flows_landed",
        """
        from pathlib import Path

        import cn_helpers as helpers


        class Handle:
            landed: bool = False


        def landed(unit: str) -> bool:
            return Path(unit).is_file()


        async def flow(h: Handle):
            if not h.landed:
                return helpers.label("u")


        async def untyped(h):
            return h.landed
        """,
    )
    assert [f.__name__ for f in walk(flows.flow)[1]] == ["flow", "label"]
    assert flow_reads([flows.flow]) == []
    assert flow_reads([flows.untyped, flows.Handle()]) == []


def test_names_a_class_body_binds_and_imports_bind_are_resolved_as_the_code_binds_them(modules):
    """A class body's own name is no global; an import inside the flow is followed through its
    module, by the name it binds."""
    modules("cn_tasks_b", TASKS)
    flows = modules(
        "cn_flows_bound",
        """
        from cn_tasks_b import draft, review


        async def class_body():
            class Options:
                review = False

            await draft("u")
            return Options


        async def module_in_body():
            import cn_tasks_b as t

            await t.review("u")


        async def name_in_body():
            from cn_tasks_b import review as checked

            await checked("u")
        """,
    )
    assert _kinds(flows.class_body) == ["draft"]
    assert _kinds(flows.module_in_body) == ["review"]
    assert _kinds(flows.name_in_body) == ["review"]


def test_code_that_runs_as_a_task_is_not_flow_code(modules):
    """A function given as `outside_state=` or to `python_task(...)`, an inner function given as
    `outside_state=`, an inner function a local import of `python_task` decorates, and a helper
    that only an inner Python task calls run as part of a task: none is checked as flow code."""
    flows = modules(
        "cn_flows_tasks",
        """
        from pathlib import Path

        from pydantic import BaseModel

        from contraagent import agent_task, python_task

        BACKLOG = Path("backlog.json")


        class Out(BaseModel):
            text: str


        def digest(unit: str, params: dict) -> str:
            return BACKLOG.read_text() if BACKLOG.exists() else ""


        def count(unit: str) -> int:
            return len(BACKLOG.read_text())


        def load_backlog() -> str:
            return BACKLOG.read_text()


        async def given_outside_state(topic: str):
            summarize = agent_task("summarize", instructions="S.", output=Out, outside_state=digest, table={"max_turns": 3})
            await summarize(topic)


        async def given_to_python_task(topic: str):
            counted = python_task(count)
            await counted(topic)


        async def inner_outside_state(topic: str):
            def inner(unit: str, params: dict) -> str:
                return BACKLOG.read_text()

            summarize = agent_task("summarize", instructions="S.", output=Out, outside_state=inner, table={"max_turns": 3})
            await summarize(topic)


        async def inner_python_task(topic: str):
            from contraagent import python_task as pt

            @pt
            def load(unit: str) -> str:
                return BACKLOG.read_text()

            await load(topic)


        async def helper_of_a_task(topic: str):
            @python_task
            def counted(unit: str) -> int:
                return len(load_backlog())

            await counted(topic)
        """,
    )
    for flow in ("given_outside_state", "given_to_python_task", "inner_outside_state", "inner_python_task", "helper_of_a_task"):
        assert flow_reads([getattr(flows, flow)]) == [], flow
    assert [f.__name__ for f in walk(flows.helper_of_a_task)[1]] == ["helper_of_a_task"]


ONE_LINE = (
    's = agent_task("s", instructions="S.", output=Out, outside_state=lambda u, p: ""); '
    + "order = sorted(units, key=lambda u: os.path.getmtime(u))"
)


def test_a_lambda_on_the_line_of_a_task_s_lambda_is_flow_code(modules):
    """Code that runs as a task is told apart by line and column: a lambda of the flow's own on
    the line of an `outside_state=` lambda is checked."""
    flows = modules(
        "cn_flows_lambda",
        """
        import os

        from pydantic import BaseModel

        from contraagent import agent_task


        class Out(BaseModel):
            text: str


        async def flow(units: list[str]):
            {line}
            for u in order:
                await s(u)
        """.replace("{line}", ONE_LINE),
    )
    assert [(r.function, r.name) for r in flow_reads([flows.flow])] == [("flow.<locals>.<lambda>", "os.path.getmtime")]


def test_functions_of_equal_code_are_each_checked(modules):
    """Two functions of one code object differ in their closures, and two files may hold equal
    code: each is checked, in any order."""
    flows = modules(
        "cn_flows_factory",
        """
        import time


        def step_of(source):
            async def step(unit: str):
                return source()

            return step


        calm = step_of(lambda: True)
        clocked = step_of(time.monotonic)
        """,
    )
    assert flows.calm.__code__ is flows.clocked.__code__
    assert [r.name for r in flow_reads([flows.calm, flows.clocked])] == ["time.monotonic"]
    modules("cn_clock", "def clock():\n    return 0\n")
    text = "async def tick():\n    return clock()\n"
    own = modules("cn_tick_own", "from cn_clock import clock\n\n\n" + text, folder="a")
    wall = modules("cn_tick_wall", "from time import time as clock\n\n\n" + text, folder="b")
    assert own.tick.__code__ == wall.tick.__code__
    assert [(Path(r.file).parent.name, r.name) for r in flow_reads([own.tick, wall.tick])] == [("b", "time.time")]


def test_a_loop_of_equal_code_in_another_file_is_bounded_too(modules, tmp_path: Path):
    """The loops of a code object are its own, not those of equal code: two pipelines made from
    one template each stop at the run's `max_passes`."""
    modules("cn_step", "from contraagent import python_task\n\n\n@python_task\ndef step(unit: str) -> int:\n    return 1\n")
    text = """\
    from cn_step import step


    async def poll():
        n = 0
        while n < 8:
            await step.options(key=f"s{n}")("u")
            n += 1
    """
    first = modules("cn_poll_a", text, folder="a")
    second = modules("cn_poll_b", text, folder="b")
    assert first.poll.__code__ == second.poll.__code__

    def run(flow, name):
        pipeline = Pipeline({"run": {"max_passes": 4}}, runs_dir=tmp_path / name, backends=StubAgent({}).backends(), cwd=tmp_path)
        report = pipeline.run(flow)
        return [type(c.error).__name__ for c in report.flow_errors], len(report.results)

    assert run(second.poll, "b") == (["TooManyPasses"], 4)
    assert run(first.poll, "a") == (["TooManyPasses"], 4)


#: The one module that reads names from code; and the modules that still do while another change
#: takes them out, each with what it reads. A module named here that no longer reads them fails.
READER = "pipeline/code_names.py"
KNOWN = {"pipeline/spec.py": {"co_names"}}
BANNED = {"co_names", "co_freevars", "__globals__", "getclosurevars"}


def _reads_names(path: Path) -> set[str]:
    """What `path` reads of code's names: the banned attributes (by attribute or by a string
    given to `getattr`), and `dis` (an import of it)."""
    found: set[str] = set()
    for node in ast.walk(ast.parse(path.read_text(encoding="utf-8"))):
        if isinstance(node, ast.Attribute) and node.attr in BANNED:
            found.add(node.attr)
        elif isinstance(node, ast.Constant) and node.value in BANNED:
            found.add(str(node.value))
        elif isinstance(node, ast.Import) and any(a.name == "dis" or a.name.startswith("dis.") for a in node.names):
            found.add("dis")
        elif isinstance(node, ast.ImportFrom) and (node.module == "dis" or any(a.name in BANNED for a in node.names)):
            found.add("dis" if node.module == "dis" else "getclosurevars")
    return found


def test_only_one_module_reads_names_from_code():
    """`co_names` mixes globals, attributes, imported names and a class body's names; the
    instructions tell them apart. Only `pipeline/code_names.py` reads them, so that every reader
    of code resolves names the same way."""
    root = Path(__file__).resolve().parent.parent / "src" / "contraagent" / "_internal"
    readers = {path.relative_to(root).as_posix(): found for path in sorted(root.rglob("*.py")) if (found := _reads_names(path))}
    assert READER in readers
    others = {name: found for name, found in readers.items() if name != READER and not found <= KNOWN.get(name, set())}
    assert others == {}, f"read the names of code through {READER} (code_names.refs, code_names.instructions)"
    stale = {name for name in KNOWN if name not in readers}
    assert stale == set(), "these modules no longer read names from code: remove them from KNOWN"
