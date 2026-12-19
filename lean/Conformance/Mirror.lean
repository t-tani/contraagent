import Lean.Data.Json
import Contraagent.Remote.Mirror

/-!
# Scenarios of the write-backs of a worker's copies

A scenario is a set of paths, whether the file system takes two paths that differ in case for one
file, the directory's content, and a list of steps: a copy made for an attempt (`begin`), a write
to the directory from outside (`write`), and an attempt that ended (`finish`), with whether it
ended ok, whether its kind keeps a failed attempt's changes, the paths its patterns declare and
the changes the worker reports. `runScenario` plays it on the specification and returns what each
`finish` answers and the directory at the end, at each of the paths.
`tests/lean/mirror_scenarios.py` plays the same scenario on `Mirror`.
-/

namespace Conformance.Mirror

open Lean (FromJson ToJson Json toJson)
open Contraagent

deriving instance FromJson for Change

structure Entry where
  path : String
  digest : Option String
  deriving FromJson

/-- One step; the fields a step does not take are there all the same. -/
structure Step where
  op : String
  workspace : String
  ok : Bool
  keepsFailed : Bool
  confined : Bool
  declared : List String
  changes : List Change
  path : String
  digest : Option String
  deriving FromJson

structure Scenario where
  paths : List String
  fold : Bool
  dir : List Entry
  steps : List Step
  deriving FromJson

def answerJson : WriteBack → Json
  | .written paths ignored => Json.mkObj [("written", Json.arr #[toJson paths, toJson ignored])]
  | .intoGit paths => Json.mkObj [("intoGit", toJson paths)]
  | .refused path => Json.mkObj [("refused", toJson path)]
  | .dropped => "dropped"
  | .unknown => "unknown"

/-- Play a scenario from its JSON. -/
def runScenario (text : String) : Json :=
  match Json.parse text >>= fun json => (FromJson.fromJson? json : Except String Scenario) with
  | .error message => Json.mkObj [("error", message)]
  | .ok sc =>
    let sameFile : String → String → Bool := fun a b => if sc.fold then a.toLower == b.toLower else a == b
    let start : Dir := fun q => (sc.dir.find? (·.path == q)).bind (·.digest)
    let (_, dir, answers) := sc.steps.foldl
      (fun (acc : MirrorState × Dir × Array Json) step =>
        let (s, dir, out) := acc
        match step.op with
        | "begin" => (s.begin dir step.workspace, dir, out.push Json.null)
        | "write" =>
          let dir' : Dir := fun q => if sameFile q step.path then step.digest else dir q
          (s, dir', out.push Json.null)
        | _ =>
          let declared : String → Bool := fun p => step.declared.contains p
          let (answer, dir', s') := s.finish sameFile declared dir step.workspace step.ok step.keepsFailed step.confined step.changes
          (s', dir', out.push (answerJson answer)))
      ({}, start, #[])
    Json.mkObj
      [("answers", Json.arr answers),
       ("dir", Json.arr (sc.paths.map fun p => Json.arr #[toJson p, toJson (dir p)]).toArray)]

end Conformance.Mirror
