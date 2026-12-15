import Contraagent.Dispatch.Queue.Reachable

/-!
# A task's end follows its result

The queue reports a task's end (`ended`) as it finishes the task's result (`reportEnd`), and
then at once that the result finished (`finished`). The result of a task that ran, or that a
cancel took out of the queue, is one the queue reported before (`result`, its `on_result`
callback): only a task that a resume skipped ends with no `result` event. Every function of
`Queue.lean` keeps this (`EndsRecorded`): of every result that waits to finish, the log holds a
`result` event, or it is a skip, a deferral or a refused duplicate, none of which has one; of
every `ended` event of a result that is not `skipped`, the log holds a `result` event of that
result before it (`ResultFirst`); and of every `ended` event, a `finished` event of its result.
So it holds of every state the queue reaches (`Reachable.endsRecorded`), whatever the callbacks
answer.
-/

namespace Contraagent

/-- Whether a result finishes with no `result` event: of a task a resume skipped, of a deferred
task, or of a task refused as a duplicate. -/
def TaskResult.unrecorded (r : TaskResult) : Prop :=
  r.stop = Stop.skipped ∨ r.stop = Stop.deferred ∨ r.stop = Stop.duplicateKey

/-- Of a log, the latest event first: every `ended` event of a result that is not `skipped`
follows a `result` event of that result. -/
def ResultFirst : List QueueEvent → Prop
  | [] => True
  | .ended r _ :: rest => (r.stop = Stop.skipped ∨ ∃ a, QueueEvent.result r a ∈ rest) ∧ ResultFirst rest
  | _ :: rest => ResultFirst rest

/-- What the log holds of every result that waits to finish, and of every end it reports. -/
structure EndsRecorded (s : QueueState) : Prop where
  settling : ∀ p ∈ s.settling, p.result.unrecorded ∨ ∃ a, QueueEvent.result p.result a ∈ s.log
  first : ResultFirst s.log
  finished : ∀ r a, QueueEvent.ended r a ∈ s.log → QueueEvent.finished r ∈ s.log

/-- What a log says of its ends, the part of it below any events says. -/
theorem ResultFirst.suffix : ∀ {log : List QueueEvent}, ResultFirst log → ∀ {part : List QueueEvent}, part <:+ log →
    ResultFirst part
  | [], _, part, below => by rw [List.suffix_nil.mp below]; trivial
  | event :: rest, h, part, below => by
    rcases List.suffix_cons_iff.mp below with same | lower
    · rw [same]; exact h
    · have tail : ResultFirst rest := by cases event <;> first | exact h.2 | exact h
      exact tail.suffix lower

namespace EndsRecorded

/-- A state with the log of `s`, whose results that wait are among those of `s`. -/
theorem same {s t : QueueState} (h : EndsRecorded s) (log : t.log = s.log)
    (settling : ∀ p ∈ t.settling, p ∈ s.settling) : EndsRecorded t := by
  refine ⟨fun p held => ?_, ?_, fun r a told => ?_⟩
  · rw [log]; exact h.settling p (settling p held)
  · rw [log]; exact h.first
  · rw [log] at told ⊢; exact h.finished r a told

/-- Reporting an event that is no end. -/
theorem report {s : QueueState} (h : EndsRecorded s) (event : QueueEvent) (other : ∀ r a, event ≠ .ended r a) :
    EndsRecorded (s.report event) := by
  refine ⟨fun p held => ?_, ?_, fun r a told => ?_⟩
  · exact (h.settling p held).imp_right fun ⟨a, mem⟩ => ⟨a, List.mem_cons_of_mem _ mem⟩
  · show ResultFirst (event :: s.log)
    cases event with
    | ended r a => exact absurd rfl (other r a)
    | _ => exact h.first
  · rcases List.mem_cons.mp told with here | old
    · exact absurd here.symm (other r a)
    · exact List.mem_cons_of_mem _ (h.finished r a old)

/-- A result among those that wait to finish: one with no `result` event, or one whose
`result` event the log holds. -/
theorem push {s : QueueState} (h : EndsRecorded s) (result : TaskResult) (attempt : Nat)
    (ok : result.unrecorded ∨ ∃ a, QueueEvent.result result a ∈ s.log) : EndsRecorded (s.push result attempt) := by
  refine ⟨fun p held => ?_, h.first, h.finished⟩
  rcases List.mem_append.mp held with old | new
  · exact h.settling p old
  · simp only [List.mem_singleton] at new
    rw [new]
    exact ok

theorem dequeue {s : QueueState} (h : EndsRecorded s) (id : String) : EndsRecorded (s.dequeue id) :=
  h.same rfl fun _ mem => mem

end EndsRecorded

theorem skipped_unrecorded (task : Task) : (TaskResult.skipped task).unrecorded := .inl rfl

