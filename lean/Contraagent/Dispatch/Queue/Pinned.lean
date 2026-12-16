import Contraagent.Dispatch.Queue.Starts

/-!
# A task starts every attempt with the fingerprint of its first start

A task whose fingerprint is complete only as it starts takes the fingerprint the runner gives at
its first attempt (`sweep`); a retry, and an attempt that goes on, start with the task as it is. So
of every queued or running task that started an attempt, every start the log tells of with its id
carries its fingerprint (`Pinned`).

Every function of `Queue.lean` but a pass keeps each task that started as it is and reports no
start (`Holds`); a pass starts tasks (`sweep`), and keeps `Pinned` while the log agrees with the
attempts the queue counts (`Starts`), so a task that starts its first attempt has no start in the
log before, and while the ids are once (`IdsOnce`), so no other task holds its id.
-/

namespace Contraagent

namespace QueueState

/-- Of every queued or running task that started an attempt, every start that the log tells of
with its id carries its fingerprint. -/
def Pinned (s : QueueState) : Prop :=
  ∀ e ∈ s.queued ++ s.running, 1 ≤ e.attempt → ∀ task attempt running slots,
    QueueEvent.start task attempt running slots ∈ s.log → task.id = e.task.id → task.fingerprint = e.task.fingerprint

/-- `t` holds each task that started an attempt as `s` held it, and its log tells of no start
that the log of `s` does not. -/
structure Holds (s t : QueueState) : Prop where
  entries : ∀ e ∈ t.queued ++ t.running, 1 ≤ e.attempt →
    ∃ old ∈ s.queued ++ s.running, old.task = e.task ∧ 1 ≤ old.attempt
  starts : ∀ task attempt running slots, QueueEvent.start task attempt running slots ∈ t.log →
    QueueEvent.start task attempt running slots ∈ s.log

theorem Holds.refl (s : QueueState) : Holds s s :=
  ⟨fun e mem started => ⟨e, mem, rfl, started⟩, fun _ _ _ _ mem => mem⟩

theorem Holds.trans {s t u : QueueState} (first : Holds s t) (second : Holds t u) : Holds s u := by
  refine ⟨fun e mem started => ?_, fun task attempt running slots mem =>
    first.starts _ _ _ _ (second.starts _ _ _ _ mem)⟩
  obtain ⟨mid, held, same, midStarted⟩ := second.entries e mem started
  obtain ⟨old, was, same', oldStarted⟩ := first.entries mid held midStarted
  exact ⟨old, was, same'.trans same, oldStarted⟩

theorem Pinned.holds {s t : QueueState} (h : Pinned s) (kept : Holds s t) : Pinned t := by
  intro e mem started task attempt running slots told same
  obtain ⟨old, was, sameTask, oldStarted⟩ := kept.entries e mem started
  rw [← sameTask] at same ⊢
  exact h old was oldStarted task attempt running slots (kept.starts _ _ _ _ told) same

/-- A state whose queued and running tasks are tasks of `s` with their attempts, and whose log is
that of `s` with events after it that tell of no start. -/
theorem Holds.of {s t : QueueState}
    (entries : ∀ e ∈ t.queued ++ t.running, 1 ≤ e.attempt →
      ∃ old ∈ s.queued ++ s.running, old.task = e.task ∧ old.attempt = e.attempt)
    (added : List QueueEvent) (log : t.log = added ++ s.log) (quiet : ∀ event ∈ added, event.isStart = false) :
    Holds s t := by
  refine ⟨fun e mem started => ?_, fun task attempt running slots mem => ?_⟩
  · obtain ⟨old, was, sameTask, sameAttempt⟩ := entries e mem started
    exact ⟨old, was, sameTask, by omega⟩
  · rw [log] at mem
    rcases List.mem_append.mp mem with new | old
    · have := quiet _ new
      simp [QueueEvent.isStart] at this
    · exact old

theorem Holds.same {s t : QueueState} (queued : t.queued = s.queued) (running : t.running = s.running)
    (log : t.log = s.log) : Holds s t :=
  Holds.of (fun e mem _ => ⟨e, by rw [queued, running] at mem; exact mem, rfl, rfl⟩) [] (by rw [log]; rfl)
    (fun _ no => nomatch no)

