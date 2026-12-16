import Contraagent.Dispatch.Queue.Asked
import Contraagent.Dispatch.Queue.Ended
import Contraagent.Dispatch.Queue.Ids
import Contraagent.Dispatch.Queue.Starts
import Contraagent.Dispatch.Queue.Given

/-!
# A task the queue ended or deferred leaves it for good

A task leaves the queue as a result of it waits to finish or the log tells of it finished (`Out`).
Every function of `Queue.lean` keeps a task that left out, and reports a deferral only of a task
that leaves (`KeepsOut`), so every deferral the queue's log tells of is of a task that left
(`Reachable.deferred_out`). The queue holds or has finished each id once (`IdsOnce`), so it holds no
task that left (`Reachable.out_unheld`), and none whose log tells of it ended or deferred
(`Reachable.ends_out`). The run's proofs of a task that waits for an answer rest on it
(`Pipeline/Pipeline/Waits.lean`).
-/

namespace Contraagent

/-! ## A task the queue defers leaves it -/

namespace QueueState

/-- The task of `id` left the queue: a result of it waits to finish, or the log tells of it
finished. -/
def Out (s : QueueState) (id : String) : Prop :=
  (∃ p ∈ s.settling, p.result.task.id = id) ∨ ∃ r, QueueEvent.finished r ∈ s.log ∧ r.task.id = id

/-- What a function of the queue keeps of the tasks that left it: each stays out, and each
deferral it reports is of a task that left. -/
structure KeepsOut (s t : QueueState) : Prop where
  out : ∀ id, s.Out id → t.Out id
  deferred : ∀ task c, QueueEvent.deferred task c ∈ t.log → QueueEvent.deferred task c ∈ s.log ∨ t.Out task.id

theorem KeepsOut.refl (s : QueueState) : KeepsOut s s :=
  ⟨fun _ h => h, fun _ _ mem => .inl mem⟩

theorem KeepsOut.trans {s t u : QueueState} (first : KeepsOut s t) (second : KeepsOut t u) : KeepsOut s u := by
  refine ⟨fun id h => second.out id (first.out id h), fun task c mem => ?_⟩
  rcases second.deferred task c mem with old | out
  · rcases first.deferred task c old with older | out
    · exact .inl older
    · exact .inr (second.out _ out)
  · exact .inr out

/-- A change that keeps every result that waits and every event, and reports no deferral. -/
theorem KeepsOut.grows {s t : QueueState} (settling : ∀ p ∈ s.settling, p ∈ t.settling)
    (log : ∀ event ∈ s.log, event ∈ t.log)
    (quiet : ∀ task c, QueueEvent.deferred task c ∈ t.log → QueueEvent.deferred task c ∈ s.log) : KeepsOut s t := by
  refine ⟨fun _ h => ?_, fun task c mem => .inl (quiet task c mem)⟩
  rcases h with ⟨p, mem, is⟩ | ⟨r, mem, is⟩
  · exact .inl ⟨p, settling p mem, is⟩
  · exact .inr ⟨r, log _ mem, is⟩

theorem KeepsOut.same {s t : QueueState} (settling : t.settling = s.settling) (log : t.log = s.log) : KeepsOut s t :=
  KeepsOut.grows (fun _ mem => by rw [settling]; exact mem) (fun _ mem => by rw [log]; exact mem)
    fun _ _ mem => by rw [log] at mem; exact mem

theorem KeepsOut.report (s : QueueState) (event : QueueEvent) (plain : ∀ task c, event ≠ .deferred task c) :
    KeepsOut s (s.report event) := by
  refine KeepsOut.grows (fun _ mem => mem) (fun _ mem => List.mem_cons_of_mem _ mem) fun task c mem => ?_
  rcases List.mem_cons.mp mem with here | old
  · exact absurd here.symm (plain task c)
  · exact old

theorem KeepsOut.push (s : QueueState) (result : TaskResult) (attempt : Nat) : KeepsOut s (s.push result attempt) :=
  KeepsOut.grows (fun _ mem => List.mem_append_left _ mem) (fun _ mem => mem) fun _ _ mem => mem

theorem out_push (s : QueueState) (result : TaskResult) (attempt : Nat) : (s.push result attempt).Out result.task.id :=
  .inl ⟨_, List.mem_append_right _ (List.mem_singleton_self _), rfl⟩