theorem deferred_unrecorded (task : Task) (why : Deferral) : (TaskResult.deferred task why).unrecorded :=
  .inr (.inl rfl)

theorem duplicate_unrecorded (task : Task) : (TaskResult.duplicateKey task).unrecorded := .inr (.inr rfl)

/-! ## Finishing -/

theorem EndsRecorded.skipStartable (env : QueueEnv) :
    ∀ (ids : List String) (s : QueueState), EndsRecorded s → EndsRecorded (Contraagent.skipStartable env s ids) := by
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
        · exact ih _ ((h.dequeue id).push _ 0 (.inl (skipped_unrecorded _)))
        · exact ih _ (h.same rfl fun _ mem => mem)
      · exact ih s h

theorem EndsRecorded.addCore (env : QueueEnv) {s : QueueState} (h : EndsRecorded s) (task : Task) :
    EndsRecorded (Contraagent.addCore env s task).1 := by
  unfold Contraagent.addCore
  split
  · exact h
  · have knows : EndsRecorded { s with known := task.id :: s.known, nextSeq := s.nextSeq + 1 } :=
      h.same rfl fun _ mem => mem
    dsimp only
    split
    · exact knows.report _ fun _ _ no => by cases no
    · have flying : EndsRecorded
          { s with known := task.id :: s.known, nextSeq := s.nextSeq + 1, inflight := task.key :: s.inflight } :=
        h.same rfl fun _ mem => mem
      have queued := flying.report (.queued task) fun _ _ no => by cases no
      split
      · exact queued.push _ 0 (.inl (skipped_unrecorded _))
      · exact EndsRecorded.skipStartable env [task.id] _ (queued.same rfl fun _ mem => mem)

theorem EndsRecorded.extendCore (env : QueueEnv) :
    ∀ (tasks : List Task) (s : QueueState), EndsRecorded s → EndsRecorded (Contraagent.extendCore env s tasks) := by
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
        exact ih _ (added.push _ 0 (.inl (duplicate_unrecorded _)))

theorem EndsRecorded.markDone {s : QueueState} (h : EndsRecorded s) (result : TaskResult) :
    EndsRecorded (Contraagent.markDone s result) := by
  unfold Contraagent.markDone
  split
  · exact h
  · exact h.same rfl fun _ mem => mem

/-- Reporting a task's end, of a result with no `result` event or one whose `result` event the
log holds: an `ended` event, when there is one, and then at once its `finished` event. -/
theorem EndsRecorded.reportEnd {s : QueueState} (h : EndsRecorded s) (p : Settling)
    (ok : p.result.unrecorded ∨ ∃ a, QueueEvent.result p.result a ∈ s.log) :
    EndsRecorded (Contraagent.reportEnd s p) := by
  unfold Contraagent.reportEnd
  dsimp only
  split
  · exact h.report _ fun _ _ no => by cases no
  · rename_i plain
    have notDuplicate : p.result.stop ≠ Stop.duplicateKey := fun eq => plain (by simp [eq])
    have notDeferred : p.result.stop ≠ Stop.deferred := fun eq => plain (by simp [eq])
    refine ⟨fun q held => ?_, ?_, fun r a told => ?_⟩
    · exact (h.settling q held).imp_right fun ⟨a, mem⟩ =>
        ⟨a, List.mem_cons_of_mem _ (List.mem_cons_of_mem _ mem)⟩
    · refine ⟨?_, h.first⟩
      rcases ok with (skipped | deferred | duplicate) | logged
      · exact .inl skipped
      · exact absurd deferred notDeferred
      · exact absurd duplicate notDuplicate
      · exact .inr logged
    · rcases List.mem_cons.mp told with here | rest
      · cases here
      · rcases List.mem_cons.mp rest with here | old
        · cases here
          exact List.mem_cons_self
        · exact List.mem_cons_of_mem _ (List.mem_cons_of_mem _ (h.finished r a old))

theorem EndsRecorded.finishOne (env : QueueEnv) {s : QueueState} (h : EndsRecorded s) (p : Settling)
    (ok : p.result.unrecorded ∨ ∃ a, QueueEvent.result p.result a ∈ s.log) :
    EndsRecorded (Contraagent.finishOne env s p) := by
  have marked : (Contraagent.markDone s p.result).log = s.log := by
    unfold Contraagent.markDone
    split <;> rfl
  have ended := (h.markDone p.result).reportEnd p (by rw [marked]; exact ok)
  unfold Contraagent.finishOne
  dsimp only
  have followed := EndsRecorded.extendCore env (env.followUp p.result) _ ended
  split
  · exact followed
  · exact EndsRecorded.skipStartable env _ _ followed

