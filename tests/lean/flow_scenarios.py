"""Scenarios of the flow driver, played on `FlowDriver` and on the Lean specification.

    uv run python tests/lean/flow_scenarios.py     # rewrites tests/lean/flow_scenarios.jsonl

A scenario is a flow made as data (waits, tasks, `gather`, Tasks awaited or not, Tasks that
are cancelled when one of them fails, failures caught or not; the rows and the questions of a
task read through a reader, `async for item in pending`, to their end, left by a `break`, or
held while the flow call awaits the task, each row starting work of its own and each question
answered once, twice, not at all or once the reading ends, and read in a flow call other than
the one that began the reader, which the driver refuses; notices sent to tasks; the rows,
questions and results of several tasks, the outcomes of notices and deadlines read through an
`Arrivals`, as a race that takes the first result that is ok, as a merge to its end that adds
sources as items come, or as far as a few items and then left, closed by `async with` or at
once, read or closed in another flow call), how its tasks end, how many rows each emits and
after how many of them it asks each question (`emits`, `asks`), how much of that it sends and
when the queue's poll finds it, which tasks start in the invocation, the order in which their
results come and how far the clock moves between two settles (`order`), on a resume the record
of each `Arrivals` (`records`, made by a first invocation of the same flow and followed, cut
short or changed) with the mark of the attempt of each item, the attempt each skipped task
gives (`skipMarks`) and the time of each deadline of the first invocation (`deadlines`), and
the calls that the run of that flow makes on its driver (`ops`), which `scenarios` records by
running it. `lean/Conformance/Flow.lean` has the fields of a call. The
specification is played on the calls. `play` runs the flow again on `FlowDriver`, where no
event loop runs and with a board in the queue's place, checks that it makes the same calls,
and returns what the driver answered each, the tasks it gave the queue, the keys it cancelled,
how each flow call ended; when flow code read through a reader, what each reader gave and
which readers waited before each call; when it read through an `Arrivals`, what each gave, the
rows the driver recorded with their marks, and which `Arrivals` waited before each call; and
when a call was about the questions, the questions that got an answer
(`lake exe contraagent-lean flow`). `tests/lean/flow_scenarios.jsonl` holds scenarios with what
the specification answers for each; `tests/test_lean_scenarios.py` plays them on the code.
"""

from __future__ import annotations

import asyncio
import importlib.util
import json
import random
from datetime import UTC, datetime, timedelta
from pathlib import Path
from typing import Any

from contraagent import Task, TaskDeferred, TaskFailed, TaskResult
from contraagent._internal.dispatch import flow as flow_module
from contraagent._internal.dispatch import result_or_raise
from contraagent._internal.dispatch.flowloop import FlowTask
from contraagent._internal.runs.arrivals import ArrivalItem, ArrivalRow, DeadlineMark, NoticeMark, RecordedArrival, records
from contraagent._internal.runs.notices import Position
from contraagent.engine import FlowDriver

FILE = Path(__file__).with_name("flow_scenarios.jsonl")
#: What `lake exe contraagent-lean` is asked to play.
WHAT = "flow"
#: The scenarios of the committed file: `scenarios(SEED, COUNT)`, then those of `FOUND` (`committed`).
SEED, COUNT = 20261214, 60
#: Scenarios on which a fresh run found the code and the specification to answer apart, each by
#: its seed and its number among the scenarios of that seed. None: the case found last, a key
#: whose skipped result a later task of the key, cancelled, took the place of while an `Arrivals`
#: followed a record of the key, is not among the first 200 scenarios of any of 1000 seeds.
FOUND: tuple[tuple[int, int], ...] = ()


class Board:
    """In the place of the `WorkQueue`: holds the tasks in flight, those of its own from the
    start and those the driver gives it, and the keys the driver cancels. As the queue, it
    refuses a task whose key is in flight, and finishes it as a duplicate key at once. A task
    in flight sends a first part of its life, its rows and questions in their order (`told`, how
    many), and the poll gives the driver some of the rows and some of the questions it did not
    give before (`rows_found`, `asks_found`, how many in all)."""

    #: The run's own time box and the end of its grace window, which the driver caps the boxes of
    #: flow code by: none, as in a run with no deadline.
    time_box = None
    hard_stop_at = None

    def __init__(self, own: list[str], follow_up: Any) -> None:
        self.flying: dict[str, Task] = {key: Task("step", key=key) for key in own}
        self.sent: list[str] = []
        self.cancels: list[str] = []
        self.cancelled: set[str] = set()
        self.between_passes: Any = None
        self.told: dict[str, int] = {}
        self.rows_found: dict[str, int] = {}
        self.asks_found: dict[str, int] = {}
        self._follow_up = follow_up

    def extend(self, tasks: Any) -> None:
        for task in tasks:
            self.sent.append(task.key)
            if task.key in self.flying:
                self._follow_up(TaskResult.duplicate_key(task))
            else:
                self.flying[task.key] = task

    def cancel(self, key: str) -> bool:
        self.cancels.append(key)
        if key in self.flying:
            self.cancelled.add(key)
        return key in self.flying

    def wake(self) -> None:
        return None

    def past_hard_stop(self) -> bool:
        return False


#: The time 0 of the scenarios' clock, which counts whole microseconds from it.
EPOCH = datetime(2026, 1, 1, tzinfo=UTC)


def at(time: int) -> datetime:
    """The scenarios' time `time` as a time of the wall clock."""
    return EPOCH + timedelta(microseconds=time)


def micro(when: datetime) -> int:
    """A time of the wall clock as the scenarios' time."""
    return (when - EPOCH) // timedelta(microseconds=1)


def mark_json(mark: Any) -> Any:
    """A mark as the specification's player reads it: `{"notice": ticket}` and `{"deadline": n}`."""
    if isinstance(mark, NoticeMark):
        return {"notice": mark.ticket}
    if isinstance(mark, DeadlineMark):
        return {"deadline": mark.number}
    return mark


def mark_of(json: Any) -> Any:
    """A mark of a scenario as the code holds it."""
    if isinstance(json, dict) and "notice" in json:
        return NoticeMark(json["notice"])
    if isinstance(json, dict) and "deadline" in json:
        return DeadlineMark(json["deadline"])
    return json


