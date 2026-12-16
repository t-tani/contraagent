import Contraagent.Runs.Emitted.Numbered

/-!
# Each row names its life

Of the description of a task's emitted rows, in every log they reach (`Reachable`).

Every row of the log names the life it should (`Reachable.named`). A `began` row names the
next life, numbered by the `began` rows before it (`Reachable.began_next`), so no life
begins twice (`Reachable.began_once`). An `emitted` or an `ended` row names the life of the
last `began` row before it (`Reachable.emitted_current`, `Reachable.ended_current`). A new
life leaves the rows and the `ended` row of every earlier life as they were, in every later
log: a reader of an earlier life reads the same rows afterwards, and a life the run's end
cut stays cut (`Later.earlier_kept`).
-/

namespace Contraagent.Emitted

/-- Whether each row of `rows` names the life it should, when `begun` lives began before
them and `current` is the current life: a `began` row the next life, numbered by the lives
that began before it, and an `emitted` or `ended` row the current life. -/
def NamedFrom : Nat → Option Nat → List EmittedRow → Prop
  | _, _, [] => True
  | begun, _, .began life _ :: rest => life = begun ∧ NamedFrom (begun + 1) (some life) rest
  | begun, current, .emitted life _ _ _ _ :: rest => current = some life ∧ NamedFrom begun current rest
  | begun, current, .ended life _ :: rest => current = some life ∧ NamedFrom begun current rest
  | begun, current, .asked life _ _ _ :: rest => current = some life ∧ NamedFrom begun current rest

theorem namedFrom_append (a b : List EmittedRow) :
    ∀ begun current, NamedFrom begun current (a ++ b)
      ↔ NamedFrom begun current a ∧ NamedFrom (begun + lives a) (lifeAfter current a) b := by
  induction a with
  | nil => intro begun current; simp [NamedFrom, lives, lifeAfter]
  | cons row rest ih =>
    intro begun current
    cases row with
    | began life _ =>
      have next : begun + (lives rest + 1) = begun + 1 + lives rest := by omega
      simp only [List.cons_append, NamedFrom, lives, lifeAfter, ih, next, and_assoc]
    | emitted => simp only [List.cons_append, NamedFrom, lives, lifeAfter, ih, and_assoc]
    | ended => simp only [List.cons_append, NamedFrom, lives, lifeAfter, ih, and_assoc]
    | asked => simp only [List.cons_append, NamedFrom, lives, lifeAfter, ih, and_assoc]

