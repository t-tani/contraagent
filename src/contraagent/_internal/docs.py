"""The documentation installed with the package (`contraagent/docs/`): Markdown topics and the
examples they quote, read and printed, and the reference of each public name, from its
docstring.

`README.md` is the index; its list (`- [Title](name.md): summary`) names the
topics, in order. A line `::code{file="..." from="..." to="..."}` in a topic
quotes a file: from the first line containing `from` up to, not including, the
first later line containing `to`. `contraagent docs` prints the topics with
their quotes expanded, and `contraagent docs <name>` the reference of a public name
(`reference`).
"""

from __future__ import annotations

import dataclasses
import enum
import importlib
import inspect
import re
import types
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path
from typing import ForwardRef

from contraagent._internal.errors import ContraagentError

#: Where the documentation is installed.
DIR = Path(__file__).resolve().parents[1] / "docs"
INDEX = DIR / "README.md"

#: What `contraagent docs --pointer` prints: a block for the instruction file a
#: project's coding agent reads (AGENTS.md, CLAUDE.md), pointing it at these docs.
POINTER = """\
## contraagent

This project uses contraagent to run coding-agent tasks as a Python pipeline. Its
documentation is installed with the package and matches the installed version. The
documentation, the docstrings of the public API and the messages of
`contraagent check` hold every fact that a pipeline needs, so contraagent's source
code is not needed.

- `contraagent docs` prints the index, with the order in which to read the topics.
  `contraagent docs <topic>` prints one topic. Read `guide`, then `tutorial`.
  `contraagent docs <name>` prints a public name's signature and docstring
  (`contraagent docs agent_task`), which hold the exact rules of each argument.
  `contraagent docs --path` prints where the documentation and its examples are.
- contraagent's API is newer than your training data. Read the topic before you
  write or change the code.
- Check your work in this order, which launches no coding agent and spends nothing.
  First, `contraagent check <file>:<flow> --config pipeline.toml --kwargs '{...}'`
  until it prints ✓ (no `--config` before the project has a config). Second, a stub
  run, `contraagent run <file>:<flow> --config pipeline.toml --stub --kwargs '{...}'`,
  in which each task's output is its output model's example. Give each output model an example
  that passes its validators, and the stub run goes through the whole flow. Third,
  tests of the flow on `contraagent.testing.StubAgent` in pytest, for correction
  rounds, failures and failover (`contraagent docs testing`).
- A run on the coding agents (`contraagent run <file>:<flow> --config pipeline.toml`)
  spends tokens. The person who asked for the pipeline starts it, unless they ask you
  to, and watches it in `contraagent monitor`.
"""

#: The public modules, in the order `reference` looks a bare name up in.
PUBLIC = (
    "contraagent",
    "contraagent.config",
    "contraagent.backends",
    "contraagent.engine",
    "contraagent.plugins",
    "contraagent.monitor",
    "contraagent.monitor.api",
    "contraagent.testing",
)

_ENTRY = re.compile(r"^- \[(?P<title>[^\]]+)\]\((?P<file>[\w./-]+\.md)\): (?P<summary>.+)$")
_CODE = re.compile(r"^::code\{(?P<attrs>.*)\}\s*$")
_ATTR = re.compile(r'(\w+)="([^"]*)"')
_FENCE = re.compile(r"^\s*```")


class DocsError(ContraagentError):
    """An unknown topic, or a quote that does not resolve."""


@dataclass(frozen=True)
class Entry:
    """One line of an index's list."""

    title: str
    path: Path
    summary: str

    @property
    def name(self) -> str:
        return self.path.stem


def entries(index: Path = INDEX) -> list[Entry]:
    """The pages an index lists, in its order."""
    return [
        Entry(m["title"], (index.parent / m["file"]).resolve(), m["summary"])
        for line in index.read_text(encoding="utf-8").splitlines()
        if (m := _ENTRY.match(line))
    ]


def topics() -> list[Entry]:
    """This package's topics."""
    return entries(INDEX)


def text(topic: str | None = None) -> str:
    """The index, or one topic with its quotes expanded, or else the reference of the
    public name `topic` names (`reference`)."""
    if topic is None:
        return INDEX.read_text(encoding="utf-8")
    known = {t.name: t for t in topics()}
    if topic in known:
        return expand(known[topic].path, DIR)
    try:
        return reference(topic)
    except DocsError:
        raise DocsError(
            f"no topic or public name {topic!r}; the topics: {', '.join(known)}; a name: agent_task, contraagent.config.TaskTable"
        ) from None


