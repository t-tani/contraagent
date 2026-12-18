"""`Pipeline.check` and `contraagent check`: what is found wrong before anything launches."""

import asyncio
import functools
import json
import re
import sys
import types
from pathlib import Path

import pytest
from pydantic import BaseModel, Field, field_validator

from contraagent import CommandValidator, ConfigError, Pipeline, agent_task, python_task
from contraagent._internal.cli import main
from contraagent._internal.dispatch.task import kind_name
from contraagent._internal.pipeline.reach import reachable
from contraagent.config import PipelineConfig
from contraagent.docs.examples.review import flow as example
from contraagent.engine import RoutingPlan
from contraagent.monitor.api import PreflightRecord
from contraagent.plugins import new_plugin
from contraagent.testing import StubAgent


class Doc(BaseModel):
    path: str
    words: int


class Named(BaseModel):
    n: int = Field(ge=1)
    name: str

    @field_validator("name")
    @classmethod
    def lowercase(cls, v: str) -> str:
        if v != v.lower():
            raise ValueError("must be lowercase")
        return v


class Summary(BaseModel):
    points: list[str]


@pytest.fixture
def plugin_dir(tmp_path):
    new_plugin(tmp_path / "plugins" / "summarize")
    return tmp_path / "plugins" / "summarize"


@pytest.fixture
def flow_module():
    """`flow_module(name)`: the command line imports the module `name`; it leaves
    `sys.modules` after the test, failed or passed."""
    names: list[str] = []
    yield names.append
    for name in names:
        sys.modules.pop(name, None)


def pipeline(config: dict | None = None) -> Pipeline:
    return Pipeline(PipelineConfig(config or {}), backends=StubAgent().backends())


def test_a_sound_flow_passes_and_counts_its_tasks(tmp_path, plugin_dir):
    summarize = agent_task("summarize", plugin=plugin_dir, params=Doc, output=Summary, table={"max_turns": 5, "timeout_s": 60})

    @python_task
    def total(summaries: list[Summary]) -> int:
        return sum(len(s.points) for s in summaries)

    async def flow(units):
        await total(summaries=await asyncio.gather(*[summarize(u, Doc(path=f"{u}.md", words=3)) for u in units]))

    report = pipeline().check(flow, ["a", "b"])
    assert report.ok, report
    assert report.kinds == {"summarize": 2}  # `total` waits for their outputs, which a check does not give
    assert report.later_kinds == ["total"]
    assert not (tmp_path / "runs").exists()


def test_what_a_run_would_find_one_launch_at_a_time_is_reported_at_once(plugin_dir):
    def local_model():
        class Local(BaseModel):
            x: int

        return Local

    summarize = agent_task(
        "summarize",
        plugin=plugin_dir,
        params=Doc,
        output=local_model(),
        validators=[CommandValidator(["no-such-linter-xyz"])],
        table={"max_turns": 5, "timeout_s": 60},
    )
    review = agent_task("review", plugin=plugin_dir, output=str)  # no budget

    def flow():
        s = summarize("a", Doc(path="a.md", words=3))
        review.options(after=["python:nowhere", s])("a")

    report = pipeline({"tasks": {"sumarize": {"max_turns": 3}}}).check(flow)
    assert not report.ok
    text = "\n".join(report.errors)
    assert "review-a: after='python:nowhere' names no task of this run" in text
    assert "where the in-session hook cannot import it" in text
    assert "no-such-linter-xyz is not on PATH" in text
    assert report.defaults == [
        "kind review runs on the default max_turns = 50, timeout_s = 600: "
        'set it in [tasks.review], or agent_task(\'review\', table={"max_turns": ..., "timeout_s": ...})'
    ]
    assert any("[tasks.sumarize] is not a kind of this run" in w for w in report.warnings)  # a typo, said out loud
    # A budget of `[defaults]` is no built-in default: the kind names the other one only.
    report = pipeline({"defaults": {"max_turns": 20}}).check(flow)
    assert [d.split(":")[0] for d in report.defaults] == ["kind review runs on the default timeout_s = 600"]


def test_parameters_are_validated_at_the_call(plugin_dir):
    summarize = agent_task("summarize", plugin=plugin_dir, params=Named, output=Summary, table={"max_turns": 5, "timeout_s": 60})

    def flow():
        summarize("c", Named(n=1, name="c"))
        summarize("a", Named.model_construct(n=0, name="ABC"))  # constraints and validators: the whole model

    (error,) = pipeline().check(flow).errors
    assert f"{__file__}:" in error
    assert (
        "params do not validate under Named: n: Input should be greater than or equal to 1; name: Value error, must be lowercase" in error
    )


