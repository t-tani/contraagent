import Contraagent.Pipeline.Pipeline.Steps
import Contraagent.Dispatch.Queue.Recorded

/-!
# The order of a task's run steps that flow code may rely on

`contraagent.testing` promises an order between the run steps of one task. This file proves the part
that joins a task's result to the attempt that made it: the `finished` of the attempt whose result flow
code gets comes before the `give` of that result (`ObservedRun.finished_before_give`), in the current
invocation. Two links make it, each an invariant over the steps of a run:

- Every result the flow driver keeps or gave is one the queue's log tells of as finished, with its key
  and its stop (`PipelineState.ResultsTraced`, `Reachable.results_traced`): the driver takes a result
  only as the run handles the queue's `finished` event (`handle`), which gives the result the queue's
  key and stop, and the queue's log only grows within an invocation.
- Every `result` event of the queue's log of the current invocation has its `finished` run step among
  the run steps of the invocation (`Observed.result_stepped`): the run notes `finished` as it handles
  the `result` event, appending the attempt's journal row (`handledSteps`).

Between them sits the queue's own order (`Contraagent.Reachable.finished_recorded`): of a result that
finished and is not a skip, a deferral or a refused duplicate, the log holds its `result` event.

The promise has the exceptions `contraagent.testing` states. A task a resume skips gives flow code a
result of the stop `skipped` with no `finished`; an attempt deferred before it launched has no
`finished`, and when flow code gets its result, the stop is `deferred`. Of a task the run cancelled
while it was queued, or that could not start (`launch_failed`), the `finished` has no `started` before
it; that part of the order, which joins a `finished` to its `started`, is not proved here.
-/

namespace Contraagent

namespace PipelineState

variable (cfg : PipelineConfig)

/-! ## A result the driver holds is one the queue finished -/

/-- Every result of a key the driver keeps or gave is one whose `finished` event the queue's log holds:
of a task of that key, with that stop. -/
def ResultsTraced (s : PipelineState) : Prop :=
  ∀ key, ∀ r ∈ s.driver.resultsOf key,
    ∃ result, QueueEvent.finished result ∈ s.queue.log ∧ result.task.key = key ∧ result.stop = r.stop

/-- A state whose log holds that of `s`, and whose driver holds none but results of `s`. -/
theorem ResultsTraced.sub {s t : PipelineState} (h : ResultsTraced s) (grew : ∀ e ∈ s.queue.log, e ∈ t.queue.log)
    (sub : ∀ key r, r ∈ t.driver.resultsOf key → r ∈ s.driver.resultsOf key) : ResultsTraced t := by
  intro key r held
  obtain ⟨result, told, its, stop⟩ := h key r (sub key r held)
  exact ⟨result, grew _ told, its, stop⟩

theorem ResultsTraced.same {s t : PipelineState} (h : ResultsTraced s) (log : t.queue.log = s.queue.log)
    (driver : t.driver = s.driver) : ResultsTraced t :=
  h.sub (fun _ mem => log ▸ mem) fun _ _ held => by rw [driver] at held; exact held

theorem ResultsTraced.handle {s : PipelineState} (h : ResultsTraced s) (env : PipelineEnv) (event : QueueEvent)
    (told : event ∈ s.queue.log) : ResultsTraced (PipelineState.handle cfg env s event) := by
  have log : (PipelineState.handle cfg env s event).queue.log = s.queue.log := (handle_parts cfg env s event).1.log
  obtain ⟨_, _, _, how⟩ := handle_parts cfg env s event
  rcases how with ⟨result, is, driver⟩ | ⟨_, only⟩
  · intro key r held
    rw [driver, FlowDriverState.followUp_resultsOf] at held
    rw [log]
    rcases held with old | ⟨rfl, its⟩
    · exact h key r old
    · refine ⟨result, is ▸ told, ?_, ?_⟩
      · rw [← its, withCancel_key, resultOf_key]
      · rw [withCancel_stop, resultOf_stop]
  · exact h.sub (fun _ mem => log ▸ mem) fun key r held => by rw [decidedOnly_resultsOf only] at held; exact held

theorem ResultsTraced.handleAll (env : PipelineEnv) :
    ∀ (events : List QueueEvent) (s : PipelineState), ResultsTraced s → (∀ e ∈ events, e ∈ s.queue.log) →
      ResultsTraced (events.foldl (PipelineState.handle cfg env) s) := by
  intro events
  induction events with
  | nil => intro s h _; exact h
  | cons event rest ih =>
    intro s h told
    refine ih _ (h.handle cfg env event (told event List.mem_cons_self)) fun e mem => ?_
    rw [(handle_parts cfg env s event).1.log]
    exact told e (List.mem_cons_of_mem _ mem)