theorem Holds.report (s : QueueState) (event : QueueEvent) (plain : event.isStart = false) :
    Holds s (s.report event) :=
  Holds.of (fun e mem _ => ⟨e, mem, rfl, rfl⟩) [event] rfl
    (fun ev mem => by simp only [List.mem_singleton] at mem; subst mem; exact plain)

/-- A state with the tasks of `s` whose log is that of `s` with one event after it that tells of no
start. -/
theorem Holds.reported {s t : QueueState} (queued : t.queued = s.queued) (running : t.running = s.running)
    (event : QueueEvent) (log : t.log = event :: s.log) (plain : event.isStart = false) : Holds s t :=
  Holds.of (fun e mem _ => ⟨e, by rw [queued, running] at mem; exact mem, rfl, rfl⟩) [event] log
    (fun ev mem => by simp only [List.mem_singleton] at mem; subst mem; exact plain)

theorem Holds.push (s : QueueState) (result : TaskResult) (attempt : Nat) : Holds s (s.push result attempt) :=
  Holds.same rfl rfl rfl

theorem Holds.dequeue (s : QueueState) (id : String) : Holds s (s.dequeue id) := by
  refine Holds.of (fun e mem _ => ?_) [] rfl (fun _ no => nomatch no)
  rcases List.mem_append.mp mem with q | r
  · exact ⟨e, List.mem_append_left _ (List.mem_filter.mp q).1, rfl, rfl⟩
  · exact ⟨e, List.mem_append_right _ r, rfl, rfl⟩

/-- The queue with each queued task changed in what is neither its task nor its attempts. -/
theorem Holds.mapQueued (s : QueueState) (f : QueueEntry → QueueEntry)
    (keep : ∀ e, (f e).task = e.task ∧ (f e).attempt = e.attempt) :
    Holds s { s with queued := s.queued.map f } := by
  refine Holds.of (fun e mem _ => ?_) [] rfl (fun _ no => nomatch no)
  rcases List.mem_append.mp mem with q | r
  · obtain ⟨old, was, rfl⟩ := List.mem_map.mp q
    exact ⟨old, List.mem_append_left _ was, (keep old).1.symm, (keep old).2.symm⟩
  · exact ⟨e, List.mem_append_right _ r, rfl, rfl⟩

/-- The queue with each running task changed in what is neither its task nor its attempts. -/
theorem Holds.mapRunning (s : QueueState) (f : QueueEntry → QueueEntry)
    (keep : ∀ e, (f e).task = e.task ∧ (f e).attempt = e.attempt) :
    Holds s { s with running := s.running.map f } := by
  refine Holds.of (fun e mem _ => ?_) [] rfl (fun _ no => nomatch no)
  rcases List.mem_append.mp mem with q | r
  · exact ⟨e, List.mem_append_left _ q, rfl, rfl⟩
  · obtain ⟨old, was, rfl⟩ := List.mem_map.mp r
    exact ⟨old, List.mem_append_right _ was, (keep old).1.symm, (keep old).2.symm⟩

/-! ## Finishing -/

theorem Holds.skipStartable (env : QueueEnv) :
    ∀ (ids : List String) (s : QueueState), Holds s (Contraagent.skipStartable env s ids) := by
  intro ids
  induction ids with
  | nil => intro s; exact .refl s
  | cons id rest ih =>
    intro s
    unfold Contraagent.skipStartable
    split
    · exact ih s
    · split
      · dsimp only
        split
        · exact ((Holds.dequeue s id).trans (Holds.push _ _ 0)).trans (ih _)
        · exact (Holds.mapQueued s _ fun q => by split <;> exact ⟨rfl, rfl⟩).trans (ih _)
      · exact ih s

