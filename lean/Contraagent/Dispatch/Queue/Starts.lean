import Contraagent.Dispatch.Queue.Ids
import Contraagent.Dispatch.Queue.After

/-!
# A skipped task never starts, and a task starts its first attempt once

The queue reports a task's start with the number of the attempt (`QueueEvent.start`), and
keeps with each queued or running task the attempts it started (`QueueEntry.attempt`). A task
that goes on with its attempt after an answer (`QueueEvent.continued`) starts no attempt, and
its entry counts none more.
`Starts ask` says that these agree with the log: the log shows each queued or running task
start as many times as its entry counts, and a task whose id the queue does not know never;
and the queue knows each id once.
So the log shows each task start its first attempt once at most (`Starts.first`): a task
starts its first attempt only while its entry counts no attempt, and every later start
counts one more.

A resume skips a task only while it has started no attempt: as it is queued, or while it is
queued with no attempt started (`skipStartable`). Its result waits to finish and then
finishes, and nothing of its id is queued again. So the log never shows a task start whose
result is `skipped` (`Starts.settling`, `Starts.finished`), and `skip` accepted every such
task: `ask` holds of it when `ask` holds of every task `skip` accepts.

Every function of `Queue.lean` keeps `Starts ask`, when `skip` accepts only tasks `ask`
holds of and no runner returns the stop `skipped`, which the queue keeps for a task a resume
skipped. A pass needs one more thing: the ids are once (`IdsOnce`), so the task that starts
is not one whose result waits to finish or finished. And every function keeps the log as it
was below what it adds at its head (`pass_suffix`, `done_suffix` and one such theorem for
each function), whatever the callbacks answer.
-/

namespace Contraagent

/-- How many times a log shows the task of `id` start an attempt. -/
def startsOf (id : String) (log : List QueueEvent) : Nat :=
  log.countP fun
    | .start task _ _ _ => task.id == id
    | _ => false

/-- How many times a log shows the task of `id` start its first attempt. -/
def firstStartsOf (id : String) (log : List QueueEvent) : Nat :=
  log.countP fun
    | .start task attempt _ _ => task.id == id && attempt == 1
    | _ => false

theorem startsOf_other (id : String) (event : QueueEvent) (log : List QueueEvent) (other : event.isStart = false) :
    startsOf id (event :: log) = startsOf id log := by
  cases event <;> simp_all [startsOf, QueueEvent.isStart]

theorem firstStartsOf_other (id : String) (event : QueueEvent) (log : List QueueEvent)
    (other : event.isStart = false) : firstStartsOf id (event :: log) = firstStartsOf id log := by
  cases event <;> simp_all [firstStartsOf, QueueEvent.isStart]

theorem firstStartsOf_le (id : String) : ∀ (log : List QueueEvent), firstStartsOf id log ≤ startsOf id log := by
  intro log
  induction log with
  | nil => simp [firstStartsOf, startsOf]
  | cons event rest ih =>
    cases event <;> simp only [firstStartsOf, startsOf, List.countP_cons] at ih ⊢
    all_goals first | omega | (split <;> split <;> simp_all <;> omega)

theorem startsOf_start (id : String) (task : Task) (attempt running slots : Nat) (log : List QueueEvent) :
    startsOf id (.start task attempt running slots :: log) = startsOf id log + (if task.id = id then 1 else 0) := by
  simp only [startsOf, List.countP_cons]
  split <;> simp_all

theorem firstStartsOf_start (id : String) (task : Task) (attempt running slots : Nat) (log : List QueueEvent) :
    firstStartsOf id (.start task attempt running slots :: log)
      = firstStartsOf id log + (if task.id = id ∧ attempt = 1 then 1 else 0) := by
  simp only [firstStartsOf, List.countP_cons]
  split <;> simp_all

namespace QueueState

theorem report_log (s : QueueState) (event : QueueEvent) : (s.report event).log = event :: s.log := rfl

theorem countThrottle_starts (cfg : QueueConfig) (now : Time) (task : Task) (stop : Stop) (s : QueueState)
    (id : String) : startsOf id (Contraagent.countThrottle cfg now task stop s).log = startsOf id s.log := by
  unfold Contraagent.countThrottle
  split
  · dsimp only
    split
    · exact startsOf_other _ _ _ rfl
    · rfl
  · rfl


/-- The log agrees with the attempts the queue counts: each queued or running task started as
many times as its entry counts, a task of an id the queue does not know never, and each task
its first attempt once at most; and every task whose result is `skipped`, waiting to finish or
finished, never started, and is one `ask` holds of. -/
structure Starts (ask : Task → Prop) (s : QueueState) : Prop where
  queued : ∀ e ∈ s.queued, startsOf e.task.id s.log = e.attempt
  running : ∀ e ∈ s.running, startsOf e.task.id s.log = e.attempt
  unknown : ∀ id, id ∉ s.known → startsOf id s.log = 0
  knownOnce : s.known.Nodup
  first : ∀ id, firstStartsOf id s.log ≤ 1
  settling : ∀ p ∈ s.settling, p.result.stop = Stop.skipped → startsOf p.result.task.id s.log = 0 ∧ ask p.result.task
  finished : ∀ r, QueueEvent.finished r ∈ s.log → r.stop = Stop.skipped → startsOf r.task.id s.log = 0 ∧ ask r.task