/-- The run takes a queue whose log grew from that of the state. -/
theorem ResultsTraced.withQueue {s : PipelineState} (h : ResultsTraced s) (env : PipelineEnv) (q : QueueState)
    (grew : s.queue.log <:+ q.log) : ResultsTraced (s.withQueue cfg env q) := by
  have start : ResultsTraced ({ s with queue := q } : PipelineState) :=
    h.sub (fun _ mem => grew.subset mem) fun _ _ held => held
  refine ResultsTraced.handleAll cfg env _ _ start fun e mem => ?_
  show e ∈ q.log
  rw [addedEvents_suffix grew]
  exact List.mem_append_left _ (List.mem_reverse.2 mem)

theorem ResultsTraced.readNotices {s : PipelineState} (h : ResultsTraced s) (key : Key) :
    ResultsTraced (s.readNotices cfg key) :=
  h.sub (fun _ mem => mem) fun _ _ held => by
    unfold PipelineState.readNotices at held
    rw [decidedOnly_resultsOf (FlowDriverState.decided_only _ _ _)] at held
    exact held

theorem ResultsTraced.tellCancel {s : PipelineState} (h : ResultsTraced s) (env : PipelineEnv) (key : Key) :
    ResultsTraced (s.tellCancel cfg env key) := by
  unfold PipelineState.tellCancel
  dsimp only
  have queued := h.withQueue cfg env (cancel (s.queueEnv cfg env) s.queue key).1 (cancel_suffix _ _ _)
  split
  · exact (queued.same (t := (s.withQueue cfg env _).withNotices cfg key Notices.close) rfl rfl).readNotices cfg key
  · exact queued

theorem ResultsTraced.cancelTask {cause : CancelCause} {s : PipelineState} (h : ResultsTraced s) (env : PipelineEnv)
    (key : Key) (reason : String) : ResultsTraced (s.cancelTask cfg env key reason cause).1 :=
  cancelTask_induct ResultsTraced h fun c => (h.same (t := { s with cancels := c }) rfl rfl).tellCancel cfg env key

theorem ResultsTraced.cancelEach (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), ResultsTraced s →
      ResultsTraced (keys.foldl (PipelineState.cancelOne cfg env) s) := by
  intro keys
  induction keys with
  | nil => intro s h; exact h
  | cons key rest ih => intro s h; exact ih _ (h.cancelTask cfg env key unawaitedReason)

/-- A call of the driver that gives none but results it held, with what the run gives the queue of it. -/
theorem ResultsTraced.drive {s : PipelineState} (h : ResultsTraced s) (env : PipelineEnv) {driver : FlowDriverState}
    (sub : ∀ key r, r ∈ driver.resultsOf key → r ∈ s.driver.resultsOf key) (made : List Task) :
    ResultsTraced (s.drive cfg env driver made) := by
  unfold PipelineState.drive
  dsimp only
  exact ResultsTraced.cancelEach cfg env _ _ ((h.sub (t := s.withDriver cfg env driver) (fun _ mem => mem) sub).withQueue cfg env _
    (extend_suffix _ _ _))

theorem ResultsTraced.taskCall {s : PipelineState} (h : ResultsTraced s) (env : PipelineEnv)
    (call : Option FlowCallPath) (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key) (params : String) :
    ResultsTraced (s.taskCall cfg env call decl unit asked after params) := by
  unfold PipelineState.taskCall
  split
  · exact h.same rfl rfl
  · exact (h.same (t := { s with graph := (s.graphCall call decl unit asked after params).1, made := env.task :: s.made }) rfl
      rfl).drive cfg env (sameRows_sub (FlowDriverState.add_frame _ _ _ _).toSameRows) _

theorem ResultsTraced.asksStep {s t : PipelineState} (h : ResultsTraced s) (step : AsksStep s t) : ResultsTraced t := by
  rw [step.shape]
  exact h.sub (fun _ mem => mem) fun _ _ held => held

