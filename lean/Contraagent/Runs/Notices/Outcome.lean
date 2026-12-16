import Contraagent.Runs.Notices.After
import Contraagent.Runs.Notices.Caps

/-!
# What became of a notice of flow code

Of the description of a task's notices, in every log they reach (`Reachable`): the notices that
flow code sends with an id (`notify`), and what the log says became of each (`outcome`).

A life holds at most one notice of each id (`Reachable.once`). Sent again in the current life with
the same text, a notice with an id changes nothing and gives the same ticket (`notify_repeat`);
with another text it is refused `reused`, and the refusal is recorded with the id
(`notify_reused`). A resume follows the same rule: a send whose id the life of the task's record
names, of the text the log records, leaves the log as it is and gives that notice's ticket
(`notify_skipped`). Once the current life ended, `notify` sends nothing (`notify_closed_unsent`).

A ticket with a number names a notice of flow code that answers no question
(`notify_ticket_flow`), sent in the life the send named (`notify_ticket`). A refused ticket
numbers no notice (`notify_unnumbered`), and its outcome is its refusal (`outcome_refused`). The
outcome says what the log holds: a notice is `handed` exactly when a row of its life handed it to
a session (`Reachable.outcome_handed`), and `untaken` exactly when no row handed it and its life
ended (`outcome_untaken`). An outcome is final: every log that follows says the same
(`Reachable.outcome_final`, for each change `Reachable.outcome_send` and the others beside it, and
for every ticket that `notify` gives `Reachable.notify_final`). It holds of the notices of flow
code only, which a ticket names: a person's notice is handed in every life, so a later life may
hand a notice that an earlier one left untaken.

The rows between a log that leaves a ticket undecided and a later log that decides it hold a row
that hands its notice or a row that ends a life (`Reachable.outcome_decided`): a reader that waits
for the outcome wakes at a take or a round of `ask`, or at the step that ends the life. Once the
log is closed, or a later life began, the ticket of every notice sent before has an outcome
(`outcome_ended`), so the end of a life decides them all (`close_decides`).
-/

namespace Contraagent.Notices

/-! ## Rows with their life and the notices sent before them -/

theorem placed_append (first count : Nat) (a b : List NoticeRow) :
    placed first count (a ++ b) = placed first count a ++ placed (first + life a) (count + sentCount a) b := by
  induction a generalizing first count with
  | nil => simp [placed, life, sentCount]
  | cons row rest ih =>
    simp only [List.cons_append, placed, ih, List.cons.injEq, true_and]
    congr 2 <;> cases row <;> simp [life, sentCount] <;> omega

theorem placed_append_row (log : List NoticeRow) (row : NoticeRow) :
    placed 0 0 (log ++ [row]) = placed 0 0 log ++ [(life log, sentCount log, row)] := by
  simp [placed_append, placed]

/-- A placed row is a row of the log, with the life and the count of the rows before it. -/
theorem mem_placed {first count l c : Nat} {row : NoticeRow} {log : List NoticeRow}
    (held : (l, c, row) ∈ placed first count log) :
    ∃ before after, log = before ++ row :: after ∧ l = first + life before ∧ c = count + sentCount before := by
  induction log generalizing first count with
  | nil => simp [placed] at held
  | cons r rest ih =>
    simp only [placed, List.mem_cons] at held
    rcases held with is | held
    · simp only [Prod.mk.injEq] at is
      obtain ⟨rfl, rfl, rfl⟩ := is
      exact ⟨[], rest, rfl, by simp [life], by simp [sentCount]⟩
    · obtain ⟨before, after, rfl, hl, hc⟩ := ih held
      refine ⟨r :: before, after, rfl, ?_, ?_⟩ <;> cases r <;> simp [life, sentCount] at hl hc ⊢ <;> omega

theorem named_append_row (l : Nat) (i : String) (log : List NoticeRow) (row : NoticeRow) :
    named l i (log ++ [row]) = (named l i log).or (namedAt l i (life log, sentCount log, row)) := by
  simp [named, placed_append_row, List.findSome?_append]

/-- What a row says of a notice with an id that is a ticket's number: it is a `sent` row of flow
code with that id, of that life and after that many notices. -/
theorem namedAt_ok {l : Nat} {i : String} {p : Nat × Nat × NoticeRow} {record : String × Option Nat} {n : Nat}
    (h : namedAt l i p = some (record, .ok n)) : ∃ text, p = (l, n, .sent .flow text none (some i)) := by
  unfold namedAt at h
  split at h
  · split at h
    · rename_i same
      obtain ⟨rfl, rfl⟩ := same
      cases h
      exact ⟨_, rfl⟩
    · cases h
  · split at h <;> cases h
  · cases h

/-- The notice of a ticket that `named` gives is a notice of flow code of the life asked for, that
answers no question. -/
theorem named_ok {l : Nat} {i : String} {log : List NoticeRow} {record : String × Option Nat} {n : Nat}
    (h : named l i log = some (record, .ok n)) : (notices log)[n]? = some ⟨.flow, l, none⟩ := by
  obtain ⟨p, held, at_⟩ := List.exists_of_findSome?_eq_some h
  obtain ⟨text, rfl⟩ := namedAt_ok at_
  obtain ⟨before, after, rfl, hl, hc⟩ := mem_placed held
  simp only [Nat.zero_add] at hl hc
  subst hl hc
  exact notices_at_sent before after .flow text none

/-- A number the log holds a notice of is below the count of the notices sent. -/
theorem lt_of_notice {log : List NoticeRow} {n : Nat} {notice : Notice} (h : (notices log)[n]? = some notice) :
    n < sentCount log := by
  have := (List.getElem?_eq_some_iff.mp h).1
  rwa [notices, length_noticesFrom] at this

