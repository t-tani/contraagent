"""The Lean specification is a Lake package that another Lake project requires
(`tests/lean/package.py`): such a project builds, and states its own theorems from what a run
promises flow code, under the named assumptions alone; and the package's public names are those
`compatibility.md` lists and `tests/lean/package.api.txt` holds. The tests marked `lean` need
Lean: `-m lean`."""

from __future__ import annotations

import importlib.util
import re
import shutil
import sys
from pathlib import Path
from typing import Any

import pytest

ROOT = Path(__file__).resolve().parents[1]


def _load(name: str) -> Any:
    spec = importlib.util.spec_from_file_location(f"lean_{name}", ROOT / "tests" / "lean" / f"{name}.py")
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


package = _load("package")


@pytest.mark.lean
def test_a_project_that_requires_the_package_states_a_theorem_from_its_promises(tmp_path: Path):
    """The example project (`docs/examples/lean/`) builds on this checkout: its theorem takes
    `Reachable` and named assumptions alone, and rests on no axiom but Lean's own."""
    assert shutil.which("lake"), "this test needs Lean (lake) on PATH"
    built = package.example(tmp_path / "downstream")
    assert built.returncode == 0, built.stdout + built.stderr


@pytest.mark.lean
def test_the_public_names_are_those_the_snapshot_holds():
    assert shutil.which("lake"), "this test needs Lean (lake) on PATH"
    assert package.surface() == package.SNAPSHOT.read_text(encoding="utf-8"), (
        f"a public name of the Lean package changed: rewrite {package.SNAPSHOT.name} with `{package.COMMAND}`, "
        "and record the change in a changelog fragment (src/contraagent/docs/compatibility.md says when a release may make it)"
    )


def test_the_example_project_is_on_the_package_s_lean():
    """Lake builds a dependency with the project's own Lean: the example names the package's."""
    toolchain = (package.PACKAGE / "lean-toolchain").read_text(encoding="utf-8")
    assert (package.EXAMPLE / "lean-toolchain").read_text(encoding="utf-8") == toolchain


def test_every_promise_and_every_named_assumption_is_listed_as_public():
    """Each theorem of `Promises.lean` and each assumption it names is in the list of public names,
    and each name listed is declared in the package."""
    listed = set(package.public_names()[1:])
    promises = (package.PACKAGE / "Contraagent/Pipeline/Pipeline/Promises.lean").read_text(encoding="utf-8")
    declared = {f"Contraagent.PipelineState.Promises.{name}" for name in re.findall(r"^theorem (\w+)", promises, re.MULTILINE)}
    declared |= {f"Contraagent.{name}" for name in re.findall(r"^def (\w+)", promises, re.MULTILINE)}
    assert not declared - listed, f"not listed in {package.COMPATIBILITY.name}: {sorted(declared - listed)}"
    sources = "\n".join(path.read_text(encoding="utf-8") for path in (package.PACKAGE / "Contraagent").rglob("*.lean"))

    def declares(name: str) -> bool:
        last = re.escape(name.rsplit(".", 1)[-1])
        return bool(
            re.search(rf"^\s*(?:theorem|def|abbrev|structure|inductive)\s+(?:\S+\.)?{last}\b", sources, re.MULTILINE)
            or re.search(rf"^\s+{last}\s*:", sources, re.MULTILINE)  # a field of a structure
        )

    unknown = [name for name in listed if not declares(name)]
    assert not unknown, f"listed in {package.COMPATIBILITY.name} but declared nowhere in lean/Contraagent: {unknown}"
