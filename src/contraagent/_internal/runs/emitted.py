"""The emitted rows of a task: the rows it emits one by one while it runs, the questions its
coding agent asks flow code, the life of the task each of them belongs to, what a new session of
the task is told of them, and what a resume reads of them (`emitted/<file_name(key)>.jsonl`).

A task whose kind declares emitted rows emits each through contraagent's MCP tool `emit`
(an agent task) or `contraagent.emit` (a Python task), which checks the row against the
kind's schema before it reaches `emit` here. A life of a task is the task in one invocation of
the run (`runs/notices.py`): it begins as the invocation first queues the task, and the
task's notices log numbers it. The run begins it in this log as the task's first attempt in
that invocation starts (`begin`), named by the life the notices log holds then
(`notices.life_of`), and ends it as the task ends, with any result, before the result reaches
the flow driver (`finish`). The `began` row names the life it begins and holds the fingerprint
of the task as it started it; a row's life is the life its latest `began` row names. Numbers
may skip (an invocation that queued the task and never started it), and a begin of the life
that is current already writes nothing: the life goes on, so a begin retried after it wrote
its row begins nothing twice. A begin of a life below the current one is refused
(`ValueError`): the notices log never numbers a life below one it numbered before. The
journal row of an attempt records the number of its life. The rows of one life continue
across correction rounds, hops and attempts: a row is final once emitted, and none is taken
back. A life that the run's end cut has no `ended` row, so a reader tells a complete life from
a cut one (`complete`); of a task it skips, a resume reads the count of rows of the life its
journal row names (`count_of`), which only a complete life has. A fresh hop or attempt is a
new session of the coding agent, which holds none of what the sessions before it did; as it
starts, it is told the rows of the current life (`told`), so that it does not emit them again,
and a Python task's attempt reads them (`contraagent.emitted`).

A life may begin as a carry of the current life (`carry`), as a task starts again in a later
invocation of the run and its kind carries its rows: the new life begins, and the rows of the
life that was current are copied into it first, in order, each with its number, its attempt and
its session, under the kind's cap (`max_emitted`) as emits append them, and each copy names the
life it came from (`from`). The life carried from stays as it is, and its questions are not
carried: a session that still needs an answer asks again. So a new session is told the carried
rows, and the task goes on from them as a new attempt goes on in one invocation. A carry into
the life that is current already writes nothing, as a begin does.

An agent task whose kind declares questions (`asks=`) asks each through contraagent's MCP tool
`ask`, which checks it against the kind's schema before it reaches `ask` here; flow code's
answer comes in the task's notices log (`runs/notices.py`). A question is a row of
the log too, numbered from 0 among the questions of its life, apart from the emitted rows: it
changes no number of a row and no count of an `ended` row. A reader knows how many rows of its
life came before it in the log (`Asked.after`), so that flow code reads a task's rows and
questions in the order the task sent them. One cap, the kind's `max_emitted`, bounds the rows
and the questions of a life together: an emit and a question are refused `full` when the life
holds that many of both. A question equal to one the life holds (their JSON compared in a
canonical form, `same_json`) is not appended again: it is that one, so an agent that asks
again with the same question is given that one's answer. A new session is told the questions
of the current life (`told_asks`), and a resume gives the flow driver where the questions of a
complete life came among its rows (`asks_after_of`).

Each change appends one row under the lock of the run's emitted rows (`files.folder_locked`,
on `emitted/.lock`, so a reader of a log is never refused it), with the row on disk when it
returns, so the tool calls of one launch that run at once and the run's own writes change a
log one after another. Before it reads the log, a change ends a last line whose write was
cut (`files.end_line`), so the rows it numbers by are what every later read reads. A row is
one of four:

    {"life": 3, "began": true, "fingerprint": "9f86d0...", "at": "..."}         the life 3 begins
    {"life": 3, "seq": 0, "attempt": 0, "session": "0.1a2b3c", "row": {...}, "at": "..."}
    {"life": 3, "ended": true, "count": 1, "at": "..."}                        the life 3 ended with 1 row
    {"life": 3, "asked": true, "number": 0, "attempt": 0, "session": "0.1a2b3c", "question": {...}, "at": "..."}

The first holds the fingerprint of the task as it started the life (`Task.fingerprint`); no
life carries from a life whose `began` row holds none. The second is
the row numbered `seq` in its life, emitted by the session `session` of the attempt `attempt`;
`row` is its JSON; a copy a carry made holds `"from"`, the life it came from. The fourth is the question numbered `number` among the
questions of its life, asked by the session `session` of the attempt `attempt`; `question` is
its JSON. A reader passes over a row of another shape.

A holder that reads a log again and again keeps an `EmittedLog` of it, which reads only the
lines appended since its last read, by the byte offset it reached, and reads the log again
from its start when it was replaced: the run's poll, the `emit` tool of a session and the
attempt of a Python task each keep one. What it reads is what a read of the whole log reads.

`lean/Contraagent/Runs/Emitted.lean` describes this module, and the files of
`lean/Contraagent/Runs/Emitted/` prove that the rows of each life are numbered 0, 1, … in
the order they were emitted, that a life ends once with the rows it holds, and that a new
session is told every row of its life emitted before it started, each once, in order;
`Runs/Emitted/Carry.lean` proves that a carry begins a life whose first rows are those of the
life carried from, with their numbers, attempts and sessions, and `Runs/Emitted/Traced.lean`
that each carried row traces back to the row a session emitted, in a life that began with the
same fingerprint;
`Runs/Emitted/Asks.lean` proves that the questions of each life are numbered 0, 1, … in the
order they were asked, under the cap, none after the life ended, and that a question asked
again is the first, whose answer it is given.
"""

