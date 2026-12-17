import Contraagent.Backends.Launch.Grant

/-!
# The money a round is charged, on a flat-rate login and on a metered credential

Of the descriptions of `isMetered`, `charged`, `Spend.reserve`, `Spend.costCap` and the settles.
Whether a credential is metered is what its table declares, whatever its backend says
(`isMetered_declared`, `isMetered_metered`, `isMetered_flatRate`), and what its backend says when
the table declares nothing (`isMetered_undeclared`). A round on a flat-rate login reports a cost of 0, whatever its coding agent reported (`charged_flatRate`), so
its settle charges the run nothing (`RunSpend.settle_flatRate`) and its task nothing
(`Spend.settle_flatRate`). It reserves 0 of the run spend cap: what the run holds in reservations
stays as it was, an amount it is granted is 0, and it is granted exactly while the run has
something free, as any round with a need that fits (`Spend.reserve_flatRate`); and it runs under
no cost cap (`Spend.costCap_flatRate`). A round on a metered credential reports what its coding
agent reported (`charged_metered`), so its cost is not known exactly when the agent reported none
on a metered credential (`charged_eq_none_iff`), and it reserves and runs under the cost cap of
its own and its task's spend cap (`Spend.reserve_metered`, `Spend.costCap_metered`), as
`Backends/Launch/RunSpend.lean` and `Backends/Launch/Grant.lean` describe.
-/

namespace Contraagent

/-- What a credential's table declares of its billing wins: whatever its backend says, a credential
is metered or not the same. -/
theorem isMetered_declared (billing : Billing) (judged judged' : Bool) :
    isMetered (some billing) judged = isMetered (some billing) judged' := by
  cases billing <;> rfl

/-- A credential its table declares metered is metered, whatever its backend says. -/
@[simp] theorem isMetered_metered (judged : Bool) : isMetered (some .metered) judged = true := rfl

/-- A credential its table declares flat-rate is a flat-rate login, whatever its backend says. -/
@[simp] theorem isMetered_flatRate (judged : Bool) : isMetered (some .flatRate) judged = false := rfl

/-- A credential whose table declares no billing is metered exactly when its backend says so. -/
@[simp] theorem isMetered_undeclared (judged : Bool) : isMetered none judged = judged := rfl

/-- A round on a flat-rate login reports a cost of 0, whatever its coding agent reported. -/
@[simp] theorem charged_flatRate (agent : Option Cost) : charged false agent = some 0 := rfl

/-- A round on a metered credential reports what its coding agent reported: a cost, or none when
it is not known. -/
@[simp] theorem charged_metered (agent : Option Cost) : charged true agent = agent := rfl

/-- A round's cost is not known exactly when its credential is metered and its coding agent
reported no cost. -/
theorem charged_eq_none_iff (metered : Bool) (agent : Option Cost) :
    charged metered agent = none ↔ metered = true ∧ agent = none := by
  cases metered <;> simp

namespace RunSpend

/-- The settle of a round on a flat-rate login charges the run nothing and gives its reservation
back. -/
theorem settle_flatRate (r : RunSpend) (key : Key) (agent : Option Cost) :
    r.settle key (charged false agent) = { r with held := r.held.filter (·.1 != key) } := by
  simp only [settle, charged_flatRate, charge_known]
  congr 1
  unfold Cost
  omega

end RunSpend

namespace Spend

/-- The settle of a round on a flat-rate login charges its task nothing, whatever cost cap it ran
under. -/
theorem settle_flatRate (s : Spend) (agent : Option Cost) (cap : Option Cost) :
    s.settle (charged false agent) cap = s := by
  cases s
  simp [settle, charge]

/-- A round on a metered credential reserves the cost cap of its own and its task's spend cap. -/
theorem reserve_metered (s : Spend) (r : RunSpend) (key : Key) (own : Option Cost) :
    s.reserve r key own true = r.reserve key (s.limit own) := rfl

/-- A round on a flat-rate login reserves 0. What the run holds in reservations stays as it was,
an amount the round is granted is 0, and it is granted that exactly while the run has something
free, as a round whose need fits is (`RunSpend.reserve_fits`); with no run spend cap it is granted
with no amount. -/
theorem reserve_flatRate (s : Spend) (r : RunSpend) (key : Key) (own : Option Cost) :
    (s.reserve r key own false).1.reserved = r.reserved
      ∧ (∀ amount, (s.reserve r key own false).2 = .granted (some amount) → amount = 0)
      ∧ ((s.reserve r key own false).2 = .granted (some 0) ↔ ∃ left, r.free = some left ∧ 0 < left) := by
  have shape : s.reserve r key own false = r.reserve key (some 0) := rfl
  rw [shape]
  cases free : r.free with
  | none =>
    have is : r.reserve key (some 0) = (r, .granted none) := by simp [RunSpend.reserve, free]
    rw [is]
    refine ⟨rfl, ?_, ?_⟩
    · intro amount no
      simp at no
    · simp
  | some left =>
    by_cases spent : left ≤ 0
    · have is : r.reserve key (some 0) = (r, if r.held.isEmpty then .spentOut else .waits) := by
        simp [RunSpend.reserve, free, spent]
      rw [is]
      refine ⟨rfl, ?_, ?_⟩
      · intro amount no
        dsimp only at no
        split at no <;> cases no
      · constructor
        · intro no
          dsimp only at no
          split at no <;> cases no
        · rintro ⟨l, same, positive⟩
          cases same
          exact absurd spent (by unfold Cost at *; omega)
    · have fits : (0 : Cost) ≤ left := by unfold Cost at *; omega
      have is : r.reserve key (some 0) = r.hold key 0 := RunSpend.reserve_fits r key 0 left free
        (by unfold Cost at *; omega) fits
      rw [is]
      refine ⟨?_, ?_, ?_⟩
      · simp [RunSpend.hold, RunSpend.reserved]
      · intro amount granted
        simp only [RunSpend.hold, RunGrant.granted.injEq, Option.some.injEq] at granted
        exact granted.symm
      · exact ⟨fun _ => ⟨left, rfl, by unfold Cost at *; omega⟩, fun _ => rfl⟩

/-- A round on a metered credential runs under the smallest of its own cost cap, what its task may
still spend and its grant. -/
theorem costCap_metered (s : Spend) (own grant : Option Cost) : s.costCap own grant true = s.limitUnder own grant :=
  rfl

/-- A round on a flat-rate login runs under no cost cap. -/
theorem costCap_flatRate (s : Spend) (own grant : Option Cost) : s.costCap own grant false = none := rfl

end Spend

/-- info: 'Contraagent.Spend.reserve_flatRate' depends on axioms: [propext, Quot.sound] -/
#guard_msgs in
#print axioms Spend.reserve_flatRate

end Contraagent
