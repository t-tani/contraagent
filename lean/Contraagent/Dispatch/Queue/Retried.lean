import Contraagent.Dispatch.Queue.Entries

/-!
# A result the queue does not retry leaves it

The queue retries a result by its stop alone (`done`): a running task that ends with a stop of
`retryOn` waits again, first in the queue, when the result is retryable, the task started one
attempt, no box of it is past its deadline and no cancel marked it; every other result waits to
finish, and its task is no longer queued or running. An asked end of a task no cancel marked
reports no result. A cancel of a queued task takes it out of
the queue, and its result, `cancelled`, waits to finish. The queue takes no task of an id it
knows (`Moved.unheld`). So in every state the queue reaches, of every `result` event its log
tells of whose stop is not one to retry, the queue knows the task's id and holds no task of it,
queued or running (`Reachable.unretried_unheld`); a task the queue holds after a result of its
id is one it retried, and the result's stop is one of `retryOn` (`Reachable.held_retried`).

Whether an ok outcome may have a stop to retry is not the queue's to decide: it retries by the
stop alone, whatever the runner returned.
-/

namespace Contraagent

namespace QueueState

/-- The queue knows the id `id` and holds no task of it, queued or running. -/
def Unheld (s : QueueState) (id : String) : Prop :=
  id ∈ s.known ∧ ∀ e ∈ s.queued ++ s.running, e.task.id ≠ id

/-- Of every `result` event the log tells of whose stop is not one of `retryOn`, the queue
knows the task's id and holds no task of it. -/
def UnretriedUnheld (retryOn : List Stop) (s : QueueState) : Prop :=
  ∀ r a, QueueEvent.result r a ∈ s.log → retryOn.contains r.stop = false → s.Unheld r.task.id

/-- A function of the queue that keeps what `Moved` says, and whose events tell of a result
whose stop is not one to retry only of a task whose id the queue knows and holds no more. -/
theorem UnretriedUnheld.moved {retryOn : List Stop} {s t : QueueState} (h : UnretriedUnheld retryOn s)
    (moved : Moved s t) {added : List QueueEvent} (log : t.log = added ++ s.log)
    (new : ∀ r a, QueueEvent.result r a ∈ added → retryOn.contains r.stop = false → t.Unheld r.task.id) :
    UnretriedUnheld retryOn t := by
  intro r a mem stop
  rw [log] at mem
  rcases List.mem_append.mp mem with fresh | old
  · exact new r a fresh stop
  · exact moved.unheld (h r a old stop).1 (h r a old stop).2

/-- A function of the queue that reports no result. -/
theorem UnretriedUnheld.arrived {retryOn : List Stop} {s t : QueueState} (h : UnretriedUnheld retryOn s)
    (arrived : Arrived s t) : UnretriedUnheld retryOn t := by
  obtain ⟨added, log, quiet⟩ := arrived.quiet
  exact h.moved arrived.toMoved log fun r a mem _ => absurd (quiet _ mem) (by simp [QueueEvent.records])

/-- A function of the queue that reports one result first, then no other. -/
theorem UnretriedUnheld.recorded {retryOn : List Stop} {s t : QueueState} (h : UnretriedUnheld retryOn s)
    (moved : Moved s t) {rest : List QueueEvent} {result : TaskResult} {attempt : Nat}
    (log : t.log = rest ++ .result result attempt :: s.log) (quiet : ∀ event ∈ rest, event.records = false)
    (left : retryOn.contains result.stop = false → t.Unheld result.task.id) : UnretriedUnheld retryOn t := by
  refine h.moved moved (added := rest ++ [.result result attempt]) (by rw [log]; simp) fun r a mem stop => ?_
  rcases List.mem_append.mp mem with early | here
  · exact absurd (quiet _ early) (by simp [QueueEvent.records])
  · simp only [List.mem_singleton, QueueEvent.result.injEq] at here
    obtain ⟨rfl, rfl⟩ := here
    exact left stop

end QueueState

open QueueState