def test_a_flow_that_raises_is_reported_at_the_callers_line(plugin_dir):
    summarize = agent_task("summarize", plugin=plugin_dir, params=Doc, output=Summary, table={"max_turns": 5, "timeout_s": 60})

    def flow():
        summarize("a", Doc.model_construct(path="a.md"))  # words missing

    report = pipeline().check(flow)
    assert len(report.errors) == 1
    assert f"{__file__}:" in report.errors[0] and "words: Field required" in report.errors[0]


def test_a_broken_plugin_is_linted(plugin_dir):
    (plugin_dir / "hooks.toml").write_text("", encoding="utf-8", newline="\n")
    summarize = agent_task("summarize", plugin=plugin_dir, output=Summary, table={"max_turns": 5, "timeout_s": 60})
    report = pipeline().check(lambda: summarize("a"))
    assert any(e.startswith(f"plugin {plugin_dir.resolve()}: hooks.toml: no stop hook") for e in report.errors)


def test_a_run_does_not_refuse_a_plugin_whose_rendered_files_an_earlier_release_wrote(tmp_path, plugin_dir):
    """A check reports a rendered file that is out of date; a run launches the task all the
    same, with the plugin's files as they are."""
    rendered = plugin_dir / "omp" / "index.ts"
    earlier = rendered.read_text(encoding="utf-8") + "// as an earlier release rendered it\n"
    rendered.write_text(earlier, encoding="utf-8", newline="\n")
    summarize = agent_task("summarize", plugin=plugin_dir, output=Summary, table={"max_turns": 5, "timeout_s": 60})

    async def flow():
        return (await summarize("a")).points

    report = pipeline().check(flow)
    assert any(e.startswith(f"plugin {plugin_dir.resolve()}: omp/index.ts: out of date") for e in report.errors), report.errors
    agent = StubAgent({"summarize": {"points": ["p"]}})
    ran = Pipeline(PipelineConfig({}), runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path, progress=lambda line: None)
    result = ran.run(flow)
    assert result.ok and result.value == ["p"]
    [launch] = agent.launches
    assert plugin_dir.resolve() in [Path(p).resolve() for p in launch.launch.plugin_dirs]
    assert rendered.read_text(encoding="utf-8") == earlier  # the run rendered nothing again


def test_the_command_line_imports_a_flow_file_as_the_hook_would(tmp_path, plugin_dir, capsys, monkeypatch, flow_module):
    flow_module("tasks")
    (tmp_path / "tasks.py").write_text(
        "from pydantic import BaseModel\n"
        "from contraagent import agent_task\n"
        "class Summary(BaseModel):\n    points: list[str]\n"
        "summarize = agent_task('summarize', plugin='plugins/summarize', output=Summary, table={'max_turns': 5, 'timeout_s': 60})\n"
        "def flow(units):\n    for u in units:\n        summarize(u)\n",
        encoding="utf-8",
        newline="\n",
    )
    monkeypatch.chdir(tmp_path)
    monkeypatch.setattr(sys, "path", list(sys.path))
    assert main(["check", "tasks.py:flow", "--stub", "--kwargs", json.dumps({"units": ["a", "b"]})]) == 0
    assert capsys.readouterr().out.startswith("✓ 2 tasks, 1 kind: summarize 2")
    sys.modules.pop("tasks", None)

    (tmp_path / "tasks.py").write_text(
        "from contraagent import agent_task\nsummarize = agent_task('summarize', plugin='plugins/summarize', role='nobody', output=str)\n",
        encoding="utf-8",
        newline="\n",
    )
    assert main(["check", "tasks.py:flow"]) == 1
    assert "no role 'nobody'" in capsys.readouterr().out


def test_a_flow_module_that_prints_when_imported_passes_the_output_import_check(tmp_path, plugin_dir, capsys, monkeypatch, flow_module):
    flow_module("loud_tasks")
    (tmp_path / "loud_tasks.py").write_text(
        "print('loading the tasks')\n"
        "from pydantic import BaseModel\n"
        "from contraagent import agent_task\n"
        "class Summary(BaseModel):\n    points: list[str]\n"
        "summarize = agent_task('summarize', plugin='plugins/summarize', output=Summary, table={'max_turns': 5, 'timeout_s': 60})\n"
        "def flow():\n    summarize('a')\n",
        encoding="utf-8",
        newline="\n",
    )
    monkeypatch.chdir(tmp_path)
    monkeypatch.setattr(sys, "path", list(sys.path))
    assert main(["check", "loud_tasks.py:flow", "--stub"]) == 0
    out = capsys.readouterr().out
    assert "✓ 1 task, 1 kind: summarize 1" in out and "not checked" not in out


