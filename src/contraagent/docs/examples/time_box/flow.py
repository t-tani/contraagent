"""A deadline over one part of a flow: the agent work has its time, the steps after it always run.

`cycle` writes each topic, then summarizes and publishes what it wrote. Writing is the part
that can run long, so it runs in a time box of `seconds`, counted from when the block enters
it. A `write` created in the box past its deadline is not launched: the box catches the
deferral and ends the block, and the other topics wait for the next cycle. `summarize` and
`publish`, created after the block, are outside the box, so its deadline never stops them.
"""

from __future__ import annotations

from pydantic import BaseModel, Field

import contraagent
from contraagent import agent_task, python_task


class Note(BaseModel):
    topic: str
    summary: str


class Digest(BaseModel):
    text: str


class WriteParams(BaseModel):
    subject: str = Field(description="what the note is about")


class SummarizeParams(BaseModel):
    notes: list[Note] = Field(description="the notes written in this cycle")


write = agent_task(
    "write", params=WriteParams, instructions="Write a short note on ${subject}.", output=Note, table={"max_turns": 10, "timeout_s": 600}
)
summarize = agent_task(
    "summarize",
    params=SummarizeParams,
    instructions="Summarize the notes in one paragraph.",
    output=Digest,
    table={"max_turns": 5, "timeout_s": 300},
)


@python_task
def publish(count: int) -> int:
    """Outside the time box: runs whatever happened inside it."""
    return count


async def cycle(topics: list[str], seconds: float = 45 * 60):
    notes: list[Note] = []
    async with contraagent.time_box(seconds):
        for topic in topics:  # past the deadline, the box ends the block: the rest wait
            notes.append(await write(topic, WriteParams(subject=topic)))
    if notes:
        await summarize(SummarizeParams(notes=notes))
    await publish(count=len(notes))
    return [n.topic for n in notes]
