import Contraagent.Pipeline.Pipeline.Reuse
import Contraagent.Dispatch.Flow.Asks

/-!
# Questions and answers across a run

A task whose kind declares questions asks them through the tool `ask` while it runs: each is a
row of the task's emitted rows log (`Emitted.ask`), and its answer a notice of flow code in the
task's notices log (`Notices.sendAnswer`), which the tool alone hands to a session of the life
that asked (`Notices.handAnswer`). The run joins the two logs and the driver: the queue's poll
gives the driver each question of a running task (`pollAsk`), answering it at once when no flow
call reads the task's questions; flow code answers a question it was given (`answer`); and when
nothing but an answer may answer a flow call, the run answers every question no answer reached
(`closeQuestions`).

`Reachable.answers_asked`: in every state an invocation reaches, every answer that the notices
log of a key gained in the invocation answers a question that the life of the key's emitted rows
that began in the invocation holds, and a life holds one answer of each question at most
(`Notices.Reachable.answered_once`): each answer answers exactly one question that the emitted rows
log of the same life holds. The run sends an answer only to a question of that life that goes on
(`questionLive`), and that life stays the key's life, holding the question, for the rest of the
invocation (`AnswerFrame`).

`answered_notified`, `Invocations.skipped_unanswered`: a task whose life got an answer is never
skipped by a later resume. An answer is a notice of flow code (`Notices.notified_of_answer`), so
the journal row of an attempt of that life says `notified` (`recordAttempt`), and a resume never
skips a task whose last row says so (`resumeSkip_sound`); so the recorded life of every task a
resume skipped holds no answer.

`Reachable.answer_handed`: flow code's answer reaches the task. When flow code answers a question it
was given that got no answer, of the life that began in the invocation, which goes on, while the
task's notices log goes on, the run appends that answer, with the text flow code gave, and the tool
`ask` of any session of the life that asks for the answer hands that notice, by its number, and no
other. The run sends an answer only as the driver notes its question answered
(`Reachable.answersDriven`), and the current life of a notices log that goes on began in the
invocation (`Reachable.after`), so the life held no answer to the question before.

`Reachable.unread_answered`: a question that comes while no flow call reads its task's questions is
given to the flow code and answered at once (`Notices.noReader`); of a life that goes on, the tool
hands that answer as its session asks.

`Reachable.no_deadlock`: when every flow call waits and every task the driver queued that is still
to give its result waits for answers to its questions, and the poll gave the driver every row and
every question of each running task, the close of the questions closes no flow call
(`FlowDriverState.closeStuck` changes nothing) and leaves no question of those tasks with no
answer in the driver; and of each running task whose life goes on, the notices log then holds an
answer to every question the poll gave, which the tool hands as its session asks for it
(`Notices.handAnswer_found`): its wait ends.

`answer_not_live`, `Reachable.skipped_answers_refused`: an answer of flow code to a question of a
life that ended, or of a task a resume skipped, is recorded refused with its question and sent to no
life, so the tool hands it to no session; the notices log of a skipped task gains no answer in the
invocation.

`Reachable.skipped_asks`, `Invocations.skipped_asks`: of a task a resume skipped, the questions its
recorded life asked reach the flow code as that life asked them: the key's last row is a row the
journal held as the invocation began, which the run recorded of an attempt of the key from a notices
log whose current life got no answer; the life the row names is complete, its questions are
numbered 0, 1, …, m − 1 in the log, every result of the task the driver holds counts `m`, the driver
gave the flow code every one of them before it gave the result, and every `Asks` of the task gave
them in order, from the first.

`Reachable.asks_waiting`: an `Asks` that waits is open, gave every question of its task given, and
its task's result was not given: a wait whose next question or whose result came carries no waiting
mark, for the driver clears it as it gives either (`FlowDriverState.asked_feeds`,
`FlowDriverState.got_ends_asks`).

The theorems assume of the outside what the run's other theorems do: the ids `uuid4` made in the
invocation do not collide.
-/

namespace Contraagent

namespace PipelineState

/-! ## A change that sends no answer -/

/-- Rows none of which is an answer of flow code sent. -/
def NoAnswer (rows : List NoticeRow) : Prop :=
  ∀ text q, NoticeRow.sent .flow text (some q) ∉ rows

theorem noAnswer_append {a b : List NoticeRow} (first : NoAnswer a) (second : NoAnswer b) : NoAnswer (a ++ b) := by
  intro text q mem
  rcases List.mem_append.mp mem with old | new
  · exact first text q old
  · exact second text q new

/-- `t` is `s` after a change that sends no answer: each key's notices log is that of `s` with rows
after it, none an answer sent; the life of a key's emitted rows that began in the invocation stays
that life, and holds at least the questions it held; and the last line of every log is ended. -/
structure AnswerFrame (cfg : PipelineConfig) (s t : PipelineState) : Prop where
  notices : ∀ key, ∃ added, t.noticesOf cfg key = s.noticesOf cfg key ++ added ∧ NoAnswer added
  lives : ∀ key life, s.lifeOf cfg key = some life →
    t.lifeOf cfg key = some life ∧ (Emitted.asksOf life (s.emittedOf cfg key)).length ≤ (Emitted.asksOf life (t.emittedOf cfg key)).length
  ended : t.LogsEnded

theorem AnswerFrame.refl {cfg : PipelineConfig} (s : PipelineState) (ended : s.LogsEnded) : AnswerFrame cfg s s :=
  ⟨fun _ => ⟨[], by simp, fun _ _ mem => nomatch mem⟩, fun _ _ is => ⟨is, Nat.le_refl _⟩, ended⟩

theorem AnswerFrame.trans {cfg : PipelineConfig} {s t u : PipelineState} (first : AnswerFrame cfg s t)
    (second : AnswerFrame cfg t u) : AnswerFrame cfg s u := by
  refine ⟨fun key => ?_, fun key life is => ?_, second.ended⟩
  · obtain ⟨a, isA, quietA⟩ := first.notices key
    obtain ⟨b, isB, quietB⟩ := second.notices key
    exact ⟨a ++ b, by rw [isB, isA, List.append_assoc], noAnswer_append quietA quietB⟩
  · obtain ⟨isT, le⟩ := first.lives key life is
    obtain ⟨isU, le'⟩ := second.lives key life isT
    exact ⟨isU, Nat.le_trans le le'⟩

/-- A state with the same notices logs, the same emitted rows logs and the same `polled` entries
of a life. -/
theorem AnswerFrame.same {cfg : PipelineConfig} {s t : PipelineState} (ended : s.LogsEnded)
    (notices : t.notices = s.notices) (emitted : t.emitted = s.emitted)
    (polled : ∀ key, (t.polled.lookup key).isSome = (s.polled.lookup key).isSome) : AnswerFrame cfg s t := by
  have em : ∀ key, t.emittedOf cfg key = s.emittedOf cfg key := fun key => by simp [emittedOf, emittedLog, emitted]
  have lives : ∀ key, t.lifeOf cfg key = s.lifeOf cfg key := fun key => by
    unfold lifeOf
    have := polled key
    cases ht : t.polled.lookup key <;> cases hs : s.polled.lookup key <;> simp_all
  refine ⟨fun key => ⟨[], by simp [noticesOf, noticesLog, notices], fun _ _ mem => nomatch mem⟩,
    fun key life is => ⟨by rw [lives]; exact is, by rw [em]; exact Nat.le_refl _⟩, ended.same notices emitted⟩

/-- A change of one key's notices log that appends no answer sent. -/
theorem AnswerFrame.withNotices {cfg : PipelineConfig} {s : PipelineState} (ended : s.LogsEnded) (key : Key)
    (change : List NoticeRow → List NoticeRow) (grows : ∀ log, log <+: change log)
    (quiet : ∃ added, change (s.noticesOf cfg key) = s.noticesOf cfg key ++ added ∧ NoAnswer added) :
    AnswerFrame cfg s (s.withNotices cfg key change) := by
  refine ⟨fun other => ?_, fun other life is => ⟨is, Nat.le_refl _⟩, ended.withNotices cfg key change⟩
  rw [noticesOf_change ended cfg key other change grows]
  split
  · rename_i same; subst same; exact quiet
  · exact ⟨[], by simp, fun _ _ mem => nomatch mem⟩

/-- A change of one key's emitted rows log that keeps the current life of a key whose life began in
the invocation, with at least the questions it held. -/
theorem AnswerFrame.withEmitted {cfg : PipelineConfig} {s : PipelineState} (ended : s.LogsEnded) (key : Key)
    (change : List EmittedRow → List EmittedRow) (grows : ∀ log, log <+: change log)
    (keeps : ∀ life, s.lifeOf cfg key = some life →
      Emitted.currentLife (change (s.emittedOf cfg key)) = some life
        ∧ (Emitted.asksOf life (s.emittedOf cfg key)).length ≤ (Emitted.asksOf life (change (s.emittedOf cfg key))).length) :
    AnswerFrame cfg s (s.withEmitted cfg key change) := by
  refine ⟨fun other => ⟨[], by simp only [List.append_nil]; rfl, fun _ _ mem => nomatch mem⟩,
    fun other life is => ?_, ended.withEmitted cfg key change⟩
  have em := emittedOf_change ended cfg key other change grows
  by_cases same : other = key
  · subst same
    obtain ⟨current, more⟩ := keeps life is
    have polled : (s.polled.lookup other).isSome = true := by
      unfold lifeOf at is
      cases found : s.polled.lookup other with
      | none => rw [found] at is; cases is
      | some _ => rfl
    refine ⟨?_, ?_⟩
    · unfold lifeOf
      obtain ⟨count, found⟩ := Option.isSome_iff_exists.mp polled
      show (s.polled.lookup other).bind (fun _ => Emitted.currentLife ((s.withEmitted cfg other change).emittedOf cfg other)) = _
      rw [found, em]
      simpa using current
    · rw [em]; simpa using more
  · have lv : (s.withEmitted cfg key change).lifeOf cfg other = s.lifeOf cfg other := by
      unfold lifeOf
      show (s.polled.lookup other).bind (fun _ => Emitted.currentLife ((s.withEmitted cfg key change).emittedOf cfg other)) = _
      rw [em]; simp [same]
    rw [lv, em]; simp only [same, ↓reduceIte]
    exact ⟨is, Nat.le_refl _⟩

/-- The end of a life keeps it the current life, with the questions it holds. -/
theorem finish_keeps (log : List EmittedRow) (life : Nat) (current : Emitted.currentLife log = some life) :
    Emitted.currentLife (Emitted.finish log) = some life ∧ Emitted.asksOf life (Emitted.finish log) = Emitted.asksOf life log := by
  rcases Emitted.finish_log log with same | ⟨_, _, _, is⟩
  · rw [same]; exact ⟨current, rfl⟩
  · rw [is]; simp [Emitted.asksOf, current]

