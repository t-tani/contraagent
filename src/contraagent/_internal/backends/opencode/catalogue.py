"""opencode's model catalogue: `opencode models --verbose`, read by `OpencodeBackend.read_models`
and `OpencodeBackend.zero_cost_problem`."""

from __future__ import annotations

import json
import re
from collections.abc import Iterator, Mapping
from dataclasses import dataclass
from typing import Any

from contraagent._internal.backends.wire import positive_int

#: The command that lists the models with their details.
ARGS = ("models", "--verbose")
#: A model's line in `opencode models`: `provider/model`.
_MODEL_LINE = re.compile(r"[\w.-]+/\S+")
#: Blank space, then the `{` of a model's JSON.
_JSON_FOLLOWS = re.compile(r"\s*(?=\{)")


@dataclass(frozen=True)
class Listing:
    """What `opencode models --verbose` lists: each model with its context window (None where
    its JSON gives none), and the models it prices at 0 (`priced_at_zero`)."""

    windows: Mapping[str, int | None]
    unpriced: frozenset[str]


def parse(stdout: str) -> Listing:
    """The `Listing` of `opencode models --verbose`: a `provider/model` line, then the model's
    JSON. Plain `opencode models` (the lines alone) parses too, every window None and no model
    priced at 0."""
    docs = _docs(stdout)
    return Listing(
        windows={name: _window(doc) for name, doc in docs.items()},
        unpriced=frozenset(name for name, doc in docs.items() if doc is not None and priced_at_zero(doc)),
    )


def parse_models(stdout: str) -> dict[str, int | None]:
    """Each model of `opencode models --verbose`, with its context window (`limit.context`);
    None where the JSON gives none (`parse`)."""
    return dict(parse(stdout).windows)


def priced_at_zero(doc: Mapping[str, Any]) -> bool:
    """Whether a model's JSON prices every token at 0: each number of its `cost` (input,
    output, cache read and write, any tier) is 0. opencode reports what each call cost at
    these prices, so a launch on such a model reports a cost of 0 for every call. A model
    whose JSON gives no price is not priced at 0."""
    numbers = list(_numbers(doc.get("cost")))
    return bool(numbers) and not any(numbers)


def _docs(stdout: str) -> dict[str, dict[str, Any] | None]:
    """Each model's line, with the JSON object that follows it (None where none does)."""
    out: dict[str, dict[str, Any] | None] = {}
    decoder = json.JSONDecoder()
    pos = 0
    for line in stdout.splitlines(keepends=True):
        pos += len(line)
        name = line.strip()
        if line[:1].isspace() or not _MODEL_LINE.fullmatch(name):
            continue
        follows = _JSON_FOLLOWS.match(stdout, pos)
        try:
            doc = decoder.raw_decode(stdout, follows.end())[0] if follows else None
        except ValueError:
            doc = None
        out[name] = doc if isinstance(doc, dict) else None
    return out


def _window(doc: Mapping[str, Any] | None) -> int | None:
    limit = doc.get("limit") if doc is not None else None
    return positive_int(limit.get("context")) if isinstance(limit, dict) else None


def _numbers(value: object) -> Iterator[float]:
    """Every number in `value`, nested objects and lists included."""
    if isinstance(value, bool):
        return
    if isinstance(value, int | float):
        yield value
    elif isinstance(value, dict):
        for v in value.values():
            yield from _numbers(v)
    elif isinstance(value, list):
        for v in value:
            yield from _numbers(v)