def test_every_routing_problem_is_reported_in_one_check(plugin_dir):
    summarize = agent_task("summarize", plugin=plugin_dir, output=Summary, table={"max_turns": 5, "timeout_s": 60})
    review = agent_task("review", plugin=plugin_dir, output=Summary)  # no budget
    config = {
        "defaults": {"max_turnz": 3, "effort": "ultra"},
        "tasks": {
            "summarize": {"max_turn": 3},
            "review": {"fallbacks": [{"agent": "clade", "model": "m"}]},
        },
    }

    def flow():
        review.options(after=[summarize("a")])("a")

    errors = Pipeline(PipelineConfig(config)).check(flow).errors
    assert [e.split("; expected")[0].split("; claude takes")[0].split("; known:")[0] for e in errors] == [
        "routing: <config>: [defaults] has unknown keys 'max_turnz' (did you mean max_turns?)",
        "routing: <config>: [tasks.summarize] has unknown keys 'max_turn' (did you mean max_turns?)",
        "routing: effort 'ultra' for kinds review, summarize on agent claude is not accepted",
        "routing: <config> [[tasks.review.fallbacks]]: block 1 (hop 2) names unknown agent 'clade' (did you mean claude?)",
    ]


def test_a_pipeline_table_passes_check_unread_and_table_returns_it(plugin_dir, tmp_path):
    summarize = agent_task("summarize", plugin=plugin_dir, output=Summary, table={"max_turns": 5, "timeout_s": 60})
    f = tmp_path / "pipeline.toml"
    f.write_text('[pipeline.report]\ntitle = "Weekly"\nany_key = [1, 2]\n\n[pipeline.index]\nport = 8080\n', encoding="utf-8", newline="\n")
    config = PipelineConfig.load(f)

    def flow():
        summarize("a")

    assert Pipeline(config).check(flow).errors == []
    assert config.table("report") == {"title": "Weekly", "any_key": [1, 2]}
    assert config.table("index") == {"port": 8080}
    assert config.table("absent") == {}


def test_another_top_level_table_is_refused_with_where_a_pipeline_table_goes():
    errors: list[str] = []
    PipelineConfig({"report": {"title": "x"}, "defualts": {}}).unknown_tables(errors)
    assert errors == [
        "<config>: the file has unknown keys 'defualts' (did you mean defaults?), 'report'; "
        "expected credentials, defaults, pipeline, run, tasks, workers; a pipeline's own table goes under [pipeline.<name>]"
    ]


def test_a_pipeline_value_that_is_not_a_table_is_refused():
    errors: list[str] = []
    PipelineConfig({"pipeline": {"report": "x", "index": {}}}).unknown_tables(errors)
    assert errors == ["<config>: pipeline.report = 'x' is not a table; write [pipeline.report]"]
    errors = []
    PipelineConfig({"pipeline": 3}).unknown_tables(errors)
    assert errors == ["<config>: pipeline = 3 is not a table; write [pipeline.<name>]"]
    with pytest.raises(ConfigError, match=r"pipeline.report = 'x' is not a table"):
        PipelineConfig({"pipeline": {"report": "x"}}).table("report")


def test_a_call_file_validator_on_a_python_task_is_reported():
    @python_task(validators=[CommandValidator(["true", "{call}"])])
    def total() -> int:
        return 1

    assert any("uses {call}; a Python task has no call file" in e for e in pipeline().check(lambda: total()).errors)


def test_an_unknown_primary_agent_is_refused_with_the_closest_name(plugin_dir):
    summarize = agent_task("summarize", plugin=plugin_dir, output=Summary, table={"max_turns": 5, "timeout_s": 60})
    errors = pipeline({"tasks": {"summarize": {"agent": "opm"}}}).check(lambda: summarize("a")).errors
    known = "claude, omp, omp-rpc, opencode, pi, codex, agy, stub"
    assert errors == [f"routing: kind summarize names unknown agent 'opm' (did you mean omp?); known: {known}"]


