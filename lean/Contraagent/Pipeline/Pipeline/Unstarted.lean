import Contraagent.Pipeline.Pipeline.Cancels
import Contraagent.Dispatch.Queue.Out
import Contraagent.Dispatch.Queue.Started
import Contraagent.Dispatch.Queue.Slots

/-!
# A task whose cancel an earlier invocation recorded never starts

A cancel is final across resumes. In an invocation whose cancels log, as the invocation began, records
the cancel of a key, the run gives the queue the task of the key in the step of its task call, or, of
a task flow code created before the run attached the driver, in the step of the attach, and cancels it
on the queue in that same step, before any pass (`drive`, `attach_out`), its row being there: so the
task of the key leaves the queue in that step, its result waiting to finish or finished (`QueueState.Out`),
and stays out (`QueueState.KeepsOut`); the queue holds no task of the key from then on, queued or
running, and its log tells of no start of a task of the key (`Reachable.cancelled_unstarted`).
`Reachable.cancel_kept` and `Reachable.cancel_wins` give the rest: the flow code gets the cancel with
the recorded reason.

Every step of the run but a pass reports no start (`StartsNone`), and each start a pass reports is of a task
it left running (`Reachable.pass_starts_run`), which the queue cannot hold once the task left it
(`Reachable.out_unheld`). In an invocation, the tasks of one key are the one task its task call made, with
the one id `uuid4` made for it (`Wired`, `Reachable.keys_drawn`).

The theorem assumes of the outside what the run's other theorems do: the ids `uuid4` made in the
current invocation do not collide.
-/

namespace Contraagent

variable {cause : CancelCause}

namespace PipelineState

open QueueState

/-! ## What a step does to the queue -/

/-- `t`'s queue keeps out every task that left the queue of `s`, and its log adds no start to that of
`s`. -/
def StartsNone (s t : PipelineState) : Prop :=
  KeepsOut s.queue t.queue ∧ Calm s.queue t.queue

theorem StartsNone.refl (s : PipelineState) : StartsNone s s := ⟨.refl _, .refl _⟩

theorem StartsNone.same {s t : PipelineState} (queue : t.queue = s.queue) : StartsNone s t := by
  unfold StartsNone; rw [queue]; exact ⟨.refl _, .refl _⟩

theorem StartsNone.trans {s t u : PipelineState} (first : StartsNone s t) (second : StartsNone t u) : StartsNone s u :=
  ⟨first.1.trans second.1, first.2.trans second.2⟩

theorem startsNone_withQueue (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) {q : QueueState}
    (out : KeepsOut s.queue q) (calm : Calm s.queue q) : StartsNone s (s.withQueue cfg env q) := by
  have woken := withQueue_queue cfg env s q
  exact ⟨out.trans (KeepsOut.same woken.settling woken.log), calm.trans (Calm.same woken.log)⟩

theorem startsNone_tellCancel (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) :
    StartsNone s (s.tellCancel cfg env key) := by
  show KeepsOut s.queue (s.tellCancel cfg env key).queue ∧ Calm s.queue (s.tellCancel cfg env key).queue
  rw [tellCancel_queue_eq]
  exact startsNone_withQueue cfg env s (KeepsOut.cancel _ _ _) (Calm.cancel _ _ _)

theorem startsNone_cancelTask (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) (reason : String) :
    StartsNone s (s.cancelTask cfg env key reason cause).1 :=
  cancelTask_induct (StartsNone s ·) (StartsNone.refl s) fun c =>
    (StartsNone.same (s := s) (t := { s with cancels := c }) rfl).trans (startsNone_tellCancel cfg env _ key)

theorem startsNone_cancelEach (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), StartsNone s (keys.foldl (PipelineState.cancelOne cfg env) s) := by
  intro keys
  induction keys with
  | nil => intro s; exact StartsNone.refl s
  | cons key rest ih => intro s; exact (startsNone_cancelTask cfg env s key unawaitedReason).trans (ih _)

