import Contraagent.Dispatch.Queue.Keys

/-!
# A running task's latest word in the log is its start

Of the events of the queue's log that tell of a task of a key starting or going on, of its
result, of its end, of its deferral or of its asked end, the latest is a start or a going on
(`continued`) for the key of every running task (`runsIn`). The queue reports a start or a
going on as the task joins those that run. It reports a task's result, end, deferral or asked
end only when no task of its key runs: the task was taken out of those that run, or
was queued, taken out of the queue or waits to finish, and the queue holds one task of each
key (`KeysOnce`). Every function of `Queue.lean` keeps it, so it holds in every state the
queue reaches (`Reachable.runs_logged`).
-/

namespace Contraagent

/-- Whether a log, the latest event first, shows a task of `key` running: of the events that
tell of a task of the key starting or going on, of its result, of its end, of its deferral or
of its asked end, the latest is a start or a going on (`continued`). -/
def runsIn (key : Key) : List QueueEvent → Bool
  | [] => false
  | .start task _ _ _ :: rest => task.key == key || runsIn key rest
  | .continued task _ _ _ :: rest => task.key == key || runsIn key rest
  | .asked task _ :: rest => task.key != key && runsIn key rest
  | .result r _ :: rest => r.task.key != key && runsIn key rest
  | .ended r _ :: rest => r.task.key != key && runsIn key rest
  | .deferred task _ :: rest => task.key != key && runsIn key rest
  | .queued _ :: rest => runsIn key rest
  | .duplicateKeyRefused _ :: rest => runsIn key rest
  | .retry _ _ _ :: rest => runsIn key rest
  | .throttle _ _ :: rest => runsIn key rest
  | .finished _ :: rest => runsIn key rest

/-- The key of the task an event tells of the result, the end, the deferral or the asked end of. -/
def QueueEvent.endsKey : QueueEvent → Option Key
  | .result r _ => some r.task.key
  | .asked task _ => some task.key
  | .ended r _ => some r.task.key
  | .deferred task _ => some task.key
  | _ => none

/-- An event shows a task of `key` running after it when it starts one, or when it ends no
task of the key and the log before it showed one running. -/
theorem runsIn_cons (key : Key) (event : QueueEvent) (log : List QueueEvent) (was : runsIn key log = true)
    (other : event.endsKey ≠ some key) : runsIn key (event :: log) = true := by
  cases event <;> simp_all [runsIn, QueueEvent.endsKey]

namespace QueueState

/-- Every running task's key is one the log shows running. -/
def RunsLogged (s : QueueState) : Prop :=
  ∀ e ∈ s.running, runsIn e.task.key s.log = true

/-- A state with the log of `s` whose running tasks have keys of tasks `s` runs. -/
theorem RunsLogged.same {s t : QueueState} (h : RunsLogged s) (log : t.log = s.log)
    (running : ∀ e ∈ t.running, ∃ old ∈ s.running, old.task.key = e.task.key) : RunsLogged t := by
  intro e mem
  obtain ⟨old, held, key⟩ := running e mem
  rw [log, ← key]
  exact h old held

/-- Reporting an event that ends no task of a running task's key. -/
theorem RunsLogged.report {s : QueueState} (h : RunsLogged s) (event : QueueEvent)
    (free : ∀ e ∈ s.running, event.endsKey ≠ some e.task.key) : RunsLogged (s.report event) :=
  fun e mem => runsIn_cons _ event s.log (h e mem) (free e mem)

/-- Reporting an event that ends no task. -/
theorem RunsLogged.quiet {s : QueueState} (h : RunsLogged s) (event : QueueEvent) (none : event.endsKey = none) :
    RunsLogged (s.report event) :=
  h.report event fun _ _ => by rw [none]; exact fun no => nomatch no

theorem RunsLogged.push {s : QueueState} (h : RunsLogged s) (result : TaskResult) (attempt : Nat) :
    RunsLogged (s.push result attempt) :=
  h.same rfl fun e mem => ⟨e, mem, rfl⟩

theorem RunsLogged.dequeue {s : QueueState} (h : RunsLogged s) (id : String) : RunsLogged (s.dequeue id) :=
  h.same rfl fun e mem => ⟨e, mem, rfl⟩

/-! ## What `KeysOnce` keeps from running -/

