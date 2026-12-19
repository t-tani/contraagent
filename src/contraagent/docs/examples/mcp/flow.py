"""MCP servers built for each task: a search index over one collection of documents.

`research` looks into one topic in one collection. Its plugin gives every task the same
`glossary` server (`plugins/research/.mcp.json`). The search index is different for
each collection, so `index_for` adds an `index` server built from the task's params:
it serves `params.collection` and nothing else. A task of another kind gets its
plugin's servers as they are. A function is no command-line argument, so a program
runs it: `pipeline().run(research_all, topics={...})`.
"""

from __future__ import annotations

import asyncio
from typing import Any

from pydantic import BaseModel, Field

from contraagent import Pipeline, Task, agent_task


class Subject(BaseModel):
    collection: str = Field(description="the folder of the documents, relative to the working directory")
    topic: str


class Summary(BaseModel):
    text: str
    sources: list[str] = Field(description="the documents the summary rests on")


research = agent_task("research", plugin="plugins/research", params=Subject, output=Summary, table={"max_turns": 30, "timeout_s": 900})


def index_for(task: Task, params: dict[str, Any], servers: dict[str, dict[str, Any]]) -> dict[str, dict[str, Any]] | None:
    """The plugin's servers and an `index` over the task's own collection, for `research`;
    None (the plugin's as they are) for any other kind."""
    if task.kind != "research":
        return None
    index = {"command": "index-server", "args": ["--stdio", "--root", params["collection"]]}
    return {**servers, "index": index}


async def research_all(topics: dict[str, str]):
    """`topics` maps each collection to its topic."""
    summaries = await asyncio.gather(*[research(name, Subject(collection=f"collections/{name}", topic=t)) for name, t in topics.items()])
    return {name: s.text for name, s in zip(topics, summaries, strict=True)}


def pipeline(**options: Any) -> Pipeline:
    return Pipeline(mcp_servers=index_for, **options)