theorem Holds.addCore (env : QueueEnv) (s : QueueState) (task : Task) : Holds s (Contraagent.addCore env s task).1 := by
  unfold Contraagent.addCore
  split
  · exact .refl s
  · dsimp only
    split
    · exact Holds.reported rfl rfl _ rfl rfl
    · have base : Holds s (({ s with known := task.id :: s.known, nextSeq := s.nextSeq + 1, inflight := task.key :: s.inflight } : QueueState).report (.queued task)) :=
        Holds.reported rfl rfl _ rfl rfl
      split
      · exact base.trans (Holds.push _ _ 0)
      · refine base.trans (Holds.trans ?_ (Holds.skipStartable env [task.id] _))
        refine Holds.of (fun e mem started => ?_) [] rfl (fun _ no => nomatch no)
        rcases List.mem_append.mp mem with q | r
        · rcases List.mem_append.mp q with old | new
          · exact ⟨e, List.mem_append_left _ old, rfl, rfl⟩
          · simp only [List.mem_singleton] at new
            subst new
            simp at started
        · exact ⟨e, List.mem_append_right _ r, rfl, rfl⟩

theorem Holds.extendCore (env : QueueEnv) :
    ∀ (tasks : List Task) (s : QueueState), Holds s (Contraagent.extendCore env s tasks) := by
  intro tasks
  induction tasks with
  | nil => intro s; exact .refl s
  | cons task rest ih =>
    intro s
    unfold Contraagent.extendCore
    split
    · exact ih s
    · have added := Holds.addCore env s task
      split
      · rename_i t _ is
        rw [is] at added
        exact added.trans (ih _)
      · rename_i t _ is
        rw [is] at added
        exact (added.trans (Holds.push _ _ 0)).trans (ih _)

theorem Holds.markDone (s : QueueState) (result : TaskResult) : Holds s (Contraagent.markDone s result) := by
  unfold Contraagent.markDone
  split
  · exact .refl s
  · exact Holds.same rfl rfl rfl

theorem Holds.reportEnd (s : QueueState) (p : Settling) : Holds s (Contraagent.reportEnd s p) := by
  unfold Contraagent.reportEnd
  dsimp only
  split
  · exact Holds.report _ _ rfl
  · exact (Holds.report _ _ rfl).trans (Holds.report _ _ rfl)

theorem Holds.finishOne (env : QueueEnv) (s : QueueState) (p : Settling) : Holds s (Contraagent.finishOne env s p) := by
  unfold Contraagent.finishOne
  dsimp only
  have first := ((Holds.markDone s p.result).trans (Holds.reportEnd _ p)).trans
    (Holds.extendCore env (env.followUp p.result) _)
  split
  · exact first
  · exact first.trans (Holds.skipStartable env _ _)

theorem Holds.drain (env : QueueEnv) : ∀ (fuel : Nat) (s : QueueState), Holds s (Contraagent.drain env fuel s) := by
  intro fuel
  induction fuel with
  | zero => intro s; exact .refl s
  | succ fuel ih =>
    intro s
    unfold Contraagent.drain
    split
    · exact .refl s
    · rename_i p rest _
      exact ((Holds.same (s := s) (t := { s with settling := rest }) rfl rfl rfl).trans (Holds.finishOne env _ p)).trans (ih _)

theorem Holds.settle (env : QueueEnv) (s : QueueState) (result : TaskResult) (attempt : Nat) :
    Holds s (Contraagent.settle env s result attempt) :=
  (Holds.push s result attempt).trans (Holds.drain env _ _)

theorem Holds.defer (env : QueueEnv) (s : QueueState) (task : Task) (why : Deferral) :
    Holds s (Contraagent.defer env s task why) :=
  (Holds.report s _ rfl).trans (Holds.settle env _ _ 0)

theorem Holds.deferEach (env : QueueEnv) :
    ∀ (tasks : List (Task × Deferral)) (s : QueueState), Holds s (Contraagent.deferEach env s tasks) := by
  intro tasks
  induction tasks with
  | nil => intro s; exact .refl s
  | cons tw rest ih => intro s; exact (Holds.defer env s tw.1 tw.2).trans (ih _)

theorem Holds.dequeueEach :
    ∀ (tasks : List (Task × Deferral)) (s : QueueState), Holds s (tasks.foldl (fun s tw => s.dequeue tw.1.id) s) := by
  intro tasks
  induction tasks with
  | nil => intro s; exact .refl s
  | cons tw rest ih => intro s; exact (Holds.dequeue s tw.1.id).trans (ih _)