from __future__ import annotations

import contextlib
import dataclasses
import json
import os
import threading
from collections.abc import Generator, Iterable, Mapping, Sequence
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Literal, TypeGuard, get_args

from contraagent._internal.runs import files, layout, times
from contraagent._internal.runs.files import append_lines, folder_locked, iter_rows


@dataclass(frozen=True)
class Carried:
    """A life that began as a carry (`EmittedLog.carry`): `life`, its number; `source`, the life
    it was carried from, None when no life began before it or `life` was current already;
    `copied`, how many rows were copied into it, its rows 0 to `copied - 1`."""

    life: int
    source: int | None
    copied: int


class CarryCut(OSError):
    """A carry (`EmittedLog.carry`) whose copy of a row could not be appended: the new life began
    and holds the copies appended before it (`carried`)."""

    def __init__(self, carried: Carried) -> None:
        super().__init__(f"the copy of row {carried.copied} of life {carried.source} into life {carried.life} could not be appended")
        self.carried = carried


#: Why an emit is refused: no life of the task began (`not_begun`), the current life ended,
#: as the task did (`ended`), or it holds as many rows as the kind allows (`full`).
Refusal = Literal["not_begun", "ended", "full"]
REFUSALS: tuple[Refusal, ...] = get_args(Refusal)


@dataclass(frozen=True)
class Began:
    """The life `life` of the task began, as the task started with the fingerprint `fingerprint`
    (None of a row that holds none): it is the current life up to the next `Began`."""

    life: int
    fingerprint: str | None = None


@dataclass(frozen=True)
class Emitted:
    """A row the task emitted, as its log holds it: the life it was emitted into, its number
    in that life, the attempt and the session that emitted it, its JSON and when; of a copy a
    carry made, the life it came from (`carried_from`; None of a row a session emitted)."""

    life: int
    seq: int
    attempt: int
    session: str
    row: Any
    at: str
    carried_from: int | None = None


@dataclass(frozen=True)
class Ended:
    """The life `life` ended, having emitted `count` rows."""

    life: int
    count: int


@dataclass(frozen=True)
class Asked:
    """A question the task's coding agent asked, as its log holds it: the life it was asked
    in, its number among the questions of that life, the attempt and the session that asked
    it, its JSON and when; `after`, how many rows of its life came before it in the log (a
    reader counts them; the row does not hold it)."""

    life: int
    number: int
    attempt: int
    session: str
    question: Any
    at: str
    after: int = 0


def path_of(run_dir: str | os.PathLike[str], key: str, format: int = layout.FORMAT) -> Path:
    """The emitted rows log of task `key` in `run_dir`, a run of run format `format`."""
    return Path(run_dir) / layout.emitted(key, format)


