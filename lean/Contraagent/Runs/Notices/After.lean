import Contraagent.Runs.Notices.Notified

/-!
# The rows after a life that ended

Of the description of a task's notices: what the rows that follow a log `G` hand, when `G`
ended its current life, as every log does as a resume begins. A row's life is the number of
`reopened` rows before it. Each row after `G` that hands a session something, notices at a
point (`handed`) or an answer through the tool `ask` (`answered`), is of a life that began
after `G` (`HandedAfter`), so is the current life of the log unless it ended, and every change
of the log keeps that (`After`): from a closed log nothing is sent or handed until a new life
begins, and a new life is numbered after the lives of `G`.

So a notice that `G` holds and that a row after `G` hands is a person's
(`HandedAfter.person`): a notice of flow code is handed only in the life it was sent in
(`Reachable.no_stale_flow`), and every notice that `G` holds was sent in one of its lives.
-/

namespace Contraagent.Notices

/-- Whether a row hands a session something: notices at a point (`handed`), or an answer
through the tool `ask` (`answered`). -/
@[simp] def hands : NoticeRow → Bool
  | .handed _ _ _ => true
  | .answered _ _ => true
  | _ => false

/-- The numbers of the notices a row hands a session: those of a `handed` row, and the answer
of an `answered` row; none of any other row. -/
def handedBy : NoticeRow → List Nat
  | .handed _ _ numbers => numbers
  | .answered _ n => [n]
  | _ => []

/-- Each row of `added`, the rows that follow `G`, that hands a session something (`hands`) is
of a life that began after `G`. -/
def HandedAfter (G added : List NoticeRow) : Prop :=
  ∀ A row B, added = A ++ row :: B → hands row = true → life G < life (G ++ A)

/-- `L` is `G` with rows after it, each `handed` row among them of a life that began after
`G`, and the current life of `L` began after `G` unless it ended. -/
def After (G L : List NoticeRow) : Prop :=
  ∃ added, L = G ++ added ∧ (closed L = true ∨ life G < life L) ∧ HandedAfter G added

theorem HandedAfter.nil (G : List NoticeRow) : HandedAfter G [] := by
  intro A _ B is
  cases A <;> simp at is

/-- Rows after `added` that hand nothing. -/
theorem HandedAfter.quiet {G added : List NoticeRow} (h : HandedAfter G added) (more : List NoticeRow)
    (none : ∀ row ∈ more, hands row = false) : HandedAfter G (added ++ more) := by
  intro A row B is handing
  rcases List.append_eq_append_iff.mp is with ⟨rest, inAdded, tail⟩ | ⟨rest, inA, tail⟩
  · have := none row (tail ▸ List.mem_append_right rest List.mem_cons_self)
    rw [handing] at this
    cases this
  · cases rest with
    | nil =>
      simp only [List.nil_append] at tail
      have := none row (tail ▸ List.mem_cons_self)
      rw [handing] at this
      cases this
    | cons first rest =>
      simp only [List.cons_append, List.cons.injEq] at tail
      obtain ⟨rfl, rest_is⟩ := tail
      exact h A _ rest inA handing

/-- Any rows after `added`, once a life after `G` began. -/
theorem HandedAfter.later {G added : List NoticeRow} (h : HandedAfter G added) (more : List NoticeRow)
    (later : life G < life (G ++ added)) : HandedAfter G (added ++ more) := by
  intro A row B is handing
  rcases List.append_eq_append_iff.mp is with ⟨rest, inAdded, _⟩ | ⟨rest, inA, tail⟩
  · rw [inAdded, ← List.append_assoc]
    simp only [life_append] at later ⊢
    omega
  · cases rest with
    | nil =>
      simp only [List.append_nil] at inA
      rw [← inA]
      exact later
    | cons first rest =>
      simp only [List.cons_append, List.cons.injEq] at tail
      obtain ⟨rfl, _⟩ := tail
      exact h A _ rest inA handing