theorem AnswerFrame.finishLife {cfg : PipelineConfig} {s : PipelineState} (ended : s.LogsEnded) (key : Key) :
    AnswerFrame cfg s (s.finishLife cfg key) := by
  refine AnswerFrame.withEmitted ended key _ (finishLife_grows s key) fun life is => ?_
  have polled : (s.polled.lookup key).isSome = true := by
    unfold lifeOf at is
    cases found : s.polled.lookup key with
    | none => rw [found] at is; cases is
    | some _ => rfl
  have current : Emitted.currentLife (s.emittedOf cfg key) = some life := by
    unfold lifeOf at is
    obtain ⟨count, found⟩ := Option.isSome_iff_exists.mp polled
    rw [found] at is
    simpa using is
  simp only [polled, ↓reduceIte]
  obtain ⟨c, a⟩ := finish_keeps _ life current
  exact ⟨c, by rw [a]; exact Nat.le_refl _⟩

/-- The run handles an event of the queue: it sends no answer, and the life of a key that began in
the invocation stays. -/
theorem AnswerFrame.handle {cfg : PipelineConfig} {s : PipelineState} (ended : s.LogsEnded) (env : PipelineEnv)
    (event : QueueEvent) : AnswerFrame cfg s (handle cfg env s event) := by
  cases event with
  | queued task =>
    refine AnswerFrame.withNotices ended _ _ Notices.reopen_grows ?_
    unfold Notices.reopen
    split
    · exact ⟨[.reopened], rfl, by simp [NoAnswer]⟩
    · exact ⟨[], by simp, fun _ _ mem => nomatch mem⟩
  | start task attempt running slots =>
    simp only [PipelineState.handle]
    split
    · rename_i failed
      have unpolled : s.polled.lookup task.key = none := by
        simp only [Bool.and_eq_true, unbegun, Option.isNone_iff_eq_none] at failed
        exact failed.1.2
      split
      · refine AnswerFrame.withEmitted ended _ _ Emitted.begin_prefix fun life is => ?_
        simp [lifeOf, unpolled] at is
      · exact AnswerFrame.refl s ended
    · have framed : AnswerFrame cfg s (if s.unbegun cfg task.key then
          (s.withEmitted cfg task.key fun log => (Emitted.begin log).1).withPolled task.key 0 else s) := by
        split
        · rename_i first
          have unpolled : s.polled.lookup task.key = none := by
            simp only [Bool.and_eq_true, unbegun, Option.isNone_iff_eq_none] at first
            exact first.2
          have begun := AnswerFrame.withEmitted (cfg := cfg) ended task.key (fun log => (Emitted.begin log).1)
            Emitted.begin_prefix fun life is => by simp [lifeOf, unpolled] at is
          refine ⟨begun.notices, fun key life is => ?_, begun.ended.same rfl rfl⟩
          by_cases same : key = task.key
          · subst same; simp [lifeOf, unpolled] at is
          · obtain ⟨isB, le⟩ := begun.lives key life is
            refine ⟨?_, le⟩
            unfold lifeOf at isB ⊢
            simp only [withPolled, lookup_set, same, ↓reduceIte]
            exact isB
        · exact AnswerFrame.refl s ended
      exact ⟨framed.notices, framed.lives, framed.ended.same rfl rfl⟩
  | result result attempt => exact AnswerFrame.same ended rfl rfl fun _ => rfl
  | ended result attempt =>
    have finished := AnswerFrame.finishLife (cfg := cfg) ended result.task.key
    have closed := AnswerFrame.withNotices (cfg := cfg) finished.ended result.task.key Notices.close Notices.close_grows
      (by
        unfold Notices.close
        split
        · exact ⟨[], by simp, fun _ _ mem => nomatch mem⟩
        · exact ⟨[.closed], rfl, by simp [NoAnswer]⟩)
    have both := finished.trans closed
    exact ⟨both.notices, both.lives, both.ended.same rfl rfl⟩
  | deferred task cause =>
    have finished := AnswerFrame.finishLife (cfg := cfg) ended task.key
    have closed := AnswerFrame.withNotices (cfg := cfg) finished.ended task.key Notices.close Notices.close_grows
      (by
        unfold Notices.close
        split
        · exact ⟨[], by simp, fun _ _ mem => nomatch mem⟩
        · exact ⟨[.closed], rfl, by simp [NoAnswer]⟩)
    have both := finished.trans closed
    exact ⟨both.notices, both.lives, both.ended.same rfl rfl⟩
  | finished result => exact AnswerFrame.same ended rfl rfl fun _ => rfl
  | duplicateKeyRefused => exact AnswerFrame.refl s ended
  | retry => exact AnswerFrame.refl s ended
  | throttle => exact AnswerFrame.refl s ended

theorem AnswerFrame.handleAll {cfg : PipelineConfig} (env : PipelineEnv) :
    ∀ (events : List QueueEvent) (s : PipelineState), s.LogsEnded →
      AnswerFrame cfg s (events.foldl (PipelineState.handle cfg env) s) := by
  intro events
  induction events with
  | nil => intro s ended; exact AnswerFrame.refl s ended
  | cons event rest ih =>
    intro s ended
    have first := AnswerFrame.handle (cfg := cfg) ended env event
    exact first.trans (ih _ first.ended)

theorem AnswerFrame.withQueue {cfg : PipelineConfig} {s : PipelineState} (ended : s.LogsEnded) (env : PipelineEnv)
    (q : QueueState) : AnswerFrame cfg s (s.withQueue cfg env q) := by
  have moved : AnswerFrame cfg s { s with queue := q } := AnswerFrame.same ended rfl rfl fun _ => rfl
  exact moved.trans (AnswerFrame.handleAll env _ _ moved.ended)

theorem AnswerFrame.cancelOne {cfg : PipelineConfig} {s : PipelineState} (ended : s.LogsEnded) (env : PipelineEnv)
    (key : Key) : AnswerFrame cfg s (s.cancelOne cfg env key) := by
  unfold PipelineState.cancelOne
  dsimp only
  have queued := AnswerFrame.withQueue (cfg := cfg) ended env (cancel (s.queueEnv cfg env) s.queue key).1
  split
  · refine queued.trans (AnswerFrame.withNotices queued.ended key Notices.close Notices.close_grows ?_)
    unfold Notices.close
    split
    · exact ⟨[], by simp, fun _ _ mem => nomatch mem⟩
    · exact ⟨[.closed], rfl, by simp [NoAnswer]⟩
  · exact queued

theorem AnswerFrame.cancelEach {cfg : PipelineConfig} (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), s.LogsEnded →
      AnswerFrame cfg s (keys.foldl (PipelineState.cancelOne cfg env) s) := by
  intro keys
  induction keys with
  | nil => intro s ended; exact AnswerFrame.refl s ended
  | cons key rest ih =>
    intro s ended
    have first := AnswerFrame.cancelOne (cfg := cfg) ended env key
    exact first.trans (ih _ first.ended)

theorem AnswerFrame.drive {cfg : PipelineConfig} {s : PipelineState} (ended : s.LogsEnded) (env : PipelineEnv)
    (driver : FlowDriverState) (made : List Task) : AnswerFrame cfg s (s.drive cfg env driver made) := by
  unfold PipelineState.drive
  dsimp only
  have moved : AnswerFrame cfg s (s.withDriver cfg env driver) := AnswerFrame.same ended rfl rfl fun _ => rfl
  have queued := moved.trans (AnswerFrame.withQueue (cfg := cfg) moved.ended env
    (extend ((s.withDriver cfg env driver).queueEnv cfg env) s.queue
      (made.filter fun task => (newer s.driver.sent driver.sent).contains task.key)))
  exact queued.trans (AnswerFrame.cancelEach env _ _ queued.ended)

theorem AnswerFrame.taskCall {cfg : PipelineConfig} {s : PipelineState} (ended : s.LogsEnded) (env : PipelineEnv)
    (call : Option FlowCallPath) (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key) :
    AnswerFrame cfg s (s.taskCall cfg env call decl unit asked after) := by
  unfold PipelineState.taskCall
  have graphed : AnswerFrame cfg s { s with graph := (s.graphCall call decl unit asked after).1 } :=
    AnswerFrame.same ended rfl rfl fun _ => rfl
  split
  · exact graphed
  · exact graphed.trans (AnswerFrame.drive graphed.ended env _ _)

theorem AnswerFrame.poll {cfg : PipelineConfig} {s : PipelineState} (ended : s.LogsEnded) (key : Key) :
    AnswerFrame cfg s (s.poll cfg key) := by
  unfold PipelineState.poll
  split
  · exact AnswerFrame.refl s ended
  · rename_i count entry
    split
    · refine AnswerFrame.same ended rfl rfl fun other => ?_
      simp only [withPolled, lookup_set]
      split
      · rename_i same; subst same; rw [entry]; rfl
      · rfl
    · exact AnswerFrame.refl s ended

/-! ## Each answer answers a question of its life -/

/-- What every state an invocation reaches keeps, of the invocation that began with `began`: each
key's notices log is the log the invocation began with, with rows `X` after it; and every answer
sent among `X` answers a question that the life of the key's emitted rows that began in the
invocation holds. -/
def AnswersOk (cfg : PipelineConfig) (began s : PipelineState) : Prop :=
  (∀ key, ∃ X, s.noticesOf cfg key = began.noticesOf cfg key ++ X)
    ∧ ∀ key X, s.noticesOf cfg key = began.noticesOf cfg key ++ X → ∀ text q, NoticeRow.sent .flow text (some q) ∈ X →
      ∃ life, s.lifeOf cfg key = some life ∧ q < (Emitted.asksOf life (s.emittedOf cfg key)).length

theorem AnswersOk.frame {cfg : PipelineConfig} {began s t : PipelineState} (h : AnswersOk cfg began s)
    (step : AnswerFrame cfg s t) : AnswersOk cfg began t := by
  refine ⟨fun key => ?_, fun key X' is text q mem => ?_⟩
  · obtain ⟨X, isS⟩ := h.1 key
    obtain ⟨added, isT, _⟩ := step.notices key
    exact ⟨X ++ added, by rw [isT, isS, List.append_assoc]⟩
  · obtain ⟨X, isS⟩ := h.1 key
    obtain ⟨added, isT, quiet⟩ := step.notices key
    rw [isT, isS, List.append_assoc] at is
    have rest := List.append_cancel_left is
    rw [← rest] at mem
    rcases List.mem_append.mp mem with old | new
    · obtain ⟨life, lifeIs, within⟩ := h.2 key X isS text q old
      obtain ⟨lifeT, more⟩ := step.lives key life lifeIs
      exact ⟨life, lifeT, Nat.lt_of_lt_of_le within more⟩
    · exact absurd new (quiet text q)

