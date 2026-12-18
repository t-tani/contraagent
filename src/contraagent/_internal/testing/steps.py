"""The run steps of the runs of this process, noted as each run makes them (`RunSteps`), with
what the readers of a pipeline's own files read after each: `contraagent.testing` publishes it,
and its module docstring is the reference. The steps are made where the code makes them
(`dispatch/steps.py`), where the Lean check's recorder watches them too.
"""

from __future__ import annotations

import asyncio
import contextlib
import hashlib
import json
import os
import threading
from collections.abc import Callable, Generator, Mapping
from pathlib import Path
from types import TracebackType
from typing import Any, ClassVar, Literal, Protocol

from pydantic import BaseModel, ConfigDict, Field
from pydantic_core import PydanticSerializationError, to_jsonable_python

from contraagent._internal.dispatch import steps
from contraagent._internal.dispatch.flowloop import not_flow_code
from contraagent._internal.dispatch.task import STOP_CANCELLED, TaskResult
from contraagent._internal.errors import ContraagentError
from contraagent._internal.pipeline.graph import Pending
from contraagent._internal.runs.files import end_line


class RunStep(BaseModel):
    """One run step of a run: what flow code did or was given, and what the run answered. Each
    field but `step`, `run_id` and `read` belongs to the steps its comment names, and holds its
    default in every other."""

    model_config: ClassVar[ConfigDict] = ConfigDict(frozen=True, extra="forbid")

    #: Which step it is (the module docstring of `contraagent.testing` lists them).
    step: Literal["start", "resume", "call", "notify", "cancel", "deadline", "started", "checkpoint", "finished", "give", "arrival", "end"]
    #: The run it is of.
    run_id: str
    #: The run's first start, ISO 8601 as `run.json` writes it (`start`, `resume`): when its own
    #: first invocation began.
    first_started_at: str | None = None
    #: The first start of the run's chain of runs, ISO 8601 as `run.json` writes it (`start`,
    #: `resume`): the run's own first start, or, of a run that resumes from another, that run's
    #: chain's (`[run] deadline_from = "chain"` counts from it).
    chain_started_at: str | None = None
    #: The config file the invocation runs with (`start`, `resume`): its path, absolute (None for
    #: a config built in code), and the SHA-256 of its tables as canonical JSON, which tells two
    #: configs apart and holds none of their values.
    config_path: str | None = None
    config_sha256: str | None = None
    #: The flow call whose code made it (`call`, `notify`, `cancel`, `deadline`, `arrival`).
    flow_call: str | None = None
    #: The task it is of: its key (`call`, `notify`, `cancel`, `give`, `arrival`, the item's;
    #: `started`, `checkpoint`, `finished`).
    key: str | None = None
    #: The task's kind and unit, its params as JSON, and the keys of the tasks it comes after
    #: (`call`).
    kind: str | None = None
    unit: str | None = None
    params: dict[str, Any] | None = None
    after: tuple[str, ...] = ()
    #: The notice's text, and the id flow code named it with, None for a notice whose id is its
    #: position (`notify` of a notice).
    text: str | None = None
    notice_id: str | None = None
    #: The number of the question, from 0 in the order the task asked them (`give` of a question,
    #: `notify` of an answer).
    question: int | None = None
    #: The row, the question or the answer, as JSON, as the task's logs hold it (`give` of a row or
    #: of a question, `notify` of an answer); the value the call got, as JSON (`checkpoint`).
    value: Any = None
    #: Whether the cancel holds (`cancel`): the run recorded it, or recorded it in an earlier
    #: invocation; False when it is late or the run is stopping, and nothing changed.
    recorded: bool | None = None
    #: Whether the cancel the run holds is kept (`cancel`): it holds in every later invocation.
    #: False for a cancel that holds in its invocation only, as one that its flow call made after
    #: it had received a result that a resume redoes, and for one that does not hold.
    kept: bool | None = None
    #: The cancel's reason (`cancel`); the reason of the result flow code got (`give`), or of the
    #: attempt that finished (`finished`).
    reason: str | None = None
    #: The seconds of the time box flow code entered, None for the run's box; the deadline of the
    #: box the code was in, which the new box's is never later than, None for none; and the new
    #: box's deadline, None when no box was made; times in ISO 8601, in UTC (`deadline`).
    seconds: float | None = None
    within: str | None = None
    time: str | None = None
    #: The number of the row given, among the rows the task emitted, from 0 (`give` of a row).
    row: int | None = None
    #: The result given: its stop, whether it is ok, and its attempt, as flow code gets it, the
    #: cancel in place of the result of a task the run cancelled (`give` of a result); the attempt
    #: that started (`started`), whose function made the checkpoint (`checkpoint`), or that
    #: finished, with its stop and whether it is ok as its journal row records them (`finished`).
    stop: str | None = None
    ok: bool | None = None
    attempt: int | None = None
    #: The output flow code gets, as JSON (`give` of an ok result of a task that has an output).
    output: Any = None
    #: The `Arrivals`, by its number among those its flow call made, from 0; the item's place
    #: among the items it gave, from 0; and the item, as the arrivals log writes it (`key`,
    #: `row`, and `notice`, `ask` or `deadline`) (`arrival`).
    arrivals: int | None = None
    place: int | None = None
    item: dict[str, Any] | None = None
    #: The run it resumes from (`resume` of a run that resumes from another).
    resumed_from: str | None = None
    #: The tasks whose attempt the end of an earlier invocation cut, which it runs again (`resume`).
    unfinished: tuple[str, ...] = ()
    #: The checkpoint's name, the fingerprint of the task, whether the value came from the record
    #: rather than from the call's `fn` (False for a call that raised), and how many rows the
    #: task's life held as its function made it, of a kind that emits rows: those numbered below it
    #: came before it (`checkpoint`).
    checkpoint: str | None = None
    fingerprint: str | None = None
    from_record: bool | None = None
    emitted: int | None = None
    #: Whether the invocation's end cut it: an interrupt, a signal or an error ended the run, not
    #: the end of its flow (`end`).
    cut: bool | None = None
    #: The exception flow code got of the step, or that ended the invocation: its type and its
    #: message.
    error: str | None = None
    #: What each reader read after the step, by the reader's name.
    read: dict[str, Any] = Field(default_factory=dict)


