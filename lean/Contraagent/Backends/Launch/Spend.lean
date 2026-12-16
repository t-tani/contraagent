import Contraagent.Backends.Launch

/-!
# The spend cap holds

Of the description of `Spend`: a task whose every launch asks `Spend` first and is settled with
what it reported spends at most its cap and one overshoot (`Launches.spent_le`). The overshoot
`δ` is how far one launch may go past the cost cap it was given: a coding agent, or the
wrapper for it, reads its cost after each API call and stops past its cap, and the wrapper stops
a launch under a cost cap the moment some of its spend's cost is not known (`LimitsWatch`), so
`δ` is the cost of one API call of its own model, or of one subagent it waits for, whose cost
comes as that subagent ends. The
overshoots of several launches do not add up, because a launch is admitted only while the
task spent less than its cap, and the launch's own cost cap is what the task may still
spend. A launch that reported its cost is charged that cost, its true cost; one whose cost is not
known is charged its cost cap, so its true cost is at most what it was charged and `δ`
(`settle_truth`).

No launch is admitted once the task spent its cap (`admits_iff`), so nothing launches after
it (`Launches.none_after`). A launch's cost cap is above neither its own nor what the task
may still spend (`limit_le_own`, `limit_le_remaining`). With no cap, every launch is
admitted under its own cost cap, as without a `Spend` (`uncapped`).
-/

namespace Contraagent.Spend

/-- The launches of a task, one after another, from spend `s` to spend `t`: each one
admitted (`admits`), truly costing `truth`, at least nothing and at most `δ` past the cost cap
it was given (`limit own`), reporting that cost or none (`reported`), and settled with what it
reported (`settle`). `own`: the cost cap of a launch of its kind (`max_budget_usd`). -/
inductive Launches (own : Option Cost) (δ : Cost) : Spend → Spend → Prop where
  | done (s : Spend) : Launches own δ s s
  | launch (s t : Spend) (reported : Option Cost) (truth : Cost) (admitted : s.admits = true) (nonneg : 0 ≤ truth)
      (told : ∀ cost, reported = some cost → cost = truth)
      (within : ∀ cap, s.limit own = some cap → truth ≤ cap + δ)
      (rest : Launches own δ (s.settle reported (s.limit own)) t) : Launches own δ s t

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

@[simp] theorem settle_cap (s : Spend) (reported cap : Option Cost) : (s.settle reported cap).cap = s.cap := rfl

@[simp] theorem settle_spent (s : Spend) (reported cap : Option Cost) :
    (s.settle reported cap).spent = s.spent + reported.getD (cap.getD 0) := rfl

/-- A launch round that reported its cost is charged that cost, its true cost; one whose cost is
not known is charged its cost cap, so it truly cost at most what it was charged and `δ`. -/
theorem settle_truth (s : Spend) (reported : Option Cost) (cap δ truth : Cost) (overshoot : 0 ≤ δ)
    (told : ∀ cost, reported = some cost → cost = truth) (within : truth ≤ cap + δ) :
    truth ≤ (s.settle reported (some cap)).spent - s.spent + δ
      ∧ (reported.isSome → (s.settle reported (some cap)).spent - s.spent = truth) := by
  cases reported with
  | some cost =>
    have := told cost rfl
    subst this
    simp only [settle_spent, Option.getD_some, Option.isSome_some, forall_const]
    constructor <;> (unfold Cost at *; omega)
  | none =>
    simp only [settle_spent, Option.getD_none, Option.getD_some, Option.isSome_none]
    exact ⟨by unfold Cost at *; omega, fun no => by cases no⟩

/-- A launch's cost cap is not below 0 while the task may launch, when its own is not. -/
theorem limit_nonneg (s : Spend) (own : Option Cost) (admitted : s.admits = true)
    (ownNonneg : ∀ c, own = some c → 0 ≤ c) (cap : Cost) (limited : s.limit own = some cap) : 0 ≤ cap := by
  unfold admits at admitted
  unfold limit at limited
  cases left : s.remaining with
  | none =>
    rw [left] at limited
    cases own with
    | none => simp at limited
    | some c => simp at limited; rw [← limited]; exact ownNonneg c rfl
  | some l =>
    rw [left] at admitted limited
    simp only [decide_eq_true_eq] at admitted
    cases own with
    | none => simp at limited; (unfold Cost at *; omega)
    | some c => simp at limited; have := ownNonneg c rfl; (unfold Cost at *; omega)

