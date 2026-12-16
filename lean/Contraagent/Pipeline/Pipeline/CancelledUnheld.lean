import Contraagent.Pipeline.Pipeline.Cancel
import Contraagent.Pipeline.Pipeline.Retried

/-!
# A `cancelled` result is not retried

A runner returns a `cancelled` outcome with a stop the queue does not retry (`NOT_RETRIED`; the
`done` step), the queue ends a task its cancel marked without retrying it, whatever its stop, and a
cancel of a queued task takes it out of the queue. So in every state a run reaches, of every
`result` event of the queue's log whose stop is `cancelled`, the queue knows the task's id and holds
no task of it (`Reachable.cancelled_unheld`), and, when the ids `uuid4` made in the invocation do not
collide, no task of its key (`Reachable.cancelled_unheld_key`): a task the queue holds after a result
of its key is not one whose result was `cancelled` (`Reachable.retried_uncancelled`).
-/

namespace Contraagent

namespace PipelineState

open QueueState

/-! ## A `cancelled` result is not retried -/

/-- Of every `result` event of the queue's log whose stop is `cancelled`, the queue knows the task's
id and holds no task of it, queued or running. -/
def CancelledUnheld (q : QueueState) : Prop :=
  ∀ r a, QueueEvent.result r a ∈ q.log → r.stop = Stop.cancelled → q.Unheld r.task.id

theorem CancelledUnheld.moved {q t : QueueState} (h : CancelledUnheld q) (moved : Moved q t)
    {added : List QueueEvent} (log : t.log = added ++ q.log)
    (new : ∀ r a, QueueEvent.result r a ∈ added → r.stop = Stop.cancelled → t.Unheld r.task.id) :
    CancelledUnheld t := by
  intro r a mem stop
  rw [log] at mem
  rcases List.mem_append.mp mem with fresh | old
  · exact new r a fresh stop
  · exact moved.unheld (h r a old stop).1 (h r a old stop).2

theorem CancelledUnheld.arrived {q t : QueueState} (h : CancelledUnheld q) (arrived : Arrived q t) :
    CancelledUnheld t := by
  obtain ⟨added, log, quiet⟩ := arrived.quiet
  exact h.moved arrived.toMoved log fun r a mem _ => absurd (quiet _ mem) (by simp [QueueEvent.records])

theorem CancelledUnheld.recorded {q t : QueueState} (h : CancelledUnheld q) (moved : Moved q t)
    {rest : List QueueEvent} {result : TaskResult} {attempt : Nat}
    (log : t.log = rest ++ .result result attempt :: q.log) (quiet : ∀ event ∈ rest, event.records = false)
    (left : result.stop = Stop.cancelled → t.Unheld result.task.id) : CancelledUnheld t := by
  refine h.moved moved (added := rest ++ [.result result attempt]) (by rw [log]; simp) fun r a mem stop => ?_
  rcases List.mem_append.mp mem with early | here
  · exact absurd (quiet _ early) (by simp [QueueEvent.records])
  · simp only [List.mem_singleton, QueueEvent.result.injEq] at here
    obtain ⟨rfl, rfl⟩ := here
    exact left stop

/-- A wake of waiting tasks keeps it: the queue holds the same tasks, log and ids. -/
theorem CancelledUnheld.woken {q t : QueueState} (h : CancelledUnheld q) (woken : Woken q t) : CancelledUnheld t := by
  intro r a mem stop
  rw [woken.log] at mem
  obtain ⟨known, none⟩ := h r a mem stop
  refine ⟨by rw [woken.known]; exact known, fun e held same => ?_⟩
  rcases List.mem_append.mp held with queued | running
  · obtain ⟨old, oldHeld, task, _, _⟩ := woken.queued_from e queued
    exact none old (List.mem_append_left _ oldHeld) (by rw [task]; exact same)
  · rw [woken.running] at running
    exact none e (List.mem_append_right _ running) same

theorem CancelledUnheld.withQueue {cfg : PipelineConfig} {s : PipelineState} (env : PipelineEnv) {q : QueueState}
    (h : CancelledUnheld q) : CancelledUnheld (s.withQueue cfg env q).queue :=
  h.woken (withQueue_queue cfg env s q)

