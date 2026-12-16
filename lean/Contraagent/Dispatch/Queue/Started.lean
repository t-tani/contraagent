import Contraagent.Dispatch.Queue.Entries
import Contraagent.Dispatch.Queue.Capacity
import Contraagent.Dispatch.Queue.After

/-!
# A task a pass starts runs after the pass

Of the description of the work queue: only a pass reports that a task starts (`start`). Every
other function of `Queue.lean` adds no `start` event to the log (`Calm`): queueing tasks,
finishing results, deferring, cancelling, ending a running task, giving up and waking. A pass
moves a queued task to the running tasks as it reports the task's start, with the mark the task
had while queued, and nothing a pass does after that takes a running task out. So each task whose
start a pass reports runs after the pass, unmarked when no queued task was marked
(`StartsRun`, `QueueState.startsRun_pass`); no queued task is marked in a state the queue reaches
(`Reachable.unmarked`).
-/

namespace Contraagent

namespace QueueState

/-! ## A function that reports no start -/

/-- `t` adds to the log of `s` events none of which tells of a start. -/
def Calm (s t : QueueState) : Prop :=
  ∃ added, t.log = added ++ s.log ∧ ∀ event ∈ added, event.isStart = false

theorem Calm.of {s t : QueueState} (added : List QueueEvent) (log : t.log = added ++ s.log)
    (quiet : ∀ event ∈ added, event.isStart = false) : Calm s t :=
  ⟨added, log, quiet⟩

theorem Calm.refl (s : QueueState) : Calm s s :=
  ⟨[], rfl, fun _ mem => nomatch mem⟩

/-- A state with the log of `s`. -/
theorem Calm.same {s t : QueueState} (log : t.log = s.log) : Calm s t :=
  ⟨[], by rw [log]; rfl, fun _ mem => nomatch mem⟩

theorem Calm.trans {s t u : QueueState} (first : Calm s t) (second : Calm t u) : Calm s u := by
  obtain ⟨a, isA, quietA⟩ := first
  obtain ⟨b, isB, quietB⟩ := second
  refine ⟨b ++ a, by rw [isB, isA, List.append_assoc], fun event mem => ?_⟩
  rcases List.mem_append.mp mem with inB | inA
  · exact quietB event inB
  · exact quietA event inA

theorem Calm.skipStartable (env : QueueEnv) :
    ∀ (ids : List String) (s : QueueState), Calm s (Contraagent.skipStartable env s ids) := by
  intro ids
  induction ids with
  | nil => intro s; exact Calm.refl s
  | cons id rest ih =>
    intro s
    unfold Contraagent.skipStartable
    split
    · exact ih s
    · split
      · dsimp only
        split
        · exact (Calm.same rfl).trans (ih _)
        · exact (Calm.same rfl).trans (ih _)
      · exact ih s

theorem Calm.addCore (env : QueueEnv) (s : QueueState) (task : Task) : Calm s (Contraagent.addCore env s task).1 := by
  unfold Contraagent.addCore
  split
  · exact Calm.refl s
  · dsimp only
    split
    · exact Calm.of [.duplicateKeyRefused task] rfl (by simp [QueueEvent.isStart])
    · split
      · exact Calm.of [.queued task] rfl (by simp [QueueEvent.isStart])
      · exact (Calm.of [.queued task] rfl (by simp [QueueEvent.isStart])).trans (Calm.skipStartable env [task.id] _)

theorem Calm.extendCore (env : QueueEnv) :
    ∀ (tasks : List Task) (s : QueueState), Calm s (Contraagent.extendCore env s tasks) := by
  intro tasks
  induction tasks with
  | nil => intro s; exact Calm.refl s
  | cons task rest ih =>
    intro s
    unfold Contraagent.extendCore
    split
    · exact ih s
    · have core := Calm.addCore env s task
      split
      · rename_i t accepted is
        rw [is] at core
        exact core.trans (ih _)
      · rename_i t refused is
        rw [is] at core
        exact (core.trans (Calm.same rfl)).trans (ih _)

theorem Calm.markDone (s : QueueState) (result : TaskResult) : Calm s (Contraagent.markDone s result) :=
  Calm.same (by unfold Contraagent.markDone; split <;> rfl)

theorem Calm.reportEnd (s : QueueState) (p : Settling) : Calm s (Contraagent.reportEnd s p) := by
  unfold Contraagent.reportEnd
  dsimp only
  split
  · exact Calm.of [.finished p.result] rfl (by simp [QueueEvent.isStart])
  · exact Calm.of [.finished p.result, .ended p.result p.attempt] rfl (by simp [QueueEvent.isStart])

