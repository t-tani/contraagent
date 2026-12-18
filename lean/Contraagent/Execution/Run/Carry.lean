import Contraagent.Execution.Run
import Contraagent.Runs.Emitted.Traced

/-!
# The life a task begins

What the run appends as a task starts and begins a life of its emitted rows (`beginRows`): a carry of
the log's current life when `carries` holds, a begin otherwise. Either appends to the log
(`beginRows_prefix`), reaches a log that the begins and the emits reach (`beginRows_reachable`), and
begins a life numbered by the lives before it, current and not complete, with no question, that
leaves every life before it as it was (`beginRows_shape`). A carry happens only when the task's
`on_resume` is `keep` and the log's current life began with the task's fingerprint
(`carries_holds`); a begin carries no row (`beginRows_rows`). The life it begins began with the task's
fingerprint, as its `began` row holds it (`beginRows_fingerprint`), and a log reached that is traced
stays traced (`beginRows_traced`): a carry copies only from a life that began with that fingerprint.
-/

namespace Contraagent

theorem Emitted.copyAll_prefix (maxEmitted carriedFrom : Option Nat) (rows : List (Nat × Nat × String)) :
    ∀ log : List EmittedRow, log <+: Emitted.copyAll maxEmitted carriedFrom rows log := by
  induction rows with
  | nil => intro log; exact List.prefix_refl log
  | cons row rest ih =>
    intro log
    simp only [Emitted.copyAll, List.foldl_cons]
    refine List.IsPrefix.trans ?_ (ih _)
    rcases Emitted.emit_log maxEmitted row.2.1 row.2.2 log carriedFrom with same | ⟨_, _, _, _, is⟩
    · rw [same]; exact List.prefix_refl log
    · rw [is]; exact List.prefix_append _ _

theorem Emitted.carry_prefix (maxEmitted : Option Nat) (fingerprint : String) (log : List EmittedRow) :
    log <+: (Emitted.carry maxEmitted fingerprint log).1 := by
  rw [Emitted.carry_eq]
  exact List.IsPrefix.trans (List.prefix_append _ _) (Emitted.copyAll_prefix _ _ _ _)

theorem beginRows_prefix (maxEmitted : Option Nat) (task : Task) (log : List EmittedRow) :
    log <+: beginRows maxEmitted task log := by
  unfold beginRows
  split
  · exact Emitted.carry_prefix _ _ _
  · exact List.prefix_append _ _

/-- The copies of a carry append emitted rows only, and keep the current life. -/
theorem Emitted.copyAll_added (maxEmitted carriedFrom : Option Nat) (rows : List (Nat × Nat × String)) :
    ∀ log : List EmittedRow, (∃ more, Emitted.copyAll maxEmitted carriedFrom rows log = log ++ more
      ∧ ∀ row ∈ more, ∃ life seq attempt session, row = .emitted life seq attempt session carriedFrom)
      ∧ Emitted.currentLife (Emitted.copyAll maxEmitted carriedFrom rows log) = Emitted.currentLife log := by
  induction rows with
  | nil => intro log; exact ⟨⟨[], by simp [Emitted.copyAll], fun _ mem => nomatch mem⟩, rfl⟩
  | cons row rest ih =>
    intro log
    simp only [Emitted.copyAll, List.foldl_cons]
    obtain ⟨⟨more, is, only⟩, current⟩ := ih (Emitted.emit maxEmitted row.2.1 row.2.2 log carriedFrom).1
    have shown : rest.foldl (fun acc row => (Emitted.emit maxEmitted row.2.1 row.2.2 acc carriedFrom).1)
        (Emitted.emit maxEmitted row.2.1 row.2.2 log carriedFrom).1
        = Emitted.copyAll maxEmitted carriedFrom rest (Emitted.emit maxEmitted row.2.1 row.2.2 log carriedFrom).1 := rfl
    rw [shown]
    rcases Emitted.emit_log maxEmitted row.2.1 row.2.2 log carriedFrom with same | ⟨life, _, _, _, step⟩
    · rw [same] at is current ⊢
      exact ⟨⟨more, is, only⟩, current⟩
    · rw [step] at is current ⊢
      refine ⟨⟨.emitted life (Emitted.rowsOf life log).length row.2.1 row.2.2 carriedFrom :: more, by rw [is]; simp,
        fun r mem => ?_⟩, by rw [current]; simp⟩
      rcases List.mem_cons.mp mem with here | there
      · exact ⟨_, _, _, _, here⟩
      · exact only r there

