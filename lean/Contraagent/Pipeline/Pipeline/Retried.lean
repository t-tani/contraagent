import Contraagent.Pipeline.Pipeline.Results
import Contraagent.Dispatch.Queue.Retried

/-!
# A result the queue retried is not ok

A runner returns an ok outcome only with a stop the queue does not retry, a premise of a task's
end (`PipelineState.Reachable.done`); a cancel of a queued task gives the result `cancelled`,
which is not ok; and no other call of the queue reports a result. So of every `result` event in
the queue's log of a state a run reaches, an ok result has a stop the queue does not retry
(`Reachable.results_kept`). The queue knows the id of such a result and holds no task of it,
queued or running (`Reachable.unretried_unheld` of the queue). The tasks of one key have one
id, when the ids `uuid4` made in the invocation do not collide, so the queue holds no task of
the key of an ok result any more (`Reachable.ok_unheld`): a result of a key that the queue
holds a task of afterwards, as it holds a task it retried, is not ok
(`Reachable.retried_failed`).
-/

namespace Contraagent

variable {cause : CancelCause}

namespace PipelineState

open QueueState

/-- Of every `result` event of a queue's log, an ok result has a stop the queue does not retry. -/
def ResultsKept (retryOn : List Stop) (log : List QueueEvent) : Prop :=
  ∀ r a, QueueEvent.result r a ∈ log → r.ok = true → retryOn.contains r.stop = false

theorem ResultsKept.append {retryOn : List Stop} {log : List QueueEvent} (h : ResultsKept retryOn log)
    {added : List QueueEvent} (new : ResultsKept retryOn added) : ResultsKept retryOn (added ++ log) := by
  intro r a mem ok
  rcases List.mem_append.mp mem with fresh | old
  · exact new r a fresh ok
  · exact h r a old ok

/-- Events none of which tells of a result. -/
theorem resultsKept_quiet {retryOn : List Stop} {added : List QueueEvent}
    (quiet : ∀ event ∈ added, event.records = false) : ResultsKept retryOn added :=
  fun _ _ mem _ => absurd (quiet _ mem) (by simp [QueueEvent.records])

/-- Events that tell of one result first, then of no other. -/
theorem resultsKept_one {retryOn : List Stop} {rest : List QueueEvent} {result : TaskResult} {attempt : Nat}
    (quiet : ∀ event ∈ rest, event.records = false)
    (kept : result.ok = true → retryOn.contains result.stop = false) :
    ResultsKept retryOn (rest ++ [.result result attempt]) := by
  intro r a mem ok
  rcases List.mem_append.mp mem with early | here
  · exact absurd (quiet _ early) (by simp [QueueEvent.records])
  · simp only [List.mem_singleton, QueueEvent.result.injEq] at here
    obtain ⟨rfl, rfl⟩ := here
    exact kept ok

/-- A call of the queue that reports no result, with what the run does with its events. -/
theorem ResultsKept.arrived {cfg : PipelineConfig} {s : PipelineState} (h : ResultsKept cfg.queue.retryOn s.queue.log)
    (env : PipelineEnv) {q : QueueState} (arrived : Arrived s.queue q) :
    ResultsKept cfg.queue.retryOn (s.withQueue cfg env q).queue.log := by
  rw [withQueue_log]
  obtain ⟨added, log, quiet⟩ := arrived.quiet
  rw [log]
  exact h.append (resultsKept_quiet quiet)

/-- A cancel of the driver, as the run gives it to the queue: of a queued task, the result
`cancelled`, which is not ok. -/
theorem ResultsKept.tellCancel {cfg : PipelineConfig} {s : PipelineState} (h : ResultsKept cfg.queue.retryOn s.queue.log)
    (env : PipelineEnv) (key : Key) : ResultsKept cfg.queue.retryOn (s.tellCancel cfg env key).queue.log := by
  have queue : (s.tellCancel cfg env key).queue.log = (Contraagent.cancel (s.queueEnv cfg env) s.queue key).1.log := by
    unfold PipelineState.tellCancel
    dsimp only
    split <;> exact withQueue_log _ _ _ _
  rw [queue]
  cases found : s.queue.queued.find? (·.task.key == key) with
  | some e =>
    obtain ⟨_, ⟨rest, log, quiet⟩, _⟩ := cancel_queued (s.queueEnv cfg env) s.queue key found
    rw [log, show rest ++ .result (TaskResult.cancelled e.task) e.attemptOn :: s.queue.log
      = (rest ++ [.result (TaskResult.cancelled e.task) e.attemptOn]) ++ s.queue.log by simp]
    exact h.append (resultsKept_one quiet fun no => by simp [TaskResult.cancelled] at no)
  | none =>
    cases runs : s.queue.running.any (·.task.key == key) with
    | true => rw [cancel_running _ s.queue key found runs]; exact h
    | false => rw [cancel_idle _ s.queue key found runs]; exact h

theorem ResultsKept.cancelTask {cfg : PipelineConfig} {s : PipelineState} (h : ResultsKept cfg.queue.retryOn s.queue.log)
    (env : PipelineEnv) (key : Key) (reason : String) :
    ResultsKept cfg.queue.retryOn (s.cancelTask cfg env key reason cause).1.queue.log :=
  cancelTask_induct (fun t => ResultsKept cfg.queue.retryOn t.queue.log) h fun c =>
    ResultsKept.tellCancel (s := { s with cancels := c }) h env key

theorem ResultsKept.cancelOne {cfg : PipelineConfig} {s : PipelineState} (h : ResultsKept cfg.queue.retryOn s.queue.log)
    (env : PipelineEnv) (key : Key) : ResultsKept cfg.queue.retryOn (s.cancelOne cfg env key).queue.log :=
  h.cancelTask env key unawaitedReason

