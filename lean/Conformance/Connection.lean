import Lean.Data.Json
import Contraagent.Remote.Connection

/-!
# Scenarios of a connection to a worker

A scenario is a connection's timeout grace and kill grace, and a list of steps, each a call of a
`Connection` (`launch`, `receive`, `cancel`, `cut`, `tick`, `request`) with the clock's reading and
what the call takes. `runScenario` plays it on the specification and returns what each `launch`
and each `request` answers, what the connection reported in the order it happened, and the
launches whose end is the worker's. `tests/lean/connection_scenarios.py` plays the same scenario
on `Connection`.
-/

namespace Conformance.Connection

open Lean (FromJson ToJson Json toJson)
open Contraagent

/-- One call; the fields a call does not take are there all the same. -/
structure Step where
  op : String
  now : Int
  key : String
  workspace : String
  timeout : Int
  id : Nat
  stop : String
  deriving FromJson

structure Scenario where
  timeoutGrace : Int
  killGrace : Int
  steps : List Step
  deriving FromJson

def eventJson : ConnectionEvent → Json
  | .sent (.launch id key workspace) => Json.mkObj [("launch", Json.arr #[toJson id, toJson key, toJson workspace])]
  | .sent (.cancel id) => Json.mkObj [("cancel", toJson id)]
  | .ended id stop => Json.mkObj [("ended", Json.arr #[toJson id, toJson stop])]
  | .released id => Json.mkObj [("released", toJson id)]
  | .ignored f => Json.mkObj [("ignored", Json.arr #[toJson f.id, toJson f.stop])]
  | .cut .lost => Json.mkObj [("cut", Json.null)]
  | .cut (.unresponsive id) => Json.mkObj [("cut", toJson id)]

def answerJson : LaunchAnswer → Json
  | .sent id => Json.mkObj [("sent", toJson id)]
  | .waits id => Json.mkObj [("waits", toJson id)]
  | .closed => "closed"

/-- Play a scenario from its JSON. -/
def runScenario (text : String) : Json :=
  match Json.parse text >>= fun json => (FromJson.fromJson? json : Except String Scenario) with
  | .error message => Json.mkObj [("error", message)]
  | .ok sc =>
    let c : ConnectionConfig := { timeoutGrace := sc.timeoutGrace, killGrace := sc.killGrace }
    let (s, answers) := sc.steps.foldl
      (fun (acc : ConnectionState × Array Json) step =>
        let (s, out) := acc
        match step.op with
        | "launch" =>
          let (answer, s') := s.launch c step.now step.key step.workspace step.timeout
          (s', out.push (answerJson answer))
        | "receive" => (s.receive { id := step.id, stop := step.stop }, out.push Json.null)
        | "cancel" => (s.cancel c step.now step.id, out.push Json.null)
        | "cut" => (s.cut .lost, out.push Json.null)
        | "request" =>
          (s, out.push (match s.requestOf step.id with
            | some key => Json.mkObj [("request", toJson key)]
            | none => "refused"))
        | _ => (s.tick c step.now, out.push Json.null))
      ({}, #[])
    Json.mkObj
      [("answers", Json.arr answers),
       ("events", Json.arr (s.log.reverse.map eventJson).toArray),
       ("reported", toJson ((s.launches.filter (·.reported)).map (·.id)))]

end Conformance.Connection
