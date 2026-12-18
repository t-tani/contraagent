import Contraagent.Dispatch.Task
import Contraagent.Runs.Arrivals

/-!
# The flow driver's record

What `FlowDriver` of `src/contraagent/_internal/dispatch/flow.py` decides by its own
record: the id of each flow call, which task it gives the queue and when, the order in
which it gives results and emitted rows to the flow code, how a flow call ends, which task
it cancels, and when it closes the flow calls that nothing will answer.

Flow code runs as asyncio Tasks on the driver's own event loop, and what the Tasks do
reaches the driver as calls. A function here is one such call: a Task is created (`start`,
`create`), flow code creates a task (`add`) or begins to wait for one (`wait`), the queue
finishes a task (`followUp`), the driver gives the flow code a result or an emitted row
(`give`), a Task is cancelled (`cancelled`) or ends (`ended`), and the driver's own steps
(`attach`, `closeStuck`, `endStuck`, `cancelRest`, `closeRest`). A task that declares
emitted rows emits them one by one while it runs, each final once emitted: the queue finds
a new one (`emitted`), flow code begins to read a task's rows through a new `EmittedRows`
(`iterate`), asks it for the next row (`nextRow`) in the flow call that created it and in
no other, or stops reading (`closeRows`) in any flow call. Flow code reads the items of several
sources in the order they arrive through an `Arrivals` (`contraagent.arrivals`): it creates one
(`arrivals`), adds a source to it (`addSource`), asks it for its next item (`nextArrival`) in the
flow call that created it, or closes it (`closeArrivals`). A task whose kind declares questions
asks them while it runs: the queue's poll finds a new one (`asked`), flow code begins to read a
task's questions through a new `Asks` (`iterateAsks`, `Pending.asks()`), asks it for the next
question (`nextAsk`) in the flow call that created it, closes it (`closeAsks`), or answers a
question it was given (`answer`, `Ask.answer`). Flow code awaits the outcome of a notice it sent a
task, by the notice's handle (`awaitOutcome`, `NoticeHandle.outcome`), or reads it as a source of an
`Arrivals`, and the run tells the driver of each notice whose outcome it knows (`decided`). Flow code
makes a deadline in a flow call (`deadline`, `contraagent.deadline`), and the run reads the clock
(`tick`) and lets the records of the `Arrivals` give the deadlines they name (`dueRecorded`). Which
call comes when is the business of asyncio and of the flow code, and is not described.

The driver gives the flow code each question of a task as it comes, and, as the task's result
comes, every question the result counts that it did not give yet (`followUp`), so every question
is given before the result: an `Asks` gives the questions of its task one by one, in their order,
from the first, and ends once the task's result was given. A question that comes while no flow
call has an open `Asks` of its task is answered at once, with no value (`asked`): the run sends
that answer (`Notices.noReader`). Flow code answers each question once: a second answer, or one to
a question it was not given, raises and changes nothing (`answer`). A task that waits for an
answer stops and is queued again (`Dispatch/Queue.lean`), so it is still to give its result:
`closeStuck` closes no flow call then. When the flow is quiescent and nothing but a task may answer
a flow call (`waitsForTasks`), the run answers with no value the question each waiting task waits
for (`Pipeline/Pipeline.lean`'s `closeAsked`), through `answer`, as flow code does.

A wait for the outcome of a notice ends at once when the run knows the outcome; else it goes on,
with its mark in `outcomeWaiters`, until the run tells the driver that it knows the outcome
(`decided`), in the step that lets the run know it: the run reads the outcome in the rows of the
task's notices log that it read (`Pipeline/Pipeline.lean`'s `knownOutcome`). A cancel of the flow
call ends the wait, as it ends a wait for a result. The task of the notice answers such a wait, by
a handing of the notice or at its end at the latest, so the driver counts it as it counts a wait for
the task's result: the task is open until its result is given (`answerable`), and a run tells the
driver of every outcome of the task before that (`Pipeline/Pipeline/Known.lean`).

The driver records every item it gives the flow code, a row, a result, a question, an outcome or a
deadline, in the order it gives them (`gave`): an `Arrivals` takes that order as the order its items
arrive. A source of an `Arrivals` is the rows of a task, its result, its questions, the outcome of a
notice flow code sent it, or a deadline (`ArrivalSource`). A question is given as an item as the
driver gives it to the flow code (`raiseAsks`), and an `Arrivals` that reads the questions of a task
reads them in the place of an `Asks`, open while it is (`readsAsks`). A deadline passes at its time by
the wall clock, which the run wrote before the deadline exists or read from its record
(`Runs/Arrivals.lean`); the driver gives it once the clock passes its time (`tick`), or, while an
`Arrivals` follows its record and the record names it at its place, without the clock
(`dueRecorded`), and notes which (`dueGiven`). While an open `Arrivals` waits for a deadline not
given, the driver closes no flow call as stuck (`deadlinePending`): the clock step will wake it. The item of an outcome names the notice by its task's key and its place among the
notices flow code sent the task in the invocation (`outcomeItem`). The driver gives it as the run
tells it that it knows the outcome (`decided`), in the step that lets the run know it, and wakes each
`Arrivals` that waits with it as a source. The outcome of a notice is no wait for its task: as a
source it gives the queue nothing, and closing the `Arrivals` cancels nothing for it.

As it is created, an `Arrivals` is given the record of the order in which an `Arrivals` of the same
flow call and number gave its items in an earlier invocation (`Runs/Arrivals.lean`). It follows the
record while the item the record names at its place is available from the record (`fromRecord`):
given to the flow code, and of known content. A result or a row is so when its task's result is a
skipped one, of the attempt the record marks, so that its content is what the record's invocation
gave; a row, also when the run carried it into the life that began in the current invocation
(`ArrivalsEnv.carried`) from the life the record marks; an outcome, when the run marks the notice the record marks, the same notice of the task's
notices log, whose outcome is final once decided. The `Arrivals` waits for that item while it may
still come so. It stops following the record at an item that is not the next of one of its sources,
or that can no longer be available from the record (`lost`): a row the run carried, once it or its
task's result was given otherwise; any other result or row, for its task started in the current
invocation, as the run told the driver (`started`), or its result was given otherwise; an outcome, given otherwise. From then on, and past the record's end, it gives the first
item the driver gave that it did not give; the driver records each such item with its place
(`arrivalRows`), which the run writes before the item reaches the flow code. A give of an item
wakes each `Arrivals` that waits with a source of its task (`wake`), or with the outcome given as a
source (`decided`), and its flow code asks it again. As the queue starts a task, the run tells the
driver (`started`), which wakes each `Arrivals` that waits with a source of the task in the same
way; when flow code asks again is not described.

The driver gives the flow code every result, whatever it ended with: no result closes the flow
call that waits for it (`give_calls`). A deferred result reaches the flow code as any other, past
the run's grace window too, and the flow code decides what follows; the driver closes a flow call
only when nothing will answer it (`closeStuck`), when flow code cancels its Task (`cancelled`) or
when the run is over (`cancelRest`).

Left out: a flow call's frontier and what reached it, which follow the callbacks of the
event loop; whether a flow call is on record; the unawaited tasks; time boxes; the errors
a flow call ends with; the value a wait gives, of a result or of an outcome; the value of each emitted row,
of which only the number of rows and their order are described; the value of each question and
of each answer, of which only the question's number is described; and the source and the value
each item of an `Arrivals` is given with, of which only its task and its number are described, and
of an outcome its notice's place.
-/

namespace Contraagent

/-- A flow call's place: the number of its top flow call, then its number in each parent
down to it. Its id is these numbers joined by dots (`0.1.2`). -/
abbrev FlowCallPath := List Nat

/-- The id of a flow call (`FlowCall.id`). -/
def FlowCallPath.id (path : FlowCallPath) : FlowCallId :=
  ".".intercalate (path.map toString)

/-- Whether a flow call runs, or how it ended (`FlowState`). -/
inductive FlowCallState where
  | running
  | returned
  | raised
  | closed
  deriving DecidableEq, Repr

/-- Whether a flow call that ended so lets go of the `cancelUnawaited` tasks it created
(`_LETS_GO`): it returned, or was closed. The driver cancels each that no flow call waits for any
more. One that raised keeps them, and they run to their end: the error may be one of flow code
that a resume, the code mended, goes past, and then uses their results. -/
def FlowCallState.letsGo : FlowCallState → Bool
  | .returned => true
  | .closed => true
  | _ => false

/-- One flow call (`FlowCall`), with what the driver decides by. `children`: how many Tasks
its code created. `closing`: the driver cancels it, so it ends `closed` whatever it ends
with. `cancelUnawaitedKeys`: the keys of the `cancelUnawaited` tasks it created or waited for. `arrivals`: how
many `Arrivals` its code created. `deadlines`: how many deadlines its code made. -/
structure FlowCall where
  path : FlowCallPath
  state : FlowCallState := .running
  children : Nat := 0
  closing : Bool := false
  cancelUnawaitedKeys : List Key := []
  arrivals : Nat := 0
  deadlines : Nat := 0
  deriving DecidableEq, Repr

/-- How a flow call's Task ended (`_task_done`): cancelled, with an exception, or with a
value. -/
inductive TaskEnd where
  | cancelled
  | raised
  | returned
  deriving DecidableEq, Repr

