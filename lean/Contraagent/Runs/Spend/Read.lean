import Contraagent.Runs.Spend

/-!
# What a resume reads of the spend log

Of the description of the spend log's rows: a `reserved` row appended adds its reservation after
the others, and a `charged` row appended settles the last reservation of its key
(`unsettled_reserved`, `unsettled_charged`): every reservation of its key, when no key holds two
(`unsettled_charged_of_nodup`). What the rows charge grows by the cost of each `charged` row
appended, and by nothing of a `reserved` one (`spentOf_append`).

Rows no prefix of which leaves two reservations of one key unsettled (`UnsettledOnce`), as those
of a run whose every append was written whole, leave a reservation unsettled exactly when a
`reserved` row holds it and no `charged` row of its key follows that row (`mem_unsettled`). A
`charged` row appended keeps them so, and so do the charges a resume appends
(`UnsettledOnce.charged`, `UnsettledOnce.chargeUnsettled`).

Whatever the rows, what a resume appends charges every reservation that was unsettled at its
amount, as a round whose cost was not known, and leaves none unsettled (`unsettled_chargeUnsettled`, `spentOf_chargeUnsettled`): the
resume counts a launch whose settle the end of the earlier invocation cut at its reservation, and
begins with no reservation held. When no reservation is below 0, the rows then charge at least
what they charged before (`spentOf_le_chargeUnsettled`).
-/

namespace Contraagent

theorem unsettled_append (rows more : List SpendRow) :
    unsettled (rows ++ more) = more.foldl unsettledStep (unsettled rows) := by
  unfold unsettled
  rw [List.foldl_append]

/-- A `reserved` row appended adds its reservation after the others. -/
theorem unsettled_reserved (rows : List SpendRow) (key : String) (amount : Cost) :
    unsettled (rows ++ [.reserved key amount]) = unsettled rows ++ [(key, amount)] := by
  rw [unsettled_append]
  rfl

/-- A `charged` row appended settles the last reservation of its key. -/
theorem unsettled_charged (rows : List SpendRow) (key : String) (cost : Cost) (unknown : Bool) :
    unsettled (rows ++ [.charged key cost unknown]) = settleLast key (unsettled rows) := by
  rw [unsettled_append]
  rfl

/-! ## The last reservation of a key -/

theorem settleLast_sublist (key : String) (held : List (String × Cost)) : (settleLast key held).Sublist held := by
  have := (List.eraseP_sublist (p := fun h : String × Cost => h.1 == key) (l := held.reverse)).reverse
  rwa [List.reverse_reverse] at this

/-- Of reservations no two of which have one key, a key has one at most. -/
theorem countP_key_le_one {held : List (String × Cost)} (once : (held.map (·.1)).Nodup) (key : String) :
    held.countP (·.1 == key) ≤ 1 := by
  induction held with
  | nil => simp
  | cons first rest ih =>
    rw [List.map_cons, List.nodup_cons] at once
    rw [List.countP_cons]
    by_cases same : first.1 = key
    · have none_ : rest.countP (·.1 == key) = 0 := by
        rw [List.countP_eq_zero]
        intro other mem is
        apply once.1
        rw [same, ← beq_iff_eq.mp is]
        exact List.mem_map_of_mem mem
      simp [same, none_]
    · have := ih once.2
      simp [same, this]

/-- Of a list with one element at most that `p` holds of, `eraseP` removes every such element. -/
theorem eraseP_eq_filter {α : Type} {p : α → Bool} :
    ∀ {l : List α}, l.countP p ≤ 1 → l.eraseP p = l.filter fun x => !p x
  | [], _ => rfl
  | first :: rest, le => by
    rw [List.countP_cons] at le
    by_cases holds : p first = true
    · rw [List.eraseP_cons_of_pos holds, List.filter_cons_of_neg (by simp [holds])]
      have none_ : rest.countP p = 0 := by simp only [holds, ↓reduceIte] at le; omega
      exact (List.filter_eq_self.mpr fun x mem => by
        simp [List.countP_eq_zero.mp none_ x mem]).symm
    · rw [List.eraseP_cons_of_neg holds, List.filter_cons_of_pos (by simp [holds])]
      simp only [holds, Bool.false_eq_true, ↓reduceIte, Nat.add_zero] at le
      rw [eraseP_eq_filter le]

