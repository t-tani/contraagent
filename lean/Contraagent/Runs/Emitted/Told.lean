import Contraagent.Runs.Emitted.Numbered

/-!
# A new session is told the rows of its life

Of the description of a task's emitted rows, in every log they reach (`Reachable`): what
the runner tells a new session of the task as it starts (`told`), a fresh hop or attempt,
which holds none of what the sessions before it did.

A session is told the rows of the current life (`told_current`), numbered 0, 1, …, n − 1
in the order it is told them (`Reachable.told_numbered`). Each row numbered `k` there is
the row of an emit into that life that answered `k` before the session started
(`Reachable.told_answered`), and every row an emit wrote into the life before the session
started is the row numbered by the emit's answer (`Later.told_emitted`): a session is told
every row of its life emitted before it started, each once, in the order of their numbers.
What one session was told is the first rows of what a later session of the same life is
told (`Later.told_prefix`), so no session is told less than a session before it.
-/

namespace Contraagent.Emitted

/-- A session is told the rows of the current life, in the order of the log. -/
theorem told_current (log : List EmittedRow) (life : Nat) (current : currentLife log = some life) :
    told log = rowsOf life log := by
  simp [told, current]

/-- The rows a session is told are numbered 0, 1, …, n − 1 in the order it is told them. -/
theorem Reachable.told_numbered {capOf askCapOf : Nat → Option Nat} {log : List EmittedRow} (h : Reachable capOf askCapOf log) :
    (told log).map (·.1) = List.range (told log).length := by
  cases current : currentLife log with
  | none => simp [told, current]
  | some life =>
    rw [told_current log life current]
    exact h.seq_numbered life

