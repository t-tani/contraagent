import Contraagent.Runs.Notices.Once

/-!
# What `notified` says of the current life

Of the description of a task's notices: `notified` is whether the notices of the log hold one
of flow code sent in the current life, an answer too (`notified_iff`). A take, a close and a
refused send leave it as it was, a send of flow code that is not refused sets it, and a new
life clears it (`notified_take`, `notified_close`, `notified_send`, `notified_reopen`). An answer
that is sent sets it too, and the tool's handing of an answer leaves it as it was
(`notified_sendAnswer`, `notified_handAnswer`).

So, in every log the notices reach (`Reachable`), when `notified` is false, every number
handed to any session at a row of the current life is the number of a person's notice
(`Reachable.handed_person`): the sessions of that life were handed no notice of flow code.
-/

namespace Contraagent.Notices

theorem notified_append_row (log : List NoticeRow) (row : NoticeRow) :
    notified (log ++ [row]) = notifies (notified log) row := by
  simp [notified, List.foldl_append]

/-- What `notified` reads from a log whose first row is of life `first`, having read `told`
before it. -/
theorem foldl_notifies (first : Nat) (told : Bool) (log : List NoticeRow) :
    log.foldl notifies told = true ↔
      (told = true ∧ life log = 0) ∨ ∃ answers, ⟨.flow, first + life log, answers⟩ ∈ noticesFrom first log := by
  induction log generalizing first told with
  | nil => simp [life, noticesFrom]
  | cons row rest ih =>
    cases row with
    | sent sender text answers =>
      cases sender with
      | flow =>
        simp only [List.foldl_cons, notifies, ih first true, noticesFrom, life, List.mem_cons, Notice.mk.injEq,
          true_and]
        constructor
        · rintro (zero | ⟨other, held⟩)
          · exact .inr ⟨answers, .inl ⟨by omega, rfl⟩⟩
          · exact .inr ⟨other, .inr held⟩
        · rintro (⟨-, zero⟩ | ⟨other, ⟨is, -⟩ | held⟩)
          · exact .inl zero
          · exact .inl (by omega)
          · exact .inr ⟨other, held⟩
      | person =>
        simp [notifies, ih first told, noticesFrom, life]
    | reopened =>
      simp only [List.foldl_cons, notifies, ih (first + 1) false, noticesFrom, life]
      rw [show first + 1 + life rest = first + (life rest + 1) by omega]
      simp
    | handed session point numbers => simp [notifies, ih first told, noticesFrom, life]
    | refused reason text => simp [notifies, ih first told, noticesFrom, life]
    | closed => simp [notifies, ih first told, noticesFrom, life]
    | answered session number => simp [notifies, ih first told, noticesFrom, life]

/-- Flow code sent the current life a notice exactly when the notices of the log hold one of
flow code sent in the current life: a notice or an answer. -/
theorem notified_iff (log : List NoticeRow) :
    notified log = true ↔ ∃ answers, (⟨.flow, life log, answers⟩ : Notice) ∈ notices log := by
  unfold notified notices
  rw [foldl_notifies 0 false log]
  simp

/-- A take hands notices, and sends none: `notified` is as it was. -/
theorem notified_take (session : String) (point : NoticePoint) (log : List NoticeRow) :
    notified (take session point log).1 = notified log := by
  unfold Notices.take
  split
  · rfl
  · dsimp only
    split
    · rfl
    · simp [notified_append_row, notifies]

/-- The end of the current life sends nothing: `notified` is as it was. -/
theorem notified_close (log : List NoticeRow) : notified (close log) = notified log := by
  unfold Notices.close
  split
  · rfl
  · simp [notified_append_row, notifies]

/-- A send of flow code that is not refused sets `notified`; a refused send, or a person's,
leaves it as it was. -/
theorem notified_send (sender : NoticeSender) (text : String) (maxNotices maxLength : Option Nat)
    (log : List NoticeRow) :
    notified (send sender text maxNotices maxLength log).1 =
      (notified log || (sender == .flow && refusal text maxNotices maxLength log == none)) := by
  unfold Notices.send
  split
  · rename_i accepted
    cases sender <;> simp [notified_append_row, notifies, accepted]
  · rename_i reason refused
    unfold refuse
    cases sender <;> simp [notified_append_row, notifies, refused]

/-- An answer that is sent sets `notified`; one that changes nothing or is refused leaves it as
it was. -/
theorem notified_sendAnswer (life question : Nat) (text : String) (ended : Bool) (log : List NoticeRow) :
    notified (sendAnswer life question text ended log).1
      = (notified log || ((answerOf life question log).isNone && !ended && !closed log)) := by
  unfold Notices.sendAnswer
  cases answered : answerOf life question log with
  | some n => simp
  | none =>
    by_cases refused : (ended || closed log) = true
    · simp only [Option.isSome_none, Bool.false_eq_true, ↓reduceIte, refused, notified_append_row, notifies]
      simp only [Bool.or_eq_true] at refused
      rcases refused with r | r <;> simp [r]
    · simp only [Option.isSome_none, Bool.false_eq_true, ↓reduceIte, refused, notified_append_row, notifies]
      simp only [Bool.or_eq_true, not_or, Bool.not_eq_true] at refused
      simp [refused.1, refused.2]

/-- The tool's handing of an answer sends nothing: `notified` is as it was. -/
theorem notified_handAnswer (session : String) (life question : Nat) (log : List NoticeRow) :
    notified (handAnswer session life question log).1 = notified log := by
  unfold Notices.handAnswer
  split
  · rfl
  · split
    · rfl
    · split
      · rfl
      · simp [notified_append_row, notifies]

/-- A new life holds no notice of flow code yet. -/
theorem notified_reopen (log : List NoticeRow) (ended : closed log = true) : notified (reopen log) = false := by
  simp [Notices.reopen, ended, notified_append_row, notifies]

/-- When flow code sent the current life no notice, every number handed to any session at a
row of the current life (no `reopened` row after it) is the number of a person's notice. -/
theorem Reachable.handed_person {log before after : List NoticeRow} {session : String} {point : NoticePoint}
    {numbers : List Nat} (h : Reachable log) (quiet : notified log = false)
    (is : log = before ++ .handed session point numbers :: after) (current : life after = 0)
    {n : Nat} (held : n ∈ numbers) : ∃ sent, (notices log)[n]? = some ⟨.person, sent, none⟩ := by
  have eligible_ := h.handed_eligible is held
  unfold eligibleIn at eligible_
  split at eligible_
  · rename_i notice found
    obtain ⟨sender, sent, answers⟩ := notice
    simp only [Notice.eligible, Bool.and_eq_true, Option.isNone_iff_eq_none] at eligible_
    obtain ⟨none_, eligible_⟩ := eligible_
    subst none_
    cases sender with
    | person => exact ⟨sent, found⟩
    | flow =>
      have same : sent = life before := by simpa using eligible_
      have lives : life log = life before := by
        rw [is]
        simp [life, current]
      have : notified log = true := by
        rw [notified_iff, lives, ← same]
        exact ⟨none, List.mem_of_getElem? found⟩
      rw [quiet] at this
      contradiction
  · contradiction

/-- info: 'Contraagent.Notices.Reachable.handed_person' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Reachable.handed_person

end Contraagent.Notices