/-- A notice of a log is the same notice in every log that follows it. -/
theorem notice_prefix {L L' : List NoticeRow} (prefix_ : L <+: L') {n : Nat} {notice : Notice}
    (h : (notices L)[n]? = some notice) : (notices L')[n]? = some notice := by
  obtain ⟨added, rfl⟩ := prefix_
  rw [notices_prefix _ _ (lt_of_notice h)]
  exact h

/-- A notice was sent in a life the log reached. -/
theorem notice_life_le {log : List NoticeRow} {n : Nat} {notice : Notice} (h : (notices log)[n]? = some notice) :
    notice.life ≤ life log := by
  have := noticesFrom_lives 0 log notice (List.mem_of_getElem? h)
  omega

/-! ## Lives -/

/-- Rows that neither close nor reopen leave the current life and whether it ended. -/
theorem quiet_rows (a b : List NoticeRow) (quiet : ∀ row ∈ b, row ≠ .closed ∧ row ≠ .reopened) :
    closed (a ++ b) = closed a ∧ life (a ++ b) = life a := by
  induction b generalizing a with
  | nil => simp
  | cons row rest ih =>
    have ⟨not_closed, not_reopened⟩ := quiet row List.mem_cons_self
    have ⟨closed_, life_⟩ := ih (a ++ [row]) (fun r held => quiet r (List.mem_cons_of_mem _ held))
    rw [show a ++ row :: rest = (a ++ [row]) ++ rest by simp, closed_, life_, closed_append_row, life_append]
    refine ⟨?_, ?_⟩
    · cases row <;> simp_all [ends]
    · cases row <;> simp_all [Notices.life]

/-- A life that ended stays ended until a new life begins. -/
theorem closed_stays {a b : List NoticeRow} (ended : closed a = true) (same : life b = 0) : closed (a ++ b) = true := by
  induction b generalizing a with
  | nil => simpa using ended
  | cons row rest ih =>
    rw [show a ++ row :: rest = (a ++ [row]) ++ rest by simp]
    cases row with
    | reopened => simp [Notices.life] at same
    | _ => exact ih (by rw [closed_append_row, ended]; rfl) (by simpa [Notices.life] using same)

/-! ## Rows appended only while a life goes on -/

/-- Whether a change appends `row` only while the current life goes on: a notice sent, or notices
handed at a point. -/
def whileOpen : NoticeRow → Bool
  | .sent .. => true
  | .handed .. => true
  | _ => false

/-- What every log the notices reach keeps: each row that sends or hands a notice follows a log
whose current life goes on. -/
def OpenRows (log : List NoticeRow) : Prop :=
  ∀ before row after, log = before ++ row :: after → whileOpen row = true → closed before = false

theorem OpenRows.append {log : List NoticeRow} (h : OpenRows log) (row : NoticeRow)
    (fits : whileOpen row = true → closed log = false) : OpenRows (log ++ [row]) := by
  intro before r after is opens
  rcases split_last is.symm with ⟨rfl, rfl, rfl⟩ | ⟨rest, rfl, earlier⟩
  · exact fits opens
  · exact h before r rest earlier opens

theorem Reachable.openRows {log : List NoticeRow} (h : Reachable log) : OpenRows log := by
  induction h with
  | empty => intro before row after is; simp at is
  | send log sender text maxNotices maxLength _ ih =>
    unfold Notices.send
    split
    · rename_i accepted
      exact ih.append _ (fun _ => (refusal_none accepted).1)
    · unfold refuse
      cases sender
      · exact ih
      · exact ih.append _ (by simp [whileOpen])
  | take log session point _ ih =>
    unfold Notices.take
    split
    · exact ih
    · rename_i open_
      dsimp only
      split
      · exact ih
      · exact ih.append _ (fun _ => by simpa using open_)
  | close log _ ih =>
    unfold Notices.close
    split
    · exact ih
    · exact ih.append _ (by simp [whileOpen])
  | reopen log _ ih =>
    unfold Notices.reopen
    split
    · exact ih.append _ (by simp [whileOpen])
    · exact ih
  | sendAnswer log life question text ended _ ih =>
    unfold Notices.sendAnswer
    split
    · exact ih
    · split
      · exact ih.append _ (by simp [whileOpen])
      · rename_i open_
        exact ih.append _ (fun _ => by simp_all)
  | handAnswer log session life question _ ih =>
    unfold Notices.handAnswer
    split
    · exact ih
    · split
      · exact ih
      · split
        · exact ih
        · exact ih.append _ (by simp [whileOpen])
  | notify log l id text maxNotices maxLength _ _ ih =>
    rcases notify_shapes l id text maxNotices maxLength log with same | ⟨_, _, _, added⟩ | ⟨accepted, added⟩
    · rw [same]; exact ih
    · rw [added]; exact ih.append _ (by simp [whileOpen])
    · rw [added]; exact ih.append _ (fun _ => (refusal_none accepted).1)

/-! ## What `notify` appends -/

/-- What `notify` does under the side condition of `Reachable.notify`: it leaves the log as it
is, appends a refusal with its id, or, while the current life goes on, holds no notice of the id
and is the life asked for, appends the notice as sent with its id and gives its number. -/
theorem notify_sends (l : Option Nat) (id : Option String) (text : String) (maxNotices maxLength : Option Nat)
    (log : List NoticeRow) (side : l = some (life log) ∨ closed log = true) :
    (notify l id text maxNotices maxLength log).1 = log
    ∨ (∃ reason recorded length, (notify l id text maxNotices maxLength log).1
        = log ++ [.refused reason recorded length none id])
    ∨ (refusal text maxNotices maxLength log = none ∧ l = some (life log)
        ∧ (∀ i, id = some i → named (life log) i log = none)
        ∧ notify l id text maxNotices maxLength log = (log ++ [.sent .flow text none id], .ok (sentCount log))) := by
  unfold notify
  split
  · split
    · exact .inl rfl
    · exact .inr (.inl ⟨_, _, _, rfl⟩)
  · rename_i none_
    split
    · rename_i accepted
      have open_ := (refusal_none accepted).1
      have current : l = some (life log) := by
        rcases side with is | ended
        · exact is
        · rw [open_] at ended; cases ended
      refine .inr (.inr ⟨accepted, current, ?_, rfl⟩)
      intro i is
      subst current is
      simpa using none_
    · exact .inr (.inl ⟨_, _, _, rfl⟩)

/-! ## Once: a life holds one notice of each id -/

/-- Whether `row` is a `sent` row with the id `id`, which only flow code gives a notice. -/
def sentWithId (id : String) : NoticeRow → Bool
  | .sent _ _ _ (some i) => i == id
  | _ => false

/-- What every log the notices reach keeps, for each life `l` and id `i`: at most one `sent`
row of life `l` has the id `i`, and none while `named` finds no notice of the id in that life. -/
def IdsOnce (log : List NoticeRow) : Prop :=
  ∀ l i, ((placed 0 0 log).countP fun p => p.1 == l && sentWithId i p.2.2) ≤ 1 ∧
    (named l i log = none → ((placed 0 0 log).countP fun p => p.1 == l && sentWithId i p.2.2) = 0)

theorem IdsOnce.append {log : List NoticeRow} (h : IdsOnce log) (row : NoticeRow)
    (fits : ∀ i, sentWithId i row = true → (∃ text, row = .sent .flow text none (some i)) ∧ named (life log) i log = none) :
    IdsOnce (log ++ [row]) := by
  intro l i
  obtain ⟨le, none_⟩ := h l i
  rw [placed_append_row, List.countP_append, named_append_row]
  by_cases hit : (life log == l && sentWithId i row) = true
  · simp only [Bool.and_eq_true, beq_iff_eq] at hit
    obtain ⟨rfl, sw⟩ := hit
    obtain ⟨⟨text, rfl⟩, fresh⟩ := fits i sw
    rw [none_ fresh, fresh]
    simp [namedAt, sentWithId]
  · simp only [List.countP_singleton, hit]
    refine ⟨by simpa using le, fun gone => by simpa using none_ (Option.or_eq_none_iff.mp gone).1⟩

theorem IdsOnce.empty : IdsOnce [] := by
  intro l i; simp [placed]

theorem IdsOnce.send {log : List NoticeRow} (h : IdsOnce log) (sender : NoticeSender) (text : String)
    (maxNotices maxLength : Option Nat) : IdsOnce (send sender text maxNotices maxLength log).1 := by
  unfold Notices.send
  split
  · exact h.append _ (by simp [sentWithId])
  · unfold refuse
    cases sender
    · exact h
    · exact h.append _ (by simp [sentWithId])

theorem IdsOnce.take {log : List NoticeRow} (h : IdsOnce log) (session : String) (point : NoticePoint) :
    IdsOnce (take session point log).1 := by
  unfold Notices.take
  split
  · exact h
  · dsimp only
    split
    · exact h
    · exact h.append _ (by simp [sentWithId])

theorem IdsOnce.close {log : List NoticeRow} (h : IdsOnce log) : IdsOnce (close log) := by
  unfold Notices.close
  split
  · exact h
  · exact h.append _ (by simp [sentWithId])

theorem IdsOnce.reopen {log : List NoticeRow} (h : IdsOnce log) : IdsOnce (reopen log) := by
  unfold Notices.reopen
  split
  · exact h.append _ (by simp [sentWithId])
  · exact h

theorem IdsOnce.sendAnswer {log : List NoticeRow} (h : IdsOnce log) (life question : Nat) (text : String)
    (ended : Bool) : IdsOnce (sendAnswer life question text ended log).1 := by
  unfold Notices.sendAnswer
  split
  · exact h
  · split
    · exact h.append _ (by simp [sentWithId])
    · exact h.append _ (by simp [sentWithId])

theorem IdsOnce.handAnswer {log : List NoticeRow} (h : IdsOnce log) (session : String) (life question : Nat) :
    IdsOnce (handAnswer session life question log).1 := by
  unfold Notices.handAnswer
  split
  · exact h
  · split
    · exact h
    · split
      · exact h
      · exact h.append _ (by simp [sentWithId])

/-- A notice of flow code with an id whose id takes effect in the current life, or that comes to
a log whose current life ended, keeps one notice of each id in each life. -/
theorem IdsOnce.notify {log : List NoticeRow} (h : IdsOnce log) (l : Option Nat) (id : Option String) (text : String)
    (maxNotices maxLength : Option Nat) (side : l = some (life log) ∨ closed log = true) :
    IdsOnce (notify l id text maxNotices maxLength log).1 := by
  rcases notify_sends l id text maxNotices maxLength log side with same | ⟨_, _, _, added⟩ | ⟨_, _, fresh, is⟩
  · rw [same]; exact h
  · rw [added]; exact h.append _ (by simp [sentWithId])
  · rw [is]
    refine h.append _ fun i sw => ?_
    cases id with
    | none => simp [sentWithId] at sw
    | some j =>
      simp only [sentWithId, beq_iff_eq] at sw
      subst sw
      exact ⟨⟨text, rfl⟩, fresh j rfl⟩

theorem Reachable.idsOnce {log : List NoticeRow} (h : Reachable log) : IdsOnce log := by
  induction h with
  | empty => exact IdsOnce.empty
  | send log sender text maxNotices maxLength _ ih => exact ih.send sender text maxNotices maxLength
  | take log session point _ ih => exact ih.take session point
  | close log _ ih => exact ih.close
  | reopen log _ ih => exact ih.reopen
  | sendAnswer log life question text ended _ ih => exact ih.sendAnswer life question text ended
  | handAnswer log session life question _ ih => exact ih.handAnswer session life question
  | notify log l id text maxNotices maxLength _ side ih => exact ih.notify l id text maxNotices maxLength side

/-- A life holds at most one notice of flow code of each id: of the rows of life `l`, at most one
is a `sent` row with the id `i`, whatever flow code sent, in any order and under any caps, and
however often a resume ran it again. -/
theorem Reachable.once {log : List NoticeRow} (h : Reachable log) (l : Nat) (i : String) :
    ((placed 0 0 log).countP fun p => p.1 == l && sentWithId i p.2.2) ≤ 1 :=
  (h.idsOnce l i).1

/-! ## Tickets -/

/-- The ticket of a number that `notify` gives names a notice of flow code that answers no
question. -/
theorem notify_ticket_flow {l : Option Nat} {id : Option String} {text : String} {maxNotices maxLength : Option Nat}
    {log : List NoticeRow} {n : Nat} (h : (notify l id text maxNotices maxLength log).2 = .ok n) :
    ∃ l₀, (notices (notify l id text maxNotices maxLength log).1)[n]? = some ⟨.flow, l₀, none⟩ := by
  revert h
  unfold notify
  split
  · rename_i record ticket found
    cases l with
    | none => simp at found
    | some l₀ =>
      cases id with
      | none => simp at found
      | some i =>
        simp only at found
        split
        · intro h
          simp only at h
          subst h
          exact ⟨l₀, named_ok found⟩
        · intro h; cases h
  · split
    · intro h
      simp only [Except.ok.injEq] at h
      subst h
      exact ⟨life log, by simpa using notices_at_sent log [] .flow text none (id := id)⟩
    · intro h; cases h

/-- The ticket of a number that `notify` gives, under the side condition of `Reachable.notify`,
names a notice of flow code that answers no question, sent in the life asked for. -/
theorem notify_ticket {l : Option Nat} {id : Option String} {text : String} {maxNotices maxLength : Option Nat}
    {log : List NoticeRow} (side : l = some (life log) ∨ closed log = true) {n : Nat}
    (h : (notify l id text maxNotices maxLength log).2 = .ok n) :
    ∃ l₀, l = some l₀ ∧ (notices (notify l id text maxNotices maxLength log).1)[n]? = some ⟨.flow, l₀, none⟩ := by
  revert h
  unfold notify
  split
  · rename_i record ticket found
    cases l with
    | none => simp at found
    | some l₀ =>
      cases id with
      | none => simp at found
      | some i =>
        simp only at found
        split
        · intro h
          simp only at h
          subst h
          exact ⟨l₀, rfl, named_ok found⟩
        · intro h; cases h
  · split
    · rename_i accepted
      intro h
      simp only [Except.ok.injEq] at h
      subst h
      have open_ := (refusal_none accepted).1
      have current : l = some (life log) := by
        rcases side with is | ended
        · exact is
        · rw [open_] at ended; cases ended
      exact ⟨life log, current, by simpa using notices_at_sent log [] .flow text none (id := id)⟩
    · intro h; cases h

/-- A refused ticket numbers no notice: the send that gave it sent nothing. -/
theorem notify_unnumbered {l : Option Nat} {id : Option String} {text : String} {maxNotices maxLength : Option Nat}
    {log : List NoticeRow} {reason : NoticeRefusal} (h : (notify l id text maxNotices maxLength log).2 = .error reason) :
    sentCount (notify l id text maxNotices maxLength log).1 = sentCount log := by
  revert h
  unfold notify
  split
  · split
    · intro _; rfl
    · intro _; simp [sentCount]
  · split
    · intro h; cases h
    · intro _; simp [sentCount]

/-- What a row that hands a notice is. -/
theorem handsNotice_handed {n : Nat} {row : NoticeRow} (h : handsNotice n row = true) :
    ∃ session point numbers, row = .handed session point numbers ∧ n ∈ numbers := by
  cases row with
  | handed session point numbers => exact ⟨session, point, numbers, rfl, by simpa [handsNotice] using h⟩
  | _ => simp [handsNotice] at h

/-! ## Truthful: the outcome says what the log holds -/

/-- The outcome of a refused ticket is its refusal, in every log. -/
theorem outcome_refused (log : List NoticeRow) (reason : NoticeRefusal) :
    outcome log (.error reason) = some (.refused reason) := rfl

/-- A notice of flow code that answers no question, sent in life `l`, is `handed` exactly when a
row of life `l` handed it to a session. -/
theorem Reachable.outcome_handed {log : List NoticeRow} (h : Reachable log) {n l : Nat}
    (sent : (notices log)[n]? = some ⟨.flow, l, none⟩) :
    outcome log (.ok n) = some .handed ↔
      ∃ before session point numbers after, log = before ++ .handed session point numbers :: after
        ∧ n ∈ numbers ∧ life before = l := by
  constructor
  · intro handed
    simp only [outcome] at handed
    by_cases any : log.any (handsNotice n) = true
    · obtain ⟨row, held, hands⟩ := List.any_eq_true.mp any
      obtain ⟨session, point, numbers, rfl, hit⟩ := handsNotice_handed hands
      obtain ⟨before, after, is⟩ := List.append_of_mem held
      exact ⟨before, session, point, numbers, after, is, hit, (h.no_stale_flow is hit sent).symm⟩
    · rw [ite_eq_right any, sent] at handed
      simp only at handed
      split at handed <;> cases handed
  · rintro ⟨before, session, point, numbers, after, is, hit, -⟩
    have any : log.any (handsNotice n) = true :=
      List.any_eq_true.mpr ⟨.handed session point numbers, by rw [is]; simp, by simpa [handsNotice] using hit⟩
    simp [outcome, any]

/-- A notice of flow code that answers no question, sent in life `l`, is `untaken` exactly when no
row handed it and its life ended: a later life began, or it is the current life and it ended. -/
theorem outcome_untaken {log : List NoticeRow} {n l : Nat} (sent : (notices log)[n]? = some ⟨.flow, l, none⟩) :
    outcome log (.ok n) = some .untaken ↔
      (∀ row ∈ log, handsNotice n row = false) ∧ (l < life log ∨ (l = life log ∧ closed log = true)) := by
  have ended_iff : lifeEnded l log = true ↔ (l < life log ∨ (l = life log ∧ closed log = true)) := by
    simp [lifeEnded]
  simp only [outcome]
  by_cases any : log.any (handsNotice n) = true
  · obtain ⟨row, held, hands⟩ := List.any_eq_true.mp any
    rw [ite_eq_left any]
    constructor
    · intro is; cases is
    · intro ⟨none_, _⟩; rw [none_ row held] at hands; cases hands
  · rw [ite_eq_right any, sent]
    have none_ : ∀ row ∈ log, handsNotice n row = false := by
      simpa using any
    simp only
    split
    · rename_i e
      exact ⟨fun _ => ⟨none_, ended_iff.mp e⟩, fun _ => rfl⟩
    · rename_i e
      exact ⟨fun is => (by cases is), fun ⟨_, ended⟩ => (e (ended_iff.mpr ended)).elim⟩

/-! ## Final: an outcome stays -/

/-- No row after a log hands a notice of flow code whose life ended in that log. -/
theorem Reachable.unhanded_after {L added : List NoticeRow} (h : Reachable (L ++ added)) {n l : Nat}
    {answers : Option (Nat × Nat)} (sent : (notices L)[n]? = some ⟨.flow, l, answers⟩)
    (ended : lifeEnded l L = true) : ∀ row ∈ added, handsNotice n row = false := by
  intro row held
  cases hands : handsNotice n row with
  | false => rfl
  | true =>
    exfalso
    obtain ⟨session, point, numbers, rfl, hit⟩ := handsNotice_handed hands
    obtain ⟨A, C, rfl⟩ := List.append_of_mem held
    have whole : L ++ (A ++ .handed session point numbers :: C) = (L ++ A) ++ .handed session point numbers :: C := by
      simp
    have stale := h.no_stale_flow whole hit (notice_prefix (List.prefix_append _ _) sent)
    have open_ := h.openRows _ _ _ whole rfl
    rw [life_append] at stale
    unfold lifeEnded at ended
    simp only [Bool.or_eq_true, decide_eq_true_eq, Bool.and_eq_true, beq_iff_eq] at ended
    rcases ended with lt | ⟨eq_, closed_⟩
    · omega
    · rw [closed_stays closed_ (by omega)] at open_
      cases open_

/-- An outcome is final: once the log decides what became of a ticket's notice of flow code, every
log that follows it, by any changes, says the same. -/
theorem Reachable.outcome_final {L L' : List NoticeRow} (h : Reachable L') (prefix_ : L <+: L') {t : NoticeTicket}
    (flow : ∀ n, t = .ok n → ∃ l answers, (notices L)[n]? = some ⟨.flow, l, answers⟩)
    {o : NoticeOutcome} (decided : outcome L t = some o) : outcome L' t = some o := by
  obtain ⟨added, rfl⟩ := prefix_
  cases t with
  | error reason => exact decided
  | ok n =>
    obtain ⟨l, answers, sent⟩ := flow n rfl
    simp only [outcome] at decided ⊢
    rw [List.any_append]
    by_cases any : L.any (handsNotice n) = true
    · rw [ite_eq_left any] at decided
      rw [any, Bool.true_or, ite_eq_left rfl]
      exact decided
    · rw [ite_eq_right any, sent] at decided
      simp only at decided
      split at decided
      · rename_i ended
        obtain rfl := (Option.some.inj decided).symm
        have later : added.any (handsNotice n) = false := by simpa using h.unhanded_after sent ended
        simp only [Bool.not_eq_true] at any
        rw [any, later, notice_prefix (List.prefix_append _ _) sent]
        have : lifeEnded l (L ++ added) = true := by
          unfold lifeEnded at ended ⊢
          simp only [Bool.or_eq_true, decide_eq_true_eq, Bool.and_eq_true, beq_iff_eq, life_append] at ended ⊢
          rcases ended with lt | ⟨eq_, closed_⟩
          · omega
          · by_cases more : life added = 0
            · exact .inr ⟨by omega, closed_stays closed_ more⟩
            · omega
        simp [this]
      · cases decided

/-- An outcome stays through each change of the log. -/
theorem Reachable.outcome_step {L next : List NoticeRow} (h : Reachable next)
    (grows : next = L ∨ ∃ row, next = L ++ [row]) {t : NoticeTicket}
    (flow : ∀ n, t = .ok n → ∃ l answers, (notices L)[n]? = some ⟨.flow, l, answers⟩)
    {o : NoticeOutcome} (decided : outcome L t = some o) : outcome next t = some o := by
  refine h.outcome_final ?_ flow decided
  rcases grows with rfl | ⟨row, rfl⟩
  · exact List.prefix_refl _
  · exact List.prefix_append _ _

theorem Reachable.outcome_send {L : List NoticeRow} (h : Reachable L) (sender : NoticeSender) (text : String)
    (maxNotices maxLength : Option Nat) {t : NoticeTicket}
    (flow : ∀ n, t = .ok n → ∃ l answers, (notices L)[n]? = some ⟨.flow, l, answers⟩)
    {o : NoticeOutcome} (decided : outcome L t = some o) :
    outcome (Notices.send sender text maxNotices maxLength L).1 t = some o :=
  (Reachable.send L sender text maxNotices maxLength h).outcome_step (send_appends sender text maxNotices maxLength L) flow decided

theorem Reachable.outcome_take {L : List NoticeRow} (h : Reachable L) (session : String) (point : NoticePoint)
    {t : NoticeTicket} (flow : ∀ n, t = .ok n → ∃ l answers, (notices L)[n]? = some ⟨.flow, l, answers⟩)
    {o : NoticeOutcome} (decided : outcome L t = some o) : outcome (Notices.take session point L).1 t = some o :=
  (Reachable.take L session point h).outcome_step (take_appends session point L) flow decided

theorem Reachable.outcome_close {L : List NoticeRow} (h : Reachable L)
    {t : NoticeTicket} (flow : ∀ n, t = .ok n → ∃ l answers, (notices L)[n]? = some ⟨.flow, l, answers⟩)
    {o : NoticeOutcome} (decided : outcome L t = some o) : outcome (Notices.close L) t = some o :=
  (Reachable.close L h).outcome_step (close_appends L) flow decided

theorem Reachable.outcome_reopen {L : List NoticeRow} (h : Reachable L)
    {t : NoticeTicket} (flow : ∀ n, t = .ok n → ∃ l answers, (notices L)[n]? = some ⟨.flow, l, answers⟩)
    {o : NoticeOutcome} (decided : outcome L t = some o) : outcome (Notices.reopen L) t = some o :=
  (Reachable.reopen L h).outcome_step (reopen_appends L) flow decided

theorem Reachable.outcome_sendAnswer {L : List NoticeRow} (h : Reachable L) (life question : Nat) (text : String)
    (ended : Bool) {t : NoticeTicket}
    (flow : ∀ n, t = .ok n → ∃ l answers, (notices L)[n]? = some ⟨.flow, l, answers⟩)
    {o : NoticeOutcome} (decided : outcome L t = some o) :
    outcome (Notices.sendAnswer life question text ended L).1 t = some o :=
  (Reachable.sendAnswer L life question text ended h).outcome_step (sendAnswer_appends life question text ended L) flow decided

theorem Reachable.outcome_handAnswer {L : List NoticeRow} (h : Reachable L) (session : String) (life question : Nat)
    {t : NoticeTicket} (flow : ∀ n, t = .ok n → ∃ l answers, (notices L)[n]? = some ⟨.flow, l, answers⟩)
    {o : NoticeOutcome} (decided : outcome L t = some o) :
    outcome (Notices.handAnswer session life question L).1 t = some o :=
  (Reachable.handAnswer L session life question h).outcome_step (handAnswer_appends session life question L) flow decided

theorem Reachable.outcome_notify {L : List NoticeRow} (h : Reachable L) (l : Option Nat) (id : Option String)
    (text : String) (maxNotices maxLength : Option Nat) (side : l = some (life L) ∨ closed L = true)
    {t : NoticeTicket} (flow : ∀ n, t = .ok n → ∃ l answers, (notices L)[n]? = some ⟨.flow, l, answers⟩)
    {o : NoticeOutcome} (decided : outcome L t = some o) :
    outcome (Notices.notify l id text maxNotices maxLength L).1 t = some o :=
  (Reachable.notify L l id text maxNotices maxLength h side).outcome_step (notify_appends l id text maxNotices maxLength L)
    flow decided

/-- The outcome of every ticket that `notify` gives is final: once a log after the send decides it,
every log that follows says the same. -/
theorem Reachable.notify_final {log L L' : List NoticeRow} (h : Reachable L') {l : Option Nat} {id : Option String}
    {text : String} {maxNotices maxLength : Option Nat} (after : (Notices.notify l id text maxNotices maxLength log).1 <+: L)
    (later : L <+: L') {o : NoticeOutcome}
    (decided : outcome L (Notices.notify l id text maxNotices maxLength log).2 = some o) :
    outcome L' (Notices.notify l id text maxNotices maxLength log).2 = some o := by
  refine h.outcome_final later (fun n is => ?_) decided
  obtain ⟨l₀, sent⟩ := notify_ticket_flow is
  exact ⟨l₀, none, notice_prefix after sent⟩

/-! ## Decided by these rows -/

/-- A row that sends a notice, among rows that sent one. -/
theorem sent_row {b : List NoticeRow} (some_ : sentCount b ≠ 0) : ∃ row ∈ b, whileOpen row = true := by
  induction b with
  | nil => simp [sentCount] at some_
  | cons row rest ih =>
    cases row with
    | sent => exact ⟨_, List.mem_cons_self, rfl⟩
    | _ =>
      obtain ⟨r, held, opens⟩ := ih (by simpa [sentCount] using some_)
      exact ⟨r, List.mem_cons_of_mem _ held, opens⟩

/-- What decides a ticket: when a log leaves the outcome of a ticket open and a later log has it,
the rows between them hold a row that hands its notice to a session or the end of a life, a
`closed` or a `reopened` row. A refused ticket is never open. So a reader that waits for the
outcome wakes at a take or a round of `ask` that hands the notice, or at the step that ends its
life. -/
theorem Reachable.outcome_decided {L added : List NoticeRow} (h : Reachable (L ++ added)) {t : NoticeTicket}
    (undecided : outcome L t = none) {o : NoticeOutcome} (decided : outcome (L ++ added) t = some o) :
    ∃ n, t = .ok n ∧ ∃ row ∈ added, handsNotice n row = true ∨ row = .closed ∨ row = .reopened := by
  cases t with
  | error reason => cases undecided
  | ok n =>
    refine ⟨n, rfl, ?_⟩
    by_cases found : ∃ row ∈ added, handsNotice n row = true ∨ row = .closed ∨ row = .reopened
    · exact found
    · exfalso
      simp only [not_exists, not_and, not_or, Bool.not_eq_true] at found
      obtain ⟨closed_, life_⟩ := quiet_rows L added (fun row held => (found row held).2)
      have later : added.any (handsNotice n) = false := by
        simpa using fun row held => (found row held).1
      simp only [outcome] at undecided decided
      rw [List.any_append, later, Bool.or_false] at decided
      by_cases any : L.any (handsNotice n) = true
      · rw [any] at undecided; cases undecided
      · simp only [Bool.not_eq_true] at any
        simp only [any, Bool.false_eq_true, ↓reduceIte] at undecided decided
        have ended_same : ∀ x, lifeEnded x (L ++ added) = lifeEnded x L := by
          intro x; unfold lifeEnded; rw [closed_, life_]
        by_cases early : n < sentCount L
        · rw [notices_prefix _ _ early] at decided
          obtain ⟨notice, is⟩ : ∃ notice, (notices L)[n]? = some notice :=
            ⟨_, List.getElem?_eq_getElem (by rw [notices, length_noticesFrom]; exact early)⟩
          rw [is] at undecided decided
          simp only [ended_same] at decided
          simp only at undecided
          rw [decided] at undecided
          cases undecided
        · have gone : (notices L)[n]? = none := by
            apply List.getElem?_eq_none
            rw [notices, length_noticesFrom]
            omega
          split at decided
          · rename_i notice is
            split at decided
            · rename_i ended
              have more : sentCount added ≠ 0 := by
                have := lt_of_notice is
                rw [sentCount_append] at this
                omega
              obtain ⟨row, held, opens⟩ := sent_row more
              obtain ⟨A, C, rfl⟩ := List.append_of_mem held
              have whole : L ++ (A ++ row :: C) = (L ++ A) ++ row :: C := by simp
              have open_ := h.openRows _ _ _ whole opens
              have quietA := quiet_rows L A (fun r held => found r (by simp [held]) |>.2)
              rw [quietA.1] at open_
              -- the notice was sent after `L`, in its current life
              rw [notices_append, List.getElem?_append_right (by rw [notices, length_noticesFrom]; omega)] at is
              unfold lifeEnded at ended
              rw [life_, closed_] at ended
              have lives := noticesFrom_lives (life L) _ notice (List.mem_of_getElem? is)
              have quiet_life : life (A ++ row :: C) = 0 := by
                have := life_; rw [life_append] at this; omega
              rw [quiet_life] at lives
              simp only [Bool.or_eq_true, decide_eq_true_eq, Bool.and_eq_true, beq_iff_eq] at ended
              rcases ended with lt | ⟨-, closed_L⟩
              · omega
              · rw [closed_L] at open_
                cases open_
            · cases decided
          · cases decided

/-! ## Ended: the end of a life decides its tickets -/

/-- Once the log is closed, or a later life began than the one a notice was sent in, the notice's
ticket has an outcome. -/
theorem outcome_ended {log : List NoticeRow} {n : Nat} {notice : Notice} (sent : (notices log)[n]? = some notice)
    (ended : closed log = true ∨ notice.life < life log) : outcome log (.ok n) ≠ none := by
  have le := notice_life_le sent
  simp only [outcome]
  by_cases any : log.any (handsNotice n) = true
  · simp [any]
  · rw [ite_eq_right any, sent]
    have : lifeEnded notice.life log = true := by
      unfold lifeEnded
      simp only [Bool.or_eq_true, decide_eq_true_eq, Bool.and_eq_true, beq_iff_eq]
      rcases ended with closed_ | lt
      · by_cases eq_ : notice.life = life log
        · exact .inr ⟨eq_, closed_⟩
        · exact .inl (by omega)
      · exact .inl lt
    simp [this]

/-- The end of the current life decides the ticket of every notice sent so far. -/
theorem close_decides {log : List NoticeRow} {n : Nat} (sent : n < sentCount log) :
    outcome (close log) (.ok n) ≠ none := by
  have notices_same : notices (close log) = notices log := by
    unfold Notices.close
    split
    · rfl
    · rw [notices_append]; simp [noticesFrom]
  have held : n < (notices (close log)).length := by
    rw [notices_same, notices, length_noticesFrom]; exact sent
  exact outcome_ended (List.getElem?_eq_getElem held) (.inl (closed_close log))

/-! ## Repeat and skipped: a notice of an id is sent once -/

/-- What a send that is not refused records of its text: all of it. -/
theorem recorded_accepted {text : String} {maxNotices maxLength : Option Nat} {log : List NoticeRow}
    (accepted : refusal text maxNotices maxLength log = none) : recorded text maxLength = (text, none) := by
  have fits := (refusal_none accepted).2.2
  unfold recorded
  split
  · rename_i cap
    have := fits cap rfl
    rw [ite_eq_right (by omega)]
  · rfl

/-- `refusal` never gives `reused`, which only `notify` decides. -/
theorem refusal_not_reused (text : String) (maxNotices maxLength : Option Nat) (log : List NoticeRow) :
    refusal text maxNotices maxLength log ≠ some .reused := by
  unfold refusal
  split
  · simp
  · split
    · simp
    · split <;> simp

/-- Skipped, the rule a resume follows: when life `l` holds a notice of the id `i`, a send of the
same text with that id leaves the log as it is and gives that notice's ticket. -/
theorem notify_skipped {log : List NoticeRow} {l : Nat} {i text : String} {maxNotices maxLength : Option Nat}
    {record : String × Option Nat} {ticket : NoticeTicket} (found : named l i log = some (record, ticket))
    (same : record = recorded text maxLength) :
    notify (some l) (some i) text maxNotices maxLength log = (log, ticket) := by
  simp [notify, found, same]

/-- A send with an id whose life holds a notice of that id of another text is refused `reused`, and
the refusal is recorded with the id. -/
theorem notify_reused {log : List NoticeRow} {l : Nat} {i text : String} {maxNotices maxLength : Option Nat}
    {record : String × Option Nat} {ticket : NoticeTicket} (found : named l i log = some (record, ticket))
    (other : record ≠ recorded text maxLength) :
    notify (some l) (some i) text maxNotices maxLength log
      = (log ++ [.refused .reused (recorded text maxLength).1 (recorded text maxLength).2 none (some i)], .error .reused) := by
  simp [notify, found, other]

/-- Once the current life ended, `notify` sends no notice. -/
theorem notify_closed_unsent (l : Option Nat) (id : Option String) (text : String) (maxNotices maxLength : Option Nat)
    {log : List NoticeRow} (ended : closed log = true) :
    sentCount (notify l id text maxNotices maxLength log).1 = sentCount log := by
  rcases notify_shapes l id text maxNotices maxLength log with same | ⟨_, _, _, added⟩ | ⟨accepted, _⟩
  · rw [same]
  · rw [added]; simp [sentCount]
  · have := (refusal_none accepted).1
    rw [ended] at this; cases this

/-- Repeat: in the current life `l`, a send with the id `i` that is not refused `reused`, sent
again with the same text and the same cap of length, under any cap of count, changes nothing and
gives the same ticket. -/
theorem notify_repeat {log : List NoticeRow} {l : Nat} (current : life log = l) (i text : String)
    (maxNotices maxNotices' maxLength : Option Nat)
    (fresh : (notify (some l) (some i) text maxNotices maxLength log).2 ≠ .error .reused) :
    notify (some l) (some i) text maxNotices' maxLength (notify (some l) (some i) text maxNotices maxLength log).1
      = notify (some l) (some i) text maxNotices maxLength log := by
  cases found : named l i log with
  | some entry =>
    obtain ⟨record, ticket⟩ := entry
    by_cases same : record = recorded text maxLength
    · rw [notify_skipped found same, notify_skipped found same]
    · rw [notify_reused found same] at fresh
      exact absurd rfl fresh
  | none =>
    cases refused : refusal text maxNotices maxLength log with
    | none =>
      have first : notify (some l) (some i) text maxNotices maxLength log
          = (log ++ [.sent .flow text none (some i)], .ok (sentCount log)) := by
        simp [notify, found, refused]
      have now : named l i (log ++ [.sent .flow text none (some i)]) = some ((text, none), .ok (sentCount log)) := by
        rw [named_append_row, found, current]
        simp [namedAt]
      rw [first]
      exact notify_skipped now (recorded_accepted refused).symm
    | some reason =>
      have first : notify (some l) (some i) text maxNotices maxLength log
          = (log ++ [.refused reason (recorded text maxLength).1 (recorded text maxLength).2 none (some i)],
              .error reason) := by
        simp [notify, found, refused]
      have not_reused : reason ≠ .reused := by
        intro is; subst is; exact refusal_not_reused text maxNotices maxLength log refused
      have now : named l i (log ++ [.refused reason (recorded text maxLength).1 (recorded text maxLength).2 none (some i)])
          = some (recorded text maxLength, .error reason) := by
        rw [named_append_row, found, current]
        simp [namedAt, not_reused]
      rw [first]
      exact notify_skipped now rfl


/-- The notice an id names in a life stays the one it names in every log that follows. -/
theorem named_prefix {L L' : List NoticeRow} (prefix_ : L <+: L') {l : Nat} {i : String}
    {entry : (String × Option Nat) × NoticeTicket} (found : named l i L = some entry) : named l i L' = some entry := by
  obtain ⟨added, rfl⟩ := prefix_
  have first : (placed 0 0 L).findSome? (namedAt l i) = some entry := found
  show (placed 0 0 (L ++ added)).findSome? (namedAt l i) = some entry
  rw [placed_append, List.findSome?_append, first]
  rfl

/-- A send with an id that adds no row to the log found, in the life it named, a notice of the id
with the same text as the log records it, and gave that notice's ticket. -/
theorem notify_unchanged {log : List NoticeRow} {l : Nat} {i text : String} {maxNotices maxLength : Option Nat}
    (same : (notify (some l) (some i) text maxNotices maxLength log).1 = log) :
    named l i log = some (recorded text maxLength, (notify (some l) (some i) text maxNotices maxLength log).2) := by
  cases found : named l i log with
  | some entry =>
    obtain ⟨record, ticket⟩ := entry
    by_cases is : record = recorded text maxLength
    · rw [notify_skipped found is, is]
    · rw [notify_reused found is] at same
      simpa using congrArg List.length same
  | none =>
    have grew : (notify (some l) (some i) text maxNotices maxLength log).1 ≠ log := by
      simp only [notify, found]
      split <;> simp
    exact absurd same grew

/-- info: 'Contraagent.Notices.Reachable.once' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Reachable.once

/-- info: 'Contraagent.Notices.Reachable.outcome_handed' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Reachable.outcome_handed

/-- info: 'Contraagent.Notices.outcome_untaken' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms outcome_untaken

/-- info: 'Contraagent.Notices.Reachable.outcome_final' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Reachable.outcome_final

/-- info: 'Contraagent.Notices.Reachable.notify_final' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Reachable.notify_final

/-- info: 'Contraagent.Notices.Reachable.outcome_decided' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Reachable.outcome_decided

/-- info: 'Contraagent.Notices.outcome_ended' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms outcome_ended

/-- info: 'Contraagent.Notices.notify_repeat' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms notify_repeat

/-- info: 'Contraagent.Notices.notify_reused' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms notify_reused

/-- info: 'Contraagent.Notices.notify_skipped' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms notify_skipped

end Contraagent.Notices
