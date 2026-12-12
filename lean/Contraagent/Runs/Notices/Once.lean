import Contraagent.Runs.Notices

/-!
# Each session is handed each notice once, in order

Of the description of a task's notices, in every log they reach (`Reachable`): from no log,
by any sends, takes and closes, in any order and from any sessions, so also by hooks that
run at once and a sender that races them. Each takes its turn under the key's lock.

The notices handed to a session are the first ones sent, in the order they were sent
(`Reachable.handed_prefix`): none is handed to one session twice (`Reachable.handed_nodup`),
and none is passed over for a later one. A session that takes holds every notice sent
before (`Reachable.take_all`), so a fresh hop or attempt is handed, as its first round
begins, the notices the sessions before it were handed (`Reachable.start_holds`). Once the
task ended, no notice is sent or handed (`send_closed`, `take_closed`). Notices keep the
agent working, when it would stop, at most once for each notice sent
(`Reachable.final_bounded`).
-/

namespace Contraagent.Notices

/-- The logs a task's notices reach: from no log, by any sends, takes and closes, in any
order and from any sessions. -/
inductive Reachable : List NoticeRow → Prop
  | empty : Reachable []
  | send (log : List NoticeRow) (text : String) : Reachable log → Reachable (send text log).1
  | take (log : List NoticeRow) (session : String) (point : NoticePoint) :
      Reachable log → Reachable (take session point log).1
  | close (log : List NoticeRow) : Reachable log → Reachable (close log)

/-- The rows that handed `session` a notice, at any point. -/
def rows (session : String) : List NoticeRow → Nat
  | [] => 0
  | .handed s _ _ :: rest => (if s == session then 1 else 0) + rows session rest
  | _ :: rest => rows session rest

@[simp] theorem sentCount_append (a b : List NoticeRow) : sentCount (a ++ b) = sentCount a + sentCount b := by
  induction a with
  | nil => simp [sentCount]
  | cons row rest ih => cases row <;> simp [sentCount, ih] <;> omega

@[simp] theorem handedTo_append (session : String) (a b : List NoticeRow) :
    handedTo session (a ++ b) = handedTo session a ++ handedTo session b := by
  induction a with
  | nil => simp [handedTo]
  | cons row rest ih => cases row <;> simp [handedTo, ih]

@[simp] theorem rows_append (session : String) (a b : List NoticeRow) :
    rows session (a ++ b) = rows session a + rows session b := by
  induction a with
  | nil => simp [rows]
  | cons row rest ih => cases row <;> simp [rows, ih] <;> omega

@[simp] theorem handings_append (session : String) (point : NoticePoint) (a b : List NoticeRow) :
    handings session point (a ++ b) = handings session point a + handings session point b := by
  induction a with
  | nil => simp [handings]
  | cons row rest ih => cases row <;> simp [handings, ih] <;> omega

theorem handings_le_rows (session : String) (point : NoticePoint) (log : List NoticeRow) :
    handings session point log ≤ rows session log := by
  induction log with
  | nil => simp [handings, rows]
  | cons row rest ih =>
    cases row with
    | handed s p numbers =>
      simp only [handings, rows]
      by_cases same : s = session <;> by_cases at_ : p = point <;> simp [same, at_] <;> omega
    | sent => simpa [handings, rows] using ih
    | closed => simpa [handings, rows] using ih

