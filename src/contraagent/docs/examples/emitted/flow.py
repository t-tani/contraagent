"""Rows a task emits while it runs: a survey whose findings are verified as they come.

`survey` reads the code of one unit and emits each finding as a row (`emits=Finding`)
as soon as it has it, through the `emit` tool of contraagent's own MCP server; its
output, the files it read, comes at its end. The flow reads the rows while the survey
runs (`pending.emitted()`) and creates a `verify` task for each one at once, named by
the finding's own id, so that its key does not depend on the order the rows came in.

`audit` needs only the first findings: it reads the rows inside `async with`, and
leaves the block once it has `enough`. The survey is called with
`.options(cancel_unawaited=True)`, so leaving the block cancels it: no flow call waits for
it any more. The verify tasks it created run to their end.

`steer` verifies every finding, each in a flow call of its own, and tells the survey,
which still runs, of each finding that is not real (`pending.notify`), so that it
reports no more findings like it. A resume skips a survey that finished, whatever notices
it was sent, and gives `steer` the rows it emitted; the verify tasks of those rows, with the
same params, are skipped, and the notices `check` sends again are refused, for the survey
ended.
"""

from __future__ import annotations

import asyncio

from pydantic import BaseModel, ConfigDict, Field

from contraagent import Pending, agent_task


class Finding(BaseModel):
    model_config = ConfigDict(
        json_schema_extra={"examples": [{"id": "{unit}-1", "where": "src/{unit}.py:1", "summary": "The file is never closed."}]}
    )

    id: str = Field(description="a name of this finding's own, which no other finding of the survey has")
    where: str = Field(description="the file and the line, as path:line")
    summary: str = Field(description="what is wrong, in one sentence")


class Coverage(BaseModel):
    files: list[str] = Field(description="the files the survey read, each once")


class Verdict(BaseModel):
    real: bool = Field(description="the finding is a real problem in the code")
    reason: str = Field(description="why, in one sentence", examples=["The file is closed by the with statement."])


class VerifyParams(BaseModel):
    finding: Finding = Field(description="the finding to verify")


survey = agent_task(
    "survey",
    instructions="Survey the code of ${unit} for bugs. Emit each finding as soon as you are sure of it.",
    output=Coverage,
    emits=Finding,
    table={"max_emitted": 50, "max_turns": 200, "timeout_s": 3600},
)
verify = agent_task(
    "verify",
    params=VerifyParams,
    instructions="Read the code at params.finding.where and decide whether params.finding is a real problem.",
    output=Verdict,
    table={"max_turns": 20, "timeout_s": 600},
)


async def audit(unit: str, enough: int = 3) -> list[Verdict]:
    """The first `enough` findings of the survey of `unit`, each verified as soon as it comes."""
    surveying = survey.options(cancel_unawaited=True)(unit)
    checks: list[Pending[Verdict]] = []
    async with surveying.emitted() as rows:
        async for finding in rows:
            checks.append(verify(finding.id, VerifyParams(finding=finding)))
            if len(checks) == enough:
                break  # the block ends: nothing reads or awaits the survey, so it is cancelled
    return list(await asyncio.gather(*checks))


async def check(surveying: Pending[Coverage], finding: Finding) -> Verdict:
    """One finding, verified; the survey is told when it is not real, once, by the finding's id."""
    verdict = await verify(finding.id, VerifyParams(finding=finding))
    if not verdict.real:
        text = f"{finding.id} at {finding.where} is not a real problem: {verdict.reason} Report no more findings like it."
        surveying.notify(text, id=finding.id)
    return verdict


async def steer(unit: str) -> list[str]:
    """Every finding of the survey of `unit`, each verified in a flow call of its own as it
    comes; the ids of the real ones."""
    surveying = survey(unit)
    seen: list[Finding] = []
    checks: list[asyncio.Task[Verdict]] = []
    async for finding in surveying.emitted():
        seen.append(finding)
        checks.append(asyncio.create_task(check(surveying, finding)))
    verdicts = await asyncio.gather(*checks, return_exceptions=True)
    await surveying  # the survey's failure ends this flow call here
    return [f.id for f, v in zip(seen, verdicts, strict=True) if isinstance(v, Verdict) and v.real]
