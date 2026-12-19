import Lean.Data.Json
import Contraagent.Execution.Run
import Contraagent.Execution.Journal
import Contraagent.Runs.Emitted

/-!
# Scenarios of a resume

A scenario is the rows of a journal, the in-flight markers the run left, those of them that
do not read (the keys they are named for), the tasks a resume is asked about, in order, the
keys whose output no longer reads, and the emitted rows logs of some keys, each as the
changes that made it. `runScenario` plays it on the specification and
returns whether each task is skipped, and why each task that an earlier attempt finished
runs again, in the words of the code; and, when the scenario asks (`carries`), of each task the
resume does not skip, whether the run carries the current life of its log into the life the task
begins as it starts (`carries`), and how many rows it carries. `tests/lean/resume_scenarios.py` plays the same scenario on `resume_skip`.
-/

namespace Conformance

/-- What a resume does with a task, by the name the code gives it (`OnResume.name`). -/
instance : Lean.FromJson Contraagent.OnResume where
  fromJson? json := do
    let name ← json.getStr?
    match Contraagent.OnResume.all.find? (·.name == name) with
    | some value => pure value
    | none => throw s!"no on_resume is named {name}"

end Conformance

namespace Conformance.Run

open Lean (FromJson ToJson Json)
open Contraagent

/-- `notified`: whether flow code sent the attempt's life notices; absent is `false`.
`life`: the task's life that the attempt belongs to; absent is `none`. -/
structure ScenarioRow where
  key : String
  ok : Bool
  stop : String
  fingerprint : String
  fingerprintParts : List (String × String)
  outside : String
  outputOfAfter : String
  outputOfFile : String
  notified : Option Bool := none
  life : Option Nat := none
  deriving FromJson

/-- `spliced`: the fingerprint of the task with the row's digest of the file it fills in,
in place of its own (`fingerprint_of`, which the code works out); `none` when there is no
such digest. `hasOrigin`: whether a flow created it. -/
structure ScenarioTask where
  key : String
  kind : String
  unit : String
  fingerprint : String
  fingerprintParts : List (String × String)
  outside : String
  onResume : OnResume
  fingerprintAtStart : Bool
  hasOrigin : Bool
  givenFrom : List String
  createdFrom : List String
  spliced : Option String
  life : Option Nat := none
  deriving FromJson

/-- `markers`: the in-flight markers the run left, each with its task's key and how many
rows the journal held when the task started. `damaged`: the keys of the markers that do not
read, each named by its file only, as `readMarker` reads them. `emits`: the keys whose kind emits
rows or asks questions; absent is none. `emitted`: for some keys, the changes that made the key's
emitted rows log, in order: `begin:<life>:<fingerprint>`, `carry:<life>:<fingerprint>` (with no
cap), `emit` or `finish`; a key it does not name has no log, and absent is no log at all.
`carries`: whether to answer, of each task the resume does not skip, whether it carries as it
begins the life its scenario names (`ScenarioTask.life`, 0 when absent); absent asks nothing of
carries. -/
structure Scenario where
  rows : List ScenarioRow
  tasks : List ScenarioTask
  unread : List String
  markers : List (String × Nat)
  damaged : List String
  emits : Option (List String) := none
  emitted : Option (List (String × List String)) := none
  carries : Option Bool := none
  deriving FromJson

def toRow (r : ScenarioRow) : JournalRow :=
  { key := r.key, ok := r.ok, stop := r.stop, fingerprint := r.fingerprint,
    fingerprintParts := r.fingerprintParts, outside := r.outside, outputOfAfter := r.outputOfAfter,
    outputOfFile := r.outputOfFile, notified := r.notified.getD false, life := r.life }

def toTask (t : ScenarioTask) : Task :=
  { kind := t.kind, unit := t.unit, id := t.key, key := t.key, fingerprint := t.fingerprint,
    fingerprintParts := t.fingerprintParts, outside := t.outside, onResume := t.onResume,
    fingerprintAtStart := t.fingerprintAtStart,
    origin := if t.hasOrigin then some { givenFrom := t.givenFrom, createdFrom := t.createdFrom } else none }

