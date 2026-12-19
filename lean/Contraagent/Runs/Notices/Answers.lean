import Contraagent.Runs.Notices.After
import Contraagent.Runs.Notices.Caps

/-!
# An answer is handed only by the tool `ask`, to its own life, once

Of the description of a task's notices, in every log they reach (`Reachable`): the answers to
the questions the task's coding agent asked through the tool `ask`, each a notice of flow code
that names its question by the question's life in the emitted rows log and its number
(`sendAnswer`), and the tool's handing of them (`handAnswer`).

No take hands an answer, at any point, so no hook hands one and no round of a Python task's
iteration does (`take_plain`, `Reachable.handed_plain`): every number a `handed` row holds is of a
notice that answers no question. An answer is handed only by the tool, as an `answered` row, and
only an answer of flow code sent in the life of that row, before it, while that life went on
(`Reachable.answered_own`): to a session of the life that asked. So every number a row hands, a
notice at a point or an answer, is of a notice sent before the row (`Reachable.handedBy_sent`). The tool records the handing of
each answer to each session once (`Reachable.answers_handed_once`). A life holds one answer of
each question, one emitted life and number, at most (`Reachable.answered_once`): a second answer to
a question the current life answered changes nothing (`sendAnswer_again`). An answer to a life that ended is refused and
recorded with its question (`sendAnswer_ended`), and none is handed once the life ended
(`handAnswer_closed`). Flow code sent a notice to a life that holds an answer
(`notified_of_answer`, `Reachable.notified_answered`), so the run's journal row of an attempt of
that life says `notified`. While the life goes on and holds an answer to a question, the tool
hands it as it asks (`handAnswer_found`): a session that goes on once the answer came is handed it
at the tool's next call. The tool hands only an answer that names the emitted life and the number it asks
for (`handAnswer_names`), so an answer to a question of an earlier emitted life, kept in the
current life of a notices log the run could not close, is never handed for a later life's question
of the same number. A new session is told only answers of its life that a session was handed, to
questions of its emitted life, each with its question, one of each question
(`Reachable.toldAnswers_own`, `Reachable.toldAnswers_once`).
-/

namespace Contraagent.Notices

/-! ## A take hands no answer -/

theorem eligible_plain {life : Nat} {log : List NoticeRow} {n : Nat} (h : eligibleIn life log n = true) :
    plainIn log n = true := by
  unfold eligibleIn at h
  unfold plainIn
  split at h
  · rename_i notice found
    rw [found]
    simp only [Notice.eligible, Bool.and_eq_true] at h
    exact h.1
  · contradiction

/-- A take hands no answer, at any point: every number it hands is of a notice that answers no
question. -/
theorem take_plain (session : String) (point : NoticePoint) (log : List NoticeRow) :
    ∀ n ∈ (take session point log).2, plainIn log n = true := by
  intro n held
  unfold Notices.take at held
  split at held
  · cases held
  · dsimp only at held
    split at held
    · cases held
    · unfold pending at held
      exact eligible_plain (mem_eligible.mp (List.mem_filter.mp held).1)

/-- A hook never hands an answer: every number a `handed` row holds, at any point, is of a notice
that answers no question. -/
theorem Reachable.handed_plain {log before after : List NoticeRow} {session : String} {point : NoticePoint}
    {numbers : List Nat} (h : Reachable log) (is : log = before ++ .handed session point numbers :: after)
    {n : Nat} (held : n ∈ numbers) : plainIn log n = true :=
  eligible_plain (h.handed_eligible is held)

/-! ## The tool hands an answer of its own life -/

theorem lt_of_notices {log : List NoticeRow} {n : Nat} {notice : Notice} (at_ : (notices log)[n]? = some notice) :
    n < sentCount log := by
  have : n < (notices log).length := by
    by_cases far : n < (notices log).length
    · exact far
    · rw [List.getElem?_eq_none (by omega)] at at_; cases at_
  rwa [notices, length_noticesFrom] at this