/-- What holds of a task `ask` holds of holds of it for a predicate that holds of more. -/
theorem Starts.mono {ask more : Task → Prop} {s : QueueState} (h : Starts ask s) (wider : ∀ task, ask task → more task) :
    Starts more s :=
  ⟨h.queued, h.running, h.unknown, h.knownOnce, h.first, fun p mem skipped => (h.settling p mem skipped).imp_right (wider _),
    fun r mem skipped => (h.finished r mem skipped).imp_right (wider _)⟩

/-- A state with the log of `s` and its ids, whose queued and running tasks count the
attempts the log shows, and whose results that wait are among those of `s`. -/
theorem Starts.same {ask : Task → Prop} {s t : QueueState} (h : Starts ask s) (log : t.log = s.log)
    (queued : ∀ e ∈ t.queued, startsOf e.task.id s.log = e.attempt)
    (running : ∀ e ∈ t.running, startsOf e.task.id s.log = e.attempt)
    (known : t.known = s.known) (settling : ∀ p ∈ t.settling, p ∈ s.settling) : Starts ask t := by
  rw [← log] at queued running
  refine ⟨queued, running, fun id unknown => ?_, by rw [known]; exact h.knownOnce, fun id => ?_,
    fun p mem skipped => ?_, fun r mem skipped => ?_⟩
  · rw [log]; exact h.unknown id (by rw [known] at unknown; exact unknown)
  · rw [log]; exact h.first id
  · rw [log]; exact h.settling p (settling p mem) skipped
  · rw [log] at mem ⊢; exact h.finished r mem skipped

/-- Reporting an event that is no start, and, for a `finished` event of a `skipped` result,
of a task that never started and that `ask` holds of. -/
theorem Starts.report {ask : Task → Prop} {s : QueueState} (h : Starts ask s) (event : QueueEvent)
    (other : event.isStart = false)
    (fin : ∀ r, event = .finished r → r.stop = Stop.skipped → startsOf r.task.id s.log = 0 ∧ ask r.task) :
    Starts ask (s.report event) := by
  have same : ∀ id, startsOf id (s.report event).log = startsOf id s.log := fun id =>
    startsOf_other id event s.log other
  refine ⟨fun e mem => ?_, fun e mem => ?_, fun id unknown => ?_, h.knownOnce, fun id => ?_,
    fun p mem skipped => ?_, fun r mem skipped => ?_⟩
  · rw [same]; exact h.queued e mem
  · rw [same]; exact h.running e mem
  · rw [same]; exact h.unknown id unknown
  · show firstStartsOf id (event :: s.log) ≤ 1
    rw [firstStartsOf_other id event s.log other]; exact h.first id
  · rw [same]; exact h.settling p mem skipped
  · rw [same]
    rcases List.mem_cons.mp mem with here | old
    · exact fin r here.symm skipped
    · exact h.finished r old skipped

/-- A result among those that wait to finish: of a task that never started and that `ask` holds
of, when it is `skipped`. -/
theorem Starts.push {ask : Task → Prop} {s : QueueState} (h : Starts ask s) (result : TaskResult) (attempt : Nat)
    (ok : result.stop = Stop.skipped → startsOf result.task.id s.log = 0 ∧ ask result.task) :
    Starts ask (s.push result attempt) := by
  refine ⟨h.queued, h.running, h.unknown, h.knownOnce, h.first, fun p mem skipped => ?_, h.finished⟩
  rcases List.mem_append.mp mem with old | new
  · exact h.settling p old skipped
  · simp only [List.mem_singleton] at new
    rw [new] at skipped ⊢
    exact ok skipped

theorem Starts.dequeue {ask : Task → Prop} {s : QueueState} (h : Starts ask s) (id : String) :
    Starts ask (s.dequeue id) :=
  h.same rfl (fun e mem => h.queued e (List.mem_filter.mp mem).1) h.running rfl (fun _ mem => mem)

/-! ## Finishing -/

theorem Starts.skipStartable {ask : Task → Prop} {env : QueueEnv} (asks : ∀ task, env.skip task = true → ask task) :
    ∀ (ids : List String) (s : QueueState), Starts ask s → Starts ask (Contraagent.skipStartable env s ids) := by
  intro ids
  induction ids with
  | nil => intro s h; exact h
  | cons id rest ih =>
    intro s h
    unfold Contraagent.skipStartable
    split
    · exact ih s h
    · rename_i e found
      have mem := List.mem_of_find?_eq_some found
      split
      · rename_i ready
        dsimp only
        split
        · rename_i skips
          apply ih
          refine (h.dequeue id).push _ 0 fun _ => ⟨?_, asks _ skips⟩
          show startsOf e.task.id s.log = 0
          rw [h.queued e mem]
          exact ready.2.2.1
        · apply ih
          refine h.same rfl ?_ h.running rfl (fun _ mem => mem)
          intro q held
          obtain ⟨old, was, rfl⟩ := List.mem_map.mp held
          split
          · exact h.queued old was
          · exact h.queued old was
      · exact ih s h