/-- A task of a key the queue holds elsewhere, or has taken out of the queue, does not run. -/
theorem _root_.Contraagent.KeysOnce.running_free {s : QueueState} {limbo : List Task} (h : KeysOnce s limbo)
    {key : Key} (elsewhere : 1 ≤ s.queued.countP (·.task.key == key)
      + s.settling.countP (fun p => p.result.stop != Stop.duplicateKey && p.result.task.key == key)
      + limbo.countP (·.key == key)) :
    ∀ e ∈ s.running, e.task.key ≠ key := by
  intro e mem same
  have base := h key
  have runs : 0 < s.running.countP (·.task.key == key) := List.countP_pos_iff.mpr ⟨e, mem, by simp [same]⟩
  have atMost : flightBound s key ≤ 1 := by unfold flightBound; split <;> omega
  simp only [keyCount] at base
  omega

theorem _root_.Contraagent.KeysOnce.queued_free {s : QueueState} {limbo : List Task} (h : KeysOnce s limbo)
    {q : QueueEntry} (held : q ∈ s.queued) : ∀ e ∈ s.running, e.task.key ≠ q.task.key :=
  h.running_free (by
    have : 0 < s.queued.countP (·.task.key == q.task.key) := List.countP_pos_iff.mpr ⟨q, held, by simp⟩
    omega)