/-- A result as the driver keeps it: the task's key, how it ended, and how many rows the
task's life emitted in all (`emitted`): for a live result, those the run recorded by the
time the task ended; for the result of a task skipped on a resume, those its recorded life
had. `asked`: how many questions the task's life asked in all, counted as `emitted` is. `reason`:
of a task whose cancel the run recorded (`Pipeline/Pipeline.lean`'s `cancelTask`), the cancel's reason;
`none` for any other. Flow code reads a result with a reason as the cancel, in place of the task's
result, whatever stop the queue reported: `TaskFailed` with the stop `cancelled`, and the reason in its
`result.reason`. The stop kept here stays the queue's, and the rows and the questions the result counts
come before it. -/
structure FlowResult where
  key : Key
  stop : Stop
  emitted : Nat := 0
  asked : Nat := 0
  reason : Option String := none
  deriving DecidableEq, Repr

/-- Whether an `EmittedRows` still gives rows (`EmittedRows.state`): `open`; `ended`, once
it got every row of its task and the task's result was given; or `closed` before that, by
flow code (`aclose`, the exit of `async with`) or as its flow call ended. -/
inductive EmittedRowsState where
  | «open»
  | ended
  | closed
  deriving DecidableEq, Repr

/-- What flow code created to read a task's emitted rows (`EmittedRows`, what
`Pending.emitted()` returns), with what the driver decides by. `id`: its number, in the
order flow code created them. `key`: the task's. `call`: the flow call that created it.
`taken`: how many rows it got. `numbers`: the numbers of the rows it got, in the order it
got them; a row's number is its place among the rows its task emitted, from 0. `waiting`:
its flow code waits for its next row. -/
structure EmittedRows where
  id : Nat
  key : Key
  call : FlowCallPath
  taken : Nat := 0
  numbers : List Nat := []
  state : EmittedRowsState := .«open»
  waiting : Bool := false
  deriving DecidableEq, Repr

/-- What flow code created to read a task's questions (`Asks`, what `Pending.asks()` returns),
with what the driver decides by, as an `EmittedRows` is: `id`, its number, in the order flow code
created them; `key`, the task's; `call`, the flow call that created it; `taken`, how many
questions it gave; `numbers`, the numbers of the questions it gave, in the order it gave them; its
state, which an `EmittedRows` has too; `waiting`, its flow code waits for its next question. -/
structure Asks where
  id : Nat
  key : Key
  call : FlowCallPath
  taken : Nat := 0
  numbers : List Nat := []
  state : EmittedRowsState := .«open»
  waiting : Bool := false
  deriving DecidableEq, Repr

/-- What flow code gets when it asks an `EmittedRows` for its next row
(`EmittedRows.__anext__`): the row of that number at once, the end of the rows
(`StopAsyncIteration`), a wait for the next row, or a refusal (`RuntimeError`) when it asks
in a flow call other than the one that created the `EmittedRows`. -/
inductive NextRow where
  | row (number : Nat)
  | ended
  | waits
  | refused
  deriving DecidableEq, Repr

/-- A source of an `Arrivals` (an argument of `contraagent.arrivals`, of `Arrivals.add`): the rows
a task emits, through the `EmittedRows` of `id`, which the `Arrivals` reads in its place, so that
flow code reads it no more; the result of the task of `key`, through its `Pending`; the outcome
of a notice flow code sent the task of `key`, the `place`-th of the notices flow code sent the task
in the invocation, from 0, through the notice's handle (`NoticeHandle`); the questions the task of
`key` asks, through an `Asks` of it (`Pending.asks()`), which the `Arrivals` reads in its place, so
that it is open while the `Arrivals` is; or the `number`-th deadline that the flow call of id `call`
made, through the deadline (`contraagent.deadline`). -/
inductive ArrivalSource where
  | rows (id : Nat)
  | result (key : Key)
  | outcome (key : Key) (place : Nat)
  | asks (key : Key)
  | deadline (call : FlowCallId) (number : Nat)
  deriving DecidableEq, Repr

/-- Whether a source is of the task itself, its rows, its result or its questions, which an
`Arrivals` reads as the task runs: the flow call of the `Arrivals` counts the task among its own, and
the task is queued, as for a wait. Not the outcome of a notice to it, which the task answers by a
handing or by its end, nor a deadline, which is of no task. -/
def ArrivalSource.ofTask : ArrivalSource → Bool
  | .outcome _ _ => false
  | .deadline _ _ => false
  | _ => true

/-- The item of the outcome of the `place`-th notice flow code sent the task of `key`. -/
def outcomeItem (key : Key) (place : Nat) : ArrivalItem :=
  { key := key, notice := some place }

/-- The item of the question of number `number` of the task of `key`. -/
def askItem (key : Key) (number : Nat) : ArrivalItem :=
  { key := key, ask := some number }

/-- The item of the `number`-th deadline that the flow call of id `call` made. -/
def deadlineItem (call : FlowCallId) (number : Nat) : ArrivalItem :=
  { key := "", deadline := some (call, number) }

/-- Whether an item is a row or a result, which the driver counts by its task (`rowsGiven`,
`isDone`); not an outcome, a question or a deadline, which it keeps in the order given (`gave`). -/
def ArrivalItem.counted (item : ArrivalItem) : Bool :=
  item.notice.isNone && item.ask.isNone && item.deadline.isNone

/-- Whether an item has one of the shapes the driver gives: a row or a result (`counted`), an
outcome, a question, or a deadline, with the empty key; an item of the record of another shape is no
next item of any source (`FlowDriverState.offers`). -/
def ArrivalItem.wellFormed (item : ArrivalItem) : Bool :=
  match item.notice, item.ask, item.deadline with
  | none, none, none => true
  | some _, none, none => item.row.isNone
  | none, some _, none => item.row.isNone
  | none, none, some _ => item.row.isNone && item.key == ""
  | _, _, _ => false

/-- The source an item that is no row is of: the outcome of its notice, its deadline, the questions
of its task, or its task's result. -/
def ArrivalItem.source (item : ArrivalItem) : ArrivalSource :=
  match item.notice with
  | some place => .outcome item.key place
  | none =>
    match item.deadline with
    | some d => .deadline d.1 d.2
    | none => if item.ask.isSome then .asks item.key else .result item.key

/-- A deadline flow code made (`Deadline`, what `contraagent.deadline` returns): the flow call that
made it, its number among the deadlines that flow call made, from 0, and the time it passes, by the
wall clock, as the run wrote it or read it from its record. -/
structure Deadline where
  call : FlowCallPath
  number : Nat
  time : Time
  deriving DecidableEq, Repr

/-- The item of a deadline. -/
def Deadline.item (d : Deadline) : ArrivalItem :=
  deadlineItem (FlowCallPath.id d.call) d.number

/-- A deadline as a source. -/
def Deadline.source (d : Deadline) : ArrivalSource :=
  .deadline (FlowCallPath.id d.call) d.number

/-- Whether an `Arrivals` still gives items (`Arrivals.state`): `open`; `ended`, once every one
of its sources ended; or `closed` before that, by flow code (`aclose`, the exit of `async with`)
or as its flow call ended. -/
inductive ArrivalsState where
  | «open»
  | ended
  | closed
  deriving DecidableEq, Repr

/-- What flow code created to read the items of several sources in the order they arrive
(`Arrivals`, what `contraagent.arrivals` returns), with what the driver decides by. `id`: its
number, in the order flow code created them. `call`: the flow call that created it, and `number`
its number among the `Arrivals` that flow call created, from 0; the record names it by both.
`sources`: its sources, in the order flow code gave them. `taken`: the items it gave, in order.
`oracle`: the record it was given as it was created, and `marks`, beside it, the mark of the
attempt each item of the record is of. `follows`: it still follows the record. `waiting`: its flow
code waits for its next item. -/
structure Arrivals where
  id : Nat
  call : FlowCallPath
  number : Nat
  sources : List ArrivalSource := []
  taken : List ArrivalItem := []
  oracle : List ArrivalItem := []
  follows : Bool := true
  state : ArrivalsState := .«open»
  waiting : Bool := false
  marks : List (Option ArrivalMark) := []
  deriving DecidableEq, Repr

/-- The mark its record holds at its place, `taken.length`: of the attempt the record's item there is of. -/
def Arrivals.markAt (a : Arrivals) : Option ArrivalMark :=
  (a.marks[a.taken.length]?).join

/-- Whether the `Arrivals` `a` reads `rows`: one of its sources is that `EmittedRows`. -/
def Arrivals.reads (a : Arrivals) (rows : EmittedRows) : Bool :=
  a.sources.contains (.rows rows.id)

/-- What flow code gets when it asks an `Arrivals` for its next item (`Arrivals.__anext__`): the
item at once, the end of the items (`StopAsyncIteration`), a wait for the next item, or a refusal
(`RuntimeError`) when it asks in a flow call other than the one that created the `Arrivals`. -/
inductive NextArrival where
  | item (item : ArrivalItem)
  | ended
  | waits
  | refused
  deriving DecidableEq, Repr

/-- What the run answers a read of an `Arrivals`: the mark of what an item is of (`markOf`,
`FlowRun.mark_of`): of a result, the id of the journal row of its attempt; of a row, the life
of the task's emitted rows it is in, or, of a row the run carried, the life it carried it from; of an
outcome, the number of its notice in the task's notices log; `none` when the run knows none. And of
each key, how many rows the run carried into the life of the task's emitted rows that began in the
current invocation (`carried`, `FlowRun.carried_of`): 0 for a key it carried none of. -/
structure ArrivalsEnv where
  markOf : ArrivalItem → Option ArrivalMark
  carried : Key → Nat := fun _ => 0

