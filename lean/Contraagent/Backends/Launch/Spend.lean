import Contraagent.Backends.Launch

/-!
# The spend cap holds

Of the description of `Spend`: a task whose every launch asks `Spend` first and is charged
what it cost spends at most its cap and one overshoot (`Launches.spent_le`). The overshoot
`δ` is how far one launch may go past the cost cap it was given: a coding agent reads its
cost after each API call and stops past its cap, so `δ` is the cost of one call. The
overshoots of several launches do not add up, because a launch is admitted only while the
task spent less than its cap, and the launch's own cost cap is what the task may still
spend.

No launch is admitted once the task spent its cap (`admits_iff`), so nothing launches after
it (`Launches.none_after`). A launch's cost cap is above neither its own nor what the task
may still spend (`limit_le_own`, `limit_le_remaining`). With no cap, every launch is
admitted under its own cost cap, as without a `Spend` (`uncapped`).
-/

namespace Contraagent.Spend

/-- The launches of a task, one after another, from spend `s` to spend `t`: each one
admitted (`admits`), costing at least nothing and at most `δ` past the cost cap it was given
(`limit own`), and charged. `own`: the cost cap of a launch of its kind (`max_budget_usd`). -/
inductive Launches (own : Option Cost) (δ : Cost) : Spend → Spend → Prop where
  | done (s : Spend) : Launches own δ s s
  | launch (s t : Spend) (cost : Cost) (admitted : s.admits = true) (nonneg : 0 ≤ cost)
      (within : ∀ cap, s.limit own = some cap → cost ≤ cap + δ)
      (rest : Launches own δ (s.charge cost) t) : Launches own δ s t

/-- With a cap, the task may launch again exactly while its launches spent less than it. -/
theorem admits_iff (s : Spend) (cap : Cost) (capped : s.cap = some cap) :
    s.admits = true ↔ s.spent < cap := by
  simp only [admits, remaining, capped, Option.map_some, decide_eq_true_eq]
  (unfold Cost at *; omega)

/-- A launch's cost cap is not above what the task may still spend. -/
theorem limit_le_remaining (s : Spend) (own : Option Cost) (cap left : Cost)
    (capped : s.remaining = some left) (limited : s.limit own = some cap) : cap ≤ left := by
  unfold limit at limited
  rw [capped] at limited
  cases own with
  | none => simp at limited; (unfold Cost at *; omega)
  | some c => simp at limited; (unfold Cost at *; omega)

/-- A launch's cost cap is not above its own. -/
theorem limit_le_own (s : Spend) (c cap : Cost) (limited : s.limit (some c) = some cap) : cap ≤ c := by
  unfold limit at limited
  cases left : s.remaining with
  | none => rw [left] at limited; simp at limited; (unfold Cost at *; omega)
  | some l => rw [left] at limited; simp at limited; (unfold Cost at *; omega)

/-- With no cap, every launch is admitted, under its own cost cap. -/
theorem uncapped (s : Spend) (own : Option Cost) (none_ : s.cap = none) :
    s.admits = true ∧ s.limit own = own := by
  have left : s.remaining = none := by simp [remaining, none_]
  refine ⟨by simp [admits, left], ?_⟩
  unfold limit
  rw [left]
  cases own <;> rfl

/-- A charge keeps the cap. -/
@[simp] theorem charge_cap (s : Spend) (cost : Cost) : (s.charge cost).cap = s.cap := rfl

@[simp] theorem charge_spent (s : Spend) (cost : Cost) : (s.charge cost).spent = s.spent + cost := rfl

/-- Launches keep the cap. -/
theorem Launches.cap_eq {own : Option Cost} {δ : Cost} {s t : Spend} (h : Launches own δ s t) :
    t.cap = s.cap := by
  induction h with
  | done => rfl
  | launch s t cost _ _ _ _ ih => rw [ih]; rfl

/-- What the task spent only grows. -/
theorem Launches.spent_ge {own : Option Cost} {δ : Cost} {s t : Spend} (h : Launches own δ s t) :
    s.spent ≤ t.spent := by
  induction h with
  | done => exact Int.le_refl _
  | launch s t cost _ nonneg _ _ ih => simp at ih; (unfold Cost at *; omega)

/-- Nothing launches once the task spent its cap. -/
theorem Launches.none_after {own : Option Cost} {δ : Cost} {s t : Spend} (h : Launches own δ s t)
    (spent : s.admits = false) : t = s := by
  cases h with
  | done => rfl
  | launch _ _ _ admitted => rw [spent] at admitted; cases admitted

/-- One launch admitted with `s` and costing at most `δ` past its cost cap leaves the task
at most `δ` past its cap. -/
theorem one_le (s : Spend) (own : Option Cost) (δ cap cost : Cost) (capped : s.cap = some cap)
    (admitted : s.admits = true) (within : ∀ c, s.limit own = some c → cost ≤ c + δ) :
    s.spent + cost ≤ cap + δ := by
  have below := (admits_iff s cap capped).mp admitted
  have left : s.remaining = some (cap - s.spent) := by simp [remaining, capped]
  cases limited : s.limit own with
  | none =>
    unfold limit at limited
    rw [left] at limited
    cases own <;> simp at limited
  | some c =>
    have := limit_le_remaining s own c (cap - s.spent) left limited
    have := within c limited
    (unfold Cost at *; omega)

/-- The spend cap holds, but for one overshoot: launches that each ask `Spend` first, cost at
most `δ` past the cost cap they were given and are charged, take a task that spent at most
`δ` past its cap to one that spent at most `δ` past it. -/
theorem Launches.spent_le {own : Option Cost} {δ : Cost} {s t : Spend} (h : Launches own δ s t)
    (cap : Cost) (capped : s.cap = some cap) (start : s.spent ≤ cap + δ) : t.spent ≤ cap + δ := by
  induction h with
  | done => exact start
  | launch s t cost admitted _ within _ ih =>
    exact ih (by simpa using capped) (by simpa using one_le s own δ cap cost capped admitted within)

/-- A task that has spent nothing spends at most its cap and one overshoot; when its coding
agent stops at the cost cap it is given (`δ` is 0), at most its cap. -/
theorem spent_le_cap (own : Option Cost) (δ cap : Cost) (t : Spend) (overshoot : 0 ≤ δ) (positive : 0 ≤ cap)
    (h : Launches own δ { cap := some cap } t) : t.spent ≤ cap + δ :=
  h.spent_le cap rfl (by simp; (unfold Cost at *; omega))

/-- info: 'Contraagent.Spend.spent_le_cap' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms spent_le_cap

end Contraagent.Spend