/-- Of reservations no two of which have one key, the last of a key is every one of it. -/
theorem settleLast_of_nodup (key : String) {held : List (String × Cost)} (once : (held.map (·.1)).Nodup) :
    settleLast key held = held.filter (·.1 != key) := by
  unfold settleLast
  rw [eraseP_eq_filter (by rw [List.countP_reverse]; exact countP_key_le_one once key), List.filter_reverse,
    List.reverse_reverse]
  rfl

/-- The reservations of `other` after the last of `key` is settled: one fewer of `key`'s, if it had
any, and as many of every other key's. -/
theorem countP_eraseP_key (key other : String) :
    ∀ held : List (String × Cost),
      (held.eraseP (·.1 == key)).countP (·.1 == other)
        = if key = other then held.countP (·.1 == other) - 1 else held.countP (·.1 == other)
  | [] => by simp
  | first :: rest => by
    have ih := countP_eraseP_key key other rest
    by_cases holds : first.1 = key
    · rw [List.eraseP_cons_of_pos (by simp [holds]), List.countP_cons]
      by_cases same : key = other
      · simp [holds, same]
      · simp [same, holds]
    · rw [List.eraseP_cons_of_neg (by simp [holds]), List.countP_cons, List.countP_cons, ih]
      by_cases same : key = other
      · subst same
        simp only [holds, beq_iff_eq, ↓reduceIte, Nat.add_zero]
      · simp only [same, ↓reduceIte]

theorem countP_settleLast (key other : String) (held : List (String × Cost)) :
    (settleLast key held).countP (·.1 == other)
      = if key = other then held.countP (·.1 == other) - 1 else held.countP (·.1 == other) := by
  unfold settleLast
  rw [List.countP_reverse, countP_eraseP_key, List.countP_reverse]

/-- A `charged` row appended, when no key holds two reservations, settles every reservation of its
key. -/
theorem unsettled_charged_of_nodup (rows : List SpendRow) (key : String) (cost : Cost) (unknown : Bool)
    (once : ((unsettled rows).map (·.1)).Nodup) :
    unsettled (rows ++ [.charged key cost unknown]) = (unsettled rows).filter (·.1 != key) := by
  rw [unsettled_charged, settleLast_of_nodup key once]

theorem spentOf_append (rows more : List SpendRow) : spentOf (rows ++ more) = spentOf rows + spentOf more := by
  simp [spentOf, List.sum_append]

@[simp] theorem spentOf_reserved (key : String) (amount : Cost) : spentOf [.reserved key amount] = 0 := by
  simp [spentOf, SpendRow.charge]

@[simp] theorem spentOf_charged (key : String) (cost : Cost) (unknown : Bool) :
    spentOf [.charged key cost unknown] = cost := by
  simp [spentOf, SpendRow.charge]

@[simp] theorem spentOf_nil : spentOf [] = 0 := rfl

@[simp] theorem unsettled_nil : unsettled [] = [] := rfl

/-! ## Rows no prefix of which leaves two reservations of one key unsettled -/

/-- Rows no prefix of which leaves two reservations of one key unsettled: those of a run whose
every append was written whole, for a task reserves only while it holds no reservation, and a
resume leaves none unsettled. -/
def UnsettledOnce (rows : List SpendRow) : Prop :=
  ∀ before, before <+: rows → ((unsettled before).map (·.1)).Nodup

theorem UnsettledOnce.nil : UnsettledOnce [] := by
  intro before pre
  rw [List.prefix_nil.mp pre]
  exact List.nodup_nil

theorem UnsettledOnce.whole {rows : List SpendRow} (once : UnsettledOnce rows) :
    ((unsettled rows).map (·.1)).Nodup :=
  once rows (List.prefix_refl _)

/-- Rows that keep it, followed by a row after which no key holds two reservations. -/
theorem UnsettledOnce.snoc {rows : List SpendRow} {row : SpendRow} (once : UnsettledOnce rows)
    (last : ((unsettled (rows ++ [row])).map (·.1)).Nodup) : UnsettledOnce (rows ++ [row]) := by
  intro before pre
  rcases List.prefix_concat_iff.mp pre with whole | earlier
  · rw [whole]; exact last
  · exact once before earlier

/-- A `charged` row appended keeps it. -/
theorem UnsettledOnce.charged {rows : List SpendRow} (once : UnsettledOnce rows) (key : String) (cost : Cost)
    (unknown : Bool) : UnsettledOnce (rows ++ [.charged key cost unknown]) :=
  once.snoc (by rw [unsettled_charged]; exact once.whole.sublist ((settleLast_sublist key _).map _))