/-- What the run appends as a task begins its life: a `began` row and emitted rows, after which the
life it began is the current one. -/
theorem beginRows_added (maxEmitted : Option Nat) (task : Task) (log : List EmittedRow) :
    (∃ more, beginRows maxEmitted task log = log ++ more
      ∧ ∀ row ∈ more, (∃ life fingerprint, row = .began life fingerprint)
        ∨ ∃ life seq attempt session carriedFrom, row = .emitted life seq attempt session carriedFrom)
      ∧ Emitted.currentLife (beginRows maxEmitted task log) = some (Emitted.lives log) := by
  unfold beginRows
  split
  · rw [Emitted.carry_eq]
    obtain ⟨⟨more, is, only⟩, current⟩ := Emitted.copyAll_added maxEmitted (Emitted.currentLife log) (Emitted.told log)
      (Emitted.begin task.fingerprint log).1
    refine ⟨⟨.began (Emitted.lives log) task.fingerprint :: more, by simp only; rw [is]; simp [Emitted.begin],
      fun r mem => ?_⟩, by
      simp only; rw [current]; simp [Emitted.begin]⟩
    rcases List.mem_cons.mp mem with here | there
    · exact .inl ⟨_, _, here⟩
    · obtain ⟨l, q, a, ss, is⟩ := only r there
      exact .inr ⟨l, q, a, ss, _, is⟩
  · exact ⟨⟨_, rfl, fun r mem => .inl ⟨_, _, by simpa using mem⟩⟩, by simp [Emitted.begin]⟩

/-- What the run appends as a task begins its life is a carry or a begin, under the cap of the life it
begins: the log it reaches is one the begins and the emits reach. -/
theorem beginRows_reachable {capOf askCapOf : Nat → Option Nat} {log : List EmittedRow}
    (h : Emitted.Reachable capOf askCapOf log) (maxEmitted : Option Nat) (task : Task)
    (cap : capOf (Emitted.lives log) = maxEmitted) :
    Emitted.Reachable capOf askCapOf (beginRows maxEmitted task log) := by
  unfold beginRows
  split
  · exact Emitted.Reachable.carry h maxEmitted task.fingerprint cap
  · exact .begin _ h

/-- A carry happens only when the task's `on_resume` is `keep` and the log's current life began with
the fingerprint the task starts with. -/
theorem carries_holds {task : Task} {log : List EmittedRow} (holds : carries task log = true) :
    task.onResume = .keep ∧ Emitted.beganWith log = some task.fingerprint := by
  unfold carries at holds
  simp only [Bool.and_eq_true, beq_iff_eq] at holds
  exact holds

/-- A task whose `on_resume` is `keep` carries the log's current life when that life began with
the fingerprint the task starts with. -/
theorem carries_of_keep {task : Task} {log : List EmittedRow} (keep : task.onResume = .keep)
    (began : Emitted.beganWith log = some task.fingerprint) : carries task log = true := by
  simp [carries, keep, began]

/-- A task whose `on_resume` is not `keep` never carries. -/
theorem carries_not_keep {task : Task} {log : List EmittedRow} (other : task.onResume ≠ .keep) :
    carries task log = false := by
  simp [carries, other]

