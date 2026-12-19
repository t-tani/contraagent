import Contraagent.Dispatch.Queue.Capacity

/-!
# No task runs or waits beside one it conflicts with

Of the description of the work queue: while the conflict relation is `c` at every pass, and `c`
does not depend on the order of its two tasks, of every two tasks that run or whose attempt goes
on, neither conflicts with the other (`ReachableApart.apart`, `ReachableApart.apart_both`). A task
that waits for an answer keeps its conflicts: the queue counts it with the running tasks
(`QueueState.holding`). Only a pass begins an attempt, and it begins one only while no task that
runs or whose attempt goes on conflicts with it (`apart`, a part of `free`); a task whose attempt
goes on that runs again held its place already, and everything else the queue does holds no task
more (`HoldsLess`).

A task as it starts is the task the queue held with its fingerprint completed
(`QueueEnv.started`), so the relation is assumed to read no fingerprint
(`ReadsNoFingerprint`). The code's reads, of each task, its working directory and its
`changes` patterns, which the task graph holds by its key; whether two tasks' patterns may
cover one file does not depend on which of the two is asked first.
-/

namespace Contraagent

/-- A relation between tasks that reads none of what `QueueEnv.started` completes of its
first task: the fingerprint, the outside state's digest and the fingerprint's parts. -/
def ReadsNoFingerprint (c : Task → Task → Bool) : Prop :=
  ∀ (t u : Task) (fingerprint outside : String) (parts : List (String × String)),
    c { t with fingerprint := fingerprint, outside := outside, fingerprintParts := parts } u = c t u

theorem ReadsNoFingerprint.started {c : Task → Task → Bool} (reads : ReadsNoFingerprint c)
    (env : QueueEnv) (t u : Task) : c (env.started t) u = c t u :=
  reads t u _ _ _

/-- Of every two tasks that run or whose attempt goes on, the first does not conflict with the
second. -/
def Apart (c : Task → Task → Bool) (s : QueueState) : Prop :=
  s.holders.Pairwise fun a b => c a b = false

/-- A step that holds no task more keeps the tasks apart, under a relation that does not depend
on the order of its two tasks. -/
theorem Apart.less {c : Task → Task → Bool} (symm : ∀ t u, c t u = c u t) {s t : QueueState}
    (less : HoldsLess s t) (h : Apart c s) : Apart c t := by
  obtain ⟨l, perm, sub⟩ := less
  exact (h.sublist sub).perm perm fun {x y} same => (symm y x).trans same

/-! ## A pass -/

/-- A task that begins an attempt while no task that runs or whose attempt goes on conflicts with
it keeps the tasks apart: the task that starts is the one the queue held, or that task with its
fingerprint completed. -/
theorem start_apart (env : QueueEnv) (c : Task → Task → Bool) (same : env.conflicts = c)
    (reads : ReadsNoFingerprint c) (symm : ∀ t u, c t u = c u t) (s t : QueueState) (e entry : QueueEntry)
    (isFree : free env s e.task = true) (running : t.running = s.running ++ [entry])
    (queued : t.queued.Sublist s.queued) (started : entry.task = env.started e.task ∨ entry.task = e.task)
    (h : Apart c s) : Apart c t := by
  have sub : (s.running.map (·.task) ++ (t.queued.filter (·.question.isSome)).map (·.task)).Sublist s.holders := by
    rw [QueueState.holders_eq]
    exact (List.Sublist.refl _).append ((queued.filter _).map _)
  have notConflicting : ∀ y ∈ s.holders, c entry.task y = false := by
    intro y mem
    have one : apart env s e.task = true := by
      unfold free at isFree
      simp only [Bool.and_eq_true] at isFree
      exact isFree.2
    unfold apart at one
    rw [List.all_eq_true] at one
    unfold QueueState.holders at mem
    obtain ⟨r, member, rfl⟩ := List.mem_map.mp mem
    have := one r member
    rw [same] at this
    rcases started with is | is
    · rw [is, reads.started env]
      simpa using this
    · rw [is]
      simpa using this
  have pw : (entry.task :: (s.running.map (·.task) ++ (t.queued.filter (·.question.isSome)).map (·.task))).Pairwise
      fun a b => c a b = false :=
    List.pairwise_cons.mpr ⟨fun y mem => notConflicting y (sub.subset mem), h.sublist sub⟩
  unfold Apart
  rw [QueueState.holders_eq, running, List.map_append, List.map_singleton, List.append_assoc, List.singleton_append]
  exact pw.perm List.perm_middle.symm fun {x y} same => (symm y x).trans same

