"""Random small flows, run as runs over a stub agent, for the trace check of runs
(`tests/lean/run_trace.py`).

A flow is made as data, as `tests/lean/flow_scenarios.py` makes one: steps that call tasks,
await them alone or together, read their emitted rows to their end or leave them early, read
the rows, results and questions of several of them, the outcomes of notices and deadlines through
an `Arrivals`, send them notices, read and
answer their questions, leave them unread or hold them open while the flow awaits the task,
cancel them with a reason (`Pending.cancel`), and run part of the flow in a child flow call. Its
tasks are agent tasks the stub agent plays, which write their output, emit rows, ask questions
and stop to wait for the answers, fail, fail once and are retried, and cost what the script says,
and Python tasks that return, fail, emit rows and read a notice of flow code. A run has a size of
its own, some kinds of it `cancel_unawaited`, and sometimes a run spend cap, under which tasks are
deferred once the run spent it; and it is resumed, with the same cap or a larger one. Some runs
end as an interrupt ends them, while a task the flow cancelled still runs (`pycut`): the resume
records that attempt as the cancel; or while a task that emitted rows still runs, cut in the
middle of its life (`pykill`, `pyfresh`): the resume runs it again, and it goes on from the rows
it carried, or, of a kind declared `on_resume="start_over"`, starts over. `run` runs a scenario; the caller holds the recorder that
notes it.
"""

from __future__ import annotations

import asyncio
import random
from pathlib import Path
from typing import Any

from pydantic import BaseModel

import contraagent
from contraagent import Pipeline, TaskDeferred, TaskFailed, agent_task, python_task
from contraagent.backends import Stop
from contraagent.testing import StubAgent, asks, fails, writes

BUDGET = {"max_turns": 5, "timeout_s": 60}


class Count(BaseModel):
    n: int


class Row(BaseModel):
    i: int


class Question(BaseModel):
    i: int


class Answer(BaseModel):
    i: int


work = agent_task("work", instructions="Work.", output=Count, table={**BUDGET, "max_budget_usd": 0.5})
rows = agent_task("rows", instructions="Emit rows.", output=Count, emits=Row, table={**BUDGET, "max_budget_usd": 0.5})
asking = agent_task("asking", instructions="Ask.", output=Count, asks=Question, answers=Answer, table={**BUDGET, "max_budget_usd": 0.5})


@python_task
def pywork(unit: str, fail: bool = False) -> int:
    if fail:
        raise RuntimeError("the Python task fails")
    return len(unit)


@python_task(emits=Row)
def pyrows(unit: str, count: int = 0, listen: bool = False) -> int:
    """Emit `count` rows; with `listen`, then one row for the first notice it is sent."""
    for i in range(count):
        contraagent.emit(Row(i=i))
    if listen:
        for _ in contraagent.notices():
            contraagent.emit(Row(i=100))
            break
    return count


#: Whether `pycut` ends the run: in the first invocation of a run, not in its resume.
_cutting = [False]


@python_task(emits=Row)
def pycut(unit: str, count: int = 1) -> int:
    """Emit `count` rows, then read its notices until its cancel closes them; then, in the first
    invocation, end the run as an interrupt does, while it still runs: its attempt leaves no row."""
    for i in range(count):
        contraagent.emit(Row(i=i))
    for _ in contraagent.notices():
        pass
    if _cutting[0]:
        raise KeyboardInterrupt
    return count


def _killed(count: int) -> int:
    """Emit the rows of 0 to `count - 1` that `contraagent.emitted()` does not give; in the first
    invocation, then end the run as an interrupt does, while the task runs and no cancel ends it;
    else one row more."""
    for i in range(len(contraagent.emitted()), count):
        contraagent.emit(Row(i=i))
    if _cutting[0]:
        raise KeyboardInterrupt
    contraagent.emit(Row(i=100))
    return len(contraagent.emitted())


@python_task(emits=Row)
def pykill(unit: str, count: int = 1) -> int:
    """`_killed`: a resume goes on from the rows its cut life holds."""
    return _killed(count)