/-- The numbers from `k` up to `n` are those below `n` that are not below `k`. -/
theorem range_filter_not_below (k n : Nat) (le : k ≤ n) :
    (List.range n).filter (fun m => !(List.range k).contains m) = List.range' k (n - k) := by
  have split : List.range n = List.range k ++ List.range' k (n - k) := by
    rw [List.range_eq_range', List.range_eq_range']
    have := List.range'_append (s := 0) (m := k) (n := n - k) (step := 1)
    simp only [Nat.zero_add, Nat.one_mul] at this
    rw [this]
    congr 1
    omega
  rw [split, List.filter_append]
  have none_ : (List.range k).filter (fun m => !(List.range k).contains m) = [] := by
    rw [List.filter_eq_nil_iff]
    intro m held
    simpa using held
  have all : (List.range' k (n - k)).filter (fun m => !(List.range k).contains m) = List.range' k (n - k) := by
    rw [List.filter_eq_self]
    intro m held
    have := (List.mem_range'_1).mp held
    simp
    omega
  rw [none_, all, List.nil_append]

theorem range_append_range' (k n : Nat) (le : k ≤ n) : List.range k ++ List.range' k (n - k) = List.range n := by
  rw [List.range_eq_range', List.range_eq_range']
  have := List.range'_append (s := 0) (m := k) (n := n - k) (step := 1)
  simp only [Nat.zero_add, Nat.one_mul] at this
  rw [this]
  congr 1
  omega

/-- What every log the notices reach keeps, for each session: it was handed the first `k`
notices sent, in order, by at most `k` rows. -/
def Prefixes (log : List NoticeRow) : Prop :=
  ∀ session, ∃ k, k ≤ sentCount log ∧ handedTo session log = List.range k ∧ rows session log ≤ k

theorem pending_eq (log : List NoticeRow) (session : String) (k : Nat) (le : k ≤ sentCount log)
    (handed : handedTo session log = List.range k) :
    pending session log = List.range' k (sentCount log - k) := by
  unfold pending
  rw [handed]
  exact range_filter_not_below k (sentCount log) le

theorem Prefixes.send {log : List NoticeRow} (h : Prefixes log) (text : String) : Prefixes (send text log).1 := by
  unfold Notices.send
  split
  · exact h
  · intro session
    obtain ⟨k, le, handed, few⟩ := h session
    refine ⟨k, ?_, ?_, ?_⟩
    · simp [sentCount]; omega
    · simp [handedTo, handed]
    · simp [rows]; omega

theorem Prefixes.take {log : List NoticeRow} (h : Prefixes log) (session : String) (point : NoticePoint) :
    Prefixes (take session point log).1 := by
  unfold Notices.take
  split
  · exact h
  · dsimp only
    split
    · exact h
    · rename_i nonempty
      intro other
      obtain ⟨k, le, handed, few⟩ := h other
      by_cases same : session = other
      · subst same
        have is := pending_eq log session k le handed
        have more : k < sentCount log := by
          cases gap : sentCount log - k with
          | zero => rw [is, gap] at nonempty; simp at nonempty
          | succ _ => omega
        refine ⟨sentCount log, ?_, ?_, ?_⟩
        · simp [sentCount]
        · simp only [handedTo_append, handed, handedTo, beq_self_eq_true, ↓reduceIte, List.append_nil, is]
          exact range_append_range' k (sentCount log) le
        · simp [rows]; omega
      · refine ⟨k, ?_, ?_, ?_⟩
        · simp [sentCount]; omega
        · have : (session == other) = false := by simpa using same
          simp [handedTo, handed, this]
        · have : (session == other) = false := by simpa using same
          simp [rows, this]; omega

theorem Prefixes.close {log : List NoticeRow} (h : Prefixes log) : Prefixes (close log) := by
  unfold Notices.close
  split
  · exact h
  · intro session
    obtain ⟨k, le, handed, few⟩ := h session
    exact ⟨k, by simpa [sentCount] using le, by simp [handedTo, handed], by simpa [rows] using few⟩

theorem Reachable.prefixes {log : List NoticeRow} (h : Reachable log) : Prefixes log := by
  induction h with
  | empty => intro session; exact ⟨0, Nat.le_refl _, rfl, Nat.le_refl _⟩
  | send log text _ ih => exact ih.send text
  | take log session point _ ih => exact ih.take session point
  | close log _ ih => exact ih.close

/-- The notices handed to a session are the first ones sent, in the order they were sent:
none twice, and none passed over for a later one. -/
theorem Reachable.handed_prefix {log : List NoticeRow} (h : Reachable log) (session : String) :
    ∃ k, k ≤ sentCount log ∧ handedTo session log = List.range k := by
  obtain ⟨k, le, handed, _⟩ := h.prefixes session
  exact ⟨k, le, handed⟩

/-- No notice is handed to one session twice. -/
theorem Reachable.handed_nodup {log : List NoticeRow} (h : Reachable log) (session : String) :
    (handedTo session log).Nodup := by
  obtain ⟨k, _, handed⟩ := h.handed_prefix session
  rw [handed]
  exact List.nodup_range

/-- A session that takes, while the task runs, holds every notice sent before. -/
theorem Reachable.take_all {log : List NoticeRow} (h : Reachable log) (session : String) (point : NoticePoint)
    (running : closed log = false) :
    handedTo session (Notices.take session point log).1 = List.range (sentCount log) := by
  obtain ⟨k, le, handed, _⟩ := h.prefixes session
  have is := pending_eq log session k le handed
  unfold Notices.take
  rw [running]
  simp only [Bool.false_eq_true, ↓reduceIte]
  split
  · rename_i none_
    rw [is] at none_
    have : sentCount log - k = 0 := by
      cases gap : sentCount log - k with
      | zero => rfl
      | succ _ => rw [gap] at none_; simp [List.range'] at none_
    rw [handed]
    congr 1
    omega
  · simp only [handedTo_append, handed, handedTo, beq_self_eq_true, ↓reduceIte, List.append_nil, is]
    exact range_append_range' k (sentCount log) le

/-- A session handed its notices as its first round begins holds every notice sent before:
a fresh hop or attempt is handed those the sessions before it were handed. -/
theorem Reachable.start_holds {log : List NoticeRow} (h : Reachable log) (session : String)
    (running : closed log = false) (n : Nat) (sent : n < sentCount log) :
    n ∈ handedTo session (Notices.take session .start log).1 := by
  rw [h.take_all session .start running]
  exact List.mem_range.mpr sent

/-- Once the task ended, no notice is sent. -/
theorem send_closed (log : List NoticeRow) (text : String) (ended : closed log = true) :
    send text log = (log, none) := by
  simp [Notices.send, ended]

/-- Once the task ended, no notice is handed. -/
theorem take_closed (log : List NoticeRow) (session : String) (point : NoticePoint) (ended : closed log = true) :
    take session point log = (log, []) := by
  simp [Notices.take, ended]

/-- A notice sent while the task runs is numbered by the notices sent before it. -/
theorem send_number (log : List NoticeRow) (text : String) (running : closed log = false) :
    (send text log).2 = some (sentCount log) := by
  simp [Notices.send, running]

/-- Notices keep a session's agent working, when it would stop, at most once for each notice
sent: a take at `final` that hands nothing lets the agent stop. -/
theorem Reachable.final_bounded {log : List NoticeRow} (h : Reachable log) (session : String) :
    handings session .final log ≤ sentCount log := by
  obtain ⟨k, le, _, few⟩ := h.prefixes session
  have := handings_le_rows session .final log
  omega

/-- info: 'Contraagent.Notices.Reachable.handed_prefix' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Reachable.handed_prefix

end Contraagent.Notices