def test_the_report_shows_each_kinds_route_and_a_flow_error_at_the_flows_line(plugin_dir, tmp_path):
    summarize = agent_task("summarize", plugin=plugin_dir, output=Summary, table={"max_turns": 5, "timeout_s": 60})
    report = pipeline({"tasks": {"summarize": {"model": "m1", "fallbacks": [{"agent": "omp", "model": "m2"}]}}}).check(
        lambda: summarize("a")
    )
    # The home is the tests' own, with no login: claude and omp take `ambient` for a key.
    billing = "billing: claude/m1 metered (as claude tells), omp/m2 metered (as omp tells)"
    assert report.routes == {"summarize": f"claude/m1 effort=medium max_turns=5 timeout_s=60; on a 429: omp/m2; {billing}"}

    def flow():
        (tmp_path / "missing.txt").read_text(encoding="utf-8")  # raises inside pathlib

    errors = pipeline().check(flow).errors
    assert f"{__file__}:" in errors[0] and "FileNotFoundError" in errors[0]


@pytest.mark.parametrize(
    ("refused", "words"),
    [(lambda: asyncio.sleep(5), "needs a clock"), (lambda: asyncio.to_thread(len, "x"), "needs a thread")],
    ids=["sleep", "to_thread"],
)
def test_a_flow_call_that_awaits_a_clock_or_a_thread_is_reported_at_its_line(plugin_dir, refused, words):
    summarize = agent_task("summarize", plugin=plugin_dir, output=Summary, table={"max_turns": 5, "timeout_s": 60})

    async def per_unit(u):
        await refused()
        return await summarize(u)

    async def flow():
        return await asyncio.gather(per_unit("a"), summarize("b"))

    line = per_unit.__code__.co_firstlineno + 1
    report = pipeline().check(flow)
    [error, read] = report.errors
    assert error.startswith("flow call 0.1 ") and f"{__file__}:{line}: TypeError: " in error and words in error
    assert report.kinds == {"summarize": 1}  # the other item of the gather went on to its task
    # The call is found in the code too, also where no run of the check reaches it (`pipeline/reads.py`).
    assert read.startswith(f"flow: {__file__}:{refused.__code__.co_firstlineno}: ") and "(asyncio." in read


def test_run_takes_what_check_takes_and_exits_by_the_outcome(tmp_path, capsys, monkeypatch, flow_module):
    flow_module("steps")
    (tmp_path / "steps.py").write_text(
        "from contraagent import python_task\n"
        "@python_task\ndef double(n: int) -> int:\n    return 2 * n\n"
        "@python_task\ndef fail() -> int:\n    raise ValueError('no')\n"
        "def flow(n):\n    return double(n=n)\n"
        "def failing():\n    fail()\n",
        encoding="utf-8",
        newline="\n",
    )
    monkeypatch.chdir(tmp_path)
    monkeypatch.setattr(sys, "path", list(sys.path))
    args = ["steps.py:flow", "--kwargs", '{"n": 2}']
    assert main(["check", *args]) == 0
    assert main(["run", *args]) == 0
    assert re.search(r"✓ 1/1 tasks done in \d+\.\ds; run in runs/flow", capsys.readouterr().out)
    assert main(["run", *args]) == 1  # the run id holds a run
    assert "continue it with --resume, or start a new one with another --run-id" in capsys.readouterr().out
    assert main(["run", *args, "--resume"]) == 0
    assert main(["run", "steps.py:failing"]) == 1
    assert "python:fail: error" in capsys.readouterr().out


def test_a_model_the_coding_agent_does_not_list_is_reported(plugin_dir):
    summarize = agent_task("summarize", plugin=plugin_dir, output=Summary, table={"max_turns": 5, "timeout_s": 60})
    review = agent_task("review", plugin=plugin_dir, output=Summary, table={"max_turns": 5, "timeout_s": 60})
    lint = agent_task("lint", plugin=plugin_dir, output=Summary, table={"max_turns": 5, "timeout_s": 60})
    tasks = {
        "summarize": {"agent": "omp", "model": "anthropic/claude-haiku-5"},
        "review": {"agent": "omp", "model": "claude-haiku-5-5:low"},
        "lint": {"agent": "omp", "model": "haiku-ish"},
    }
    p = pipeline({"tasks": tasks})
    p.backends["omp"].catalogue = lambda: {"anthropic/claude-haiku-5-5", "openai/gpt-5"}  # type: ignore[method-assign]
    report = p.check(lambda: [summarize("a"), review("a"), lint("a")])
    assert report.errors == [
        "routing: summarize: model 'anthropic/claude-haiku-5' is not in the omp model list (did you mean anthropic/claude-haiku-5-5?)"
    ]
    assert report.warnings == ["routing: lint: model 'haiku-ish' is not in the omp model list; omp may still resolve it"]


