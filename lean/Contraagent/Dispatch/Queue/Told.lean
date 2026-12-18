import Contraagent.Dispatch.Queue.Reachable

/-!
# A finished result was ended or deferred

The queue finishes a result (`finished`, its `follow_up` callback) in one place, `reportEnd`,
and reports the result's end (`ended`) immediately before it, unless the result is a refused
duplicate's or a deferral. A deferred result waits to finish only after the queue reported the
deferral of its task (`deferred`): `defer` reports it before it settles the result, and so does
`done` for an outcome with the stop `deferred`. Every function of `Queue.lean` keeps this
(`EndsTold`): of every deferred result that waits to finish, the log holds a `deferred` event of
its task; of every `finished` event of a result that is not a refused duplicate's, an `ended`
event of that result, or, of a deferred result, a `deferred` event of its task. So it holds of every
state the queue reaches (`Reachable.finished_told`), whatever the callbacks answer.
-/

namespace Contraagent

/-- What the log tells of every deferred result that waits to finish, and of every result that
finished. -/
structure EndsTold (s : QueueState) : Prop where
  settling : ∀ p ∈ s.settling, p.result.stop = Stop.deferred → ∃ c, QueueEvent.deferred p.result.task c ∈ s.log
  finished : ∀ r, QueueEvent.finished r ∈ s.log → r.stop ≠ Stop.duplicateKey →
    (∃ a, QueueEvent.ended r a ∈ s.log) ∨ r.stop = Stop.deferred ∧ ∃ c, QueueEvent.deferred r.task c ∈ s.log

namespace EndsTold

/-- What a log tells of a result's end, a log that holds all its events tells too. -/
theorem told_mono {log more : List QueueEvent} (sub : ∀ e ∈ log, e ∈ more) {r : TaskResult}
    (told : (∃ a, QueueEvent.ended r a ∈ log) ∨ r.stop = Stop.deferred ∧ ∃ c, QueueEvent.deferred r.task c ∈ log) :
    (∃ a, QueueEvent.ended r a ∈ more) ∨ r.stop = Stop.deferred ∧ ∃ c, QueueEvent.deferred r.task c ∈ more :=
  told.imp (fun ⟨a, mem⟩ => ⟨a, sub _ mem⟩) fun ⟨stop, c, mem⟩ => ⟨stop, c, sub _ mem⟩

/-- A state with the log of `s`, whose results that wait are among those of `s`. -/
theorem same {s t : QueueState} (h : EndsTold s) (log : t.log = s.log)
    (settling : ∀ p ∈ t.settling, p ∈ s.settling) : EndsTold t := by
  refine ⟨fun p held deferred => ?_, fun r told own => ?_⟩
  · rw [log]; exact h.settling p (settling p held) deferred
  · rw [log] at told ⊢; exact h.finished r told own

/-- Reporting an event that is no `finished` event. -/
theorem report {s : QueueState} (h : EndsTold s) (event : QueueEvent) (other : ∀ r, event ≠ .finished r) :
    EndsTold (s.report event) := by
  refine ⟨fun p held deferred => ?_, fun r told own => ?_⟩
  · obtain ⟨c, mem⟩ := h.settling p held deferred
    exact ⟨c, List.mem_cons_of_mem _ mem⟩
  · rcases List.mem_cons.mp told with here | old
    · exact absurd here.symm (other r)
    · exact told_mono (fun _ mem => List.mem_cons_of_mem _ mem) (h.finished r old own)

/-- A result among those that wait to finish: one that is not deferred, or one whose task's
`deferred` event the log holds. -/
theorem push {s : QueueState} (h : EndsTold s) (result : TaskResult) (attempt : Nat)
    (ok : result.stop = Stop.deferred → ∃ c, QueueEvent.deferred result.task c ∈ s.log) :
    EndsTold (s.push result attempt) := by
  refine ⟨fun p held => ?_, h.finished⟩
  rcases List.mem_append.mp held with old | new
  · exact h.settling p old
  · simp only [List.mem_singleton] at new
    rw [new]
    exact ok

theorem dequeue {s : QueueState} (h : EndsTold s) (id : String) : EndsTold (s.dequeue id) :=
  h.same rfl fun _ mem => mem