def reference(name: str) -> str:
    """The reference of a public name, from its docstring: `agent_task`, `Pending.cancel`,
    `contraagent.config.TaskTable`, `contraagent.testing`. A name that does not start with
    `contraagent` is looked up in the `__all__` of each module of `PUBLIC`, and each module
    that has it is shown. A function's reference is its path, its signature and its
    docstring; a class's adds the fields of a model, a typed dict or a dataclass, the values
    of an enum, and each public member that it or a base of contraagent defines; a module's
    adds the names it exports. The module is imported here, as `help()` would."""
    found = [_render(path, obj) for path, obj in _lookup(name)]
    if not found:
        raise DocsError(f"no public name {name!r}")
    return "\n\n".join(found) + "\n"


def reference_page() -> str:
    """Every public name's reference as one Markdown page, for the documentation site: a
    section for each module of `PUBLIC` (one whose extra is not installed is left out), and
    under it each name of its `__all__`, its reference in a fenced block."""
    out = [
        "# API reference",
        "",
        "Each public name of the Python package, with its signature and its docstring, as",
        "`contraagent docs <name>` prints it. The topics teach how to write a pipeline, and",
        "these references hold the exact rules.",
    ]
    for module in PUBLIC:
        try:
            obj = importlib.import_module(module)
        except ImportError:
            continue
        out += ["", f"## {module}", "", *_fenced(_doc(obj))]
        for name in getattr(obj, "__all__", ()):
            out += ["", f"### {name}", "", *_fenced(_render(f"{module}.{name}", getattr(obj, name)).splitlines())]
    return "\n".join(out) + "\n"


def _fenced(lines: list[str]) -> list[str]:
    fence = "`" * max(3, 1 + max((len(run) for line in lines for run in re.findall(r"`+", line)), default=0))
    return [f"{fence}text", *lines, fence]


def _lookup(name: str) -> list[tuple[str, object]]:
    """Each public path `name` names, and its object."""
    first, _, rest = name.partition(".")
    if first == "contraagent":
        module = max((m for m in PUBLIC if name == m or name.startswith(f"{m}.")), key=len)
        attrs = name[len(module) :].lstrip(".")
        candidates = [(module, attrs)]
    else:
        candidates = [(m, name) for m in PUBLIC]
    out: list[tuple[str, object]] = []
    for module, attrs in candidates:
        try:
            obj: object = importlib.import_module(module)
        except ImportError:  # an extra that is not installed (`contraagent[monitor]`)
            continue
        if attrs and attrs.split(".")[0] not in getattr(obj, "__all__", ()):
            continue
        try:
            for attr in filter(None, attrs.split(".")):
                obj = getattr(obj, attr)
        except AttributeError:
            continue
        out.append((f"{module}.{attrs}" if attrs else module, obj))
    return out


class _Plain(str):
    """An annotation kept as its text: shown without quotes."""

    def __repr__(self) -> str:
        return str(self)


def _signature(obj: Callable[..., object]) -> str:
    try:
        sig = inspect.signature(obj)
    except (TypeError, ValueError):
        return ""
    params = [p.replace(annotation=_Plain(p.annotation)) if isinstance(p.annotation, str) else p for p in sig.parameters.values()]
    ret = sig.return_annotation
    return str(sig.replace(parameters=params, return_annotation=_Plain(ret) if isinstance(ret, str) else ret))


def _doc(obj: object, indent: str = "") -> list[str]:
    doc = inspect.getdoc(obj) or ""
    return [f"{indent}{line}".rstrip() for line in doc.splitlines()]


def _render(path: str, obj: object) -> str:
    if isinstance(obj, types.ModuleType):
        names = ", ".join(getattr(obj, "__all__", ()))
        return "\n".join([f"module {path}", "", *_doc(obj), "", f"Names: {names}"])
    if inspect.isclass(obj):
        return "\n".join(_render_class(path, obj))
    if callable(obj):
        return "\n".join([f"{path}{_signature(obj)}", "", *_doc(obj)])
    lines = [f"{path} = {obj!r}"]
    if (doc := inspect.getdoc(obj)) and doc != inspect.getdoc(type(obj)):
        lines += ["", *doc.splitlines()]
    return "\n".join(lines)


