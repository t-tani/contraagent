import Contraagent.Runs.Emitted.Asks

/-!
# The rows and the questions of a life keep the order they were sent in

Of the description of a task's emitted rows: where each question of a life came among the rows
of that life (`asksAfter`, the code's `Asked.after`).

The log holds the rows and the questions of a life in the order the task sent them, and
`asksAfter` gives, for each question of the life in the order of the log, the number of rows of
the life before it. So the question that comes `k`th among the questions of its life came after
exactly the rows of its life that the log holds before it (`asked_after`), and in a log reached
that question is numbered `k` (`Reachable.asks_numbered`): a reader that gives the rows in the
order of their numbers, and each question after as many rows as its place says, gives them in the
order the task sent them. A new row or question changes the place of no question before it: every
later log keeps the places read before, with any new ones after them (`Later.asksAfter_prefix`),
and there is one place for each question (`asksAfter_length`). What a resume gives of the
questions of a skipped task is the places of the questions of a complete life
(`asksAfterOf_complete`), the same in every later log (`Later.asksAfterOf_kept`), and nothing for
a life that the run's end cut (`asksAfterOf_cut`).
-/

namespace Contraagent.Emitted

theorem afterFrom_append (life : Nat) (a b : List EmittedRow) (rows : Nat) :
    afterFrom life rows (a ++ b) = afterFrom life rows a ++ afterFrom life (rows + (rowsOf life a).length) b := by
  induction a generalizing rows with
  | nil => simp [afterFrom, rowsOf]
  | cons row rest ih =>
    cases row with
    | emitted l _ _ _ _ =>
      by_cases same : l = life
      · subst same
        have shift : ∀ n, rows + 1 + n = rows + (n + 1) := fun n => by omega
        simp [afterFrom, rowsOf, ih, shift]
      · simp [afterFrom, rowsOf, same, ih]
    | asked => simp [afterFrom, rowsOf, ih]
    | began => simp [afterFrom, rowsOf, ih]
    | ended => simp [afterFrom, rowsOf, ih]

theorem asksAfter_append (life : Nat) (a b : List EmittedRow) :
    asksAfter life (a ++ b) = asksAfter life a ++ afterFrom life (rowsOf life a).length b := by
  simp [asksAfter, afterFrom_append]

/-- Rows that hold no question of `life` add no place of a question of it. -/
theorem afterFrom_none (life : Nat) (b : List EmittedRow) (rows : Nat) (none_ : asksOf life b = []) :
    afterFrom life rows b = [] := by
  induction b generalizing rows with
  | nil => rfl
  | cons row rest ih =>
    cases row with
    | asked l _ _ _ =>
      by_cases same : l = life
      · simp [asksOf, same] at none_
      · simp only [asksOf, same, ite_false, List.nil_append] at none_
        simp [afterFrom, same, ih _ none_]
    | emitted => simp only [asksOf] at none_; simp [afterFrom, ih _ none_]
    | began => simp only [asksOf] at none_; simp [afterFrom, ih _ none_]
    | ended => simp only [asksOf] at none_; simp [afterFrom, ih _ none_]

theorem afterFrom_length (life : Nat) (log : List EmittedRow) (rows : Nat) :
    (afterFrom life rows log).length = (asksOf life log).length := by
  induction log generalizing rows with
  | nil => rfl
  | cons row rest ih =>
    cases row with
    | asked l _ _ _ => by_cases same : l = life <;> simp [afterFrom, asksOf, same, ih]
    | emitted => simp [afterFrom, asksOf, ih]
    | began => simp [afterFrom, asksOf, ih]
    | ended => simp [afterFrom, asksOf, ih]

/-- There is one place for each question of the life. -/
theorem asksAfter_length (life : Nat) (log : List EmittedRow) :
    (asksAfter life log).length = (asksOf life log).length :=
  afterFrom_length life log 0

/-- The question that comes `k`th among the questions of its life came after exactly the rows of
its life that the log holds before it. -/
theorem asked_after {log pre post : List EmittedRow} {life n attempt : Nat} {session : String}
    (split : log = pre ++ .asked life n attempt session :: post) :
    (asksAfter life log)[(asksOf life pre).length]? = some (rowsOf life pre).length := by
  subst split
  rw [asksAfter_append, List.getElem?_append_right (by rw [asksAfter_length]; exact Nat.le_refl _),
    asksAfter_length]
  simp [afterFrom]

/-- A new row or question changes the place of no question before it: every later log keeps the
places read before, with any new ones after them. -/
theorem Later.asksAfter_prefix {capOf : Nat → Option Nat} {log later : List EmittedRow} (h : Later capOf log later)
    (life : Nat) : asksAfter life log <+: asksAfter life later := by
  obtain ⟨extra, is⟩ := h.extends
  rw [is, asksAfter_append]
  exact List.prefix_append _ _

/-- What a resume gives of the questions of a skipped task is the places of the questions of a
complete life. -/
theorem asksAfterOf_complete {log : List EmittedRow} (life : Nat) {places : List Nat}
    (given : asksAfterOf life log = some places) : complete life log = true ∧ places = asksAfter life log := by
  unfold asksAfterOf at given
  split at given
  · rename_i done; cases given; exact ⟨done, rfl⟩
  · cases given

/-- What a resume gives of the questions of a life stays the same in every later log. -/
theorem Later.asksAfterOf_kept {capOf : Nat → Option Nat} {log later : List EmittedRow} {life : Nat}
    {places : List Nat} (given : asksAfterOf life log = some places) (h : Later capOf log later) :
    asksAfterOf life later = some places := by
  obtain ⟨done, is⟩ := asksAfterOf_complete life given
  have still : complete life later = true := by rw [complete, (Later.complete_kept done h).2]; exact done
  have asks : asksOf life later = asksOf life log := Later.complete_asks_kept done h
  obtain ⟨extra, grown⟩ := h.extends
  rw [grown, asksOf_append] at asks
  have none_ : asksOf life extra = [] := by simpa using asks
  unfold asksAfterOf
  simp only [still, ↓reduceIte, Option.some.injEq]
  rw [grown, asksAfter_append, afterFrom_none life extra _ none_, List.append_nil, is]

/-- A resume gives nothing of the questions of a life that the run's end cut. -/
theorem asksAfterOf_cut (life : Nat) (log : List EmittedRow) (cut : complete life log = false) :
    asksAfterOf life log = none := by
  simp [asksAfterOf, cut]

/-- info: 'Contraagent.Emitted.Later.asksAfter_prefix' depends on axioms: [propext, Quot.sound] -/
#guard_msgs in
#print axioms Later.asksAfter_prefix

end Contraagent.Emitted