theorem skipped_undeferred (task : Task) : (TaskResult.skipped task).stop ≠ Stop.deferred := by
  show Stop.skipped ≠ Stop.deferred
  decide

theorem duplicate_undeferred (task : Task) : (TaskResult.duplicateKey task).stop ≠ Stop.deferred := by
  show Stop.duplicateKey ≠ Stop.deferred
  decide

theorem cancelled_undeferred (task : Task) : (TaskResult.cancelled task).stop ≠ Stop.deferred := by
  show Stop.cancelled ≠ Stop.deferred
  decide

end EndsTold

/-! ## Finishing -/

theorem EndsTold.skipStartable (env : QueueEnv) :
    ∀ (ids : List String) (s : QueueState), EndsTold s → EndsTold (Contraagent.skipStartable env s ids) := by
  intro ids
  induction ids with
  | nil => intro s h; exact h
  | cons id rest ih =>
    intro s h
    unfold Contraagent.skipStartable
    split
    · exact ih s h
    · split
      · dsimp only
        split
        · exact ih _ ((h.dequeue id).push _ 0 fun eq => absurd eq (EndsTold.skipped_undeferred _))
        · exact ih _ (h.same rfl fun _ mem => mem)
      · exact ih s h

theorem EndsTold.addCore (env : QueueEnv) {s : QueueState} (h : EndsTold s) (task : Task) :
    EndsTold (Contraagent.addCore env s task).1 := by
  unfold Contraagent.addCore
  split
  · exact h
  · have knows : EndsTold { s with known := task.id :: s.known, nextSeq := s.nextSeq + 1 } :=
      h.same rfl fun _ mem => mem
    dsimp only
    split
    · exact knows.report _ fun _ no => by cases no
    · have flying : EndsTold
          { s with known := task.id :: s.known, nextSeq := s.nextSeq + 1, inflight := task.key :: s.inflight } :=
        h.same rfl fun _ mem => mem
      have queued := flying.report (.queued task) fun _ no => by cases no
      split
      · exact queued.push _ 0 fun eq => absurd eq (EndsTold.skipped_undeferred _)
      · exact EndsTold.skipStartable env [task.id] _ (queued.same rfl fun _ mem => mem)

theorem EndsTold.extendCore (env : QueueEnv) :
    ∀ (tasks : List Task) (s : QueueState), EndsTold s → EndsTold (Contraagent.extendCore env s tasks) := by
  intro tasks
  induction tasks with
  | nil => intro s h; exact h
  | cons task rest ih =>
    intro s h
    unfold Contraagent.extendCore
    split
    · exact ih s h
    · have added := h.addCore env task
      split
      · rename_i s' heq
        rw [heq] at added
        exact ih _ added
      · rename_i s' heq
        rw [heq] at added
        exact ih _ (added.push _ 0 fun eq => absurd eq (EndsTold.duplicate_undeferred _))

theorem EndsTold.markDone {s : QueueState} (h : EndsTold s) (result : TaskResult) :
    EndsTold (Contraagent.markDone s result) := by
  unfold Contraagent.markDone
  split
  · exact h
  · exact h.same rfl fun _ mem => mem