theorem Holds.deferAll (env : QueueEnv) (s : QueueState) (tasks : List (Task × Deferral)) :
    Holds s (Contraagent.deferAll env s tasks) :=
  (Holds.dequeueEach tasks s).trans (Holds.deferEach env tasks _)

/-! ## What the queue is told -/

theorem Holds.add (env : QueueEnv) (s : QueueState) (task : Task) : Holds s (Contraagent.add env s task).1 :=
  (Holds.addCore env s task).trans (Holds.drain env _ _)

theorem Holds.extend (env : QueueEnv) :
    ∀ (tasks : List Task) (s : QueueState), Holds s (Contraagent.extend env s tasks) := by
  intro tasks
  induction tasks with
  | nil => intro s; exact .refl s
  | cons task rest ih =>
    intro s
    unfold Contraagent.extend
    split
    · exact ih s
    · have added := Holds.add env s task
      split
      · rename_i t _ is
        rw [is] at added
        exact added.trans (ih _)
      · rename_i t _ is
        rw [is] at added
        exact (added.trans (Holds.settle env _ _ 0)).trans (ih _)

theorem Holds.cancel (env : QueueEnv) (s : QueueState) (key : Key) : Holds s (Contraagent.cancel env s key).1 := by
  unfold Contraagent.cancel
  split
  · exact ((Holds.dequeue s _).trans (Holds.report _ _ rfl)).trans (Holds.settle env _ _ _)
  · split
    · exact Holds.mapRunning s _ fun r => by split <;> exact ⟨rfl, rfl⟩
    · exact .refl s

theorem Holds.wake (s : QueueState) (key : Key) (question : Nat) : Holds s (Contraagent.wake s key question) :=
  Holds.mapQueued s _ fun q => by split <;> exact ⟨rfl, rfl⟩

/-! ## A pass -/

theorem Holds.markReady (now : Time) (s : QueueState) : Holds s (Contraagent.markReady now s) :=
  Holds.mapQueued s _ fun q => by split <;> exact ⟨rfl, rfl⟩

theorem Holds.deferClosed (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState) :
    Holds s (Contraagent.deferClosed cfg env now s) :=
  Holds.deferAll env s _

theorem Holds.giveUp (env : QueueEnv) (s : QueueState) : Holds s (Contraagent.giveUp env s) :=
  Holds.deferAll env s _

/-! ## A task ends -/

theorem Holds.countThrottle (cfg : QueueConfig) (now : Time) (task : Task) (stop : Stop) (s : QueueState) :
    Holds s (Contraagent.countThrottle cfg now task stop s) := by
  unfold Contraagent.countThrottle
  split
  · dsimp only
    split
    · exact Holds.reported rfl rfl _ rfl rfl
    · exact Holds.same rfl rfl rfl
  · exact Holds.same rfl rfl rfl