/-- Queue one task: of an id the queue does not know, the task never started. -/
theorem Starts.addCore {ask : Task → Prop} {env : QueueEnv} (asks : ∀ task, env.skip task = true → ask task)
    {s : QueueState} (h : Starts ask s) (task : Task) : Starts ask (Contraagent.addCore env s task).1 := by
  unfold Contraagent.addCore
  split
  · exact h
  · rename_i known
    have fresh : startsOf task.id s.log = 0 := h.unknown task.id (by simpa using known)
    have knows : Starts ask { s with known := task.id :: s.known, nextSeq := s.nextSeq + 1 } :=
      ⟨h.queued, h.running, fun id unknown => h.unknown id fun mem => unknown (List.mem_cons_of_mem _ mem),
        List.nodup_cons.mpr ⟨by simpa using known, h.knownOnce⟩, h.first, h.settling, h.finished⟩
    dsimp only
    split
    · exact knows.report _ rfl (fun _ no => by cases no)
    · have flying : Starts ask
          { s with known := task.id :: s.known, nextSeq := s.nextSeq + 1, inflight := task.key :: s.inflight } :=
        knows.same rfl knows.queued knows.running rfl (fun _ mem => mem)
      have queued := flying.report (.queued task) rfl (fun _ no => by cases no)
      split
      · rename_i skips
        exact queued.push _ 0 fun _ => ⟨fresh, asks _ skips.2⟩
      · refine Starts.skipStartable asks [task.id] _ ?_
        refine queued.same rfl ?_ queued.running rfl (fun _ mem => mem)
        intro e held
        rcases List.mem_append.mp held with old | new
        · exact queued.queued e old
        · simp only [List.mem_singleton] at new
          rw [new]
          exact fresh

theorem Starts.extendCore {ask : Task → Prop} {env : QueueEnv} (asks : ∀ task, env.skip task = true → ask task) :
    ∀ (tasks : List Task) (s : QueueState), Starts ask s → Starts ask (Contraagent.extendCore env s tasks) := by
  intro tasks
  induction tasks with
  | nil => intro s h; exact h
  | cons task rest ih =>
    intro s h
    unfold Contraagent.extendCore
    split
    · exact ih s h
    · have added := h.addCore asks task
      split
      · rename_i s' heq
        rw [heq] at added
        exact ih _ added
      · rename_i s' heq
        rw [heq] at added
        exact ih _ (added.push _ 0 fun dup => absurd dup (by show Stop.duplicateKey ≠ Stop.skipped; decide))

theorem Starts.markDone {ask : Task → Prop} {s : QueueState} (h : Starts ask s) (result : TaskResult) :
    Starts ask (Contraagent.markDone s result) := by
  unfold Contraagent.markDone
  split
  · exact h
  · exact h.same rfl h.queued h.running rfl (fun _ mem => mem)

theorem Starts.reportEnd {ask : Task → Prop} {s : QueueState} (h : Starts ask s) (p : Settling)
    (ok : p.result.stop = Stop.skipped → startsOf p.result.task.id s.log = 0 ∧ ask p.result.task) :
    Starts ask (Contraagent.reportEnd s p) := by
  unfold Contraagent.reportEnd
  dsimp only
  split
  · exact h.report _ rfl fun r eq skipped => by cases eq; exact ok skipped
  · have ended := h.report (.ended p.result p.attempt) rfl (fun _ no => by cases no)
    refine ended.report _ rfl fun r eq skipped => ?_
    cases eq
    rw [show startsOf p.result.task.id (s.report (.ended p.result p.attempt)).log = startsOf p.result.task.id s.log
      from startsOf_other _ _ _ rfl]
    exact ok skipped

theorem Starts.finishOne {ask : Task → Prop} {env : QueueEnv} (asks : ∀ task, env.skip task = true → ask task)
    {s : QueueState} (h : Starts ask s) (p : Settling)
    (ok : p.result.stop = Stop.skipped → startsOf p.result.task.id s.log = 0 ∧ ask p.result.task) :
    Starts ask (Contraagent.finishOne env s p) := by
  have marked : (Contraagent.markDone s p.result).log = s.log := by
    unfold Contraagent.markDone
    split <;> rfl
  have ended := (h.markDone p.result).reportEnd p (by rw [marked]; exact ok)
  unfold Contraagent.finishOne
  dsimp only
  have followed := Starts.extendCore asks (env.followUp p.result) _ ended
  split
  · exact followed
  · exact Starts.skipStartable asks _ _ followed

theorem Starts.drain {ask : Task → Prop} {env : QueueEnv} (asks : ∀ task, env.skip task = true → ask task) :
    ∀ (fuel : Nat) (s : QueueState), Starts ask s → Starts ask (Contraagent.drain env fuel s) := by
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
      have taken : Starts ask { s with settling := rest } :=
        h.same rfl h.queued h.running rfl fun q mem => by rw [heq]; exact List.mem_cons_of_mem _ mem
      exact ih _ (taken.finishOne asks p head)

theorem Starts.settle {ask : Task → Prop} {env : QueueEnv} (asks : ∀ task, env.skip task = true → ask task)
    {s : QueueState} (h : Starts ask s) (result : TaskResult) (attempt : Nat)
    (ok : result.stop = Stop.skipped → startsOf result.task.id s.log = 0 ∧ ask result.task) :
    Starts ask (Contraagent.settle env s result attempt) :=
  Starts.drain asks _ _ (h.push result attempt ok)

theorem Starts.defer {ask : Task → Prop} {env : QueueEnv} (asks : ∀ task, env.skip task = true → ask task)
    {s : QueueState} (h : Starts ask s) (task : Task) (why : Deferral) : Starts ask (Contraagent.defer env s task why) := by
  unfold Contraagent.defer
  exact (h.report _ rfl (fun _ no => by cases no)).settle asks _ 0 fun no => absurd no (by show Stop.deferred ≠ Stop.skipped; decide)