/-- Reporting a task's end, of a result that is not deferred or whose task's `deferred` event
the log holds: an `ended` event, when there is one, and then at once its `finished` event. -/
theorem EndsTold.reportEnd {s : QueueState} (h : EndsTold s) (p : Settling)
    (ok : p.result.stop = Stop.deferred → ∃ c, QueueEvent.deferred p.result.task c ∈ s.log) :
    EndsTold (Contraagent.reportEnd s p) := by
  unfold Contraagent.reportEnd
  dsimp only
  split
  · rename_i quiet
    refine ⟨fun q held deferred => ?_, fun r told own => ?_⟩
    · obtain ⟨c, mem⟩ := h.settling q held deferred
      exact ⟨c, List.mem_cons_of_mem _ mem⟩
    · rcases List.mem_cons.mp told with here | old
      · cases here
        simp only [beq_iff_eq] at quiet
        rcases quiet with duplicate | deferred
        · exact absurd duplicate own
        · obtain ⟨c, mem⟩ := ok deferred
          exact .inr ⟨deferred, c, List.mem_cons_of_mem _ mem⟩
      · exact EndsTold.told_mono (fun _ mem => List.mem_cons_of_mem _ mem) (h.finished r old own)
  · refine ⟨fun q held deferred => ?_, fun r told own => ?_⟩
    · obtain ⟨c, mem⟩ := h.settling q held deferred
      exact ⟨c, List.mem_cons_of_mem _ (List.mem_cons_of_mem _ mem)⟩
    · rcases List.mem_cons.mp told with here | rest
      · cases here
        exact .inl ⟨p.attempt, List.mem_cons_of_mem _ List.mem_cons_self⟩
      · rcases List.mem_cons.mp rest with here | old
        · cases here
        · exact EndsTold.told_mono (fun _ mem => List.mem_cons_of_mem _ (List.mem_cons_of_mem _ mem))
            (h.finished r old own)

theorem EndsTold.finishOne (env : QueueEnv) {s : QueueState} (h : EndsTold s) (p : Settling)
    (ok : p.result.stop = Stop.deferred → ∃ c, QueueEvent.deferred p.result.task c ∈ s.log) :
    EndsTold (Contraagent.finishOne env s p) := by
  have marked : (Contraagent.markDone s p.result).log = s.log := by
    unfold Contraagent.markDone
    split <;> rfl
  have ended := (h.markDone p.result).reportEnd p (by rw [marked]; exact ok)
  unfold Contraagent.finishOne
  dsimp only
  have followed := EndsTold.extendCore env (env.followUp p.result) _ ended
  split
  · exact followed
  · exact EndsTold.skipStartable env _ _ followed

theorem EndsTold.drain (env : QueueEnv) :
    ∀ (fuel : Nat) (s : QueueState), EndsTold s → EndsTold (Contraagent.drain env fuel s) := by
  intro fuel
  induction fuel with
  | zero => intro s h; exact h
  | succ fuel ih =>
    intro s h
    unfold Contraagent.drain
    split
    · exact h
    · rename_i p rest heq
      have head := h.settling p (by rw [heq]; exact List.mem_cons_self)
      have taken : EndsTold { s with settling := rest } :=
        h.same rfl fun q mem => by rw [heq]; exact List.mem_cons_of_mem _ mem
      exact ih _ (taken.finishOne env p head)

theorem EndsTold.settle (env : QueueEnv) {s : QueueState} (h : EndsTold s) (result : TaskResult)
    (attempt : Nat) (ok : result.stop = Stop.deferred → ∃ c, QueueEvent.deferred result.task c ∈ s.log) :
    EndsTold (Contraagent.settle env s result attempt) :=
  EndsTold.drain env _ _ (h.push result attempt ok)

/-- A deferral reports the `deferred` event of its task, then finishes the deferred result. -/
theorem EndsTold.defer (env : QueueEnv) {s : QueueState} (h : EndsTold s) (task : Task) (why : Deferral) :
    EndsTold (Contraagent.defer env s task why) := by
  unfold Contraagent.defer
  exact (h.report _ fun _ no => by cases no).settle env _ 0 fun _ => ⟨some why.cause, List.mem_cons_self⟩

theorem EndsTold.deferEach (env : QueueEnv) :
    ∀ (tasks : List (Task × Deferral)) (s : QueueState), EndsTold s →
      EndsTold (Contraagent.deferEach env s tasks) := by
  intro tasks
  induction tasks with
  | nil => intro s h; exact h
  | cons tw rest ih =>
    intro s h
    unfold Contraagent.deferEach
    exact ih _ (h.defer env tw.1 tw.2)

theorem EndsTold.deferAll (env : QueueEnv) {s : QueueState} (h : EndsTold s)
    (tasks : List (Task × Deferral)) : EndsTold (Contraagent.deferAll env s tasks) := by
  unfold Contraagent.deferAll
  have taken : ∀ (tasks : List (Task × Deferral)) (s : QueueState), EndsTold s →
      EndsTold (tasks.foldl (fun s tw => s.dequeue tw.1.id) s) := by
    intro tasks
    induction tasks with
    | nil => intro s h; exact h
    | cons tw rest ih => intro s h; exact ih _ (h.dequeue tw.1.id)
  exact EndsTold.deferEach env tasks _ (taken tasks s h)

