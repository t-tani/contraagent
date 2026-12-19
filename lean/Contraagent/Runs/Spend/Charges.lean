import Contraagent.Runs.Spend.Read

/-!
# What the `charged` rows of a spend log say of what the rounds cost

Of the description of the spend log's rows. A settle writes a `charged` row of what it charged:
what the round reported it cost, or, when the round's cost was not known, the reservation of its
key, marked `unknown`. Rows each `charged` row of which charges so, and, under a run spend cap,
settles a reservation (`ChargedAsSettled`), stay so as a `reserved` row or such a `charged` row is
appended (`ChargedAsSettled.reserved`, `ChargedAsSettled.charged`), and as a resume appends the
charges of the reservations no `charged` row settles, each at its amount and marked `unknown`
(`ChargedAsSettled.chargeUnsettled`).

What each round truly cost is outside the log. A coding agent that reports a cost reports what the
round cost, and goes past the cost cap it was given by at most `δ`, the cost of one API call of its own model, or one subagent it waits for, whose cost comes as that subagent ends; a round runs
under a cost cap no greater than its reservation (`Spends`). Of such rows, what the rounds truly
cost together is at most what the rows charge, and `δ` for each round whose cost was not known
(`truthOf_le`): a round whose cost was not known is charged its reservation, and cost at most that
and `δ`.
-/

namespace Contraagent

theorem lookup_snoc_fresh : ∀ (held : List (String × Cost)) (key : String) (amount : Cost),
    key ∉ held.map (·.1) → (held ++ [(key, amount)]).lookup key = some amount
  | [], key, amount, _ => by simp
  | (k, a) :: rest, key, amount, fresh => by
    have differ : key ≠ k := fun same => fresh (by simp [same])
    have : (key == k) = false := by simp [differ]
    simp only [List.cons_append, List.lookup, this]
    exact lookup_snoc_fresh rest key amount fun mem => fresh (List.mem_cons_of_mem _ mem)

theorem lookup_fresh : ∀ (held : List (String × Cost)) (key : String), key ∉ held.map (·.1) → held.lookup key = none
  | [], _, _ => rfl
  | (k, a) :: rest, key, fresh => by
    have differ : key ≠ k := fun same => fresh (by simp [same])
    have : (key == k) = false := by simp [differ]
    simp only [List.lookup, this]
    exact lookup_fresh rest key fun mem => fresh (List.mem_cons_of_mem _ mem)

theorem lookup_isSome : ∀ (held : List (String × Cost)) (key : String), key ∈ held.map (·.1) →
    ∃ amount, held.lookup key = some amount
  | [], _, mem => nomatch mem
  | (k, a) :: rest, key, mem => by
    by_cases same : key = k
    · subst same; exact ⟨a, by simp [List.lookup]⟩
    · have : (key == k) = false := by simp [same]
      simp only [List.lookup, this]
      simp only [List.map_cons, List.mem_cons] at mem
      rcases mem with first | later
      · exact absurd first same
      · exact lookup_isSome rest key later

theorem mem_held_of_lookup : ∀ (held : List (String × Cost)) (key : String) (amount : Cost),
    held.lookup key = some amount → (key, amount) ∈ held
  | [], _, _, found => by cases found
  | (k, a) :: rest, key, amount, found => by
    by_cases same : key = k
    · subst same
      simp only [List.lookup, beq_self_eq_true, Option.some.injEq] at found
      rw [found]; exact List.mem_cons_self
    · have : (key == k) = false := by simp [same]
      simp only [List.lookup, this] at found
      exact List.mem_cons_of_mem _ (mem_held_of_lookup rest key amount found)