/-- A change of one key's notices log whose answers sent answer questions of the life of its
emitted rows that began in the invocation. -/
theorem AnswersOk.withNotices {cfg : PipelineConfig} {began s : PipelineState} (h : AnswersOk cfg began s)
    (ended : s.LogsEnded) (key : Key) (change : List NoticeRow → List NoticeRow) (grows : ∀ log, log <+: change log)
    (valid : ∃ added, change (s.noticesOf cfg key) = s.noticesOf cfg key ++ added
      ∧ ∀ text q, NoticeRow.sent .flow text (some q) ∈ added →
        ∃ life, s.lifeOf cfg key = some life ∧ q < (Emitted.asksOf life (s.emittedOf cfg key)).length) :
    AnswersOk cfg began (s.withNotices cfg key change) := by
  have look := noticesOf_change ended cfg key
  refine ⟨fun other => ?_, fun other X' is text q mem => ?_⟩
  · obtain ⟨X, isS⟩ := h.1 other
    rw [look other change grows]
    split
    · rename_i same; subst same
      obtain ⟨added, isC, _⟩ := valid
      exact ⟨X ++ added, by rw [isC, isS, List.append_assoc]⟩
    · exact ⟨X, isS⟩
  · obtain ⟨X, isS⟩ := h.1 other
    rw [look other change grows] at is
    split at is
    · rename_i same; subst same
      obtain ⟨added, isC, answers⟩ := valid
      rw [isC, isS, List.append_assoc] at is
      have rest := List.append_cancel_left is
      rw [← rest] at mem
      rcases List.mem_append.mp mem with old | new
      · exact h.2 other X isS text q old
      · exact answers text q new
    · rw [isS] at is
      have rest := List.append_cancel_left is
      rw [← rest] at mem
      exact h.2 other X isS text q mem

/-- The run sends an answer only to a question of the life of the key's emitted rows that began in
the invocation, which goes on and holds the question. -/
theorem AnswersOk.sendAnswer {cfg : PipelineConfig} {began s : PipelineState} (h : AnswersOk cfg began s)
    (ended : s.LogsEnded) (key : Key) (number : Nat) (text : String) :
    AnswersOk cfg began (s.sendAnswer cfg key number text) := by
  refine h.withNotices ended key _ (Notices.sendAnswer_grows _ _ _) ?_
  unfold Notices.sendAnswer
  split
  · exact ⟨[], by simp, fun _ _ mem => nomatch mem⟩
  · split
    · exact ⟨[_], rfl, fun _ _ mem => by simp at mem⟩
    · rename_i open_
      have live : s.questionLive cfg key number = true := by
        cases hq : s.questionLive cfg key number <;> simp_all
      refine ⟨[_], rfl, fun text' q mem => ?_⟩
      simp only [List.mem_singleton, NoticeRow.sent.injEq, Option.some.injEq] at mem
      obtain ⟨_, _, rfl⟩ := mem
      unfold questionLive at live
      split at live
      · cases live
      · rename_i life found
        simp only [Bool.and_eq_true, decide_eq_true_eq] at live
        exact ⟨life, found, live.2⟩

/-- A change of the driver alone. -/
theorem AnswersOk.withDriver {cfg : PipelineConfig} {began s : PipelineState} (h : AnswersOk cfg began s)
    (driver : FlowDriverState) : AnswersOk cfg began { s with driver := driver } := h

theorem answersOk_asksKeep (cfg : PipelineConfig) (began : PipelineState) : AsksKeep cfg (AnswersOk cfg began) :=
  ⟨fun _ d _ h => h.withDriver d, fun _ key number text ended h => h.sendAnswer ended key number text⟩

/-- An emit keeps the current life, with the questions it holds. -/
theorem emit_keeps (cap : Option Nat) (attempt : Nat) (session : String) (log : List EmittedRow) (life : Nat)
    (current : Emitted.currentLife log = some life) :
    Emitted.currentLife (Emitted.emit cap attempt session log).1 = some life
      ∧ (Emitted.asksOf life log).length ≤ (Emitted.asksOf life (Emitted.emit cap attempt session log).1).length := by
  rcases Emitted.emit_log cap attempt session log with same | ⟨_, _, _, _, is⟩
  · rw [same]; exact ⟨current, Nat.le_refl _⟩
  · rw [is]; simp [Emitted.asksOf, current]

/-- A question keeps the current life, with at least the questions it held. -/
theorem ask_keeps (cap : Option Nat) (attempt : Nat) (session : String) (same : Nat → Bool) (log : List EmittedRow)
    (life : Nat) (current : Emitted.currentLife log = some life) :
    Emitted.currentLife (Emitted.ask cap attempt session same log).1 = some life
      ∧ (Emitted.asksOf life log).length ≤ (Emitted.asksOf life (Emitted.ask cap attempt session same log).1).length := by
  refine ⟨by rw [(Emitted.ask_rows_kept cap attempt session same log life).2.2.2.1]; exact current, ?_⟩
  obtain ⟨rest, is⟩ := (Emitted.ask_grows cap attempt session same log).extends
  rw [is, Emitted.asksOf_append, List.length_append]
  exact Nat.le_add_right _ _

theorem lifeOf_current {cfg : PipelineConfig} {s : PipelineState} {key : Key} {life : Nat}
    (is : s.lifeOf cfg key = some life) : Emitted.currentLife (s.emittedOf cfg key) = some life := by
  unfold lifeOf at is
  cases found : s.polled.lookup key with
  | none => rw [found] at is; cases is
  | some _ => rw [found] at is; simpa using is

theorem take_noAnswer (session : String) (point : NoticePoint) (log : List NoticeRow) :
    ∃ added, (Notices.take session point log).1 = log ++ added ∧ NoAnswer added := by
  rcases Notices.take_appends session point log with same | ⟨row, more⟩
  · exact ⟨[], by simp [same], fun _ _ mem => nomatch mem⟩
  · refine ⟨[row], more, fun text q mem => ?_⟩
    rw [List.mem_singleton] at mem
    subst mem
    unfold Notices.take at more
    split at more
    · simp at more
    · dsimp only at more
      split at more <;> simp at more

theorem send_noAnswer (sender : NoticeSender) (text : String) (maxNotices maxLength : Option Nat) (log : List NoticeRow) :
    ∃ added, (Notices.send sender text maxNotices maxLength log).1 = log ++ added ∧ NoAnswer added := by
  unfold Notices.send
  split
  · exact ⟨[_], rfl, fun _ _ mem => by simp at mem⟩
  · unfold Notices.refuse
    cases sender
    · exact ⟨[], by simp, fun _ _ mem => nomatch mem⟩
    · exact ⟨[_], rfl, fun _ _ mem => by simp at mem⟩

theorem notifyChange_noAnswer (cfg : PipelineConfig) (s : PipelineState) (key : Key) (text : String) (log : List NoticeRow) :
    ∃ added, s.notifyChange cfg key text log = log ++ added ∧ NoAnswer added := by
  obtain ⟨opened, is, which, _⟩ := notifyChange_appends cfg s key text log
  unfold PipelineState.notifyChange
  rw [is]
  obtain ⟨more, sent, quiet⟩ := send_noAnswer .flow text (cfg.maxNotices key) (cfg.maxLength key) (log ++ opened)
  refine ⟨opened ++ more, by rw [sent, List.append_assoc], noAnswer_append ?_ quiet⟩
  rcases which with rfl | rfl <;> simp [NoAnswer]

theorem handAnswer_noAnswer (session : String) (question : Nat) (log : List NoticeRow) :
    ∃ added, (Notices.handAnswer session question log).1 = log ++ added ∧ NoAnswer added := by
  rcases Notices.handAnswer_appends session question log with same | ⟨row, more⟩
  · exact ⟨[], by simp [same], fun _ _ mem => nomatch mem⟩
  · refine ⟨[row], more, fun text q mem => ?_⟩
    rw [List.mem_singleton] at mem
    subst mem
    unfold Notices.handAnswer at more
    split at more
    · simp at more
    · split at more
      · simp at more
      · split at more <;> simp at more

/-- In every state an invocation reaches, what `AnswersOk` says. -/
theorem Reachable.answersOk {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) : AnswersOk cfg began s := by
  have fresh : ∀ (t : PipelineState), AnswersOk cfg t t := fun t =>
    ⟨fun _ => ⟨[], by simp⟩, fun key X is text q mem => by
      have empty : X = [] := by simpa using is.symm
      rw [empty] at mem
      cases mem⟩
  induction h with
  | start => exact fresh _
  | called env call decl unit asked after _ reached _ _ ih =>
    exact ih.frame (AnswerFrame.taskCall reached.logsEnded env call decl unit asked after)
  | refused env call decl unit asked after _ reached _ ih =>
    exact ih.frame (AnswerFrame.taskCall reached.logsEnded env call decl unit asked after)
  | createTop env reached ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | create env _ reached _ ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | wait env _ _ reached _ ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | waited env _ _ _ reached ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | give env reached ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | cancelled env _ reached ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | ended env _ _ reached ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | closeStuck env _ reached ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | endStuck env _ reached ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | cancelRest env reached ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | closeRest env reached ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | iterate env _ _ reached _ ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | nextRow env _ _ reached ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | closeRows env _ reached ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | arrivals env _ _ reached _ ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | addSource env _ _ reached _ ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | nextArrival env _ _ reached ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | closeArrivals env _ reached ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | started env _ reached _ ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | iterateAsks env _ _ reached _ ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | nextAsk env _ _ reached ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | closeAsks env _ reached ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | pass env reached ih => exact ih.frame (AnswerFrame.withQueue reached.logsEnded env _)
  | done env _ _ _ reached _ _ _ _ _ ih => exact ih.frame (AnswerFrame.withQueue reached.logsEnded env _)
  | giveUp env reached ih => exact ih.frame (AnswerFrame.withQueue reached.logsEnded env _)
  | take key session point reached _ _ ih =>
    exact ih.frame (AnswerFrame.withNotices reached.logsEnded key _ (Notices.take_grows session point)
      (take_noAnswer session point _))
  | ask key session reached _ _ ih =>
    refine ih.frame (AnswerFrame.withNotices reached.logsEnded key _ (Notices.ask_grows session) ?_)
    rw [(Notices.ask_take session _).1]
    exact take_noAnswer session .asked _
  | emit key attempt session reached _ _ ih =>
    exact ih.frame (AnswerFrame.withEmitted reached.logsEnded key _ (Emitted.emit_prefix _ attempt session)
      fun life is => emit_keeps _ attempt session _ life (lifeOf_current is))
  | question key attempt session same reached _ _ ih =>
    exact ih.frame (AnswerFrame.withEmitted reached.logsEnded key _ (Emitted.ask_prefix _ attempt session same)
      fun life is => ask_keeps _ attempt session same _ life (lifeOf_current is))
  | poll key reached _ _ ih => exact ih.frame (AnswerFrame.poll reached.logsEnded key)
  | reserve _ _ reached _ ih => exact ih.frame (AnswerFrame.same reached.logsEnded rfl rfl fun _ => rfl)
  | settle _ _ reached _ ih => exact ih.frame (AnswerFrame.same reached.logsEnded rfl rfl fun _ => rfl)
  | personNotice key text reached ih =>
    exact ih.frame (AnswerFrame.withNotices reached.logsEnded key _ (Notices.send_grows _ _ _ _)
      (send_noAnswer .person text none none _))
  | @notify _ _ s key text reached ih =>
    exact ih.frame (AnswerFrame.withNotices reached.logsEnded key _ (notifyChange_grows cfg s key text)
      (notifyChange_noAnswer cfg s key text _))
  | handAnswer key session number reached _ _ ih =>
    exact ih.frame (AnswerFrame.withNotices reached.logsEnded key _ (Notices.handAnswer_grows session number)
      (handAnswer_noAnswer session number _))
  | pollAsk key reached _ _ ih => exact (answersOk_asksKeep cfg _).pollAsk reached.logsEnded ih key
  | answer key number text reached ih => exact (answersOk_asksKeep cfg _).answer reached.logsEnded ih key number text
  | closeQuestions ready reached ih => exact (answersOk_asksKeep cfg _).closeQuestions reached.logsEnded ih ready
  | resume _ _ _ _ _ _ => exact fresh _