def _item(item: Any, mark: Any = None, *, marked: bool = False) -> dict[str, Any]:
    """An item of a reader or of an `Arrivals` as the specification's player names it: its key
    and its row, and the notice of an outcome, the number of a question and the flow call and the
    number of a deadline, each only for such an item; with `marked`, with the mark of its attempt
    too."""
    notice = {"notice": item.notice} if item.notice is not None else {}
    ask = {"ask": item.ask} if item.ask is not None else {}
    deadline = {"call": item.deadline[0], "deadline": item.deadline[1]} if item.deadline is not None else {}
    return {"key": item.key, "row": item.row, **notice, **ask, **deadline, **({"mark": mark_json(mark)} if marked else {})}


def item_of(spec: dict[str, Any]) -> ArrivalItem:
    """An item of a scenario's record as the code holds it."""
    deadline = (spec.get("call", ""), spec["deadline"]) if spec.get("deadline") is not None else None
    return ArrivalItem(spec["key"], spec["row"], notice=spec.get("notice"), ask=spec.get("ask"), deadline=deadline)


def live_mark(key: str, row: int | None) -> str | int:
    """The mark the scenario's run gives an item of a task that it does not skip: of its result,
    as the id of an attempt; of its rows, as a life. Each key's is its own."""
    number = sum(ord(c) * (i + 1) for i, c in enumerate(key))
    return f"attempt-{number}" if row is None else 1000 + number


class _ScenarioRun(flow_module.NoRun):
    """The run of a scenario: rows named by `Noted._row`, the records and the deadlines the
    scenario gives, the items it records noted in `Noted.recorded`, the marks of
    `Noted._marked`, and the scenario's clock."""

    def __init__(self, driver: Noted, records: dict[tuple[str, int], list[Any]], deadlines: dict[tuple[str, int], datetime]) -> None:
        super().__init__()
        self._driver, self._records, self._deadlines = driver, records, deadlines

    def row_value(self, key: str, number: int, /) -> Any:
        return self._driver._row(key, number)

    def recorded(self, call: str, number: int, /) -> Any:
        return self._records.get((call, number), ())

    def arrival(self, row: Any, /) -> None:
        self._driver.recorded.append(row)

    def mark_of(self, item: Any, /) -> Any:
        return self._driver._marked(item)

    def deadline_time(self, call: str, number: int, /) -> datetime | None:
        return self._deadlines.get((call, number))

    def now(self) -> datetime:
        return at(self._driver.now)