class StepReader(Protocol):
    """A reader of a pipeline's own files, which `RunSteps` runs after each run step: given the
    run's directory and the step, what it read, as JSON (the step's `read` holds it under the
    reader's name)."""

    def __call__(self, run_dir: Path, step: RunStep, /) -> Any: ...


def _error(exc: BaseException) -> str:
    return f"{type(exc).__name__}: {exc}"


class _Invocation:
    """One invocation the recorder watches: its pipeline, and the run it opened, once it did."""

    def __init__(self, pipeline: Any) -> None:
        self.pipeline = pipeline
        self.run: Any = None


class RunSteps:
    """Notes the run steps of every run of `Pipeline.run` and `Pipeline.run_async` in this
    process while it is entered, one at a time, a resume and a run that resumes from another
    included (`steps`, in the order the runs made them).

    `readers`: by name, the readers (`StepReader`) run after each step, inside it, before the
    run goes on; the step's `read` holds what each read. A reader that raises leaves its name
    out of the step's `read`, and the first such error is raised as the recorder is left.
    `path`: a file to which each step is appended as it is noted, one JSON object per line
    (`RunStep`), so a run killed outright leaves the steps it made; before its first append, a
    last line that a kill cut is ended, so each step it appends is a line of its own.
    """

    def __init__(self, *, readers: Mapping[str, StepReader] | None = None, path: str | os.PathLike[str] | None = None) -> None:
        #: Every step noted, in the order noted.
        self.steps: list[RunStep] = []
        self._readers = dict(readers or {})
        self._path = Path(path) if path is not None else None
        self._invocations: list[_Invocation] = []
        self._lock = threading.RLock()  # a reader may make a step of its own
        self._failed: BaseException | None = None
        self._ended = False  # whether the last line of the file at `path` was ended

    def of(self, run_id: str) -> list[RunStep]:
        """The steps of the run `run_id`, in order."""
        return [step for step in self.steps if step.run_id == run_id]

    def __enter__(self) -> RunSteps:
        steps.watch(self._watch)
        return self

    def __exit__(self, kind: type[BaseException] | None, exc: BaseException | None, tb: TracebackType | None) -> None:
        steps.unwatch(self._watch)
        if self._failed is not None and exc is None:
            raise RuntimeError(f"a reader of RunSteps raised: {_error(self._failed)}") from self._failed

    # --- the steps, as the code makes them (`dispatch.steps`)

    @contextlib.contextmanager
    def _watch(self, note: steps.Note) -> Generator[None]:
        if note.point == "invocation":
            yield from self._invocation(note.facts["pipeline"])
            return
        here = self._invocations[-1] if self._invocations else None
        if note.point == "open":
            yield
            if here is not None and here.run is None and note.facts["lock"]:
                here.run = note.facts["run"]
                self._note(here.run, self._opened(note, here.pipeline))
            return
        run = here.run if here is not None else None
        if run is None:
            yield
            return
        try:
            yield
        except Exception as exc:
            self._note(run, self._made(note, run, exc))
            raise
        self._note(run, self._made(note, run, None))

    def _invocation(self, pipeline: Any) -> Generator[None]:
        here = _Invocation(pipeline)
        self._invocations.append(here)
        try:
            yield
        except BaseException as exc:
            if here.run is not None:
                self._note(here.run, RunStep(step="end", run_id=here.run.run_id, cut=True, error=_error(exc)))
            raise
        else:
            if here.run is not None:
                self._note(here.run, RunStep(step="end", run_id=here.run.run_id, cut=False))
        finally:
            self._invocations.remove(here)

    def _opened(self, note: steps.Note, pipeline: Any) -> RunStep:
        """The first step of an invocation: `start` of a fresh run that resumes from none, else
        `resume`."""
        run, earlier = note.facts["run"], note.facts["resumed_from"]
        base: dict[str, Any] = {
            "run_id": run.run_id,
            "first_started_at": run.first_started_at,
            "chain_started_at": run.chain_started_at,
            **_config_of(pipeline.config),
        }
        if note.facts["fresh"] and not earlier:
            return RunStep(step="start", **base)
        return RunStep(
            step="resume",
            **base,
            resumed_from=str(earlier.get("run_id")) if earlier else None,
            unfinished=tuple(sorted(run._unfinished)),
        )

    def _made(self, note: steps.Note, run: Any, exc: BaseException | None) -> RunStep | None:
        """The row of a step of `run` that flow code observes; None for one it does not (the run
        begins to stop, an `Arrivals` that waits or ended)."""
        facts, answer = note.facts, note.answer
        error = _error(exc) if exc is not None else None
        base: dict[str, Any] = {"run_id": run.run_id, "error": error}
        if note.point == "call":
            graph = facts["graph"]
            call = graph.driver.current if graph.driver is not None else None
            after = tuple(getattr(a, "key", None) or str(a) for a in facts["after"])
            key = answer.key if answer is not None else facts["key"]
            params = answer._node.params if answer is not None else None
            flow_call = call.id if call is not None else None
            kind, unit = facts["spec"].kind, facts["unit"]
            return RunStep(step="call", **base, flow_call=flow_call, key=key, kind=kind, unit=unit, params=params, after=after)
        if note.point == "notify":
            task = facts["task"]
            flow_call = _flow_call(facts["wiring"].driver)
            return RunStep(step="notify", **base, flow_call=flow_call, key=task.key, text=facts["text"], notice_id=_named(facts["id"]))
        if note.point == "answer":  # an answer is a notice of flow code
            flow_call = _flow_call(facts["driver"])
            value = _json(lambda: facts["value"])
            return RunStep(step="notify", **base, flow_call=flow_call, key=facts["key"], question=facts["number"], value=value)
        if note.point == "started":
            return RunStep(step="started", **base, key=facts["key"], attempt=facts["attempt"])
        if note.point == "finished":
            result: TaskResult = facts["result"]
            ended = {"stop": result.stop, "ok": bool(result.ok), "reason": result.reason or None}
            return RunStep(step="finished", **base, key=result.task.key, attempt=result.task.attempt, **ended)
        if note.point == "checkpoint":
            task = facts["task"]
            made = {
                "checkpoint": facts["name"],
                "fingerprint": task.fingerprint,
                "value": facts["value"],
                "from_record": facts["from_record"],
            }
            return RunStep(step="checkpoint", **base, key=task.key, attempt=task.attempt, emitted=facts["emitted"], **made)
        if note.point == "cancel":
            recorded = bool(answer) if exc is None else None
            kept = bool(answer) and facts["driver"]._cancel_kept(facts["key"]) if exc is None else None
            flow_call = _flow_call(facts["driver"])
            made = {"key": facts["key"], "reason": facts["reason"], "recorded": recorded, "kept": kept}
            return RunStep(step="cancel", **base, flow_call=flow_call, **made)
        if note.point == "deadline":
            made = answer.deadline.isoformat(timespec="microseconds") if answer is not None and answer.deadline is not None else None
            within = facts["within"].isoformat(timespec="microseconds") if facts["within"] is not None else None
            fields = {"seconds": facts["seconds"], "within": within, "time": made}
            return RunStep(step="deadline", **base, flow_call=_flow_call(facts["driver"]), **fields)
        if note.point == "give":
            return self._given(note, base)
        if note.point == "arrival":
            made = facts["made"]
            if exc is None and (answer is None or isinstance(answer, asyncio.Future) or not made._taken):
                return None  # it waits, or it ended: no item given
            place = len(made._taken) - 1 if exc is None else None
            item = _item_json(made._taken[-1]) if exc is None else None
            key = item["key"] if item is not None else None
            return RunStep(step="arrival", **base, flow_call=made._call.id, key=key, arrivals=made._number, place=place, item=item)
        return None

    def _given(self, note: steps.Note, base: dict[str, Any]) -> RunStep:
        facts = note.facts
        key, run = facts["key"], facts["driver"]._run
        question: int | None = facts.get("question")
        if question is not None:
            return RunStep(step="give", **base, key=key, question=question, value=_json(lambda: run.question_value(key, question)))
        result: TaskResult | None = facts["result"]
        if result is None:
            row = facts["row"]
            return RunStep(step="give", **base, key=key, row=row, value=_json(lambda: run.row_value(key, row)))
        attempt = result.task.attempt
        reason = run.cancel_of(key)
        if reason is not None:  # flow code gets the cancel, whatever the attempt ended with
            return RunStep(step="give", **base, key=key, stop=STOP_CANCELLED, ok=False, reason=reason, attempt=attempt)
        output = _json(lambda: _output(run, key)) if result.ok else None
        ok, why = bool(result.ok), result.reason or None
        return RunStep(step="give", **base, key=key, stop=result.stop, ok=ok, reason=why, attempt=attempt, output=output)

    def _note(self, run: Any, step: RunStep | None) -> None:
        """Note `step` of `run`: the readers read after it, then it is kept and appended to the
        file."""
        if step is None:
            return
        with self._lock, not_flow_code():  # the readers' time is not flow code's
            read: dict[str, Any] = {}
            for name, reader in self._readers.items():
                try:
                    read[name] = reader(Path(run.dir), step)
                except Exception as exc:
                    self._failed = self._failed or exc
            if read:
                step = step.model_copy(update={"read": read})
            self.steps.append(step)
            if self._path is not None:
                if not self._ended:  # a line a kill of an earlier recorder's process cut
                    end_line(self._path)
                    self._ended = True
                with open(self._path, "a", encoding="utf-8", newline="\n") as f:
                    f.write(step.model_dump_json() + "\n")
                    f.flush()
                    os.fsync(f.fileno())


