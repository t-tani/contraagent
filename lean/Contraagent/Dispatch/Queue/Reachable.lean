import Contraagent.Dispatch.Queue

/-!
# The states a queue reaches

The states the theorems about the queue speak of, and what holds of a task as it starts:
the queue takes only the fingerprint of the task its runner gives then (`QueueEnv.started`),
so the task that starts has the id, the key, the dependencies and the claims of the task
the queue held. The theorems therefore assume nothing of the runner.
-/

namespace Contraagent

/-- A task as it starts has the key the queue held it by. -/
theorem QueueEnv.started_key (env : QueueEnv) (task : Task) : (env.started task).key = task.key := rfl

/-- A task as it starts comes after the tasks it came after. -/
theorem QueueEnv.started_after (env : QueueEnv) (task : Task) : (env.started task).after = task.after := rfl

/-- A task as it starts has the id the queue held it by. -/
theorem QueueEnv.started_id (env : QueueEnv) (task : Task) : (env.started task).id = task.id := rfl

/-- A task as it starts claims the names it claimed. -/
theorem QueueEnv.started_claims (env : QueueEnv) (task : Task) : (env.started task).claims = task.claims := rfl

/-- The states a queue reaches: it starts empty, and each step is something it is told
(`add`, `extend`, `cancel`), a pass, a task's end, or giving up what nothing can launch,
at any time and with any answers of its callbacks. -/
inductive Reachable (cfg : QueueConfig) : QueueState → Prop where
  | start : Reachable cfg {}
  | added (env : QueueEnv) (s : QueueState) (task : Task) :
      Reachable cfg s → Reachable cfg (add env s task).1
  | extended (env : QueueEnv) (s : QueueState) (tasks : List Task) :
      Reachable cfg s → Reachable cfg (extend env s tasks)
  | cancelled (env : QueueEnv) (s : QueueState) (key : Key) :
      Reachable cfg s → Reachable cfg (cancel env s key).1
  | passed (env : QueueEnv) (now : Time) (s : QueueState) :
      Reachable cfg s → Reachable cfg (pass cfg env now s)
  | ended (env : QueueEnv) (now : Time) (s : QueueState) (id : String)
      (outcome : Outcome) (waitS : Duration) :
      Reachable cfg s → Reachable cfg (done cfg env now s id outcome waitS)
  | gaveUp (env : QueueEnv) (s : QueueState) :
      Reachable cfg s → Reachable cfg (giveUp env s)
  | woken (s : QueueState) (key : Key) (question : Nat) :
      Reachable cfg s → Reachable cfg (wake s key question)

namespace QueueState

/-- The result of a running task, as `done` records it: of a run that stopped `asked`, which ends
the attempt only of a task a cancel marked, the result `cancelled`. -/
def doneResult (e : QueueEntry) (outcome : Outcome) : TaskResult :=
  { task := e.task, ok := outcome.ok && outcome.stop != Stop.asked,
    stop := if outcome.stop == Stop.asked then Stop.cancelled else outcome.stop, cause := outcome.cause,
    retryable := outcome.retryable }

theorem doneResult_task (e : QueueEntry) (outcome : Outcome) : (doneResult e outcome).task = e.task := rfl

/-- An ok result `done` records is of an ok outcome. -/
theorem doneResult_ok {e : QueueEntry} {outcome : Outcome} (ok : (doneResult e outcome).ok = true) :
    outcome.ok = true := by
  unfold doneResult at ok
  simp only [Bool.and_eq_true] at ok
  exact ok.1

/-- An ok result `done` records keeps what the runner promises of an ok outcome: its stop is not
one to retry. -/
theorem doneResult_kept {retryOn : List Stop} {e : QueueEntry} {outcome : Outcome}
    (kept : outcome.ok = true → retryOn.contains outcome.stop = false) :
    (doneResult e outcome).ok = true → retryOn.contains (doneResult e outcome).stop = false := by
  intro ok
  unfold doneResult at ok ⊢
  simp only [Bool.and_eq_true, bne_iff_ne, ne_eq] at ok
  simp only [beq_iff_eq, ok.2, ↓reduceIte]
  exact kept ok.1

end QueueState

/-- A cancelled task was not skipped. -/
theorem stops_cancelled_skipped : Stop.cancelled ≠ Stop.skipped := by decide

/-- An attempt goes on or does not. -/
theorem QueueEntry.not_both {e : QueueEntry} (isNone : e.question.isNone = true) (isSome : e.question.isSome = true) :
    False := by
  cases h : e.question <;> simp_all

end Contraagent
