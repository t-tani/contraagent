import Contraagent.Runs.Spend.Charges

/-!
# A `charged` row that a full disk refused

Of the description of the spend log's rows. A settle whose `charged` row cannot be written leaves
the run going on: the round was settled, and the log does not hold its charge (`RunSpend._record`).
Take the rows `before ++ .charged key cost unknown :: after` that the run would have written, in
which every `charged` row settles a reservation and no prefix leaves two reservations of one key
unsettled, as in every state a run reaches under a run spend cap. The log without the row
leaves the round's reservation unsettled, whatever the rows after it, a later round of the same
task among them, and leaves every other reservation as the whole rows do (`lost_unsettled`). So a
resume, which counts what the rows charge and each reservation they leave unsettled
(`spentOf_chargeUnsettled`), counts what it counts of the whole rows, with that round at its
reservation in place of its charge (`lost_counted`). A round whose cost was not known was charged
its reservation, so the resume counts it as the run did. With no run spend cap, every row is a
`charged` row and no round holds a reservation, so a resume counts nothing of that round
(`lost_uncapped`).
-/

namespace Contraagent

/-- A `charged` row of `key` settles the last reservation of `key` in the reservations held after
`first`, when there is one, and else the last in `first`. -/
theorem settleLast_append (key : String) (first second : List (String × Cost)) :
    settleLast key (first ++ second) =
      if second.any (·.1 == key) then first ++ settleLast key second else settleLast key first ++ second := by
  unfold settleLast
  rw [List.reverse_append]
  split
  · rename_i found
    obtain ⟨x, mem, is⟩ := List.any_eq_true.mp found
    rw [List.eraseP_append_left (a := x) is _ (List.mem_reverse.mpr mem), List.reverse_append, List.reverse_reverse]
  · rename_i none_
    rw [List.eraseP_append_right]
    · rw [List.reverse_append, List.reverse_reverse]
    · intro x mem is
      exact none_ (List.any_eq_true.mpr ⟨x, List.mem_reverse.mp mem, is⟩)

/-- Of the rows `before ++ .charged key cost unknown :: after` that a run under a run spend cap would
have written, whose `charged` row of `key` settles its reservation `amount`: the rows without it
leave unsettled the reservations the whole rows leave, with `(key, amount)` among them, after
reservations none of which is of `key`. -/
theorem lost_unsettled (before after : List SpendRow) (key : String) (cost amount : Cost) (unknown : Bool)
    (once : UnsettledOnce (before ++ .charged key cost unknown :: after))
    (settled : ChargedAsSettled true (before ++ .charged key cost unknown :: after))
    (held : (unsettled before).lookup key = some amount) :
    ∃ first second, unsettled (before ++ after) = first ++ (key, amount) :: second
      ∧ unsettled (before ++ .charged key cost unknown :: after) = first ++ second
      ∧ key ∉ first.map (·.1) := by
  suffices all : ∀ rev : List SpendRow, rev.reverse <+: after →
      ∃ first second, unsettled (before ++ rev.reverse) = first ++ (key, amount) :: second
        ∧ unsettled (before ++ .charged key cost unknown :: rev.reverse) = first ++ second
        ∧ key ∉ first.map (·.1) by
    have := all after.reverse (by rw [List.reverse_reverse]; exact List.prefix_refl _)
    rwa [List.reverse_reverse] at this
  intro rev
  induction rev with
  | nil =>
    intro _
    have nodup : ((unsettled before).map (·.1)).Nodup :=
      once before (List.prefix_append _ _)
    obtain ⟨first, second, split⟩ := List.append_of_mem (mem_held_of_lookup _ _ _ held)
    rw [split] at nodup
    simp only [List.map_append, List.map_cons] at nodup
    have notFirst : key ∉ first.map (·.1) := fun mem => (List.nodup_append.mp nodup).2.2 _ mem _ List.mem_cons_self rfl
    have notSecond : key ∉ second.map (·.1) := (List.nodup_cons.mp (List.nodup_append.mp nodup).2.1).1
    refine ⟨first, second, by simpa using split, ?_, notFirst⟩
    simp only [List.reverse_nil]
    rw [unsettled_charged, split, settleLast_append]
    have found : (((key, amount) :: second).any (·.1 == key)) = true := by simp
    simp only [found, ↓reduceIte]
    have : settleLast key ((key, amount) :: second) = second := by
      unfold settleLast
      rw [List.reverse_cons, List.eraseP_append_right]
      · simp
      · intro x mem is
        simp only [beq_iff_eq] at is
        exact notSecond (List.mem_map.mpr ⟨x, List.mem_reverse.mp mem, is⟩)
    rw [this]
  | cons row rest ih =>
    intro pre
    rw [List.reverse_cons] at pre ⊢
    obtain ⟨first, second, lost, whole, notFirst⟩ := ih ((List.prefix_append _ _).trans pre)
    cases row with
    | reserved k b =>
      refine ⟨first, second ++ [(k, b)], ?_, ?_, notFirst⟩
      · rw [← List.append_assoc, unsettled_reserved, lost]; simp
      · rw [show before ++ SpendRow.charged key cost unknown :: (rest.reverse ++ [.reserved k b])
            = (before ++ .charged key cost unknown :: rest.reverse) ++ [.reserved k b] by simp,
          unsettled_reserved, whole]; simp
    | charged k c u =>
      have wholeIs : before ++ SpendRow.charged key cost unknown :: (rest.reverse ++ [.charged k c u])
          = (before ++ .charged key cost unknown :: rest.reverse) ++ [.charged k c u] := by simp
      have inWhole : k ∈ (first ++ second).map (·.1) := by
        have longer : (before ++ .charged key cost unknown :: rest.reverse) ++ [.charged k c u]
            <+: before ++ .charged key cost unknown :: after := by
          obtain ⟨tail, is⟩ := pre
          exact ⟨tail, by rw [← is]; simp⟩
        have := (settled _ k c u longer).2 rfl
        rw [whole] at this; exact this
      by_cases later : second.any (·.1 == k) = true
      · refine ⟨first, settleLast k second, ?_, ?_, notFirst⟩
        · rw [← List.append_assoc, unsettled_charged, lost,
            show first ++ (key, amount) :: second = (first ++ [(key, amount)]) ++ second by simp,
            settleLast_append]
          simp [later]
        · rw [wholeIs, unsettled_charged, whole, settleLast_append]
          simp only [later, ↓reduceIte]
      · have none_ : second.any (·.1 == k) = false := by
          cases is : second.any (·.1 == k) with
          | false => rfl
          | true => exact absurd is later
        have differ : k ≠ key := by
          intro same
          subst same
          simp only [List.map_append, List.mem_append] at inWhole
          rcases inWhole with inFirst | inSecond
          · exact notFirst inFirst
          · obtain ⟨x, mem, is⟩ := List.mem_map.mp inSecond
            exact later (List.any_eq_true.mpr ⟨x, mem, by simp [is]⟩)
        refine ⟨settleLast k first, second, ?_, ?_, ?_⟩
        · rw [← List.append_assoc, unsettled_charged, lost,
            show first ++ (key, amount) :: second = (first ++ [(key, amount)]) ++ second by simp,
            settleLast_append]
          simp only [none_, Bool.false_eq_true, ↓reduceIte]
          rw [settleLast_append]
          have : ([(key, amount)] : List (String × Cost)).any (·.1 == k) = false := by
            simp only [List.any_cons, List.any_nil, Bool.or_false, beq_eq_false_iff_ne, ne_eq]
            exact fun same => differ same.symm
          rw [this]
          simp
        · rw [wholeIs, unsettled_charged, whole, settleLast_append]
          simp only [none_, Bool.false_eq_true, ↓reduceIte]
        · exact fun mem => notFirst ((settleLast_sublist k first).map (·.1) |>.subset mem)