theorem Starts.deferEach {ask : Task → Prop} {env : QueueEnv} (asks : ∀ task, env.skip task = true → ask task) :
    ∀ (tasks : List (Task × Deferral)) (s : QueueState), Starts ask s → Starts ask (Contraagent.deferEach env s tasks) := by
  intro tasks
  induction tasks with
  | nil => intro s h; exact h
  | cons tw rest ih =>
    intro s h
    unfold Contraagent.deferEach
    exact ih _ (h.defer asks tw.1 tw.2)

theorem Starts.deferAll {ask : Task → Prop} {env : QueueEnv} (asks : ∀ task, env.skip task = true → ask task)
    {s : QueueState} (h : Starts ask s) (tasks : List (Task × Deferral)) : Starts ask (Contraagent.deferAll env s tasks) := by
  unfold Contraagent.deferAll
  have taken : ∀ (tasks : List (Task × Deferral)) (s : QueueState), Starts ask s →
      Starts ask (tasks.foldl (fun s tw => s.dequeue tw.1.id) s) := by
    intro tasks
    induction tasks with
    | nil => intro s h; exact h
    | cons tw rest ih => intro s h; exact ih _ (h.dequeue tw.1.id)
  exact Starts.deferEach asks tasks _ (taken tasks s h)

/-! ## What the queue is told -/

theorem Starts.add {ask : Task → Prop} {env : QueueEnv} (asks : ∀ task, env.skip task = true → ask task)
    {s : QueueState} (h : Starts ask s) (task : Task) : Starts ask (Contraagent.add env s task).1 :=
  Starts.drain asks _ _ (h.addCore asks task)

theorem Starts.extend {ask : Task → Prop} {env : QueueEnv} (asks : ∀ task, env.skip task = true → ask task) :
    ∀ (tasks : List Task) (s : QueueState), Starts ask s → Starts ask (Contraagent.extend env s tasks) := by
  intro tasks
  induction tasks with
  | nil => intro s h; exact h
  | cons task rest ih =>
    intro s h
    unfold Contraagent.extend
    split
    · exact ih s h
    · have added := h.add asks task
      split
      · rename_i s' heq
        rw [heq] at added
        exact ih _ added
      · rename_i s' heq
        rw [heq] at added
        exact ih _ (added.settle asks _ 0 fun dup => absurd dup (by show Stop.duplicateKey ≠ Stop.skipped; decide))

theorem Starts.cancel {ask : Task → Prop} {env : QueueEnv} (asks : ∀ task, env.skip task = true → ask task)
    {s : QueueState} (h : Starts ask s) (key : Key) : Starts ask (Contraagent.cancel env s key).1 := by
  unfold Contraagent.cancel
  split
  · exact ((h.dequeue _).report _ rfl (fun _ no => by cases no)).settle asks _ _ fun no =>
      absurd no (by show Stop.cancelled ≠ Stop.skipped; decide)
  · split
    · refine h.same rfl h.queued ?_ rfl (fun _ mem => mem)
      intro r mem
      obtain ⟨old, was, rfl⟩ := List.mem_map.mp mem
      split
      · exact h.running old was
      · exact h.running old was
    · exact h

/-! ## A pass -/

theorem Starts.markReady {ask : Task → Prop} {s : QueueState} (h : Starts ask s) (now : Time) :
    Starts ask (Contraagent.markReady now s) := by
  refine h.same rfl ?_ h.running rfl (fun _ mem => mem)
  intro q mem
  obtain ⟨old, was, rfl⟩ := List.mem_map.mp mem
  split
  · exact h.queued old was
  · exact h.queued old was

/-- An answer that reaches queued tasks keeps it: it changes no task's id or attempts. -/
theorem Starts.wake {ask : Task → Prop} {s : QueueState} (h : Starts ask s) (key : Key) (question : Nat) :
    Starts ask (Contraagent.wake s key question) := by
  refine h.same rfl ?_ h.running rfl (fun _ mem => mem)
  intro q mem
  obtain ⟨old, was, rfl⟩ := List.mem_map.mp mem
  split
  · exact h.queued old was
  · exact h.queued old was

theorem Starts.deferClosed {ask : Task → Prop} {env : QueueEnv} (asks : ∀ task, env.skip task = true → ask task)
    {s : QueueState} (h : Starts ask s) (cfg : QueueConfig) (now : Time) :
    Starts ask (Contraagent.deferClosed cfg env now s) :=
  h.deferAll asks _

/-- A queued task, when the ids are once, is no running task and has no result that waits to
finish or finished. -/
theorem queued_apart {s : QueueState} (ids : IdsOnce s []) {e : QueueEntry} (mem : e ∈ s.queued) :
    (∀ r ∈ s.running, r.task.id ≠ e.task.id) ∧ (∀ p ∈ s.settling, p.result.task.id ≠ e.task.id)
      ∧ ∀ r, QueueEvent.finished r ∈ s.log → r.task.id ≠ e.task.id := by
  obtain ⟨_, one, _, none⟩ := idsOnce_queued_alone ids e mem
  have queuedOne := one_le_countP_id e s.queued mem
  refine ⟨fun r held same => ?_, fun p held same => ?_, fun r held same => ?_⟩
  · have more : 1 ≤ s.running.countP (·.task.id == e.task.id) :=
      List.countP_pos_iff.mpr ⟨r, held, by simp [same]⟩
    simp only [idCount] at one
    omega
  · have more : 1 ≤ s.settling.countP (·.result.task.id == e.task.id) :=
      List.countP_pos_iff.mpr ⟨p, held, by simp [same]⟩
    simp only [idCount] at one
    omega
  · have more : 1 ≤ finishedOf e.task.id s.log := List.countP_pos_iff.mpr ⟨_, held, by simp [same]⟩
    omega

