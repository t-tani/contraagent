import Lean.Data.Json
import Contraagent.Runs.Remembered

/-!
# Scenarios of the values a Python task remembers

A scenario is the calls of `remember` that the runs of one task make, one after another, on one
log that is empty at first: each with its name, its fingerprint and its attempt, the value `fn`
returns as JSON text, or none when it raises, the rows other threads append while `fn` runs, and
whether the row `remember` would append reaches the log. `runScenario` plays the calls on the
specification and returns, of each, what the task's function gets (the value's JSON text, or none
for an error) and whether `fn` was called, and the log's rows at the end.
`tests/lean/remembered_scenarios.py` plays the same scenario on `runs/remembered.py`.
-/

namespace Conformance.Remembered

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

def Row.toRow (r : Row) : RememberedRow :=
  { name := r.name, fingerprint := r.fingerprint, value := r.value, attempt := r.attempt }

def Call.toCall (c : Call) : RememberCall :=
  { name := c.name, fingerprint := c.fingerprint, attempt := c.attempt,
    called := match c.value with | some v => .value v | none => .raised,
    between := c.between.map Row.toRow, written := c.written }

def answerJson : RememberAnswer → Json
  | .value v => Json.str v
  | .raised => Json.null

def rowJson (r : RememberedRow) : Json :=
  Json.arr #[Json.str r.name, Json.str r.fingerprint, Json.str r.value, toJson r.attempt]

/-- The calls played one after another: what each gave and whether it called `fn`, and the rows. -/
def play (rows : List RememberedRow) : List Call → List Json × List RememberedRow
  | [] => ([], rows)
  | c :: rest =>
    let done := Contraagent.Remembered.remember rows c.toCall
    let (more, final) := play done.rows rest
    (Json.mkObj [("answer", answerJson done.answer), ("called", Json.bool done.called)] :: more, final)

/-- Play a scenario from its JSON. -/
def runScenario (text : String) : Json :=
  match Json.parse text >>= fun json => (FromJson.fromJson? json : Except String Scenario) with
  | .error message => Json.mkObj [("error", message)]
  | .ok sc =>
    let (answers, rows) := play [] sc.calls
    Json.mkObj [("answers", Json.arr answers.toArray), ("rows", Json.arr (rows.map rowJson).toArray)]

end Conformance.Remembered
