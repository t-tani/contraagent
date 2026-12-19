import Contraagent.Dispatch.Queue.Runs
import Contraagent.Dispatch.Queue.Asked

/-!
# The log shows the attempt of every task that runs or waits for an answer

Of the events of the queue's log that tell of a task of a key starting, of its result, of its
end or of its deferral, the latest is a start for the key of every task that runs, and of every
queued task whose attempt goes on while it waits for an answer (`attemptIn`,
`QueueState.AttemptsLogged`). An asked end and a going on (`continued`) leave the attempt going
on: the task stays the one the start began, and the run keeps its marker. The queue reports a
start as a task joins those that run with a new attempt, and a going on only of a queued task
whose attempt goes on. It reports a task's result, end or deferral only when no task of its key
runs or is queued: the queue holds one task of each key (`KeysOnce`). Every function of
`Queue.lean` keeps it, so it holds in every state the queue reaches
(`Reachable.attempts_logged`).
-/

namespace Contraagent

/-- Whether a log, the latest event first, shows an attempt of a task of `key` going on: of the
events that tell of a task of the key starting, of its result, of its end or of its deferral,
the latest is a start. An asked end and a going on (`continued`) tell of no new attempt. -/
def attemptIn (key : Key) : List QueueEvent → Bool
  | [] => false
  | .start task _ _ _ :: rest => task.key == key || attemptIn key rest
  | .result r _ :: rest => r.task.key != key && attemptIn key rest
  | .ended r _ :: rest => r.task.key != key && attemptIn key rest
  | .deferred task _ :: rest => task.key != key && attemptIn key rest
  | .continued _ _ _ _ :: rest => attemptIn key rest
  | .asked _ _ :: rest => attemptIn key rest
  | .queued _ :: rest => attemptIn key rest
  | .duplicateKeyRefused _ :: rest => attemptIn key rest
  | .retry _ _ _ :: rest => attemptIn key rest
  | .throttle _ _ :: rest => attemptIn key rest
  | .finished _ :: rest => attemptIn key rest

namespace QueueState

/-- The key of every running task, and of every queued task whose attempt goes on while it waits
for an answer (`QueueEntry.question`), is one the log shows an attempt of going on. -/
structure AttemptsLogged (s : QueueState) : Prop where
  running : ∀ e ∈ s.running, attemptIn e.task.key s.log = true
  queued : ∀ e ∈ s.queued, e.question.isSome = true → attemptIn e.task.key s.log = true

end QueueState

/-- An event shows an attempt of a task of `key` going on after it when the log before it showed
one, and it tells of the result, the end, the deferral or the asked end of no task of the key. -/
theorem attemptIn_cons (key : Key) (event : QueueEvent) (log : List QueueEvent) (was : attemptIn key log = true)
    (other : event.endsKey ≠ some key) : attemptIn key (event :: log) = true := by
  cases event <;> simp_all [attemptIn, QueueEvent.endsKey]

/-- A task of a key that the queue holds as a result that waits to finish, or has taken out of
the queue or of those that run, neither runs nor is queued. -/
theorem KeysOnce.gone {s : QueueState} {limbo : List Task} (h : KeysOnce s limbo) {key : Key}
    (elsewhere : 1 ≤ s.settling.countP (fun p => p.result.stop != Stop.duplicateKey && p.result.task.key == key)
      + limbo.countP (·.key == key)) :
    (∀ e ∈ s.running, e.task.key ≠ key) ∧ ∀ e ∈ s.queued, e.task.key ≠ key := by
  refine ⟨h.running_free (by omega), fun e mem same => ?_⟩
  have base := h key
  have queued : 0 < s.queued.countP (·.task.key == key) := List.countP_pos_iff.mpr ⟨e, mem, by simp [same]⟩
  have atMost : flightBound s key ≤ 1 := by unfold flightBound; split <;> omega
  simp only [keyCount] at base
  omega

/-- A task taken out of the queue or of those that run has no task of its key running or queued. -/
theorem KeysOnce.limbo_gone {s : QueueState} {task : Task} {limbo : List Task} (h : KeysOnce s (task :: limbo)) :
    (∀ e ∈ s.running, e.task.key ≠ task.key) ∧ ∀ e ∈ s.queued, e.task.key ≠ task.key :=
  h.gone (by simp only [List.countP_cons, beq_self_eq_true, ↓reduceIte]; omega)