/-- A queued task starts, and joins those that run with one attempt more. -/
theorem Starts.start {ask : Task → Prop} {s : QueueState} (h : Starts ask s) (ids : IdsOnce s []) {e : QueueEntry}
    (mem : e ∈ s.queued) (task : Task) (same : task.id = e.task.id) (running slots : Nat) (entry : QueueEntry)
    (entryId : entry.task.id = e.task.id) (entryAttempt : entry.attempt = e.attempt + 1) :
    Starts ask { (s.dequeue e.task.id).report (.start task (e.attempt + 1) running slots) with
      running := ((s.dequeue e.task.id).report (.start task (e.attempt + 1) running slots)).running ++ [entry] } := by
  obtain ⟨notRunning, notSettling, notFinished⟩ := queued_apart ids mem
  have counted : ∀ id, startsOf id (.start task (e.attempt + 1) running slots :: s.log)
      = startsOf id s.log + (if e.task.id = id then 1 else 0) := fun id => by
    rw [startsOf_start, same]
  refine ⟨fun q held => ?_, fun q held => ?_, fun id unknown => ?_, h.knownOnce, fun id => ?_,
    fun p held skipped => ?_, fun r held skipped => ?_⟩
  · show startsOf q.task.id (.start task (e.attempt + 1) running slots :: s.log) = q.attempt
    have kept := List.mem_filter.mp held
    have other : e.task.id ≠ q.task.id := fun eq => by simp [eq] at kept
    rw [counted, ite_eq_right other]
    exact h.queued q kept.1
  · show startsOf q.task.id (.start task (e.attempt + 1) running slots :: s.log) = q.attempt
    rcases List.mem_append.mp held with old | new
    · have other : e.task.id ≠ q.task.id := fun eq => notRunning q old eq.symm
      rw [counted, ite_eq_right other]
      exact h.running q old
    · simp only [List.mem_singleton] at new
      subst new
      rw [counted, entryId, ite_eq_left rfl, h.queued e mem, entryAttempt]
  · show startsOf id (.start task (e.attempt + 1) running slots :: s.log) = 0
    have known : e.task.id ∈ s.known := by
      have bound := (ids e.task.id).2
      obtain ⟨_, one, _, _⟩ := idsOnce_queued_alone ids e mem
      simp only [knownBound] at bound
      split at bound
      · assumption
      · omega
    have other : e.task.id ≠ id := fun eq => unknown (eq ▸ known)
    rw [counted, ite_eq_right other]
    exact h.unknown id unknown
  · show firstStartsOf id (.start task (e.attempt + 1) running slots :: s.log) ≤ 1
    rw [firstStartsOf_start, same]
    split
    · rename_i both
      obtain ⟨eq, one⟩ := both
      subst eq
      have zero : e.attempt = 0 := by omega
      have none : startsOf e.task.id s.log = 0 := by rw [h.queued e mem, zero]
      have le := firstStartsOf_le e.task.id s.log
      omega
    · have := h.first id
      omega
  · show startsOf p.result.task.id (.start task (e.attempt + 1) running slots :: s.log) = 0 ∧ ask p.result.task
    have other : e.task.id ≠ p.result.task.id := fun eq => notSettling p held eq.symm
    rw [counted, ite_eq_right other]
    exact h.settling p held skipped
  · show startsOf r.task.id (.start task (e.attempt + 1) running slots :: s.log) = 0 ∧ ask r.task
    have old : QueueEvent.finished r ∈ s.log := by
      rcases List.mem_cons.mp held with here | old
      · cases here
      · exact old
    have other : e.task.id ≠ r.task.id := fun eq => notFinished r old eq.symm
    rw [counted, ite_eq_right other]
    exact h.finished r old skipped

/-- A queued task goes on with its attempt (`continued`), and joins those that run with the
attempts it counted. -/
theorem Starts.goOn {ask : Task → Prop} {s : QueueState} (h : Starts ask s) {e : QueueEntry}
    (mem : e ∈ s.queued) (task : Task) (attempt running slots : Nat) (entry : QueueEntry)
    (entryId : entry.task.id = e.task.id) (entryAttempt : entry.attempt = e.attempt) :
    Starts ask { (s.dequeue e.task.id).report (.continued task attempt running slots) with
      running := ((s.dequeue e.task.id).report (.continued task attempt running slots)).running ++ [entry] } := by
  have goes := (h.dequeue e.task.id).report (.continued task attempt running slots) rfl (fun _ no => by cases no)
  refine goes.same rfl goes.queued (fun q held => ?_) rfl (fun _ m => m)
  rcases List.mem_append.mp held with old | new
  · exact goes.running q old
  · simp only [List.mem_singleton] at new
    subst new
    rw [report_log, startsOf_other _ _ _ rfl, entryId, entryAttempt]
    exact h.queued e mem

