import Contraagent.Execution.Run
import Contraagent.Runs.Emitted.Traced

/-!
# The life a task begins

What the run appends as a task starts and begins a life of its emitted rows (`beginRows`), the life
its notices log holds then: a carry of the log's current life when `carries` holds, a begin otherwise.
Either appends to the log (`beginRows_prefix`) and reaches a log that the begins and the emits reach
(`beginRows_reachable`). When the life is after the log's current life, it begins it, current and
not complete, with no question, and leaves every life before it as it was (`beginRows_shape`); when
it is the current life already, it writes nothing, and the life goes on (`beginRows_stays`). A carry happens only when the task's
`on_resume` is `keep` and the log's current life began with the task's fingerprint
(`carries_holds`); a begin carries no row (`beginRows_rows`). The life it begins began with the task's
fingerprint, as its `began` row holds it (`beginRows_fingerprint`), and a log reached that is traced
stays traced (`beginRows_traced`): a carry copies only from a life that began with that fingerprint.
-/

namespace Contraagent

/-- A begin of a life after the log's current one appends its `began` row. -/
theorem Emitted.begin_opens_eq {life : Nat} {log : List EmittedRow} (fingerprint : String)
    (opens : Emitted.begins life log = true) :
    Emitted.begin fingerprint life log = log ++ [.began life fingerprint] := by
  simp [Emitted.begin, opens]

/-- A begin of a life after the log's current one is not refused. -/
theorem Emitted.beginRefused_opens {life : Nat} {log : List EmittedRow} (opens : Emitted.begins life log = true) :
    Emitted.beginRefused life log = false := by
  unfold Emitted.begins at opens
  unfold Emitted.beginRefused
  cases h : Emitted.currentLife log with
  | none => rfl
  | some c =>
    simp only [h, Option.all_some, decide_eq_true_eq] at opens
    simp only [Option.any_some, decide_eq_false_iff_not]
    omega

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

theorem Emitted.carry_prefix (maxEmitted : Option Nat) (fingerprint : String) (life : Nat) (log : List EmittedRow) :
    log <+: Emitted.carry maxEmitted fingerprint life log := by
  by_cases opens : Emitted.begins life log = true
  · rw [Emitted.carry_opens _ _ _ _ opens]
    exact List.IsPrefix.trans (List.prefix_append _ _) (Emitted.copyAll_prefix _ _ _ _)
  · rw [Emitted.carry_stays _ _ _ _ (by simpa using opens)]
    exact List.prefix_refl log

theorem beginRows_prefix (maxEmitted : Option Nat) (task : Task) (life : Nat) (log : List EmittedRow) :
    log <+: beginRows maxEmitted task life log := by
  unfold beginRows
  split
  · exact Emitted.carry_prefix _ _ _ _
  · rcases Emitted.begin_log task.fingerprint life log with same | ⟨_, is⟩
    · rw [same]; exact List.prefix_refl log
    · rw [is]; exact List.prefix_append _ _

/-- A begin of the life the log's current life is already, or of an earlier one, writes nothing: the
life goes on. -/
theorem beginRows_stays (maxEmitted : Option Nat) (task : Task) (life : Nat) (log : List EmittedRow)
    (stays : Emitted.begins life log = false) : beginRows maxEmitted task life log = log := by
  unfold beginRows
  split
  · exact Emitted.carry_stays _ _ _ _ stays
  · simp [Emitted.begin, stays]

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