theorem Calm.finishOne (env : QueueEnv) (s : QueueState) (p : Settling) : Calm s (Contraagent.finishOne env s p) := by
  unfold Contraagent.finishOne
  dsimp only
  have first := ((Calm.markDone s p.result).trans (Calm.reportEnd _ p)).trans
    (Calm.extendCore env (env.followUp p.result) (Contraagent.reportEnd (Contraagent.markDone s p.result) p))
  split
  · exact first
  · exact first.trans (Calm.skipStartable env _ _)

theorem Calm.drain (env : QueueEnv) : ∀ (fuel : Nat) (s : QueueState), Calm s (Contraagent.drain env fuel s) := by
  intro fuel
  induction fuel with
  | zero => intro s; exact Calm.refl s
  | succ fuel ih =>
    intro s
    unfold Contraagent.drain
    split
    · exact Calm.refl s
    · rename_i p rest _
      exact ((Calm.same (s := s) (t := { s with settling := rest }) rfl).trans (Calm.finishOne env _ p)).trans (ih _)

theorem Calm.settle (env : QueueEnv) (s : QueueState) (result : TaskResult) (attempt : Nat) :
    Calm s (Contraagent.settle env s result attempt) :=
  (Calm.same (t := s.push result attempt) rfl).trans (Calm.drain env _ _)

theorem Calm.defer (env : QueueEnv) (s : QueueState) (task : Task) (why : Deferral) :
    Calm s (Contraagent.defer env s task why) :=
  (Calm.of [.deferred task (some why.cause)] rfl (by simp [QueueEvent.isStart])).trans (Calm.settle env _ _ _)

theorem Calm.deferEach (env : QueueEnv) :
    ∀ (tasks : List (Task × Deferral)) (s : QueueState), Calm s (Contraagent.deferEach env s tasks) := by
  intro tasks
  induction tasks with
  | nil => intro s; exact Calm.refl s
  | cons tw rest ih => intro s; exact (Calm.defer env s tw.1 tw.2).trans (ih _)

theorem Calm.dequeueEach :
    ∀ (tasks : List (Task × Deferral)) (s : QueueState), Calm s (tasks.foldl (fun s tw => s.dequeue tw.1.id) s) := by
  intro tasks
  induction tasks with
  | nil => intro s; exact Calm.refl s
  | cons tw rest ih => intro s; exact (Calm.same (t := s.dequeue tw.1.id) rfl).trans (ih _)

theorem Calm.deferAll (env : QueueEnv) (s : QueueState) (tasks : List (Task × Deferral)) :
    Calm s (Contraagent.deferAll env s tasks) :=
  (Calm.dequeueEach tasks s).trans (Calm.deferEach env tasks _)

theorem Calm.add (env : QueueEnv) (s : QueueState) (task : Task) : Calm s (Contraagent.add env s task).1 :=
  (Calm.addCore env s task).trans (Calm.drain env _ _)

theorem Calm.extend (env : QueueEnv) :
    ∀ (tasks : List Task) (s : QueueState), Calm s (Contraagent.extend env s tasks) := by
  intro tasks
  induction tasks with
  | nil => intro s; exact Calm.refl s
  | cons task rest ih =>
    intro s
    unfold Contraagent.extend
    split
    · exact ih s
    · have added := Calm.add env s task
      split
      · rename_i t accepted is
        rw [is] at added
        exact added.trans (ih _)
      · rename_i t refused is
        rw [is] at added
        exact (added.trans (Calm.settle env _ _ _)).trans (ih _)

theorem Calm.cancel (env : QueueEnv) (s : QueueState) (key : Key) : Calm s (Contraagent.cancel env s key).1 := by
  unfold Contraagent.cancel
  split
  · rename_i e _
    exact (Calm.of [.result (TaskResult.cancelled e.task) e.attemptOn] rfl (by simp [QueueEvent.isStart])).trans
      (Calm.settle env _ _ _)
  · split
    · exact Calm.same rfl
    · exact Calm.refl s

theorem Calm.markReady (now : Time) (s : QueueState) : Calm s (Contraagent.markReady now s) :=
  Calm.same rfl

theorem Calm.deferClosed (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState) :
    Calm s (Contraagent.deferClosed cfg env now s) :=
  Calm.deferAll env s _

