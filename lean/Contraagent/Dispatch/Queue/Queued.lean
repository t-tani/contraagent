import Contraagent.Dispatch.Queue.Runs

/-!
# A task's start, result, end and deferral follow its queued event

Of the events of the queue's log that tell of a task's start, of its result, of its end, of its
deferral or of its asked end, each follows an event that tells of a task of the same key as queued
(`QueuedFirst`). The queue puts a key in flight only as it reports a task of the key queued
(`addCore`), so every key in flight is one its log tells of as queued. It reports a start only of a
queued task, and a result, an end, a deferral or an asked end only of a task it holds, queued,
running, taken out of the queue to be deferred, or with a result that waits to finish, and the key
of each is in flight (`KeysOnce`); a refused duplicate, whose key is the other task's, is not
reported ended. Every function of `Queue.lean` keeps this (`EndsQueued`), so it holds in every
state the queue reaches (`Reachable.queued_first`), whatever the callbacks answer.
-/

namespace Contraagent

/-- Whether a log tells of a task of `key` as queued. -/
def QueuedIn (key : Key) (log : List QueueEvent) : Prop :=
  ∃ task, task.key = key ∧ QueueEvent.queued task ∈ log

/-- The key of the task an event tells of the start, the result, the end, the deferral or the
asked end of. -/
def QueueEvent.followsKey : QueueEvent → Option Key
  | .start task _ _ _ => some task.key
  | .result r _ => some r.task.key
  | .asked task _ => some task.key
  | .ended r _ => some r.task.key
  | .deferred task _ => some task.key
  | _ => none

/-- An event that tells of the result, the end, the deferral or the asked end of a task of `key`
tells of a task of `key` as `followsKey` reads it. -/
theorem QueueEvent.endsKey_follows {event : QueueEvent} {key : Key} (ends : event.endsKey = some key) :
    event.followsKey = some key := by
  cases event <;> simp_all [QueueEvent.endsKey, QueueEvent.followsKey]

/-- Of a log, the latest event first: every event that tells of the start, the result, the end,
the deferral or the asked end of a task follows one that tells of a task of its key as queued. -/
def QueuedFirst : List QueueEvent → Prop
  | [] => True
  | event :: rest => (∀ key, event.followsKey = some key → QueuedIn key rest) ∧ QueuedFirst rest

theorem QueuedIn.cons {key : Key} {log : List QueueEvent} (h : QueuedIn key log) (event : QueueEvent) :
    QueuedIn key (event :: log) :=
  let ⟨task, its, told⟩ := h
  ⟨task, its, List.mem_cons_of_mem _ told⟩

/-- Of a log with an event in it, what it shows before that event: the event follows one that
tells of a task of its key as queued. -/
theorem QueuedFirst.of_split : ∀ {later : List QueueEvent} {event : QueueEvent} {earlier : List QueueEvent},
    QueuedFirst (later ++ event :: earlier) → ∀ key, event.followsKey = some key → QueuedIn key earlier
  | [], _, _, h => h.1
  | _ :: later, _, _, h => QueuedFirst.of_split (later := later) h.2

namespace QueueState

/-- What the queue keeps: every key in flight is of a task its log tells of as queued, and every
start, result, end and deferral its log tells of follows a queued event of its key. -/
structure EndsQueued (s : QueueState) : Prop where
  inflight : ∀ key ∈ s.inflight, QueuedIn key s.log
  first : QueuedFirst s.log

/-- A state with the log of `s`, whose keys in flight are among those of `s`. -/
theorem EndsQueued.same {s t : QueueState} (h : EndsQueued s) (log : t.log = s.log)
    (inflight : ∀ key ∈ t.inflight, key ∈ s.inflight) : EndsQueued t :=
  ⟨fun key mem => by rw [log]; exact h.inflight key (inflight key mem), by rw [log]; exact h.first⟩

/-- Reporting an event that tells of a start, a result, an end or a deferral only of a key the
log tells of as queued. -/
theorem EndsQueued.report {s : QueueState} (h : EndsQueued s) (event : QueueEvent)
    (queued : ∀ key, event.followsKey = some key → QueuedIn key s.log) : EndsQueued (s.report event) :=
  ⟨fun key mem => (h.inflight key mem).cons event, ⟨queued, h.first⟩⟩

