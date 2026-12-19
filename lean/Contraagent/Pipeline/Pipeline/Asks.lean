import Contraagent.Pipeline.Pipeline.Reuse
import Contraagent.Pipeline.Pipeline.Ended
import Contraagent.Dispatch.Flow.Readers

/-!
# Questions and answers across a run

A task whose kind declares questions asks them through the tool `ask` while it runs: each is a
row of the task's emitted rows log (`Emitted.ask`), and its answer a notice of flow code in the
task's notices log (`Notices.sendAnswer`), which the tool alone hands to a session of the life
that asked (`Notices.handAnswer`). The run joins the two logs and the driver: the queue's poll
gives the driver each question of a running task (`pollAsk`), answering it at once when no flow
call reads the task's questions; flow code answers a question it was given (`answer`); and when
only a task may answer a flow call and every queued task waits for an answer or for a task it
comes after, the run answers with no value the question each waiting task waits for
(`closeAsked`).

`Reachable.answers_asked`: in every state an invocation reaches, every answer that the notices
log of a key gained in the invocation names the life of the key's emitted rows that began in the
invocation and a question that life holds, and a life holds one answer of each question at most
(`Notices.Reachable.answered_once`): each answer answers exactly one question that the emitted rows
log of the same life holds. The run sends an answer only to a question of that life that goes on
(`questionLive`), and that life stays the key's life, holding the question, for the rest of the
invocation (`AnswerFrame`).

`answered_notified`: an answer is a notice of flow code (`Notices.notified_of_answer`), so the
journal row of an attempt whose life got one says `notified` (`recordAttempt`), which the monitor
shows. A resume does not read it: a task whose life got answers is skipped as any other
(`resumeSkip_ignores_notified`), and the answers its sessions were handed are part of its record
(`Invocations.skipped_handed_recorded`).

`Reachable.answer_handed`: flow code's answer reaches the task. When flow code answers a question it
was given that got no answer, of the life that began in the invocation, which goes on, while the
task's notices log goes on, the run appends that answer, with the text flow code gave, and the tool
`ask` of any session of the life that asks for the answer hands that notice, by its number, and no
other. The run sends an answer only as the driver notes its question answered
(`Reachable.answersDriven`), and the current life of a notices log that goes on began in the
invocation (`Reachable.after`), so the life held no answer to the question before.

`Reachable.unread_answered`: a question that comes while no flow call reads its task's questions is
kept for the flow code and answered at once (`Notices.noReader`); of a life that goes on, the tool
hands that answer as its session asks.

`answer_not_live`, `Reachable.skipped_answers_refused`: an answer of flow code to a question of a
life that ended, or of a task a resume skipped, is recorded refused with its question and sent to no
life, so the tool hands it to no session; the notices log of a skipped task gains no answer in the
invocation. `Reachable.skipped_sends_unhanded`: once the queue reported the end of a task a resume
skipped, a notice of flow code to it adds no notice to its log either: it is refused, or its ticket is
that of the notice of its id that the life of the task's record holds (`Reachable.ended_notify`), and
neither changes what the flow reads.

`Reachable.skipped_asks`, `Invocations.skipped_asks`: of a task a resume skipped, the questions its
recorded life asked reach the flow code as that life asked them: the key's last row is a row the
journal held as the invocation began, which the run recorded of an attempt of the key from its
notices log, which holds every answer the recorded life was handed; the life the row names is
complete, its `m` questions are numbered 0, 1, …, m − 1 in the log, every result of the task the
driver holds gives where each came among the rows, the driver gave the flow code all `m` before it
gave the result, and every reader of the task gave them in order, from the first.

`Reachable.reader_waiting`: a reader that waits for an item is open, gave every row and question of
its task given, and its task's result was not given: a wait whose next item or whose result came
carries no waiting mark (`FlowDriverState.Reachable.waiting_open`).

A task whose agent ended its turn while its question had no answer waits, queued, for the answer
(`Pipeline/Pipeline/Waits.lean`). In every state an invocation reaches, of every task the queue
holds whose attempt asked a question, the key's life goes on and holds the question, the key's
notices log is open unless a cancel marked the task, and the log holds an answer to the question
exactly when the answer reached the task (`Reachable.awaits`). So no queued task waits for a
question that has an answer (`Reachable.waiting_unanswered`), and a task runs again only once the
answer is in its notices log (`Reachable.continued_answered`). The step that leaves an answer in the
log wakes the tasks that wait for it, which a pass may then start (`sendAnswer_wakes`,
`closeOne_wakes`, `Reachable.answer_wakes`, `Reachable.pollAsk_wakes`). A waiting task does not run
and holds no reservation under the run spend cap (`Reachable.waiting_holds_nothing`). The run's
close answers with no value each question a waiting task waits for, before it closes any flow call,
so the task runs again and the flow call that awaits its result gets it (`Reachable.no_deadlock`),
and the queue's loop does not stop while a task waits (`close_never_stops`, `afterPass_waiting`).
An answer whose append fails changes nothing, and a later close answers its question
(`answerFailed_waits`, `pollAsk_lost_waits`, `Reachable.closeAsked_lost_waits`).

The theorems assume of the outside what the run's other theorems do: the ids `uuid4` made in the
invocation do not collide.
-/

namespace Contraagent

variable {cause : CancelCause}

namespace PipelineState

/-! ## A change that sends no answer -/

/-- Rows none of which is an answer of flow code sent. -/
def NoAnswer (rows : List NoticeRow) : Prop :=
  ∀ text q id, NoticeRow.sent .flow text (some q) id ∉ rows

theorem noAnswer_append {a b : List NoticeRow} (first : NoAnswer a) (second : NoAnswer b) : NoAnswer (a ++ b) := by
  intro text q id mem
  rcases List.mem_append.mp mem with old | new
  · exact first text q id old
  · exact second text q id new

/-- `t` is `s` after a change that sends no answer: each key's notices log is that of `s` with rows
after it, none an answer sent; the life of a key's emitted rows that began in the invocation stays
that life, and holds at least the questions it held; and the last line of every log is ended. -/
structure AnswerFrame (cfg : PipelineConfig) (s t : PipelineState) : Prop where
  notices : ∀ key, ∃ added, t.noticesOf cfg key = s.noticesOf cfg key ++ added ∧ NoAnswer added
  lives : ∀ key life, s.lifeOf cfg key = some life →
    t.lifeOf cfg key = some life ∧ (Emitted.asksOf life (s.emittedOf cfg key)).length ≤ (Emitted.asksOf life (t.emittedOf cfg key)).length
  ended : t.LogsEnded

theorem AnswerFrame.refl {cfg : PipelineConfig} (s : PipelineState) (ended : s.LogsEnded) : AnswerFrame cfg s s :=
  ⟨fun _ => ⟨[], by simp, fun _ _ _ mem => nomatch mem⟩, fun _ _ is => ⟨is, Nat.le_refl _⟩, ended⟩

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
  refine ⟨fun key => ⟨[], by simp [noticesOf, noticesLog, notices], fun _ _ _ mem => nomatch mem⟩,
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
  · exact ⟨[], by simp, fun _ _ _ mem => nomatch mem⟩

/-- A change of one key's emitted rows log that keeps the current life of a key whose life began in
the invocation, with at least the questions it held. -/
theorem AnswerFrame.withEmitted {cfg : PipelineConfig} {s : PipelineState} (ended : s.LogsEnded) (key : Key)
    (change : List EmittedRow → List EmittedRow) (grows : ∀ log, log <+: change log)
    (keeps : ∀ life, s.lifeOf cfg key = some life →
      Emitted.currentLife (change (s.emittedOf cfg key)) = some life
        ∧ (Emitted.asksOf life (s.emittedOf cfg key)).length ≤ (Emitted.asksOf life (change (s.emittedOf cfg key))).length) :
    AnswerFrame cfg s (s.withEmitted cfg key change) := by
  refine ⟨fun other => ⟨[], by simp only [List.append_nil]; rfl, fun _ _ _ mem => nomatch mem⟩,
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

/-- Rows a notice of flow code with an id appends are no answers. -/
theorem noAnswer_of_notify {rows : List NoticeRow} (h : ∀ row ∈ rows, NotifyRow row) : NoAnswer rows := by
  intro text q id mem
  rcases h _ mem with ⟨_, _, is⟩ | ⟨_, _, _, _, is⟩ <;> cases is

