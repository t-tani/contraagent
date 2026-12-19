import Contraagent.Runs.Files

/-!
# The cancels of a run

What `src/contraagent/_internal/runs/cancels.py` keeps: the cancels log of a run (`cancels.jsonl`),
a row for each task the run cancelled, with the task's key, the reason of the cancel and its cause.
Flow code cancels a task through what its task call returned (`Pending.cancel(reason)`), and the flow
driver cancels a `Task.cancelUnawaited` task that no flow call waits for any more, with the reason
`unawaited` (`Dispatch/Flow.lean`'s `cancelUnwaited`). The run appends the cancel's row before it
tells the queue (`Pipeline/Pipeline.lean`'s `cancelTask`).

The cause of a cancel (`CancelCause`) follows from one rule of a resume: a cancel that a flow call
made after it had received a result that a resume redoes is `redone`, and every other cancel is
`flow`. A resume redoes a deferred, failed or partial result, the result of a task declared
`on_resume="run_again"`, and a cancel of cause `redone`: it runs that task again. The rule holds
alike of flow code's `Pending.cancel` and of the driver's cancel of a task no flow call waits for.
A cancel of cause `flow` holds in the invocation that made it and in every later one; one of cause
`redone` holds in the invocation that made it only, for what led to it may not come again. So the
rows in force in an invocation (`inForce`) are the rows of cause `flow` of the invocations before
it, which a resume reads as it begins (`kept`), and every row the invocation appended.

The run appends a row only for a key no row in force has (`add`): a second cancel of a task in force
adds nothing. A reader takes a key's first row in force (`reasonOf`).

Left out: the time of a row, and the JSON of its line.
-/

namespace Contraagent

/-- Why the run made a cancel (`CAUSES`), by the rule of a resume: whether a result that a resume
redoes had reached the flow call that made it. -/
inductive CancelCause where
  /-- No result that a resume redoes had reached the flow call that made it: the cancel holds in every
  later invocation. -/
  | flow
  /-- A result that a resume redoes, a deferred, failed or partial result, the result of a task
  declared `on_resume="run_again"`, or a cancel of this cause, had reached the flow call that made it:
  flow code's `Pending.cancel` after such a result, or the driver's cancel of a task that such a flow
  call created or waited for (`FlowDriver._cause`). It holds in its invocation only. -/
  | redone
  deriving DecidableEq, Repr

/-- The name a row of the cancels log gives a cause (`cause`, `FLOW`, `REDONE`). -/
def CancelCause.name : CancelCause → String
  | .flow => "flow"
  | .redone => "redone"

/-- Every cause, in the order of `CAUSES`. -/
def CancelCause.all : List CancelCause := [.flow, .redone]

/-- A row of the cancels log (`CancelRow`): the key of the task cancelled, why, and the cause. -/
structure CancelRow where
  key : String
  reason : String
  cause : CancelCause := .flow
  deriving DecidableEq, Repr

/-- The reason of a cancel that flow code did not ask for: the flow driver cancelled a
`Task.cancelUnawaited` task that no flow call waits for any more (`UNAWAITED`). -/
def unawaitedReason : String := "unawaited"

namespace Cancels

/-- The rows of cause `flow` (`kept`): those a resume reads as in force as an invocation begins, of
every invocation before it. -/
def kept (rows : List CancelRow) : List CancelRow :=
  rows.filter (·.cause == .flow)

/-- The rows in force in an invocation that began with the first `began` rows of the log
(`_Wiring._cancels`): of those, the rows of cause `flow` (`kept`); and every row the invocation
appended. -/
def inForce (began : Nat) (rows : List CancelRow) : List CancelRow :=
  kept (rows.take began) ++ rows.drop began

/-- The reason the rows give of `key` (`kept`, `_Wiring.cancel_of`): that of the first row of the
key; `none` when no row has the key, and the task of the key is not cancelled. -/
def reasonOf (rows : List CancelRow) (key : String) : Option String :=
  (rows.find? (·.key == key)).map (·.reason)

/-- The log's rows with the row of a cancel of `key` for `reason`, of `cause`, in an invocation that
began with the first `began` rows (`append`): appended when no row in force has the key, and none
appended when one has. -/
def add (began : Nat) (key reason : String) (cause : CancelCause) (rows : List CancelRow) : List CancelRow :=
  if (reasonOf (inForce began rows) key).isSome then rows else rows ++ [{ key := key, reason := reason, cause := cause }]

end Cancels

end Contraagent
