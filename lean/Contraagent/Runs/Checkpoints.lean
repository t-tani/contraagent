/-!
# The checkpoints of a Python task

What `src/contraagent/_internal/runs/checkpoints.py` decides: the checkpoints a Python task's
function makes with `contraagent.checkpoint(name, fn)`, so that a later run of the function gets the
value back instead of calling `fn` again. A Python task may run again: a fresh attempt after an
exception of its `retry_on`, a resume that runs it again after the run was cut, failed or killed,
and a run that resumes from the run. Each of them calls `checkpoint` again, with the names it called
it with before.

A task's checkpoints log (`checkpoints/<key>.jsonl`) holds a row for each value recorded: the name,
the fingerprint of the task as it ran (`Task.fingerprint`), the value as JSON, and the attempt that
recorded it. A value belongs to its name and its fingerprint: a run of the task with another
fingerprint (its params, its definition or its outside state changed) does not get it, and records
its own. The log is never rewritten: a resume reads it as the runs before it left it, and a run that
resumes from another begins with a copy of it.

A call of `checkpoint` finds the value recorded first of its name and its fingerprint (`find`) and
returns it from the record (`fromRecord`), and `fn` is not called. With none found, it calls `fn`. When
`fn` raises, nothing is recorded and the exception reaches the task's function: a later run calls
`fn` again. When `fn` returns a value, `checkpoint` keeps it under the lock of the run's checkpoints
(`keep`), where a value of the name that another thread of the task recorded while `fn` ran comes
first: `checkpoint` returns the value recorded first, whichever thread recorded it, and it came from
the record unless this call recorded it. When the row cannot be appended (a full disk), the error
reaches the task's function and nothing is recorded; a row that a kill cut is a line no reader reads
as a row, so nothing is recorded either.

Left out: the session of a row and its time, how a value is written as JSON and read back (a value
is its JSON text here, which `checkpoint` returns as the code returns the value read back from it),
the exception `fn` raises (only that it raised), and the bytes of the log (`Runs/Files.lean`).
-/

namespace Contraagent

/-- A row of a task's checkpoints log: the value of the checkpoint `name`, the JSON text `value`,
recorded by the attempt `attempt` of the task with the fingerprint `fingerprint`. -/
structure CheckpointRow where
  name : String
  fingerprint : String
  value : String
  attempt : Nat
  deriving DecidableEq, Repr

/-- What a call of `checkpoint` gives the task's function: a value, as its JSON text, or the error
it raises (`fn` raised, or the row could not be appended). The same of what `fn` answers when
called. -/
inductive CheckpointAnswer where
  | value (json : String)
  | raised
  deriving DecidableEq, Repr

/-- One call of `checkpoint` by the task's function, as the outside answers it: the name and the
fingerprint of the task, the attempt that runs, what `fn` answers if it is called (`called`), the
rows other threads of the task append while `fn` runs (`between`), and whether the row `checkpoint`
would append reaches the log (`written`). -/
structure CheckpointCall where
  name : String
  fingerprint : String
  attempt : Nat
  called : CheckpointAnswer
  between : List CheckpointRow := []
  written : Bool := true
  deriving DecidableEq, Repr

/-- What a call of `checkpoint` leaves: the log's rows, what the task's function gets, whether `fn`
was called, and whether the value came from the record (`fromRecord`): a row the call found, not one it
appended. -/
structure CheckpointDone where
  rows : List CheckpointRow
  answer : CheckpointAnswer
  called : Bool
  fromRecord : Bool
  deriving DecidableEq, Repr

namespace Checkpoints

/-- Whether `row` holds the value of `name` for `fingerprint`. -/
def holds (name fingerprint : String) (row : CheckpointRow) : Bool :=
  row.name == name && row.fingerprint == fingerprint

/-- The value the rows record of `name` for `fingerprint` (`find`): that of the first row of
both; `none` when no row has them. -/
def find (rows : List CheckpointRow) (name fingerprint : String) : Option String :=
  (rows.find? (holds name fingerprint)).map (·.value)

/-- The rows after `value` is kept for `name` and `fingerprint` by the attempt `attempt`, under the
lock (`keep`), and what the caller gets: the value found first when a row holds the name for the
fingerprint, and no row is appended; else the row appended and `value`, or, when the row cannot be
appended (`written` false), the error and no row. -/
def keep (rows : List CheckpointRow) (name fingerprint value : String) (attempt : Nat) (written : Bool) :
    List CheckpointRow × CheckpointAnswer :=
  match find rows name fingerprint with
  | some first => (rows, .value first)
  | none =>
    if written then (rows ++ [{ name := name, fingerprint := fingerprint, value := value, attempt := attempt }], .value value)
    else (rows, .raised)

/-- A call of `checkpoint` on a log that holds `rows` (`checkpoint`). -/
def checkpoint (rows : List CheckpointRow) (c : CheckpointCall) : CheckpointDone :=
  match find rows c.name c.fingerprint with
  | some value => { rows := rows, answer := .value value, called := false, fromRecord := true }
  | none =>
    match c.called with
    | .raised => { rows := rows ++ c.between, answer := .raised, called := true, fromRecord := false }
    | .value value =>
      let (after, answer) := keep (rows ++ c.between) c.name c.fingerprint value c.attempt c.written
      { rows := after, answer := answer, called := true,
        fromRecord := (find (rows ++ c.between) c.name c.fingerprint).isSome }

/-- The rows after the calls `calls`, one after another, on a log that held `rows`: what every later
run of the task, in this invocation, a resume or a run that resumes from the run, leaves. -/
def after (rows : List CheckpointRow) (calls : List CheckpointCall) : List CheckpointRow :=
  calls.foldl (fun held c => (checkpoint held c).rows) rows

end Checkpoints

end Contraagent
