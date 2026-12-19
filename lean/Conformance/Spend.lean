import Lean.Data.Json
import Contraagent.Backends.Launch

/-!
# Scenarios of the run spend cap and of the spend log

A scenario is a run spend cap, or none, and what the run spent before it, as a resume begins it;
the reservations and settles of the launches of some tasks, in an order the threads of a run may
give them: a reservation of a launch of one task that may cost a need, or none
(`RunSpend.reserve`), and the settle of a launch round of one task with what it reported it
cost, or with no cost when its cost is not known (`RunSpend.settle`); and some spend logs, each
given by its rows, a `charged` row marked `unknown` or not. Amounts are integers, in a unit
left open. `runScenario` plays the steps on the specification and returns, after each, what it
answers (a reservation's grant) and what the run spend cap then holds: what was spent, the
reservations held, what is free and whether the run spent its cap. Of each log it returns what
its rows charge (`spentOf`), the reservations no charge settles (`unsettled`), the
rows a resume appends (`chargeUnsettled`), and what the rows charge and leave unsettled then.
`tests/lean/spend_scenarios.py` plays the same scenario on `RunSpend` of
`backends/launch.py` and on `runs/spend.py`.
-/

namespace Conformance.Spend

open Lean (FromJson Json toJson)
open Contraagent

/-- One step. `op`: `reserve` (of the task of `key`, with `need`, absent for none) or `settle`
(of the task of `key`, with the `cost` its round reported, absent when its cost is not known). -/
structure Step where
  op : String
  key : String
  need : Option Int := none
  cost : Option Int := none
  deriving FromJson

/-- A row of a spend log, as the log holds it: the task's `key`, with `reserved` or `charged`, and
`unknown` true on a `charged` row of a round whose cost was not known. -/
structure Row where
  key : String
  reserved : Option Int := none
  charged : Option Int := none
  unknown : Option Bool := none
  deriving FromJson

/-- `cap`: the run spend cap, absent for none. `spent`: what the run spent before the steps.
`logs`: the spend logs whose readers are asked. -/
structure Scenario where
  cap : Option Int := none
  spent : Int
  steps : List Step
  logs : List (List Row)
  deriving FromJson

def grantJson : RunGrant → Json
  | .granted amount => Json.mkObj [("granted", match amount with | some a => toJson a | none => Json.null)]
  | .waits => Json.str "waits"
  | .spentOut => Json.str "spent_out"

/-- What the run spend cap holds after a step, with what the step answered. -/
def stateJson (r : RunSpend) (answer : Json) : Json :=
  Json.mkObj
    [("grant", answer), ("spent", toJson r.spent),
     ("held", Json.arr (r.held.map fun held => Json.arr #[Json.str held.1, toJson held.2]).toArray),
     ("free", match r.free with | some left => toJson left | none => Json.null),
     ("spentOut", toJson r.spentOut)]

/-- The run spend cap after `step`, and what `step` answers. -/
def play (r : RunSpend) (step : Step) : Except String (RunSpend × Json) :=
  match step.op with
  | "reserve" =>
    let (r, grant) := r.reserve step.key step.need
    .ok (r, grantJson grant)
  | "settle" => .ok (r.settle step.key step.cost, Json.null)
  | op => .error s!"no step {op}"

def rowOf (row : Row) : Except String SpendRow :=
  match row.reserved, row.charged with
  | some amount, none => .ok (.reserved row.key amount)
  | none, some cost => .ok (.charged row.key cost (row.unknown.getD false))
  | _, _ => .error s!"a row of {row.key} with neither or both of reserved and charged"

def rowJson : SpendRow → Json
  | .reserved key amount => Json.mkObj [("key", Json.str key), ("reserved", toJson amount)]
  | .charged key cost unknown =>
    Json.mkObj ([("key", Json.str key), ("charged", toJson cost)] ++ if unknown then [("unknown", Json.bool true)] else [])

def heldJson (held : List (String × Cost)) : Json :=
  Json.arr (held.map fun h => Json.arr #[Json.str h.1, toJson h.2]).toArray

/-- What the readers read of a log of `rows`, and of it once a resume appended its rows. -/
def logJson (rows : List SpendRow) : Json :=
  let charges := chargeUnsettled rows
  Json.mkObj
    [("spent", toJson (spentOf rows)), ("unsettled", heldJson (unsettled rows)),
     ("charges", Json.arr (charges.map rowJson).toArray),
     ("resumed", toJson (spentOf (rows ++ charges))), ("left", heldJson (unsettled (rows ++ charges)))]

/-- Play a scenario from its JSON: after each step, what it answers and what the run spend cap
holds; and what the readers read of each log. -/
def runScenario (text : String) : Json :=
  let played : Except String Json := do
    let sc : Scenario ← Json.parse text >>= FromJson.fromJson?
    let (_, states) ← sc.steps.foldlM
      (fun (acc : RunSpend × Array Json) step => do
        let (r, answer) ← play acc.1 step
        pure (r, acc.2.push (stateJson r answer)))
      (({ cap := sc.cap, spent := sc.spent } : RunSpend), #[])
    let logs ← sc.logs.mapM fun rows => rows.mapM rowOf
    pure (Json.mkObj [("steps", Json.arr states), ("logs", Json.arr (logs.map logJson).toArray)])
  match played with
  | .ok json => json
  | .error message => Json.mkObj [("error", message)]

end Conformance.Spend