def _whole(value: object) -> TypeGuard[int]:
    """Whether `value` is a whole number: an `int`, not a `bool`, and not below 0."""
    return isinstance(value, int) and not isinstance(value, bool) and value >= 0


def _parse_row(row: Mapping[str, Any]) -> Began | Emitted | Ended | Asked | None:
    life = row.get("life")
    if not _whole(life):
        return None
    if row.get("began") is True:
        fingerprint = row.get("fingerprint")
        return Began(life, fingerprint if isinstance(fingerprint, str) else None)
    if row.get("ended") is True:
        return Ended(life, row["count"]) if _whole(row.get("count")) else None
    seq, attempt, session = row.get("seq"), row.get("attempt"), row.get("session")
    if row.get("asked") is True:
        number = row.get("number")
        if _whole(number) and _whole(attempt) and isinstance(session, str) and "question" in row:
            return Asked(life, number, attempt, session, row["question"], str(row.get("at", "")))
        return None
    if _whole(seq) and _whole(attempt) and isinstance(session, str) and "row" in row:
        source = row.get("from")
        return Emitted(life, seq, attempt, session, row["row"], str(row.get("at", "")), source if _whole(source) else None)
    return None


def parse(rows: Iterable[Mapping[str, Any]]) -> list[Began | Emitted | Ended | Asked]:
    """The rows of an emitted rows log that `rows` hold, in their order, each question with how
    many rows of its life came before it (`Asked.after`); a row of another shape is passed
    over."""
    held: dict[int, int] = {}
    parsed: list[Began | Emitted | Ended | Asked] = []
    for row in rows:
        one = _parse_row(row)
        if isinstance(one, Emitted):
            held[one.life] = held.get(one.life, 0) + 1
        elif isinstance(one, Asked):
            one = dataclasses.replace(one, after=held.get(one.life, 0))
        if one is not None:
            parsed.append(one)
    return parsed


def _room(max_emitted: int | None, held: int) -> bool:
    """Whether a life that holds `held` rows and questions has room for one more under
    `max_emitted` (None: no cap)."""
    return max_emitted is None or held < max_emitted


def canonical(value: Any) -> str:
    """The canonical form of a JSON value, by which two questions are compared: its keys sorted,
    no spaces."""
    return json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False)


def same_json(a: Any, b: Any) -> bool:
    """Whether two JSON values are the same question (the description's `same`): their canonical
    forms are equal."""
    return canonical(a) == canonical(b)


def _append(log: Path, row: dict[str, Any]) -> None:
    append_lines(log, [json.dumps({**row, "at": times.now_iso()}, ensure_ascii=False)], fsync=True)


