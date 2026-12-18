import Contraagent.Pipeline.Pipeline.Results
import Contraagent.Runs.Cancels.Once

/-!
# The result of a cancelled task is the cancel

The run cancels a task by appending the cancel's row to the cancels log before it tells the queue
(`cancelTask`), and only while the driver holds no result of the task: a cancel that comes after
the result is late, and changes nothing. As the queue reports a task's end, the run gives the driver
the result with the reason the cancels log records of its key (`withCancel`), whatever the queue
reported. So every result of a key that the driver keeps or gave to the flow code carries the reason
the log records of the key, none when it records none (`Reasons.reasons`): a cancel wins over a result
it raced, an ok result of an attempt that ended as the cancel came included. The log holds one row of
a key at most (`Reasons.once`), and its last line is ended (`Reasons.ended`).

The theorems assume of the outside what the run's other theorems do: the ids `uuid4` made in the
current invocation do not collide, so the driver's results are the tasks' own (`Wired.own`).
-/

namespace Contraagent

variable {cause : CancelCause}

namespace PipelineState

/-! ## What leaves the cancels log as it was -/

theorem cancelOf_same {cfg : PipelineConfig} {s t : PipelineState} (cancels : t.cancels = s.cancels) (key : Key) :
    t.cancelOf cfg key = s.cancelOf cfg key := by
  simp [cancelOf, cancelsOf, cancelRows, cancels]