/-- The states a queue reaches while the conflict relation is `c` at every pass. -/
inductive ReachableApart (cfg : QueueConfig) (c : Task → Task → Bool) : QueueState → Prop where
  | start : ReachableApart cfg c {}
  | added (env : QueueEnv) (s : QueueState) (task : Task) :
      ReachableApart cfg c s → ReachableApart cfg c (add env s task).1
  | extended (env : QueueEnv) (s : QueueState) (tasks : List Task) :
      ReachableApart cfg c s → ReachableApart cfg c (extend env s tasks)
  | cancelled (env : QueueEnv) (s : QueueState) (key : Key) :
      ReachableApart cfg c s → ReachableApart cfg c (cancel env s key).1
  | passed (env : QueueEnv) (same : env.conflicts = c) (now : Time) (s : QueueState) :
      ReachableApart cfg c s → ReachableApart cfg c (pass cfg env now s)
  | ended (env : QueueEnv) (now : Time) (s : QueueState) (id : String) (outcome : Outcome) (waitS : Duration) :
      ReachableApart cfg c s → ReachableApart cfg c (done cfg env now s id outcome waitS)
  | gaveUp (env : QueueEnv) (s : QueueState) :
      ReachableApart cfg c s → ReachableApart cfg c (giveUp env s)
  | woken (s : QueueState) (key : Key) (question : Nat) :
      ReachableApart cfg c s → ReachableApart cfg c (wake s key question)

/-- While the conflict relation is `c`, and `c` does not depend on the order of its two tasks, of
every two tasks that run or whose attempt goes on, the first does not conflict with the second. -/
theorem ReachableApart.apart {cfg : QueueConfig} {c : Task → Task → Bool} {s : QueueState}
    (reads : ReadsNoFingerprint c) (symm : ∀ t u, c t u = c u t) (reached : ReachableApart cfg c s) :
    Apart c s := by
  have down : ∀ s t : QueueState, HoldsLess s t → Apart c s → Apart c t := fun _ _ less h => h.less symm less
  induction reached with
  | start => simp [Apart, QueueState.holders, QueueState.holding]
  | added env s task _ ih => exact down _ _ (holdsLess_add env s task) ih
  | extended env s tasks _ ih => exact down _ _ (holdsLess_extend env tasks s) ih
  | cancelled env s key _ ih => exact down _ _ (holdsLess_cancel env s key) ih
  | passed env same now s _ ih =>
    refine pass_induct cfg env now down ?_ s ih
    intro s t e entry _ _ isFree running queued started _ h
    exact start_apart env c same reads symm s t e entry isFree running (by rw [queued]; exact List.filter_sublist)
      started h
  | ended env now s id outcome waitS _ ih => exact down _ _ (holdsLess_done cfg env now s id outcome waitS) ih
  | gaveUp env s _ ih => exact down _ _ (holdsLess_giveUp env s) ih
  | woken s key question _ ih => exact down _ _ (holdsLess_wake s key question) ih

/-- While the conflict relation is `c`, and `c` does not depend on the order of its two tasks, of
every two tasks that run or whose attempt goes on, neither conflicts with the other: a task that
waits for an answer never stands beside one that may change a file its patterns cover. -/
theorem ReachableApart.apart_both {cfg : QueueConfig} {c : Task → Task → Bool} {s : QueueState}
    (reads : ReadsNoFingerprint c) (symm : ∀ t u, c t u = c u t) (reached : ReachableApart cfg c s) :
    s.holders.Pairwise fun a b => c a b = false ∧ c b a = false :=
  (reached.apart reads symm).imp fun first => ⟨first, (symm _ _).trans first⟩

/-- info: 'Contraagent.ReachableApart.apart_both' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms ReachableApart.apart_both

end Contraagent
