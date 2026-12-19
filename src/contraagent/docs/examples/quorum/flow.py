"""Several surveys whose findings are verified as they come, until enough of them are real.

`survey` reads the code of one unit and emits each finding as a row as soon as it has it
(`emits=Finding`). `quorum` reads the rows of every survey through one `contraagent.arrivals`,
in the order they come, and adds a `verify` task for each finding to the same `Arrivals`, so
that the verdicts come in that order too. A survey's own result comes after its rows, as the
item that is the survey's `Pending`, and `quorum` passes over it. Once `enough` verdicts say real, it leaves the
`async with` block: the surveys and the verify tasks that still run are called with
`.options(cancel_unawaited=True)`, and nothing waits for them any more, so they are cancelled.

Which findings are verified first, and so which are kept, depends on the order the rows and
verdicts come in. The run records that order, and a resume gives it again while the items come
from tasks the resume skips, so the same findings are kept, and the tasks created from them are
skipped. A survey cancelled before its end stays cancelled on a resume: it does not run again, and
the resume gives the rows it emitted before, then its cancel, so the resume follows the record.
"""

from __future__ import annotations

from pydantic import BaseModel, ConfigDict, Field

import contraagent
from contraagent import Pending, TaskFailed, agent_task


class Finding(BaseModel):
    model_config = ConfigDict(
        json_schema_extra={"examples": [{"id": "{unit}-1", "where": "src/{unit}.py:1", "summary": "The lock is never released."}]}
    )

    id: str = Field(description="a name of this finding's own, which no other finding of any survey has")
    where: str = Field(description="the file and the line, as path:line")
    summary: str = Field(description="what is wrong, in one sentence")


class Coverage(BaseModel):
    files: list[str] = Field(description="the files the survey read, each once")


class Verdict(BaseModel):
    real: bool = Field(description="the finding is a real problem in the code")
    reason: str = Field(description="why, in one sentence", examples=["The lock is released in the finally block."])


class VerifyParams(BaseModel):
    finding: Finding = Field(description="the finding to verify")


survey = agent_task(
    "survey",
    instructions="Survey the code of ${unit} for concurrency bugs. Emit each finding as soon as you are sure of it.",
    output=Coverage,
    emits=Finding,
    table={"max_emitted": 20, "max_turns": 200, "timeout_s": 3600},
)
verify = agent_task(
    "verify",
    params=VerifyParams,
    instructions="Read the code at params.finding.where and decide whether params.finding is a real problem.",
    output=Verdict,
    table={"max_turns": 20, "timeout_s": 600},
)


async def quorum(units: list[str], enough: int = 3) -> list[str]:
    """The ids of the first `enough` findings of the surveys of `units` that their verify tasks
    say are real; fewer when the surveys find fewer."""
    surveys = [survey.options(cancel_unawaited=True)(unit) for unit in units]
    real: list[str] = []
    async with contraagent.arrivals(*surveys) as arrived:
        async for source, item in arrived:
            if isinstance(item, Finding):  # a row of a survey: verify it, as one more source
                arrived.add(verify.options(cancel_unawaited=True)(item.id, VerifyParams(finding=item)))
                continue
            if source in surveys:  # a survey's own result, after its rows
                continue
            checked: Pending[Verdict] = item  # a verify task's result, done
            try:
                verdict = await checked
            except TaskFailed:
                continue
            if verdict.real:
                real.append(checked.unit)
                if len(real) == enough:
                    break  # leaving the block cancels what still runs
    return real
