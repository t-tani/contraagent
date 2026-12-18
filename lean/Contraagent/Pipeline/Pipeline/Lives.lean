import Contraagent.Pipeline.Pipeline.Results
import Contraagent.Runs.Emitted.Lives

/-!
# A life of a task's emitted rows in one invocation

The emitted rows of a task are a file of the run, which stays as it is across invocations:
an invocation finds the lives that earlier invocations began, and may find the last of them
cut. The run begins a life as a task first starts in the current invocation, the life its notices
log holds then, and notes the key in `polled` (`handle`); when that begin fails, the task does not
start, and its next start tries again; a resume notes nothing (`resume`).

So, in every state a run reaches, each key's log is the log the current invocation began with,
with rows after it, and a key with a `polled` entry has a current life (`Reachable.since`).

And the count of rows that a result gives the driver, for a task that a resume did not skip,
is the number of rows of the current life of a key the run noted, or 0 (`Reachable.result_rows`).
It is 0 for a task that did not start in the invocation: one that a cancel took out of the queue,
or that was deferred before it started. A result of a skipped task gives the count the journal
recorded, as the resume reads it (`skippedResult`).

That the life a task begins in an invocation is one no earlier invocation began rests on its
notices log, which numbers its lives: a resume closes every life of the logs, and the task's first
queue in the invocation begins the next. This file does not prove it of the two logs together.
-/

namespace Contraagent

variable {cause : CancelCause}

namespace PipelineState

/-- What the current invocation, which began with the state `began`, did to the emitted rows
in `s`: each key's log is the log the invocation began with, with rows after it; a key with a
`polled` entry has a current life; and the last line of every log is ended. -/
structure Since (cfg : PipelineConfig) (began s : PipelineState) : Prop where
  grows : ∀ key, ∃ added, s.emittedOf cfg key = began.emittedOf cfg key ++ added
  polled : ∀ key, (s.polled.lookup key).isSome = true → ∃ life, Emitted.currentLife (s.emittedOf cfg key) = some life
  ended : s.LogsEnded

theorem Since.fresh (cfg : PipelineConfig) (s : PipelineState) (polled : s.polled = []) (ended : s.LogsEnded) :
    Since cfg s s := by
  refine ⟨fun _ => ⟨[], by simp⟩, fun key has => ?_, ended⟩
  rw [polled] at has
  cases has

/-- A state that holds the same emitted rows, the same notices and the same `polled` entries. -/
theorem Since.same {cfg : PipelineConfig} {began s t : PipelineState} (h : Since cfg began s)
    (emitted : t.emitted = s.emitted) (polled : t.polled = s.polled) (notices : t.notices = s.notices) :
    Since cfg began t := by
  have logs : ∀ key, t.emittedOf cfg key = s.emittedOf cfg key := fun key => by
    simp [emittedOf, emittedLog, emitted]
  refine ⟨fun key => ?_, fun key has => ?_, h.ended.same notices emitted⟩
  · rw [logs]; exact h.grows key
  · rw [logs]; rw [polled] at has; exact h.polled key has

/-- A change of one key's log that appends rows to it, and that leaves a key with a `polled` entry
a current life. -/
theorem Since.withEmitted {cfg : PipelineConfig} {began s : PipelineState} (h : Since cfg began s) (key : Key)
    (change : List EmittedRow → List EmittedRow) (grows : ∀ log, log <+: change log)
    (current : (s.polled.lookup key).isSome = true →
      ∃ life, Emitted.currentLife (change (s.emittedOf cfg key)) = some life) :
    Since cfg began (s.withEmitted cfg key change) := by
  refine ⟨fun other => ?_, fun other has => ?_, h.ended.withEmitted cfg key change⟩
  · rw [emittedOf_change h.ended cfg key other change grows]
    split
    · rename_i same
      subst same
      obtain ⟨added, is⟩ := h.grows other
      obtain ⟨more, appends⟩ := grows (s.emittedOf cfg other)
      exact ⟨added ++ more, by rw [← appends, is, List.append_assoc]⟩
    · exact h.grows other
  · rw [emittedOf_change h.ended cfg key other change grows]
    split
    · rename_i same
      subst same
      exact current has
    · exact h.polled other has

