"""Input from a person while the run goes on: an inbox task that turns notices into rows.

`release` drafts a release note for each unit, and a person decides on each draft while
the run goes on. The person reads a draft in the monitor and sends a decision to the
run's inbox, a Python task with no unit, as a notice:

    contraagent notice send runs/release python:inbox '{"unit": "alpha", "approve": true}'

`inbox` reads its notices (`contraagent.notices()`) and emits each decision as a row,
checked against `Decision`; a notice that is not a decision is kept in the pipeline log
`inbox` and emits nothing. The flow reads the rows inside `async with`, and leaves the
block once every unit has a decision. The inbox is called with
`.options(cancel_unawaited=True)`, so leaving the block cancels it: its reading of notices
ends, its function returns, and the run can end. Until then the run waits for it.

The rows are in the order the notices were sent, so a resume gives the flow the same
decisions in the same order: one that skips the inbox gives it the rows it emitted, and
one that runs it again hands it the person's notices again from the first.
"""

from __future__ import annotations

from pydantic import BaseModel, Field, ValidationError

import contraagent
from contraagent import agent_task, python_task


class Decision(BaseModel):
    unit: str = Field(description="the unit whose draft is decided")
    approve: bool = Field(description="the draft is released as it is")
    note: str = Field("", description="what to change, when it is not approved")


class Note(BaseModel):
    text: str = Field(description="the release note, in a few sentences")


draft = agent_task(
    "draft",
    instructions="Write the release note of the changes in ${unit}.",
    output=Note,
    table={"max_turns": 20, "timeout_s": 600},
)


@python_task(emits=Decision)
def inbox() -> None:
    """Each notice a person sends the run, emitted as a decision."""
    for text in contraagent.notices():
        try:
            decision = Decision.model_validate_json(text)
        except ValidationError as exc:
            contraagent.log("inbox", {"text": text, "error": str(exc)})  # not a decision: kept for the person
            continue
        contraagent.emit(decision)


async def release(units: list[str]) -> dict[str, str]:
    """The note of each unit a person approved, by unit."""
    drafts = {unit: draft(unit) for unit in units}
    decided: dict[str, Decision] = {}
    async with inbox.options(cancel_unawaited=True)().emitted() as decisions:
        async for decision in decisions:
            if decision.unit in drafts:
                decided[decision.unit] = decision  # a later decision on a unit replaces an earlier one
            if len(decided) == len(drafts):
                break  # the block ends: nothing reads or awaits the inbox, so it is cancelled
    return {unit: (await drafts[unit]).text for unit, decision in decided.items() if decision.approve}
