"""Questions a task asks flow code while it runs: a review that asks for tests to be run.

`review` reads a change and runs no command itself. When it needs to know whether a test
passes, it asks flow code a question (`asks=RunTests`) and waits for the answer
(`answers=Outcome`), holding no slot. `review_change` reads the review's questions as they come
(`async for ask in pending`), runs the tests each one names in a Python task, `run_tests`, and
sends the task's output back as the answer (`ask.answer`). It begins the `async for` in the flow
call that calls the review, before that flow call awaits anything, so it reads the review's
questions from the first one.

A resume skips a review that finished, whatever it was answered, and gives `review_change` its
recorded questions before its result; the `run_tests` tasks of those questions, with the same
params, are skipped, and the answers sent again are refused, for the review ended.
"""

from __future__ import annotations

import asyncio
import subprocess
import sys

from pydantic import BaseModel, Field

from contraagent import agent_task, python_task


class RunTests(BaseModel):
    tests: str = Field(
        description="the tests to run: a test file under tests/, or one test of it",
        pattern=r"^tests/[\w/]+\.py(::\w+)?$",
        examples=["tests/test_cache.py::test_expiry"],
    )


class Outcome(BaseModel):
    passed: bool = Field(description="every test passed")
    output: str = Field(description="the last lines that pytest printed")


class Review(BaseModel):
    approve: bool = Field(description="the change can be merged as it is")
    notes: list[str] = Field(description="what to change, one point each; empty when approve is true")


review = agent_task(
    "review",
    instructions=(
        "Review the change ${unit}: read its diff and the code it touches. Do not run commands. "
        "When only a test can show whether the change works, ask for the test to be run, and use the answer."
    ),
    output=Review,
    asks=RunTests,
    answers=Outcome,
    table={"max_emitted": 5, "max_turns": 100, "timeout_s": 1800},
)

#: The command that runs tests, in the directory the pipeline's process runs in.
PYTEST = [sys.executable, "-m", "pytest", "-q"]


@python_task
def run_tests(unit: str, tests: str) -> Outcome:
    """The outcome of `tests`; `unit` names the question that asks for them."""
    done = subprocess.run([*PYTEST, "--", tests], capture_output=True, encoding="utf-8", timeout=600)
    return Outcome(passed=done.returncode == 0, output="\n".join(done.stdout.splitlines()[-20:]))


async def review_change(change: str) -> Review:
    """The review of `change`, with the tests it asks for run while it waits."""
    reviewing = review(change)
    async for ask in reviewing:  # begun before this flow call awaits anything
        ask.answer(await run_tests(f"{change}-{ask.number}", ask.question.tests))
    return await reviewing


async def review_all(changes: list[str]) -> dict[str, bool]:
    """Whether each of `changes` can be merged, the changes reviewed at once."""
    reviews = await asyncio.gather(*(review_change(change) for change in changes))
    return {change: r.approve for change, r in zip(changes, reviews, strict=True)}