/-- What the run appends as a task begins a life after the log's current one: a `began` row and
emitted rows, after which the life it began is the current one. -/
theorem beginRows_added (maxEmitted : Option Nat) (task : Task) {life : Nat} {log : List EmittedRow}
    (opens : Emitted.begins life log = true) :
    (∃ more, beginRows maxEmitted task life log = log ++ more
      ∧ ∀ row ∈ more, (∃ life fingerprint, row = .began life fingerprint)
        ∨ ∃ life seq attempt session carriedFrom, row = .emitted life seq attempt session carriedFrom)
      ∧ Emitted.currentLife (beginRows maxEmitted task life log) = some life := by
  have begun : Emitted.currentLife (log ++ [.began life task.fingerprint]) = some life := by
    rw [← Emitted.begin_opens_eq task.fingerprint opens]
    exact Emitted.begin_current _ _ _ (Emitted.beginRefused_opens opens)
  unfold beginRows
  split
  · rw [Emitted.carry_opens _ _ _ _ opens]
    obtain ⟨⟨more, is, only⟩, current⟩ := Emitted.copyAll_added maxEmitted (Emitted.currentLife log) (Emitted.told log)
      (log ++ [.began life task.fingerprint])
    refine ⟨⟨.began life task.fingerprint :: more, by rw [is]; simp, fun r mem => ?_⟩, by rw [current, begun]⟩
    rcases List.mem_cons.mp mem with here | there
    · exact .inl ⟨_, _, here⟩
    · obtain ⟨l, q, a, ss, is⟩ := only r there
      exact .inr ⟨l, q, a, ss, _, is⟩
  · rw [Emitted.begin_opens_eq task.fingerprint opens]
    exact ⟨⟨_, rfl, fun r mem => .inl ⟨_, _, by simpa using mem⟩⟩, begun⟩

/-- After the run begins a life of a task's emitted rows, the log has a current life: the life it
began, or the life that goes on. -/
theorem beginRows_current (maxEmitted : Option Nat) (task : Task) (life : Nat) (log : List EmittedRow) :
    ∃ now, Emitted.currentLife (beginRows maxEmitted task life log) = some now := by
  by_cases opens : Emitted.begins life log = true
  · exact ⟨life, (beginRows_added maxEmitted task opens).2⟩
  · rw [beginRows_stays _ _ _ _ (by simpa using opens)]
    unfold Emitted.begins at opens
    cases is : Emitted.currentLife log with
    | none => rw [is] at opens; simp at opens
    | some now => exact ⟨now, rfl⟩

/-- What the run appends as a task begins its life is a carry or a begin, under the cap of the life it
begins: the log it reaches is one the begins and the emits reach. -/
theorem beginRows_reachable {capOf : Nat → Option Nat} {log : List EmittedRow}
    (h : Emitted.Reachable capOf log) (maxEmitted : Option Nat) (task : Task) (life : Nat)
    (cap : capOf life = maxEmitted) :
    Emitted.Reachable capOf (beginRows maxEmitted task life log) := by
  unfold beginRows
  split
  · exact Emitted.Reachable.carry h maxEmitted task.fingerprint life cap
  · exact .begin _ _ h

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

/-- What the run appends as a task begins a life after the log's current one, in a log reached: the
life, current and not complete, that began with the task's fingerprint and asks no question; every
life before it keeps its rows, every life its end and its questions. -/
theorem beginRows_shape {capOf : Nat → Option Nat} {log : List EmittedRow}
    (h : Emitted.Reachable capOf log) (maxEmitted : Option Nat) (task : Task) {life : Nat}
    (opens : Emitted.begins life log = true) :
    Emitted.currentLife (beginRows maxEmitted task life log) = some life
      ∧ Emitted.complete life (beginRows maxEmitted task life log) = false
      ∧ Emitted.beganWith (beginRows maxEmitted task life log) = some task.fingerprint
      ∧ (∀ earlier, earlier < life →
          Emitted.rowsOf earlier (beginRows maxEmitted task life log) = Emitted.rowsOf earlier log)
      ∧ (∀ other, Emitted.endsOf other (beginRows maxEmitted task life log) = Emitted.endsOf other log)
      ∧ (∀ other, Emitted.asksOf other (beginRows maxEmitted task life log) = Emitted.asksOf other log)
      ∧ Emitted.asksOf life (beginRows maxEmitted task life log) = [] := by
  obtain ⟨_, noEnds, noAsks⟩ := h.after_empty opens
  unfold beginRows
  split
  · obtain ⟨c, running⟩ := Emitted.carry_current h maxEmitted task.fingerprint opens
    obtain ⟨rows, ends, asks, none_⟩ := Emitted.carry_kept h maxEmitted task.fingerprint opens
    exact ⟨c, running, Emitted.carry_beganWith _ _ _ _ opens, rows, ends, asks, none_⟩
  · rw [Emitted.begin_opens_eq task.fingerprint opens]
    refine ⟨?_, ?_, ?_, fun earlier _ => ?_, fun other => ?_, fun other => ?_, ?_⟩
    · rw [← Emitted.begin_opens_eq task.fingerprint opens]
      exact Emitted.begin_current _ _ _ (Emitted.beginRefused_opens opens)
    · simp [Emitted.complete, Emitted.endsOf_append, Emitted.endsOf, noEnds]
    · simp [Emitted.beganWith, Emitted.fingerprintAfter_append, Emitted.fingerprintAfter]
    · simp [Emitted.rowsOf_append, Emitted.rowsOf]
    · simp [Emitted.endsOf_append, Emitted.endsOf]
    · simp [Emitted.asksOf_append, Emitted.asksOf]
    · simp [Emitted.asksOf_append, Emitted.asksOf, noAsks]