theorem KeepsOut.skipStartable (env : QueueEnv) :
    ∀ (ids : List String) (s : QueueState), KeepsOut s (Contraagent.skipStartable env s ids) := by
  intro ids
  induction ids with
  | nil => intro s; exact KeepsOut.refl s
  | cons id rest ih =>
    intro s
    unfold Contraagent.skipStartable
    split
    · exact ih s
    · split
      · dsimp only
        split
        · exact ((KeepsOut.same (t := s.dequeue id) (by rfl) (by rfl)).trans (KeepsOut.push _ _ 0)).trans (ih _)
        · exact (KeepsOut.same (by rfl) (by rfl)).trans (ih _)
      · exact ih s

theorem KeepsOut.addCore (env : QueueEnv) (s : QueueState) (task : Task) :
    KeepsOut s (Contraagent.addCore env s task).1 := by
  unfold Contraagent.addCore
  by_cases knownId : s.known.contains task.id = true
  · simp only [knownId, ↓reduceIte]
    exact KeepsOut.refl s
  · have unknown : s.known.contains task.id = false := by simpa using knownId
    simp only [unknown, Bool.false_eq_true, ↓reduceIte]
    by_cases inflight : s.inflight.contains task.key = true
    · simp only [inflight, ↓reduceIte]
      exact (KeepsOut.same (t := { s with known := task.id :: s.known, nextSeq := s.nextSeq + 1 }) (by rfl) (by rfl)).trans
        (KeepsOut.report _ _ (by intro _ _ no; cases no))
    · have free : s.inflight.contains task.key = false := by simpa using inflight
      simp only [free, Bool.false_eq_true, ↓reduceIte]
      have queued := (KeepsOut.same (s := s)
          (t := { s with known := task.id :: s.known, nextSeq := s.nextSeq + 1, inflight := task.key :: s.inflight })
          (by rfl) (by rfl)).trans
        (KeepsOut.report { s with known := task.id :: s.known, nextSeq := s.nextSeq + 1, inflight := task.key :: s.inflight }
          (.queued task) (by intro _ _ no; cases no))
      split
      · exact queued.trans (KeepsOut.push _ _ 0)
      · exact (queued.trans (KeepsOut.same (by rfl) (by rfl))).trans (KeepsOut.skipStartable env [task.id] _)

theorem KeepsOut.extendCore (env : QueueEnv) :
    ∀ (tasks : List Task) (s : QueueState), KeepsOut s (Contraagent.extendCore env s tasks) := by
  intro tasks
  induction tasks with
  | nil => intro s; exact KeepsOut.refl s
  | cons task rest ih =>
    intro s
    unfold Contraagent.extendCore
    split
    · exact ih s
    · have core := KeepsOut.addCore env s task
      split
      · rename_i t accepted is
        rw [is] at core
        exact core.trans (ih _)
      · rename_i t refused is
        rw [is] at core
        exact (core.trans (KeepsOut.push _ _ 0)).trans (ih _)

theorem KeepsOut.markDone (s : QueueState) (result : TaskResult) : KeepsOut s (Contraagent.markDone s result) := by
  unfold Contraagent.markDone
  split
  · exact KeepsOut.refl s
  · exact KeepsOut.same (by rfl) (by rfl)

theorem KeepsOut.reportEnd (s : QueueState) (p : Settling) : KeepsOut s (Contraagent.reportEnd s p) := by
  unfold Contraagent.reportEnd
  dsimp only
  split
  · exact KeepsOut.report _ _ (by intro _ _ no; cases no)
  · exact (KeepsOut.report _ _ (by intro _ _ no; cases no)).trans (KeepsOut.report _ _ (by intro _ _ no; cases no))

theorem KeepsOut.finishOne (env : QueueEnv) (s : QueueState) (p : Settling) :
    KeepsOut s (Contraagent.finishOne env s p) := by
  unfold Contraagent.finishOne
  dsimp only
  have first := ((KeepsOut.markDone s p.result).trans (KeepsOut.reportEnd _ p)).trans
    (KeepsOut.extendCore env (env.followUp p.result) (Contraagent.reportEnd (Contraagent.markDone s p.result) p))
  split
  · exact first
  · exact first.trans (KeepsOut.skipStartable env _ _)