/-- Each row of a life, at the place `k` in the order of the log, is the row of an emit into
that life that answered `k`: the emit was made at a log reached before (`before`), whose
current life was that life, and the log was reached after it. -/
theorem Reachable.rows_answered {capOf askCapOf : Nat → Option Nat} {log : List EmittedRow} (h : Reachable capOf askCapOf log)
    (life : Nat) :
    ∀ (k seq attempt : Nat) (session : String), (rowsOf life log)[k]? = some (seq, attempt, session) →
      seq = k ∧ ∃ before carriedFrom, Reachable capOf askCapOf before ∧ currentLife before = some life
        ∧ (Emitted.emit ((currentLife before).bind capOf) attempt session before carriedFrom).2 = .ok k
        ∧ Later capOf askCapOf (Emitted.emit ((currentLife before).bind capOf) attempt session before carriedFrom).1 log := by
  induction h with
  | now => intro k seq attempt session at_; simp [rowsOf] at at_
  | @begin later _ _ ih =>
    intro k seq attempt session at_
    rw [show rowsOf life (Emitted.begin _ later).1 = rowsOf life later by simp [Emitted.begin, rowsOf]] at at_
    obtain ⟨numbered, before, from_, reached, current, answered, after⟩ := ih k seq attempt session at_
    exact ⟨numbered, before, from_, reached, current, answered, .begin _ after⟩
  | @emit later carriedFrom attempt' session' prior ih =>
    intro k seq attempt session at_
    rcases emit_log ((currentLife later).bind capOf) attempt' session' later carriedFrom with same | ⟨into, current, _, _, is⟩
    · rw [same] at at_
      obtain ⟨numbered, before, from_, reached, current, answered, after⟩ := ih k seq attempt session at_
      exact ⟨numbered, before, from_, reached, current, answered, .emit attempt' session' after⟩
    · have grown := is
      rw [is] at at_
      simp only [rowsOf_append, rowsOf, List.append_nil] at at_
      by_cases within : k < (rowsOf life later).length
      · rw [List.getElem?_append_left within] at at_
        obtain ⟨numbered, before, from_, reached, current, answered, after⟩ := ih k seq attempt session at_
        exact ⟨numbered, before, from_, reached, current, answered, .emit attempt' session' after⟩
      · rw [List.getElem?_append_right (by omega)] at at_
        by_cases same : into = life
        · subst same
          simp only [ite_true] at at_
          have place : k - (rowsOf into later).length = 0 := by
            cases rest : k - (rowsOf into later).length with
            | zero => rfl
            | succ _ => simp [rest] at at_
          rw [place] at at_
          simp only [List.getElem?_cons_zero, Option.some.injEq, Prod.mk.injEq] at at_
          obtain ⟨numbered, made, said⟩ := at_
          subst made said
          have k_is : k = (rowsOf into later).length := by omega
          refine ⟨by omega, later, carriedFrom, prior, current, ?_, .now⟩
          rw [grown, k_is]
        · simp [same] at at_
  | @finish later _ ih =>
    intro k seq attempt session at_
    rcases finish_log later with same | ⟨_, _, _, is⟩
    · rw [same] at at_
      obtain ⟨numbered, before, from_, reached, current, answered, after⟩ := ih k seq attempt session at_
      exact ⟨numbered, before, from_, reached, current, answered, .finish after⟩
    · rw [is] at at_
      simp only [rowsOf_append, rowsOf, List.append_nil] at at_
      obtain ⟨numbered, before, from_, reached, current, answered, after⟩ := ih k seq attempt session at_
      exact ⟨numbered, before, from_, reached, current, answered, .finish after⟩
  | @ask later attempt' session' same _ ih =>
    intro k seq attempt session at_
    rcases ask_log ((currentLife later).bind askCapOf) attempt' session' same later with same' | ⟨_, _, _, _, _, is⟩
    · rw [same'] at at_
      obtain ⟨numbered, before, from_, reached, current, answered, after⟩ := ih k seq attempt session at_
      exact ⟨numbered, before, from_, reached, current, answered, .ask attempt' session' same after⟩
    · rw [is] at at_
      simp only [rowsOf_append, rowsOf, List.append_nil] at at_
      obtain ⟨numbered, before, from_, reached, current, answered, after⟩ := ih k seq attempt session at_
      exact ⟨numbered, before, from_, reached, current, answered, .ask attempt' session' same after⟩

/-- Each row a session is told, numbered `k`, is the row of an emit into its life that
answered `k` before the session started. -/
theorem Reachable.told_answered {capOf askCapOf : Nat → Option Nat} {log : List EmittedRow} (h : Reachable capOf askCapOf log)
    {life k seq attempt : Nat} {session : String} (current : currentLife log = some life)
    (at_ : (told log)[k]? = some (seq, attempt, session)) :
    seq = k ∧ ∃ before carriedFrom, Reachable capOf askCapOf before ∧ currentLife before = some life
      ∧ (Emitted.emit ((currentLife before).bind capOf) attempt session before carriedFrom).2 = .ok k
      ∧ Later capOf askCapOf (Emitted.emit ((currentLife before).bind capOf) attempt session before carriedFrom).1 log := by
  rw [told_current log life current] at at_
  exact h.rows_answered life k seq attempt session at_

/-- A session is told every row emitted into its life before it started: the row of an
emit that answered `k` is the row numbered `k` that it is told. -/
theorem Later.told_emitted {capOf askCapOf : Nat → Option Nat} {before log : List EmittedRow} {maxEmitted : Option Nat}
    {attempt : Nat} {session : String} {k life : Nat}
    (answered : (Emitted.emit maxEmitted attempt session before).2 = .ok k) (into : currentLife before = some life)
    (h : Later capOf askCapOf (Emitted.emit maxEmitted attempt session before).1 log) (current : currentLife log = some life) :
    (told log)[k]? = some (k, attempt, session) := by
  rw [told_current log life current]
  exact h.numbered answered into

/-- What one session was told is the first rows of what a later session of the same life is
told. -/
theorem Later.told_prefix {capOf askCapOf : Nat → Option Nat} {log later : List EmittedRow} (h : Later capOf askCapOf log later)
    {life : Nat} (current : currentLife log = some life) (still : currentLife later = some life) :
    told log <+: told later := by
  rw [told_current log life current, told_current later life still]
  exact h.rows_prefix life

/-- info: 'Contraagent.Emitted.Reachable.told_answered' depends on axioms: [propext, Quot.sound] -/
#guard_msgs in
#print axioms Reachable.told_answered

end Contraagent.Emitted
