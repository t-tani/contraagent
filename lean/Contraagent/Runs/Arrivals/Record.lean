import Contraagent.Runs.Arrivals

/-!
# What a reader reads of the arrivals log

A reader reads the record of one `Arrivals` from the rows of the log in order
(`recordOf`). Rows of other `Arrivals` change nothing (`recordAfter_none`), the record after more
rows is the record after the first ones, read on (`recordOf_append`), and a row of the `Arrivals`
whose place is the length of the record so far appends its item (`recordAfter_snoc`): an
`Arrivals` that writes a row for each item it gives, at the item's place, leaves the record of
what it gave after the items of the record it followed. A row whose place is past the record's end
changes nothing (`recordAfter_past`), so once the record ends at a place, for the row there is
missing or is a line that is no row, every later row of the `Arrivals` is skipped
(`recordAfter_skips`). A reader reads the record of an `Arrivals` from its own rows alone
(`recordAfter_filter`, `recordAfter_own`).
-/

namespace Contraagent

/-- A reader that reads no row of an `Arrivals` reads the record it began from. -/
theorem recordAfter_none (record : List ArrivalItem) (rows : List ArrivalRow) (call : String) (arrivals : Nat)
    (none : ∀ row ∈ rows, ¬(row.call = call ∧ row.arrivals = arrivals)) : recordAfter record rows call arrivals = record := by
  induction rows generalizing record with
  | nil => rfl
  | cons row rest ih =>
    unfold recordAfter
    rw [List.foldl_cons]
    have skip : ArrivalRow.apply call arrivals record row = record := by
      unfold ArrivalRow.apply
      have differ := none row List.mem_cons_self
      rw [ite_eq_right fun yes => absurd (by simp only [Bool.and_eq_true, beq_iff_eq] at yes; exact yes.1) differ]
    rw [skip]
    exact ih record fun r mem => none r (List.mem_cons_of_mem _ mem)

/-- The record after more rows is the record after the first ones, read on. -/
theorem recordOf_append (rows more : List ArrivalRow) (call : String) (arrivals : Nat) :
    recordOf (rows ++ more) call arrivals = recordAfter (recordOf rows call arrivals) more call arrivals := by
  unfold recordOf recordAfter
  rw [List.foldl_append]

/-- A row of the `Arrivals` at the place that is the length of the record so far appends its item. -/
theorem recordAfter_snoc (record : List ArrivalItem) (rows : List ArrivalRow) (row : ArrivalRow)
    (place : row.place = (recordAfter record rows row.call row.arrivals).length) :
    recordAfter record (rows ++ [row]) row.call row.arrivals = recordAfter record rows row.call row.arrivals ++ [row.item] := by
  unfold recordAfter at place ⊢
  rw [List.foldl_append]
  simp only [List.foldl_cons, List.foldl_nil, ArrivalRow.apply, beq_self_eq_true, Bool.and_self, place, Nat.le_refl,
    decide_true, ↓reduceIte, List.take_length]

/-- A row of the `Arrivals` whose place is past the record's end leaves the record as it was: a row
before it could not be written, so the record ends there. -/
theorem recordAfter_past (record : List ArrivalItem) (rows : List ArrivalRow) (row : ArrivalRow)
    (past : (recordAfter record rows row.call row.arrivals).length < row.place) :
    recordAfter record (rows ++ [row]) row.call row.arrivals = recordAfter record rows row.call row.arrivals := by
  unfold recordAfter at past ⊢
  rw [List.foldl_append]
  simp only [List.foldl_cons, List.foldl_nil, ArrivalRow.apply, beq_self_eq_true, Bool.and_self]
  rw [ite_eq_right fun yes => absurd (by simpa using yes) (Nat.not_le.mpr past)]

/-- The marks of a record stay beside its items, one for each: as many after the same rows. -/
theorem marksAfter_length (record : List ArrivalItem) (marks : List (Option ArrivalMark)) (rows : List ArrivalRow)
    (call : String) (arrivals : Nat) (same : marks.length = record.length) :
    (marksAfter marks rows call arrivals).length = (recordAfter record rows call arrivals).length := by
  induction rows generalizing record marks with
  | nil => exact same
  | cons row rest ih =>
    unfold marksAfter recordAfter
    rw [List.foldl_cons, List.foldl_cons]
    refine ih _ _ ?_
    unfold ArrivalRow.applyMark ArrivalRow.apply
    rw [same]
    split <;> simp_all

