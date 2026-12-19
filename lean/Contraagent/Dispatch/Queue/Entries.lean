import Contraagent.Dispatch.Queue.Ids

/-!
# Where the queue's tasks come from

Of the description of the work queue: every task the queue holds, queued or running, after
any of its functions, is a task it held before, with the same id, key and mark (`cancelled`),
or a task of an id it did not know before, which its log tells of as queued and which is not
marked. A task that waits for its retry, or for an answer after an asked end, was running and
was not marked. The ids the queue
knows stay known, and its log only grows (`Moved`). Every function but `done` and `cancel`
reports no result (`Arrived`); `cancel` marks the running tasks of a key.

So in every state the queue reaches, the log tells of every task the queue holds as queued
(`Reachable.accepted`), and no queued task is marked (`Reachable.unmarked`). A task of an id
the queue knows and holds neither queued nor running is never held again (`Moved.unheld`):
the queue takes no task of an id it knows, and only a running task waits for a retry. A
running task that is marked was marked before, while it ran (`Moved.marked`).

A task as it starts has the id and the key of the task the queue held
(`QueueEnv.started_id`, `QueueEnv.started_key`).
-/

namespace Contraagent

namespace QueueState

/-- A task that `t` holds and `s` did not know: its id is not one `s` knew, it is not marked,
and the log of `t` tells of a task of its id and key as queued. -/
def New (s t : QueueState) (e : QueueEntry) : Prop :=
  e.task.id ∉ s.known ∧ e.cancelled = false ∧
    ∃ task, task.id = e.task.id ∧ task.key = e.task.key ∧ QueueEvent.queued task ∈ t.log

/-- Where a task that `t` holds queued came from, in `s`: a task `s` held queued, with the
same id, key and mark; a task `s` held running and had not marked, which waits for its retry
or for an answer; or a new task. -/
def CameQueued (s t : QueueState) (e : QueueEntry) : Prop :=
  (∃ old ∈ s.queued, old.task.id = e.task.id ∧ old.task.key = e.task.key ∧ old.cancelled = e.cancelled)
  ∨ (∃ old ∈ s.running, old.task.id = e.task.id ∧ old.task.key = e.task.key ∧ old.cancelled = false
      ∧ e.cancelled = false)
  ∨ New s t e

/-- Where a task that `t` holds running came from, in `s`: a task `s` held, queued or
running, with the same id, key and mark; or a new task. -/
def CameRunning (s t : QueueState) (e : QueueEntry) : Prop :=
  (∃ old ∈ s.queued ++ s.running, old.task.id = e.task.id ∧ old.task.key = e.task.key
      ∧ old.cancelled = e.cancelled)
  ∨ New s t e

/-- Whether an event tells of a result (`on_result`). -/
def _root_.Contraagent.QueueEvent.records : QueueEvent → Bool
  | .result _ _ => true
  | _ => false

/-- What a function of the queue keeps from `s` to `t`: where each task `t` holds came from,
the ids `s` knew, and the log of `s`, to which `t` adds events at its head. -/
structure Moved (s t : QueueState) : Prop where
  queued : ∀ e ∈ t.queued, CameQueued s t e
  running : ∀ e ∈ t.running, CameRunning s t e
  known : ∀ id ∈ s.known, id ∈ t.known
  log : s.log <:+ t.log

/-- `Moved`, by a function that reports no result: the events it adds to the log tell of no
result. -/
structure Arrived (s t : QueueState) : Prop extends Moved s t where
  quiet : ∃ added, t.log = added ++ s.log ∧ ∀ event ∈ added, event.records = false

/-! ## Steps -/

theorem New.later {s t u : QueueState} {e : QueueEntry} (h : New s t e) (grew : t.log <:+ u.log) : New s u e :=
  ⟨h.1, h.2.1, h.2.2.imp fun _ ⟨id, key, told⟩ => ⟨id, key, grew.subset told⟩⟩

theorem New.earlier {s t u : QueueState} {e : QueueEntry} (h : New t u e) (known : ∀ id ∈ s.known, id ∈ t.known) :
    New s u e :=
  ⟨fun mem => h.1 (known _ mem), h.2⟩

theorem Moved.refl (s : QueueState) : Moved s s :=
  ⟨fun e mem => .inl ⟨e, mem, rfl, rfl, rfl⟩,
    fun e mem => .inl ⟨e, List.mem_append_right _ mem, rfl, rfl, rfl⟩,
    fun _ mem => mem, List.suffix_refl _⟩

theorem Arrived.refl (s : QueueState) : Arrived s s :=
  ⟨Moved.refl s, [], rfl, fun _ mem => nomatch mem⟩

/-- Where a running task of `t` came from, in `s`, from where it came from in `t`. -/
theorem cameRunning_trans {s t u : QueueState} (first : Moved s t) (grew : t.log <:+ u.log) {e : QueueEntry}
    (h : CameRunning t u e) : CameRunning s u e := by
  rcases h with ⟨old, held, id, key, mark⟩ | fresh
  · rcases List.mem_append.mp held with queued | running
    · rcases first.queued old queued with ⟨o, mem, id', key', mark'⟩ | ⟨o, mem, id', key', unmarked, oldUnmarked⟩ | fresh
      · exact .inl ⟨o, List.mem_append_left _ mem, id'.trans id, key'.trans key, mark'.trans mark⟩
      · exact .inl ⟨o, List.mem_append_right _ mem, id'.trans id, key'.trans key, by rw [unmarked, ← mark, oldUnmarked]⟩
      · refine .inr ⟨by rw [← id]; exact fresh.1, by rw [← mark]; exact fresh.2.1, ?_⟩
        obtain ⟨task, tid, tkey, told⟩ := fresh.2.2
        exact ⟨task, tid.trans id, tkey.trans key, grew.subset told⟩
    · rcases first.running old running with ⟨o, mem, id', key', mark'⟩ | fresh
      · exact .inl ⟨o, mem, id'.trans id, key'.trans key, mark'.trans mark⟩
      · refine .inr ⟨by rw [← id]; exact fresh.1, by rw [← mark]; exact fresh.2.1, ?_⟩
        obtain ⟨task, tid, tkey, told⟩ := fresh.2.2
        exact ⟨task, tid.trans id, tkey.trans key, grew.subset told⟩
  · exact .inr (fresh.earlier first.known)

