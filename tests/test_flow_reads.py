"""`contraagent check` reports what flow code reads that the run does not give it (`pipeline/reads.py`):
each call of the clock, a file, the environment, randomness, a sleep or a thread, with its file and
line, in the flow and in the functions of flow code it reaches; a comment allows one, with a reason.
The flows are files of their own, imported, as a user's are."""

from __future__ import annotations

import contextlib
import importlib.util
import io
import sys
import textwrap
from pathlib import Path
from types import ModuleType

import pytest

from contraagent import Pipeline, PipelineConfig
from contraagent._internal.cli import main
from contraagent._internal.pipeline.reads import WHAT, flow_reads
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


note = agent_task("note", instructions="Note.", output=Out, max_turns=3, timeout_s=60)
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


def _reads(report) -> list[str]:
    """Each read the report's errors name: `<line>: <function> <what> (<name>)`."""
    out = []
    for error in report.errors:
        if "which a resume may find otherwise" in error:
            where, _, said = error.removeprefix("flow: ").partition(": ")
            out.append(f"{where.rpartition(':')[2]}: {said.partition(', which')[0]}")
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
        f"{lines['read_text']}: flow reads a file (.read_text())",
        f"{lines['open(']}: flow reads a file (open)",
        f"{lines['sleep(0.5)']}: flow sleeps (asyncio.sleep)",
        f"{lines['threading.Thread']}: flow starts a thread (threading.Thread)",
    ]
    (error,) = [e for e in report.errors if "(os.getenv)" in e]
    assert error.startswith(f"flow: {module.__file__}:{lines['os.getenv']}: flow reads the environment (os.getenv), which a resume")
    assert f": {WHAT['environment']}; when the path does not depend on it, allow it with " in error
    assert error.endswith("'# contraagent: allow environment: <reason>' on its line (contraagent docs tasks, What flow code keeps to)")
    assert not report.ok and "tasks" in report.topics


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

        tracked = agent_task("tracked", instructions="T.", output=Out, max_turns=3, timeout_s=60, outside_state=digest)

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
            agent_task("later", instructions="L.", output=Out, max_turns=3, timeout_s=60, outside_state=lambda u, p: os.stat(u))
        """,
    )
    try:
        report = _check(module, units=["a"])
    finally:
        del sys.modules["helpers"]
    assert sorted(_reads(report)) == sorted(
        [
            f"{_line(module, 'os.path.exists')}: Picker.pick reads a file (os.path.exists)",
            f"{_line(helpers, 'iterdir')}: listed reads a file (.iterdir())",
        ]
    ), report.errors
    assert any(f"{helpers.__file__}:" in e for e in report.errors)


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
    by_line = {int(e.split(":")[2]): e for e in report.errors if "which a resume" in e}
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
        ("return sorted(units, key=lambda u: random.random())", ["random.random"]),
        ("return units", []),
    ],
)
def test_names_resolve_as_the_code_sees_them(tmp_path: Path, body: str, reads: list[str]):
    """A module the function imports itself, a name of the module's own imports, a seeded
    `random.Random` (no read), a method of a path on a value of any type, a lambda's code."""
    module = _module(tmp_path, "def helper(units):\n" + textwrap.indent(body, "    ") + "\n")
    assert [r.name for r in flow_reads([module.helper])] == reads
