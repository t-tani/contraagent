import Contraagent.Runs.Cancels

/-!
# A cancel is recorded once, and what the next invocation reads of it

What `Runs/Cancels.lean` keeps. In an invocation, the rows in force hold one row of a key at most
(`add_once`); the row of a cancel gives its reason (`reasonOf_add_self`); a row of another key leaves
the reason of a key as it was (`reasonOf_add_other`); and a reason in force stays, whatever rows the
invocation appends after it (`reasonOf_add_some`), so a second cancel of a key adds nothing
(`add_cancelled`).

As the next invocation begins, the rows in force are those of cause `flow` (`inForce_length`): a
cancel of cause `flow` in force stays in force with its reason (`reasonOf_kept_flow`), and a cancel of
cause `redone` in force is in force no more (`reasonOf_kept_redone`).
-/

namespace Contraagent

namespace Cancels

/-- The cause the rows give of the cancel of `key`: that of the first row of the key; `none` when no
row has the key. -/
def causeOf (rows : List CancelRow) (key : String) : Option CancelCause :=
  (rows.find? (·.key == key)).map (·.cause)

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

theorem inForce_append {began : Nat} {rows : List CancelRow} (within : began ≤ rows.length) (more : List CancelRow) :
    inForce began (rows ++ more) = inForce began rows ++ more := by
  unfold inForce
  rw [List.take_append_of_le_length within, List.drop_append_of_le_length within, List.append_assoc]

/-- As an invocation begins, after one whose log holds `rows`, the rows in force are flow code's. -/
theorem inForce_length (rows : List CancelRow) : inForce rows.length rows = kept rows := by
  simp [inForce]

theorem kept_append (rows more : List CancelRow) : kept (rows ++ more) = kept rows ++ kept more := by
  simp [kept]

/-- Flow code's rows of a log are among the rows in force in any invocation: so the rows in force as
the next invocation begins hold one row of a key at most when those of this one do. -/
theorem kept_sublist_inForce (began : Nat) (rows : List CancelRow) : (kept rows).Sublist (inForce began rows) := by
  have whole : kept rows = kept (rows.take began) ++ kept (rows.drop began) := by
    rw [← kept_append, List.take_append_drop]
  rw [whole]
  exact (List.Sublist.refl _).append List.filter_sublist

/-- The log only grows: a cancel appends a row or nothing. -/
theorem add_grows (began : Nat) (key reason : String) (cause : CancelCause) (rows : List CancelRow) :
    rows <+: add began key reason cause rows := by
  unfold add
  split
  · exact List.prefix_refl rows
  · exact List.prefix_append rows _

/-- A second cancel of a key in force adds nothing. -/
theorem add_cancelled {began : Nat} {rows : List CancelRow} {key reason : String} {cause : CancelCause}
    (cancelled : (reasonOf (inForce began rows) key).isSome = true) : add began key reason cause rows = rows := by
  unfold add
  simp [cancelled]

theorem inForce_add {began : Nat} {rows : List CancelRow} (within : began ≤ rows.length) (key reason : String)
    (cause : CancelCause) (none_ : reasonOf (inForce began rows) key = none) :
    inForce began (add began key reason cause rows)
      = inForce began rows ++ [{ key := key, reason := reason, cause := cause }] := by
  unfold add
  rw [none_]
  simp only [Option.isSome_none, Bool.false_eq_true, ↓reduceIte]
  exact inForce_append within _

/-- The row of a cancel gives its reason. -/
theorem reasonOf_add_self {began : Nat} {rows : List CancelRow} (within : began ≤ rows.length) (key reason : String)
    (cause : CancelCause) (none_ : reasonOf (inForce began rows) key = none) :
    reasonOf (inForce began (add began key reason cause rows)) key = some reason := by
  rw [inForce_add within key reason cause none_, reasonOf_append_none none_]
  simp [reasonOf]

/-- A row of another key leaves the reason of a key as it was. -/
theorem reasonOf_add_other {began : Nat} {rows : List CancelRow} (within : began ≤ rows.length) (key reason : String)
    (cause : CancelCause) (other : String) (differ : other ≠ key) :
    reasonOf (inForce began (add began key reason cause rows)) other = reasonOf (inForce began rows) other := by
  by_cases recorded : (reasonOf (inForce began rows) key).isSome = true
  · rw [add_cancelled recorded]
  · have none_ : reasonOf (inForce began rows) key = none := by simpa using recorded
    rw [inForce_add within key reason cause none_]
    cases found : reasonOf (inForce began rows) other with
    | none =>
      rw [reasonOf_append_none found]
      unfold reasonOf
      simp only [List.find?_cons, List.find?_nil]
      have : (key == other) = false := by simpa using fun same => differ same.symm
      rw [this]
      rfl
    | some r => exact reasonOf_append_some found _

