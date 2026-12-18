import Contraagent.Pipeline.Pipeline.Carry
import Contraagent.Pipeline.Pipeline.Reuse
import Contraagent.Pipeline.Pipeline.Recorded

/-!
# A skipped task's rows trace back to the sessions that emitted them

A row the run carries names the life it came from (`EmittedRow.emitted`'s `carriedFrom`), and the
`began` row of each life holds the fingerprint of the task's start that began it
(`beginRows_fingerprint`). In every state a run reaches, across invocations, each key's emitted rows
log is traced (`Emitted.Traced`, `Reachable.traced`): the run begins a life, emits a session's row,
ends a life or appends a question, none of which copies a row; it carries only from the current life
of a log whose current life began with the fingerprint the task starts with (`carries`), which is the
fingerprint the new life begins with; and a resume appends at most the row of a cut change, which
copies none.

So every row of a life is the row of that number, attempt and session of a life no later than it,
where a session emitted it, and both lives began with one fingerprint (`Reachable.rows_origin`).

For a task a resume skips whose journal row names a life (`Invocations.skipped_reuses_carried`),
every row of that life, carried or not, was emitted by a session under the fingerprint the life
began with. That fingerprint is the one the row records: the life every row of the journal names
began with the fingerprint the row records (`Invocations.journalLives`), for a task whose
fingerprint is complete only as it starts takes it at its first start in an invocation, and every
later attempt of the invocation starts with it (`sweep`). When the run did not record the task's
cancel, the resume compared that fingerprint. When it did, the resume gives the task from its record
and compares no fingerprint (`cancelReplays`), and the rows it gives, those of the life the row
names, were emitted under the fingerprint the row records all the same.
-/

namespace Contraagent

variable {cause : CancelCause}

namespace PipelineState

/-- Every emitted rows log of the run is traced. -/
def TracedLogs (cfg : PipelineConfig) (s : PipelineState) : Prop :=
  ∀ key, Emitted.Traced (s.emittedOf cfg key)

theorem TracedLogs.same {cfg : PipelineConfig} {s t : PipelineState} (h : TracedLogs cfg s)
    (emitted : t.emitted = s.emitted) : TracedLogs cfg t := by
  intro key
  have : t.emittedOf cfg key = s.emittedOf cfg key := by unfold emittedOf emittedLog; rw [emitted]
  rw [this]; exact h key

theorem TracedLogs.withEmitted {cfg : PipelineConfig} {s : PipelineState} (h : TracedLogs cfg s)
    (ended : s.LogsEnded) (key : Key) (change : List EmittedRow → List EmittedRow) (grows : ∀ log, log <+: change log)
    (traced : Emitted.Traced (change (s.emittedOf cfg key))) : TracedLogs cfg (s.withEmitted cfg key change) := by
  intro other
  rw [emittedOf_change ended cfg key other change grows]
  split
  · rename_i same; subst same; exact traced
  · exact h other

theorem TracedLogs.finishLife {cfg : PipelineConfig} {s : PipelineState} (h : TracedLogs cfg s)
    (ended : s.LogsEnded) (key : Key) : TracedLogs cfg (s.finishLife cfg key) := by
  refine h.withEmitted ended key _ (finishLife_grows s key) ?_
  split
  · exact (h key).finish
  · exact h key

theorem TracedLogs.handle {cfg : PipelineConfig} {s : PipelineState} (h : TracedLogs cfg s) (reach : EmittedReach cfg s)
    (ended : s.LogsEnded) (env : PipelineEnv) (event : QueueEvent) : TracedLogs cfg (handle cfg env s event) := by
  cases event with
  | start task attempt running slots =>
    rcases handle_start_cases cfg env s task attempt running slots with ⟨_, _, same | began, _⟩ | ⟨_, _, isE, _, _⟩
    · exact h.same same
    · exact (h.withEmitted ended task.key _ (Emitted.begin_prefix _) ((h task.key).begin _)).same began.1
    · exact (h.withEmitted ended task.key _ (beginRows_prefix _ task)
        (beginRows_traced (reach task.key) (h task.key) _ task)).same isE
  | ended result attempt => exact (h.finishLife ended result.task.key).same rfl
  | deferred task cause => exact (h.finishLife ended task.key).same rfl
  | asked task number => rw [handle_asked]; exact h.same rfl
  | queued => exact h.same rfl
  | result => exact h.same rfl
  | finished => exact h.same rfl
  | continued => exact h
  | duplicateKeyRefused => exact h
  | retry => exact h
  | throttle => exact h

/-- The logs traced, with what the run carried kept (`CarriedKept`), which holds that every log is one
the changes reach and has its last line ended. -/
def TracedKept (cfg : PipelineConfig) (s : PipelineState) : Prop :=
  TracedLogs cfg s ∧ CarriedKept cfg s

theorem TracedKept.same {cfg : PipelineConfig} {s t : PipelineState} (h : TracedKept cfg s)
    (emitted : t.emitted = s.emitted) (notices : t.notices = s.notices)
    (polled : t.polled = s.polled) (carried : t.carried = s.carried) : TracedKept cfg t :=
  ⟨h.1.same emitted, h.2.same emitted notices polled carried⟩

theorem TracedKept.withNotices {cfg : PipelineConfig} {s : PipelineState} (h : TracedKept cfg s) (key : Key)
    (change : List NoticeRow → List NoticeRow) : TracedKept cfg (s.withNotices cfg key change) :=
  ⟨h.1.same rfl, h.2.withNotices key change⟩

theorem TracedKept.handle {cfg : PipelineConfig} {s : PipelineState} (h : TracedKept cfg s) (env : PipelineEnv)
    (event : QueueEvent) : TracedKept cfg (handle cfg env s event) :=
  ⟨h.1.handle h.2.2.1 h.2.2.2 env event, h.2.handle env event⟩

theorem TracedKept.handleAll {cfg : PipelineConfig} (env : PipelineEnv) :
    ∀ (events : List QueueEvent) (s : PipelineState), TracedKept cfg s →
      TracedKept cfg (events.foldl (PipelineState.handle cfg env) s) := by
  intro events
  induction events with
  | nil => intro s h; exact h
  | cons event rest ih => intro s h; exact ih _ (h.handle env event)

theorem TracedKept.withQueue {cfg : PipelineConfig} {s : PipelineState} (h : TracedKept cfg s) (env : PipelineEnv)
    (q : QueueState) : TracedKept cfg (s.withQueue cfg env q) :=
  TracedKept.handleAll env _ _ (h.same rfl rfl rfl rfl)

theorem TracedKept.readNotices {cfg : PipelineConfig} {s : PipelineState} (h : TracedKept cfg s) (key : Key) :
    TracedKept cfg (s.readNotices cfg key) :=
  h.same rfl rfl rfl rfl

theorem TracedKept.tellCancel {cfg : PipelineConfig} {s : PipelineState} (h : TracedKept cfg s) (env : PipelineEnv)
    (key : Key) : TracedKept cfg (s.tellCancel cfg env key) := by
  unfold PipelineState.tellCancel
  dsimp only
  split
  · exact ((h.withQueue env _).withNotices key _).readNotices key
  · exact h.withQueue env _

theorem TracedKept.cancelTask {cfg : PipelineConfig} {s : PipelineState} (h : TracedKept cfg s) (env : PipelineEnv)
    (key : Key) (reason : String) : TracedKept cfg (s.cancelTask cfg env key reason cause).1 :=
  cancelTask_induct (TracedKept cfg ·) h fun c =>
    TracedKept.tellCancel (s := { s with cancels := c }) (h.same rfl rfl rfl rfl) env key

theorem TracedKept.cancelEach {cfg : PipelineConfig} (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), TracedKept cfg s →
      TracedKept cfg (keys.foldl (PipelineState.cancelOne cfg env) s) := by
  intro keys
  induction keys with
  | nil => intro s h; exact h
  | cons key rest ih => intro s h; exact ih _ (h.cancelTask env key unawaitedReason)

theorem TracedKept.drive {cfg : PipelineConfig} {s : PipelineState} (h : TracedKept cfg s) (env : PipelineEnv)
    (driver : FlowDriverState) (made : List Task) : TracedKept cfg (s.drive cfg env driver made) := by
  unfold PipelineState.drive
  dsimp only
  exact TracedKept.cancelEach env _ _
    ((h.same (t := s.withDriver cfg env driver) rfl rfl rfl rfl).withQueue env _)

theorem TracedKept.taskCall {cfg : PipelineConfig} {s : PipelineState} (h : TracedKept cfg s) (env : PipelineEnv)
    (call : Option FlowCallPath) (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key) (params : String) :
    TracedKept cfg (s.taskCall cfg env call decl unit asked after params) := by
  unfold PipelineState.taskCall
  split
  · exact h.same rfl rfl rfl rfl
  · exact (h.same (t := { s with graph := (s.graphCall call decl unit asked after params).1, made := env.task :: s.made }) rfl rfl rfl rfl).drive
      env _ _

theorem TracedKept.notify {cfg : PipelineConfig} {s : PipelineState} (h : TracedKept cfg s) (key : Key)
    (id : Option String) (text : String) : TracedKept cfg (s.notify cfg key id text) := by
  rcases notify_cases cfg s key id text with is | is <;> rw [is]
  · obtain ⟨e, p, c, n⟩ := readNotices_fields { s with notes := (s.notify cfg key id text).notes } cfg key
    exact h.same e n p c
  · obtain ⟨e, p, c, n⟩ := readNotices_fields { s.withNotices cfg key (fun log =>
        (Notices.notify (s.noticeLife cfg key) id text (cfg.maxNotices key) (cfg.maxLength key) log).1) with
        notes := (s.notify cfg key id text).notes } cfg key
    exact (h.withNotices key _).same e n p c

theorem poll_emitted (cfg : PipelineConfig) (s : PipelineState) (key : Key) : (s.poll cfg key).emitted = s.emitted := by
  unfold PipelineState.poll
  split
  · rfl
  · split <;> rfl

theorem TracedKept.poll {cfg : PipelineConfig} {s : PipelineState} (h : TracedKept cfg s) (key : Key) :
    TracedKept cfg (s.poll cfg key) :=
  ⟨h.1.same (poll_emitted cfg s key), h.2.poll key⟩

theorem TracedKept.emit {cfg : PipelineConfig} {s : PipelineState} (h : TracedKept cfg s) (key : Key)
    (attempt : Nat) (session : String) :
    TracedKept cfg (s.withEmitted cfg key fun log => (Emitted.emit (cfg.maxEmitted key) attempt session log).1) :=
  ⟨h.1.withEmitted h.2.2.2 key _ (Emitted.emit_prefix _ attempt session) ((h.1 key).emit _ attempt session),
    h.2.emit key attempt session⟩

theorem TracedKept.question {cfg : PipelineConfig} {s : PipelineState} (h : TracedKept cfg s) (key : Key)
    (attempt : Nat) (session : String) (same : Nat → Bool) :
    TracedKept cfg (s.withEmitted cfg key fun log => (Emitted.ask (cfg.maxAsks key) attempt session same log).1) :=
  ⟨h.1.withEmitted h.2.2.2 key _ (Emitted.ask_prefix _ attempt session same) ((h.1 key).ask _ attempt session same),
    h.2.question key attempt session same⟩

theorem tracedKept_asksKeep (cfg : PipelineConfig) : AsksKeep cfg (TracedKept cfg) :=
  ⟨fun _ _ _ h => h.same rfl rfl rfl rfl, fun _ key _ _ _ h => h.withNotices key _,
    wakeAnswered_of fun _ _ _ h => h.same rfl rfl rfl rfl⟩

/-- In every state a run reaches, across invocations, each key's emitted rows log is traced, with what
the run carried kept. -/
theorem Reachable.tracedKept {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) : TracedKept cfg s := by
  induction h with
  | start =>
    refine ⟨fun key => ?_, Reachable.start.carriedKept⟩
    intro _ _ _ _ _ mem
    have empty : (PipelineState.initial cfg).emittedOf cfg key = [] := rfl
    rw [empty] at mem
    cases mem
  | called env call decl unit asked after params _ _ _ _ ih => exact ih.taskCall env call decl unit asked after params
  | refused env call decl unit asked after params _ _ _ ih => exact ih.taskCall env call decl unit asked after params
  | createTop env _ ih => exact ih.drive env _ _
  | create env _ _ _ ih => exact ih.drive env _ _
  | wait env _ _ _ _ ih => exact ih.drive env _ _
  | give env _ ih => exact ih.drive env _ _
  | cancelled env _ _ ih => exact ih.drive env _ _
  | ended env _ _ _ ih => exact ih.drive env _ _
  | closeStuck env _ _ ih => exact ih.drive env _ _
  | endStuck env _ _ ih => exact ih.drive env _ _
  | cancelRest env _ ih => exact ih.drive env _ _
  | closeRest env _ ih => exact ih.drive env _ _
  | iterate env _ _ _ _ ih => exact ih.drive env _ _
  | nextRow env _ _ _ ih => exact ih.drive env _ _
  | closeRows env _ _ ih => exact ih.drive env _ _
  | arrivals env _ _ _ _ ih => exact ih.drive env _ _
  | addSource env _ _ _ _ ih => exact ih.drive env _ _
  | nextArrival env _ _ _ ih => exact ih.drive env _ _
  | closeArrivals env _ _ ih => exact ih.drive env _ _
  | started env _ _ _ ih => exact ih.drive env _ _
  | pass env _ ih => exact ih.withQueue env _
  | done env _ _ _ _ _ _ _ _ _ _ ih => exact ih.withQueue env _
  | giveUp env _ ih => exact ih.withQueue env _
  | take key session point _ _ _ ih => exact ih.withNotices key _
  | ask key session _ _ _ ih => exact ih.withNotices key _
  | emit key attempt session _ _ _ ih => exact ih.emit key attempt session
  | poll key _ _ _ ih => exact ih.poll key
  | personNotice key text _ ih => exact ih.withNotices key _
  | notify key id text _ ih => exact ih.notify key id text
  | reserve _ _ _ _ ih => exact ih.same rfl rfl rfl rfl
  | stop _ ih => exact ih.same rfl rfl rfl rfl
  | settle _ _ _ _ ih => exact ih.same rfl rfl rfl rfl
  | question key attempt session same _ _ _ ih => exact ih.question key attempt session same
  | pollAsk key written reached _ _ ih => exact (tracedKept_asksKeep cfg).pollAsk ih.2.2.2 ih key written
  | handAnswer key session life number _ _ _ ih => exact ih.withNotices key _
  | answer key number text reached ih => exact (tracedKept_asksKeep cfg).answer ih.2.2.2 ih key number text
  | closeAsked env ready now lost reached ih => exact (tracedKept_asksKeep cfg).closeAsked ih.2.2.2 ih env ready now lost
  | iterateAsks env _ _ _ _ ih => exact ih.drive env _ _
  | nextAsk env _ _ _ ih => exact ih.drive env _ _
  | closeAsks env _ _ ih => exact ih.drive env _ _
  | awaitOutcome env _ _ _ _ _ _ ih => exact ih.drive env _ _
  | @deadline _ _ s env call seconds inside _ ih =>
    rcases deadline_cases cfg env s call seconds inside with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih
    · exact ih.drive env _ _
  | clock env _ ih => exact ih.drive env _ _
  | attach env _ ih => exact ih.drive env _ _
  | dueRecorded env _ ih => exact ih.drive env _ _
  | readNotices key _ ih => exact ih.readNotices key
  | cancelTask env key reason _ _ ih => exact ih.cancelTask env key reason
  | @resume _ _ s taken env appending prior written cuts ih =>
    refine ⟨fun key => ?_, (Reachable.resume env appending prior written cuts).carriedKept⟩
    obtain ⟨_, emittedOnce, _, emittedValid, _⟩ := cuts
    have cutTraced : Emitted.Traced (s.emittedOf cfg key ++ cutRow cfg.emittedFormat env.emittedCut key) := by
      rcases cutRow_cases cfg.emittedFormat env.emittedCut key with none | ⟨row, one⟩
      · rw [none, List.append_nil]; exact ih.1 key
      · rw [one]
        obtain ⟨written', held, whole⟩ := cutRow_of one
        rcases emittedValid key row written' held whole with ⟨_, fingerprint, is⟩ | ⟨_, _, attempt, session, is⟩ | ⟨_, is⟩
          | ⟨_, _, attempt, session, same, is⟩
        · rw [is]; exact (ih.1 key).begin fingerprint
        · rw [is]; exact (ih.1 key).emit _ attempt session
        · rw [is]; exact (ih.1 key).finish
        · rw [is]; exact (ih.1 key).ask _ attempt session same
    rw [resume_emittedOf cfg env appending s key (ih.2.2.2.2 key) emittedOnce]
    split
    · exact cutTraced.finish
    · exact cutTraced

/-- In every state a run reaches, each key's emitted rows log is traced. -/
theorem Reachable.traced {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) : TracedLogs cfg s :=
  h.tracedKept.1

/-- Every row of a life of a key, in every state a run reaches, is the row of that number, attempt and
session of a life no later than it, where a session emitted it, and both lives began with one
fingerprint, which the `began` row of each holds. -/
theorem Reachable.rows_origin {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) {key : Key} {life i a : Nat} {session : String}
    (held : (i, a, session) ∈ Emitted.rowsOf life (s.emittedOf cfg key)) :
    ∃ life', life' ≤ life ∧ EmittedRow.emitted life' i a session none ∈ s.emittedOf cfg key
      ∧ ∃ f, Emitted.fingerprintOf life' (s.emittedOf cfg key) = some f
        ∧ Emitted.fingerprintOf life (s.emittedOf cfg key) = some f :=
  (h.emittedReach key).traced_origin (h.traced key) held

/-- A resume reuses rows that sessions emitted under the fingerprint its row records. For a
`finished` event of a `skipped` result in the queue's log of an invocation, of the task of key `k`,
when the ids `uuid4` made in each invocation do not collide, the key's row in the invocation's
`lastRows` is one the journal read as the invocation began; when the run did not record the task's
cancel, the resume judged the task by the fingerprint the row records (of a task whose cancel the
run recorded, the resume gives the task from its record and compares no fingerprint,
`cancelReplays`); and, whether the run recorded its cancel or not, when the row names a life `L` of
the key's emitted rows: every row of `L` in the key's log, the rows a carry copied into it among
them, is the row of that number, attempt and session of a life `L' ≤ L` where a session emitted it
(it names no life it came from), and `L'` and `L` began with the fingerprint the row records
(`Invocations.journalLives`, `Reachable.rows_origin`). So every row the flow code is given of the
skipped task, the rows of the recorded life of a task given as cancelled among them, was emitted by
a session of the task under the fingerprint its row records. -/
theorem Invocations.skipped_reuses_carried {cfg : PipelineConfig}
    {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState}
    (chain : Invocations cfg done began) (apart : ∀ inv ∈ done, (inv.2.1.map (·.id)).Nodup)
    {ids : List Task} {s : PipelineState} (h : Reachable cfg began ids s)
    (here : (ids.map (·.id)).Nodup) {result : TaskResult}
    (finished : QueueEvent.finished result ∈ s.queue.log) (skipped : result.stop = Stop.skipped) :
    ∃ row, s.lastRows.find? (·.key == result.task.key) = some row ∧ row ∈ journalRows cfg.format began.journal
      ∧ (s.cancelReplays cfg result.task.key = false →
          ∃ env judgedTask, judged (s.resumeEnv cfg env) s.lastRows row result.task = some (judgedTask, row.fingerprint))
      ∧ ∀ life, row.emittedLife = some life →
        ∀ i a session, (i, a, session) ∈ Emitted.rowsOf life (s.emittedOf cfg result.task.key) →
          ∃ life', life' ≤ life ∧ EmittedRow.emitted life' i a session none ∈ s.emittedOf cfg result.task.key
            ∧ Emitted.fingerprintOf life' (s.emittedOf cfg result.task.key) = some row.fingerprint
            ∧ Emitted.fingerprintOf life (s.emittedOf cfg result.task.key) = some row.fingerprint := by
  obtain ⟨row, found, held, _, _, _, judgedOr, _⟩ := chain.skipped_reuses apart h here finished skipped
  refine ⟨row, found, held, fun uncancelled => ?_, fun life names i a session rows => ?_⟩
  · obtain ⟨env, judgedTask, fingerprint, _, judgedIs, rowIs, _⟩ := judgedOr.resolve_right fun ⟨replays, _⟩ => by
      rw [uncancelled] at replays; cases replays
    exact ⟨env, judgedTask, by rw [rowIs]; exact judgedIs⟩
  obtain ⟨life', le, emitted, f, f', fL⟩ := h.rows_origin rows
  have rowKey : row.key = result.task.key := by simpa using List.find?_some found
  have atBegin := chain.journalLives apart row ((journalRows_endLine_prefix cfg.format began.journal).subset held)
    life names
  rw [rowKey] at atBegin
  obtain ⟨added, grown, _⟩ := h.since.grows result.task.key
  have now := Emitted.fingerprintOf_kept added atBegin
  rw [← grown, fL] at now
  cases now
  exact ⟨life', le, emitted, f', fL⟩

end PipelineState

/--
info: 'Contraagent.PipelineState.Invocations.skipped_reuses_carried' depends on axioms: [propext,
 Classical.choice,
 Quot.sound]
-/
#guard_msgs in
#print axioms PipelineState.Invocations.skipped_reuses_carried

end Contraagent