/-- A cancel as the run tells the queue of it: of a queued task, the result `cancelled`, of a task
the queue then holds no more; of a running one, the mark, which keeps every task's id. -/
theorem CancelledUnheld.tellCancel {cfg : PipelineConfig} {s : PipelineState} (h : CancelledUnheld s.queue)
    (reached : Contraagent.Reachable cfg.queue s.queue) (env : PipelineEnv) (key : Key) :
    CancelledUnheld (s.tellCancel cfg env key).queue := by
  have queue : (s.tellCancel cfg env key).queue = (s.withQueue cfg env (Contraagent.cancel (s.queueEnv cfg env) s.queue key).1).queue := by
    unfold PipelineState.tellCancel
    dsimp only
    split <;> rfl
  rw [queue]
  refine CancelledUnheld.withQueue env ?_
  cases found : s.queue.queued.find? (·.task.key == key) with
  | some e =>
    obtain ⟨moved, ⟨rest, log, quiet⟩, after⟩ := cancel_queued (s.queueEnv cfg env) s.queue key found
    have queued : e ∈ s.queue.queued := List.mem_of_find?_eq_some found
    have known : e.task.id ∈ s.queue.known := reached.held_known (.inl ⟨e, List.mem_append_left _ queued, rfl⟩)
    exact h.recorded moved log quiet fun _ => ⟨moved.known _ known, after known fun q running same =>
      reached.running_alone running e queued same.symm⟩
  | none =>
    cases runs : s.queue.running.any (·.task.key == key) with
    | true =>
      rw [cancel_running _ s.queue key found runs]
      intro r a mem stop
      obtain ⟨known, none⟩ := h r a mem stop
      refine ⟨known, fun q held same => ?_⟩
      rcases List.mem_append.mp held with queued | running
      · exact none q (List.mem_append_left _ queued) same
      · obtain ⟨old, oldRunning, rfl⟩ := List.mem_map.mp running
        refine none old (List.mem_append_right _ oldRunning) ?_
        split at same <;> exact same
    | false =>
      rw [cancel_idle _ s.queue key found runs]
      exact h

theorem CancelledUnheld.cancelTask {cfg : PipelineConfig} {s : PipelineState} (h : CancelledUnheld s.queue)
    (reached : Contraagent.Reachable cfg.queue s.queue) (env : PipelineEnv) (key : Key) (reason : String) :
    CancelledUnheld (s.cancelTask cfg env key reason).1.queue :=
  cancelTask_induct (fun t => CancelledUnheld t.queue) h fun c =>
    CancelledUnheld.tellCancel (s := { s with cancels := c }) h reached env key

theorem CancelledUnheld.cancelEach {cfg : PipelineConfig} (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), CancelledUnheld s.queue → Contraagent.Reachable cfg.queue s.queue →
      CancelledUnheld (keys.foldl (PipelineState.cancelOne cfg env) s).queue := by
  intro keys
  induction keys with
  | nil => intro s h _; exact h
  | cons key rest ih =>
    intro s h reached
    exact ih _ (h.cancelTask reached env key unawaitedReason) (cancelTask_queue env reached key unawaitedReason)

/-- A call of the driver, with what the run gives the queue of it. -/
theorem CancelledUnheld.drive {cfg : PipelineConfig} {s : PipelineState} (h : CancelledUnheld s.queue)
    (reached : Contraagent.Reachable cfg.queue s.queue) (env : PipelineEnv) (driver : FlowDriverState) (made : List Task) :
    CancelledUnheld (s.drive cfg env driver made).queue := by
  unfold PipelineState.drive
  dsimp only
  have extended := Contraagent.Reachable.extended ((s.withDriver cfg env driver : PipelineState).queueEnv cfg env) s.queue
    (made.filter fun task => (newer s.driver.sent driver.sent).contains task.key) reached
  exact CancelledUnheld.cancelEach env _ _ (CancelledUnheld.withQueue env (h.arrived (Arrived.extend _ _ _)))
    ((withQueue_queue cfg env _ _).reachable extended)