/-- Rows that are all `charged` rows leave no reservation unsettled. -/
theorem unsettled_charges : ∀ (rows : List SpendRow), (∀ row ∈ rows, ∃ key cost unknown, row = .charged key cost unknown) →
    unsettled rows = []
  | [], _ => rfl
  | row :: rest, charges => by
    obtain ⟨key, cost, unknown, rfl⟩ := charges row List.mem_cons_self
    have restCharges : ∀ row ∈ rest, ∃ key cost unknown, row = SpendRow.charged key cost unknown :=
      fun row mem => charges row (List.mem_cons_of_mem _ mem)
    have first : unsettled [SpendRow.charged key cost unknown] = [] := rfl
    rw [show SpendRow.charged key cost unknown :: rest = [SpendRow.charged key cost unknown] ++ rest from rfl,
      unsettled_append, first]
    exact unsettled_charges rest restCharges

/-- A `charged` row of the last reservation held, of its key at its amount, settles it. -/
theorem settleLast_concat (held : List (String × Cost)) (last : String × Cost) (unknown : Bool) :
    unsettledStep (held ++ [last]) (.charged last.1 last.2 unknown) = held := by
  show settleLast last.1 (held ++ [last]) = held
  simp [settleLast, List.reverse_append]

/-- A prefix of `rows` up to the row numbered `i`, and that row. -/
theorem take_concat_prefix {rows : List SpendRow} {i : Nat} {row : SpendRow} (at_ : rows[i]? = some row) :
    rows.take i ++ [row] <+: rows ∧ (rows.take i).length = i := by
  have lt : i < rows.length := by
    rcases Nat.lt_or_ge i rows.length with lt | ge
    · exact lt
    · rw [List.getElem?_eq_none ge] at at_; cases at_
  refine ⟨⟨rows.drop (i + 1), ?_⟩, by simp; omega⟩
  rw [List.append_assoc, List.singleton_append]
  have : rows[i] = row := by rw [List.getElem?_eq_getElem lt] at at_; exact Option.some.inj at_
  rw [← this, ← List.drop_eq_getElem_cons lt, List.take_append_drop]

/-! ## Rows whose charges are those of settles -/

/-- Whether every `charged` row of `rows` charges as a settle does (`RunSpend.settle`): a row of a
round whose cost was not known charges the reservation of its key that the rows before it leave
unsettled (`reservationOf`); and, of a run with a run spend cap (`capped`), the rows before every
`charged` row leave a reservation of its key unsettled. -/
def ChargedAsSettled (capped : Bool) (rows : List SpendRow) : Prop :=
  ∀ before key cost unknown, before ++ [.charged key cost unknown] <+: rows →
    (unknown = true → cost = reservationOf key (unsettled before))
      ∧ (capped = true → key ∈ (unsettled before).map (·.1))

theorem ChargedAsSettled.nil (capped : Bool) : ChargedAsSettled capped [] := by
  intro before key cost unknown pre
  have := pre.length_le
  simp at this

theorem ChargedAsSettled.prefix {capped : Bool} {rows more : List SpendRow} (h : ChargedAsSettled capped more)
    (pre : rows <+: more) : ChargedAsSettled capped rows :=
  fun before key cost unknown p => h before key cost unknown (p.trans pre)

theorem ChargedAsSettled.snoc {capped : Bool} {rows : List SpendRow} {row : SpendRow} (h : ChargedAsSettled capped rows)
    (last : ∀ key cost unknown, row = .charged key cost unknown →
      (unknown = true → cost = reservationOf key (unsettled rows)) ∧ (capped = true → key ∈ (unsettled rows).map (·.1))) :
    ChargedAsSettled capped (rows ++ [row]) := by
  intro before key cost unknown pre
  rcases List.prefix_concat_iff.mp pre with whole | earlier
  · obtain ⟨same, is⟩ := List.append_inj' whole rfl
    simp only [List.cons.injEq, and_true] at is
    rw [same]
    exact last key cost unknown is.symm
  · exact h before key cost unknown earlier

/-- A `reserved` row appended keeps it. -/
theorem ChargedAsSettled.reserved {capped : Bool} {rows : List SpendRow} (h : ChargedAsSettled capped rows)
    (key : String) (amount : Cost) : ChargedAsSettled capped (rows ++ [.reserved key amount]) :=
  h.snoc fun _ _ _ no => nomatch no