/-- The answer of the current life to a question is a notice of flow code sent in the current
life that names the question. -/
theorem answerOf_some {life question n : Nat} {log : List NoticeRow} (found : answerOf life question log = some n) :
    n < sentCount log ∧ (notices log)[n]? = some ⟨.flow, Notices.life log, some (life, question)⟩ := by
  unfold answerOf at found
  have mem := List.mem_of_find?_eq_some found
  have holds := List.find?_some found
  exact ⟨List.mem_range.mp mem, by simpa using holds⟩

/-- No notice of the current life answers a question that `answerOf` finds no answer to. -/
theorem answerOf_none {life question : Nat} {log : List NoticeRow} (none_ : answerOf life question log = none) :
    ∀ n : Nat, (notices log)[n]? ≠ some (⟨.flow, Notices.life log, some (life, question)⟩ : Notice) := by
  intro n at_
  have lt := lt_of_notices at_
  unfold answerOf at none_
  have := List.find?_eq_none.mp none_ n (List.mem_range.mpr lt)
  simp [at_] at this

/-- What every log the notices reach keeps of each `answered` row: it hands an answer of flow code
sent before it in the life of the row, which had not ended. -/
def AnsweredOwn (log : List NoticeRow) : Prop :=
  ∀ before after session n, log = before ++ .answered session n :: after →
    closed before = false ∧ ∃ q, (notices before)[n]? = some ⟨.flow, Notices.life before, some q⟩

theorem AnsweredOwn.quiet {log : List NoticeRow} (h : AnsweredOwn log) (extra : List NoticeRow)
    (none_ : ∀ s n, NoticeRow.answered s n ∉ extra) : AnsweredOwn (log ++ extra) := by
  intro before after session n is
  rcases List.append_eq_append_iff.mp is with ⟨middle, inLog, tail⟩ | ⟨middle, inBefore, tail⟩
  · cases middle with
    | nil =>
      simp only [List.nil_append] at tail
      exact absurd (tail ▸ List.mem_cons_self) (none_ session n)
    | cons row rest =>
      simp only [List.cons_append] at tail
      exact absurd (tail ▸ List.mem_cons_of_mem _ (List.mem_append_right rest List.mem_cons_self)) (none_ session n)
  · cases middle with
    | nil =>
      simp only [List.nil_append] at tail
      exact absurd (tail ▸ List.mem_cons_self) (none_ session n)
    | cons row rest =>
      simp only [List.cons_append, List.cons.injEq] at tail
      obtain ⟨rfl, _⟩ := tail
      exact h before rest session n inBefore

theorem Reachable.answeredOwn {log : List NoticeRow} (h : Reachable log) : AnsweredOwn log := by
  induction h with
  | empty => intro before after _ _ is; simp at is
  | send log sender text maxNotices maxLength _ ih =>
    unfold Notices.send
    split
    · exact ih.quiet _ (by simp)
    · unfold refuse
      cases sender
      · exact ih
      · exact ih.quiet _ (by simp)
  | take log session point _ ih =>
    unfold Notices.take
    split
    · exact ih
    · dsimp only
      split
      · exact ih
      · exact ih.quiet _ (by simp)
  | close log _ ih =>
    unfold Notices.close
    split
    · exact ih
    · exact ih.quiet _ (by simp)
  | reopen log _ ih =>
    unfold Notices.reopen
    split
    · exact ih.quiet _ (by simp)
    · exact ih
  | sendAnswer log life question text ended _ ih =>
    unfold Notices.sendAnswer
    split
    · exact ih
    · split
      · exact ih.quiet _ (by simp)
      · exact ih.quiet _ (by simp)
  | handAnswer log session life question _ ih =>
    unfold Notices.handAnswer
    split
    · exact ih
    · rename_i open_
      split
      · exact ih
      · rename_i n found
        split
        · exact ih
        · intro before after s m is
          rcases split_last is.symm with ⟨rfl, same, rfl⟩ | ⟨rest, rfl, earlier⟩
          · cases same
            exact ⟨by simpa using open_, (life, question), (answerOf_some found).2⟩
          · exact ih before rest s m earlier
  | notify log l id text maxNotices maxLength _ _ ih =>
    rcases notify_shapes l id text maxNotices maxLength log with same | ⟨_, _, _, added⟩ | ⟨_, added⟩
    · rw [same]; exact ih
    · rw [added]; exact ih.quiet _ (by simp)
    · rw [added]; exact ih.quiet _ (by simp)

