import Lean.Data.Json
import Contraagent.Runs.Checkpoints

/-!
# Scenarios of the checkpoints of a Python task

A scenario is the calls of `checkpoint` that the runs of one task make, one after another, on one
log that is empty at first: each with its name, its fingerprint and its attempt, the value `fn`
returns as JSON text, or none when it raises, the rows other threads append while `fn` runs, and
whether the row `checkpoint` would append reaches the log. `runScenario` plays the calls on the
specification and returns, of each, what the task's function gets (the value's JSON text, or none
for an error), whether `fn` was called and whether the value came from the record, and the log's
rows at the end. `tests/lean/checkpoints_scenarios.py` plays the same scenario on
`runs/checkpoints.py`.
-/

namespace Conformance.Checkpoints

open Lean (FromJson ToJson Json toJson)
open Contraagent

/-- A row of the log: `[name, fingerprint, value, attempt]`. -/
structure Row where
  name : String
  fingerprint : String
  value : String
  attempt : Nat
  deriving FromJson

/-- One call. `value`: what `fn` returns as JSON text, absent when it raises. -/
structure Call where
  name : String
  fingerprint : String
  attempt : Nat
  value : Option String := none
  between : List Row := []
  written : Bool := true
  deriving FromJson

structure Scenario where
  calls : List Call
  deriving FromJson

def Row.toRow (r : Row) : CheckpointRow :=
  { name := r.name, fingerprint := r.fingerprint, value := r.value, attempt := r.attempt }

def Call.toCall (c : Call) : CheckpointCall :=
  { name := c.name, fingerprint := c.fingerprint, attempt := c.attempt,
    called := match c.value with | some v => .value v | none => .raised,
    between := c.between.map Row.toRow, written := c.written }

def answerJson : CheckpointAnswer → Json
  | .value v => Json.str v
  | .raised => Json.null

def rowJson (r : CheckpointRow) : Json :=
  Json.arr #[Json.str r.name, Json.str r.fingerprint, Json.str r.value, toJson r.attempt]

/-- The calls played one after another: what each gave, whether it called `fn` and whether the value
came from the record, and the rows. -/
def play (rows : List CheckpointRow) : List Call → List Json × List CheckpointRow
  | [] => ([], rows)
  | c :: rest =>
    let done := Contraagent.Checkpoints.checkpoint rows c.toCall
    let (more, final) := play done.rows rest
    (Json.mkObj [("answer", answerJson done.answer), ("called", Json.bool done.called),
      ("from_record", Json.bool done.fromRecord)] :: more, final)

/-- Play a scenario from its JSON. -/
def runScenario (text : String) : Json :=
  match Json.parse text >>= fun json => (FromJson.fromJson? json : Except String Scenario) with
  | .error message => Json.mkObj [("error", message)]
  | .ok sc =>
    let (answers, rows) := play [] sc.calls
    Json.mkObj [("answers", Json.arr answers.toArray), ("rows", Json.arr (rows.map rowJson).toArray)]

end Conformance.Checkpoints