/-- The rows of the life the run begins after the log's current one: the rows a carry copies, when
it carries; none otherwise. -/
theorem beginRows_rows {capOf : Nat → Option Nat} {log : List EmittedRow}
    (h : Emitted.Reachable capOf log) (maxEmitted : Option Nat) (task : Task) {life : Nat}
    (opens : Emitted.begins life log = true) :
    Emitted.rowsOf life (beginRows maxEmitted task life log)
      = if carries task log then
          (Emitted.told log).take (Emitted.carryCount maxEmitted (Emitted.told log).length)
        else [] := by
  obtain ⟨noRows, _, _⟩ := h.after_empty opens
  unfold beginRows
  split
  · exact Emitted.carry_rows h maxEmitted task.fingerprint opens
  · rw [Emitted.begin_opens_eq task.fingerprint opens]
    simp [Emitted.rowsOf_append, Emitted.rowsOf, noRows]

/-- The life the run begins after the log's current one began with the task's fingerprint. -/
theorem beginRows_fingerprint {capOf : Nat → Option Nat} {log : List EmittedRow}
    (h : Emitted.Reachable capOf log) (maxEmitted : Option Nat) (task : Task) {life : Nat}
    (opens : Emitted.begins life log = true) :
    Emitted.fingerprintOf life (beginRows maxEmitted task life log) = some task.fingerprint := by
  have begun : Emitted.fingerprintOf life (log ++ [.began life task.fingerprint]) = some task.fingerprint := by
    rw [Emitted.fingerprintOf_append, h.fingerprintOf_after opens]
    simp [Emitted.fingerprintOf]
  unfold beginRows
  split
  · rw [Emitted.carry_opens _ _ _ _ opens]
    obtain ⟨more, is⟩ := Emitted.copyAll_prefix maxEmitted (Emitted.currentLife log) (Emitted.told log)
      (log ++ [.began life task.fingerprint])
    rw [← is]
    exact Emitted.fingerprintOf_kept more begun
  · rw [Emitted.begin_opens_eq task.fingerprint opens]
    exact begun

/-- What the run appends as a task begins its life keeps a log reached traced. -/
theorem beginRows_traced {capOf : Nat → Option Nat} {log : List EmittedRow}
    (h : Emitted.Reachable capOf log) (t : Emitted.Traced log) (maxEmitted : Option Nat)
    (task : Task) (life : Nat) : Emitted.Traced (beginRows maxEmitted task life log) := by
  unfold beginRows
  split
  · rename_i holds
    exact t.carry h maxEmitted task.fingerprint life (carries_holds holds).2
  · exact t.begin task.fingerprint life

/-- info: 'Contraagent.beginRows_shape' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms beginRows_shape

end Contraagent
