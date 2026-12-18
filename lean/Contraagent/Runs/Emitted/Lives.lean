import Contraagent.Runs.Emitted.Numbered

/-!
# Each row names its life

Of the description of a task's emitted rows, in every log they reach (`Reachable`).

Every row of the log names the life it should (`Reachable.named`). A `began` row names a life after
the current life before it (`Reachable.began_after`): lives begin in the order of their numbers,
which the task's notices log gives, so no life begins twice (`Reachable.began_once`). A begin that
is not refused leaves the life it names current (`begin_current`), so the rows and questions that
follow belong to the life of the notices log. An `emitted` or an `ended` row names the life of the
last `began` row before it (`Reachable.emitted_current`, `Reachable.ended_current`). The current
life never goes back (`Later.current_grows`), so once a life began, the rows and the `ended` row of
every earlier life stay as they were in every later log: a reader of an earlier life reads the same
rows afterwards, and a life the run's end cut stays cut (`Later.earlier_kept`).
-/

namespace Contraagent.Emitted

/-- Whether each row of `rows` names the life it should, when `current` is the current life: a
`began` row a life after the current one, and an `emitted`, `ended` or `asked` row the current
life. -/
def NamedFrom : Option Nat → List EmittedRow → Prop
  | _, [] => True
  | current, .began life _ :: rest => current.all (· < life) = true ∧ NamedFrom (some life) rest
  | current, .emitted life _ _ _ _ :: rest => current = some life ∧ NamedFrom current rest
  | current, .ended life _ :: rest => current = some life ∧ NamedFrom current rest
  | current, .asked life _ _ _ :: rest => current = some life ∧ NamedFrom current rest

theorem namedFrom_append (a b : List EmittedRow) :
    ∀ current, NamedFrom current (a ++ b) ↔ NamedFrom current a ∧ NamedFrom (lifeAfter current a) b := by
  induction a with
  | nil => intro current; simp [NamedFrom, lifeAfter]
  | cons row rest ih =>
    intro current
    cases row <;> simp only [List.cons_append, NamedFrom, lifeAfter, ih, and_assoc]