class Noted(FlowDriver):
    """A driver that notes each call made on it (`ops`) and what it answered (`answers`), each
    reader flow code began (`readers`, a reader's id its place), and the rows it records of the
    items its `Arrivals` give (`recorded`)."""

    def __init__(
        self,
        replay: dict[str, int],
        records: dict[tuple[str, int], list[Any]] | None = None,
        skip_marks: dict[str, list[Any]] | None = None,
        deadlines: dict[tuple[str, int], datetime] | None = None,
    ) -> None:
        self.ops: list[dict[str, Any]] = []
        self.answers: list[Any] = []
        self.quiet = False  # inside `_cancel_rest`: its cancels are its own
        self.recorded: list[Any] = []
        self.readers: list[Any] = []
        # The `Arrivals` and the readers that wait before each call, and the marks the run answered in the call.
        self.waits: list[list[int]] = []
        self.reader_waits: list[list[int]] = []
        self.marked: list[dict[str, Any]] = []
        self._skip_marks = skip_marks or {}
        # The scenarios' clock, which the run moves between two settles.
        self.now = 0
        super().__init__(answer=result_or_raise, replay=replay, on_give=self._given)
        self._in_run(_ScenarioRun(self, records or {}, deadlines or {}))

    def waiting(self) -> list[int]:
        """The ids of the `Arrivals` whose flow code waits."""
        return [made._id for made in self._arrivals if made._waits()]

    def readers_waiting(self) -> list[int]:
        """The ids of the readers whose flow code waits."""
        return [number for number, reader in enumerate(self.readers) if reader.waits()]

    def _marked(self, item: Any) -> Any:
        """The mark of an item: of a deadline, its number; of a skipped task's result, the
        attempt the scenario gives, and of its rows and questions, the life; else its own."""
        key, row = item.key, item.row
        life = row is not None or item.ask is not None
        given = self._skip_marks.get(key) if key in self._replay else None
        if item.deadline is not None:
            mark: Any = DeadlineMark(item.deadline[1])
        elif given is not None:
            mark = given[1] if life else given[0]
        else:
            mark = live_mark(key, 0 if life else None)
        number = item.deadline[1] if item.deadline is not None else None
        if not any(m["key"] == key and m["row"] == row and m.get("ask") == item.ask and m.get("deadline") == number for m in self.marked):
            fields = {**({"ask": item.ask} if item.ask is not None else {}), **({"deadline": number} if number is not None else {})}
            self.marked.append({"key": key, "row": row, **fields, "mark": mark_json(mark)})
        return mark

    def note(
        self, op: str, answer: Any = None, before: list[int] | None = None, readers_before: list[int] | None = None, **fields: Any
    ) -> int:
        call = self.current
        blank = {"parent": None, "call": call.id if call is not None else None, "key": "", "cancelUnawaited": False}
        self.ops.append({"op": op, **blank, "stop": "", "how": "", "flag": False, **fields})
        self.answers.append(answer)
        self.waits.append(self.waiting() if before is None else before)
        self.reader_waits.append(self.readers_waiting() if readers_before is None else readers_before)
        return len(self.answers) - 1

    def _row(self, key: str, number: int) -> str:
        """A row names its task and its number: work that a row starts is named after it."""
        return f"{key}.{number}"

    def _given(self, result: TaskResult) -> None:
        self.note("give", result.task.key, call=None)

    def _give_item(self, key: str, ask: int | None) -> None:
        self.note("give", key, call=None)
        super()._give_item(key, ask)

    def _emitted(self, key: str) -> None:
        self.note("emitted", call=None, key=key)
        super()._emitted(key)

    def read(self, item: Any) -> Any:
        task = self._waits_for(item)
        at = self.note("read", key=task.key)
        reader = super().read(item)
        self.answers[at] = len(self.readers)
        self.readers.append(reader)
        return reader

    def _next_item(self, reader: Any) -> Any:
        before, readers_before = self.waiting(), self.readers_waiting()
        number = self.readers.index(reader)
        try:
            got = super()._next_item(reader)
        except RuntimeError:  # asked in a flow call other than the one that began `reader`
            self.note("nextItem", "refused", before, readers_before, reader=number)
            raise
        answer = "ended" if got is None else "waits" if isinstance(got, asyncio.Future) else _item(got)
        self.note("nextItem", answer, before, readers_before, reader=number)
        return got

    def _started(self, key: str) -> None:
        self.note("started", call=None, key=key)
        super()._started(key)

    def _asked(self, key: str) -> bool:
        at = self.note("asked", call=None, key=key)
        unread = super()._asked(key)
        self.answers[at] = unread
        return unread

    def _answer_question(self, key: str, number: int, answer: Any) -> None:
        at = self.note("answer", False, key=key, question=number)
        super()._answer_question(key, number, answer)
        self.answers[at] = True

    def _waits_for_tasks(self) -> bool:
        at = self.note("waitsForTasks", call=None, flag=bool(self._loop.ready()))
        quiet = super()._waits_for_tasks()
        self.answers[at] = quiet
        return quiet

    def _closed(self, key: str, number: int) -> None:
        # The run's close answers as flow code does (`FlowDriverState.answer`).
        accepted = number < self._asks_given_of(key) and (key, number) not in self._answered
        self.note("answer", accepted, call=None, key=key, question=number)
        super()._closed(key, number)

    def notify(self, task: Task, text: str, id: str | None = None) -> Any:
        at = self.note("notify", key=task.key)
        sent = super().notify(task, text, id)
        assert isinstance(sent._id, Position)
        self.answers[at] = sent._id.number
        return sent

    def _source(self, source: Any) -> dict[str, Any]:
        if isinstance(source, flow_module.SentNotice):
            return {"outcome": source.key, "place": source._place}
        if isinstance(source, flow_module.TimeBox):
            return {"deadline": source._call_id, "place": source._number}
        return {"task": self._waits_for(source).key}

    def _fix(self, box: Any, call: Any, within: Any, outer: Any) -> None:
        """Flow code enters a time box: the driver's `deadline`, with the box's deadline, whether
        no record held it (`fresh`), and its number as the answer."""
        fresh = self._run.deadline_time(call.id, len(call._deadlines)) is None
        place = self.note("deadline", None, flag=fresh)
        super()._fix(box, call, within, outer)
        self.answers[place] = box._number
        self.ops[place]["time"] = micro(box.deadline)

    def _tick(self) -> bool:
        self.note("tick", call=None, time=self.now)
        return super()._tick()

    def _due_recorded(self) -> bool:
        self.note("dueRecorded", call=None)
        return super()._due_recorded()

    def arrivals(self, *sources: Any) -> Any:
        call = self.current
        number = len(call._arrivals) if call is not None else 0
        record = self._run.recorded(call.id, number) if call is not None else []
        spec = [self._source(source) for source in sources]
        oracle = [_item(item, mark, marked=True) for item, mark in record]
        at = self.note("arrivals", len(self._arrivals), sources=spec, oracle=oracle)
        try:
            return super().arrivals(*sources)
        finally:
            assert self._arrivals[-1]._id == self.answers[at]

    def _add_source(self, made: Any, source: Any) -> None:
        self.note("addSource", arrivals=made._id, source=self._source(source))
        super()._add_source(made, source)

    def _next_arrival(self, made: Any) -> Any:
        before, readers_before = self.waiting(), self.readers_waiting()
        self.marked = []
        try:
            got = super()._next_arrival(made)
        except RuntimeError:  # asked in a flow call other than the one that created `made`
            self.note("nextArrival", "refused", before, readers_before, arrivals=made._id, marks=[])
            raise
        answer = "ended" if got is None else "waits" if isinstance(got, asyncio.Future) else _item(made._taken[-1])
        self.note("nextArrival", answer, before, readers_before, arrivals=made._id, marks=self.marked)
        return got

    def _close_arrivals(self, made: Any) -> None:
        self.note("closeArrivals", arrivals=made._id)
        super()._close_arrivals(made)

    def _make_task(self, coro: Any, *, name: str | None = None, context: Any = None) -> Any:
        before, readers_before = self.waiting(), self.readers_waiting()
        task = super()._make_task(coro, name=name, context=context)
        made = self._made
        assert made is not None
        self.note("create", made.id, before, readers_before, call=None, parent=made.parent.id if made.parent is not None else None)
        return task

    def add(self, task: Task) -> None:
        self.note("add", key=task.key, cancelUnawaited=task.cancel_unawaited)
        super().add(task)

    def _waiting(self, item: Any) -> Any:
        task = self._waits_for(item)
        self.note("wait", task.key in self.done, key=task.key)
        return (yield from super()._waiting(item))

    def _follow_up(self, result: TaskResult, emitted: int = 0, asks_after: Any = ()) -> list[Task]:
        counts = {**({"emitted": emitted} if emitted else {}), **({"asks": list(asks_after)} if asks_after else {})}
        self.note("result", call=None, key=result.task.key, stop=result.stop, **counts)
        return super()._follow_up(result, emitted, asks_after)

    def _task_done(self, call: Any, task: Any) -> None:
        if call.state != "running":
            return super()._task_done(call, task)
        how = "cancelled" if task.cancelled() else "raised" if task.exception() is not None else "returned"
        at = self.note("ended", call=call.id, how=how)
        super()._task_done(call, task)
        self.answers[at] = call.state
        return None

    def _close_stuck(self) -> bool:
        at = self.note("closeStuck", call=None, flag=bool(self._loop.ready()))
        closed = super()._close_stuck()
        self.answers[at] = closed
        return closed

    def _end_stuck(self) -> None:
        self.note("endStuck", call=None, flag=bool(self._loop.ready()))
        super()._end_stuck()

    def _cancel_rest(self) -> None:
        self.note("cancelRest", call=None)
        self.quiet = True
        try:
            super()._cancel_rest()
        finally:
            self.quiet = False

    def _close_rest(self) -> None:
        self.note("closeRest", call=None)
        super()._close_rest()

    def attach(self, queue: Any) -> None:
        self.note("attach", call=None)
        super().attach(queue)


