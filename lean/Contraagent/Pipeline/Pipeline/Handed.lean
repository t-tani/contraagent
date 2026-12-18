import Contraagent.Pipeline.Pipeline.Cancel
import Contraagent.Pipeline.Pipeline.Rows
import Contraagent.Execution.Journal.Recorded

/-!
# A skipped task's record holds all that its sessions were handed

The notices half of what a resume rests on, with no hypothesis about sessions. A resume skips a
task on its key's last journal row (`resumeSkip_sound`), whatever notices or answers the life the
row records was handed (`resumeSkip_ignores_notified`). A resume reads only rows that an append of
the journal's log was given (`journalRows_recorded`): the row the run appended at a `result`
event of an earlier invocation, whole or cut, or the row of an attempt of a running task that the
run was appending as an invocation ended, each from the key's notices log as it was then
(`recordAttempt`). The life the row records is the current life of that log, `N`.

Of every row an append was given, when the row is ok, every row that the run writes after `N`
and that hands a session something, notices at a point (`handed`) or an answer through the tool
`ask` (`answered`), is of a later life (`KeptLife`). In the invocation that recorded the row, a
take, an ask or the tool's handing of an answer is made only while a task of the key runs, and
after the result no task of the key runs again: the queue does not retry an ok result, and it
holds no other task of the key, for every task it holds is the one the graph made of its key,
with the id `uuid4` made for it (`Guarded`). The row of a cut append of a notices log that the
resume reads is one a change the run made as the invocation ended appends (`CutWrites`): a take or
a handing of an answer only of a task that ran, so of a later life (`cutRow_handedAfter`), and
none of the task whose row the run was appending, whose sessions had ended. A later invocation
begins with every notices log closed, and the first task of the key it queues begins a new life
before any session of the key (`Reachable.after`).

So, when the queue's skip accepts a task, the key's row in the invocation's `lastRows` is a row
the run recorded in an earlier invocation from the key's notices log `N`, read from the journal's
log as the invocation began, and every row that hands a session of the recorded life a notice or
an answer, before the row or after it in any invocation, is a row of `N`, which holds every
notice and answer it hands, sent before it (`Invocations.skip_handed_recorded`). The notices and
answers the recorded life was handed, a person's and flow code's alike, are part of the record:
the resume compares none of them. The queue's skip accepted the task of every `finished` event of
a `skipped` result in the queue's log, for no runner returns `skipped`
(`Reachable.skipped_accepted`), so the same holds of it (`Invocations.skipped_handed_recorded`).

That the queue does not retry an ok result is the runner's promise, one of the premises of a
task's end (`PipelineState.Reachable.done`): an outcome that is ok has a stop the queue does not
retry. The queue retries by the stop alone (`QueueConfig.retryOn`), and the run retries only the
stops of `RETRY_ON` (`api_error`, `no_output`, `launch_failed`), which no ok result has. Without
it, a result the queue retries would run the task again in the same life; when that attempt ends
`deferred`, it records no row, and its sessions may have been handed notices or answers that the
earlier row's log does not hold.

The theorems assume of the outside what the run's other theorems do: the ids `uuid4` made in
each invocation do not collide.
-/

namespace Contraagent

variable {cause : CancelCause}

namespace PipelineState

open QueueState

/-! ## A key's notices after a call of the queue -/

/-- What the run does to a key's log as it handles one event appends rows that hand nothing. -/
theorem noticeStep_appends_one (key : Key) (event : QueueEvent) (log : List NoticeRow) :
    ∃ added, noticeStep key log event = log ++ added ∧ ∀ row ∈ added, Notices.hands row = false := by
  cases event with
  | queued task =>
    simp only [noticeStep]
    split
    · rcases Notices.reopen_appends log with same | ⟨row, more⟩
      · exact ⟨[], by simp [same], by simp⟩
      · refine ⟨[row], more, ?_⟩
        unfold Notices.reopen at more
        split at more
        · simp at more; subst more; simp
        · simp at more
    · exact ⟨[], by simp, by simp⟩
  | ended result attempt =>
    simp only [noticeStep]
    split
    · rcases Notices.close_appends log with same | ⟨row, more⟩
      · exact ⟨[], by simp [same], by simp⟩
      · refine ⟨[row], more, ?_⟩
        unfold Notices.close at more
        split at more
        · simp at more
        · simp at more; subst more; simp
    · exact ⟨[], by simp, by simp⟩
  | deferred task cause =>
    simp only [noticeStep]
    split
    · rcases Notices.close_appends log with same | ⟨row, more⟩
      · exact ⟨[], by simp [same], by simp⟩
      · refine ⟨[row], more, ?_⟩
        unfold Notices.close at more
        split at more
        · simp at more
        · simp at more; subst more; simp
    · exact ⟨[], by simp, by simp⟩
  | _ => exact ⟨[], by simp [noticeStep], by simp⟩

/-- Notices of flow code with ids append rows that hand nothing. -/
theorem Placed.quiet {log next : List NoticeRow} (h : Placed log next) :
    ∃ added, next = log ++ added ∧ ∀ row ∈ added, Notices.hands row = false := by
  obtain ⟨added, is, rows⟩ := h.appends
  refine ⟨added, is, fun row mem => ?_⟩
  rcases rows row mem with ⟨_, _, rfl⟩ | ⟨_, _, _, _, rfl⟩ <;> rfl

/-- What the run does to a key's log as it handles events appends rows that hand nothing. -/
theorem NoticeSteps.appends {key : Key} {events : List QueueEvent} {log next : List NoticeRow}
    (h : NoticeSteps key events log next) : ∃ added, next = log ++ added ∧ ∀ row ∈ added, Notices.hands row = false := by
  induction h with
  | nil => exact ⟨[], by simp, by simp⟩
  | @cons event rest log mid next placed _ ih =>
    obtain ⟨first, isFirst, quietFirst⟩ := noticeStep_appends_one key event log
    obtain ⟨middle, isMiddle, quietMiddle⟩ := placed.quiet
    obtain ⟨later, isLater, quietLater⟩ := ih
    refine ⟨first ++ middle ++ later, by rw [isLater, isMiddle, isFirst]; simp, fun row mem => ?_⟩
    simp only [List.mem_append] at mem
    rcases mem with (inFirst | inMiddle) | inLater
    · exact quietFirst row inFirst
    · exact quietMiddle row inMiddle
    · exact quietLater row inLater

/-- From a closed log, the first event that tells of a task of the key as queued begins a new
life. -/
theorem NoticeSteps.reopens {key : Key} {events : List QueueEvent} {log next : List NoticeRow}
    (h : NoticeSteps key events log next) (ended : Notices.closed log = true) (some : 1 ≤ queuedOf key events) :
    ∃ added, next = log ++ added ∧ 1 ≤ Notices.life added := by
  induction h with
  | nil => simp [queuedOf] at some
  | @cons event rest log mid next placed steps ih =>
    have split := queuedOf_append key [event] rest
    simp only [List.cons_append, List.nil_append] at split
    obtain ⟨middle, isMiddle, _⟩ := placed.appends
    by_cases this : ∃ task, event = .queued task ∧ task.key = key
    · obtain ⟨task, rfl, its⟩ := this
      obtain ⟨later, isLater, _⟩ := steps.appends
      refine ⟨.reopened :: middle ++ later, ?_, by simp [Notices.life_append, Notices.life]⟩
      simp only [noticeStep, its, ↓reduceIte, Notices.reopen, ended] at isMiddle
      rw [isLater, isMiddle]
      simp
    · have restSome : 1 ≤ queuedOf key rest := by
        have : queuedOf key [event] = 0 := by
          cases event with
          | queued task =>
            have : task.key ≠ key := fun eq => this ⟨task, rfl, eq⟩
            simp [queuedOf, this]
          | _ => simp [queuedOf]
        omega
      have same : noticeStep key log event = log := by
        cases event with
        | queued task =>
          have : task.key ≠ key := fun eq => this ⟨task, rfl, eq⟩
          simp [noticeStep, this]
        | ended result attempt =>
          simp only [noticeStep]
          split
          · simp [Notices.close, ended]
          · rfl
        | deferred task cause =>
          simp only [noticeStep]
          split
          · simp [Notices.close, ended]
          · rfl
        | _ => rfl
      rw [same] at placed isMiddle
      have closedMid : Notices.closed mid = true :=
        placed.keeps (Notices.closed · = true) (fun _ _ _ _ _ _ _ over => by rw [Notices.notify_closed]; exact over) ended
      obtain ⟨added, isAdded, life⟩ := ih closedMid restSome
      refine ⟨middle ++ added, by rw [isAdded, isMiddle, List.append_assoc], ?_⟩
      simp only [Notices.life_append]
      omega

/-! ## What keeps a recorded life from being handed more -/

/-- What makes sure that no session of `key` is handed a notice or an answer in the life that a
recorded log ended with, the log now being `L` with the rows `X` after the recorded log: a later
life began; or the queue holds no task of the key, the log is closed and the queue's log tells of
no task of the key as queued, so that the next task of the key begins a new life; or the
queue's log tells of a task of the key as queued, whose id the queue knows and holds no task
of, so that, the graph holding one task of the key, the queue holds no task of the key in the
invocation any longer. -/
def Guarded (q : QueueState) (key : Key) (L X : List NoticeRow) : Prop :=
  1 ≤ Notices.life X
  ∨ ((∀ e ∈ q.queued ++ q.running, e.task.key ≠ key) ∧ Notices.closed L = true ∧ queuedOf key q.log = 0)
  ∨ (∃ task, task.key = key ∧ QueueEvent.queued task ∈ q.log ∧ task.id ∈ q.known
      ∧ ∀ e ∈ q.queued ++ q.running, e.task.id ≠ task.id)

/-- A wake of waiting tasks keeps it: the queue holds the same tasks, log and ids. -/
theorem Guarded.woken {q t : QueueState} {key : Key} {L X : List NoticeRow} (h : Guarded q key L X)
    (woken : Woken q t) : Guarded t key L X := by
  have tasks : ∀ e ∈ t.queued ++ t.running, ∃ old ∈ q.queued ++ q.running, old.task = e.task := by
    intro e mem
    rcases List.mem_append.mp mem with qd | rn
    · obtain ⟨old, held, task, _, _⟩ := woken.queued_from e qd
      exact ⟨old, List.mem_append_left _ held, task⟩
    · rw [woken.running] at rn
      exact ⟨e, List.mem_append_right _ rn, rfl⟩
  rcases h with life | ⟨none_, closed, zero⟩ | ⟨task, its, told, known, alone⟩
  · exact .inl life
  · refine .inr (.inl ⟨fun e mem => ?_, closed, by rw [woken.log]; exact zero⟩)
    obtain ⟨old, held, task⟩ := tasks e mem
    rw [← task]
    exact none_ old held
  · refine .inr (.inr ⟨task, its, by rw [woken.log]; exact told, by rw [woken.known]; exact known, fun e mem => ?_⟩)
    obtain ⟨old, held, same⟩ := tasks e mem
    rw [← same]
    exact alone old held