/-- In every state a run reaches, when the ids `uuid4` made in the current invocation do not collide,
every result of a key the driver keeps or gave is one the queue's log tells of as finished, of a task of
that key and with that stop: the driver takes a result only as the queue finishes it. -/
theorem Reachable.results_traced {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) : ResultsTraced s := by
  revert apart
  induction h with
  | start => intro _ key r held; simp [FlowDriverState.resultsOf, initial] at held
  | @called _ ids s env call decl unit asked after params node reached made decided ih =>
    intro apart
    exact (ih (List.nodup_cons.mp (by simpa using apart) |>.2)).taskCall cfg env call decl unit asked after params
  | refused env call decl unit asked after params _ reached _ ih =>
    intro apart; exact (ih apart).taskCall cfg env call decl unit asked after params
  | createTop env reached ih =>
    intro apart; exact (ih apart).drive cfg env (sameRows_sub (FlowDriverState.create_frame _ _).toSameRows) _
  | create env up reached _ ih =>
    intro apart; exact (ih apart).drive cfg env (sameRows_sub (FlowDriverState.create_frame _ _).toSameRows) _
  | wait env call key reached _ ih =>
    intro apart; exact (ih apart).drive cfg env (sameRows_sub (FlowDriverState.wait_frame _ _ _).toSameRows) _
  | give env reached ih =>
    intro apart
    exact (ih apart).drive cfg env (fun key r held => (FlowDriverState.give_resultsOf _ (reached.wired apart).own key).1 r held) _
  | cancelled env call reached ih =>
    intro apart; exact (ih apart).drive cfg env (sameRows_sub (FlowDriverState.cancelled_frame _ _).toSameRows) _
  | ended env call how reached ih =>
    intro apart; exact (ih apart).drive cfg env (sameRows_sub (FlowDriverState.ended_frame _ _ _).toSameRows) _
  | closeStuck env ready reached ih =>
    intro apart; exact (ih apart).drive cfg env (sameRows_sub (FlowDriverState.closeStuck_frame _ _).toSameRows) _
  | @attach _ _ s env reached ih =>
    intro apart
    exact (ih apart).drive cfg env
      (sameRows_sub (⟨rfl, rfl, rfl, rfl, rfl, rfl⟩ : FlowDriverState.SameRows s.driver s.driver.attach)) _
  | endStuck env ready reached ih =>
    intro apart; exact (ih apart).drive cfg env (sameRows_sub (FlowDriverState.endStuck_frame _ _).toSameRows) _
  | cancelRest env reached ih =>
    intro apart
    exact (ih apart).drive cfg env (driver := _)
      (sameRows_sub (s := _) (t := FlowDriverState.cancelRest _) ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩) _
  | closeRest env reached ih =>
    intro apart; exact (ih apart).drive cfg env (sameRows_sub (FlowDriverState.closeEach_frame _ _).toSameRows) _
  | iterate env call key reached _ ih =>
    intro apart; exact (ih apart).drive cfg env (sameRows_sub (FlowDriverState.iterate_frame _ _ _).1) _
  | nextRow env call id reached ih =>
    intro apart; exact (ih apart).drive cfg env (sameRows_sub (FlowDriverState.nextRow_frame _ _ _).toSameRows) _
  | closeRows env id reached ih =>
    intro apart; exact (ih apart).drive cfg env (sameRows_sub (FlowDriverState.closeRows_frame _ _).toSameRows) _
  | arrivals env call sources reached _ ih =>
    intro apart; exact (ih apart).drive cfg env (sameRows_sub (FlowDriverState.arrivals_frame _ _ _ _ _).toSameRows) _
  | addSource env id source reached _ ih =>
    intro apart; exact (ih apart).drive cfg env (sameRows_sub (FlowDriverState.addSource_frame _ _ _).toSameRows) _
  | nextArrival env call id reached ih =>
    intro apart; exact (ih apart).drive cfg env (sameRows_sub (FlowDriverState.nextArrival_frame _ _ _ _).toSameRows) _
  | closeArrivals env id reached ih =>
    intro apart; exact (ih apart).drive cfg env (sameRows_sub (FlowDriverState.closeArrivals_frame _ _).toSameRows) _
  | started env key reached _ ih =>
    intro apart; exact (ih apart).drive cfg env (sameRows_sub (FlowDriverState.started_frame _ _).toSameRows) _
  | pass env reached ih => intro apart; exact (ih apart).withQueue cfg env _ (pass_suffix _ _ _ _)
  | done env id outcome waitS reached _ _ _ _ _ _ ih => intro apart; exact (ih apart).withQueue cfg env _ (done_suffix _ _ _ _ _ _ _)
  | giveUp env reached ih => intro apart; exact (ih apart).withQueue cfg env _ (giveUp_suffix _ _)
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
      · exact old.sub (fun _ mem => mem) fun other r held => by rw [FlowDriverState.emitted_resultsOf] at held; exact held
      · exact old
  | reserve _ _ reached _ ih => intro apart; exact (ih apart).same rfl rfl
  | stop reached ih => intro apart; exact (ih apart).same rfl rfl
  | settle _ _ reached _ ih => intro apart; exact (ih apart).same rfl rfl
  | personNotice key text reached ih => intro apart; exact (ih apart).same rfl rfl
  | @notify _ _ s key id text reached ih =>
    intro apart
    have old := ih apart
    rcases notify_cases cfg s key id text with is | is <;> rw [is]
    · exact (old.same rfl rfl).readNotices cfg key
    · exact (old.same rfl rfl).readNotices cfg key
  | question key attempt session same reached _ _ ih => intro apart; exact (ih apart).same rfl rfl
  | @pollAsk _ _ s key written reached _ _ ih => intro apart; exact (ih apart).asksStep (pollAsk_step cfg s key written)
  | handAnswer key session life number reached _ _ ih => intro apart; exact (ih apart).same rfl rfl
  | @answer _ _ s key number text reached ih => intro apart; exact (ih apart).asksStep (answer_step cfg s key number text)
  | @closeAsked _ _ s env ready now lost reached ih =>
    intro apart; exact (ih apart).asksStep (closeAsked_step cfg s env ready now lost)
  | iterateAsks env call key reached _ ih =>
    intro apart
    exact (ih apart).drive cfg env (sameRows_sub (FlowDriverState.AsksOnly.frame (FlowDriverState.iterateAsks_only _ _ _)).toSameRows) _
  | nextAsk env call id reached ih =>
    intro apart
    exact (ih apart).drive cfg env (sameRows_sub (FlowDriverState.AsksOnly.frame (FlowDriverState.nextAsk_only _ _ _)).toSameRows) _
  | closeAsks env id reached ih =>
    intro apart
    exact (ih apart).drive cfg env (sameRows_sub (FlowDriverState.AsksOnly.frame (FlowDriverState.closeAsks_only _ _)).toSameRows) _
  | awaitOutcome env call i note reached _ _ ih =>
    intro apart
    exact (ih apart).drive cfg env
      (sameRows_sub (FlowDriverState.OutcomesOnly.frame (FlowDriverState.awaitOutcome_only _ _ _ _ _)).toSameRows) _
  | @deadline _ _ s env call seconds inside reached ih =>
    intro apart
    rcases deadline_cases cfg env s call seconds inside with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih apart
    · exact (ih apart).drive cfg env
        (sameRows_sub (FlowDriverState.DeadlineOnly.frame (FlowDriverState.deadline_only _ _ _ _)).toSameRows) _
  | clock env reached ih =>
    intro apart
    exact (ih apart).drive cfg env (sameRows_sub (FlowDriverState.DecidedOnly.frame (FlowDriverState.due_only _ _ _)).toSameRows) _
  | dueRecorded env reached ih =>
    intro apart
    exact (ih apart).drive cfg env (sameRows_sub (FlowDriverState.DecidedOnly.frame (FlowDriverState.due_only _ _ _)).toSameRows) _
  | readNotices key reached ih => intro apart; exact (ih apart).readNotices cfg key
  | cancelTask env key reason reached _ ih => intro apart; exact (ih apart).cancelTask cfg env key reason
  | resume env appending reached _ _ _ =>
    intro _ key r held
    simp [PipelineState.resume, FlowDriverState.resultsOf] at held