def _config_of(config: Any) -> dict[str, str | None]:
    """The config file of a pipeline as a step names it: its path, absolute (None for a config built
    in code), and the SHA-256 of its tables as canonical JSON."""
    tables = json.dumps(config.raw, sort_keys=True, ensure_ascii=False, separators=(",", ":"), default=str)
    path = Path(config.path).resolve().as_posix() if config.path is not None else None
    return {"config_path": path, "config_sha256": hashlib.sha256(tables.encode("utf-8")).hexdigest()}


def _json(read: Callable[[], Any]) -> Any:
    """What `read` returns, as JSON, by alias as the task's logs write a model; None when it cannot
    be read or is not JSON."""
    try:
        return to_jsonable_python(read(), by_alias=True)
    except (OSError, ValueError, ContraagentError, PydanticSerializationError):
        return None


def _output(run: Any, key: str) -> Any:
    """The output flow code gets of the task of `key` (`Pending.output`); None for a task with no
    output."""
    graph = run._graph
    node = next((node for node in reversed(graph.nodes) if node.key == key), None)
    if node is None or node.output_path is None:
        return None
    return Pending._of(node, graph).output


def _flow_call(driver: Any) -> str | None:
    """The id of the flow call whose code runs, None outside one."""
    call = driver.current if driver is not None else None
    return call.id if call is not None else None


def _item_json(item: Any) -> dict[str, Any]:
    """An item as the arrivals log writes it (`runs.arrivals.append`)."""
    out: dict[str, Any] = {"key": item.key, "row": item.row}
    if item.notice is not None:
        out["notice"] = item.notice
    if item.ask is not None:
        out["ask"] = item.ask
    if item.deadline is not None:
        out["deadline"] = {"call": item.deadline[0], "number": item.deadline[1]}
    return out


__all__ = ["RunStep", "RunSteps", "StepReader"]


def _named(id: Any) -> str | None:
    """The name of a notice's id; None for a position."""
    return id if isinstance(id, str) else None