theorem Starts.sweep {ask : Task → Prop} {env : QueueEnv} (asks : ∀ task, env.skip task = true → ask task)
    (cfg : QueueConfig) (now : Time) (late : List (String × Deferral)) :
    ∀ (order : List QueueEntry) (w : Sweep) (s : QueueState), Starts ask s → IdsOnce s [] →
      Starts ask (Contraagent.sweep cfg env now late order w s) := by
  intro order
  induction order with
  | nil => intro w s h _; exact h
  | cons e rest ih =>
    intro w s h ids
    unfold Contraagent.sweep
    split
    · split
      · exact h.deferAll asks _
      · exact h
    · split
      · exact ih w s h ids
      · rename_i _ found isFound
        have mem : found ∈ s.queued := List.mem_of_find?_eq_some isFound
        repeat' split
        all_goals first
          | exact ih _ s h ids
          | exact ih _ _ ((h.dequeue found.task.id).defer asks found.task _)
              (idsOnce_defer env [] _ _ _ (idsOnce_dequeue_limbo ids found mem))
          | (refine ih _ _ (h.start ids mem _ ?_ _ _ _ ?_ rfl) ?_
             · first | exact env.started_id found.task | rfl
             · rfl
             · refine idsOnce_limbo_run found.task _ ?_ (idsOnce_of_report _ rfl (idsOnce_dequeue_limbo ids found mem))
               first | exact env.started_id found.task | rfl)
          | (refine ih _ _ (h.goOn mem _ _ _ _ _ ?_ rfl) ?_
             · first | exact env.started_id found.task | rfl
             · refine idsOnce_limbo_run found.task _ ?_ (idsOnce_of_report _ rfl (idsOnce_dequeue_limbo ids found mem))
               first | exact env.started_id found.task | rfl)

theorem Starts.pass {ask : Task → Prop} {env : QueueEnv} (asks : ∀ task, env.skip task = true → ask task)
    {s : QueueState} (h : Starts ask s) (ids : IdsOnce s []) (cfg : QueueConfig) (now : Time) :
    Starts ask (Contraagent.pass cfg env now s) := by
  unfold Contraagent.pass
  dsimp only
  exact Starts.sweep asks cfg now _ _ _ _ ((h.deferClosed asks cfg now).markReady now)
    (idsOnce_markReady now [] _ (idsOnce_deferClosed cfg env now [] s ids))

/-! ## A task ends -/

theorem Starts.countThrottle {ask : Task → Prop} {s : QueueState} (h : Starts ask s) (cfg : QueueConfig) (now : Time)
    (task : Task) (stop : Stop) : Starts ask (Contraagent.countThrottle cfg now task stop s) := by
  unfold Contraagent.countThrottle
  have kept : ∀ {t : QueueState}, t.log = s.log → t.queued = s.queued → t.running = s.running → t.known = s.known →
      t.settling = s.settling → Starts ask t := fun log queued running known settling =>
    h.same log (by rw [queued]; exact h.queued) (by rw [running]; exact h.running) known
      (by rw [settling]; exact fun _ m => m)
  split
  · dsimp only
    split
    · exact (kept (t := { s with consecThrottled := s.consecThrottled + 1, throttledUntil := some (now + cfg.throttleS) })
        rfl rfl rfl rfl rfl).report _ rfl (fun _ no => by cases no)
    · exact kept rfl rfl rfl rfl rfl
  · exact kept rfl rfl rfl rfl rfl

/-- A task's end keeps it, when its runner does not return `skipped`. -/
theorem Starts.done {ask : Task → Prop} {env : QueueEnv} (asks : ∀ task, env.skip task = true → ask task)
    {s : QueueState} (h : Starts ask s) (cfg : QueueConfig) (now : Time) (id : String) (outcome : Outcome)
    (waitS : Duration) (own : outcome.stop ≠ Stop.skipped) :
    Starts ask (Contraagent.done cfg env now s id outcome waitS) := by
  unfold Contraagent.done
  split
  · exact h
  · rename_i _ e found
    have mem : e ∈ s.running := List.mem_of_find?_eq_some found
    have out : Starts ask { s with running := s.running.filter (·.task.id != id) } :=
      h.same rfl h.queued (fun r held => h.running r (List.mem_filter.mp held).1) rfl (fun _ m => m)
    dsimp only
    generalize hr : ({
        task := e.task, ok := outcome.ok && outcome.stop != Stop.asked,
        stop := if outcome.stop == Stop.asked then Stop.cancelled else outcome.stop, cause := outcome.cause,
        retryable := outcome.retryable } : TaskResult) = result
    have plain : result.stop ≠ Stop.skipped := by
      rw [← hr]
      dsimp only
      split
      · exact stops_cancelled_skipped
      · exact own
    split
    · have asked := out.report (.asked e.task outcome.question) rfl (fun _ no => by cases no)
      refine asked.same rfl ?_ asked.running rfl (fun _ m => m)
      intro q held
      rcases List.mem_cons.mp held with rfl | old
      · rw [report_log, startsOf_other _ _ _ rfl]
        exact h.running e mem
      · exact asked.queued q old
    split
    · exact (out.report _ rfl (fun _ no => by cases no)).settle asks _ _ fun no => absurd no plain
    · have counted := (out.report (.result result e.attempt) rfl (fun _ no => by cases no)).countThrottle cfg now
        e.task outcome.stop
      have kept : startsOf e.task.id (Contraagent.countThrottle cfg now e.task outcome.stop
          ({ s with running := s.running.filter (·.task.id != id) }.report (.result result e.attempt))).log
            = e.attempt := by
        rw [countThrottle_starts, report_log, startsOf_other _ _ _ rfl]
        exact h.running e mem
      generalize Contraagent.countThrottle cfg now e.task outcome.stop
        ({ s with running := s.running.filter (·.task.id != id) }.report (.result result e.attempt)) = c
        at counted kept ⊢
      split
      · have retried := counted.report (.retry e.task outcome.stop waitS) rfl (fun _ no => by cases no)
        refine retried.same rfl ?_ retried.running rfl (fun _ m => m)
        intro q held
        rcases List.mem_cons.mp held with rfl | old
        · rw [report_log, startsOf_other _ _ _ rfl]
          exact kept
        · exact retried.queued q old
      · exact counted.settle asks _ _ fun no => absurd no plain

