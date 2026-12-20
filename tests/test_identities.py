"""What identifies a function is that thing, the same way in every process: a definition's
digest tells apart two partials of one function and two closures of one factory, and a
function without source has the same digest in the next process."""

import functools
import json
import os
import subprocess
import sys
from pathlib import Path

from pydantic import BaseModel

from contraagent import agent_task
from contraagent._internal.dispatch.identity import function_identity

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
