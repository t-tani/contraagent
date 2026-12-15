import Contraagent.Dispatch.Queue.Capacity

/-!
# The queue's size is not passed

Of the description of the work queue: in every state it reaches, at most as many tasks run as
its size, `max_concurrent`, or one when that is 0 (`Reachable.running_le`). Only a pass starts a
task, and it starts one only while fewer tasks run than its slots; the slots are the size, or
half of it but at least one while the queue is throttled. Everything else the queue does leaves
the running tasks as many as they were, or ends one.
-/

namespace Contraagent

/-- The most tasks a queue runs at once: its size, or one when its size is 0, for a throttled
queue has one slot at least. -/
def QueueConfig.most (cfg : QueueConfig) : Nat :=
  max 1 cfg.maxConcurrent

theorem slots_le_most (cfg : QueueConfig) (now : Time) (s : QueueState) : slots cfg now s ≤ cfg.most := by
  unfold slots QueueConfig.most
  split <;> omega

/-- Going down the order keeps the running tasks within the queue's size. -/
theorem sweep_most (cfg : QueueConfig) (env : QueueEnv) (now : Time) (late : List (String × Deferral)) :
    ∀ (order : List QueueEntry) (w : Sweep) (s : QueueState),
      s.running.length ≤ cfg.most → (sweep cfg env now late order w s).running.length ≤ cfg.most := by
  intro order
  induction order with
  | nil => intro w s h; unfold sweep; exact h
  | cons e rest ih =>
    intro w s h
    unfold sweep
    split
    · split
      · dsimp only
        rw [deferAll_running env s _]
        exact h
      · exact h
    · rename_i room
      have below : s.running.length < cfg.most := by
        have := slots_le_most cfg now s
        omega
      split
      · exact ih w s h
      · repeat' split
        all_goals first
          | exact ih _ s h
          | (apply ih
             rw [defer_running env _ _ _]
             exact h)
          | (apply ih
             simp only [List.length_append, List.length_cons, List.length_nil]
             exact below)

theorem pass_most (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState)
    (within : s.running.length ≤ cfg.most) : (pass cfg env now s).running.length ≤ cfg.most := by
  unfold pass
  dsimp only
  apply sweep_most cfg env now _
  have same : (markReady now (deferClosed cfg env now s)).running = s.running := deferAll_running env s _
  rw [same]
  exact within

/-- Cancelling a task leaves as many tasks running. -/
theorem cancel_running_length (env : QueueEnv) (s : QueueState) (key : Key) :
    (cancel env s key).1.running.length = s.running.length := by
  unfold cancel
  split
  · rw [settle_running env _ _ _]
    rfl
  · split
    · simp
    · rfl

/-- Cancelling a task leaves the keys of the running tasks as they were. -/
theorem cancel_running_keys (env : QueueEnv) (s : QueueState) (key : Key) :
    (cancel env s key).1.running.map (·.task.key) = s.running.map (·.task.key) := by
  unfold cancel
  split
  · rw [settle_running env _ _ _]
    rfl
  · split
    · simp only [List.map_map]
      congr 1
      funext r
      simp only [Function.comp]
      split <;> rfl
    · rfl

/-- Going down the order keeps the tasks that ran, and adds the tasks it starts after them. -/
theorem sweep_running_prefix (cfg : QueueConfig) (env : QueueEnv) (now : Time) (late : List (String × Deferral)) :
    ∀ (order : List QueueEntry) (w : Sweep) (s : QueueState), s.running <+: (sweep cfg env now late order w s).running := by
  intro order
  induction order with
  | nil => intro w s; unfold sweep; exact List.prefix_refl _
  | cons e rest ih =>
    intro w s
    unfold sweep
    split
    · split
      · dsimp only
        rw [deferAll_running env s _]
        exact List.prefix_refl _
      · exact List.prefix_refl _
    · split
      · exact ih w s
      · repeat' split
        all_goals first
          | exact ih _ s
          | (refine List.IsPrefix.trans ?_ (ih _ _)
             rw [defer_running env _ _ _]
             exact List.prefix_refl _)
          | (refine List.IsPrefix.trans ?_ (ih _ _)
             exact List.prefix_append _ _)

