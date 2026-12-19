import Contraagent.Backends.Launch.Spend
import Contraagent.Runs.Spend.Charges

/-!
# The run spend cap holds

Of the description of `RunSpend`: whatever the order in which the launches of a run reserve
and settle, each launch round truly costing at most its reservation and one overshoot `δ`, and
reporting either that cost or none, with at most `m` reservations held at once, what the run
spent stays at most the cap and `δ` for each of the `m` (`Steps.spent_le`). The overshoot is how
far one launch may go past the cost cap it was given, the cost of one API call of its own model, or one subagent it waits for, whose cost comes as that subagent ends, since a coding
agent reads its cost after each call and a launch under a cost cap stops the moment some of its
spend's cost is not known. A launch runs under a cost cap no greater than its grant
(`Spend.limitUnder_le_grant`), so it costs at most its reservation and `δ`.

A settle charges what the round reported, its true cost, or, when the round's cost is not known,
its reservation (`charge_known`, `charge_unknown`). So a round charged is charged at most its
reservation and `δ` whatever it reported, and its true cost is at most what it was charged and
`δ`, or exactly what it was charged when it reported its cost (`truth_le_charge`): a settle never
charges a round less than it cost but for the `δ` of a round whose cost is not known.

The proof follows what the run has committed: what it spent, and for each reservation held, the
reservation and `δ` (`committed`). A settle does not raise it. A reservation that is granted is at
most what is free (`reserve_le_free`), so it raises what is committed to at most the cap and `δ`
for each reservation then held; and it reserves all that is free only while no other launch
holds a reservation. So what is committed never passes the larger of where it began and the cap
and `m` overshoots (`Steps.committed_le`), and what was spent is at most what is committed.

Once the run spent its cap, nothing is granted and nothing changes (`reserve_spentOut`,
`Steps.none_after`). With no cap, every launch is granted with no amount, and its cost cap is the
one `Spend.limit` gives (`reserve_uncapped`, `Spend.limitUnder_none`).
-/

namespace Contraagent

