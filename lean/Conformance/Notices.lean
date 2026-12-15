import Lean.Data.Json
import Contraagent.Runs.Notices

/-!
# Scenarios of a task's notices

A scenario is what one task's notices log is told, in order: a notice sent, by a person or by
flow code and under caps or none, the notices a session takes at a point, a round of a
Python task's `contraagent.notices()`, the end of the task's current life, or the beginning
of a new one, an answer to a question, and the tool `ask` of a session asking for the answer to a
question; and it may ask whether flow code sent the current life a notice, as the run does when
it writes the task's journal row, and what a new session is told of the answers. `runScenario`
plays it on the specification and returns what each step answers (a notice's number, or none
when it was refused; the numbers a take hands; the numbers a round of a Python task hands and
whether its iteration ends; whether flow code sent the current life a notice; the number of an
answer, or none; the answers a new session is told, each as its question and its number) and
the rows of the log after them. `tests/lean/notices_scenarios.py` plays the same scenario on
`runs/notices.py`.
-/

namespace Conformance.Notices

open Lean (FromJson ToJson Json toJson)
open Contraagent

/-- One step. `op`: `send` (with `text`, and `sender`, `maxNotices` and `maxLength` when
given: a person's notice under no cap otherwise), `take` (with `session` and `point`), `ask`
(a round of a Python task's iteration, with `session`), `notified` (whether flow code sent the
current life a notice; it changes nothing), `close`, `reopen`, `answer` (an answer to the
question `question` of the emitted life `life` with `text`; `ended`: the run knows the life that
asked ended), `handAnswer` (the tool `ask` of `session` asks for the answer to the question
`question` of the emitted life `life`) or `toldAnswers` (what a new session of the emitted life
`life` is told of the answers; it changes nothing). `life` is 0 when it is missing. -/
structure Step where
  op : String
  text : Option String := none
  sender : Option String := none
  maxNotices : Option Nat := none
  maxLength : Option Nat := none
  session : Option String := none
  point : Option String := none
  question : Option Nat := none
  life : Option Nat := none
  ended : Option Bool := none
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

/-- The question an answer names, as JSON: its life in the emitted rows log and its number. -/
def questionJson (q : Nat × Nat) : Json :=
  Json.arr #[toJson q.1, toJson q.2]

/-- A row as JSON: a person's notice names no sender, and a refused one its length only when
the row holds its first characters only. -/
def rowJson : NoticeRow → Json
  | .sent .person text none => Json.arr #["sent", text]
  | .sent .flow text none => Json.arr #["sent", text, "flow"]
  | .sent .person text (some q) => Json.arr #["sent", text, "person", questionJson q]
  | .sent .flow text (some q) => Json.arr #["sent", text, "flow", questionJson q]
  | .handed session point numbers => Json.arr #["handed", session, pointName point, Json.arr (numbers.map toJson).toArray]
  | .refused reason text none none => Json.arr #["refused", refusalName reason, text]
  | .refused reason text (some length) none => Json.arr #["refused", refusalName reason, text, toJson length]
  | .refused reason text length (some q) =>
    Json.arr #["refused", refusalName reason, text, (match length with | some n => toJson n | none => Json.null),
      questionJson q]
  | .closed => Json.arr #["closed"]
  | .reopened => Json.arr #["reopened"]
  | .answered session number => Json.arr #["answered", session, toJson number]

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
  | "answer" =>
    let (log, number) := Notices.sendAnswer (step.life.getD 0) (step.question.getD 0) (step.text.getD "") (step.ended.getD false) log
    (log, match number with | some n => toJson n | none => Json.null)
  | "handAnswer" =>
    let (log, number) := Notices.handAnswer (step.session.getD "") (step.life.getD 0) (step.question.getD 0) log
    (log, match number with | some n => toJson n | none => Json.null)
  | "toldAnswers" =>
    (log, Json.arr ((Notices.toldAnswers (step.life.getD 0) log).map fun (q, n) => Json.arr #[toJson q, toJson n]).toArray)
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