/-- The task whose result `finishOne` finishes is out after it: the log tells of it finished. -/
theorem out_finishOne (env : QueueEnv) (s : QueueState) (p : Settling) :
    (Contraagent.finishOne env s p).Out p.result.task.id := by
  have reported : QueueEvent.finished p.result ∈ (Contraagent.reportEnd (Contraagent.markDone s p.result) p).log := by
    unfold Contraagent.reportEnd
    dsimp only
    split <;> exact List.mem_cons_self
  have later : (Contraagent.reportEnd (Contraagent.markDone s p.result) p).log <:+ (Contraagent.finishOne env s p).log := by
    unfold Contraagent.finishOne
    dsimp only
    have first := extendCore_suffix env (env.followUp p.result) (Contraagent.reportEnd (Contraagent.markDone s p.result) p)
    split
    · exact first
    · exact first.trans (skipStartable_suffix env _ _)
  exact .inr ⟨p.result, later.subset reported, rfl⟩

theorem KeepsOut.drain (env : QueueEnv) : ∀ (fuel : Nat) (s : QueueState), KeepsOut s (Contraagent.drain env fuel s) := by
  intro fuel
  induction fuel with
  | zero => intro s; exact KeepsOut.refl s
  | succ fuel ih =>
    intro s
    unfold Contraagent.drain
    split
    · exact KeepsOut.refl s
    · rename_i p rest is
      refine KeepsOut.trans ?_ (ih _)
      have one := KeepsOut.finishOne env { s with settling := rest } p
      refine ⟨fun id h => ?_, fun task c mem => ?_⟩
      · rcases h with ⟨p', mem, its⟩ | ⟨r, mem, its⟩
        · rw [is] at mem
          rcases List.mem_cons.mp mem with here | there
          · subst here
            rw [← its]
            exact out_finishOne env _ _
          · exact one.out id (.inl ⟨p', there, its⟩)
        · exact one.out id (.inr ⟨r, mem, its⟩)
      · exact one.deferred task c mem

theorem KeepsOut.settle (env : QueueEnv) (s : QueueState) (result : TaskResult) (attempt : Nat) :
    KeepsOut s (Contraagent.settle env s result attempt) :=
  (KeepsOut.push s result attempt).trans (KeepsOut.drain env _ _)

/-- The deferral of a task reports it and finishes its result: the task is out after it. -/
theorem KeepsOut.reportSettle (env : QueueEnv) (s : QueueState) (task : Task) (c : Option DeferralCause)
    (result : TaskResult) (attempt : Nat) (its : result.task = task) :
    KeepsOut s (Contraagent.settle env (s.report (.deferred task c)) result attempt) := by
  have drained := KeepsOut.drain env env.fuel ((s.report (.deferred task c)).push result attempt)
  have pushed := KeepsOut.push (s.report (.deferred task c)) result attempt
  refine ⟨fun id h => drained.out id (pushed.out id ?_), fun task' c' mem => ?_⟩
  · rcases h with ⟨p, mem, is⟩ | ⟨r, mem, is⟩
    · exact .inl ⟨p, mem, is⟩
    · exact .inr ⟨r, List.mem_cons_of_mem _ mem, is⟩
  · rcases drained.deferred task' c' mem with old | out
    · rcases List.mem_cons.mp old with here | older
      · injection here with same _
        subst same
        refine .inr (drained.out _ ?_)
        rw [← its]
        exact out_push _ _ _
      · exact .inl older
    · exact .inr out

theorem KeepsOut.defer (env : QueueEnv) (s : QueueState) (task : Task) (why : Deferral) :
    KeepsOut s (Contraagent.defer env s task why) :=
  KeepsOut.reportSettle env s task _ _ 0 rfl

theorem KeepsOut.deferEach (env : QueueEnv) :
    ∀ (tasks : List (Task × Deferral)) (s : QueueState), KeepsOut s (Contraagent.deferEach env s tasks) := by
  intro tasks
  induction tasks with
  | nil => intro s; exact KeepsOut.refl s
  | cons tw rest ih => intro s; exact (KeepsOut.defer env s tw.1 tw.2).trans (ih _)

theorem KeepsOut.dequeueEach :
    ∀ (tasks : List (Task × Deferral)) (s : QueueState), KeepsOut s (tasks.foldl (fun s tw => s.dequeue tw.1.id) s) := by
  intro tasks
  induction tasks with
  | nil => intro s; exact KeepsOut.refl s
  | cons tw rest ih => intro s; exact (KeepsOut.same (t := s.dequeue tw.1.id) (by rfl) (by rfl)).trans (ih _)

theorem KeepsOut.deferAll (env : QueueEnv) (s : QueueState) (tasks : List (Task × Deferral)) :
    KeepsOut s (Contraagent.deferAll env s tasks) :=
  (KeepsOut.dequeueEach tasks s).trans (KeepsOut.deferEach env tasks _)

theorem KeepsOut.add (env : QueueEnv) (s : QueueState) (task : Task) : KeepsOut s (Contraagent.add env s task).1 :=
  (KeepsOut.addCore env s task).trans (KeepsOut.drain env _ _)

theorem KeepsOut.extend (env : QueueEnv) :
    ∀ (tasks : List Task) (s : QueueState), KeepsOut s (Contraagent.extend env s tasks) := by
  intro tasks
  induction tasks with
  | nil => intro s; exact KeepsOut.refl s
  | cons task rest ih =>
    intro s
    unfold Contraagent.extend
    split
    · exact ih s
    · have added := KeepsOut.add env s task
      split
      · rename_i t accepted is
        rw [is] at added
        exact added.trans (ih _)
      · rename_i t refused is
        rw [is] at added
        exact (added.trans (KeepsOut.settle env _ _ _)).trans (ih _)

/-- A queued task starts or goes on: it leaves the queued tasks, and the log tells of it. -/
theorem KeepsOut.start (s : QueueState) (id : String) (event : QueueEvent) (plain : ∀ task c, event ≠ .deferred task c)
    (entry : QueueEntry) :
    KeepsOut s { (s.dequeue id).report event with running := ((s.dequeue id).report event).running ++ [entry] } :=
  ((KeepsOut.same (t := s.dequeue id) (by rfl) (by rfl)).trans (KeepsOut.report _ event plain)).trans
    (KeepsOut.same (by rfl) (by rfl))

theorem KeepsOut.sweep (cfg : QueueConfig) (env : QueueEnv) (now : Time) (late : List (String × Deferral)) :
    ∀ (order : List QueueEntry) (w : Sweep) (s : QueueState), KeepsOut s (Contraagent.sweep cfg env now late order w s) := by
  intro order
  induction order with
  | nil => intro w s; exact KeepsOut.refl s
  | cons e rest ih =>
    intro w s
    unfold Contraagent.sweep
    split
    · split
      · exact KeepsOut.deferAll env s _
      · exact KeepsOut.refl s
    · split
      · exact ih w s
      · rename_i _ found isFound
        repeat' split
        all_goals first
          | exact ih _ s
          | exact ((KeepsOut.same (t := s.dequeue found.task.id) (by rfl) (by rfl)).trans
              (KeepsOut.defer env _ found.task _)).trans (ih _ _)
          | (dsimp only
             refine (KeepsOut.start s found.task.id _ ?_ _).trans (ih _ _)
             intro _ _ no
             first | cases no | (split at no <;> cases no))

theorem KeepsOut.pass (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState) :
    KeepsOut s (Contraagent.pass cfg env now s) := by
  unfold Contraagent.pass
  dsimp only
  exact ((KeepsOut.deferAll env s _).trans (KeepsOut.same (by rfl) (by rfl))).trans (KeepsOut.sweep cfg env now _ _ _ _)

theorem KeepsOut.countThrottle (cfg : QueueConfig) (now : Time) (task : Task) (stop : Stop) (s : QueueState) :
    KeepsOut s (Contraagent.countThrottle cfg now task stop s) := by
  unfold Contraagent.countThrottle
  split
  · dsimp only
    split
    · exact (KeepsOut.same (s := s)
        (t := { s with consecThrottled := s.consecThrottled + 1, throttledUntil := some (now + cfg.throttleS) })
        (by rfl) (by rfl)).trans (KeepsOut.report _ _ (by intro _ _ no; cases no))
    · exact KeepsOut.same (by rfl) (by rfl)
  · exact KeepsOut.same (by rfl) (by rfl)

theorem KeepsOut.done (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState) (id : String)
    (outcome : Outcome) (waitS : Duration) : KeepsOut s (Contraagent.done cfg env now s id outcome waitS) := by
  unfold Contraagent.done
  split
  · exact KeepsOut.refl s
  · rename_i e _
    dsimp only
    have out : KeepsOut s { s with running := s.running.filter (·.task.id != id) } := KeepsOut.same (by rfl) (by rfl)
    split
    · exact (out.trans (KeepsOut.report _ (.asked e.task outcome.question) (by intro _ _ no; cases no))).trans
        (KeepsOut.same (by rfl) (by rfl))
    · split
      · exact out.trans (KeepsOut.reportSettle env _ e.task _ _ _ (QueueState.doneResult_task e outcome))
      · have plain : ∀ (r : TaskResult) (a : Nat) task c, QueueEvent.result r a ≠ .deferred task c := by
          intro _ _ _ _ no; cases no
        let r : TaskResult := QueueState.doneResult e outcome
        have counted := (out.trans (KeepsOut.report _ (.result r e.attempt) (plain _ _))).trans
          (KeepsOut.countThrottle cfg now e.task outcome.stop _)
        split
        · exact (counted.trans (KeepsOut.report _ (.retry e.task outcome.stop waitS) (by intro _ _ no; cases no))).trans
            (KeepsOut.same (by rfl) (by rfl))
        · exact counted.trans (KeepsOut.settle env _ _ _)

theorem KeepsOut.giveUp (env : QueueEnv) (s : QueueState) : KeepsOut s (Contraagent.giveUp env s) := by
  unfold Contraagent.giveUp Contraagent.giveUpList
  exact KeepsOut.deferAll env s _

theorem KeepsOut.cancel (env : QueueEnv) (s : QueueState) (key : Key) : KeepsOut s (Contraagent.cancel env s key).1 := by
  unfold Contraagent.cancel
  split
  · exact ((KeepsOut.same (by rfl) (by rfl)).trans (KeepsOut.report _ _ (by intro _ _ no; cases no))).trans (KeepsOut.settle env _ _ _)
  · split
    · exact KeepsOut.same (by rfl) (by rfl)
    · exact KeepsOut.refl s

/-- Every task the log tells of deferred left the queue, in every state the queue reaches. -/
theorem _root_.Contraagent.Reachable.deferred_out {cfg : QueueConfig} {s : QueueState} (h : Contraagent.Reachable cfg s) :
    ∀ task c, QueueEvent.deferred task c ∈ s.log → s.Out task.id := by
  have step : ∀ {s t : QueueState}, KeepsOut s t → (∀ task c, QueueEvent.deferred task c ∈ s.log → s.Out task.id) →
      ∀ task c, QueueEvent.deferred task c ∈ t.log → t.Out task.id := by
    intro s t keeps ih task c mem
    rcases keeps.deferred task c mem with old | out
    · exact keeps.out _ (ih task c old)
    · exact out
  induction h with
  | start => intro _ _ mem; cases mem
  | added env s task _ ih => exact step (KeepsOut.add env s task) ih
  | extended env s tasks _ ih => exact step (KeepsOut.extend env tasks s) ih
  | cancelled env s key _ ih => exact step (KeepsOut.cancel env s key) ih
  | passed env now s _ ih => exact step (KeepsOut.pass _ env now s) ih
  | ended env now s id outcome waitS _ ih => exact step (KeepsOut.done _ env now s id outcome waitS) ih
  | gaveUp env s _ ih => exact step (KeepsOut.giveUp env s) ih
  | woken s key question _ ih => exact step (KeepsOut.same (by rfl) (by rfl)) ih

/-- A task that left the queue is not held again, in every state the queue reaches: the queue
holds or has finished each id once (`IdsOnce`). -/
theorem _root_.Contraagent.Reachable.out_unheld {cfg : QueueConfig} {s : QueueState} (h : Contraagent.Reachable cfg s)
    {id : String} (out : s.Out id) : ∀ e ∈ s.queued ++ s.running, e.task.id ≠ id := by
  intro e mem same
  have bound := (h.idsOnce id).2
  have atMost : knownBound s id ≤ 1 := by unfold knownBound; split <;> omega
  have heldHere : 1 ≤ s.queued.countP (·.task.id == id) + s.running.countP (·.task.id == id) := by
    rcases List.mem_append.mp mem with queued | running
    · have : 0 < s.queued.countP (·.task.id == id) := List.countP_pos_iff.mpr ⟨e, queued, by simp [same]⟩
      omega
    · have : 0 < s.running.countP (·.task.id == id) := List.countP_pos_iff.mpr ⟨e, running, by simp [same]⟩
      omega
  have outHere : 1 ≤ s.settling.countP (·.result.task.id == id) + finishedOf id s.log := by
    rcases out with ⟨p, held, its⟩ | ⟨r, told, its⟩
    · have : 0 < s.settling.countP (·.result.task.id == id) := List.countP_pos_iff.mpr ⟨p, held, by simp [its]⟩
      omega
    · have : 0 < finishedOf id s.log := List.countP_pos_iff.mpr ⟨_, told, by simp [its]⟩
      omega
  unfold idCount at bound
  simp only [List.countP_nil, Nat.add_zero] at bound
  omega

/-- Of a task the log tells of ended or deferred, the queue holds no task of its id, in every
state it reaches. -/
theorem _root_.Contraagent.Reachable.ends_out {cfg : QueueConfig} {s : QueueState} (h : Contraagent.Reachable cfg s)
    {event : QueueEvent} (mem : event ∈ s.log) (ends : (∃ r a, event = .ended r a) ∨ ∃ task c, event = .deferred task c) :
    ∀ e ∈ s.queued ++ s.running, e.task.id ≠ event.task.id := by
  refine h.out_unheld ?_
  rcases ends with ⟨r, a, rfl⟩ | ⟨task, c, rfl⟩
  · exact .inr ⟨r, h.endsRecorded.finished r a mem, rfl⟩
  · exact h.deferred_out task c mem

end QueueState

/-- In every state the queue reaches, a task the log tells of as queued and the queue holds neither
queued nor running left it: a result of it waits to finish, or the log tells of it finished. -/
theorem _root_.Contraagent.Reachable.out_of_accepted {cfg : QueueConfig} {s : QueueState} (h : Contraagent.Reachable cfg s)
    {task : Task} (told : QueueEvent.queued task ∈ s.log) (unheld : ∀ e ∈ s.queued ++ s.running, e.task.id ≠ task.id) :
    s.Out task.id := by
  have bound := (h.idsOnce task.id).1
  have accepted : 1 ≤ acceptedOf task.id s.log := List.countP_pos_iff.mpr ⟨_, told, by simp⟩
  have queued : s.queued.countP (·.task.id == task.id) = 0 :=
    List.countP_eq_zero.mpr fun e mem same => unheld e (List.mem_append_left _ mem) (by simpa using same)
  have running : s.running.countP (·.task.id == task.id) = 0 :=
    List.countP_eq_zero.mpr fun e mem same => unheld e (List.mem_append_right _ mem) (by simpa using same)
  unfold idCount at bound
  simp only [List.countP_nil, Nat.add_zero, queued, running, Nat.zero_add] at bound
  by_cases settled : 0 < s.settling.countP (·.result.task.id == task.id)
  · obtain ⟨p, held, its⟩ := List.countP_pos_iff.mp settled
    exact .inl ⟨p, held, by simpa using its⟩
  · have : 0 < finishedOf task.id s.log := by omega
    obtain ⟨event, told, its⟩ := List.countP_pos_iff.mp this
    cases event with
    | finished r => exact .inr ⟨r, told, by simpa using its⟩
    | _ => simp at its

/-- The queue given one task whose id it does not know and whose key is not in flight tells of it as
queued. -/
theorem extend_one_queued (env : QueueEnv) (s : QueueState) (task : Task) (unknown : task.id ∉ s.known)
    (free : task.key ∉ s.inflight) : QueueEvent.queued task ∈ (extend env s [task]).log := by
  have added : QueueEvent.queued task ∈ (addCore env s task).1.log := by
    unfold addCore
    simp only [List.contains_iff_mem, unknown, free, ↓reduceIte]
    split
    · simp [QueueState.push, QueueState.report]
    · exact (QueueState.Arrived.skipStartable env _ _).log.subset (by simp [QueueState.report])
  have accepted : (addCore env s task).2 = true := by
    unfold addCore
    simp only [List.contains_iff_mem, unknown, free, ↓reduceIte]
    split <;> rfl
  unfold extend
  simp only [List.contains_iff_mem, unknown, ↓reduceIte]
  unfold add
  dsimp only
  rw [accepted]
  simp only [extend]
  exact (QueueState.Arrived.drain env env.fuel _).log.subset added

/-- info: 'Contraagent.Reachable.deferred_out' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Reachable.deferred_out

end Contraagent