@python_task(emits=Row, on_resume="start_over")
def pyfresh(unit: str, count: int = 1) -> int:
    """`_killed`, of a kind that does not carry: a resume starts it over."""
    return _killed(count)


#: The kinds whose task ends the first invocation of a run as an interrupt does.
CUTTING = ("pycut", "pykill", "pyfresh")


def _reply(script: list[Any]) -> Any:
    """The reply of a task's n-th launch: the script's n-th, its last past its end."""

    def reply(launch: Any) -> Any:
        kind, cost, emitted = script[min(launch.n - 1, len(script) - 1)]
        cap = launch.launch.limits.max_budget_usd
        cost = min(cost, cap) if cap is not None else cost
        made = [Row(i=i) for i in range(emitted)]
        if kind == "fails":
            return fails(Stop.ERROR, emits=made)
        if kind == "api":
            return fails(Stop.API_ERROR)
        if kind == "asks":  # ask `emitted` questions, one after the other, each once answered
            return _asks(0, emitted, cost)
        return writes({"n": 1}, cost_usd=cost, emits=made)

    return reply


def _asks(i: int, count: int, cost: float) -> Any:
    """Ask the questions `i` to `count - 1` in turn, then write."""
    if i >= count:
        return writes({"n": 1}, cost_usd=cost)
    return asks(Question(i=i), lambda answer: _asks(i + 1, count, cost))


def scenario(rng: random.Random) -> dict[str, Any]:
    """A random scenario: the tasks, each with how it ends, and a flow of a few steps over them."""
    tasks: dict[str, dict[str, Any]] = {}

    def task() -> str:
        if tasks and rng.random() < 0.25:
            return rng.choice(list(tasks))
        name = f"t{len(tasks)}"
        kind = rng.choice(["work", "work", "rows", "pywork", "pyrows", "asking"])
        spec: dict[str, Any] = {"kind": kind, "cancel_unawaited": rng.random() < 0.4}
        if kind == "asking":
            spec["script"] = [["asks", 0.25, rng.randint(1, 2)]]
        elif kind in ("work", "rows"):
            script = []
            for _ in range(rng.choice([1, 1, 2])):
                ending = rng.choice(["writes", "writes", "writes", "fails", "api"])
                script.append([ending, rng.choice([0.25, 0.5]), rng.randint(0, 3) if kind == "rows" else 0])
            script.append(["writes", 0.25, rng.randint(0, 2) if kind == "rows" else 0])
            spec["script"] = script
        elif kind == "pywork":
            spec["fail"] = rng.random() < 0.2
        else:
            spec["count"] = rng.randint(0, 3)
            spec["listen"] = rng.random() < 0.3
        tasks[name] = spec
        return name

    def steps(depth: int) -> list[Any]:
        out: list[Any] = []
        for _ in range(rng.randint(1, 4)):
            what = rng.choice(["wait", "wait", "gather", "read", "merge", "notify", "ask", "cancel"] + (["child"] if depth else []))
            if what == "wait":
                out.append(["wait", task()])
            elif what == "gather":
                out.append(["gather", [task() for _ in range(rng.randint(1, 3))]])
            elif what == "read":
                out.append(["read", task(), rng.choice(["all", "all", "break", "close"]), rng.randint(0, 2)])
            elif what == "merge":
                sources = []
                for _ in range(rng.randint(1, 3)):
                    how = rng.choice(["rows", "result", "result", "notice", "asks", "deadline"])
                    # A time box some seconds from now; any other source, of a task.
                    sources.append([how, rng.choice([0.0, 0.05, 0.3]) if how == "deadline" else task()])
                out.append(["merge", sources, rng.choice(["all", "break"]), rng.randint(1, 3)])
            elif what == "notify":
                # A notice with one of two ids or none, of one of two texts, so that an id is sent
                # again with the same text or another; then nothing, or a wait for its outcome.
                ided = rng.choice(["a", "b", None])
                out.append(["notify", task(), f"notice {rng.randint(0, 1)}", ided, rng.choice(["none", "outcome"])])
            elif what == "ask":
                out.append(["ask", task(), rng.choice(["answer", "answer", "unread", "hold"])])
            elif what == "cancel":
                # A cancel of one of two reasons, so that a second cancel of a task gives another;
                # then nothing, or a wait for the task, which gives the cancel.
                out.append(["cancel", task(), rng.choice(["enough", "not needed"]), rng.choice(["none", "wait"])])
            else:
                out.append(["child", steps(depth - 1), rng.random() < 0.8])
        return out

    flow = steps(2)
    if rng.random() < 0.3:  # the flow cancels a task that runs, and the run ends while it still runs
        name = f"t{len(tasks)}"
        tasks[name] = {"kind": "pycut", "cancel_unawaited": False, "count": rng.randint(1, 3)}
        flow.insert(rng.randint(0, len(flow)), ["cut", name, rng.choice(["enough", "not needed"])])
    if rng.random() < 0.3:  # a task that emits rows runs as the run ends, and no cancel ended it
        name = f"t{len(tasks)}"
        tasks[name] = {"kind": rng.choice(["pykill", "pykill", "pyfresh"]), "cancel_unawaited": False, "count": rng.randint(1, 3)}
        flow.insert(rng.randint(0, len(flow)), ["kill", name, rng.choice(["read", "merge", "wait"])])
    capped = rng.random() < 0.4
    return {
        "tasks": tasks,
        "flow": flow,
        "maxConcurrent": rng.randint(1, 4),
        "cap": rng.choice([0.5, 1.0, 1.5]) if capped else None,
        "resumeCap": rng.choice(["same", "more", "none"]),
    }