/-- A row after `added`, of a life that began after `G`. -/
theorem HandedAfter.hand {G added : List NoticeRow} (h : HandedAfter G added) (row : NoticeRow)
    (later : life G < life (G ++ added)) : HandedAfter G (added ++ [row]) :=
  h.later [row] later

/-- The rows after `G` and then after `G ++ added`: each row that hands something is of a life
that began after `G`. -/
theorem HandedAfter.append {G added more : List NoticeRow} (first : HandedAfter G added)
    (second : HandedAfter (G ++ added) more) : HandedAfter G (added ++ more) := by
  intro A row B is handing
  rcases List.append_eq_append_iff.mp is with ⟨rest, inAdded, tail⟩ | ⟨rest, inA, tail⟩
  · have := second rest row B tail handing
    rw [inAdded, ← List.append_assoc]
    simp only [life_append] at this ⊢
    omega
  · cases rest with
    | nil =>
      simp only [List.nil_append] at tail
      have := second [] row B tail.symm handing
      simp only [List.append_nil] at inA
      rw [← inA]
      simp only [life_append, List.append_nil] at this ⊢
      omega
    | cons head rest =>
      simp only [List.cons_append, List.cons.injEq] at tail
      obtain ⟨rfl, rest_is⟩ := tail
      exact first A _ rest inA handing

/-- A log that ended its life is after itself. -/
theorem After.start (G : List NoticeRow) (ended : closed G = true) : After G G :=
  ⟨[], by simp, .inl ended, HandedAfter.nil G⟩

theorem After.send {G L : List NoticeRow} (h : After G L) (sender : NoticeSender) (text : String)
    (maxNotices maxLength : Option Nat) : After G (send sender text maxNotices maxLength L).1 := by
  obtain ⟨added, rfl, current, handed⟩ := h
  unfold Notices.send
  split
  · rename_i accepted
    have open_ : closed (G ++ added) = false := by
      unfold refusal at accepted
      split at accepted
      · cases accepted
      · rename_i ended; simpa using ended
    refine ⟨added ++ [.sent sender text none none], by simp, ?_, handed.quiet _ (by simp)⟩
    rcases current with ended | later
    · rw [open_] at ended; cases ended
    · right
      dsimp only
      simp only [life_append] at later ⊢
      simp [life]
      omega
  · rename_i reason refused
    unfold refuse
    cases sender
    · exact ⟨added, rfl, current, handed⟩
    · refine ⟨added ++ [.refused reason (recorded text maxLength).1 (recorded text maxLength).2 none none], by simp, ?_,
        handed.quiet _ (by simp)⟩
      dsimp only
      rcases current with ended | later
      · left
        rw [closed_append_row, ended]
        rfl
      · right
        simp only [life_append] at later ⊢
        simp [Notices.life]
        omega

theorem After.notify {G L : List NoticeRow} (h : After G L) (l : Option Nat) (id : NoticeId) (text : String)
    (maxNotices maxLength : Option Nat) : After G (notify l id text maxNotices maxLength L).1 := by
  obtain ⟨added, rfl, current, handed⟩ := h
  rcases notify_shapes l id text maxNotices maxLength (G ++ added) with same | ⟨reason, r, length, more⟩ | ⟨accepted, more⟩
  · rw [same]; exact ⟨added, rfl, current, handed⟩
  · rw [more]
    refine ⟨added ++ [.refused reason r length none (some id)], by simp, ?_, handed.quiet _ (by simp)⟩
    rcases current with ended | later
    · left
      rw [closed_append_row, ended]
      rfl
    · right
      simp only [life_append] at later ⊢
      simp [Notices.life]
      omega
  · rw [more]
    have open_ : closed (G ++ added) = false := by
      unfold refusal at accepted
      split at accepted
      · cases accepted
      · rename_i ended; simpa using ended
    refine ⟨added ++ [.sent .flow text none (some id)], by simp, ?_, handed.quiet _ (by simp)⟩
    rcases current with ended | later
    · rw [open_] at ended; cases ended
    · right
      simp only [life_append] at later ⊢
      simp [life]
      omega

