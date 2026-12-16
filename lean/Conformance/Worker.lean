import Lean.Data.Json
import Contraagent.Remote.Worker.Host

/-!
# Scenarios of a run's workers on one host

A scenario is the time after which a worker kills a group it asked to stop, and a list of steps
at times that do not go back: a call of a worker (`start`, `launch`, `cancel`, `eof`, `tick`,
`reap`), the start of a worker that takes the number `fresh` gives (`fresh`), or a group that
ends on its own (`exit`), beside the host's operating system as `HostPlay` takes it. A step
whose `current` is true is a call of the worker that holds the file, whatever its `inc`. `runScenario` plays it on the specification and returns what the workers
reported in the order it happened, the groups alive, the file's records and the worker that
holds the file at the end.
`tests/lean/worker_scenarios.py` plays the same scenario on `WorkerFile`.
-/

namespace Conformance.Worker

open Lean (FromJson ToJson Json toJson)
open Contraagent

/-- One step; the fields a step does not take are there all the same. -/
structure Step where
  op : String
  now : Int
  inc : Nat
  id : Nat
  workspace : String
  group : Nat
  current : Bool
  deriving FromJson

structure Scenario where
  killAfter : Int
  steps : List Step
  deriving FromJson

def eventJson : WorkerEvent → Json
  | .started inc id g => Json.mkObj [("started", Json.arr #[toJson inc, toJson id, toJson g])]
  | .refused inc id => Json.mkObj [("refused", Json.arr #[toJson inc, toJson id])]
  | .term g => Json.mkObj [("term", toJson g)]
  | .kill g => Json.mkObj [("kill", toJson g)]
  | .ended inc id => Json.mkObj [("ended", Json.arr #[toJson inc, toJson id])]

def recordJson (r : WorkerRecord) : Json :=
  Json.arr #[toJson r.incarnation, toJson r.id, toJson r.workspace, toJson r.group, toJson r.killAt]

/-- Play a scenario from its JSON. -/
def runScenario (text : String) : Json :=
  match Json.parse text >>= fun json => (FromJson.fromJson? json : Except String Scenario) with
  | .error message => Json.mkObj [("error", message)]
  | .ok sc =>
    let c : WorkerConfig := { killAfter := sc.killAfter }
    let p := sc.steps.foldl
      (fun (p : HostPlay) step =>
        let inc := if step.current then p.state.current else step.inc
        match step.op with
        | "start" => p.start step.now inc
        | "fresh" => p.start step.now p.state.fresh
        | "launch" => p.launch step.now inc step.id step.workspace
        | "cancel" => p.cancel c step.now inc step.id
        | "eof" => p.eof c step.now inc
        | "tick" => p.tick step.now
        | "reap" => p.reap step.now inc
        | _ => p.exit step.now step.group)
      {}
    Json.mkObj
      [("events", Json.arr (p.state.log.reverse.map eventJson).toArray),
       ("alive", toJson p.alive),
       ("records", Json.arr (p.state.records.map recordJson).toArray),
       ("current", toJson p.state.current)]

end Conformance.Worker