# --- async flows: the first step, and the kinds the code reaches -------------------


def test_an_async_flow_is_checked_to_its_first_wait_with_its_reachable_kinds():
    report = pipeline().check(example.docs, units=["a", "b"])
    assert report.ok, report
    assert report.kinds == {"summarize": 2}  # the first step of each unit's flow call
    assert sorted(report.later_kinds) == ["report", "review", "revise"]  # created as it runs
    assert sorted(report.routes) == ["review", "revise", "summarize"]
    assert str(report).startswith("✓ 2 tasks, 1 kind: summarize 2; later kinds: ")


async def summarize_via_module(unit):
    """Reaches the example's tasks as attributes of its module."""
    summary = await example.summarize(unit, example.SummarizeParams(path="x"))
    return await example.review(unit, example.ReviewParams(summary=summary))


def test_reachable_follows_globals_module_attributes_closures_and_containers():
    later = agent_task("later", instructions="l", output=Summary, table={"max_turns": 5, "timeout_s": 60})
    table = {"later": later}

    def helper(u):  # a closure holding a dict that holds a declaration
        return table["later"](u)

    async def flow():
        await summarize_via_module("a")
        await helper("a")

    kinds = [spec.kind for spec in reachable(flow)]
    assert sorted(kinds) == ["later", "review", "summarize"]
    assert "revise" not in kinds  # declared in the module, never referred to
    assert [spec.kind for spec in reachable(functools.partial(helper, "a"))] == ["later"]


asked: list[str] = []
lazy = types.ModuleType("lazy_tasks")
lazy.__getattr__ = asked.append  # a module `__getattr__` (PEP 562): a name given when first used


async def flow_of_a_lazy_module():
    await lazy.review("a")


def test_reachable_does_not_run_a_modules_getattr():
    assert reachable(flow_of_a_lazy_module) == []
    assert "review" not in asked  # (pytest itself asks for `__test__`)


def test_a_reachable_kinds_routing_is_checked_before_any_task_of_it_exists():
    late = agent_task("late", instructions="l", params=example.ReviewParams, output=Summary, table={"worker": "far"})

    async def flow():
        summary = await example.summarize("a", example.SummarizeParams(path="x"))
        await late("a", example.ReviewParams(summary=summary))

    report = pipeline().check(flow)
    assert report.kinds == {"summarize": 1} and report.later_kinds == ["late"]
    assert any("kind late runs on worker 'far', which no" in e for e in report.errors), report.errors


async def review_twice(unit, revise=example.revise):
    """Revises with `revise`: the example's, unless the caller gives another."""
    summary = await example.summarize(unit, example.SummarizeParams(path="x"))
    verdict = await example.review(unit, example.ReviewParams(summary=summary))
    return await revise(unit, example.ReviseParams(summary=summary, verdict=verdict))


def test_two_reachable_declarations_of_one_kind_that_differ_are_a_warning():
    terse = agent_task(
        "revise", instructions="be terse", params=example.ReviseParams, output=example.Summary, table={"max_turns": 5, "timeout_s": 60}
    )

    async def flow():
        return await review_twice("a", revise=terse)

    report = pipeline().check(flow)
    assert report.ok, report
    assert sorted(report.later_kinds) == ["review", "revise"]
    assert report.warnings == [
        "flow: kind 'revise' has agent_task declarations with different instructions, config; "
        "a run raises if it creates tasks of two of them; checked as the first one found"
    ]


def test_the_first_steps_params_and_flow_call_errors_are_reported(plugin_dir):
    named = agent_task("named", plugin=plugin_dir, params=Named, output=Summary, table={"max_turns": 5, "timeout_s": 60})

    async def part(u):
        await named(u, Named.model_construct(n=0, name=u))

    async def bad(u):
        raise ValueError(f"no {u}")

    async def flow():
        await asyncio.gather(part("a"), bad("b"))

    report = pipeline().check(flow)
    [refused] = [e for e in report.errors if e.startswith("flow call 0.1 ")]
    assert "part): " in refused and "params do not validate under Named: n: Input should be greater than or equal to 1" in refused
    [raised] = [e for e in report.errors if e.startswith("flow call 0.2 ")]
    assert "bad): " in raised and f"{__file__}:" in raised and raised.endswith("ValueError: no b")