/-- An answer is handed only by the tool `ask`, as an `answered` row, and only an answer of flow
code sent before the row in the life of the row, while that life went on: to a session of the
life that asked. -/
theorem Reachable.answered_own {log before after : List NoticeRow} {session : String} {n : Nat}
    (h : Reachable log) (is : log = before ++ .answered session n :: after) :
    closed before = false ∧ n < sentCount before
      ∧ ∃ q, (notices log)[n]? = some ⟨.flow, Notices.life before, some q⟩ := by
  obtain ⟨open_, q, at_⟩ := h.answeredOwn before after session n is
  have lt := lt_of_notices at_
  refine ⟨open_, lt, q, ?_⟩
  rw [is, notices_prefix _ _ lt]
  exact at_

/-- A number a row hands, notices at a point or an answer, is of a notice sent before the row:
one that the rows before it hold. -/
theorem Reachable.handedBy_sent {log before after : List NoticeRow} {row : NoticeRow} (h : Reachable log)
    (is : log = before ++ row :: after) {n : Nat} (held : n ∈ handedBy row) : n < sentCount before := by
  cases row with
  | handed session point numbers => exact h.handed_sent is held
  | answered session m =>
    simp only [handedBy, List.mem_singleton] at held
    subst held
    exact (h.answered_own is).2.1
  | _ => simp [handedBy] at held

/-! ## Each question is answered once in a life -/

/-- How many notices of `log` are answers of the life `l` to the question `q`, named by its life in
the emitted rows log and its number. -/
def answersTo (log : List NoticeRow) (l : Nat) (q : Nat × Nat) : Nat :=
  (notices log).count ⟨.flow, l, some q⟩

theorem answersTo_quiet (log extra : List NoticeRow) (quiet : sentCount extra = 0) (l : Nat) (q : Nat × Nat) :
    answersTo (log ++ extra) l q = answersTo log l q := by
  unfold answersTo
  rw [notices_append]
  have : noticesFrom (Notices.life log) extra = [] := by
    rw [← List.length_eq_zero_iff, length_noticesFrom, quiet]
  simp [this]