/-- Reporting an event that tells of no start, result, end or deferral. -/
theorem EndsQueued.quiet {s : QueueState} (h : EndsQueued s) (event : QueueEvent) (none : event.followsKey = none) :
    EndsQueued (s.report event) :=
  h.report event fun key its => by rw [none] at its; cases its

theorem EndsQueued.push {s : QueueState} (h : EndsQueued s) (result : TaskResult) (attempt : Nat) :
    EndsQueued (s.push result attempt) :=
  h.same rfl fun _ mem => mem

theorem EndsQueued.dequeue {s : QueueState} (h : EndsQueued s) (id : String) : EndsQueued (s.dequeue id) :=
  h.same rfl fun _ mem => mem

/-! ## A task the queue holds is of a key its log tells of as queued -/

/-- A key of a task the queue holds, or has taken out of the queue, is in flight. -/
theorem _root_.Contraagent.KeysOnce.inflight_of {s : QueueState} {limbo : List Task} (h : KeysOnce s limbo)
    {key : Key} (held : 1 ≤ keyCount key s + limbo.countP (·.key == key)) : key ∈ s.inflight := by
  have base := h key
  unfold flightBound at base
  split at base
  · assumption
  · omega

theorem EndsQueued.held {s : QueueState} {limbo : List Task} (h : EndsQueued s) (keys : KeysOnce s limbo)
    {key : Key} (held : 1 ≤ keyCount key s + limbo.countP (·.key == key)) : QueuedIn key s.log :=
  h.inflight key (keys.inflight_of held)

theorem EndsQueued.queuedHeld {s : QueueState} {limbo : List Task} (h : EndsQueued s) (keys : KeysOnce s limbo)
    {q : QueueEntry} (mem : q ∈ s.queued) : QueuedIn q.task.key s.log :=
  h.held keys (by
    have : 0 < s.queued.countP (·.task.key == q.task.key) := List.countP_pos_iff.mpr ⟨q, mem, by simp⟩
    simp only [keyCount]
    omega)