/-- A call of the queue that keeps what `Moved` says, and what the run does with the events it
added. -/
theorem Guarded.moved {q q' : QueueState} {key : Key} {L X : List NoticeRow} {events : List QueueEvent}
    {next : List NoticeRow} (h : Guarded q key L X) (moved : Moved q q') (log : q'.log = events.reverse ++ q.log)
    (steps : NoticeSteps key events L next) :
    ∃ added, next = L ++ added
      ∧ (∀ row ∈ added, Notices.hands row = false)
      ∧ Guarded q' key (L ++ added) (X ++ added) := by
  obtain ⟨added, is, quiet⟩ := steps.appends
  refine ⟨added, is, quiet, ?_⟩
  rcases h with later | ⟨none, ended, notQueued⟩ | ⟨task, its, told, known, unheld⟩
  · left
    simp only [Notices.life_append]
    omega
  · by_cases some : 1 ≤ queuedOf key events
    · obtain ⟨added', is', life'⟩ := steps.reopens ended some
      rw [is] at is'
      have := List.append_cancel_left is'
      subst this
      left
      simp only [Notices.life_append]
      omega
    · have zero : queuedOf key events = 0 := by omega
      right; left
      refine ⟨fun e mem its => ?_, ?_, ?_⟩
      · have count : queuedOf key q'.log = 0 := by
          rw [log, queuedOf_append, queuedOf_reverse, zero, notQueued]
        -- A task the queue holds is one it held, or a new one its log tells of as queued.
        rcases List.mem_append.mp mem with queued | running
        · rcases moved.queued e queued with ⟨old, held, _, okey, _⟩ | ⟨old, held, _, okey, _, _⟩ | fresh
          · exact none old (List.mem_append_left _ held) (okey.trans its)
          · exact none old (List.mem_append_right _ held) (okey.trans its)
          · obtain ⟨task, _, tkey, told⟩ := fresh.2.2
            have := queuedOf_pos told (tkey.trans its)
            omega
        · rcases moved.running e running with ⟨old, held, _, okey, _⟩ | fresh
          · exact none old held (okey.trans its)
          · obtain ⟨task, _, tkey, told⟩ := fresh.2.2
            have := queuedOf_pos told (tkey.trans its)
            omega
      · rw [← is]
        exact steps.closed ended zero
      · rw [log, queuedOf_append, queuedOf_reverse, zero, notQueued]
  · right; right
    obtain ⟨knownAfter, unheldAfter⟩ := moved.unheld known unheld
    exact ⟨task, its, moved.log.subset told, knownAfter, unheldAfter⟩

/-- A change of the queue that keeps its log, the ids it knows, and the id and the key of each
task it holds. -/
theorem Guarded.same {q q' : QueueState} {key : Key} {L X : List NoticeRow} (h : Guarded q key L X)
    (log : q'.log = q.log) (known : q'.known = q.known)
    (entries : ∀ e ∈ q'.queued ++ q'.running, ∃ old ∈ q.queued ++ q.running, old.task.id = e.task.id
      ∧ old.task.key = e.task.key) : Guarded q' key L X := by
  rcases h with later | ⟨none, ended, notQueued⟩ | ⟨task, its, told, tknown, unheld⟩
  · exact .inl later
  · refine .inr (.inl ⟨fun e mem its => ?_, ended, by rw [log]; exact notQueued⟩)
    obtain ⟨old, held, _, okey⟩ := entries e mem
    exact none old held (okey.trans its)
  · refine .inr (.inr ⟨task, its, by rw [log]; exact told, by rw [known]; exact tknown, fun e mem same => ?_⟩)
    obtain ⟨old, held, oid, _⟩ := entries e mem
    exact unheld old held (oid.trans same)

/-- The end of the current life. -/
theorem Guarded.close {q : QueueState} {key : Key} {L X : List NoticeRow} (h : Guarded q key L X) :
    ∃ added, Notices.close L = L ++ added ∧ (∀ row ∈ added, Notices.hands row = false)
      ∧ Guarded q key (L ++ added) (X ++ added) := by
  have closed := Notices.closed_close L
  have shape : ∃ added, Notices.close L = L ++ added
      ∧ ∀ row ∈ added, Notices.hands row = false := by
    unfold Notices.close
    split
    · exact ⟨[], by simp, by simp⟩
    · exact ⟨[.closed], rfl, by simp⟩
  obtain ⟨added, is, quiet⟩ := shape
  refine ⟨added, is, quiet, ?_⟩
  rcases h with later | ⟨none, _, notQueued⟩ | third
  · left
    simp only [Notices.life_append]
    omega
  · right; left
    exact ⟨none, by rw [← is]; exact closed, notQueued⟩
  · exact .inr (.inr third)

/-- A send of a notice. -/
theorem Guarded.send {q : QueueState} {key : Key} {L X : List NoticeRow} (h : Guarded q key L X)
    (sender : NoticeSender) (text : String) (maxNotices maxLength : Option Nat) :
    ∃ added, (Notices.send sender text maxNotices maxLength L).1 = L ++ added
      ∧ (∀ row ∈ added, Notices.hands row = false)
      ∧ Guarded q key (L ++ added) (X ++ added) := by
  have shape : ∃ added, (Notices.send sender text maxNotices maxLength L).1 = L ++ added
      ∧ Notices.life added = 0 ∧ ∀ row ∈ added, Notices.hands row = false := by
    unfold Notices.send
    split
    · exact ⟨[.sent sender text none none], rfl, by simp [Notices.life], by simp⟩
    · unfold Notices.refuse
      cases sender
      · exact ⟨[], by simp, by simp [Notices.life], by simp⟩
      · exact ⟨[.refused _ _ _ _ _], rfl, by simp [Notices.life], by simp⟩
  obtain ⟨added, is, lives, quiet⟩ := shape
  refine ⟨added, is, quiet, ?_⟩
  rcases h with later | ⟨none, ended, notQueued⟩ | third
  · left
    simp only [Notices.life_append]
    omega
  · right; left
    refine ⟨none, ?_, notQueued⟩
    rw [← is]
    exact send_closed_stays _ _ _ _ ended
  · exact .inr (.inr third)

/-- Rows that hand nothing at any point and begin no life, and that leave an ended log ended. -/
theorem Guarded.quiet {q : QueueState} {key : Key} {L X : List NoticeRow} (h : Guarded q key L X)
    (added : List NoticeRow) (lives : Notices.life added = 0)
    (stays : Notices.closed L = true → Notices.closed (L ++ added) = true) : Guarded q key (L ++ added) (X ++ added) := by
  rcases h with later | ⟨none, ended, notQueued⟩ | third
  · left
    simp only [Notices.life_append]
    omega
  · exact .inr (.inl ⟨none, stays ended, notQueued⟩)
  · exact .inr (.inr third)

/-- An answer. -/
theorem Guarded.sendAnswer {q : QueueState} {key : Key} {L X : List NoticeRow} (h : Guarded q key L X)
    (life question : Nat) (text : String) (ended : Bool) :
    ∃ added, (Notices.sendAnswer life question text ended L).1 = L ++ added
      ∧ (∀ row ∈ added, Notices.hands row = false)
      ∧ Guarded q key (L ++ added) (X ++ added) := by
  have shape : ∃ added, (Notices.sendAnswer life question text ended L).1 = L ++ added
      ∧ Notices.life added = 0 ∧ ∀ row ∈ added, Notices.hands row = false := by
    unfold Notices.sendAnswer
    split
    · exact ⟨[], by simp, by simp [Notices.life], by simp⟩
    · split
      · exact ⟨[_], rfl, by simp [Notices.life], by simp⟩
      · exact ⟨[_], rfl, by simp [Notices.life], by simp⟩
  obtain ⟨added, is, lives, quiet⟩ := shape
  refine ⟨added, is, quiet, h.quiet added lives fun ended => ?_⟩
  rw [← is]
  exact sendAnswer_closed_stays _ _ _ _ ended

/-- The tool's handing of an answer: it begins no life. -/
theorem Guarded.handAnswer {q : QueueState} {key : Key} {L X : List NoticeRow} (h : Guarded q key L X)
    (session : String) (life question : Nat) :
    ∃ added, (Notices.handAnswer session life question L).1 = L ++ added
      ∧ Guarded q key (L ++ added) (X ++ added) := by
  have shape : ∃ added, (Notices.handAnswer session life question L).1 = L ++ added
      ∧ Notices.life added = 0 := by
    unfold Notices.handAnswer
    split
    · exact ⟨[], by simp, by simp [Notices.life]⟩
    · split
      · exact ⟨[], by simp, by simp [Notices.life]⟩
      · split
        · exact ⟨[], by simp, by simp [Notices.life]⟩
        · exact ⟨[_], rfl, by simp [Notices.life]⟩
  obtain ⟨added, is, lives⟩ := shape
  refine ⟨added, is, h.quiet added lives fun ended => ?_⟩
  rw [← is]
  exact handAnswer_closed_stays _ _ _ ended

/-- While a task of the key runs, when the queue holds each key's task with the one id its log
tells of it as queued with, a life after the recorded one began: the take of a session's
notices and the tool's handing of an answer hand only in a later life. -/
theorem Guarded.later {q : QueueState} {key : Key} {L X : List NoticeRow} (h : Guarded q key L X)
    (runs : ∃ e ∈ q.running, e.task.key = key)
    (oneId : ∀ e ∈ q.queued ++ q.running, ∀ task, QueueEvent.queued task ∈ q.log →
      task.key = e.task.key → task.id = e.task.id) : 1 ≤ Notices.life X := by
  obtain ⟨e, running, its⟩ := runs
  rcases h with later | ⟨none, _, _⟩ | ⟨task, tkey, told, _, unheld⟩
  · exact later
  · exact absurd its (none e (List.mem_append_right _ running))
  · exact absurd (oneId e (List.mem_append_right _ running) task told (tkey.trans its.symm)).symm
      (unheld e (List.mem_append_right _ running))

/-- A new life. -/
theorem Guarded.reopen {q : QueueState} {key : Key} {L X : List NoticeRow} (h : Guarded q key L X) :
    ∃ added, Notices.reopen L = L ++ added ∧ (∀ row ∈ added, Notices.hands row = false)
      ∧ Guarded q key (L ++ added) (X ++ added) := by
  unfold Notices.reopen
  split
  · refine ⟨[.reopened], rfl, by simp, .inl ?_⟩
    simp only [Notices.life_append]
    simp [Notices.life]
  · exact ⟨[], by simp, by simp, by simpa using h⟩

/-! ## The keys that have a notices log -/

theorem withNotices_logged {cfg : PipelineConfig} (s : PipelineState) (changed key : Key) (change : List NoticeRow → List NoticeRow)
    (had : (s.notices.lookup key).isSome = true ∨ key = changed) :
    ((s.withNotices cfg changed change).notices.lookup key).isSome = true := by
  show (((changed, (s.noticesLog changed).changeRows cfg.noticeFormat change) :: s.notices.filter (·.1 != changed)).lookup key).isSome = true
  rw [lookup_set]
  split
  · rfl
  · rename_i other
    rcases had with had | same
    · exact had
    · exact absurd same other

theorem place_logged {cfg : PipelineConfig} (s : PipelineState) (placed key : Key) {fails : Bool}
    (had : (s.notices.lookup key).isSome = true) : ((s.place cfg placed fails).notices.lookup key).isSome = true := by
  rcases place_cases cfg s placed fails with ⟨_, is⟩ | ⟨_, is⟩ <;> rw [is]
  · exact had
  show ((s.withNotices cfg placed _).notices.lookup key).isSome = true
  exact withNotices_logged s placed key _ (.inl had)

theorem handle_logged (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (event : QueueEvent) (key : Key)
    (had : (s.notices.lookup key).isSome = true ∨ ∃ task, event = .queued task ∧ task.key = key) :
    ((handle cfg env s event).notices.lookup key).isSome = true := by
  rcases had with had | ⟨task, rfl, its⟩
  · cases event with
    | queued task => exact withNotices_logged _ _ _ _ (.inl had)
    | start task attempt running slots =>
      simp only [handle]
      split
      · exact place_logged _ _ _ (by split <;> exact had)
      · exact place_logged _ _ _ (by split <;> exact had)
    | ended result attempt =>
      show (((((s.finishLife cfg result.task.key).withNotices cfg result.task.key Notices.close).unmarkEnded
        result.task.key).place cfg result.task.key (env.placeFails result.task.key)).notices.lookup key).isSome = true
      exact place_logged _ _ _ (withNotices_logged (s.finishLife cfg _) _ _ _ (.inl had))
    | deferred task cause =>
      show (((((s.finishLife cfg task.key).withNotices cfg task.key Notices.close).unmarkDeferred
        task.key).place cfg task.key (env.placeFails task.key)).notices.lookup key).isSome = true
      exact place_logged _ _ _ (withNotices_logged (s.finishLife cfg _) _ _ _ (.inl had))
    | asked task number =>
      show ((s.wakeAnswered cfg task.key number).notices.lookup key).isSome = true
      rw [wakeAnswered_shape]
      exact had
    | _ => exact had
  · exact withNotices_logged _ _ _ _ (.inr its.symm)

theorem handleAll_logged (cfg : PipelineConfig) (env : PipelineEnv) (key : Key) :
    ∀ (events : List QueueEvent) (s : PipelineState),
      ((s.notices.lookup key).isSome = true ∨ ∃ task, QueueEvent.queued task ∈ events ∧ task.key = key) →
      ((events.foldl (handle cfg env) s).notices.lookup key).isSome = true := by
  intro events
  induction events with
  | nil =>
    intro s had
    rcases had with had | ⟨_, mem, _⟩
    · exact had
    · cases mem
  | cons event rest ih =>
    intro s had
    simp only [List.foldl_cons]
    by_cases now : ∃ task, event = .queued task ∧ task.key = key
    · exact ih _ (.inl (handle_logged cfg env s event key (.inr now)))
    · rcases had with had | ⟨task, mem, its⟩
      · exact ih _ (.inl (handle_logged cfg env s event key (.inl had)))
      · rcases List.mem_cons.mp mem with first | later
        · exact absurd ⟨task, first.symm, its⟩ now
        · exact ih _ (.inr ⟨task, later, its⟩)

/-- Every key that the queue's log tells of as queued has a notices log. -/
def QueuedLogged (s : PipelineState) : Prop :=
  ∀ task, QueueEvent.queued task ∈ s.queue.log → (s.notices.lookup task.key).isSome = true

theorem QueuedLogged.withQueue {s : PipelineState} (h : QueuedLogged s) (cfg : PipelineConfig) (env : PipelineEnv)
    {q : QueueState} {rest : List QueueEvent} (log : q.log = rest ++ s.queue.log) : QueuedLogged (s.withQueue cfg env q) := by
  intro task mem
  rw [withQueue_log] at mem
  unfold PipelineState.withQueue
  rw [addedEvents_of log]
  refine handleAll_logged cfg env task.key _ _ ?_
  rw [log] at mem
  rcases List.mem_append.mp mem with new | old
  · exact .inr ⟨task, List.mem_reverse.mpr new, rfl⟩
  · exact .inl (h task old)

theorem QueuedLogged.withNotices {cfg : PipelineConfig} {s : PipelineState} (h : QueuedLogged s) (key : Key)
    (change : List NoticeRow → List NoticeRow) : QueuedLogged (s.withNotices cfg key change) :=
  fun task mem => withNotices_logged s key task.key change (.inl (h task mem))

/-! ## The rows the run recorded -/

/-- Of a row the run gave the journal: the key has a notices log; the run recorded the row
from a log `N` of the key (`recordAttempt`), and the key's log is `N` with rows `X` after it;
and when the row is ok or `cancelled`, so that the queue does not run the task again in its life,
each row of `X` that hands a session a notice or an answer is of a life
after the recorded one, and no session of the key is handed anything in the recorded life any more
(`Guarded`). -/
def KeptRow (cfg : PipelineConfig) (s : PipelineState) (R : JournalRow) : Prop :=
  (s.notices.lookup R.key).isSome = true ∧
    ∃ N X, (∃ result attempt filledAfter filledFile life, result.task.key = R.key
        ∧ R = recordAttempt result attempt filledAfter filledFile life N)
      ∧ s.noticesOf cfg R.key = N ++ X
      ∧ (R.ok = true ∨ R.stop = Stop.cancelled → Notices.HandedAfter N X ∧ Guarded s.queue R.key (N ++ X) X)

/-- The journal's log is one that appends reached from an empty file, each written whole or cut
(`Log.Reachable`), and of every row an append was given, what `KeptRow` says. A resume reads
only rows an append was given (`journalRows_recorded`). -/
def KeptLife (cfg : PipelineConfig) (s : PipelineState) : Prop :=
  s.LogsEnded ∧
    ∃ handed : List JournalRow, Log.Reachable s.journal (handed.map cfg.format.render) ∧ ∀ R ∈ handed, KeptRow cfg s R

/-- A change that keeps the journal and, of each row, what `KeptRow` says, and leaves the last
line of every notices log and emitted rows log ended. -/
theorem KeptLife.rows {cfg : PipelineConfig} {s t : PipelineState} (h : KeptLife cfg s)
    (journal : t.journal = s.journal) (ended : t.LogsEnded) (rows : ∀ R, KeptRow cfg s R → KeptRow cfg t R) :
    KeptLife cfg t := by
  obtain ⟨_, handed, reached, kept⟩ := h
  exact ⟨ended, handed, by rw [journal]; exact reached, fun R mem => rows R (kept R mem)⟩

/-- A row the run recorded, in a state with the same queue and the same notices logs. -/
theorem KeptRow.same {cfg : PipelineConfig} {s t : PipelineState} {R : JournalRow} (h : KeptRow cfg s R) (queue : t.queue = s.queue)
    (notices : t.notices = s.notices) : KeptRow cfg t R := by
  obtain ⟨logged, N, X, recorded, is, kept⟩ := h
  have look : t.noticesOf cfg R.key = s.noticesOf cfg R.key := by unfold noticesOf noticesLog; rw [notices]
  exact ⟨by rw [notices]; exact logged, N, X, recorded, by rw [look]; exact is, by rw [queue]; exact kept⟩

/-- A row the run recorded, in a state with the same notices logs whose queue only woke waiting
tasks. -/
theorem KeptRow.woken {cfg : PipelineConfig} {s t : PipelineState} {R : JournalRow} (h : KeptRow cfg s R)
    (woken : Woken s.queue t.queue) (notices : t.notices = s.notices) : KeptRow cfg t R := by
  obtain ⟨logged, N, X, recorded, is, kept⟩ := h
  have look : t.noticesOf cfg R.key = s.noticesOf cfg R.key := by unfold noticesOf noticesLog; rw [notices]
  exact ⟨by rw [notices]; exact logged, N, X, recorded, by rw [look]; exact is,
    fun ok => ⟨(kept ok).1, (kept ok).2.woken woken⟩⟩

theorem KeptLife.woken {cfg : PipelineConfig} {s t : PipelineState} (h : KeptLife cfg s)
    (journal : t.journal = s.journal) (woken : Woken s.queue t.queue) (notices : t.notices = s.notices)
    (emitted : t.emitted = s.emitted) : KeptLife cfg t :=
  h.rows journal (h.1.same notices emitted) fun _ kept => kept.woken woken notices

theorem KeptLife.same {cfg : PipelineConfig} {s t : PipelineState} (h : KeptLife cfg s)
    (journal : t.journal = s.journal) (queue : t.queue = s.queue) (notices : t.notices = s.notices)
    (emitted : t.emitted = s.emitted) : KeptLife cfg t :=
  h.rows journal (h.1.same notices emitted) fun _ kept => kept.same queue notices

/-- What a call of the queue that keeps what `Moved` says, and the run's handling of the events
it added, do to the notices log of the key of a recorded row. -/
theorem kept_moved {cfg : PipelineConfig} {s : PipelineState} {q : QueueState} {events : List QueueEvent}
    (moved : Moved s.queue q) (log : q.log = events.reverse ++ s.queue.log) {R : JournalRow} {N X : List NoticeRow}
    (notices : s.noticesOf cfg R.key = N ++ X)
    (kept : R.ok = true ∨ R.stop = Stop.cancelled → Notices.HandedAfter N X ∧ Guarded s.queue R.key (N ++ X) X)
    {next : List NoticeRow} (steps : NoticeSteps R.key events (s.noticesOf cfg R.key) next) :
    ∃ X', next = N ++ X'
      ∧ (R.ok = true ∨ R.stop = Stop.cancelled → Notices.HandedAfter N X' ∧ Guarded q R.key (N ++ X') X') := by
  rw [notices] at steps
  by_cases plain : R.ok = true ∨ R.stop = Stop.cancelled
  · obtain ⟨handed, guarded⟩ := kept plain
    obtain ⟨added, grown, quietAdded, guardedAfter⟩ := guarded.moved moved log steps
    refine ⟨X ++ added, by rw [grown, List.append_assoc], fun _ => ⟨handed.quiet _ quietAdded, ?_⟩⟩
    rw [← List.append_assoc]
    exact guardedAfter
  · obtain ⟨added, grown, _⟩ := steps.appends
    exact ⟨X ++ added, by rw [grown, List.append_assoc], fun no => absurd no plain⟩

/-- A row the run recorded, after a call of the queue that keeps what `Moved` says, and the run's
handling of the events it added. -/
theorem KeptRow.moved {cfg : PipelineConfig} {s : PipelineState} (ended : s.LogsEnded) (env : PipelineEnv)
    {q : QueueState} (moved : Moved s.queue q) {events : List QueueEvent} (added : addedEvents s.queue q = events)
    (log : q.log = events.reverse ++ s.queue.log) {R : JournalRow} (h : KeptRow cfg s R) :
    KeptRow cfg (s.withQueue cfg env q) R := by
  obtain ⟨logged, N, X, recorded, notices, kept⟩ := h
  refine ⟨?_, ?_⟩
  · unfold PipelineState.withQueue
    exact handleAll_logged cfg env _ _ _ (.inl logged)
  · have steps := withQueue_noticesOf cfg env s ended q R.key
    rw [added] at steps
    obtain ⟨X', grown, keptAfter⟩ := kept_moved moved log notices kept steps
    exact ⟨N, X', recorded, grown, fun ok => ⟨(keptAfter ok).1, (keptAfter ok).2.woken (withQueue_queue cfg env s q)⟩⟩

/-- A call of the queue that keeps what `Moved` says and adds no result to its log, with what
the run does with the events it added. -/
theorem KeptLife.withQueue {cfg : PipelineConfig} {s : PipelineState} (h : KeptLife cfg s) (env : PipelineEnv)
    {q : QueueState} (moved : Moved s.queue q) {rest : List QueueEvent} (log : q.log = rest ++ s.queue.log)
    (quiet : ∀ event ∈ rest, event.records = false) : KeptLife cfg (s.withQueue cfg env q) := by
  have journal : (s.withQueue cfg env q).journal = s.journal := by
    unfold PipelineState.withQueue
    rw [addedEvents_of log]
    exact handleAll_journal cfg env _ _ fun event mem => quiet event (List.mem_reverse.mp mem)
  exact h.rows journal (h.1.withQueue cfg env q) fun R kept =>
    kept.moved h.1 env moved (addedEvents_of log) (by rw [log, List.reverse_reverse])

/-- A call of the queue that ends one task with a result: its log tells of the result first,
then of no other result. The run appends the journal row of the result, of which the bytes the
outside answers reach the disk, from the key's notices log as it is. When the result is ok, the queue holds no task of the result's id
afterwards, and the log tells of that task as queued. -/
theorem KeptLife.withResult {cfg : PipelineConfig} {s : PipelineState} (h : KeptLife cfg s)
    (logged : QueuedLogged s) (env : PipelineEnv) {q : QueueState} (moved : Moved s.queue q) {r : TaskResult}
    {attempt : Nat} {rest : List QueueEvent} (log : q.log = rest ++ .result r attempt :: s.queue.log)
    (quiet : ∀ event ∈ rest, event.records = false)
    (accepted : ∃ task, task.id = r.task.id ∧ task.key = r.task.key ∧ QueueEvent.queued task ∈ s.queue.log)
    (known : r.task.id ∈ s.queue.known)
    (after : r.ok = true ∨ r.stop = Stop.cancelled → ∀ e ∈ q.queued ++ q.running, e.task.id ≠ r.task.id) :
    KeptLife cfg (s.withQueue cfg env q) := by
  have events : addedEvents s.queue q = .result r attempt :: rest.reverse := by
    rw [addedEvents_of (rest := rest ++ [.result r attempt]) (by rw [log]; simp)]
    simp
  have journal : (s.withQueue cfg env q).journal = (s.record cfg (s.rowOf cfg env r) env.written).journal := by
    unfold PipelineState.withQueue
    rw [events, List.foldl_cons, handleAll_journal cfg env _ _ fun event mem => quiet event (List.mem_reverse.mp mem)]
    rfl
  have fullLog : q.log = (QueueEvent.result r attempt :: rest.reverse).reverse ++ s.queue.log := by
    rw [log]; simp
  obtain ⟨ended, handed, reached, kept⟩ := h
  refine ⟨ended.withQueue cfg env q, handed ++ [s.rowOf cfg env r], ?_, fun R mem => ?_⟩
  · rw [journal, List.map_append]
    show Log.Reachable (s.journal.append [cfg.format.render (s.rowOf cfg env r)] _) _
    refine reached.append _ _ fun line held => ?_
    simp only [List.mem_singleton] at held
    rw [held]
    exact cfg.format.plain _
  rcases List.mem_append.mp mem with old | new
  · -- A row of an earlier call.
    exact (kept R old).moved ended env moved events fullLog
  · -- The row the call wrote.
    simp only [List.mem_singleton] at new
    subst new
    have rowKey : (s.rowOf cfg env r).key = r.task.key := rfl
    obtain ⟨task, tid, tkey, told⟩ := accepted
    refine ⟨?_, ?_⟩
    · unfold PipelineState.withQueue
      have had := logged task told
      rw [tkey] at had
      exact handleAll_logged cfg env _ _ _ (.inl had)
    · rw [rowKey]
      obtain ⟨added, grown, quietAdded⟩ := (withQueue_noticesOf cfg env s ended q r.task.key).appends
      refine ⟨s.noticesOf cfg r.task.key, added, ⟨r, _, _, _, _, rfl, rfl⟩, grown, fun plain => ?_⟩
      · refine ⟨(Notices.HandedAfter.nil _).quiet _ quietAdded,
          Guarded.woken (q := q) (.inr (.inr ⟨task, tkey, ?_, ?_, ?_⟩)) (withQueue_queue cfg env s q)⟩
        · rw [log]; exact List.mem_append_right _ (List.mem_cons_of_mem _ told)
        · rw [tid]; exact moved.known _ known
        · rw [tid]; exact after plain

/-- A change of the notices log of one key that appends rows to it, and that keeps, of the
last row of the key, what `KeptLife` says. -/
theorem KeptLife.withNotices {cfg : PipelineConfig} {s : PipelineState} (h : KeptLife cfg s) (key : Key)
    (change : List NoticeRow → List NoticeRow)
    (grows : ∀ log, ∃ added, change log = log ++ added)
    (keeps : ∀ N X, s.noticesOf cfg key = N ++ X → Notices.HandedAfter N X → Guarded s.queue key (N ++ X) X →
      ∃ added, change (N ++ X) = N ++ X ++ added ∧ Notices.HandedAfter N (X ++ added)
        ∧ Guarded s.queue key (N ++ X ++ added) (X ++ added)) :
    KeptLife cfg (s.withNotices cfg key change) := by
  have prefixes : ∀ log, log <+: change log := fun log => by
    obtain ⟨added, is⟩ := grows log
    exact ⟨added, is.symm⟩
  refine h.rows rfl (h.1.withNotices cfg key change) fun R ⟨logged, N, X, recorded, notices, kept⟩ => ?_
  refine ⟨withNotices_logged s key R.key change (.inl logged), ?_⟩
  rw [withNotices_noticesOf h.1 _ _ _ prefixes]
  split
  · rename_i same
    subst same
    by_cases plain : R.ok = true ∨ R.stop = Stop.cancelled
    · obtain ⟨handed, guarded⟩ := kept plain
      obtain ⟨added, is', handed', guarded'⟩ := keeps N X notices handed guarded
      refine ⟨N, X ++ added, recorded, by rw [notices, is', List.append_assoc], fun _ => ⟨handed', ?_⟩⟩
      rw [← List.append_assoc]
      exact guarded'
    · obtain ⟨added, is'⟩ := grows (s.noticesOf cfg R.key)
      exact ⟨N, X ++ added, recorded, by rw [is', notices, List.append_assoc], fun no => absurd no plain⟩
  · exact ⟨N, X, recorded, notices, kept⟩

theorem KeptLife.close {cfg : PipelineConfig} {s : PipelineState} (h : KeptLife cfg s) (key : Key) :
    KeptLife cfg (s.withNotices cfg key Notices.close) := by
  refine h.withNotices key _ (fun log => ?_) fun N X _ handed guarded => ?_
  · rcases Notices.close_appends log with same | ⟨row, more⟩
    · exact ⟨[], by simp [same]⟩
    · exact ⟨[row], more⟩
  · obtain ⟨added, is, quiet, guarded'⟩ := guarded.close
    exact ⟨added, is, handed.quiet _ quiet, guarded'⟩

theorem KeptLife.send {cfg : PipelineConfig} {s : PipelineState} (h : KeptLife cfg s) (key : Key)
    (sender : NoticeSender) (text : String) (maxNotices maxLength : Option Nat) :
    KeptLife cfg (s.withNotices cfg key fun log => (Notices.send sender text maxNotices maxLength log).1) := by
  refine h.withNotices key _ (fun log => ?_) fun N X _ handed guarded => ?_
  · rcases Notices.send_appends sender text maxNotices maxLength log with same | ⟨row, more⟩
    · exact ⟨[], by simp [same]⟩
    · exact ⟨[row], more⟩
  · obtain ⟨added, is, quiet, guarded'⟩ := guarded.send sender text maxNotices maxLength
    exact ⟨added, is, handed.quiet _ quiet, guarded'⟩

theorem KeptLife.sendAnswer {cfg : PipelineConfig} {s : PipelineState} (h : KeptLife cfg s) (key : Key)
    (life question : Nat) (text : String) (ended : Bool) :
    KeptLife cfg (s.withNotices cfg key fun log => (Notices.sendAnswer life question text ended log).1) := by
  refine h.withNotices key _ (fun log => ?_) fun N X _ handed guarded => ?_
  · rcases Notices.sendAnswer_appends life question text ended log with same | ⟨row, more⟩
    · exact ⟨[], by simp [same]⟩
    · exact ⟨[row], more⟩
  · obtain ⟨added, is, quiet, guarded'⟩ := guarded.sendAnswer life question text ended
    exact ⟨added, is, handed.quiet _ quiet, guarded'⟩

/-- The tool's handing of an answer to a session of a key whose task runs, when the queue holds
each key's task with the one id its log tells of it as queued with: it hands only in a life
after the recorded one. -/
theorem KeptLife.handAnswer {cfg : PipelineConfig} {s : PipelineState} (h : KeptLife cfg s) (key : Key)
    (session : String) (life question : Nat) (runs : s.runs key = true)
    (oneId : ∀ e ∈ s.queue.queued ++ s.queue.running, ∀ task, QueueEvent.queued task ∈ s.queue.log →
      task.key = e.task.key → task.id = e.task.id) :
    KeptLife cfg (s.withNotices cfg key fun log => (Notices.handAnswer session life question log).1) := by
  refine h.withNotices key _ (fun log => ?_) fun N X _ handed guarded => ?_
  · rcases Notices.handAnswer_appends session life question log with same | ⟨row, more⟩
    · exact ⟨[], by simp [same]⟩
    · exact ⟨[row], more⟩
  · have later := guarded.later (by unfold PipelineState.runs at runs; simpa using runs) oneId
    obtain ⟨added, is, guarded'⟩ := guarded.handAnswer session life question
    exact ⟨added, is, handed.later _ (by simp only [Notices.life_append]; omega), guarded'⟩

/-- What `KeptLife` and `QueuedLogged` say is kept by the steps about the questions. -/
theorem keptLife_asksKeep (cfg : PipelineConfig) : AsksKeep cfg fun s => KeptLife cfg s ∧ QueuedLogged s :=
  ⟨fun _ _ _ h => ⟨h.1.same rfl rfl rfl rfl, h.2⟩,
    fun _ key number _ _ h => ⟨h.1.sendAnswer key _ number _ _, h.2.withNotices key _⟩,
    wakeAnswered_of fun _ _ _ h => ⟨h.1.woken rfl (.one _ _ _) rfl rfl, h.2⟩⟩

/-- A notice of flow code with an id: held, or refused and recorded, or sent; it begins no life
and hands nothing. -/
theorem Guarded.notify {q : QueueState} {key : Key} {L X : List NoticeRow} (h : Guarded q key L X)
    (l : Option Nat) (id : Option String) (text : String) (maxNotices maxLength : Option Nat) :
    ∃ added, (Notices.notify l id text maxNotices maxLength L).1 = L ++ added
      ∧ (∀ row ∈ added, Notices.hands row = false)
      ∧ Guarded q key (L ++ added) (X ++ added) := by
  have shape : ∃ added, (Notices.notify l id text maxNotices maxLength L).1 = L ++ added
      ∧ Notices.life added = 0 ∧ ∀ row ∈ added, Notices.hands row = false := by
    rcases Notices.notify_shapes l id text maxNotices maxLength L with same | ⟨_, _, _, more⟩ | ⟨_, more⟩
    · exact ⟨[], by simp [same], by simp [Notices.life], by simp⟩
    · exact ⟨[_], more, by simp [Notices.life], by simp⟩
    · exact ⟨[_], more, by simp [Notices.life], by simp⟩
  obtain ⟨added, is, lives, quiet⟩ := shape
  refine ⟨added, is, quiet, h.quiet added lives fun ended => ?_⟩
  rw [← is, Notices.notify_closed]
  exact ended

/-- A notice of flow code: held, or written by `Notices.notify`. -/
theorem KeptLife.notify {cfg : PipelineConfig} {s : PipelineState} (h : KeptLife cfg s) (key : Key) (id : Option String)
    (text : String) : KeptLife cfg (s.notify cfg key id text) := by
  rcases notify_cases cfg s key id text with is | is <;> rw [is]
  · exact h.same rfl rfl rfl rfl
  · refine KeptLife.same (s := s.withNotices cfg key fun log =>
      (Notices.notify (s.noticeLife cfg key) id text (cfg.maxNotices key) (cfg.maxLength key) log).1) ?_ rfl rfl rfl rfl
    refine h.withNotices key _ (fun log => ?_) fun N X _ handed guarded => ?_
    · rcases Notices.notify_appends (s.noticeLife cfg key) id text (cfg.maxNotices key) (cfg.maxLength key) log
        with same | ⟨row, more⟩
      · exact ⟨[], by simp [same]⟩
      · exact ⟨[row], more⟩
    · obtain ⟨added, is, quiet, guarded'⟩ := guarded.notify (s.noticeLife cfg key) id text (cfg.maxNotices key)
        (cfg.maxLength key)
      exact ⟨added, is, handed.quiet _ quiet, guarded'⟩

/-- A take of the notices of a key whose task runs, when the queue holds each key's task with the
one id its log tells of it as queued with: the take hands notices only in a life after the
recorded one. -/
theorem KeptLife.take {cfg : PipelineConfig} {s : PipelineState} (h : KeptLife cfg s) (key : Key) (session : String)
    (point : NoticePoint) (runs : s.runs key = true)
    (oneId : ∀ e ∈ s.queue.queued ++ s.queue.running, ∀ task, QueueEvent.queued task ∈ s.queue.log →
      task.key = e.task.key → task.id = e.task.id) :
    KeptLife cfg (s.withNotices cfg key fun log => (Notices.take session point log).1) := by
  refine h.withNotices key _ (fun log => ?_) fun N X _ handed guarded => ?_
  · rcases Notices.take_appends session point log with same | ⟨row, more⟩
    · exact ⟨[], by simp [same]⟩
    · exact ⟨[row], more⟩
  · -- A task of the key runs, so a life after the recorded one began.
    have later := guarded.later (by unfold PipelineState.runs at runs; simpa using runs) oneId
    rcases Notices.take_appends session point (N ++ X) with same | ⟨row, more⟩
    · refine ⟨[], by simp [same], by simpa using handed, by simpa using guarded⟩
    · refine ⟨[row], more, ?_, .inl (by simp only [Notices.life_append]; omega)⟩
      unfold Notices.take at more
      split at more
      · simp at more
      · dsimp only at more
        split at more
        · simp at more
        · simp only [List.append_cancel_left_eq, List.cons.injEq, and_true] at more
          subst more
          exact handed.hand _ (by simp only [Notices.life_append]; omega)

theorem KeptLife.ask {cfg : PipelineConfig} {s : PipelineState} (h : KeptLife cfg s) (key : Key) (session : String)
    (runs : s.runs key = true)
    (oneId : ∀ e ∈ s.queue.queued ++ s.queue.running, ∀ task, QueueEvent.queued task ∈ s.queue.log →
      task.key = e.task.key → task.id = e.task.id) :
    KeptLife cfg (s.withNotices cfg key fun log => (Notices.ask session log).1) := by
  have same : (fun log => (Notices.ask session log).1) = fun log => (Notices.take session .read log).1 :=
    funext fun log => (Notices.ask_take session log).1
  rw [same]
  exact h.take key session .read runs oneId

/-- A call of the queue that leaves its log as it was: the run handles no event. -/
theorem withQueue_same (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (q : QueueState)
    (log : q.log = s.queue.log) : s.withQueue cfg env q = { s with queue := q } := by
  unfold PipelineState.withQueue
  rw [addedEvents_of (rest := []) (by rw [log]; rfl)]
  rfl

/-- The cancel of a key, as the run gives it to the queue. -/
theorem KeptLife.tellCancel {cfg : PipelineConfig} {s : PipelineState} (h : KeptLife cfg s)
    (logged : QueuedLogged s) (reached : Contraagent.Reachable cfg.queue s.queue) (env : PipelineEnv) (key : Key) :
    KeptLife cfg (s.tellCancel cfg env key) ∧ QueuedLogged (s.tellCancel cfg env key) := by
  unfold PipelineState.tellCancel
  dsimp only
  cases found : s.queue.queued.find? (·.task.key == key) with
  | some e =>
    have notRunning : s.cancelsRunning key = false := by simp [cancelsRunning, found]
    rw [notRunning]
    simp only [Bool.false_eq_true, ↓reduceIte]
    obtain ⟨moved, ⟨rest, log, quiet⟩, none⟩ := cancel_queued (s.queueEnv cfg env) s.queue key found
    have queued : e ∈ s.queue.queued := List.mem_of_find?_eq_some found
    have known := reached.held_known (.inl ⟨e, List.mem_append_left _ queued, rfl⟩)
    have alone : ∀ r ∈ s.queue.running, r.task.id ≠ e.task.id := fun r held same =>
      reached.running_alone held e queued same.symm
    refine ⟨h.withResult logged env moved log quiet ?_ known fun _ => none known alone,
      logged.withQueue cfg env (rest := rest ++ [.result (TaskResult.cancelled e.task) e.attemptOn]) (by rw [log]; simp)⟩
    obtain ⟨task, tid, tkey, told⟩ := reached.accepted e (List.mem_append_left _ queued)
    exact ⟨task, tid, tkey, told⟩
  | none =>
    cases runs : s.queue.running.any (·.task.key == key) with
    | true =>
      have running : s.cancelsRunning key = true := by simp [cancelsRunning, found, runs]
      rw [running]
      simp only [↓reduceIte]
      rw [cancel_running _ s.queue key found runs, withQueue_same cfg env s { s.queue with
        running := s.queue.running.map fun r => if r.task.key == key then { r with cancelled := true } else r } rfl]
      have marked : KeptLife cfg { s with queue := { s.queue with running := s.queue.running.map fun r =>
          if r.task.key == key then { r with cancelled := true } else r } } := by
        refine h.rows rfl (h.1.same rfl rfl) fun R ⟨logged', N, X, recorded, notices, kept⟩ => ?_
        refine ⟨logged', N, X, recorded, notices, fun plain => ⟨(kept plain).1, (kept plain).2.same rfl rfl ?_⟩⟩
        intro e mem
        rcases List.mem_append.mp mem with queued | running
        · exact ⟨e, List.mem_append_left _ queued, rfl, rfl⟩
        · obtain ⟨r, held, rfl⟩ := List.mem_map.mp running
          refine ⟨r, List.mem_append_right _ held, ?_, ?_⟩ <;> split <;> rfl
      exact ⟨marked.close key, fun task mem => (logged.withNotices key Notices.close) task mem⟩
    | false =>
      have idle : s.cancelsRunning key = false := by simp [cancelsRunning, runs]
      rw [idle]
      simp only [Bool.false_eq_true, ↓reduceIte]
      rw [cancel_idle _ s.queue key found runs, withQueue_same cfg env s s.queue rfl]
      exact ⟨h, logged⟩

theorem KeptLife.cancelTask {cfg : PipelineConfig} {s : PipelineState} (h : KeptLife cfg s)
    (logged : QueuedLogged s) (reached : Contraagent.Reachable cfg.queue s.queue) (env : PipelineEnv) (key : Key)
    (reason : String) :
    KeptLife cfg (s.cancelTask cfg env key reason cause).1 ∧ QueuedLogged (s.cancelTask cfg env key reason cause).1 :=
  cancelTask_induct (fun t => KeptLife cfg t ∧ QueuedLogged t) ⟨h, logged⟩ fun c =>
    KeptLife.tellCancel (s := { s with cancels := c }) (h.same rfl rfl rfl rfl) logged reached env key

theorem KeptLife.cancelOne {cfg : PipelineConfig} {s : PipelineState} (h : KeptLife cfg s)
    (logged : QueuedLogged s) (reached : Contraagent.Reachable cfg.queue s.queue) (env : PipelineEnv) (key : Key) :
    KeptLife cfg (s.cancelOne cfg env key) ∧ QueuedLogged (s.cancelOne cfg env key) :=
  h.cancelTask logged reached env key unawaitedReason

theorem KeptLife.cancelEach {cfg : PipelineConfig} (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), KeptLife cfg s → QueuedLogged s →
      Contraagent.Reachable cfg.queue s.queue →
      KeptLife cfg (keys.foldl (PipelineState.cancelOne cfg env) s)
        ∧ QueuedLogged (keys.foldl (PipelineState.cancelOne cfg env) s) := by
  intro keys
  induction keys with
  | nil => intro s h logged _; exact ⟨h, logged⟩
  | cons key rest ih =>
    intro s h logged reached
    obtain ⟨first, firstLogged⟩ := h.cancelOne logged reached env key
    exact ih _ first firstLogged (cancelTask_queue env reached key unawaitedReason)

/-- A call of the queue that keeps what `Arrived` says. -/
theorem KeptLife.arrived {cfg : PipelineConfig} {s : PipelineState} (h : KeptLife cfg s)
    (logged : QueuedLogged s) (env : PipelineEnv) {q : QueueState} (arrived : Arrived s.queue q) :
    KeptLife cfg (s.withQueue cfg env q) ∧ QueuedLogged (s.withQueue cfg env q) := by
  obtain ⟨rest, log, quiet⟩ := arrived.quiet
  exact ⟨h.withQueue env arrived.toMoved log quiet, logged.withQueue cfg env log⟩

theorem KeptLife.drive {cfg : PipelineConfig} {s : PipelineState} (h : KeptLife cfg s)
    (logged : QueuedLogged s) (reached : Contraagent.Reachable cfg.queue s.queue) (env : PipelineEnv)
    (driver : FlowDriverState) (made : List Task) :
    KeptLife cfg (s.drive cfg env driver made) ∧ QueuedLogged (s.drive cfg env driver made) := by
  unfold PipelineState.drive
  dsimp only
  obtain ⟨extended, extendedLogged⟩ := KeptLife.arrived (cfg := cfg) (s := (s.withDriver cfg env driver))
    (h.same rfl rfl rfl rfl) logged env
    (Arrived.extend ((s.withDriver cfg env driver : PipelineState).queueEnv cfg env)
      (made.filter fun task => (newer s.driver.sent driver.sent).contains task.key) s.queue)
  refine KeptLife.cancelEach env _ _ extended extendedLogged ?_
  exact (withQueue_queue cfg env _ _).reachable (Contraagent.Reachable.extended _ _ _ reached)

theorem KeptLife.taskCall {cfg : PipelineConfig} {s : PipelineState} (h : KeptLife cfg s)
    (logged : QueuedLogged s) (reached : Contraagent.Reachable cfg.queue s.queue) (env : PipelineEnv)
    (call : Option FlowCallPath) (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key) (params : String) :
    KeptLife cfg (s.taskCall cfg env call decl unit asked after params)
      ∧ QueuedLogged (s.taskCall cfg env call decl unit asked after params) := by
  unfold PipelineState.taskCall
  split
  · exact ⟨h.same rfl rfl rfl rfl, logged⟩
  · exact KeptLife.drive (s := { s with graph := (s.graphCall call decl unit asked after params).1, made := env.task :: s.made }) (h.same rfl rfl rfl rfl)
      logged reached env _ _

/-- A task's end, as its runner returned it, when an outcome that is ok has a stop the queue
does not retry. -/
theorem KeptLife.done {cfg : PipelineConfig} {s : PipelineState} (h : KeptLife cfg s) (logged : QueuedLogged s)
    (reached : Contraagent.Reachable cfg.queue s.queue) (env : PipelineEnv) (id : String) (outcome : Outcome)
    (waitS : Duration) (kept : outcome.ok = true ∨ outcome.stop = Stop.cancelled → cfg.queue.retryOn.contains outcome.stop = false) :
    KeptLife cfg (s.withQueue cfg env (Contraagent.done cfg.queue (s.queueEnv cfg env) env.now s.queue id outcome waitS))
      ∧ QueuedLogged (s.withQueue cfg env (Contraagent.done cfg.queue (s.queueEnv cfg env) env.now s.queue id outcome waitS)) := by
  cases found : s.queue.running.find? (·.task.id == id) with
  | none =>
    rw [done_none _ _ _ _ _ _ _ found, withQueue_same cfg env s s.queue rfl]
    exact ⟨h, logged⟩
  | some e =>
    by_cases deferred : outcome.stop = Stop.deferred
    · exact h.arrived logged env (Arrived.done_deferred _ _ _ _ _ _ _ found deferred)
    · by_cases asks : outcome.stop = Stop.asked ∧ e.cancelled = false
      · exact h.arrived logged env (Arrived.done_asked _ _ _ _ _ _ _ found asks.1 asks.2)
      obtain ⟨moved, ⟨rest, log, quiet⟩, none⟩ :=
        done_result cfg.queue (s.queueEnv cfg env) env.now s.queue id outcome waitS found deferred
          (ends_of_not_asks asks)
      -- An ok or `cancelled` result is not retried: its stop is one the queue does not retry, or the
      -- queue cancelled the task, as of an `asked` end the queue records as `cancelled`.
      have stopped : (doneResult e outcome).ok = true ∨ (doneResult e outcome).stop = Stop.cancelled →
          cfg.queue.retryOn.contains outcome.stop = false ∨ e.cancelled = true := by
        intro ended
        rcases ended with ok | cancelled
        · exact .inl (kept (.inl (QueueState.doneResult_ok ok)))
        · by_cases wasAsked : outcome.stop = Stop.asked
          · rcases ends_of_not_asks asks with no | yes
            · exact absurd wasAsked no
            · exact .inr yes
          · have : outcome.stop = Stop.cancelled := by
              unfold doneResult at cancelled
              simpa [wasAsked] using cancelled
            exact .inl (kept (.inr this))
      have running : e ∈ s.queue.running := List.mem_of_find?_eq_some found
      have known := reached.held_known (.inl ⟨e, List.mem_append_right _ running, rfl⟩)
      obtain ⟨task, tid, tkey, told⟩ := reached.accepted e (List.mem_append_right _ running)
      refine ⟨h.withResult logged env moved log quiet ⟨task, tid, tkey, told⟩ known
        (fun ended => none (stopped ended) known (reached.running_alone running)),
        logged.withQueue cfg env (rest := rest ++ [.result (doneResult e outcome) e.attempt]) (by rw [log]; simp)⟩

/-- In every state an invocation reaches, when the ids `uuid4` made in it do not collide and
what `KeptLife` says held as it began, `KeptLife` holds. -/
theorem Reachable.keptLife {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup)
    (start : KeptLife cfg began ∧ QueuedLogged began) : KeptLife cfg s ∧ QueuedLogged s := by
  revert apart
  induction h with
  | start => intro _; exact start
  | called env call decl unit asked after params node reached made decided ih =>
    intro apart
    obtain ⟨kept, logged⟩ := ih start (List.nodup_cons.mp (by simpa using apart) |>.2)
    exact kept.taskCall logged reached.components.queue env call decl unit asked after params
  | refused env call decl unit asked after params why reached refused ih =>
    intro apart
    obtain ⟨kept, logged⟩ := ih start apart
    exact kept.taskCall logged reached.components.queue env call decl unit asked after params
  | createTop env reached ih => intro apart; exact (ih start apart).1.drive (ih start apart).2 reached.components.queue env _ _
  | create env _ reached _ ih => intro apart; exact (ih start apart).1.drive (ih start apart).2 reached.components.queue env _ _
  | wait env _ _ reached _ ih => intro apart; exact (ih start apart).1.drive (ih start apart).2 reached.components.queue env _ _
  | give env reached ih => intro apart; exact (ih start apart).1.drive (ih start apart).2 reached.components.queue env _ _
  | cancelled env _ reached ih => intro apart; exact (ih start apart).1.drive (ih start apart).2 reached.components.queue env _ _
  | ended env _ _ reached ih => intro apart; exact (ih start apart).1.drive (ih start apart).2 reached.components.queue env _ _
  | closeStuck env _ reached ih => intro apart; exact (ih start apart).1.drive (ih start apart).2 reached.components.queue env _ _
  | endStuck env _ reached ih => intro apart; exact (ih start apart).1.drive (ih start apart).2 reached.components.queue env _ _
  | cancelRest env reached ih => intro apart; exact (ih start apart).1.drive (ih start apart).2 reached.components.queue env _ _
  | closeRest env reached ih => intro apart; exact (ih start apart).1.drive (ih start apart).2 reached.components.queue env _ _
  | iterate env _ _ reached _ ih => intro apart; exact (ih start apart).1.drive (ih start apart).2 reached.components.queue env _ _
  | nextRow env _ _ reached ih => intro apart; exact (ih start apart).1.drive (ih start apart).2 reached.components.queue env _ _
  | closeRows env _ reached ih => intro apart; exact (ih start apart).1.drive (ih start apart).2 reached.components.queue env _ _
  | arrivals env _ _ reached _ ih =>
    intro apart; exact (ih start apart).1.drive (ih start apart).2 reached.components.queue env _ _
  | addSource env _ _ reached _ ih =>
    intro apart; exact (ih start apart).1.drive (ih start apart).2 reached.components.queue env _ _
  | nextArrival env _ _ reached ih =>
    intro apart; exact (ih start apart).1.drive (ih start apart).2 reached.components.queue env _ _
  | closeArrivals env _ reached ih =>
    intro apart; exact (ih start apart).1.drive (ih start apart).2 reached.components.queue env _ _
  | started env _ reached _ ih =>
    intro apart; exact (ih start apart).1.drive (ih start apart).2 reached.components.queue env _ _
  | pass env reached ih =>
    intro apart
    exact (ih start apart).1.arrived (ih start apart).2 env (Arrived.pass _ _ _ _)
  | done env id outcome waitS reached _ _ kept _ _ _ ih =>
    intro apart
    exact (ih start apart).1.done (ih start apart).2 reached.components.queue env id outcome waitS kept
  | giveUp env reached ih =>
    intro apart
    exact (ih start apart).1.arrived (ih start apart).2 env (Arrived.giveUp _ _)
  | @take _ _ s key session point reached runs _ ih =>
    intro apart
    obtain ⟨kept, logged⟩ := ih start apart
    refine ⟨kept.take key session point runs (oneId reached apart), logged.withNotices key _⟩
  | @ask _ _ s key session reached runs _ ih =>
    intro apart
    obtain ⟨kept, logged⟩ := ih start apart
    refine ⟨kept.ask key session runs (oneId reached apart), logged.withNotices key _⟩
  | emit key attempt session reached runs _ ih =>
    intro apart
    exact ⟨(ih start apart).1.rows rfl ((ih start apart).1.1.withEmitted cfg _ _) fun _ kept => kept.same rfl rfl,
      (ih start apart).2⟩
  | @poll _ _ s key reached runs _ ih =>
    intro apart
    obtain ⟨kept, logged⟩ := ih start apart
    have same : (s.poll cfg key).queue = s.queue ∧ (s.poll cfg key).journal = s.journal ∧ (s.poll cfg key).notices = s.notices := by
      unfold PipelineState.poll
      split
      · exact ⟨rfl, rfl, rfl⟩
      · split
        · exact ⟨rfl, rfl, rfl⟩
        · exact ⟨rfl, rfl, rfl⟩
    refine ⟨kept.rows same.2.1 (kept.1.poll cfg key) fun R ⟨had, N, X, recorded, notices, kept'⟩ => ?_,
      fun task mem => ?_⟩
    · refine ⟨by rw [same.2.2]; exact had, N, X, recorded, ?_, ?_⟩
      · rw [← notices]; unfold PipelineState.noticesOf PipelineState.noticesLog; rw [same.2.2]
      · rw [same.1]; exact kept'
    · rw [same.1] at mem
      rw [same.2.2]
      exact logged task mem
  | personNotice key text reached ih =>
    intro apart
    obtain ⟨kept, logged⟩ := ih start apart
    exact ⟨kept.send key _ _ _ _, logged.withNotices key _⟩
  | notify key id text reached ih =>
    intro apart
    obtain ⟨kept, logged⟩ := ih start apart
    refine ⟨kept.notify key id text, ?_⟩
    rcases notify_cases cfg _ key id text with is | is <;> rw [is]
    · exact logged
    · exact logged.withNotices key _
  | reserve _ _ _ _ ih =>
    intro apart
    obtain ⟨kept, logged⟩ := ih start apart
    exact ⟨{ kept with }, logged⟩
  | stop _ ih =>
    intro apart
    obtain ⟨kept, logged⟩ := ih start apart
    exact ⟨kept.same rfl rfl rfl rfl, logged⟩
  | settle _ _ _ _ ih =>
    intro apart
    obtain ⟨kept, logged⟩ := ih start apart
    exact ⟨{ kept with }, logged⟩
  | question key attempt session same reached runs _ ih =>
    intro apart
    exact ⟨(ih start apart).1.rows rfl ((ih start apart).1.1.withEmitted cfg _ _) fun _ kept => kept.same rfl rfl,
      (ih start apart).2⟩
  | pollAsk key written reached _ _ ih =>
    intro apart
    exact (keptLife_asksKeep cfg).pollAsk reached.logsEnded (ih start apart) key written
  | @handAnswer _ _ s key session life number reached runs _ ih =>
    intro apart
    obtain ⟨kept, logged⟩ := ih start apart
    exact ⟨kept.handAnswer key session life number runs (oneId reached apart), logged.withNotices key _⟩
  | answer key number text reached ih =>
    intro apart
    exact (keptLife_asksKeep cfg).answer reached.logsEnded (ih start apart) key number text
  | closeAsked env ready now lost reached ih =>
    intro apart
    exact (keptLife_asksKeep cfg).closeAsked reached.logsEnded (ih start apart) env ready now lost
  | iterateAsks env _ _ reached _ ih =>
    intro apart; exact (ih start apart).1.drive (ih start apart).2 reached.components.queue env _ _
  | nextAsk env _ _ reached ih =>
    intro apart; exact (ih start apart).1.drive (ih start apart).2 reached.components.queue env _ _
  | closeAsks env _ reached ih =>
    intro apart; exact (ih start apart).1.drive (ih start apart).2 reached.components.queue env _ _
  | awaitOutcome env _ _ _ reached _ _ ih =>
    intro apart; exact (ih start apart).1.drive (ih start apart).2 reached.components.queue env _ _
  | @deadline _ _ s env call seconds inside reached ih =>
    intro apart
    rcases deadline_cases cfg env s call seconds inside with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih start apart
    · exact (ih start apart).1.drive (ih start apart).2 reached.components.queue env _ _
  | clock env reached ih =>
    intro apart; exact (ih start apart).1.drive (ih start apart).2 reached.components.queue env _ _
  | attach env reached ih =>
    intro apart; exact (ih start apart).1.drive (ih start apart).2 reached.components.queue env _ _
  | dueRecorded env reached ih =>
    intro apart; exact (ih start apart).1.drive (ih start apart).2 reached.components.queue env _ _
  | readNotices _ _ ih => intro apart; exact ih start apart
  | cancelTask env key reason reached _ ih =>
    intro apart; exact (ih start apart).1.cancelTask (ih start apart).2 reached.components.queue env key reason
  | resume _ _ => intro _; exact start
where
  /-- The queue holds each key's task with the one id its log tells of it as queued with. -/
  oneId {began : PipelineState} {ids : List Task} {s : PipelineState} (reached : Reachable cfg began ids s)
      (apart : (ids.map (·.id)).Nodup) :
      ∀ e ∈ s.queue.queued ++ s.queue.running, ∀ task, QueueEvent.queued task ∈ s.queue.log →
        task.key = e.task.key → task.id = e.task.id := by
    intro e mem task told same
    have wired := reached.wired apart
    have eDrawn : (e.task.id, e.task.key) ∈ PipelineState.drawn ids := by
      rcases List.mem_append.mp mem with queued | running
      · exact (wired.given.queued e queued).2.1.drawn
      · exact (wired.given.running e running).2.1.drawn
    have tDrawn : (task.id, task.key) ∈ PipelineState.drawn ids := (wired.given.log _ told).1.2.1.drawn
    have pairs := eq_of_nodup_map (·.2) reached.keys_drawn tDrawn eDrawn same
    simp only [Prod.mk.injEq] at pairs
    exact pairs.1

/-! ## Across a resume -/

/-- The rows a resume reads of a notices log that it holds: those of the log, the row of the
cut append of the log that it reads, and the end of the life. -/
theorem resume_noticesOf_entry (cfg : PipelineConfig) (env : PipelineEnv) (appending : Option TaskResult) {taken : Bool}
    (s : PipelineState) {key : Key} (ended : (s.noticesLog key).tail = []) (nodup : (env.noticesCut.map (·.1)).Nodup)
    (entry : ((s.resume cfg env appending taken).notices.lookup key).isSome = true) :
    (s.resume cfg env appending taken).noticesOf cfg key
      = Notices.close (s.noticesOf cfg key ++ cutRow cfg.noticeFormat env.noticesCut key) := by
  have lookup : (s.resume cfg env appending taken).notices.lookup key
      = ((cutLogs cfg.noticeFormat s.notices env.noticesCut).lookup key).map
          fun log => log.endLine.changeRows cfg.noticeFormat Notices.close := by
    show (((cutLogs cfg.noticeFormat s.notices env.noticesCut).map fun entry =>
      (entry.1, entry.2.endLine.changeRows cfg.noticeFormat Notices.close)).lookup key) = _
    exact lookup_map_snd _ (fun log : Log => log.endLine.changeRows cfg.noticeFormat Notices.close) key
  cases found : (cutLogs cfg.noticeFormat s.notices env.noticesCut).lookup key with
  | none =>
    rw [lookup, found] at entry
    cases entry
  | some cutLog =>
    have is : cutLog = logOf (cutLogs cfg.noticeFormat s.notices env.noticesCut) key := by
      unfold logOf; rw [found]; rfl
    have log : (s.resume cfg env appending taken).noticesLog key = cutLog.endLine.changeRows cfg.noticeFormat Notices.close := by
      unfold noticesLog logOf
      rw [lookup, found]
      rfl
    unfold noticesOf
    rw [log, Log.changeRows_rows _ _ (Log.endLine_tail _) _ (Notices.close_grows _), is,
      cutLogs_rows cfg.noticeFormat (noticeRow_nonempty cfg.noticeFormat) _ _ nodup key ended]
    rfl

theorem resume_logged (cfg : PipelineConfig) (env : PipelineEnv) (appending : Option TaskResult) {taken : Bool}
    (s : PipelineState) {key : Key} (had : (s.notices.lookup key).isSome = true) :
    ((s.resume cfg env appending taken).notices.lookup key).isSome = true := by
  show (((cutLogs cfg.noticeFormat s.notices env.noticesCut).map fun entry =>
    (entry.1, entry.2.endLine.changeRows cfg.noticeFormat Notices.close)).lookup key).isSome = true
  rw [lookup_map_snd _ (fun log : Log => log.endLine.changeRows cfg.noticeFormat Notices.close)]
  cases found : (cutLogs cfg.noticeFormat s.notices env.noticesCut).lookup key with
  | some _ => rfl
  | none =>
    obtain ⟨none, _⟩ := lookup_cutLogs cfg.noticeFormat _ _ key found
    rw [none] at had
    cases had

theorem resume_noticesOf_logged (cfg : PipelineConfig) (env : PipelineEnv) (appending : Option TaskResult) {taken : Bool}
    (s : PipelineState) {key : Key} (ended : (s.noticesLog key).tail = []) (nodup : (env.noticesCut.map (·.1)).Nodup)
    (logged : (s.notices.lookup key).isSome = true) :
    (s.resume cfg env appending taken).noticesOf cfg key
      = Notices.close (s.noticesOf cfg key ++ cutRow cfg.noticeFormat env.noticesCut key) :=
  resume_noticesOf_entry cfg env appending s ended nodup (resume_logged cfg env appending s logged)

/-- A row that a send, a notice of flow code with an id, the end of a life, a new life or an
answer appends hands nothing. -/
theorem appended_quiet {L : List NoticeRow} {row : NoticeRow}
    (made : (∃ sender text maxNotices maxLength, L ++ [row] = (Notices.send sender text maxNotices maxLength L).1)
      ∨ (∃ l id text maxNotices maxLength, (l = some (Notices.life L) ∨ Notices.closed L = true)
          ∧ L ++ [row] = (Notices.notify l id text maxNotices maxLength L).1)
      ∨ L ++ [row] = Notices.close L ∨ L ++ [row] = Notices.reopen L
      ∨ (∃ life question text ended, L ++ [row] = (Notices.sendAnswer life question text ended L).1)) :
    Notices.hands row = false := by
  rcases made with ⟨sender, text, _, _, is⟩ | ⟨l, id, text, maxNotices, maxLength, _, is⟩ | is | is
    | ⟨life, question, text, ended, is⟩
  · unfold Notices.send at is
    split at is
    · simp at is; subst is; rfl
    · unfold Notices.refuse at is
      cases sender
      · simp at is
      · simp at is; subst is; rfl
  · rcases Notices.notify_shapes l id text maxNotices maxLength L with same | ⟨_, _, _, more⟩ | ⟨_, more⟩
    · rw [same] at is; simp at is
    · rw [more] at is; simp at is; subst is; rfl
    · rw [more] at is; simp at is; subst is; rfl
  · unfold Notices.close at is
    split at is
    · simp at is
    · simp at is; subst is; rfl
  · unfold Notices.reopen at is
    split at is
    · simp at is; subst is; rfl
    · simp at is
  · unfold Notices.sendAnswer at is
    split at is
    · simp at is
    · split at is <;> (simp at is; subst is; rfl)

/-- The end of a life appends a `closed` row or nothing: a row that hands nothing. -/
theorem close_hands_none (L : List NoticeRow) :
    ∃ added, Notices.close L = L ++ added ∧ ∀ row ∈ added, Notices.hands row = false := by
  unfold Notices.close
  split
  · exact ⟨[], by simp, by simp⟩
  · exact ⟨[.closed], rfl, by simp⟩

/-- The rows after a recorded log `N` and its rows `X` that a resume adds of a cut append, when
the row of `N` is ok: of a cut take, or a cut handing of an answer, of a task that runs, a row
of a life after the recorded one; of any other change, a row that hands nothing. -/
theorem cutRow_handedAfter {cfg : PipelineConfig} {env : PipelineEnv} {appending : Option TaskResult}
    {s : PipelineState} (cut : s.CutWrites cfg env appending)
    (oneId : ∀ e ∈ s.queue.queued ++ s.queue.running, ∀ task, QueueEvent.queued task ∈ s.queue.log →
      task.key = e.task.key → task.id = e.task.id)
    {key : Key} {N X : List NoticeRow} (handed : Notices.HandedAfter N X) (guarded : Guarded s.queue key (N ++ X) X) :
    Notices.HandedAfter N (X ++ cutRow cfg.noticeFormat env.noticesCut key) := by
  rcases cutRow_cases cfg.noticeFormat env.noticesCut key with zero | ⟨row, one⟩
  · rw [zero, List.append_nil]; exact handed
  · rw [one]
    obtain ⟨written, held, whole⟩ := cutRow_of one
    rcases (cut.2.2.1 key _ written held whole).1 with ⟨runs, _⟩ | made | made | made | made | made | ⟨runs, _⟩
    · -- A cut take of a task that runs: of a life after the recorded one.
      have later := guarded.later (by unfold PipelineState.runs at runs; simpa using runs) oneId
      exact handed.hand _ (by simp only [Notices.life_append]; omega)
    · exact handed.quiet [row] fun r mem => by
        simp only [List.mem_singleton] at mem; subst mem; exact appended_quiet (.inl made)
    · exact handed.quiet [row] fun r mem => by
        simp only [List.mem_singleton] at mem; subst mem; exact appended_quiet (.inr (.inl made))
    · exact handed.quiet [row] fun r mem => by
        simp only [List.mem_singleton] at mem; subst mem; exact appended_quiet (.inr (.inr (.inl made)))
    · exact handed.quiet [row] fun r mem => by
        simp only [List.mem_singleton] at mem; subst mem; exact appended_quiet (.inr (.inr (.inr (.inl made))))
    · exact handed.quiet [row] fun r mem => by
        simp only [List.mem_singleton] at mem; subst mem; exact appended_quiet (.inr (.inr (.inr (.inr made))))
    · -- A cut handing of an answer to a task that runs: of a life after the recorded one.
      have later := guarded.later (by unfold PipelineState.runs at runs; simpa using runs) oneId
      exact handed.hand _ (by simp only [Notices.life_append]; omega)

/-- A resume keeps what `KeptRow` says of a row: it reads the row of a cut append of the key's
notices log when every byte of it reached the disk, closes every notices log, and the queue of
the next invocation holds nothing. -/
theorem KeptRow.resume {cfg : PipelineConfig} {env : PipelineEnv} {appending : Option TaskResult} {taken : Bool}
    {s : PipelineState} {R : JournalRow} (h : KeptRow cfg s R) (ended : s.LogsEnded)
    (cut : s.CutWrites cfg env appending)
    (oneId : ∀ e ∈ s.queue.queued ++ s.queue.running, ∀ task, QueueEvent.queued task ∈ s.queue.log →
      task.key = e.task.key → task.id = e.task.id) :
    KeptRow cfg (s.resume cfg env appending taken) R := by
  obtain ⟨logged, N, X, recorded, notices, kept⟩ := h
  refine ⟨resume_logged cfg env appending s logged, ?_⟩
  rw [resume_noticesOf_logged cfg env appending s (ended.1 R.key) cut.1 logged, notices]
  obtain ⟨added, is', quiet⟩ := close_hands_none (N ++ X ++ cutRow cfg.noticeFormat env.noticesCut R.key)
  refine ⟨N, X ++ cutRow cfg.noticeFormat env.noticesCut R.key ++ added, recorded, by rw [is']; simp,
    fun plain => ⟨((cutRow_handedAfter cut oneId (kept plain).1 (kept plain).2)).quiet _ quiet, ?_⟩⟩
  right; left
  refine ⟨fun _ mem => by simp [PipelineState.resume] at mem, ?_, rfl⟩
  rw [← List.append_assoc, ← List.append_assoc, ← is']
  exact Notices.closed_close _

/-- A resume keeps what `KeptLife` says. The row the run was appending as the earlier invocation
ended is one more row an append was given, of which the bytes the outside answers reached the
disk, and the resume ends the line that append left with no end: the row of an attempt of a task that ran, of a key the queue's log tells of as queued,
recorded from the key's notices log as it was, which the resume closes, after the row of a cut
append of that log that it reads, which hands nothing. -/
theorem KeptLife.resume {cfg : PipelineConfig} {s : PipelineState} (h : KeptLife cfg s)
    (logged : QueuedLogged s) (reached : Contraagent.Reachable cfg.queue s.queue) (env : PipelineEnv)
    (appending : Option TaskResult) {taken : Bool} (running : ∀ r, appending = some r → ∃ e ∈ s.queue.running, r.task = e.task)
    (cut : s.CutWrites cfg env appending)
    (oneId : ∀ e ∈ s.queue.queued ++ s.queue.running, ∀ task, QueueEvent.queued task ∈ s.queue.log →
      task.key = e.task.key → task.id = e.task.id) :
    KeptLife cfg (s.resume cfg env appending taken) ∧ QueuedLogged (s.resume cfg env appending taken) := by
  refine ⟨?_, fun _ mem => by cases mem⟩
  obtain ⟨ended, handed, journal, kept⟩ := h
  have before : Log.Reachable ((s.journal.append ((appending.map fun r => cfg.format.render (s.rowOf cfg env r)).toList)
      env.written).endLine) ((handed ++ (appending.map fun r => s.rowOf cfg env r).toList).map cfg.format.render) := by
    have same : (appending.map fun r => cfg.format.render (s.rowOf cfg env r)).toList
        = (appending.map fun r => s.rowOf cfg env r).toList.map cfg.format.render := by
      cases appending <;> rfl
    rw [same, List.map_append]
    refine (journal.append _ _ fun line held => ?_).ended
    obtain ⟨row, _, rfl⟩ := List.mem_map.mp held
    exact cfg.format.plain row
  -- The rows of the cut attempts of cancelled tasks the resume appends after them, whole.
  have written : Log.Reachable (s.resume cfg env appending taken).journal
      ((handed ++ (appending.map fun r => s.rowOf cfg env r).toList
        ++ (s.cutsOf cfg env appending taken).map (s.cutRowOf cfg env)).map cfg.format.render) := by
    show Log.Reachable (Log.changeRows cfg.format _ fun rows =>
      rows ++ (s.cutsOf cfg env appending taken).map (s.cutRowOf cfg env)) _
    unfold Log.changeRows
    dsimp only
    rw [List.drop_left, List.map_append]
    exact before.append _ _ (cfg.format.plain_each _)
  refine ⟨resume_logsEnded cfg env appending s,
    handed ++ (appending.map fun r => s.rowOf cfg env r).toList ++ (s.cutsOf cfg env appending taken).map (s.cutRowOf cfg env),
    written, fun R mem => ?_⟩
  rcases List.mem_append.mp mem with mem | cutMem
  case inr =>
    -- The row of the cut attempt of a cancelled task, recorded from its notices log as the resume
    -- reads it, which the resume closes.
    obtain ⟨e, cutE, rfl⟩ := List.mem_map.mp cutMem
    have isRunning : e ∈ s.queue.running := (List.mem_filter.mp (mem_cutsOf cutE)).1
    obtain ⟨task, _, tkey, told⟩ := reached.accepted e (List.mem_append_right _ isRunning)
    have had : (s.notices.lookup e.task.key).isSome = true := by rw [← tkey]; exact logged task told
    have rowKey : (s.cutRowOf cfg env e).key = e.task.key := rfl
    refine ⟨by rw [rowKey]; exact resume_logged cfg env appending s had, ?_⟩
    rw [rowKey, resume_noticesOf_logged cfg env appending s (ended.1 _) cut.1 had]
    obtain ⟨added, is', quiet⟩ := close_hands_none (s.noticesOf cfg e.task.key ++ cutRow cfg.noticeFormat env.noticesCut e.task.key)
    refine ⟨s.noticesOf cfg e.task.key ++ cutRow cfg.noticeFormat env.noticesCut e.task.key, added,
      ⟨TaskResult.cancelled e.task, env.attemptId (TaskResult.cancelled e.task), env.filledAfter e.task,
        env.filledFile e.task, (s.cutNoticed cfg env).lifeOf cfg e.task.key, rfl, ?_⟩, is', fun _ =>
        ⟨(Notices.HandedAfter.nil _).quiet _ quiet,
          .inr (.inl ⟨fun _ mem => by simp [PipelineState.resume] at mem, by rw [← is']; exact Notices.closed_close _, rfl⟩)⟩⟩
    show recordAttempt (TaskResult.cancelled e.task) _ _ _ _ ((s.cutNoticed cfg env).noticesOf cfg e.task.key) = _
    rw [cutNoticed_noticesOf cfg env s e.task.key (ended.1 _) cut.1]
    rfl
  rcases List.mem_append.mp mem with old | new
  · exact (kept R old).resume ended cut oneId
  · -- The row the run was appending as the invocation ended.
    cases appending with
    | none => cases new
    | some r =>
      simp only [Option.map_some, Option.toList_some, List.mem_singleton] at new
      subst new
      obtain ⟨e, isRunning, its⟩ := running r rfl
      obtain ⟨task, _, tkey, told⟩ := reached.accepted e (List.mem_append_right _ isRunning)
      have had : (s.notices.lookup r.task.key).isSome = true := by rw [its, ← tkey]; exact logged task told
      have rowKey : (s.rowOf cfg env r).key = r.task.key := rfl
      refine ⟨by rw [rowKey]; exact resume_logged cfg env (some r) s had, ?_⟩
      rw [rowKey, resume_noticesOf_logged cfg env (some r) s (ended.1 _) cut.1 had]
      -- The cut append of the key's notices log hands nothing: the attempt's sessions ended.
      have quietCut : ∀ row ∈ cutRow cfg.noticeFormat env.noticesCut r.task.key, Notices.hands row = false := by
        intro row mem
        rcases cutRow_cases cfg.noticeFormat env.noticesCut r.task.key with zero | ⟨cutted, one⟩
        · rw [zero] at mem; cases mem
        · rw [one, List.mem_singleton] at mem
          obtain ⟨written, held, whole⟩ := cutRow_of one
          have notHanded := (cut.2.2.1 _ _ written held whole).2.1 r rfl rfl
          have notAnswered := (cut.2.2.1 _ _ written held whole).2.2 r rfl rfl
          rw [mem]
          cases cutted with
          | handed session point numbers => exact absurd rfl (notHanded session point numbers)
          | answered session n => exact absurd rfl (notAnswered session n)
          | _ => rfl
      obtain ⟨added, is', quiet⟩ := close_hands_none (s.noticesOf cfg r.task.key ++ cutRow cfg.noticeFormat env.noticesCut r.task.key)
      refine ⟨s.noticesOf cfg r.task.key, cutRow cfg.noticeFormat env.noticesCut r.task.key ++ added,
        ⟨r, _, _, _, _, rfl, rfl⟩, by rw [is']; simp, fun _ =>
        ⟨((Notices.HandedAfter.nil _).quiet _ quietCut).quiet _ quiet,
          .inr (.inl ⟨fun _ mem => by simp [PipelineState.resume] at mem,
          by rw [← List.append_assoc, ← is']; exact Notices.closed_close _, rfl⟩)⟩⟩

/-- As every invocation of a run begins, when the ids `uuid4` made in each earlier one did not
collide, `KeptLife` holds. -/
theorem Invocations.keptLife {cfg : PipelineConfig} {done : List (PipelineState × List Task × PipelineState)}
    {began : PipelineState} (chain : Invocations cfg done began)
    (apart : ∀ inv ∈ done, (inv.2.1.map (·.id)).Nodup) : KeptLife cfg began ∧ QueuedLogged began := by
  induction chain with
  | first =>
    exact ⟨⟨⟨fun _ => rfl, fun _ => rfl⟩, [], .start, fun _ mem => by cases mem⟩, fun _ mem => by cases mem⟩
  | @resumed earlier began₀ ids₀ ended₀ taken env₀ appending₀ _ reached running cut ih =>
    have before := ih fun inv mem => apart inv (List.mem_cons_of_mem _ mem)
    have reachedKept := reached.keptLife (apart _ List.mem_cons_self) before
    exact reachedKept.1.resume reachedKept.2 reached.components.queue env₀ appending₀ running cut
      (Reachable.keptLife.oneId reached (apart _ List.mem_cons_self))

/-! ## The last row a resume reads -/

theorem handle_lastRows (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (event : QueueEvent) :
    (handle cfg env s event).lastRows = s.lastRows := by
  cases event with
  | start task attempt running slots =>
    simp only [handle]
    split <;> (try split) <;> rfl
  | asked task number =>
    show (s.wakeAnswered cfg task.key number).lastRows = _
    rw [wakeAnswered_shape]
  | _ => rfl

theorem handleAll_lastRows (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (events : List QueueEvent) (s : PipelineState), (events.foldl (handle cfg env) s).lastRows = s.lastRows := by
  intro events
  induction events with
  | nil => intro s; rfl
  | cons event rest ih => intro s; exact (ih _).trans (handle_lastRows cfg env s event)

theorem tellCancel_lastRows (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) :
    (s.tellCancel cfg env key).lastRows = s.lastRows := by
  unfold PipelineState.tellCancel
  dsimp only
  split
  · exact handleAll_lastRows cfg env _ _
  · exact handleAll_lastRows cfg env _ _

theorem cancelTask_lastRows (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) (reason : String) :
    (s.cancelTask cfg env key reason cause).1.lastRows = s.lastRows :=
  cancelTask_induct (·.lastRows = s.lastRows) rfl fun c => tellCancel_lastRows cfg env { s with cancels := c } key

theorem cancelEach_lastRows (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), (keys.foldl (PipelineState.cancelOne cfg env) s).lastRows = s.lastRows := by
  intro keys
  induction keys with
  | nil => intro s; rfl
  | cons key rest ih => intro s; exact (ih _).trans (cancelTask_lastRows cfg env s key unawaitedReason)

theorem drive_lastRows (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (driver : FlowDriverState)
    (made : List Task) : (s.drive cfg env driver made).lastRows = s.lastRows := by
  unfold PipelineState.drive
  dsimp only
  rw [cancelEach_lastRows]
  exact handleAll_lastRows cfg env _ _

/-- In an invocation, each key's last journal row, as the invocation read it as it began, stays
what the resume's skip reads. -/
theorem Reachable.lastRows_began {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) : s.lastRows = began.lastRows := by
  induction h with
  | start => rfl
  | @called _ _ s env call decl unit asked after params node _ made _ ih =>
    rw [taskCall_called made, drive_lastRows]; exact ih
  | @refused _ _ s env call decl unit asked after params why _ refused ih =>
    rw [taskCall_refused refused]; exact ih
  | pass env _ ih => exact (handleAll_lastRows cfg env _ _).trans ih
  | done env _ _ _ _ _ _ _ _ _ _ ih => exact (handleAll_lastRows cfg env _ _).trans ih
  | giveUp env _ ih => exact (handleAll_lastRows cfg env _ _).trans ih
  | take _ _ _ _ _ _ ih => exact ih
  | ask _ _ _ _ _ ih => exact ih
  | emit _ _ _ _ _ _ ih => exact ih
  | @poll _ _ s key _ _ _ ih =>
    refine Eq.trans ?_ ih
    unfold PipelineState.poll
    split
    · rfl
    · split <;> rfl
  | personNotice _ _ _ ih => exact ih
  | notify key id text _ ih => rcases notify_cases cfg _ key id text with is | is <;> rw [is] <;> exact ih
  | reserve _ _ _ _ ih => exact ih
  | stop _ ih => exact ih
  | settle _ _ _ _ ih => exact ih
  | question _ _ _ _ _ _ _ ih => exact ih
  | @pollAsk _ _ s key written _ _ _ ih => rw [(pollAsk_step cfg s key written).shape]; exact ih
  | handAnswer _ _ _ _ _ _ _ ih => exact ih
  | @answer _ _ s key number text _ ih => rw [(answer_step cfg s key number text).shape]; exact ih
  | @closeAsked _ _ s env ready now lost _ ih => rw [(closeAsked_step cfg s env ready now lost).shape]; exact ih
  | resume _ _ => rfl
  | readNotices _ _ ih => exact ih
  | cancelTask env key reason _ _ ih => exact (cancelTask_lastRows cfg env _ key reason).trans ih
  | @deadline _ _ s env call seconds inside _ ih =>
    rcases deadline_cases cfg env s call seconds inside with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih
    · exact (drive_lastRows cfg _ _ _ _).trans ih
  | _ => rename_i ih; exact (drive_lastRows cfg _ _ _ _).trans ih

/-- A row that `lastRows` keeps is followed by no row of its key. -/
theorem mem_lastRows : ∀ {rows : List JournalRow} {row : JournalRow}, row ∈ Contraagent.lastRows rows →
    ∃ A B, rows = A ++ row :: B ∧ ∀ r ∈ B, r.key ≠ row.key := by
  intro rows
  induction rows with
  | nil => intro row mem; cases mem
  | cons first rest ih =>
    intro row mem
    unfold Contraagent.lastRows at mem
    split at mem
    · obtain ⟨A, B, is, last⟩ := ih mem
      exact ⟨first :: A, B, by rw [is]; rfl, last⟩
    · rename_i none
      rcases List.mem_cons.mp mem with rfl | later
      · refine ⟨[], rest, rfl, fun r held same => none ?_⟩
        exact List.any_eq_true.mpr ⟨r, held, by simp [same]⟩
      · obtain ⟨A, B, is, last⟩ := ih later
        exact ⟨first :: A, B, by rw [is]; rfl, last⟩

/-! ## The notices half of a resume -/

/-- What a skipped task's sessions were handed is in its record. When the queue's skip accepts a
task in an invocation of a run, the key's row in the invocation's `lastRows` is a row the journal
held as the invocation began, which the run recorded at a `result` event from the key's notices
log `N` as it was then (`recordAttempt`), and the key's log is `N` with rows after it, each of
which that hands a session something is of a later life. So every row of the key's log, in any
invocation, that hands a session of the recorded life a notice or an answer is a row of `N`, and
every notice or answer it hands is one that the rows of `N` before it hold. This assumes that the
ids `uuid4` made in the earlier invocations did not collide. -/
theorem Invocations.skip_handed_recorded {cfg : PipelineConfig}
    {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState}
    (chain : Invocations cfg done began) (apart : ∀ inv ∈ done, (inv.2.1.map (·.id)).Nodup)
    {ids : List Task} {s : PipelineState} (h : Reachable cfg began ids s) (env : PipelineEnv)
    (task : Task) (skips : (s.queueEnv cfg env).skip task = true) :
    ∃ row N rest, s.lastRows.find? (·.key == task.key) = some row ∧ row ∈ journalRows cfg.format began.journal
      ∧ (∃ result attempt filledAfter filledFile life, result.task.key = task.key
          ∧ row = recordAttempt result attempt filledAfter filledFile life N)
      ∧ s.noticesOf cfg task.key = N ++ rest ∧ Notices.Reachable N ∧ Notices.HandedAfter N rest
      ∧ ∀ before handing after, s.noticesOf cfg task.key = before ++ handing :: after →
          Notices.hands handing = true → Notices.life before = Notices.life N →
          (∃ later, N = before ++ handing :: later)
            ∧ ∀ n ∈ Notices.handedBy handing, n < Notices.sentCount before
              ∧ (Notices.notices (s.noticesOf cfg task.key))[n]? = (Notices.notices N)[n]? := by
  obtain ⟨row, found, _, ok⟩ := queueEnv_skip_row s env task skips
  have rowKey : row.key = task.key := by simpa using List.find?_some found
  have inRows : row ∈ s.lastRows := List.mem_of_find?_eq_some found
  rw [h.lastRows_began] at inRows
  rcases h.began_resumed with rfl | ⟨_, _, ended₀, env₀, appending₀, taken, reached₀, _, cut₀, rfl⟩
  · cases inRows
  · -- The row is one an append was given: an earlier invocation recorded it.
    have read : row ∈ journalRows cfg.format (ended₀.resume cfg env₀ appending₀ taken).journal :=
      lastRows_subset _ row inRows
    obtain ⟨_, handed, reachedLog, keptRows⟩ := (chain.keptLife apart).1
    obtain ⟨logged, N, X, ⟨result, attempt, filledAfter, filledFile, life, resultKey, recorded⟩, notices, guarded⟩ :=
      keptRows row (journalRows_recorded cfg.format reachedLog row read)
    rw [rowKey] at logged notices
    -- This invocation began with the log closed, and wrote rows after it.
    have beganLog : (ended₀.resume cfg env₀ appending₀ taken).noticesOf cfg task.key
        = Notices.close (ended₀.noticesOf cfg task.key ++ cutRow cfg.noticeFormat env₀.noticesCut task.key) :=
      resume_noticesOf_entry cfg env₀ appending₀ ended₀ (reached₀.logsEnded.1 task.key) cut₀.1 logged
    obtain ⟨Y, current, handedY⟩ : ∃ Y, s.noticesOf cfg task.key = (ended₀.resume cfg env₀ appending₀ taken).noticesOf cfg task.key ++ Y
        ∧ Notices.HandedAfter ((ended₀.resume cfg env₀ appending₀ taken).noticesOf cfg task.key) Y := by
      rcases h.after task.key with empty | ⟨Y, is, _, handed⟩
      · rw [beganLog] at empty
        have := Notices.closed_close (ended₀.noticesOf cfg task.key ++ cutRow cfg.noticeFormat env₀.noticesCut task.key)
        rw [empty] at this
        cases this
      · exact ⟨Y, is, handed⟩
    have whole : s.noticesOf cfg task.key = N ++ (X ++ Y) := by
      rw [current, notices]; simp
    have reachedLog := h.components.notices task.key
    have reachedN : Notices.Reachable N := by
      rw [whole] at reachedLog
      exact Notices.Reachable.prefix reachedLog
    -- Every row after `N` that hands something is of a later life.
    have handedAll : Notices.HandedAfter N (X ++ Y) := by
      refine (guarded ok).1.append ?_
      rw [← notices]
      exact handedY
    refine ⟨row, N, X ++ Y, found, read,
      ⟨result, attempt, filledAfter, filledFile, life, resultKey.trans rowKey, recorded⟩, whole, reachedN, handedAll,
      fun before handing after split handing_ sameLife => ?_⟩
    rw [whole] at split
    rcases List.append_eq_append_iff.mp split with ⟨middle, atBefore, inRest⟩ | ⟨middle, atN, tail⟩
    · -- The row is after `N`: of a later life.
      have := handedAll middle handing after inRest handing_
      rw [← atBefore] at this
      omega
    · cases middle with
      | nil =>
        simp only [List.nil_append] at tail
        have := handedAll [] handing after tail.symm handing_
        simp only [List.append_nil] at atN this
        rw [atN] at this
        omega
      | cons first later =>
        simp only [List.cons_append, List.cons.injEq] at tail
        obtain ⟨rfl, _⟩ := tail
        -- The row is in `N`: what it hands, `N` holds.
        refine ⟨⟨later, atN⟩, fun n held => ?_⟩
        have below : n < Notices.sentCount before := reachedN.handedBy_sent atN held
        have belowN : n < Notices.sentCount N := by
          rw [atN]
          simp only [Notices.sentCount_append]
          omega
        refine ⟨below, ?_⟩
        rw [whole, Notices.notices_prefix _ _ belowN]

/-- The same, from the queue's log. For a `finished` event of a `skipped` result in the queue's log
of an invocation, the queue's skip accepted the task, with the answers of the outside of the step
in which the queue asked it (`Reachable.skipped_accepted`): no runner returns `skipped`. So the
key's row in the invocation's `lastRows` was recorded from the key's notices log `N`, and every
row that hands a session of the recorded life a notice or an answer, in any invocation, is a row
of `N`, which holds what it hands. -/
theorem Invocations.skipped_handed_recorded {cfg : PipelineConfig}
    {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState}
    (chain : Invocations cfg done began) (apart : ∀ inv ∈ done, (inv.2.1.map (·.id)).Nodup)
    {ids : List Task} {s : PipelineState} (h : Reachable cfg began ids s) {result : TaskResult}
    (finished : QueueEvent.finished result ∈ s.queue.log) (skipped : result.stop = Stop.skipped) :
    ∃ env, (s.queueEnv cfg env).skip result.task = true
      ∧ ∃ row N rest, s.lastRows.find? (·.key == result.task.key) = some row
        ∧ row ∈ journalRows cfg.format began.journal
        ∧ (∃ r attempt filledAfter filledFile life, r.task.key = result.task.key
            ∧ row = recordAttempt r attempt filledAfter filledFile life N)
        ∧ s.noticesOf cfg result.task.key = N ++ rest ∧ Notices.Reachable N ∧ Notices.HandedAfter N rest
        ∧ ∀ before handing after, s.noticesOf cfg result.task.key = before ++ handing :: after →
            Notices.hands handing = true → Notices.life before = Notices.life N →
            (∃ later, N = before ++ handing :: later)
              ∧ ∀ n ∈ Notices.handedBy handing, n < Notices.sentCount before
                ∧ (Notices.notices (s.noticesOf cfg result.task.key))[n]? = (Notices.notices N)[n]? := by
  obtain ⟨env, skips⟩ := h.skipped_accepted finished skipped
  exact ⟨env, skips, chain.skip_handed_recorded apart h env result.task skips⟩

end PipelineState

/-- info: 'Contraagent.PipelineState.Invocations.skip_handed_recorded' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Invocations.skip_handed_recorded

end Contraagent