/-! ## What the queue is told -/

theorem EndsTold.add (env : QueueEnv) {s : QueueState} (h : EndsTold s) (task : Task) :
    EndsTold (Contraagent.add env s task).1 :=
  EndsTold.drain env _ _ (h.addCore env task)

theorem EndsTold.extend (env : QueueEnv) :
    ∀ (tasks : List Task) (s : QueueState), EndsTold s → EndsTold (Contraagent.extend env s tasks) := by
  intro tasks
  induction tasks with
  | nil => intro s h; exact h
  | cons task rest ih =>
    intro s h
    unfold Contraagent.extend
    split
    · exact ih s h
    · have added := h.add env task
      split
      · rename_i s' heq
        rw [heq] at added
        exact ih _ added
      · rename_i s' heq
        rw [heq] at added
        exact ih _ (added.settle env _ 0 fun eq => absurd eq (EndsTold.duplicate_undeferred _))

/-- A cancel of a queued task reports its result, then finishes it as `cancelled`. -/
theorem EndsTold.cancel (env : QueueEnv) {s : QueueState} (h : EndsTold s) (key : Key) :
    EndsTold (Contraagent.cancel env s key).1 := by
  unfold Contraagent.cancel
  split
  · exact ((h.dequeue _).report _ fun _ no => by cases no).settle env _ _
      fun eq => absurd eq (EndsTold.cancelled_undeferred _)
  · split
    · exact h.same rfl fun _ mem => mem
    · exact h

/-! ## A pass -/

theorem EndsTold.markReady {s : QueueState} (h : EndsTold s) (now : Time) :
    EndsTold (Contraagent.markReady now s) :=
  h.same rfl fun _ mem => mem

theorem EndsTold.deferClosed (env : QueueEnv) {s : QueueState} (h : EndsTold s) (cfg : QueueConfig)
    (now : Time) : EndsTold (Contraagent.deferClosed cfg env now s) :=
  h.deferAll env _

theorem EndsTold.sweep (env : QueueEnv) (cfg : QueueConfig) (now : Time) (late : List (String × Deferral)) :
    ∀ (order : List QueueEntry) (w : Sweep) (s : QueueState), EndsTold s →
      EndsTold (Contraagent.sweep cfg env now late order w s) := by
  intro order
  induction order with
  | nil => intro w s h; exact h
  | cons e rest ih =>
    intro w s h
    unfold Contraagent.sweep
    split
    · split
      · exact h.deferAll env _
      · exact h
    · split
      · exact ih w s h
      · rename_i _ found _
        repeat' split
        all_goals first
          | exact ih _ s h
          | exact ih _ _ ((h.dequeue found.task.id).defer env found.task _)
          | exact ih _ _ (((h.dequeue found.task.id).report _ fun _ no => by cases no).same rfl fun _ mem => mem)

theorem EndsTold.pass (env : QueueEnv) {s : QueueState} (h : EndsTold s) (cfg : QueueConfig) (now : Time) :
    EndsTold (Contraagent.pass cfg env now s) := by
  unfold Contraagent.pass
  dsimp only
  exact EndsTold.sweep env cfg now _ _ _ _ ((h.deferClosed env cfg now).markReady now)

/-! ## A task ends -/

theorem EndsTold.countThrottle {s : QueueState} (h : EndsTold s) (cfg : QueueConfig) (now : Time)
    (task : Task) (stop : Stop) : EndsTold (Contraagent.countThrottle cfg now task stop s) := by
  unfold Contraagent.countThrottle
  split
  · dsimp only
    split
    · have kept : EndsTold
          { s with consecThrottled := s.consecThrottled + 1, throttledUntil := some (now + cfg.throttleS) } :=
        h.same rfl fun _ mem => mem
      exact kept.report _ fun _ no => by cases no
    · exact h.same rfl fun _ mem => mem
  · exact h.same rfl fun _ mem => mem

