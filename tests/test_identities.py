"""What identifies a function, a model or a flow is that thing, the same way in every process:
a definition's digest tells apart two partials of one function and two closures of one
factory, a function without source has the same digest in the next process, a model is
named for another process only by a name that gives it back, and a partial flow is named by
its function."""

import functools
import importlib
import json
import os
import subprocess
import sys
import textwrap
from pathlib import Path

from pydantic import BaseModel

from contraagent import Pipeline, agent_task
from contraagent._internal.contracts.calls import imported_schema, schema_ref_of
from contraagent._internal.dispatch.identity import function_name
from contraagent._internal.pipeline.digests import function_identity
from contraagent.testing import StubAgent

TABLE = {"max_turns": 3, "timeout_s": 60}


class Note(BaseModel):
    text: str


def at_most(n: int):
    def check(path: Path, value: Note) -> list[str]:
        return [f"more than {n} words"] if len(value.text.split()) > n else []

    return check


def longer_than(n: int, path: Path, value: Note) -> list[str]:
    return [] if len(value.text) > n else [f"{n} characters or fewer"]


def shorter_than(n: int, path: Path, value: Note) -> list[str]:
    return [] if len(value.text) < n else [f"{n} characters or more"]


def state_of(file: str):
    def state(unit: str, params: dict) -> str:
        return file

    return state


def note(validator=None, outside=None):
    return agent_task(
        "note", instructions="N.", output=Note, validators=[validator] if validator else [], outside_state=outside, table=TABLE
    )


def test_two_closures_of_one_factory_are_two_validators():
    assert note(at_most(100)).digest() != note(at_most(50)).digest()
    assert note(at_most(100)).differences(note(at_most(50))) == ["validators"]
    assert note(at_most(100)).digest() == note(at_most(100)).digest()


def test_two_partials_are_told_apart_by_their_function_and_their_arguments():
    longer, shorter = functools.partial(longer_than, 5), functools.partial(shorter_than, 5)
    assert note(longer).digest() != note(shorter).digest() and note(longer).differences(note(shorter)) == ["validators"]
    assert note(longer).digest() != note(functools.partial(longer_than, 6)).digest()
    assert note(longer).digest() == note(functools.partial(longer_than, 5)).digest()


def test_two_outside_state_closures_are_two_definitions():
    a, b = note(outside=state_of("a.json")), note(outside=state_of("b.json"))
    assert a.digest() != b.digest() and a.differences(b) == ["outside_state"]


def test_a_function_its_module_names_is_identified_by_that_name_as_before():
    """A digest made before these identities existed stays the same for such a function."""
    assert function_identity(longer_than) == f"{__name__}.longer_than"
    partial = {"partial": {"function": f"{__name__}.longer_than"}, "args": [5], "keywords": {}}
    assert function_identity(functools.partial(longer_than, 5)) == partial


def test_two_lambdas_of_one_module_are_two_validators():
    assert note(lambda path, value: ["one"]).digest() != note(lambda path, value: ["two"]).digest()


DIGESTS = """
import functools, json
from pathlib import Path
from pydantic import BaseModel
from contraagent import agent_task, python_task

class Note(BaseModel):
    text: str

def allowed(words):
    def check(path, value):
        return [w for w in value.text.split() if w not in words]
    return check

ns = {"python_task": python_task}
exec("@python_task\\ndef total(unit: str) -> int:\\n    return sum(len(x) for x in unit.split())\\n", ns)
task = agent_task("note", instructions="N.", output=Note, validators=[allowed({"red", "green", "blue"})],
                  outside_state=functools.partial(lambda file, unit, params: file, Path("state.json")),
                  table={"max_turns": 3, "timeout_s": 60})
print(json.dumps([ns["total"].digest(), task.digest()]))
"""


