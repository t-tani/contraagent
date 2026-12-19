import Contraagent.Runs.Spend

/-!
# What launches cost together

Of `CostTotal`, the total of what launches reported they cost. A total is known exactly when
every part is (`sum_known_iff`), and its cost is the sum of the costs of its parts (`sum_cost`).
Totals add up in any grouping and in any order (`add_assoc`, `add_comm`, `sum_append`,
`sum_flatten`, `sum_perm`): the total of a run is the same whether it adds hops, rounds,
attempts or tasks first, and whatever the order in which they ended.

A total tells what is known of what its launches truly cost (`Tells`): at most that, and that
exactly when it is known. A launch round that reported its cost tells that cost, and one that
reported no cost tells nothing of it but that it is at least 0 (`tells_of`). Totals that tell
of their parts tell of the parts together (`Tells.add`, `sum_tells`). So of launch rounds that
each reported what they cost or reported nothing (`total_of_reports`): their total is known
exactly when every round reported a cost, it is then what they cost, and else it is the sum of
the costs reported, a lower bound of what they cost.
-/

namespace Contraagent.CostTotal

@[simp] theorem add_cost (a b : CostTotal) : (a + b).cost = a.cost + b.cost := rfl

@[simp] theorem add_unknown (a b : CostTotal) : (a + b).unknown = (a.unknown || b.unknown) := rfl

@[simp] theorem zero_cost : ({} : CostTotal).cost = 0 := rfl

@[simp] theorem zero_unknown : ({} : CostTotal).unknown = false := rfl

theorem eq_of {a b : CostTotal} (cost : a.cost = b.cost) (unknown : a.unknown = b.unknown) : a = b := by
  cases a; cases b; simp_all

theorem add_assoc (a b c : CostTotal) : a + b + c = a + (b + c) :=
  eq_of (by simp [Int.add_assoc]) (by simp [Bool.or_assoc])

theorem add_comm (a b : CostTotal) : a + b = b + a :=
  eq_of (by simp [Int.add_comm]) (by simp [Bool.or_comm])

@[simp] theorem zero_add (a : CostTotal) : ({} : CostTotal) + a = a :=
  eq_of (by simp) (by simp)

@[simp] theorem add_zero (a : CostTotal) : a + ({} : CostTotal) = a :=
  eq_of (by simp) (by simp)

@[simp] theorem sum_nil : sum [] = {} := rfl

@[simp] theorem sum_cons (t : CostTotal) (rest : List CostTotal) : sum (t :: rest) = t + sum rest := rfl

theorem sum_append (first second : List CostTotal) : sum (first ++ second) = sum first + sum second := by
  induction first with
  | nil => simp
  | cons t rest ih => simp [ih, add_assoc]

/-- The cost of a total is the sum of the costs of its parts. -/
theorem sum_cost (parts : List CostTotal) : (sum parts).cost = (parts.map (·.cost)).sum := by
  induction parts with
  | nil => rfl
  | cons t rest ih => simp [ih]

theorem sum_unknown (parts : List CostTotal) : (sum parts).unknown = parts.any (·.unknown) := by
  induction parts with
  | nil => rfl
  | cons t rest ih => simp [ih]

/-- A total is known exactly when every part is. -/
theorem sum_known_iff (parts : List CostTotal) : (sum parts).unknown = false ↔ ∀ t ∈ parts, t.unknown = false := by
  rw [sum_unknown]
  simp

/-- Totals added in any order give one total. -/
theorem sum_perm {first second : List CostTotal} (h : first.Perm second) : sum first = sum second := by
  induction h with
  | nil => rfl
  | cons t _ ih => simp [ih]
  | swap a b rest => simp only [sum_cons]; rw [← add_assoc, ← add_assoc, add_comm b a]
  | trans _ _ ih₁ ih₂ => exact ih₁.trans ih₂

/-- The total of groups' totals is the total of all their parts: of a run's tasks, of their
attempts, of their hops or of their rounds. -/
theorem sum_flatten (groups : List (List CostTotal)) : sum (groups.map sum) = sum groups.flatten := by
  induction groups with
  | nil => rfl
  | cons group rest ih => simp [ih, sum_append]

@[simp] theorem of_some (cost : Cost) : of (some cost) = { cost } := rfl

@[simp] theorem of_none : of none = { unknown := true } := rfl