class EmittedLog:
    """One task's emitted rows log, read by its place (`files.read_on`): each read reads the
    complete lines appended since the one before, and keeps what the description reads of the
    log (`lean/Contraagent/Runs/Emitted.lean`): the life the last `began` row names
    (`currentLife`) and the fingerprint it holds (`beganWith`), the rows of each life
    (`rowsOf`), the questions of each life (`asksOf`), each with how many rows of its life came
    before it, and the count of its first `ended` row (`endsOf`). A log that was replaced or written anew is read again from
    its start, and an absent one is empty. So a holder that reads one log again and again (the
    run's poll, the `emit` tool of a session, the attempt of a Python task) reads each row once,
    and N rows cost it time linear in N, where reading the whole log each time would cost N².
    The functions of this module read the log whole, each through an `EmittedLog` of its own.

    A reader reads the log first: `OSError` when it cannot be read, and what was read before
    stays. The rows it returns are the list it keeps, which later reads append to; a holder
    changes nothing in it. A change holds the lock of the run's emitted rows
    (`files.folder_locked`) while it ends a cut last line, reads the log and appends its row,
    which is on disk when it returns."""

    def __init__(self, log: str | os.PathLike[str]) -> None:
        self.path = Path(log)
        self._lock = threading.Lock()  # the threads that share it read and change it one after another
        self._place: files.Place | None = None
        self._current: int | None = None
        self._begun: set[int] = set()
        self._began_with: str | None = None
        self._rows: dict[int, list[Emitted]] = {}
        self._asks: dict[int, list[Asked]] = {}
        self._ends: dict[int, int] = {}

    def _read(self) -> None:
        """Read what was appended since the last read, or the whole log again when it was
        replaced; an absent log is empty. `OSError` when it cannot be read."""
        try:
            lines, place, again = files.read_on(self.path, self._place)
        except FileNotFoundError:
            lines, place, again = [], None, True
        if again:
            self._current, self._began_with, self._rows, self._asks, self._ends = None, None, {}, {}, {}
            self._begun = set()
        self._place = place
        for row in parse(iter_rows(lines)):
            if isinstance(row, Began):
                self._current, self._began_with = row.life, row.fingerprint
                self._begun.add(row.life)
            elif isinstance(row, Emitted):
                self._rows.setdefault(row.life, []).append(row)
            elif isinstance(row, Asked):
                after = len(self._rows.get(row.life, ()))
                self._asks.setdefault(row.life, []).append(dataclasses.replace(row, after=after))
            else:
                self._ends.setdefault(row.life, row.count)

    # The readers.

    def current_life(self) -> int | None:
        """The current life of the task (`currentLife`): the life the last `began` row names;
        None when no life began."""
        with self._lock:
            self._read()
            return self._current

    def began(self, life: int) -> bool:
        """Whether a `began` row names `life`: the run began it in this log. A life the notices log
        numbered and the task never started in has none."""
        with self._lock:
            self._read()
            return life in self._begun

    def began_with(self) -> str | None:
        """The fingerprint the current life began with (`beganWith`), as its `began` row holds it;
        None when no life began, or its row holds none."""
        with self._lock:
            self._read()
            return self._began_with

    def rows_of(self, life: int) -> Sequence[Emitted]:
        """The rows emitted into `life` (`rowsOf`), in the order of the log."""
        with self._lock:
            self._read()
            return self._rows.get(life, ())

    def first_life(self, life: int, seq: int) -> int:
        """The life the row numbered `seq` of `life` was first emitted in (`firstLife`): `life`
        itself for a row a session emitted, and for one the log does not hold; for a copy a carry
        made (`carried_from`), the first life of the row it copied, the row of its number in the
        life it came from, an earlier one. Every invocation names a row by this life. Of the log
        as it was read last when it cannot be read now."""
        with self._lock:
            with contextlib.suppress(OSError):
                self._read()
            while True:
                source = next((row.carried_from for row in self._rows.get(life, ()) if row.seq == seq), None)
                if source is None or source >= life:
                    return life
                life = source

    def told(self) -> Sequence[Emitted]:
        """What a new session of the task is told as it starts (`told`), a fresh hop or attempt:
        the rows emitted into the current life, in the order of the log; none when no life
        began."""
        with self._lock:
            self._read()
            return () if self._current is None else self._rows.get(self._current, ())

    def asks_of(self, life: int) -> Sequence[Asked]:
        """The questions asked in `life` (`asksOf`), in the order of the log."""
        with self._lock:
            self._read()
            return self._asks.get(life, ())

    def told_asks(self) -> Sequence[Asked]:
        """The questions a new session of the task is told as it starts (`toldAsks`), beside the
        rows: those of the current life, in the order of the log; none when no life began."""
        with self._lock:
            self._read()
            return () if self._current is None else self._asks.get(self._current, ())

    def complete(self, life: int) -> bool:
        """Whether `life` is complete (`complete`): it has an `ended` row. A life that the run's
        end cut has none."""
        with self._lock:
            self._read()
            return life in self._ends

    def count_of(self, life: int) -> int | None:
        """What a resume gives the flow driver of a task it skips, whose last journal row names
        `life` (`countOf`): the number of rows of that life, as its `ended` row holds it; None
        when the life is not complete."""
        with self._lock:
            self._read()
            return self._ends.get(life)

    def asks_after_of(self, life: int) -> list[int] | None:
        """What a resume gives the flow driver of the questions of a task it skips, whose last
        journal row names `life` (`asksAfterOf`): for each question of that life, in order, how
        many rows of the life came before it (`Asked.after`), when the life is complete; None
        when it is not."""
        with self._lock:
            self._read()
            return [question.after for question in self._asks.get(life, ())] if life in self._ends else None

    # The changes, each one appended row under the lock.

    @contextlib.contextmanager
    def _locked(self) -> Generator[None]:
        """Hold the lock of the run's emitted rows (`files.folder_locked`), with the log read, its
        cut last line ended first: no other change is made meanwhile."""
        with self._lock, folder_locked(self.path):
            files.end_line(self.path)
            self._read()
            yield

    def begin(self, fingerprint: str, life: int) -> int:
        """Begin the life `life` of the task (`begin`), the life its notices log holds as the
        task starts, which starts with the fingerprint `fingerprint` ("": none known): `life`.
        When `life` is the current life already, nothing is written and it goes on; a life that
        began before and did not end stays cut. `ValueError` when `life` is below the current
        life, and nothing is written."""
        with self._locked():
            self._begin(fingerprint, life)
            return life

    def _begin(self, fingerprint: str, life: int) -> bool:
        """Whether the life `life` began now: False when it is the current life already."""
        if self._current is not None and life <= self._current:
            if life == self._current:
                return False
            raise ValueError(f"life {life} cannot begin: life {self._current} began before")
        _append(self.path, {"life": life, "began": True, "fingerprint": fingerprint})
        self._read()
        return True

    def carry(self, fingerprint: str, life: int, *, max_emitted: int | None) -> Carried:
        """Begin the life `life` of the task, which starts with the fingerprint `fingerprint`, as
        a carry of the current life (`carry`): the new life begins (`begin`), then each row of the
        life that was current (`told`) is copied into it, in order, with its number, its attempt
        and its session, as an emit appends a row under the cap `max_emitted` (None: no cap), with
        the life it came from (`from`). The life carried from stays as it is, ended or cut, and
        its questions are not carried. A carry of a log in which no life began is a begin. A
        carry into the current life writes nothing, as a begin does: it gives the life, no source,
        and the copies the life holds. The copies are appended one by one: one whose append fails
        ends the carry with the rows copied before it, as a carry under a lower cap would, and its
        `OSError` is raised as `CarryCut`, which holds what was carried. `ValueError` as a begin
        raises it."""
        with self._locked():
            source = self._current
            rows = list(self._rows.get(source, ())) if source is not None else []
            if not self._begin(fingerprint, life):
                copied = sum(1 for row in self._rows.get(life, ()) if row.carried_from is not None)
                return Carried(life, None, copied)
            copied = 0
            for row in rows:
                if not _room(max_emitted, copied):
                    break
                record = {"life": life, "seq": copied, "attempt": row.attempt, "session": row.session, "row": row.row, "from": source}
                try:
                    _append(self.path, record)
                except OSError as exc:
                    raise CarryCut(Carried(life, source, copied)) from exc
                copied += 1
            self._read()
            return Carried(life, source, copied)

    def emit(self, row_json: Any, *, max_emitted: int | None, attempt: int, session: str) -> int | Refusal:
        """Emit a row (`emit`), whose JSON is `row_json`, of the session `session` of the attempt
        `attempt` into the current life, under the cap `max_emitted` of the task's kind (None: no
        cap): its number in that life, the number of rows the life held; or why it is refused,
        and nothing is written: `not_begun` when no life began, `ended` when the current life
        ended, `full` when it holds `max_emitted` rows and questions together."""
        if not self.path.exists():
            return "not_begun"
        with self._locked():
            life = self._current
            if life is None:
                return "not_begun"
            if life in self._ends:
                return "ended"
            held = len(self._rows.get(life, ()))
            if not _room(max_emitted, held + len(self._asks.get(life, ()))):
                return "full"
            _append(self.path, {"life": life, "seq": held, "attempt": attempt, "session": session, "row": row_json})
            return held

    def ask(self, question_json: Any, *, max_emitted: int | None, attempt: int, session: str) -> int | Refusal:
        """Ask a question (`ask`, the MCP tool `ask`), whose JSON is `question_json`, of the
        session `session` of the attempt `attempt` into the current life, under the cap
        `max_emitted` of the task's kind, which bounds its rows and questions together (None: no
        cap): the number of the question whose answer
        the tool asks for, or why it is refused, as an emit is (`not_begun`, `ended`, `full`),
        and nothing is written. When the life holds a question with the same JSON (`same_json`),
        that question's number, and nothing is written; else the number of questions the life
        held, and the question is appended under it."""
        if not self.path.exists():
            return "not_begun"
        with self._locked():
            life = self._current
            if life is None:
                return "not_begun"
            if life in self._ends:
                return "ended"
            held = self._asks.get(life, [])
            asked = canonical(question_json)
            for question in held:
                if canonical(question.question) == asked:
                    return question.number
            if not _room(max_emitted, len(held) + len(self._rows.get(life, ()))):
                return "full"
            number = len(held)
            _append(
                self.path,
                {"life": life, "asked": True, "number": number, "attempt": attempt, "session": session, "question": question_json},
            )
            return number

    def finish(self) -> None:
        """End the current life (`finish`), with how many rows it emitted: nothing when no life
        began or the current life ended."""
        if not self.path.exists():
            return
        with self._locked():
            life = self._current
            if life is not None and life not in self._ends:
                _append(self.path, {"life": life, "ended": True, "count": len(self._rows.get(life, ()))})


