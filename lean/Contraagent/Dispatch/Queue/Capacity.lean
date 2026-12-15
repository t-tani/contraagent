import Contraagent.Dispatch.Queue.Reachable

/-!
# A claim capacity is not passed

Of the description of the work queue: while the capacity of a claim name is the number `n`
at every pass, at most `n` tasks that run or whose attempt goes on hold the name
(`ReachableWithin.capacity`). A task that waits for an answer keeps its claims: the queue
counts it with the running tasks (`QueueState.holding`). Only a pass begins an attempt, and it
begins one only while every name the task claims has room (`free`); a task whose attempt goes on
that runs again holds its claims already, and everything else the queue does holds no task more
(`HoldsLess`): it leaves the tasks that run or whose attempt goes on as they are, ends some, or
moves one between those that run and those that wait. A task as it starts claims the names of
the task the queue held (`QueueEnv.started_claims`).
-/

namespace Contraagent

/-! ## What leaves the running tasks as they are -/

theorem skipStartable_running (env : QueueEnv) : ∀ (ids : List String) (s : QueueState),
    (skipStartable env s ids).running = s.running := by
  intro ids
  induction ids with
  | nil => intro s; rfl
  | cons id rest ih =>
    intro s
    unfold skipStartable
    split
    · exact ih s
    · split
      · dsimp only
        split
        · exact ih _
        · exact ih _
      · exact ih s

theorem addCore_running (env : QueueEnv) (s : QueueState) (task : Task) :
    (addCore env s task).1.running = s.running := by
  unfold addCore
  split
  · rfl
  · dsimp only
    split
    · rfl
    · split
      · rfl
      · exact skipStartable_running env _ _