/-- A pass keeps the tasks that ran, and adds the tasks it starts after them. -/
theorem pass_running_prefix (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState) :
    s.running <+: (pass cfg env now s).running := by
  unfold pass
  dsimp only
  have same : (markReady now (deferClosed cfg env now s)).running = s.running := deferAll_running env s _
  rw [← same]
  exact sweep_running_prefix cfg env now _ _ _ _

/-- Going down the order begins no attempt while the runner defers every task: the tasks that run
after it are those that ran, then tasks whose attempt goes on, which no deferral holds back. -/
theorem sweep_deferred_running (cfg : QueueConfig) (env : QueueEnv) (now : Time) (late : List (String × Deferral))
    (deferred : ∀ task, (env.deferral task).isSome = true) :
    ∀ (order : List QueueEntry) (w : Sweep) (s : QueueState), ∃ more : List QueueEntry,
      (sweep cfg env now late order w s).running = s.running ++ more ∧ ∀ r ∈ more, r.question.isSome = true := by
  intro order
  induction order with
  | nil => intro w s; exact ⟨[], by unfold sweep; simp, by simp⟩
  | cons e rest ih =>
    intro w s
    unfold sweep
    split
    · split
      · exact ⟨[], by simpa using deferAll_running env s _, by simp⟩
      · exact ⟨[], by simp, by simp⟩
    · split
      · exact ih w s
      · rename_i _ found isFound
        split
        · exact ih w s
        split
        · exact ih w s
        split
        · split <;> exact ih _ s
        split
        · exact ih w s
        split
        · obtain ⟨more, eq, cont⟩ := ih _ _
          exact ⟨more, eq.trans (by rw [defer_running env _ _ _]; rfl), cont⟩
        · rename_i none_
          by_cases goes : found.question.isSome = true
          · obtain ⟨more, eq, cont⟩ := ih _ _
            refine ⟨_ :: more, by rw [eq, List.append_assoc]; rfl, ?_⟩
            intro r mem
            rcases List.mem_cons.mp mem with is | mem
            · rw [is]
              exact goes
            · exact cont r mem
          · simp only [goes, Bool.false_eq_true, ↓reduceIte] at none_
            exact absurd none_ (Option.isSome_iff_ne_none.mp (deferred _))

/-- A pass begins no attempt while the runner defers every task: the tasks that run are those that
ran, then tasks whose attempt goes on. -/
theorem pass_deferred_running (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState)
    (deferred : ∀ task, (env.deferral task).isSome = true) : ∃ more : List QueueEntry,
      (pass cfg env now s).running = s.running ++ more ∧ ∀ r ∈ more, r.question.isSome = true := by
  unfold pass
  dsimp only
  obtain ⟨more, eq, cont⟩ := sweep_deferred_running cfg env now _ deferred _ {} (markReady now (deferClosed cfg env now s))
  exact ⟨more, eq.trans (by rw [show (markReady now (deferClosed cfg env now s)).running = s.running from
    deferAll_running env s _]), cont⟩

/-- In every state a queue reaches, at most as many tasks run as its size, or one when its size
is 0. -/
theorem Reachable.running_le {cfg : QueueConfig} {s : QueueState} (reached : Reachable cfg s) :
    s.running.length ≤ cfg.most := by
  induction reached with
  | start => simp
  | added env s task _ ih => rw [add_running env s task]; exact ih
  | extended env s tasks _ ih => rw [extend_running env tasks s]; exact ih
  | cancelled env s key _ ih => rw [cancel_running_length]; exact ih
  | passed env now s _ ih => exact pass_most cfg env now s ih
  | ended env now s id outcome waitS _ ih =>
    rcases done_running cfg env now s id outcome waitS with same | fewer
    · rw [same]; exact ih
    · rw [fewer]; exact Nat.le_trans (List.length_filter_le _ _) ih
  | gaveUp env s _ ih => rw [giveUp_running env s]; exact ih
  | woken s key question _ ih => exact ih

/-- info: 'Contraagent.Reachable.running_le' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Reachable.running_le

end Contraagent
