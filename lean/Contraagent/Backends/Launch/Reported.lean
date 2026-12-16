import Contraagent.Backends.Launch.Grant
import Contraagent.Runs.Spend.Total
import Contraagent.Runs.Spend.Charges

/-!
# What a launch reported, and what its settle charges

Of the descriptions of `RunSpend.settle`, `Spend.settle` and `withChildren`. A launch round whose
cost is not known is charged its reservation by the run (`RunSpend.charge_unknown`). The round
reserved before it launched, so the reservation it is charged is what it was granted
(`unknown_charges_grant`), and the cost cap it ran under under the task's spend cap and that grant
is that same amount (`Spend.limitUnder_reserve`), so the task is charged it too
(`unknown_charges_task`). With no run spend cap the round reserved nothing, and the run charges it
0 (`unknown_uncapped`). A round that reported its cost is charged that cost by both
(`RunSpend.charge_known`, `Spend.settle_spent`).

What a launch reports it cost with its coding agent's subagents is a cost exactly when the
launch's own session and every subagent reported one, and it is then their sum
(`withChildren_eq_some`); it is not known when any of them is not (`withChildren_eq_none`); and
when it is a cost, it is what they truly cost together (`withChildren_truth`).
-/

namespace Contraagent

/-- `omega` over costs, which are integers. -/
local macro "reported_omega" : tactic => `(tactic| first | (unfold Cost at *; omega) | omega)

namespace RunSpend

/-- A round of the task of `key`, which holds no reservation as it reserves, that was granted
`amount` and whose cost is not known, is charged `amount` by the run. -/
theorem unknown_charges_grant (r : RunSpend) (key : Key) (need : Option Cost) (amount : Cost)
    (fresh : key ∉ r.held.map (·.1)) (granted : (r.reserve key need).2 = .granted (some amount)) :
    (r.reserve key need).1.charge key none = amount := by
  rcases reserve_cases r key need with ⟨grant, same, none_⟩ | ⟨_, given, _, _, _, _, is⟩
  · rw [same] at granted
    exact absurd granted (none_ amount)
  · rw [is] at granted ⊢
    simp only [hold, RunGrant.granted.injEq, Option.some.injEq] at granted
    subst granted
    simp [hold, reservationOf, lookup_snoc_fresh r.held key given fresh]

/-- With no run spend cap, a round of the task of `key`, which holds no reservation as it
reserves, whose cost is not known is charged 0 by the run. -/
theorem unknown_uncapped (r : RunSpend) (key : Key) (need : Option Cost) (uncapped : r.cap = none)
    (fresh : key ∉ r.held.map (·.1)) : (r.reserve key need).1.charge key none = 0 := by
  rw [reserve_uncapped r key need uncapped]
  simp [reservationOf, lookup_fresh r.held key fresh]

end RunSpend

namespace Spend

/-- A round of a task under the run spend cap, whose task holds no reservation as it reserves the
cost cap its task's spend cap gives (`limit own`), and which was granted `amount`, ran under the
cost cap `amount`; when its cost is not known, the run and the task both charge it `amount`. -/
theorem unknown_charges_task (s : Spend) (own : Option Cost) (r : RunSpend) (key : Key) (amount : Cost)
    (fresh : key ∉ r.held.map (·.1)) (granted : (r.reserve key (s.limit own)).2 = .granted (some amount)) :
    (r.reserve key (s.limit own)).1.charge key none = amount
      ∧ (s.settle none (s.limitUnder own (some amount))).spent = s.spent + amount := by
  refine ⟨RunSpend.unknown_charges_grant r key _ amount fresh granted, ?_⟩
  rw [settle_spent, limitUnder_reserve s own r key amount granted]
  rfl

end Spend

/-- What a launch reports it cost with its subagents is a cost exactly when its own session and
every subagent reported one, and it is then their sum. -/
theorem withChildren_eq_some (parent : Option Cost) (children : List (Option Cost)) (cost : Cost) :
    withChildren parent children = some cost ↔
      ∃ (own : Cost) (costs : List Cost), parent = some own ∧ children = costs.map some ∧ cost = own + costs.sum := by
  unfold withChildren
  rw [CostTotal.reported_eq_some, CostTotal.sum_known_iff, CostTotal.sum_cost]
  constructor
  · rintro ⟨known, is⟩
    have each : ∀ x ∈ parent :: children, x.isSome = true := by
      intro x mem
      have := known (CostTotal.of x) (List.mem_map_of_mem mem)
      rw [CostTotal.of_unknown] at this
      cases x <;> simp_all
    obtain ⟨own, rfl⟩ := Option.isSome_iff_exists.mp (each parent List.mem_cons_self)
    refine ⟨own, children.filterMap id, rfl, ?_, ?_⟩
    · have : ∀ l : List (Option Cost), (∀ x ∈ l, x.isSome = true) → l = (l.filterMap id).map some := by
        intro l all
        induction l with
        | nil => rfl
        | cons x rest ih =>
          obtain ⟨v, rfl⟩ := Option.isSome_iff_exists.mp (all x List.mem_cons_self)
          simp only [List.filterMap_cons, id, List.map_cons]
          exact congrArg _ (ih fun y mem => all y (List.mem_cons_of_mem _ mem))
      exact this children fun x mem => each x (List.mem_cons_of_mem _ mem)
    · rw [← is]
      simp only [List.map_cons, List.map_map, CostTotal.of_some, List.sum_cons]
      have : ∀ l : List (Option Cost), (∀ x ∈ l, x.isSome = true) →
          (l.map ((·.cost) ∘ CostTotal.of)).sum = (l.filterMap id).sum := by
        intro l all
        induction l with
        | nil => rfl
        | cons x rest ih =>
          obtain ⟨v, rfl⟩ := Option.isSome_iff_exists.mp (all x List.mem_cons_self)
          simp only [List.map_cons, Function.comp, CostTotal.of_some, List.sum_cons, List.filterMap_cons, id]
          rw [ih fun y mem => all y (List.mem_cons_of_mem _ mem)]
      rw [this children fun x mem => each x (List.mem_cons_of_mem _ mem)]
  · rintro ⟨own, costs, rfl, rfl, rfl⟩
    refine ⟨?_, ?_⟩
    · intro t mem
      simp only [List.map_cons, List.map_map, List.mem_cons, List.mem_map, Function.comp] at mem
      rcases mem with rfl | ⟨c, _, rfl⟩ <;> rfl
    · simp only [List.map_cons, List.map_map, CostTotal.of_some, List.sum_cons]
      congr 1
      induction costs with
      | nil => rfl
      | cons c rest ih => simp only [List.map_cons, Function.comp, CostTotal.of_some, List.sum_cons] at ih ⊢; rw [ih]

/-- What a launch reports it cost with its subagents is not known when its own session's cost or
a subagent's is not. -/
theorem withChildren_eq_none (parent : Option Cost) (children : List (Option Cost)) :
    withChildren parent children = none ↔ parent = none ∨ none ∈ children := by
  unfold withChildren
  rw [CostTotal.reported_eq_none, CostTotal.sum_unknown]
  simp only [List.map_cons, List.any_cons, CostTotal.of_unknown, Bool.or_eq_true, List.any_map,
    List.any_eq_true, Function.comp, Option.isNone_iff_eq_none]
  constructor
  · rintro (none_ | ⟨x, mem, rfl⟩)
    · exact Or.inl none_
    · exact Or.inr mem
  · rintro (none_ | mem)
    · exact Or.inl none_
    · exact Or.inr ⟨none, mem, rfl⟩

/-- What a launch reports it cost with its subagents, when it is a cost, is what the launch's own
session and its subagents truly cost together, when each that reported a cost reported what it
cost. -/
theorem withChildren_truth (parent : Option Cost) (children : List (Option Cost)) (own : Cost) (truths : List Cost)
    (cost : Cost) (ownTold : ∀ c, parent = some c → c = own) (length : children.length = truths.length)
    (told : ∀ i (h₁ : i < children.length) (h₂ : i < truths.length) c, children[i] = some c → c = truths[i])
    (reported : withChildren parent children = some cost) : cost = own + truths.sum := by
  obtain ⟨p, costs, rfl, rfl, rfl⟩ := (withChildren_eq_some _ _ _).mp reported
  rw [ownTold p rfl]
  simp only [List.length_map] at length
  have : costs = truths := by
    apply List.ext_getElem length
    intro i h₁ h₂
    exact told i (by simpa using h₁) h₂ _ (by simp)
  rw [this]

/-- info: 'Contraagent.Spend.unknown_charges_task' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Spend.unknown_charges_task

/-- info: 'Contraagent.withChildren_truth' depends on axioms: [propext, Quot.sound] -/
#guard_msgs in
#print axioms withChildren_truth

end Contraagent
