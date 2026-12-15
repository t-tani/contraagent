import Contraagent.Backends.Launch.RunSpend

/-!
# What a reservation under the run spend cap answers

Of the description of `RunSpend.reserve` (`RunSpend.try_reserve`), each answer as the
documentation gives it (`contraagent docs routing`, Budgets). A need fits when what is free is
above 0 and the need is at most what is free. A need that fits is reserved (`reserve_fits`). A
need that does not fit, a need of `none` among them, waits while another round holds a
reservation (`reserve_waits`), and while none does, the round reserves all that is free
(`reserve_all`), or, with nothing free, finds the run spent out. A round waits exactly then
(`reserve_waits_iff`), so a round that waits goes on once every other round is settled
(`reserve_unheld`); and a reservation finds the run spent out exactly when the run spent its cap
(`reserve_spentOut_iff`).

A round whose reservation of the cost cap `Spend.limit` gives is granted runs under a cost cap
equal to its grant (`Spend.limitUnder_reserve`): its whole need when that fits, and else all that
was free. A round with no cost cap (`max_spend_usd` and `max_budget_usd` unset) is granted only
while no other round holds a reservation, and then holds all that is free, so every other round
waits until it is settled: the launches of a kind with neither would run one at a time
(`reserve_none_alone`).
-/

namespace Contraagent

