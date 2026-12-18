"""A review with a time limit: the flow waits ten minutes at most for it.

`review_in_time` reads the review's result and the deadline of a time box through one
`Arrivals`, and takes the first that arrives. When the review ends first, the flow returns its
verdict. When the deadline arrives first, the flow cancels the review with the reason `deadline`
and returns None. The run writes the box's deadline before the box exists, and records which of
the two arrived first: a resume takes the same path, and does not start the cancelled review
again. The review is created before the box, so the box's deadline does not stop it.

`reviews_until_the_deadline` reads several reviews and the run's box (`contraagent.time_box()`
at the top level, the run table's `deadline_s`) through one `Arrivals`. When the run's time is up
first, it cancels the reviews still running and writes a summary of the verdicts that came: the
summary's kind is one of the run's `finishing_kinds`, so it launches past the deadline.
"""

from __future__ import annotations

from pydantic import BaseModel, Field

import contraagent
from contraagent import agent_task


class Verdict(BaseModel):
    approved: bool = Field(description="the change may be merged as it is")
    note: str = Field(examples=["The new test covers the empty list."])


review = agent_task(
    "review",
    instructions="Review the change ${unit} and say whether it may be merged.",
    output=Verdict,
    table={"max_turns": 20, "timeout_s": 1800},
)


class Verdicts(BaseModel):
    verdicts: dict[str, Verdict]


class Summary(BaseModel):
    text: str = Field(examples=["Two of three changes may be merged; c3 was not reviewed in time."])


summary = agent_task(
    "summary",
    instructions="Summarize in one paragraph the verdicts of the reviews, and name the changes with none.",
    params=Verdicts,
    output=Summary,
    table={"max_turns": 10, "timeout_s": 600},
)


async def reviews_until_the_deadline(changes: list[str]) -> Summary:
    pending = [review.options(cancel_unawaited=True)(change) for change in changes]
    end = contraagent.time_box()  # the run's box: [run] deadline_s
    verdicts: dict[str, Verdict] = {}
    async with contraagent.arrivals(*pending, end) as arrived:
        async for source, _ in arrived:
            if source is end:  # the run's time is up: wrap up with what came
                for left in pending:
                    left.cancel("the run's deadline")
                break
            verdicts[source.unit] = await source
            if len(verdicts) == len(changes):
                break
    return await summary("all", Verdicts(verdicts=verdicts))


async def review_in_time(change: str, seconds: float = 600) -> Verdict | None:
    pending = review(change)  # created before the box: the box's deadline does not stop it
    async with contraagent.time_box(seconds) as limit, contraagent.arrivals(pending, limit) as arrived:
        first, _ = await anext(arrived)
    if first is limit:  # the time passed before the review ended: it is no longer needed
        pending.cancel("deadline")
        return None
    return await pending