/-- In every state a run reaches, of every `result` event of the queue's log whose stop is `cancelled`,
the queue knows the task's id and holds no task of it: no `cancelled` result is retried. -/
theorem Reachable.cancelled_unheld {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) : CancelledUnheld s.queue := by
  induction h with
  | start => intro _ _ mem; cases mem
  | @called _ _ s env call decl unit asked after node reached made _ ih =>
    rw [taskCall_called made]
    exact CancelledUnheld.drive (s := { s with graph := (s.graphCall call decl unit asked after).1, made := env.task :: s.made }) ih
      reached.components.queue env _ _
  | @refused _ _ s env call decl unit asked after why _ refused ih =>
    rw [taskCall_refused refused]
    exact ih
  | createTop env reached ih => exact ih.drive reached.components.queue env _ _
  | create env _ reached _ ih => exact ih.drive reached.components.queue env _ _
  | wait env _ _ reached _ ih => exact ih.drive reached.components.queue env _ _
  | waited env _ _ _ reached ih => exact ih.drive reached.components.queue env _ _
  | give env reached ih => exact ih.drive reached.components.queue env _ _
  | cancelled env _ reached ih => exact ih.drive reached.components.queue env _ _
  | ended env _ _ reached ih => exact ih.drive reached.components.queue env _ _
  | closeStuck env _ reached ih => exact ih.drive reached.components.queue env _ _
  | endStuck env _ reached ih => exact ih.drive reached.components.queue env _ _
  | cancelRest env reached ih => exact ih.drive reached.components.queue env _ _
  | closeRest env reached ih => exact ih.drive reached.components.queue env _ _
  | iterate env _ _ reached _ ih => exact ih.drive reached.components.queue env _ _
  | nextRow env _ _ reached ih => exact ih.drive reached.components.queue env _ _
  | closeRows env _ reached ih => exact ih.drive reached.components.queue env _ _
  | arrivals env _ _ reached _ ih => exact ih.drive reached.components.queue env _ _
  | addSource env _ _ reached _ ih => exact ih.drive reached.components.queue env _ _
  | nextArrival env _ _ reached ih => exact ih.drive reached.components.queue env _ _
  | closeArrivals env _ reached ih => exact ih.drive reached.components.queue env _ _
  | started env _ reached _ ih => exact ih.drive reached.components.queue env _ _
  | iterateAsks env _ _ reached _ ih => exact ih.drive reached.components.queue env _ _
  | nextAsk env _ _ reached ih => exact ih.drive reached.components.queue env _ _
  | closeAsks env _ reached ih => exact ih.drive reached.components.queue env _ _
  | awaitOutcome env _ _ _ reached _ _ ih => exact ih.drive reached.components.queue env _ _
  | pass env _ ih => exact CancelledUnheld.withQueue env (ih.arrived (Arrived.pass _ _ _ _))
  | @done _ _ s env id outcome waitS reached _ _ kept _ _ _ ih =>
    refine CancelledUnheld.withQueue env ?_
    have queueReached := reached.components.queue
    cases found : s.queue.running.find? (·.task.id == id) with
    | none =>
      rw [done_none _ _ _ _ _ _ _ found]
      exact ih
    | some e =>
      by_cases deferred : outcome.stop = Stop.deferred
      · exact ih.arrived (Arrived.done_deferred _ _ _ _ _ _ _ found deferred)
      · by_cases asks : outcome.stop = Stop.asked ∧ e.cancelled = false
        · exact ih.arrived (Arrived.done_asked _ _ _ _ _ _ _ found asks.1 asks.2)
        obtain ⟨moved, ⟨rest, log, quiet⟩, after⟩ :=
          done_result cfg.queue (s.queueEnv cfg env) env.now s.queue id outcome waitS found deferred
            (ends_of_not_asks asks)
        have running : e ∈ s.queue.running := List.mem_of_find?_eq_some found
        have known : e.task.id ∈ s.queue.known :=
          queueReached.held_known (.inl ⟨e, List.mem_append_right _ running, rfl⟩)
        refine ih.recorded moved log quiet fun cancelled => ?_
        -- An `asked` end the queue records as `cancelled` is of a task its cancel marked; any other
        -- `cancelled` result is of a `cancelled` outcome, whose stop the queue does not retry.
        have stopped : cfg.queue.retryOn.contains outcome.stop = false ∨ e.cancelled = true := by
          by_cases wasAsked : outcome.stop = Stop.asked
          · rcases ends_of_not_asks asks with no | yes
            · exact absurd wasAsked no
            · exact .inr yes
          · have : outcome.stop = Stop.cancelled := by
              unfold doneResult at cancelled
              simpa [wasAsked] using cancelled
            exact .inl (kept (.inr this))
        exact ⟨by rw [doneResult_task]; exact moved.known _ known,
          by rw [doneResult_task]; exact after stopped known (queueReached.running_alone running)⟩
  | giveUp env _ ih => exact CancelledUnheld.withQueue env (ih.arrived (Arrived.giveUp _ _))
  | take _ _ _ _ _ _ ih => exact ih
  | ask _ _ _ _ _ ih => exact ih
  | emit _ _ _ _ _ _ ih => exact ih
  | @poll _ _ s key _ _ _ ih =>
    have same : (s.poll cfg key).queue = s.queue := by
      unfold PipelineState.poll
      split
      · rfl
      · split <;> rfl
    rw [same]
    exact ih
  | personNotice _ _ _ ih => exact ih
  | notify key id text _ ih => rcases notify_cases cfg _ key id text with is | is <;> rw [is] <;> exact ih
  | reserve _ _ _ _ ih => exact ih
  | stop _ ih => exact ih
  | settle _ _ _ _ ih => exact ih
  | question _ _ _ _ _ _ _ ih => exact ih
  | @pollAsk _ _ s key written _ _ _ ih => exact ih.woken (pollAsk_step cfg s key written).woken
  | handAnswer _ _ _ _ _ _ _ ih => exact ih
  | @answer _ _ s key number text _ ih => exact ih.woken (answer_step cfg s key number text).woken
  | @closeAsked _ _ s env ready now lost _ ih => exact ih.woken (closeAsked_step cfg s env ready now lost).woken
  | resume _ _ _ _ _ _ => intro _ _ mem; cases mem
  | readNotices _ _ ih => exact ih
  | cancelTask env key reason reached _ ih => exact ih.cancelTask reached.components.queue env key reason
  | @deadline _ _ s env call seconds reached ih =>
    rcases deadline_cases cfg env s call seconds with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih
    · exact ih.drive reached.components.queue env _ _
  | clock env reached ih => exact ih.drive reached.components.queue env _ _
  | attach env reached ih => exact ih.drive reached.components.queue env _ _
  | dueRecorded env reached ih => exact ih.drive reached.components.queue env _ _