def test_every_flow_call_is_driven_to_its_first_wait_however_deep():
    async def leaf(u):
        summary = await example.summarize(u, example.SummarizeParams(path=u))
        await example.review(u, example.ReviewParams(summary=summary))  # not reached: the check gives no output

    async def middle(u):
        async with asyncio.TaskGroup() as group:
            group.create_task(leaf(f"{u}1"))
            group.create_task(leaf(f"{u}2"))

    async def flow():
        await asyncio.gather(middle("a"), asyncio.create_task(middle("b")))

    report = pipeline().check(flow)
    assert report.ok, report
    assert report.kinds == {"summarize": 4}


def test_a_generator_flow_is_refused_with_its_rewrite():
    def flow():
        yield example.summarize("a", example.SummarizeParams(path="x"))

    for given in (flow, lambda: flow()):
        report = pipeline().check(given)
        assert not report.ok and not report.built
        [error] = report.errors
        assert "is a generator flow" in error and "`yield x` -> `await x`" in error
        assert "`yield [a, b]` -> `await asyncio.gather(a, b)`" in error and "`yield from sub()` -> `await sub()`" in error


def test_a_coroutine_never_awaited_is_an_error():
    async def sub(u):
        return await example.summarize(u, example.SummarizeParams(path=u))

    async def flow():
        sub("a")  # pyright: ignore[reportUnusedCoroutine]  # the await forgotten
        await example.summarize("b", example.SummarizeParams(path="b"))

    report = pipeline().check(flow)
    assert not report.ok
    [error] = report.errors
    assert "was never awaited" in error and "sub" in error and "await sub(...)" in error and report.kinds == {"summarize": 1}


def test_a_check_from_a_running_event_loop_runs_on_a_thread_of_its_own():
    async def flow():
        await example.summarize("a", example.SummarizeParams(path="x"))

    async def main():
        return pipeline().check(flow)

    report = asyncio.run(main())
    assert report.ok and report.kinds == {"summarize": 1}


def test_an_async_flow_that_adds_no_task_is_reported():
    async def flow():
        await asyncio.sleep(0)

    report = pipeline().check(flow)
    assert report.ok and not report.kinds and not report.later_kinds
    assert str(report).startswith("✗ the flow added no task")


def test_the_preflight_probes_every_reachable_kind(tmp_path, monkeypatch):
    probed: list[list[str]] = []

    def preflight(self, policy):
        probed.append(sorted(map(kind_name, self.configs)))
        return PreflightRecord(policy=policy)

    monkeypatch.setattr(RoutingPlan, "preflight", preflight)
    agent = StubAgent({"summarize": {"unit": "a", "points": ["p"]}, "review": {"approved": True, "note": ""}})
    p = Pipeline(
        {"run": {"preflight": "substitute"}},
        runs_dir=tmp_path / "runs",
        backends=agent.backends(),
        cwd=tmp_path,
        progress=lambda line: None,
    )
    assert p.run(example.docs, units=["a"]).ok
    assert probed == [["review", "revise", "summarize"]]  # revise never ran, and was probed


# --- classes of flow code: their methods reach the tasks they create ---------------

EDIT_TASKS = """
from pydantic import BaseModel

from contraagent import agent_task


class Draft(BaseModel):
    draft: str


start = agent_task("start", instructions="s", output=str, table={"max_turns": 5, "timeout_s": 60})
refine = agent_task("refine", instructions="r", output=str, table={"max_turns": 5, "timeout_s": 60})
polish = agent_task("polish", instructions="p", params=Draft, output=str, table={"max_turns": 5, "timeout_s": 60})
"""

EDIT_BOARD = """
from edit_tasks import Draft, polish, refine, start


async def rounds(unit):
    draft = await refine(unit)
    return await polish(unit, Draft(draft=draft))


class Base:
    async def inherited(self, unit):
        return await rounds(unit)


class Board(Base):
    def __init__(self, unit=""):
        self.unit = unit

    async def step(self, unit):
        return await rounds(unit)

    @staticmethod
    async def run(unit):
        return await rounds(unit)

    @classmethod
    async def create(cls, unit):
        return await rounds(unit)

    @property
    def drafts(self):
        return rounds(self.unit)


BOARD = Board()


async def by_method(unit):
    return await Board().step(unit)


async def by_staticmethod(unit):
    return await Board.run(unit)


async def by_classmethod(unit):
    return await Board.create(unit)


async def by_property(unit):
    return await Board(unit).drafts


async def by_instance(unit):
    return await BOARD.step(unit)


async def by_base(unit):
    return await Board().inherited(unit)


async def flow(helper):
    await start("a")
    return await helper("a")
"""


