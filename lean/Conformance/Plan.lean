import Lean.Data.Json
import Contraagent.Routing.Plan

/-!
# Scenarios of the caps of money: which routes they refuse, and what a round is charged

A scenario is a kind's caps of money (`max_spend_usd`, `max_budget_usd`) and the run spend cap,
each or none; whether the route's coding agent reports a cost; the credentials the route may
launch with, the route's own or a pool's members, each with the billing its table declares, or
none, and what its backend says of it (metered or not, and whether each call reports a cost of 0);
and some launch rounds, each on one of those
credentials, with what its task and the run spent before it and what its coding agent reported,
or none. Amounts are integers, in a unit left open. `runScenario` returns why the caps refuse the
route on each credential (`moneyProblem`) and the route itself (`routeMoneyProblem`); and of each
round, what it reserves of the run spend cap (`Spend.reserve`), and, when it launches, the cost cap
it runs under (`Spend.costCap`), what it reports it cost (`charged`), and what its task and the run
spent once it is settled (`Spend.settle`, `RunSpend.settle`). `tests/lean/money_scenarios.py`
plays the same scenario on `_money_problem` and `_route_problem` of `routing/plan.py`, and on
`Spend` of `backends/launch.py` and `Backend.run`.
-/

namespace Conformance.Plan

open Lean (FromJson Json toJson)
open Contraagent

/-- A credential the route may launch with: its label, the billing its table declares
(`"metered"`, `"flat-rate"`, absent for none), whether its backend says it is metered, and whether
each call on it reports a cost of 0. -/
structure Member where
  label : String
  billing : Option String := none
  judged : Bool
  zeroCost : Bool
  deriving FromJson

/-- What the member's table declares of its billing. -/
def Member.declared (m : Member) : Except String (Option Billing) :=
  match m.billing with
  | none => pure none
  | some "metered" => pure (some .metered)
  | some "flat-rate" => pure (some .flatRate)
  | some other => .error s!"no billing {other}"

/-- What is known of the member, as `moneyProblem` takes it. -/
def Member.facts (m : Member) : Except String MoneyFacts := do
  pure { label := m.label, declared := ← m.declared, judged := m.judged, zeroCost := m.zeroCost }

/-- A launch round on the credential numbered `member`, of a task that spent `taskSpent` and a run
that spent `runSpent` before it, whose coding agent reported `agent`, absent when it reported no
cost. -/
structure Round where
  member : Nat
  taskSpent : Int
  runSpent : Int
  agent : Option Int := none
  deriving FromJson

/-- `maxSpendUsd`, `maxBudgetUsd`, `runCap`: the caps, absent for none. `reportsCost`: whether the
route's coding agent reports a cost. -/
structure Scenario where
  maxSpendUsd : Option Int := none
  maxBudgetUsd : Option Int := none
  runCap : Option Int := none
  reportsCost : Bool
  members : List Member
  rounds : List Round
  deriving FromJson

def problemJson : Option MoneyProblem → Json
  | none => Json.null
  | some .noCost => Json.str "noCost"
  | some .zeroCost => Json.str "zeroCost"
  | some .uncapped => Json.str "uncapped"

def optionJson : Option Int → Json
  | some n => toJson n
  | none => Json.null

/-- The key of the task of every round. -/
def roundKey : Key := "t"

/-- What a round reserves, and, when it launches, what it runs under, reports and leaves spent. -/
def roundJson (k : KindConfig) (runCap : Option Cost) (members : List Member) (round : Round) :
    Except String Json := do
  let some member := members[round.member]? | .error s!"no credential {round.member}"
  let metered := (← member.facts).metered
  let spend : Spend := { cap := k.maxSpendUsd, spent := round.taskSpent }
  let run : RunSpend := { cap := runCap, spent := round.runSpent }
  let (reserved, grant) := spend.reserve run roundKey k.maxBudgetUsd metered
  let held := optionJson (reserved.held.lookup roundKey)
  match grant with
  | .granted amount =>
    let cap := spend.costCap k.maxBudgetUsd amount metered
    let reported := charged metered round.agent
    pure <| Json.mkObj
      [("launches", Json.bool true), ("held", held), ("costCap", optionJson cap), ("charged", optionJson reported),
       ("taskSpent", toJson (spend.settle reported cap).spent),
       ("runSpent", toJson (reserved.settle roundKey reported).spent)]
  | .spentOut => pure <| Json.mkObj [("launches", Json.bool false), ("held", held)]
  | .waits => .error "a round waits, though no other round holds a reservation"

/-- Play a scenario from its JSON. -/
def runScenario (text : String) : Json :=
  let played : Except String Json := do
    let sc : Scenario ← Json.parse text >>= FromJson.fromJson?
    let k : KindConfig := { maxSpendUsd := sc.maxSpendUsd, maxBudgetUsd := sc.maxBudgetUsd }
    let facts ← sc.members.mapM Member.facts
    let route := match routeMoneyProblem k sc.runCap sc.reportsCost facts with
      | some (label, problem) => Json.mkObj [("member", Json.str label), ("problem", problemJson (some problem))]
      | none => Json.null
    let rounds ← sc.rounds.mapM (roundJson k sc.runCap sc.members)
    pure <| Json.mkObj
      [("members", Json.arr (facts.map fun f => problemJson (moneyProblem k sc.runCap sc.reportsCost f)).toArray),
       ("route", route), ("rounds", Json.arr rounds.toArray)]
  match played with
  | .ok json => json
  | .error message => Json.mkObj [("error", message)]

end Conformance.Plan