/-- The run places the notices it holds for a key: rows that are no answers. -/
theorem AnswerFrame.place {cfg : PipelineConfig} {s : PipelineState} (ended : s.LogsEnded) (key : Key) {fails : Bool} :
    AnswerFrame cfg s (s.place cfg key fails) := by
  rcases place_cases cfg s key fails with ⟨_, is⟩ | ⟨_, is⟩ <;> rw [is]
  · exact AnswerFrame.same ended rfl rfl fun _ => rfl
  have placed := AnswerFrame.withNotices (cfg := cfg) ended key (fun log =>
      (placeAll (s.noticeLife cfg key) key (cfg.maxNotices key) (cfg.maxLength key) log s.notes).1)
    (placeAll_grows _ _ _ _ _) (by
      obtain ⟨added, is, rows⟩ :=
        (placeAll_placed _ _ _ _ s.notes (s.noticesOf cfg key) (noticeLife_side s cfg key)).appends
      exact ⟨added, is, noAnswer_of_notify rows⟩)
  exact ⟨placed.notices, placed.lives, placed.ended.same rfl rfl⟩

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
    · exact ⟨[], by simp, fun _ _ _ mem => nomatch mem⟩
  | start task attempt running slots =>
    simp only [PipelineState.handle]
    split
    · rename_i failed
      have unpolled : s.polled.lookup task.key = none := by
        simp only [Bool.and_eq_true, unbegun, Option.isNone_iff_eq_none] at failed
        exact failed.1.2
      split
      · have begun := AnswerFrame.withEmitted (cfg := cfg) ended task.key
          (Emitted.begin task.fingerprint (Notices.life (s.noticesOf cfg task.key))) (Emitted.begin_prefix _ _)
          fun life is => by simp [lifeOf, unpolled] at is
        exact begun.trans (AnswerFrame.place begun.ended task.key)
      · exact AnswerFrame.place ended task.key
    · have framed : AnswerFrame cfg s (if s.unbegun cfg task.key then s.beginLife cfg task else s) := by
        split
        · rename_i first
          have unpolled : s.polled.lookup task.key = none := by
            simp only [Bool.and_eq_true, unbegun, Option.isNone_iff_eq_none] at first
            exact first.2
          have begun := AnswerFrame.withEmitted (cfg := cfg) ended task.key
            (beginRows (cfg.maxEmitted task.key) task (Notices.life (s.noticesOf cfg task.key))) (beginRows_prefix _ task _)
            fun life is => by simp [lifeOf, unpolled] at is
          refine ⟨begun.notices, fun key life is => ?_, begun.ended.same rfl rfl⟩
          by_cases same : key = task.key
          · subst same; simp [lifeOf, unpolled] at is
          · obtain ⟨isB, le⟩ := begun.lives key life is
            refine ⟨?_, le⟩
            unfold lifeOf at isB ⊢
            simp only [beginLife, withPolled, lookup_set, same, ↓reduceIte]
            exact isB
        · exact AnswerFrame.refl s ended
      have marked : AnswerFrame cfg s ((if s.unbegun cfg task.key then s.beginLife cfg task else s).mark task.key
          (journalRows cfg.format s.journal).length) := ⟨framed.notices, framed.lives, framed.ended.same rfl rfl⟩
      exact marked.trans (AnswerFrame.place marked.ended task.key)
  | result result attempt => exact AnswerFrame.same ended rfl rfl fun _ => rfl
  | ended result attempt =>
    have finished := AnswerFrame.finishLife (cfg := cfg) ended result.task.key
    have closed := AnswerFrame.withNotices (cfg := cfg) finished.ended result.task.key Notices.close Notices.close_grows
      (by
        unfold Notices.close
        split
        · exact ⟨[], by simp, fun _ _ _ mem => nomatch mem⟩
        · exact ⟨[.closed], rfl, by simp [NoAnswer]⟩)
    have both := finished.trans closed
    have unmarked : AnswerFrame cfg s (((s.finishLife cfg result.task.key).withNotices cfg result.task.key
        Notices.close).unmarkEnded result.task.key) := ⟨both.notices, both.lives, both.ended.same rfl rfl⟩
    exact unmarked.trans (AnswerFrame.place unmarked.ended result.task.key)
  | deferred task cause =>
    have finished := AnswerFrame.finishLife (cfg := cfg) ended task.key
    have closed := AnswerFrame.withNotices (cfg := cfg) finished.ended task.key Notices.close Notices.close_grows
      (by
        unfold Notices.close
        split
        · exact ⟨[], by simp, fun _ _ _ mem => nomatch mem⟩
        · exact ⟨[.closed], rfl, by simp [NoAnswer]⟩)
    have both := finished.trans closed
    have unmarked : AnswerFrame cfg s (((s.finishLife cfg task.key).withNotices cfg task.key
        Notices.close).unmarkDeferred task.key) := ⟨both.notices, both.lives, both.ended.same rfl rfl⟩
    exact unmarked.trans (AnswerFrame.place unmarked.ended task.key)
  | finished result => exact AnswerFrame.same ended rfl rfl fun _ => rfl
  | asked task number => rw [handle_asked]; exact AnswerFrame.same ended rfl rfl fun _ => rfl
  | continued => exact AnswerFrame.refl s ended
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

theorem AnswerFrame.tellCancel {cfg : PipelineConfig} {s : PipelineState} (ended : s.LogsEnded) (env : PipelineEnv)
    (key : Key) : AnswerFrame cfg s (s.tellCancel cfg env key) := by
  unfold PipelineState.tellCancel
  dsimp only
  have queued := AnswerFrame.withQueue (cfg := cfg) ended env (cancel (s.queueEnv cfg env) s.queue key).1
  split
  · refine queued.trans ((AnswerFrame.withNotices queued.ended key Notices.close Notices.close_grows ?_).trans
      (AnswerFrame.same (LogsEnded.withNotices queued.ended cfg key _) rfl rfl fun _ => rfl))
    unfold Notices.close
    split
    · exact ⟨[], by simp, fun _ _ _ mem => nomatch mem⟩
    · exact ⟨[.closed], rfl, by simp [NoAnswer]⟩
  · exact queued

theorem AnswerFrame.cancelTask {cfg : PipelineConfig} {s : PipelineState} (ended : s.LogsEnded) (env : PipelineEnv)
    (key : Key) (reason : String) : AnswerFrame cfg s (s.cancelTask cfg env key reason cause).1 :=
  cancelTask_induct (AnswerFrame cfg s ·) (AnswerFrame.refl s ended) fun c =>
    (AnswerFrame.same (t := { s with cancels := c }) ended rfl rfl fun _ => rfl).trans
      (AnswerFrame.tellCancel (s := { s with cancels := c }) (ended.same rfl rfl) env key)

theorem AnswerFrame.cancelOne {cfg : PipelineConfig} {s : PipelineState} (ended : s.LogsEnded) (env : PipelineEnv)
    (key : Key) : AnswerFrame cfg s (s.cancelOne cfg env key) :=
  AnswerFrame.cancelTask ended env key unawaitedReason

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
    (call : Option FlowCallPath) (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key) (params : String) :
    AnswerFrame cfg s (s.taskCall cfg env call decl unit asked after params) := by
  unfold PipelineState.taskCall
  have graphed : AnswerFrame cfg s { s with graph := (s.graphCall call decl unit asked after params).1 } :=
    AnswerFrame.same ended rfl rfl fun _ => rfl
  split
  · exact graphed
  · have made : AnswerFrame cfg s
        { s with graph := (s.graphCall call decl unit asked after params).1, made := env.task :: s.made } :=
      AnswerFrame.same ended rfl rfl fun _ => rfl
    exact made.trans (AnswerFrame.drive made.ended env _ _)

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
sent among `X` names the life of the key's emitted rows that began in the invocation and a
question that life holds. -/
def AnswersOk (cfg : PipelineConfig) (began s : PipelineState) : Prop :=
  (∀ key, ∃ X, s.noticesOf cfg key = began.noticesOf cfg key ++ X)
    ∧ ∀ key X, s.noticesOf cfg key = began.noticesOf cfg key ++ X → ∀ text l q id, NoticeRow.sent .flow text (some (l, q)) id ∈ X →
      s.lifeOf cfg key = some l ∧ q < (Emitted.asksOf l (s.emittedOf cfg key)).length

theorem AnswersOk.frame {cfg : PipelineConfig} {began s t : PipelineState} (h : AnswersOk cfg began s)
    (step : AnswerFrame cfg s t) : AnswersOk cfg began t := by
  refine ⟨fun key => ?_, fun key X' is text l q id mem => ?_⟩
  · obtain ⟨X, isS⟩ := h.1 key
    obtain ⟨added, isT, _⟩ := step.notices key
    exact ⟨X ++ added, by rw [isT, isS, List.append_assoc]⟩
  · obtain ⟨X, isS⟩ := h.1 key
    obtain ⟨added, isT, quiet⟩ := step.notices key
    rw [isT, isS, List.append_assoc] at is
    have rest := List.append_cancel_left is
    rw [← rest] at mem
    rcases List.mem_append.mp mem with old | new
    · obtain ⟨lifeIs, within⟩ := h.2 key X isS text l q id old
      obtain ⟨lifeT, more⟩ := step.lives key l lifeIs
      exact ⟨lifeT, Nat.lt_of_lt_of_le within more⟩
    · exact absurd new (quiet text (l, q) id)

/-- A change of one key's notices log whose answers sent answer questions of the life of its
emitted rows that began in the invocation. -/
theorem AnswersOk.withNotices {cfg : PipelineConfig} {began s : PipelineState} (h : AnswersOk cfg began s)
    (ended : s.LogsEnded) (key : Key) (change : List NoticeRow → List NoticeRow) (grows : ∀ log, log <+: change log)
    (valid : ∃ added, change (s.noticesOf cfg key) = s.noticesOf cfg key ++ added
      ∧ ∀ text l q id, NoticeRow.sent .flow text (some (l, q)) id ∈ added →
        s.lifeOf cfg key = some l ∧ q < (Emitted.asksOf l (s.emittedOf cfg key)).length) :
    AnswersOk cfg began (s.withNotices cfg key change) := by
  have look := noticesOf_change ended cfg key
  refine ⟨fun other => ?_, fun other X' is text l q id mem => ?_⟩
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
      · exact h.2 other X isS text l q id old
      · exact answers text l q id new
    · rw [isS] at is
      have rest := List.append_cancel_left is
      rw [← rest] at mem
      exact h.2 other X isS text l q id mem

