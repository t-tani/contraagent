"""The static check of flow code against the flow loop, which refuses a wait for a time and a
thread as flow code runs (`dispatch/flowloop.py`): its refusals are the truth here.

Each case is a flow of its own file, run, then checked. A global, an attribute of a class, a name
a class body binds, a method and a function of an imported module all share one name, `x`, and
the flow uses one or more of them. Every refusal must be among the reads `contraagent check`
reports (an error or a warning), and the code that ran must get no error that its run did not
meet as a refusal. Code that did not run gets no error either, but a function the flow names as
a value, which the check takes for one the flow may call."""

from __future__ import annotations

import itertools
import re
import sys
import textwrap
import traceback
from pathlib import Path

import pytest

from contraagent import Pipeline
from contraagent.testing import StubAgent

HELPERS = """\
import asyncio


async def x():
    await asyncio.sleep(1)


async def other():
    return 1
"""

FLOW = """\
import asyncio

import {helpers}
from contraagent import python_task


@python_task
def step(unit: str) -> str:
    return unit


async def x():
    await asyncio.sleep(1)


class Holder:
    x = False


class Worker:
    async def x(self):
        await asyncio.sleep(1)

    async def idle(self):
        await asyncio.sleep(1)


async def flow(h{holder}, w{worker}):
    await step("a")
{body}
"""

#: What the flow does last, which the flow loop may refuse; with the functions it runs, by
#: (file, qualified name), `flow` and `helpers` standing for the two files.
REFUSED = {
    "nothing": ("", ()),
    "global": ("await x()", (("flow", "x"),)),
    "module": ("await {helpers}.x()", (("helpers", "x"),)),
    "method": ("await w.x()", (("flow", "Worker.x"),)),
    "import in the flow": ("import {helpers} as m\nawait m.x()", (("helpers", "x"),)),
}

#: What the flow does before, which the flow loop never refuses; with the functions it runs, and
#: those it names as values without calling them.
HARMLESS = {
    "attribute": ("assert h.x is False", (), ()),
    "class body": ("class Options:\n    x = 1", (), ()),
    "another function of the module": ("await {helpers}.other()", (("helpers", "other"),), ()),
    "stored": ("kinds = [Worker, x, {helpers}]", (), (("flow", "x"),)),
}

#: A future that is done: what a refused `wait_for` leaves behind warns of nothing.
DONE = "done = asyncio.get_running_loop().create_future()\ndone.set_result(1)"

WAITS = {
    "wait_for with a timeout": f"{DONE}\nawait asyncio.wait_for(done, 5)",
    "wait_for with no timeout": f"{DONE}\nawait asyncio.wait_for(done, None)",
    "timeout": "async with asyncio.timeout(5):\n    await asyncio.sleep(0)",
    "no timeout": "async with asyncio.timeout(None):\n    await asyncio.sleep(0)",
    "sleep(0)": "await asyncio.sleep(0)",
    "to_thread": "await asyncio.to_thread(print)",
    "call_later": "asyncio.get_running_loop().call_later(1, print)",
    "run_in_executor": "await asyncio.get_running_loop().run_in_executor(None, print)",
}

_FINDING = re.compile(r"^flow: (?P<file>.+):(?P<line>\d+): (?P<function>\S+) ")


Function = tuple[str, str]


def _cases() -> list[tuple[str, str, tuple[Function, ...], tuple[Function, ...], bool]]:
    cases = []
    harmless = [(), *((name,) for name in HARMLESS), tuple(HARMLESS)]
    for (refused, (last, ran)), before, typed in itertools.product(REFUSED.items(), harmless, (True, False)):
        body = [HARMLESS[name][0] for name in before] + ([last] if last else [])
        runs = ran + tuple(f for name in before for f in HARMLESS[name][1])
        named = tuple(f for name in before for f in HARMLESS[name][2])
        label = f"{refused}, after {' and '.join(before) or 'nothing'}, {'typed' if typed else 'untyped'}"
        cases.append((label, "\n".join(body), runs, named, typed))
    cases += [(name, body, (), (), True) for name, body in WAITS.items()]
    return cases


CASES = _cases()


@pytest.mark.parametrize(("label", "body", "runs", "named", "typed"), CASES, ids=[c[0] for c in CASES])
def test_the_check_reports_every_refusal_of_the_flow_loop_and_no_error_where_none_came(
    tmp_path: Path, label: str, body: str, runs: tuple[Function, ...], named: tuple[Function, ...], typed: bool
):
    name = f"cases_{abs(hash((tmp_path, label)))}"
    helpers = f"{name}_helpers"
    (tmp_path / f"{helpers}.py").write_text(HELPERS, encoding="utf-8")
    text = FLOW.format(
        helpers=helpers,
        holder=": Holder" if typed else "",
        worker=": Worker" if typed else "",
        body=textwrap.indent(body.format(helpers=helpers), "    "),
    )
    (tmp_path / f"{name}.py").write_text(text, encoding="utf-8")
    sys.path.insert(0, str(tmp_path))
    try:
        module = __import__(name)
        files = {"flow": str(tmp_path / f"{name}.py"), "helpers": str(tmp_path / f"{helpers}.py")}
        pipeline = Pipeline({}, runs_dir=tmp_path / "runs", backends=StubAgent({}).backends(), cwd=tmp_path, progress=lambda line: None)
        report = pipeline.run(module.flow, module.Holder(), module.Worker())
        refused = set()
        for call in report.flow_errors:
            assert isinstance(call.error, TypeError) and "needs a" in str(call.error), call.error
            frames = [f for f in traceback.extract_tb(call.error.__traceback__) if f.filename in files.values()]
            refused.add((frames[-1].filename, frames[-1].lineno))
        checked = pipeline.check(module.flow, module.Holder(), module.Worker())
    finally:
        sys.path.remove(str(tmp_path))
        for module_name in (name, helpers):
            sys.modules.pop(module_name, None)

    def findings(lines: list[str]) -> set[tuple[str, int, str]]:
        found = (_FINDING.match(line) for line in lines if "which a resume may find otherwise" in line)
        return {(m["file"], int(m["line"]), m["function"]) for m in found if m is not None}

    errors, warnings = findings(checked.errors), findings(checked.warnings)
    reported = {(file, line) for file, line, _ in errors | warnings}
    assert refused <= reported, f"{label}: the flow loop refused {refused - reported}, which the check did not report"
    ran = {(files[f], function) for f, function in runs} | {(files["flow"], "flow")}
    false = {(file, line) for file, line, function in errors if (file, function) in ran} - refused
    assert not false, f"{label}: code that ran without a refusal is an error at {false}"
    values = {(files[f], function) for f, function in named}
    never = {(file, line, function) for file, line, function in errors if (file, function) not in ran | values}
    assert not never, f"{label}: code that never ran, and that the flow does not name, is an error at {never}"