/-- A life holds one answer of each question at most. -/
theorem Reachable.answered_once {log : List NoticeRow} (h : Reachable log) (l : Nat) (q : Nat × Nat) :
    answersTo log l q ≤ 1 := by
  induction h with
  | empty => simp [answersTo, notices, noticesFrom]
  | send log sender text maxNotices maxLength _ ih =>
    unfold Notices.send
    split
    · unfold answersTo at ih ⊢
      rw [notices_append]
      simp [noticesFrom, ih]
    · unfold refuse
      cases sender
      · exact ih
      · rw [answersTo_quiet _ _ (by simp [sentCount])]; exact ih
  | take log session point _ ih =>
    rcases take_appends session point log with same | ⟨row, more⟩
    · rw [same]; exact ih
    · rw [more, answersTo_quiet _ _ ?_]
      · exact ih
      · unfold Notices.take at more
        split at more
        · simp at more
        · dsimp only at more
          split at more
          · simp at more
          · rw [List.append_cancel_left_eq] at more; rw [← more]; rfl
  | close log _ ih =>
    unfold Notices.close
    split
    · exact ih
    · rw [answersTo_quiet _ _ (by simp [sentCount])]; exact ih
  | reopen log _ ih =>
    unfold Notices.reopen
    split
    · rw [answersTo_quiet _ _ (by simp [sentCount])]; exact ih
    · exact ih
  | sendAnswer log life question text ended _ ih =>
    unfold Notices.sendAnswer
    split
    · exact ih
    · rename_i fresh
      split
      · rw [answersTo_quiet _ _ (by simp [sentCount])]; exact ih
      · unfold answersTo at ih ⊢
        rw [notices_append]
        simp only [noticesFrom, List.count_append, List.count_cons, List.count_nil]
        by_cases same : (⟨.flow, Notices.life log, some (life, question)⟩ : Notice) = ⟨.flow, l, some q⟩
        · simp only [Notice.mk.injEq, Option.some.injEq, true_and] at same
          obtain ⟨rfl, rfl⟩ := same
          have none_ : answerOf life question log = none := by simpa using fresh
          have zero : (notices log).count ⟨.flow, Notices.life log, some (life, question)⟩ = 0 := by
            rw [List.count_eq_zero]
            intro mem
            obtain ⟨n, lt, at_⟩ := List.getElem_of_mem mem
            exact answerOf_none none_ n (by rw [List.getElem?_eq_getElem lt, at_])
          simp [zero]
        · simp [same, ih]
  | handAnswer log session life question _ ih =>
    rcases handAnswer_appends session life question log with same | ⟨row, more⟩
    · rw [same]; exact ih
    · rw [more, answersTo_quiet _ _ ?_]
      · exact ih
      · unfold Notices.handAnswer at more
        split at more
        · simp at more
        · split at more
          · simp at more
          · split at more
            · simp at more
            · rw [List.append_cancel_left_eq] at more; rw [← more]; rfl
  | notify log l id text maxNotices maxLength _ _ ih =>
    rcases notify_shapes l id text maxNotices maxLength log with same | ⟨_, _, _, added⟩ | ⟨_, added⟩
    · rw [same]; exact ih
    · rw [added, answersTo_quiet _ _ (by simp [sentCount])]; exact ih
    · rw [added]
      unfold answersTo at ih ⊢
      rw [notices_append]
      simp [noticesFrom, ih]

/-- A second answer to a question the current life answered changes nothing. -/
theorem sendAnswer_again (life question : Nat) (text : String) (ended : Bool) (log : List NoticeRow)
    {n : Nat} (answered : answerOf life question log = some n) : sendAnswer life question text ended log = (log, none) := by
  simp [sendAnswer, answered]

/-- An answer to a life that ended is refused, and recorded with its question. -/
theorem sendAnswer_ended (life question : Nat) (text : String) (ended : Bool) (log : List NoticeRow)
    (fresh : answerOf life question log = none) (over : ended = true ∨ closed log = true) :
    sendAnswer life question text ended log = (log ++ [.refused .ended text none (some (life, question)) none], none) := by
  rcases over with e | c
  · simp [sendAnswer, fresh, e]
  · simp [sendAnswer, fresh, c]

/-- An answer to a question of a life that goes on and holds no answer to it is sent, numbered
by the notices sent before it, and is the answer of the current life to the question. -/
theorem sendAnswer_sent (life question : Nat) (text : String) (log : List NoticeRow)
    (fresh : answerOf life question log = none) (running : closed log = false) :
    sendAnswer life question text false log = (log ++ [.sent .flow text (some (life, question)) none], some (sentCount log)) := by
  simp [sendAnswer, fresh, running]

/-! ## The tool hands the answer -/

/-- No answer is handed once the current life ended. -/
theorem handAnswer_closed (session : String) (life question : Nat) (log : List NoticeRow) (ended : closed log = true) :
    handAnswer session life question log = (log, none) := by
  simp [handAnswer, ended]

/-- While the current life goes on and holds an answer to the question, the tool hands it as it
asks. -/
theorem handAnswer_found (session : String) (life question : Nat) (log : List NoticeRow) (running : closed log = false)
    {n : Nat} (found : answerOf life question log = some n) : (handAnswer session life question log).2 = some n := by
  unfold handAnswer
  simp only [running, Bool.false_eq_true, ↓reduceIte, found]
  split <;> rfl