theorem Since.withNotices {cfg : PipelineConfig} {began s : PipelineState} (h : Since cfg began s) (key : Key)
    (change : List NoticeRow → List NoticeRow) : Since cfg began (s.withNotices cfg key change) := by
  refine ⟨h.grows, h.polled, h.ended.withNotices cfg key change⟩

theorem Since.place {cfg : PipelineConfig} {began s : PipelineState} (h : Since cfg began s) (key : Key) {fails : Bool} :
    Since cfg began (s.place cfg key fails) := by
  rcases place_cases cfg s key fails with ⟨_, is⟩ | ⟨_, is⟩ <;> rw [is]
  · exact h.same rfl rfl rfl
  · exact (h.withNotices key _).same rfl rfl rfl

theorem Since.notify {cfg : PipelineConfig} {began s : PipelineState} (h : Since cfg began s) (key : Key)
    (id : NoticeId) (text : String) : Since cfg began (s.notify cfg key id text) := by
  rcases notify_cases cfg s key id text with is | is <;> rw [is]
  · exact h.same rfl rfl rfl
  · exact (h.withNotices key _).same rfl rfl rfl

/-- A new `polled` entry of a key whose current life began in the invocation. -/
theorem Since.withPolled {cfg : PipelineConfig} {began s : PipelineState} (h : Since cfg began s) (key : Key) (count : Nat)
    (current : ∃ life, Emitted.currentLife (s.emittedOf cfg key) = some life) :
    Since cfg began (s.withPolled key count) := by
  refine ⟨h.grows, fun other has => ?_, h.ended.same rfl rfl⟩
  simp only [PipelineState.withPolled, lookup_set] at has
  by_cases same : other = key
  · subst same
    exact current
  · simp only [same, ↓reduceIte] at has
    exact h.polled other has

/-- The run ends the life of a key only when it noted the key, whose current life began in the
invocation. -/
theorem Since.finishLife {cfg : PipelineConfig} {began s : PipelineState} (h : Since cfg began s) (key : Key) :
    Since cfg began (s.finishLife cfg key) := by
  unfold PipelineState.finishLife
  by_cases noted : (s.polled.lookup key).isSome = true
  · obtain ⟨life, current⟩ := h.polled key noted
    rcases Emitted.finish_log (s.emittedOf cfg key) with same | ⟨into, into_current, _, is⟩
    · refine h.withEmitted key _ (finishLife_grows s key) fun _ => ?_
      simp only [noted, ↓reduceIte, same]
      exact ⟨life, current⟩
    · rw [current] at into_current
      cases into_current
      refine h.withEmitted key _ (finishLife_grows s key) fun _ => ?_
      simp only [noted, ↓reduceIte, is, Emitted.currentLife_ended]
      exact ⟨life, current⟩
  · exact h.withEmitted key _ (finishLife_grows s key) fun has => absurd has noted

theorem Since.mark {cfg : PipelineConfig} {began s : PipelineState} (h : Since cfg began s) (key : Key) (rows : Nat) :
    Since cfg began (s.mark key rows) :=
  h.same rfl rfl rfl

theorem Since.unmark {cfg : PipelineConfig} {began s : PipelineState} (h : Since cfg began s) (key : Key) :
    Since cfg began (s.unmark key) :=
  h.same rfl rfl rfl

theorem Since.unmarkEnded {cfg : PipelineConfig} {began s : PipelineState} (h : Since cfg began s) (key : Key) :
    Since cfg began (s.unmarkEnded key) :=
  h.same rfl rfl rfl

theorem Since.unmarkDeferred {cfg : PipelineConfig} {began s : PipelineState} (h : Since cfg began s) (key : Key) :
    Since cfg began (s.unmarkDeferred key) :=
  h.same rfl rfl rfl