/-- Whether `item` is a row numbered below the count `carried` gives of its key. -/
def carriedBelow (carried : Key → Nat) (item : ArrivalItem) : Bool :=
  match item.row with
  | some n => decide (n < carried item.key)
  | none => false

/-- Whether `item` is a row the run carried into the life of its task's emitted rows that began in the
current invocation: a row numbered below the count the run carried of its key. -/
def ArrivalsEnv.carriedRow (env : ArrivalsEnv) (item : ArrivalItem) : Bool :=
  carriedBelow env.carried item

/-- What asking `rows` for its next row does to it (`EmittedRows.__anext__`), while `count`
rows of its task were given to the flow code and `over` says whether the task's result was.
One that is not open ends, as it is. Else, while a row it did not get was given, it gets the
first of those at once; with none, it ends once the result was given, and waits for a row
before that. -/
def EmittedRows.next (rows : EmittedRows) (count : Nat) (over : Bool) : EmittedRows × NextRow :=
  if rows.state != .«open» then (rows, .ended)
  else if rows.taken < count then
    ({ rows with taken := rows.taken + 1, numbers := rows.numbers ++ [rows.taken], waiting := false },
      .row rows.taken)
  else if over then ({ rows with state := .ended, waiting := false }, .ended)
  else ({ rows with waiting := true }, .waits)

/-- What asking `asks` for its next question does to it (`Asks.__anext__`), while `count`
questions of its task were given to the flow code and `over` says whether the task's result
was: as `EmittedRows.next` does to the rows, the question of number `row`. -/
def Asks.next (asks : Asks) (count : Nat) (over : Bool) : Asks × NextRow :=
  if asks.state != .«open» then (asks, .ended)
  else if asks.taken < count then
    ({ asks with taken := asks.taken + 1, numbers := asks.numbers ++ [asks.taken], waiting := false },
      .row asks.taken)
  else if over then ({ asks with state := .ended, waiting := false }, .ended)
  else ({ asks with waiting := true }, .waits)

/-- The driver's record (`FlowDriver`). `calls`: every flow call, in the order of their
creation. `tops`: how many top flow calls were started. `running`: how many flow calls
run. `done`: every result given to the flow code, by key. `queuedKeys`: every key the
driver queued. `open`: the keys queued whose result was not given. `creators`: the
`cancelUnawaited` tasks whose result was not given, each with the flow call that created it.
`waiters`: the waits that go on, each the key and the flow call that waits, in the order
they began. `results`: the results not yet given, in the order they came. `replayed`: the
results of skipped tasks not yet given, each with its key's place on a resume and the
order it came in. `attached`: the queue is attached. `outbox`, `toCancel`: the tasks and
the cancels that wait for the queue. `sent`, `cancels`, `given`: the tasks given to the
queue, the keys cancelled on it and the results given to the flow code, the latest
first. `stuck`: the flow calls the latest `closeStuck` cancelled. `emittedGiven`: for each
key, how many of its rows were given to the flow code. `emittedKept`: the rows of running
tasks that came and were not given yet, the key of each, in the order they came.
`emittedRows`: every `EmittedRows` flow code created, in that order, and `emittedIds` how
many: the id of the next. `gave`: every item given to the flow code, a row or a result, in the
order it was given. `arrivalsMade`: every `Arrivals` flow code created, in that order, and
`arrivalsIds` how many: the id of the next. `arrivalRows`: each item an `Arrivals` gave while it
did not follow its record, as the row the run records of it, the latest first. `startedKeys`: the
keys whose tasks the queue started in the current invocation, as the run told the driver
(`started`). `asksGiven`: for each key, how many of its questions were given to the flow code.
`asksMade`: every `Asks` flow code created, in that order, and `asksIds` how many: the id of the
next. `answered`: each question that got an answer, by its key and its number, in the order they
got it: from flow code, or from the driver with no value. `outcomeWaiters`: the waits for the outcome
of a notice that go on, each the notice's handle, the key of its task and the flow call that waits,
in the order they began. `deadlines`: every deadline flow code made, in that order. `deadlineRows`:
the row of each deadline whose time the run writes as flow code makes it, for no record holds it,
the latest first. `dueGiven`: each deadline given to the flow code, in the order given, with the
reading of the clock that gave it, or `none` when the record of an `Arrivals` gave it (`due`). -/
structure FlowDriverState where
  calls : List FlowCall := []
  tops : Nat := 0
  running : Nat := 0
  done : List FlowResult := []
  queuedKeys : List Key := []
  «open» : List Key := []
  creators : List (Key × FlowCallPath) := []
  waiters : List (Key × FlowCallPath) := []
  results : List FlowResult := []
  replayed : List (Nat × Nat × FlowResult) := []
  arrived : Nat := 0
  attached : Bool := false
  outbox : List Key := []
  toCancel : List Key := []
  sent : List Key := []
  cancels : List Key := []
  given : List Key := []
  stuck : List FlowCallPath := []
  emittedGiven : List (Key × Nat) := []
  emittedKept : List Key := []
  emittedRows : List EmittedRows := []
  emittedIds : Nat := 0
  gave : List ArrivalItem := []
  arrivalsMade : List Arrivals := []
  arrivalsIds : Nat := 0
  arrivalRows : List ArrivalRow := []
  startedKeys : List Key := []
  asksGiven : List (Key × Nat) := []
  asksMade : List Asks := []
  asksIds : Nat := 0
  answered : List (Key × Nat) := []
  outcomeWaiters : List (Nat × Key × FlowCallPath) := []
  deadlines : List Deadline := []
  deadlineRows : List DeadlineRow := []
  dueGiven : List (Deadline × Option Time) := []
  deriving Repr

namespace FlowDriverState

def callOf (s : FlowDriverState) (path : FlowCallPath) : Option FlowCall :=
  s.calls.find? (·.path == path)

/-- The record with one flow call changed. -/
def setCall (s : FlowDriverState) (path : FlowCallPath) (change : FlowCall → FlowCall) : FlowDriverState :=
  { s with calls := s.calls.map fun call => if call.path == path then change call else call }

/-- Whether a result of `key` was given to the flow code. -/
def isDone (s : FlowDriverState) (key : Key) : Bool :=
  s.done.any (·.key == key)

/-- How many rows of `key` were given to the flow code. -/
def rowsGiven (s : FlowDriverState) (key : Key) : Nat :=
  (s.emittedGiven.lookup key).getD 0

/-- How many questions of `key` were given to the flow code. -/
def asksGivenOf (s : FlowDriverState) (key : Key) : Nat :=
  (s.asksGiven.lookup key).getD 0

/-- Whether a flow call reads the questions of `key`: an `Asks` of `key` is open, or an open `Arrivals`
reads one (`ArrivalSource.asks`). -/
def readsAsks (s : FlowDriverState) (key : Key) : Bool :=
  s.asksMade.any (fun asks => asks.key == key && asks.state == .«open»)
    || s.arrivalsMade.any fun a => a.state == .«open» && a.sources.contains (.asks key)

/-- The `Asks` of `key` once the questions of `key` given to the flow code went from `count` to
more: each open one that waits got every question given before, and gets the next, number
`count`. -/
def feedAsks (made : List Asks) (key : Key) (count : Nat) : List Asks :=
  made.map fun asks =>
    if asks.key == key && asks.state == .«open» && asks.waiting && asks.taken == count then
      { asks with taken := asks.taken + 1, numbers := asks.numbers ++ [asks.taken], waiting := false }
    else asks

/-- Whether an `EmittedRows` of `key` is open. -/
def readsRows (s : FlowDriverState) (key : Key) : Bool :=
  s.emittedRows.any fun rows => rows.key == key && rows.state == .«open»

/-- Whether an open `Arrivals` has the result of `key` among its sources and did not give it. -/
def awaitsResult (s : FlowDriverState) (key : Key) : Bool :=
  s.arrivalsMade.any fun a => a.state == .«open» && a.sources.contains (.result key) && !a.taken.contains { key := key }

/-- Whether a flow call waits for the task of `key`: a wait for it goes on, an `EmittedRows` of it
is open, or an open `Arrivals` waits for its result. -/
def waitedFor (s : FlowDriverState) (key : Key) : Bool :=
  s.waiters.any (·.1 == key) || s.readsRows key || s.awaitsResult key

/-- Whether an `Arrivals` reads the `EmittedRows` of `id`. -/
def inArrivals (s : FlowDriverState) (id : Nat) : Bool :=
  s.arrivalsMade.any fun a => a.sources.contains (.rows id)

/-- Whether an open `Arrivals` reads the `EmittedRows` of `id`. -/
def readByOpen (s : FlowDriverState) (id : Nat) : Bool :=
  s.arrivalsMade.any fun a => a.state == .«open» && a.sources.contains (.rows id)

/-- Whether the `Arrivals` `a` reads an `EmittedRows` of `key`. -/
def readsOf (s : FlowDriverState) (a : Arrivals) (key : Key) : Bool :=
  s.emittedRows.any fun rows => a.reads rows && rows.key == key

/-- Whether the `Arrivals` `a` has a source of the task of `key`: an `EmittedRows` of it, its
result, or its questions. -/
def sourceOf (s : FlowDriverState) (a : Arrivals) (key : Key) : Bool :=
  a.sources.contains (.result key) || s.readsOf a key || a.sources.contains (.asks key)

/-- The `Arrivals` that the flow calls `affected` created no longer wait: their flow code was
cancelled. -/
def unwaitArrivals (made : List Arrivals) (affected : FlowCallPath → Bool) : List Arrivals :=
  made.map fun a => if affected a.call then { a with waiting := false } else a