theorem _root_.Contraagent.KeysOnce.settling_free {s : QueueState} {limbo : List Task} (h : KeysOnce s limbo)
    {p : Settling} (held : p ∈ s.settling) (plain : p.result.stop ≠ Stop.duplicateKey) :
    ∀ e ∈ s.running, e.task.key ≠ p.result.task.key :=
  h.running_free (by
    have : 0 < s.settling.countP (fun p' : Settling => p'.result.stop != Stop.duplicateKey
        && p'.result.task.key == p.result.task.key) := List.countP_pos_iff.mpr ⟨p, held, by simp [plain]⟩
    omega)

theorem _root_.Contraagent.KeysOnce.limbo_free {s : QueueState} {task : Task} {limbo : List Task}
    (h : KeysOnce s (task :: limbo)) : ∀ e ∈ s.running, e.task.key ≠ task.key :=
  h.running_free (by simp only [List.countP_cons, beq_self_eq_true, ↓reduceIte]; omega)

/-- An event that ends the task of a key that does not run. -/
theorem endsKey_free {s : QueueState} {event : QueueEvent} {key : Key} (its : event.endsKey = some key)
    (free : ∀ e ∈ s.running, e.task.key ≠ key) : ∀ e ∈ s.running, event.endsKey ≠ some e.task.key := by
  intro e mem same
  rw [its] at same
  exact free e mem (Option.some.inj same).symm

/-! ## Finishing -/

theorem runsLogged_skipStartable (env : QueueEnv) :
    ∀ (ids : List String) (s : QueueState), RunsLogged s → RunsLogged (skipStartable env s ids) := by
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
        · exact ih _ (h.same rfl fun e mem => ⟨e, mem, rfl⟩)
      · exact ih s h

theorem runsLogged_addCore (env : QueueEnv) (s : QueueState) (task : Task) (h : RunsLogged s) :
    RunsLogged (addCore env s task).1 := by
  unfold addCore
  split
  · exact h
  · dsimp only
    have known : RunsLogged { s with known := task.id :: s.known, nextSeq := s.nextSeq + 1 } :=
      h.same rfl fun e mem => ⟨e, mem, rfl⟩
    split
    · exact known.quiet _ rfl
    · have queued := (known.same (t := { s with
          known := task.id :: s.known, nextSeq := s.nextSeq + 1, inflight := task.key :: s.inflight })
          rfl fun e mem => ⟨e, mem, rfl⟩).quiet (.queued task) rfl
      split
      · exact queued.push _ 0
      · exact runsLogged_skipStartable env _ _ (queued.same rfl fun e mem => ⟨e, mem, rfl⟩)

theorem runsLogged_extendCore (env : QueueEnv) :
    ∀ (tasks : List Task) (s : QueueState), RunsLogged s → RunsLogged (extendCore env s tasks) := by
  intro tasks
  induction tasks with
  | nil => intro s h; exact h
  | cons task rest ih =>
    intro s h
    unfold extendCore
    split
    · exact ih s h
    · have added := runsLogged_addCore env s task h
      split
      · rename_i s' heq
        rw [heq] at added
        exact ih s' added
      · rename_i s' heq
        rw [heq] at added
        exact ih _ (added.push _ 0)

/-- Closing one task whose key no running task has. -/
theorem runsLogged_finishOne (env : QueueEnv) (s : QueueState) (p : Settling) (h : RunsLogged s)
    (free : p.result.stop ≠ Stop.duplicateKey → ∀ e ∈ s.running, e.task.key ≠ p.result.task.key) :
    RunsLogged (finishOne env s p) := by
  have marked : RunsLogged (markDone s p.result) := by
    unfold markDone
    split
    · exact h
    · exact h.same rfl fun e mem => ⟨e, mem, rfl⟩
  have ended : RunsLogged (reportEnd (markDone s p.result) p) := by
    unfold reportEnd
    dsimp only
    split
    · exact marked.quiet _ rfl
    · rename_i plain
      have notDup : p.result.stop ≠ Stop.duplicateKey := fun dup => plain (.inl (by simp [dup]))
      have running : (markDone s p.result).running = s.running := by
        unfold markDone; split <;> rfl
      have reported := marked.report (.ended p.result p.attempt) (by
        rw [running]
        exact endsKey_free rfl (free notDup))
      exact reported.quiet _ rfl
  unfold finishOne
  dsimp only
  split
  · exact runsLogged_extendCore env _ _ ended
  · exact runsLogged_skipStartable env _ _ (runsLogged_extendCore env _ _ ended)

theorem runsLogged_drain (env : QueueEnv) (limbo : List Task) :
    ∀ (fuel : Nat) (s : QueueState), KeysOnce s limbo → RunsLogged s → RunsLogged (drain env fuel s) := by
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
      refine runsLogged_finishOne env _ p (h.same rfl fun e mem => ⟨e, mem, rfl⟩) fun plain => ?_
      exact keys.settling_free (by rw [heq]; exact List.mem_cons_self) plain

theorem runsLogged_settle (env : QueueEnv) (limbo : List Task) (s : QueueState) (result : TaskResult)
    (attempt : Nat) (keys : KeysOnce (s.push result attempt) limbo) (h : RunsLogged s) :
    RunsLogged (settle env s result attempt) :=
  runsLogged_drain env limbo _ _ keys (h.push _ _)

/-- Deferring a task that was taken out of the queue. -/
theorem runsLogged_defer (env : QueueEnv) (limbo : List Task) (s : QueueState) (task : Task) (why : Deferral)
    (keys : KeysOnce s (task :: limbo)) (h : RunsLogged s) : RunsLogged (defer env s task why) := by
  unfold defer
  refine runsLogged_settle env limbo _ _ 0 (keysOnce_limbo_push task _ 0 rfl (keysOnce_of_report _ keys)) ?_
  exact h.report _ (endsKey_free rfl keys.limbo_free)

theorem runsLogged_deferEach (env : QueueEnv) (limbo : List Task) :
    ∀ (tasks : List (Task × Deferral)) (s : QueueState), KeysOnce s (tasks.map (·.1) ++ limbo) → RunsLogged s →
      RunsLogged (deferEach env s tasks) := by
  intro tasks
  induction tasks with
  | nil => intro s _ h; exact h
  | cons tw rest ih =>
    intro s keys h
    obtain ⟨task, why⟩ := tw
    unfold deferEach
    have keys' : KeysOnce s (task :: (rest.map (·.1) ++ limbo)) := by simpa using keys
    exact ih _ (keysOnce_defer env _ s task why keys') (runsLogged_defer env _ s task why keys' h)

theorem runsLogged_deferAll (env : QueueEnv) (limbo : List Task) (s : QueueState)
    (f : QueueEntry → Option (Task × Deferral)) (hf : ∀ e tw, f e = some tw → tw.1 = e.task)
    (keys : KeysOnce s limbo) (h : RunsLogged s) : RunsLogged (deferAll env s (s.queued.filterMap f)) := by
  have taken : KeysOnce ((s.queued.filterMap f).foldl (fun s tw => s.dequeue tw.1.id) s)
      ((s.queued.filterMap f).map (·.1) ++ limbo) := by
    have all := keysOnce_deferAll env limbo s f hf keys
    unfold deferAll at all
    -- The keys of the tasks taken out are counted as `keysOnce_deferAll` counts them.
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
  refine runsLogged_deferEach env limbo _ _ taken ?_
  rw [foldl_dequeue]
  exact h.same rfl fun e mem => ⟨e, mem, rfl⟩

/-! ## What the queue is told -/

theorem runsLogged_add (env : QueueEnv) (limbo : List Task) (s : QueueState) (task : Task)
    (keys : KeysOnce s limbo) (h : RunsLogged s) : RunsLogged (add env s task).1 := by
  have added := keysOnce_addCore env limbo s task keys
  have logged := runsLogged_addCore env s task h
  unfold add
  cases res : addCore env s task with
  | mk s' accepted =>
    rw [res] at added logged
    exact runsLogged_drain env limbo _ _ added logged

theorem runsLogged_extend (env : QueueEnv) (limbo : List Task) :
    ∀ (tasks : List Task) (s : QueueState), KeysOnce s limbo → RunsLogged s → RunsLogged (extend env s tasks) := by
  intro tasks
  induction tasks with
  | nil => intro s _ h; unfold extend; exact h
  | cons task rest ih =>
    intro s keys h
    unfold extend
    split
    · exact ih s keys h
    · have added := keysOnce_add env limbo s task keys
      have logged := runsLogged_add env limbo s task keys h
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
        exact ih _ (keysOnce_settle env limbo _ _ _ pushed) (runsLogged_settle env limbo _ _ _ pushed logged)

theorem runsLogged_cancel (env : QueueEnv) (limbo : List Task) (s : QueueState) (key : Key)
    (keys : KeysOnce s limbo) (h : RunsLogged s) : RunsLogged (cancel env s key).1 := by
  unfold cancel
  split
  · rename_i e found
    have mem : e ∈ s.queued := List.mem_of_find?_eq_some found
    refine runsLogged_settle env limbo _ _ _
      ((keysOnce_dequeue_push keys e mem (TaskResult.cancelled e.task) e.attempt rfl).congr rfl rfl rfl rfl) ?_
    exact (h.dequeue _).report _ (endsKey_free rfl fun r held => keys.queued_free mem r held)
  · split
    · refine h.same rfl fun e mem => ?_
      obtain ⟨old, held, rfl⟩ := List.mem_map.mp mem
      refine ⟨old, held, ?_⟩
      split <;> rfl
    · exact h

/-! ## A pass -/

theorem runsLogged_deferClosed (cfg : QueueConfig) (env : QueueEnv) (now : Time) (limbo : List Task)
    (s : QueueState) (keys : KeysOnce s limbo) (h : RunsLogged s) : RunsLogged (deferClosed cfg env now s) := by
  unfold deferClosed
  refine runsLogged_deferAll env limbo s _ ?_ keys h
  intro e tw eq
  split at eq
  · cases eq
  · obtain ⟨why, _, rfl⟩ := Option.map_eq_some_iff.mp eq
    rfl

theorem runsLogged_sweep (cfg : QueueConfig) (env : QueueEnv) (now : Time) (late : List (String × Deferral))
    (limbo : List Task) :
    ∀ (order : List QueueEntry) (w : Sweep) (s : QueueState), KeysOnce s limbo → RunsLogged s →
      RunsLogged (sweep cfg env now late order w s) := by
  intro order
  induction order with
  | nil => intro w s _ h; unfold sweep; exact h
  | cons e rest ih =>
    intro w s keys h
    unfold sweep
    split
    · split
      · dsimp only
        refine runsLogged_deferAll env limbo s _ ?_ keys h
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
              (runsLogged_defer env limbo _ found.task _ out (h.dequeue _))
          | (refine ih _ _ ((keysOnce_limbo_run found.task _ ?_ out).congr rfl rfl rfl rfl) ?_
             · first | exact env.started_key found.task | rfl
             · intro r held
               rcases List.mem_append.mp held with old | new
               · exact runsIn_cons _ _ _ (h r old) (by simp [QueueEvent.endsKey])
               · simp only [List.mem_singleton] at new
                 subst new
                 simp [runsIn, QueueState.report])

theorem runsLogged_pass (cfg : QueueConfig) (env : QueueEnv) (now : Time) (limbo : List Task) (s : QueueState)
    (keys : KeysOnce s limbo) (h : RunsLogged s) : RunsLogged (pass cfg env now s) := by
  unfold pass
  dsimp only
  have closed := keysOnce_deferClosed cfg env now limbo s keys
  have ready := keysOnce_markReady now limbo _ closed
  refine runsLogged_sweep cfg env now _ limbo _ _ _ ready ?_
  exact (runsLogged_deferClosed cfg env now limbo s keys h).same rfl fun e mem => ⟨e, mem, rfl⟩

/-! ## A task ends -/

theorem runsLogged_countThrottle (cfg : QueueConfig) (now : Time) (task : Task) (stop : Stop) {s : QueueState}
    (h : RunsLogged s) : RunsLogged (countThrottle cfg now task stop s) := by
  unfold countThrottle
  split
  · dsimp only
    split
    · exact (h.same (t := { s with
          consecThrottled := s.consecThrottled + 1, throttledUntil := some (now + cfg.throttleS) })
          rfl fun e mem => ⟨e, mem, rfl⟩).quiet _ rfl
    · exact h.same rfl fun e mem => ⟨e, mem, rfl⟩
  · exact h.same rfl fun e mem => ⟨e, mem, rfl⟩

theorem runsLogged_done (cfg : QueueConfig) (env : QueueEnv) (now : Time) (limbo : List Task) (s : QueueState)
    (id : String) (outcome : Outcome) (waitS : Duration) (keys : KeysOnce s limbo) (h : RunsLogged s) :
    RunsLogged (done cfg env now s id outcome waitS) := by
  unfold done
  split
  · exact h
  · rename_i _ e found
    have mem : e ∈ s.running := List.mem_of_find?_eq_some found
    have ide : e.task.id = id := by simpa using List.find?_some found
    have out := keysOnce_unrun keys e mem
    rw [ide] at out
    have outLogged : RunsLogged { s with running := s.running.filter (·.task.id != id) } :=
      h.same rfl fun r held => ⟨r, (List.mem_filter.mp held).1, rfl⟩
    dsimp only
    split
    · exact (outLogged.report _ (endsKey_free rfl out.limbo_free)).same rfl fun r held => ⟨r, held, rfl⟩
    split
    · refine runsLogged_settle env limbo _ _ _ (keysOnce_limbo_push e.task _ _ rfl (keysOnce_of_report _ out)) ?_
      exact outLogged.report _ (endsKey_free rfl out.limbo_free)
    · split
      · exact ((runsLogged_countThrottle cfg now e.task outcome.stop
          (outLogged.report _ (endsKey_free rfl out.limbo_free))).quiet _ rfl).same rfl fun r held => ⟨r, held, rfl⟩
      · exact runsLogged_settle env limbo _ _ _
          (keysOnce_limbo_push e.task _ _ rfl (keysOnce_countThrottle cfg now e.task outcome.stop
            (keysOnce_of_report _ out)))
          (runsLogged_countThrottle cfg now e.task outcome.stop (outLogged.report _ (endsKey_free rfl out.limbo_free)))

theorem runsLogged_giveUp (env : QueueEnv) (limbo : List Task) (s : QueueState) (keys : KeysOnce s limbo)
    (h : RunsLogged s) : RunsLogged (giveUp env s) := by
  unfold giveUp giveUpList
  dsimp only
  refine runsLogged_deferAll env limbo s _ ?_ keys h
  intro e tw eq
  split at eq
  · cases eq
  · obtain ⟨why, _, rfl⟩ := Option.map_eq_some_iff.mp eq
    rfl

end QueueState

/-- In every state the queue reaches, the log shows the key of every running task running:
of its events that start, go on with, end, defer or ask for a task of the key, or tell of its
result, the latest is a start or a going on. -/
theorem Reachable.runs_logged {cfg : QueueConfig} {s : QueueState} (reached : Reachable cfg s) :
    QueueState.RunsLogged s := by
  induction reached with
  | start => intro e mem; cases mem
  | added env s task reached ih => exact QueueState.runsLogged_add env [] s task reached.keysOnce ih
  | extended env s tasks reached ih => exact QueueState.runsLogged_extend env [] tasks s reached.keysOnce ih
  | cancelled env s key reached ih => exact QueueState.runsLogged_cancel env [] s key reached.keysOnce ih
  | passed env now s reached ih => exact QueueState.runsLogged_pass _ env now [] s reached.keysOnce ih
  | ended env now s id outcome waitS reached ih =>
    exact QueueState.runsLogged_done _ env now [] s id outcome waitS reached.keysOnce ih
  | gaveUp env s reached ih => exact QueueState.runsLogged_giveUp env [] s reached.keysOnce ih
  | woken s key question _ ih => exact ih.same rfl fun e mem => ⟨e, mem, rfl⟩

/-- info: 'Contraagent.Reachable.runs_logged' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Reachable.runs_logged

end Contraagent