/-- What a resume counts of the log without the `charged` row of a round, whose reservation was
`amount`, is what it would count of the rows written whole, with the round at its reservation in
place of its charge `cost`. -/
theorem lost_counted (before after : List SpendRow) (key : String) (cost amount : Cost) (unknown : Bool)
    (once : UnsettledOnce (before ++ .charged key cost unknown :: after))
    (settled : ChargedAsSettled true (before ++ .charged key cost unknown :: after))
    (held : (unsettled before).lookup key = some amount) :
    spentOf ((before ++ after) ++ chargeUnsettled (before ++ after))
      = spentOf ((before ++ .charged key cost unknown :: after)
          ++ chargeUnsettled (before ++ .charged key cost unknown :: after)) - cost + amount := by
  obtain ⟨first, second, lost, whole, _⟩ := lost_unsettled before after key cost amount unknown once settled held
  rw [spentOf_chargeUnsettled, spentOf_chargeUnsettled, lost, whole,
    show before ++ SpendRow.charged key cost unknown :: after = before ++ [.charged key cost unknown] ++ after by simp]
  simp only [spentOf_append, spentOf_charged, List.map_append, List.map_cons, List.sum_append, List.sum_cons]
  unfold Cost at *
  omega

/-- With no run spend cap, the rows are all `charged` rows, and a resume counts nothing of a round
whose `charged` row was not written. -/
theorem lost_uncapped (before after : List SpendRow) (key : String) (cost : Cost) (unknown : Bool)
    (charges : ∀ row ∈ before ++ .charged key cost unknown :: after, ∃ k c u, row = .charged k c u) :
    spentOf ((before ++ after) ++ chargeUnsettled (before ++ after))
      = spentOf ((before ++ .charged key cost unknown :: after)
          ++ chargeUnsettled (before ++ .charged key cost unknown :: after)) - cost := by
  have lostCharges : ∀ row ∈ before ++ after, ∃ k c u, row = SpendRow.charged k c u := by
    intro row mem
    apply charges row
    simp only [List.mem_append, List.mem_cons] at mem ⊢
    rcases mem with inBefore | inAfter
    · exact Or.inl inBefore
    · exact Or.inr (Or.inr inAfter)
  rw [spentOf_chargeUnsettled, spentOf_chargeUnsettled, unsettled_charges _ lostCharges, unsettled_charges _ charges,
    show before ++ SpendRow.charged key cost unknown :: after = before ++ [.charged key cost unknown] ++ after by simp]
  simp only [spentOf_append, spentOf_charged, List.map_nil, List.sum_nil]
  unfold Cost at *
  omega

/-- info: 'Contraagent.lost_counted' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms lost_counted

end Contraagent