theorem Calm.countThrottle (cfg : QueueConfig) (now : Time) (task : Task) (stop : Stop) (s : QueueState) :
    Calm s (Contraagent.countThrottle cfg now task stop s) := by
  unfold Contraagent.countThrottle
  split
  · dsimp only
    split
    · exact Calm.of [.throttle task _] rfl (by simp [QueueEvent.isStart])
    · exact Calm.same rfl
  · exact Calm.same rfl

theorem Calm.done (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState) (id : String)
    (outcome : Outcome) (waitS : Duration) : Calm s (Contraagent.done cfg env now s id outcome waitS) := by
  unfold Contraagent.done
  split
  · exact Calm.refl s
  · rename_i _ e _
    dsimp only
    split
    · exact Calm.of [.asked e.task outcome.question] rfl (by simp [QueueEvent.isStart])
    split
    · exact (Calm.of [.deferred e.task outcome.cause] rfl (by simp [QueueEvent.isStart])).trans (Calm.settle env _ _ _)
    · have result := (Calm.of (s := s) (t := { s with running := s.running.filter (·.task.id != id) }.report
          (.result (QueueState.doneResult e outcome) e.attempt)) [.result (QueueState.doneResult e outcome) e.attempt]
        rfl (by simp [QueueEvent.isStart])).trans (Calm.countThrottle cfg now e.task outcome.stop _)
      split
      · exact result.trans (Calm.of [.retry e.task outcome.stop waitS] rfl (by simp [QueueEvent.isStart]))
      · exact result.trans (Calm.settle env _ _ _)

theorem Calm.giveUp (env : QueueEnv) (s : QueueState) : Calm s (Contraagent.giveUp env s) :=
  Calm.deferAll env s _

theorem Calm.wake (s : QueueState) (key : Key) (question : Nat) : Calm s (Contraagent.wake s key question) :=
  Calm.same rfl

/-! ## A pass -/

/-- Each `start` event that `t` adds to the log of `s` is of a task that `t` runs, unmarked. -/
def StartsRun (s t : QueueState) : Prop :=
  ∃ added, t.log = added ++ s.log ∧ ∀ task attempt running slots, QueueEvent.start task attempt running slots ∈ added →
    ∃ e ∈ t.running, e.task = task ∧ e.cancelled = false

theorem Calm.startsRun {s t : QueueState} (h : Calm s t) : StartsRun s t := by
  obtain ⟨added, log, quiet⟩ := h
  exact ⟨added, log, fun task attempt running slots mem => absurd (quiet _ mem) (by simp [QueueEvent.isStart])⟩

/-- Of two steps, the second of which keeps every task the first left running. -/
theorem StartsRun.trans {s t u : QueueState} (first : StartsRun s t) (second : StartsRun t u)
    (kept : ∀ e ∈ t.running, e ∈ u.running) : StartsRun s u := by
  obtain ⟨a, isA, runA⟩ := first
  obtain ⟨b, isB, runB⟩ := second
  refine ⟨b ++ a, by rw [isB, isA, List.append_assoc], fun task attempt running slots mem => ?_⟩
  rcases List.mem_append.mp mem with inB | inA
  · exact runB task attempt running slots inB
  · obtain ⟨e, held, its, unmarked⟩ := runA task attempt running slots inA
    exact ⟨e, kept e held, its, unmarked⟩

/-- What going down the order keeps, from `s` on: each start it reports is of a task that runs
after it, unmarked, and each task that ran runs after it. -/
def SweepKeeps (s t : QueueState) : Prop :=
  StartsRun s t ∧ ∀ e ∈ s.running, e ∈ t.running

/-- A first step that reports no start and keeps the running tasks. -/
theorem SweepKeeps.calm {s t u : QueueState} (first : Calm s t) (running : t.running = s.running)
    (second : SweepKeeps t u) : SweepKeeps s u :=
  ⟨first.startsRun.trans second.1 second.2, fun e mem => second.2 e (by rw [running]; exact mem)⟩