/-- What the run appends as a task begins its life, in a log reached: a life numbered by the lives
before it, current and not complete, that began with the task's fingerprint and asks no question;
every life before it keeps its rows, every life its end and its questions. -/
theorem beginRows_shape {capOf askCapOf : Nat → Option Nat} {log : List EmittedRow}
    (h : Emitted.Reachable capOf askCapOf log) (maxEmitted : Option Nat) (task : Task) :
    Emitted.currentLife (beginRows maxEmitted task log) = some (Emitted.lives log)
      ∧ Emitted.lives (beginRows maxEmitted task log) = Emitted.lives log + 1
      ∧ Emitted.complete (Emitted.lives log) (beginRows maxEmitted task log) = false
      ∧ Emitted.beganWith (beginRows maxEmitted task log) = some task.fingerprint
      ∧ (∀ life, life < Emitted.lives log →
          Emitted.rowsOf life (beginRows maxEmitted task log) = Emitted.rowsOf life log)
      ∧ (∀ life, Emitted.endsOf life (beginRows maxEmitted task log) = Emitted.endsOf life log)
      ∧ (∀ life, Emitted.asksOf life (beginRows maxEmitted task log) = Emitted.asksOf life log)
      ∧ Emitted.asksOf (Emitted.lives log) (beginRows maxEmitted task log) = [] := by
  obtain ⟨_, noEnds, noAsks⟩ := h.next_empty
  unfold beginRows
  split
  · obtain ⟨c, l, running⟩ := Emitted.carry_current h maxEmitted task.fingerprint
    obtain ⟨rows, ends, asks, none_⟩ := Emitted.carry_kept h maxEmitted task.fingerprint
    exact ⟨c, l, running, Emitted.carry_beganWith _ _ _, rows, ends, asks, none_⟩
  · refine ⟨by simp [Emitted.begin], by simp [Emitted.begin, Emitted.lives], ?_, ?_, fun life _ => ?_, fun life => ?_,
      fun life => ?_, ?_⟩
    · simp [Emitted.begin, Emitted.complete, Emitted.endsOf, noEnds]
    · simp [Emitted.begin, Emitted.beganWith, Emitted.fingerprintAfter_append, Emitted.fingerprintAfter]
    · simp [Emitted.begin, Emitted.rowsOf]
    · simp [Emitted.begin, Emitted.endsOf]
    · simp [Emitted.begin, Emitted.asksOf]
    · simp [Emitted.begin, Emitted.asksOf, noAsks]

/-- The rows of the life the run begins: the rows a carry copies, when it carries; none otherwise. -/
theorem beginRows_rows {capOf askCapOf : Nat → Option Nat} {log : List EmittedRow}
    (h : Emitted.Reachable capOf askCapOf log) (maxEmitted : Option Nat) (task : Task) :
    Emitted.rowsOf (Emitted.lives log) (beginRows maxEmitted task log)
      = if carries task log then
          (Emitted.told log).take (Emitted.carryCount maxEmitted (Emitted.told log).length)
        else [] := by
  obtain ⟨noRows, _, _⟩ := h.next_empty
  unfold beginRows
  split
  · exact Emitted.carry_rows h maxEmitted task.fingerprint
  · simp [Emitted.begin, Emitted.rowsOf, noRows]

/-- The life the run begins, numbered by the lives before it, began with the task's fingerprint. -/
theorem beginRows_fingerprint {capOf askCapOf : Nat → Option Nat} {log : List EmittedRow}
    (h : Emitted.Reachable capOf askCapOf log) (maxEmitted : Option Nat) (task : Task) :
    Emitted.fingerprintOf (Emitted.lives log) (beginRows maxEmitted task log) = some task.fingerprint := by
  have begun : Emitted.fingerprintOf (Emitted.lives log) (Emitted.begin task.fingerprint log).1
      = some task.fingerprint := by
    simp only [Emitted.begin]
    rw [Emitted.fingerprintOf_append, h.fingerprintOf_next]
    simp [Emitted.fingerprintOf]
  unfold beginRows
  split
  · rw [Emitted.carry_eq]
    obtain ⟨more, is⟩ := Emitted.copyAll_prefix maxEmitted (Emitted.currentLife log) (Emitted.told log)
      (Emitted.begin task.fingerprint log).1
    simp only
    rw [← is]
    exact Emitted.fingerprintOf_kept more begun
  · exact begun

/-- What the run appends as a task begins its life keeps a log reached traced. -/
theorem beginRows_traced {capOf askCapOf : Nat → Option Nat} {log : List EmittedRow}
    (h : Emitted.Reachable capOf askCapOf log) (t : Emitted.Traced log) (maxEmitted : Option Nat)
    (task : Task) : Emitted.Traced (beginRows maxEmitted task log) := by
  unfold beginRows
  split
  · rename_i holds
    exact t.carry h maxEmitted task.fingerprint (carries_holds holds).2
  · exact t.begin task.fingerprint

/-- info: 'Contraagent.beginRows_shape' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms beginRows_shape

end Contraagent