/-- Launches keep the cap. -/
theorem Launches.cap_eq {own : Option Cost} {δ : Cost} {s t : Spend} (h : Launches own δ s t) :
    t.cap = s.cap := by
  induction h with
  | done => rfl
  | launch s t _ _ _ _ _ _ _ ih => rw [ih]; rfl

/-- What the task spent only grows, when no launch's own cost cap is below 0. -/
theorem Launches.spent_ge {own : Option Cost} {δ : Cost} {s t : Spend} (h : Launches own δ s t)
    (ownNonneg : ∀ c, own = some c → 0 ≤ c) : s.spent ≤ t.spent := by
  induction h with
  | done => exact Int.le_refl _
  | launch s t reported truth admitted nonneg told _ _ ih =>
    have charged : 0 ≤ reported.getD ((s.limit own).getD 0) := by
      cases reported with
      | some cost => rw [told cost rfl]; exact nonneg
      | none =>
        cases limited : s.limit own with
        | none => exact Int.le_refl _
        | some cap => exact limit_nonneg s own admitted ownNonneg cap limited
    simp at ih; (unfold Cost at *; omega)

/-- Nothing launches once the task spent its cap. -/
theorem Launches.none_after {own : Option Cost} {δ : Cost} {s t : Spend} (h : Launches own δ s t)
    (spent : s.admits = false) : t = s := by
  cases h with
  | done => rfl
  | launch _ _ _ _ admitted => rw [spent] at admitted; cases admitted

/-- One launch admitted with `s`, truly costing at most `δ` past its cost cap and reporting that
cost or none, leaves the task at most `δ` past its cap once it is settled. -/
theorem one_le (s : Spend) (own reported : Option Cost) (δ cap truth : Cost) (capped : s.cap = some cap)
    (overshoot : 0 ≤ δ) (admitted : s.admits = true) (told : ∀ cost, reported = some cost → cost = truth)
    (within : ∀ c, s.limit own = some c → truth ≤ c + δ) :
    (s.settle reported (s.limit own)).spent ≤ cap + δ := by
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
    cases reported with
    | some cost => rw [told cost rfl]; simp; (unfold Cost at *; omega)
    | none => simp; (unfold Cost at *; omega)

/-- The spend cap holds, but for one overshoot: launches that each ask `Spend` first, truly cost
at most `δ` past the cost cap they were given, report that cost or none, and are settled with what
they reported, take a task that spent at most `δ` past its cap to one that spent at most `δ` past
it. -/
theorem Launches.spent_le {own : Option Cost} {δ : Cost} {s t : Spend} (h : Launches own δ s t)
    (cap : Cost) (capped : s.cap = some cap) (overshoot : 0 ≤ δ) (start : s.spent ≤ cap + δ) : t.spent ≤ cap + δ := by
  induction h with
  | done => exact start
  | launch s t reported truth admitted _ told within _ ih =>
    exact ih (by simpa using capped) (one_le s own reported δ cap truth capped overshoot admitted told within)

/-- A task that has spent nothing spends at most its cap and one overshoot; when its coding
agent stops at the cost cap it is given (`δ` is 0), at most its cap. -/
theorem spent_le_cap (own : Option Cost) (δ cap : Cost) (t : Spend) (overshoot : 0 ≤ δ) (positive : 0 ≤ cap)
    (h : Launches own δ { cap := some cap } t) : t.spent ≤ cap + δ :=
  h.spent_le cap rfl overshoot (by simp; (unfold Cost at *; omega))

/-- info: 'Contraagent.Spend.spent_le_cap' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms spent_le_cap

end Contraagent.Spend