/-- A queued task, unmarked, joins the running tasks as the log tells of it: of its start, as the
task `entry` holds, or of its going on. -/
theorem SweepKeeps.start {s u : QueueState} (found : QueueEntry) (event : QueueEvent) (entry : QueueEntry)
    (mark : entry.cancelled = false)
    (its : ∀ task attempt running slots, event = .start task attempt running slots → entry.task = task)
    (second : SweepKeeps { (s.dequeue found.task.id).report event with
      running := ((s.dequeue found.task.id).report event).running ++ [entry] } u) : SweepKeeps s u := by
  refine ⟨StartsRun.trans ⟨[event], rfl, fun task attempt running slots mem => ?_⟩ second.1 second.2,
    fun e mem => second.2 e (List.mem_append_left _ mem)⟩
  rw [List.mem_singleton] at mem
  exact ⟨entry, List.mem_append_right _ (List.mem_singleton_self _), its _ _ _ _ mem.symm, mark⟩

theorem sweepKeeps_sweep (cfg : QueueConfig) (env : QueueEnv) (now : Time) (late : List (String × Deferral)) :
    ∀ (order : List QueueEntry) (w : Sweep) (s : QueueState), (∀ e ∈ s.queued, e.cancelled = false) →
      SweepKeeps s (Contraagent.sweep cfg env now late order w s) := by
  intro order
  induction order with
  | nil => intro w s _; exact ⟨(Calm.refl s).startsRun, fun _ mem => mem⟩
  | cons e rest ih =>
    intro w s unmarked
    unfold Contraagent.sweep
    split
    · split
      · exact ⟨(Calm.deferAll env s _).startsRun, fun _ mem => by rw [deferAll_running]; exact mem⟩
      · exact ⟨(Calm.refl s).startsRun, fun _ mem => mem⟩
    · split
      · exact ih w s unmarked
      · rename_i _ found isFound
        have mem : found ∈ s.queued := List.mem_of_find?_eq_some isFound
        have deferred : ∀ (w' : Sweep) (why : Deferral), SweepKeeps s
            (Contraagent.sweep cfg env now late rest w' (defer env (s.dequeue found.task.id) found.task why)) := by
          intro w' why
          have moved := (Arrived.dequeue s found.task.id).trans (Arrived.defer env _ found.task why)
          refine SweepKeeps.calm ((Calm.same (t := s.dequeue found.task.id) rfl).trans
            (Calm.defer env (s.dequeue found.task.id) found.task why)) ?_ (ih w' _ (moved.toMoved.unmarked unmarked))
          exact (defer_running env _ found.task why).trans rfl
        have started : ∀ (w' : Sweep) (event : QueueEvent) (entry : QueueEntry), entry.cancelled = found.cancelled →
            (∀ task attempt running slots, event = .start task attempt running slots → entry.task = task) →
            SweepKeeps s (Contraagent.sweep cfg env now late rest w' { (s.dequeue found.task.id).report event with
              running := ((s.dequeue found.task.id).report event).running ++ [entry] }) := by
          intro w' event entry mark its
          refine SweepKeeps.start found event entry (by rw [mark]; exact unmarked found mem) its (ih w' _ ?_)
          intro q held
          exact unmarked q (List.mem_filter.mp held).1
        repeat' split
        all_goals first
          | exact ih _ s unmarked
          | exact deferred _ _
          | (refine started _ _ _ rfl ?_
             intro _ _ _ _ is
             first | (cases is; rfl) | nomatch is)

/-- Each task whose start a pass reports runs after the pass, unmarked, when no queued task was
marked. -/
theorem startsRun_pass (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState)
    (unmarked : ∀ e ∈ s.queued, e.cancelled = false) : StartsRun s (Contraagent.pass cfg env now s) := by
  unfold Contraagent.pass
  dsimp only
  have moved := (Arrived.deferClosed cfg env now s).trans (Arrived.markReady now _)
  exact (SweepKeeps.calm ((Calm.deferClosed cfg env now s).trans (Calm.markReady now _))
    (by show (deferClosed cfg env now s).running = s.running; unfold Contraagent.deferClosed; exact deferAll_running _ _ _)
    (sweepKeeps_sweep cfg env now _ _ _ _ (moved.toMoved.unmarked unmarked))).1

end QueueState

/-- In every state the queue reaches, each task whose start a pass from it reports runs after the
pass, unmarked; no other function of the queue reports a start. -/
theorem Reachable.pass_starts_run {cfg : QueueConfig} {s : QueueState} (reached : Reachable cfg s) (env : QueueEnv)
    (now : Time) : QueueState.StartsRun s (pass cfg env now s) :=
  QueueState.startsRun_pass cfg env now s fun e mem => reached.unmarked e mem

/-- info: 'Contraagent.Reachable.pass_starts_run' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Reachable.pass_starts_run

end Contraagent