theorem EndsRecorded.drain (env : QueueEnv) :
    ∀ (fuel : Nat) (s : QueueState), EndsRecorded s → EndsRecorded (Contraagent.drain env fuel s) := by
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
      have taken : EndsRecorded { s with settling := rest } :=
        h.same rfl fun q mem => by rw [heq]; exact List.mem_cons_of_mem _ mem
      exact ih _ (taken.finishOne env p head)

theorem EndsRecorded.settle (env : QueueEnv) {s : QueueState} (h : EndsRecorded s) (result : TaskResult)
    (attempt : Nat) (ok : result.unrecorded ∨ ∃ a, QueueEvent.result result a ∈ s.log) :
    EndsRecorded (Contraagent.settle env s result attempt) :=
  EndsRecorded.drain env _ _ (h.push result attempt ok)

theorem EndsRecorded.defer (env : QueueEnv) {s : QueueState} (h : EndsRecorded s) (task : Task) (why : Deferral) :
    EndsRecorded (Contraagent.defer env s task why) := by
  unfold Contraagent.defer
  exact (h.report _ fun _ _ no => by cases no).settle env _ 0 (.inl (deferred_unrecorded _ _))

theorem EndsRecorded.deferEach (env : QueueEnv) :
    ∀ (tasks : List (Task × Deferral)) (s : QueueState), EndsRecorded s →
      EndsRecorded (Contraagent.deferEach env s tasks) := by
  intro tasks
  induction tasks with
  | nil => intro s h; exact h
  | cons tw rest ih =>
    intro s h
    unfold Contraagent.deferEach
    exact ih _ (h.defer env tw.1 tw.2)

theorem EndsRecorded.deferAll (env : QueueEnv) {s : QueueState} (h : EndsRecorded s)
    (tasks : List (Task × Deferral)) : EndsRecorded (Contraagent.deferAll env s tasks) := by
  unfold Contraagent.deferAll
  have taken : ∀ (tasks : List (Task × Deferral)) (s : QueueState), EndsRecorded s →
      EndsRecorded (tasks.foldl (fun s tw => s.dequeue tw.1.id) s) := by
    intro tasks
    induction tasks with
    | nil => intro s h; exact h
    | cons tw rest ih => intro s h; exact ih _ (h.dequeue tw.1.id)
  exact EndsRecorded.deferEach env tasks _ (taken tasks s h)

/-! ## What the queue is told -/

theorem EndsRecorded.add (env : QueueEnv) {s : QueueState} (h : EndsRecorded s) (task : Task) :
    EndsRecorded (Contraagent.add env s task).1 :=
  EndsRecorded.drain env _ _ (h.addCore env task)

theorem EndsRecorded.extend (env : QueueEnv) :
    ∀ (tasks : List Task) (s : QueueState), EndsRecorded s → EndsRecorded (Contraagent.extend env s tasks) := by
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
        exact ih _ (added.settle env _ 0 (.inl (duplicate_unrecorded _)))

/-- A cancel of a queued task reports its result, then finishes it. -/
theorem EndsRecorded.cancel (env : QueueEnv) {s : QueueState} (h : EndsRecorded s) (key : Key) :
    EndsRecorded (Contraagent.cancel env s key).1 := by
  unfold Contraagent.cancel
  split
  · exact ((h.dequeue _).report _ fun _ _ no => by cases no).settle env _ _ (.inr ⟨_, List.mem_cons_self⟩)
  · split
    · exact h.same rfl fun _ mem => mem
    · exact h

/-! ## A pass -/

theorem EndsRecorded.markReady {s : QueueState} (h : EndsRecorded s) (now : Time) :
    EndsRecorded (Contraagent.markReady now s) :=
  h.same rfl fun _ mem => mem

theorem EndsRecorded.deferClosed (env : QueueEnv) {s : QueueState} (h : EndsRecorded s) (cfg : QueueConfig)
    (now : Time) : EndsRecorded (Contraagent.deferClosed cfg env now s) :=
  h.deferAll env _

theorem EndsRecorded.sweep (env : QueueEnv) (cfg : QueueConfig) (now : Time) (late : List (String × Deferral)) :
    ∀ (order : List QueueEntry) (w : Sweep) (s : QueueState), EndsRecorded s →
      EndsRecorded (Contraagent.sweep cfg env now late order w s) := by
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
          | exact ih _ _ (((h.dequeue found.task.id).report _ fun _ _ no => by cases no).same rfl fun _ mem => mem)

theorem EndsRecorded.pass (env : QueueEnv) {s : QueueState} (h : EndsRecorded s) (cfg : QueueConfig) (now : Time) :
    EndsRecorded (Contraagent.pass cfg env now s) := by
  unfold Contraagent.pass
  dsimp only
  exact EndsRecorded.sweep env cfg now _ _ _ _ ((h.deferClosed env cfg now).markReady now)

