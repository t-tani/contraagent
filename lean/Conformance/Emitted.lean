import Lean.Data.Json
import Contraagent.Runs.Emitted

/-!
# Scenarios of a task's emitted rows

A scenario is what one task's emitted rows log is told, in order: a life of a given number
begins, or begins as a carry of the current life under a cap, with the fingerprint of the task
that starts it, a row is emitted under a cap by a session of an attempt, a question is asked under
the same cap by a session of an attempt (with the numbers of the questions of the life that have
its value), or the current life ends; and the lives a reader then asks about. `runScenario` plays
it on the specification and returns what each step answers (the life's number, or `refused` for
a begin of an earlier life; a row's number, or why the emit was refused; the number of the
question the tool asks the answer to, or why it was refused), the rows of the log after them,
what a session that starts after them is told, and what the readers read of each life asked
about: its rows with their numbers, whether it is complete, and the count a resume gives; and,
when a step asked a question, the questions a session that starts after them is told and, of
each life asked about, its questions, where each came among the rows of the life, and what a
resume gives of them; and, when a step carried or began with a fingerprint, the fingerprint the
current life began with. A `began` row is written with its fingerprint when it has one, and an
`emitted` row with the life it came from when a carry copied it.
`tests/lean/emitted_scenarios.py` plays the same scenario on `runs/emitted.py`.
-/

namespace Conformance.Emitted

open Lean (FromJson ToJson Json toJson)
open Contraagent

/-- One step. `op`: `begin` (with `life` and `fingerprint`, absent for none), `carry` (with
`life`, `maxEmitted`, absent for no cap, and `fingerprint`), `emit` (with `maxEmitted`, absent for
no cap, `attempt` and `session`), `ask` (with `maxEmitted`, absent for no cap, `attempt`, `session`
and `same`, the numbers of the questions of the life that have the value of the one asked) or
`finish`. -/
structure Step where
  op : String
  life : Option Nat := none
  maxEmitted : Option Nat := none
  attempt : Option Nat := none
  session : Option String := none
  same : Option (List Nat) := none
  fingerprint : Option String := none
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
  | .began life fingerprint =>
    if fingerprint.isEmpty then Json.arr #["began", toJson life] else Json.arr #["began", toJson life, fingerprint]
  | .emitted life seq attempt session none => Json.arr #["emitted", toJson life, toJson seq, toJson attempt, session]
  | .emitted life seq attempt session (some source) =>
    Json.arr #["emitted", toJson life, toJson seq, toJson attempt, session, toJson source]
  | .ended life count => Json.arr #["ended", toJson life, toJson count]
  | .asked life number attempt session => Json.arr #["asked", toJson life, toJson number, toJson attempt, session]

/-- The log after `step`, and what `step` answers. -/
def play (log : List EmittedRow) (step : Step) : List EmittedRow × Json :=
  match step.op with
  | "begin" =>
    let life := step.life.getD 0
    if Emitted.beginRefused life log then (log, Json.str "refused")
    else (Emitted.begin (step.fingerprint.getD "") life log, toJson life)
  | "carry" =>
    let life := step.life.getD 0
    if Emitted.beginRefused life log then (log, Json.str "refused")
    else (Emitted.carry step.maxEmitted (step.fingerprint.getD "") life log, toJson life)
  | "emit" =>
    let (log, answer) := Emitted.emit step.maxEmitted (step.attempt.getD 0) (step.session.getD "") log
    (log, match answer with
      | .ok number => toJson number
      | .error refusal => toJson (refusalName refusal))
  | "ask" =>
    let same := step.same.getD []
    let (log, answer) := Emitted.ask step.maxEmitted (step.attempt.getD 0) (step.session.getD "") same.contains log
    (log, match answer with
      | .ok number => toJson number
      | .error refusal => toJson (refusalName refusal))
  | _ => (Emitted.finish log, Json.null)

/-- An emitted row as a reader reads it: its number, its attempt and its session. -/
def numberedJson (row : Nat × Nat × String) : Json :=
  Json.arr #[toJson row.1, toJson row.2.1, row.2.2]

/-- What the readers read of `life`; with `asks`, its questions, where each came among the rows of
the life, and what a resume gives of them too. -/
def lifeJson (log : List EmittedRow) (asks : Bool) (life : Nat) : Json :=
  Json.mkObj
    ([("life", toJson life),
      ("rows", Json.arr ((Emitted.rowsOf life log).map numberedJson).toArray),
      ("complete", toJson (Emitted.complete life log)),
      ("count", match Emitted.countOf life log with | some n => toJson n | none => Json.null)]
     ++ if asks then
       [("asks", Json.arr ((Emitted.asksOf life log).map numberedJson).toArray),
        ("after", toJson (Emitted.asksAfter life log)),
        ("asksAfter", match Emitted.asksAfterOf life log with | some places => toJson places | none => Json.null)]
     else [])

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
    let asks := sc.steps.any (·.op == "ask")
    let carries := sc.steps.any fun step => step.op == "carry" || step.fingerprint.isSome
    Json.mkObj
      ([("answers", Json.arr answers), ("rows", Json.arr (log.map rowJson).toArray),
        ("told", Json.arr ((Emitted.told log).map numberedJson).toArray),
        ("lives", Json.arr (sc.lives.map (lifeJson log asks)).toArray)]
       ++ (if asks then [("toldAsks", Json.arr ((Emitted.toldAsks log).map numberedJson).toArray)] else [])
       ++ if carries then
         [("beganWith", match Emitted.beganWith log with | some f => Json.str f | none => Json.null)]
       else [])

end Conformance.Emitted
