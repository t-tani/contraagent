import Contraagent.Routing.Plan

/-!
# Which routes the caps of money refuse, and only those

Of `moneyProblem` and `routeMoneyProblem`, each refusal exactly when its condition holds:

* `moneyProblem_flatRate`: no cap of money refuses a route on a flat-rate login.
* `moneyProblem_declared`: on a credential whose table declares its billing, the caps refuse a route
  or not whatever its backend says of the credential.
* `noCost_iff`: a route on a metered credential under a spend cap, the task's or the run's, whose
  coding agent reports no cost.
* `zeroCost_iff`: a route on a metered credential under any cap of money, whose calls report a cost
  of 0 or one the agent's prices do not give, and that the first refusal does not take.
* `uncapped_iff`: a route on a metered credential of a kind with neither `max_spend_usd` nor
  `max_budget_usd`, under the run spend cap, that neither of the others takes.
* `refused_iff`: a route on a credential is refused exactly when the credential is metered and a
  cap could not count the cost (`Uncounted`) or the run spend cap could not reserve it
  (`Unreserved`); with no cap of money, none is (`moneyProblem_uncapped`).
* `routeMoneyProblem_iff`, `route_refused_iff`, `route_flatRate`: a route is refused for the first
  of its credentials, the route's own or a pool's members in order, that is refused, so exactly
  when one of them is; a route all of whose credentials are flat-rate logins never is.
-/

namespace Contraagent

/-- A cap of money could not count what a launch of a route of kind `k` costs, in a run whose run
spend cap is `runCap`, on a credential of which its backend says `facts`: a spend cap holds and the
route's coding agent reports no cost (`reportsCost` false), or a cap of money holds and each call
reports a cost of 0 or one the agent's prices do not give. -/
def Uncounted (k : KindConfig) (runCap : Option Cost) (reportsCost : Bool) (facts : MoneyFacts) : Prop :=
  (k.spendCapped runCap = true ∧ reportsCost = false) ∨ (k.capped runCap = true ∧ facts.zeroCost = true)

/-- The run spend cap could not reserve what a round of kind `k` may cost: it holds, and the kind
has neither `max_spend_usd` nor `max_budget_usd`. -/
def Unreserved (k : KindConfig) (runCap : Option Cost) : Prop :=
  runCap.isSome = true ∧ k.maxSpendUsd = none ∧ k.maxBudgetUsd = none