theorem After.take {G L : List NoticeRow} (h : After G L) (session : String) (point : NoticePoint) :
    After G (take session point L).1 := by
  obtain ⟨added, rfl, current, handed⟩ := h
  unfold Notices.take
  split
  · exact ⟨added, rfl, current, handed⟩
  · rename_i open_
    dsimp only
    split
    · exact ⟨added, rfl, current, handed⟩
    · have later : life G < life (G ++ added) := by
        rcases current with ended | later
        · simp [ended] at open_
        · exact later
      refine ⟨added ++ [.handed session point (pending session (G ++ added))], by simp, ?_, handed.hand _ later⟩
      right
      dsimp only
      simp only [life_append] at later ⊢
      simp [life]
      omega

theorem After.close {G L : List NoticeRow} (h : After G L) : After G (close L) := by
  obtain ⟨added, rfl, current, handed⟩ := h
  unfold Notices.close
  split
  · exact ⟨added, rfl, current, handed⟩
  · refine ⟨added ++ [.closed], by simp, .inl ?_, handed.quiet _ (by simp)⟩
    rw [closed_append_row]
    rfl

theorem After.reopen {G L : List NoticeRow} (h : After G L) : After G (reopen L) := by
  obtain ⟨added, rfl, current, handed⟩ := h
  unfold Notices.reopen
  split
  · refine ⟨added ++ [.reopened], by simp, .inr ?_, handed.quiet _ (by simp)⟩
    simp only [life_append]
    simp [life]
    omega
  · exact ⟨added, rfl, current, handed⟩

theorem After.ask {G L : List NoticeRow} (h : After G L) (session : String) : After G (ask session L).1 := by
  rw [(ask_take session L).1]
  exact h.take session .read

theorem After.sendAnswer {G L : List NoticeRow} (h : After G L) (life question : Nat) (text : String) (ended : Bool) :
    After G (sendAnswer life question text ended L).1 := by
  obtain ⟨added, rfl, current, handed⟩ := h
  unfold Notices.sendAnswer
  split
  · exact ⟨added, rfl, current, handed⟩
  · split
    · refine ⟨added ++ [.refused .ended text none (some (life, question)) none], by simp, ?_, handed.quiet _ (by simp)⟩
      rcases current with ended | later
      · left
        rw [closed_append_row, ended]
        rfl
      · right
        simp only [life_append] at later ⊢
        simp [Notices.life]
        omega
    · rename_i open_
      refine ⟨added ++ [.sent .flow text (some (life, question)) none], by simp, ?_, handed.quiet _ (by simp)⟩
      rcases current with ended | later
      · simp [ended] at open_
      · right
        simp only [life_append] at later ⊢
        simp [Notices.life]
        omega

theorem After.handAnswer {G L : List NoticeRow} (h : After G L) (session : String) (life question : Nat) :
    After G (handAnswer session life question L).1 := by
  obtain ⟨added, rfl, current, handed⟩ := h
  unfold Notices.handAnswer
  split
  · exact ⟨added, rfl, current, handed⟩
  · rename_i open_
    split
    · exact ⟨added, rfl, current, handed⟩
    · split
      · exact ⟨added, rfl, current, handed⟩
      · rename_i n _ _
        have later : Notices.life G < Notices.life (G ++ added) := by
          rcases current with ended | later
          · simp [ended] at open_
          · exact later
        refine ⟨added ++ [.answered session n], by simp, .inr ?_, handed.hand _ later⟩
        simp only [life_append] at later ⊢
        simp [Notices.life]
        omega