/-- Each answer answers exactly one question that the emitted rows log of the same life holds. In
every state an invocation reaches, of every key: every answer that the key's notices log gained in
the invocation answers the question it names, which the life of the key's emitted rows that began
in the invocation holds; that life is the key's, as the journal row of its attempt names it
(`lifeOf`); and the notices log holds one answer of each question at most in each of its lives. -/
theorem Reachable.answers_asked {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (key : Key) :
    ∃ X, s.noticesOf cfg key = began.noticesOf cfg key ++ X
      ∧ (∀ text q, NoticeRow.sent .flow text (some q) ∈ X →
          ∃ life, s.lifeOf cfg key = some life ∧ ∃ attempt session,
            (Emitted.asksOf life (s.emittedOf cfg key))[q]? = some (q, attempt, session))
      ∧ ∀ l q, Notices.answersTo (s.noticesOf cfg key) l q ≤ 1 := by
  have ok := h.answersOk
  obtain ⟨X, is⟩ := ok.1 key
  have reach := h.components.emitted key
  refine ⟨X, is, fun text q mem => ?_, fun l q => (h.components.notices key).answered_once l q⟩
  obtain ⟨life, lifeIs, within⟩ := ok.2 key X is text q mem
  refine ⟨life, lifeIs, ?_⟩
  have numbered := reach.asks_numbered life
  obtain ⟨⟨number, attempt, session⟩, at_⟩ : ∃ entry, (Emitted.asksOf life (s.emittedOf cfg key))[q]? = some entry :=
    ⟨_, List.getElem?_eq_getElem within⟩
  have : ((Emitted.asksOf life (s.emittedOf cfg key)).map (·.1))[q]? = some number := by
    rw [List.getElem?_map, at_]; rfl
  rw [numbered, List.getElem?_range within] at this
  cases this
  exact ⟨attempt, session, at_⟩

/-! ## A task whose life got an answer is never skipped -/

/-- The journal row the run records of an attempt, from a notices log whose current life holds an
answer, says that flow code sent the life a notice. -/
theorem answered_notified (result : TaskResult) (attempt filledAfter filledFile : String) (life : Option Nat)
    {log : List NoticeRow} {question n : Nat} (found : Notices.answerOf question log = some n) :
    (recordAttempt result attempt filledAfter filledFile life log).notified = true :=
  Notices.notified_of_answer found

/-- A resume never skips a task whose last journal row says that flow code sent its life a notice,
as the row of an attempt whose life got an answer says. -/
theorem answered_not_skipped (env : ResumeEnv) (rows : List JournalRow) (decided : ResumeState) (task : Task)
    {row : JournalRow} (last : rows.find? (·.key == task.key) = some row) (notified : row.notified = true) :
    (resumeSkip env rows decided task).2 = false := by
  cases skips : (resumeSkip env rows decided task).2
  · rfl
  · obtain ⟨row', _, _, found, _, _, _, _, _, _, _, quiet, _⟩ := resumeSkip_sound env rows decided task skips
    rw [last] at found
    cases found
    rw [notified] at quiet
    cases quiet

/-- The recorded life of a task a resume skipped got no answer. For a `finished` event of a
`skipped` result in the queue's log of an invocation, of the task of key `k`, when the ids `uuid4`
made in each invocation do not collide: the key's row in the invocation's `lastRows` is one the run
recorded from the key's notices log `N`, and the current life of `N`, the recorded life, holds no
answer to any question. -/
theorem Invocations.skipped_unanswered {cfg : PipelineConfig}
    {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState}
    (chain : Invocations cfg done began) (apart : ∀ inv ∈ done, (inv.2.1.map (·.id)).Nodup)
    {ids : List Task} {s : PipelineState} (h : Reachable cfg began ids s) {result : TaskResult}
    (finished : QueueEvent.finished result ∈ s.queue.log) (skipped : result.stop = Stop.skipped) :
    ∃ row N rest, s.lastRows.find? (·.key == result.task.key) = some row
      ∧ (∃ r attempt filledAfter filledFile life, r.task.key = result.task.key
          ∧ row = recordAttempt r attempt filledAfter filledFile life N)
      ∧ s.noticesOf cfg result.task.key = N ++ rest
      ∧ ∀ question, Notices.answerOf question N = none := by
  obtain ⟨_, _, row, N, rest, found, _, quiet, recorded, notices, _, _⟩ :=
    chain.skipped_person_notices apart h finished skipped
  refine ⟨row, N, rest, found, recorded, notices, fun question => ?_⟩
  cases answer : Notices.answerOf question N with
  | none => rfl
  | some n =>
    obtain ⟨r, attempt, filledAfter, filledFile, life, _, is⟩ := recorded
    have := answered_notified r attempt filledAfter filledFile life answer
    rw [← is, quiet] at this
    cases this

/-! ## No flow call waits for an answer nothing will give -/

/-- An answer of the current life to a question stays the current life's answer to it as rows that
begin no life are appended. -/
theorem answerOf_isSome_append {question : Nat} {log : List NoticeRow} (extra : List NoticeRow)
    (lives : Notices.life extra = 0) (found : (Notices.answerOf question log).isSome = true) :
    (Notices.answerOf question (log ++ extra)).isSome = true := by
  obtain ⟨n, is⟩ := Option.isSome_iff_exists.mp found
  obtain ⟨lt, at_⟩ := Notices.answerOf_some is
  unfold Notices.answerOf
  rw [List.find?_isSome]
  refine ⟨n, List.mem_range.mpr (by simp; omega), ?_⟩
  rw [Notices.notices_prefix _ _ lt, at_]
  simp [lives]

/-- An answer the run sends to a question of a life that goes on, whose log goes on, is the life's
answer to it afterwards: sent, or one the life held. -/
theorem sendAnswer_answers (question : Nat) (text : String) (log : List NoticeRow) (running : Notices.closed log = false) :
    (Notices.answerOf question (Notices.sendAnswer question text false log).1).isSome = true := by
  cases found : Notices.answerOf question log with
  | some n => rw [Notices.sendAnswer_again _ _ _ _ found, found]; rfl
  | none =>
    rw [Notices.sendAnswer_sent _ _ _ found running]
    unfold Notices.answerOf
    rw [List.find?_isSome]
    refine ⟨Notices.sentCount log, List.mem_range.mpr (by simp [Notices.sentCount]), ?_⟩
    have := Notices.notices_at_sent log [] .flow text (some question)
    rw [this]
    simp [Notices.life]

/-- The run's send of an answer appends to one notices log rows that begin no life and end none. -/
theorem sendAnswer_noticesOf {cfg : PipelineConfig} {s : PipelineState} (ended : s.LogsEnded) (key other : Key)
    (number : Nat) (text : String) :
    ∃ extra, (s.sendAnswer cfg key number text).noticesOf cfg other = s.noticesOf cfg other ++ extra
      ∧ Notices.life extra = 0
      ∧ Notices.closed ((s.sendAnswer cfg key number text).noticesOf cfg other) = Notices.closed (s.noticesOf cfg other) := by
  unfold PipelineState.sendAnswer
  rw [noticesOf_change ended cfg key other _ (Notices.sendAnswer_grows _ _ _)]
  split
  · rename_i same; subst same
    unfold Notices.sendAnswer
    split
    · exact ⟨[], by simp, rfl, rfl⟩
    · split
      · exact ⟨[_], rfl, rfl, by rw [Notices.closed_append_row]; rfl⟩
      · exact ⟨[_], rfl, rfl, by rw [Notices.closed_append_row]; rfl⟩
  · exact ⟨[], by simp, rfl, rfl⟩

/-- An answer a notices log's current life holds stays its answer as the run sends more. -/
theorem sendEach_stays {cfg : PipelineConfig} (text : String) (key : Key) (n : Nat) :
    ∀ (qs : List (Key × Nat)) (s : PipelineState), s.LogsEnded →
      (Notices.answerOf n (s.noticesOf cfg key)).isSome = true →
        (Notices.answerOf n ((qs.foldl (fun t q => t.sendAnswer cfg q.1 q.2 text) s).noticesOf cfg key)).isSome = true := by
  intro qs
  induction qs with
  | nil => intro s _ held; exact held
  | cons q rest ih =>
    intro s ended held
    refine ih _ (ended.withNotices cfg q.1 _) ?_
    obtain ⟨extra, is, lives, _⟩ := sendAnswer_noticesOf (cfg := cfg) ended q.1 key q.2 text
    rw [is]
    exact answerOf_isSome_append extra lives held

/-- What the run's answers to the questions the driver closed make of the notices logs: each
question of a life that goes on, whose log goes on, holds an answer. -/
theorem sendEach_answers (cfg : PipelineConfig) (text : String) :
    ∀ (qs : List (Key × Nat)) (s : PipelineState), s.LogsEnded →
      ∀ q ∈ qs, s.questionLive cfg q.1 q.2 = true → Notices.closed (s.noticesOf cfg q.1) = false →
        (Notices.answerOf q.2 ((qs.foldl (fun t q => t.sendAnswer cfg q.1 q.2 text) s).noticesOf cfg q.1)).isSome = true := by
  intro qs
  induction qs with
  | nil => intro _ _ q mem; cases mem
  | cons first rest ih =>
    intro s ended q mem live running
    simp only [List.foldl_cons]
    have endedT : (s.sendAnswer cfg first.1 first.2 text).LogsEnded := ended.withNotices cfg first.1 _
    rcases List.mem_cons.mp mem with rfl | later
    · refine sendEach_stays text q.1 q.2 rest _ endedT ?_
      unfold PipelineState.sendAnswer
      rw [noticesOf_change ended cfg q.1 q.1 _ (Notices.sendAnswer_grows _ _ _)]
      simp only [↓reduceIte, live]
      exact sendAnswer_answers q.2 text _ running
    · refine ih _ endedT q later ?_ ?_
      · exact live
      · obtain ⟨_, _, _, closedT⟩ := sendAnswer_noticesOf (cfg := cfg) ended first.1 q.1 first.2 text
        rw [closedT]; exact running

/-- No flow call and no task wait for each other forever. In a state a run reaches, when nothing
but an answer to a question may answer a flow call (every flow call waits, no callback of the flow
loop is ready, nothing is kept to give, and every task the driver queued that is still to give its
result has a question with no answer), the poll gave the driver every row and every question of
each running task, and some such question is left with no answer:

- `closeStuck` closes no flow call;
- the close of the questions answers, in the driver, every question of every such task: none is
  left with no answer;
- of each question it closes whose life goes on and whose task's notices log goes on, the log
  then holds an answer, which the tool `ask` hands to any session of that life that asks for it:
  the wait of the task for the answer ends, and its result, once it comes, answers the flow call
  that waits for it. -/
theorem Reachable.no_deadlock {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (ready : Bool) (polled : s.polledAll cfg = true)
    (quiet : s.driver.answerableBesides ready = false)
    (asking : ∃ key ∈ s.driver.«open», s.driver.unanswered key ≠ []) :
    s.driver.closeStuck ready = (s.driver, false)
      ∧ (∀ key ∈ s.driver.«open», (s.closeQuestions cfg ready).driver.unanswered key = [])
      ∧ ∀ q ∈ (s.driver.closeQuestions ready).2, s.questionLive cfg q.1 q.2 = true →
          Notices.closed (s.noticesOf cfg q.1) = false → ∀ session,
            ((Notices.handAnswer session q.2 ((s.closeQuestions cfg ready).noticesOf cfg q.1)).2).isSome = true := by
  obtain ⟨stuck, _, answered⟩ := FlowDriverState.questions_before_calls s.driver ready quiet asking
  have shape : s.closeQuestions cfg ready = (s.driver.closeQuestions ready).2.foldl
      (fun t q => t.sendAnswer cfg q.1 q.2 Notices.noAnswer) { s with driver := (s.driver.closeQuestions ready).1 } := by
    simp [PipelineState.closeQuestions, polled]
  have driver : (s.closeQuestions cfg ready).driver = (s.driver.closeQuestions ready).1 := by
    rw [shape, sendEach_shape]
  refine ⟨stuck, fun key held => by rw [driver]; exact answered key held, fun q mem live running session => ?_⟩
  have ended : ({ s with driver := (s.driver.closeQuestions ready).1 } : PipelineState).LogsEnded :=
    h.logsEnded.same rfl rfl
  have holds := sendEach_answers cfg Notices.noAnswer _ _ ended q mem live running
  rw [← shape] at holds
  obtain ⟨n, found⟩ := Option.isSome_iff_exists.mp holds
  -- The sends leave the log going on.
  have stillOpen : Notices.closed ((s.closeQuestions cfg ready).noticesOf cfg q.1) = false := by
    have keeps : ∀ (qs : List (Key × Nat)) (t : PipelineState), t.LogsEnded → Notices.closed (t.noticesOf cfg q.1) = false →
        Notices.closed ((qs.foldl (fun t q => t.sendAnswer cfg q.1 q.2 Notices.noAnswer) t).noticesOf cfg q.1) = false := by
      intro qs
      induction qs with
      | nil => intro t _ c; exact c
      | cons first rest ih =>
        intro t endedT c
        refine ih _ (endedT.withNotices cfg first.1 _) ?_
        obtain ⟨_, _, _, closedT⟩ := sendAnswer_noticesOf (cfg := cfg) endedT first.1 q.1 first.2 Notices.noAnswer
        rw [closedT]; exact c
    rw [shape]
    exact keeps _ _ ended running
  rw [Notices.handAnswer_found session q.2 _ stillOpen found]
  rfl

/-! ## The questions of a skipped task -/

/-- The questions of a task a resume skipped reach the flow code as its recorded life asked them.
In an invocation whose queue skipped the task of a key, when the ids `uuid4` made in it do not
collide: the key's last journal row names no life of its emitted rows, and the result counts no
question; or it names a life that is complete in the key's log, whose `m` questions are numbered 0,
1, …, m − 1 in the file. Every result of the key the driver holds counts those `m` questions; the
driver gave the flow code every one of them, before it gave the result; every `Asks` of the key gave
the questions numbered from 0 below what it took, in order; and one that ended gave the `m`
questions first, in order, and its task's result was given. -/
theorem Reachable.skipped_asks {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) {result : TaskResult}
    (finished : QueueEvent.finished result ∈ s.queue.log) (skipped : result.stop = Stop.skipped) :
    (∃ row, s.lastRows.find? (·.key == result.task.key) = some row
      ∧ (row.emittedLife = none → s.skipAsks cfg result.task.key = 0)
      ∧ ∀ life, row.emittedLife = some life →
          Emitted.complete life (s.emittedOf cfg result.task.key) = true
            ∧ (Emitted.asksOf life (s.emittedOf cfg result.task.key)).map (·.1)
              = List.range (s.skipAsks cfg result.task.key))
    ∧ (∀ r ∈ s.driver.resultsOf result.task.key, r.asked = s.skipAsks cfg result.task.key)
    ∧ s.skipAsks cfg result.task.key ≤ s.driver.asksGivenOf result.task.key
    ∧ (∀ a ∈ s.driver.asksMade, a.key = result.task.key → a.numbers = List.range a.taken)
    ∧ ∀ a ∈ s.driver.asksMade, a.key = result.task.key → a.state = .ended →
        List.range (s.skipAsks cfg result.task.key) <+: a.numbers ∧ s.driver.isDone result.task.key = true := by
  obtain ⟨⟨row, found, none_, some_⟩, got, each, _, _, _, _, _, _⟩ := h.skipped_rows apart finished skipped
  have once := h.results_once apart
  have parts := h.components
  have reach := parts.emitted result.task.key
  have before := parts.driver.asked_before_result once
  have counted : ∀ r ∈ s.driver.resultsOf result.task.key, r.asked = s.skipAsks cfg result.task.key := by
    intro r held
    rw [each r held]
  have given : s.skipAsks cfg result.task.key ≤ s.driver.asksGivenOf result.task.key := by
    obtain ⟨env₀, _⟩ := (h.starts.finished result finished skipped).2
    have held := got env₀
    have := before result.task.key _ held
    rwa [skippedResult_count] at this
  refine ⟨⟨row, found, fun names => ?_, fun life names => ?_⟩, counted, given, fun a mem its => ?_,
    fun a mem its ended => ?_⟩
  · simp [skipAsks, found, names]
  · obtain ⟨_, done, _⟩ := some_ life names
    refine ⟨done, ?_⟩
    have count : s.skipAsks cfg result.task.key = (Emitted.asksOf life (s.emittedOf cfg result.task.key)).length := by
      simp [skipAsks, found, names, Emitted.asksCountOf, done]
    rw [count]
    exact reach.asks_numbered life
  · exact (parts.driver.asks_in_order once a mem).1
  · obtain ⟨numbers, over⟩ := parts.driver.asks_ended_saw_all once a mem ended
    rw [its] at numbers over
    refine ⟨?_, over⟩
    rw [numbers, Notices.range_split _ _ given]
    exact List.prefix_append _ _


/-! ## A question nothing reads is answered at once -/

/-- A question that comes while no flow call reads its task's questions is answered at once. In a
state a run reaches, when the poll finds a question of the task of `key` that the driver was not
given, of a key whose result was not given and of which no flow call has an open `Asks`: the driver
gives the flow code the question and notes it answered, and the run sends its answer with no value
(`Notices.noReader`); when the life that asked goes on and its notices log goes on, the log then
holds an answer to the question, which the tool `ask` hands to any session of that life that asks
for it: the wait of the task ends. -/
theorem Reachable.unread_answered {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (key : Key)
    (polled : (s.polled.lookup key).isSome = true)
    (more : s.driver.asksGivenOf key < lifeAsks (s.emittedOf cfg key))
    (undone : s.driver.isDone key = false) (unread : s.driver.readsAsks key = false) :
    (s.pollAsk cfg key).driver.asksGivenOf key = s.driver.asksGivenOf key + 1
      ∧ (s.pollAsk cfg key).driver.answered = s.driver.answered ++ [(key, s.driver.asksGivenOf key)]
      ∧ (s.questionLive cfg key (s.driver.asksGivenOf key) = true → Notices.closed (s.noticesOf cfg key) = false →
          ∀ session, ((Notices.handAnswer session (s.driver.asksGivenOf key)
            ((s.pollAsk cfg key).noticesOf cfg key)).2).isSome = true) := by
  obtain ⟨count, found⟩ := Option.isSome_iff_exists.mp polled
  have unreadAsked := (FlowDriverState.asked_unread s.driver key undone unread).1
  have shape : s.pollAsk cfg key
      = ({ s with driver := (s.driver.asked key).1 } : PipelineState).sendAnswer cfg key (s.driver.asksGivenOf key)
          Notices.noReader := by
    simp only [PipelineState.pollAsk, found, more, ↓reduceIte, unreadAsked]
  have driver : (s.pollAsk cfg key).driver = (s.driver.asked key).1 := by rw [shape]; rfl
  have ended : ({ s with driver := (s.driver.asked key).1 } : PipelineState).LogsEnded := h.logsEnded.same rfl rfl
  refine ⟨?_, ?_, fun live running session => ?_⟩
  · rw [driver]
    have given : (s.driver.asked key).1.asksGivenOf key
        = (s.driver.raiseAsks key (s.driver.asksGivenOf key + 1)).asksGivenOf key := by
      simp [FlowDriverState.asked, FlowDriverState.asksGivenOf, undone]
    rw [given, FlowDriverState.asksGivenOf_raise]
    simp
  · rw [driver]
    simp [FlowDriverState.asked, undone, unread]
  · have notices : (s.pollAsk cfg key).noticesOf cfg key
        = (Notices.sendAnswer (s.driver.asksGivenOf key) Notices.noReader false (s.noticesOf cfg key)).1 := by
      rw [shape]
      unfold PipelineState.sendAnswer
      rw [noticesOf_change ended cfg key key _ (Notices.sendAnswer_grows _ _ _)]
      simp only [↓reduceIte]
      have : ({ s with driver := (s.driver.asked key).1 } : PipelineState).questionLive cfg key
          (s.driver.asksGivenOf key) = true := live
      rw [this]
      rfl
    have holds := sendAnswer_answers (s.driver.asksGivenOf key) Notices.noReader (s.noticesOf cfg key) running
    rw [← notices] at holds
    obtain ⟨n, is⟩ := Option.isSome_iff_exists.mp holds
    have stillOpen : Notices.closed ((s.pollAsk cfg key).noticesOf cfg key) = false := by
      obtain ⟨_, _, _, closedT⟩ :=
        sendAnswer_noticesOf (cfg := cfg) ended key key (s.driver.asksGivenOf key) Notices.noReader
      rw [shape, closedT]
      exact running
    rw [Notices.handAnswer_found session _ _ stillOpen is]
    rfl

/-! ## An answer to a question no life waits for is recorded, not sent -/

/-- An answer of flow code to a question that is not one an answer reaches (`questionLive`: of a
life that ended, of a task that began no life in the invocation, as one a resume skipped, or a
number the life does not hold) appends to the task's notices log at most one row: the answer
refused for a life that ended, recorded with its question. No answer is sent, so none is handed. -/
theorem answer_not_live {cfg : PipelineConfig} {s : PipelineState} (ended : s.LogsEnded) (key : Key) (number : Nat)
    (text : String) (dead : s.questionLive cfg key number = false) :
    ∃ extra, (s.answer cfg key number text).noticesOf cfg key = s.noticesOf cfg key ++ extra
      ∧ (extra = [] ∨ extra = [.refused .ended text none (some number)]) := by
  unfold PipelineState.answer
  split
  · have endedT : ({ s with driver := (s.driver.answer key number).1 } : PipelineState).LogsEnded :=
      ended.same rfl rfl
    unfold PipelineState.sendAnswer
    rw [noticesOf_change endedT cfg _ _ _ (Notices.sendAnswer_grows _ _ _)]
    have deadT : ({ s with driver := (s.driver.answer key number).1 } : PipelineState).questionLive cfg key number
        = false := dead
    simp only [↓reduceIte, deadT, Bool.not_false]
    unfold Notices.sendAnswer
    split
    · exact ⟨[], (List.append_nil _).symm, .inl rfl⟩
    · exact ⟨_, rfl, .inr rfl⟩
  · exact ⟨[], (List.append_nil _).symm, .inl rfl⟩

/-- An answer flow code gives a question of a task a resume skipped is recorded and reaches no
session. In an invocation whose queue skipped the task of a key, when the ids `uuid4` made in it do
not collide: the key's notices log gained no answer in the invocation, and an answer of flow code to
any of its questions appends to the log at most one row, the answer refused for a life that ended,
with its question (`answer_not_live`); so the log holds no answer of the invocation that the tool
`ask` could hand. -/
theorem Reachable.skipped_answers_refused {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) {result : TaskResult}
    (finished : QueueEvent.finished result ∈ s.queue.log) (skipped : result.stop = Stop.skipped) :
    (∃ X, s.noticesOf cfg result.task.key = began.noticesOf cfg result.task.key ++ X
        ∧ ∀ text q, NoticeRow.sent .flow text (some q) ∉ X)
      ∧ ∀ number text, ∃ extra, (s.answer cfg result.task.key number text).noticesOf cfg result.task.key
          = s.noticesOf cfg result.task.key ++ extra
        ∧ (extra = [] ∨ extra = [.refused .ended text none (some number)]) := by
  obtain ⟨_, _, _, _, unpolled, _⟩ := h.skipped_rows apart finished skipped
  have noLife : s.lifeOf cfg result.task.key = none := by simp [PipelineState.lifeOf, unpolled]
  refine ⟨?_, fun number text => answer_not_live h.logsEnded _ number text ?_⟩
  · obtain ⟨X, is, sound, _⟩ := h.answers_asked result.task.key
    refine ⟨X, is, fun text q mem => ?_⟩
    obtain ⟨life, lifeIs, _⟩ := sound text q mem
    rw [noLife] at lifeIs
    cases lifeIs
  · simp [PipelineState.questionLive, noLife]

/-! ## Across invocations -/

/-- The questions of a task a resume skipped reach the flow code as the recorded life asked them,
across the invocations of a run. For a `finished` event of a `skipped` result in the queue's log of
an invocation, of the task of key `k`, when the ids `uuid4` made in each invocation do not collide:
the key's last row is a row the journal held as the invocation began, which the run recorded of an
attempt of `k` from the key's notices log `N`, whose current life, the recorded life, got no answer;
the life of the emitted rows the row names is complete in the key's log, and its `m` questions are
numbered 0, 1, …, m − 1 (none when the row names no life); every result of `k` the driver holds
counts those `m` questions, the driver gave the flow code every one of them before it gave the
result, every `Asks` of `k` gave them in order from the first, and one that ended gave all `m` and
its task's result was given. -/
theorem Invocations.skipped_asks {cfg : PipelineConfig}
    {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState}
    (chain : Invocations cfg done began) (apart : ∀ inv ∈ done, (inv.2.1.map (·.id)).Nodup)
    {ids : List Task} {s : PipelineState} (h : Reachable cfg began ids s)
    (here : (ids.map (·.id)).Nodup) {result : TaskResult}
    (finished : QueueEvent.finished result ∈ s.queue.log) (skipped : result.stop = Stop.skipped) :
    ∃ row, s.lastRows.find? (·.key == result.task.key) = some row
      ∧ row ∈ journalRows cfg.format began.journal
      ∧ (∃ r attempt filledAfter filledFile life N rest, r.task.key = result.task.key
          ∧ row = recordAttempt r attempt filledAfter filledFile life N
          ∧ s.noticesOf cfg result.task.key = N ++ rest ∧ ∀ question, Notices.answerOf question N = none)
      ∧ (row.emittedLife = none → s.skipAsks cfg result.task.key = 0)
      ∧ (∀ life, row.emittedLife = some life →
          Emitted.complete life (s.emittedOf cfg result.task.key) = true
            ∧ (Emitted.asksOf life (s.emittedOf cfg result.task.key)).map (·.1)
              = List.range (s.skipAsks cfg result.task.key))
      ∧ (∀ r ∈ s.driver.resultsOf result.task.key, r.asked = s.skipAsks cfg result.task.key)
      ∧ s.skipAsks cfg result.task.key ≤ s.driver.asksGivenOf result.task.key
      ∧ (∀ a ∈ s.driver.asksMade, a.key = result.task.key → a.numbers = List.range a.taken)
      ∧ ∀ a ∈ s.driver.asksMade, a.key = result.task.key → a.state = .ended →
          List.range (s.skipAsks cfg result.task.key) <+: a.numbers ∧ s.driver.isDone result.task.key = true := by
  obtain ⟨row, found, inJournal, _⟩ := chain.skipped_reuses apart h here finished skipped
  obtain ⟨row', N, rest, found', recorded, notices, unanswered⟩ :=
    chain.skipped_unanswered apart h finished skipped
  obtain ⟨⟨row'', found'', none_, some_⟩, counted, given, inOrder, ended⟩ := h.skipped_asks here finished skipped
  rw [found] at found' found''
  cases found'
  cases found''
  obtain ⟨r, attempt, filledAfter, filledFile, life, its, is⟩ := recorded
  exact ⟨row, found, inJournal, ⟨r, attempt, filledAfter, filledFile, life, N, rest, its, is, notices, unanswered⟩,
    none_, some_, counted, given, inOrder, ended⟩

/-! ## The waits of an `Asks` -/

/-- In every state a run reaches, when the ids `uuid4` made in the invocation do not collide, an
`Asks` that waits is open, gave every question of its task given to the flow code, and its task's
result was not given: a wait whose next question or whose result came carries no waiting mark. -/
theorem Reachable.asks_waiting {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) :
    ∀ a ∈ s.driver.asksMade, a.waiting = true →
      a.state = .«open» ∧ a.taken = s.driver.asksGivenOf a.key ∧ s.driver.isDone a.key = false :=
  h.components.driver.asks_waiting (h.results_once apart)


/-! ## The answer the tool hands is flow code's -/

/-- What every state an invocation reaches keeps, of the invocation that began with `began`: every
answer sent among the rows a key's notices log gained in the invocation answers a question the
driver noted answered (`FlowDriverState.answered`): the run sends an answer only as the driver notes
the question. -/
def AnswersDriven (cfg : PipelineConfig) (began s : PipelineState) : Prop :=
  ∀ key X, s.noticesOf cfg key = began.noticesOf cfg key ++ X → ∀ text q, NoticeRow.sent .flow text (some q) ∈ X →
    (key, q) ∈ s.driver.answered

theorem AnswersDriven.frame {cfg : PipelineConfig} {began s t : PipelineState} (h : AnswersDriven cfg began s)
    (ok : AnswersOk cfg began s) (step : AnswerFrame cfg s t) (answered : t.driver.answered = s.driver.answered) :
    AnswersDriven cfg began t := by
  intro key X' is text q mem
  obtain ⟨X, isS⟩ := ok.1 key
  obtain ⟨added, isT, quiet⟩ := step.notices key
  rw [isT, isS, List.append_assoc] at is
  have rest := List.append_cancel_left is
  rw [← rest] at mem
  rw [answered]
  rcases List.mem_append.mp mem with old | new
  · exact h key X isS text q old
  · exact absurd new (quiet text q)

theorem AnswersDriven.withDriver {cfg : PipelineConfig} {began s : PipelineState} (h : AnswersDriven cfg began s)
    (d : FlowDriverState) (sub : ∀ q ∈ s.driver.answered, q ∈ d.answered) :
    AnswersDriven cfg began { s with driver := d } :=
  fun key X is text q mem => sub _ (h key X is text q mem)

/-- The run's send of an answer appends to the log at most one answer sent, to the question it
names. -/
theorem sendAnswer_rows (question : Nat) (text : String) (ended : Bool) (log : List NoticeRow) :
    ∃ extra, (Notices.sendAnswer question text ended log).1 = log ++ extra
      ∧ ∀ text' q, NoticeRow.sent .flow text' (some q) ∈ extra → q = question := by
  unfold Notices.sendAnswer
  split
  · exact ⟨[], by simp, fun _ _ mem => nomatch mem⟩
  · split
    · exact ⟨[_], rfl, fun _ _ mem => by simp at mem⟩
    · refine ⟨[_], rfl, fun _ q mem => ?_⟩
      simp only [List.mem_singleton, NoticeRow.sent.injEq, Option.some.injEq] at mem
      exact mem.2.2

theorem AnswersDriven.sendAnswer {cfg : PipelineConfig} {began s : PipelineState} (h : AnswersDriven cfg began s)
    (ok : AnswersOk cfg began s) (ended : s.LogsEnded) (key : Key) (number : Nat) (text : String)
    (noted : (key, number) ∈ s.driver.answered) : AnswersDriven cfg began (s.sendAnswer cfg key number text) := by
  intro other X' is text' q mem
  obtain ⟨X, isS⟩ := ok.1 other
  obtain ⟨extra, rows, names⟩ :=
    sendAnswer_rows number text (!s.questionLive cfg key number) (s.noticesOf cfg key)
  unfold PipelineState.sendAnswer at is
  rw [noticesOf_change ended cfg key other _ (Notices.sendAnswer_grows _ _ _)] at is
  show (other, q) ∈ s.driver.answered
  by_cases same : other = key
  · subst same
    simp only [↓reduceIte] at is
    rw [rows, isS, List.append_assoc] at is
    have rest := List.append_cancel_left is
    rw [← rest] at mem
    rcases List.mem_append.mp mem with old | new
    · exact h other X isS text' q old
    · rw [names text' q new]
      exact noted
  · simp only [same, ↓reduceIte] at is
    rw [isS] at is
    have rest := List.append_cancel_left is
    rw [← rest] at mem
    exact h other X isS text' q mem

theorem AnswersDriven.pollAsk {cfg : PipelineConfig} {began s : PipelineState} (h : AnswersDriven cfg began s)
    (ok : AnswersOk cfg began s) (ended : s.LogsEnded) (key : Key) : AnswersDriven cfg began (s.pollAsk cfg key) := by
  obtain ⟨kept, noted⟩ := FlowDriverState.asked_answered s.driver key
  unfold PipelineState.pollAsk
  split
  · exact h
  · split
    · split
      · rename_i unread
        exact (h.withDriver _ kept).sendAnswer (ok.withDriver _) (ended.same rfl rfl) key _ _ (noted unread)
      · exact h.withDriver _ kept
    · exact h

theorem AnswersDriven.answer {cfg : PipelineConfig} {began s : PipelineState} (h : AnswersDriven cfg began s)
    (ok : AnswersOk cfg began s) (ended : s.LogsEnded) (key : Key) (number : Nat) (text : String) :
    AnswersDriven cfg began (s.answer cfg key number text) := by
  obtain ⟨kept, noted⟩ := FlowDriverState.answer_answered s.driver key number
  unfold PipelineState.answer
  split
  · rename_i taken
    exact (h.withDriver _ kept).sendAnswer (ok.withDriver _) (ended.same rfl rfl) key _ _ (noted taken)
  · exact h

theorem AnswersDriven.closeQuestions {cfg : PipelineConfig} {began s : PipelineState} (h : AnswersDriven cfg began s)
    (ok : AnswersOk cfg began s) (ended : s.LogsEnded) (ready : Bool) :
    AnswersDriven cfg began (s.closeQuestions cfg ready) := by
  have each : ∀ (qs : List (Key × Nat)) (t : PipelineState), t.LogsEnded → AnswersOk cfg began t →
      AnswersDriven cfg began t → (∀ q ∈ qs, q ∈ t.driver.answered) →
      AnswersDriven cfg began (qs.foldl (fun t q => t.sendAnswer cfg q.1 q.2 Notices.noAnswer) t) := by
    intro qs
    induction qs with
    | nil => intro _ _ _ driven _; exact driven
    | cons q rest ih =>
      intro t endedT okT driven all
      exact ih _ (endedT.withNotices cfg q.1 _) (okT.sendAnswer endedT q.1 q.2 _)
        (driven.sendAnswer okT endedT q.1 q.2 _ (all q List.mem_cons_self))
        (fun q' mem => all q' (List.mem_cons_of_mem _ mem))
  unfold PipelineState.closeQuestions
  split
  · refine each _ _ (ended.same rfl rfl) (ok.withDriver _)
      (h.withDriver _ fun q mem => ?_) (fun q mem => ?_)
    · rw [FlowDriverState.closeQuestions_answered]
      exact List.mem_append_left _ mem
    · show q ∈ (s.driver.closeQuestions ready).1.answered
      rw [FlowDriverState.closeQuestions_answered]
      exact List.mem_append_right _ mem
  · exact h

theorem handle_answered (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (event : QueueEvent) :
    (handle cfg env s event).driver.answered = s.driver.answered := by
  cases event with
  | start task attempt running slots =>
    simp only [handle]
    split <;> (try split) <;> rfl
  | finished result => exact FlowDriverState.followUp_answered _ _ _
  | _ => rfl

theorem withQueue_answered (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (q : QueueState) :
    (s.withQueue cfg env q).driver.answered = s.driver.answered := by
  have each : ∀ (events : List QueueEvent) (s : PipelineState),
      (events.foldl (handle cfg env) s).driver.answered = s.driver.answered := by
    intro events
    induction events with
    | nil => intro s; rfl
    | cons event rest ih => intro s; rw [List.foldl_cons, ih, handle_answered]
  exact each _ _

theorem cancelEach_answered (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), (keys.foldl (cancelOne cfg env) s).driver.answered = s.driver.answered := by
  intro keys
  induction keys with
  | nil => intro s; rfl
  | cons key rest ih =>
    intro s
    rw [List.foldl_cons, ih]
    unfold cancelOne
    dsimp only
    split
    · exact withQueue_answered cfg env s _
    · exact withQueue_answered cfg env s _

theorem drive_answered (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (d : FlowDriverState)
    (made : List Task) (same : d.answered = s.driver.answered) :
    (s.drive cfg env d made).driver.answered = s.driver.answered := by
  unfold drive
  dsimp only
  rw [cancelEach_answered, withQueue_answered]
  exact same

theorem taskCall_answered (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (call : Option FlowCallPath)
    (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key) :
    (s.taskCall cfg env call decl unit asked after).driver.answered = s.driver.answered := by
  unfold taskCall
  dsimp only
  split
  · rfl
  · exact drive_answered cfg env _ _ _ (FlowDriverState.add_sameAsks s.driver call _ _).answered

theorem poll_answered (s : PipelineState) (cfg : PipelineConfig) (key : Key) :
    (s.poll cfg key).driver.answered = s.driver.answered := by
  unfold PipelineState.poll
  split
  · rfl
  · split
    · exact (FlowDriverState.emitted_sameAsks s.driver key).answered
    · rfl

/-- In every state an invocation reaches, what `AnswersDriven` says. -/
theorem Reachable.answersDriven {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) : AnswersDriven cfg began s := by
  have fresh : ∀ (t : PipelineState), AnswersDriven cfg t t := fun t key X is text q mem => by
    have empty : X = [] := by simpa using is.symm
    rw [empty] at mem
    cases mem
  induction h with
  | start => exact fresh _
  | called env call decl unit asked after _ reached _ _ ih =>
    exact ih.frame reached.answersOk (AnswerFrame.taskCall reached.logsEnded env call decl unit asked after)
      (taskCall_answered cfg env _ call decl unit asked after)
  | refused env call decl unit asked after _ reached _ ih =>
    exact ih.frame reached.answersOk (AnswerFrame.taskCall reached.logsEnded env call decl unit asked after)
      (taskCall_answered cfg env _ call decl unit asked after)
  | createTop env reached ih =>
    exact ih.frame reached.answersOk (AnswerFrame.drive reached.logsEnded env _ _)
      (drive_answered cfg env _ _ _ (FlowDriverState.create_sameAsks _ _).answered)
  | create env _ reached _ ih =>
    exact ih.frame reached.answersOk (AnswerFrame.drive reached.logsEnded env _ _)
      (drive_answered cfg env _ _ _ (FlowDriverState.create_sameAsks _ _).answered)
  | wait env _ _ reached _ ih =>
    exact ih.frame reached.answersOk (AnswerFrame.drive reached.logsEnded env _ _)
      (drive_answered cfg env _ _ _ (FlowDriverState.wait_sameAsks _ _ _).answered)
  | waited env _ _ _ reached ih =>
    exact ih.frame reached.answersOk (AnswerFrame.drive reached.logsEnded env _ _)
      (drive_answered cfg env _ _ _ (FlowDriverState.waited_sameAsks _ _ _ _).answered)
  | give env reached ih =>
    exact ih.frame reached.answersOk (AnswerFrame.drive reached.logsEnded env _ _)
      (drive_answered cfg env _ _ _ (FlowDriverState.give_answered _))
  | cancelled env _ reached ih =>
    exact ih.frame reached.answersOk (AnswerFrame.drive reached.logsEnded env _ _) (drive_answered cfg env _ _ _ rfl)
  | ended env _ _ reached ih =>
    exact ih.frame reached.answersOk (AnswerFrame.drive reached.logsEnded env _ _)
      (drive_answered cfg env _ _ _ (FlowDriverState.ended_answered _ _ _))
  | closeStuck env _ reached ih =>
    exact ih.frame reached.answersOk (AnswerFrame.drive reached.logsEnded env _ _)
      (drive_answered cfg env _ _ _ (FlowDriverState.closeStuck_answered _ _))
  | endStuck env _ reached ih =>
    exact ih.frame reached.answersOk (AnswerFrame.drive reached.logsEnded env _ _)
      (drive_answered cfg env _ _ _ (FlowDriverState.endStuck_answered _ _))
  | cancelRest env reached ih =>
    exact ih.frame reached.answersOk (AnswerFrame.drive reached.logsEnded env _ _) (drive_answered cfg env _ _ _ rfl)
  | closeRest env reached ih =>
    exact ih.frame reached.answersOk (AnswerFrame.drive reached.logsEnded env _ _)
      (drive_answered cfg env _ _ _ (FlowDriverState.closeEach_answered _ _))
  | iterate env _ _ reached _ ih =>
    exact ih.frame reached.answersOk (AnswerFrame.drive reached.logsEnded env _ _)
      (drive_answered cfg env _ _ _ (FlowDriverState.iterate_sameAsks _ _ _).answered)
  | nextRow env _ _ reached ih =>
    exact ih.frame reached.answersOk (AnswerFrame.drive reached.logsEnded env _ _)
      (drive_answered cfg env _ _ _ (FlowDriverState.nextRow_sameAsks _ _ _).answered)
  | closeRows env _ reached ih =>
    exact ih.frame reached.answersOk (AnswerFrame.drive reached.logsEnded env _ _)
      (drive_answered cfg env _ _ _ (FlowDriverState.closeRows_sameAsks _ _).answered)
  | arrivals env _ _ reached _ ih =>
    exact ih.frame reached.answersOk (AnswerFrame.drive reached.logsEnded env _ _)
      (drive_answered cfg env _ _ _ (FlowDriverState.arrivals_sameAsks _ _ _ _ _).answered)
  | addSource env _ _ reached _ ih =>
    exact ih.frame reached.answersOk (AnswerFrame.drive reached.logsEnded env _ _)
      (drive_answered cfg env _ _ _ (FlowDriverState.addSource_sameAsks _ _ _).answered)
  | nextArrival env _ _ reached ih =>
    exact ih.frame reached.answersOk (AnswerFrame.drive reached.logsEnded env _ _)
      (drive_answered cfg env _ _ _ (FlowDriverState.nextArrival_sameAsks _ _ _ _).answered)
  | closeArrivals env _ reached ih =>
    exact ih.frame reached.answersOk (AnswerFrame.drive reached.logsEnded env _ _)
      (drive_answered cfg env _ _ _ (FlowDriverState.closeArrivals_sameAsks _ _).answered)
  | started env _ reached _ ih =>
    exact ih.frame reached.answersOk (AnswerFrame.drive reached.logsEnded env _ _) (drive_answered cfg env _ _ _ rfl)
  | iterateAsks env _ _ reached _ ih =>
    exact ih.frame reached.answersOk (AnswerFrame.drive reached.logsEnded env _ _) (drive_answered cfg env _ _ _ rfl)
  | nextAsk env _ _ reached ih =>
    exact ih.frame reached.answersOk (AnswerFrame.drive reached.logsEnded env _ _) (drive_answered cfg env _ _ _ rfl)
  | closeAsks env _ reached ih =>
    exact ih.frame reached.answersOk (AnswerFrame.drive reached.logsEnded env _ _) (drive_answered cfg env _ _ _ rfl)
  | pass env reached ih =>
    exact ih.frame reached.answersOk (AnswerFrame.withQueue reached.logsEnded env _) (withQueue_answered cfg env _ _)
  | done env _ _ _ reached _ _ _ _ _ ih =>
    exact ih.frame reached.answersOk (AnswerFrame.withQueue reached.logsEnded env _) (withQueue_answered cfg env _ _)
  | giveUp env reached ih =>
    exact ih.frame reached.answersOk (AnswerFrame.withQueue reached.logsEnded env _) (withQueue_answered cfg env _ _)
  | take key session point reached _ _ ih =>
    exact ih.frame reached.answersOk (AnswerFrame.withNotices reached.logsEnded key _ (Notices.take_grows session point)
      (take_noAnswer session point _)) rfl
  | ask key session reached _ _ ih =>
    refine ih.frame reached.answersOk (AnswerFrame.withNotices reached.logsEnded key _ (Notices.ask_grows session) ?_) rfl
    rw [(Notices.ask_take session _).1]
    exact take_noAnswer session .asked _
  | emit key attempt session reached _ _ ih =>
    exact ih.frame reached.answersOk (AnswerFrame.withEmitted reached.logsEnded key _ (Emitted.emit_prefix _ attempt session)
      fun life is => emit_keeps _ attempt session _ life (lifeOf_current is)) rfl
  | question key attempt session same reached _ _ ih =>
    exact ih.frame reached.answersOk
      (AnswerFrame.withEmitted reached.logsEnded key _ (Emitted.ask_prefix _ attempt session same)
        fun life is => ask_keeps _ attempt session same _ life (lifeOf_current is)) rfl
  | poll key reached _ _ ih =>
    exact ih.frame reached.answersOk (AnswerFrame.poll reached.logsEnded key) (poll_answered _ cfg key)
  | reserve _ _ reached _ ih =>
    exact ih.frame reached.answersOk (AnswerFrame.same reached.logsEnded rfl rfl fun _ => rfl) rfl
  | settle _ _ reached _ ih =>
    exact ih.frame reached.answersOk (AnswerFrame.same reached.logsEnded rfl rfl fun _ => rfl) rfl
  | personNotice key text reached ih =>
    exact ih.frame reached.answersOk (AnswerFrame.withNotices reached.logsEnded key _ (Notices.send_grows _ _ _ _)
      (send_noAnswer .person text none none _)) rfl
  | @notify _ _ s key text reached ih =>
    exact ih.frame reached.answersOk (AnswerFrame.withNotices reached.logsEnded key _ (notifyChange_grows cfg s key text)
      (notifyChange_noAnswer cfg s key text _)) rfl
  | handAnswer key session number reached _ _ ih =>
    exact ih.frame reached.answersOk (AnswerFrame.withNotices reached.logsEnded key _ (Notices.handAnswer_grows session number)
      (handAnswer_noAnswer session number _)) rfl
  | pollAsk key reached _ _ ih => exact ih.pollAsk reached.answersOk reached.logsEnded key
  | answer key number text reached ih => exact ih.answer reached.answersOk reached.logsEnded key number text
  | closeQuestions ready reached ih => exact ih.closeQuestions reached.answersOk reached.logsEnded ready
  | resume _ _ _ _ _ _ => exact fresh _

/-- A notice of a log is of a `sent` row of the log, from its sender, naming its question. -/
theorem sent_of_noticesFrom {first : Nat} {log : List NoticeRow} {n : Nat} {sender : NoticeSender} {l : Nat}
    {answers : Option Nat} (at_ : (Notices.noticesFrom first log)[n]? = some ⟨sender, l, answers⟩) :
    ∃ text, NoticeRow.sent sender text answers ∈ log := by
  induction log generalizing first n with
  | nil => simp [Notices.noticesFrom] at at_
  | cons row rest ih =>
    cases row with
    | sent from_ text a =>
      cases n with
      | zero =>
        simp only [Notices.noticesFrom, List.getElem?_cons_zero, Option.some.injEq, Notice.mk.injEq] at at_
        obtain ⟨rfl, _, rfl⟩ := at_
        exact ⟨text, List.mem_cons_self⟩
      | succ n =>
        simp only [Notices.noticesFrom, List.getElem?_cons_succ] at at_
        obtain ⟨t, mem⟩ := ih at_
        exact ⟨t, List.mem_cons_of_mem _ mem⟩
    | handed _ _ _ | refused _ _ _ _ | closed | reopened | answered _ _ =>
      simp only [Notices.noticesFrom] at at_
      obtain ⟨t, mem⟩ := ih at_
      exact ⟨t, List.mem_cons_of_mem _ mem⟩

/-- Flow code's answer reaches the task. In a state a run reaches, when flow code answers a
question the driver gave it that got no answer, of the life of the task's emitted rows that began in
the invocation, which goes on and holds the question, while the task's notices log goes on: the
run appends that answer to the log, as a notice of flow code with the text flow code gave and the
question, and the tool `ask` of any session of the life that asks for the answer to the question
then hands that notice, by its number, and no other. -/
theorem Reachable.answer_handed {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (key : Key) (number : Nat) (text : String)
    (taken : (s.driver.answer key number).2 = true) (live : s.questionLive cfg key number = true)
    (running : Notices.closed (s.noticesOf cfg key) = false) :
    (s.answer cfg key number text).noticesOf cfg key = s.noticesOf cfg key ++ [.sent .flow text (some number)]
      ∧ ∀ session, (Notices.handAnswer session number ((s.answer cfg key number text).noticesOf cfg key)).2
          = some (Notices.sentCount (s.noticesOf cfg key)) := by
  have unnoted := FlowDriverState.answer_unnoted s.driver key number taken
  have driven := h.answersDriven
  -- The current life of the log holds no answer to the question yet.
  have fresh : Notices.answerOf number (s.noticesOf cfg key) = none := by
    cases found : Notices.answerOf number (s.noticesOf cfg key) with
    | none => rfl
    | some m =>
      exfalso
      obtain ⟨_, at_⟩ := Notices.answerOf_some found
      rcases h.after key with empty | ⟨added, is, now, _⟩
      · obtain ⟨t, mem⟩ := sent_of_noticesFrom at_
        exact unnoted (driven key (s.noticesOf cfg key) (by rw [empty]; rfl) t number mem)
      · rcases now with closedNow | later
        · rw [running] at closedNow
          cases closedNow
        · have whole := is
          rw [whole, Notices.notices_append] at at_
          rw [whole] at later
          have length : (Notices.notices (began.noticesOf cfg key)).length = Notices.sentCount (began.noticesOf cfg key) := by
            rw [Notices.notices, Notices.length_noticesFrom]
          by_cases before : m < Notices.sentCount (began.noticesOf cfg key)
          · rw [List.getElem?_append_left (by omega)] at at_
            have held := List.mem_of_getElem? at_
            have bound := (Notices.noticesFrom_lives 0 _ _ held).2
            simp only [Notices.life_append] at later bound
            omega
          · rw [List.getElem?_append_right (by omega)] at at_
            obtain ⟨t, mem⟩ := sent_of_noticesFrom at_
            exact unnoted (driven key added is t number mem)
  have ended : ({ s with driver := (s.driver.answer key number).1 } : PipelineState).LogsEnded := h.logsEnded.same rfl rfl
  have rows : (s.answer cfg key number text).noticesOf cfg key = s.noticesOf cfg key ++ [.sent .flow text (some number)] := by
    unfold PipelineState.answer
    simp only [taken, ↓reduceIte]
    unfold PipelineState.sendAnswer
    rw [noticesOf_change ended cfg key key _ (Notices.sendAnswer_grows _ _ _)]
    simp only [↓reduceIte]
    have : ({ s with driver := (s.driver.answer key number).1 } : PipelineState).questionLive cfg key number = true := live
    rw [this, Bool.not_true]
    exact congrArg Prod.fst (Notices.sendAnswer_sent number text _ fresh running)
  refine ⟨rows, fun session => ?_⟩
  rw [rows]
  have found : Notices.answerOf number (s.noticesOf cfg key ++ [.sent .flow text (some number)])
      = some (Notices.sentCount (s.noticesOf cfg key)) := by
    have at_ := Notices.notices_at_sent (s.noticesOf cfg key) [] .flow text (some number)
    cases f : Notices.answerOf number (s.noticesOf cfg key ++ [.sent .flow text (some number)]) with
    | none =>
      exfalso
      refine Notices.answerOf_none f (Notices.sentCount (s.noticesOf cfg key)) ?_
      rw [at_]
      simp [Notices.life]
    | some n =>
      obtain ⟨lt, atN⟩ := Notices.answerOf_some f
      simp only [Notices.sentCount_append] at lt
      by_cases earlier : n < Notices.sentCount (s.noticesOf cfg key)
      · exfalso
        rw [Notices.notices_prefix _ _ earlier] at atN
        simp only [Notices.life_append] at atN
        exact Notices.answerOf_none fresh n (by simpa [Notices.life] using atN)
      · have : Notices.sentCount [NoticeRow.sent .flow text (some number)] = 1 := rfl
        congr 1
        omega
  have stillOpen : Notices.closed (s.noticesOf cfg key ++ [.sent .flow text (some number)]) = false := by
    rw [Notices.closed_append_row]
    exact running
  rw [Notices.handAnswer_found session number _ stillOpen found]

end PipelineState

/-- info: 'Contraagent.PipelineState.Reachable.answers_asked' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.answers_asked

/-- info: 'Contraagent.PipelineState.Reachable.no_deadlock' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.no_deadlock

/-- info: 'Contraagent.PipelineState.Reachable.skipped_asks' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.skipped_asks

/-- info: 'Contraagent.PipelineState.Invocations.skipped_unanswered' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Invocations.skipped_unanswered

/-- info: 'Contraagent.PipelineState.Reachable.answer_handed' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.answer_handed

/-- info: 'Contraagent.PipelineState.Reachable.unread_answered' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.unread_answered

/-- info: 'Contraagent.PipelineState.Reachable.skipped_answers_refused' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.skipped_answers_refused

/-- info: 'Contraagent.PipelineState.Invocations.skipped_asks' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Invocations.skipped_asks

end Contraagent