@pytest.fixture
def edit_board(tmp_path, monkeypatch):
    (tmp_path / "edit_tasks.py").write_text(EDIT_TASKS, encoding="utf-8", newline="\n")
    (tmp_path / "edit_board.py").write_text(EDIT_BOARD, encoding="utf-8", newline="\n")
    monkeypatch.setattr(sys, "path", [str(tmp_path), *sys.path])
    import edit_board  # type: ignore[import-not-found]

    yield edit_board
    sys.modules.pop("edit_board", None)
    sys.modules.pop("edit_tasks", None)


@pytest.mark.parametrize("helper", ["by_method", "by_staticmethod", "by_classmethod", "by_property", "by_instance", "by_base"])
def test_a_class_of_flow_code_reaches_the_tasks_its_methods_create(edit_board, helper):
    reaches = getattr(edit_board, helper)
    assert sorted(spec.kind for spec in reachable(edit_board.flow, reaches)) == ["polish", "refine", "start"]
    tables = {"refine": {"max_turns": 3}, "polish": {"max_turns": 3}, "polsh": {"max_turns": 3}, "zzz": {"max_turns": 3}}
    report = pipeline({"tasks": tables}).check(edit_board.flow, reaches)
    assert report.ok, report
    assert report.kinds == {"start": 1}
    assert sorted(report.later_kinds) == ["polish", "refine"]
    unknown = [w for w in report.warnings if "is not a kind of this run" in w]
    assert len(unknown) == 2, report.warnings
    assert unknown[0].startswith("routing: [tasks.polsh]") and unknown[0].endswith("ignored (did you mean polish?)")
    assert unknown[1].startswith("routing: [tasks.zzz]") and unknown[1].endswith("ignored (a typo?)")


def test_a_class_of_other_code_is_not_followed(edit_board):
    shelf = type(
        "Shelf",
        (),
        {"__module__": "pathlib", "step": edit_board.refine, "go": lambda self: edit_board.polish("a", edit_board.Draft(draft="d"))},
    )
    assert reachable(shelf) == []
    assert reachable(shelf()) == []
    assert [spec.kind for spec in reachable(edit_board.Board)] == ["refine", "polish"]


@python_task
def tally(unit: str, n: int = 0) -> Doc:
    return Doc(path=unit, words=n)


@python_task
def signed(unit: str, credential: str) -> Doc:
    return Doc(path=credential, words=0)


@pytest.mark.parametrize(
    ("call", "says"),
    [
        ({"credential": "team"}, "credential= names the credential an agent task runs as, and a Python task runs no coding agent"),
        ({"priority": "high"}, "priority must be a finite number, not 'high'"),
        ({"after": "other"}, "after takes a list of tasks (each a task call's result or a task key), not 'other'"),
        ({"after": [3]}, "not 3 in it"),
        ({"key": 3}, "key must be a string or None, not 3"),
        ({"words": 2}, "the function cannot take this call: got an unexpected keyword argument 'words'"),
    ],
)
def test_a_python_task_call_the_run_could_not_make_is_refused_at_the_call_and_reported(call, says):
    options = {name: value for name, value in call.items() if name in ("key", "after", "priority")}
    params = {name: value for name, value in call.items() if name not in options}

    def flow():
        tally.options(**options)("a", **params)

    with pytest.raises(TypeError, match=re.escape(says)):
        flow()
    report = pipeline().check(flow)
    assert not report.ok and len(report.errors) == 1
    assert f"{__file__}:" in report.errors[0] and says in report.errors[0]


def test_a_python_task_whose_function_takes_a_credential_parameter_is_given_it(tmp_path):
    p = Pipeline(None, runs_dir=tmp_path / "runs", cwd=tmp_path, progress=lambda line: None)
    report = p.run(lambda: signed("a", credential="team"))
    assert report.ok, report.failed
    assert json.loads((report.run_dir / "out" / "signed" / "a.json").read_text())["path"] == "team"


def test_a_flow_that_waits_for_what_nothing_answers_is_an_error():
    async def flow():
        await asyncio.Event().wait()

    report = pipeline().check(flow)
    assert not report.ok
    [error] = report.errors
    assert "flow call 0" in error and "for what nothing will answer" in error and __file__ in error


def test_a_check_drives_the_flows_with_no_event_loop_running():
    seen = []

    async def flow():
        seen.append(type(asyncio.get_running_loop()).__name__)
        await example.summarize("a", example.SummarizeParams(path="x"))

    report = pipeline().check(flow)
    assert report.ok and seen == ["FlowLoop"]


