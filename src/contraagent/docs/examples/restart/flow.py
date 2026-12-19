"""A service that a task asks flow code to restart: a local cache server that outlives each launch.

`cache_server` is the service the claim name `cache` stands for: a local HTTP server, in a
process of its own, that serves the files of `cache/`. The run starts it from its own process,
for the first task that claims `cache`, so the server is no process of a launch: it outlives
each launch of the tasks that use it, and the run's end stops it, a failed or interrupted run
included. Its stop reads why it stops (`service_stop_cause`): a restart and an interrupted run
keep the server's log, and the run's end removes it.

`build` is an agent task that claims `cache`. Its coding agent finds the server at
`$CONTRAAGENT_SERVICE_CACHE`. When the server does not answer, the agent asks flow code to
restart it (`asks=RestartCache`) and waits, holding its claim. `build_unit` reads its questions
as they come and answers each with the output of `restart_cache`, a Python task that restarts
the service (`restart_service`) and gives its new address. `restart_cache` claims nothing, for
`build` holds `cache` while it waits. The agent goes on in an answer round, whose
`$CONTRAAGENT_SERVICE_CACHE` holds the new address.

A resume skips a `build` that finished, and the `restart_cache` tasks of its questions with it:
the server is not restarted again.
"""

from __future__ import annotations

import asyncio
import contextlib
import re
import subprocess
import sys
from collections.abc import Generator
from pathlib import Path
from typing import Any

from pydantic import BaseModel, Field

from contraagent import Pipeline, agent_task, python_task, restart_service, service_stop_cause


class RestartCache(BaseModel):
    reason: str = Field(description="what the cache server did wrong: no answer, an error, a file it should hold")


class CacheRestarted(BaseModel):
    address: str = Field(description="where the restarted cache server answers; $CONTRAAGENT_SERVICE_CACHE holds it too")


class Build(BaseModel):
    ok: bool = Field(description="the build passed")
    notes: list[str] = Field(description="what failed, one point each; empty when ok is true")


build = agent_task(
    "build",
    instructions=(
        "Build ${unit}. Fetch the files it depends on from the cache server at $CONTRAAGENT_SERVICE_CACHE "
        "(GET <address>/<file>). When the server does not answer, ask for it to be restarted, and use the "
        "address of the answer from then on."
    ),
    output=Build,
    claims=["cache"],
    asks=RestartCache,
    answers=CacheRestarted,
    table={"max_emitted": 3, "max_turns": 100, "timeout_s": 1800},
)


@python_task
def restart_cache(unit: str) -> CacheRestarted:
    """Restart the cache server, and give its new address; `unit` names the question that asks for it."""
    return CacheRestarted(address=restart_service("cache") or "")


async def build_unit(unit: str) -> Build:
    """The build of `unit`, with the cache server restarted each time the build asks."""
    building = build(unit)
    async for ask in building:  # begun before this flow call awaits anything
        ask.answer(await restart_cache(f"{unit}-{ask.number}"))
    return await building


async def build_all(units: list[str]) -> dict[str, bool]:
    """Whether each of `units` builds, the builds started at once."""
    builds = await asyncio.gather(*(build_unit(unit) for unit in units))
    return {unit: b.ok for unit, b in zip(units, builds, strict=True)}


#: The directory the cache server serves, in the directory the pipeline's process runs in.
CACHE = Path("cache")
#: Where the cache server writes each request it serves, beside `CACHE`.
LOG = Path("cache-server.log")


@contextlib.contextmanager
def cache_server(name: str) -> Generator[str]:
    """The service of the claim name `cache`: a local HTTP server, in a process of its own, that
    serves the files of `CACHE` on a free port and writes each request to `LOG`. It gives its
    address; its stop ends the server and waits until every process of it has ended. Why it
    stops decides what becomes of the log: a restart keeps it, so the restarted server writes
    after the lines of the one that failed; an interrupted run keeps it too, to look into; the
    run's end removes it."""
    CACHE.mkdir(exist_ok=True)
    command = [sys.executable, "-u", "-m", "http.server", "0", "--bind", "127.0.0.1", "--directory", str(CACHE)]
    with LOG.open("ab") as log, subprocess.Popen(command, stdout=subprocess.PIPE, stderr=log, encoding="utf-8") as server:
        try:
            assert server.stdout is not None
            port = re.search(r"port (\d+)", server.stdout.readline())  # "Serving HTTP on 127.0.0.1 port 40123 ..."
            if port is None:
                raise OSError("the cache server did not start")
            yield f"http://127.0.0.1:{port.group(1)}"
        finally:
            server.terminate()
            # Its output ends when its last process has ended, which closes the log too. On Windows,
            # the python.exe of a virtual environment starts the interpreter as a process of its own,
            # which outlives the one that terminate() ends by a moment.
            server.communicate(timeout=10)
    if service_stop_cause() == "run_end":
        LOG.unlink(missing_ok=True)


def pipeline(**options: Any) -> Pipeline:
    return Pipeline(services={"cache": cache_server}, **options)
