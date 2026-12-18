"""A run for a `FlowDriver` in the tests: `NoRun` but for what a test gives."""

from __future__ import annotations

from collections.abc import Callable, Mapping, Sequence
from datetime import datetime
from typing import Any

from contraagent._internal.dispatch.flow import FlowDriver, Mark, NoRun
from contraagent._internal.runs.arrivals import ArrivalItem, ArrivalRow, RecordedArrival
from contraagent._internal.runs.cancels import CancelCause


class GivenRun(NoRun):
    """A run whose answers are those given: `row_value(key, number)`, the record of each
    `Arrivals` (`records`) and the deadline of each time box (`deadlines`) of an earlier invocation,
    `on_arrival(row)`, `on_deadline(call, number, time)` and `on_cancel(key, reason, cause)` for
    what the run records, `mark_of(item)`, `on_answer(key, number, answer)`, `clock()` and the run's
    deadline (`run_deadline`). It holds
    each cancel it recorded, as a run does in its invocation: a second cancel of a key records
    nothing (`cancel_of`)."""

    def __init__(
        self,
        *,
        row_value: Callable[[str, int], Any] | None = None,
        records: Mapping[tuple[str, int], Sequence[RecordedArrival]] | None = None,
        on_arrival: Callable[[ArrivalRow], None] | None = None,
        mark_of: Callable[[ArrivalItem], Mark] | None = None,
        deadlines: Mapping[tuple[str, int], datetime] | None = None,
        on_deadline: Callable[[str, int, datetime], None] | None = None,
        on_answer: Callable[[str, int, Any], None] | None = None,
        clock: Callable[[], datetime] | None = None,
        on_cancel: Callable[[str, str, str], None] | None = None,
        run_deadline: datetime | None = None,
    ) -> None:
        super().__init__()
        self._row_value = row_value
        self._records = records or {}
        self._on_arrival = on_arrival
        self._mark_of = mark_of
        self._deadlines = deadlines or {}
        self._on_deadline = on_deadline
        self._on_answer = on_answer
        self._clock = clock
        self._on_cancel = on_cancel
        self._cancels: dict[str, str] = {}
        self._run_deadline = run_deadline

    def row_value(self, key: str, number: int, /) -> Any:
        return self._row_value(key, number) if self._row_value is not None else super().row_value(key, number)

    def recorded(self, call: str, number: int, /) -> Sequence[RecordedArrival]:
        return self._records.get((call, number), ())

    def arrival(self, row: ArrivalRow, /) -> None:
        if self._on_arrival is not None:
            self._on_arrival(row)

    def mark_of(self, item: ArrivalItem, /) -> Mark:
        return self._mark_of(item) if self._mark_of is not None else None

    def deadline_time(self, call: str, number: int, /) -> datetime | None:
        return self._deadlines.get((call, number))

    def deadline(self, call: str, number: int, time: datetime, /) -> None:
        if self._on_deadline is not None:
            self._on_deadline(call, number, time)

    def answer(self, key: str, number: int, answer: Any, /) -> None:
        if self._on_answer is not None:
            self._on_answer(key, number, answer)

    def cancel(self, key: str, reason: str, cause: CancelCause, /) -> bool:
        if key not in self._cancels:
            self._cancels[key] = reason
            if self._on_cancel is not None:
                self._on_cancel(key, reason, cause)
        return True

    def cancel_of(self, key: str, /) -> str | None:
        return self._cancels.get(key)

    def now(self) -> datetime:
        return self._clock() if self._clock is not None else super().now()

    def run_deadline(self) -> datetime | None:
        return self._run_deadline


def driver_in(run: GivenRun, *, replay: Mapping[str, int] | None = None) -> FlowDriver:
    """A driver of the flow code in `run`, with `replay` on a resume."""
    return FlowDriver(replay=replay)._in_run(run)
