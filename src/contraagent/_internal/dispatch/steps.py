"""The steps of a run that flow code observes, each made where the code makes it, for whoever
watches them: `contraagent.testing.RunSteps` notes each as a row, and the Lean check's recorder
(`tests/lean/run_trace.py`) plays them on the description of a run, among the steps of its own.

The code makes a step inside `noted(point, **facts)`: what the step is of (`Note.facts`), and
what came of it (`Note.answer`), which the code sets before the step ends; a step that raises
ends with its exception. Each watcher (`watch`) wraps every step of this process while it
watches, in the order the watchers began to watch, the first outermost; with none, a step costs a
look at a tuple. A watcher runs in the thread that makes the step and inside the step, so the
next step of that thread waits for it; its frames are on the stack only as the step begins and
ends, never while flow code's own frames are read (a flow path).

The points, and where the code makes them, in the words of `lean/Contraagent/Pipeline/Pipeline/Reachable.lean`:

    invocation  `Pipeline.run_async`, the whole of it: `pipeline`
    open        a `Run` that opens its directory and reads what its earlier invocations left
                (the description's `resume`): `run`, `fresh`, `lock`, `resumed_from`
    call        a task call of flow code (`Graph.add`): `graph`, `spec`, `unit`, `key` (the key its
                call options give, or None), `after`; its answer the `Pending`
    notify      a notice of flow code (`_Wiring.notify`): `wiring`, `task`, `text`, `id`; its
                answer the notice's handle
    cancel      a cancel of flow code (`FlowDriver.cancel`, `cancelTask`): `driver`, `key`,
                `reason`; its answer whether the cancel holds
    deadline    a time box flow code enters (`FlowDriver._enter`) or the run's box it takes
                (`FlowDriver.time_box`): `driver`, `seconds` (None for the run's box), `within`
                (the deadline of the box the code is in, None for none); its answer the `TimeBox`
    give        the driver gives flow code its next row or result (`FlowDriver._give_next`):
                `driver`, `key`, `row` (the row's number, or None), `result` (the result, or None);
                or a question of a running task (`FlowDriver._raise_asks`), with `question` (its
                number) besides
    arrival     flow code asks an `Arrivals` for its next item (`FlowDriver._next_arrival`,
                `nextArrival`): `driver`, `made`; its answer the driver's: the item's source, a
                future to wait on, or None at its end
    answer      flow code answers a question (`FlowDriver._answer_question`, `answer`): `driver`,
                `key`, `number`, `value` (the answer flow code gave)
    started     an attempt of a task starts: the run wrote its in-flight marker as the queue started the
                task (`Run._mark_started`, `started`), or a fresh attempt follows the one the
                journal just took (`Run._journal_attempt`): `run`, `key`, `attempt`
    finished    an attempt of a task finished: the run appends its journal row (`Run._journal_attempt`,
                `done`), the result of the attempt, which flow code is given later, if at all:
                `run`, `result`
    checkpoint  a Python task's function calls `contraagent.checkpoint` (`runs.checkpoints.checkpoint`,
                as it decides, under the lock of the run's checkpoints): `run_dir`, `task` (the
                task's `TaskContext`), `name`, `value` (the value it returns, or None when it raises),
                `from_record` (whether the value came from the record), `emitted` (the rows its life held
                then, or None for a kind that emits none); no step of the description's `Reachable`
    stop        the run begins to stop (`_Wiring.stop`), once: `wiring`

Only the standard library: the code of every layer above this one makes its steps here.
"""

from __future__ import annotations

import contextlib
import threading
from collections.abc import Generator
from dataclasses import dataclass, field
from typing import Any, Protocol


@dataclass
class Note:
    """One step as the code makes it: its point, what it is of, and what came of it."""

    point: str
    facts: dict[str, Any] = field(default_factory=dict)
    #: What came of the step, set by the code before the step ends; None for a step that raised.
    answer: Any = None


class Watcher(Protocol):
    """What wraps each step: given the step's note as it begins, a context that the step runs
    inside, which sees the step's exception, if it raises one."""

    def __call__(self, note: Note, /) -> contextlib.AbstractContextManager[object]: ...


_watchers: tuple[Watcher, ...] = ()
_lock = threading.Lock()


def watch(watcher: Watcher) -> None:
    """Wrap every step of this process in `watcher` from now on, inside the watchers before it."""
    global _watchers
    with _lock:
        _watchers = (*_watchers, watcher)


def unwatch(watcher: Watcher) -> None:
    """Stop wrapping the steps in `watcher`; nothing when it does not watch. A watcher is told by
    equality, so a method given as `obj.method` each time is the same watcher."""
    global _watchers
    with _lock:
        _watchers = tuple(w for w in _watchers if w != watcher)


def noted(point: str, /, **facts: Any) -> contextlib.AbstractContextManager[Note]:
    """The step `point` of what `facts` name, inside each watcher; the code sets its answer
    (`Note.answer`) before it ends."""
    note = Note(point, facts)
    watchers = _watchers
    if not watchers:
        return contextlib.nullcontext(note)
    return _watched(note, watchers)


@contextlib.contextmanager
def _watched(note: Note, watchers: tuple[Watcher, ...]) -> Generator[Note]:
    with contextlib.ExitStack() as stack:
        for watcher in watchers:
            stack.enter_context(watcher(note))
        yield note