def life(rows: int, asks: list[int]) -> list[bool]:
    """The life of a task that emits `rows` rows and asks a question at each position of `asks`,
    after that many rows: its rows (False) and its questions (True) in the order it sends them."""
    return [question for row in range(rows + 1) for question in [*([True] * asks.count(row)), *([False] if row < rows else [])]]


def positions(lived: list[bool]) -> list[int]:
    """For each question of a life, as `life` gives it, how many rows came before it: what the
    result passes (`asks_after`)."""
    return [lived[:place].count(False) for place, question in enumerate(lived) if question]


def _run(scenario: dict[str, Any]) -> tuple[list[dict[str, Any]], dict[str, Any]]:
    """Run the scenario's flow on a driver: the calls made on it, and what it showed."""
    given = scenario.get("records", [])
    records = {
        (call, number): [RecordedArrival(item_of(item), mark_of(item.get("mark"))) for item in items] for call, number, items in given
    }
    deadlines = {(call, number): at(time) for call, number, time in scenario.get("deadlines", [])}
    skip_marks = {key: marks for key, *marks in scenario.get("skipMarks", [])}
    driver = Noted(dict(scenario["replay"]), records, skip_marks, deadlines)
    board = Board([key for key, _ in scenario["own"]], driver.follow_up)
    stops: dict[str, str] = dict(scenario["own"])  # a key of the queue's own ends as the queue says
    emits: dict[str, int] = dict(scenario["emits"])  # how many rows the task of a key emits in its life
    asks: dict[str, list[int]] = dict(scenario.get("asks", []))  # the positions of the questions it asks
    lives = {key: life(emits.get(key, 0), asks.get(key, [])) for key in {*emits, *asks}}

    class Told(FlowTask):  # pyright: ignore[reportMissingTypeArgument]
        """A flow call's Task that tells when it is cancelled."""

        def cancel(self, msg: Any = None) -> bool:
            if not self.done() and not driver.quiet:
                call = next((c for c in driver.calls.values() if c.task is self), None)
                if call is not None:
                    driver.note("cancelled", call=call.id)
            return super().cancel(msg)

    def task(key: str, stop: str, cancel_unawaited: bool) -> Task:
        stops.setdefault(key, stop)  # a key that two steps name ends as the first says
        return Task("step", key=key, cancel_unawaited=cancel_unawaited)

    async def lend(reader: Any) -> None:
        """Flow code in a flow call other than the one that began `reader`: it asks it for its
        next item, which the driver refuses."""
        try:
            await anext(reader)
        except RuntimeError:
            pass

    def respond(ask: Any, how: str) -> None:
        """Answer `ask` as `how` says: once (`each`), twice, the second refused (`twice`), or not."""
        if how in ("each", "twice"):
            try:
                ask.answer(ask.question)
            except RuntimeError:  # the run answered it already, with no value
                pass
        if how == "twice":
            try:
                ask.answer(ask.question)
            except RuntimeError:
                pass

    async def read(step: list[Any]) -> None:
        """Read the rows and the questions of a task through a reader (`async for item in
        pending`), the task created first when `added`: to their end (`all`); as far as `count`
        items, then left by a `break` (`break`), the reader open until its flow call ends; or held
        while the flow call awaits the task, and read after its result (`hold`), the wait that a
        task which waits for the flow call's answer would stall. Each row starts work named after
        it: a wait, a task created, or a Task that waits, awaited once the items are read. Each
        question is answered as `how` says (`respond`), or all of them once the reading ends
        (`after`). With an eleventh item (`ask`), a Task of its own, created first and awaited with
        those, asks the reader for its next item (`lend`)."""
        _, key, stop, cancel_unawaited, added, mode, count, action, row_stop, how, *lent = step
        made = task(key, stop, cancel_unawaited)
        if added:
            driver.add(made)
        reader = driver.read(made)
        children: list[asyncio.Task[None]] = [asyncio.create_task(lend(reader)) for _ in lent]
        later: list[Any] = []
        if mode == "hold":
            try:
                await driver.wait(made)
            except (TaskFailed, TaskDeferred):
                pass
        if mode != "break" or count > 0:
            taken = 0
            async for item in reader:
                if isinstance(item, flow_module.Ask):
                    later.append(item)
                    respond(item, "none" if how == "after" else how)
                elif action == "wait":
                    await driver.wait(task(item, row_stop, cancel_unawaited))
                elif action == "add":
                    driver.add(task(item, row_stop, cancel_unawaited))
                elif action == "task":
                    children.append(asyncio.create_task(run([["wait", item, row_stop, cancel_unawaited]])))
                taken += 1
                if mode == "break" and taken >= count:
                    break
        if how == "after":
            for ask in later:
                respond(ask, "each")
        for child in children:
            await child

    async def borrow(arrived: Any, close: bool) -> None:
        """Flow code in a flow call other than the one that created `arrived`: it asks it for its
        next item, which the driver refuses, and then closes it when `close`."""
        try:
            await anext(arrived)
        except RuntimeError:
            pass
        if close:
            await arrived.aclose()

    async def merge(step: list[Any]) -> None:
        """Read the items of several sources through an `Arrivals`: each source a task (`task`),
        whose items are its rows and its questions, then its result; the outcome of a notice the
        flow call sends a task (`notice`), each task created first when `added`; or a deadline that
        the flow call makes, some microseconds from now (`deadline`). `mode`: read to the end
        (`all`); a race that returns at the first result that is ok, in `async with` (`first`); as
        far as `count` items, then left by a `break` (`break`), closed by `async with` (`with`) or at
        once (`close`). Each row starts work: none, a new task named after it as a source (`add`),
        or a notice the flow call sends the row's task, its outcome a source (`notice`); each result
        is awaited (`wait`) in the modes that do not race; each question is answered. With a
        seventh item (`ask` or `close`), a Task of its own asks the `Arrivals` for an item
        (`borrow`), and closes it when `close`."""
        _, sources, mode, count, action, row_stop, *lent = step
        given: list[Any] = []
        for source in sources:
            if source[0] == "deadline":
                box = flow_module.time_box(source[1] / 1_000_000)
                async with box:  # entered and left at once: its deadline arrives all the same
                    pass
                given.append(box)
                continue

            kind, key, stop, cancel_unawaited, added = source
            made = task(key, stop, cancel_unawaited)
            if added:
                driver.add(made)
            given.append(driver.notify(made, "a notice") if kind == "notice" else made)
        try:
            arrived = driver.arrivals(*given)
        except ValueError:  # a source it cannot take: the flow code goes on without it
            return
        children: list[asyncio.Task[None]] = [asyncio.create_task(borrow(arrived, how == "close")) for how in lent]

        async def take() -> None:
            taken = 0
            async for source, item in arrived:
                result, row = isinstance(item, Task), isinstance(item, str)
                if isinstance(item, flow_module.Ask):
                    respond(item, "each")
                if mode == "first" and result:
                    try:
                        await driver.wait(item)
                    except (TaskFailed, TaskDeferred):
                        continue
                    return
                if action == "wait" and result:
                    try:
                        await driver.wait(item)
                    except (TaskFailed, TaskDeferred):
                        pass
                elif action == "add" and row:
                    arrived.add(task(item, row_stop, True))
                elif action == "notice" and row:
                    arrived.add(driver.notify(source, "a row came"))
                taken += 1
                if mode in ("break", "with", "close") and taken >= count:
                    break

        if mode in ("first", "with"):
            async with arrived:
                await take()
        else:
            await take()
            if mode == "close":
                await arrived.aclose()
        for child in children:
            await child

    async def run(todo: list[Any]) -> None:
        waiting: list[asyncio.Task[None]] = []
        for step in todo:
            name = step[0]
            if name == "read":
                await read(step)
            elif name == "merge":
                await merge(step)
            elif name == "notify":
                for _ in range(step[2]):
                    driver.notify(task(step[1], "completed", False), "a notice")
            elif name == "wait":
                await driver.wait(task(step[1], step[2], step[3]))
            elif name == "add":
                driver.add(task(step[1], step[2], step[3]))
            elif name == "gather":
                # An item is one wait, or a flow of its own (also one of no step).
                items = [driver.wait(task(item[1], item[2], item[3])) if item and item[0] == "wait" else run(item) for item in step[1]]
                await asyncio.gather(*items, return_exceptions=step[2])
            elif name == "task":
                child = asyncio.create_task(run(step[1]))
                if step[2]:
                    waiting.append(child)
            elif name == "group":
                # As a `TaskGroup`: when one fails, the others are cancelled. A `TaskGroup` cancels
                # them in the order of a set, which changes from run to run; here, of their creation.
                group = [asyncio.create_task(run(item)) for item in step[1]]
                try:
                    await asyncio.gather(*group)
                except (Exception, asyncio.CancelledError):  # not GeneratorExit: a coroutine closed waits no more
                    for other in group:
                        other.cancel()
                    await asyncio.gather(*group, return_exceptions=True)
                    raise
            elif name == "catch":
                try:
                    await run(step[1])
                except* (TaskFailed, TaskDeferred):
                    pass
            elif name == "keep":  # flow code that goes on when it is cancelled
                try:
                    await run(step[1])
                except asyncio.CancelledError:
                    pass
            elif name == "fail":  # flow code that fails by itself
                raise RuntimeError("the flow code failed")
            else:  # a wait that nothing answers
                await asyncio.Event().wait()
        for child in waiting:
            await child

    rng = random.Random(scenario["order"])
    real = flow_module.FlowTask
    flow_module.FlowTask = Told  # pyright: ignore[reportAttributeAccessIssue]
    try:
        with driver.driving():
            driver.start(run(scenario["flow"]))
            if scenario["lateAttach"]:
                driver.settle_here()
            driver.attach(board)
            while True:
                driver.settle_here()
                waits = list(board.flying)
                if not waits:
                    if not (driver.alive() and driver._deadline_pending()):
                        break
                    # Only a deadline may answer a flow call: the clock moves to the first, as the
                    # queue waits for it.
                    driver.now = max(
                        driver.now,
                        min(micro(d.deadline) for d in driver._deadlines if d.deadline is not None and d._item not in driver._gave),
                    )
                    continue
                driver.now += rng.choice([0, 0, 100_000, 400_000, 1_000_000])  # the clock moves between two settles
                for key in waits:  # some tasks start, and a task that runs writes rows, which the poll finds
                    if key not in driver._replay and key not in driver._started_keys and rng.random() < 0.5:
                        driver._started(key)
                    if key in lives and key not in driver._replay:
                        # It sends some more of its life; the poll finds some of the rows and some
                        # of the questions it did not find before, and tells the driver of them in
                        # the order the task sent them.
                        told = board.told.get(key, 0)
                        board.told[key] = told + rng.randint(0, len(lives[key]) - told)
                        sent = lives[key][: board.told[key]]
                        rows_from, asks_from = board.rows_found.get(key, 0), board.asks_found.get(key, 0)
                        board.rows_found[key] = rows_from + rng.randint(0, sent.count(False) - rows_from)
                        board.asks_found[key] = asks_from + rng.randint(0, sent.count(True) - asks_from)
                        for place, question in enumerate(sent):
                            number = sent[:place].count(question)
                            if question and asks_from <= number < board.asks_found[key]:
                                driver._asked(key)
                            elif not question and rows_from <= number < board.rows_found[key]:
                                driver._emitted(key)
                if asks and driver._waits_for_tasks():  # the run's close may answer a question with no value
                    given = [(key, n) for key in sorted(asks) for n in range(driver._asks_given_of(key))]
                    given = [question for question in given if question not in driver._answered]
                    if given and rng.random() < 0.5:
                        driver._closed(*rng.choice(given))
                rng.shuffle(waits)
                for key in waits[: rng.randint(1, len(waits))]:
                    flown = board.flying.pop(key)
                    stop = "skipped" if key in driver._replay else stops[key]
                    if key in board.cancelled:
                        board.cancelled.discard(key)
                        stop = "cancelled"
                    # A skipped task's rows and questions are those of its recorded life; a live
                    # one's, those it sent.
                    lived = lives.get(key, [])
                    if stop != "skipped":
                        lived = lived[: board.told.get(key, 0)]
                    result = TaskResult(task=flown, ok=stop in ("completed", "skipped"), stop=stop)
                    driver._follow_up(result, lived.count(False), positions(lived))
            driver.finish_here()
    finally:
        flow_module.FlowTask = real  # pyright: ignore[reportAttributeAccessIssue]
    # Copies: flow code that outlives the run (a Task that went on after every cancellation)
    # is closed when the collector frees it, whenever that is, and must not change the record.
    shown = {
        "answers": list(driver.answers),
        "sent": list(board.sent),
        "cancels": list(board.cancels),
        "states": [[call.id, call.state] for call in driver.calls.values()],
        "running": driver._running,
    }
    if driver.readers:
        shown["readers"] = [
            [number, reader.key, [_item(item) for item in driver._items.get(reader.key, [])[: reader.taken]], reader.state]
            for number, reader in enumerate(driver.readers)
        ]
        shown["readerWaits"] = [*driver.reader_waits, driver.readers_waiting()]
    if driver._arrivals:
        shown["arrivals"] = [
            [made._id, made._call.id, made._number, [_item(item) for item in made._taken], made._follows, made.state]
            for made in driver._arrivals
        ]
        shown["arrivalRows"] = [[row.call, row.arrivals, row.place, _item(row.item), mark_json(row.mark)] for row in driver.recorded]
        shown["waits"] = [*driver.waits, driver.waiting()]
    if any(op["op"] in ("asked", "answer", "waitsForTasks") for op in driver.ops):
        shown["answered"] = [[key, number] for key, number in driver._answered]
    return list(driver.ops), shown


