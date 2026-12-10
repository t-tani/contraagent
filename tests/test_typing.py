"""A user's type checker infers the public types: `tests/typing/public_types.py` passes
`mypy --strict`, pyright `strict` and ty, and each refuses the lines marked
`# type: ignore[...]`: mypy and pyright report an ignore that silences nothing, and ty,
which reads no ignore that names a code, reports those lines and no other, but for the
few its reading of pydantic lets pass (`TY_LAX`)."""

import io
import json
import os
import re
import subprocess
import sys
import tokenize
from pathlib import Path

ROOT = Path(__file__).parents[1]
CHECKED = ROOT / "tests" / "typing" / "public_types.py"


def test_mypy_strict_infers_the_public_types(tmp_path: Path):
    mypy = Path(sys.executable).with_name("mypy")
    command = [str(mypy), "--strict", "--cache-dir", str(tmp_path), "--python-executable", sys.executable, str(CHECKED)]
    done = subprocess.run(command, cwd=ROOT, capture_output=True, text=True)
    assert done.returncode == 0, done.stdout + done.stderr


def test_pyright_strict_infers_the_public_types(tmp_path: Path):
    config = tmp_path / "pyrightconfig.json"
    config.write_text(json.dumps({"typeCheckingMode": "strict", "pythonVersion": "3.12", "reportUnnecessaryTypeIgnoreComment": "error"}))
    pyright = Path(sys.executable).with_name("pyright")
    command = [str(pyright), "--project", str(config), "--pythonpath", sys.executable, str(CHECKED)]
    # Without it the pyright package asks PyPI for its latest version before every check.
    env = {**os.environ, "PYRIGHT_PYTHON_IGNORE_WARNINGS": "1"}
    done = subprocess.run(command, cwd=ROOT, capture_output=True, text=True, env=env)
    assert done.returncode == 0, done.stdout + done.stderr


#: The marked lines ty lets pass: it reads a pydantic model's constructor as pydantic's lax
#: mode does, where a field whose type is a class takes any value.
TY_LAX = ('NoteParams(note="in/a.md")',)


def test_ty_refuses_exactly_the_marked_lines():
    ty = Path(sys.executable).with_name("ty")
    command = [str(ty), "check", "--python", sys.executable, "--output-format", "concise", "--no-progress", str(CHECKED)]
    done = subprocess.run(command, cwd=ROOT, capture_output=True, text=True, encoding="utf-8")
    reported = {int(m.group(1)) for m in re.finditer(r":(\d+):\d+: (?:error|warning)\[", done.stdout)}
    comments = tokenize.generate_tokens(io.StringIO(CHECKED.read_text(encoding="utf-8")).readline)
    marked = {t.start[0] for t in comments if t.type == tokenize.COMMENT and t.string.startswith("# type: ignore[")}
    lines = CHECKED.read_text(encoding="utf-8").splitlines()
    lax = {n for n, line in enumerate(lines, 1) if line.strip().startswith(TY_LAX)}
    assert len(marked) > 15 and len(lax) == len(TY_LAX) and lax <= marked
    assert reported == marked - lax, done.stdout + done.stderr
