import Contraagent.Pipeline.Pipeline.Results
import Contraagent.Dispatch.Flow.Settles

/-!
# A run does not wait for what nothing will answer

The queue's loop ends when no task is queued or running and no flow call runs. A flow call
that waits for what nothing will answer would keep it going for ever; the driver closes such
flow calls (`closeStuck`) when nothing may answer them, and a key the driver gave the queue
may answer one until its result was given.

In every state a run reaches once the run attached the driver to the queue, for the queue's loop
runs only from then on, once the queue holds no task (none queued, running or waiting to finish)
and the driver keeps no result, no key is open (`Reachable.none_open`); before the attach the keys
of the tasks flow code created wait in the driver's outbox, open: the queue
accepted a task of every key the driver gave it (`Wired.queued`), a task the queue accepted is
held or finished (`Contraagent.Reachable.idsOnce`), and the result of each task that finished
reached the driver (`Wired.results`) and, kept no more, was given to the flow code, which makes
its key done. A task that finished is of the key of the task the queue accepted with its id,
when the ids `uuid4` made in the invocation do not collide. So once the driver keeps no row either, and
no open `Arrivals` waits for a deadline the clock is still to give, one settle ends every flow call,
unless flow code creates a task or a flow call in it (`Reachable.settles`, with the driver's
`settle_ends`). A flow call that waits for a deadline is not stuck: the clock step gives the deadline
once its time passes, and wakes it (`Pipeline/Pipeline/Deadlines.lean`).

A run whose flow code creates a bounded number of tasks and of flow calls, and whose tasks
emit a bounded number of rows, therefore ends: the queue's own work and the results and rows
the driver gives are bounded by the tasks the graph made and the caps of their rows
(`Reachable.work_bounded` in `Pipeline/Pipeline/Work.lean`), and each settle after both ends the
flow calls or brings new work.
-/

namespace Contraagent

namespace PipelineState

/-- Once the run attached the driver, the queue holds no task and the driver keeps no result, no
key is open: every task the driver gave the queue has given its result to the flow code. -/
theorem Reachable.none_open {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup)
    (attached : s.driver.attached = true) (queued : s.queue.queued = []) (running : s.queue.running = []) (settling : s.queue.settling = [])
    (results : s.driver.results = []) (replayed : s.driver.replayed = []) : s.driver.«open» = [] := by
  have wired := h.wired apart
  have parts := h.components
  cases opened : s.driver.«open» with
  | nil => rfl
  | cons key rest =>
    have mem : key ∈ s.driver.«open» := by rw [opened]; exact List.mem_cons_self
    obtain ⟨queuedKey, undone⟩ := FlowDriverState.open_queued parts.driver.keys mem
    have sent : key ∈ s.driver.sent := by
      rw [← List.mem_reverse, parts.driver.sent_all attached]
      exact queuedKey
    obtain ⟨task, its, told⟩ := wired.queued key sent
    have accepted : 0 < acceptedOf task.id s.queue.log :=
      List.countP_pos_iff.mpr ⟨_, told, by simp⟩
    have lower := (parts.queue.idsOnce task.id).1
    simp only [idCount, queued, running, settling, List.countP_nil] at lower
    have finished : 0 < finishedOf task.id s.queue.log := by omega
    obtain ⟨event, held, same⟩ := List.countP_pos_iff.mp finished
    cases event with
    | finished result =>
      obtain ⟨⟨_, calledResult, _⟩, plain⟩ := wired.given.log _ held
      have drawnResult := calledResult.drawn
      have drawnTask := (wired.given.log _ told).1.2.1.drawn
      change (result.task.id, result.task.key) ∈ PipelineState.drawn ids at drawnResult
      change (task.id, task.key) ∈ PipelineState.drawn ids at drawnTask
      have sameId : result.task.id = task.id := by simpa using same
      have apartDrawn : ((PipelineState.drawn ids).map (·.1)).Nodup := by rw [drawn_ids]; exact apart
      have pairs := eq_of_nodup_map (·.1) apartDrawn drawnResult drawnTask sameId
      have sameKey : result.task.key = key := by
        simp only [Prod.mk.injEq] at pairs
        rw [pairs.2, its]
      have own : result.stop ≠ Stop.duplicateKey := by simpa [QueueEvent.refused] using plain
      have reported : key ∈ finishedKeys s.queue.log := mem_finishedKeys.mpr ⟨result, held, own, sameKey⟩
      have given : key ∈ s.driver.resultKeys := wired.results.symm.subset reported
      unfold FlowDriverState.resultKeys at given
      rw [results, replayed] at given
      simp only [List.map_nil, List.append_nil] at given
      have done := wired.own.2.2 key given
      rw [undone] at done
      cases done
    | _ => simp at same

/-- In a run attached to its queue, whose queue holds no task and whose results and rows were all
given, while a flow call runs and no callback is ready: the driver closes the flow calls, and after their turn,
when none of their code creates a flow call or a task, no flow call runs. The queue's loop
then ends. -/
theorem Reachable.settles {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup)
    (attached : s.driver.attached = true)
    (queued : s.queue.queued = []) (running : s.queue.running = []) (settling : s.queue.settling = [])
    (results : s.driver.results = []) (replayed : s.driver.replayed = []) (kept : s.driver.kept = [])
    (alive : s.driver.alive = true) (deadlines : s.driver.deadlinePending = false) :
    (s.driver.closeStuck false).2 = true
      ∧ ∀ t, FlowDriverState.Unwinds (s.driver.closeStuck false).1 t → (t.endStuck false).alive = false := by
  have closes : (s.driver.closeStuck false).2 = true := by
    have opened := h.none_open apart attached queued running settling results replayed
    have runs : (s.driver.running == 0) = false := by
      unfold FlowDriverState.alive at alive
      have positive : s.driver.running > 0 := by simpa using alive
      simp
      omega
    simp [FlowDriverState.closeStuck, FlowDriverState.answerable, results, replayed, opened, runs, kept, deadlines]
  exact ⟨closes, fun t turn => FlowDriverState.settle_ends h.components.driver false closes turn⟩

end PipelineState

/-- info: 'Contraagent.PipelineState.Reachable.none_open' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.none_open

/-- info: 'Contraagent.PipelineState.Reachable.settles' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.settles

end Contraagent