/-- A reader reads one mark for each item of a record. -/
theorem marksOf_length (rows : List ArrivalRow) (call : String) (arrivals : Nat) :
    (marksOf rows call arrivals).length = (recordOf rows call arrivals).length :=
  marksAfter_length [] [] rows call arrivals rfl

/-- A row of another `Arrivals` leaves the record as it was. -/
theorem apply_other {record : List ArrivalItem} {row : ArrivalRow} {call : String} {arrivals : Nat}
    (other : ¬(row.call = call ∧ row.arrivals = arrivals)) : ArrivalRow.apply call arrivals record row = record := by
  unfold ArrivalRow.apply
  rw [ite_eq_right fun yes => absurd (by simp only [Bool.and_eq_true, beq_iff_eq] at yes; exact yes.1) other]

/-- A reader reads the record of an `Arrivals` from its own rows alone: leaving out rows of other
`Arrivals` changes nothing. -/
theorem recordAfter_filter (record : List ArrivalItem) (rows : List ArrivalRow) (call : String) (arrivals : Nat)
    (keep : ArrivalRow → Bool) (kept : ∀ row ∈ rows, row.call = call → row.arrivals = arrivals → keep row = true) :
    recordAfter record (rows.filter keep) call arrivals = recordAfter record rows call arrivals := by
  induction rows generalizing record with
  | nil => rfl
  | cons row rest ih =>
    have later : ∀ r ∈ rest, r.call = call → r.arrivals = arrivals → keep r = true :=
      fun r mem => kept r (List.mem_cons_of_mem _ mem)
    rw [List.filter_cons]
    unfold recordAfter
    split
    · rw [List.foldl_cons, List.foldl_cons]
      exact ih _ later
    · rename_i dropped
      rw [List.foldl_cons, apply_other fun ofIt => dropped (kept row List.mem_cons_self ofIt.1 ofIt.2)]
      exact ih _ later

/-- The record of an `Arrivals` after any rows is the record after its own rows. -/
theorem recordAfter_own (record : List ArrivalItem) (rows : List ArrivalRow) (call : String) (arrivals : Nat) :
    recordAfter record rows call arrivals
      = recordAfter record (rows.filter fun row => row.call == call && row.arrivals == arrivals) call arrivals :=
  (recordAfter_filter record rows call arrivals _ fun row _ c n => by simp [c, n]).symm

/-- Once the record of an `Arrivals` ends at a place, a reader skips each later row of it past that
place: a row before it is missing, or is a line that is no row, so the record ends there. -/
theorem recordAfter_skips (record : List ArrivalItem) (rows more : List ArrivalRow) (call : String) (arrivals : Nat)
    (past : ∀ row ∈ more, row.call = call → row.arrivals = arrivals →
      (recordAfter record rows call arrivals).length < row.place) :
    recordAfter record (rows ++ more) call arrivals = recordAfter record rows call arrivals := by
  induction more generalizing rows with
  | nil => rw [List.append_nil]
  | cons row rest ih =>
    have one : recordAfter record (rows ++ [row]) call arrivals = recordAfter record rows call arrivals := by
      by_cases ofIt : row.call = call ∧ row.arrivals = arrivals
      · obtain ⟨c, n⟩ := ofIt
        have pastIt := past row List.mem_cons_self c n
        subst c n
        exact recordAfter_past record rows row pastIt
      · unfold recordAfter
        rw [List.foldl_append, List.foldl_cons, List.foldl_nil, apply_other ofIt]
    rw [show rows ++ row :: rest = (rows ++ [row]) ++ rest by simp, ih (rows ++ [row]) fun r mem c n => by
      rw [one]; exact past r (List.mem_cons_of_mem _ mem) c n, one]

/-- info: 'Contraagent.recordOf_append' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms recordOf_append

/-- info: 'Contraagent.recordAfter_skips' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms recordAfter_skips

end Contraagent