def play(scenario: dict[str, Any]) -> dict[str, Any]:
    """Run the scenario's flow on a `FlowDriver`: what the driver answered each call, the
    tasks it gave the queue, the keys it cancelled, how each flow call ended, what each reader
    and each `Arrivals` gave and which of them waited, and the questions that got an answer. The
    calls are those of the scenario: the same flow makes the same calls in every run."""
    ops, shown = _run(scenario)
    assert ops == scenario["ops"], "the flow made other calls on its driver than the scenario's"
    return shown


def _steps(rng: random.Random, names: Any, used: list[str], depth: int, busy: bool) -> list[Any]:
    """A random flow as data: a list of steps, each a list named by its first item. A step
    names a new task, or one that an earlier step named. `busy`: more of its tasks are
    `cancel_unawaited`, fail and are named again, and more of its steps create tasks and Tasks."""

    def name() -> str:
        if used and rng.random() < (0.5 if busy else 0.25):
            return rng.choice(used)
        used.append(next(names))
        return used[-1]

    def below() -> list[Any]:
        return _steps(rng, names, used, depth - 1, busy)

    made: list[Any] = []
    kinds = ["wait", "wait", "add", "read", "read", "merge", "notify"]
    if depth:
        kinds = ["wait", "wait", "wait", "gather", "task", "group", "catch", "add", "keep", "never", "fail", "read", "read", "merge"]
        kinds += ["read", "notify"]
        if busy:
            kinds += ["add", "add", "group", "task", "keep", "read", "merge", "read"]
    for _ in range(rng.randint(1, 4)):
        kind = rng.choice(kinds)
        stop = rng.choices(["completed", "error", "deferred"], [55, 25, 20] if busy else [75, 15, 10])[0]
        cancel_unawaited = rng.random() < (0.9 if busy else 0.5)
        if kind in ("wait", "add"):
            made.append([kind, name(), stop, cancel_unawaited])
        elif kind == "read":
            # Read the rows and the questions of a task through a reader, the task created first or
            # not; to their end, as far as a few items and then left, or held while the flow call
            # awaits the task; each row starting nothing, a wait, a task or a Task, which ends well
            # or fails; each question answered once, twice, not at all, or once the reading ends.
            mode = rng.choices(["all", "break", "hold"], [40, 40, 20])[0]
            action = rng.choice(["none", "none", "wait", "add", "task"])
            row_stop = rng.choices(["completed", "error"], [85, 15])[0]
            how = rng.choice(["each", "each", "none", "twice", "after"])
            lent = ["ask"] if rng.random() < 0.08 else []
            added = rng.random() < 0.7
            made.append(["read", name(), stop, cancel_unawaited, added, mode, rng.randint(0, 3), action, row_stop, how, *lent])
        elif kind == "notify":
            # Send a task a notice, or two, which the flow call numbers.
            made.append(["notify", name(), rng.randint(1, 2)])
        elif kind == "merge":
            # Read the rows, questions and results of a few tasks, the outcomes of notices and
            # deadlines through an `Arrivals`, to the end, as a race, or as far as a few items;
            # each item starting nothing, a wait or a new source.
            sources: list[Any] = []
            for _ in range(rng.randint(1, 3)):
                which = rng.choices(["task", "deadline", "notice"], [7, 2, 1])[0]
                if which == "deadline":
                    sources.append(["deadline", rng.choice([0, 200_000, 500_000, 1_500_000, 3_000_000])])
                else:
                    sources.append([which, name(), rng.choice([stop, "completed"]), cancel_unawaited, rng.random() < 0.7])
            mode = rng.choice(["all", "first", "break", "with", "close"])
            action = rng.choices(["none", "wait", "add", "notice"], [40, 20, 30, 10])[0]
            row_stop = rng.choices(["completed", "error"], [85, 15])[0]
            lent = [rng.choice(["ask", "close"])] if rng.random() < 0.1 else []
            made.append(["merge", sources, mode, rng.randint(0, 3), action, row_stop, *lent])
        elif kind == "gather":
            items = [below() if rng.random() < 0.5 else ["wait", name(), stop, cancel_unawaited] for _ in range(rng.randint(1, 3))]
            made.append(["gather", items, rng.random() < 0.3])
        elif kind == "task":
            made.append(["task", below(), rng.random() < 0.7])
        elif kind == "group":
            made.append(["group", [below() for _ in range(rng.randint(1, 3))]])
        elif kind in ("never", "fail"):
            if rng.random() < 0.3:  # rare: it stops the flow call, until the driver closes it or at once
                made.append([kind])
        else:
            made.append([kind, below()])
    return made


