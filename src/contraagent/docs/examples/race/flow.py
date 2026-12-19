"""Two ways to make one fix, raced: the first attempt that ends ok is taken, and the other is
cancelled.

`attempt` makes the fix one way, in a git worktree of its own (`.options(cwd=)`). Its kind
declares `changes`, and two tasks whose `changes` patterns may cover one file never run at
once: in one working directory the two attempts would run one after the other, and not race.
`worktree` makes each worktree, at the commit the repository has checked out; the git tasks
claim `git`, so one runs at a time.

`fastest` reads the results of the attempts through `contraagent.arrivals`, in the order the
attempts end, and takes the first that is ok. Leaving `async with` cancels the other attempt,
called with `.options(cancel_unawaited=True)`, as nothing waits for it any more. `review` then
reviews the fix it took. The run records the order in which the results came: a resume that
skips the attempt that won takes it again, whatever order the attempts end in on the resume,
and skips the review too, whose params are the same. The worktrees stay for a person to look
at; the winner's holds the fix, uncommitted.
"""

from __future__ import annotations

import subprocess
from pathlib import Path

from pydantic import BaseModel, Field

import contraagent
from contraagent import TaskFailed, agent_task, python_task


def git(*args: str, cwd: Path) -> subprocess.CompletedProcess[str]:
    return subprocess.run(["git", *args], cwd=cwd, capture_output=True, encoding="utf-8")


def tree_of(way: str) -> Path:
    """The worktree of one way: beside the repository, outside the run's working directory."""
    repo = Path.cwd()
    return repo.parent / f"{repo.name}.race" / way


@python_task(claims=("git",), on_resume="run_again")
def worktree(unit: str) -> None:
    """Make the worktree of the way `unit` (`tree_of`), at the commit checked out, when it is not
    there."""
    tree, repo = tree_of(unit), Path.cwd()
    if not tree.is_dir():
        git("worktree", "add", "--detach", str(tree), cwd=repo).check_returncode()


class Fix(BaseModel):
    problem: str = Field(description="the problem to fix")
    way: str = Field(description="how to fix it")


class Patch(BaseModel):
    summary: str = Field(description="what the fix changed, in one sentence")
    files: list[str] = Field(description="the files it changed")


class Review(BaseModel):
    approved: bool = Field(description="the fix may be merged as it is")
    note: str = Field(description="what to change first, in one sentence; empty when approved")


attempt = agent_task(
    "attempt",
    params=Fix,
    output=Patch,
    changes=["**", "!.git"],
    instructions="Fix this problem: $problem. Fix it this way: $way. Run the tests until they pass. Leave the change uncommitted.",
    table={"max_turns": 80, "timeout_s": 3600},
)
review = agent_task(
    "review",
    params=Patch,
    output=Review,
    instructions="Review the fix that params.summary describes, in params.files.",
    table={"max_turns": 20, "timeout_s": 900},
)

#: The ways to make the fix, by the name of the unit of their attempt.
WAYS = {
    "minimal": "change as few lines as you can",
    "rewrite": "rewrite the function the problem is in, so that the problem cannot come back",
}


async def fastest(problem: str) -> tuple[Patch, Review] | None:
    """The fix of the first way whose attempt ends ok, with its review; None when every attempt
    failed."""
    for way in WAYS:
        await worktree(way)
    attempts = [attempt.options(cwd=tree_of(way), cancel_unawaited=True)(way, Fix(problem=problem, way=text)) for way, text in WAYS.items()]
    won: tuple[str, Patch] | None = None
    async with contraagent.arrivals(*attempts) as arrived:
        async for _, done in arrived:
            try:
                won = (done.unit, await done)  # the first to end: its output, or TaskFailed
            except TaskFailed:
                continue  # that way failed: wait for the next
            break  # leaving the block cancels the other attempt
    if won is None:
        return None
    way, patch = won
    return patch, await review(way, patch)