/-- Every row of the log names the life it should. -/
theorem Reachable.named {capOf : Nat → Option Nat} {log : List EmittedRow} (h : Reachable capOf log) :
    NamedFrom none log := by
  induction h with
  | now => trivial
  | @begin later fingerprint life _ ih =>
    rcases begin_log fingerprint life later with same | ⟨opens, is⟩
    · rw [same]; exact ih
    · rw [is, namedFrom_append]
      exact ⟨ih, by simpa [NamedFrom, begins, currentLife] using opens⟩
  | @emit later carriedFrom attempt session _ ih =>
    rcases emit_log ((currentLife later).bind capOf) attempt session later carriedFrom with same | ⟨into, current, _, _, is⟩
    · rw [same]; exact ih
    · rw [is, namedFrom_append]
      exact ⟨ih, by simpa [NamedFrom, currentLife] using current⟩
  | @finish later _ ih =>
    rcases finish_log later with same | ⟨into, current, _, is⟩
    · rw [same]; exact ih
    · rw [is, namedFrom_append]
      exact ⟨ih, by simpa [NamedFrom, currentLife] using current⟩
  | @ask later attempt session same _ ih =>
    rcases ask_log ((currentLife later).bind capOf) attempt session same later with same' | ⟨into, current, _, _, _, is⟩
    · rw [same']; exact ih
    · rw [is, namedFrom_append]
      exact ⟨ih, by simpa [NamedFrom, currentLife] using current⟩

/-- Under rows that name their lives, the current life never goes back. -/
theorem namedFrom_grows (rows : List EmittedRow) :
    ∀ current, NamedFrom (some current) rows → ∃ now, lifeAfter (some current) rows = some now ∧ current ≤ now := by
  induction rows with
  | nil => intro current _; exact ⟨current, rfl, Nat.le_refl _⟩
  | cons row rest ih =>
    intro current named
    cases row with
    | began life _ =>
      obtain ⟨after, named⟩ := named
      obtain ⟨now, is, past⟩ := ih life named
      simp at after
      exact ⟨now, by simpa [lifeAfter] using is, by omega⟩
    | emitted => exact ih current named.2
    | ended => exact ih current named.2
    | asked => exact ih current named.2

/-- A `began` row names a life after the current life before it: lives begin in the order of their
numbers. -/
theorem Reachable.began_after {capOf : Nat → Option Nat} {log pre post : List EmittedRow} {life : Nat}
    {fingerprint : String} (h : Reachable capOf log) (split : log = pre ++ .began life fingerprint :: post) :
    (currentLife pre).all (· < life) = true := by
  have named := h.named
  rw [split, namedFrom_append] at named
  simpa [NamedFrom, currentLife] using named.2.1

/-- No life begins twice. -/
theorem Reachable.began_once {capOf : Nat → Option Nat} {log pre post : List EmittedRow} {life : Nat}
    {fingerprint : String} (h : Reachable capOf log) (split : log = pre ++ .began life fingerprint :: post)
    (other : String) : EmittedRow.began life other ∉ post := by
  intro again
  obtain ⟨between, after, is⟩ := List.append_of_mem again
  have named := h.named
  rw [split, namedFrom_append] at named
  have tail := named.2.2
  rw [is, namedFrom_append] at tail
  obtain ⟨now, at_, past⟩ := namedFrom_grows between life tail.1
  have second := tail.2
  simp only [NamedFrom, at_, Option.all_some, decide_eq_true_eq] at second
  omega

/-- A begin that is not refused leaves the life it names current: the rows and questions that
follow belong to the life the task's notices log gave. -/
theorem begin_current (fingerprint : String) (life : Nat) (log : List EmittedRow)
    (fits : beginRefused life log = false) : currentLife (begin fingerprint life log) = some life := by
  unfold begin
  cases current : currentLife log with
  | none => simp [begins, current]
  | some now =>
    simp only [beginRefused, current, Option.any_some, decide_eq_false_iff_not, Nat.not_lt] at fits
    by_cases after : now < life
    · simp [begins, current, after]
    · have : now = life := by omega
      subst this
      simp [begins, current]

/-- An `emitted` row names the life of the last `began` row before it. -/
theorem Reachable.emitted_current {capOf : Nat → Option Nat} {log pre post : List EmittedRow}
    {life seq attempt : Nat} {session : String} {carriedFrom : Option Nat}
    (h : Reachable capOf log) (split : log = pre ++ .emitted life seq attempt session carriedFrom :: post) :
    currentLife pre = some life := by
  have named := h.named
  rw [split, namedFrom_append] at named
  simpa [NamedFrom, currentLife] using named.2.1

/-- An `ended` row names the life of the last `began` row before it. -/
theorem Reachable.ended_current {capOf : Nat → Option Nat} {log pre post : List EmittedRow} {life count : Nat}
    (h : Reachable capOf log) (split : log = pre ++ .ended life count :: post) : currentLife pre = some life := by
  have named := h.named
  rw [split, namedFrom_append] at named
  simpa [NamedFrom, currentLife] using named.2.1

/-- The current life never goes back: in every later log, it is the current life or one after it. -/
theorem Later.current_grows {capOf : Nat → Option Nat} {log later : List EmittedRow} (h : Later capOf log later)
    {current : Nat} (at_ : currentLife log = some current) : ∃ now, currentLife later = some now ∧ current ≤ now := by
  induction h with
  | now => exact ⟨current, at_, Nat.le_refl _⟩
  | @begin later fingerprint life _ ih =>
    obtain ⟨now, is, past⟩ := ih
    rcases begin_log fingerprint life later with same | ⟨opens, grown⟩
    · rw [same]; exact ⟨now, is, past⟩
    · simp only [begins, is, Option.all_some, decide_eq_true_eq] at opens
      exact ⟨life, by rw [grown]; simp, by omega⟩
  | @emit later carriedFrom attempt session _ ih =>
    obtain ⟨now, is, past⟩ := ih
    rcases emit_log ((currentLife later).bind capOf) attempt session later carriedFrom with same | ⟨_, _, _, _, grown⟩
    · rw [same]; exact ⟨now, is, past⟩
    · exact ⟨now, by rw [grown]; simpa using is, past⟩
  | @finish later _ ih =>
    obtain ⟨now, is, past⟩ := ih
    rcases finish_log later with same | ⟨_, _, _, grown⟩
    · rw [same]; exact ⟨now, is, past⟩
    · exact ⟨now, by rw [grown]; simpa using is, past⟩
  | @ask later attempt session same _ ih =>
    obtain ⟨now, is, past⟩ := ih
    rcases ask_log ((currentLife later).bind capOf) attempt session same later with same' | ⟨_, _, _, _, _, grown⟩
    · rw [same']; exact ⟨now, is, past⟩
    · exact ⟨now, by rw [grown]; simpa using is, past⟩

/-- Once a life began, the rows and the `ended` row of every earlier life stay as they were, in
every later log: a reader of an earlier life reads the same rows afterwards, and a life the run's
end cut stays cut. -/
theorem Later.earlier_kept {capOf : Nat → Option Nat} {log later : List EmittedRow} (h : Later capOf log later)
    {current life : Nat} (at_ : currentLife log = some current) (earlier : life < current) :
    rowsOf life later = rowsOf life log ∧ endsOf life later = endsOf life log := by
  induction h with
  | now => exact ⟨rfl, rfl⟩
  | @begin later fingerprint life' _ ih =>
    obtain ⟨rows, ends⟩ := ih
    rcases begin_log fingerprint life' later with same | ⟨_, grown⟩
    · rw [same]; exact ⟨rows, ends⟩
    · rw [grown]; exact ⟨by simpa [rowsOf] using rows, by simpa [endsOf] using ends⟩
  | @emit later carriedFrom attempt session reached ih =>
    obtain ⟨rows, ends⟩ := ih
    obtain ⟨now, is, past⟩ := reached.current_grows at_
    rcases emit_log ((currentLife later).bind capOf) attempt session later carriedFrom with same | ⟨into, there, _, _, grown⟩
    · rw [same]; exact ⟨rows, ends⟩
    · rw [is] at there
      cases there
      have apart : now ≠ life := by omega
      rw [grown]
      exact ⟨by simpa [rowsOf, apart] using rows, by simpa [endsOf] using ends⟩
  | @finish later reached ih =>
    obtain ⟨rows, ends⟩ := ih
    obtain ⟨now, is, past⟩ := reached.current_grows at_
    rcases finish_log later with same | ⟨into, there, _, grown⟩
    · rw [same]; exact ⟨rows, ends⟩
    · rw [is] at there
      cases there
      have apart : now ≠ life := by omega
      rw [grown]
      exact ⟨by simpa [rowsOf] using rows, by simpa [endsOf, apart] using ends⟩
  | @ask later attempt session same _ ih =>
    obtain ⟨rows, ends⟩ := ih
    rcases ask_log ((currentLife later).bind capOf) attempt session same later with same' | ⟨_, _, _, _, _, grown⟩
    · rw [same']; exact ⟨rows, ends⟩
    · rw [grown]; exact ⟨by simpa [rowsOf] using rows, by simpa [endsOf] using ends⟩

/-- info: 'Contraagent.Emitted.Reachable.named' depends on axioms: [propext] -/
#guard_msgs in
#print axioms Reachable.named

end Contraagent.Emitted
