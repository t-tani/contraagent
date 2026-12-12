import Lean.Data.Json
import Contraagent.Runs.Notices

/-!
# Scenarios of a task's notices

A scenario is what one task's notices log is told, in order: a notice sent, the notices a
session takes at a point, or the task's end. `runScenario` plays it on the specification and
returns what each step answers (a notice's number, or none when it was refused; the numbers a
take hands) and the rows of the log after them. `tests/lean/notices_scenarios.py` plays the
same scenario on `runs/notices.py`.
-/

namespace Conformance.Notices

open Lean (FromJson ToJson Json toJson)
open Contraagent

/-- One step. `op`: `send` (with `text`), `take` (with `session` and `point`) or `close`. -/
structure Step where
  op : String
  text : Option String := none
  session : Option String := none
  point : Option String := none
  deriving FromJson

structure Scenario where
  steps : List Step
  deriving FromJson

def pointOf : String → NoticePoint
  | "start" => .start
  | "resume" => .resume
  | "turn" => .turn
  | _ => .final

def pointName : NoticePoint → String
  | .start => "start"
  | .resume => "resume"
  | .turn => "turn"
  | .final => "final"

def rowJson : NoticeRow → Json
  | .sent text => Json.arr #["sent", text]
  | .handed session point numbers => Json.arr #["handed", session, pointName point, Json.arr (numbers.map toJson).toArray]
  | .closed => Json.arr #["closed"]

/-- The log after `step`, and what `step` answers. -/
def play (log : List NoticeRow) (step : Step) : List NoticeRow × Json :=
  match step.op with
  | "send" =>
    let (log, number) := Notices.send (step.text.getD "") log
    (log, match number with | some n => toJson n | none => Json.null)
  | "take" =>
    let (log, numbers) := Notices.take (step.session.getD "") (pointOf (step.point.getD "")) log
    (log, Json.arr (numbers.map toJson).toArray)
  | _ => (Notices.close log, Json.null)

/-- Play a scenario from its JSON: what each step answers, and the log's rows after them. -/
def runScenario (text : String) : Json :=
  match Json.parse text >>= fun json => (FromJson.fromJson? json : Except String Scenario) with
  | .error message => Json.mkObj [("error", message)]
  | .ok sc =>
    let (log, answers) := sc.steps.foldl
      (fun (acc : List NoticeRow × Array Json) step =>
        let (log, answer) := play acc.1 step
        (log, acc.2.push answer))
      ([], #[])
    Json.mkObj [("answers", Json.arr answers), ("rows", Json.arr (log.map rowJson).toArray)]

end Conformance.Notices