def scenario(rng: random.Random) -> dict[str, Any]:
    """A random scenario: a flow of a few levels whose tasks end well, fail or are deferred,
    some of them `cancel_unawaited`, some named by more than one step, some skipped on a resume,
    some the queue's own from the start, some emitting rows that flow code reads, some asking
    questions that flow code reads with the rows and answers, or that the driver answers itself,
    some sent notices; with waits that nothing answers, flow code that fails by itself and flow
    code that goes on when it is cancelled, to wait again or to create a task; with the calls
    its run makes."""
    count = [0]

    def names() -> Any:
        while True:
            count[0] += 1
            yield f"t{count[0] - 1}"

    source = names()
    flow = _steps(rng, source, [], 3, rng.random() < 0.4)
    # What random steps seldom reach, begun by a Task of its own that the flow does not await.
    opening = rng.random()
    if opening < 0.1:
        # A `cancel_unawaited` task whose creator is cancelled at once: before the queue is attached,
        # when it is attached late.
        early = [["add", next(source), "completed", True], ["never"]]
        flow = [["task", [["group", [early, [["fail"]]]]], False], *flow]
    elif opening < 0.2:
        # Flow code that goes on when the driver closes it: it waits again for what nothing
        # answers, and is ended; or it creates a task, and gets the task's answer; or it
        # creates a Task that waits for what nothing answers, which the next settle closes.
        again = rng.choice(
            [
                [["never"]],
                [["wait", next(source), "completed", False], ["never"]],
                [["task", [["never"]], False], ["never"]],
            ]
        )
        flow = [["task", [["keep", [["never"]]], *again], False], *flow]
    elif opening < 0.4:
        # A `cancel_unawaited` task whose creator is cancelled while another flow call waits for it,
        # which is cancelled later, when the results come in that order.
        key, first, second = next(source), next(source), next(source)
        creator = [["add", key, "completed", True], ["never"]]
        waiter = [["wait", key, "completed", True]]
        flow = [
            ["task", [["catch", [["group", [creator, [["wait", first, "error", False]]]]]]], False],
            ["task", [["catch", [["group", [waiter, [["wait", second, "error", False]]]]]]], False],
            *flow,
        ]
    elif opening < 0.55:
        # A `cancel_unawaited` task whose items its creator reads, to their end or as far as a few,
        # in a flow call that is closed as its sibling fails, while another flow call reads them
        # too, or waits for the task, or neither: the reader closes as its flow call ends, and the
        # task is cancelled only when no flow call waits for it any more.
        key, fails = next(source), next(source)
        other = rng.choice(
            [
                [],
                [["wait", key, "completed", True]],
                [["read", key, "completed", True, False, "all", 0, "none", "completed", "each"]],
                [["read", key, "completed", True, False, "break", 2, "none", "completed", "each"]],
            ]
        )
        reader = [["read", key, "completed", True, True, rng.choice(["all", "break"]), rng.randint(0, 2), "task", "completed", "each"]]
        closing = [["catch", [["group", [reader, [["wait", fails, rng.choice(["completed", "error"]), False]]]]]]]
        flow = [["gather", [other, closing], True], *flow] if other else [*closing, *flow]
    elif opening < 0.65:
        # Rows read to their end in a flow call whose sibling fails, so that it is cancelled
        # while it waits for an item; and a task created per row, which a closed flow call
        # created.
        key, fails = next(source), next(source)
        reader = [["read", key, "completed", True, True, "all", 0, "add", "completed", "each"]]
        flow = [["task", [["catch", [["group", [reader, [["wait", fails, "error", False]]]]]]], False], *flow]
    elif opening < 0.75:
        # A `cancel_unawaited` task whose creator is cancelled while another flow call reads its
        # items: the task is cancelled once that flow call is closed, not when it leaves them by a
        # `break` and returns.
        key, first = next(source), next(source)
        creator = [["add", key, "completed", True], ["never"]]
        mode = rng.choice(["all", "break"])
        reader = [["read", key, "completed", True, False, mode, rng.randint(0, 2), "none", "completed", "each"]]
        flow = [
            ["task", [["catch", [["group", [creator, [["wait", first, "error", False]]]]]]], False],
            ["task", [["catch", [["group", [reader, [["wait", next(source), rng.choice(["completed", "error"]), False]]]]]]], False],
            *flow,
        ]
    elif opening < 0.85:
        # Items read once the task's result was given, or by a second reader once the first got
        # some: each item given before comes at once, then the end.
        key = next(source)
        first = ["read", key, "completed", False, True, rng.choice(["all", "break"]), 1, "wait", "completed", "each"]
        later = ["read", key, "completed", False, False, "all", 0, "none", "completed", "each"]
        flow = [["wait", key, "completed", False], later, *flow] if rng.random() < 0.5 else [first, later, *flow]
    elif opening < 0.92:
        # A reader that a Task of its flow call asks for its next item, in a flow call other than
        # the one that began it: the driver refuses it, whatever the reader's state; a read of it
        # that waits then ends.
        key = next(source)
        mode = rng.choice(["all", "break"])
        reader = ["read", key, "completed", True, rng.random() < 0.7, mode, rng.randint(0, 2), "none", "completed", "each", "ask"]
        flow = [reader, *flow] if rng.random() < 0.5 else [["wait", key, "completed", True], reader, *flow]
    # A flow whose only flow calls await the tasks whose questions they hold open and do not read
    # (A→B→A): once every task still to give its result waits for answers, the driver closes
    # their questions, before it closes any flow call.
    holding: list[str] = []
    if rng.random() < 0.15:
        holding = [next(source) for _ in range(rng.randint(1, 2))]
        hold = [[["read", key, "completed", False, True, "hold", 0, "none", "completed", rng.choice(["each", "none"])]] for key in holding]
        flow = [["gather", hold, False]]
    # What random merges seldom reach, begun before the rest of the flow.
    merging = rng.random()
    if merging < 0.15:
        # A race of two `cancel_unawaited` tasks: the first result that is ok wins, and leaving the
        # `async with` cancels the other.
        race = [["task", next(source), rng.choice(["completed", "completed", "error"]), True, True] for _ in range(2)]
        flow = [["merge", race, "first", 0, "none", "completed"], *flow]
    elif merging < 0.3:
        # The items of a few tasks, each row adding a task of its own as a source.
        tasks = [["task", next(source), "completed", True, True] for _ in range(rng.randint(1, 3))]
        flow = [["merge", tasks, rng.choice(["all", "with"]), rng.randint(1, 4), "add", rng.choice(["completed", "error"])], *flow]
    elif merging < 0.4:
        # A merge that a Task of its own asks for an item, which the driver refuses, and closes or not.
        both = [["task", next(source), "completed", True, True], ["task", next(source), "completed", True, True]]
        flow = [["merge", both, rng.choice(["all", "break", "with"]), 1, "none", "completed", rng.choice(["ask", "close"])], *flow]
    elif merging < 0.55:
        # A task's items against a deadline, to the end or as a race: on a resume that follows the
        # record, the deadline comes at its recorded place, by the clock or by the record.
        work = ["task", next(source), rng.choice(["completed", "error"]), True, True]
        limit = ["deadline", rng.choice([0, 300_000, 1_000_000, 2_000_000])]
        pair = [work, limit] if rng.random() < 0.5 else [limit, work]
        flow = [["merge", pair, rng.choice(["all", "first", "break"]), 1, "none", "completed"], *flow]
    elif merging < 0.62:
        # The outcome of a notice the flow call sends a task, with the task's items and a deadline,
        # as far as a few items or as a race: no run decides the outcome here, so the task's items
        # and the deadline come, and the outcome does not.
        key = next(source)
        sources = [["notice", key, "completed", True, True], ["task", key, "completed", True, False], ["deadline", 500_000]]
        rng.shuffle(sources)
        flow = [["merge", sources, rng.choice(["break", "with", "first"]), rng.randint(1, 3), "notice", "completed"], *flow]
    keys = [f"t{i}" for i in range(count[0])]
    own = [[key, rng.choice(["completed", "completed", "error"])] for key in [*keys, "own"] if rng.random() < 0.12]
    emits = [[key, rng.randint(1, 4)] for key in keys if rng.random() < 0.6]
    # The questions of tasks, some of them read with their rows, some of them of tasks no flow
    # call reads; those of a flow that reads no task's items are left out.
    reads = '"read"' in json.dumps(flow) or '"merge"' in json.dumps(flow)
    rows = dict(emits)
    asks = [
        [key, sorted(rng.randint(0, rows.get(key, 0)) for _ in range(rng.randint(1, 3)))]
        for key in keys
        if reads and (key in holding or rng.random() < 0.5)
    ]
    made: dict[str, Any] = {
        "flow": flow,
        "order": rng.randrange(1 << 30),
        "lateAttach": rng.random() < 0.3,
        "replay": [],
        "own": own,
        "emits": emits,
        **({"asks": asks} if asks else {}),
    }
    # A resume of a flow that merges, after a first invocation of it: the record of each of its
    # `Arrivals`, as the first invocation left it or changed, and the tasks of the record's items
    # skipped more often than the others.
    records: list[Any] = []
    deadlines: list[Any] = []
    if '"merge"' in json.dumps(flow) and rng.random() < 0.6:
        ops, first = _run({**made, "records": [], "ops": []})
        records = _records(rng, first.get("arrivalRows", []))
        # The time of each deadline the first invocation made, which the resume's deadlines take.
        deadlines = [[op["call"], first["answers"][i], op["time"]] for i, op in enumerate(ops) if op["op"] == "deadline"]
    named = {item["key"] for _, _, items in records for item in items}
    skipped = [key for key in keys if rng.random() < (0.7 if key in named else 0.15)]
    rng.shuffle(skipped)
    made["replay"] = [[key, place] for place, key in enumerate(skipped)]
    if deadlines:
        made["deadlines"] = deadlines
    if records:
        made["records"] = records
        # The attempt each skipped task gives: mostly the one the first invocation marked, now and
        # then another, as when a later invocation ran the task again.
        made["skipMarks"] = [
            [
                key,
                f"{live_mark(key, None)}{'-again' if rng.random() < 0.2 else ''}",
                int(live_mark(key, 0)) + (1 if rng.random() < 0.1 else 0),
            ]
            for key in skipped
        ]
    made["ops"] = _run({**made, "ops": []})[0]
    return made