/-- A `charged` row appended that charges as a settle does keeps it. -/
theorem ChargedAsSettled.charged {capped : Bool} {rows : List SpendRow} (h : ChargedAsSettled capped rows)
    (key : String) (cost : Cost) (unknown : Bool)
    (unknownIs : unknown = true → cost = reservationOf key (unsettled rows))
    (held : capped = true → key ∈ (unsettled rows).map (·.1)) :
    ChargedAsSettled capped (rows ++ [.charged key cost unknown]) :=
  h.snoc fun k c u is => by
    simp only [SpendRow.charged.injEq] at is
    obtain ⟨rfl, rfl, rfl⟩ := is
    exact ⟨unknownIs, held⟩

theorem chargedAsSettled_charges {capped : Bool} :
    ∀ (rev : List (String × Cost)) (rows : List SpendRow), unsettled rows = rev.reverse → (rev.reverse.map (·.1)).Nodup →
      ChargedAsSettled capped rows →
        ChargedAsSettled capped (rows ++ rev.map fun h => SpendRow.charged h.1 h.2 true) := by
  intro rev
  induction rev with
  | nil => intro rows _ _ h; simpa using h
  | cons last rest ih =>
    intro rows is once h
    let init := rest.reverse
    rw [List.reverse_cons] at is once
    have fresh : last.1 ∉ init.map (·.1) := by
      simp only [List.map_append, List.map_cons, List.map_nil] at once
      exact fun mem => (List.nodup_append.mp once).2.2 _ mem _ (List.mem_singleton_self _) rfl
    have one : ChargedAsSettled capped (rows ++ [.charged last.1 last.2 true]) := by
      refine h.charged last.1 last.2 true (fun _ => ?_) (fun _ => ?_)
      · rw [is, reservationOf, lookup_snoc_fresh init last.1 last.2 fresh]; rfl
      · rw [is]; simp
    have after : unsettled (rows ++ [.charged last.1 last.2 true]) = init := by
      rw [unsettled_append, is]
      exact settleLast_concat init last true
    have := ih (rows ++ [.charged last.1 last.2 true]) after
      (by simp only [List.map_append] at once; exact (List.nodup_append.mp once).1) one
    simpa [List.append_assoc] using this

/-- What a resume appends keeps it: each charge settles a reservation of its key, at its amount. -/
theorem ChargedAsSettled.chargeUnsettled {capped : Bool} {rows : List SpendRow} (h : ChargedAsSettled capped rows)
    (once : UnsettledOnce rows) : ChargedAsSettled capped (rows ++ Contraagent.chargeUnsettled rows) :=
  chargedAsSettled_charges (unsettled rows).reverse rows (by rw [List.reverse_reverse])
    (by rw [List.reverse_reverse]; exact once.whole) h

/-! ## What the rounds truly cost -/

/-- What the launch rounds truly cost, `truth`, by the number of their `charged` row in `rows`,
from the row numbered `start` on: the true money their credentials were charged, 0 for a round on
a flat-rate login. As a coding agent spends: a round that reported its cost cost that (`unknown`
false), and a round cost at most the reservation of its key that the rows before
its row leave unsettled, and `δ`, for it ran under a cost cap no greater than its reservation and
a launch goes past its cost cap by one API call of its own model or one subagent it waits for at
most. -/
def Spends (δ : Cost) (truth : Nat → Cost) (rows : List SpendRow) (start : Nat) : Prop :=
  ∀ before key cost unknown, start ≤ before.length → before ++ [.charged key cost unknown] <+: rows →
    (unknown = false → cost = truth before.length)
      ∧ ∀ amount, (unsettled before).lookup key = some amount → truth before.length ≤ amount + δ

theorem Spends.prefix {δ : Cost} {truth : Nat → Cost} {rows more : List SpendRow} {start : Nat}
    (h : Spends δ truth more start) (pre : rows <+: more) : Spends δ truth rows start :=
  fun before key cost unknown from_ p => h before key cost unknown from_ (p.trans pre)

