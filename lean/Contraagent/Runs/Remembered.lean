/-!
# The values a Python task remembers

What `src/contraagent/_internal/runs/remembered.py` decides: the values a Python task's function
remembers with `contraagent.remember(name, fn)`, so that a later run of the function gets the value
back instead of calling `fn` again. A Python task may run again: a fresh attempt after an exception
of its `retry_on`, a resume that runs it again after the run was cut, failed or killed, and a run
that resumes from the run. Each of them calls `remember` again, with the names it called it with
before.

A task's remembered values log (`remembered/<key>.jsonl`) holds a row for each value remembered:
the name, the fingerprint of the task as it ran (`Task.fingerprint`), the value as JSON, and the
attempt that remembered it. A value belongs to its name and its fingerprint: a run of the task with
another fingerprint (its params, its definition or its outside state changed) does not get it, and
remembers its own. The log is never rewritten: a resume reads it as the runs before it left it, and
a run that resumes from another begins with a copy of it.

A call of `remember` finds the value remembered first of its name and its fingerprint (`find`) and
returns it, and `fn` is not called. With none found, it calls `fn`. When `fn` raises, nothing is
remembered and the exception reaches the task's function: a later run calls `fn` again. When `fn`
returns a value, `remember` keeps it under the lock of the run's remembered values (`keep`), where a
value of the name that another thread of the task kept while `fn` ran comes first: `remember`
returns the value kept first, whichever thread kept it. When the row cannot be appended (a full
disk), the error reaches the task's function and nothing is remembered; a row that a kill cut is a
line no reader reads as a row, so nothing is remembered either.

Left out: the session of a row and its time, how a value is written as JSON and read back (a value
is its JSON text here, which `remember` returns as the code returns the value read back from it),
the exception `fn` raises (only that it raised), and the bytes of the log (`Runs/Files.lean`).
-/

namespace Contraagent

/-- A row of a task's remembered values log: the value `name` was remembered as, the JSON text
`value`, by the attempt `attempt` of the task with the fingerprint `fingerprint`. -/
structure RememberedRow where
  name : String
  fingerprint : String
  value : String
  attempt : Nat
  deriving DecidableEq, Repr

/-- What a call of `remember` gives the task's function: a value, as its JSON text, or the error it
raises (`fn` raised, or the row could not be appended). The same of what `fn` answers when called. -/
inductive RememberAnswer where
  | value (json : String)
  | raised
  deriving DecidableEq, Repr

/-- One call of `remember` by the task's function, as the outside answers it: the name and the
fingerprint of the task, the attempt that runs, what `fn` answers if it is called (`called`), the
rows other threads of the task append while `fn` runs (`between`), and whether the row `remember`
would append reaches the log (`written`). -/
structure RememberCall where
  name : String
  fingerprint : String
  attempt : Nat
  called : RememberAnswer
  between : List RememberedRow := []
  written : Bool := true
  deriving DecidableEq, Repr

/-- What a call of `remember` leaves: the log's rows, what the task's function gets, and whether `fn`
was called. -/
structure RememberDone where
  rows : List RememberedRow
  answer : RememberAnswer
  called : Bool
  deriving DecidableEq, Repr

namespace Remembered

/-- Whether `row` holds the value of `name` for `fingerprint`. -/
def holds (name fingerprint : String) (row : RememberedRow) : Bool :=
  row.name == name && row.fingerprint == fingerprint

/-- The value the rows remember of `name` for `fingerprint` (`find`): that of the first row of
both; `none` when no row has them. -/
def find (rows : List RememberedRow) (name fingerprint : String) : Option String :=
  (rows.find? (holds name fingerprint)).map (·.value)

/-- The rows after `value` is kept for `name` and `fingerprint` by the attempt `attempt`, under the
lock (`keep`), and what the caller gets: the value found first when a row holds the name for the
fingerprint, and no row is appended; else the row appended and `value`, or, when the row cannot be
appended (`written` false), the error and no row. -/
def keep (rows : List RememberedRow) (name fingerprint value : String) (attempt : Nat) (written : Bool) :
    List RememberedRow × RememberAnswer :=
  match find rows name fingerprint with
  | some first => (rows, .value first)
  | none =>
    if written then (rows ++ [{ name := name, fingerprint := fingerprint, value := value, attempt := attempt }], .value value)
    else (rows, .raised)

/-- A call of `remember` on a log that holds `rows` (`remember`). -/
def remember (rows : List RememberedRow) (c : RememberCall) : RememberDone :=
  match find rows c.name c.fingerprint with
  | some value => { rows := rows, answer := .value value, called := false }
  | none =>
    match c.called with
    | .raised => { rows := rows ++ c.between, answer := .raised, called := true }
    | .value value =>
      let (after, answer) := keep (rows ++ c.between) c.name c.fingerprint value c.attempt c.written
      { rows := after, answer := answer, called := true }

/-- The rows after the calls `calls`, one after another, on a log that held `rows`: what every later
run of the task, in this invocation, a resume or a run that resumes from the run, leaves. -/
def after (rows : List RememberedRow) (calls : List RememberCall) : List RememberedRow :=
  calls.foldl (fun held c => (remember held c).rows) rows

end Remembered

end Contraagent
