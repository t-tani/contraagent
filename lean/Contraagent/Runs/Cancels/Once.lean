import Contraagent.Runs.Cancels

/-!
# A cancel is recorded once, and stays

What `Runs/Cancels.lean` keeps: the cancels log holds one row of a key at most (`add_once`); the row
of a cancel gives its reason (`reasonOf_add_self`); a row of another key leaves the reason of a key as
it was (`reasonOf_add_other`); and a reason recorded stays, whatever rows come after it
(`reasonOf_add_some`), so a second cancel of a key adds nothing (`add_cancelled`).
-/

namespace Contraagent

namespace Cancels

theorem reasonOf_none_iff {rows : List CancelRow} {key : String} :
    reasonOf rows key = none ↔ ∀ row ∈ rows, row.key ≠ key := by
  unfold reasonOf
  simp

theorem reasonOf_append_none {rows : List CancelRow} {key : String} (none_ : reasonOf rows key = none)
    (more : List CancelRow) : reasonOf (rows ++ more) key = reasonOf more key := by
  unfold reasonOf at none_ ⊢
  rw [List.find?_append]
  simp only [Option.map_eq_none_iff] at none_
  rw [none_]
  rfl

theorem reasonOf_append_some {rows : List CancelRow} {key reason : String} (some_ : reasonOf rows key = some reason)
    (more : List CancelRow) : reasonOf (rows ++ more) key = some reason := by
  unfold reasonOf at some_ ⊢
  rw [List.find?_append]
  cases found : rows.find? (·.key == key) with
  | none => rw [found] at some_; cases some_
  | some row => rw [found] at some_; exact some_

/-- A second cancel of a key adds nothing. -/
theorem add_cancelled {rows : List CancelRow} {key reason : String} (cancelled : (reasonOf rows key).isSome = true) :
    add key reason rows = rows := by
  unfold add
  simp [cancelled]

/-- The row of a cancel gives its reason. -/
theorem reasonOf_add_self (rows : List CancelRow) (key reason : String) (none_ : reasonOf rows key = none) :
    reasonOf (add key reason rows) key = some reason := by
  unfold add
  rw [none_]
  simp only [Option.isSome_none, Bool.false_eq_true, ↓reduceIte]
  rw [reasonOf_append_none none_]
  simp [reasonOf]

/-- A row of another key leaves the reason of a key as it was. -/
theorem reasonOf_add_other (rows : List CancelRow) (key reason other : String) (differ : other ≠ key) :
    reasonOf (add key reason rows) other = reasonOf rows other := by
  unfold add
  split
  · rfl
  · cases recorded : reasonOf rows other with
    | none =>
      rw [reasonOf_append_none recorded]
      unfold reasonOf
      simp only [List.find?_cons, List.find?_nil]
      have : (key == other) = false := by simpa using fun same => differ same.symm
      rw [this]
      rfl
    | some r => exact reasonOf_append_some recorded _

/-- A reason recorded stays. -/
theorem reasonOf_add_some {rows : List CancelRow} {other r : String} (some_ : reasonOf rows other = some r)
    (key reason : String) : reasonOf (add key reason rows) other = some r := by
  unfold add
  split
  · exact some_
  · exact reasonOf_append_some some_ _

/-- The log holds one row of a key at most. -/
theorem add_once {rows : List CancelRow} (once : (rows.map (·.key)).Nodup) (key reason : String) :
    ((add key reason rows).map (·.key)).Nodup := by
  unfold add
  split
  · exact once
  · rename_i fresh
    have none_ : reasonOf rows key = none := by simpa using fresh
    rw [List.map_append, List.nodup_append]
    refine ⟨once, List.nodup_cons.mpr ⟨List.not_mem_nil, List.nodup_nil⟩, ?_⟩
    intro a mem b memB
    simp only [List.map_cons, List.map_nil, List.mem_singleton] at memB
    obtain ⟨row, inRows, rfl⟩ := List.mem_map.mp mem
    rw [memB]
    exact reasonOf_none_iff.mp none_ row inRows

end Cancels

/-- info: 'Contraagent.Cancels.add_once' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Cancels.add_once

end Contraagent
