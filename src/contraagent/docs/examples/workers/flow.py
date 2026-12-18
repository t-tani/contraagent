"""Two workers on the run's host, for `pipeline.toml`: kinds that can be confined on one, kinds
that cannot on another, each worker as a user of its own.

`review` reads a unit's source and writes what a reader should know: its confinement shows it
`src/` and nothing else, and worker `confined` confines it. `exercise` runs a unit's tests, which make a
user namespace and connect to a service on the host's loopback: a confinement refuses both, so
it has none, and worker `open` runs it as the user `ca-open`, with what that user may reach.

The flow holds some units out of the agents' work, chosen by a seed that only the run's user can
read. `hold_out`, a Python task, reads the seed in the run's own process and returns only the
units held out, so no task's params, no call file and no copy of the working directory holds
the seed. A resume skips `hold_out` and gives the flow its recorded output again, so the flow
takes the same path.
"""

from __future__ import annotations

import asyncio
import random
from pathlib import Path

from pydantic import BaseModel, Field

from contraagent import agent_task, python_task


class Notes(BaseModel):
    notes: list[str] = Field(description="what a reader of the unit's source should know, one point each")


class Outcome(BaseModel):
    passed: bool
    failures: list[str] = Field(description="the name of each test that failed")


review = agent_task(
    "review",
    instructions="Read the unit's source under src/ and write what a reader should know. Change no file.",
    output=Notes,
    table={"max_turns": 30, "timeout_s": 1200},
)
exercise = agent_task(
    "exercise",
    instructions="Run the unit's tests with its test command, and report which tests failed.",
    output=Outcome,
    table={"max_turns": 30, "timeout_s": 1800},
)


#: The seed: a file of the run's user, of mode 0600, outside the working directory.
SEED = Path.home() / ".config" / "sampling" / "seed"


@python_task
def hold_out(unit: str, units: list[str], count: int) -> list[str]:
    """The units held out of the agents' work: `count` of `units`, chosen by the seed. `unit`
    names the choice."""
    seed = int(SEED.read_text(encoding="utf-8"))
    return sorted(random.Random(seed).sample(units, count))


async def check_all(units: list[str], held: int = 1):
    """Review and exercise every unit that is not held out."""
    hidden = set(await hold_out("sample", units, held))
    shown = [u for u in units if u not in hidden]
    await asyncio.gather(*(review(u) for u in shown), *(exercise(u) for u in shown))