def test_digests_are_the_same_in_another_process():
    """A Python task without source, a closure that holds a set of strings and a partial of a
    lambda: their digests hold no memory address and no hash order."""

    def digests(seed: str) -> list[str]:
        env = {**os.environ, "PYTHONHASHSEED": seed}
        done = subprocess.run([sys.executable, "-c", DIGESTS], capture_output=True, text=True, env=env, check=True)
        return json.loads(done.stdout)

    assert digests("1") == digests("2")


def test_a_python_task_without_source_is_told_apart_by_its_constants():
    from contraagent import python_task

    def made(body: str):
        ns = {"python_task": python_task}
        exec(f"@python_task\ndef count(unit: str) -> int:\n    return {body}\n", ns)
        return ns["count"]

    assert made("len(unit) + 1").digest() != made("len(unit) + 2").digest()
    assert made("len(unit) + 1").digest() == made("len(unit) + 1").digest()


#: Two bodies of equal bytecode: one loads another global (`len`, `max`), one reads another
#: attribute (`.lower`, `.upper`); only the names the instructions use tell them apart.
NAMED = [("len(text)", "max(text)"), ("len(text.lower())", "len(text.upper())")]


def test_code_that_differs_only_in_a_name_it_uses_is_another_definition():
    """A lambda, a closure and a Python task without source, each made twice from bodies that
    differ only in a global or an attribute they use, are two definitions."""
    from contraagent import python_task

    def made(text: str, body: str) -> dict:
        ns: dict = {"python_task": python_task}
        exec(text.replace("BODY", body), ns)  # no source: inspect cannot read it back
        return ns

    def lambda_(body: str):
        return made("check = lambda path, value: [str(BODY) for text in [value.text]]", body)["check"]

    def closure(body: str):
        return made(
            "def factory(n):\n    def check(path, value):\n        text = value.text\n        return [BODY][:n]\n    return check", body
        )["factory"](1)

    def task(body: str):
        return made("@python_task\ndef count(text: str) -> int:\n    return BODY\n", body)["count"]

    for one, other in NAMED:
        for make in (lambda_, closure):
            a, b = make(one), make(other)
            assert a.__code__.co_code == b.__code__.co_code
            assert function_identity(a) != function_identity(b)
            assert note(a).digest() != note(b).digest()
            assert note(a).digest() == note(make(one)).digest()
        assert task(one).digest() != task(other).digest()
        assert task(one).digest() == task(one).digest()


MODELS = """
from pydantic import BaseModel, create_model


class Report(BaseModel):
    verdict: str


Kept = Report


class Report(BaseModel):  # noqa: F811
    pages: int


Made = create_model("Draft", text=(str, ...))


class Draft(BaseModel):
    words: list[str]
"""


def test_a_model_is_named_for_another_process_only_by_a_name_that_gives_it_back(tmp_path, monkeypatch):
    (tmp_path / "named_models.py").write_text(textwrap.dedent(MODELS))
    monkeypatch.syspath_prepend(str(tmp_path))
    monkeypatch.delitem(sys.modules, "named_models", raising=False)
    models = importlib.import_module("named_models")
    assert schema_ref_of(models.Kept) is None  # `Report` names another model now
    assert schema_ref_of(models.Made) is None  # `Draft` names the class, not the model create_model made
    ref = schema_ref_of(models.Report)
    assert ref is not None and imported_schema(ref) is models.Report
    report = Pipeline(None, backends=StubAgent({}).backends(), cwd=tmp_path).check(
        lambda: agent_task("review", instructions="R.", output=models.Kept, table=TABLE)("a")
    )
    said = "review: output Report: named_models.Report does not give this model once its module is imported, so the in-session hook"
    assert any(e.startswith(said) for e in report.errors), report.errors


async def main(times: int) -> None:
    pass


def test_a_partial_flow_is_named_by_its_function():
    assert function_name(functools.partial(main, 1)) == f"{__name__}.main"
    assert function_name(functools.partial(functools.partial(main), 1)) == f"{__name__}.main"