/-- Every row of the log names the life it should. -/
theorem Reachable.named {capOf askCapOf : Nat → Option Nat} {log : List EmittedRow} (h : Reachable capOf askCapOf log) :
    NamedFrom 0 none log := by
  induction h with
  | now => trivial
  | @begin later _ _ ih =>
    rw [Emitted.begin, namedFrom_append]
    exact ⟨ih, by simp [NamedFrom]⟩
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
    rcases ask_log ((currentLife later).bind askCapOf) attempt session same later with same' | ⟨into, current, _, _, _, is⟩
    · rw [same']; exact ih
    · rw [is, namedFrom_append]
      exact ⟨ih, by simpa [NamedFrom, currentLife] using current⟩

/-- A `began` row names the next life: lives are numbered 0, 1, … in the order they began. -/
theorem Reachable.began_next {capOf askCapOf : Nat → Option Nat} {log pre post : List EmittedRow} {life : Nat}
    {fingerprint : String} (h : Reachable capOf askCapOf log) (split : log = pre ++ .began life fingerprint :: post) :
    life = lives pre := by
  have named := h.named
  rw [split, namedFrom_append] at named
  simpa [NamedFrom] using named.2.1

/-- No life begins twice. -/
theorem Reachable.began_once {capOf askCapOf : Nat → Option Nat} {log pre post : List EmittedRow} {life : Nat}
    {fingerprint : String} (h : Reachable capOf askCapOf log) (split : log = pre ++ .began life fingerprint :: post)
    (other : String) : EmittedRow.began life other ∉ post := by
  intro again
  obtain ⟨between, after, is⟩ := List.append_of_mem again
  have first := h.began_next split
  have second := h.began_next (pre := pre ++ .began life fingerprint :: between) (post := after) (life := life)
    (fingerprint := other) (by rw [split, is]; simp)
  simp [lives] at second
  omega

/-- An `emitted` row names the life of the last `began` row before it. -/
theorem Reachable.emitted_current {capOf askCapOf : Nat → Option Nat} {log pre post : List EmittedRow}
    {life seq attempt : Nat} {session : String} {carriedFrom : Option Nat}
    (h : Reachable capOf askCapOf log) (split : log = pre ++ .emitted life seq attempt session carriedFrom :: post) :
    currentLife pre = some life := by
  have named := h.named
  rw [split, namedFrom_append] at named
  simpa [NamedFrom, currentLife] using named.2.1

/-- An `ended` row names the life of the last `began` row before it. -/
theorem Reachable.ended_current {capOf askCapOf : Nat → Option Nat} {log pre post : List EmittedRow} {life count : Nat}
    (h : Reachable capOf askCapOf log) (split : log = pre ++ .ended life count :: post) : currentLife pre = some life := by
  have named := h.named
  rw [split, namedFrom_append] at named
  simpa [NamedFrom, currentLife] using named.2.1

/-- A new life leaves the rows and the `ended` row of every earlier life as they were, in
every later log: a reader of an earlier life reads the same rows afterwards, and a life the
run's end cut stays cut. -/
theorem Later.earlier_kept {capOf askCapOf : Nat → Option Nat} {log later : List EmittedRow} {fingerprint : String}
    (h : Later capOf askCapOf (Emitted.begin fingerprint log).1 later) (life : Nat)
    (earlier : life < (Emitted.begin fingerprint log).2) :
    rowsOf life later = rowsOf life log ∧ endsOf life later = endsOf life log := by
  simp only [Emitted.begin] at earlier h
  suffices kept : (∃ current, currentLife later = some current ∧ lives log ≤ current) ∧ lives log < lives later
      ∧ rowsOf life later = rowsOf life log ∧ endsOf life later = endsOf life log from kept.2.2
  induction h with
  | now => exact ⟨⟨lives log, by simp⟩, by simp [lives], by simp [rowsOf], by simp [endsOf]⟩
  | @begin later _ _ ih =>
    obtain ⟨_, more, rows, ends⟩ := ih
    refine ⟨⟨lives later, by simp [Emitted.begin], by omega⟩, by simp [Emitted.begin, lives]; omega, ?_, ?_⟩
    · simpa [Emitted.begin, rowsOf] using rows
    · simpa [Emitted.begin, endsOf] using ends
  | @emit later carriedFrom attempt session _ ih =>
    obtain ⟨⟨current, at_, past⟩, more, rows, ends⟩ := ih
    rcases emit_log ((currentLife later).bind capOf) attempt session later carriedFrom with same | ⟨into, now, _, _, is⟩
    · rw [same]; exact ⟨⟨current, at_, past⟩, more, rows, ends⟩
    · rw [at_] at now
      cases now
      have apart : current ≠ life := by omega
      rw [is]
      refine ⟨⟨current, by simpa using at_, past⟩, by simpa [lives] using more, ?_, ?_⟩
      · simpa [rowsOf, apart] using rows
      · simpa [endsOf] using ends
  | @finish later _ ih =>
    obtain ⟨⟨current, at_, past⟩, more, rows, ends⟩ := ih
    rcases finish_log later with same | ⟨into, now, _, is⟩
    · rw [same]; exact ⟨⟨current, at_, past⟩, more, rows, ends⟩
    · rw [at_] at now
      cases now
      have apart : current ≠ life := by omega
      rw [is]
      refine ⟨⟨current, by simpa using at_, past⟩, by simpa [lives] using more, ?_, ?_⟩
      · simpa [rowsOf] using rows
      · simpa [endsOf, apart] using ends
  | @ask later attempt session same _ ih =>
    obtain ⟨⟨current, at_, past⟩, more, rows, ends⟩ := ih
    rcases ask_log ((currentLife later).bind askCapOf) attempt session same later with same' | ⟨into, now, _, _, _, is⟩
    · rw [same']; exact ⟨⟨current, at_, past⟩, more, rows, ends⟩
    · rw [is]
      refine ⟨⟨current, by simpa using at_, past⟩, by simpa [lives] using more, ?_, ?_⟩
      · simpa [rowsOf] using rows
      · simpa [endsOf] using ends

/-- info: 'Contraagent.Emitted.Reachable.named' depends on axioms: [propext, Quot.sound] -/
#guard_msgs in
#print axioms Reachable.named

end Contraagent.Emitted
