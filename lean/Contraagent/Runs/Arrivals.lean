import Contraagent.Runs.Notices

/-!
# The record of the order in which an `Arrivals` gave its items

What `src/contraagent/_internal/runs/arrivals.py` decides: the rows of a run's arrivals log
(`arrivals.jsonl`), and the record a resume reads of them. Flow code reads the items of several
sources in the order they arrive through an `Arrivals` (`contraagent.arrivals`, which
`Dispatch/Flow.lean` describes), and the order is the one place where the flow's path depends on
when a task finished. The run records it, so that a resume can give the flow code the same order.

An `Arrivals` is named by the id of the flow call that created it and by its number among the
`Arrivals` that flow call created, from 0; a flow call that runs again on a resume has the same id,
and its code creates its `Arrivals` in the same order. An `Arrivals` that follows its record writes
nothing; once it stops following it, it writes a row for each item it gives, with the item's place
and its mark, before the item reaches the flow code: the attempt of a result, the life of a row or of
a question, the ticket of the notice an outcome is of (its number in the task's notices log, or the
refusal it got as it was sent), and the number of a deadline. A reader applies
the rows of one `Arrivals` in order, each cutting the record to its place and then appending its
item (`recordOf`) and its mark (`marksOf`): an invocation that followed the record for a while and
then diverged keeps the record's items before the divergence. A row whose place is past the
record's end is not applied, for a row before it could not be written: the record ends at the
first place whose row is missing.
A resume reads the log once as the invocation begins, after it ended the line with no end
(`Log.endLine`).

The deadline of a time box (`contraagent.time_box`) is named by the id of the flow call that entered
the box and by the box's number among the boxes that flow call entered, from 0. As flow code enters
one, the run writes its deadline by the wall clock to the deadlines log of the run
(`deadlines.jsonl`, `DeadlineRow`) before the box exists, unless the log holds the time of that
deadline; a resume that keeps the deadlines (`deadline_from` of `run` or `chain`) reads the first
row of each deadline (`deadlineOf`) and gives the box that time, so that a box entered again in the
resume passes when it passed before. The deadlines log is a log of its own, beside the arrivals log, so that
a reader of either reads rows of one shape.

Left out: when a row was written, the JSON of its line, and the monitor's view of the record. A run
that resumes from another (`resume_from`) copies both logs (`Pipeline/Pipeline.lean`'s `resume`).
-/

namespace Contraagent

/-- An item an `Arrivals` gives the flow code: a row a task emitted, by the task's key and the
row's number among the rows the task emitted, from 0 (`row`); the outcome of a notice flow code sent
the task, by the task's key and the notice's place among the notices flow code sent the task in the
invocation, from 0 (`notice`); a question the task asked, by the task's key and the question's
number among the questions of its life, from 0 (`ask`); a deadline, by the id of the flow call that
made it and its number among the deadlines that flow call made (`deadline`), with the empty key, for
a deadline is of no task; or the task's result (`row`, `notice`, `ask` and `deadline` are `none`). -/
structure ArrivalItem where
  key : String
  row : Option Nat := none
  notice : Option Nat := none
  ask : Option Nat := none
  deadline : Option (String × Nat) := none
  deriving DecidableEq, Repr

deriving instance DecidableEq for Except

/-- What an item of an `Arrivals` is of (`ArrivalRow.mark`): of a result, the attempt, by the id of
the journal row of its attempt (`JournalRow.attemptId`, a string); of a row or a question, the life of
the task's emitted rows it is in (a number), which names the question with its number; of an outcome,
the ticket of the notice (`notice`, `NoticeTicket`): its number in the task's notices log, or the
refusal it got as it was sent, which is its outcome; of a deadline, its number among the deadlines its
flow call made (`deadline`). -/
inductive ArrivalMark where
  | attempt (id : String)
  | life (number : Nat)
  | notice (ticket : NoticeTicket)
  | deadline (number : Nat)
  deriving DecidableEq, Repr

/-- A row of the arrivals log (`ArrivalRow`): the `Arrivals` that the flow call of id `call`
created as its `arrivals`-th, from 0, gave `item` at the place `place`, from 0, of the items it
gave. `mark`: what the item is of, as the run knew it (`PipelineState.markOf`); `none` when
not known. -/
structure ArrivalRow where
  call : String
  arrivals : Nat
  place : Nat
  item : ArrivalItem
  mark : Option ArrivalMark := none
  deriving DecidableEq, Repr

/-- The record of the `Arrivals` that the flow call `call` created as its `arrivals`-th, once the
reader read one more row: a row of that `Arrivals` whose place is not past the record's end cuts
the record to its place, then appends its item; any other row leaves it as it was. -/
def ArrivalRow.apply (call : String) (arrivals : Nat) (record : List ArrivalItem) (row : ArrivalRow) :
    List ArrivalItem :=
  if row.call == call && row.arrivals == arrivals && decide (row.place ≤ record.length) then
    record.take row.place ++ [row.item]
  else record

/-- The marks of the record of that `Arrivals`, once the reader read one more row, as `apply` reads
its items: a row of it whose place is not past their end cuts them to its place, then appends its
mark. -/
def ArrivalRow.applyMark (call : String) (arrivals : Nat) (marks : List (Option ArrivalMark)) (row : ArrivalRow) :
    List (Option ArrivalMark) :=
  if row.call == call && row.arrivals == arrivals && decide (row.place ≤ marks.length) then
    marks.take row.place ++ [row.mark]
  else marks

/-- The record of that `Arrivals` after the rows `rows`, from the record `record`. -/
def recordAfter (record : List ArrivalItem) (rows : List ArrivalRow) (call : String) (arrivals : Nat) :
    List ArrivalItem :=
  rows.foldl (ArrivalRow.apply call arrivals) record

/-- What a reader reads of the rows `rows` for the `Arrivals` that the flow call `call` created as
its `arrivals`-th (`record_of`): its rows applied in order, from an empty record. -/
def recordOf (rows : List ArrivalRow) (call : String) (arrivals : Nat) : List ArrivalItem :=
  recordAfter [] rows call arrivals

/-- The marks of the record of that `Arrivals` after the rows `rows`, from the marks `marks`. -/
def marksAfter (marks : List (Option ArrivalMark)) (rows : List ArrivalRow) (call : String) (arrivals : Nat) :
    List (Option ArrivalMark) :=
  rows.foldl (ArrivalRow.applyMark call arrivals) marks

/-- The marks a reader reads of the rows `rows` for that `Arrivals`, place by place beside its record
(`record_of`): its rows applied in order, from none. -/
def marksOf (rows : List ArrivalRow) (call : String) (arrivals : Nat) : List (Option ArrivalMark) :=
  marksAfter [] rows call arrivals

/-- A row of the deadlines of the log (`DeadlineRow`): the flow call of id `call` made its
`number`-th deadline, from 0, to pass at `time` by the wall clock, an integer as a `Time` is. -/
structure DeadlineRow where
  call : String
  number : Nat
  time : Int
  deriving DecidableEq, Repr

/-- The time a reader reads of the rows `rows` for the `number`-th deadline of the flow call `call`
(`deadline_of`): that of its first row; `none` with no row of it. -/
def deadlineOf (rows : List DeadlineRow) (call : String) (number : Nat) : Option Int :=
  (rows.find? fun row => row.call == call && row.number == number).map (·.time)

end Contraagent