/-- A task's end queues it again with no result, finishes it as a deferral after the `deferred`
event of its task, or reports its result, then queues it again or finishes it; a result it
finishes that way has a stop other than `deferred`. -/
theorem EndsTold.done (env : QueueEnv) {s : QueueState} (h : EndsTold s) (cfg : QueueConfig) (now : Time)
    (id : String) (outcome : Outcome) (waitS : Duration) :
    EndsTold (Contraagent.done cfg env now s id outcome waitS) := by
  unfold Contraagent.done
  split
  · exact h
  · rename_i _ e _
    have out : EndsTold { s with running := s.running.filter (·.task.id != id) } :=
      h.same rfl fun _ mem => mem
    dsimp only
    generalize hr : ({
        task := e.task, ok := outcome.ok && outcome.stop != Stop.asked,
        stop := if outcome.stop == Stop.asked then Stop.cancelled else outcome.stop, cause := outcome.cause,
        retryable := outcome.retryable } : TaskResult) = result
    have task : result.task = e.task := by rw [← hr]
    split
    · exact (out.report _ fun _ no => by cases no).same rfl fun _ mem => mem
    split
    · exact (out.report _ fun _ no => by cases no).settle env _ _
        fun _ => ⟨outcome.cause, by rw [task]; exact List.mem_cons_self⟩
    · rename_i notDeferred
      have stop : result.stop ≠ Stop.deferred := by
        rw [← hr]
        dsimp only
        split
        · show Stop.cancelled ≠ Stop.deferred
          decide
        · intro deferred
          exact notDeferred (by simp [deferred])
      have reported := out.report (.result result e.attempt) fun _ no => by cases no
      have counted := reported.countThrottle cfg now e.task outcome.stop
      generalize Contraagent.countThrottle cfg now e.task outcome.stop
        ({ s with running := s.running.filter (·.task.id != id) }.report (.result result e.attempt)) = c
        at counted ⊢
      split
      · exact (counted.report _ fun _ no => by cases no).same rfl fun _ mem => mem
      · exact counted.settle env _ _ fun eq => absurd eq stop

theorem EndsTold.giveUp (env : QueueEnv) {s : QueueState} (h : EndsTold s) :
    EndsTold (Contraagent.giveUp env s) := by
  unfold Contraagent.giveUp Contraagent.giveUpList
  exact h.deferAll env _

/-- In every state the queue reaches, every deferred result that waits to finish has the
`deferred` event of its task, and every `finished` event of a result that is not a refused
duplicate's has an `ended` event of that result or a `deferred` event of its task. -/
theorem Reachable.endsTold {cfg : QueueConfig} {s : QueueState} (h : Reachable cfg s) : EndsTold s := by
  induction h with
  | start => exact ⟨(fun _ mem => nomatch mem), (fun _ mem => nomatch mem)⟩
  | added env s task _ ih => exact ih.add env task
  | extended env s tasks _ ih => exact EndsTold.extend env tasks s ih
  | cancelled env s key _ ih => exact ih.cancel env key
  | passed env now s _ ih => exact ih.pass env cfg now
  | ended env now s id outcome waitS _ ih => exact ih.done env cfg now id outcome waitS
  | gaveUp env s _ ih => exact ih.giveUp env
  | woken s key question _ ih => exact ih.same rfl fun _ mem => mem

/-- In every state the queue reaches, the log tells of the end or the deferral of every task whose
result finished, but a refused duplicate's: an `ended` event of the result, or, of a deferred result,
a `deferred` event of its task. -/
theorem Reachable.finished_told {cfg : QueueConfig} {s : QueueState} (h : Reachable cfg s) {r : TaskResult}
    (told : QueueEvent.finished r ∈ s.log) (own : r.stop ≠ Stop.duplicateKey) :
    (∃ a, QueueEvent.ended r a ∈ s.log) ∨ r.stop = Stop.deferred ∧ ∃ c, QueueEvent.deferred r.task c ∈ s.log :=
  h.endsTold.finished r told own

/-- info: 'Contraagent.Reachable.finished_told' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Reachable.finished_told

end Contraagent
