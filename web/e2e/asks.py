"""A run whose reviews ask the flow code questions, for the monitor's task page.

    uv run python web/e2e/asks.py    # writes demo-runs/asks in the current directory

It reviews three changes with the `review` kind of the `ask` example (`contraagent docs
tasks`, Questions a task asks flow code) on the stub agent. The review of `cache` asks for
two tests to be run, and the flow code reads its questions and answers each with what a
Python task found; the review of `docs` asks too, but no flow call reads its questions, so
the run answers at once with no value (`no_reader`); the flow call of the review of `api`
opens a reader of its questions but awaits the review first, so once nothing else runs the run answers
with no value (`no_answer`). `hold(path)` keeps the answer to the second question of `cache`
back until `path` exists, so that the run shows a task that waits for an answer.
"""

import asyncio
import time
from pathlib import Path

from contraagent import Pipeline, python_task
from contraagent.config import PipelineConfig
from contraagent.docs.examples.ask.flow import Outcome, Review, RunTests, review
from contraagent.testing import StubAgent, StubLaunch, asks

#: A file whose absence keeps the answer to the second question of `cache` back (`hold`).
HELD: list[Path] = []


@python_task
def check_tests(unit: str, tests: str) -> Outcome:
    """What running `tests` found, as the stub's tests say; `unit` names the question."""
    passed = not tests.endswith("eviction")
    while not passed and HELD and not HELD[0].exists():
        time.sleep(0.2)
    tail = "1 passed in 0.12s" if passed else "FAILED tests/test_cache.py::test_eviction - assert 3 == 2\n1 failed in 0.15s"
    return Outcome(passed=passed, output=tail)


def reviews(launch: StubLaunch) -> object:
    """`cache` asks for two tests, one after the other, and approves when both passed; `docs`
    and `api` ask for one, and write their review whatever the answer."""
    if launch.unit in ("docs", "api"):
        return asks(RunTests(tests=f"tests/test_{launch.unit}.py"), lambda answer: Review(approve=answer is not None, notes=[]))

    def verdict(first: dict | None, second: dict | None) -> Review:
        failed = [o["output"].splitlines()[0] for o in (first, second) if o is not None and not o["passed"]]
        return Review(approve=not failed, notes=failed)

    expiry, eviction = RunTests(tests="tests/test_cache.py::test_expiry"), RunTests(tests="tests/test_cache.py::test_eviction")
    return asks(expiry, lambda first: asks(eviction, lambda second: verdict(first, second)))


async def review_all() -> dict[str, bool]:
    """The review of `cache`, its questions answered as they come; that of `docs`, whose
    questions no flow call reads; and that of `api`, whose flow call awaits it before it reads
    its questions."""

    async def answered(change: str) -> Review:
        reviewing = review(change)
        async for ask in reviewing:
            ask.answer(await check_tests(f"{change}-{ask.number}", ask.question.tests))
        return await reviewing

    async def awaited_first(change: str) -> Review:
        reviewing = review(change)
        aiter(reviewing)  # a reader, open until the flow call ends: the question waits, and the flow call awaits the review first
        return await reviewing

    cache, docs, api = await asyncio.gather(answered("cache"), review("docs"), awaited_first("api"))
    return {"cache": cache.approve, "docs": docs.approve, "api": api.approve}


def hold(path: Path) -> None:
    """Keep the answer to the second question of `cache` back until `path` exists."""
    HELD[:] = [path]


def main(run_id: str = "asks") -> None:
    agent = StubAgent({"review": reviews})
    report = Pipeline(PipelineConfig({}), runs_dir="demo-runs", backends=agent.backends()).run(review_all, run_id=run_id)
    assert report.ok, report.failed


if __name__ == "__main__":
    main()