/-- A result that waits to finish, of a task that is not a refused duplicate, has no task of its
key running or queued. -/
theorem KeysOnce.settling_gone {s : QueueState} {limbo : List Task} (h : KeysOnce s limbo) {p : Settling}
    (held : p ∈ s.settling) (plain : p.result.stop ≠ Stop.duplicateKey) :
    (∀ e ∈ s.running, e.task.key ≠ p.result.task.key) ∧ ∀ e ∈ s.queued, e.task.key ≠ p.result.task.key :=
  h.gone (by
    have : 0 < s.settling.countP (fun p' : Settling => p'.result.stop != Stop.duplicateKey
        && p'.result.task.key == p.result.task.key) := List.countP_pos_iff.mpr ⟨p, held, by simp [plain]⟩
    omega)

namespace QueueState

/-- A state with the log of `s` whose running tasks have keys of tasks `s` runs, and whose queued
tasks that wait for an answer have keys of queued tasks of `s` that wait for one. -/
theorem AttemptsLogged.same {s t : QueueState} (h : AttemptsLogged s) (log : t.log = s.log)
    (running : ∀ e ∈ t.running, ∃ old ∈ s.running, old.task.key = e.task.key)
    (queued : ∀ e ∈ t.queued, e.question.isSome = true →
      ∃ old ∈ s.queued, old.question.isSome = true ∧ old.task.key = e.task.key) : AttemptsLogged t := by
  refine ⟨fun e mem => ?_, fun e mem asks => ?_⟩
  · obtain ⟨old, held, key⟩ := running e mem
    rw [log, ← key]
    exact h.running old held
  · obtain ⟨old, held, oldAsks, key⟩ := queued e mem asks
    rw [log, ← key]
    exact h.queued old held oldAsks

/-- A state with the log of `s` and some of its running and queued tasks. -/
theorem AttemptsLogged.keep {s t : QueueState} (h : AttemptsLogged s) (log : t.log = s.log)
    (running : ∀ e ∈ t.running, e ∈ s.running) (queued : ∀ e ∈ t.queued, e ∈ s.queued) : AttemptsLogged t :=
  h.same log (fun e mem => ⟨e, running e mem, rfl⟩) fun e mem asks => ⟨e, queued e mem, asks, rfl⟩

/-- A change of the queued tasks that keeps the key and the question of each. -/
theorem AttemptsLogged.mapQueued {s : QueueState} (h : AttemptsLogged s) (f : QueueEntry → QueueEntry)
    (same : ∀ e, (f e).task.key = e.task.key ∧ (f e).question = e.question) :
    AttemptsLogged { s with queued := s.queued.map f } := by
  refine h.same rfl (fun e mem => ⟨e, mem, rfl⟩) fun e mem asks => ?_
  obtain ⟨old, held, rfl⟩ := List.mem_map.mp mem
  refine ⟨old, held, ?_, (same old).1.symm⟩
  rw [← (same old).2]
  exact asks

/-- Reporting an event that tells of the result, the end or the deferral of a task of a key
that no task runs or is queued with. -/
theorem AttemptsLogged.ends {s : QueueState} (h : AttemptsLogged s) (event : QueueEvent) {key : Key}
    (its : event.endsKey = some key)
    (gone : (∀ e ∈ s.running, e.task.key ≠ key) ∧ ∀ e ∈ s.queued, e.task.key ≠ key) :
    AttemptsLogged (s.report event) := by
  refine ⟨fun e mem => attemptIn_cons _ event s.log (h.running e mem) ?_,
    fun e mem asks => attemptIn_cons _ event s.log (h.queued e mem asks) ?_⟩
  · rw [its]
    exact fun same => gone.1 e mem (Option.some.inj same).symm
  · rw [its]
    exact fun same => gone.2 e mem (Option.some.inj same).symm

/-- Reporting an event that ends no task. -/
theorem AttemptsLogged.quiet {s : QueueState} (h : AttemptsLogged s) (event : QueueEvent)
    (none : event.endsKey = none) : AttemptsLogged (s.report event) :=
  ⟨fun e mem => attemptIn_cons _ event s.log (h.running e mem) (by rw [none]; exact fun no => nomatch no),
    fun e mem asks => attemptIn_cons _ event s.log (h.queued e mem asks) (by rw [none]; exact fun no => nomatch no)⟩

theorem AttemptsLogged.push {s : QueueState} (h : AttemptsLogged s) (result : TaskResult) (attempt : Nat) :
    AttemptsLogged (s.push result attempt) :=
  h.keep rfl (fun _ mem => mem) fun _ mem => mem

theorem AttemptsLogged.dequeue {s : QueueState} (h : AttemptsLogged s) (id : String) :
    AttemptsLogged (s.dequeue id) :=
  h.keep rfl (fun _ mem => mem) fun _ mem => (List.mem_filter.mp mem).1

/-- A queued task that starts, or goes on with its attempt, when the event reported shows its
attempt going on. -/
theorem AttemptsLogged.start {s : QueueState} (h : AttemptsLogged s) (q : QueueEntry) (event : QueueEvent)
    (entry : QueueEntry) (key : entry.task.key = q.task.key) (quiet : event.endsKey = none)
    (logged : attemptIn q.task.key (event :: s.log) = true) :
    AttemptsLogged { (s.dequeue q.task.id).report event with
      running := ((s.dequeue q.task.id).report event).running ++ [entry] } := by
  have reported := (h.dequeue q.task.id).quiet event quiet
  refine ⟨fun e mem => ?_, fun e mem asks => reported.queued e mem asks⟩
  rcases List.mem_append.mp mem with old | new
  · exact reported.running e old
  · simp only [List.mem_singleton] at new
    subst new
    rw [key]
    exact logged

/-! ## Finishing -/

theorem attemptsLogged_skipStartable (env : QueueEnv) :
    ∀ (ids : List String) (s : QueueState), AttemptsLogged s → AttemptsLogged (skipStartable env s ids) := by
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
        · exact ih _ (h.mapQueued _ fun q => by split <;> exact ⟨rfl, rfl⟩)
      · exact ih s h

theorem attemptsLogged_addCore (env : QueueEnv) (s : QueueState) (task : Task) (h : AttemptsLogged s) :
    AttemptsLogged (addCore env s task).1 := by
  unfold addCore
  split
  · exact h
  · dsimp only
    have known : AttemptsLogged { s with known := task.id :: s.known, nextSeq := s.nextSeq + 1 } :=
      h.keep rfl (fun _ mem => mem) fun _ mem => mem
    split
    · exact known.quiet _ rfl
    · have queued := (known.keep (t := { s with
          known := task.id :: s.known, nextSeq := s.nextSeq + 1, inflight := task.key :: s.inflight })
          rfl (fun _ mem => mem) fun _ mem => mem).quiet (.queued task) rfl
      split
      · exact queued.push _ 0
      · refine attemptsLogged_skipStartable env _ _
          (queued.same rfl (fun e mem => ⟨e, mem, rfl⟩) fun e mem asks => ?_)
        rcases List.mem_append.mp mem with old | new
        · exact ⟨e, old, asks, rfl⟩
        · simp only [List.mem_singleton] at new
          subst new
          simp at asks

theorem attemptsLogged_extendCore (env : QueueEnv) :
    ∀ (tasks : List Task) (s : QueueState), AttemptsLogged s → AttemptsLogged (extendCore env s tasks) := by
  intro tasks
  induction tasks with
  | nil => intro s h; exact h
  | cons task rest ih =>
    intro s h
    unfold extendCore
    split
    · exact ih s h
    · have added := attemptsLogged_addCore env s task h
      split
      · rename_i s' heq
        rw [heq] at added
        exact ih s' added
      · rename_i s' heq
        rw [heq] at added
        exact ih _ (added.push _ 0)

/-- Closing one task of whose key no task runs or is queued. -/
theorem attemptsLogged_finishOne (env : QueueEnv) (s : QueueState) (p : Settling) (h : AttemptsLogged s)
    (gone : p.result.stop ≠ Stop.duplicateKey →
      (∀ e ∈ s.running, e.task.key ≠ p.result.task.key) ∧ ∀ e ∈ s.queued, e.task.key ≠ p.result.task.key) :
    AttemptsLogged (finishOne env s p) := by
  have marked : AttemptsLogged (markDone s p.result) := by
    unfold markDone
    split
    · exact h
    · exact h.keep rfl (fun _ mem => mem) fun _ mem => mem
  have ended : AttemptsLogged (reportEnd (markDone s p.result) p) := by
    unfold reportEnd
    dsimp only
    split
    · exact marked.quiet _ rfl
    · rename_i plain
      have notDup : p.result.stop ≠ Stop.duplicateKey := fun dup => plain (.inl (by simp [dup]))
      have same : (markDone s p.result).running = s.running ∧ (markDone s p.result).queued = s.queued := by
        unfold markDone
        split <;> exact ⟨rfl, rfl⟩
      have reported := marked.ends (.ended p.result p.attempt) rfl (by rw [same.1, same.2]; exact gone notDup)
      exact reported.quiet _ rfl
  unfold finishOne
  dsimp only
  split
  · exact attemptsLogged_extendCore env _ _ ended
  · exact attemptsLogged_skipStartable env _ _ (attemptsLogged_extendCore env _ _ ended)

theorem attemptsLogged_drain (env : QueueEnv) (limbo : List Task) :
    ∀ (fuel : Nat) (s : QueueState), KeysOnce s limbo → AttemptsLogged s → AttemptsLogged (drain env fuel s) := by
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
      refine attemptsLogged_finishOne env _ p (h.keep rfl (fun _ mem => mem) fun _ mem => mem) fun plain => ?_
      exact keys.settling_gone (by rw [heq]; exact List.mem_cons_self) plain

theorem attemptsLogged_settle (env : QueueEnv) (limbo : List Task) (s : QueueState) (result : TaskResult)
    (attempt : Nat) (keys : KeysOnce (s.push result attempt) limbo) (h : AttemptsLogged s) :
    AttemptsLogged (settle env s result attempt) :=
  attemptsLogged_drain env limbo _ _ keys (h.push _ _)

/-- Deferring a task that was taken out of the queue. -/
theorem attemptsLogged_defer (env : QueueEnv) (limbo : List Task) (s : QueueState) (task : Task) (why : Deferral)
    (keys : KeysOnce s (task :: limbo)) (h : AttemptsLogged s) : AttemptsLogged (defer env s task why) := by
  unfold defer
  refine attemptsLogged_settle env limbo _ _ 0 (keysOnce_limbo_push task _ 0 rfl (keysOnce_of_report _ keys)) ?_
  exact h.ends _ rfl keys.limbo_gone

theorem attemptsLogged_deferEach (env : QueueEnv) (limbo : List Task) :
    ∀ (tasks : List (Task × Deferral)) (s : QueueState), KeysOnce s (tasks.map (·.1) ++ limbo) → AttemptsLogged s →
      AttemptsLogged (deferEach env s tasks) := by
  intro tasks
  induction tasks with
  | nil => intro s _ h; exact h
  | cons tw rest ih =>
    intro s keys h
    obtain ⟨task, why⟩ := tw
    unfold deferEach
    have keys' : KeysOnce s (task :: (rest.map (·.1) ++ limbo)) := by simpa using keys
    exact ih _ (keysOnce_defer env _ s task why keys') (attemptsLogged_defer env _ s task why keys' h)

theorem attemptsLogged_deferAll (env : QueueEnv) (limbo : List Task) (s : QueueState)
    (f : QueueEntry → Option (Task × Deferral)) (hf : ∀ e tw, f e = some tw → tw.1 = e.task)
    (keys : KeysOnce s limbo) (h : AttemptsLogged s) : AttemptsLogged (deferAll env s (s.queued.filterMap f)) := by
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
  refine attemptsLogged_deferEach env limbo _ _ taken ?_
  rw [foldl_dequeue]
  exact h.keep rfl (fun _ mem => mem) fun _ mem => (List.mem_filter.mp mem).1

/-! ## What the queue is told -/

theorem attemptsLogged_add (env : QueueEnv) (limbo : List Task) (s : QueueState) (task : Task)
    (keys : KeysOnce s limbo) (h : AttemptsLogged s) : AttemptsLogged (add env s task).1 := by
  have added := keysOnce_addCore env limbo s task keys
  have logged := attemptsLogged_addCore env s task h
  unfold add
  cases res : addCore env s task with
  | mk s' accepted =>
    rw [res] at added logged
    exact attemptsLogged_drain env limbo _ _ added logged

theorem attemptsLogged_extend (env : QueueEnv) (limbo : List Task) :
    ∀ (tasks : List Task) (s : QueueState), KeysOnce s limbo → AttemptsLogged s →
      AttemptsLogged (extend env s tasks) := by
  intro tasks
  induction tasks with
  | nil => intro s _ h; unfold extend; exact h
  | cons task rest ih =>
    intro s keys h
    unfold extend
    split
    · exact ih s keys h
    · have added := keysOnce_add env limbo s task keys
      have logged := attemptsLogged_add env limbo s task keys h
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
        exact ih _ (keysOnce_settle env limbo _ _ _ pushed) (attemptsLogged_settle env limbo _ _ _ pushed logged)

theorem attemptsLogged_cancel (env : QueueEnv) (limbo : List Task) (s : QueueState) (key : Key)
    (keys : KeysOnce s limbo) (h : AttemptsLogged s) : AttemptsLogged (cancel env s key).1 := by
  unfold cancel
  split
  · rename_i e found
    have mem : e ∈ s.queued := List.mem_of_find?_eq_some found
    refine attemptsLogged_settle env limbo _ _ _
      ((keysOnce_dequeue_push keys e mem (TaskResult.cancelled e.task) e.attempt rfl).congr rfl rfl rfl rfl) ?_
    exact (h.dequeue _).ends _ rfl (keysOnce_dequeue_limbo keys e mem).limbo_gone
  · split
    · refine h.same rfl (fun e mem => ?_) fun e mem asks => ⟨e, mem, asks, rfl⟩
      obtain ⟨old, held, rfl⟩ := List.mem_map.mp mem
      refine ⟨old, held, ?_⟩
      split <;> rfl
    · exact h

/-! ## A pass -/

theorem attemptsLogged_deferClosed (cfg : QueueConfig) (env : QueueEnv) (now : Time) (limbo : List Task)
    (s : QueueState) (keys : KeysOnce s limbo) (h : AttemptsLogged s) : AttemptsLogged (deferClosed cfg env now s) := by
  unfold deferClosed
  refine attemptsLogged_deferAll env limbo s _ ?_ keys h
  intro e tw eq
  split at eq
  · cases eq
  · obtain ⟨why, _, rfl⟩ := Option.map_eq_some_iff.mp eq
    rfl

theorem attemptsLogged_sweep (cfg : QueueConfig) (env : QueueEnv) (now : Time) (late : List (String × Deferral))
    (limbo : List Task) :
    ∀ (order : List QueueEntry) (w : Sweep) (s : QueueState), KeysOnce s limbo → AttemptsLogged s →
      AttemptsLogged (sweep cfg env now late order w s) := by
  intro order
  induction order with
  | nil => intro w s _ h; unfold sweep; exact h
  | cons e rest ih =>
    intro w s keys h
    unfold sweep
    split
    · split
      · dsimp only
        refine attemptsLogged_deferAll env limbo s _ ?_ keys h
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
        split
        · exact ih w s keys h
        · split
          · exact ih w s keys h
          · split
            · split <;> exact ih _ s keys h
            · split
              · exact ih w s keys h
              · split
                · exact ih _ _ (keysOnce_defer env limbo _ found.task _ out)
                    (attemptsLogged_defer env limbo _ found.task _ out (h.dequeue _))
                · dsimp only
                  refine ih _ _ ((keysOnce_limbo_run found.task _ ?_ out).congr rfl rfl rfl rfl)
                    (h.start found _ _ ?_ ?_ ?_)
                  · split <;> rfl
                  · split <;> rfl
                  · split <;> rfl
                  · by_cases asks : found.question.isSome = true
                    · rw [ite_eq_left asks]
                      exact h.queued found mem asks
                    · rw [ite_eq_right asks]
                      split <;> simp [attemptIn, QueueEnv.started]

theorem attemptsLogged_pass (cfg : QueueConfig) (env : QueueEnv) (now : Time) (limbo : List Task) (s : QueueState)
    (keys : KeysOnce s limbo) (h : AttemptsLogged s) : AttemptsLogged (pass cfg env now s) := by
  unfold pass
  dsimp only
  have closed := keysOnce_deferClosed cfg env now limbo s keys
  have ready := keysOnce_markReady now limbo _ closed
  refine attemptsLogged_sweep cfg env now _ limbo _ _ _ ready ?_
  exact (attemptsLogged_deferClosed cfg env now limbo s keys h).mapQueued _ fun q => by split <;> exact ⟨rfl, rfl⟩

/-! ## A task ends -/

theorem attemptsLogged_countThrottle (cfg : QueueConfig) (now : Time) (task : Task) (stop : Stop) {s : QueueState}
    (h : AttemptsLogged s) : AttemptsLogged (countThrottle cfg now task stop s) := by
  unfold countThrottle
  split
  · dsimp only
    split
    · exact (h.keep (t := { s with
          consecThrottled := s.consecThrottled + 1, throttledUntil := some (now + cfg.throttleS) })
          rfl (fun _ mem => mem) fun _ mem => mem).quiet _ rfl
    · exact h.keep rfl (fun _ mem => mem) fun _ mem => mem
  · exact h.keep rfl (fun _ mem => mem) fun _ mem => mem

theorem attemptsLogged_done (cfg : QueueConfig) (env : QueueEnv) (now : Time) (limbo : List Task) (s : QueueState)
    (id : String) (outcome : Outcome) (waitS : Duration) (keys : KeysOnce s limbo) (h : AttemptsLogged s) :
    AttemptsLogged (done cfg env now s id outcome waitS) := by
  unfold done
  split
  · exact h
  · rename_i _ e found
    have mem : e ∈ s.running := List.mem_of_find?_eq_some found
    have ide : e.task.id = id := by simpa using List.find?_some found
    have out := keysOnce_unrun keys e mem
    rw [ide] at out
    have outLogged : AttemptsLogged { s with running := s.running.filter (·.task.id != id) } :=
      h.keep rfl (fun r held => (List.mem_filter.mp held).1) fun _ mem => mem
    dsimp only
    split
    · refine ⟨fun r held => h.running r (List.mem_filter.mp held).1, fun q held asks => ?_⟩
      rcases List.mem_cons.mp held with rfl | old
      · exact h.running e mem
      · exact h.queued q old asks
    split
    · refine attemptsLogged_settle env limbo _ _ _ (keysOnce_limbo_push e.task _ _ rfl (keysOnce_of_report _ out)) ?_
      exact outLogged.ends _ rfl out.limbo_gone
    · have reported : AttemptsLogged (countThrottle cfg now e.task outcome.stop
          ({ s with running := s.running.filter (·.task.id != id) }.report (.result
            (QueueState.doneResult e outcome) e.attempt))) :=
        attemptsLogged_countThrottle cfg now e.task outcome.stop (outLogged.ends _ rfl out.limbo_gone)
      split
      · refine (reported.quiet _ rfl).same rfl (fun r held => ⟨r, held, rfl⟩) fun q held asks => ?_
        rcases List.mem_cons.mp held with rfl | old
        · simp at asks
        · exact ⟨q, old, asks, rfl⟩
      · exact attemptsLogged_settle env limbo _ _ _
          (keysOnce_limbo_push e.task _ _ rfl (keysOnce_countThrottle cfg now e.task outcome.stop
            (keysOnce_of_report _ out)))
          reported

theorem attemptsLogged_giveUp (env : QueueEnv) (limbo : List Task) (s : QueueState) (keys : KeysOnce s limbo)
    (h : AttemptsLogged s) : AttemptsLogged (giveUp env s) := by
  unfold giveUp giveUpList
  dsimp only
  refine attemptsLogged_deferAll env limbo s _ ?_ keys h
  intro e tw eq
  split at eq
  · cases eq
  · obtain ⟨why, _, rfl⟩ := Option.map_eq_some_iff.mp eq
    rfl

end QueueState

/-- In every state the queue reaches, the log shows an attempt going on of the key of every
running task and of every queued task whose attempt goes on. -/
theorem Reachable.attempts_logged {cfg : QueueConfig} {s : QueueState} (reached : Reachable cfg s) :
    QueueState.AttemptsLogged s := by
  induction reached with
  | start => refine ⟨fun _ mem => ?_, fun _ mem _ => ?_⟩ <;> cases mem
  | added env s task reached ih => exact QueueState.attemptsLogged_add env [] s task reached.keysOnce ih
  | extended env s tasks reached ih => exact QueueState.attemptsLogged_extend env [] tasks s reached.keysOnce ih
  | cancelled env s key reached ih => exact QueueState.attemptsLogged_cancel env [] s key reached.keysOnce ih
  | passed env now s reached ih => exact QueueState.attemptsLogged_pass _ env now [] s reached.keysOnce ih
  | ended env now s id outcome waitS reached ih =>
    exact QueueState.attemptsLogged_done _ env now [] s id outcome waitS reached.keysOnce ih
  | gaveUp env s reached ih => exact QueueState.attemptsLogged_giveUp env [] s reached.keysOnce ih
  | woken s key question _ ih =>
    exact ih.mapQueued (QueueEntry.answer key question) fun e =>
      ⟨by rw [QueueEntry.answer_task], QueueEntry.answer_question key question e⟩

/-- info: 'Contraagent.Reachable.attempts_logged' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Reachable.attempts_logged

/-! ## A task whose attempt goes on that the run ends -/

/-- A cancel of a queued task whose attempt goes on ends that attempt once, with the stop
`cancelled`. In a state the queue reaches, when the cancel of the task's key finds it: the log shows
no result of the key since the attempt began, and the cancel adds the attempt's result, numbered
with the attempt, `cancelled`, and no other result. The run appends one journal row for each
result the queue reports (`PipelineState.handle`), so the attempt has one row. -/
theorem Reachable.cancel_goesOn_once {cfg : QueueConfig} {s : QueueState} (reached : Reachable cfg s)
    (env : QueueEnv) {e : QueueEntry} (found : s.queued.find? (·.task.key == e.task.key) = some e)
    (goes : e.question.isSome = true) :
    attemptIn e.task.key s.log = true
      ∧ ∃ rest, (cancel env s e.task.key).1.log = rest ++ .result (TaskResult.cancelled e.task) e.attempt :: s.log
          ∧ ∀ event ∈ rest, event.records = false := by
  have mem := List.mem_of_find?_eq_some found
  refine ⟨reached.attempts_logged.queued e mem goes, ?_⟩
  obtain ⟨_, ⟨rest, log, quiet⟩, _⟩ := QueueState.cancel_queued env s e.task.key found
  have on : e.attemptOn = e.attempt := by
    unfold QueueEntry.attemptOn
    simp [goes]
  rw [on] at log
  exact ⟨rest, log, quiet⟩

/-- A run that stopped `asked` after a cancel marked its task ends the attempt once, with the stop
`cancelled`, never `asked`: in a state the queue reaches, the log shows no result of the key since
the attempt began, and the end adds the attempt's result, `cancelled`, and no other result. -/
theorem Reachable.done_asked_cancelled_once {cfg : QueueConfig} {s : QueueState} (reached : Reachable cfg s)
    (env : QueueEnv) (now : Time) (id : String) (outcome : Outcome) (waitS : Duration) {e : QueueEntry}
    (found : s.running.find? (·.task.id == id) = some e) (asked : outcome.stop = Stop.asked)
    (marked : e.cancelled = true) :
    attemptIn e.task.key s.log = true
      ∧ ∃ rest, (done cfg env now s id outcome waitS).log
          = rest ++ .result (QueueState.doneResult e outcome) e.attempt :: s.log
          ∧ (QueueState.doneResult e outcome).stop = Stop.cancelled ∧ ∀ event ∈ rest, event.records = false := by
  have mem := List.mem_of_find?_eq_some found
  refine ⟨reached.attempts_logged.running e mem, ?_⟩
  obtain ⟨_, ⟨rest, log, quiet⟩, _⟩ := QueueState.done_result cfg env now s id outcome waitS found
    (by rw [asked]; decide) (.inr marked)
  refine ⟨rest, log, ?_, quiet⟩
  unfold QueueState.doneResult
  simp [asked]

/-- info: 'Contraagent.Reachable.cancel_goesOn_once' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Reachable.cancel_goesOn_once

/-- info: 'Contraagent.Reachable.done_asked_cancelled_once' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Reachable.done_asked_cancelled_once

end Contraagent