/-- The run appends an answer only to a question of the life of the key's emitted rows that began
in the invocation, which goes on and holds the question. -/
theorem AnswersOk.sendNotices {cfg : PipelineConfig} {began s : PipelineState} (h : AnswersOk cfg began s)
    (ended : s.LogsEnded) (key : Key) (number : Nat) (text : String) :
    AnswersOk cfg began (s.withNotices cfg key fun log =>
      (Notices.sendAnswer (s.questionLife cfg key) number text (!s.questionLive cfg key number) log).1) := by
  refine h.withNotices ended key _ (Notices.sendAnswer_grows _ _ _ _) ?_
  unfold Notices.sendAnswer
  split
  · exact ⟨[], by simp, fun _ _ _ _ mem => nomatch mem⟩
  · split
    · exact ⟨[_], rfl, fun _ _ _ _ mem => by simp at mem⟩
    · rename_i open_
      have live : s.questionLive cfg key number = true := by
        cases hq : s.questionLive cfg key number <;> simp_all
      refine ⟨[_], rfl, fun text' l q id mem => ?_⟩
      simp only [List.mem_singleton, NoticeRow.sent.injEq, Option.some.injEq, Prod.mk.injEq] at mem
      obtain ⟨_, _, ⟨rfl, rfl⟩, _⟩ := mem
      unfold questionLive at live
      split at live
      · cases live
      · rename_i life found
        simp only [Bool.and_eq_true, decide_eq_true_eq] at live
        have named : s.questionLife cfg key = life := by simp [questionLife, found]
        rw [named]
        exact ⟨found, live.2⟩

/-- The run sends an answer only to a question of the life of the key's emitted rows that began in
the invocation, which goes on and holds the question; the wake of the task that waits for it
changes no log. -/
theorem AnswersOk.sendAnswer {cfg : PipelineConfig} {began s : PipelineState} (h : AnswersOk cfg began s)
    (ended : s.LogsEnded) (key : Key) (number : Nat) (text : String) :
    AnswersOk cfg began (s.sendAnswer cfg key number text) := by
  rw [sendAnswer_shape]
  exact h.sendNotices ended key number text

/-- A change of the driver alone. -/
theorem AnswersOk.withDriver {cfg : PipelineConfig} {began s : PipelineState} (h : AnswersOk cfg began s)
    (driver : FlowDriverState) : AnswersOk cfg began { s with driver := driver } := h

theorem answersOk_asksKeep (cfg : PipelineConfig) (began : PipelineState) : AsksKeep cfg (AnswersOk cfg began) :=
  ⟨fun _ d _ h => h.withDriver d, fun _ key number text ended h => h.sendNotices ended key number text,
    wakeAnswered_of fun _ _ _ h => h⟩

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
  refine ⟨by rw [(Emitted.ask_rows_kept cap attempt session same log life).2.2.2]; exact current, ?_⟩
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
  · exact ⟨[], by simp [same], fun _ _ _ mem => nomatch mem⟩
  · refine ⟨[row], more, fun text q id mem => ?_⟩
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
  · exact ⟨[_], rfl, fun _ _ _ mem => by simp at mem⟩
  · unfold Notices.refuse
    cases sender
    · exact ⟨[], by simp, fun _ _ _ mem => nomatch mem⟩
    · exact ⟨[_], rfl, fun _ _ _ mem => by simp at mem⟩

theorem notify_noAnswer (l : Option Nat) (id : NoticeId) (text : String) (maxNotices maxLength : Option Nat)
    (log : List NoticeRow) :
    ∃ added, (Notices.notify l id text maxNotices maxLength log).1 = log ++ added ∧ NoAnswer added := by
  rcases Notices.notify_shapes l id text maxNotices maxLength log with same | ⟨_, _, _, more⟩ | ⟨_, more⟩
  · exact ⟨[], by simp [same], fun _ _ _ mem => nomatch mem⟩
  · exact ⟨[_], more, fun _ _ _ mem => by simp at mem⟩
  · exact ⟨[_], more, fun _ _ _ mem => by simp at mem⟩

/-- A notice of flow code sends no answer. -/
theorem AnswerFrame.notify {cfg : PipelineConfig} {s : PipelineState} (ended : s.LogsEnded) (key : Key)
    (id : NoticeId) (text : String) : AnswerFrame cfg s (s.notify cfg key id text) := by
  rcases notify_cases cfg s key id text with is | is <;> rw [is]
  · exact AnswerFrame.same ended rfl rfl fun _ => rfl
  · have written := AnswerFrame.withNotices (cfg := cfg) ended key _ (Notices.notify_grows _ _ _ _ _)
      (notify_noAnswer (s.noticeLife cfg key) id text (cfg.maxNotices key) (cfg.maxLength key) (s.noticesOf cfg key))
    exact ⟨written.notices, written.lives, written.ended.same rfl rfl⟩

theorem handAnswer_noAnswer (session : String) (life question : Nat) (log : List NoticeRow) :
    ∃ added, (Notices.handAnswer session life question log).1 = log ++ added ∧ NoAnswer added := by
  rcases Notices.handAnswer_appends session life question log with same | ⟨row, more⟩
  · exact ⟨[], by simp [same], fun _ _ _ mem => nomatch mem⟩
  · refine ⟨[row], more, fun text q id mem => ?_⟩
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
    ⟨fun _ => ⟨[], by simp⟩, fun key X is text l q id mem => by
      have empty : X = [] := by simpa using is.symm
      rw [empty] at mem
      cases mem⟩
  induction h with
  | start => exact fresh _
  | called env call decl unit asked after params _ reached _ _ ih =>
    exact ih.frame (AnswerFrame.taskCall reached.logsEnded env call decl unit asked after params)
  | refused env call decl unit asked after params _ reached _ ih =>
    exact ih.frame (AnswerFrame.taskCall reached.logsEnded env call decl unit asked after params)
  | createTop env reached ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | create env _ reached _ ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | wait env _ _ reached _ ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | give env reached ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | cancelled env _ reached ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | ended env _ _ reached ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | closeStuck env _ reached ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | endStuck env _ reached ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | cancelRest env reached ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | closeRest env reached ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | read env _ _ reached _ ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | nextItem env _ _ reached ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | arrivals env _ _ reached _ ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | addSource env _ _ reached _ ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | nextArrival env _ _ reached ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | closeArrivals env _ reached ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | started env _ reached _ ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | awaitOutcome env _ _ _ reached _ _ ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | @deadline _ _ s env call seconds inside reached ih =>
    rcases deadline_cases cfg env s call seconds inside with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih
    · exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | clock env reached ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | attach env reached ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | dueRecorded env reached ih => exact ih.frame (AnswerFrame.drive reached.logsEnded env _ _)
  | readNotices _ reached ih => exact ih.frame (AnswerFrame.same reached.logsEnded rfl rfl fun _ => rfl)
  | cancelTask env key reason reached _ ih => exact ih.frame (AnswerFrame.cancelTask reached.logsEnded env key reason)
  | pass env reached ih => exact ih.frame (AnswerFrame.withQueue reached.logsEnded env _)
  | done env _ _ _ reached _ _ _ _ _ _ ih => exact ih.frame (AnswerFrame.withQueue reached.logsEnded env _)
  | giveUp env reached ih => exact ih.frame (AnswerFrame.withQueue reached.logsEnded env _)
  | take key session point reached _ _ ih =>
    exact ih.frame (AnswerFrame.withNotices reached.logsEnded key _ (Notices.take_grows session point)
      (take_noAnswer session point _))
  | ask key session reached _ _ ih =>
    refine ih.frame (AnswerFrame.withNotices reached.logsEnded key _ (Notices.ask_grows session) ?_)
    rw [(Notices.ask_take session _).1]
    exact take_noAnswer session .read _
  | emit key attempt session reached _ _ ih =>
    exact ih.frame (AnswerFrame.withEmitted reached.logsEnded key _ (Emitted.emit_prefix _ attempt session)
      fun life is => emit_keeps _ attempt session _ life (lifeOf_current is))
  | question key attempt session same reached _ _ ih =>
    exact ih.frame (AnswerFrame.withEmitted reached.logsEnded key _ (Emitted.ask_prefix _ attempt session same)
      fun life is => ask_keeps _ attempt session same _ life (lifeOf_current is))
  | poll key reached _ _ ih => exact ih.frame (AnswerFrame.poll reached.logsEnded key)
  | reserve _ _ reached _ ih => exact ih.frame (AnswerFrame.same reached.logsEnded rfl rfl fun _ => rfl)
  | stop reached ih => exact ih.frame (AnswerFrame.same reached.logsEnded rfl rfl fun _ => rfl)
  | settle _ _ reached _ ih => exact ih.frame (AnswerFrame.same reached.logsEnded rfl rfl fun _ => rfl)
  | personNotice key text reached ih =>
    exact ih.frame (AnswerFrame.withNotices reached.logsEnded key _ (Notices.send_grows _ _ _ _)
      (send_noAnswer .person text none none _))
  | @notify _ _ s key id text reached ih => exact ih.frame (AnswerFrame.notify reached.logsEnded key id text)
  | handAnswer key session life number reached _ _ ih =>
    exact ih.frame (AnswerFrame.withNotices reached.logsEnded key _ (Notices.handAnswer_grows session life number)
      (handAnswer_noAnswer session life number _))
  | pollAsk key written reached _ _ ih => exact (answersOk_asksKeep cfg _).pollAsk reached.logsEnded ih key written
  | answer key number text reached ih => exact (answersOk_asksKeep cfg _).answer reached.logsEnded ih key number text
  | closeAsked env ready now lost reached ih => exact (answersOk_asksKeep cfg _).closeAsked reached.logsEnded ih env ready now lost
  | resume _ _ _ _ _ _ => exact fresh _

