import Lean.Data.Json
import Contraagent.Runs.Notices

/-!
# Scenarios of a task's notices

A scenario is what one task's notices log is told, in order: a notice sent, by a person or by
flow code and under caps or none, the notices a session takes at a point, a round of a
Python task's `contraagent.notices()`, the end of the task's current life, or the beginning
of a new one; and it may ask whether flow code sent the current life a notice, as the run
does when it writes the task's journal row. `runScenario` plays it on the specification and
returns what each step answers (a notice's number, or none when it was refused; the numbers
a take hands; the numbers a round of a Python task hands and whether its iteration ends;
whether flow code sent the current life a notice) and the rows of the log after them. `tests/lean/notices_scenarios.py` plays the same scenario on
`runs/notices.py`.
-/

namespace Conformance.Notices

open Lean (FromJson ToJson Json toJson)
open Contraagent

/-- One step. `op`: `send` (with `text`, and `sender`, `maxNotices` and `maxLength` when
given: a person's notice under no cap otherwise), `take` (with `session` and `point`), `ask`
(a round of a Python task's iteration, with `session`), `notified` (whether flow code sent the
current life a notice; it changes nothing), `close` or `reopen`. -/
structure Step where
  op : String
  text : Option String := none
  sender : Option String := none
  maxNotices : Option Nat := none
  maxLength : Option Nat := none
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
  | "asked" => .asked
  | _ => .final

def pointName : NoticePoint → String
  | .start => "start"
  | .resume => "resume"
  | .turn => "turn"
  | .final => "final"
  | .asked => "asked"

def senderOf : Option String → NoticeSender
  | some "flow" => .flow
  | _ => .person

def refusalName : NoticeRefusal → String
  | .ended => "ended"
  | .full => "full"
  | .long => "long"

/-- A row as JSON: a person's notice names no sender, and a refused one its length only when
the row holds its first characters only. -/
def rowJson : NoticeRow → Json
  | .sent .person text => Json.arr #["sent", text]
  | .sent .flow text => Json.arr #["sent", text, "flow"]
  | .handed session point numbers => Json.arr #["handed", session, pointName point, Json.arr (numbers.map toJson).toArray]
  | .refused reason text none => Json.arr #["refused", refusalName reason, text]
  | .refused reason text (some length) => Json.arr #["refused", refusalName reason, text, toJson length]
  | .closed => Json.arr #["closed"]
  | .reopened => Json.arr #["reopened"]

/-- The log after `step`, and what `step` answers. -/
def play (log : List NoticeRow) (step : Step) : List NoticeRow × Json :=
  match step.op with
  | "send" =>
    let (log, number) := Notices.send (senderOf step.sender) (step.text.getD "") step.maxNotices step.maxLength log
    (log, match number with | some n => toJson n | none => Json.null)
  | "take" =>
    let (log, numbers) := Notices.take (step.session.getD "") (pointOf (step.point.getD "")) log
    (log, Json.arr (numbers.map toJson).toArray)
  | "ask" =>
    let (log, numbers, ended) := Notices.ask (step.session.getD "") log
    (log, Json.mkObj [("handed", Json.arr (numbers.map toJson).toArray), ("ended", toJson ended)])
  | "notified" => (log, toJson (Notices.notified log))
  | "reopen" => (Notices.reopen log, Json.null)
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