/-! ## A task ends -/

theorem countThrottle_log (cfg : QueueConfig) (now : Time) (task : Task) (stop : Stop) (s : QueueState) :
    ∀ event ∈ s.log, event ∈ (Contraagent.countThrottle cfg now task stop s).log := by
  intro event held
  unfold Contraagent.countThrottle
  split
  · dsimp only
    split
    · exact List.mem_cons_of_mem _ held
    · exact held
  · exact held

theorem EndsRecorded.countThrottle {s : QueueState} (h : EndsRecorded s) (cfg : QueueConfig) (now : Time)
    (task : Task) (stop : Stop) : EndsRecorded (Contraagent.countThrottle cfg now task stop s) := by
  unfold Contraagent.countThrottle
  split
  · dsimp only
    split
    · have kept : EndsRecorded
          { s with consecThrottled := s.consecThrottled + 1, throttledUntil := some (now + cfg.throttleS) } :=
        h.same rfl fun _ mem => mem
      exact kept.report _ fun _ _ no => by cases no
    · exact h.same rfl fun _ mem => mem
  · exact h.same rfl fun _ mem => mem

/-- A task's end reports its result, then finishes it, or queues it again; a deferred one
finishes as a deferral, and an asked one is queued again with no result. -/
theorem EndsRecorded.done (env : QueueEnv) {s : QueueState} (h : EndsRecorded s) (cfg : QueueConfig) (now : Time)
    (id : String) (outcome : Outcome) (waitS : Duration) :
    EndsRecorded (Contraagent.done cfg env now s id outcome waitS) := by
  unfold Contraagent.done
  split
  · exact h
  · rename_i _ e _
    have out : EndsRecorded { s with running := s.running.filter (·.task.id != id) } :=
      h.same rfl fun _ mem => mem
    dsimp only
    generalize hr : ({
        task := e.task, ok := outcome.ok && outcome.stop != Stop.asked,
        stop := if outcome.stop == Stop.asked then Stop.cancelled else outcome.stop, cause := outcome.cause,
        retryable := outcome.retryable } : TaskResult) = result
    split
    · exact (out.report _ fun _ _ no => by cases no).same rfl fun _ mem => mem
    split
    · rename_i deferred
      have stop : result.stop = Stop.deferred := by
        have d : outcome.stop = Stop.deferred := by simpa using deferred
        rw [← hr]
        simp [d]
        decide
      exact (out.report _ fun _ _ no => by cases no).settle env _ _ (.inl (.inr (.inl stop)))
    · have reported := out.report (.result result e.attempt) fun _ _ no => by cases no
      have counted := reported.countThrottle cfg now e.task outcome.stop
      have logged := countThrottle_log cfg now e.task outcome.stop
        ({ s with running := s.running.filter (·.task.id != id) }.report (.result result e.attempt))
        (.result result e.attempt) List.mem_cons_self
      generalize Contraagent.countThrottle cfg now e.task outcome.stop
        ({ s with running := s.running.filter (·.task.id != id) }.report (.result result e.attempt)) = c
        at counted logged ⊢
      split
      · exact (counted.report _ fun _ _ no => by cases no).same rfl fun _ mem => mem
      · exact counted.settle env _ _ (.inr ⟨_, logged⟩)

theorem EndsRecorded.giveUp (env : QueueEnv) {s : QueueState} (h : EndsRecorded s) :
    EndsRecorded (Contraagent.giveUp env s) := by
  unfold Contraagent.giveUp Contraagent.giveUpList
  exact h.deferAll env _

/-- In every state the queue reaches, every result that waits to finish has its `result` event
or none is reported of it, every `ended` event of a result that is not `skipped` follows the
`result` event of that result, and every `ended` event has the `finished` event of its result. -/
theorem Reachable.endsRecorded {cfg : QueueConfig} {s : QueueState} (h : Reachable cfg s) : EndsRecorded s := by
  induction h with
  | start => exact ⟨(fun _ mem => nomatch mem), trivial, (fun _ _ mem => nomatch mem)⟩
  | added env s task _ ih => exact ih.add env task
  | extended env s tasks _ ih => exact EndsRecorded.extend env tasks s ih
  | cancelled env s key _ ih => exact ih.cancel env key
  | passed env now s _ ih => exact ih.pass env cfg now
  | ended env now s id outcome waitS _ ih => exact ih.done env cfg now id outcome waitS
  | gaveUp env s _ ih => exact ih.giveUp env
  | woken s key question _ ih => exact ih.same rfl fun _ mem => mem

/-- info: 'Contraagent.Reachable.endsRecorded' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Reachable.endsRecorded

end Contraagent