/-- A notice that `G` holds and that a row after `G` hands, in a log the notices reach, is a
person's: a notice of flow code is handed only in the life it was sent in, and `G` holds only
lives before the row's. -/
theorem HandedAfter.person {G added : List NoticeRow} (h : HandedAfter G added) (reached : Reachable (G ++ added))
    {A B : List NoticeRow} {session : String} {point : NoticePoint} {numbers : List Nat}
    (is : added = A ++ .handed session point numbers :: B) {n : Nat} (held : n ∈ numbers)
    (sentBefore : n < sentCount G) : ∃ sent, (notices (G ++ added))[n]? = some ⟨.person, sent, none⟩ := by
  have later := h A _ B is rfl
  have log : G ++ added = (G ++ A) ++ .handed session point numbers :: B := by rw [is]; simp
  have inG : (notices (G ++ added))[n]? = (notices G)[n]? := by
    rw [notices_append]
    have : (notices G).length = sentCount G := by rw [notices, length_noticesFrom]
    rw [List.getElem?_append_left (by omega)]
  obtain ⟨notice, found⟩ : ∃ notice, (notices G)[n]? = some notice := by
    have : n < (notices G).length := by rw [notices, length_noticesFrom]; exact sentBefore
    exact ⟨_, List.getElem?_eq_getElem this⟩
  have lives := noticesFrom_lives 0 G notice (List.mem_of_getElem? found)
  have eligible_ := reached.handed_eligible log held
  unfold eligibleIn at eligible_
  rw [inG, found] at eligible_
  obtain ⟨sender, sent, answers⟩ := notice
  simp only [Notice.eligible, Bool.and_eq_true, Option.isNone_iff_eq_none] at eligible_
  obtain ⟨none_, _⟩ := eligible_
  subst none_
  cases sender with
  | person => exact ⟨sent, by rw [inG, found]⟩
  | flow =>
    have stale := reached.no_stale_flow log held (sent := sent) (answers := none) (by rw [inG, found])
    simp only at lives
    omega

/-- The end of the current life leaves the log closed. -/
theorem closed_close (log : List NoticeRow) : closed (close log) = true := by
  unfold Notices.close
  split
  · assumption
  · rw [closed_append_row]; rfl

/-- The notice of a `sent` row is numbered by the notices sent before it, from its sender and
in the life of the row. -/
theorem notices_at_sent (before after : List NoticeRow) (sender : NoticeSender) (text : String)
    (answers : Option (Nat × Nat)) {id : Option NoticeId} :
    (notices (before ++ .sent sender text answers id :: after))[sentCount before]? = some ⟨sender, life before, answers⟩ := by
  rw [notices_append]
  have : (notices before).length = sentCount before := by rw [notices, length_noticesFrom]
  rw [List.getElem?_append_right (by omega), this, Nat.sub_self]
  simp [noticesFrom]

/-- The notices of a log that are numbered below what a first part of it sent are those of
that part. -/
theorem notices_prefix (a b : List NoticeRow) {n : Nat} (lt : n < sentCount a) :
    (notices (a ++ b))[n]? = (notices a)[n]? := by
  rw [notices_append]
  have : (notices a).length = sentCount a := by rw [notices, length_noticesFrom]
  rw [List.getElem?_append_left (by omega)]

/-- A number handed at a row is of a notice sent before the row. -/
theorem Reachable.handed_sent {log before after : List NoticeRow} {session : String} {point : NoticePoint}
    {numbers : List Nat} (h : Reachable log) (is : log = before ++ .handed session point numbers :: after)
    {n : Nat} (held : n ∈ numbers) : n < sentCount before := by
  have early : Reachable (before ++ [.handed session point numbers]) := by
    rw [is] at h
    exact Reachable.prefix (b := after) (by simpa using h)
  have := eligibleIn_lt (early.handed_eligible (before := before) (after := []) rfl held)
  simpa [sentCount] using this

/-- info: 'Contraagent.Notices.HandedAfter.person' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms HandedAfter.person

end Contraagent.Notices