/-- A part of a fingerprint as a reason names it (`_part_name`). -/
def partName : String → String
  | "definition" => "its definition"
  | "params" => "its params"
  | "input_files" => "its input files"
  | "outside" => "its outside state"
  | "output_of" => "the file it fills in (output_of)"
  | other => other

/-- A reason in the words of the code. -/
def reasonText : RerunReason → String
  | .unfinished => "an attempt after its last finished one did not finish"
  | .unread => "its output no longer reads under its output schema"
  | .emittedCut => "the rows it emitted have no end: their count is not known"
  | .refill => "the file it fills in (output_of) is not as the earlier attempts left it"
  | .runAgain => "its kind is declared on_resume=run_again"
  | .lastPartial => "its last result was partial"
  | .outsideChanged => "its outside state changed"
  | .outsideUnknown => "its outside state could not be worked out"
  | .changedUnnamed => "its fingerprint changed: its params or its definition"
  | .kindOrUnit => "its fingerprint changed: its kind or its unit"
  | .divergence parts =>
    "divergence: the flow gave it other params for the same outputs, every task it was given "
      ++ "or created from skipped (a clock, randomness, outside state or changed flow code); changed: "
      ++ ", ".intercalate (parts.map partName)
  | .changed parts => "its fingerprint changed: " ++ ", ".intercalate (parts.map partName)

/-- The life and the fingerprint a change `<life>:<fingerprint>` names. -/
def lifeAndFingerprint (rest : String) : Nat × String :=
  match rest.splitOn ":" with
  | life :: fingerprint => (life.toNat?.getD 0, ":".intercalate fingerprint)
  | [] => (0, "")

/-- The emitted rows log that `changes` make, one after another. -/
def emittedLog (changes : List String) : List EmittedRow :=
  changes.foldl
    (fun log change =>
      match change with
      | "emit" => (Emitted.emit none 0 "" log).1
      | "finish" => Emitted.finish log
      | other =>
        if other.startsWith "begin:" then
          let (life, fingerprint) := lifeAndFingerprint (other.drop 6).toString
          Emitted.begin fingerprint life log
        else if other.startsWith "carry:" then
          let (life, fingerprint) := lifeAndFingerprint (other.drop 6).toString
          Emitted.carry none fingerprint life log
        else Emitted.finish log)
    []

/-- Play a scenario from its JSON: whether each task is skipped, and the reasons by key. -/
def runScenario (text : String) : Json :=
  match Json.parse text >>= fun json => (FromJson.fromJson? json : Except String Scenario) with
  | .error message => Json.mkObj [("error", message)]
  | .ok sc =>
    let env : ResumeEnv :=
      { fingerprintOf := fun _ _ key _ =>
          (((sc.tasks.find? (·.key == key)).bind (·.spliced))).getD "",
        reads := fun task => ! sc.unread.contains task.key,
        unfinished := (unfinishedKeys (sc.rows.map toRow)
          (sc.markers ++ sc.damaged.filterMap fun key => readMarker (sc.rows.map toRow) (key, 0) false)).contains,
        emits := (sc.emits.getD []).contains,
        emittedCount := fun key life =>
          Emitted.countOf life (emittedLog (((sc.emitted.getD []).lookup key).getD [])) }
    let rows := lastRows (sc.rows.map toRow)
    let (state, skips) := sc.tasks.foldl
      (fun (acc : ResumeState × Array Json) t =>
        let (s, skip) := resumeSkip env rows acc.1 (toTask t)
        (s, acc.2.push skip))
      ({}, #[])
    let reruns := (state.reruns.mergeSort fun a b => a.1 ≤ b.1).map fun pair =>
      Json.arr #[pair.1, reasonText pair.2]
    let logOf := fun key => emittedLog (((sc.emitted.getD []).lookup key).getD [])
    let carried := if !(sc.carries.getD false) then [] else
        [("carries", Json.arr ((sc.tasks.zip skips.toList).map fun (t, skip) =>
          if skip == Json.bool true then Json.null
          else
            let task := toTask t
            let log := logOf task.key
            let life := t.life.getD 0
            Json.arr #[Json.bool (carries task log), Lean.toJson
              (Emitted.rowsOf life (beginRows none task life log)).length]).toArray)]
    Json.mkObj ([("skips", Json.arr skips), ("reruns", Json.arr reruns.toArray)] ++ carried)

end Conformance.Run