/-- The run handles an event of the queue. -/
theorem Since.handle {began s : PipelineState} (cfg : PipelineConfig) (h : Since cfg began s) (env : PipelineEnv)
    (event : QueueEvent) : Since cfg began (PipelineState.handle cfg env s event) := by
  cases event with
  | queued task => exact h.withNotices _ _
  | start task attempt running slots =>
    simp only [PipelineState.handle]
    split
    · rename_i failed
      split
      · refine (h.withEmitted task.key (Emitted.begin task.fingerprint _) (Emitted.begin_prefix _ _)
          fun noted => ?_).place _
        simp only [Bool.and_eq_true, unbegun, Option.isNone_iff_eq_none] at failed
        rw [failed.1.2] at noted
        cases noted
      · exact h.place _
    refine (Since.mark ?_ _ _).place _
    split
    · have current : ∃ life, Emitted.currentLife (beginRows (cfg.maxEmitted task.key) task
          (Notices.life (s.noticesOf cfg task.key)) (s.emittedOf cfg task.key)) = some life :=
        beginRows_current (cfg.maxEmitted task.key) task _ _
      have begun := h.withEmitted task.key _ (beginRows_prefix _ task _) fun _ => current
      refine (begun.withPolled task.key 0 ?_).same rfl rfl rfl
      rw [emittedOf_change h.ended cfg _ _ _ (beginRows_prefix _ task _)]
      simp only [↓reduceIte]
      exact current
    · exact h
  | result result attempt => exact h.same rfl rfl rfl
  | ended result attempt => exact (((h.finishLife _).withNotices _ _).unmarkEnded _).place _
  | deferred task cause => exact (((h.finishLife _).withNotices _ _).unmarkDeferred _).place _
  | finished result => exact h.same rfl rfl rfl
  | asked task number =>
    show Since cfg began (s.wakeAnswered cfg task.key number)
    rw [wakeAnswered_shape]
    exact h.same rfl rfl rfl
  | continued => exact h
  | duplicateKeyRefused => exact h
  | retry => exact h
  | throttle => exact h

