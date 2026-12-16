import Contraagent.Runs.Notices.Once

/-!
# The caps of a life

Of the description of a task's notices: a notice that is sent passed every cap it was sent
under, so its text is at most `maxLength` long (`send_accepted`). A refused notice is not
numbered, so no session is handed it (`refuse_sentCount`), and a refusal of flow code's
notice is recorded with its reason (`send_refused`), and with no more of its text than
`maxLength` characters (`recorded_cap`). When every send of a life, and every notice of flow
code with an id, passes the cap `maxNotices = some m`, the life holds at most `m` notices
(`Capped.held_le`), whatever
answers it holds: an answer is not counted, for the cap of questions bounds the answers. A new
life holds none (`held_reopen`), so each life may have a cap of its own: it is `Capped` from the
log its `reopened` row ends.
-/

namespace Contraagent.Notices

theorem held_append_row (log : List NoticeRow) (row : NoticeRow) : held (log ++ [row]) = holds (held log) row := by
  simp [held, List.foldl_append]

/-- What a send that is not refused passed: the current life goes on, holds fewer notices
than `maxNotices`, and the text is at most `maxLength` long. -/
theorem refusal_none {text : String} {maxNotices maxLength : Option Nat} {log : List NoticeRow}
    (accepted : refusal text maxNotices maxLength log = none) :
    closed log = false ∧ (∀ m, maxNotices = some m → held log < m) ∧ (∀ l, maxLength = some l → text.length ≤ l) := by
  unfold refusal at accepted
  split at accepted
  · contradiction
  · rename_i open_
    split at accepted
    · contradiction
    · rename_i not_full
      split at accepted
      · contradiction
      · rename_i not_long
        refine ⟨by simpa using open_, ?_, ?_⟩
        · intro m is
          subst is
          simp at not_full
          omega
        · intro l is
          subst is
          simp at not_long
          omega

/-- A notice that is sent passed every cap it was sent under, while the current life went on,
and is numbered by the notices sent before it. -/
theorem send_accepted {sender : NoticeSender} {text : String} {maxNotices maxLength : Option Nat}
    {log : List NoticeRow} {n : Nat} (sent : (send sender text maxNotices maxLength log).2 = some n) :
    closed log = false ∧ (∀ m, maxNotices = some m → held log < m) ∧
      (∀ l, maxLength = some l → text.length ≤ l) ∧ n = sentCount log := by
  unfold send at sent
  split at sent
  · rename_i accepted
    simp only [Option.some.injEq] at sent
    exact ⟨(refusal_none accepted).1, (refusal_none accepted).2.1, (refusal_none accepted).2.2, sent.symm⟩
  · contradiction

/-- A refused send records the refusal of flow code's notice, with its reason, and nothing of
a person's. -/
theorem send_refused {sender : NoticeSender} {text : String} {maxNotices maxLength : Option Nat}
    {log : List NoticeRow} {reason : NoticeRefusal} (refused : refusal text maxNotices maxLength log = some reason) :
    send sender text maxNotices maxLength log = (refuse sender reason text maxLength log, none) := by
  simp [send, refused]

/-- A refused notice is not numbered: no notice is sent. -/
theorem refuse_sentCount (sender : NoticeSender) (reason : NoticeRefusal) (text : String) (maxLength : Option Nat)
    (log : List NoticeRow) : sentCount (refuse sender reason text maxLength log) = sentCount log := by
  cases sender <;> simp [refuse, sentCount]

/-- What a refusal records of a text is at most `maxLength` characters long (`recorded`): a
text within the cap whole, with no length, and of a longer one its first `maxLength`
characters, with its length. -/
theorem recorded_cap (text : String) (cap : Nat) :
    (recorded text (some cap)).1.length ≤ cap ∧ ((recorded text (some cap)).2 = none ↔ text.length ≤ cap) := by
  unfold recorded
  by_cases long : cap < text.length
  · simp only [long, ite_true, String.length_ofList, List.length_take, String.length_toList, reduceCtorEq, false_iff]
    omega
  · simp only [long, ite_false, true_iff]
    omega