/-- `simp` over the cases of the caps, the run spend cap, the agent and the credential. -/
local macro "money_cases" k:ident runCap:ident reportsCost:ident facts:ident : tactic =>
  `(tactic| (
    obtain ⟨maxSpend, maxBudget⟩ := $k
    cases metered : MoneyFacts.metered $facts <;> cases zeroCost : MoneyFacts.zeroCost $facts
      <;> cases maxSpend <;> cases maxBudget <;> cases $runCap:ident <;> cases $reportsCost:ident
      <;> simp [moneyProblem, KindConfig.capped, KindConfig.spendCapped, Uncounted, Unreserved, metered, zeroCost]))

/-- No cap of money refuses a route on a flat-rate login: a launch there costs 0. -/
theorem moneyProblem_flatRate (k : KindConfig) (runCap : Option Cost) (reportsCost : Bool) (facts : MoneyFacts)
    (flat : facts.metered = false) : moneyProblem k runCap reportsCost facts = none := by
  unfold moneyProblem
  simp [flat]

/-- On a credential whose table declares its billing, what the caps of money decide of a route does
not depend on what its backend says of the credential: the declaration wins. -/
theorem moneyProblem_declared (k : KindConfig) (runCap : Option Cost) (reportsCost : Bool) (facts : MoneyFacts)
    (billing : Billing) (judged : Bool) :
    moneyProblem k runCap reportsCost { facts with declared := some billing, judged := judged }
      = moneyProblem k runCap reportsCost { facts with declared := some billing } := by
  cases billing <;> rfl

/-- With no cap of money, no route is refused. -/
theorem moneyProblem_uncapped (k : KindConfig) (reportsCost : Bool) (facts : MoneyFacts)
    (spend : k.maxSpendUsd = none) (budget : k.maxBudgetUsd = none) : moneyProblem k none reportsCost facts = none := by
  unfold moneyProblem KindConfig.capped KindConfig.spendCapped
  simp [spend, budget]

/-- A route is refused because its coding agent reports no cost exactly when its credential is
metered, a spend cap holds, the task's or the run's, and the agent reports no cost. -/
theorem noCost_iff (k : KindConfig) (runCap : Option Cost) (reportsCost : Bool) (facts : MoneyFacts) :
    moneyProblem k runCap reportsCost facts = some .noCost
      ↔ facts.metered = true ∧ k.spendCapped runCap = true ∧ reportsCost = false := by
  money_cases k runCap reportsCost facts

/-- A route is refused because its calls report a cost of 0, or one not priced, exactly when its
credential is metered, a cap of money holds, its calls report so, and it is not refused because its
coding agent reports no cost. -/
theorem zeroCost_iff (k : KindConfig) (runCap : Option Cost) (reportsCost : Bool) (facts : MoneyFacts) :
    moneyProblem k runCap reportsCost facts = some .zeroCost
      ↔ facts.metered = true ∧ k.capped runCap = true ∧ facts.zeroCost = true
        ∧ ¬ (k.spendCapped runCap = true ∧ reportsCost = false) := by
  money_cases k runCap reportsCost facts

/-- A route is refused because its kind has no cost cap to reserve exactly when its credential is
metered, the run spend cap holds, the kind has neither `max_spend_usd` nor `max_budget_usd`, and
neither other refusal takes it: its coding agent reports a cost, and its calls do not report 0. -/
theorem uncapped_iff (k : KindConfig) (runCap : Option Cost) (reportsCost : Bool) (facts : MoneyFacts) :
    moneyProblem k runCap reportsCost facts = some .uncapped
      ↔ facts.metered = true ∧ Unreserved k runCap ∧ reportsCost = true ∧ facts.zeroCost = false := by
  money_cases k runCap reportsCost facts

/-- A route is refused on a credential exactly when the credential is metered and a cap of money
could not count what its launches cost (`Uncounted`), or the run spend cap could not reserve it
(`Unreserved`). -/
theorem refused_iff (k : KindConfig) (runCap : Option Cost) (reportsCost : Bool) (facts : MoneyFacts) :
    (moneyProblem k runCap reportsCost facts).isSome = true
      ↔ facts.metered = true ∧ (Uncounted k runCap reportsCost facts ∨ Unreserved k runCap) := by
  money_cases k runCap reportsCost facts

/-- A route is refused for the first of its credentials that is refused: its own, or the first
member of its pool, in the pool's order, that is refused, with the reason of that one. -/
theorem routeMoneyProblem_iff (k : KindConfig) (runCap : Option Cost) (reportsCost : Bool)
    (members : List MoneyFacts) (label : String) (problem : MoneyProblem) :
    routeMoneyProblem k runCap reportsCost members = some (label, problem)
      ↔ ∃ before facts after, members = before ++ facts :: after
        ∧ (∀ other ∈ before, moneyProblem k runCap reportsCost other = none)
        ∧ facts.label = label ∧ moneyProblem k runCap reportsCost facts = some problem := by
  unfold routeMoneyProblem
  rw [List.findSome?_eq_some_iff]
  constructor
  · rintro ⟨before, facts, after, split, found, earlier⟩
    refine ⟨before, facts, after, split, fun other mem => ?_, ?_⟩
    · have := earlier other mem
      simpa using this
    · cases is : moneyProblem k runCap reportsCost facts with
      | none => simp [is] at found
      | some p =>
        simp only [is, Option.map_some, Option.some.injEq, Prod.mk.injEq] at found
        exact ⟨found.1, by rw [found.2]⟩
  · rintro ⟨before, facts, after, split, earlier, named, found⟩
    refine ⟨before, facts, after, split, ?_, fun other mem => ?_⟩
    · simp [found, named]
    · simp [earlier other mem]

/-- A route is refused exactly when one of its credentials, the route's own or a member of its
pool, is metered and a cap of money could not count what its launches cost there, or the run spend
cap could not reserve it. -/
theorem route_refused_iff (k : KindConfig) (runCap : Option Cost) (reportsCost : Bool) (members : List MoneyFacts) :
    (routeMoneyProblem k runCap reportsCost members).isSome = true
      ↔ ∃ facts ∈ members, facts.metered = true ∧ (Uncounted k runCap reportsCost facts ∨ Unreserved k runCap) := by
  unfold routeMoneyProblem
  rw [List.findSome?_isSome_iff]
  constructor
  · rintro ⟨facts, mem, some_⟩
    refine ⟨facts, mem, (refused_iff k runCap reportsCost facts).mp ?_⟩
    cases is : moneyProblem k runCap reportsCost facts with
    | none => simp [is] at some_
    | some _ => rfl
  · rintro ⟨facts, mem, refused⟩
    refine ⟨facts, mem, ?_⟩
    have := (refused_iff k runCap reportsCost facts).mpr refused
    cases is : moneyProblem k runCap reportsCost facts with
    | none => simp [is] at this
    | some _ => rfl

/-- No cap of money refuses a route all of whose credentials are flat-rate logins: the route's own,
or every member of its pool. -/
theorem route_flatRate (k : KindConfig) (runCap : Option Cost) (reportsCost : Bool) (members : List MoneyFacts)
    (flat : ∀ facts ∈ members, facts.metered = false) : routeMoneyProblem k runCap reportsCost members = none := by
  unfold routeMoneyProblem
  rw [List.findSome?_eq_none_iff]
  intro facts mem
  simp [moneyProblem_flatRate k runCap reportsCost facts (flat facts mem)]

/-- info: 'Contraagent.route_refused_iff' depends on axioms: [propext, Quot.sound] -/
#guard_msgs in
#print axioms route_refused_iff

end Contraagent