# --- changes that may overlap ---------------------------------------------------------------


class Page(BaseModel):
    text: str


def test_two_tasks_that_run_one_at_a_time_for_the_same_files_are_warned_of():
    """A failed attempt removes the files it created under its `changes` patterns, and a file
    is attributed to the task that ran when it changed. Two tasks whose patterns may cover
    one file therefore run one at a time, and the check says so of those that would
    otherwise run at once."""
    budget = {"max_turns": 1, "timeout_s": 30}
    shared = agent_task("shared", instructions="Write.", output=Page, changes=["docs/**"], table=budget)
    own = agent_task("own", instructions="Write.", output=Page, changes=["docs/{unit}/**"], table=budget)
    held = agent_task("held", instructions="Write.", output=Page, changes=["notes/**"], claims=["notes"], table=budget)
    ordered = agent_task("ordered", instructions="Write.", output=Page, changes=["drafts/*.md"], table=budget)

    def flow():
        for unit in ("a", "b", "c"):
            shared(unit)  # every pair may run at once over docs/**
            own(unit)  # a directory each among themselves, and under docs/** of `shared`
            held(unit)  # one at a time: they share a claim
        first = ordered("a")
        ordered.options(after=[first])("b")  # one after the other

    report = pipeline().check(flow)
    assert report.ok, report
    warnings = [w for w in report.warnings if "run one at a time" in w]
    assert len(warnings) == 2, warnings
    among, across = sorted(warnings, key=lambda w: "own-a" in w)
    assert among.startswith("shared-a and shared-b (and 2 more such pairs) run one at a time")
    assert "'docs/**' and 'docs/**'" in among and "(contraagent docs tasks, Files a task changes)" in among
    assert across.startswith("shared-a and own-a (and 8 more such pairs) run one at a time")
    assert "'docs/**' and 'docs/a/**'" in across


def test_changes_patterns_overlap_when_one_path_may_be_under_both():
    from contraagent._internal.execution.changes import may_overlap

    assert may_overlap(["docs/**"], ["docs/a/b.md"]) == ("docs/**", "docs/a/b.md")
    assert may_overlap(["docs"], ["docs/a/b.md"]) is not None  # a directory covers what is under it
    assert may_overlap(["**/*.md"], ["src/notes.md"]) is not None
    assert may_overlap(["src/*.py", "!src/gen.py"], ["src/gen.py"]) is not None  # what `!` leaves out is not taken off
    assert may_overlap(["topics/a*/**"], ["topics/ab/x"]) is not None
    assert may_overlap(["docs/a/**"], ["docs/b/**"]) is None
    assert may_overlap(["docs/**/*.md"], ["src/main.py"]) is None
    assert may_overlap(["topics/a*.md"], ["topics/b*.md"]) is None
    assert may_overlap(["out/*.json"], ["out/*.md"]) is None
    assert may_overlap([], ["docs/**"]) is None
    # As a file system that tells names apart by neither case nor Unicode form sees them.
    assert may_overlap(["Docs/**"], ["docs/a.md"]) is not None
    assert may_overlap(["caf\u00e9/*"], ["cafe\u0301/x"]) is not None
    # A `?` or a set of one name may be several characters of it in another form.
    assert may_overlap(["out/run?.txt"], ["out/runs.txt"]) is not None
    assert may_overlap(["out/[ab].txt"], ["out/ab.txt"]) is not None
    assert may_overlap(["out/a*b"], ["out/*c"]) is None


def test_changes_patterns_of_two_directories_overlap_when_one_is_under_the_other(tmp_path):
    from contraagent._internal.execution.changes import overlap

    (tmp_path / "pkg" / "sub").mkdir(parents=True)
    (tmp_path / "other").mkdir()
    (tmp_path / "link").symlink_to(tmp_path / "pkg")
    assert overlap(tmp_path, ["pkg/**"], tmp_path / "pkg", ["**"]) == ("pkg/**", "**")
    assert overlap(tmp_path / "pkg", ["*.md"], tmp_path, ["pkg/notes.md"]) == ("*.md", "pkg/notes.md")
    assert overlap(tmp_path, ["pkg/a/**"], tmp_path / "pkg", ["b/**"]) is None
    assert overlap(tmp_path / "pkg", ["**"], tmp_path / "other", ["**"]) is None  # apart: no file of both
    assert overlap(tmp_path / "link", ["x"], tmp_path / "pkg", ["x"]) == ("x", "x")  # one directory, by its real path