# The same, on the whole log: each function reads it through an `EmittedLog` of its own.


def current_life(log: str | os.PathLike[str]) -> int | None:
    """`EmittedLog.current_life` of the log at `log`."""
    return EmittedLog(log).current_life()


def rows_of(log: str | os.PathLike[str], life: int) -> list[Emitted]:
    """`EmittedLog.rows_of` of the log at `log`."""
    return list(EmittedLog(log).rows_of(life))


def told(log: str | os.PathLike[str]) -> list[Emitted]:
    """`EmittedLog.told` of the log at `log`."""
    return list(EmittedLog(log).told())


def asks_of(log: str | os.PathLike[str], life: int) -> list[Asked]:
    """`EmittedLog.asks_of` of the log at `log`."""
    return list(EmittedLog(log).asks_of(life))


def told_asks(log: str | os.PathLike[str]) -> list[Asked]:
    """`EmittedLog.told_asks` of the log at `log`."""
    return list(EmittedLog(log).told_asks())


def asks_after_of(log: str | os.PathLike[str], life: int) -> list[int] | None:
    """`EmittedLog.asks_after_of` of the log at `log`."""
    return EmittedLog(log).asks_after_of(life)


def ask(log: str | os.PathLike[str], question_json: Any, *, max_emitted: int | None, attempt: int, session: str) -> int | Refusal:
    """`EmittedLog.ask` of the log at `log`."""
    return EmittedLog(log).ask(question_json, max_emitted=max_emitted, attempt=attempt, session=session)