/-- In every state the queue reaches, of every `result` event its log tells of whose stop is
not one to retry, the queue knows the task's id and holds no task of it, queued or running: a
task's end that it does not retry, and a cancel of a queued task, leave no task of the id, and
the queue takes no task of an id it knows. -/
theorem Reachable.unretried_unheld {cfg : QueueConfig} {s : QueueState} (h : Reachable cfg s) :
    UnretriedUnheld cfg.retryOn s := by
  induction h with
  | start => intro _ _ mem; cases mem
  | added env s task _ ih => exact ih.arrived (Arrived.add env s task)
  | extended env s tasks _ ih => exact ih.arrived (Arrived.extend env tasks s)
  | @cancelled env s key reached ih =>
    cases found : s.queued.find? (·.task.key == key) with
    | some e =>
      obtain ⟨moved, ⟨rest, log, quiet⟩, after⟩ := cancel_queued env s key found
      have queued : e ∈ s.queued := List.mem_of_find?_eq_some found
      have known : e.task.id ∈ s.known := reached.held_known (.inl ⟨e, List.mem_append_left _ queued, rfl⟩)
      refine ih.recorded moved log quiet fun _ => ⟨moved.known _ known, after known fun q running same => ?_⟩
      exact reached.running_alone running e queued same.symm
    | none =>
      cases runs : s.running.any (·.task.key == key) with
      | true =>
        rw [cancel_running env s key found runs]
        intro r a mem stop
        obtain ⟨known, none⟩ := ih r a mem stop
        refine ⟨known, fun q held same => ?_⟩
        rcases List.mem_append.mp held with queued | running
        · exact none q (List.mem_append_left _ queued) same
        · obtain ⟨old, oldRunning, rfl⟩ := List.mem_map.mp running
          refine none old (List.mem_append_right _ oldRunning) ?_
          split at same <;> exact same
      | false =>
        rw [cancel_idle env s key found runs]
        exact ih
  | passed env now s _ ih => exact ih.arrived (Arrived.pass _ env now s)
  | @ended env now s id outcome waitS reached ih =>
    cases found : s.running.find? (·.task.id == id) with
    | none =>
      rw [done_none _ env now s id outcome waitS found]
      exact ih
    | some e =>
      by_cases deferred : outcome.stop = Stop.deferred
      · exact ih.arrived (Arrived.done_deferred _ env now s id outcome waitS found deferred)
      · by_cases asks : outcome.stop = Stop.asked ∧ e.cancelled = false
        · exact ih.arrived (Arrived.done_asked _ env now s id outcome waitS found asks.1 asks.2)
        obtain ⟨moved, ⟨rest, log, quiet⟩, after⟩ :=
          done_result _ env now s id outcome waitS found deferred (ends_of_not_asks asks)
        have running : e ∈ s.running := List.mem_of_find?_eq_some found
        have known : e.task.id ∈ s.known := reached.held_known (.inl ⟨e, List.mem_append_right _ running, rfl⟩)
        exact ih.recorded moved log quiet fun stop =>
          ⟨by rw [doneResult_task]; exact moved.known _ known,
            by rw [doneResult_task]; exact after (doneResult_retry asks stop) known (reached.running_alone running)⟩
  | gaveUp env s _ ih => exact ih.arrived (Arrived.giveUp env s)
  | woken s key question _ ih => exact ih.arrived (Arrived.wake s key question)

/-- In every state the queue reaches, a task it holds, queued or running, after a `result` event
of its id is one it retried: the result's stop is one of `retryOn`. -/
theorem Reachable.held_retried {cfg : QueueConfig} {s : QueueState} (h : Reachable cfg s) {r : TaskResult}
    {a : Nat} (told : QueueEvent.result r a ∈ s.log) {e : QueueEntry} (held : e ∈ s.queued ++ s.running)
    (same : e.task.id = r.task.id) : cfg.retryOn.contains r.stop = true := by
  cases stop : cfg.retryOn.contains r.stop with
  | true => rfl
  | false => exact absurd same ((h.unretried_unheld r a told stop).2 e held)

/-- info: 'Contraagent.Reachable.held_retried' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Reachable.held_retried

end Contraagent
