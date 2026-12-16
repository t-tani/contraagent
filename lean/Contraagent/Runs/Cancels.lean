import Contraagent.Runs.Files

/-!
# The cancels of a run

What `src/contraagent/_internal/runs/cancels.py` keeps: the cancels log of a run (`cancels.jsonl`),
a row for each task flow code cancelled, with the task's key and the reason of the cancel. Flow code
cancels a task through what its task call returned (`Pending.cancel(reason)`), and the flow driver
cancels a `Task.cancellable` task that no flow call waits for any more, with the reason `unawaited`
(`Dispatch/Flow.lean`'s `cancelUnwaited`). The run appends the cancel's row before it tells the queue,
and reads the log as each result comes and as a resume begins: a cancel is a fact of the run, which
holds in the invocation that made it and in every later one (`Pipeline/Pipeline.lean`'s `cancelTask`).

The log keeps one row of a key at most: the run appends none for a key the log has a row of, so a
second cancel of a task adds nothing. A reader takes a key's first row (`reasonOf`).

Left out: the time of a row, and the JSON of its line.
-/

namespace Contraagent

/-- A row of the cancels log (`CancelRow`): the key of the task cancelled, and why. -/
structure CancelRow where
  key : String
  reason : String
  deriving DecidableEq, Repr

/-- The reason of a cancel that flow code did not ask for: the flow driver cancelled a
`Task.cancellable` task that no flow call waits for any more (`UNAWAITED`). -/
def unawaitedReason : String := "unawaited"

namespace Cancels

/-- The reason the cancels log gives of `key` (`reason_of`): that of the first row of the key;
`none` when no row has the key, and the task of the key is not cancelled. -/
def reasonOf (rows : List CancelRow) (key : String) : Option String :=
  (rows.find? (·.key == key)).map (·.reason)

/-- The log's rows with the row of a cancel of `key` for `reason` (`append`): appended when no row
has the key, and none appended when one has. -/
def add (key reason : String) (rows : List CancelRow) : List CancelRow :=
  if (reasonOf rows key).isSome then rows else rows ++ [{ key := key, reason := reason }]

end Cancels

end Contraagent