theorem EndsQueued.settled {s : QueueState} {limbo : List Task} (h : EndsQueued s) (keys : KeysOnce s limbo)
    {p : Settling} (mem : p ∈ s.settling) (plain : p.result.stop ≠ Stop.duplicateKey) :
    QueuedIn p.result.task.key s.log :=
  h.held keys (by
    have : 0 < s.settling.countP (fun p' : Settling => p'.result.stop != Stop.duplicateKey
        && p'.result.task.key == p.result.task.key) := List.countP_pos_iff.mpr ⟨p, mem, by simp [plain]⟩
    simp only [keyCount]
    omega)

theorem EndsQueued.limbo {s : QueueState} {task : Task} {limbo : List Task} (h : EndsQueued s)
    (keys : KeysOnce s (task :: limbo)) : QueuedIn task.key s.log :=
  h.held keys (by simp only [List.countP_cons, beq_self_eq_true, ↓reduceIte]; omega)

/-! ## Finishing -/

theorem endsQueued_skipStartable (env : QueueEnv) :
    ∀ (ids : List String) (s : QueueState), EndsQueued s → EndsQueued (skipStartable env s ids) := by
  intro ids
  induction ids with
  | nil => intro s h; exact h
  | cons id rest ih =>
    intro s h
    unfold skipStartable
    split
    · exact ih s h
    · split
      · dsimp only
        split
        · exact ih _ ((h.dequeue id).push _ 0)
        · exact ih _ (h.same rfl fun _ mem => mem)
      · exact ih s h

theorem endsQueued_addCore (env : QueueEnv) (s : QueueState) (task : Task) (h : EndsQueued s) :
    EndsQueued (addCore env s task).1 := by
  unfold addCore
  split
  · exact h
  · dsimp only
    have known : EndsQueued { s with known := task.id :: s.known, nextSeq := s.nextSeq + 1 } :=
      h.same rfl fun _ mem => mem
    split
    · exact known.quiet _ rfl
    · have queued : EndsQueued ({ s with
          known := task.id :: s.known, nextSeq := s.nextSeq + 1, inflight := task.key :: s.inflight }.report
          (.queued task)) := by
        refine ⟨fun key mem => ?_, ⟨fun key its => by simp [QueueEvent.followsKey] at its, h.first⟩⟩
        rcases List.mem_cons.mp mem with same | old
        · exact ⟨task, same.symm, List.mem_cons_self⟩
        · exact (h.inflight key old).cons _
      split
      · exact queued.push _ 0
      · exact endsQueued_skipStartable env _ _ (queued.same rfl fun _ mem => mem)

theorem endsQueued_extendCore (env : QueueEnv) :
    ∀ (tasks : List Task) (s : QueueState), EndsQueued s → EndsQueued (extendCore env s tasks) := by
  intro tasks
  induction tasks with
  | nil => intro s h; exact h
  | cons task rest ih =>
    intro s h
    unfold extendCore
    split
    · exact ih s h
    · have added := endsQueued_addCore env s task h
      split
      · rename_i s' heq
        rw [heq] at added
        exact ih s' added
      · rename_i s' heq
        rw [heq] at added
        exact ih _ (added.push _ 0)

/-- Closing one task of a key the log tells of as queued, or a refused duplicate. -/
theorem endsQueued_finishOne (env : QueueEnv) (s : QueueState) (p : Settling) (h : EndsQueued s)
    (queued : p.result.stop ≠ Stop.duplicateKey → QueuedIn p.result.task.key s.log) :
    EndsQueued (finishOne env s p) := by
  have marked : EndsQueued (markDone s p.result) := by
    unfold markDone
    split
    · exact h
    · exact h.same rfl fun _ mem => (List.mem_filter.mp mem).1
  have ended : EndsQueued (reportEnd (markDone s p.result) p) := by
    unfold reportEnd
    dsimp only
    split
    · exact marked.quiet _ rfl
    · rename_i plain
      have notDup : p.result.stop ≠ Stop.duplicateKey := fun dup => plain (.inl (by simp [dup]))
      have log : (markDone s p.result).log = s.log := by
        unfold markDone; split <;> rfl
      have reported := marked.report (.ended p.result p.attempt) fun key its => by
        simp only [QueueEvent.followsKey, Option.some.injEq] at its
        rw [log, ← its]
        exact queued notDup
      exact reported.quiet _ rfl
  unfold finishOne
  dsimp only
  split
  · exact endsQueued_extendCore env _ _ ended
  · exact endsQueued_skipStartable env _ _ (endsQueued_extendCore env _ _ ended)

theorem endsQueued_drain (env : QueueEnv) (limbo : List Task) :
    ∀ (fuel : Nat) (s : QueueState), KeysOnce s limbo → EndsQueued s → EndsQueued (drain env fuel s) := by
  intro fuel
  induction fuel with
  | zero => intro s _ h; exact h
  | succ fuel ih =>
    intro s keys h
    unfold drain
    split
    · exact h
    · rename_i p rest heq
      apply ih _ (keysOnce_finishOne env limbo s p rest (keys.congr rfl rfl heq.symm rfl))
      refine endsQueued_finishOne env _ p (h.same rfl fun _ mem => mem) fun plain => ?_
      exact h.settled keys (by rw [heq]; exact List.mem_cons_self) plain

theorem endsQueued_settle (env : QueueEnv) (limbo : List Task) (s : QueueState) (result : TaskResult)
    (attempt : Nat) (keys : KeysOnce (s.push result attempt) limbo) (h : EndsQueued s) :
    EndsQueued (settle env s result attempt) :=
  endsQueued_drain env limbo _ _ keys (h.push _ _)

/-- Deferring a task that was taken out of the queue. -/
theorem endsQueued_defer (env : QueueEnv) (limbo : List Task) (s : QueueState) (task : Task) (why : Deferral)
    (keys : KeysOnce s (task :: limbo)) (h : EndsQueued s) : EndsQueued (defer env s task why) := by
  unfold defer
  refine endsQueued_settle env limbo _ _ 0 (keysOnce_limbo_push task _ 0 rfl (keysOnce_of_report _ keys)) ?_
  exact h.report _ fun key its => by
    simp only [QueueEvent.followsKey, Option.some.injEq] at its
    rw [← its]
    exact h.limbo keys

theorem endsQueued_deferEach (env : QueueEnv) (limbo : List Task) :
    ∀ (tasks : List (Task × Deferral)) (s : QueueState), KeysOnce s (tasks.map (·.1) ++ limbo) → EndsQueued s →
      EndsQueued (deferEach env s tasks) := by
  intro tasks
  induction tasks with
  | nil => intro s _ h; exact h
  | cons tw rest ih =>
    intro s keys h
    obtain ⟨task, why⟩ := tw
    unfold deferEach
    have keys' : KeysOnce s (task :: (rest.map (·.1) ++ limbo)) := by simpa using keys
    exact ih _ (keysOnce_defer env _ s task why keys') (endsQueued_defer env _ s task why keys' h)

theorem endsQueued_deferAll (env : QueueEnv) (limbo : List Task) (s : QueueState)
    (f : QueueEntry → Option (Task × Deferral)) (hf : ∀ e tw, f e = some tw → tw.1 = e.task)
    (keys : KeysOnce s limbo) (h : EndsQueued s) : EndsQueued (deferAll env s (s.queued.filterMap f)) := by
  have taken : KeysOnce ((s.queued.filterMap f).foldl (fun s tw => s.dequeue tw.1.id) s)
      ((s.queued.filterMap f).map (·.1) ++ limbo) := by
    rw [foldl_dequeue]
    intro key
    have base := keys key
    have taken := countP_filterMap_le f
      (fun e => (s.queued.filterMap f).any fun tw => tw.1.id == e.task.id) key s.queued (by
        intro e mem tw eq
        refine ⟨hf e tw eq, ?_⟩
        simp only [List.any_eq_true]
        exact ⟨tw, List.mem_filterMap.mpr ⟨e, mem, eq⟩, by simp [hf e tw eq]⟩)
    have parts := countP_split (fun e : QueueEntry => e.task.key == key)
      (fun e => (s.queued.filterMap f).any fun tw => tw.1.id == e.task.id) s.queued
    simp only [keyCount, flightBound, List.countP_append, List.countP_map] at base ⊢
    have same : (List.countP ((fun x => x.key == key) ∘ fun x => x.1) (s.queued.filterMap f))
        = (s.queued.filterMap f).countP (·.1.key == key) := rfl
    rw [same]
    omega
  unfold deferAll
  refine endsQueued_deferEach env limbo _ _ taken ?_
  rw [foldl_dequeue]
  exact h.same rfl fun _ mem => mem

/-! ## What the queue is told -/

theorem endsQueued_add (env : QueueEnv) (limbo : List Task) (s : QueueState) (task : Task)
    (keys : KeysOnce s limbo) (h : EndsQueued s) : EndsQueued (add env s task).1 := by
  have added := keysOnce_addCore env limbo s task keys
  have logged := endsQueued_addCore env s task h
  unfold add
  cases res : addCore env s task with
  | mk s' accepted =>
    rw [res] at added logged
    exact endsQueued_drain env limbo _ _ added logged

theorem endsQueued_extend (env : QueueEnv) (limbo : List Task) :
    ∀ (tasks : List Task) (s : QueueState), KeysOnce s limbo → EndsQueued s → EndsQueued (extend env s tasks) := by
  intro tasks
  induction tasks with
  | nil => intro s _ h; unfold extend; exact h
  | cons task rest ih =>
    intro s keys h
    unfold extend
    split
    · exact ih s keys h
    · have added := keysOnce_add env limbo s task keys
      have logged := endsQueued_add env limbo s task keys h
      split
      · rename_i s' heq
        rw [heq] at added logged
        exact ih s' added logged
      · rename_i s' heq
        rw [heq] at added logged
        have added : KeysOnce s' limbo := added
        have pushed : KeysOnce (s'.push (TaskResult.duplicateKey task) 0) limbo := by
          apply keysOnce_push
          intro key
          have := added key
          have zero : pushed (TaskResult.duplicateKey task) key = 0 := by
            simp [pushed, TaskResult.duplicateKey]
          omega
        exact ih _ (keysOnce_settle env limbo _ _ _ pushed) (endsQueued_settle env limbo _ _ _ pushed logged)

theorem endsQueued_cancel (env : QueueEnv) (limbo : List Task) (s : QueueState) (key : Key)
    (keys : KeysOnce s limbo) (h : EndsQueued s) : EndsQueued (cancel env s key).1 := by
  unfold cancel
  split
  · rename_i e found
    have mem : e ∈ s.queued := List.mem_of_find?_eq_some found
    refine endsQueued_settle env limbo _ _ _
      ((keysOnce_dequeue_push keys e mem (TaskResult.cancelled e.task) e.attempt rfl).congr rfl rfl rfl rfl) ?_
    exact (h.dequeue _).report _ fun k its => by
      simp only [QueueEvent.followsKey, TaskResult.cancelled, Option.some.injEq] at its
      rw [← its]
      exact h.queuedHeld keys mem
  · split
    · exact h.same rfl fun _ mem => mem
    · exact h

/-! ## A pass -/

theorem endsQueued_deferClosed (cfg : QueueConfig) (env : QueueEnv) (now : Time) (limbo : List Task)
    (s : QueueState) (keys : KeysOnce s limbo) (h : EndsQueued s) : EndsQueued (deferClosed cfg env now s) := by
  unfold deferClosed
  refine endsQueued_deferAll env limbo s _ ?_ keys h
  intro e tw eq
  split at eq
  · cases eq
  · obtain ⟨why, _, rfl⟩ := Option.map_eq_some_iff.mp eq
    rfl

theorem endsQueued_sweep (cfg : QueueConfig) (env : QueueEnv) (now : Time) (late : List (String × Deferral))
    (limbo : List Task) :
    ∀ (order : List QueueEntry) (w : Sweep) (s : QueueState), KeysOnce s limbo → EndsQueued s →
      EndsQueued (sweep cfg env now late order w s) := by
  intro order
  induction order with
  | nil => intro w s _ h; unfold sweep; exact h
  | cons e rest ih =>
    intro w s keys h
    unfold sweep
    split
    · split
      · dsimp only
        refine endsQueued_deferAll env limbo s _ ?_ keys h
        intro q tw eq
        split at eq
        · simp at eq
          obtain ⟨why, _, rfl⟩ := eq
          rfl
        · simp at eq
      · exact h
    · split
      · exact ih w s keys h
      · rename_i _ found isFound
        have mem : found ∈ s.queued := List.mem_of_find?_eq_some isFound
        have out := keysOnce_dequeue_limbo keys found mem
        repeat' split
        all_goals first
          | exact ih _ s keys h
          | exact ih _ _ (keysOnce_defer env limbo _ found.task _ out)
              (endsQueued_defer env limbo _ found.task _ out (h.dequeue _))
          | (refine ih _ _ ((keysOnce_limbo_run found.task _ ?_ out).congr rfl rfl rfl rfl) ?_
             · first | exact env.started_key found.task | rfl
             · have told : QueuedIn found.task.key (s.dequeue found.task.id).log := h.queuedHeld keys mem
               refine ((h.dequeue _).report _ fun key its => ?_).same rfl fun _ mem => mem
               simp only [QueueEvent.followsKey, Option.some.injEq, reduceCtorEq] at its
               all_goals (rw [← its]; exact told))

theorem endsQueued_pass (cfg : QueueConfig) (env : QueueEnv) (now : Time) (limbo : List Task) (s : QueueState)
    (keys : KeysOnce s limbo) (h : EndsQueued s) : EndsQueued (pass cfg env now s) := by
  unfold pass
  dsimp only
  have closed := keysOnce_deferClosed cfg env now limbo s keys
  have ready := keysOnce_markReady now limbo _ closed
  refine endsQueued_sweep cfg env now _ limbo _ _ _ ready ?_
  exact (endsQueued_deferClosed cfg env now limbo s keys h).same rfl fun _ mem => mem

/-! ## A task ends -/

theorem endsQueued_countThrottle (cfg : QueueConfig) (now : Time) (task : Task) (stop : Stop) {s : QueueState}
    (h : EndsQueued s) : EndsQueued (countThrottle cfg now task stop s) := by
  unfold countThrottle
  split
  · dsimp only
    split
    · exact (h.same (t := { s with
          consecThrottled := s.consecThrottled + 1, throttledUntil := some (now + cfg.throttleS) })
          rfl fun _ mem => mem).quiet _ rfl
    · exact h.same rfl fun _ mem => mem
  · exact h.same rfl fun _ mem => mem

theorem endsQueued_done (cfg : QueueConfig) (env : QueueEnv) (now : Time) (limbo : List Task) (s : QueueState)
    (id : String) (outcome : Outcome) (waitS : Duration) (keys : KeysOnce s limbo) (h : EndsQueued s) :
    EndsQueued (done cfg env now s id outcome waitS) := by
  unfold done
  split
  · exact h
  · rename_i _ e found
    have mem : e ∈ s.running := List.mem_of_find?_eq_some found
    have ide : e.task.id = id := by simpa using List.find?_some found
    have out := keysOnce_unrun keys e mem
    rw [ide] at out
    have outQueued : EndsQueued { s with running := s.running.filter (·.task.id != id) } :=
      h.same rfl fun _ mem => mem
    have told : QueuedIn e.task.key s.log := outQueued.limbo out
    have ends : ∀ event : QueueEvent, (∀ key, event.followsKey = some key → key = e.task.key) →
        EndsQueued ({ s with running := s.running.filter (·.task.id != id) }.report event) := fun event its =>
      outQueued.report event fun key ends => by rw [its key ends]; exact told
    dsimp only
    split
    · exact (ends _ fun key its => by simp [QueueEvent.followsKey] at its; exact its.symm).same rfl fun _ mem => mem
    split
    · refine endsQueued_settle env limbo _ _ _ (keysOnce_limbo_push e.task _ _ rfl (keysOnce_of_report _ out)) ?_
      exact ends _ fun key its => by simp [QueueEvent.followsKey] at its; exact its.symm
    · have result := ends (.result (QueueState.doneResult e outcome) e.attempt) fun key its => by simp [QueueEvent.followsKey] at its; exact its.symm
      split
      · exact ((endsQueued_countThrottle cfg now e.task outcome.stop result).quiet _ rfl).same rfl fun _ mem => mem
      · exact endsQueued_settle env limbo _ _ _
          (keysOnce_limbo_push e.task _ _ rfl (keysOnce_countThrottle cfg now e.task outcome.stop
            (keysOnce_of_report _ out)))
          (endsQueued_countThrottle cfg now e.task outcome.stop result)

theorem endsQueued_giveUp (env : QueueEnv) (limbo : List Task) (s : QueueState) (keys : KeysOnce s limbo)
    (h : EndsQueued s) : EndsQueued (giveUp env s) := by
  unfold giveUp giveUpList
  dsimp only
  refine endsQueued_deferAll env limbo s _ ?_ keys h
  intro e tw eq
  split at eq
  · cases eq
  · obtain ⟨why, _, rfl⟩ := Option.map_eq_some_iff.mp eq
    rfl

end QueueState

/-- In every state the queue reaches, every key in flight is of a task its log tells of as
queued, and every event of its log that tells of a task's start, its result, its end or its
deferral follows one that tells of a task of the same key as queued. -/
theorem Reachable.endsQueued {cfg : QueueConfig} {s : QueueState} (reached : Reachable cfg s) :
    QueueState.EndsQueued s := by
  induction reached with
  | start => exact ⟨fun _ mem => (by cases mem), trivial⟩
  | added env s task reached ih => exact QueueState.endsQueued_add env [] s task reached.keysOnce ih
  | extended env s tasks reached ih => exact QueueState.endsQueued_extend env [] tasks s reached.keysOnce ih
  | cancelled env s key reached ih => exact QueueState.endsQueued_cancel env [] s key reached.keysOnce ih
  | passed env now s reached ih => exact QueueState.endsQueued_pass _ env now [] s reached.keysOnce ih
  | ended env now s id outcome waitS reached ih =>
    exact QueueState.endsQueued_done _ env now [] s id outcome waitS reached.keysOnce ih
  | gaveUp env s reached ih => exact QueueState.endsQueued_giveUp env [] s reached.keysOnce ih
  | woken s key question _ ih => exact ih.same rfl fun _ mem => mem

/-- In every state the queue reaches, every event of its log that tells of a task's start, its
result, its end or its deferral follows one that tells of a task of the same key as queued. -/
theorem Reachable.queued_first {cfg : QueueConfig} {s : QueueState} (reached : Reachable cfg s) :
    QueuedFirst s.log :=
  reached.endsQueued.first

/-- info: 'Contraagent.Reachable.queued_first' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Reachable.queued_first

end Contraagent