/-- Each answer answers exactly one question that the emitted rows log of the same life holds. In
every state an invocation reaches, of every key: every answer that the key's notices log gained in
the invocation answers the question it names, which the life of the key's emitted rows that began
in the invocation holds; that life is the key's, as the journal row of its attempt names it
(`lifeOf`); and the notices log holds one answer of each question at most in each of its lives. -/
theorem Reachable.answers_asked {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (key : Key) :
    ∃ X, s.noticesOf cfg key = began.noticesOf cfg key ++ X
      ∧ (∀ text life q id, NoticeRow.sent .flow text (some (life, q)) id ∈ X →
          s.lifeOf cfg key = some life ∧ ∃ attempt session,
            (Emitted.asksOf life (s.emittedOf cfg key))[q]? = some (q, attempt, session))
      ∧ ∀ l q, Notices.answersTo (s.noticesOf cfg key) l q ≤ 1 := by
  have ok := h.answersOk
  obtain ⟨X, is⟩ := ok.1 key
  have reach := h.components.emitted key
  refine ⟨X, is, fun text life q id mem => ?_, fun l q => (h.components.notices key).answered_once l q⟩
  obtain ⟨lifeIs, within⟩ := ok.2 key X is text life q id mem
  refine ⟨lifeIs, ?_⟩
  have numbered := reach.asks_numbered life
  obtain ⟨⟨number, attempt, session⟩, at_⟩ : ∃ entry, (Emitted.asksOf life (s.emittedOf cfg key))[q]? = some entry :=
    ⟨_, List.getElem?_eq_getElem within⟩
  have : ((Emitted.asksOf life (s.emittedOf cfg key)).map (·.1))[q]? = some number := by
    rw [List.getElem?_map, at_]; rfl
  rw [numbered, List.getElem?_range within] at this
  cases this
  exact ⟨attempt, session, at_⟩

/-! ## The journal row of a life that got an answer -/

/-- The journal row the run records of an attempt, from a notices log whose current life holds an
answer, says that flow code sent the life a notice. -/
theorem answered_notified (result : TaskResult) (attempt filledAfter filledFile : String)
    {log : List NoticeRow} {asked question n : Nat} (found : Notices.answerOf asked question log = some n) :
    (recordAttempt result attempt filledAfter filledFile log).notified = true :=
  Notices.notified_of_answer found

/-! ## The answer a send appends -/

/-- An answer the run sends to a question of a life that goes on, whose log goes on, is the life's
answer to it afterwards: sent, or one the life held. -/
theorem sendAnswer_answers (life question : Nat) (text : String) (log : List NoticeRow)
    (running : Notices.closed log = false) :
    (Notices.answerOf life question (Notices.sendAnswer life question text false log).1).isSome = true := by
  cases found : Notices.answerOf life question log with
  | some n => rw [Notices.sendAnswer_again _ _ _ _ _ found, found]; rfl
  | none =>
    rw [Notices.sendAnswer_sent _ _ _ _ found running]
    unfold Notices.answerOf
    rw [List.find?_isSome]
    refine ⟨Notices.sentCount log, List.mem_range.mpr (by simp [Notices.sentCount]), ?_⟩
    have := Notices.notices_at_sent log [] .flow text (some (life, question)) (id := none)
    rw [this]
    simp [Notices.life]

/-- The run's send of an answer appends to one notices log rows that begin no life and end none. -/
theorem sendAnswer_noticesOf {cfg : PipelineConfig} {s : PipelineState} (ended : s.LogsEnded) (key other : Key)
    (number : Nat) (text : String) :
    ∃ extra, (s.sendAnswer cfg key number text).noticesOf cfg other = s.noticesOf cfg other ++ extra
      ∧ Notices.life extra = 0
      ∧ Notices.closed ((s.sendAnswer cfg key number text).noticesOf cfg other) = Notices.closed (s.noticesOf cfg other) := by
  rw [noticesOf_sendAnswer]
  rw [noticesOf_change ended cfg key other _ (Notices.sendAnswer_grows _ _ _ _)]
  split
  · rename_i same; subst same
    unfold Notices.sendAnswer
    split
    · exact ⟨[], by simp, rfl, rfl⟩
    · split
      · exact ⟨[_], rfl, rfl, by rw [Notices.closed_append_row]; rfl⟩
      · exact ⟨[_], rfl, rfl, by rw [Notices.closed_append_row]; rfl⟩
  · exact ⟨[], by simp, rfl, rfl⟩

/-! ## The questions of a skipped task -/

/-- The questions of a task a resume skipped reach the flow code as its recorded life asked them.
In an invocation whose queue skipped the task of a key, when the ids `uuid4` made in it do not
collide: the key's last journal row names no life, and the result counts no question; or, of a kind
that emits rows or asks questions, it names a life that is complete in the key's log, and the result
gives where each of its `m` questions came among its rows, those questions numbered 0, 1, …, m − 1
in the file. Every result of the key the driver holds gives those questions; every reader of the key
gave the questions numbered from 0 to below what it gave, in order, no more than were given to the
flow code; once the key's result was given, the driver had given the flow code all `m` questions;
and a reader of the key that ended gave those `m` questions first, in order, and its task's result
was given. -/
theorem Reachable.skipped_asks {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) {result : TaskResult}
    (finished : QueueEvent.finished result ∈ s.queue.log) (skipped : result.stop = Stop.skipped) :
    (∃ row, s.lastRows.find? (·.key == result.task.key) = some row
      ∧ (row.life = none → s.skipAsks cfg result.task.key = [])
      ∧ (cfg.emits result.task.key = true → ∀ life, row.life = some life →
          Emitted.complete life (s.emittedOf cfg result.task.key) = true
            ∧ s.skipAsks cfg result.task.key = Emitted.asksAfter life (s.emittedOf cfg result.task.key)
            ∧ (Emitted.asksOf life (s.emittedOf cfg result.task.key)).map (·.1)
              = List.range (s.skipAsks cfg result.task.key).length))
    ∧ (∀ r ∈ s.driver.resultsOf result.task.key, r.asks = s.skipAsks cfg result.task.key)
    ∧ (∀ reader ∈ s.driver.readers, reader.key = result.task.key →
        ∃ n ≤ s.driver.asksGivenOf result.task.key,
          reader.taken.filter (fun item => item.ask.isSome) = (List.range n).map (askItem result.task.key))
    ∧ (s.driver.isDone result.task.key = true →
        (s.skipAsks cfg result.task.key).length ≤ s.driver.asksGivenOf result.task.key)
    ∧ ∀ reader ∈ s.driver.readers, reader.key = result.task.key → reader.state = .ended →
        (List.range (s.skipAsks cfg result.task.key).length).map (askItem result.task.key)
            <+: reader.taken.filter (fun item => item.ask.isSome)
          ∧ s.driver.isDone result.task.key = true := by
  obtain ⟨⟨row, found, none_, some_⟩, _, each, _, _, _, _, _, _⟩ := h.skipped_rows apart finished skipped
  have parts := h.components
  have reach := parts.emitted result.task.key
  have counted : ∀ r ∈ s.driver.resultsOf result.task.key, r.asks = s.skipAsks cfg result.task.key := by
    intro r held
    rw [each r held]
  have given : s.driver.isDone result.task.key = true →
      (s.skipAsks cfg result.task.key).length ≤ s.driver.asksGivenOf result.task.key := by
    intro over
    obtain ⟨d, mem, its⟩ : ∃ d ∈ s.driver.done, d.key = result.task.key := by
      unfold FlowDriverState.isDone at over
      simpa using over
    have bound := parts.driver.results_after_asks (h.results_once apart) d mem
    rw [counted d (FlowDriverState.mem_resultsOf.mpr ⟨Or.inr (Or.inr mem), its⟩), its] at bound
    exact bound
  refine ⟨⟨row, found, fun names => ?_, fun emits life names => ?_⟩, counted, fun reader mem its => ?_, given,
    fun reader mem its ended => ?_⟩
  · simp [skipAsks, found, names]
  · obtain ⟨_, done, _⟩ := some_ emits life names
    have is : s.skipAsks cfg result.task.key = Emitted.asksAfter life (s.emittedOf cfg result.task.key) := by
      simp [skipAsks, found, names, Emitted.asksAfterOf, done]
    refine ⟨done, is, ?_⟩
    rw [is, Emitted.asksAfter_length]
    exact reach.asks_numbered life
  · rw [← its]
    exact parts.driver.asks_in_order reader mem
  · obtain ⟨all, over⟩ := parts.driver.ended_saw_all reader mem ended
    rw [its] at all over
    refine ⟨?_, over⟩
    rw [all, parts.driver.asks_numbered, Notices.range_split _ _ (given over), List.map_append]
    exact List.prefix_append _ _


/-! ## A question nothing reads is answered at once -/

/-- A question that comes while no flow call reads its task's questions is answered at once. In a
state a run reaches, when the poll finds the next question of the task of `key` due (`askDue`: the
log holds it before every row the poll did not give the driver), of a key whose result was not
given and whose questions no flow call reads: the driver takes the question, keeps it for the flow
code and notes it answered, and the run sends its answer with no value (`Notices.noReader`); when
the life that asked goes on and its notices log goes on, the log then holds an answer to the
question, which the tool `ask` hands to any session of that life that asks for it: the wait of the
task ends. -/
theorem Reachable.unread_answered {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (key : Key) {count : Nat}
    (found : s.polled.lookup key = some count) (due : s.askDue cfg key count = true)
    (undone : s.driver.isDone key = false) (unread : s.driver.readsAsks key = false) :
    (s.pollAsk cfg key true).driver.asksTakenOf key = s.driver.asksTakenOf key + 1
      ∧ (s.pollAsk cfg key true).driver.answered = s.driver.answered ++ [(key, s.driver.asksTakenOf key)]
      ∧ (s.questionLive cfg key (s.driver.asksTakenOf key) = true → Notices.closed (s.noticesOf cfg key) = false →
          ∀ session, ((Notices.handAnswer session (s.questionLife cfg key) (s.driver.asksTakenOf key)
            ((s.pollAsk cfg key true).noticesOf cfg key)).2).isSome = true) := by
  have unreadAsked := (FlowDriverState.asked_unread s.driver key undone unread).1
  have shape : s.pollAsk cfg key true
      = ({ s with driver := (s.driver.asked key).1 } : PipelineState).sendAnswer cfg key (s.driver.asksTakenOf key)
          Notices.noReader := by
    simp only [PipelineState.pollAsk, found, due, ↓reduceIte, unreadAsked, Bool.and_self]
  have driver : (s.pollAsk cfg key true).driver = (s.driver.asked key).1 := by rw [shape, sendAnswer_shape]; rfl
  have ended : ({ s with driver := (s.driver.asked key).1 } : PipelineState).LogsEnded := h.logsEnded.same rfl rfl
  refine ⟨?_, ?_, fun live running session => ?_⟩
  · rw [driver]
    simp [FlowDriverState.asked, FlowDriverState.asksTakenOf, undone]
  · rw [driver]
    simp [FlowDriverState.asked, undone, unread]
  · have notices : (s.pollAsk cfg key true).noticesOf cfg key
        = (Notices.sendAnswer (s.questionLife cfg key) (s.driver.asksTakenOf key) Notices.noReader false
            (s.noticesOf cfg key)).1 := by
      rw [shape, noticesOf_sendAnswer]
      rw [noticesOf_change ended cfg key key _ (Notices.sendAnswer_grows _ _ _ _)]
      simp only [↓reduceIte]
      have : ({ s with driver := (s.driver.asked key).1 } : PipelineState).questionLive cfg key
          (s.driver.asksTakenOf key) = true := live
      rw [this]
      rfl
    have holds := sendAnswer_answers (s.questionLife cfg key) (s.driver.asksTakenOf key) Notices.noReader
      (s.noticesOf cfg key) running
    rw [← notices] at holds
    obtain ⟨n, is⟩ := Option.isSome_iff_exists.mp holds
    have stillOpen : Notices.closed ((s.pollAsk cfg key true).noticesOf cfg key) = false := by
      obtain ⟨_, _, _, closedT⟩ :=
        sendAnswer_noticesOf (cfg := cfg) ended key key (s.driver.asksTakenOf key) Notices.noReader
      rw [shape, closedT]
      exact running
    rw [Notices.handAnswer_found session _ _ _ stillOpen is]
    rfl

/-! ## An answer to a question no life waits for is recorded, not sent -/

/-- An answer of flow code to a question that is not one an answer reaches (`questionLive`: of a
life that ended, of a task that began no life in the invocation, as one a resume skipped, or a
number the life does not hold) appends to the task's notices log at most one row: the answer
refused for a life that ended, recorded with its question. No answer is sent, so none is handed. -/
theorem answer_not_live {cfg : PipelineConfig} {s : PipelineState} (ended : s.LogsEnded) (key : Key) (number : Nat)
    (text : String) (dead : s.questionLive cfg key number = false) :
    ∃ extra, (s.answer cfg key number text).noticesOf cfg key = s.noticesOf cfg key ++ extra
      ∧ (extra = [] ∨ extra = [.refused .ended text none (some (s.questionLife cfg key, number)) none]) := by
  unfold PipelineState.answer
  split
  · have endedT : ({ s with driver := (s.driver.answer key number).1 } : PipelineState).LogsEnded :=
      ended.same rfl rfl
    rw [noticesOf_sendAnswer]
    rw [noticesOf_change endedT cfg _ _ _ (Notices.sendAnswer_grows _ _ _ _)]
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
        ∧ ∀ text q id, NoticeRow.sent .flow text (some q) id ∉ X)
      ∧ ∀ number text, ∃ extra, (s.answer cfg result.task.key number text).noticesOf cfg result.task.key
          = s.noticesOf cfg result.task.key ++ extra
        ∧ (extra = [] ∨ extra = [.refused .ended text none (some (s.questionLife cfg result.task.key, number)) none]) := by
  obtain ⟨_, _, _, _, unpolled, _⟩ := h.skipped_rows apart finished skipped
  have noLife : s.lifeOf cfg result.task.key = none := by simp [PipelineState.lifeOf, unpolled]
  refine ⟨?_, fun number text => answer_not_live h.logsEnded _ number text ?_⟩
  · obtain ⟨X, is, sound, _⟩ := h.answers_asked result.task.key
    refine ⟨X, is, fun text q id mem => ?_⟩
    obtain ⟨lifeIs, _⟩ := sound text q.1 q.2 id mem
    rw [noLife] at lifeIs
    cases lifeIs
  · simp [PipelineState.questionLive, noLife]

/-- What flow code sends a task a resume skipped, once the queue reported the task's end, adds no
notice and no answer to the task's notices log, so no session is handed it, and changes nothing the
flow reads. In an invocation whose queue's log tells of the end of a `skipped` result, when the ids
`uuid4` made in it do not collide: the task's notices log is closed, so no take hands anything; a
notice of flow code to the task appends at most its refusal, with its id and no number, and changes
nothing but the task's notices log and `notes`, and of the driver only its waits for an outcome and
the outcomes the run gives the flow code with the `Arrivals` they wake; its ticket is a refusal or the ticket of the notice
of its id that the life of the task's record holds (`Reachable.ended_notify`); an answer of flow code
to any of its questions appends at most the answer refused for a life that ended, with its question,
and no number either (`Reachable.skipped_answers_refused`); and the log gained no answer in the
invocation. -/
theorem Reachable.skipped_sends_unhanded {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) {result : TaskResult}
    {attempt : Nat} (ended : QueueEvent.ended result attempt ∈ s.queue.log) (skipped : result.stop = Stop.skipped) :
    Notices.closed (s.noticesOf cfg result.task.key) = true
      ∧ (∀ id text, ∃ added, (s.notify cfg result.task.key id text).noticesOf cfg result.task.key
            = s.noticesOf cfg result.task.key ++ added
          ∧ (∀ row ∈ added, ∃ reason recorded length, row = .refused reason recorded length none id)
          ∧ Notices.notices ((s.notify cfg result.task.key id text).noticesOf cfg result.task.key)
            = Notices.notices (s.noticesOf cfg result.task.key)
          ∧ FlowDriverState.DecidedOnly s.driver (s.notify cfg result.task.key id text).driver)
      ∧ (∀ number text, ∃ extra, (s.answer cfg result.task.key number text).noticesOf cfg result.task.key
            = s.noticesOf cfg result.task.key ++ extra
          ∧ (extra = [] ∨ extra = [.refused .ended text none (some (s.questionLife cfg result.task.key, number)) none])
          ∧ Notices.notices ((s.answer cfg result.task.key number text).noticesOf cfg result.task.key)
            = Notices.notices (s.noticesOf cfg result.task.key))
      ∧ ∃ X, s.noticesOf cfg result.task.key = began.noticesOf cfg result.task.key ++ X
          ∧ ∀ text q id, NoticeRow.sent .flow text (some q) id ∉ X := by
  have finished := h.components.queue.endsRecorded.finished result attempt ended
  obtain ⟨unanswered, answers⟩ := h.skipped_answers_refused apart finished skipped
  refine ⟨(h.ended_notify apart ended (.named "") "").1, fun id text => ?_, fun number text => ?_, unanswered⟩
  · obtain ⟨_, written, same, _, _, _, driver, _⟩ := h.ended_notify apart ended id text
    rcases written with ⟨reason, _, sent, _⟩ | ⟨kept, _⟩
    · refine ⟨_, sent, fun row mem => ?_, same, driver⟩
      rw [List.mem_singleton.mp mem]
      exact ⟨_, _, _, rfl⟩
    · exact ⟨[], (by rw [kept, List.append_nil]), (fun _ mem => by simp at mem), same, driver⟩
  · obtain ⟨extra, is, shape⟩ := answers number text
    refine ⟨extra, is, shape, ?_⟩
    rw [is]
    rcases shape with rfl | rfl
    · rw [List.append_nil]
    · rw [Notices.notices_append]
      simp [Notices.noticesFrom]

/-! ## Across invocations -/

/-- The questions of a task a resume skipped reach the flow code as the recorded life asked them,
across the invocations of a run. For a `finished` event of a `skipped` result in the queue's log of
an invocation, of the task of key `k`, when the ids `uuid4` made in each invocation do not collide:
the key's last row is a row the journal held as the invocation began, which the run recorded of an
attempt of `k` from the key's notices log `N`, and every answer the tool handed a session of the
recorded life, in any invocation, is one `N` holds, handed by a row of `N`; of a kind that emits
rows or asks questions, the life the row names is complete in the key's log, and the result gives
where each of its `m` questions came among its rows, those questions numbered 0, 1, …, m − 1 (none
when the row names no life); every result of `k` the driver holds gives those questions, every
reader of `k` gave them in order from the first, the driver gave all `m` before it gave the result,
and a reader that ended gave all `m` and its task's result was given. -/
theorem Invocations.skipped_asks {cfg : PipelineConfig}
    {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState}
    (chain : Invocations cfg done began) (apart : ∀ inv ∈ done, (inv.2.1.map (·.id)).Nodup)
    {ids : List Task} {s : PipelineState} (h : Reachable cfg began ids s)
    (here : (ids.map (·.id)).Nodup) {result : TaskResult}
    (finished : QueueEvent.finished result ∈ s.queue.log) (skipped : result.stop = Stop.skipped) :
    ∃ row, s.lastRows.find? (·.key == result.task.key) = some row
      ∧ row ∈ journalRows cfg.format began.journal
      ∧ (∃ r attempt filledAfter filledFile N rest, r.task.key = result.task.key
          ∧ row = recordAttempt r attempt filledAfter filledFile N
          ∧ s.noticesOf cfg result.task.key = N ++ rest
          ∧ ∀ before session n after, s.noticesOf cfg result.task.key = before ++ .answered session n :: after →
              Notices.life before = Notices.life N →
              (∃ later, N = before ++ .answered session n :: later)
                ∧ (Notices.notices (s.noticesOf cfg result.task.key))[n]? = (Notices.notices N)[n]?)
      ∧ (row.life = none → s.skipAsks cfg result.task.key = [])
      ∧ (cfg.emits result.task.key = true → ∀ life, row.life = some life →
          Emitted.complete life (s.emittedOf cfg result.task.key) = true
            ∧ s.skipAsks cfg result.task.key = Emitted.asksAfter life (s.emittedOf cfg result.task.key)
            ∧ (Emitted.asksOf life (s.emittedOf cfg result.task.key)).map (·.1)
              = List.range (s.skipAsks cfg result.task.key).length)
      ∧ (∀ r ∈ s.driver.resultsOf result.task.key, r.asks = s.skipAsks cfg result.task.key)
      ∧ (∀ reader ∈ s.driver.readers, reader.key = result.task.key →
          ∃ n ≤ s.driver.asksGivenOf result.task.key,
            reader.taken.filter (fun item => item.ask.isSome) = (List.range n).map (askItem result.task.key))
      ∧ (s.driver.isDone result.task.key = true →
          (s.skipAsks cfg result.task.key).length ≤ s.driver.asksGivenOf result.task.key)
      ∧ ∀ reader ∈ s.driver.readers, reader.key = result.task.key → reader.state = .ended →
          (List.range (s.skipAsks cfg result.task.key).length).map (askItem result.task.key)
              <+: reader.taken.filter (fun item => item.ask.isSome)
            ∧ s.driver.isDone result.task.key = true := by
  obtain ⟨_, _, row, N, rest, found, inJournal, recorded, notices, _, _, handedIn⟩ :=
    chain.skipped_handed_recorded apart h finished skipped
  obtain ⟨⟨row'', found'', none_, some_⟩, counted, inOrder, given, ended⟩ := h.skipped_asks here finished skipped
  rw [found] at found''
  cases found''
  obtain ⟨r, attempt, filledAfter, filledFile, its, is⟩ := recorded
  refine ⟨row, found, inJournal, ⟨r, attempt, filledAfter, filledFile, N, rest, its, is, notices,
    fun before session n after split sameLife => ?_⟩, none_, some_, counted, inOrder, given, ended⟩
  obtain ⟨inN, sent⟩ := handedIn before _ after split rfl sameLife
  exact ⟨inN, (sent n (by simp [Notices.handedBy])).2⟩

/-! ## The waits of a reader -/

/-- In every state a run reaches, a reader that waits for an item is open, gave every row and
question of its task given to the flow code, and its task was given to the queue and its result was
not given: a wait whose next item or whose result came carries no waiting mark. -/
theorem Reachable.reader_waiting {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) :
    ∀ reader ∈ s.driver.readers, reader.waiting = true →
      reader.state = .«open» ∧ reader.taken = s.driver.itemsOf reader.key ∧ reader.key ∈ s.driver.«open» :=
  h.components.driver.waiting_open


/-! ## The answer the tool hands is flow code's -/

/-- What every state an invocation reaches keeps, of the invocation that began with `began`: every
answer sent among the rows a key's notices log gained in the invocation answers a question the
driver noted answered (`FlowDriverState.answered`): the run sends an answer only as the driver notes
the question. -/
def AnswersDriven (cfg : PipelineConfig) (began s : PipelineState) : Prop :=
  ∀ key X, s.noticesOf cfg key = began.noticesOf cfg key ++ X → ∀ text l q id, NoticeRow.sent .flow text (some (l, q)) id ∈ X →
    (key, q) ∈ s.driver.answered

theorem AnswersDriven.frame {cfg : PipelineConfig} {began s t : PipelineState} (h : AnswersDriven cfg began s)
    (ok : AnswersOk cfg began s) (step : AnswerFrame cfg s t) (answered : t.driver.answered = s.driver.answered) :
    AnswersDriven cfg began t := by
  intro key X' is text l q id mem
  obtain ⟨X, isS⟩ := ok.1 key
  obtain ⟨added, isT, quiet⟩ := step.notices key
  rw [isT, isS, List.append_assoc] at is
  have rest := List.append_cancel_left is
  rw [← rest] at mem
  rw [answered]
  rcases List.mem_append.mp mem with old | new
  · exact h key X isS text l q id old
  · exact absurd new (quiet text (l, q) id)

theorem AnswersDriven.withDriver {cfg : PipelineConfig} {began s : PipelineState} (h : AnswersDriven cfg began s)
    (d : FlowDriverState) (sub : ∀ q ∈ s.driver.answered, q ∈ d.answered) :
    AnswersDriven cfg began { s with driver := d } :=
  fun key X is text l q id mem => sub _ (h key X is text l q id mem)

/-- The run's send of an answer appends to the log at most one answer sent, to the question it
names, and none to a question of a life that ended. -/
theorem sendAnswer_rows (life question : Nat) (text : String) (ended : Bool) (log : List NoticeRow) :
    ∃ extra, (Notices.sendAnswer life question text ended log).1 = log ++ extra
      ∧ ∀ text' l q id, NoticeRow.sent .flow text' (some (l, q)) id ∈ extra → q = question ∧ ended = false := by
  unfold Notices.sendAnswer
  split
  · exact ⟨[], by simp, fun _ _ _ _ mem => nomatch mem⟩
  · split
    · exact ⟨[_], rfl, fun _ _ _ _ mem => by simp at mem⟩
    · rename_i open_
      refine ⟨[_], rfl, fun _ l q id mem => ?_⟩
      simp only [List.mem_singleton, NoticeRow.sent.injEq, Option.some.injEq, Prod.mk.injEq] at mem
      simp only [Bool.or_eq_true, not_or] at open_
      exact ⟨mem.2.2.1.2, by simpa using open_.1⟩

theorem AnswersDriven.sendAnswer {cfg : PipelineConfig} {began s : PipelineState} (h : AnswersDriven cfg began s)
    (ok : AnswersOk cfg began s) (ended : s.LogsEnded) (key : Key) (number : Nat) (text : String)
    (noted : s.questionLive cfg key number = true → (key, number) ∈ s.driver.answered) :
    AnswersDriven cfg began (s.sendAnswer cfg key number text) := by
  intro other X' is text' l q id mem
  obtain ⟨X, isS⟩ := ok.1 other
  obtain ⟨extra, rows, names⟩ :=
    sendAnswer_rows (s.questionLife cfg key) number text (!s.questionLive cfg key number) (s.noticesOf cfg key)
  rw [noticesOf_sendAnswer] at is
  rw [noticesOf_change ended cfg key other _ (Notices.sendAnswer_grows _ _ _ _)] at is
  rw [sendAnswer_shape]
  show (other, q) ∈ s.driver.answered
  by_cases same : other = key
  · subst same
    simp only [↓reduceIte] at is
    rw [rows, isS, List.append_assoc] at is
    have rest := List.append_cancel_left is
    rw [← rest] at mem
    rcases List.mem_append.mp mem with old | new
    · exact h other X isS text' l q id old
    · obtain ⟨same, live⟩ := names text' l q id new
      rw [same]
      exact noted (by simpa using live)
  · simp only [same, ↓reduceIte] at is
    rw [isS] at is
    have rest := List.append_cancel_left is
    rw [← rest] at mem
    exact h other X isS text' l q id mem

theorem AnswersDriven.pollAsk {cfg : PipelineConfig} {began s : PipelineState} (h : AnswersDriven cfg began s)
    (ok : AnswersOk cfg began s) (ended : s.LogsEnded) (key : Key) (written : Bool) :
    AnswersDriven cfg began (s.pollAsk cfg key written) := by
  obtain ⟨kept, noted⟩ := FlowDriverState.asked_answered s.driver key
  unfold PipelineState.pollAsk
  split
  · exact h
  · split
    · split
      · rename_i unread
        simp only [Bool.and_eq_true] at unread
        exact (h.withDriver _ kept).sendAnswer (ok.withDriver _) (ended.same rfl rfl) key _ _ fun _ => noted unread.1
      · exact h.withDriver _ kept
    · exact h

theorem AnswersDriven.answer {cfg : PipelineConfig} {began s : PipelineState} (h : AnswersDriven cfg began s)
    (ok : AnswersOk cfg began s) (ended : s.LogsEnded) (key : Key) (number : Nat) (text : String) :
    AnswersDriven cfg began (s.answer cfg key number text) := by
  obtain ⟨kept, noted⟩ := FlowDriverState.answer_answered s.driver key number
  unfold PipelineState.answer
  split
  · rename_i taken
    exact (h.withDriver _ kept).sendAnswer (ok.withDriver _) (ended.same rfl rfl) key _ _ fun _ => noted taken
  · exact h

/-- The close of the questions the waiting tasks wait for: of each question whose answer the run
sends to a life that goes on and holds it, the poll gave the driver the question, so the driver
notes it answered as the answer is sent. -/
theorem AnswersDriven.closeEach {cfg : PipelineConfig} {began : PipelineState} (lost : List Key) :
    ∀ (qs : List (Key × Nat)) (s : PipelineState), AnswersDriven cfg began s → AnswersOk cfg began s → s.LogsEnded →
      (∀ q ∈ qs, s.questionLive cfg q.1 q.2 = true → q.2 < s.driver.asksGivenOf q.1) →
      AnswersDriven cfg began (qs.foldl (closeOne cfg lost) s) := by
  intro qs
  induction qs with
  | nil => intro s h _ _ _; exact h
  | cons q rest ih =>
    intro s h ok ended given
    rw [List.foldl_cons]
    unfold closeOne
    split
    · exact ih s h ok ended fun q' mem => given q' (List.mem_cons_of_mem _ mem)
    · obtain ⟨kept, noted⟩ := FlowDriverState.answer_answered s.driver q.1 q.2
      have sent : ({ s with driver := (s.driver.answer q.1 q.2).1 } : PipelineState).questionLive cfg q.1 q.2 = true →
          (q.1, q.2) ∈ (s.driver.answer q.1 q.2).1.answered := by
        intro live
        have below := given q List.mem_cons_self live
        by_cases had : s.driver.answered.contains (q.1, q.2) = true
        · exact kept _ (List.contains_iff_mem.mp had)
        · have off : s.driver.answered.contains (q.1, q.2) = false := by simpa using had
          refine noted ?_
          show (decide (q.2 < s.driver.asksGivenOf q.1) && !s.driver.answered.contains (q.1, q.2)) = true
          rw [off]
          simpa using below
      have answered : AnswersDriven cfg began
          (({ s with driver := (s.driver.answer q.1 q.2).1 } : PipelineState).sendAnswer cfg q.1 q.2 Notices.noAnswer) :=
        (h.withDriver (s.driver.answer q.1 q.2).1 kept).sendAnswer (ok.withDriver (s.driver.answer q.1 q.2).1)
          (ended.same (t := { s with driver := (s.driver.answer q.1 q.2).1 }) rfl rfl) q.1 q.2 _ sent
      have endedT : ({ s with driver := (s.driver.answer q.1 q.2).1 } : PipelineState).LogsEnded := ended.same rfl rfl
      have okT : AnswersOk cfg began
          (({ s with driver := (s.driver.answer q.1 q.2).1 } : PipelineState).sendAnswer cfg q.1 q.2 Notices.noAnswer) :=
        (ok.withDriver (s.driver.answer q.1 q.2).1).sendAnswer endedT q.1 q.2 Notices.noAnswer
      refine ih _ answered okT (endedT.sendAnswer cfg q.1 q.2 Notices.noAnswer) fun q' mem live => ?_
      have same : ∀ key, (({ s with driver := (s.driver.answer q.1 q.2).1 } : PipelineState).sendAnswer cfg q.1 q.2
          Notices.noAnswer).driver.asksGivenOf key = s.driver.asksGivenOf key := by
        intro key
        rw [sendAnswer_shape]
        rfl
      have stays : (({ s with driver := (s.driver.answer q.1 q.2).1 } : PipelineState).sendAnswer cfg q.1 q.2
          Notices.noAnswer).questionLive cfg q'.1 q'.2 = s.questionLive cfg q'.1 q'.2 := by
        rw [sendAnswer_shape]
        rfl
      rw [same]
      rw [stays] at live
      exact given q' (List.mem_cons_of_mem _ mem) live

theorem AnswersDriven.closeAsked {cfg : PipelineConfig} {began s : PipelineState} (h : AnswersDriven cfg began s)
    (ok : AnswersOk cfg began s) (ended : s.LogsEnded) (env : PipelineEnv) (ready : Bool) (now : Time) (lost : List Key)
    (taken : ∀ key, s.driver.asksTakenOf key ≤ s.driver.asksGivenOf key + s.driver.kept.count (key, .question)) :
    AnswersDriven cfg began (s.closeAsked cfg env ready now lost) := by
  unfold PipelineState.closeAsked
  split
  · rename_i shut
    refine AnswersDriven.closeEach lost _ s h ok ended fun q mem live => ?_
    simp only [PipelineState.closes, Bool.and_eq_true] at shut
    have all := shut.2
    unfold polledAll at all
    obtain ⟨e, held, is⟩ := List.mem_filterMap.mp mem
    split at is
    · rename_i waits
      obtain ⟨n, its, pair⟩ := Option.map_eq_some_iff.mp is
      rw [← pair] at live ⊢
      have inFilter : e ∈ s.queue.running ++ s.queue.queued.filter (·.question.isSome) :=
        List.mem_append_right _ (List.mem_filter.mpr ⟨held, by simp [its]⟩)
      have bound := List.all_eq_true.mp all e inFilter
      unfold questionLive lifeOf at live
      cases looked : s.polled.lookup e.task.key with
      | none => simp [looked] at live
      | some count =>
        simp only [looked, Option.bind_some] at live bound
        unfold lifeAsks at bound
        cases current : Emitted.currentLife (s.emittedOf cfg e.task.key) with
        | none => simp [current] at live
        | some life =>
          simp only [current, Bool.and_eq_true, decide_eq_true_eq] at live bound
          have quiet : s.driver.kept = [] := by
            have w := shut.1.1.1.1
            simp only [FlowDriverState.waitsForTasks, Bool.and_eq_true, List.isEmpty_iff] at w
            exact w.1.2
          have given := taken e.task.key
          rw [quiet] at given
          exact Nat.lt_of_lt_of_le (Nat.lt_of_lt_of_le live.2 bound.2) (by simpa using given)
    · cases is
  · exact h

theorem handle_answered (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (event : QueueEvent) :
    (handle cfg env s event).driver.answered = s.driver.answered := by
  cases event with
  | start task attempt running slots =>
    simp only [handle]
    split <;> (try split) <;> rfl
  | finished result => exact FlowDriverState.followUp_answered _ _ _
  | asked task number => rw [handle_asked]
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

theorem tellCancel_answered (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) :
    (s.tellCancel cfg env key).driver.answered = s.driver.answered := by
  unfold tellCancel
  dsimp only
  split
  · exact withQueue_answered cfg env s _
  · exact withQueue_answered cfg env s _

theorem cancelTask_answered (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) (reason : String) :
    (s.cancelTask cfg env key reason cause).1.driver.answered = s.driver.answered :=
  cancelTask_induct (·.driver.answered = s.driver.answered) rfl fun c =>
    tellCancel_answered cfg env { s with cancels := c } key

theorem cancelEach_answered (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), (keys.foldl (cancelOne cfg env) s).driver.answered = s.driver.answered := by
  intro keys
  induction keys with
  | nil => intro s; rfl
  | cons key rest ih =>
    intro s
    rw [List.foldl_cons, ih]
    exact cancelTask_answered cfg env s key unawaitedReason

theorem drive_answered (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (d : FlowDriverState)
    (made : List Task) (same : d.answered = s.driver.answered) :
    (s.drive cfg env d made).driver.answered = s.driver.answered := by
  unfold drive
  dsimp only
  rw [cancelEach_answered, withQueue_answered]
  exact same

theorem taskCall_answered (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (call : Option FlowCallPath)
    (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key) (params : String) :
    (s.taskCall cfg env call decl unit asked after params).driver.answered = s.driver.answered := by
  unfold taskCall
  dsimp only
  split
  · rfl
  · exact drive_answered cfg env _ _ _ (FlowDriverState.add_tame s.driver call _ _).answered

theorem poll_answered (s : PipelineState) (cfg : PipelineConfig) (key : Key) :
    (s.poll cfg key).driver.answered = s.driver.answered := by
  unfold PipelineState.poll
  split
  · rfl
  · split
    · exact FlowDriverState.emitted_answered s.driver key
    · rfl

/-- In every state an invocation reaches, what `AnswersDriven` says. -/
theorem Reachable.answersDriven {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) : AnswersDriven cfg began s := by
  have fresh : ∀ (t : PipelineState), AnswersDriven cfg t t := fun t key X is text l q id mem => by
    have empty : X = [] := by simpa using is.symm
    rw [empty] at mem
    cases mem
  induction h with
  | start => exact fresh _
  | called env call decl unit asked after params _ reached _ _ ih =>
    exact ih.frame reached.answersOk (AnswerFrame.taskCall reached.logsEnded env call decl unit asked after params)
      (taskCall_answered cfg env _ call decl unit asked after params)
  | refused env call decl unit asked after params _ reached _ ih =>
    exact ih.frame reached.answersOk (AnswerFrame.taskCall reached.logsEnded env call decl unit asked after params)
      (taskCall_answered cfg env _ call decl unit asked after params)
  | createTop env reached ih =>
    exact ih.frame reached.answersOk (AnswerFrame.drive reached.logsEnded env _ _)
      (drive_answered cfg env _ _ _ (FlowDriverState.create_tame _ _).answered)
  | create env _ reached _ ih =>
    exact ih.frame reached.answersOk (AnswerFrame.drive reached.logsEnded env _ _)
      (drive_answered cfg env _ _ _ (FlowDriverState.create_tame _ _).answered)
  | wait env _ _ reached _ ih =>
    exact ih.frame reached.answersOk (AnswerFrame.drive reached.logsEnded env _ _)
      (drive_answered cfg env _ _ _ (FlowDriverState.wait_tame _ _ _).answered)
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
  | read env _ _ reached _ ih =>
    exact ih.frame reached.answersOk (AnswerFrame.drive reached.logsEnded env _ _)
      (drive_answered cfg env _ _ _ (FlowDriverState.read_asks _ _ _).2.2)
  | nextItem env _ _ reached ih =>
    exact ih.frame reached.answersOk (AnswerFrame.drive reached.logsEnded env _ _)
      (drive_answered cfg env _ _ _ (FlowDriverState.nextItem_answered _ _ _))
  | arrivals env _ _ reached _ ih =>
    exact ih.frame reached.answersOk (AnswerFrame.drive reached.logsEnded env _ _)
      (drive_answered cfg env _ _ _ (FlowDriverState.arrivals_tame _ _ _ _ _).answered)
  | addSource env _ _ reached _ ih =>
    exact ih.frame reached.answersOk (AnswerFrame.drive reached.logsEnded env _ _)
      (drive_answered cfg env _ _ _ (FlowDriverState.addSource_tame _ _ _).answered)
  | nextArrival env _ _ reached ih =>
    exact ih.frame reached.answersOk (AnswerFrame.drive reached.logsEnded env _ _)
      (drive_answered cfg env _ _ _ ((FlowDriverState.nextArrival_advanced _ _ _ _).tame).answered)
  | closeArrivals env _ reached ih =>
    exact ih.frame reached.answersOk (AnswerFrame.drive reached.logsEnded env _ _)
      (drive_answered cfg env _ _ _ (FlowDriverState.closeArrivals_tame _ _).answered)
  | started env _ reached _ ih =>
    exact ih.frame reached.answersOk (AnswerFrame.drive reached.logsEnded env _ _) (drive_answered cfg env _ _ _ rfl)
  | awaitOutcome env _ _ _ reached _ _ ih =>
    exact ih.frame reached.answersOk (AnswerFrame.drive reached.logsEnded env _ _)
      (drive_answered cfg env _ _ _ (FlowDriverState.awaitOutcome_only _ _ _ _ _).asks.2.2)
  | @deadline _ _ s env call seconds inside reached ih =>
    rcases deadline_cases cfg env s call seconds inside with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih
    · exact ih.frame reached.answersOk (AnswerFrame.drive reached.logsEnded env _ _)
        (drive_answered cfg env _ _ _ (FlowDriverState.deadline_only _ _ _ _).asks.2.2)
  | clock env reached ih =>
    exact ih.frame reached.answersOk (AnswerFrame.drive reached.logsEnded env _ _)
      (drive_answered cfg env _ _ _ (FlowDriverState.due_only _ _ _).asks.2.2)
  | attach env reached ih =>
    exact ih.frame reached.answersOk (AnswerFrame.drive reached.logsEnded env _ _)
      (drive_answered cfg env _ _ _ rfl)
  | dueRecorded env reached ih =>
    exact ih.frame reached.answersOk (AnswerFrame.drive reached.logsEnded env _ _)
      (drive_answered cfg env _ _ _ (FlowDriverState.due_only _ _ _).asks.2.2)
  | readNotices _ reached ih =>
    exact ih.frame reached.answersOk (AnswerFrame.same reached.logsEnded rfl rfl fun _ => rfl) rfl
  | cancelTask env key reason reached _ ih =>
    exact ih.frame reached.answersOk (AnswerFrame.cancelTask reached.logsEnded env key reason)
      (cancelTask_answered cfg env _ key reason)
  | pass env reached ih =>
    exact ih.frame reached.answersOk (AnswerFrame.withQueue reached.logsEnded env _) (withQueue_answered cfg env _ _)
  | done env _ _ _ reached _ _ _ _ _ _ ih =>
    exact ih.frame reached.answersOk (AnswerFrame.withQueue reached.logsEnded env _) (withQueue_answered cfg env _ _)
  | giveUp env reached ih =>
    exact ih.frame reached.answersOk (AnswerFrame.withQueue reached.logsEnded env _) (withQueue_answered cfg env _ _)
  | take key session point reached _ _ ih =>
    exact ih.frame reached.answersOk (AnswerFrame.withNotices reached.logsEnded key _ (Notices.take_grows session point)
      (take_noAnswer session point _)) rfl
  | ask key session reached _ _ ih =>
    refine ih.frame reached.answersOk (AnswerFrame.withNotices reached.logsEnded key _ (Notices.ask_grows session) ?_) rfl
    rw [(Notices.ask_take session _).1]
    exact take_noAnswer session .read _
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
  | stop reached ih =>
    exact ih.frame reached.answersOk (AnswerFrame.same reached.logsEnded rfl rfl fun _ => rfl) rfl
  | settle _ _ reached _ ih =>
    exact ih.frame reached.answersOk (AnswerFrame.same reached.logsEnded rfl rfl fun _ => rfl) rfl
  | personNotice key text reached ih =>
    exact ih.frame reached.answersOk (AnswerFrame.withNotices reached.logsEnded key _ (Notices.send_grows _ _ _ _)
      (send_noAnswer .person text none none _)) rfl
  | @notify _ _ s key id text reached ih =>
    exact ih.frame reached.answersOk (AnswerFrame.notify reached.logsEnded key id text)
      (by rcases notify_cases cfg s key id text with is | is <;> rw [is] <;> rfl)
  | handAnswer key session life number reached _ _ ih =>
    exact ih.frame reached.answersOk (AnswerFrame.withNotices reached.logsEnded key _ (Notices.handAnswer_grows session life number)
      (handAnswer_noAnswer session life number _)) rfl
  | pollAsk key written reached _ _ ih => exact ih.pollAsk reached.answersOk reached.logsEnded key written
  | answer key number text reached ih => exact ih.answer reached.answersOk reached.logsEnded key number text
  | closeAsked env ready now lost reached ih =>
    exact ih.closeAsked reached.answersOk reached.logsEnded env ready now lost reached.components.driver.asks_taken_given
  | resume _ _ _ _ _ _ => exact fresh _

/-- A notice of a log is of a `sent` row of the log, from its sender, naming its question. -/
theorem sent_of_noticesFrom {first : Nat} {log : List NoticeRow} {n : Nat} {sender : NoticeSender} {l : Nat}
    {answers : Option (Nat × Nat)} (at_ : (Notices.noticesFrom first log)[n]? = some ⟨sender, l, answers⟩) :
    ∃ text id, NoticeRow.sent sender text answers id ∈ log := by
  induction log generalizing first n with
  | nil => simp [Notices.noticesFrom] at at_
  | cons row rest ih =>
    cases row with
    | sent from_ text a i =>
      cases n with
      | zero =>
        simp only [Notices.noticesFrom, List.getElem?_cons_zero, Option.some.injEq, Notice.mk.injEq] at at_
        obtain ⟨rfl, _, rfl⟩ := at_
        exact ⟨text, i, List.mem_cons_self⟩
      | succ n =>
        simp only [Notices.noticesFrom, List.getElem?_cons_succ] at at_
        obtain ⟨t, i', mem⟩ := ih at_
        exact ⟨t, i', List.mem_cons_of_mem _ mem⟩
    | handed _ _ _ | refused _ _ _ _ _ | closed | reopened | answered _ _ =>
      simp only [Notices.noticesFrom] at at_
      obtain ⟨t, i', mem⟩ := ih at_
      exact ⟨t, i', List.mem_cons_of_mem _ mem⟩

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
    (s.answer cfg key number text).noticesOf cfg key
        = s.noticesOf cfg key ++ [.sent .flow text (some (s.questionLife cfg key, number)) none]
      ∧ ∀ session, (Notices.handAnswer session (s.questionLife cfg key) number
          ((s.answer cfg key number text).noticesOf cfg key)).2 = some (Notices.sentCount (s.noticesOf cfg key)) := by
  have unnoted := FlowDriverState.answer_unnoted s.driver key number taken
  have driven := h.answersDriven
  -- The current life of the log holds no answer to the question yet.
  have fresh : Notices.answerOf (s.questionLife cfg key) number (s.noticesOf cfg key) = none := by
    cases found : Notices.answerOf (s.questionLife cfg key) number (s.noticesOf cfg key) with
    | none => rfl
    | some m =>
      exfalso
      obtain ⟨_, at_⟩ := Notices.answerOf_some found
      rcases h.after key with empty | ⟨added, is, now, _⟩
      · obtain ⟨t, i, mem⟩ := sent_of_noticesFrom at_
        exact unnoted (driven key (s.noticesOf cfg key) (by rw [empty]; rfl) t _ number i mem)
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
            obtain ⟨t, i, mem⟩ := sent_of_noticesFrom at_
            exact unnoted (driven key added is t _ number i mem)
  have ended : ({ s with driver := (s.driver.answer key number).1 } : PipelineState).LogsEnded := h.logsEnded.same rfl rfl
  have rows : (s.answer cfg key number text).noticesOf cfg key
      = s.noticesOf cfg key ++ [.sent .flow text (some (s.questionLife cfg key, number)) none] := by
    unfold PipelineState.answer
    simp only [taken, ↓reduceIte]
    rw [noticesOf_sendAnswer]
    rw [noticesOf_change ended cfg key key _ (Notices.sendAnswer_grows _ _ _ _)]
    simp only [↓reduceIte]
    have : ({ s with driver := (s.driver.answer key number).1 } : PipelineState).questionLive cfg key number = true := live
    rw [this, Bool.not_true]
    exact congrArg Prod.fst (Notices.sendAnswer_sent _ number text _ fresh running)
  refine ⟨rows, fun session => ?_⟩
  rw [rows]
  have found : Notices.answerOf (s.questionLife cfg key) number
      (s.noticesOf cfg key ++ [.sent .flow text (some (s.questionLife cfg key, number)) none])
      = some (Notices.sentCount (s.noticesOf cfg key)) := by
    have at_ := Notices.notices_at_sent (s.noticesOf cfg key) [] .flow text (some (s.questionLife cfg key, number))
      (id := none)
    cases f : Notices.answerOf (s.questionLife cfg key) number
        (s.noticesOf cfg key ++ [.sent .flow text (some (s.questionLife cfg key, number)) none]) with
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
      · have : Notices.sentCount [NoticeRow.sent .flow text (some (s.questionLife cfg key, number)) none] = 1 := rfl
        congr 1
        omega
  have stillOpen : Notices.closed (s.noticesOf cfg key ++ [.sent .flow text (some (s.questionLife cfg key, number)) none])
      = false := by
    rw [Notices.closed_append_row]
    exact running
  rw [Notices.handAnswer_found session _ number _ stillOpen found]

/-- The run stays where it was when it could not send an answer of flow code (`answerFailed`). -/
theorem Reachable.answerFailed {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) : Reachable cfg began ids s.answerFailed := h

end PipelineState

/-- info: 'Contraagent.PipelineState.Reachable.answers_asked' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.answers_asked

/-- info: 'Contraagent.PipelineState.Reachable.skipped_asks' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.skipped_asks

/-- info: 'Contraagent.PipelineState.Reachable.answer_handed' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.answer_handed

/-- info: 'Contraagent.PipelineState.Reachable.unread_answered' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.unread_answered

/-- info: 'Contraagent.PipelineState.Reachable.skipped_answers_refused' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.skipped_answers_refused

/-- info: 'Contraagent.PipelineState.Reachable.skipped_sends_unhanded' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.skipped_sends_unhanded

/-- info: 'Contraagent.PipelineState.Invocations.skipped_asks' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Invocations.skipped_asks

end Contraagent