/-- A reason in force stays. -/
theorem reasonOf_add_some {began : Nat} {rows : List CancelRow} (within : began ≤ rows.length) {other r : String}
    (some_ : reasonOf (inForce began rows) other = some r) (key reason : String) (cause : CancelCause) :
    reasonOf (inForce began (add began key reason cause rows)) other = some r := by
  by_cases recorded : (reasonOf (inForce began rows) key).isSome = true
  · rw [add_cancelled recorded]
    exact some_
  · have none_ : reasonOf (inForce began rows) key = none := by simpa using recorded
    rw [inForce_add within key reason cause none_]
    exact reasonOf_append_some some_ _

/-- The rows in force hold one row of a key at most. -/
theorem add_once {began : Nat} {rows : List CancelRow} (within : began ≤ rows.length)
    (once : ((inForce began rows).map (·.key)).Nodup) (key reason : String) (cause : CancelCause) :
    ((inForce began (add began key reason cause rows)).map (·.key)).Nodup := by
  by_cases recorded : (reasonOf (inForce began rows) key).isSome = true
  · rw [add_cancelled recorded]
    exact once
  · have none_ : reasonOf (inForce began rows) key = none := by simpa using recorded
    rw [inForce_add within key reason cause none_, List.map_append, List.nodup_append]
    refine ⟨once, List.nodup_cons.mpr ⟨List.not_mem_nil, List.nodup_nil⟩, ?_⟩
    intro a mem b memB
    simp only [List.map_cons, List.map_nil, List.mem_singleton] at memB
    obtain ⟨row, inRows, rfl⟩ := List.mem_map.mp mem
    rw [memB]
    exact reasonOf_none_iff.mp none_ row inRows

/-- A cancel appends at most one row, so the rows the invocation began with stay its first ones. -/
theorem add_length {began : Nat} {rows : List CancelRow} (within : began ≤ rows.length) (key reason : String)
    (cause : CancelCause) : began ≤ (add began key reason cause rows).length :=
  Nat.le_trans within (add_grows began key reason cause rows).length_le

/-! ## What the next invocation reads -/

theorem reasonOf_cons_other {row : CancelRow} {rest : List CancelRow} {key : String} (differ : (row.key == key) = false) :
    reasonOf (row :: rest) key = reasonOf rest key := by
  unfold reasonOf
  simp only [List.find?_cons, differ]

theorem reasonOf_kept_cons_other {row : CancelRow} {rest : List CancelRow} {key : String} (differ : (row.key == key) = false) :
    reasonOf (kept (row :: rest)) key = reasonOf (kept rest) key := by
  unfold kept
  rw [List.filter_cons]
  split
  · exact reasonOf_cons_other differ
  · rfl

theorem causeOf_cons_other {row : CancelRow} {rest : List CancelRow} {key : String} (differ : (row.key == key) = false) :
    causeOf (row :: rest) key = causeOf rest key := by
  unfold causeOf
  simp only [List.find?_cons, differ]

theorem reasonOf_kept_of_flow (rows : List CancelRow) (key : String) (flow : causeOf rows key = some .flow) :
    reasonOf (kept rows) key = reasonOf rows key := by
  induction rows with
  | nil => cases flow
  | cons row rest ih =>
    by_cases same : (row.key == key) = true
    · unfold causeOf at flow
      simp only [List.find?_cons, same, Option.map_some, Option.some.injEq] at flow
      simp [kept, reasonOf, flow, same]
    · have differ : (row.key == key) = false := by simpa using same
      rw [causeOf_cons_other differ] at flow
      rw [reasonOf_kept_cons_other differ, reasonOf_cons_other differ]
      exact ih flow

theorem reasonOf_kept_none (rows : List CancelRow) (key : String) (none_ : ∀ row ∈ rows, row.key ≠ key) :
    reasonOf (kept rows) key = none :=
  reasonOf_none_iff.mpr fun row mem => none_ row (List.mem_filter.mp mem).1

theorem reasonOf_kept_of_redone (rows : List CancelRow) (key : String) (once : (rows.map (·.key)).Nodup)
    (redone : causeOf rows key = some .redone) : reasonOf (kept rows) key = none := by
  induction rows with
  | nil => cases redone
  | cons row rest ih =>
    have ⟨notIn, restOnce⟩ : row.key ∉ rest.map (·.key) ∧ (rest.map (·.key)).Nodup :=
      List.nodup_cons.mp (by simpa only [List.map_cons] using once)
    by_cases same : (row.key == key) = true
    · unfold causeOf at redone
      simp only [List.find?_cons, same, Option.map_some, Option.some.injEq] at redone
      have key_eq : row.key = key := by simpa using same
      have none_ : ∀ r ∈ rest, r.key ≠ key := fun r mem eq => notIn (by rw [key_eq, ← eq]; exact List.mem_map_of_mem mem)
      have dropped : kept (row :: rest) = kept rest := by
        unfold kept
        rw [List.filter_cons]
        simp [redone]
      rw [dropped]
      exact reasonOf_kept_none rest key none_
    · have differ : (row.key == key) = false := by simpa using same
      rw [causeOf_cons_other differ] at redone
      rw [reasonOf_kept_cons_other differ]
      exact ih restOnce redone