def _flow(sc: dict[str, Any]) -> Any:
    """The scenario's flow as an async flow function."""
    tasks = sc["tasks"]

    def call(name: str) -> Any:
        spec = tasks[name]
        kind = spec["kind"]
        options = {"cancel_unawaited": True} if spec["cancel_unawaited"] else {}
        if kind == "work":
            return work.options(**options)(name) if options else work(name)
        if kind == "rows":
            return rows.options(**options)(name) if options else rows(name)
        if kind == "asking":
            return asking.options(**options)(name) if options else asking(name)
        if kind == "pywork":
            return pywork.options(**options)(name, fail=spec["fail"]) if options else pywork(name, fail=spec["fail"])
        if kind == "pycut":
            return pycut(name, count=spec["count"])
        if kind in ("pykill", "pyfresh"):
            return (pykill if kind == "pykill" else pyfresh)(name, count=spec["count"])
        return (pyrows.options(**options) if options else pyrows)(name, count=spec["count"], listen=spec["listen"])

    async def run(todo: list[Any], made: dict[str, Any]) -> None:
        children: list[asyncio.Task[None]] = []

        def pending(name: str) -> Any:
            if name not in made:
                made[name] = call(name)
                if tasks[name].get("listen"):  # it waits for a notice: it is sent one at once
                    made[name].notify("go")
            return made[name]

        async def wait(name: str) -> None:
            try:
                await pending(name)
            except (TaskFailed, TaskDeferred):
                pass

        for step in todo:
            what = step[0]
            if what == "wait":
                await wait(step[1])
            elif what == "gather":
                await asyncio.gather(*(wait(n) for n in step[1]))
            elif what == "read":
                p = pending(step[1])
                if tasks[step[1]]["kind"] not in ("rows", "pyrows"):
                    await wait(step[1])
                    continue
                got = 0
                reading = p.emitted()
                async for _ in reading:
                    got += 1
                    if step[2] != "all" and got >= step[3]:
                        break
                if step[2] == "close":
                    await reading.aclose()
            elif what == "merge":
                sources = []
                for how, name in step[1]:
                    if how == "deadline":  # a time box entered and left at once: its deadline arrives all the same
                        async with contraagent.time_box(name) as box:
                            pass
                        sources.append(box)
                        continue
                    p = pending(name)
                    if how == "notice":  # the outcome of a notice it is sent now
                        sources.append(p.notify("merged", id="m"))
                        continue
                    if how == "asks" and tasks[name]["kind"] == "asking":  # its questions, each answered
                        sources.append(p.asks())
                        continue
                    sources.append(p.emitted() if how == "rows" and tasks[name]["kind"] in ("rows", "pyrows") else p)
                try:
                    arrived = contraagent.arrivals(*sources)
                except (ValueError, TypeError):  # a source it cannot take: the flow goes on
                    continue
                got = 0
                async for _, item in arrived:
                    if isinstance(item, contraagent.Ask):
                        try:
                            item.answer(Answer(i=item.question.i))
                        except RuntimeError:  # the run answered it with no value
                            pass
                    got += 1
                    if step[2] == "break" and got >= step[3]:
                        break
                await arrived.aclose()
            elif what == "notify":
                sent = pending(step[1]).notify(step[2], id=step[3] if len(step) > 3 else None)
                if len(step) > 4 and step[4] == "outcome":
                    await sent.outcome()
            elif what == "cancel":
                pending(step[1]).cancel(step[2])
                if step[3] == "wait":
                    await wait(step[1])
            elif what == "cut":
                # Read the task's rows; once it emitted them all, it runs: cancel it, and the
                # first invocation ends. A resume gives the rows, then the cancel.
                p = pending(step[1])
                got = 0
                async for _ in p.emitted():
                    got += 1
                    if got == tasks[step[1]]["count"]:
                        p.cancel(step[2])
                await wait(step[1])
            elif what == "kill":
                # Read the rows of a task the first invocation's end cuts, alone or with its result
                # through an `Arrivals`, or only await it.
                p = pending(step[1])
                if step[2] == "read":
                    async for _ in p.emitted():
                        pass
                elif step[2] == "merge":
                    async with contraagent.arrivals(p.emitted(), p) as arrived:
                        async for _ in arrived:
                            pass
                await wait(step[1])
            elif what == "ask":
                # Read the task's questions and answer each, read none, or hold them open while
                # the flow awaits the task, which waits for the answers (closed with no value).
                p = pending(step[1])
                if tasks[step[1]]["kind"] != "asking" or step[2] == "unread":
                    await wait(step[1])
                    continue
                async with p.asks() as questions:
                    if step[2] == "hold":
                        await wait(step[1])
                    async for ask in questions:
                        try:
                            ask.answer(Answer(i=ask.question.i))
                        except RuntimeError:  # the run answered it with no value
                            pass
                await wait(step[1])
            else:
                child = asyncio.create_task(run(step[1], made))
                if step[2]:
                    children.append(child)
        for child in children:
            await child

    async def flow() -> None:
        made: dict[str, Any] = {}
        await run(sc["flow"], made)

    return flow


def run(sc: dict[str, Any], root: Path) -> None:
    """Run the scenario: once, and then a resume of it."""
    script = {f"{spec['kind']}-{name}": _reply(spec["script"]) for name, spec in sc["tasks"].items() if "script" in spec}
    stub = StubAgent(script, default=writes({"n": 1}, cost_usd=0.25))
    flow = _flow(sc)

    def pipeline(cap: float | None) -> Pipeline:
        return Pipeline(
            {"run": {"max_concurrent": sc["maxConcurrent"], "max_run_spend_usd": cap}},
            backends=stub.backends(),
            runs_dir=root / "runs",
            cwd=root,
            progress=lambda line: None,
        )

    _cutting[0] = True
    try:
        pipeline(sc["cap"]).run(flow, run_id="r")
    except KeyboardInterrupt:
        if not any(spec["kind"] in CUTTING for spec in sc["tasks"].values()):
            raise
    finally:
        _cutting[0] = False
    cap = sc["cap"]
    if cap is not None and sc["resumeCap"] == "more":
        cap += 1.0
    elif sc["resumeCap"] == "none":
        cap = None
    pipeline(cap).run(flow, run_id="r", resume=True)