/-- The tool hands a session only an answer that names the life and the number it asks for: an
answer of flow code of the current life to that question of that emitted life. So an answer to
a question of an earlier emitted life, which a notices log the run could not close keeps in its
current life, is never handed for a question of a later emitted life with the same number. -/
theorem handAnswer_names (session : String) (life question : Nat) (log : List NoticeRow) {n : Nat}
    (handed : (handAnswer session life question log).2 = some n) :
    (notices log)[n]? = some ⟨.flow, Notices.life log, some (life, question)⟩ := by
  unfold handAnswer at handed
  split at handed
  · cases handed
  · split at handed
    · cases handed
    · rename_i m found
      have same : m = n := by split at handed <;> exact Option.some.inj handed
      subst same
      exact (answerOf_some found).2

theorem answersHandedTo_append (session : String) (a b : List NoticeRow) :
    answersHandedTo session (a ++ b) = answersHandedTo session a ++ answersHandedTo session b := by
  induction a with
  | nil => simp [answersHandedTo]
  | cons row rest ih => cases row <;> simp [answersHandedTo, ih]

/-- The tool records the handing of each answer to each session once. -/
theorem Reachable.answers_handed_once {log : List NoticeRow} (h : Reachable log) (session : String) :
    (answersHandedTo session log).Nodup := by
  have quiet : ∀ (log extra : List NoticeRow), (∀ s n, NoticeRow.answered s n ∉ extra) →
      (answersHandedTo session log).Nodup → (answersHandedTo session (log ++ extra)).Nodup := by
    intro log extra none_ nodup
    have empty : answersHandedTo session extra = [] := by
      clear nodup
      induction extra with
      | nil => rfl
      | cons row rest ih =>
        cases row with
        | answered s n => exact absurd List.mem_cons_self (none_ s n)
        | _ => exact ih fun s n mem => none_ s n (List.mem_cons_of_mem _ mem)
    rw [answersHandedTo_append, empty, List.append_nil]
    exact nodup
  induction h with
  | empty => simp [answersHandedTo]
  | send log sender text maxNotices maxLength _ ih =>
    unfold Notices.send
    split
    · exact quiet _ _ (by simp) ih
    · unfold refuse
      cases sender
      · exact ih
      · exact quiet _ _ (by simp) ih
  | take log s point _ ih =>
    unfold Notices.take
    split
    · exact ih
    · dsimp only
      split
      · exact ih
      · exact quiet _ _ (by simp) ih
  | close log _ ih =>
    unfold Notices.close
    split
    · exact ih
    · exact quiet _ _ (by simp) ih
  | reopen log _ ih =>
    unfold Notices.reopen
    split
    · exact quiet _ _ (by simp) ih
    · exact ih
  | sendAnswer log life question text ended _ ih =>
    unfold Notices.sendAnswer
    split
    · exact ih
    · split
      · exact quiet _ _ (by simp) ih
      · exact quiet _ _ (by simp) ih
  | handAnswer log s life question _ ih =>
    unfold Notices.handAnswer
    split
    · exact ih
    · split
      · exact ih
      · rename_i n _
        split
        · exact ih
        · rename_i fresh
          rw [answersHandedTo_append]
          by_cases same : s = session
          · subst same
            simp only [answersHandedTo, beq_self_eq_true, ↓reduceIte, List.append_nil]
            rw [List.nodup_append]
            refine ⟨ih, List.nodup_cons.mpr ⟨List.not_mem_nil, List.nodup_nil⟩, ?_⟩
            intro a mem b mem' eq
            simp only [List.mem_singleton] at mem'
            subst mem' eq
            simp [mem] at fresh
          · have : (s == session) = false := by simpa using same
            simp [answersHandedTo, this, ih]
  | notify log l id text maxNotices maxLength _ _ ih =>
    rcases notify_shapes l id text maxNotices maxLength log with same | ⟨_, _, _, added⟩ | ⟨_, added⟩
    · rw [same]; exact ih
    · rw [added]; exact quiet _ _ (by simp) ih
    · rw [added]; exact quiet _ _ (by simp) ih

/-! ## A life that got an answer is notified -/