/-- In every state a run reaches, when the ids `uuid4` made in the current invocation do not
collide, the queue holds no task, queued or running, of the key of a `cancelled` result its log
tells of. -/
theorem Reachable.cancelled_unheld_key {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) {r : TaskResult} {a : Nat}
    (told : QueueEvent.result r a ∈ s.queue.log) (cancelled : r.stop = Stop.cancelled) :
    ∀ e ∈ s.queue.queued ++ s.queue.running, e.task.key ≠ r.task.key := by
  intro e mem same
  have wired := h.wired apart
  have rDrawn : (r.task.id, r.task.key) ∈ PipelineState.drawn ids := (wired.given.log _ told).1.2.1.drawn
  have eDrawn : (e.task.id, e.task.key) ∈ PipelineState.drawn ids := by
    rcases List.mem_append.mp mem with queued | running
    · exact (wired.given.queued e queued).2.1.drawn
    · exact (wired.given.running e running).2.1.drawn
  have pairs := eq_of_nodup_map (·.2) h.keys_drawn eDrawn rDrawn same
  simp only [Prod.mk.injEq] at pairs
  exact (h.cancelled_unheld r a told cancelled).2 e mem pairs.1

/-- In every state a run reaches, when the ids `uuid4` made in the current invocation do not
collide, a result of a key that the queue holds a task of, queued or running, is not `cancelled`:
the queue holds a task of its key after it only as one it retried. -/
theorem Reachable.retried_uncancelled {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) {r : TaskResult} {a : Nat}
    (told : QueueEvent.result r a ∈ s.queue.log) {e : QueueEntry} (held : e ∈ s.queue.queued ++ s.queue.running)
    (same : e.task.key = r.task.key) : r.stop ≠ Stop.cancelled :=
  fun cancelled => h.cancelled_unheld_key apart told cancelled e held same

end PipelineState

/-- info: 'Contraagent.PipelineState.Reachable.retried_uncancelled' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.retried_uncancelled

end Contraagent