/-- `omega` over costs, which are integers. -/
local macro "grant_omega" : tactic => `(tactic| first | (unfold Cost at *; omega) | omega)

namespace RunSpend

/-- A need that fits in what is free, which is above 0, is reserved: the round holds its whole
need. -/
theorem reserve_fits (r : RunSpend) (key : Key) (n left : Cost) (free : r.free = some left) (positive : 0 < left)
    (fits : n ≤ left) : r.reserve key (some n) = r.hold key n := by
  have open_ : ¬ left ≤ 0 := by grant_omega
  simp only [reserve, free, open_, fits, ↓reduceIte]

/-- A need that does not fit in what is free waits while another round holds a reservation, and
changes nothing: a need of `none`, or one above what is free, or any need when nothing is free. -/
theorem reserve_waits (r : RunSpend) (key : Key) (need : Option Cost) (left : Cost) (free : r.free = some left)
    (held : r.held ≠ []) (fits : ¬ (0 < left ∧ ∃ n, need = some n ∧ n ≤ left)) : r.reserve key need = (r, .waits) := by
  have busy : r.held.isEmpty = false := by
    cases e : r.held with
    | nil => exact absurd e held
    | cons _ _ => rfl
  by_cases nothing : left ≤ 0
  · simp only [reserve, free, nothing, ↓reduceIte, busy, Bool.false_eq_true]
  · have positive : 0 < left := by grant_omega
    cases need with
    | none => simp only [reserve, free, nothing, ↓reduceIte, rest, busy, Bool.false_eq_true]
    | some n =>
      have over : ¬ n ≤ left := fun le => fits ⟨positive, n, rfl, le⟩
      simp only [reserve, free, nothing, over, ↓reduceIte, rest, busy, Bool.false_eq_true]

/-- A need that does not fit in what is free, which is above 0, reserves all that is free while no
other round holds a reservation. -/
theorem reserve_all (r : RunSpend) (key : Key) (need : Option Cost) (left : Cost) (free : r.free = some left)
    (positive : 0 < left) (unheld : r.held = []) (fits : ¬ ∃ n, need = some n ∧ n ≤ left) :
    r.reserve key need = r.hold key left := by
  have open_ : ¬ left ≤ 0 := by grant_omega
  have alone : r.held.isEmpty = true := by rw [unheld]; rfl
  cases need with
  | none => simp only [reserve, free, open_, ↓reduceIte, rest, alone]
  | some n =>
    have over : ¬ n ≤ left := fun le => fits ⟨n, rfl, le⟩
    simp only [reserve, free, open_, over, ↓reduceIte, rest, alone]

/-- A round waits exactly when another round holds a reservation, the run has a cap, and the
round's need does not fit in what is free. -/
theorem reserve_waits_iff (r : RunSpend) (key : Key) (need : Option Cost) :
    (r.reserve key need).2 = .waits ↔
      r.held ≠ [] ∧ ∃ left, r.free = some left ∧ ¬ (0 < left ∧ ∃ n, need = some n ∧ n ≤ left) := by
  constructor
  · intro waits
    cases free : r.free with
    | none => simp [reserve, free] at waits
    | some left =>
      by_cases nothing : left ≤ 0
      · have busy : r.held ≠ [] := by
          intro empty
          simp [reserve, free, nothing, empty] at waits
        exact ⟨busy, left, rfl, fun ⟨positive, _⟩ => by grant_omega⟩
      · cases need with
        | none =>
          have busy : r.held ≠ [] := by
            intro empty
            simp [reserve, free, nothing, rest, empty, hold] at waits
          exact ⟨busy, left, rfl, fun ⟨_, n, is, _⟩ => by cases is⟩
        | some n =>
          by_cases fits : n ≤ left
          · simp [reserve, free, nothing, fits, hold] at waits
          · have busy : r.held ≠ [] := by
              intro empty
              simp [reserve, free, nothing, fits, rest, empty, hold] at waits
            exact ⟨busy, left, rfl, fun ⟨_, m, is, le⟩ => by cases is; exact fits le⟩
  · rintro ⟨busy, left, free, fits⟩
    rw [reserve_waits r key need left free busy fits]

/-- A round waits only while another round holds a reservation: once every other round is
settled, its reservation is granted or finds the run spent out. -/
theorem reserve_unheld (r : RunSpend) (key : Key) (need : Option Cost) (unheld : r.held = []) :
    (r.reserve key need).2 ≠ .waits := fun waits =>
  ((reserve_waits_iff r key need).mp waits).1 unheld

/-- A reservation finds the run spent out exactly when the run spent its cap: it has a cap,
nothing is free, and no round holds a reservation that could be settled. -/
theorem reserve_spentOut_iff (r : RunSpend) (key : Key) (need : Option Cost) :
    (r.reserve key need).2 = .spentOut ↔ r.spentOut = true := by
  constructor
  · intro found
    cases free : r.free with
    | none => simp [reserve, free] at found
    | some left =>
      by_cases nothing : left ≤ 0
      · have empty : r.held.isEmpty = true := by
          cases e : r.held.isEmpty with
          | true => rfl
          | false => simp [reserve, free, nothing, e] at found
        simp only [spentOut, empty, free, nothing, decide_true, Bool.and_self]
      · cases need with
        | none =>
          simp only [reserve, free, nothing, ↓reduceIte, rest] at found
          split at found <;> simp [hold] at found
        | some n =>
          simp only [reserve, free, nothing, ↓reduceIte, rest] at found
          split at found
          · simp [hold] at found
          · split at found <;> simp [hold] at found
  · intro spent
    rw [reserve_spentOut r key need spent]

/-- A round with no cost cap is granted only while no other round holds a reservation, and then
holds all that is free; every round asks in vain until it is settled, for nothing is free and a
reservation is held: the launches of a kind with neither `max_spend_usd` nor `max_budget_usd`
run one at a time. -/
theorem reserve_none_alone (r : RunSpend) (key : Key) (amount : Cost)
    (granted : (r.reserve key none).2 = .granted (some amount)) :
    r.held = [] ∧ r.free = some amount
      ∧ ∀ other need, (r.reserve key none).1.reserve other need = ((r.reserve key none).1, .waits) := by
  obtain ⟨left, free, positive, _, which, is⟩ := reserve_le_free r key none amount granted
  rcases which with no | ⟨unheld, all⟩
  · cases no
  · subst all
    refine ⟨unheld, free, fun other need => ?_⟩
    rw [is]
    have capped : ∃ c, r.cap = some c ∧ amount = c - r.spent - r.reserved := by
      unfold RunSpend.free at free
      cases cap : r.cap with
      | none => rw [cap] at free; cases free
      | some c =>
        rw [cap] at free
        simp only [Option.map_some, Option.some.injEq] at free
        exact ⟨c, rfl, free.symm⟩
    obtain ⟨c, cap, left⟩ := capped
    have reserved : r.reserved = 0 := by simp [RunSpend.reserved, unheld]
    rw [reserved] at left
    have nothing : (r.hold key amount).1.free = some 0 := by
      simp only [hold, RunSpend.free, RunSpend.reserved, cap, unheld, Option.map_some, List.nil_append,
        List.map_cons, List.map_nil, List.sum_cons, List.sum_nil, Option.some.injEq]
      grant_omega
    exact reserve_waits _ other need 0 nothing (by simp [hold]) fun ⟨positive, _⟩ => by grant_omega

end RunSpend

namespace Spend

/-- A round that reserves the cost cap the task's spend cap gives its launch (`limit`), and is
granted, runs under a cost cap equal to its grant: its whole need when that fit in what was free,
and else all that was free. -/
theorem limitUnder_reserve (s : Spend) (own : Option Cost) (r : RunSpend) (key : Key) (amount : Cost)
    (granted : (r.reserve key (s.limit own)).2 = .granted (some amount)) :
    s.limitUnder own (some amount) = some amount := by
  unfold limitUnder
  cases need : s.limit own with
  | none => rfl
  | some n =>
    have := RunSpend.granted_le_need r key (s.limit own) amount n granted need
    simp only [Option.some.injEq]
    grant_omega

end Spend

/-- info: 'Contraagent.RunSpend.reserve_waits_iff' depends on axioms: [propext, Quot.sound] -/
#guard_msgs in
#print axioms RunSpend.reserve_waits_iff

/-- info: 'Contraagent.RunSpend.reserve_none_alone' depends on axioms: [propext, Quot.sound] -/
#guard_msgs in
#print axioms RunSpend.reserve_none_alone

end Contraagent