theorem Holds.done (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState) (id : String)
    (outcome : Outcome) (waitS : Duration) : Holds s (Contraagent.done cfg env now s id outcome waitS) := by
  unfold Contraagent.done
  split
  · exact .refl s
  · rename_i _ e found
    have mem : e ∈ s.running := List.mem_of_find?_eq_some found
    have out : Holds s { s with running := s.running.filter (·.task.id != id) } := by
      refine Holds.of (fun q held _ => ?_) [] rfl (fun _ no => nomatch no)
      rcases List.mem_append.mp held with q' | r
      · exact ⟨q, List.mem_append_left _ q', rfl, rfl⟩
      · exact ⟨q, List.mem_append_right _ (List.mem_filter.mp r).1, rfl, rfl⟩
    /- A task queued again keeps its task and its attempts. -/
    have requeue : ∀ (t : QueueState) (entry : QueueEntry), entry.task = e.task → entry.attempt = e.attempt →
        Holds s t → Holds s { t with queued := entry :: t.queued } := by
      intro t entry task attempt kept
      refine ⟨fun q held started => ?_, kept.starts⟩
      rcases List.mem_append.mp held with q' | r
      · rcases List.mem_cons.mp q' with here | old
        · subst here
          exact ⟨e, List.mem_append_right _ mem, task.symm, by omega⟩
        · exact kept.entries q (List.mem_append_left _ old) started
      · exact kept.entries q (List.mem_append_right _ r) started
    dsimp only
    generalize ({
        task := e.task, ok := outcome.ok && outcome.stop != Stop.asked,
        stop := if outcome.stop == Stop.asked then Stop.cancelled else outcome.stop, cause := outcome.cause,
        retryable := outcome.retryable } : TaskResult) = result
    split
    · exact requeue _ _ rfl rfl (out.trans (Holds.report _ (.asked e.task outcome.question) rfl))
    split
    · exact (out.trans (Holds.report _ (.deferred e.task outcome.cause) rfl)).trans (Holds.settle env _ _ _)
    · have counted := (out.trans (Holds.report _ (.result result e.attempt) rfl)).trans
        (Holds.countThrottle cfg now e.task outcome.stop _)
      split
      · exact requeue _ _ rfl rfl (counted.trans (Holds.report _ (.retry e.task outcome.stop waitS) rfl))
      · exact counted.trans (Holds.settle env _ _ _)

/-! ## A pass starts tasks -/

theorem startsOf_pos {task : Task} {attempt running slots : Nat} {log : List QueueEvent}
    (mem : QueueEvent.start task attempt running slots ∈ log) : 0 < startsOf task.id log :=
  List.countP_pos_iff.mpr ⟨_, mem, by simp⟩

/-- A queued task starts an attempt, with the task it is, or, at its first attempt, with a task of
its id: it joins those that run with one attempt more. -/
theorem Pinned.start {ask : Task → Prop} {s : QueueState} (h : Pinned s) (starts : Starts ask s)
    (ids : IdsOnce s []) {e : QueueEntry} (mem : e ∈ s.queued) (task : Task) (sameId : task.id = e.task.id)
    (first : e.attempt = 0 ∨ task = e.task) (running slots : Nat) (entry : QueueEntry)
    (entryTask : entry.task = task) :
    Pinned { (s.dequeue e.task.id).report (.start task (e.attempt + 1) running slots) with
      running := ((s.dequeue e.task.id).report (.start task (e.attempt + 1) running slots)).running ++ [entry] } := by
  obtain ⟨notRunning, _, _⟩ := queued_apart ids mem
  intro x held started t a r sl told same
  have unseen : ∀ {t a r sl}, QueueEvent.start t a r sl ∈ s.log → t.id = e.task.id → e.attempt ≠ 0 := by
    intro t a r sl old its zero
    have := startsOf_pos old
    rw [its, starts.queued e mem, zero] at this
    cases this
  rcases List.mem_append.mp held with q | run
  · have kept := List.mem_filter.mp q
    have other : x.task.id ≠ e.task.id := fun eq => by simp [eq] at kept
    rcases List.mem_cons.mp told with here | old
    · cases here
      exact absurd (same.symm.trans sameId) other
    · exact h x (List.mem_append_left _ kept.1) started t a r sl old same
  · rcases List.mem_append.mp run with old | new
    · have other : x.task.id ≠ e.task.id := notRunning x old
      rcases List.mem_cons.mp told with here | was
      · cases here
        exact absurd (same.symm.trans sameId) other
      · exact h x (List.mem_append_right _ old) started t a r sl was same
    · simp only [List.mem_singleton] at new
      subst new
      rw [entryTask] at same ⊢
      rcases List.mem_cons.mp told with here | was
      · cases here; rfl
      · rcases first with zero | is
        · exact absurd zero (unseen was (same.trans sameId))
        · subst is
          have startedE : 1 ≤ e.attempt := by
            have := unseen was same
            omega
          exact h e (List.mem_append_left _ mem) startedE t a r sl was same