theorem Spends.mono {δ : Cost} {truth : Nat → Cost} {rows : List SpendRow} {start later : Nat}
    (h : Spends δ truth rows start) (le : start ≤ later) : Spends δ truth rows later :=
  fun before key cost unknown from_ => h before key cost unknown (Nat.le_trans le from_)

/-- What the round of a row truly cost, by its number `i`: nothing of a `reserved` row. -/
def SpendRow.truth (truth : Nat → Cost) (i : Nat) : SpendRow → Cost
  | .reserved _ _ => 0
  | .charged _ _ _ => truth i

/-- What the rounds of the `charged` rows of `rows` truly cost together. -/
def truthOf (truth : Nat → Cost) (rows : List SpendRow) : Cost :=
  (rows.zipIdx.map fun (row, i) => row.truth truth i).sum

/-- One for a `charged` row of a round whose cost was not known, else none. -/
def SpendRow.unknowns : SpendRow → Nat
  | .charged _ _ true => 1
  | _ => 0

/-- How many `charged` rows of `rows` are of rounds whose cost was not known. -/
def unknownOf (rows : List SpendRow) : Nat :=
  (rows.map SpendRow.unknowns).sum

theorem truthOf_concat (truth : Nat → Cost) (rows : List SpendRow) (row : SpendRow) :
    truthOf truth (rows ++ [row]) = truthOf truth rows + row.truth truth rows.length := by
  unfold truthOf
  rw [List.zipIdx_append]
  simp

theorem unknownOf_concat (rows : List SpendRow) (row : SpendRow) :
    unknownOf (rows ++ [row]) = unknownOf rows + row.unknowns := by
  simp [unknownOf]

/-- Of rows whose charges are those of settles under a run spend cap, whose rounds spend as a coding
agent does: what the rounds truly cost together is at most what the rows charge, and `δ` for each
round whose cost was not known. -/
theorem truthOf_le (δ : Cost) (truth : Nat → Cost) (rows : List SpendRow) (settled : ChargedAsSettled true rows)
    (spends : Spends δ truth rows 0) : truthOf truth rows ≤ spentOf rows + δ * unknownOf rows := by
  suffices all : ∀ rev : List SpendRow, ChargedAsSettled true rev.reverse → Spends δ truth rev.reverse 0 →
      truthOf truth rev.reverse ≤ spentOf rev.reverse + δ * unknownOf rev.reverse by
    have := all rows.reverse
    rw [List.reverse_reverse] at this
    exact this settled spends
  intro rev
  induction rev with
  | nil => intro _ _; simp [truthOf, unknownOf]
  | cons row rest ih =>
    intro settled spends
    rw [List.reverse_cons] at settled spends ⊢
    have before := ih (settled.prefix (List.prefix_append _ _)) (spends.prefix (List.prefix_append _ _))
    generalize rest.reverse = rows at before settled spends ⊢
    rw [truthOf_concat, unknownOf_concat, spentOf_append]
    cases row with
    | reserved key amount => simp [SpendRow.truth, SpendRow.unknowns]; (unfold Cost at *; omega)
    | charged key cost unknown =>
      simp only [SpendRow.truth, spentOf_charged]
      obtain ⟨told, within⟩ := spends rows key cost unknown (Nat.zero_le _) (List.prefix_refl _)
      obtain ⟨unknownIs, held⟩ := settled rows key cost unknown (List.prefix_refl _)
      cases unknown with
      | false =>
        have := told rfl
        simp only [SpendRow.unknowns, Nat.add_zero]
        (unfold Cost at *; omega)
      | true =>
        obtain ⟨amount, is⟩ := lookup_isSome _ key (held rfl)
        have costIs := unknownIs rfl
        rw [reservationOf, is] at costIs
        have := within amount is
        simp only [Option.getD_some] at costIs
        simp only [SpendRow.unknowns]
        push_cast
        rw [Int.mul_add, Int.mul_one]
        (unfold Cost at *; omega)

/-- info: 'Contraagent.truthOf_le' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms truthOf_le

end Contraagent