/-- Flow code sent a notice to a life that holds an answer. -/
theorem notified_of_answer {life question n : Nat} {log : List NoticeRow} (found : answerOf life question log = some n) :
    notified log = true := by
  rw [notified_iff]
  exact ⟨some (life, question), List.mem_of_getElem? (answerOf_some found).2⟩

/-- In every log the notices reach, a current life that holds an answer of flow code, sent, is one
flow code sent a notice: the run's journal row of an attempt of that life says `notified`. -/
theorem Reachable.notified_answered {log : List NoticeRow} (q : Nat × Nat)
    (held : (⟨.flow, Notices.life log, some q⟩ : Notice) ∈ notices log) : notified log = true := by
  rw [notified_iff]
  exact ⟨some q, held⟩

/-! ## What a new session is told of the answers -/

/-- A value at two places of a list is counted twice at least. -/
theorem two_le_count_of_getElem? {α : Type} [BEq α] [LawfulBEq α] :
    ∀ {l : List α} {a : α} {n m : Nat}, l[n]? = some a → l[m]? = some a → n ≠ m → 2 ≤ l.count a := by
  intro l
  induction l with
  | nil => intro a n m at_n; simp at at_n
  | cons x rest ih =>
    intro a n m at_n at_m differ
    rw [List.count_cons]
    cases n with
    | zero =>
      cases m with
      | zero => exact absurd rfl differ
      | succ m =>
        simp only [List.getElem?_cons_zero, Option.some.injEq] at at_n
        subst at_n
        simp only [List.getElem?_cons_succ] at at_m
        have : 0 < rest.count x := List.count_pos_iff.mpr (List.mem_of_getElem? at_m)
        simp only [beq_self_eq_true, ↓reduceIte]; omega
    | succ n =>
      cases m with
      | zero =>
        simp only [List.getElem?_cons_zero, Option.some.injEq] at at_m
        subst at_m
        simp only [List.getElem?_cons_succ] at at_n
        have : 0 < rest.count x := List.count_pos_iff.mpr (List.mem_of_getElem? at_n)
        simp only [beq_self_eq_true, ↓reduceIte]; omega
      | succ m =>
        simp only [List.getElem?_cons_succ] at at_n at_m
        have := ih at_n at_m (fun eq => differ (by rw [eq]))
        split <;> omega

/-- Each answer a new session of the emitted life `life` is told is an answer of flow code of the
current life to the question of that emitted life it is told with, that the tool handed a
session. -/
theorem toldAnswers_own {life q n : Nat} {log : List NoticeRow} (told : (q, n) ∈ toldAnswers life log) :
    (notices log)[n]? = some ⟨.flow, Notices.life log, some (life, q)⟩ ∧ answerHanded log n = true := by
  unfold toldAnswers at told
  obtain ⟨m, _, is⟩ := List.mem_filterMap.mp told
  split at is
  · rename_i l asked q' found
    split at is
    · rename_i fits
      cases is
      simp only [Bool.and_eq_true, beq_iff_eq] at fits
      rw [fits.1.1, fits.1.2] at found
      exact ⟨found, fits.2⟩
    · cases is
  · cases is

/-- A new session is told one answer of each question at most. -/
theorem Reachable.toldAnswers_once {log : List NoticeRow} (h : Reachable log) {life q n m : Nat}
    (first : (q, n) ∈ toldAnswers life log) (second : (q, m) ∈ toldAnswers life log) : n = m := by
  obtain ⟨at_n, _⟩ := toldAnswers_own first
  obtain ⟨at_m, _⟩ := toldAnswers_own second
  refine Classical.byContradiction fun differ => ?_
  have once := h.answered_once (Notices.life log) (life, q)
  unfold answersTo at once
  have two : 2 ≤ (notices log).count ⟨.flow, Notices.life log, some (life, q)⟩ :=
    two_le_count_of_getElem? at_n at_m differ
  omega

/-- info: 'Contraagent.Notices.Reachable.answered_once' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Reachable.answered_once

/-- info: 'Contraagent.Notices.handAnswer_names' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms handAnswer_names

end Contraagent.Notices