/-- The `Arrivals` that wait and have a source of `key` no longer wait: the driver gave the flow
code an item of that task, and their flow code asks them again. -/
def wake (s : FlowDriverState) (key : Key) : List Arrivals :=
  s.arrivalsMade.map fun a => if a.waiting && s.sourceOf a key then { a with waiting := false } else a

/-- The items of the questions of `key` numbered from `start`, `count` of them, in their order. -/
def askItems (key : Key) (start count : Nat) : List ArrivalItem :=
  (List.range' start count).map (askItem key)

/-- The record once the questions of `key` given to the flow code are at least `count`: when
fewer were, they are `count`, the `Asks` that wait get the next (`feedAsks`), the questions given are
given as items too, in their order (`gave`), and each `Arrivals` that waits with a source of the task
no longer waits (`wake`). -/
def raiseAsks (s : FlowDriverState) (key : Key) (count : Nat) : FlowDriverState :=
  { s with
    asksGiven := if count ≤ s.asksGivenOf key then s.asksGiven else (key, count) :: s.asksGiven.filter (·.1 != key)
    asksMade := if count ≤ s.asksGivenOf key then s.asksMade else feedAsks s.asksMade key (s.asksGivenOf key)
    gave := if count ≤ s.asksGivenOf key then s.gave else s.gave ++ askItems key (s.asksGivenOf key) (count - s.asksGivenOf key)
    arrivalsMade := if count ≤ s.asksGivenOf key then s.arrivalsMade else s.wake key }

/-- The `Asks` that the flow calls `affected` created no longer wait: their flow code was
cancelled. They stay open. -/
def unwaitAsks (made : List Asks) (affected : FlowCallPath → Bool) : List Asks :=
  made.map fun asks => if affected asks.call then { asks with waiting := false } else asks

/-- The `EmittedRows` that the flow calls `affected` created no longer wait: their flow
code was cancelled. They stay open. -/
def unwaitRows (rows : List EmittedRows) (affected : FlowCallPath → Bool) : List EmittedRows :=
  rows.map fun r => if affected r.call then { r with waiting := false } else r

/-- A Task is created (`_make_task`): a new flow call, running. With `parent`, the flow
call whose code creates it, it is the next of the parent's; without, the next top flow
call. With its path. -/
def create (s : FlowDriverState) (parent : Option FlowCallPath) : FlowDriverState × FlowCallPath :=
  match parent with
  | none =>
    ({ s with calls := s.calls ++ [{ path := [s.tops] }], tops := s.tops + 1, running := s.running + 1 }, [s.tops])
  | some up =>
    let number := ((s.callOf up).map (·.children)).getD 0 + 1
    ({ (s.setCall up fun call => { call with children := number }) with
        calls := (s.setCall up fun call => { call with children := number }).calls ++ [{ path := up ++ [number] }]
        running := s.running + 1 },
      up ++ [number])

/-- Give a task to the queue, once (`_enqueue`): a key that was queued, or whose result was
given, is not queued again. Before the queue is attached, the task waits for it. -/
def enqueue (s : FlowDriverState) (key : Key) : FlowDriverState :=
  if s.queuedKeys.contains key || s.isDone key then s
  else
    let s := { s with queuedKeys := s.queuedKeys ++ [key], «open» := s.«open» ++ [key] }
    if s.attached then { s with sent := key :: s.sent } else { s with outbox := s.outbox ++ [key] }

/-- The flow call `call` counts the task of `key` among its own, to cancel it when the flow
call returns or is closed (`FlowCall._cancel_unawaited_keys`). -/
def own (s : FlowDriverState) (call : FlowCallPath) (key : Key) : FlowDriverState :=
  s.setCall call fun c =>
    { c with cancelUnawaitedKeys := if c.cancelUnawaitedKeys.contains key then c.cancelUnawaitedKeys
      else key :: c.cancelUnawaitedKeys }

/-- The record once flow code created a task in the flow call `call`, before the task is
queued (`add`): a `cancelUnawaited` task whose result was not given and that has no creator yet
gets the flow call as its creator. -/
def created (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) (cancelUnawaited : Bool) : FlowDriverState :=
  match call with
  | some path =>
    if cancelUnawaited && !s.isDone key && !s.creators.any (·.1 == key) then
      { (s.own path key) with creators := s.creators ++ [(key, path)] }
    else s
  | none => s

/-- Flow code creates a task (`add`), in the flow call `call`: the task has its creator
(`created`), and is given to the queue (`enqueue`). -/
def add (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) (cancelUnawaited : Bool) : FlowDriverState :=
  (s.created call key cancelUnawaited).enqueue key

/-- A flow call that waits for a `cancelUnawaited` task with a creator counts it among its own
(`_waiting`). -/
def ownWaited (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) : FlowDriverState :=
  match call with
  | some path => if s.creators.any (·.1 == key) then s.own path key else s
  | none => s

/-- The record once the flow call `call` waits for the task of `key`, before the task is
queued (`_waiting`). -/
def waiting (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) : FlowDriverState :=
  match call with
  | some path => { s with waiters := s.waiters ++ [(key, path)] }
  | none => s

/-- Flow code begins to wait for a task (`_waiting`), in the flow call `call`: with whether
its result was given before, so that the wait ends at once. Else the wait goes on, and the
task is given to the queue when it was not. -/
def wait (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) : FlowDriverState × Bool :=
  if (s.ownWaited call key).isDone key then (s.ownWaited call key, true)
  else (((s.ownWaited call key).waiting call key).enqueue key, false)

/-- The queue found a new row that the running task of `key` emitted (`emitted`): it is kept
for the flow code. A row of a key whose result was given is not. -/
def emitted (s : FlowDriverState) (key : Key) : FlowDriverState :=
  if s.isDone key then s else { s with emittedKept := s.emittedKept ++ [key] }

/-- Flow code begins to read the emitted rows of a task (`Pending.emitted()`), in the flow
call `call`: a new `EmittedRows`, open, with the next id. As a wait does, a `cancelUnawaited`
task with a creator is counted among the flow call's own (`ownWaited`), and the task is
given to the queue when it was not (`enqueue`). With the id. -/
def iterate (s : FlowDriverState) (call : FlowCallPath) (key : Key) : FlowDriverState × Nat :=
  let s := s.ownWaited (some call) key
  (FlowDriverState.enqueue
      { s with emittedRows := s.emittedRows ++ [{ id := s.emittedIds, key := key, call := call }],
               emittedIds := s.emittedIds + 1 }
      key,
    s.emittedIds)

/-- Flow code in the flow call `call` asks the `EmittedRows` of `id` for its next row
(`EmittedRows.__anext__`, `_next_row`): what `EmittedRows.next` does to it, and what the flow
code gets. An `EmittedRows` is read in the flow call that created it, and by no `Arrivals`: in
another flow call, or of an `EmittedRows` that an `Arrivals` reads in its place, the read is
refused (`RuntimeError`) and nothing changes, whatever the state of the `EmittedRows`. With no
`EmittedRows` of that id, nothing changes and it ends. -/
def nextRow (s : FlowDriverState) (call : FlowCallPath) (id : Nat) : FlowDriverState × NextRow :=
  match s.emittedRows.find? (·.id == id) with
  | none => (s, .ended)
  | some rows =>
    if rows.call != call || s.inArrivals id then (s, .refused)
    else
      ({ s with
          emittedRows := s.emittedRows.map fun r =>
            if r.id == id then (r.next (s.rowsGiven r.key) (s.isDone r.key)).1 else r },
        (rows.next (s.rowsGiven rows.key) (s.isDone rows.key)).2)

/-- The queue finished a task (`follow_up`): the result is kept for the flow code. That of
a skipped task whose key has a place on a resume (`replay`) is kept by that place. Every question
the result counts that was not given yet is given to the flow code (`raiseAsks`), before the
result: as the result of a task a resume skipped comes, the questions its recorded life asked. -/
def followUp (replay : List (Key × Nat)) (s : FlowDriverState) (result : FlowResult) : FlowDriverState :=
  (match (if result.stop == Stop.skipped then replay.lookup result.key else none) with
  | some place => { s with replayed := s.replayed ++ [(place, s.arrived, result)], arrived := s.arrived + 1 }
  | none => { s with results := s.results ++ [result] }).raiseAsks result.key result.asked

/-- Of two kept results of skipped tasks, each with its key's place on a resume and the
order it came in, the one given first: the one with the lower place, and of two with one
place the one that came first. -/
def earlier (best entry : Nat × Nat × FlowResult) : Nat × Nat × FlowResult :=
  if entry.1 < best.1 || (entry.1 == best.1 && entry.2.1 < best.2.1) then entry else best

/-- The result the flow code is given next (`_run_flows`): that of a skipped task with the
least place on a resume, the first that came of two with one place; with none of those,
the result that came first. -/
def next (s : FlowDriverState) : Option FlowResult :=
  match s.replayed with
  | first :: rest => some (rest.foldl earlier first).2.2
  | [] => s.results.head?

/-- Take the next result out of those kept: that one, once. -/
def takeNext (s : FlowDriverState) : FlowDriverState :=
  match s.replayed with
  | first :: rest => { s with replayed := s.replayed.erase (rest.foldl earlier first) }
  | [] => { s with results := s.results.drop 1 }

/-- The flow code gets `result` (`_give`): the waits for its key end. But for the result of
a refused duplicate, whose key's own result is still to come, the key is done, no longer
open and has no creator, each open `EmittedRows` of the key that waits for a row
ends, and so does each open `Asks` of the key that waits for a question, the result is given
(`gave`), and each `Arrivals` that waits with a source of the key no longer waits (`wake`). -/
def got (s : FlowDriverState) (result : FlowResult) : FlowDriverState :=
  if result.stop == Stop.duplicateKey then
    { s with given := result.key :: s.given, waiters := s.waiters.filter (·.1 != result.key) }
  else
    { s with
      given := result.key :: s.given
      waiters := s.waiters.filter (·.1 != result.key)
      done := s.done.filter (·.key != result.key) ++ [result]
      «open» := s.«open».filter (· != result.key)
      creators := s.creators.filter (·.1 != result.key)
      emittedRows := s.emittedRows.map fun rows =>
        if rows.key == result.key && rows.state == .«open» && rows.waiting then
          { rows with state := .ended, waiting := false }
        else rows
      gave := s.gave ++ [{ key := result.key }]
      arrivalsMade := s.wake result.key
      asksMade := s.asksMade.map fun asks =>
        if asks.key == result.key && asks.state == .«open» && asks.waiting then
          { asks with state := .ended, waiting := false }
        else asks }

/-- Give the flow code the next row of `key` (`_give`): one more of its rows was given,
each open `EmittedRows` of the key that waits for that row gets it, the row is given (`gave`),
and each `Arrivals` that waits with a source of the key no longer waits (`wake`). -/
def giveRow (s : FlowDriverState) (key : Key) : FlowDriverState :=
  { s with
    emittedGiven := (key, s.rowsGiven key + 1) :: s.emittedGiven.filter (·.1 != key)
    emittedRows := s.emittedRows.map fun rows =>
      if rows.key == key && rows.state == .«open» && rows.waiting && rows.taken == s.rowsGiven key then
        { rows with taken := rows.taken + 1, numbers := rows.numbers ++ [rows.taken], waiting := false }
      else rows
    gave := s.gave ++ [{ key := key, row := some (s.rowsGiven key) }]
    arrivalsMade := s.wake key }

/-- Give the flow code the next row or result (`_run_flows`, `_give`): a row that came,
the first first; with none, the next result (`next`), after each row its task emitted. While
the key of that result has rows the flow code was not given and its result was not given
before, a row of the key is given in its place, and the result is kept. With the key given,
when a row or a result was kept. -/
def give (s : FlowDriverState) : FlowDriverState × Option Key :=
  match s.emittedKept with
  | key :: rest => ({ s with emittedKept := rest }.giveRow key, some key)
  | [] =>
    match s.next with
    | none => (s, none)
    | some result =>
      if !s.isDone result.key && s.rowsGiven result.key < result.emitted then (s.giveRow result.key, some result.key)
      else (s.takeNext.got result, some result.key)

/-- The Task of a flow call was cancelled (`Task.cancel`): the wait it was in ends, with
no result, as does a wait for an outcome, and its `EmittedRows`, its `Arrivals` and its `Asks` no
longer wait. -/
def cancelled (s : FlowDriverState) (call : FlowCallPath) : FlowDriverState :=
  { s with waiters := s.waiters.filter (·.2 != call), emittedRows := unwaitRows s.emittedRows (· == call),
           arrivalsMade := unwaitArrivals s.arrivalsMade (· == call), asksMade := unwaitAsks s.asksMade (· == call),
           outcomeWaiters := s.outcomeWaiters.filter (·.2.2 != call) }

/-- Cancel the `cancelUnawaited` task of `key` on the queue (`queue.cancel`): it has no creator any
more. Before the queue is attached, the cancel waits for it. -/
def cancelTask (s : FlowDriverState) (key : Key) : FlowDriverState :=
  if s.attached then { s with creators := s.creators.filter (·.1 != key), cancels := key :: s.cancels }
  else { s with creators := s.creators.filter (·.1 != key), toCancel := s.toCancel ++ [key] }

/-- Cancel the `cancelUnawaited` task of `key` when the flow call that created it returned or was
closed (`FlowCallState.letsGo`), no result of it was given and no flow call waits for it
(`_cancel_unwaited`): no wait for it goes on, no `EmittedRows` of it is open and no open `Arrivals`
waits for its result. -/
def cancelUnwaited (s : FlowDriverState) (key : Key) : FlowDriverState :=
  match s.creators.lookup key with
  | none => s
  | some creator =>
    if !((s.callOf creator).any (·.state.letsGo)) || s.isDone key then s
    else if s.waitedFor key then s
    else s.cancelTask key

/-- The record once the `EmittedRows` of `id` is closed and no longer waits. -/
def closedRows (s : FlowDriverState) (id : Nat) : FlowDriverState :=
  { s with
    emittedRows := s.emittedRows.map fun r => if r.id == id then { r with state := .closed, waiting := false } else r }

/-- Flow code closes the `EmittedRows` of `id` (`EmittedRows.aclose`, the exit of
`async with`), in any flow call. One that is open is closed and no longer waits
(`closedRows`): a read of it that waits ends. When it was
open, its task is `cancelUnawaited` and has a creator, and no flow call waits for the task any
more, the task is cancelled (`cancelTask`): the flow code stopped reading its rows before
their end. The flow call that created the task need not be closed for this. One that an
open `Arrivals` reads is closed through the `Arrivals` alone: closing it is refused
(`RuntimeError`), and nothing changes (`readByOpen`). -/
def closeRows (s : FlowDriverState) (id : Nat) : FlowDriverState :=
  match s.emittedRows.find? (·.id == id) with
  | none => s
  | some rows =>
    if rows.state != .«open» || s.readByOpen id then s
    else if (s.creators.lookup rows.key).isSome && !(s.closedRows id).waitedFor rows.key then
      (s.closedRows id).cancelTask rows.key
    else s.closedRows id

/-- How a flow call ends, by how its Task ended (`_task_done`): `closed` when the Task was
cancelled or the driver was closing it. -/
def endState (closing : Bool) : TaskEnd → FlowCallState
  | .cancelled => .closed
  | .raised => if closing then .closed else .raised
  | .returned => if closing then .closed else .returned

/-- Every open `EmittedRows` that the flow call `call` created is closed, as the flow call
ends. -/
def closeRowsOf (rows : List EmittedRows) (call : FlowCallPath) : List EmittedRows :=
  rows.map fun r => if r.call == call && r.state == .«open» then { r with state := .closed, waiting := false } else r

/-- Every open `Asks` that the flow call `call` created is closed and no longer waits, as the flow
call ends. -/
def closeAsksOf (made : List Asks) (call : FlowCallPath) : List Asks :=
  made.map fun asks => if asks.call == call && asks.state == .«open» then { asks with state := .closed, waiting := false } else asks

/-- Every open `Arrivals` that the flow call `call` created is closed and no longer waits, as the
flow call ends. -/
def closeArrivalsOf (made : List Arrivals) (call : FlowCallPath) : List Arrivals :=
  made.map fun a => if a.call == call && a.state == .«open» then { a with state := .closed, waiting := false } else a

/-- A flow call ends in `state` (`_end`): one flow call fewer runs, and each open
`EmittedRows`, each open `Arrivals` and each open `Asks` it created is closed (`closeRowsOf`,
`closeArrivalsOf`, `closeAsksOf`), which cancels no task by itself. When
the flow call returns or is closed (`FlowCallState.letsGo`), each `cancelUnawaited` task it created or
waited for is cancelled if nothing waits for it (`cancelUnwaited`), in the order of the keys: a flow
call that returns and one that is closed cancel the same tasks (`endCall_returned`). One that raises
cancels none. A flow call that had ended stays as it is. -/
def endCall (s : FlowDriverState) (call : FlowCallPath) (state : FlowCallState) : FlowDriverState :=
  match s.callOf call with
  | none => s
  | some found =>
    if found.state != .running then s
    else
      let s := { (s.setCall call fun c => { c with state := state }) with
        running := s.running - 1, emittedRows := closeRowsOf s.emittedRows call,
        arrivalsMade := closeArrivalsOf s.arrivalsMade call, asksMade := closeAsksOf s.asksMade call }
      if state.letsGo then
        (found.cancelUnawaitedKeys.mergeSort fun a b => decide (a ≤ b)).foldl cancelUnwaited s
      else s

/-- The Task of a flow call ended (`_task_done`). With the state the flow call ends in,
when it ran. -/
def ended (s : FlowDriverState) (call : FlowCallPath) (how : TaskEnd) : FlowDriverState × Option FlowCallState :=
  match s.callOf call with
  | none => (s, none)
  | some found =>
    if found.state != .running then (s, none)
    else (s.endCall call (endState found.closing how), some (endState found.closing how))

/-- The queue is attached (`attach`): the tasks and the cancels that waited go to it. -/
def attach (s : FlowDriverState) : FlowDriverState :=
  { s with attached := true, sent := s.outbox.reverse ++ s.sent, outbox := [],
           cancels := s.toCancel.reverse ++ s.cancels, toCancel := [] }

/-- Whether a flow call still runs (`alive`). -/
def alive (s : FlowDriverState) : Bool :=
  decide (s.running > 0)

/-- Whether an open `Arrivals` has a deadline as a source that was not given: the clock gives it
once its time passes, and so may answer the flow call that reads the `Arrivals`. -/
def deadlinePending (s : FlowDriverState) : Bool :=
  s.arrivalsMade.any fun a => a.state == .«open» && a.sources.any fun source =>
    match source with
    | .deadline call number => !s.gave.contains (deadlineItem call number)
    | _ => false

/-- Whether something may still answer a flow call: a callback of the flow loop is ready
(`ready`), a result or a row is kept, or a task the driver queued is still to give its
result. -/
def answerable (s : FlowDriverState) (ready : Bool) : Bool :=
  ready || !s.results.isEmpty || !s.replayed.isEmpty || !s.«open».isEmpty || !s.emittedKept.isEmpty

/-- When the flows are quiescent, nothing is still to give a result, and no open `Arrivals` waits
for a deadline the clock is still to give (`deadlinePending`), close every flow call that runs
(`_close_stuck`): nothing will answer any of them. A flow call that waits for a deadline is not
closed: the clock step gives the deadline once its time passes, and wakes it. The flow calls closed
are cancelled, so their waits end, those for an outcome too, and their `EmittedRows`, their
`Arrivals` and their `Asks` no longer wait; whether any was. -/
def closeStuck (s : FlowDriverState) (ready : Bool) : FlowDriverState × Bool :=
  if s.running == 0 || s.answerable ready || s.deadlinePending then (s, false)
  else
    let stuck := (s.calls.filter (·.state == .running)).map (·.path)
    ({ s with
        calls := s.calls.map fun call => if call.state == .running then { call with closing := true } else call
        waiters := s.waiters.filter fun waiter => !stuck.contains waiter.2
        stuck := stuck
        emittedRows := unwaitRows s.emittedRows stuck.contains
        arrivalsMade := unwaitArrivals s.arrivalsMade stuck.contains
        asksMade := unwaitAsks s.asksMade stuck.contains
        outcomeWaiters := s.outcomeWaiters.filter fun waiter => !stuck.contains waiter.2.2 },
      true)

/-- Once the flow calls that `closeStuck` cancelled had their turn (`_end_stuck`): those
that still run, while still nothing may answer them, end `closed`. Their code went on after
the cancellation and waits again; it does not keep the run from ending. -/
def endStuck (s : FlowDriverState) (ready : Bool) : FlowDriverState :=
  if s.answerable ready then { s with stuck := [] }
  else s.stuck.foldl (fun s path => s.endCall path .closed) { s with stuck := [] }

/-- The run is over (`_cancel_rest`): every flow call that runs is closing, and every Task
is cancelled, so no wait goes on, none for an outcome either, and no `EmittedRows`, no `Arrivals`
and no `Asks` waits. -/
def cancelRest (s : FlowDriverState) : FlowDriverState :=
  { s with
    calls := s.calls.map fun call => if call.state == .running then { call with closing := true } else call
    waiters := []
    emittedRows := unwaitRows s.emittedRows fun _ => true
    arrivalsMade := unwaitArrivals s.arrivalsMade fun _ => true
    asksMade := unwaitAsks s.asksMade fun _ => true
    outcomeWaiters := [] }

/-- Every flow call that still runs ends `closed` (`_close_rest`). -/
def closeRest (s : FlowDriverState) : FlowDriverState :=
  ((s.calls.filter (·.state == .running)).map (·.path)).foldl (fun s path => s.endCall path .closed) s

/-- The queue started the task of `key` in the current invocation (`FlowDriver._started`), as the run
tells the driver once the queue reports the `start`: what the task gives from now on is new, so no
`Arrivals` takes an item of it from its record (`lost`); and each `Arrivals` that waits with a
source of the task no longer waits (`wake`), so that its flow code asks it again. -/
def started (s : FlowDriverState) (key : Key) : FlowDriverState :=
  { s with
    startedKeys := if s.startedKeys.contains key then s.startedKeys else s.startedKeys ++ [key]
    arrivalsMade := s.wake key }

/-! ## Arrivals -/

/-- The `Arrivals` of `id`. -/
def arrivalsOf (s : FlowDriverState) (id : Nat) : Option Arrivals :=
  s.arrivalsMade.find? (·.id == id)

/-- The record with the `Arrivals` of `id` changed. -/
def setArrivals (s : FlowDriverState) (id : Nat) (change : Arrivals → Arrivals) : FlowDriverState :=
  { s with arrivalsMade := s.arrivalsMade.map fun a => if a.id == id then change a else a }

/-- The number of the next `Arrivals` that the flow call `call` creates: how many it created. -/
def nextNumber (s : FlowDriverState) (call : FlowCallPath) : Nat :=
  ((s.callOf call).map (·.arrivals)).getD 0

/-- The key of the items of a source: of the task of its `EmittedRows`, of its result, of the
notice of its outcome, or of its questions; of a deadline, the empty key its item has, for a
deadline is of no task. -/
def sourceKey (s : FlowDriverState) : ArrivalSource → Option Key
  | .rows id => (s.emittedRows.find? (·.id == id)).map (·.key)
  | .result key => some key
  | .outcome key _ => some key
  | .asks key => some key
  | .deadline _ _ => some ""

/-- Whether `source` may join the `Arrivals` `a` (`Arrivals.add`): an `EmittedRows` that the flow
call of `a` created, that no `Arrivals` reads, on which no read waits, and of a task of which `a`
reads no other rows; a result, an outcome or the questions of a task that `a` does not have; or a
deadline that flow code made and that `a` does not have. -/
def fits (s : FlowDriverState) (a : Arrivals) : ArrivalSource → Bool
  | .rows id =>
    match s.emittedRows.find? (·.id == id) with
    | none => false
    | some rows => rows.call == a.call && !s.inArrivals id && !rows.waiting && !s.readsOf a rows.key
  | .result key => !a.sources.contains (.result key)
  | .outcome key place => !a.sources.contains (.outcome key place)
  | .asks key => !a.sources.contains (.asks key)
  | .deadline call number =>
    s.deadlines.any (fun d => d.source == .deadline call number) && !a.sources.contains (.deadline call number)

/-- Flow code adds `source` to the `Arrivals` of `id` (`Arrivals.add`): to one that is open and that
the source may join (`fits`). A source that may not join it is refused (`ValueError`; an
`Arrivals` that is not open, `RuntimeError`), and nothing changes. The `Arrivals` no longer waits,
as an item of the new source may be given already: its flow code asks it again. As `iterate` does,
the task of a source of the task itself (`ofTask`) is counted among the own of the flow call of the
`Arrivals` (`ownWaited`), and given to the queue when it was not (`enqueue`). The outcome of a notice
is not a wait for its task, as `awaitOutcome` is not, and a deadline is of no task: they give the
queue nothing. -/
def addSource (s : FlowDriverState) (id : Nat) (source : ArrivalSource) : FlowDriverState :=
  match s.arrivalsOf id, s.sourceKey source with
  | some a, some key =>
    if a.state == .«open» && s.fits a source then
      if source.ofTask then
        ((s.setArrivals id fun b => { b with sources := b.sources ++ [source], waiting := false }).ownWaited (some a.call) key).enqueue key
      else s.setArrivals id fun b => { b with sources := b.sources ++ [source], waiting := false }
    else s
  | _, _ => s

/-- The record once the flow call `call` created a new `Arrivals` with no source, given its record
(`oracle`) and the record's marks (`marks`): open, with the next id and the number `number`, and
following the record; the flow call counts one more `Arrivals`. -/
def openArrivals (s : FlowDriverState) (call : FlowCallPath) (oracle : List ArrivalItem) (marks : List (Option ArrivalMark))
    (number : Nat) : FlowDriverState :=
  { s.setCall call (fun c => { c with arrivals := c.arrivals + 1 }) with
    arrivalsMade := s.arrivalsMade ++ [{ id := s.arrivalsIds, call := call, number := number, oracle := oracle, marks := marks }]
    arrivalsIds := s.arrivalsIds + 1 }

/-- Flow code in the flow call `call` creates an `Arrivals` of `sources` (`contraagent.arrivals`),
given the record of the `Arrivals` of that flow call and number (`oracle`) and its marks (`marks`):
a new `Arrivals`, with the flow call's next number (`openArrivals`); then each source is added to
it, in order, as `addSource` adds one. With its id. Outside any flow call there is none, and
nothing changes. -/
def arrivals (s : FlowDriverState) (call : FlowCallPath) (oracle : List ArrivalItem) (marks : List (Option ArrivalMark))
    (sources : List ArrivalSource) : FlowDriverState × Option Nat :=
  match s.callOf call with
  | none => (s, none)
  | some found =>
    (sources.foldl (fun t source => t.addSource s.arrivalsIds source) (s.openArrivals call oracle marks found.arrivals),
      some s.arrivalsIds)

/-- Whether `item` was given to the flow code: a row, once that many rows of its task were given;
a result, once it was given; an outcome, a question or a deadline, once the driver gave it (`gave`:
`decided`, `asked`, `due`). -/
def givenItem (s : FlowDriverState) (item : ArrivalItem) : Bool :=
  if item.counted then
    match item.row with
    | some n => decide (n < s.rowsGiven item.key)
    | none => s.isDone item.key
  else s.gave.contains item

/-- Whether the result of `key` that the driver keeps or gave is that of a task a resume skipped. -/
def skippedOf (s : FlowDriverState) (key : Key) : Bool :=
  s.replayed.any (fun entry => entry.2.2.key == key && entry.2.2.stop == Stop.skipped)
    || s.results.any (fun result => result.key == key && result.stop == Stop.skipped)
    || s.done.any (fun result => result.key == key && result.stop == Stop.skipped)

/-- Whether `item`, recorded with the mark `mark`, is available from the record (`_from_record`): it
was given to the flow code, and its content is known to be what the record's invocation gave. Of a
result, a row or a question: its task's result is that of a task a resume skipped, or the item is a
row the run carried (`ArrivalsEnv.carriedRow`), and the attempt or the life the skipped task gives,
or the life the run carried the row from, as the run marks it (`ArrivalsEnv.markOf`), is the one the
record marks: a row of a life is final once emitted, and a carried row is a copy of the row of that
number of the life it came from. Of an outcome: the notice it is of, as the run marks it, is the one the record marks, a notice
of the task's notices log, which keeps its rows across invocations and decides one outcome of a
notice, final once decided. Of a deadline: the run marks it as the record does. -/
def fromRecord (s : FlowDriverState) (env : ArrivalsEnv) (item : ArrivalItem) (mark : Option ArrivalMark) : Bool :=
  s.givenItem item && (item.notice.isSome || item.deadline.isSome || s.skippedOf item.key || env.carriedRow item)
    && (mark.isSome && env.markOf item == mark)

/-- Whether `item`, recorded with the mark `mark`, can no longer be available from the record. Of a
row the run carried: it was given, or its task's result was, and it is not available from the record.
Of any other result, row or question: its task started in the current invocation (`startedKeys`), so
that what it gives is new; or its task's result was given, and the item is not available from the
record. Of an outcome or a deadline: it was given, and is not available from the record. -/
def lost (s : FlowDriverState) (env : ArrivalsEnv) (item : ArrivalItem) (mark : Option ArrivalMark) : Bool :=
  if item.notice.isSome || item.deadline.isSome then s.givenItem item && !s.fromRecord env item mark
  else if env.carriedRow item then (s.givenItem item || s.isDone item.key) && !s.fromRecord env item mark
  else s.startedKeys.contains item.key || (s.isDone item.key && !s.fromRecord env item mark)

/-- Whether `item` is the next item of a source of `a`: of a shape the driver gives
(`ArrivalItem.wellFormed`), a row, the next row of an open `EmittedRows` that `a` reads; a result, an
outcome, a question or a deadline, of a source of `a` (`ArrivalItem.source`), that `a` did not give. -/
def offers (s : FlowDriverState) (a : Arrivals) (item : ArrivalItem) : Bool :=
  item.wellFormed &&
    match item.row with
    | some n =>
      s.emittedRows.any fun rows => a.reads rows && rows.key == item.key && rows.state == .«open» && rows.taken == n
    | none => a.sources.contains item.source && !a.taken.contains item

/-- Whether a source of `a` gives no more items: an `EmittedRows` that `EmittedRows.next` would end,
for it is not open, or it got every row given and its task's result was given; a result, an
outcome or a deadline that `a` gave; the questions of a task whose result was given, each of which
given to the flow code `a` gave. -/
def sourceOver (s : FlowDriverState) (a : Arrivals) : ArrivalSource → Bool
  | .rows id =>
    s.emittedRows.all fun rows => rows.id != id || (rows.next (s.rowsGiven rows.key) (s.isDone rows.key)).2 == .ended
  | .result key => a.taken.contains { key := key }
  | .outcome key place => a.taken.contains (outcomeItem key place)
  | .asks key => s.isDone key && s.gave.all fun item => item.row.isSome || item.source != .asks key || a.taken.contains item
  | .deadline call number => a.taken.contains (deadlineItem call number)

/-- `a` gives `item` at its place, `a.taken.length`: the item is added to those it gave, and a row
is taken from the `EmittedRows` of its task that `a` reads, as `EmittedRows.next` takes one.
`follows`: whether `a` still follows its record after it. An item it gives while it does not follow
its record is one the run records, with its place and its mark (`arrivalRows`). -/
def takeItem (s : FlowDriverState) (env : ArrivalsEnv) (a : Arrivals) (item : ArrivalItem) (follows : Bool) :
    FlowDriverState :=
  { s with
    arrivalsMade := s.arrivalsMade.map fun b =>
      if b.id == a.id then { b with taken := b.taken ++ [item], follows := follows, waiting := false } else b
    emittedRows := s.emittedRows.map fun rows =>
      if item.row.isSome && a.reads rows && rows.key == item.key then (rows.next (s.rowsGiven rows.key) (s.isDone rows.key)).1
      else rows
    arrivalRows := if follows then s.arrivalRows
      else { call := a.call.id, arrivals := a.number, place := a.taken.length, item := item, mark := env.markOf item }
        :: s.arrivalRows }

/-- `a` ends, for every source of it ended: it no longer waits, and each `EmittedRows` it reads ends,
as `EmittedRows.next` ends one. `follows`: whether `a` still follows its record. -/
def endArrivals (s : FlowDriverState) (a : Arrivals) (follows : Bool) : FlowDriverState :=
  { s with
    arrivalsMade := s.arrivalsMade.map fun b =>
      if b.id == a.id then { b with state := .ended, follows := follows, waiting := false } else b
    emittedRows := s.emittedRows.map fun rows =>
      if a.reads rows then (rows.next (s.rowsGiven rows.key) (s.isDone rows.key)).1 else rows }

/-- The next item of `a` in the order its items arrived: the first item the driver gave that is the
next item of a source of `a` (`offers`), which `a` gives while it does not follow its record; with
none, its end once every source ended, and a wait before that. `follows`: whether `a` still follows
its record, for it is past the record's end and gave no item of its own. -/
def liveNext (s : FlowDriverState) (env : ArrivalsEnv) (a : Arrivals) (follows : Bool) : FlowDriverState × NextArrival :=
  match s.gave.find? (s.offers a) with
  | some item => (s.takeItem env a item false, .item item)
  | none =>
    if a.sources.all (s.sourceOver a) then (s.endArrivals a follows, .ended)
    else (s.setArrivals a.id fun b => { b with follows := follows, waiting := true }, .waits)

/-- Flow code in the flow call `call` asks the `Arrivals` of `id` for its next item
(`Arrivals.__anext__`), given what the run answers (`env`): the mark of the attempt an item is of. An
`Arrivals` is read in the flow call that created it: in another, the read is refused and nothing
changes. One that is not open ends, as it is. While it follows its record and the record names an
item at its place (`taken.length`), with a mark: it gives that item when the item is the next of
one of its sources and available from the record (`fromRecord`); it stops following the record
when the item is not the next of one of its sources, or can no longer be available from the record
(`lost`), and goes on as one that does not follow; and else it waits. One that does not follow its
record, or is past the record's end, gives its next item in the order its items arrived
(`liveNext`). With no `Arrivals` of that id, nothing changes and it ends. -/
def nextArrival (s : FlowDriverState) (env : ArrivalsEnv) (call : FlowCallPath) (id : Nat) :
    FlowDriverState × NextArrival :=
  match s.arrivalsOf id with
  | none => (s, .ended)
  | some a =>
    if a.call != call then (s, .refused)
    else if a.state != .«open» then (s, .ended)
    else if !a.follows then s.liveNext env a false
    else
      match a.oracle[a.taken.length]? with
      | none => s.liveNext env a true
      | some item =>
        if s.offers a item && s.fromRecord env item a.markAt then (s.takeItem env a item true, .item item)
        else if !s.offers a item || s.lost env item a.markAt then s.liveNext env a false
        else (s.setArrivals id fun b => { b with waiting := true }, .waits)

/-- The task of a source on which `a` still waits: of an open `EmittedRows`, or of a result it did
not give. An outcome and the questions of a task are not a wait for the task, and a deadline is of no
task. -/
def pendingKey (s : FlowDriverState) (a : Arrivals) : ArrivalSource → Option Key
  | .rows id => (s.emittedRows.find? (·.id == id)).bind fun rows => if rows.state == .«open» then some rows.key else none
  | .result key => if a.taken.contains { key := key } then none else some key
  | .outcome _ _ => none
  | .asks _ => none
  | .deadline _ _ => none

/-- An `Arrivals` no longer waits on the task of `key`: the task, `cancelUnawaited` and with a creator, is
cancelled when nothing waits for it any more (`cancelTask`), as `closeRows` cancels one. -/
def letGo (s : FlowDriverState) (key : Key) : FlowDriverState :=
  if (s.creators.lookup key).isSome && !s.waitedFor key then s.cancelTask key else s

/-- The record once `a` is closed and no longer waits, and so is each open `EmittedRows` it reads. -/
def closedArrivals (s : FlowDriverState) (a : Arrivals) : FlowDriverState :=
  { s with
    arrivalsMade := s.arrivalsMade.map fun b => if b.id == a.id then { b with state := .closed, waiting := false } else b
    emittedRows := s.emittedRows.map fun rows =>
      if a.reads rows && rows.state == .«open» then { rows with state := .closed, waiting := false } else rows }

/-- Flow code closes the `Arrivals` of `id` (`Arrivals.aclose`, the exit of `async with`), in any
flow call. One that is open is closed and no longer waits, and so is each open `EmittedRows` it
reads, as `closeRows` closes one (`closedArrivals`); then the task of each source on which it still waited
(`pendingKey`), in the order of its sources, is cancelled when nothing waits for it (`letGo`). -/
def closeArrivals (s : FlowDriverState) (id : Nat) : FlowDriverState :=
  match s.arrivalsOf id with
  | none => s
  | some a => if a.state != .«open» then s else (a.sources.filterMap (s.pendingKey a)).foldl letGo (s.closedArrivals a)

/-! ## Questions -/

/-- The queue's poll found a new question that the running task of `key` asked (`asked`): it is
given to the flow code at once, numbered by the questions of the key given before, each
`Asks` of the key that waits gets it, it is given as an item (`gave`), and each `Arrivals` that waits
with a source of the task no longer waits (`raiseAsks`). When no flow call reads the questions of the
key (`readsAsks`), nothing reads it: it is answered at once, with no value, and the run sends that
answer (`Notices.noReader`); whether it is. A question of a key whose result was given is not given. -/
def asked (s : FlowDriverState) (key : Key) : FlowDriverState × Bool :=
  ({ s with
      asksGiven := if s.isDone key then s.asksGiven else (s.raiseAsks key (s.asksGivenOf key + 1)).asksGiven
      asksMade := if s.isDone key then s.asksMade else (s.raiseAsks key (s.asksGivenOf key + 1)).asksMade
      gave := if s.isDone key then s.gave else (s.raiseAsks key (s.asksGivenOf key + 1)).gave
      arrivalsMade := if s.isDone key then s.arrivalsMade else (s.raiseAsks key (s.asksGivenOf key + 1)).arrivalsMade
      answered := if s.isDone key || s.readsAsks key then s.answered else s.answered ++ [(key, s.asksGivenOf key)] },
    !s.isDone key && !s.readsAsks key)

/-- Flow code begins to read the questions of a task (`Pending.asks()`), in the flow call
`call`: a new `Asks`, open, with the next id, which gives the task's questions from the first.
It does not wait for the task, so it gives the queue nothing and cancels nothing. With the id. -/
def iterateAsks (s : FlowDriverState) (call : FlowCallPath) (key : Key) : FlowDriverState × Nat :=
  ({ s with asksMade := s.asksMade ++ [{ id := s.asksIds, key := key, call := call }], asksIds := s.asksIds + 1 },
    s.asksIds)

/-- Flow code in the flow call `call` asks the `Asks` of `id` for its next question
(`Asks.__anext__`): what `Asks.next` does to it, while the questions of its key given to the flow
code are those `asksGiven` counts and the key's result was given or not; and what the flow code
gets. An `Asks` is read in the flow call that created it: in another, the read is refused
(`RuntimeError`) and nothing changes. With no `Asks` of that id, nothing changes and it ends. -/
def nextAsk (s : FlowDriverState) (call : FlowCallPath) (id : Nat) : FlowDriverState × NextRow :=
  ({ s with
      asksMade := s.asksMade.map fun asks =>
        if asks.id == id && asks.call == call then (asks.next (s.asksGivenOf asks.key) (s.isDone asks.key)).1 else asks },
    match s.asksMade.find? (·.id == id) with
    | none => .ended
    | some asks => if asks.call != call then .refused else (asks.next (s.asksGivenOf asks.key) (s.isDone asks.key)).2)

/-- Flow code closes the `Asks` of `id` (`Asks.aclose`, the exit of `async with`), in any flow
call: one that is open is closed and no longer waits. It cancels no task: reading a task's
questions is not waiting for it. -/
def closeAsks (s : FlowDriverState) (id : Nat) : FlowDriverState :=
  { s with
    asksMade := s.asksMade.map fun asks =>
      if asks.id == id && asks.state == .«open» then { asks with state := .closed, waiting := false } else asks }

/-- Flow code answers the question `number` of the task of `key` (`Ask.answer`): once, for a
question it was given that got no answer. The run sends the answer to the task's notices log
(`Notices.sendAnswer`). A second answer, or an answer to a question it was not given, raises
(`RuntimeError`) and changes nothing; whether the answer is taken. -/
def answer (s : FlowDriverState) (key : Key) (number : Nat) : FlowDriverState × Bool :=
  ({ s with
      answered := if decide (number < s.asksGivenOf key) && !s.answered.contains (key, number) then
        s.answered ++ [(key, number)] else s.answered },
    decide (number < s.asksGivenOf key) && !s.answered.contains (key, number))

/-! ## Outcomes -/

/-- Flow code in the flow call `call` awaits the outcome of the notice of handle `handle` to the task
of `key` (`NoticeHandle.outcome`), given whether the run knows that outcome (`known`): with whether
the wait ends at once, for the run knows it. Else the wait goes on until the run tells the driver
that it knows the outcome (`decided`). The notice's task was given to the queue as flow code created
it, so the wait gives the queue nothing and cancels nothing. Outside any flow call nothing waits. -/
def awaitOutcome (s : FlowDriverState) (call : Option FlowCallPath) (handle : Nat) (key : Key) (known : Bool) :
    FlowDriverState × Bool :=
  if known then (s, true)
  else
    match call with
    | some path => ({ s with outcomeWaiters := s.outcomeWaiters ++ [(handle, key, path)] }, false)
    | none => (s, false)

/-- The outcomes of `known`, each the key of a task and the place of a notice among those flow code
sent the task, that the driver did not give, as items, in the order of `known`. -/
def freshOutcomes (s : FlowDriverState) (known : List (Key × Nat)) : List ArrivalItem :=
  (known.map fun o => outcomeItem o.1 o.2).filter fun item => !s.gave.contains item

/-- The run tells the driver that it knows the outcome of the notice of each handle of `handles`
(`FlowDriver._decided`), each also named in `known` by its task's key and its place among the notices
flow code sent the task: every wait for one of them ends, and its flow code reads the outcome; each
outcome the driver did not give is given to the flow code (`gave`), in that order, as an item
(`outcomeItem`); and each `Arrivals` that waits with one of them as a source no longer waits, so
that its flow code asks it again. -/
def decided (s : FlowDriverState) (handles : List Nat) (known : List (Key × Nat)) : FlowDriverState :=
  { s with
    outcomeWaiters := s.outcomeWaiters.filter fun waiter => !handles.contains waiter.1
    gave := s.gave ++ s.freshOutcomes known
    arrivalsMade := s.arrivalsMade.map fun a =>
      if a.waiting && known.any (fun o => a.sources.contains (.outcome o.1 o.2)) then { a with waiting := false } else a }

/-- Whether the flow is quiescent and only a task may answer a flow call (`_waits_for_tasks`): no
callback of the flow loop is ready (`ready`), the driver keeps no result, no replayed result
and no row to give, and no open `Arrivals` has a deadline as a source that the clock is still to
give: `answerable` with the tasks still to give their results left out. -/
def waitsForTasks (s : FlowDriverState) (ready : Bool) : Bool :=
  !ready && s.results.isEmpty && s.replayed.isEmpty && s.emittedKept.isEmpty && !s.deadlinePending

/-! ## Deadlines -/

/-- Flow code in the flow call `call` makes a deadline (`contraagent.deadline`) that passes at `time`
by the wall clock: the next deadline of the flow call, which counts one more. `fresh`: no record held
its time, so the driver records its row (`deadlineRows`), which the run writes before the deadline
exists. With its number. Outside any flow call there is none, and nothing changes. -/
def deadline (s : FlowDriverState) (call : FlowCallPath) (time : Time) (fresh : Bool) :
    FlowDriverState × Option Nat :=
  match s.callOf call with
  | none => (s, none)
  | some found =>
    ({ s.setCall call (fun c => { c with deadlines := c.deadlines + 1 }) with
        deadlines := s.deadlines ++ [{ call := call, number := found.deadlines, time := time }]
        deadlineRows := if fresh then { call := call.id, number := found.deadlines, time := time } :: s.deadlineRows
          else s.deadlineRows },
      some found.deadlines)

/-- The deadlines `ds` are given to the flow code (`_due`), each as its item, in their order (`gave`),
with the reading of the clock that gave them, or `none` when the record of an `Arrivals` gave them
(`dueGiven`); and each `Arrivals` that waits with one of them as a source no longer waits, so that
its flow code asks it again. -/
def due (s : FlowDriverState) (ds : List Deadline) (reading : Option Time) : FlowDriverState :=
  { s with
    gave := s.gave ++ ds.map (·.item)
    dueGiven := s.dueGiven ++ ds.map (·, reading)
    arrivalsMade := s.arrivalsMade.map fun a =>
      if a.waiting && ds.any (fun d => a.sources.contains d.source) then { a with waiting := false } else a }

/-- The deadlines of a list whose items are not in `seen`, each item once: the first deadline of
each. -/
def freshDeadlines (seen : List ArrivalItem) : List Deadline → List Deadline
  | [] => []
  | d :: rest => if seen.contains d.item then freshDeadlines seen rest else d :: freshDeadlines (d.item :: seen) rest

/-- The deadlines whose time passed at `now` by the wall clock and that were not given, each once. -/
def passedAt (s : FlowDriverState) (now : Time) : List Deadline :=
  freshDeadlines s.gave (s.deadlines.filter fun d => decide (d.time ≤ now))

/-- The run reads the clock (`_tick`), which reads `now`: each deadline whose time passed and that
was not given is given (`due`). -/
def tick (s : FlowDriverState) (now : Time) : FlowDriverState :=
  s.due (s.passedAt now) (some now)

/-- The deadlines that were not given and that an open `Arrivals` that follows its record waits for
at its place, each once: the record names the deadline's item there, with its mark, and the item is the next of
one of its sources (`offers`). -/
def recalled (s : FlowDriverState) : List Deadline :=
  freshDeadlines s.gave (s.deadlines.filter fun d => s.arrivalsMade.any fun a =>
    a.state == .«open» && a.follows && a.oracle[a.taken.length]? == some d.item
      && a.markAt == some (.deadline d.number) && s.offers a d.item)

/-- The record of an `Arrivals` gives the deadlines it names at its place (`_due_recorded`), without
reading the clock: each deadline that an `Arrivals` that follows its record waits for at its place
(`recalled`) is given (`due`). -/
def dueRecorded (s : FlowDriverState) : FlowDriverState :=
  s.due s.recalled none

end FlowDriverState

end Contraagent