/-! ## Every `result` event of the invocation has its `finished` step -/

/-- Each `result` event of the log `log` that the log `log₀` does not hold has its `finished` run step
among `more`: the step the run makes as it appends the attempt's journal row. -/
def ResultStepped (log₀ log : List QueueEvent) (more : List RunStep) : Prop :=
  ∀ r a, QueueEvent.result r a ∈ log → QueueEvent.result r a ∈ log₀ ∨ RunStep.finished r.task.key a r.stop r.ok ∈ more

theorem ResultStepped.same {log₀ log : List QueueEvent} (same : log = log₀) (more : List RunStep) :
    ResultStepped log₀ log more :=
  fun _ _ mem => .inl (same ▸ mem)

theorem ResultStepped.mono {log₀ log : List QueueEvent} {more more' : List RunStep} (h : ResultStepped log₀ log more)
    (sub : ∀ step ∈ more, step ∈ more') : ResultStepped log₀ log more' :=
  fun r a mem => (h r a mem).imp_right (sub _)

theorem ResultStepped.trans {log₀ log₁ log : List QueueEvent} {more₁ more : List RunStep}
    (first : ResultStepped log₀ log₁ more₁) (second : ResultStepped log₁ log more) :
    ResultStepped log₀ log (more₁ ++ more) := fun r a mem => by
  rcases second r a mem with old | new
  · exact (first r a old).imp_right fun m => List.mem_append_left _ m
  · exact .inr (List.mem_append_right _ new)

theorem handledAll_result (env : PipelineEnv) {r : TaskResult} {a : Nat} :
    ∀ (events : List QueueEvent) (s : PipelineState), QueueEvent.result r a ∈ events →
      RunStep.finished r.task.key a r.stop r.ok ∈ handledAll cfg env s events := by
  intro events
  induction events with
  | nil => intro _ mem; cases mem
  | cons event rest ih =>
    intro s mem
    rcases List.mem_cons.mp mem with here | later
    · subst here
      exact List.mem_append_left _ (by simp [handledSteps])
    · exact List.mem_append_right _ (ih _ later)

theorem queueSteps_result (s : PipelineState) (env : PipelineEnv) (q : QueueState) (grew : s.queue.log <:+ q.log) :
    ResultStepped s.queue.log (s.withQueue cfg env q).queue.log (s.queueSteps cfg env q) := by
  intro r a mem
  rw [withQueue_log, addedEvents_suffix grew] at mem
  rcases List.mem_append.mp mem with new | old
  · exact .inr (handledAll_result cfg env _ _ (List.mem_reverse.mp new))
  · exact .inl old

theorem tellCancelSteps_result (s : PipelineState) (env : PipelineEnv) (key : Key) :
    ResultStepped s.queue.log (s.tellCancel cfg env key).queue.log (s.tellCancelSteps cfg env key) := by
  rw [tellCancel_queue_log]
  exact queueSteps_result cfg s env _ (cancel_suffix _ _ _)

theorem cancelTaskSteps_result {cause : CancelCause} (s : PipelineState) (env : PipelineEnv) (key : Key) (reason : String) :
    ResultStepped s.queue.log (s.cancelTask cfg env key reason cause).1.queue.log (s.cancelTaskSteps cfg env key reason cause) := by
  unfold cancelTaskSteps PipelineState.cancelTask
  split
  · exact tellCancelSteps_result cfg s env key
  · split
    · exact ResultStepped.same rfl _
    · split
      · exact ResultStepped.same rfl _
      · split
        · exact ResultStepped.same rfl _
        · exact tellCancelSteps_result cfg { s with cancels := s.cancels.add cfg key reason cause } env key

theorem cancelEachSteps_result (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState),
      ResultStepped s.queue.log (keys.foldl (cancelOne cfg env) s).queue.log (cancelEachSteps cfg env s keys) := by
  intro keys
  induction keys with
  | nil => intro s; exact ResultStepped.same rfl _
  | cons key rest ih => intro s; exact (cancelTaskSteps_result cfg s env key unawaitedReason).trans (ih _)

theorem driveSteps_result (s : PipelineState) (env : PipelineEnv) (driver : FlowDriverState) (made : List Task) :
    ResultStepped s.queue.log (s.drive cfg env driver made).queue.log (s.driveSteps cfg env driver made) := by
  unfold driveSteps PipelineState.drive
  dsimp only
  exact (queueSteps_result cfg (s.withDriver cfg env driver) env _ (extend_suffix _ _ _)).trans
    (cancelEachSteps_result cfg env _ _)

theorem taskCallSteps_result (s : PipelineState) (env : PipelineEnv) (call : Option FlowCallPath) (decl : Declaration)
    (unit : String) (asked : Option Key) (after : List Key) (params : String) :
    ResultStepped s.queue.log (s.taskCall cfg env call decl unit asked after params).queue.log
      (s.taskCallSteps cfg env call decl unit asked after params) := by
  unfold taskCallSteps
  split
  · rename_i none_
    have same : (s.taskCall cfg env call decl unit asked after params).queue = s.queue := by
      unfold PipelineState.taskCall
      rw [none_]
    rw [same]
    exact ResultStepped.same rfl _
  · rename_i node made
    rw [taskCall_called (createdBy_eq.mp made)]
    exact driveSteps_result cfg _ env _ _

theorem deadlineSteps_result (s : PipelineState) (env : PipelineEnv) (call : FlowCallPath) (seconds : Option Duration) (within : Option Time) :
    ResultStepped s.queue.log (s.deadline cfg env call seconds within).queue.log (s.deadlineSteps cfg env call seconds within) := by
  unfold deadlineSteps PipelineState.deadline
  cases h : s.driver.callOf call with
  | none => exact ResultStepped.same rfl _
  | some found =>
    simp only
    cases seconds with
    | none =>
      cases r : cfg.runDeadline with
      | none => exact ResultStepped.same rfl _
      | some time => exact driveSteps_result cfg _ env _ _
    | some seconds =>
      simp only
      cases d : deadlineOf s.deadlineRecords call.id found.deadlines with
      | some time => exact driveSteps_result cfg _ env _ _
      | none =>
        simp only
        split
        · exact ResultStepped.same rfl _
        · exact driveSteps_result cfg _ env _ _

end PipelineState

section

variable {cfg : PipelineConfig} {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState}
  {ids : List Task} {s : PipelineState} {steps : List RunStep}
  {done' : List (PipelineState × List Task × PipelineState)} {began' : PipelineState} {ids' : List Task}
  {s' : PipelineState} {steps' : List RunStep}

namespace PipelineState

/-- A step within an invocation appends run steps among which is the `finished` of each `result` event
it adds to the queue's log. -/
theorem ObservedStep.result_steps (step : ObservedStep cfg done began ids s steps done' began' ids' s' steps')
    (same : done' = done) : ∃ more, steps' = steps ++ more ∧ ResultStepped s.queue.log s'.queue.log more := by
  cases step with
  | createTop => exact ⟨_, rfl, driveSteps_result cfg _ _ _ _⟩
  | create => exact ⟨_, rfl, driveSteps_result cfg _ _ _ _⟩
  | wait => exact ⟨_, rfl, driveSteps_result cfg _ _ _ _⟩
  | cancelled => exact ⟨_, rfl, driveSteps_result cfg _ _ _ _⟩
  | ended => exact ⟨_, rfl, driveSteps_result cfg _ _ _ _⟩
  | closeStuck => exact ⟨_, rfl, driveSteps_result cfg _ _ _ _⟩
  | endStuck => exact ⟨_, rfl, driveSteps_result cfg _ _ _ _⟩
  | cancelRest => exact ⟨_, rfl, driveSteps_result cfg _ _ _ _⟩
  | closeRest => exact ⟨_, rfl, driveSteps_result cfg _ _ _ _⟩
  | iterate => exact ⟨_, rfl, driveSteps_result cfg _ _ _ _⟩
  | nextRow => exact ⟨_, rfl, driveSteps_result cfg _ _ _ _⟩
  | closeRows => exact ⟨_, rfl, driveSteps_result cfg _ _ _ _⟩
  | arrivals => exact ⟨_, rfl, driveSteps_result cfg _ _ _ _⟩
  | addSource => exact ⟨_, rfl, driveSteps_result cfg _ _ _ _⟩
  | closeArrivals => exact ⟨_, rfl, driveSteps_result cfg _ _ _ _⟩
  | started => exact ⟨_, rfl, driveSteps_result cfg _ _ _ _⟩
  | iterateAsks => exact ⟨_, rfl, driveSteps_result cfg _ _ _ _⟩
  | nextAsk => exact ⟨_, rfl, driveSteps_result cfg _ _ _ _⟩
  | closeAsks => exact ⟨_, rfl, driveSteps_result cfg _ _ _ _⟩
  | awaitOutcome => exact ⟨_, rfl, driveSteps_result cfg _ _ _ _⟩
  | clock => exact ⟨_, rfl, driveSteps_result cfg _ _ _ _⟩
  | dueRecorded => exact ⟨_, rfl, driveSteps_result cfg _ _ _ _⟩
  | attach => exact ⟨_, rfl, driveSteps_result cfg _ _ _ _⟩
  | give => exact ⟨_, List.append_assoc _ _ _, (driveSteps_result cfg _ _ _ _).mono fun _ m => List.mem_append_right _ m⟩
  | nextArrival => exact ⟨_, List.append_assoc _ _ _, (driveSteps_result cfg _ _ _ _).mono fun _ m => List.mem_append_right _ m⟩
  | called => exact ⟨_, List.append_assoc _ _ _, (taskCallSteps_result cfg _ _ _ _ _ _ _ _).mono fun _ m => List.mem_append_right _ m⟩
  | refused => exact ⟨_, List.append_assoc _ _ _, (taskCallSteps_result cfg _ _ _ _ _ _ _ _).mono fun _ m => List.mem_append_right _ m⟩
  | pass => exact ⟨_, rfl, queueSteps_result cfg _ _ _ (pass_suffix _ _ _ _)⟩
  | done => exact ⟨_, rfl, queueSteps_result cfg _ _ _ (done_suffix _ _ _ _ _ _ _)⟩
  | giveUp => exact ⟨_, rfl, queueSteps_result cfg _ _ _ (giveUp_suffix _ _)⟩
  | take => exact ⟨[], (List.append_nil _).symm, ResultStepped.same rfl _⟩
  | ask => exact ⟨[], (List.append_nil _).symm, ResultStepped.same rfl _⟩
  | emit => exact ⟨[], (List.append_nil _).symm, ResultStepped.same rfl _⟩
  | reserve => exact ⟨[], (List.append_nil _).symm, ResultStepped.same rfl _⟩
  | settle => exact ⟨[], (List.append_nil _).symm, ResultStepped.same rfl _⟩
  | personNotice => exact ⟨[], (List.append_nil _).symm, ResultStepped.same rfl _⟩
  | question => exact ⟨[], (List.append_nil _).symm, ResultStepped.same rfl _⟩
  | handAnswer => exact ⟨[], (List.append_nil _).symm, ResultStepped.same rfl _⟩
  | readNotices => exact ⟨[], (List.append_nil _).symm, ResultStepped.same rfl _⟩
  | stop => exact ⟨[], (List.append_nil _).symm, ResultStepped.same rfl _⟩
  | poll key _ _ =>
    refine ⟨[], (List.append_nil _).symm, ResultStepped.same ?_ _⟩
    unfold PipelineState.poll; split <;> (try split) <;> rfl
  | closeAsked env ready now lost =>
    exact ⟨[], (List.append_nil _).symm, ResultStepped.same (by rw [(closeAsked_step cfg s env ready now lost).shape]) _⟩
  | notify key id text =>
    refine ⟨_, rfl, ResultStepped.same ?_ _⟩
    rcases notify_cases cfg s key id text with is | is <;> rw [is] <;> rfl
  | answer key number text =>
    exact ⟨_, rfl, ResultStepped.same (by rw [(answer_step cfg s key number text).shape]) _⟩
  | pollAsk key written _ _ =>
    exact ⟨_, rfl, ResultStepped.same (by rw [(pollAsk_step cfg s key written).shape]) _⟩
  | cancelTask env key reason _ =>
    exact ⟨_, List.append_assoc _ _ _, (cancelTaskSteps_result cfg _ _ _ _).mono fun _ m => List.mem_append_left _ m⟩
  | deadline env call seconds inside =>
    exact ⟨_, List.append_assoc _ _ _, (deadlineSteps_result cfg _ _ _ _ _).mono fun _ m => List.mem_append_right _ m⟩
  | found => exact ⟨_, rfl, ResultStepped.same rfl _⟩
  | checkpoint => exact ⟨_, rfl, ResultStepped.same rfl _⟩
  | resume => exact absurd same (by simp)

/-- At every point of a run, each `result` event of the queue's log of the current invocation has its
`finished` run step among the run steps of the invocation: the run notes `finished` as it appends the
attempt's journal row, as the queue reports the attempt's result. -/
theorem Observed.result_stepped (h : Observed cfg done began ids s steps) :
    ∀ r a, QueueEvent.result r a ∈ s.queue.log → RunStep.finished r.task.key a r.stop r.ok ∈ RunStep.current steps := by
  obtain ⟨_, h⟩ := h
  induction h with
  | refl => intro _ _ mem; simp [initial] at mem
  | @step done began ids s steps done' began' ids' s' steps' _ step ih =>
    intro r a mem
    by_cases same : done' = done
    · obtain ⟨more, is, stepped⟩ := step.result_steps same
      obtain ⟨_, more', is', fresh⟩ := step.within_steps same
      have more_is : more' = more := List.append_cancel_left (is'.symm.trans is)
      rw [is, RunStep.current_append _ _ fun st m => (fresh st (more_is ▸ m)).1]
      rcases stepped r a mem with old | new
      · exact List.mem_append_left _ (ih r a old)
      · exact List.mem_append_right _ new
    · cases step with
      | resume => simp [PipelineState.resume] at mem
      | _ => exact absurd rfl same

/-- At every point of a run, each result flow code is given in the current invocation whose stop is
not `skipped` or `deferred` comes after the `finished` of an attempt of its key with that stop, in the
same invocation. -/
theorem Observed.finished_first (h : Observed cfg done began ids s steps)
    (apart : IdsApart ids ∧ ∀ inv ∈ done, IdsApart inv.2.1) :
    ∀ pre post key r, RunStep.current steps = pre ++ RunStep.give key none none (some r) :: post →
      r.stop ≠ Stop.skipped → r.stop ≠ Stop.deferred → ∃ attempt ok, RunStep.finished key attempt r.stop ok ∈ pre := by
  obtain ⟨_, h⟩ := h
  induction h with
  | refl => intro pre post _ _ is; simp [RunStep.current, RunStep.begins] at is
  | @step done began ids s steps done' began' ids' s' steps' o step ih =>
    intro pre post key r split_ skipped deferred
    by_cases same : done' = done
    · obtain ⟨_, more, is, fresh⟩ := step.within_steps same
      rw [is, RunStep.current_append _ _ fun st m => (fresh st m).1] at split_
      have cases_ : (∃ before, pre = RunStep.current steps ++ before
            ∧ more = before ++ RunStep.give key none none (some r) :: post)
          ∨ ∃ post', RunStep.current steps = pre ++ RunStep.give key none none (some r) :: post' := by
        rcases List.append_eq_append_iff.1 split_ with ⟨before, h1, h2⟩ | ⟨bs, h1, h2⟩
        · exact .inl ⟨before, h1, h2⟩
        · rcases List.append_eq_cons_iff.1 h2.symm with ⟨rfl, h3⟩ | ⟨bs', rfl, _⟩
          · exact .inl ⟨[], by simpa using h1.symm, h3⟩
          · exact .inr ⟨bs', h1⟩
      rcases cases_ with ⟨before, pre_is, more_is⟩ | ⟨post', old⟩
      · have new : RunStep.give key none none (some r) ∈ more := by rw [more_is]; simp
        have held : r ∈ s.driver.resultsOf key := (fresh _ new).2.2.1 key r rfl
        have apart' := step.apart apart
        have reached : Reachable cfg began ids s := PipelineState.ObservedFrom.reachable o .start
        obtain ⟨result, told, its, stop⟩ := reached.results_traced apart'.1 key r held
        have own : result.stop ≠ Stop.duplicateKey := by
          have plain := ((reached.wired apart'.1).given.log _ told).2
          simpa [QueueEvent.refused] using plain
        obtain ⟨a, recorded⟩ := reached.components.queue.finished_recorded told
          (by rintro (no | no | no) <;> simp_all)
        have stepped := Observed.result_stepped ⟨_, o⟩ result a recorded
        rw [its, stop] at stepped
        exact ⟨a, result.ok, pre_is ▸ List.mem_append_left _ stepped⟩
      · exact ih (step.apart apart) pre post' key r old skipped deferred
    · rw [step.current_resumed same] at split_
      simp at split_

end PipelineState

namespace ObservedRun

/-- The `finished` of the attempt whose result flow code gets comes before the `give` of that result, as
`contraagent.testing` promises: of every result flow code is given in the current invocation, but a
result `skipped`, which a resume gives of a task it skipped with no attempt, and a result `deferred`, of
an attempt deferred before it launched, the run made the `finished` step of an attempt of its key with
that stop before it, in the same invocation (`PipelineState.Observed.finished_first`). -/
theorem finished_before_give (run : ObservedRun cfg) (apart : run.Apart) {pre post : List RunStep} {key : Key}
    {r : FlowResult} (split_ : run.current = pre ++ RunStep.give key none none (some r) :: post)
    (notSkipped : r.stop ≠ Stop.skipped) (notDeferred : r.stop ≠ Stop.deferred) :
    ∃ attempt ok, RunStep.finished key attempt r.stop ok ∈ pre :=
  run.observed.finished_first apart pre post key r split_ notSkipped notDeferred

end ObservedRun

end

/-- info: 'Contraagent.PipelineState.Reachable.results_traced' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.results_traced

/-- info: 'Contraagent.PipelineState.Observed.result_stepped' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Observed.result_stepped

/-- info: 'Contraagent.ObservedRun.finished_before_give' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms ObservedRun.finished_before_give

end Contraagent