/-- `cost_omega` over costs, which are integers. -/
local macro "cost_omega" : tactic => `(tactic| first | (unfold Cost at *; omega) | omega)

/-! ## The cost cap of a launch under a grant -/

namespace Spend

/-- With no grant, the cost cap of a launch is the one under the task's spend cap. -/
theorem limitUnder_none (s : Spend) (own : Option Cost) : s.limitUnder own none = s.limit own := by
  unfold limitUnder
  cases s.limit own <;> rfl

/-- A launch's cost cap under a grant is not above the grant. -/
theorem limitUnder_le_grant (s : Spend) (own : Option Cost) (granted cap : Cost)
    (limited : s.limitUnder own (some granted) = some cap) : cap ≤ granted := by
  unfold limitUnder at limited
  cases under : s.limit own with
  | none => rw [under] at limited; simp at limited; cost_omega
  | some c => rw [under] at limited; simp at limited; cost_omega

/-- A launch's cost cap under a grant is not above its cost cap under the task's spend cap. -/
theorem limitUnder_le_limit (s : Spend) (own : Option Cost) (grant : Option Cost) (cap limit : Cost)
    (limited : s.limitUnder own grant = some cap) (under : s.limit own = some limit) : cap ≤ limit := by
  unfold limitUnder at limited
  rw [under] at limited
  cases grant with
  | none => simp at limited; cost_omega
  | some g => simp at limited; cost_omega

/-- A launch's cost cap under a grant is not above what the task may still spend. -/
theorem limitUnder_le_remaining (s : Spend) (own grant : Option Cost) (cap left : Cost)
    (capped : s.remaining = some left) (limited : s.limitUnder own grant = some cap) : cap ≤ left := by
  cases under : s.limit own with
  | none =>
    unfold limit at under
    rw [capped] at under
    cases own <;> simp at under
  | some limit =>
    exact Int.le_trans (limitUnder_le_limit s own grant cap limit limited under)
      (limit_le_remaining s own limit left capped under)

/-- A launch's cost cap under a grant is not above its own. -/
theorem limitUnder_le_own (s : Spend) (own cap : Cost) (grant : Option Cost)
    (limited : s.limitUnder (some own) grant = some cap) : cap ≤ own := by
  cases under : s.limit (some own) with
  | none =>
    unfold limit at under
    cases left : s.remaining <;> rw [left] at under <;> simp at under
  | some limit =>
    exact Int.le_trans (limitUnder_le_limit s (some own) grant cap limit limited under)
      (limit_le_own s own limit under)

end Spend

/-! ## A reservation -/

theorem sum_nonneg (l : List Cost) (nonneg : ∀ x ∈ l, 0 ≤ x) : 0 ≤ l.sum := by
  induction l with
  | nil => simp
  | cons x rest ih =>
    simp only [List.sum_cons]
    have := nonneg x (List.mem_cons_self ..)
    have := ih fun y mem => nonneg y (List.mem_cons_of_mem _ mem)
    cost_omega

theorem le_sum_of_mem (l : List Cost) (x : Cost) (mem : x ∈ l) (nonneg : ∀ y ∈ l, 0 ≤ y) : x ≤ l.sum := by
  induction l with
  | nil => cases mem
  | cons y rest ih =>
    simp only [List.sum_cons]
    rcases List.mem_cons.mp mem with same | later
    · subst same
      have := sum_nonneg rest fun z held => nonneg z (List.mem_cons_of_mem _ held)
      cost_omega
    · have := nonneg y (List.mem_cons_self ..)
      have := ih later fun z held => nonneg z (List.mem_cons_of_mem _ held)
      cost_omega

theorem sum_map_filter {α : Type} (l : List α) (p : α → Bool) (f : α → Cost) :
    (l.map f).sum = ((l.filter p).map f).sum + ((l.filter fun x => !p x).map f).sum := by
  induction l with
  | nil => simp
  | cons x rest ih =>
    by_cases holds : p x = true
    · simp [holds, ih]; cost_omega
    · simp [holds, ih]; cost_omega

namespace RunSpend

/-- What the run has committed, given the overshoot `δ` of a launch: what it spent, and for
each reservation held, the reservation and `δ`. -/
def committed (r : RunSpend) (δ : Cost) : Cost :=
  r.spent + (r.held.map fun held => held.2 + δ).sum

/-- No reservation held is below 0. -/
def Nonneg (r : RunSpend) : Prop :=
  ∀ held ∈ r.held, 0 ≤ held.2

theorem committed_eq (r : RunSpend) (δ : Cost) : r.committed δ = r.spent + r.reserved + δ * r.held.length := by
  unfold committed reserved
  have : ∀ (l : List (Key × Cost)), (l.map fun held => held.2 + δ).sum = (l.map (·.2)).sum + δ * l.length := by
    intro l
    induction l with
    | nil => simp
    | cons x rest ih =>
      simp only [List.map_cons, List.sum_cons, ih, List.length_cons]
      push_cast
      rw [Int.mul_add, Int.mul_one]
      cost_omega
  rw [this]
  cost_omega

/-- What was spent is at most what is committed. -/
theorem spent_le_committed (r : RunSpend) (δ : Cost) (overshoot : 0 ≤ δ) (nonneg : r.Nonneg) :
    r.spent ≤ r.committed δ := by
  unfold committed
  have := sum_nonneg (r.held.map fun held => held.2 + δ) (by
    intro x mem
    obtain ⟨held, inHeld, rfl⟩ := List.mem_map.mp mem
    have := nonneg held inHeld
    cost_omega)
  cost_omega

@[simp] theorem hold_cap (r : RunSpend) (key : Key) (amount : Cost) : (r.hold key amount).1.cap = r.cap := rfl

@[simp] theorem hold_spent (r : RunSpend) (key : Key) (amount : Cost) : (r.hold key amount).1.spent = r.spent := rfl

@[simp] theorem settle_cap (r : RunSpend) (key : Key) (reported : Option Cost) :
    (r.settle key reported).cap = r.cap := rfl

@[simp] theorem settle_spent (r : RunSpend) (key : Key) (reported : Option Cost) :
    (r.settle key reported).spent = r.spent + r.charge key reported := rfl

@[simp] theorem settle_held (r : RunSpend) (key : Key) (reported : Option Cost) :
    (r.settle key reported).held = r.held.filter (·.1 != key) := rfl

/-- A settle charges a round that reported its cost that cost. -/
@[simp] theorem charge_known (r : RunSpend) (key : Key) (cost : Cost) : r.charge key (some cost) = cost := rfl

/-- A settle charges a round whose cost is not known the reservation of its key, 0 when it holds
none. -/
@[simp] theorem charge_unknown (r : RunSpend) (key : Key) : r.charge key none = reservationOf key r.held := rfl

/-- A round whose key holds the reservation `amount`, that truly cost `truth`, at most the
reservation and `δ`, and that reported that cost or none, is charged at most the reservation and
`δ`; its true cost is at most what it is charged and `δ`, and is what it is charged when it
reported its cost. -/
theorem truth_le_charge (r : RunSpend) (key : Key) (amount δ truth : Cost) (reported : Option Cost)
    (overshoot : 0 ≤ δ) (held : r.held.lookup key = some amount) (told : ∀ cost, reported = some cost → cost = truth)
    (within : truth ≤ amount + δ) :
    r.charge key reported ≤ amount + δ ∧ truth ≤ r.charge key reported + δ
      ∧ (reported.isSome → r.charge key reported = truth) := by
  cases reported with
  | some cost =>
    have := told cost rfl
    subst this
    exact ⟨within, by simp; cost_omega, fun _ => rfl⟩
  | none =>
    have charged : r.charge key none = amount := by simp [reservationOf, held]
    rw [charged]
    exact ⟨by cost_omega, within, fun no => by cases no⟩

/-- A reservation leaves the run as it was, with no amount granted, or holds one more
reservation, granted: an amount at most what is free, which is above 0, and the launch's need,
or all that is free while no other launch holds a reservation. -/
theorem reserve_cases (r : RunSpend) (key : Key) (need : Option Cost) :
    (∃ grant, r.reserve key need = (r, grant) ∧ ∀ amount, grant ≠ .granted (some amount))
      ∨ ∃ left amount, r.free = some left ∧ 0 < left ∧ amount ≤ left
        ∧ (need = some amount ∨ (r.held = [] ∧ amount = left))
        ∧ r.reserve key need = r.hold key amount := by
  have rest : ∀ left, (∃ grant, r.rest key left = (r, grant) ∧ ∀ amount, grant ≠ .granted (some amount))
      ∨ (r.held = [] ∧ r.rest key left = r.hold key left) := by
    intro left
    unfold rest
    split
    · rename_i empty
      exact Or.inr ⟨List.isEmpty_iff.mp empty, rfl⟩
    · exact Or.inl ⟨_, rfl, fun _ no => by cases no⟩
  cases free : r.free with
  | none =>
    left
    refine ⟨.granted none, ?_, fun _ no => by cases no⟩
    simp [reserve, free]
  | some left =>
    by_cases spent : left ≤ 0
    · left
      refine ⟨if r.held.isEmpty then .spentOut else .waits, ?_, fun _ no => by split at no <;> cases no⟩
      simp [reserve, free, spent]
    · have positive : 0 < left := by cost_omega
      have shape : r.reserve key need = match need with
          | some n => if n ≤ left then r.hold key n else r.rest key left
          | none => r.rest key left := by
        simp only [reserve, free, spent, ↓reduceIte]
        cases need <;> rfl
      rw [shape]
      cases need with
      | some n =>
        dsimp only
        split
        · rename_i fits
          exact Or.inr ⟨left, n, rfl, positive, fits, Or.inl rfl, rfl⟩
        · rcases rest left with waits | ⟨empty, is⟩
          · exact Or.inl waits
          · exact Or.inr ⟨left, left, rfl, positive, Int.le_refl _, Or.inr ⟨empty, rfl⟩, is⟩
      | none =>
        dsimp only
        rcases rest left with waits | ⟨empty, is⟩
        · exact Or.inl waits
        · exact Or.inr ⟨left, left, rfl, positive, Int.le_refl _, Or.inr ⟨empty, rfl⟩, is⟩

/-- A reservation keeps the cap. -/
@[simp] theorem reserve_cap (r : RunSpend) (key : Key) (need : Option Cost) : (r.reserve key need).1.cap = r.cap := by
  rcases reserve_cases r key need with ⟨_, is, _⟩ | ⟨_, _, _, _, _, _, is⟩ <;> rw [is] <;> rfl

/-- A reservation keeps what was spent. -/
@[simp] theorem reserve_spent (r : RunSpend) (key : Key) (need : Option Cost) :
    (r.reserve key need).1.spent = r.spent := by
  rcases reserve_cases r key need with ⟨_, is, _⟩ | ⟨_, _, _, _, _, _, is⟩ <;> rw [is] <;> rfl

/-- A reservation that is granted an amount holds it, and it is at most what is free, which is
above 0: the launch's need, or all that is free while no other launch holds a reservation. -/
theorem reserve_le_free (r : RunSpend) (key : Key) (need : Option Cost) (amount : Cost)
    (granted : (r.reserve key need).2 = .granted (some amount)) :
    ∃ left, r.free = some left ∧ 0 < left ∧ amount ≤ left ∧ (need = some amount ∨ (r.held = [] ∧ amount = left))
      ∧ r.reserve key need = r.hold key amount := by
  rcases reserve_cases r key need with ⟨grant, is, none_⟩ | ⟨left, a, free, positive, le, which, is⟩
  · rw [is] at granted
    exact absurd granted (none_ amount)
  · rw [is] at granted
    simp only [hold, RunGrant.granted.injEq, Option.some.injEq] at granted
    subst granted
    exact ⟨left, free, positive, le, which, is⟩

/-- A grant is at most the launch's need. -/
theorem granted_le_need (r : RunSpend) (key : Key) (need : Option Cost) (amount n : Cost)
    (granted : (r.reserve key need).2 = .granted (some amount)) (needs : need = some n) : amount ≤ n := by
  obtain ⟨left, free, positive, le, which, _⟩ := reserve_le_free r key need amount granted
  rcases which with same | ⟨_, all⟩
  · rw [needs] at same; cases same; exact Int.le_refl _
  · have shape : r.reserve key need = if n ≤ left then r.hold key n else r.rest key left := by
      have : ¬ left ≤ 0 := by cost_omega
      simp only [reserve, free, needs, this, ↓reduceIte]
    rw [shape] at granted
    split at granted
    · simp only [hold, RunGrant.granted.injEq, Option.some.injEq] at granted
      cost_omega
    · cost_omega

/-- With no cap, a reservation is granted with no amount and changes nothing. -/
theorem reserve_uncapped (r : RunSpend) (key : Key) (need : Option Cost) (uncapped : r.cap = none) :
    r.reserve key need = (r, .granted none) := by
  unfold reserve free
  rw [uncapped]
  rfl

/-- With no cap, the run never spent its cap. -/
theorem spentOut_uncapped (r : RunSpend) (uncapped : r.cap = none) : r.spentOut = false := by
  unfold spentOut free
  rw [uncapped]
  simp

/-- Nothing is granted once the run spent its cap: a reservation finds it spent out, and
changes nothing. -/
theorem reserve_spentOut (r : RunSpend) (key : Key) (need : Option Cost) (spent : r.spentOut = true) :
    r.reserve key need = (r, .spentOut) := by
  unfold spentOut at spent
  simp only [Bool.and_eq_true] at spent
  obtain ⟨empty, nothing⟩ := spent
  unfold reserve
  cases free : r.free with
  | none => rw [free] at nothing; cases nothing
  | some left =>
    rw [free] at nothing
    have : left ≤ 0 := by simpa using nothing
    simp [this, empty]

/-- The run spent its cap exactly when it has a cap, holds no reservation, and spent it. -/
theorem spentOut_iff (r : RunSpend) (cap : Cost) (capped : r.cap = some cap) :
    r.spentOut = true ↔ r.held = [] ∧ cap ≤ r.spent := by
  unfold spentOut free reserved
  rw [capped]
  constructor
  · intro spent
    simp only [Bool.and_eq_true, List.isEmpty_iff, Option.map_some, decide_eq_true_eq] at spent
    obtain ⟨empty, le⟩ := spent
    rw [empty] at le
    simp at le
    exact ⟨empty, by cost_omega⟩
  · rintro ⟨empty, le⟩
    simp only [empty, List.isEmpty_nil, List.map_nil, List.sum_nil, Option.map_some, Bool.true_and,
      decide_eq_true_eq]
    cost_omega

/-! ## Reservations and settles in any order -/

/-- The reservations and settles of the launches of a run, in any order, from `r` to `t`: a
reservation of a need not below 0 (`Spend.limit` of a task that may still spend), after which
at most `m` reservations are held; or a settle of the reservation `amount` that the round's key
holds, of a launch round that truly cost `truth`, at most the reservation and `δ`, and that
reported that cost or none (`reported`). -/
inductive Steps (δ : Cost) (m : Nat) : RunSpend → RunSpend → Prop where
  | done (r : RunSpend) : Steps δ m r r
  | reserve (r t : RunSpend) (key : Key) (need : Option Cost) (nonneg : ∀ n, need = some n → 0 ≤ n)
      (room : (r.reserve key need).1.held.length ≤ m) (rest : Steps δ m (r.reserve key need).1 t) :
      Steps δ m r t
  | settle (r t : RunSpend) (key : Key) (amount truth : Cost) (reported : Option Cost)
      (held : r.held.lookup key = some amount) (told : ∀ cost, reported = some cost → cost = truth)
      (within : truth ≤ amount + δ) (rest : Steps δ m (r.settle key reported) t) : Steps δ m r t

/-- Reservations and settles followed by one more reservation. -/
theorem Steps.reserve_last {δ : Cost} {m : Nat} {r t : RunSpend} (h : Steps δ m r t) (key : Key) (need : Option Cost)
    (nonneg : ∀ n, need = some n → 0 ≤ n) (room : (t.reserve key need).1.held.length ≤ m) :
    Steps δ m r (t.reserve key need).1 := by
  induction h with
  | done r => exact .reserve r _ key need nonneg room (.done _)
  | reserve r t k n nonneg' room' _ ih => exact .reserve r _ k n nonneg' room' (ih room)
  | settle r t k amount truth reported held told within _ ih =>
    exact .settle r _ k amount truth reported held told within (ih room)

/-- Reservations and settles followed by one more settle. -/
theorem Steps.settle_last {δ : Cost} {m : Nat} {r t : RunSpend} (h : Steps δ m r t) (key : Key) (amount truth : Cost)
    (reported : Option Cost) (held : t.held.lookup key = some amount) (told : ∀ cost, reported = some cost → cost = truth)
    (within : truth ≤ amount + δ) : Steps δ m r (t.settle key reported) := by
  induction h with
  | done r => exact .settle r _ key amount truth reported held told within (.done _)
  | reserve r t k n nonneg room _ ih => exact .reserve r _ k n nonneg room (ih held)
  | settle r t k a x c held' told' within' _ ih => exact .settle r _ k a x c held' told' within' (ih held)

/-- The settle of a launch round that started no process (`process.NotStarted`), which reports a
cost of 0: the run is charged nothing, and the round's reservation is no longer held. -/
theorem settle_unstarted (r : RunSpend) (key : Key) :
    (r.settle key (some 0)).spent = r.spent ∧ (r.settle key (some 0)).held = r.held.filter (·.1 != key) := by
  simp [settle, charge]

/-- Reservations and settles followed by the settle of a round that started no process: it truly
cost 0, what it reports, so it is a step of `Steps` for any reservation and overshoot not below 0. -/
theorem Steps.settle_unstarted {δ : Cost} {m : Nat} {r t : RunSpend} (h : Steps δ m r t) (key : Key) (amount : Cost)
    (held : t.held.lookup key = some amount) (nonneg : 0 ≤ amount) (overshoot : 0 ≤ δ) :
    Steps δ m r (t.settle key (some 0)) :=
  h.settle_last key amount 0 (some 0) held (fun _ told => (Option.some.inj told).symm) (by cost_omega)

/-- A reservation keeps every reservation not below 0, and raises what is committed to at most
the cap and `δ` for each reservation then held, or leaves it as it was. -/
theorem reserve_committed (r : RunSpend) (key : Key) (need : Option Cost) (cap δ : Cost)
    (capped : r.cap = some cap) (nonneg : r.Nonneg) (needs : ∀ n, need = some n → 0 ≤ n) :
    (r.reserve key need).1.Nonneg ∧
      ((r.reserve key need).1.committed δ = r.committed δ
        ∨ (r.reserve key need).1.committed δ ≤ cap + δ * (r.reserve key need).1.held.length) := by
  rcases reserve_cases r key need with ⟨grant, same, _⟩ | ⟨left, amount, free, positive, le, which, is⟩
  · rw [same]
    exact ⟨nonneg, Or.inl rfl⟩
  · rw [is]
    have amountNonneg : 0 ≤ amount := by
      rcases which with needIs | ⟨_, all⟩
      · exact needs amount needIs
      · cost_omega
    refine ⟨?_, Or.inr ?_⟩
    · intro held mem
      simp only [hold, List.mem_append, List.mem_singleton] at mem
      rcases mem with old | new
      · exact nonneg held old
      · rw [new]; exact amountNonneg
    · have leftIs : left = cap - r.spent - r.reserved := by
        rw [RunSpend.free, capped] at free
        simp only [Option.map_some, Option.some.injEq] at free
        cost_omega
      rw [committed_eq]
      simp only [hold, reserved, List.map_append, List.map_cons, List.map_nil, List.sum_append, List.sum_cons,
        List.sum_nil, List.length_append, List.length_cons, List.length_nil]
      unfold reserved at leftIs
      push_cast
      rw [Int.mul_add, Int.mul_one]
      cost_omega

/-- A settle of the reservation a key holds, of a launch round that truly cost at most the
reservation and `δ` and reported that cost or none, keeps every reservation not below 0 and does
not raise what is committed. -/
theorem settle_committed (r : RunSpend) (key : Key) (amount truth δ : Cost) (reported : Option Cost)
    (overshoot : 0 ≤ δ) (nonneg : r.Nonneg) (held : r.held.lookup key = some amount)
    (told : ∀ cost, reported = some cost → cost = truth) (within : truth ≤ amount + δ) :
    (r.settle key reported).Nonneg ∧ (r.settle key reported).committed δ ≤ r.committed δ := by
  refine ⟨fun h mem => nonneg h (List.mem_filter.mp mem).1, ?_⟩
  have charged := (truth_le_charge r key amount δ truth reported overshoot held told within).1
  unfold committed
  simp only [settle_spent, settle_held]
  have split := sum_map_filter r.held (·.1 != key) fun held => held.2 + δ
  have own : amount + δ ≤ ((r.held.filter fun h => !(h.1 != key)).map fun held => held.2 + δ).sum := by
    apply le_sum_of_mem
    · exact List.mem_map.mpr ⟨(key, amount), List.mem_filter.mpr ⟨mem_held_of_lookup _ _ _ held, by simp⟩, rfl⟩
    · intro y mem
      obtain ⟨h, inFilter, rfl⟩ := List.mem_map.mp mem
      have := nonneg h (List.mem_filter.mp inFilter).1
      cost_omega
  cost_omega

/-- What is committed never passes the larger of where it began and the cap and `δ` for each
of the `m` reservations that may be held at once. -/
theorem Steps.committed_le {δ : Cost} {m : Nat} {r t : RunSpend} (h : Steps δ m r t) (cap : Cost)
    (capped : r.cap = some cap) (overshoot : 0 ≤ δ) (nonneg : r.Nonneg) :
    t.committed δ ≤ max (r.committed δ) (cap + δ * m) ∧ t.Nonneg ∧ t.cap = some cap := by
  induction h with
  | done r => exact ⟨Int.le_max_left _ _, nonneg, capped⟩
  | reserve r t key need needs room rest ih =>
    obtain ⟨kept, raised⟩ := reserve_committed r key need cap δ capped nonneg needs
    obtain ⟨le, tNonneg, tCap⟩ := ih (by rw [reserve_cap]; exact capped) kept
    refine ⟨?_, tNonneg, tCap⟩
    have mono : δ * ((r.reserve key need).1.held.length : Int) ≤ δ * m :=
      Int.mul_le_mul_of_nonneg_left (by exact_mod_cast room) overshoot
    rcases raised with same | below
    · rw [same] at le; exact le
    · have := Int.le_max_left (r.committed δ) (cap + δ * m)
      have := Int.le_max_right (r.committed δ) (cap + δ * m)
      have := Int.le_max_left ((r.reserve key need).1.committed δ) (cap + δ * m)
      cost_omega
  | settle r t key amount truth reported held told within rest ih =>
    obtain ⟨kept, lower⟩ := settle_committed r key amount truth δ reported overshoot nonneg held told within
    obtain ⟨le, tNonneg, tCap⟩ := ih (by simpa using capped) kept
    refine ⟨?_, tNonneg, tCap⟩
    have := Int.le_max_left (r.committed δ) (cap + δ * m)
    have := Int.le_max_right (r.committed δ) (cap + δ * m)
    cost_omega

/-- The run spend cap holds, but for one overshoot of each launch that runs at once: from a run
that spent `spent` and held no reservation, reservations and settles in any order, each settled
round truly costing at most its reservation and `δ` and reporting that cost or none, and at most
`m` reservations held at once, leave the run having spent at most the larger of `spent` and the
cap with `m` overshoots. -/
theorem Steps.spent_le {δ : Cost} {m : Nat} {r t : RunSpend} (h : Steps δ m r t) (cap : Cost)
    (capped : r.cap = some cap) (overshoot : 0 ≤ δ) (empty : r.held = []) :
    t.spent ≤ max r.spent (cap + δ * m) := by
  have nonneg : r.Nonneg := by intro held mem; rw [empty] at mem; cases mem
  obtain ⟨le, tNonneg, _⟩ := h.committed_le cap capped overshoot nonneg
  have start : r.committed δ = r.spent := by simp [committed, empty]
  rw [start] at le
  exact Int.le_trans (spent_le_committed t δ overshoot tNonneg) le

/-- Nothing launches once the run spent its cap: every reservation finds it spent out, and no
reservation is held to settle. -/
theorem Steps.none_after {δ : Cost} {m : Nat} {r t : RunSpend} (h : Steps δ m r t) (spent : r.spentOut = true) :
    t = r := by
  induction h with
  | done => rfl
  | reserve r t key need _ _ _ ih =>
    rw [reserve_spentOut r key need spent] at ih
    exact ih spent
  | settle r t key amount truth reported held _ _ _ =>
    unfold spentOut at spent
    simp only [Bool.and_eq_true, List.isEmpty_iff] at spent
    rw [spent.1] at held
    simp [List.lookup] at held

/-- A run with no reservation that spent nothing spends at most its cap and `δ` for each of the
`m` launches that may run at once; when each coding agent stops at the cost cap it is given (`δ`
is 0), at most its cap. -/
theorem spent_le_cap (δ cap : Cost) (m : Nat) (t : RunSpend) (overshoot : 0 ≤ δ) (positive : 0 ≤ cap)
    (h : Steps δ m { cap := some cap } t) : t.spent ≤ cap + δ * m := by
  have := h.spent_le cap rfl overshoot rfl
  have : 0 ≤ δ * (m : Int) := Int.mul_nonneg overshoot (Int.natCast_nonneg m)
  simp only at *
  cost_omega

/-- info: 'Contraagent.RunSpend.spent_le_cap' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms spent_le_cap

end RunSpend

end Contraagent