def _render_class(path: str, cls: type) -> list[str]:
    fields = _fields(cls)
    sig = "" if fields is not None and not dataclasses.is_dataclass(cls) else _signature(cls).removesuffix(" -> None")
    lines = [f"class {path}{'' if '*args' in sig else sig}", "", *_doc(cls)]
    if issubclass(cls, enum.Enum):
        lines += ["", "Values: " + ", ".join(str(m.value) for m in cls)]
    if fields:
        lines += ["", "Fields:"]
        for field, (annotation, description) in fields.items():
            lines.append(f"  {field}: {annotation}")
            lines += [f"      {line}" for line in description.splitlines()]
    members = _members(cls)
    if members:
        lines += ["", "Members:"]
        for name, member in members:
            if isinstance(member, property):
                lines += [f"  {name}", *_doc(member.fget, "      ")]
            else:
                lines += [f"  {name}{_signature(member)}", *_doc(member, "      ")]
    return lines


def _fields(cls: type) -> dict[str, tuple[str, str]] | None:
    """A model's, a typed dict's or a dataclass's fields: each one's type and description.
    None for any other class."""
    model_fields = getattr(cls, "model_fields", None)
    if isinstance(model_fields, dict):
        return {name: (_annotation(info.annotation), info.description or "") for name, info in model_fields.items()}
    if dataclasses.is_dataclass(cls):
        return {f.name: (_annotation(f.type), "") for f in dataclasses.fields(cls) if not f.name.startswith("_")}
    if isinstance(cls, type) and issubclass(cls, dict) and hasattr(cls, "__required_keys__"):
        return {name: (_annotation(a), "") for name, a in inspect.get_annotations(cls).items()}
    return None


def _annotation(annotation: object) -> str:
    if isinstance(annotation, ForwardRef):
        return annotation.__forward_arg__
    return annotation if isinstance(annotation, str) else inspect.formatannotation(annotation)


def _members(cls: type) -> list[tuple[str, property | Callable[..., object]]]:
    """The public methods and properties that `cls` or a base of contraagent defines, in the
    order they are defined, the class's own first; a special method (`__call__`,
    `__aiter__`) when it has a docstring of its own."""
    seen: set[str] = set()
    out: list[tuple[str, property | Callable[..., object]]] = []
    for base in cls.__mro__:
        if not base.__module__.startswith("contraagent") or issubclass(base, enum.Enum) and base is not cls:
            continue
        for name, member in vars(base).items():
            if isinstance(member, (classmethod, staticmethod)):
                member = member.__func__
            special = name.startswith("__") and name.endswith("__") and inspect.isfunction(member) and member.__doc__
            if name in seen or name.startswith("_") and not special:
                continue
            if isinstance(member, property) or inspect.isfunction(member):
                seen.add(name)
                out.append((name, member))
    return out


def expand(page: Path, root: Path) -> str:
    """`page`'s Markdown with every `::code{...}` line replaced by the code it quotes,
    fenced and titled with its path relative to `root` (the package's own directory)."""
    out: list[str] = []
    fenced = False
    for line in page.read_text(encoding="utf-8").splitlines():
        if _FENCE.match(line):
            fenced = not fenced
        m = None if fenced else _CODE.match(line)
        out += quote(page, dict(_ATTR.findall(m["attrs"])), root) if m else [line]
    return "\n".join(out) + "\n"


def quote(page: Path, attrs: dict[str, str], root: Path) -> list[str]:
    """The fenced lines one `::code{...}` stands for."""
    where = f"{page.name}: ::code{{file={attrs.get('file')!r}}}"
    source = (page.parent / attrs.get("file", "")).resolve()
    if "file" not in attrs or not source.is_file():
        raise DocsError(f"{where}: no such file")
    lines = source.read_text(encoding="utf-8").rstrip("\n").split("\n")
    if start := attrs.get("from"):
        i = next((i for i, line in enumerate(lines) if start in line), None)
        if i is None:
            raise DocsError(f"{where}: no line contains {start!r}")
        lines = lines[i:]
    if end := attrs.get("to"):
        j = next((j for j, line in enumerate(lines) if j > 0 and end in line), None)
        if j is None:
            raise DocsError(f"{where}: no later line contains {end!r}")
        lines = lines[:j]
    while lines and not lines[-1].strip():
        lines.pop()
    fence = "`" * max(3, 1 + max((len(run) for line in lines for run in re.findall(r"`+", line)), default=0))
    lang = attrs.get("lang") or source.suffix.lstrip(".")
    return [f'{fence}{lang} title="{source.relative_to(root.resolve()).as_posix()}"', *lines, fence]