theorem handle_cancels (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (event : QueueEvent) :
    (handle cfg env s event).cancels = s.cancels := by
  cases event with
  | start task attempt running slots =>
    simp only [handle]
    split <;> (try split) <;> rfl
  | asked task number =>
    show (s.wakeAnswered cfg task.key number).cancels = _
    rw [wakeAnswered_shape]
  | _ => rfl

theorem handleAll_cancels (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (events : List QueueEvent) (s : PipelineState), (events.foldl (handle cfg env) s).cancels = s.cancels := by
  intro events
  induction events with
  | nil => intro s; rfl
  | cons event rest ih => intro s; exact (ih _).trans (handle_cancels cfg env s event)

theorem withQueue_cancels (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (q : QueueState) :
    (s.withQueue cfg env q).cancels = s.cancels :=
  handleAll_cancels cfg env _ _

theorem tellCancel_cancels (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) :
    (s.tellCancel cfg env key).cancels = s.cancels := by
  unfold tellCancel
  dsimp only
  split
  · exact withQueue_cancels cfg env _ _
  · exact withQueue_cancels cfg env _ _

/-- A cancel leaves the cancels log as it was, or appends the cancel's row: when the driver holds no
result of the task, the log has no row of its key, and the append does not fail. -/
theorem cancelTask_cancels (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) (reason : String) :
    (s.cancelTask cfg env key reason cause).1.cancels = s.cancels
      ∨ ((s.cancelTask cfg env key reason cause).1.cancels = s.cancels.add cfg key reason cause
        ∧ s.resultHeld key = false ∧ s.cancelOf cfg key = none ∧ s.stopping = false ∧ env.cancelFails key = false) := by
  unfold cancelTask
  split
  · exact Or.inl (tellCancel_cancels cfg env s key)
  split
  · exact Or.inl rfl
  split
  · exact Or.inl rfl
  split
  · exact Or.inl rfl
  · rename_i recorded held stopping fails
    refine Or.inr ⟨tellCancel_cancels cfg env _ key, by simp [late] at held; exact held.1, by simpa using recorded,
      by simpa using stopping, by simpa using fails⟩

/-! ## What holds of the cancels -/

/-- The cancels log has its last line ended, the rows it held as the invocation began are among its
rows, and the rows in force hold one row of a key at most. -/
structure CancelsOk (cfg : PipelineConfig) (s : PipelineState) : Prop where
  ended : s.cancels.log.tail = []
  within : s.cancels.began ≤ (s.cancelRows cfg).length
  once : ((s.cancelsOf cfg).map (·.key)).Nodup

theorem CancelsOk.same {cfg : PipelineConfig} {s t : PipelineState} (h : CancelsOk cfg s) (cancels : t.cancels = s.cancels) :
    CancelsOk cfg t :=
  ⟨by rw [cancels]; exact h.ended, by simpa [cancelRows, cancels] using h.within,
    by simpa [cancelsOf, cancelRows, cancels] using h.once⟩

/-- The rows of the cancels log after a cancel's row is added to it: the rows a reader read, with the
row when no row in force had its key (`Cancels.add`). -/
theorem cancelRows_add {cfg : PipelineConfig} {s : PipelineState} (ended : s.cancels.log.tail = []) (key : Key)
    (reason : String) (cause : CancelCause) :
    ({ s with cancels := s.cancels.add cfg key reason cause } : PipelineState).cancelRows cfg
      = Cancels.add s.cancels.began key reason cause (s.cancelRows cfg) :=
  Log.changeRows_rows cfg.cancelFormat s.cancels.log ended _ (Cancels.add_grows _ _ _ _ _)

theorem cancelsOf_add {cfg : PipelineConfig} {s : PipelineState} (ended : s.cancels.log.tail = []) (key : Key)
    (reason : String) (cause : CancelCause) :
    ({ s with cancels := s.cancels.add cfg key reason cause } : PipelineState).cancelsOf cfg
      = Cancels.inForce s.cancels.began (Cancels.add s.cancels.began key reason cause (s.cancelRows cfg)) := by
  show Cancels.inForce s.cancels.began _ = _
  rw [cancelRows_add ended]

theorem CancelsOk.cancelTask {cfg : PipelineConfig} {s : PipelineState} (h : CancelsOk cfg s) (env : PipelineEnv)
    (key : Key) (reason : String) : CancelsOk cfg (s.cancelTask cfg env key reason cause).1 := by
  rcases cancelTask_cancels cfg env s key reason with same | ⟨added, _⟩
  · exact h.same same
  · have rows : (s.cancelTask cfg env key reason cause).1.cancelRows cfg
        = Cancels.add s.cancels.began key reason cause (s.cancelRows cfg) := by
      unfold cancelRows; rw [added]; exact cancelRows_add h.ended key reason cause
    refine ⟨by rw [added]; exact Log.changeRows_ended cfg.cancelFormat s.cancels.log h.ended _, ?_, ?_⟩
    · rw [rows, show (s.cancelTask cfg env key reason cause).1.cancels.began = s.cancels.began by rw [added]; rfl]
      exact Cancels.add_length h.within key reason cause
    · unfold cancelsOf
      rw [rows, show (s.cancelTask cfg env key reason cause).1.cancels.began = s.cancels.began by rw [added]; rfl]
      exact Cancels.add_once h.within h.once key reason cause

theorem CancelsOk.cancelEach {cfg : PipelineConfig} (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), CancelsOk cfg s → CancelsOk cfg (keys.foldl (PipelineState.cancelOne cfg env) s) := by
  intro keys
  induction keys with
  | nil => intro s h; exact h
  | cons key rest ih => intro s h; exact ih _ (h.cancelTask env key unawaitedReason)

theorem CancelsOk.drive {cfg : PipelineConfig} {s : PipelineState} (h : CancelsOk cfg s) (env : PipelineEnv)
    (driver : FlowDriverState) (made : List Task) : CancelsOk cfg (s.drive cfg env driver made) := by
  unfold PipelineState.drive
  dsimp only
  exact CancelsOk.cancelEach env _ _ ((h.same (t := s.withDriver cfg env driver) rfl).same (withQueue_cancels cfg env _ _))

theorem CancelsOk.taskCall {cfg : PipelineConfig} {s : PipelineState} (h : CancelsOk cfg s) (env : PipelineEnv)
    (call : Option FlowCallPath) (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key) (params : String) :
    CancelsOk cfg (s.taskCall cfg env call decl unit asked after params) := by
  unfold PipelineState.taskCall
  split
  · exact h.same rfl
  · exact (h.same (t := { s with graph := (s.graphCall call decl unit asked after params).1, made := env.task :: s.made }) rfl).drive env _ _

theorem poll_cancels {cfg : PipelineConfig} (s : PipelineState) (key : Key) : (s.poll cfg key).cancels = s.cancels := by
  unfold PipelineState.poll
  split
  · rfl
  · split <;> rfl

theorem notify_cancels (cfg : PipelineConfig) (s : PipelineState) (key : Key) (id : Option String) (text : String) :
    (s.notify cfg key id text).cancels = s.cancels := by
  rcases notify_cases cfg s key id text with is | is <;> rw [is] <;> rfl

/-- As an invocation begins, the cancels log is as the one before left it, and the rows in force are
flow code's, which were in force in the one before: the log stays as `CancelsOk` says. -/
theorem CancelsOk.resume {cfg : PipelineConfig} {s : PipelineState} (h : CancelsOk cfg s) (env : PipelineEnv)
    (appending : Option TaskResult) {taken : Bool} : CancelsOk cfg (s.resume cfg env appending taken) := by
  refine ⟨h.ended, Nat.le_refl _, ?_⟩
  show ((Cancels.inForce (s.cancelRows cfg).length (s.cancelRows cfg)).map (·.key)).Nodup
  rw [Cancels.inForce_length]
  exact h.once.sublist ((Cancels.kept_sublist_inForce s.cancels.began _).map _)

/-- In every state a run reaches, the cancels log has its last line ended and the rows in force hold
one row of a key at most: a cancel appends a row only for a key no row in force has. -/
theorem Reachable.cancelsOk {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) : CancelsOk cfg s := by
  induction h with
  | start => exact ⟨rfl, Nat.zero_le _, by simp [cancelsOf, cancelRows, Cancels.inForce, Cancels.kept, initial, Log.rows, Log.read]⟩
  | called env call decl unit asked after params _ _ _ _ ih => exact ih.taskCall env call decl unit asked after params
  | refused env call decl unit asked after params _ _ _ ih => exact ih.taskCall env call decl unit asked after params
  | pass env _ ih => exact ih.same (withQueue_cancels cfg env _ _)
  | done env id outcome waitS _ _ _ _ _ _ _ ih => exact ih.same (withQueue_cancels cfg env _ _)
  | giveUp env _ ih => exact ih.same (withQueue_cancels cfg env _ _)
  | take _ _ _ _ _ _ ih => exact ih.same rfl
  | ask _ _ _ _ _ ih => exact ih.same rfl
  | emit _ _ _ _ _ _ ih => exact ih.same rfl
  | @poll _ _ s key _ _ _ ih => exact ih.same (poll_cancels s key)
  | reserve _ _ _ _ ih => exact ih.same rfl
  | stop _ ih => exact ih.same rfl
  | settle _ _ _ _ ih => exact ih.same rfl
  | personNotice _ _ _ ih => exact ih.same rfl
  | @notify _ _ s key id text _ ih => exact ih.same (notify_cancels cfg s key id text)
  | question _ _ _ _ _ _ _ ih => exact ih.same rfl
  | @pollAsk _ _ s key written _ _ _ ih => exact ih.same (by rw [(pollAsk_step cfg s key written).shape])
  | handAnswer _ _ _ _ _ _ _ ih => exact ih.same rfl
  | @answer _ _ s key number text _ ih => exact ih.same (by rw [(answer_step cfg s key number text).shape])
  | @closeAsked _ _ s env ready now lost _ ih => exact ih.same (by rw [(closeAsked_step cfg s env ready now lost).shape])
  | readNotices _ _ ih => exact ih.same rfl
  | cancelTask env key reason _ _ ih => exact ih.cancelTask env key reason
  | resume env appending _ _ _ ih => exact ih.resume env appending
  | @deadline _ _ s env call seconds inside _ ih =>
    rcases deadline_cases cfg env s call seconds inside with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih
    · exact ih.drive _ _ _
  | _ => rename_i ih; exact ih.drive _ _ _

/-- Every result of a key the driver keeps or gave carries the reason the cancels log records of the
key, none when it records none. -/
def Reasons (cfg : PipelineConfig) (s : PipelineState) : Prop :=
  ∀ key, ∀ r ∈ s.driver.resultsOf key, r.reason = s.cancelOf cfg key

/-- A state with the cancels log of `s` and none but results of `s`. -/
theorem Reasons.sub {cfg : PipelineConfig} {s t : PipelineState} (h : Reasons cfg s) (cancels : t.cancels = s.cancels)
    (sub : ∀ key r, r ∈ t.driver.resultsOf key → r ∈ s.driver.resultsOf key) : Reasons cfg t := by
  intro key r held
  rw [cancelOf_same cancels]
  exact h key r (sub key r held)

theorem Reasons.same {cfg : PipelineConfig} {s t : PipelineState} (h : Reasons cfg s) (cancels : t.cancels = s.cancels)
    (driver : t.driver = s.driver) : Reasons cfg t :=
  h.sub cancels fun _ _ held => by rw [driver] at held; exact held

theorem resultOf_reason {cfg : PipelineConfig} (s : PipelineState) (env : PipelineEnv) (result : TaskResult) :
    (s.resultOf cfg env result).reason = none := by
  unfold resultOf
  split <;> rfl

theorem withCancel_reason {cfg : PipelineConfig} (s : PipelineState) {result : FlowResult} (none_ : result.reason = none) :
    (s.withCancel cfg result).reason = s.cancelOf cfg result.key := by
  unfold withCancel
  split
  · rename_i reason found; rw [found]
  · rename_i found; rw [found, none_]

/-- Of a result that carries no reason, the result the run gives the driver carries the one the cancels
log records of its key. -/
theorem withCancel_eq {cfg : PipelineConfig} (s : PipelineState) {result : FlowResult} (none_ : result.reason = none) :
    s.withCancel cfg result = { result with reason := s.cancelOf cfg result.key } := by
  unfold withCancel
  split
  · rename_i reason found; rw [found]
  · rename_i found; rw [found]; cases result; simp only at none_ ⊢; rw [none_]

theorem decidedOnly_resultsOf {s t : FlowDriverState} (only : FlowDriverState.DecidedOnly s t) (key : Key) :
    t.resultsOf key = s.resultsOf key := by
  rw [only]; rfl

theorem Reasons.handle {cfg : PipelineConfig} {s : PipelineState} (h : Reasons cfg s) (env : PipelineEnv)
    (event : QueueEvent) : Reasons cfg (handle cfg env s event) := by
  have cancels := handle_cancels cfg env s event
  obtain ⟨_, _, _, how⟩ := handle_parts cfg env s event
  rcases how with ⟨result, _, driver⟩ | ⟨_, only⟩
  · intro key r held
    rw [cancelOf_same cancels]
    rw [driver, FlowDriverState.followUp_resultsOf] at held
    rcases held with old | ⟨rfl, its⟩
    · exact h key r old
    · rw [withCancel_reason s (resultOf_reason s env result), ← its, withCancel_key]
  · exact h.sub cancels fun key r held => by rw [decidedOnly_resultsOf only] at held; exact held

theorem Reasons.handleAll {cfg : PipelineConfig} (env : PipelineEnv) :
    ∀ (events : List QueueEvent) (s : PipelineState), Reasons cfg s →
      Reasons cfg (events.foldl (PipelineState.handle cfg env) s) := by
  intro events
  induction events with
  | nil => intro s h; exact h
  | cons event rest ih => intro s h; exact ih _ (h.handle env event)

theorem Reasons.withQueue {cfg : PipelineConfig} {s : PipelineState} (h : Reasons cfg s) (env : PipelineEnv)
    (q : QueueState) : Reasons cfg (s.withQueue cfg env q) :=
  Reasons.handleAll env _ _ (h.same (t := { s with queue := q }) rfl rfl)

theorem Reasons.readNotices {cfg : PipelineConfig} {s : PipelineState} (h : Reasons cfg s) (key : Key) :
    Reasons cfg (s.readNotices cfg key) :=
  h.sub rfl fun other r held => by
    unfold PipelineState.readNotices at held
    rw [decidedOnly_resultsOf (FlowDriverState.decided_only _ _ _)] at held
    exact held

theorem Reasons.tellCancel {cfg : PipelineConfig} {s : PipelineState} (h : Reasons cfg s) (env : PipelineEnv)
    (key : Key) : Reasons cfg (s.tellCancel cfg env key) := by
  unfold PipelineState.tellCancel
  dsimp only
  have queued := h.withQueue env (cancel (s.queueEnv cfg env) s.queue key).1
  split
  · exact (queued.same (t := (s.withQueue cfg env _).withNotices cfg key Notices.close) rfl rfl).readNotices key
  · exact queued

/-- The run cancels a task: nothing changes, or the queue is told, after the cancel's row when the
log had none, which the run appends only while the driver holds no result of the task. -/
theorem Reasons.cancelTask {cfg : PipelineConfig} {s : PipelineState} (h : Reasons cfg s) (log : CancelsOk cfg s)
    (env : PipelineEnv) (key : Key) (reason : String) : Reasons cfg (s.cancelTask cfg env key reason cause).1 := by
  unfold PipelineState.cancelTask
  split
  · exact h.tellCancel env key
  split
  · exact h
  split
  · exact h
  split
  · exact h
  rename_i recorded held _ _
  have heldFalse : s.resultHeld key = false := by simp [late] at held; exact held.1
  have none_ : s.cancelOf cfg key = none := by simpa using recorded
  have rows := cancelsOf_add (s := s) (cfg := cfg) log.ended key reason cause
  refine Reasons.tellCancel (fun other r held => ?_) env key
  · have inS : r ∈ s.driver.resultsOf other := held
    show r.reason = Cancels.reasonOf (({ s with cancels := s.cancels.add cfg key reason cause }
      : PipelineState).cancelsOf cfg) other
    rw [rows]
    by_cases same : other = key
    · subst same
      exfalso
      have mem := FlowDriverState.mem_resultsOf.mp inS
      have : s.resultHeld other = true := by
        unfold resultHeld
        rw [List.any_eq_true]
        refine ⟨r, ?_, by simp [mem.2]⟩
        rcases mem.1 with inResults | inReplayed | inDone
        · exact List.mem_append_left _ (List.mem_append_left _ inResults)
        · exact List.mem_append_left _ (List.mem_append_right _ inReplayed)
        · exact List.mem_append_right _ inDone
      rw [heldFalse] at this
      cases this
    · rw [Cancels.reasonOf_add_other log.within _ _ _ _ same]
      exact h other r inS

theorem Reasons.cancelEach {cfg : PipelineConfig} (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), Reasons cfg s → CancelsOk cfg s →
      Reasons cfg (keys.foldl (PipelineState.cancelOne cfg env) s) := by
  intro keys
  induction keys with
  | nil => intro s h _; exact h
  | cons key rest ih =>
    intro s h log
    exact ih _ (h.cancelTask log env key unawaitedReason) (log.cancelTask env key unawaitedReason)

/-- A call of the driver that gives none but results it held, with what the run gives the queue of it. -/
theorem Reasons.drive {cfg : PipelineConfig} {s : PipelineState} (h : Reasons cfg s) (log : CancelsOk cfg s)
    (env : PipelineEnv) {driver : FlowDriverState} (sub : ∀ key r, r ∈ driver.resultsOf key → r ∈ s.driver.resultsOf key)
    (made : List Task) : Reasons cfg (s.drive cfg env driver made) := by
  unfold PipelineState.drive
  dsimp only
  exact Reasons.cancelEach env _ _ ((h.sub (t := s.withDriver cfg env driver) rfl sub).withQueue env _)
    ((log.same (t := s.withDriver cfg env driver) rfl).same (withQueue_cancels cfg env _ _))

theorem sameRows_sub {s t : FlowDriverState} (same : FlowDriverState.SameRows s t) :
    ∀ key r, r ∈ t.resultsOf key → r ∈ s.resultsOf key := fun key r held => by
  rw [same.resultsOf key] at held; exact held

theorem Reasons.taskCall {cfg : PipelineConfig} {s : PipelineState} (h : Reasons cfg s) (log : CancelsOk cfg s) (env : PipelineEnv)
    (call : Option FlowCallPath) (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key) (params : String) :
    Reasons cfg (s.taskCall cfg env call decl unit asked after params) := by
  unfold PipelineState.taskCall
  split
  · exact h.same rfl rfl
  · exact (h.same (t := { s with graph := (s.graphCall call decl unit asked after params).1, made := env.task :: s.made }) rfl rfl).drive (log.same rfl) env
      (sameRows_sub (FlowDriverState.add_frame _ _ _ _).toSameRows) _

theorem Reasons.asksStep {cfg : PipelineConfig} {s t : PipelineState} (h : Reasons cfg s) (step : AsksStep s t) :
    Reasons cfg t := by
  rw [step.shape]
  exact h.sub rfl fun _ _ held => held

/-- In every state a run reaches, when the ids `uuid4` made in the current invocation do not collide,
every result of a key the driver keeps or gave carries the reason the cancels log records of the key:
the result of a task the run cancelled is the cancel, whatever the queue reported, and the result of
any other task carries no reason. -/
theorem Reachable.reasons {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) : Reasons cfg s := by
  revert apart
  induction h with
  | start => intro _ key r held; simp [FlowDriverState.resultsOf, initial] at held
  | @called _ ids s env call decl unit asked after params node reached made decided ih =>
    intro apart
    exact (ih (List.nodup_cons.mp (by simpa using apart) |>.2)).taskCall reached.cancelsOk env call decl unit asked after params
  | refused env call decl unit asked after params _ reached _ ih =>
    intro apart; exact (ih apart).taskCall reached.cancelsOk env call decl unit asked after params
  | createTop env reached ih =>
    intro apart; exact (ih apart).drive reached.cancelsOk env (sameRows_sub (FlowDriverState.create_frame _ _).toSameRows) _
  | create env up reached _ ih =>
    intro apart; exact (ih apart).drive reached.cancelsOk env (sameRows_sub (FlowDriverState.create_frame _ _).toSameRows) _
  | wait env call key reached _ ih =>
    intro apart; exact (ih apart).drive reached.cancelsOk env (sameRows_sub (FlowDriverState.wait_frame _ _ _).toSameRows) _
  | give env reached ih =>
    intro apart
    exact (ih apart).drive reached.cancelsOk env
      (fun key r held => (FlowDriverState.give_resultsOf _ (reached.wired apart).own key).1 r held) _
  | cancelled env call reached ih =>
    intro apart; exact (ih apart).drive reached.cancelsOk env (sameRows_sub (FlowDriverState.cancelled_frame _ _).toSameRows) _
  | ended env call how reached ih =>
    intro apart; exact (ih apart).drive reached.cancelsOk env (sameRows_sub (FlowDriverState.ended_frame _ _ _).toSameRows) _
  | closeStuck env ready reached ih =>
    intro apart; exact (ih apart).drive reached.cancelsOk env (sameRows_sub (FlowDriverState.closeStuck_frame _ _).toSameRows) _
  | @attach _ _ s env reached ih =>
    intro apart
    exact (ih apart).drive reached.cancelsOk env
      (sameRows_sub (⟨rfl, rfl, rfl, rfl, rfl, rfl⟩ : FlowDriverState.SameRows s.driver s.driver.attach)) _
  | endStuck env ready reached ih =>
    intro apart; exact (ih apart).drive reached.cancelsOk env (sameRows_sub (FlowDriverState.endStuck_frame _ _).toSameRows) _
  | cancelRest env reached ih =>
    intro apart
    exact (ih apart).drive reached.cancelsOk env (driver := _)
      (sameRows_sub (s := _) (t := FlowDriverState.cancelRest _) ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩) _
  | closeRest env reached ih =>
    intro apart; exact (ih apart).drive reached.cancelsOk env (sameRows_sub (FlowDriverState.closeEach_frame _ _).toSameRows) _
  | iterate env call key reached _ ih =>
    intro apart; exact (ih apart).drive reached.cancelsOk env (sameRows_sub (FlowDriverState.iterate_frame _ _ _).1) _
  | nextRow env call id reached ih =>
    intro apart; exact (ih apart).drive reached.cancelsOk env (sameRows_sub (FlowDriverState.nextRow_frame _ _ _).toSameRows) _
  | closeRows env id reached ih =>
    intro apart; exact (ih apart).drive reached.cancelsOk env (sameRows_sub (FlowDriverState.closeRows_frame _ _).toSameRows) _
  | arrivals env call sources reached _ ih =>
    intro apart
    exact (ih apart).drive reached.cancelsOk env (sameRows_sub (FlowDriverState.arrivals_frame _ _ _ _ _).toSameRows) _
  | addSource env id source reached _ ih =>
    intro apart; exact (ih apart).drive reached.cancelsOk env (sameRows_sub (FlowDriverState.addSource_frame _ _ _).toSameRows) _
  | nextArrival env call id reached ih =>
    intro apart
    exact (ih apart).drive reached.cancelsOk env (sameRows_sub (FlowDriverState.nextArrival_frame _ _ _ _).toSameRows) _
  | closeArrivals env id reached ih =>
    intro apart; exact (ih apart).drive reached.cancelsOk env (sameRows_sub (FlowDriverState.closeArrivals_frame _ _).toSameRows) _
  | started env key reached _ ih =>
    intro apart; exact (ih apart).drive reached.cancelsOk env (sameRows_sub (FlowDriverState.started_frame _ _).toSameRows) _
  | pass env reached ih => intro apart; exact (ih apart).withQueue env _
  | done env id outcome waitS reached _ _ _ _ _ _ ih => intro apart; exact (ih apart).withQueue env _
  | giveUp env reached ih => intro apart; exact (ih apart).withQueue env _
  | take key session point reached _ _ ih => intro apart; exact (ih apart).same rfl rfl
  | ask key session reached _ _ ih => intro apart; exact (ih apart).same rfl rfl
  | emit key attempt session reached _ _ ih => intro apart; exact (ih apart).same rfl rfl
  | @poll _ _ s key reached _ _ ih =>
    intro apart
    have old := ih apart
    unfold PipelineState.poll
    split
    · exact old
    · split
      · exact old.sub rfl fun other r held => by rw [FlowDriverState.emitted_resultsOf] at held; exact held
      · exact old
  | reserve _ _ reached _ ih => intro apart; exact (ih apart).same rfl rfl
  | stop reached ih => intro apart; exact (ih apart).same rfl rfl
  | settle _ _ reached _ ih => intro apart; exact (ih apart).same rfl rfl
  | personNotice key text reached ih => intro apart; exact (ih apart).same rfl rfl
  | @notify _ _ s key id text reached ih =>
    intro apart
    have old := ih apart
    rcases notify_cases cfg s key id text with is | is <;> rw [is]
    · exact (old.same rfl rfl).readNotices key
    · exact (old.same rfl rfl).readNotices key
  | question key attempt session same reached _ _ ih => intro apart; exact (ih apart).same rfl rfl
  | @pollAsk _ _ s key written reached _ _ ih => intro apart; exact (ih apart).asksStep (pollAsk_step cfg s key written)
  | handAnswer key session life number reached _ _ ih => intro apart; exact (ih apart).same rfl rfl
  | @answer _ _ s key number text reached ih =>
    intro apart; exact (ih apart).asksStep (answer_step cfg s key number text)
  | @closeAsked _ _ s env ready now lost reached ih =>
    intro apart; exact (ih apart).asksStep (closeAsked_step cfg s env ready now lost)
  | iterateAsks env call key reached _ ih =>
    intro apart
    exact (ih apart).drive reached.cancelsOk env
      (sameRows_sub (FlowDriverState.AsksOnly.frame (FlowDriverState.iterateAsks_only _ _ _)).toSameRows) _
  | nextAsk env call id reached ih =>
    intro apart
    exact (ih apart).drive reached.cancelsOk env
      (sameRows_sub (FlowDriverState.AsksOnly.frame (FlowDriverState.nextAsk_only _ _ _)).toSameRows) _
  | closeAsks env id reached ih =>
    intro apart
    exact (ih apart).drive reached.cancelsOk env
      (sameRows_sub (FlowDriverState.AsksOnly.frame (FlowDriverState.closeAsks_only _ _)).toSameRows) _
  | awaitOutcome env call i note reached _ _ ih =>
    intro apart
    exact (ih apart).drive reached.cancelsOk env
      (sameRows_sub (FlowDriverState.OutcomesOnly.frame (FlowDriverState.awaitOutcome_only _ _ _ _ _)).toSameRows) _
  | @deadline _ _ s env call seconds inside reached ih =>
    intro apart
    rcases deadline_cases cfg env s call seconds inside with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih apart
    · exact (ih apart).drive reached.cancelsOk env
        (sameRows_sub (FlowDriverState.DeadlineOnly.frame (FlowDriverState.deadline_only _ _ _ _)).toSameRows) _
  | clock env reached ih =>
    intro apart
    exact (ih apart).drive reached.cancelsOk env
      (sameRows_sub (FlowDriverState.DecidedOnly.frame (FlowDriverState.due_only _ _ _)).toSameRows) _
  | dueRecorded env reached ih =>
    intro apart
    exact (ih apart).drive reached.cancelsOk env
      (sameRows_sub (FlowDriverState.DecidedOnly.frame (FlowDriverState.due_only _ _ _)).toSameRows) _
  | readNotices key reached ih => intro apart; exact (ih apart).readNotices key
  | cancelTask env key reason reached _ ih =>
    intro apart; exact (ih apart).cancelTask reached.cancelsOk env key reason
  | resume env appending reached _ _ _ =>
    intro _ key r held
    simp [PipelineState.resume, FlowDriverState.resultsOf] at held

end PipelineState

/-- info: 'Contraagent.PipelineState.Reachable.reasons' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.reasons

end Contraagent