theorem Starts.giveUp {ask : Task → Prop} {env : QueueEnv} (asks : ∀ task, env.skip task = true → ask task)
    {s : QueueState} (h : Starts ask s) : Starts ask (Contraagent.giveUp env s) := by
  unfold Contraagent.giveUp Contraagent.giveUpList
  exact h.deferAll asks _

/-- An empty queue has started nothing. -/
theorem starts_empty (ask : Task → Prop) : Starts ask {} := by
  refine ⟨?_, ?_, ?_, List.nodup_nil, ?_, ?_, ?_⟩ <;> intros <;> simp_all [startsOf, firstStartsOf]

/-- A task whose result is `skipped`, finished or waiting to finish, never started: the log shows
no start of its id. -/
theorem Starts.skipped_unstarted {ask : Task → Prop} {s : QueueState} (h : Starts ask s) {r : TaskResult}
    (finished : QueueEvent.finished r ∈ s.log) (skipped : r.stop = Stop.skipped) :
    ∀ task attempt running slots, QueueEvent.start task attempt running slots ∈ s.log → task.id ≠ r.task.id := by
  intro task attempt running slots mem same
  have none := (h.finished r finished skipped).1
  have some : 0 < startsOf r.task.id s.log := List.countP_pos_iff.mpr ⟨_, mem, by simp [same]⟩
  omega

end QueueState

/-! ## The log grows at its head -/

theorem skipStartable_suffix (env : QueueEnv) :
    ∀ (ids : List String) (s : QueueState), s.log <:+ (skipStartable env s ids).log := by
  intro ids
  induction ids with
  | nil => intro s; exact List.suffix_refl _
  | cons id rest ih =>
    intro s
    unfold skipStartable
    split
    · exact ih s
    · split
      · dsimp only
        split
        · refine List.IsSuffix.trans ?_ (ih _); exact List.suffix_refl _
        · refine List.IsSuffix.trans ?_ (ih _); exact List.suffix_refl _
      · exact ih s

theorem addCore_suffix (env : QueueEnv) (s : QueueState) (task : Task) : s.log <:+ (addCore env s task).1.log := by
  unfold addCore
  split
  · exact List.suffix_refl _
  · dsimp only
    split
    · exact List.suffix_cons _ _
    · split
      · exact List.suffix_cons _ _
      · refine List.IsSuffix.trans ?_ (skipStartable_suffix env _ _); exact List.suffix_cons _ _

theorem extendCore_suffix (env : QueueEnv) :
    ∀ (tasks : List Task) (s : QueueState), s.log <:+ (extendCore env s tasks).log := by
  intro tasks
  induction tasks with
  | nil => intro s; exact List.suffix_refl _
  | cons task rest ih =>
    intro s
    unfold extendCore
    split
    · exact ih s
    · have added := addCore_suffix env s task
      split
      · rename_i s' heq
        rw [heq] at added
        exact added.trans (ih _)
      · rename_i s' heq
        rw [heq] at added
        refine added.trans (List.IsSuffix.trans ?_ (ih _)); exact List.suffix_refl _

theorem finishOne_suffix (env : QueueEnv) (s : QueueState) (p : Settling) : s.log <:+ (finishOne env s p).log := by
  have marked : (markDone s p.result).log = s.log := by
    unfold markDone
    split <;> rfl
  have ended : s.log <:+ (reportEnd (markDone s p.result) p).log := by
    unfold reportEnd
    dsimp only
    rw [← marked]
    split
    · exact List.suffix_cons _ _
    · exact (List.suffix_cons _ _).trans (List.suffix_cons _ _)
  unfold finishOne
  dsimp only
  have followed := ended.trans (extendCore_suffix env (env.followUp p.result) _)
  split
  · exact followed
  · exact followed.trans (skipStartable_suffix env _ _)

theorem drain_suffix (env : QueueEnv) : ∀ (fuel : Nat) (s : QueueState), s.log <:+ (drain env fuel s).log := by
  intro fuel
  induction fuel with
  | zero => intro s; exact List.suffix_refl _
  | succ fuel ih =>
    intro s
    unfold drain
    split
    · exact List.suffix_refl _
    · rename_i p rest _
      exact (finishOne_suffix env { s with settling := rest } p).trans (ih _)

theorem settle_suffix (env : QueueEnv) (s : QueueState) (result : TaskResult) (attempt : Nat) :
    s.log <:+ (settle env s result attempt).log := by
  unfold settle
  exact drain_suffix env _ (s.push result attempt)

