import Lean.Data.Json
import Contraagent.Runs.Emitted

/-!
# Scenarios of a task's emitted rows

A scenario is what one task's emitted rows log is told, in order: a new life begins, a row
is emitted under a cap by a session of an attempt, or the current life ends; and the lives
a reader then asks about. `runScenario` plays it on the specification and returns what
each step answers (the new life's number; a row's number, or why the emit was refused),
the rows of the log after them, what a session that starts after them is told, and what
the readers read of each life asked about: its rows with their numbers, whether it is
complete, and the count a resume gives. `tests/lean/emitted_scenarios.py` plays the same
scenario on `runs/emitted.py`.
-/

namespace Conformance.Emitted

open Lean (FromJson ToJson Json toJson)
open Contraagent

/-- One step. `op`: `begin`, `emit` (with `maxEmitted`, absent for no cap, `attempt` and
`session`) or `finish`. -/
structure Step where
  op : String
  maxEmitted : Option Nat := none
  attempt : Option Nat := none
  session : Option String := none
  deriving FromJson

/-- `lives`: the lives whose readers are asked after the last step. -/
structure Scenario where
  steps : List Step
  lives : List Nat
  deriving FromJson

/-- Why an emit is refused, in the words of the code. -/
def refusalName : EmitRefusal → String
  | .notBegun => "not_begun"
  | .ended => "ended"
  | .full => "full"

def rowJson : EmittedRow → Json
  | .began life => Json.arr #["began", toJson life]
  | .emitted life seq attempt session => Json.arr #["emitted", toJson life, toJson seq, toJson attempt, session]
  | .ended life count => Json.arr #["ended", toJson life, toJson count]

/-- The log after `step`, and what `step` answers. -/
def play (log : List EmittedRow) (step : Step) : List EmittedRow × Json :=
  match step.op with
  | "begin" =>
    let (log, life) := Emitted.begin log
    (log, toJson life)
  | "emit" =>
    let (log, answer) := Emitted.emit step.maxEmitted (step.attempt.getD 0) (step.session.getD "") log
    (log, match answer with
      | .ok number => toJson number
      | .error refusal => toJson (refusalName refusal))
  | _ => (Emitted.finish log, Json.null)

/-- An emitted row as a reader reads it: its number, its attempt and its session. -/
def numberedJson (row : Nat × Nat × String) : Json :=
  Json.arr #[toJson row.1, toJson row.2.1, row.2.2]

/-- What the readers read of `life`. -/
def lifeJson (log : List EmittedRow) (life : Nat) : Json :=
  Json.mkObj
    [("life", toJson life),
     ("rows", Json.arr ((Emitted.rowsOf life log).map numberedJson).toArray),
     ("complete", toJson (Emitted.complete life log)),
     ("count", match Emitted.countOf life log with | some n => toJson n | none => Json.null)]

/-- Play a scenario from its JSON: what each step answers, the log's rows after them, what a
session that starts after them is told, and what the readers read of each life asked
about. -/
def runScenario (text : String) : Json :=
  match Json.parse text >>= fun json => (FromJson.fromJson? json : Except String Scenario) with
  | .error message => Json.mkObj [("error", message)]
  | .ok sc =>
    let (log, answers) := sc.steps.foldl
      (fun (acc : List EmittedRow × Array Json) step =>
        let (log, answer) := play acc.1 step
        (log, acc.2.push answer))
      ([], #[])
    Json.mkObj
      [("answers", Json.arr answers), ("rows", Json.arr (log.map rowJson).toArray),
       ("told", Json.arr ((Emitted.told log).map numberedJson).toArray),
       ("lives", Json.arr (sc.lives.map (lifeJson log)).toArray)]

end Conformance.Emitted