theorem Moved.trans {s t u : QueueState} (first : Moved s t) (second : Moved t u) : Moved s u := by
  refine ⟨fun e mem => ?_, fun e mem => cameRunning_trans first second.log (second.running e mem),
    fun id mem => second.known _ (first.known _ mem), first.log.trans second.log⟩
  rcases second.queued e mem with ⟨old, held, id, key, mark⟩ | ⟨old, held, id, key, oldUnmarked, unmarked⟩ | fresh
  · rcases first.queued old held with ⟨o, mem, id', key', mark'⟩ | ⟨o, mem, id', key', ounmarked, unmarked'⟩ | fresh
    · exact .inl ⟨o, mem, id'.trans id, key'.trans key, mark'.trans mark⟩
    · exact .inr (.inl ⟨o, mem, id'.trans id, key'.trans key, ounmarked, by rw [← mark, unmarked']⟩)
    · exact .inr (.inr (New.later (⟨by rw [← id]; exact fresh.1, by rw [← mark]; exact fresh.2.1,
        fresh.2.2.imp fun _ ⟨tid, tkey, told⟩ => ⟨tid.trans id, tkey.trans key, told⟩⟩ : New s t e) second.log))
  · rcases first.running old held with ⟨o, mem, id', key', mark'⟩ | fresh
    · rcases List.mem_append.mp mem with queued | running
      · exact .inl ⟨o, queued, id'.trans id, key'.trans key, by rw [unmarked, mark', oldUnmarked]⟩
      · exact .inr (.inl ⟨o, running, id'.trans id, key'.trans key, by rw [mark', oldUnmarked], unmarked⟩)
    · exact .inr (.inr (New.later (⟨by rw [← id]; exact fresh.1, unmarked,
        fresh.2.2.imp fun _ ⟨tid, tkey, told⟩ => ⟨tid.trans id, tkey.trans key, told⟩⟩ : New s t e) second.log))
  · exact .inr (.inr (fresh.earlier first.known))

theorem Arrived.trans {s t u : QueueState} (first : Arrived s t) (second : Arrived t u) : Arrived s u := by
  obtain ⟨a, isA, quietA⟩ := first.quiet
  obtain ⟨b, isB, quietB⟩ := second.quiet
  refine ⟨first.toMoved.trans second.toMoved, b ++ a, by rw [isB, isA, List.append_assoc], fun event mem => ?_⟩
  rcases List.mem_append.mp mem with inB | inA
  · exact quietB event inB
  · exact quietA event inA

/-- A state that holds tasks `s` held, queued or running, with the same id, key and mark,
knows what `s` knew, and has the log of `s`. -/
theorem Arrived.keep {s t : QueueState}
    (queued : ∀ e ∈ t.queued, ∃ old ∈ s.queued, old.task.id = e.task.id ∧ old.task.key = e.task.key
      ∧ old.cancelled = e.cancelled)
    (running : ∀ e ∈ t.running, ∃ old ∈ s.running, old.task.id = e.task.id ∧ old.task.key = e.task.key
      ∧ old.cancelled = e.cancelled)
    (known : ∀ id ∈ s.known, id ∈ t.known) (log : t.log = s.log) : Arrived s t :=
  ⟨⟨fun e mem => .inl (queued e mem),
    fun e mem => .inl ((running e mem).imp fun old ⟨held, same⟩ => ⟨List.mem_append_right _ held, same⟩),
    known, by rw [log]; exact List.suffix_refl _⟩, [], by rw [log]; rfl, fun _ mem => nomatch mem⟩

/-- A state with the tasks, the ids and the log of `s`. -/
theorem Arrived.same {s t : QueueState} (queued : t.queued = s.queued) (running : t.running = s.running)
    (known : t.known = s.known) (log : t.log = s.log) : Arrived s t :=
  Arrived.keep (fun e mem => ⟨e, by rw [← queued]; exact mem, rfl, rfl, rfl⟩)
    (fun e mem => ⟨e, by rw [← running]; exact mem, rfl, rfl, rfl⟩) (fun _ mem => by rw [known]; exact mem) log

theorem Arrived.report (s : QueueState) (event : QueueEvent) (plain : event.records = false) :
    Arrived s (s.report event) := by
  refine ⟨⟨fun e mem => .inl ⟨e, mem, rfl, rfl, rfl⟩,
    fun e mem => .inl ⟨e, List.mem_append_right _ mem, rfl, rfl, rfl⟩,
    fun _ mem => mem, List.suffix_cons _ _⟩, [event], rfl, fun other mem => ?_⟩
  simp only [List.mem_singleton] at mem
  rw [mem]
  exact plain

theorem Arrived.push (s : QueueState) (result : TaskResult) (attempt : Nat) : Arrived s (s.push result attempt) :=
  Arrived.same rfl rfl rfl rfl

theorem Arrived.dequeue (s : QueueState) (id : String) : Arrived s (s.dequeue id) :=
  Arrived.keep (fun e mem => ⟨e, (List.mem_filter.mp mem).1, rfl, rfl, rfl⟩)
    (fun e mem => ⟨e, mem, rfl, rfl, rfl⟩) (fun _ mem => mem) rfl

/-- A change of the queued tasks that keeps the id, the key and the mark of each. -/
theorem Arrived.mapQueued (s : QueueState) (f : QueueEntry → QueueEntry)
    (same : ∀ e, (f e).task.id = e.task.id ∧ (f e).task.key = e.task.key ∧ (f e).cancelled = e.cancelled) :
    Arrived s { s with queued := s.queued.map f } := by
  refine Arrived.keep (fun e mem => ?_) (fun e mem => ⟨e, mem, rfl, rfl, rfl⟩) (fun _ mem => mem) rfl
  obtain ⟨old, held, rfl⟩ := List.mem_map.mp mem
  exact ⟨old, held, (same old).1.symm, (same old).2.1.symm, (same old).2.2.symm⟩

/-- An answer that reaches queued tasks keeps each task's id, key and mark. -/
theorem Arrived.wake (s : QueueState) (key : Key) (question : Nat) : Arrived s (Contraagent.wake s key question) :=
  Arrived.mapQueued s _ fun e => by split <;> exact ⟨rfl, rfl, rfl⟩

/-! ## Finishing -/

theorem Arrived.skipStartable (env : QueueEnv) :
    ∀ (ids : List String) (s : QueueState), Arrived s (Contraagent.skipStartable env s ids) := by
  intro ids
  induction ids with
  | nil => intro s; exact Arrived.refl s
  | cons id rest ih =>
    intro s
    unfold Contraagent.skipStartable
    split
    · exact ih s
    · split
      · dsimp only
        split
        · exact ((Arrived.dequeue s id).trans (Arrived.push _ _ 0)).trans (ih _)
        · refine (Arrived.mapQueued s _ fun e => ?_).trans (ih _)
          split <;> exact ⟨rfl, rfl, rfl⟩
      · exact ih s

/-- The queue comes to know an id. -/
theorem Arrived.know (s : QueueState) (id : String) (seq : Nat) :
    Arrived s { s with known := id :: s.known, nextSeq := seq } :=
  Arrived.keep (fun e mem => ⟨e, mem, rfl, rfl, rfl⟩) (fun e mem => ⟨e, mem, rfl, rfl, rfl⟩)
    (fun _ mem => List.mem_cons_of_mem _ mem) rfl

theorem Arrived.addCore (env : QueueEnv) (s : QueueState) (task : Task) : Arrived s (Contraagent.addCore env s task).1 := by
  unfold Contraagent.addCore
  by_cases knownId : s.known.contains task.id = true
  · simp only [knownId, ↓reduceIte]
    exact Arrived.refl s
  · have unknown : s.known.contains task.id = false := by simpa using knownId
    simp only [unknown, Bool.false_eq_true, ↓reduceIte]
    have base := Arrived.know s task.id (s.nextSeq + 1)
    by_cases inflight : s.inflight.contains task.key = true
    · simp only [inflight, ↓reduceIte]
      exact base.trans (Arrived.report _ _ rfl)
    · have free : s.inflight.contains task.key = false := by simpa using inflight
      simp only [free, Bool.false_eq_true, ↓reduceIte]
      have queued := (base.trans (Arrived.same (s := { s with known := task.id :: s.known, nextSeq := s.nextSeq + 1 })
          (t := { s with known := task.id :: s.known, nextSeq := s.nextSeq + 1, inflight := task.key :: s.inflight })
          rfl rfl rfl rfl)).trans
        (Arrived.report { s with known := task.id :: s.known, nextSeq := s.nextSeq + 1, inflight := task.key :: s.inflight }
          (.queued task) rfl)
      split
      · exact queued.trans (Arrived.push _ _ 0)
      · refine Arrived.trans ?_ (Arrived.skipStartable env [task.id] _)
        refine ⟨⟨fun e mem => ?_, fun e mem => .inl ⟨e, List.mem_append_right _ mem, rfl, rfl, rfl⟩,
          fun _ mem => List.mem_cons_of_mem _ mem, List.suffix_cons _ _⟩, [.queued task], rfl, fun event mem => ?_⟩
        · rcases List.mem_append.mp mem with old | new
          · exact .inl ⟨e, old, rfl, rfl, rfl⟩
          · simp only [List.mem_singleton] at new
            subst new
            exact .inr (.inr ⟨by simpa using unknown, rfl, task, rfl, rfl, List.mem_cons_self⟩)
        · simp only [List.mem_singleton] at mem
          rw [mem]
          rfl

theorem Arrived.extendCore (env : QueueEnv) :
    ∀ (tasks : List Task) (s : QueueState), Arrived s (Contraagent.extendCore env s tasks) := by
  intro tasks
  induction tasks with
  | nil => intro s; exact Arrived.refl s
  | cons task rest ih =>
    intro s
    unfold Contraagent.extendCore
    split
    · exact ih s
    · have core := Arrived.addCore env s task
      split
      · rename_i t accepted is
        rw [is] at core
        exact core.trans (ih _)
      · rename_i t refused is
        rw [is] at core
        exact (core.trans (Arrived.push _ _ 0)).trans (ih _)

theorem Arrived.markDone (s : QueueState) (result : TaskResult) : Arrived s (Contraagent.markDone s result) := by
  unfold Contraagent.markDone
  split
  · exact Arrived.refl s
  · exact Arrived.same rfl rfl rfl rfl

theorem Arrived.reportEnd (s : QueueState) (p : Settling) : Arrived s (Contraagent.reportEnd s p) := by
  unfold Contraagent.reportEnd
  dsimp only
  split
  · exact Arrived.report _ _ rfl
  · exact (Arrived.report _ _ rfl).trans (Arrived.report _ _ rfl)

theorem Arrived.finishOne (env : QueueEnv) (s : QueueState) (p : Settling) : Arrived s (Contraagent.finishOne env s p) := by
  unfold Contraagent.finishOne
  dsimp only
  have first := ((Arrived.markDone s p.result).trans (Arrived.reportEnd _ p)).trans
    (Arrived.extendCore env (env.followUp p.result) (Contraagent.reportEnd (Contraagent.markDone s p.result) p))
  split
  · exact first
  · exact first.trans (Arrived.skipStartable env _ _)

theorem Arrived.drain (env : QueueEnv) : ∀ (fuel : Nat) (s : QueueState), Arrived s (Contraagent.drain env fuel s) := by
  intro fuel
  induction fuel with
  | zero => intro s; exact Arrived.refl s
  | succ fuel ih =>
    intro s
    unfold Contraagent.drain
    split
    · exact Arrived.refl s
    · rename_i p rest _
      exact ((Arrived.same (s := s) (t := { s with settling := rest }) rfl rfl rfl rfl).trans (Arrived.finishOne env _ p)).trans
        (ih _)

theorem Arrived.settle (env : QueueEnv) (s : QueueState) (result : TaskResult) (attempt : Nat) :
    Arrived s (Contraagent.settle env s result attempt) :=
  (Arrived.push s result attempt).trans (Arrived.drain env _ _)

theorem Arrived.defer (env : QueueEnv) (s : QueueState) (task : Task) (why : Deferral) :
    Arrived s (Contraagent.defer env s task why) :=
  (Arrived.report _ _ rfl).trans (Arrived.settle env _ _ _)

theorem Arrived.deferEach (env : QueueEnv) :
    ∀ (tasks : List (Task × Deferral)) (s : QueueState), Arrived s (Contraagent.deferEach env s tasks) := by
  intro tasks
  induction tasks with
  | nil => intro s; exact Arrived.refl s
  | cons tw rest ih => intro s; exact (Arrived.defer env s tw.1 tw.2).trans (ih _)

theorem Arrived.dequeueEach :
    ∀ (tasks : List (Task × Deferral)) (s : QueueState), Arrived s (tasks.foldl (fun s tw => s.dequeue tw.1.id) s) := by
  intro tasks
  induction tasks with
  | nil => intro s; exact Arrived.refl s
  | cons tw rest ih => intro s; exact (Arrived.dequeue s tw.1.id).trans (ih _)

theorem Arrived.deferAll (env : QueueEnv) (s : QueueState) (tasks : List (Task × Deferral)) :
    Arrived s (Contraagent.deferAll env s tasks) :=
  (Arrived.dequeueEach tasks s).trans (Arrived.deferEach env tasks _)

/-! ## What the queue is told -/

theorem Arrived.add (env : QueueEnv) (s : QueueState) (task : Task) : Arrived s (Contraagent.add env s task).1 :=
  (Arrived.addCore env s task).trans (Arrived.drain env _ _)

theorem Arrived.extend (env : QueueEnv) :
    ∀ (tasks : List Task) (s : QueueState), Arrived s (Contraagent.extend env s tasks) := by
  intro tasks
  induction tasks with
  | nil => intro s; exact Arrived.refl s
  | cons task rest ih =>
    intro s
    unfold Contraagent.extend
    split
    · exact ih s
    · have added := Arrived.add env s task
      split
      · rename_i t accepted is
        rw [is] at added
        exact added.trans (ih _)
      · rename_i t refused is
        rw [is] at added
        exact (added.trans (Arrived.settle env _ _ _)).trans (ih _)

/-! ## A pass -/

theorem Arrived.markReady (now : Time) (s : QueueState) : Arrived s (Contraagent.markReady now s) := by
  refine Arrived.mapQueued s _ fun e => ?_
  split <;> exact ⟨rfl, rfl, rfl⟩

theorem Arrived.deferClosed (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState) :
    Arrived s (Contraagent.deferClosed cfg env now s) :=
  Arrived.deferAll env s _

/-- A queued task starts: it leaves the queued tasks, the log tells of its start, and it joins
the running tasks with its id, key and mark. -/
theorem Arrived.start (s : QueueState) (found : QueueEntry) (held : found ∈ s.queued) (event : QueueEvent)
    (plain : event.records = false) (entry : QueueEntry) (id : found.task.id = entry.task.id)
    (key : found.task.key = entry.task.key) (mark : found.cancelled = entry.cancelled) :
    Arrived s { (s.dequeue found.task.id).report event with
      running := ((s.dequeue found.task.id).report event).running ++ [entry] } := by
  have reported := (Arrived.dequeue s found.task.id).trans (Arrived.report _ event plain)
  refine ⟨⟨reported.queued, fun e mem => ?_, reported.known, reported.log⟩, reported.quiet⟩
  rcases List.mem_append.mp mem with old | new
  · exact reported.running e old
  · simp only [List.mem_singleton] at new
    subst new
    exact .inl ⟨found, List.mem_append_left _ held, id, key, mark⟩

theorem Arrived.sweep (cfg : QueueConfig) (env : QueueEnv) (now : Time) (late : List (String × Deferral)) :
    ∀ (order : List QueueEntry) (w : Sweep) (s : QueueState), Arrived s (Contraagent.sweep cfg env now late order w s) := by
  intro order
  induction order with
  | nil => intro w s; exact Arrived.refl s
  | cons e rest ih =>
    intro w s
    unfold Contraagent.sweep
    split
    · split
      · exact Arrived.deferAll env s _
      · exact Arrived.refl s
    · split
      · exact ih w s
      · rename_i _ found isFound
        have mem : found ∈ s.queued := List.mem_of_find?_eq_some isFound
        repeat' split
        all_goals first
          | exact ih _ s
          | exact ((Arrived.dequeue s found.task.id).trans (Arrived.defer env _ found.task _)).trans (ih _ _)
          | (dsimp only
             refine (Arrived.start s found mem _ ?_ _ ?_ ?_ ?_).trans (ih _ _) <;> rfl)

theorem Arrived.pass (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState) :
    Arrived s (Contraagent.pass cfg env now s) := by
  unfold Contraagent.pass
  dsimp only
  exact ((Arrived.deferClosed cfg env now s).trans (Arrived.markReady now _)).trans (Arrived.sweep cfg env now _ _ _ _)

/-! ## A task ends -/

theorem Arrived.countThrottle (cfg : QueueConfig) (now : Time) (task : Task) (stop : Stop) (s : QueueState) :
    Arrived s (Contraagent.countThrottle cfg now task stop s) := by
  unfold Contraagent.countThrottle
  split
  · dsimp only
    split
    · exact (Arrived.same (s := s)
        (t := { s with consecThrottled := s.consecThrottled + 1, throttledUntil := some (now + cfg.throttleS) })
        rfl rfl rfl rfl).trans (Arrived.report _ _ rfl)
    · exact Arrived.same rfl rfl rfl rfl
  · exact Arrived.same rfl rfl rfl rfl

theorem Arrived.giveUp (env : QueueEnv) (s : QueueState) : Arrived s (Contraagent.giveUp env s) := by
  unfold Contraagent.giveUp Contraagent.giveUpList
  exact Arrived.deferAll env s _

theorem Moved.report (s : QueueState) (event : QueueEvent) : Moved s (s.report event) :=
  ⟨fun e mem => .inl ⟨e, mem, rfl, rfl, rfl⟩, fun e mem => .inl ⟨e, List.mem_append_right _ mem, rfl, rfl, rfl⟩,
    fun _ mem => mem, List.suffix_cons _ _⟩

/-- A task of an id `s` knows and holds neither queued nor running is not held in `t`. -/
theorem Moved.unheld {s t : QueueState} (h : Moved s t) {id : String} (known : id ∈ s.known)
    (none : ∀ e ∈ s.queued ++ s.running, e.task.id ≠ id) :
    id ∈ t.known ∧ ∀ e ∈ t.queued ++ t.running, e.task.id ≠ id := by
  refine ⟨h.known _ known, fun e mem same => ?_⟩
  rcases List.mem_append.mp mem with queued | running
  · rcases h.queued e queued with ⟨old, held, oid, _, _⟩ | ⟨old, held, oid, _, _, _⟩ | fresh
    · exact none old (List.mem_append_left _ held) (oid.trans same)
    · exact none old (List.mem_append_right _ held) (oid.trans same)
    · exact fresh.1 (same ▸ known)
  · rcases h.running e running with ⟨old, held, oid, _, _⟩ | fresh
    · exact none old held (oid.trans same)
    · exact fresh.1 (same ▸ known)

/-- A running task that `t` holds marked was running and marked in `s`, when `s` holds no
queued task marked. -/
theorem Moved.marked {s t : QueueState} (h : Moved s t) (unmarked : ∀ e ∈ s.queued, e.cancelled = false)
    {e : QueueEntry} (mem : e ∈ t.running) (mark : e.cancelled = true) :
    ∃ old ∈ s.running, old.task.id = e.task.id ∧ old.task.key = e.task.key ∧ old.cancelled = true := by
  rcases h.running e mem with ⟨old, held, oid, okey, omark⟩ | fresh
  · rcases List.mem_append.mp held with queued | running
    · rw [unmarked old queued, mark] at omark
      cases omark
    · exact ⟨old, running, oid, okey, omark.trans mark⟩
  · rw [fresh.2.1] at mark
    cases mark

/-- `t` holds no queued task marked when `s` holds none. -/
theorem Moved.unmarked {s t : QueueState} (h : Moved s t) (unmarked : ∀ e ∈ s.queued, e.cancelled = false) :
    ∀ e ∈ t.queued, e.cancelled = false := by
  intro e mem
  rcases h.queued e mem with ⟨old, held, _, _, omark⟩ | ⟨_, _, _, _, _, mark⟩ | fresh
  · rw [← omark]; exact unmarked old held
  · exact mark
  · exact fresh.2.1

/-- The log of `t` tells of every task that `t` holds as queued, when the log of `s` tells so
of every task that `s` holds. -/
theorem Moved.accepted {s t : QueueState} (h : Moved s t)
    (accepted : ∀ e ∈ s.queued ++ s.running, ∃ task, task.id = e.task.id ∧ task.key = e.task.key
      ∧ QueueEvent.queued task ∈ s.log) :
    ∀ e ∈ t.queued ++ t.running, ∃ task, task.id = e.task.id ∧ task.key = e.task.key ∧ QueueEvent.queued task ∈ t.log := by
  have from_old : ∀ old ∈ s.queued ++ s.running, ∀ e : QueueEntry, old.task.id = e.task.id → old.task.key = e.task.key →
      ∃ task, task.id = e.task.id ∧ task.key = e.task.key ∧ QueueEvent.queued task ∈ t.log := by
    intro old held e oid okey
    obtain ⟨task, tid, tkey, told⟩ := accepted old held
    exact ⟨task, tid.trans oid, tkey.trans okey, h.log.subset told⟩
  intro e mem
  rcases List.mem_append.mp mem with queued | running
  · rcases h.queued e queued with ⟨old, held, oid, okey, _⟩ | ⟨old, held, oid, okey, _, _⟩ | fresh
    · exact from_old old (List.mem_append_left _ held) e oid okey
    · exact from_old old (List.mem_append_right _ held) e oid okey
    · exact fresh.2.2
  · rcases h.running e running with ⟨old, held, oid, okey, _⟩ | fresh
    · exact from_old old held e oid okey
    · exact fresh.2.2

/-- A result `done` records that no retry follows: its stop is no stop to retry, or a cancel marked
the task, whose run stopped `asked` or not. -/
theorem doneResult_retry {retryOn : List Stop} {e : QueueEntry} {outcome : Outcome}
    (asks : ¬ (outcome.stop = Stop.asked ∧ e.cancelled = false)) (stop : retryOn.contains (doneResult e outcome).stop = false) :
    retryOn.contains outcome.stop = false ∨ e.cancelled = true := by
  by_cases a : outcome.stop = Stop.asked
  · right
    cases h : e.cancelled
    · exact absurd ⟨a, h⟩ asks
    · rfl
  · left
    unfold doneResult at stop
    simpa [a] using stop

/-- Whether `done` takes an end of `e` with `outcome` for an asked end: its stop is `asked`
and no cancel marked the task. -/
theorem done_asks_iff (outcome : Outcome) (e : QueueEntry) :
    ((outcome.stop == Stop.asked) = true ∧ ¬ e.cancelled = true)
      ↔ (outcome.stop = Stop.asked ∧ e.cancelled = false) := by
  simp

/-- An end that is not an asked end has a stop other than `asked`, or a cancel marked the task. -/
theorem ends_of_not_asks {outcome : Outcome} {e : QueueEntry}
    (asks : ¬ (outcome.stop = Stop.asked ∧ e.cancelled = false)) :
    outcome.stop ≠ Stop.asked ∨ e.cancelled = true := by
  by_cases asked : outcome.stop = Stop.asked
  · exact .inr (by simpa using fun h => asks ⟨asked, h⟩)
  · exact .inl asked

/-- A task's end, of a task the queue runs, when it does not end `deferred` and is not an
asked end (its stop is not `asked`, or a cancel marked it): the queue keeps
what `Moved` says, and the events it adds to the log tell first of the task's result as the
runner returned it, then of no other result. When the task is not retried, which it is not
when its stop is not one to retry or a cancel marked it, and the queue holds no queued task of
its id, the queue holds no task of its id afterwards. -/
theorem done_result (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState) (id : String)
    (outcome : Outcome) (waitS : Duration) {e : QueueEntry} (found : s.running.find? (·.task.id == id) = some e)
    (plain : outcome.stop ≠ Stop.deferred) (ends : outcome.stop ≠ Stop.asked ∨ e.cancelled = true) :
    Moved s (Contraagent.done cfg env now s id outcome waitS)
      ∧ (∃ rest, (Contraagent.done cfg env now s id outcome waitS).log
          = rest ++ .result (doneResult e outcome) e.attempt :: s.log ∧ ∀ event ∈ rest, event.records = false)
      ∧ ((cfg.retryOn.contains outcome.stop = false ∨ e.cancelled = true) → e.task.id ∈ s.known →
          (∀ q ∈ s.queued, q.task.id ≠ e.task.id) →
          ∀ other ∈ (Contraagent.done cfg env now s id outcome waitS).queued
            ++ (Contraagent.done cfg env now s id outcome waitS).running, other.task.id ≠ e.task.id) := by
  have its : e.task.id = id := by simpa using List.find?_some found
  have differs : (outcome.stop == Stop.deferred) = false := by simpa using plain
  have outArrived : Arrived s { s with running := s.running.filter (·.task.id != id) } :=
    Arrived.keep (fun q held => ⟨q, held, rfl, rfl, rfl⟩)
      (fun r held => ⟨r, (List.mem_filter.mp held).1, rfl, rfl, rfl⟩) (fun _ held => held) rfl
  have reported := outArrived.toMoved.trans
    (Moved.report { s with running := s.running.filter (·.task.id != id) } (.result (doneResult e outcome) e.attempt))
  have counted := Arrived.countThrottle cfg now e.task outcome.stop
    (({ s with running := s.running.filter (·.task.id != id) } : QueueState).report (.result (doneResult e outcome) e.attempt))
  -- The log of a state that the count's state reached with no result: the result first.
  have logOf : ∀ u, Arrived (Contraagent.countThrottle cfg now e.task outcome.stop
      (({ s with running := s.running.filter (·.task.id != id) } : QueueState).report
        (.result (doneResult e outcome) e.attempt))) u →
      ∃ rest, u.log = rest ++ .result (doneResult e outcome) e.attempt :: s.log ∧ ∀ event ∈ rest, event.records = false := by
    intro u later
    obtain ⟨rest, is, quiet⟩ := (counted.trans later).quiet
    exact ⟨rest, is, quiet⟩
  -- No task of the id is left running.
  have outNone : (∀ q ∈ s.queued, q.task.id ≠ e.task.id) →
      ∀ q ∈ ({ s with running := s.running.filter (·.task.id != id) } : QueueState).queued
        ++ ({ s with running := s.running.filter (·.task.id != id) } : QueueState).running, q.task.id ≠ e.task.id := by
    intro none q mem
    rcases List.mem_append.mp mem with queued | running
    · exact none q queued
    · have := (List.mem_filter.mp running).2
      simp only [bne_iff_ne, ne_eq] at this
      rw [its]
      exact this
  have notAsked : ¬ ((outcome.stop == Stop.asked) = true ∧ ¬ e.cancelled = true) := by
    rw [done_asks_iff]
    rintro ⟨asked, unmarked⟩
    rcases ends with other | marked
    · exact other asked
    · simp [marked] at unmarked
  unfold Contraagent.done
  rw [found]
  dsimp only
  rw [ite_eq_right notAsked]
  rw [differs]
  simp only [Bool.false_eq_true, ↓reduceIte]
  split
  · -- Retried: the task waits again, first in the queue.
    rename_i retried
    have retry := counted.trans (Arrived.report _ (.retry e.task outcome.stop waitS) rfl)
    refine ⟨⟨fun q mem => ?_, fun r mem => ?_, ?_, ?_⟩, ?_, ?_⟩
    · rcases List.mem_cons.mp mem with rfl | old
      · have unmarked : e.cancelled = false := by simpa using retried.2.2.2.2
        exact .inr (.inl ⟨e, List.mem_of_find?_eq_some found, rfl, rfl, unmarked, unmarked⟩)
      · rcases (reported.trans retry.toMoved).queued q old with
          ⟨o, held, oid, okey, omark⟩ | ⟨o, held, oid, okey, ou, qu⟩ | fresh
        · exact .inl ⟨o, held, oid, okey, omark⟩
        · exact .inr (.inl ⟨o, held, oid, okey, ou, qu⟩)
        · exact .inr (.inr fresh)
    · exact (reported.trans retry.toMoved).running r mem
    · exact (reported.trans retry.toMoved).known
    · exact (reported.trans retry.toMoved).log
    · obtain ⟨rest, is, quiet⟩ := logOf _ (Arrived.report _ (.retry e.task outcome.stop waitS) rfl)
      exact ⟨rest, is, quiet⟩
    · rintro (stop | marked) _ _
      · exact absurd retried.1 (by simpa using stop)
      · exact absurd retried.2.2.2.2 (by simp [marked])
  · -- Not retried: the result waits to finish.
    have settled := Arrived.settle env (Contraagent.countThrottle cfg now e.task outcome.stop
        (({ s with running := s.running.filter (·.task.id != id) } : QueueState).report
          (.result (doneResult e outcome) e.attempt))) (doneResult e outcome) e.attempt
    have whole := (reported.trans counted.toMoved).trans settled.toMoved
    refine ⟨whole, logOf _ settled, fun _ known none => ?_⟩
    have unheld := ((Moved.report _ _).trans (counted.toMoved.trans settled.toMoved)).unheld
      (s := { s with running := s.running.filter (·.task.id != id) }) known (outNone none)
    exact unheld.2

/-- The end of a task the queue does not run changes nothing. -/
theorem done_none (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState) (id : String)
    (outcome : Outcome) (waitS : Duration) (none : s.running.find? (·.task.id == id) = none) :
    Contraagent.done cfg env now s id outcome waitS = s := by
  unfold Contraagent.done
  rw [none]

/-- A task's end `deferred`, of a task the queue runs, reports no result. -/
theorem Arrived.done_deferred (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState) (id : String)
    (outcome : Outcome) (waitS : Duration) {e : QueueEntry} (found : s.running.find? (·.task.id == id) = some e)
    (deferred : outcome.stop = Stop.deferred) : Arrived s (Contraagent.done cfg env now s id outcome waitS) := by
  have same : (outcome.stop == Stop.deferred) = true := by simpa using deferred
  have notAsked : ¬ ((outcome.stop == Stop.asked) = true ∧ ¬ e.cancelled = true) := by
    rw [done_asks_iff, deferred]
    simp [Stop.deferred, Stop.asked]
  unfold Contraagent.done
  rw [found]
  dsimp only
  rw [ite_eq_right notAsked]
  rw [same]
  simp only [↓reduceIte]
  have out : Arrived s { s with running := s.running.filter (·.task.id != id) } :=
    Arrived.keep (fun q held => ⟨q, held, rfl, rfl, rfl⟩)
      (fun r held => ⟨r, (List.mem_filter.mp held).1, rfl, rfl, rfl⟩) (fun _ held => held) rfl
  exact (out.trans (Arrived.report _ (.deferred e.task outcome.cause) rfl)).trans (Arrived.settle env _ _ _)

/-- An asked end, of a task the queue runs and no cancel marked, reports no result: the task
leaves those that run and waits, queued, first, for the answer. -/
theorem Arrived.done_asked (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState) (id : String)
    (outcome : Outcome) (waitS : Duration) {e : QueueEntry} (found : s.running.find? (·.task.id == id) = some e)
    (asked : outcome.stop = Stop.asked) (unmarked : e.cancelled = false) :
    Arrived s (Contraagent.done cfg env now s id outcome waitS) := by
  have is : (outcome.stop == Stop.asked) = true ∧ ¬ e.cancelled = true :=
    (done_asks_iff outcome e).mpr ⟨asked, unmarked⟩
  unfold Contraagent.done
  rw [found]
  dsimp only
  rw [ite_eq_left is]
  have out : Arrived s { s with running := s.running.filter (·.task.id != id) } :=
    Arrived.keep (fun q held => ⟨q, held, rfl, rfl, rfl⟩)
      (fun r held => ⟨r, (List.mem_filter.mp held).1, rfl, rfl, rfl⟩) (fun _ held => held) rfl
  have reported := out.trans (Arrived.report _ (.asked e.task outcome.question) rfl)
  refine ⟨⟨fun q mem => ?_, reported.running, reported.known, reported.log⟩, reported.quiet⟩
  rcases List.mem_cons.mp mem with rfl | old
  · exact .inr (.inl ⟨e, List.mem_of_find?_eq_some found, rfl, rfl, unmarked, unmarked⟩)
  · exact reported.queued q old

/-- A task's end keeps what `Moved` says, whatever the runner returned. -/
theorem Moved.done (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState) (id : String)
    (outcome : Outcome) (waitS : Duration) : Moved s (Contraagent.done cfg env now s id outcome waitS) := by
  cases found : s.running.find? (·.task.id == id) with
  | none =>
    unfold Contraagent.done
    rw [found]
    exact Moved.refl s
  | some e =>
    by_cases deferred : outcome.stop = Stop.deferred
    · exact (Arrived.done_deferred cfg env now s id outcome waitS found deferred).toMoved
    · by_cases asks : outcome.stop = Stop.asked ∧ e.cancelled = false
      · exact (Arrived.done_asked cfg env now s id outcome waitS found asks.1 asks.2).toMoved
      · exact (done_result cfg env now s id outcome waitS found deferred (ends_of_not_asks asks)).1

/-- A cancel of a key with a queued task: the queue keeps what `Moved` says; the events it adds
to the log tell first of the task's result, `cancelled`, then of no other result; and when the
queue runs no task of the queued task's id, it holds no task of that id afterwards. -/
theorem cancel_queued (env : QueueEnv) (s : QueueState) (key : Key) {e : QueueEntry}
    (found : s.queued.find? (·.task.key == key) = some e) :
    Moved s (Contraagent.cancel env s key).1
      ∧ (∃ rest, (Contraagent.cancel env s key).1.log = rest ++ .result (TaskResult.cancelled e.task) e.attemptOn :: s.log
          ∧ ∀ event ∈ rest, event.records = false)
      ∧ (e.task.id ∈ s.known → (∀ r ∈ s.running, r.task.id ≠ e.task.id) →
          ∀ other ∈ (Contraagent.cancel env s key).1.queued ++ (Contraagent.cancel env s key).1.running,
            other.task.id ≠ e.task.id) := by
  unfold Contraagent.cancel
  rw [found]
  dsimp only
  have reported := (Arrived.dequeue s e.task.id).toMoved.trans
    (Moved.report (s.dequeue e.task.id) (.result (TaskResult.cancelled e.task) e.attemptOn))
  have settled := Arrived.settle env ((s.dequeue e.task.id).report (.result (TaskResult.cancelled e.task) e.attemptOn))
    (TaskResult.cancelled e.task) e.attempt
  refine ⟨reported.trans settled.toMoved, ?_, fun known none => ?_⟩
  · obtain ⟨rest, is, quiet⟩ := settled.quiet
    exact ⟨rest, is, quiet⟩
  · refine ((Moved.report _ _).trans settled.toMoved).unheld (s := s.dequeue e.task.id) known ?_ |>.2
    intro q mem
    rcases List.mem_append.mp mem with queued | running
    · have := (List.mem_filter.mp queued).2
      simp only [bne_iff_ne, ne_eq] at this
      exact this
    · exact none q running

/-- A cancel of a key with no queued task and a running one marks the running tasks of the
key, and changes nothing else. -/
theorem cancel_running (env : QueueEnv) (s : QueueState) (key : Key)
    (none : s.queued.find? (·.task.key == key) = none) (runs : s.running.any (·.task.key == key) = true) :
    (Contraagent.cancel env s key).1
      = { s with running := s.running.map fun r => if r.task.key == key then { r with cancelled := true } else r } := by
  unfold Contraagent.cancel
  rw [none]
  simp [runs]

/-- A cancel of a key with no task queued or running changes nothing. -/
theorem cancel_idle (env : QueueEnv) (s : QueueState) (key : Key)
    (none : s.queued.find? (·.task.key == key) = none) (idle : s.running.any (·.task.key == key) = false) :
    (Contraagent.cancel env s key).1 = s := by
  unfold Contraagent.cancel
  rw [none]
  simp [idle]

/-! ## In every state the queue reaches -/

/-- In every state the queue reaches, its log tells of every task it holds, queued or running,
as queued, with the task's id and key. -/
theorem _root_.Contraagent.Reachable.accepted {cfg : QueueConfig} {s : QueueState} (h : Contraagent.Reachable cfg s) :
    ∀ e ∈ s.queued ++ s.running, ∃ task, task.id = e.task.id ∧ task.key = e.task.key ∧ QueueEvent.queued task ∈ s.log := by
  induction h with
  | start => intro e mem; simp at mem
  | added env s task _ ih => exact (Arrived.add env s task).accepted ih
  | extended env s tasks _ ih => exact (Arrived.extend env tasks s).accepted ih
  | cancelled env s key _ ih =>
    cases found : s.queued.find? (·.task.key == key) with
    | some e => exact (cancel_queued env s key found).1.accepted ih
    | none =>
      cases runs : s.running.any (·.task.key == key) with
      | true =>
        rw [cancel_running env s key found runs]
        intro e mem
        rcases List.mem_append.mp mem with queued | running
        · exact ih e (List.mem_append_left _ queued)
        · obtain ⟨old, held, rfl⟩ := List.mem_map.mp running
          obtain ⟨task, tid, tkey, told⟩ := ih old (List.mem_append_right _ held)
          refine ⟨task, ?_, ?_, told⟩ <;> split <;> assumption
      | false =>
        rw [cancel_idle env s key found runs]
        exact ih
  | passed env now s _ ih => exact (Arrived.pass _ env now s).accepted ih
  | ended env now s id outcome waitS _ ih => exact (Moved.done _ env now s id outcome waitS).accepted ih
  | gaveUp env s _ ih => exact (Arrived.giveUp env s).accepted ih
  | woken s key question _ ih => exact (Arrived.wake s key question).accepted ih

/-- In every state the queue reaches, no queued task is marked: only a running task is
marked, and a marked task is not retried. -/
theorem _root_.Contraagent.Reachable.unmarked {cfg : QueueConfig} {s : QueueState} (h : Contraagent.Reachable cfg s) :
    ∀ e ∈ s.queued, e.cancelled = false := by
  induction h with
  | start => intro e mem; simp at mem
  | added env s task _ ih => exact (Arrived.add env s task).unmarked ih
  | extended env s tasks _ ih => exact (Arrived.extend env tasks s).unmarked ih
  | cancelled env s key _ ih =>
    cases found : s.queued.find? (·.task.key == key) with
    | some e => exact (cancel_queued env s key found).1.unmarked ih
    | none =>
      cases runs : s.running.any (·.task.key == key) with
      | true =>
        rw [cancel_running env s key found runs]
        exact ih
      | false =>
        rw [cancel_idle env s key found runs]
        exact ih
  | passed env now s _ ih => exact (Arrived.pass _ env now s).unmarked ih
  | ended env now s id outcome waitS _ ih => exact (Moved.done _ env now s id outcome waitS).unmarked ih
  | gaveUp env s _ ih => exact (Arrived.giveUp env s).unmarked ih
  | woken s key question _ ih => exact (Arrived.wake s key question).unmarked ih

/-- In every state the queue reaches, a task of an id that it holds, or that its log tells of
as queued, is of an id it knows; and a task it holds is held once, queued or running. -/
theorem _root_.Contraagent.Reachable.held_known {cfg : QueueConfig} {s : QueueState} (h : Contraagent.Reachable cfg s)
    {id : String} (held : (∃ e ∈ s.queued ++ s.running, e.task.id = id)
      ∨ ∃ task, task.id = id ∧ QueueEvent.queued task ∈ s.log) : id ∈ s.known := by
  have once := (h.idsOnce id)
  have bound : 1 ≤ knownBound s id := by
    rcases held with ⟨e, mem, its⟩ | ⟨task, its, told⟩
    · have : 1 ≤ idCount id s := by
        unfold idCount
        rcases List.mem_append.mp mem with queued | running
        · have : 0 < s.queued.countP (·.task.id == id) := List.countP_pos_iff.mpr ⟨e, queued, by simp [its]⟩
          omega
        · have : 0 < s.running.countP (·.task.id == id) := List.countP_pos_iff.mpr ⟨e, running, by simp [its]⟩
          omega
      omega
    · have : 1 ≤ acceptedOf id s.log := List.countP_pos_iff.mpr ⟨_, told, by simp [its]⟩
      omega
  unfold knownBound at bound
  split at bound
  · assumption
  · omega

/-- In every state the queue reaches, a task it runs is not also queued, nor run twice. -/
theorem _root_.Contraagent.Reachable.running_alone {cfg : QueueConfig} {s : QueueState} (h : Contraagent.Reachable cfg s)
    {e : QueueEntry} (running : e ∈ s.running) : ∀ q ∈ s.queued, q.task.id ≠ e.task.id := by
  intro q queued same
  have once := (h.idsOnce e.task.id).2
  have q1 : 1 ≤ s.queued.countP (·.task.id == e.task.id) := List.countP_pos_iff.mpr ⟨q, queued, by simp [same]⟩
  have r1 : 1 ≤ s.running.countP (·.task.id == e.task.id) := List.countP_pos_iff.mpr ⟨e, running, by simp⟩
  have : knownBound s e.task.id ≤ 1 := by unfold knownBound; split <;> omega
  unfold idCount at once
  omega

end QueueState

/-- info: 'Contraagent.Reachable.accepted' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Reachable.accepted

end Contraagent