def _records(rng: random.Random, rows: list[Any]) -> list[Any]:
    """The record of each `Arrivals` that the rows of a first invocation hold, as a reader reads
    them (`runs.arrivals.records`), each kept as it is or changed: cut short, two items swapped,
    an item of another task put in, a row past those its task emitted, or an item of a shape the
    driver does not give."""
    read = records([ArrivalRow(call, number, place, item_of(item), mark_of(mark)) for call, number, place, item, mark in rows])
    out: list[Any] = []
    for (call, number), items in read.items():
        kept = [_item(item, mark, marked=True) for item, mark in items]
        change = rng.random()
        if change < 0.15 and kept:
            kept = kept[: rng.randrange(len(kept))]
        elif change < 0.3 and len(kept) > 1:
            i, j = rng.sample(range(len(kept)), 2)
            kept[i], kept[j] = kept[j], kept[i]
        elif change < 0.4:
            kept.insert(rng.randint(0, len(kept)), {"key": "elsewhere", "row": None, "mark": "attempt-0"})
        elif change < 0.5 and any(item["row"] is not None for item in kept):
            place = next(i for i, item in enumerate(kept) if item["row"] is not None)
            kept[place] = {**kept[place], "row": kept[place]["row"] + 5}
        elif change < 0.55 and kept:
            place = rng.randrange(len(kept))
            kept[place] = {**kept[place], "row": 0, "ask": 0}
        out.append([call, number, kept])
    return out


def scenarios(seed: int, count: int) -> list[dict[str, Any]]:
    rng = random.Random(seed)
    return [scenario(rng) for _ in range(count)]


def committed() -> list[dict[str, Any]]:
    """The scenarios of the committed file: those of `SEED`, then those of `FOUND`."""
    return scenarios(SEED, COUNT) + [scenarios(seed, number + 1)[number] for seed, number in FOUND]


def _exe() -> Any:
    spec = importlib.util.spec_from_file_location("lean_exe", Path(__file__).with_name("exe.py"))
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


if __name__ == "__main__":
    _exe().rewrite(FILE, WHAT, committed())