theorem of_unknown (reported : Option Cost) : (of reported).unknown = reported.isNone := by
  cases reported <;> rfl

theorem reported_eq_some (t : CostTotal) (cost : Cost) : t.reported = some cost ↔ t.unknown = false ∧ t.cost = cost := by
  unfold reported
  cases t.unknown <;> simp

theorem reported_eq_none (t : CostTotal) : t.reported = none ↔ t.unknown = true := by
  unfold reported
  cases t.unknown <;> simp

/-- What the total `t` tells of what its launches truly cost, `truth`: at most that, and exactly
that when the total is known. -/
def Tells (t : CostTotal) (truth : Cost) : Prop :=
  t.cost ≤ truth ∧ (t.unknown = false → t.cost = truth)

/-- A launch round that reported what it cost tells that cost; one that reported no cost tells
nothing of it, which is at least 0. -/
theorem tells_of (reported : Option Cost) (truth : Cost) (told : ∀ cost, reported = some cost → cost = truth)
    (nonneg : 0 ≤ truth) : (of reported).Tells truth := by
  cases reported with
  | some cost => have := told cost rfl; subst this; exact ⟨Int.le_refl _, fun _ => rfl⟩
  | none => exact ⟨nonneg, fun no => by cases no⟩

theorem Tells.add {a b : CostTotal} {x y : Cost} (first : a.Tells x) (second : b.Tells y) : (a + b).Tells (x + y) := by
  refine ⟨by simp only [add_cost]; have := first.1; have := second.1; (unfold Cost at *; omega), fun known => ?_⟩
  simp only [add_unknown, Bool.or_eq_false_iff] at known
  simp [first.2 known.1, second.2 known.2]

/-- Totals that each tell of their part tell of the parts together. -/
theorem sum_tells {α : Type} (parts : List α) (total : α → CostTotal) (truth : α → Cost)
    (each : ∀ x ∈ parts, (total x).Tells (truth x)) : (sum (parts.map total)).Tells (parts.map truth).sum := by
  induction parts with
  | nil => exact ⟨Int.le_refl _, fun _ => rfl⟩
  | cons x rest ih =>
    simp only [List.map_cons, sum_cons, List.sum_cons]
    exact (each x List.mem_cons_self).add (ih fun y mem => each y (List.mem_cons_of_mem _ mem))

/-- The total of launch rounds that each reported what it cost (`report`), or reported nothing,
and truly cost at least 0 (`truth`): it is known exactly when every round reported a cost; its
cost is the sum of the costs reported; and it tells what the rounds cost together: exactly that
when it is known, and else a lower bound of it. -/
theorem total_of_reports {α : Type} (rounds : List α) (report : α → Option Cost) (truth : α → Cost)
    (told : ∀ x ∈ rounds, ∀ cost, report x = some cost → cost = truth x) (nonneg : ∀ x ∈ rounds, 0 ≤ truth x) :
    ((sum (rounds.map fun x => of (report x))).unknown = false ↔ ∀ x ∈ rounds, (report x).isSome = true)
      ∧ (sum (rounds.map fun x => of (report x))).cost = (rounds.filterMap report).sum
      ∧ (sum (rounds.map fun x => of (report x))).Tells (rounds.map truth).sum := by
  refine ⟨?_, ?_, sum_tells rounds _ truth fun x mem => tells_of _ _ (told x mem) (nonneg x mem)⟩
  · rw [sum_known_iff]
    simp only [List.mem_map, forall_exists_index, and_imp, forall_apply_eq_imp_iff₂, of_unknown]
    constructor
    · intro h x mem
      cases is : report x with
      | none => have := h x mem; rw [is] at this; cases this
      | some _ => rfl
    · intro h x mem
      cases is : report x with
      | none => have := h x mem; rw [is] at this; cases this
      | some _ => rfl
  · induction rounds with
    | nil => rfl
    | cons x rest ih =>
      simp only [List.map_cons, sum_cons, add_cost, List.filterMap_cons]
      rw [ih (fun y mem => told y (List.mem_cons_of_mem _ mem)) (fun y mem => nonneg y (List.mem_cons_of_mem _ mem))]
      cases report x <;> simp

/-- info: 'Contraagent.CostTotal.total_of_reports' depends on axioms: [propext, Quot.sound] -/
#guard_msgs in
#print axioms total_of_reports

end Contraagent.CostTotal