theorem extendCore_running (env : QueueEnv) : ∀ (tasks : List Task) (s : QueueState),
    (extendCore env s tasks).running = s.running := by
  intro tasks
  induction tasks with
  | nil => intro s; rfl
  | cons task rest ih =>
    intro s
    unfold extendCore
    split
    · exact ih s
    · have one := addCore_running env s task
      split
      · rename_i s' eq
        rw [eq] at one
        exact (ih s').trans one
      · rename_i s' eq
        rw [eq] at one
        exact (ih _).trans one

theorem finishOne_running (env : QueueEnv) (s : QueueState) (p : Settling) :
    (finishOne env s p).running = s.running := by
  have marked : (reportEnd (markDone s p.result) p).running = s.running := by
    unfold reportEnd markDone
    dsimp only
    repeat' split
    all_goals rfl
  unfold finishOne
  dsimp only
  split
  · exact (extendCore_running env _ _).trans marked
  · exact (skipStartable_running env _ _).trans ((extendCore_running env _ _).trans marked)

theorem drain_running (env : QueueEnv) : ∀ (fuel : Nat) (s : QueueState), (drain env fuel s).running = s.running := by
  intro fuel
  induction fuel with
  | zero => intro s; rfl
  | succ fuel ih =>
    intro s
    unfold drain
    split
    · rfl
    · exact (ih _).trans (finishOne_running env _ _)

theorem settle_running (env : QueueEnv) (s : QueueState) (result : TaskResult) (attempt : Nat) :
    (settle env s result attempt).running = s.running :=
  drain_running env env.fuel _

theorem defer_running (env : QueueEnv) (s : QueueState) (task : Task) (why : Deferral) :
    (defer env s task why).running = s.running :=
  settle_running env _ _ _

theorem deferEach_running (env : QueueEnv) : ∀ (tasks : List (Task × Deferral)) (s : QueueState),
    (deferEach env s tasks).running = s.running := by
  intro tasks
  induction tasks with
  | nil => intro s; rfl
  | cons tw rest ih =>
    intro s
    obtain ⟨task, why⟩ := tw
    unfold deferEach
    exact (ih _).trans (defer_running env s task why)

theorem dequeued_running (tasks : List (Task × Deferral)) : ∀ s : QueueState,
    (tasks.foldl (fun s tw => s.dequeue tw.1.id) s).running = s.running := by
  induction tasks with
  | nil => intro s; rfl
  | cons tw rest ih => intro s; exact ih _

theorem deferAll_running (env : QueueEnv) (s : QueueState) (tasks : List (Task × Deferral)) :
    (deferAll env s tasks).running = s.running :=
  (deferEach_running env tasks _).trans (dequeued_running tasks s)

theorem add_running (env : QueueEnv) (s : QueueState) (task : Task) : (add env s task).1.running = s.running :=
  (drain_running env env.fuel _).trans (addCore_running env s task)

theorem extend_running (env : QueueEnv) : ∀ (tasks : List Task) (s : QueueState),
    (extend env s tasks).running = s.running := by
  intro tasks
  induction tasks with
  | nil => intro s; rfl
  | cons task rest ih =>
    intro s
    unfold extend
    split
    · exact ih s
    · have one := add_running env s task
      split
      · rename_i s' eq
        rw [eq] at one
        exact (ih s').trans one
      · rename_i s' eq
        rw [eq] at one
        exact (ih _).trans ((settle_running env _ _ _).trans one)

theorem countThrottle_running (cfg : QueueConfig) (now : Time) (task : Task) (stop : Stop) (s : QueueState) :
    (countThrottle cfg now task stop s).running = s.running := by
  unfold countThrottle
  split
  · dsimp only
    split <;> rfl
  · rfl

theorem countThrottle_queued (cfg : QueueConfig) (now : Time) (task : Task) (stop : Stop) (s : QueueState) :
    (countThrottle cfg now task stop s).queued = s.queued := by
  unfold countThrottle
  split
  · dsimp only
    split <;> rfl
  · rfl

/-- A task's end leaves the running tasks as they are, or without the task that ended. -/
theorem done_running (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState) (id : String)
    (outcome : Outcome) (waitS : Duration) :
    (done cfg env now s id outcome waitS).running = s.running ∨
      (done cfg env now s id outcome waitS).running = s.running.filter (·.task.id != id) := by
  unfold done
  split
  · exact Or.inl rfl
  · right
    dsimp only
    repeat' split
    all_goals first
      | rfl
      | exact settle_running env _ _ _
      | exact countThrottle_running cfg now _ _ _
      | exact (settle_running env _ _ _).trans (countThrottle_running cfg now _ _ _)

theorem giveUp_running (env : QueueEnv) (s : QueueState) : (giveUp env s).running = s.running := by
  unfold giveUp giveUpList
  exact deferAll_running env s _

/-! ## The tasks that run or whose attempt goes on -/

namespace QueueState

/-- The tasks that run or whose attempt goes on (`holding`). -/
def holders (s : QueueState) : List Task := s.holding.map (·.task)

theorem held_eq (s : QueueState) (name : String) :
    s.held name = s.holders.countP (·.claims.contains name) := by
  unfold held holders
  rw [List.countP_map]
  rfl

theorem holders_eq (s : QueueState) :
    s.holders = s.running.map (·.task) ++ (s.queued.filter (·.question.isSome)).map (·.task) := by
  unfold holders holding
  rw [List.map_append]

end QueueState

/-- The queued tasks changed in what neither their task nor their question is: the same tasks
run or go on. -/
theorem holders_queued_map (s : QueueState) (f : QueueEntry → QueueEntry)
    (same : ∀ e, (f e).question = e.question ∧ (f e).task = e.task) :
    { s with queued := s.queued.map f }.holders = s.holders := by
  rw [QueueState.holders_eq, QueueState.holders_eq]
  dsimp only
  rw [List.filter_map, List.map_map]
  have keep : ((·.question.isSome) ∘ f : QueueEntry → Bool) = (·.question.isSome) := by
    funext e; simp [Function.comp, (same e).1]
  have task : ((·.task) ∘ f : QueueEntry → Task) = (·.task) := by
    funext e; simp [Function.comp, (same e).2]
  rw [keep, task]

theorem apart_eq (env : QueueEnv) (s : QueueState) (task : Task) :
    apart env s task = s.holders.all fun r => !env.conflicts task r := by
  unfold apart QueueState.holders
  rw [List.all_map]
  rfl

/-- What a start needs reads of the queued tasks only the tasks that run or go on. -/
theorem free_same {env : QueueEnv} {s t : QueueState} (holders : t.holders = s.holders) (running : t.running = s.running)
    (task : Task) : free env t task = free env s task := by
  unfold free underCap QueueState.runningOf
  rw [apart_eq, apart_eq, holders, running]
  simp only [QueueState.held_eq, holders]

theorem takes_same {env : QueueEnv} {s t : QueueState} (holders : t.holders = s.holders) (running : t.running = s.running)
    (task head : Task) : takes env t task head = takes env s task head := by
  unfold takes QueueState.runningOf
  simp only [QueueState.held_eq, holders, running]

theorem fits_same {env : QueueEnv} {s t : QueueState} (holders : t.holders = s.holders) (running : t.running = s.running)
    (e : QueueEntry) : fits env t e = fits env s e := by
  unfold fits underCap QueueState.runningOf
  rw [free_same holders running, running]

/-- The tasks that run or whose attempt goes on in `t`, each as many times, are among those of
`s`, in some order: `t` holds no claim and no conflict that `s` does not. -/
def HoldsLess (s t : QueueState) : Prop :=
  ∃ l : List Task, l.Perm t.holders ∧ l.Sublist s.holders

theorem HoldsLess.refl (s : QueueState) : HoldsLess s s :=
  ⟨s.holders, List.Perm.refl _, List.Sublist.refl _⟩

theorem HoldsLess.trans {s t u : QueueState} (first : HoldsLess s t) (second : HoldsLess t u) : HoldsLess s u := by
  obtain ⟨a, pa, sa⟩ := first
  obtain ⟨b, pb, sb⟩ := second
  obtain ⟨c, pc, sc⟩ := List.exists_perm_sublist sb pa.symm
  exact ⟨c, pc.trans pb, sc.trans sa⟩

theorem HoldsLess.held {s t : QueueState} (h : HoldsLess s t) (name : String) : t.held name ≤ s.held name := by
  obtain ⟨l, perm, sub⟩ := h
  rw [QueueState.held_eq, QueueState.held_eq, ← perm.countP_eq]
  exact sub.countP_le

/-- No more running tasks and no more queued tasks whose attempt goes on, in order. -/
theorem HoldsLess.of_sub {s t : QueueState} (running : (t.running.map (·.task)).Sublist (s.running.map (·.task)))
    (queued : ((t.queued.filter (·.question.isSome)).map (·.task)).Sublist
      ((s.queued.filter (·.question.isSome)).map (·.task))) :
    HoldsLess s t := by
  refine ⟨t.holders, List.Perm.refl _, ?_⟩
  rw [QueueState.holders_eq, QueueState.holders_eq]
  exact running.append queued

theorem HoldsLess.same {s t : QueueState} (running : t.running = s.running) (queued : t.queued = s.queued) :
    HoldsLess s t :=
  HoldsLess.of_sub (by rw [running]; exact List.Sublist.refl _) (by rw [queued]; exact List.Sublist.refl _)

/-- Fewer queued tasks, the running ones as they are. -/
theorem HoldsLess.queued_sub {s t : QueueState} (running : t.running = s.running) (queued : t.queued.Sublist s.queued) :
    HoldsLess s t :=
  HoldsLess.of_sub (by rw [running]; exact List.Sublist.refl _) ((queued.filter _).map _)

/-- Queued tasks added whose attempt does not go on, the running ones as they are. -/
theorem HoldsLess.queued_append {s t : QueueState} (running : t.running = s.running) (fresh : List QueueEntry)
    (queued : t.queued = s.queued ++ fresh) (none_ : ∀ e ∈ fresh, e.question = none) : HoldsLess s t := by
  refine HoldsLess.of_sub (by rw [running]; exact List.Sublist.refl _) ?_
  rw [queued, List.filter_append]
  have empty : fresh.filter (·.question.isSome) = [] :=
    List.filter_eq_nil_iff.mpr fun e mem => by simp [none_ e mem]
  rw [empty, List.append_nil]
  exact List.Sublist.refl _

/-- The queued tasks changed in what neither their task nor their question is. -/
theorem HoldsLess.queued_map {s t : QueueState} (running : t.running = s.running) (f : QueueEntry → QueueEntry)
    (queued : t.queued = s.queued.map f) (same : ∀ e, (f e).question = e.question ∧ (f e).task = e.task) :
    HoldsLess s t := by
  refine HoldsLess.of_sub (by rw [running]; exact List.Sublist.refl _) ?_
  rw [queued, List.filter_map, List.map_map]
  have keep : ((·.question.isSome) ∘ f : QueueEntry → Bool) = (·.question.isSome) := by
    funext e; simp [Function.comp, (same e).1]
  have task : ((·.task) ∘ f : QueueEntry → Task) = (·.task) := by
    funext e; simp [Function.comp, (same e).2]
  rw [keep, task]
  exact List.Sublist.refl _

/-- An entry of `l` that `p` drops comes first, with the rest that `p` keeps, among `l`. -/
theorem cons_filter_subperm (p : QueueEntry → Bool) {e : QueueEntry} {l : List QueueEntry} (mem : e ∈ l)
    (drop : p e = false) : ∃ m : List Task, m.Perm (e.task :: (l.filter p).map (·.task)) ∧ m.Sublist (l.map (·.task)) := by
  obtain ⟨a, b, rfl⟩ := List.append_of_mem mem
  refine ⟨(a.filter p).map (·.task) ++ e.task :: (b.filter p).map (·.task), ?_, ?_⟩
  · rw [List.filter_append, List.filter_cons, drop]
    simp only [Bool.false_eq_true, ↓reduceIte, List.map_append]
    exact List.perm_middle
  · rw [List.map_append, List.map_cons]
    exact ((List.filter_sublist).map _).append (((List.filter_sublist).map _).cons_cons _)

/-! ## What holds no task more -/

theorem HoldsLess.queued_cons {s t : QueueState} (running : t.running = s.running) (e : QueueEntry)
    (queued : t.queued = e :: s.queued) (none_ : e.question = none) : HoldsLess s t := by
  refine HoldsLess.of_sub (by rw [running]; exact List.Sublist.refl _) ?_
  rw [queued, List.filter_cons]
  simp only [none_, Option.isSome_none, Bool.false_eq_true, ↓reduceIte]
  exact List.Sublist.refl _

theorem holdsLess_consQueued (s : QueueState) (e : QueueEntry) (none_ : e.question = none) :
    HoldsLess s { s with queued := e :: s.queued } :=
  HoldsLess.queued_cons rfl e rfl none_

/-- The running tasks changed in what their task is not, the queued ones as they are. -/
theorem HoldsLess.running_map {s t : QueueState} (f : QueueEntry → QueueEntry) (running : t.running = s.running.map f)
    (queued : t.queued = s.queued) (same : ∀ e, (f e).task = e.task) : HoldsLess s t := by
  refine HoldsLess.of_sub ?_ (by rw [queued]; exact List.Sublist.refl _)
  rw [running, List.map_map]
  have task : ((·.task) ∘ f : QueueEntry → Task) = (·.task) := by
    funext e; simp [Function.comp, same e]
  rw [task]
  exact List.Sublist.refl _

/-- Fewer running tasks, the queued ones as they are. -/
theorem HoldsLess.running_sub {s t : QueueState} (running : t.running.Sublist s.running) (queued : t.queued = s.queued) :
    HoldsLess s t :=
  HoldsLess.of_sub (running.map _) (by rw [queued]; exact List.Sublist.refl _)

theorem holdsLess_report (s : QueueState) (event : QueueEvent) : HoldsLess s (s.report event) :=
  HoldsLess.same rfl rfl

theorem holdsLess_push (s : QueueState) (result : TaskResult) (attempt : Nat) : HoldsLess s (s.push result attempt) :=
  HoldsLess.same rfl rfl

theorem holdsLess_dequeue (s : QueueState) (id : String) : HoldsLess s (s.dequeue id) :=
  HoldsLess.queued_sub rfl List.filter_sublist

theorem holdsLess_skipStartable (env : QueueEnv) : ∀ (ids : List String) (s : QueueState),
    HoldsLess s (skipStartable env s ids) := by
  intro ids
  induction ids with
  | nil => intro s; exact HoldsLess.refl s
  | cons id rest ih =>
    intro s
    unfold skipStartable
    split
    · exact ih s
    · split
      · dsimp only
        split
        all_goals refine HoldsLess.trans ?_ (ih _)
        · exact (holdsLess_dequeue s id).trans (holdsLess_push _ _ _)
        · exact HoldsLess.queued_map rfl _ rfl fun q => by split <;> exact ⟨rfl, rfl⟩
      · exact ih s

theorem holdsLess_addCore (env : QueueEnv) (s : QueueState) (task : Task) : HoldsLess s (addCore env s task).1 := by
  unfold addCore
  split
  · exact HoldsLess.refl s
  · dsimp only
    split
    · exact HoldsLess.same rfl rfl
    · split
      · exact HoldsLess.same rfl rfl
      · refine HoldsLess.trans ?_ (holdsLess_skipStartable env _ _)
        exact HoldsLess.queued_append rfl _ rfl (by simp)

theorem holdsLess_extendCore (env : QueueEnv) : ∀ (tasks : List Task) (s : QueueState),
    HoldsLess s (extendCore env s tasks) := by
  intro tasks
  induction tasks with
  | nil => intro s; exact HoldsLess.refl s
  | cons task rest ih =>
    intro s
    unfold extendCore
    split
    · exact ih s
    · have one := holdsLess_addCore env s task
      split
      · rename_i s' eq
        rw [eq] at one
        exact one.trans (ih s')
      · rename_i s' eq
        rw [eq] at one
        exact (one.trans (holdsLess_push _ _ _)).trans (ih _)

theorem holdsLess_finishOne (env : QueueEnv) (s : QueueState) (p : Settling) : HoldsLess s (finishOne env s p) := by
  have marked : HoldsLess s (reportEnd (markDone s p.result) p) := by
    apply HoldsLess.same
    all_goals
      unfold reportEnd markDone
      dsimp only
      repeat' split
      all_goals rfl
  unfold finishOne
  dsimp only
  split
  · exact marked.trans (holdsLess_extendCore env _ _)
  · exact (marked.trans (holdsLess_extendCore env _ _)).trans (holdsLess_skipStartable env _ _)

theorem holdsLess_drain (env : QueueEnv) : ∀ (fuel : Nat) (s : QueueState), HoldsLess s (drain env fuel s) := by
  intro fuel
  induction fuel with
  | zero => intro s; exact HoldsLess.refl s
  | succ fuel ih =>
    intro s
    unfold drain
    split
    · exact HoldsLess.refl s
    · refine HoldsLess.trans ?_ (ih _)
      refine HoldsLess.trans ?_ (holdsLess_finishOne env _ _)
      exact HoldsLess.same rfl rfl

theorem holdsLess_settle (env : QueueEnv) (s : QueueState) (result : TaskResult) (attempt : Nat) :
    HoldsLess s (settle env s result attempt) :=
  (holdsLess_push s result attempt).trans (holdsLess_drain env env.fuel _)

theorem holdsLess_defer (env : QueueEnv) (s : QueueState) (task : Task) (why : Deferral) :
    HoldsLess s (defer env s task why) :=
  (holdsLess_report _ _).trans (holdsLess_settle env _ _ _)

theorem holdsLess_deferEach (env : QueueEnv) : ∀ (tasks : List (Task × Deferral)) (s : QueueState),
    HoldsLess s (deferEach env s tasks) := by
  intro tasks
  induction tasks with
  | nil => intro s; exact HoldsLess.refl s
  | cons tw rest ih =>
    intro s
    obtain ⟨task, why⟩ := tw
    unfold deferEach
    exact (holdsLess_defer env s task why).trans (ih _)

theorem holdsLess_dequeued (tasks : List (Task × Deferral)) : ∀ s : QueueState,
    HoldsLess s (tasks.foldl (fun s tw => s.dequeue tw.1.id) s) := by
  induction tasks with
  | nil => intro s; exact HoldsLess.refl s
  | cons tw rest ih => intro s; exact (holdsLess_dequeue s _).trans (ih _)

theorem holdsLess_deferAll (env : QueueEnv) (s : QueueState) (tasks : List (Task × Deferral)) :
    HoldsLess s (deferAll env s tasks) :=
  (holdsLess_dequeued tasks s).trans (holdsLess_deferEach env tasks _)

theorem holdsLess_add (env : QueueEnv) (s : QueueState) (task : Task) : HoldsLess s (add env s task).1 :=
  (holdsLess_addCore env s task).trans (holdsLess_drain env env.fuel _)

theorem holdsLess_extend (env : QueueEnv) : ∀ (tasks : List Task) (s : QueueState),
    HoldsLess s (extend env s tasks) := by
  intro tasks
  induction tasks with
  | nil => intro s; exact HoldsLess.refl s
  | cons task rest ih =>
    intro s
    unfold extend
    split
    · exact ih s
    · have one := holdsLess_add env s task
      split
      · rename_i s' eq
        rw [eq] at one
        exact one.trans (ih s')
      · rename_i s' eq
        rw [eq] at one
        exact (one.trans (holdsLess_settle env _ _ _)).trans (ih _)

theorem holdsLess_cancel (env : QueueEnv) (s : QueueState) (key : Key) : HoldsLess s (cancel env s key).1 := by
  unfold cancel
  split
  · exact ((holdsLess_dequeue s _).trans (holdsLess_report _ _)).trans (holdsLess_settle env _ _ _)
  · split
    · exact HoldsLess.running_map _ rfl rfl fun r => by split <;> rfl
    · exact HoldsLess.refl s

theorem holdsLess_markReady (now : Time) (s : QueueState) : HoldsLess s (markReady now s) :=
  HoldsLess.queued_map rfl _ rfl fun e => by split <;> exact ⟨rfl, rfl⟩

theorem holdsLess_deferClosed (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState) :
    HoldsLess s (deferClosed cfg env now s) :=
  holdsLess_deferAll env s _

theorem holdsLess_countThrottle (cfg : QueueConfig) (now : Time) (task : Task) (stop : Stop) (s : QueueState) :
    HoldsLess s (countThrottle cfg now task stop s) :=
  HoldsLess.same (countThrottle_running cfg now task stop s) (countThrottle_queued cfg now task stop s)

theorem holdsLess_giveUp (env : QueueEnv) (s : QueueState) : HoldsLess s (giveUp env s) := by
  unfold giveUp giveUpList
  exact holdsLess_deferAll env s _

theorem holdsLess_wake (s : QueueState) (key : Key) (question : Nat) : HoldsLess s (wake s key question) :=
  HoldsLess.queued_map rfl _ rfl fun e => by split <;> exact ⟨rfl, rfl⟩

/-- A running task whose run stopped `asked` moves to the queued tasks whose attempt goes on. -/
theorem holdsLess_moves_out {s t : QueueState} {e e' : QueueEntry} (mem : e ∈ s.running)
    (running : t.running = s.running.filter (·.task.id != e.task.id)) (queued : t.queued = e' :: s.queued)
    (task : e'.task = e.task) (cont : e'.question.isSome = true) : HoldsLess s t := by
  obtain ⟨m, perm, sub⟩ := cons_filter_subperm (·.task.id != e.task.id) mem (by simp)
  refine ⟨m ++ (s.queued.filter (·.question.isSome)).map (·.task), ?_, ?_⟩
  · rw [QueueState.holders_eq, running, queued, List.filter_cons]
    simp only [cont, ↓reduceIte, List.map_cons, task]
    exact (perm.append_right _).trans List.perm_middle.symm
  · rw [QueueState.holders_eq]
    exact sub.append (List.Sublist.refl _)

theorem holdsLess_done (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState) (id : String)
    (outcome : Outcome) (waitS : Duration) : HoldsLess s (done cfg env now s id outcome waitS) := by
  unfold done
  split
  · exact HoldsLess.refl s
  · rename_i e found
    have mem : e ∈ s.running := List.mem_of_find?_eq_some found
    have isId : e.task.id = id := by simpa using List.find?_some found
    have out : HoldsLess s { s with running := s.running.filter (·.task.id != id) } :=
      HoldsLess.running_sub List.filter_sublist rfl
    dsimp only
    split
    · subst isId
      exact holdsLess_moves_out mem rfl rfl rfl rfl
    · refine HoldsLess.trans out ?_
      split
      · exact (holdsLess_report _ _).trans (holdsLess_settle env _ _ _)
      · split
        · refine HoldsLess.trans ?_ (holdsLess_consQueued _ _ (by rfl))
          exact ((holdsLess_report _ _).trans (holdsLess_countThrottle cfg now _ _ _)).trans (holdsLess_report _ _)
        · exact ((holdsLess_report _ _).trans (holdsLess_countThrottle cfg now _ _ _)).trans (holdsLess_settle env _ _ _)

/-- A queued task whose attempt goes on runs again: it moves from the queued tasks to those that
run, and holds what it held. -/
theorem holdsLess_moves_in {s t : QueueState} {e entry : QueueEntry} (mem : e ∈ s.queued)
    (cont : e.question.isSome = true) (running : t.running = s.running ++ [entry])
    (queued : t.queued = s.queued.filter (·.task.id != e.task.id)) (task : entry.task = e.task) : HoldsLess s t := by
  have memC : e ∈ s.queued.filter (·.question.isSome) := List.mem_filter.mpr ⟨mem, cont⟩
  obtain ⟨m, perm, sub⟩ := cons_filter_subperm (·.task.id != e.task.id) memC (by simp)
  refine ⟨s.running.map (·.task) ++ m, ?_, ?_⟩
  · rw [QueueState.holders_eq, running, queued, List.filter_filter, List.map_append, List.map_singleton, task,
      List.append_assoc, List.singleton_append]
    refine perm.append_left _ |>.trans ?_
    have swap : (fun x : QueueEntry => x.question.isSome && x.task.id != e.task.id)
        = fun x => x.task.id != e.task.id && x.question.isSome := by
      funext x; exact Bool.and_comm _ _
    rw [List.filter_filter, swap]
  · rw [QueueState.holders_eq]
    exact (List.Sublist.refl _).append sub

/-! ## A pass -/

/-- What every step of going down the order keeps: one that holds no task more (`HoldsLess`), and
the begin of a new attempt of a queued task whose attempt does not go on and whose needs are free,
which joins those that run. A task whose attempt goes on that runs again holds what it held. -/
theorem sweep_induct (cfg : QueueConfig) (env : QueueEnv) (now : Time) (late : List (String × Deferral))
    {P : QueueState → Prop} (down : ∀ s t, HoldsLess s t → P s → P t)
    (start : ∀ (s t : QueueState) (e entry : QueueEntry), e ∈ s.queued → e.question = none →
      free env s e.task = true → t.running = s.running ++ [entry] →
      t.queued = s.queued.filter (·.task.id != e.task.id) → (entry.task = env.started e.task ∨ entry.task = e.task) →
      entry.question = none → P s → P t) :
    ∀ (order : List QueueEntry) (w : Sweep) (s : QueueState), P s → P (sweep cfg env now late order w s) := by
  intro order
  induction order with
  | nil => intro w s h; unfold sweep; exact h
  | cons e rest ih =>
    intro w s h
    unfold sweep
    split
    · split
      · exact down _ _ (holdsLess_deferAll env s _) h
      · exact h
    · split
      · exact ih w s h
      · rename_i _ found isFound
        have mem : found ∈ s.queued := List.mem_of_find?_eq_some isFound
        split
        · exact ih w s h
        split
        · exact ih w s h
        split
        · split <;> exact ih _ s h
        rename_i fitsNot
        have fitsT : fits env s found = true := Decidable.of_not_not fitsNot
        split
        · exact ih w s h
        split
        · exact ih _ _ (down _ _ ((holdsLess_dequeue s _).trans (holdsLess_defer env _ _ _)) h)
        · apply ih
          by_cases cont : found.question.isSome = true
          · apply down s
            · refine holdsLess_moves_in mem cont rfl rfl ?_
              cases hq : found.question with
              | none => simp [hq] at cont
              | some _ => simp
            · exact h
          · have none_ : found.question = none := by simpa using cont
            apply start s _ found _ mem none_
            · simpa only [fits, cont, Bool.false_eq_true, ↓reduceIte] using fitsT
            · rfl
            · rfl
            · split
              · exact .inl rfl
              · exact .inr rfl
            · exact none_
            · exact h

/-- What a pass keeps, when each step of going down the order keeps it. -/
theorem pass_induct (cfg : QueueConfig) (env : QueueEnv) (now : Time) {P : QueueState → Prop}
    (down : ∀ s t, HoldsLess s t → P s → P t)
    (start : ∀ (s t : QueueState) (e entry : QueueEntry), e ∈ s.queued → e.question = none →
      free env s e.task = true → t.running = s.running ++ [entry] →
      t.queued = s.queued.filter (·.task.id != e.task.id) → (entry.task = env.started e.task ∨ entry.task = e.task) →
      entry.question = none → P s → P t) (s : QueueState) (h : P s) : P (pass cfg env now s) := by
  unfold pass
  dsimp only
  apply sweep_induct cfg env now _ down start
  exact down _ _ ((holdsLess_deferClosed cfg env now s).trans (holdsLess_markReady now _)) h

/-- A task that begins an attempt while what it needs is free leaves each name within its
capacity: it takes one place on each name it claims, and each had room. -/
theorem start_within (env : QueueEnv) (s t : QueueState) (e entry : QueueEntry) (name : String) (n : Nat)
    (cap : env.capacity name = .number n) (isFree : free env s e.task = true)
    (claims : entry.task.claims = e.task.claims) (running : t.running = s.running ++ [entry])
    (queued : t.queued.Sublist s.queued) (within : s.held name ≤ n) : t.held name ≤ n := by
  have fewer : (t.queued.filter (·.question.isSome)).countP (·.task.claims.contains name)
      ≤ (s.queued.filter (·.question.isSome)).countP (·.task.claims.contains name) :=
    (queued.filter _).countP_le
  unfold QueueState.held QueueState.holding at within ⊢
  rw [running, List.countP_append, List.countP_append, List.countP_singleton, claims]
  rw [List.countP_append] at within
  by_cases claimed : e.task.claims.contains name = true
  · have room : s.held name < n := by
      unfold free at isFree
      simp only [Bool.and_eq_true, List.all_eq_true, decide_eq_true_eq] at isFree
      have here := isFree.1.2 name (by simpa using claimed)
      rw [cap] at here
      exact here
    unfold QueueState.held QueueState.holding at room
    rw [List.countP_append] at room
    simp only [claimed, ↓reduceIte]
    omega
  · simp only [claimed, Bool.false_eq_true, ↓reduceIte]
    omega

/-- The states a queue reaches while the capacity of `name` is the number `n` at every
pass. -/
inductive ReachableWithin (cfg : QueueConfig) (name : String) (n : Nat) : QueueState → Prop where
  | start : ReachableWithin cfg name n {}
  | added (env : QueueEnv) (s : QueueState) (task : Task) :
      ReachableWithin cfg name n s → ReachableWithin cfg name n (add env s task).1
  | extended (env : QueueEnv) (s : QueueState) (tasks : List Task) :
      ReachableWithin cfg name n s → ReachableWithin cfg name n (extend env s tasks)
  | cancelled (env : QueueEnv) (s : QueueState) (key : Key) :
      ReachableWithin cfg name n s → ReachableWithin cfg name n (cancel env s key).1
  | passed (env : QueueEnv) (cap : env.capacity name = .number n) (now : Time)
      (s : QueueState) : ReachableWithin cfg name n s → ReachableWithin cfg name n (pass cfg env now s)
  | ended (env : QueueEnv) (now : Time) (s : QueueState) (id : String) (outcome : Outcome) (waitS : Duration) :
      ReachableWithin cfg name n s → ReachableWithin cfg name n (done cfg env now s id outcome waitS)
  | gaveUp (env : QueueEnv) (s : QueueState) :
      ReachableWithin cfg name n s → ReachableWithin cfg name n (giveUp env s)
  | woken (s : QueueState) (key : Key) (question : Nat) :
      ReachableWithin cfg name n s → ReachableWithin cfg name n (wake s key question)

/-- While the capacity of a claim name is the number `n`, at most `n` tasks that run or whose
attempt goes on hold the name: a task that waits for an answer keeps its claims. -/
theorem ReachableWithin.capacity {cfg : QueueConfig} {name : String} {n : Nat} {s : QueueState}
    (reached : ReachableWithin cfg name n s) : s.held name ≤ n := by
  have down : ∀ s t : QueueState, HoldsLess s t → s.held name ≤ n → t.held name ≤ n :=
    fun _ _ less h => Nat.le_trans (less.held name) h
  induction reached with
  | start => simp [QueueState.held, QueueState.holding]
  | added env s task _ ih => exact down _ _ (holdsLess_add env s task) ih
  | extended env s tasks _ ih => exact down _ _ (holdsLess_extend env tasks s) ih
  | cancelled env s key _ ih => exact down _ _ (holdsLess_cancel env s key) ih
  | passed env cap now s _ ih =>
    refine pass_induct cfg env now down ?_ s ih
    intro s t e entry _ _ isFree running queued started _ within
    refine start_within env s t e entry name n cap isFree ?_ running (by rw [queued]; exact List.filter_sublist) within
    rcases started with is | is <;> rw [is]
    rfl
  | ended env now s id outcome waitS _ ih => exact down _ _ (holdsLess_done cfg env now s id outcome waitS) ih
  | gaveUp env s _ ih => exact down _ _ (holdsLess_giveUp env s) ih
  | woken s key question _ ih => exact down _ _ (holdsLess_wake s key question) ih

/-- info: 'Contraagent.ReachableWithin.capacity' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms ReachableWithin.capacity

end Contraagent