theorem causeOf_kept (rows : List CancelRow) (key : String) :
    causeOf (kept rows) key = none ∨ causeOf (kept rows) key = some .flow := by
  unfold causeOf
  cases found : (kept rows).find? (·.key == key) with
  | none => exact .inl rfl
  | some row =>
    right
    have := (List.mem_filter.mp (List.mem_of_find?_eq_some found)).2
    simpa using this

/-- A cancel of flow code's in force stays in force with its reason as the next invocation begins,
whatever rows came before or after it. -/
theorem reasonOf_kept_flow {began : Nat} {rows : List CancelRow} {key : String}
    (flow : causeOf (inForce began rows) key = some .flow) :
    reasonOf (kept rows) key = reasonOf (inForce began rows) key := by
  have whole : kept rows = kept (rows.take began) ++ kept (rows.drop began) := by
    rw [← kept_append, List.take_append_drop]
  rw [whole]
  unfold inForce at flow ⊢
  cases found : reasonOf (kept (rows.take began)) key with
  | some r => rw [reasonOf_append_some found, reasonOf_append_some found]
  | none =>
    rw [reasonOf_append_none found, reasonOf_append_none found]
    have rest : causeOf (rows.drop began) key = some .flow := by
      unfold causeOf at flow ⊢
      unfold reasonOf at found
      rw [List.find?_append] at flow
      simp only [Option.map_eq_none_iff] at found
      rw [found] at flow
      simpa using flow
    exact reasonOf_kept_of_flow _ key rest

/-- A cancel of flow code's in force stays of cause `flow` as the next invocation begins. -/
theorem causeOf_kept_flow {began : Nat} {rows : List CancelRow} {key : String}
    (flow : causeOf (inForce began rows) key = some .flow) : causeOf (kept rows) key = some .flow := by
  rcases causeOf_kept rows key with none_ | kept_
  · have same := reasonOf_kept_flow flow
    unfold causeOf at none_ flow
    unfold reasonOf at same
    simp only [Option.map_eq_none_iff] at none_
    rw [none_] at same
    cases found : (inForce began rows).find? (·.key == key) with
    | none => rw [found] at flow; cases flow
    | some row => rw [found] at same; cases same
  · exact kept_

/-- A cancel that a result a resume redoes led to is in force no more as the next invocation begins:
when the first row in force of the key is of cause `redone`, and the rows in force hold one row of a
key at most. -/
theorem reasonOf_kept_redone {began : Nat} {rows : List CancelRow} {key : String}
    (once : ((inForce began rows).map (·.key)).Nodup) (redone : causeOf (inForce began rows) key = some .redone) :
    reasonOf (kept rows) key = none := by
  have whole : kept rows = kept (rows.take began) ++ kept (rows.drop began) := by
    rw [← kept_append, List.take_append_drop]
  unfold inForce at once redone
  have first : causeOf (kept (rows.take began)) key = none := by
    rcases causeOf_kept (rows.take began) key with none_ | flow
    · exact none_
    · unfold causeOf at flow redone
      rw [List.find?_append] at redone
      cases found : (kept (rows.take began)).find? (·.key == key) with
      | none => rw [found] at flow; cases flow
      | some row => rw [found] at flow redone; simp at flow redone; rw [flow] at redone; cases redone
  have firstNone : reasonOf (kept (rows.take began)) key = none := by
    unfold causeOf at first
    unfold reasonOf
    simpa using first
  have rest : causeOf (rows.drop began) key = some .redone := by
    unfold causeOf at first redone ⊢
    rw [List.find?_append] at redone
    simp only [Option.map_eq_none_iff] at first
    rw [first] at redone
    simpa using redone
  rw [whole, reasonOf_append_none firstNone]
  rw [List.map_append, List.nodup_append] at once
  exact reasonOf_kept_of_redone _ key once.2.1 rest

end Cancels

/-- info: 'Contraagent.Cancels.add_once' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Cancels.add_once

/-- info: 'Contraagent.Cancels.reasonOf_kept_redone' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Cancels.reasonOf_kept_redone

end Contraagent