theorem Since.handleAll {began : PipelineState} (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (events : List QueueEvent) (s : PipelineState), Since cfg began s →
      Since cfg began (events.foldl (PipelineState.handle cfg env) s) := by
  intro events
  induction events with
  | nil => intro s h; exact h
  | cons event rest ih => intro s h; exact ih _ (Since.handle cfg h env event)

theorem Since.withQueue {cfg : PipelineConfig} {began s : PipelineState} (h : Since cfg began s) (env : PipelineEnv)
    (q : QueueState) : Since cfg began (s.withQueue cfg env q) :=
  Since.handleAll cfg env _ _ (h.same rfl rfl rfl)

theorem Since.tellCancel {cfg : PipelineConfig} {began s : PipelineState} (h : Since cfg began s) (env : PipelineEnv)
    (key : Key) : Since cfg began (s.tellCancel cfg env key) := by
  unfold PipelineState.tellCancel
  dsimp only
  split
  · exact ((h.withQueue env _).withNotices _ _).same rfl rfl rfl
  · exact h.withQueue env _

theorem Since.cancelTask {cfg : PipelineConfig} {began s : PipelineState} (h : Since cfg began s) (env : PipelineEnv)
    (key : Key) (reason : String) : Since cfg began (s.cancelTask cfg env key reason cause).1 :=
  cancelTask_induct (Since cfg began ·) h fun c => (h.same (t := { s with cancels := c }) rfl rfl rfl).tellCancel env key

theorem Since.cancelEach {began : PipelineState} (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), Since cfg began s →
      Since cfg began (keys.foldl (PipelineState.cancelOne cfg env) s) := by
  intro keys
  induction keys with
  | nil => intro s h; exact h
  | cons key rest ih => intro s h; exact ih _ (h.cancelTask env key unawaitedReason)

theorem Since.drive {cfg : PipelineConfig} {began s : PipelineState} (h : Since cfg began s) (env : PipelineEnv)
    (driver : FlowDriverState) (made : List Task) : Since cfg began (s.drive cfg env driver made) := by
  unfold PipelineState.drive
  dsimp only
  exact Since.cancelEach cfg env _ _ ((h.same (t := (s.withDriver cfg env driver)) rfl rfl rfl).withQueue env _)

theorem Since.taskCall {cfg : PipelineConfig} {began s : PipelineState} (h : Since cfg began s) (env : PipelineEnv)
    (call : Option FlowCallPath) (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key) (params : String) :
    Since cfg began (s.taskCall cfg env call decl unit asked after params) := by
  have graphed : Since cfg began { s with graph := (s.graphCall call decl unit asked after params).1 } := h.same rfl rfl rfl
  unfold PipelineState.taskCall
  split
  · exact graphed
  · exact (show Since cfg began { s with graph := (s.graphCall call decl unit asked after params).1, made := env.task :: s.made } from h.same rfl rfl rfl).drive env _ _

/-- In every state a run reaches, each key's log is the log the current invocation began with,
with rows after it, each `ended` row among them of a life that began in the invocation; and a
key with a `polled` entry has a current life that began in the invocation. -/
theorem Reachable.since {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) : Since cfg began s := by
  induction h with
  | start => exact Since.fresh cfg _ rfl ⟨fun _ => rfl, fun _ => rfl⟩
  | called env call decl unit asked after params _ _ _ _ ih => exact ih.taskCall env call decl unit asked after params
  | refused env call decl unit asked after params _ _ _ ih => exact ih.taskCall env call decl unit asked after params
  | createTop env _ ih => exact ih.drive env _ _
  | create env _ _ _ ih => exact ih.drive env _ _
  | wait env _ _ _ _ ih => exact ih.drive env _ _
  | give env _ ih => exact ih.drive env _ _
  | cancelled env _ _ ih => exact ih.drive env _ _
  | ended env _ _ _ ih => exact ih.drive env _ _
  | closeStuck env _ _ ih => exact ih.drive env _ _
  | attach env _ ih => exact ih.drive env _ _
  | endStuck env _ _ ih => exact ih.drive env _ _
  | cancelRest env _ ih => exact ih.drive env _ _
  | closeRest env _ ih => exact ih.drive env _ _
  | read env _ _ _ _ ih => exact ih.drive env _ _
  | nextItem env _ _ _ ih => exact ih.drive env _ _
  | arrivals env _ _ _ _ ih => exact ih.drive env _ _
  | addSource env _ _ _ _ ih => exact ih.drive env _ _
  | nextArrival env _ _ _ ih => exact ih.drive env _ _
  | closeArrivals env _ _ ih => exact ih.drive env _ _
  | started env _ _ _ ih => exact ih.drive env _ _
  | pass env _ ih => exact ih.withQueue env _
  | done env _ _ _ _ _ _ _ _ _ _ ih => exact ih.withQueue env _
  | giveUp env _ ih => exact ih.withQueue env _
  | take key _ _ _ _ _ ih => exact ih.withNotices _ _
  | ask key _ _ _ _ ih => exact ih.withNotices _ _
  | @emit _ _ s key attempt session _ _ _ ih =>
    rcases Emitted.emit_log (cfg.maxEmitted key) attempt session (s.emittedOf cfg key) with same | ⟨life, current, _, _, is⟩
    · refine ih.withEmitted key _ (Emitted.emit_prefix _ attempt session) fun has => ?_
      rw [same]
      exact ih.polled key has
    · refine ih.withEmitted key _ (Emitted.emit_prefix _ attempt session) fun has => ?_
      rw [is]
      simp only [Emitted.currentLife_emitted]
      exact ih.polled key has
  | @poll _ _ s key _ _ _ ih =>
    unfold PipelineState.poll
    split
    · exact ih
    · rename_i count entry
      split
      · exact (ih.withPolled key (count + 1) (ih.polled key (by rw [entry]; rfl))).same rfl rfl rfl
      · exact ih
  | reserve _ _ _ _ ih => exact { ih with }
  | stop _ ih => exact { ih with }
  | settle _ _ _ _ ih => exact { ih with }
  | personNotice key text _ ih => exact ih.withNotices _ _
  | notify key id text _ ih => exact ih.notify key id text
  | @question _ _ s key attempt session same _ _ _ ih =>
    rcases Emitted.ask_log (cfg.maxEmitted key) attempt session same (s.emittedOf cfg key) with same' | ⟨life, current, _, _, _, is⟩
    · refine ih.withEmitted key _ (Emitted.ask_prefix _ attempt session same) fun has => ?_
      rw [same']
      exact ih.polled key has
    · refine ih.withEmitted key _ (Emitted.ask_prefix _ attempt session same) fun has => ?_
      rw [is]
      simp only [Emitted.currentLife_asked]
      exact ih.polled key has
  | @pollAsk _ _ s key written reached runs unbegun ih =>
    have ended := (reached.pollAsk key written runs unbegun).logsEnded
    rw [(pollAsk_step cfg s key written).shape] at ended ⊢
    exact ⟨ih.grows, ih.polled, ended⟩
  | handAnswer key _ _ _ _ _ _ ih => exact ih.withNotices _ _
  | @answer _ _ s key number text reached ih =>
    have ended := (reached.answer key number text).logsEnded
    rw [(answer_step cfg s key number text).shape] at ended ⊢
    exact ⟨ih.grows, ih.polled, ended⟩
  | @closeAsked _ _ s env ready now lost reached ih =>
    have ended := (reached.closeAsked env ready now lost).logsEnded
    rw [(closeAsked_step cfg s env ready now lost).shape] at ended ⊢
    exact ⟨ih.grows, ih.polled, ended⟩
  | awaitOutcome env _ _ _ _ _ _ ih => exact ih.drive env _ _
  | @deadline _ _ s env call seconds inside _ ih =>
    rcases deadline_cases cfg env s call seconds inside with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih
    · exact ih.drive env _ _
  | clock env _ ih => exact ih.drive env _ _
  | dueRecorded env _ ih => exact ih.drive env _ _
  | readNotices _ _ ih => exact ih.same rfl rfl rfl
  | cancelTask env key reason _ _ ih => exact ih.cancelTask env key reason
  | resume env appending _ _ _ _ => exact Since.fresh cfg _ rfl (resume_logsEnded cfg env appending _)

/-- The state an invocation begins with is made of states its parts reach. -/
theorem Reachable.began_components {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) : Components cfg began := by
  induction h with
  | start => exact Reachable.start.components
  | resume env appending reached running cut _ => exact (Reachable.resume env appending reached running cut).components
  | _ => assumption

/-- The rows a result gives the driver, of a task that a resume did not skip, when the ids
`uuid4` made in the current invocation do not collide: none, when the task did not start in
the invocation, or its life could not begin; else none, or the rows of the current life of its
emitted rows. -/
theorem Reachable.result_rows {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) (env : PipelineEnv)
    (result : TaskResult) (plain : result.stop ≠ Stop.skipped) :
    ((∀ task attempt running slots, QueueEvent.start task attempt running slots ∈ s.queue.log →
        task.key ≠ result.task.key) → (s.resultOf cfg env result).emitted = 0)
      ∧ ((s.resultOf cfg env result).emitted = 0
        ∨ ∃ life, Emitted.currentLife (s.emittedOf cfg result.task.key) = some life
          ∧ (s.resultOf cfg env result).emitted = (Emitted.rowsOf life (s.emittedOf cfg result.task.key)).length) := by
  have counts : (s.resultOf cfg env result).emitted
      = if (s.polled.lookup result.task.key).isSome then lifeRows (s.emittedOf cfg result.task.key) else 0 := by
    have differs : (result.stop == Stop.skipped) = false := by simpa using plain
    simp [resultOf, differs]
  refine ⟨fun unstarted => ?_, ?_⟩
  · rw [counts]
    by_cases noted : (s.polled.lookup result.task.key).isSome = true
    · obtain ⟨task, attempt, running, slots, mem, its⟩ := (h.wired apart).started _ noted
      exact absurd its (unstarted task attempt running slots mem)
    · simp [noted]
  · rw [counts]
    by_cases noted : (s.polled.lookup result.task.key).isSome = true
    · obtain ⟨life, current⟩ := h.since.polled _ noted
      refine Or.inr ⟨life, current, ?_⟩
      simp [noted, lifeRows, current]
    · exact Or.inl (by simp [noted])

end PipelineState

/-- info: 'Contraagent.PipelineState.Reachable.result_rows' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.result_rows

end Contraagent