theorem startsNone_drive (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (driver : FlowDriverState)
    (made : List Task) : StartsNone s (s.drive cfg env driver made) := by
  unfold PipelineState.drive
  dsimp only
  exact (startsNone_withQueue cfg env (s.withDriver cfg env driver) (KeepsOut.extend _ _ _) (Calm.extend _ _ _)).trans
    (startsNone_cancelEach cfg env _ _)

theorem startsNone_taskCall (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (call : Option FlowCallPath)
    (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key) (params : String) :
    StartsNone s (s.taskCall cfg env call decl unit asked after params) := by
  unfold PipelineState.taskCall
  split
  · exact StartsNone.same rfl
  · exact startsNone_drive cfg env { s with graph := (s.graphCall call decl unit asked after params).1, made := env.task :: s.made } _ _

theorem startsNone_asksStep {s t : PipelineState} (step : AsksStep s t) : StartsNone s t :=
  ⟨KeepsOut.same step.woken.settling step.woken.log, Calm.same step.woken.log⟩

/-! ## What the driver gave the queue -/

theorem handle_driverSent (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (event : QueueEvent) :
    (handle cfg env s event).driver.sent = s.driver.sent := by
  rcases (handle_parts cfg env s event).2.2.2 with ⟨result, _, driver⟩ | ⟨_, driver⟩
  · rw [driver]; exact (FlowDriverState.followUp_sent _ _ _).1
  · rw [driver]

theorem withQueue_driverSent (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (q : QueueState) :
    (s.withQueue cfg env q).driver.sent = s.driver.sent := by
  unfold withQueue
  generalize addedEvents s.queue q = events
  suffices all : ∀ (t : PipelineState), (events.foldl (handle cfg env) t).driver.sent = t.driver.sent from all _
  induction events with
  | nil => intro t; rfl
  | cons event rest ih => intro t; exact (ih _).trans (handle_driverSent cfg env t event)

theorem tellCancel_driverSent (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) :
    (s.tellCancel cfg env key).driver.sent = s.driver.sent := by
  unfold tellCancel
  dsimp only
  split
  · exact withQueue_driverSent cfg env _ _
  · exact withQueue_driverSent cfg env _ _

theorem cancelEach_driverSent (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), (keys.foldl (cancelOne cfg env) s).driver.sent = s.driver.sent := by
  intro keys
  induction keys with
  | nil => intro s; rfl
  | cons key rest ih =>
    intro s
    exact (ih _).trans (cancelTask_induct (·.driver.sent = s.driver.sent) rfl fun _ => tellCancel_driverSent cfg env _ key)

theorem drive_driverSent (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (driver : FlowDriverState)
    (made : List Task) : (s.drive cfg env driver made).driver.sent = driver.sent := by
  unfold drive
  dsimp only
  rw [cancelEach_driverSent, withQueue_driverSent]

/-! ## What the driver keeps of a result -/

theorem handle_keeps_result (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (event : QueueEvent)
    {key : Key} {r : FlowResult} (held : r ∈ s.driver.resultsOf key) : r ∈ (handle cfg env s event).driver.resultsOf key := by
  obtain ⟨_, _, _, how⟩ := handle_parts cfg env s event
  rcases how with ⟨result, _, driver⟩ | ⟨_, only⟩
  · rw [driver, FlowDriverState.followUp_resultsOf]; exact .inl held
  · rw [decidedOnly_resultsOf only]; exact held

theorem withQueue_keeps_result (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (q : QueueState)
    {key : Key} {r : FlowResult} (held : r ∈ s.driver.resultsOf key) : r ∈ (s.withQueue cfg env q).driver.resultsOf key := by
  have each : ∀ (events : List QueueEvent) (t : PipelineState), r ∈ t.driver.resultsOf key →
      r ∈ (events.foldl (handle cfg env) t).driver.resultsOf key := by
    intro events
    induction events with
    | nil => intro t h; exact h
    | cons event rest ih => intro t h; exact ih _ (handle_keeps_result cfg env t event h)
  exact each _ _ held

theorem cancelTask_keeps_result (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) (reason : String)
    {other : Key} {r : FlowResult} (held : r ∈ s.driver.resultsOf other) :
    r ∈ (s.cancelTask cfg env key reason cause).1.driver.resultsOf other := by
  refine cancelTask_induct (fun t => r ∈ t.driver.resultsOf other) held fun c => ?_
  unfold PipelineState.tellCancel
  dsimp only
  have queued := withQueue_keeps_result cfg env { s with cancels := c } (cancel (s.queueEnv cfg env) s.queue key).1 held
  split
  · unfold PipelineState.readNotices
    rw [decidedOnly_resultsOf (FlowDriverState.decided_only _ _ _)]
    exact queued
  · exact queued

theorem cancelEach_keeps_result (cfg : PipelineConfig) (env : PipelineEnv) {other : Key} {r : FlowResult} :
    ∀ (keys : List Key) (s : PipelineState), r ∈ s.driver.resultsOf other →
      r ∈ (keys.foldl (PipelineState.cancelOne cfg env) s).driver.resultsOf other := by
  intro keys
  induction keys with
  | nil => intro s h; exact h
  | cons key rest ih => intro s h; exact ih _ (cancelTask_keeps_result cfg env s key unawaitedReason h)

/-! ## The tasks of one key -/

/-- A task the graph made is of a key the graph holds. -/
theorem made_key {graph : GraphState} {ids : List Task} {keys : List Key} {task : Task} (made : Made graph ids keys task) :
    task.key ∈ graph.nodes.map (·.key) := by
  obtain ⟨_, _, node, mem, part⟩ := made
  have same : task.key = node.key := congrArg Task.key part
  rw [same]
  exact List.mem_map_of_mem mem

/-- Of the tasks the task calls of an invocation made, one id is of one key, and one key of one id. -/
theorem drawn_same {ids : List Task} (apart : (ids.map (·.id)).Nodup) (keys : ((drawn ids).map (·.2)).Nodup)
    {a b : String × Key} (ha : a ∈ drawn ids) (hb : b ∈ drawn ids) : (a.1 = b.1 ↔ a.2 = b.2) := by
  have ids' : ((drawn ids).map (·.1)).Nodup := by rw [drawn_ids]; exact apart
  constructor
  · intro same; rw [eq_of_nodup_map (·.1) ids' ha hb same]
  · intro same; rw [eq_of_nodup_map (·.2) keys ha hb same]

/-- The step that gives the queue the task of a key whose cancel the cancels log records takes the task
out of the queue, before any pass. -/
theorem called_out {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (env : PipelineEnv) (call : Option FlowCallPath) (decl : Declaration)
    (unit : String) (asked : Option Key) (after : List Key) (params : String) (node : GraphNode)
    (made : s.Creates call decl unit asked after params node) (decided : env.task.graphPart = node.task env.task.id)
    (apart : ((env.task :: ids).map (·.id)).Nodup) (recorded : (s.cancelOf cfg node.key).isSome = true)
    (attached : s.driver.attached = true) :
    (s.taskCall cfg env call decl unit asked after params).queue.Out env.task.id := by
  have next := Reachable.called env call decl unit asked after params node h made decided
  have wiredT := next.wired apart
  have apartS : (ids.map (·.id)).Nodup := (List.nodup_cons.mp (by simpa only [List.map_cons] using apart)).2
  have notIn : env.task.id ∉ ids.map (·.id) := (List.nodup_cons.mp (by simpa only [List.map_cons] using apart)).1
  have wiredS := h.wired apartS
  have keysT := next.keys_drawn
  have key : env.task.key = node.key := congrArg Task.key decided
  have mine : (env.task.id, node.key) ∈ drawn (env.task :: ids) := by
    rw [← key]; exact List.mem_cons_self
  -- The node's key is new, so the queue holds nothing of it.
  have newKey : node.key ∉ s.graph.nodes.map (·.key) := by
    have distinct := next.components.graph.keys_distinct
    rw [taskCall_called made, drive_graph, graphCall_ok made, List.map_append] at distinct
    exact fun mem => (List.nodup_append.mp distinct).2.2 _ mem _ List.mem_cons_self rfl
  have nothing : ∀ task, wiredS.given.log = wiredS.given.log → Made s.graph ids s.driver.sent task → task.key ≠ node.key :=
    fun task _ m same => newKey (same ▸ made_key m)
  have unknown : env.task.id ∉ s.queue.known := fun mem => by
    obtain ⟨task, m, its⟩ := wiredS.given.known _ mem
    have drawnIn := m.2.1.drawn
    have : env.task.id ∈ ids.map (·.id) := by rw [← drawn_ids, ← its]; exact List.mem_map_of_mem drawnIn
    exact notIn this
  have free : env.task.key ∉ s.queue.inflight := fun mem => by
    obtain ⟨task, m, its⟩ := wiredS.given.inflight _ mem
    exact nothing task rfl m (its.trans key)
  have noRunning : ∀ e ∈ s.queue.running, e.task.key ≠ node.key := fun e mem =>
    nothing e.task rfl (wiredS.given.running e mem)
  -- The driver gives the queue the new key.
  have sends := FlowDriverState.add_sent s.driver call node.key env.task.cancelUnawaited attached
  have sentNew : (s.driver.add call node.key env.task.cancelUnawaited).sent = node.key :: s.driver.sent := by
    rcases sends with ⟨_, known⟩ | fresh
    · exfalso
      have inSent : node.key ∈ s.driver.sent := by
        rcases known with queued | given
        · rw [← h.components.driver.sent_all attached] at queued; exact List.mem_reverse.mp queued
        · obtain ⟨result, heldR, its⟩ : ∃ result ∈ s.driver.done, result.key = node.key := by
            unfold FlowDriverState.isDone at given; simpa using given
          rw [← its]
          exact wiredS.resultKeys_sent (by
            unfold FlowDriverState.resultKeys
            exact List.mem_append_left _ (List.mem_append_left _ (h.components.driver.done_given result heldR)))
      obtain ⟨task, its, told⟩ := wiredS.queued _ inSent
      exact nothing task rfl (wiredS.given.log _ told).1 its
    · exact fresh
  -- The step, unfolded: the queue is given the task, then the run cancels the key, then the rest.
  have doneGivenT := next.components.driver.done_given
  rw [taskCall_called made] at wiredT doneGivenT ⊢
  generalize hg : ({ s with graph := (s.graphCall call decl unit asked after params).1, made := env.task :: s.made } :
    PipelineState) = g at wiredT doneGivenT ⊢
  have gQueue : g.queue = s.queue := by rw [← hg]
  have gDriver : g.driver = s.driver := by rw [← hg]
  have gCancel : g.cancelOf cfg node.key = s.cancelOf cfg node.key := by rw [← hg]; rfl
  generalize hd : s.driver.add call node.key env.task.cancelUnawaited = d at sentNew wiredT doneGivenT ⊢
  unfold PipelineState.drive at wiredT doneGivenT ⊢
  dsimp only at wiredT doneGivenT ⊢
  rw [gDriver, sentNew] at wiredT doneGivenT ⊢
  have newer1 : newer s.driver.sent (node.key :: s.driver.sent) = [node.key] := by
    unfold newer; simp
  rw [newer1] at wiredT doneGivenT ⊢
  have filterTask : [env.task].filter (fun task => [node.key].contains task.key) = [env.task] := by simp [key]
  have filterKey : [node.key].filter (fun k => (g.cancelOf cfg k).isSome) = [node.key] := by
    simp [gCancel, recorded]
  rw [filterTask, filterKey, List.singleton_append, List.cons_append, List.foldl_cons] at wiredT doneGivenT ⊢
  generalize hu : (g.withDriver cfg env d).withQueue cfg env
    (extend ((g.withDriver cfg env d).queueEnv cfg env) g.queue [env.task]) = u at wiredT doneGivenT ⊢
  -- The queue after the task was given to it.
  have uWoken : Woken (extend ((g.withDriver cfg env d).queueEnv cfg env) g.queue [env.task]) u.queue := by
    rw [← hu]; exact withQueue_queue cfg env _ _
  have uReached : Contraagent.Reachable cfg.queue u.queue := by
    refine uWoken.reachable (.extended _ _ _ ?_)
    rw [gQueue]; exact h.components.queue
  have told : QueueEvent.queued env.task ∈ u.queue.log := by
    rw [uWoken.log]
    exact extend_one_queued _ _ _ (by rw [gQueue]; exact unknown) (by rw [gQueue]; exact free)
  have uRunning : u.queue.running = s.queue.running := by
    rw [uWoken.running, extend_running, gQueue]
  have uCancels : u.cancels = s.cancels := by rw [← hu, withQueue_cancels]; rw [← hg]
  -- What `t` holds: one id is of the key, and the log grows from `u` on.
  generalize ht : (newer s.driver.cancels d.cancels ++ List.drop s.driver.toCancel.length d.toCancel).foldl
    (PipelineState.cancelOne cfg env) (u.cancelOne cfg env node.key) = t at wiredT doneGivenT ⊢
  have tLog : (u.cancelOne cfg env node.key).queue.log <:+ t.queue.log := by
    rw [← ht]; exact cancelEach_log cfg env _ _
  have uLog : u.queue.log <:+ t.queue.log := (cancelOne_log cfg env u node.key).trans tLog
  have wiredT' : Wired (env.task :: ids) t := wiredT
  have idOf : ∀ task, QueueEvent.queued task ∈ t.queue.log → task.key = node.key → task.id = env.task.id := by
    intro task mem its
    have drawnIn := (wiredT'.given.log _ mem).1.2.1.drawn
    exact ((drawn_same apart keysT drawnIn mine).mpr its)
  -- A task the queue holds is the one it was told of as queued.
  have heldKey : ∀ (q : QueueState), Contraagent.Reachable cfg.queue q → q.log <:+ t.queue.log →
      ∀ e ∈ q.queued ++ q.running, e.task.id = env.task.id → e.task.key = node.key := by
    intro q reached grew e mem its
    obtain ⟨task, tid, tkey, toldE⟩ := reached.accepted e mem
    have drawnIn := (wiredT'.given.log _ (grew.subset toldE)).1.2.1.drawn
    rw [← tkey]
    exact (drawn_same apart keysT drawnIn mine).mp (tid.trans its)
  cases late : u.resultHeld node.key
  · -- The run tells the queue to cancel the key, whose row the log holds.
    have uRecorded : (u.cancelOf cfg node.key).isSome = true := by rw [cancelOf_same uCancels]; exact recorded
    have one : u.cancelOne cfg env node.key = u.tellCancel cfg env node.key := by
      unfold PipelineState.cancelOne PipelineState.cancelTask
      simp [uRecorded]
    rw [one] at ht tLog
    -- The queue's cancel leaves no task of the id.
    have cReached := Contraagent.Reachable.cancelled (u.queueEnv cfg env) u.queue node.key uReached
    have cLog : u.queue.log <:+ (cancel (u.queueEnv cfg env) u.queue node.key).1.log := cancel_suffix _ _ _
    have cGrew : (cancel (u.queueEnv cfg env) u.queue node.key).1.log <:+ t.queue.log := by
      have := tLog
      rw [tellCancel_queue_eq, withQueue_log] at this
      exact this
    have unheldC : ∀ e ∈ (cancel (u.queueEnv cfg env) u.queue node.key).1.queued
        ++ (cancel (u.queueEnv cfg env) u.queue node.key).1.running, e.task.id ≠ env.task.id := by
      cases found : u.queue.queued.find? (·.task.key == node.key) with
      | some e0 =>
        have e0held : e0 ∈ u.queue.queued := List.mem_of_find?_eq_some found
        have e0key : e0.task.key = node.key := by simpa using List.find?_some found
        have e0id : e0.task.id = env.task.id := by
          obtain ⟨task, tid, tkey, toldE⟩ := uReached.accepted e0 (List.mem_append_left _ e0held)
          rw [← tid]; exact idOf task (uLog.subset toldE) (tkey.trans e0key)
        intro other mem same
        exact (cancel_queued _ u.queue node.key found).2.2
          (uReached.held_known (.inl ⟨e0, List.mem_append_left _ e0held, rfl⟩))
          (fun r held sameR => uReached.running_alone held e0 e0held sameR.symm) other mem (same.trans e0id.symm)
      | none =>
        have idle : u.queue.running.any (·.task.key == node.key) = false := by
          rw [uRunning]
          exact List.any_eq_false.mpr fun e mem same => noRunning e mem (by simpa using same)
        rw [cancel_idle _ u.queue node.key found idle]
        intro e mem same
        have eKey := heldKey u.queue uReached uLog e mem same
        rcases List.mem_append.mp mem with queued | running
        · have := List.find?_eq_none.mp found e queued
          simp [eKey] at this
        · rw [uRunning] at running
          exact noRunning e running eKey
    -- So the task left the queue as the run told it, and stays out.
    have cOut := cReached.out_of_accepted (cLog.subset told) unheldC
    have uOut : (u.tellCancel cfg env node.key).queue.Out env.task.id := by
      rw [tellCancel_queue_eq]
      have woken := withQueue_queue cfg env u (cancel (u.queueEnv cfg env) u.queue node.key).1
      exact (KeepsOut.same woken.settling woken.log).out _ cOut
    rw [← ht]
    exact (startsNone_cancelEach cfg env _ _).1.out _ uOut
  · -- The driver holds the key's result: the queue finished the task.
    obtain ⟨r, heldR⟩ : ∃ r, r ∈ u.driver.resultsOf node.key := by
      unfold resultHeld at late
      obtain ⟨r, mem, its⟩ := List.any_eq_true.mp late
      refine ⟨r, FlowDriverState.mem_resultsOf.mpr ⟨?_, by simpa using its⟩⟩
      simpa [or_assoc] using mem
    have tHeld : r ∈ t.driver.resultsOf node.key := by
      rw [← ht]; exact cancelEach_keeps_result cfg env
        (node.key :: (newer s.driver.cancels d.cancels ++ List.drop s.driver.toCancel.length d.toCancel)) _ heldR
    have inKeys : node.key ∈ t.driver.resultKeys := by
      obtain ⟨mem, its⟩ := FlowDriverState.mem_resultsOf.mp tHeld
      unfold FlowDriverState.resultKeys
      rcases mem with kept | replayed | given
      · exact List.mem_append_left _ (List.mem_append_right _ (List.mem_map.mpr ⟨r, kept, its⟩))
      · obtain ⟨entry, entryMem, is⟩ := List.mem_map.mp replayed
        exact List.mem_append_right _ (List.mem_map.mpr ⟨entry, entryMem, by rw [is]; exact its⟩)
      · exact List.mem_append_left _ (List.mem_append_left _ (its ▸ doneGivenT r given))
    obtain ⟨result, finished, _, its⟩ := mem_finishedKeys.mp (wiredT'.results.subset inKeys)
    have rid : result.task.id = env.task.id := by
      have drawnIn := (wiredT'.given.log _ finished).1.2.1.drawn
      exact (drawn_same apart keysT drawnIn mine).mpr its
    exact .inr ⟨result, finished, rid⟩

/-- Cancels of keys the cancels log records, on a queue that runs nothing: the run tells the queue of
each, appends no row, and the queue still runs nothing, its log grown. -/
theorem tellEach {cfg : PipelineConfig} (env : PipelineEnv) :
    ∀ (keys : List Key) (w : PipelineState), (∀ k ∈ keys, (w.cancelOf cfg k).isSome = true) →
      Contraagent.Reachable cfg.queue w.queue → w.queue.running = [] →
      (keys.foldl (cancelOne cfg env) w).cancels = w.cancels
        ∧ Contraagent.Reachable cfg.queue (keys.foldl (cancelOne cfg env) w).queue
        ∧ (keys.foldl (cancelOne cfg env) w).queue.running = []
        ∧ w.queue.log <:+ (keys.foldl (cancelOne cfg env) w).queue.log := by
  intro keys
  induction keys with
  | nil => intro w _ reached idle; exact ⟨rfl, reached, idle, List.suffix_refl _⟩
  | cons k rest ih =>
    intro w recorded reached idle
    have one : w.cancelOne cfg env k = w.tellCancel cfg env k := by
      unfold PipelineState.cancelOne
      rw [cancelTask_reply cfg env w k _ (recorded k List.mem_cons_self)]
    have cancels := tellCancel_cancels cfg env w k
    have running : (w.tellCancel cfg env k).queue.running = [] := by
      rw [tellCancel_queue_eq, withQueue_running]
      have := cancel_running_length (w.queueEnv cfg env) w.queue k
      rw [idle] at this
      exact List.eq_nil_of_length_eq_zero this
    simp only [List.foldl_cons]
    rw [one]
    obtain ⟨c, r, i, l⟩ := ih (w.tellCancel cfg env k)
      (fun k' mem => by rw [cancelOf_same cancels]; exact recorded k' (List.mem_cons_of_mem _ mem))
      (tellCancel_queue env reached k) running
    exact ⟨c.trans cancels, r, i, (tellCancel_log cfg env w k).trans l⟩

/-- The attach of a driver not attached yet: the queue takes the task of each key of the outbox, then
the run cancels on the queue each such key whose cancel the cancels log records, before any pass; so the
task of such a key leaves the queue in the step. -/
theorem attach_out {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (env : PipelineEnv) (apart : (ids.map (·.id)).Nodup)
    (loose : s.driver.attached = false) {id : String} {key : Key} (mine : (id, key) ∈ drawn ids)
    (recorded : (s.cancelOf cfg key).isSome = true) : (s.attach cfg env).queue.Out id := by
  have next := Reachable.attach env h
  have wiredS := h.wired apart
  have wiredT := next.wired apart
  have keysT := next.keys_drawn
  have keysOnce := h.components.driver.keys
  have none := wiredS.unattached loose
  have keysOf : (drawn ids).map (·.2) = ids.map (·.key) := by simp [drawn, Function.comp_def]
  have keysApart : (ids.map (·.key)).Nodup := by rw [← keysOf]; exact h.keys_drawn
  obtain ⟨keeps, told⟩ := wiredS.attach_extend (cfg := cfg) env apart keysApart loose
  -- The task of the key, and the key in the outbox.
  obtain ⟨t0, t0In, t0Is⟩ := List.mem_map.mp mine
  simp only [Prod.mk.injEq] at t0Is
  obtain ⟨t0Id, t0Key⟩ := t0Is
  have keyBox : key ∈ s.driver.outbox := by
    have inDrawn : key ∈ (drawn ids).map (·.2) := List.mem_map.mpr ⟨_, mine, rfl⟩
    rw [h.drawn] at inDrawn
    obtain ⟨node, inGraph, its⟩ := List.mem_map.mp (List.mem_reverse.mp inDrawn)
    have queued := wiredS.held node inGraph
    rw [← keysOnce.sent, none, its] at queued
    simpa using queued
  have toldT0 := told t0 t0In (by rw [t0Key]; exact keyBox)
  -- An entry of the key is of the id: one id is of the key in the invocation.
  have idOf : ∀ task, QueueEvent.queued task ∈ (s.attach cfg env).queue.log → task.key = key → task.id = id := by
    intro task mem its
    have drawnIn := (wiredT.given.log _ mem).1.2.1.drawn
    exact (drawn_same apart keysT drawnIn mine).mpr its
  have keyOf : ∀ task, QueueEvent.queued task ∈ (s.attach cfg env).queue.log → task.id = id → task.key = key := by
    intro task mem its
    have drawnIn := (wiredT.given.log _ mem).1.2.1.drawn
    exact (drawn_same apart keysT drawnIn mine).mp its
  -- Nothing runs: the queue held no task.
  have idle : s.queue.running = [] := by
    cases running : s.queue.running with
    | nil => rfl
    | cons e rest =>
      have made := wiredS.given.running e (by rw [running]; exact List.mem_cons_self)
      rw [none] at made
      exact absurd made.1 List.not_mem_nil
  unfold PipelineState.attach PipelineState.drive at idOf keyOf ⊢
  dsimp only at idOf keyOf ⊢
  have newSent : newer s.driver.sent (s.driver.attach).sent = s.driver.outbox := by
    rw [show (s.driver.attach).sent = s.driver.outbox.reverse by simp [FlowDriverState.attach, none], none, newer_nil,
      List.reverse_reverse]
  rw [newSent, wiredS.made] at idOf keyOf ⊢
  generalize hu : (s.withDriver cfg env s.driver.attach).withQueue cfg env
    (extend ((s.withDriver cfg env s.driver.attach).queueEnv cfg env) s.queue
      (ids.reverse.filter fun task => s.driver.outbox.contains task.key)) = u at idOf keyOf ⊢
  have uLog : QueueEvent.queued t0 ∈ u.queue.log := by rw [← hu, withQueue_log]; exact toldT0
  have uCancels : u.cancels = s.cancels := by rw [← hu, withQueue_cancels]
  have uRunning : u.queue.running = [] := by rw [← hu, withQueue_running, extend_running]; exact idle
  have uReached : Contraagent.Reachable cfg.queue u.queue := by
    rw [← hu]; exact (withQueue_queue cfg env _ _).reachable (.extended _ _ _ h.components.queue)
  -- The run cancels the key in the step, after the keys before it, each of which the log records.
  have firstPart : key ∈ s.driver.outbox.filter fun k => (s.cancelOf cfg k).isSome :=
    List.mem_filter.mpr ⟨keyBox, recorded⟩
  obtain ⟨pre, post, split⟩ := List.append_of_mem firstPart
  have preRecorded : ∀ k ∈ pre, (u.cancelOf cfg k).isSome = true := by
    intro k mem
    have inFirst : k ∈ s.driver.outbox.filter fun k => (s.cancelOf cfg k).isSome := by
      rw [split]; exact List.mem_append_left _ mem
    rw [cancelOf_same uCancels]
    exact (List.mem_filter.mp inFirst).2
  simp only [split, List.foldl_append, List.foldl_cons] at idOf keyOf ⊢
  obtain ⟨vCancels, vReached, vRunning, vLog⟩ := tellEach env pre u preRecorded uReached uRunning
  generalize hv : pre.foldl (cancelOne cfg env) u = v at vCancels vReached vRunning vLog idOf keyOf ⊢
  have vRecorded : (v.cancelOf cfg key).isSome = true := by
    rw [cancelOf_same (vCancels.trans uCancels)]; exact recorded
  have one : v.cancelOne cfg env key = v.tellCancel cfg env key := by
    unfold PipelineState.cancelOne
    rw [cancelTask_reply cfg env v key _ vRecorded]
  rw [one] at idOf keyOf ⊢
  -- The rest of the step's cancels keep each task that left the queue out, and grow its log.
  have keepOut : ∀ (w : PipelineState) (ks : List Key), w.queue.Out id → (ks.foldl (cancelOne cfg env) w).queue.Out id :=
    fun w ks out => (startsNone_cancelEach cfg env ks w).1.out _ out
  have grows : ∀ (w : PipelineState) (ks : List Key), w.queue.log <:+ (ks.foldl (cancelOne cfg env) w).queue.log :=
    fun w ks => cancelEach_log cfg env ks w
  generalize hc : List.drop s.driver.toCancel.length (s.driver.attach).toCancel = C at idOf keyOf ⊢
  generalize hb : newer s.driver.cancels (s.driver.attach).cancels = B at idOf keyOf ⊢
  have toEnd : ∀ w : PipelineState, w.queue.log <:+
      (C.foldl (cancelOne cfg env) (B.foldl (cancelOne cfg env) (post.foldl (cancelOne cfg env) w))).queue.log :=
    fun w => ((grows w post).trans (grows _ B)).trans (grows _ C)
  have cLog : v.queue.log <:+ (cancel (v.queueEnv cfg env) v.queue key).1.log := cancel_suffix _ _ _
  have cToEnd : (cancel (v.queueEnv cfg env) v.queue key).1.log
      <:+ (C.foldl (cancelOne cfg env) (B.foldl (cancelOne cfg env)
        (post.foldl (cancelOne cfg env) (v.tellCancel cfg env key)))).queue.log := by
    have := toEnd (v.tellCancel cfg env key)
    rw [tellCancel_queue_eq, withQueue_log] at this
    exact this
  have vToEnd := cLog.trans cToEnd
  have cReached := Contraagent.Reachable.cancelled (v.queueEnv cfg env) v.queue key vReached
  -- The queue's cancel leaves no task of the id.
  have unheldC : ∀ e ∈ (cancel (v.queueEnv cfg env) v.queue key).1.queued
      ++ (cancel (v.queueEnv cfg env) v.queue key).1.running, e.task.id ≠ id := by
    cases found : v.queue.queued.find? (·.task.key == key) with
    | some e0 =>
      have e0held : e0 ∈ v.queue.queued := List.mem_of_find?_eq_some found
      have e0key : e0.task.key = key := by simpa using List.find?_some found
      have e0id : e0.task.id = id := by
        obtain ⟨task, tid, tkey, toldE⟩ := vReached.accepted e0 (List.mem_append_left _ e0held)
        rw [← tid]; exact idOf task (vToEnd.subset toldE) (tkey.trans e0key)
      intro other mem same
      exact (cancel_queued _ v.queue key found).2.2
        (vReached.held_known (.inl ⟨e0, List.mem_append_left _ e0held, rfl⟩))
        (fun r held sameR => vReached.running_alone held e0 e0held sameR.symm) other mem (same.trans e0id.symm)
    | none =>
      have quiet : v.queue.running.any (·.task.key == key) = false := by rw [vRunning]; rfl
      rw [cancel_idle _ v.queue key found quiet]
      intro e mem same
      rcases List.mem_append.mp mem with queued | running
      · obtain ⟨task, tid, tkey, toldE⟩ := vReached.accepted e mem
        have eKey : e.task.key = key := by
          rw [← tkey]; exact keyOf task (vToEnd.subset toldE) (tid.trans same)
        have := List.find?_eq_none.mp found e queued
        simp [eKey] at this
      · rw [vRunning] at running; cases running
  have cOut := cReached.out_of_accepted (cLog.subset (vLog.subset uLog))
    (fun e mem same => unheldC e mem (same.trans t0Id))
  have tOut : (v.tellCancel cfg env key).queue.Out id := by
    rw [tellCancel_queue_eq, ← t0Id]
    have woken := withQueue_queue cfg env v (cancel (v.queueEnv cfg env) v.queue key).1
    exact (KeepsOut.same woken.settling woken.log).out _ cOut
  exact keepOut _ C (keepOut _ B (keepOut _ post tOut))

/-! ## In every state of an invocation -/

/-- Of each key whose cancel the cancels log recorded as the invocation `began`: once the driver gave the
queue the key, the task its task call made left the queue, and the queue's log tells of no start of a
task of the key. -/
def Unstarted (cfg : PipelineConfig) (began : PipelineState) (ids : List Task) (s : PipelineState) : Prop :=
  ∀ key, (began.cancelOf cfg key).isSome = true →
    (∀ id, (id, key) ∈ drawn ids → key ∈ s.driver.sent → s.queue.Out id)
      ∧ ∀ task attempt running slots, QueueEvent.start task attempt running slots ∈ s.queue.log → task.key ≠ key

/-- A step that reports no start keeps the queue's log free of a start of a task of such a key. -/
theorem Unstarted.noStart {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s t : PipelineState}
    (h : Unstarted cfg began ids s) (q : StartsNone s t) (key : Key) (recorded : (began.cancelOf cfg key).isSome = true) :
    ∀ task attempt running slots, QueueEvent.start task attempt running slots ∈ t.queue.log → task.key ≠ key := by
  obtain ⟨_, starts⟩ := h key recorded
  intro task a r sl mem
  obtain ⟨added, log, calm⟩ := q.2
  rw [log] at mem
  rcases List.mem_append.mp mem with new | old
  · exact absurd (calm _ new) (by simp [QueueEvent.isStart])
  · exact starts task a r sl old

theorem Unstarted.quiet {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s t : PipelineState}
    (h : Unstarted cfg began ids s) (q : StartsNone s t) (sent : ∀ k ∈ t.driver.sent, k ∈ s.driver.sent) :
    Unstarted cfg began ids t := by
  intro key recorded
  obtain ⟨out, _⟩ := h key recorded
  exact ⟨fun id mem given => q.1.out id (out id mem (sent key given)), h.noStart q key recorded⟩

/-- A pass starts no task of such a key: each task it starts runs after it, and the queue holds no
task that left it. -/
theorem Unstarted.pass {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Unstarted cfg began ids s) (reached : Reachable cfg began ids s) (env : PipelineEnv)
    (apart : (ids.map (·.id)).Nodup) :
    Unstarted cfg began ids (s.withQueue cfg env (Contraagent.pass cfg.queue (s.queueEnv cfg env) env.now s.queue)) := by
  have next := Reachable.pass env reached
  have wired := next.wired apart
  have woken := withQueue_queue cfg env s (Contraagent.pass cfg.queue (s.queueEnv cfg env) env.now s.queue)
  have out := (KeepsOut.pass cfg.queue (s.queueEnv cfg env) env.now s.queue).trans (KeepsOut.same woken.settling woken.log)
  intro key recorded
  obtain ⟨outS, starts⟩ := h key recorded
  have outT : ∀ id, (id, key) ∈ drawn ids → key ∈ (s.withQueue cfg env
      (Contraagent.pass cfg.queue (s.queueEnv cfg env) env.now s.queue)).driver.sent → (s.withQueue cfg env
      (Contraagent.pass cfg.queue (s.queueEnv cfg env) env.now s.queue)).queue.Out id := fun id mem given =>
    out.out id (outS id mem (by rwa [withQueue_driverSent] at given))
  refine ⟨outT, fun task a r sl mem same => ?_⟩
  obtain ⟨added, log, started⟩ := reached.components.queue.pass_starts_run (s.queueEnv cfg env) env.now
  rw [woken.log, log] at mem
  rcases List.mem_append.mp mem with new | old
  · obtain ⟨e, running, etask, _⟩ := started task a r sl new
    rw [← woken.running] at running
    have drawnIn := (wired.given.running e running).2.1.drawn
    rw [etask, same] at drawnIn
    exact next.components.queue.out_unheld (outT _ drawnIn (by rw [← same, ← etask]; exact (wired.given.running e running).1)) e
      (List.mem_append_right _ running) (by rw [etask])
  · exact starts task a r sl old same

/-- A task call: of a key whose cancel the log records, the task it made leaves the queue in the step. -/
theorem Unstarted.called {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Unstarted cfg began ids s) (reached : Reachable cfg began ids s) (env : PipelineEnv) (call : Option FlowCallPath)
    (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key) (params : String) (node : GraphNode)
    (made : s.Creates call decl unit asked after params node) (decided : env.task.graphPart = node.task env.task.id)
    (apart : ((env.task :: ids).map (·.id)).Nodup) :
    Unstarted cfg began (env.task :: ids) (s.taskCall cfg env call decl unit asked after params) := by
  have q := startsNone_taskCall cfg env s call decl unit asked after params
  have key' : env.task.key = node.key := congrArg Task.key decided
  have sentStep : (s.taskCall cfg env call decl unit asked after params).driver.sent
      = (s.driver.add call node.key env.task.cancelUnawaited).sent := by
    rw [taskCall_called made, drive_driverSent]
  have wiredS := reached.wired (List.nodup_cons.mp (by simpa only [List.map_cons] using apart)).2
  have notIn : env.task.id ∉ ids.map (·.id) := (List.nodup_cons.mp (by simpa only [List.map_cons] using apart)).1
  intro key recorded
  obtain ⟨out, _⟩ := h key recorded
  refine ⟨fun id mem given => ?_, h.noStart q key recorded⟩
  have cons : drawn (env.task :: ids) = (env.task.id, env.task.key) :: drawn ids := rfl
  rw [cons] at mem
  rw [sentStep] at given
  cases attached : s.driver.attached
  · -- Before the attach the driver gives the queue no key.
    rw [(FlowDriverState.add_unattached _ _ _ _ attached).2, wiredS.unattached attached] at given
    cases given
  · rcases List.mem_cons.mp mem with new | old
    · simp only [Prod.mk.injEq] at new
      obtain ⟨rfl, rfl⟩ := new
      obtain ⟨reason, found⟩ := Option.isSome_iff_exists.mp recorded
      have kept := reached.cancel_kept found
      rw [key'] at kept
      exact called_out reached env call decl unit asked after params node made decided apart (by rw [kept]; rfl) attached
    · rcases FlowDriverState.add_sent s.driver call node.key env.task.cancelUnawaited attached with ⟨same, _⟩ | fresh
      · rw [same] at given
        exact q.1.out id (out id old given)
      · rw [fresh] at given
        rcases List.mem_cons.mp given with rfl | before
        · -- An earlier task call made no task of the node's key, which is new.
          exfalso
          have keysT := (Reachable.called env call decl unit asked after params node reached made decided).keys_drawn
          have mine : (env.task.id, node.key) ∈ drawn (env.task :: ids) := by rw [← key']; exact List.mem_cons_self
          have sameId : id = env.task.id := (drawn_same apart keysT (List.mem_cons_of_mem _ old) mine).mpr rfl
          exact notIn (by rw [← drawn_ids, ← sameId]; exact List.mem_map_of_mem old)
        · exact q.1.out id (out id old before)

/-- The attach: of a key whose cancel the cancels log records, the task its task call made leaves the
queue in the step, when the driver gives the queue the key then; a key the driver gave before keeps its
task out. -/
theorem Unstarted.attach {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Unstarted cfg began ids s) (reached : Reachable cfg began ids s) (env : PipelineEnv)
    (apart : (ids.map (·.id)).Nodup) : Unstarted cfg began ids (s.attach cfg env) := by
  have q : StartsNone s (s.attach cfg env) := startsNone_drive cfg env s _ _
  have sentT : (s.attach cfg env).driver.sent = s.driver.outbox.reverse ++ s.driver.sent := by
    unfold PipelineState.attach
    rw [drive_driverSent]
    rfl
  intro key recorded
  obtain ⟨out, _⟩ := h key recorded
  refine ⟨fun id mem given => ?_, h.noStart q key recorded⟩
  rw [sentT] at given
  cases attached : s.driver.attached
  · have none := (reached.wired apart).unattached attached
    obtain ⟨reason, found⟩ := Option.isSome_iff_exists.mp recorded
    have kept := reached.cancel_kept found
    exact attach_out reached env apart attached mem (by rw [kept]; rfl)
  · have empty := reached.components.driver.keys.attached attached
    rw [empty, List.reverse_nil, List.nil_append] at given
    exact q.1.out id (out id mem given)

/-- In every state an invocation reaches, when the ids `uuid4` made in it do not collide, what `Unstarted`
says. -/
theorem Reachable.unstarted {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) : Unstarted cfg began ids s := by
  have same : ∀ {t u : PipelineState}, u.driver.sent = t.driver.sent → ∀ k ∈ u.driver.sent, k ∈ t.driver.sent :=
    fun eq k mem => eq ▸ mem
  have driven : ∀ {t : PipelineState} {env : PipelineEnv} {d : FlowDriverState} {made : List Task},
      d.sent = t.driver.sent → ∀ k ∈ (t.drive cfg env d made).driver.sent, k ∈ t.driver.sent :=
    fun eq => same (by rw [drive_driverSent, eq])
  revert apart
  induction h with
  | start =>
    intro _ key recorded
    simp [PipelineState.cancelOf, PipelineState.cancelsOf, PipelineState.cancelRows, initial, Log.rows, Log.read,
      Cancels.reasonOf, Cancels.inForce, Cancels.kept] at recorded
  | @called _ ids s env call decl unit asked after params node reached made decided ih =>
    intro apart
    exact (ih (List.nodup_cons.mp (by simpa only [List.map_cons] using apart)).2).called reached env call decl unit asked
      after params node made decided apart
  | @refused _ _ s env call decl unit asked after params _ _ refused ih =>
    intro apart
    exact (ih apart).quiet (startsNone_taskCall cfg env _ call decl unit asked after params)
      (same (by rw [taskCall_refused refused]))
  | pass env reached ih => intro apart; exact (ih apart).pass reached env apart
  | done env id outcome waitS _ _ _ _ _ _ _ ih =>
    intro apart
    exact (ih apart).quiet (startsNone_withQueue cfg env _ (KeepsOut.done _ _ _ _ _ _ _) (Calm.done _ _ _ _ _ _ _))
      (same (withQueue_driverSent cfg env _ _))
  | giveUp env _ ih =>
    intro apart
    exact (ih apart).quiet (startsNone_withQueue cfg env _ (KeepsOut.giveUp _ _) (Calm.giveUp _ _))
      (same (withQueue_driverSent cfg env _ _))
  | take _ _ _ _ _ _ ih => intro apart; exact (ih apart).quiet (StartsNone.same rfl) (same rfl)
  | ask _ _ _ _ _ ih => intro apart; exact (ih apart).quiet (StartsNone.same rfl) (same rfl)
  | emit _ _ _ _ _ _ ih => intro apart; exact (ih apart).quiet (StartsNone.same rfl) (same rfl)
  | @poll _ _ s key _ _ _ ih =>
    intro apart
    refine (ih apart).quiet (StartsNone.same (by unfold PipelineState.poll; split <;> (try split) <;> rfl)) (same ?_)
    unfold PipelineState.poll
    split
    · rfl
    · split
      · show (s.driver.emitted key).sent = s.driver.sent
        unfold FlowDriverState.emitted
        split <;> rfl
      · rfl
  | reserve _ _ _ _ ih => intro apart; exact (ih apart).quiet (StartsNone.same rfl) (same rfl)
  | settle _ _ _ _ ih => intro apart; exact (ih apart).quiet (StartsNone.same rfl) (same rfl)
  | personNotice _ _ _ ih => intro apart; exact (ih apart).quiet (StartsNone.same rfl) (same rfl)
  | @notify _ _ s key id text _ ih =>
    intro apart
    refine (ih apart).quiet (StartsNone.same (notify_queue cfg _ key id text)) (same ?_)
    rcases notify_cases cfg s key id text with is | is <;> rw [is] <;> rfl
  | question _ _ _ _ _ _ _ ih => intro apart; exact (ih apart).quiet (StartsNone.same rfl) (same rfl)
  | @pollAsk _ _ s key written _ _ _ ih =>
    intro apart
    exact (ih apart).quiet (startsNone_asksStep (pollAsk_step cfg s key written))
      (same (by rw [(pollAsk_step cfg s key written).shape]))
  | handAnswer _ _ _ _ _ _ _ ih => intro apart; exact (ih apart).quiet (StartsNone.same rfl) (same rfl)
  | @answer _ _ s key number text _ ih =>
    intro apart
    exact (ih apart).quiet (startsNone_asksStep (answer_step cfg s key number text))
      (same (by rw [(answer_step cfg s key number text).shape]))
  | @closeAsked _ _ s env ready now lost _ ih =>
    intro apart
    exact (ih apart).quiet (startsNone_asksStep (closeAsked_step cfg s env ready now lost))
      (same (by rw [(closeAsked_step cfg s env ready now lost).shape]))
  | readNotices _ _ ih => intro apart; exact (ih apart).quiet (StartsNone.same rfl) (same rfl)
  | stop _ ih => intro apart; exact (ih apart).quiet (StartsNone.same rfl) (same rfl)
  | @cancelTask _ _ s env key reason _ _ ih =>
    intro apart
    exact (ih apart).quiet (startsNone_cancelTask cfg env _ key reason)
      (same (cancelTask_induct (·.driver.sent = s.driver.sent) rfl fun _ => tellCancel_driverSent cfg env _ key))
  | resume _ _ _ _ _ _ =>
    intro _ key _
    exact ⟨fun _ mem => absurd mem List.not_mem_nil, fun _ _ _ _ mem => (by simp [PipelineState.resume] at mem)⟩
  | @deadline _ _ s env call seconds inside _ ih =>
    intro apart
    rcases deadline_cases cfg env s call seconds inside with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih apart
    · exact (ih apart).quiet (startsNone_drive cfg _ _ _ _)
        (driven (by rw [(FlowDriverState.deadline_only s.driver call time fresh).1]))
  | attach env reached ih => intro apart; exact (ih apart).attach reached env apart
  | createTop env _ ih =>
    intro apart; exact (ih apart).quiet (startsNone_drive cfg _ _ _ _) (driven (FlowDriverState.create_sent _ _))
  | create env up _ _ ih =>
    intro apart; exact (ih apart).quiet (startsNone_drive cfg _ _ _ _) (driven (FlowDriverState.create_sent _ _))
  | @wait _ _ s env call key reached holds ih =>
    intro apart
    have queued : key ∈ s.driver.queuedKeys := by
      obtain ⟨node, mem, its⟩ := List.mem_map.mp holds
      rw [← its]; exact (reached.wired apart).held node mem
    exact (ih apart).quiet (startsNone_drive cfg _ _ _ _) (driven (FlowDriverState.wait_sent _ _ queued))
  | give env _ ih =>
    intro apart; exact (ih apart).quiet (startsNone_drive cfg _ _ _ _) (driven (FlowDriverState.give_sent _))
  | cancelled env call _ ih => intro apart; exact (ih apart).quiet (startsNone_drive cfg _ _ _ _) (driven rfl)
  | ended env call how _ ih =>
    intro apart; exact (ih apart).quiet (startsNone_drive cfg _ _ _ _) (driven (FlowDriverState.ended_sent _ _ _))
  | closeStuck env ready _ ih =>
    intro apart; exact (ih apart).quiet (startsNone_drive cfg _ _ _ _) (driven (FlowDriverState.closeStuck_sent _ _))
  | endStuck env ready _ ih =>
    intro apart; exact (ih apart).quiet (startsNone_drive cfg _ _ _ _) (driven (FlowDriverState.endStuck_sent _ _))
  | cancelRest env _ ih => intro apart; exact (ih apart).quiet (startsNone_drive cfg _ _ _ _) (driven rfl)
  | closeRest env _ ih =>
    intro apart; exact (ih apart).quiet (startsNone_drive cfg _ _ _ _) (driven (FlowDriverState.closeEach_sent _ _))
  | @iterate _ _ s env call key reached holds ih =>
    intro apart
    have queued : key ∈ s.driver.queuedKeys := by
      obtain ⟨node, mem, its⟩ := List.mem_map.mp holds
      rw [← its]; exact (reached.wired apart).held node mem
    exact (ih apart).quiet (startsNone_drive cfg _ _ _ _) (driven (FlowDriverState.iterate_sent _ _ queued))
  | nextRow env call id _ ih =>
    intro apart; exact (ih apart).quiet (startsNone_drive cfg _ _ _ _) (driven (FlowDriverState.nextRow_sent _ _ _))
  | closeRows env id _ ih =>
    intro apart; exact (ih apart).quiet (startsNone_drive cfg _ _ _ _) (driven (FlowDriverState.closeRows_sent _ _))
  | @arrivals _ _ s env call sources reached holds ih =>
    intro apart
    have wired := reached.wired apart
    have known : ∀ source ∈ sources, source.ofTask = true → ∀ key, s.driver.sourceKey source = some key →
        key ∈ s.driver.queuedKeys ∨ s.driver.isDone key = true := by
      intro source mem task key keyed
      cases source with
      | rows i => exact reached.components.driver.rows_known i key keyed
      | result k =>
        simp only [FlowDriverState.sourceKey, Option.some.injEq] at keyed
        subst keyed
        obtain ⟨node, nodeMem, its⟩ := List.mem_map.mp (holds (.result k) mem)
        exact Or.inl (by rw [← its]; exact wired.held node nodeMem)
      | outcome k place => cases task
      | deadline c n => cases task
      | asks k =>
        simp only [FlowDriverState.sourceKey, Option.some.injEq] at keyed
        subst keyed
        obtain ⟨node, nodeMem, its⟩ := List.mem_map.mp (holds (.asks k) mem)
        exact Or.inl (by rw [← its]; exact wired.held node nodeMem)
    exact (ih apart).quiet (startsNone_drive cfg _ _ _ _) (driven (FlowDriverState.arrivals_sent _ _ _ _ _ known))
  | @addSource _ _ s env id source reached holds ih =>
    intro apart
    have wired := reached.wired apart
    have known : source.ofTask = true → ∀ key, s.driver.sourceKey source = some key →
        key ∈ s.driver.queuedKeys ∨ s.driver.isDone key = true := by
      intro task key keyed
      cases source with
      | rows i => exact reached.components.driver.rows_known i key keyed
      | result k =>
        simp only [FlowDriverState.sourceKey, Option.some.injEq] at keyed
        subst keyed
        obtain ⟨node, nodeMem, its⟩ := List.mem_map.mp (show k ∈ s.graph.nodes.map (·.key) from holds)
        exact Or.inl (by rw [← its]; exact wired.held node nodeMem)
      | outcome k place => cases task
      | deadline c n => cases task
      | asks k =>
        simp only [FlowDriverState.sourceKey, Option.some.injEq] at keyed
        subst keyed
        obtain ⟨node, nodeMem, its⟩ := List.mem_map.mp (show k ∈ s.graph.nodes.map (·.key) from holds)
        exact Or.inl (by rw [← its]; exact wired.held node nodeMem)
    exact (ih apart).quiet (startsNone_drive cfg _ _ _ _) (driven (FlowDriverState.addSource_sent _ _ _ known).1)
  | nextArrival env call id _ ih =>
    intro apart
    exact (ih apart).quiet (startsNone_drive cfg _ _ _ _) (driven (FlowDriverState.nextArrival_sent _ _ _ _))
  | closeArrivals env id _ ih =>
    intro apart
    exact (ih apart).quiet (startsNone_drive cfg _ _ _ _) (driven (FlowDriverState.closeArrivals_grows _ _).2)
  | started env key _ _ ih => intro apart; exact (ih apart).quiet (startsNone_drive cfg _ _ _ _) (driven rfl)
  | iterateAsks env call key _ _ ih => intro apart; exact (ih apart).quiet (startsNone_drive cfg _ _ _ _) (driven rfl)
  | nextAsk env call id _ ih => intro apart; exact (ih apart).quiet (startsNone_drive cfg _ _ _ _) (driven rfl)
  | closeAsks env id _ ih => intro apart; exact (ih apart).quiet (startsNone_drive cfg _ _ _ _) (driven rfl)
  | @awaitOutcome _ _ s env call i note _ _ _ ih =>
    intro apart
    have only := FlowDriverState.awaitOutcome_only s.driver call i note.key (s.knownOutcome cfg i).isSome
    exact (ih apart).quiet (startsNone_drive cfg _ _ _ _) (driven (by rw [only]))
  | clock env _ ih => intro apart; exact (ih apart).quiet (startsNone_drive cfg _ _ _ _) (driven rfl)
  | dueRecorded env _ ih => intro apart; exact (ih apart).quiet (startsNone_drive cfg _ _ _ _) (driven rfl)

/-- In every state an invocation reaches, when the ids `uuid4` made in it do not collide: of a key whose
cancel the cancels log recorded as the invocation began, the queue's log tells of no start of a task of
the key, and the queue holds no task of the key, queued or running. A cancel is final across resumes: the
task never starts again, and the flow code gets the recorded cancel (`Reachable.cancel_kept`,
`Reachable.cancel_wins`). -/
theorem Reachable.cancelled_unstarted {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) {key : Key}
    (recorded : (began.cancelOf cfg key).isSome = true) :
    (∀ task attempt running slots, QueueEvent.start task attempt running slots ∈ s.queue.log → task.key ≠ key)
      ∧ ∀ e ∈ s.queue.queued ++ s.queue.running, e.task.key ≠ key := by
  obtain ⟨out, starts⟩ := h.unstarted apart key recorded
  refine ⟨starts, fun e mem same => ?_⟩
  have wired := h.wired apart
  have madeE : Made s.graph ids s.driver.sent e.task := by
    rcases List.mem_append.mp mem with queued | running
    · exact wired.given.queued e queued
    · exact wired.given.running e running
  have drawnIn := madeE.2.1.drawn
  rw [same] at drawnIn
  exact h.components.queue.out_unheld (out _ drawnIn (same ▸ madeE.1)) e mem rfl

end PipelineState

/-- info: 'Contraagent.PipelineState.Reachable.cancelled_unstarted' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.cancelled_unstarted

end Contraagent