/-- A new life holds no notice. -/
theorem held_reopen (log : List NoticeRow) (ended : closed log = true) : held (reopen log) = 0 := by
  simp [reopen, ended, held_append_row, holds]

/-- The logs the notices reach from a reached log whose current life holds no notice yet, by
any sends, takes, closes and reopens in which every send, and every notice of flow code with an
id, passes the cap `maxNotices = some m`, and any answers and handings of answers. -/
inductive Capped (m : Nat) : List NoticeRow → Prop
  | begin (log : List NoticeRow) : Reachable log → held log = 0 → Capped m log
  | send (log : List NoticeRow) (sender : NoticeSender) (text : String) (maxLength : Option Nat) :
      Capped m log → Capped m (send sender text (some m) maxLength log).1
  | take (log : List NoticeRow) (session : String) (point : NoticePoint) :
      Capped m log → Capped m (take session point log).1
  | close (log : List NoticeRow) : Capped m log → Capped m (close log)
  | reopen (log : List NoticeRow) : Capped m log → Capped m (reopen log)
  | sendAnswer (log : List NoticeRow) (life question : Nat) (text : String) (ended : Bool) :
      Capped m log → Capped m (sendAnswer life question text ended log).1
  | handAnswer (log : List NoticeRow) (session : String) (life question : Nat) :
      Capped m log → Capped m (handAnswer session life question log).1
  | notify (log : List NoticeRow) (l : Option Nat) (id : Option String) (text : String) (maxLength : Option Nat) :
      Capped m log → (l = some (life log) ∨ closed log = true) → Capped m (notify l id text (some m) maxLength log).1

theorem Capped.reachable {m : Nat} {log : List NoticeRow} (h : Capped m log) : Reachable log := by
  induction h with
  | begin log reached _ => exact reached
  | send log sender text maxLength _ ih => exact .send log sender text (some m) maxLength ih
  | take log session point _ ih => exact .take log session point ih
  | close log _ ih => exact .close log ih
  | reopen log _ ih => exact .reopen log ih
  | sendAnswer log life question text ended _ ih => exact .sendAnswer log life question text ended ih
  | handAnswer log session life question _ ih => exact .handAnswer log session life question ih
  | notify log l id text maxLength _ side ih => exact .notify log l id text (some m) maxLength ih side

/-- When every send of a life passes the cap `maxNotices = some m`, the life holds at most
`m` notices. -/
theorem Capped.held_le {m : Nat} {log : List NoticeRow} (h : Capped m log) : held log ≤ m := by
  induction h with
  | begin log _ empty => omega
  | send log sender text maxLength _ ih =>
    unfold Notices.send
    split
    · rename_i accepted
      have := (refusal_none accepted).2.1 m rfl
      simp only [held_append_row, holds]
      omega
    · unfold refuse
      cases sender
      · exact ih
      · simpa [held_append_row, holds] using ih
  | take log session point _ ih =>
    unfold Notices.take
    split
    · exact ih
    · dsimp only
      split
      · exact ih
      · simpa [held_append_row, holds] using ih
  | close log _ ih =>
    unfold Notices.close
    split
    · exact ih
    · simpa [held_append_row, holds] using ih
  | reopen log _ ih =>
    unfold Notices.reopen
    split
    · simp [held_append_row, holds]
    · exact ih
  | sendAnswer log life question text ended _ ih =>
    unfold Notices.sendAnswer
    split
    · exact ih
    · split <;> simpa [held_append_row, holds] using ih
  | handAnswer log session life question _ ih =>
    unfold Notices.handAnswer
    split
    · exact ih
    · split
      · exact ih
      · split
        · exact ih
        · simpa [held_append_row, holds] using ih
  | notify log l id text maxLength _ _ ih =>
    rcases notify_shapes l id text (some m) maxLength log with same | ⟨_, _, _, more⟩ | ⟨accepted, more⟩
    · rw [same]; exact ih
    · rw [more]; simpa [held_append_row, holds] using ih
    · rw [more]
      have := (refusal_none accepted).2.1 m rfl
      simp only [held_append_row, holds]
      omega

/-- info: 'Contraagent.Notices.Capped.held_le' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Capped.held_le

end Contraagent.Notices