/-- `charged` rows appended keep it. -/
theorem UnsettledOnce.charges :
    ∀ (charges : List (String × Cost)) {rows : List SpendRow}, UnsettledOnce rows →
      UnsettledOnce (rows ++ charges.map fun held => SpendRow.charged held.1 held.2 true)
  | [], rows, once => by rw [List.map_nil, List.append_nil]; exact once
  | first :: rest, rows, once => by
    rw [List.map_cons, List.append_cons]
    exact UnsettledOnce.charges rest (once.charged first.1 first.2 true)

/-- What a resume appends keeps it. -/
theorem UnsettledOnce.chargeUnsettled {rows : List SpendRow} (once : UnsettledOnce rows) :
    UnsettledOnce (rows ++ Contraagent.chargeUnsettled rows) :=
  UnsettledOnce.charges (unsettled rows).reverse once

/-- A split of a list with one more element at its end: at that element, or within the list. -/
theorem exists_split_snoc {α : Type} (rows : List α) (x y : α) (P : List α → Prop) :
    (∃ before after, rows ++ [x] = before ++ y :: after ∧ P after)
      ↔ (y = x ∧ P []) ∨ ∃ before after, rows = before ++ y :: after ∧ P (after ++ [x]) := by
  constructor
  · rintro ⟨before, after, is, p⟩
    rcases List.eq_nil_or_concat after with rfl | ⟨front, last, rfl⟩
    · have := (List.append_inj' is rfl).2
      simp only [List.cons.injEq, and_true] at this
      exact Or.inl ⟨this.symm, p⟩
    · rw [List.concat_eq_append] at p
      rw [List.concat_eq_append, ← List.cons_append, ← List.append_assoc] at is
      obtain ⟨front_is, last_is⟩ := List.append_inj' is rfl
      simp only [List.cons.injEq, and_true] at last_is
      subst last_is
      exact Or.inr ⟨before, front, front_is, p⟩
  · rintro (⟨rfl, p⟩ | ⟨before, after, rfl, p⟩)
    · exact ⟨rows, [], rfl, p⟩
    · exact ⟨before, after ++ [x], by simp, p⟩

/-- Of rows no prefix of which leaves two reservations of one key unsettled, a reservation is
unsettled exactly when a `reserved` row holds it and no `charged` row of its key follows that
row. -/
theorem mem_unsettled (rows : List SpendRow) (once : UnsettledOnce rows) (key : String) (amount : Cost) :
    (key, amount) ∈ unsettled rows ↔
      ∃ before after, rows = before ++ .reserved key amount :: after
        ∧ ∀ cost unknown, SpendRow.charged key cost unknown ∉ after := by
  suffices all : ∀ l : List SpendRow, UnsettledOnce l.reverse →
      ((key, amount) ∈ unsettled l.reverse ↔
        ∃ before after, l.reverse = before ++ .reserved key amount :: after
          ∧ ∀ cost unknown, SpendRow.charged key cost unknown ∉ after) by
    have := all rows.reverse
    rw [List.reverse_reverse] at this
    exact this once
  intro l
  induction l with
  | nil =>
    intro _
    constructor
    · intro mem; cases mem
    · rintro ⟨before, after, is, _⟩
      cases before <;> cases is
  | cons row rest ih =>
    intro once
    rw [List.reverse_cons] at once ⊢
    have earlier : UnsettledOnce rest.reverse := fun before pre => once before (pre.trans (List.prefix_append _ _))
    rw [exists_split_snoc]
    cases row with
    | reserved k a =>
      rw [unsettled_reserved, List.mem_append, ih earlier, List.mem_singleton]
      simp only [Prod.mk.injEq, SpendRow.reserved.injEq, List.not_mem_nil, not_false_eq_true, implies_true,
        and_true, List.mem_append, List.mem_singleton, reduceCtorEq, or_false]
      constructor
      · rintro (found | ⟨rfl, rfl⟩)
        · exact Or.inr found
        · exact Or.inl ⟨rfl, rfl⟩
      · rintro (⟨rfl, rfl⟩ | found)
        · exact Or.inr ⟨rfl, rfl⟩
        · exact Or.inl found
    | charged k c u =>
      rw [unsettled_charged, settleLast_of_nodup k earlier.whole, List.mem_filter, ih earlier]
      simp only [reduceCtorEq, false_and, false_or, List.mem_append, List.mem_singleton, SpendRow.charged.injEq,
        not_or, bne_iff_ne, ne_eq]
      constructor
      · rintro ⟨⟨before, after, is, none_⟩, differ⟩
        exact ⟨before, after, is, fun cost unknown => ⟨none_ cost unknown, fun ⟨same, _⟩ => differ same⟩⟩
      · rintro ⟨before, after, is, none_⟩
        exact ⟨⟨before, after, is, fun cost unknown => (none_ cost unknown).1⟩,
          fun same => (none_ c u).2 ⟨same, rfl, rfl⟩⟩

/-! ## What a resume appends -/

/-- `charged` rows of reservations `charges` settle every reservation `held` when each key has no
more reservations held than charges. -/
theorem foldl_charges :
    ∀ (charges held : List (String × Cost)),
      (∀ key, held.countP (·.1 == key) ≤ charges.countP (·.1 == key)) →
        (charges.map fun held => SpendRow.charged held.1 held.2 true).foldl unsettledStep held = []
  | [], held, fewer => by
    cases held with
    | nil => rfl
    | cons first rest =>
      have := fewer first.1
      simp at this
  | first :: rest, held, fewer => by
    rw [List.map_cons, List.foldl_cons]
    apply foldl_charges rest
    intro key
    have := fewer key
    rw [List.countP_cons] at this
    show (settleLast first.1 held).countP (·.1 == key) ≤ _
    rw [countP_settleLast]
    by_cases same : first.1 = key
    · simp only [same, beq_self_eq_true, ↓reduceIte] at this ⊢
      omega
    · simp only [same, beq_iff_eq, ↓reduceIte, Nat.add_zero] at this ⊢
      exact this

/-- What a resume appends leaves no reservation unsettled. -/
theorem unsettled_chargeUnsettled (rows : List SpendRow) : unsettled (rows ++ chargeUnsettled rows) = [] := by
  rw [unsettled_append]
  exact foldl_charges (unsettled rows).reverse (unsettled rows) fun _ => by rw [List.countP_reverse]; exact Nat.le_refl _

/-- What a resume appends charges every reservation that was unsettled at its amount. -/
theorem spentOf_chargeUnsettled (rows : List SpendRow) :
    spentOf (rows ++ chargeUnsettled rows) = spentOf rows + ((unsettled rows).map (·.2)).sum := by
  rw [spentOf_append]
  congr 1
  unfold chargeUnsettled spentOf
  simp only [List.map_map, List.map_reverse, List.sum_reverse_int]
  rfl

/-- Costs none of which is below 0 add up to at least nothing. -/
theorem costs_nonneg : ∀ (costs : List Cost), (∀ x ∈ costs, 0 ≤ x) → 0 ≤ costs.sum
  | [], _ => by simp
  | x :: rest, each => by
    simp only [List.sum_cons]
    have := each x List.mem_cons_self
    have := costs_nonneg rest fun y mem => each y (List.mem_cons_of_mem _ mem)
    unfold Cost at *; omega

/-- When no reservation is below 0, what a resume appends raises what the rows charge, or leaves
it. -/
theorem spentOf_le_chargeUnsettled (rows : List SpendRow) (nonneg : ∀ held ∈ unsettled rows, 0 ≤ held.2) :
    spentOf rows ≤ spentOf (rows ++ chargeUnsettled rows) := by
  rw [spentOf_chargeUnsettled]
  have := costs_nonneg ((unsettled rows).map (·.2)) fun x mem => by
    obtain ⟨held, inHeld, rfl⟩ := List.mem_map.mp mem
    exact nonneg held inHeld
  unfold Cost at *; omega

/-- Rows that follow others and charge no less than nothing raise what the rows charge, or leave
it. -/
theorem spentOf_le_of_prefix {rows more : List SpendRow} (pre : rows <+: more)
    (charges : ∀ row ∈ more, 0 ≤ row.charge) : spentOf rows ≤ spentOf more := by
  obtain ⟨tail, rfl⟩ := pre
  rw [spentOf_append]
  have := costs_nonneg (tail.map SpendRow.charge) fun x mem => by
    obtain ⟨row, inTail, rfl⟩ := List.mem_map.mp mem
    exact charges row (List.mem_append_right _ inTail)
  unfold spentOf at *
  unfold Cost at *; omega

/-- info: 'Contraagent.mem_unsettled' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms mem_unsettled

end Contraagent