/-- A queued task goes on with its attempt, with the task it is, and joins those that run. -/
theorem Pinned.goOn {s : QueueState} (h : Pinned s) {e : QueueEntry} (mem : e ∈ s.queued)
    (event : QueueEvent) (plain : event.isStart = false) (entry : QueueEntry) (entryTask : entry.task = e.task)
    (entryAttempt : entry.attempt = e.attempt) :
    Pinned { (s.dequeue e.task.id).report event with
      running := ((s.dequeue e.task.id).report event).running ++ [entry] } := by
  refine h.holds (Holds.of (fun x held _ => ?_) [event] rfl
    (fun ev mem => by simp only [List.mem_singleton] at mem; subst mem; exact plain))
  rcases List.mem_append.mp held with q | run
  · exact ⟨x, List.mem_append_left _ (List.mem_filter.mp q).1, rfl, rfl⟩
  · rcases List.mem_append.mp run with old | new
    · exact ⟨x, List.mem_append_right _ old, rfl, rfl⟩
    · simp only [List.mem_singleton] at new
      subst new
      exact ⟨e, List.mem_append_left _ mem, entryTask.symm, entryAttempt.symm⟩

theorem Pinned.sweep {ask : Task → Prop} {env : QueueEnv} (asks : ∀ task, env.skip task = true → ask task)
    (cfg : QueueConfig) (now : Time) (late : List (String × Deferral)) :
    ∀ (order : List QueueEntry) (w : Sweep) (s : QueueState), Pinned s → Starts ask s → IdsOnce s [] →
      Pinned (Contraagent.sweep cfg env now late order w s) := by
  intro order
  induction order with
  | nil => intro w s h _ _; exact h
  | cons e rest ih =>
    intro w s h starts ids
    unfold Contraagent.sweep
    split
    · split
      · exact h.holds (Holds.deferAll env s _)
      · exact h
    · split
      · exact ih w s h starts ids
      · rename_i _ found isFound
        have mem : found ∈ s.queued := List.mem_of_find?_eq_some isFound
        repeat' split
        all_goals first
          | exact ih _ s h starts ids
          | exact ih _ _ (h.holds ((Holds.dequeue s found.task.id).trans (Holds.defer env _ found.task _)))
              ((starts.dequeue found.task.id).defer asks found.task _)
              (idsOnce_defer env [] _ _ _ (idsOnce_dequeue_limbo ids found mem))
          | (refine ih _ _ (h.start starts ids mem _ ?_ ?_ _ _ _ rfl) (starts.start ids mem _ ?_ _ _ _ ?_ rfl) ?_
             · first | exact env.started_id found.task | rfl
             · first | exact .inl (‹_ ∧ _ ∧ _›).2.2 | exact .inr rfl
             · first | exact env.started_id found.task | rfl
             · rfl
             · refine idsOnce_limbo_run found.task _ ?_ (idsOnce_of_report _ rfl (idsOnce_dequeue_limbo ids found mem))
               first | exact env.started_id found.task | rfl)
          | (refine ih _ _ (h.goOn mem _ rfl _ ?_ rfl) (starts.goOn mem _ _ _ _ _ ?_ rfl) ?_
             · first | rfl | (exfalso; simp_all)
             · first | exact env.started_id found.task | rfl
             · refine idsOnce_limbo_run found.task _ ?_ (idsOnce_of_report _ rfl (idsOnce_dequeue_limbo ids found mem))
               first | exact env.started_id found.task | rfl)

theorem Pinned.pass {ask : Task → Prop} {env : QueueEnv} (asks : ∀ task, env.skip task = true → ask task)
    {s : QueueState} (h : Pinned s) (starts : Starts ask s) (ids : IdsOnce s []) (cfg : QueueConfig) (now : Time) :
    Pinned (Contraagent.pass cfg env now s) := by
  unfold Contraagent.pass
  dsimp only
  exact Pinned.sweep asks cfg now _ _ _ _
    (h.holds ((Holds.deferClosed cfg env now s).trans (Holds.markReady now _)))
    ((starts.deferClosed asks cfg now).markReady now)
    (idsOnce_markReady now [] _ (idsOnce_deferClosed cfg env now [] s ids))

theorem pinned_empty : Pinned {} := fun _ mem => by simp at mem

end QueueState

/-- info: 'Contraagent.QueueState.Pinned.pass' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms QueueState.Pinned.pass

end Contraagent