theorem ResultsKept.cancelEach {cfg : PipelineConfig} (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), ResultsKept cfg.queue.retryOn s.queue.log →
      ResultsKept cfg.queue.retryOn (keys.foldl (PipelineState.cancelOne cfg env) s).queue.log := by
  intro keys
  induction keys with
  | nil => intro s h; exact h
  | cons key rest ih => intro s h; exact ih _ (h.cancelOne env key)

/-- A call of the driver, with what the run gives the queue of it. -/
theorem ResultsKept.drive {cfg : PipelineConfig} {s : PipelineState} (h : ResultsKept cfg.queue.retryOn s.queue.log)
    (env : PipelineEnv) (driver : FlowDriverState) (made : List Task) :
    ResultsKept cfg.queue.retryOn (s.drive cfg env driver made).queue.log := by
  unfold PipelineState.drive
  dsimp only
  exact ResultsKept.cancelEach env _ _
    (ResultsKept.arrived (s := (s.withDriver cfg env driver)) h env (Arrived.extend _ _ _))

/-- In every state a run reaches, of every `result` event of the queue's log, an ok result has a
stop the queue does not retry: a runner returns an ok outcome only with such a stop, and a
cancel's result is not ok. -/
theorem Reachable.results_kept {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) : ResultsKept cfg.queue.retryOn s.queue.log := by
  induction h with
  | start => intro _ _ mem; cases mem
  | @called _ _ s env call decl unit asked after params node _ made _ ih =>
    rw [taskCall_called made]
    exact ResultsKept.drive (s := { s with graph := (s.graphCall call decl unit asked after params).1, made := env.task :: s.made }) ih env _ _
  | @refused _ _ s env call decl unit asked after params why _ refused ih =>
    rw [taskCall_refused refused]
    exact ih
  | pass env _ ih => exact ih.arrived env (Arrived.pass _ _ _ _)
  | @done _ _ s env id outcome waitS _ _ _ kept _ _ _ ih =>
    rw [withQueue_log]
    cases found : s.queue.running.find? (·.task.id == id) with
    | none =>
      rw [done_none _ _ _ _ _ _ _ found]
      exact ih
    | some e =>
      by_cases deferred : outcome.stop = Stop.deferred
      · obtain ⟨added, log, quiet⟩ := (Arrived.done_deferred _ _ _ _ _ _ _ found deferred).quiet
        rw [log]
        exact ih.append (resultsKept_quiet quiet)
      · by_cases asks : outcome.stop = Stop.asked ∧ e.cancelled = false
        · obtain ⟨added, log, quiet⟩ := (Arrived.done_asked _ _ _ _ _ _ _ found asks.1 asks.2).quiet
          rw [log]
          exact ih.append (resultsKept_quiet quiet)
        obtain ⟨_, ⟨rest, log, quiet⟩, _⟩ :=
          done_result cfg.queue (s.queueEnv cfg env) env.now s.queue id outcome waitS found deferred
            (ends_of_not_asks asks)
        rw [log, show rest ++ .result (doneResult e outcome) e.attempt :: s.queue.log
          = (rest ++ [.result (doneResult e outcome) e.attempt]) ++ s.queue.log by simp]
        exact ih.append (resultsKept_one quiet (QueueState.doneResult_kept fun ok => kept (.inl ok)))
  | giveUp env _ ih => exact ih.arrived env (Arrived.giveUp _ _)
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
  | @pollAsk _ _ s key written _ _ _ ih => rw [(pollAsk_step cfg s key written).shape]; exact ih
  | handAnswer _ _ _ _ _ _ _ ih => exact ih
  | @answer _ _ s key number text _ ih => rw [(answer_step cfg s key number text).shape]; exact ih
  | @closeAsked _ _ s env ready now lost _ ih => rw [(closeAsked_step cfg s env ready now lost).shape]; exact ih
  | resume _ _ _ _ _ _ => intro _ _ mem; cases mem
  | readNotices _ _ ih => exact ih
  | cancelTask env key reason _ _ ih => exact ih.cancelTask env key reason
  | @deadline _ _ s env call seconds inside _ ih =>
    rcases deadline_cases cfg env s call seconds inside with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih
    · exact ih.drive _ _ _
  | _ => rename_i ih; exact ih.drive _ _ _

/-- In every state a run reaches, when the ids `uuid4` made in the current invocation do not
collide, the queue holds no task, queued or running, of the key of an ok result its log tells
of: the queue did not retry it, so it holds no task of its id (`Reachable.unretried_unheld`),
and every task of the key is the one the graph made of it, with the one id `uuid4` made for it. -/
theorem Reachable.ok_unheld {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) {r : TaskResult} {a : Nat}
    (told : QueueEvent.result r a ∈ s.queue.log) (ok : r.ok = true) :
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
  exact (h.components.queue.unretried_unheld r a told (h.results_kept r a told ok)).2 e mem pairs.1

/-- In every state a run reaches, when the ids `uuid4` made in the current invocation do not
collide, a result of a key that the queue holds a task of, queued or running, is not ok: the
queue holds a task of its key after it only as one it retried. -/
theorem Reachable.retried_failed {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) {r : TaskResult} {a : Nat}
    (told : QueueEvent.result r a ∈ s.queue.log) {e : QueueEntry} (held : e ∈ s.queue.queued ++ s.queue.running)
    (same : e.task.key = r.task.key) : r.ok = false := by
  cases ok : r.ok with
  | false => rfl
  | true => exact absurd same (h.ok_unheld apart told ok e held)

end PipelineState

/-- info: 'Contraagent.PipelineState.Reachable.retried_failed' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.retried_failed

end Contraagent