def complete(log: str | os.PathLike[str], life: int) -> bool:
    """`EmittedLog.complete` of the log at `log`."""
    return EmittedLog(log).complete(life)


def count_of(log: str | os.PathLike[str], life: int) -> int | None:
    """`EmittedLog.count_of` of the log at `log`."""
    return EmittedLog(log).count_of(life)


def began_with(log: str | os.PathLike[str]) -> str | None:
    """`EmittedLog.began_with` of the log at `log`."""
    return EmittedLog(log).began_with()


def begin(log: str | os.PathLike[str], fingerprint: str, life: int) -> int:
    """`EmittedLog.begin` of the log at `log`."""
    return EmittedLog(log).begin(fingerprint, life)


def carry(log: str | os.PathLike[str], fingerprint: str, life: int, *, max_emitted: int | None) -> Carried:
    """`EmittedLog.carry` of the log at `log`."""
    return EmittedLog(log).carry(fingerprint, life, max_emitted=max_emitted)


def emit(log: str | os.PathLike[str], row_json: Any, *, max_emitted: int | None, attempt: int, session: str) -> int | Refusal:
    """`EmittedLog.emit` of the log at `log`."""
    return EmittedLog(log).emit(row_json, max_emitted=max_emitted, attempt=attempt, session=session)


def finish(log: str | os.PathLike[str]) -> None:
    """`EmittedLog.finish` of the log at `log`."""
    EmittedLog(log).finish()


def end_line(log: str | os.PathLike[str]) -> None:
    """End the log's last line when its write was cut (`files.end_line`), under the lock: a
    tool call in another process may append meanwhile. `OSError` when it cannot be ended."""
    path = Path(log)
    with folder_locked(path):
        files.end_line(path)