theorem defer_suffix (env : QueueEnv) (s : QueueState) (task : Task) (why : Deferral) :
    s.log <:+ (defer env s task why).log := by
  unfold defer
  exact (List.suffix_cons _ _).trans (settle_suffix env (s.report (.deferred task (some why.cause))) _ _)

theorem deferEach_suffix (env : QueueEnv) :
    ∀ (tasks : List (Task × Deferral)) (s : QueueState), s.log <:+ (deferEach env s tasks).log := by
  intro tasks
  induction tasks with
  | nil => intro s; exact List.suffix_refl _
  | cons tw rest ih => intro s; exact (defer_suffix env s tw.1 tw.2).trans (ih _)

theorem deferAll_suffix (env : QueueEnv) (s : QueueState) (tasks : List (Task × Deferral)) :
    s.log <:+ (deferAll env s tasks).log := by
  unfold deferAll
  have taken : ∀ (tasks : List (Task × Deferral)) (s : QueueState),
      (tasks.foldl (fun s tw => s.dequeue tw.1.id) s).log = s.log := by
    intro tasks
    induction tasks with
    | nil => intro s; rfl
    | cons tw rest ih => intro s; exact ih _
  have same := taken tasks s
  rw [← same]
  exact deferEach_suffix env _ _

theorem add_suffix (env : QueueEnv) (s : QueueState) (task : Task) : s.log <:+ (add env s task).1.log :=
  (addCore_suffix env s task).trans (drain_suffix env _ _)

theorem extend_suffix (env : QueueEnv) : ∀ (tasks : List Task) (s : QueueState), s.log <:+ (extend env s tasks).log := by
  intro tasks
  induction tasks with
  | nil => intro s; exact List.suffix_refl _
  | cons task rest ih =>
    intro s
    unfold extend
    split
    · exact ih s
    · have added := add_suffix env s task
      split
      · rename_i s' heq
        rw [heq] at added
        exact added.trans (ih _)
      · rename_i s' heq
        rw [heq] at added
        refine added.trans (List.IsSuffix.trans ?_ (ih _))
        exact settle_suffix env _ _ _

theorem cancel_suffix (env : QueueEnv) (s : QueueState) (key : Key) : s.log <:+ (cancel env s key).1.log := by
  unfold cancel
  split
  · refine List.IsSuffix.trans ?_ (settle_suffix env _ _ _); exact List.suffix_cons _ _
  · split
    · exact List.suffix_refl _
    · exact List.suffix_refl _

theorem sweep_suffix (cfg : QueueConfig) (env : QueueEnv) (now : Time) (late : List (String × Deferral)) :
    ∀ (order : List QueueEntry) (w : Sweep) (s : QueueState), s.log <:+ (sweep cfg env now late order w s).log := by
  intro order
  induction order with
  | nil => intro w s; exact List.suffix_refl _
  | cons e rest ih =>
    intro w s
    unfold sweep
    split
    · split
      · exact deferAll_suffix env _ _
      · exact List.suffix_refl _
    · split
      · exact ih w s
      · rename_i _ found _
        repeat' split
        all_goals first
          | exact ih _ s
          | exact (defer_suffix env (s.dequeue found.task.id) found.task _).trans (ih _ _)
          | (refine List.IsSuffix.trans ?_ (ih _ _); exact List.suffix_cons _ _)

theorem pass_suffix (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState) :
    s.log <:+ (pass cfg env now s).log := by
  unfold pass
  dsimp only
  have closed := deferAll_suffix env s
    (s.queued.filterMap fun e => if e.question.isSome then none else (closed cfg now e.task).map fun why => (e.task, why))
  exact closed.trans (sweep_suffix cfg env now _ _ _ (markReady now (deferClosed cfg env now s)))

theorem countThrottle_suffix (cfg : QueueConfig) (now : Time) (task : Task) (stop : Stop) (s : QueueState) :
    s.log <:+ (countThrottle cfg now task stop s).log := by
  unfold countThrottle
  split
  · dsimp only
    split
    · exact List.suffix_cons _ _
    · exact List.suffix_refl _
  · exact List.suffix_refl _

theorem done_suffix (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState) (id : String)
    (outcome : Outcome) (waitS : Duration) : s.log <:+ (done cfg env now s id outcome waitS).log := by
  unfold done
  split
  · exact List.suffix_refl _
  · dsimp only
    split
    · exact List.suffix_cons _ _
    split
    · refine List.IsSuffix.trans ?_ (settle_suffix env _ _ _); exact List.suffix_cons _ _
    · split
      · refine List.IsSuffix.trans ?_ (List.suffix_cons _ _)
        refine List.IsSuffix.trans ?_ (countThrottle_suffix cfg now _ _ _)
        exact List.suffix_cons _ _
      · refine List.IsSuffix.trans ?_ (settle_suffix env _ _ _)
        refine List.IsSuffix.trans ?_ (countThrottle_suffix cfg now _ _ _)
        exact List.suffix_cons _ _

theorem giveUp_suffix (env : QueueEnv) (s : QueueState) : s.log <:+ (giveUp env s).log := by
  unfold giveUp giveUpList
  exact deferAll_suffix env _ _

theorem wake_suffix (s : QueueState) (key : Key) (question : Nat) : s.log <:+ (wake s key question).log :=
  List.suffix_refl _

/-- info: 'Contraagent.QueueState.Starts.done' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms QueueState.Starts.done

/-- info: 'Contraagent.QueueState.Starts.pass' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms QueueState.Starts.pass

end Contraagent
