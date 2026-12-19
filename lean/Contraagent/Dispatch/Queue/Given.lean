import Contraagent.Dispatch.Queue.Reachable

/-!
# The queue holds and reports only the tasks it is given

A queue whose `follow_up` queues nothing, as the queue of an async flow, holds only the tasks
it was given and those its runner gives as they start, and reports only those. `Given P`
says that every task the queue holds, every task its log tells of, every id it knows and every
key in flight is of a task that `P` accepts, and that no task was refused as a duplicate.
Every function of `Queue.lean` keeps it, when the queue is given only tasks that `P` accepts,
each of an id it does not know and of a key that is not in flight, when `P` accepts the task a
runner gives as a task starts of every task it accepts whose fingerprint is complete only as it
starts, and when no runner returns the stop `duplicate_key`. Each function also keeps the log as it was below what it adds
(`Keeps`): the log only grows at its head.

A task that the queue is given in this way is accepted: the log tells of it as queued
(`Given.add`).
-/

namespace Contraagent

/-- The task an event tells of: its task, or the task of its result. -/
def QueueEvent.task : QueueEvent → Task
  | .queued task => task
  | .duplicateKeyRefused task => task
  | .start task _ _ _ => task
  | .retry task _ _ => task
  | .asked task _ => task
  | .continued task _ _ _ => task
  | .throttle task _ => task
  | .deferred task _ => task
  | .result r _ => r.task
  | .ended r _ => r.task
  | .finished r => r.task

/-- Whether an event tells of a task refused as a duplicate: the refusal, or the result of
such a task. -/
def QueueEvent.refused : QueueEvent → Bool
  | .duplicateKeyRefused _ => true
  | .result r _ => r.stop == Stop.duplicateKey
  | .ended r _ => r.stop == Stop.duplicateKey
  | .finished r => r.stop == Stop.duplicateKey
  | _ => false

/-- The queue's callbacks queue no follow-up, and the task a runner gives as a task starts is
one that `P` accepts when `P` accepts the task and its fingerprint is complete only as it starts:
the queue takes the runner's task only of such a task (`fingerprintAtStart`). -/
structure QueueEnv.Closed (P : Task → Prop) (env : QueueEnv) : Prop where
  followUp : ∀ result, env.followUp result = []
  started : ∀ task, P task → task.fingerprintAtStart = true → P (env.started task)

namespace QueueState

/-- Every task the queue holds, and every task its log tells of, is one that `P` accepts,
and none was refused as a duplicate; every id the queue knows and every key in flight is of a
task that `P` accepts. -/
structure Given (P : Task → Prop) (s : QueueState) : Prop where
  queued : ∀ e ∈ s.queued, P e.task
  running : ∀ e ∈ s.running, P e.task
  settling : ∀ p ∈ s.settling, P p.result.task ∧ p.result.stop ≠ Stop.duplicateKey
  log : ∀ event ∈ s.log, P event.task ∧ event.refused = false
  known : ∀ id ∈ s.known, ∃ task, P task ∧ task.id = id
  inflight : ∀ key ∈ s.inflight, ∃ task, P task ∧ task.key = key

/-- `t` holds what `Given P` says, and its log is that of `s` with events added at its head. -/
def Keeps (P : Task → Prop) (s t : QueueState) : Prop :=
  Given P t ∧ s.log <:+ t.log

theorem Given.mono {P Q : Task → Prop} {s : QueueState} (h : Given P s) (more : ∀ task, P task → Q task) :
    Given Q s :=
  ⟨fun e mem => more _ (h.queued e mem), fun e mem => more _ (h.running e mem),
    fun p mem => ⟨more _ (h.settling p mem).1, (h.settling p mem).2⟩,
    fun event mem => ⟨more _ (h.log event mem).1, (h.log event mem).2⟩,
    fun id mem => (h.known id mem).elim fun task ⟨ok, its⟩ => ⟨task, more _ ok, its⟩,
    fun key mem => (h.inflight key mem).elim fun task ⟨ok, its⟩ => ⟨task, more _ ok, its⟩⟩

theorem Keeps.trans {P : Task → Prop} {s t u : QueueState} (first : Keeps P s t) (second : Keeps P t u) :
    Keeps P s u :=
  ⟨second.1, first.2.trans second.2⟩

/-- A state with the log of `s` keeps it. -/
theorem Keeps.same {P : Task → Prop} {s t : QueueState} (h : Given P t) (log : t.log = s.log) : Keeps P s t :=
  ⟨h, by rw [log]; exact List.suffix_refl _⟩

/-- A state whose tasks are among those of `s`, with the same log, results waiting and ids,
and fewer keys in flight. -/
theorem Given.fewer {P : Task → Prop} {s t : QueueState} (h : Given P s)
    (queued : ∀ e ∈ t.queued, P e.task) (running : ∀ e ∈ t.running, P e.task) (settling : t.settling = s.settling)
    (log : t.log = s.log) (known : t.known = s.known) (inflight : ∀ key ∈ t.inflight, key ∈ s.inflight) :
    Given P t :=
  ⟨queued, running, settling ▸ h.settling, log ▸ h.log, known ▸ h.known,
    fun key mem => h.inflight key (inflight key mem)⟩

theorem Given.report {P : Task → Prop} {s : QueueState} (h : Given P s) (event : QueueEvent) (ok : P event.task)
    (plain : event.refused = false) : Keeps P s (s.report event) := by
  refine ⟨⟨h.queued, h.running, h.settling, ?_, h.known, h.inflight⟩, List.suffix_cons event s.log⟩
  intro other mem
  rcases List.mem_cons.mp mem with rfl | old
  · exact ⟨ok, plain⟩
  · exact h.log other old

theorem Given.push {P : Task → Prop} {s : QueueState} (h : Given P s) (result : TaskResult) (attempt : Nat)
    (ok : P result.task) (plain : result.stop ≠ Stop.duplicateKey) : Given P (s.push result attempt) := by
  refine ⟨h.queued, h.running, ?_, h.log, h.known, h.inflight⟩
  intro p mem
  rcases List.mem_append.mp mem with old | new
  · exact h.settling p old
  · simp only [List.mem_singleton] at new
    rw [new]
    exact ⟨ok, plain⟩

theorem Given.dequeue {P : Task → Prop} {s : QueueState} (h : Given P s) (id : String) : Given P (s.dequeue id) :=
  h.fewer (fun e mem => h.queued e (List.mem_filter.mp mem).1) h.running rfl rfl rfl fun _ mem => mem

theorem stops_differ_skipped : Stop.skipped ≠ Stop.duplicateKey := by decide
theorem stops_differ_deferred : Stop.deferred ≠ Stop.duplicateKey := by decide
theorem stops_differ_cancelled : Stop.cancelled ≠ Stop.duplicateKey := by decide

theorem refused_result (result : TaskResult) (attempt : Nat) (plain : result.stop ≠ Stop.duplicateKey) :
    (QueueEvent.result result attempt).refused = false := by
  simp [QueueEvent.refused, plain]

theorem refused_ended (result : TaskResult) (attempt : Nat) (plain : result.stop ≠ Stop.duplicateKey) :
    (QueueEvent.ended result attempt).refused = false := by
  simp [QueueEvent.refused, plain]

theorem refused_finished (result : TaskResult) (plain : result.stop ≠ Stop.duplicateKey) :
    (QueueEvent.finished result).refused = false := by
  simp [QueueEvent.refused, plain]

/-- A task that starts joins those that run. -/
theorem Given.withRunning {P : Task → Prop} {s : QueueState} (h : Given P s) (entry : QueueEntry) (ok : P entry.task) :
    Given P { s with running := s.running ++ [entry] } := by
  refine h.fewer h.queued ?_ rfl rfl rfl fun _ mem => mem
  intro e mem
  rcases List.mem_append.mp mem with old | new
  · exact h.running e old
  · simp only [List.mem_singleton] at new
    rw [new]
    exact ok

/-- A task waits for its retry, first in the queue. -/
theorem Given.requeue {P : Task → Prop} {s : QueueState} (h : Given P s) (entry : QueueEntry) (ok : P entry.task) :
    Given P { s with queued := entry :: s.queued } := by
  refine h.fewer ?_ h.running rfl rfl rfl fun _ mem => mem
  intro e mem
  rcases List.mem_cons.mp mem with rfl | old
  · exact ok
  · exact h.queued e old

/-- A queued task starts, and what follows keeps it. -/
theorem Given.startThen {P : Task → Prop} {s : QueueState} (h : Given P s) (id : String) (event : QueueEvent)
    (entry : QueueEntry) (ok : P event.task) (plain : event.refused = false) (entryOk : P entry.task)
    (k : QueueState → QueueState) (rest : ∀ t, Given P t → Keeps P t (k t)) :
    Keeps P s (k { (s.dequeue id).report event with running := ((s.dequeue id).report event).running ++ [entry] }) := by
  have reported := (h.dequeue id).report event ok plain
  have running := reported.1.withRunning entry entryOk
  exact (Keeps.same (h.dequeue id) rfl).trans (reported.trans ((Keeps.same running rfl).trans (rest _ running)))

/-! ## Finishing -/

theorem Given.skipStartable {P : Task → Prop} {env : QueueEnv} (closed : env.Closed P) :
    ∀ (ids : List String) (s : QueueState), Given P s → Keeps P s (Contraagent.skipStartable env s ids) := by
  intro ids
  induction ids with
  | nil => intro s h; exact Keeps.same h rfl
  | cons id rest ih =>
    intro s h
    unfold Contraagent.skipStartable
    split
    · exact ih s h
    · rename_i e found
      have mem := List.mem_of_find?_eq_some found
      split
      · dsimp only
        split
        · rename_i ready _
          have next : Given P ((s.dequeue id).push (TaskResult.skipped (env.started e.task)) 0) :=
            (h.dequeue id).push _ 0 (closed.started _ (h.queued e mem) (of_decide_eq_true ready.1))
              stops_differ_skipped
          exact (Keeps.same next rfl).trans (ih _ next)
        · have next : Given P { s with queued := s.queued.map fun q => if q.task.id == id then { q with asked := true } else q } := by
            refine h.fewer ?_ h.running rfl rfl rfl fun _ mem => mem
            intro q held
            obtain ⟨old, was, rfl⟩ := List.mem_map.mp held
            split
            · exact h.queued old was
            · exact h.queued old was
          exact (Keeps.same next rfl).trans (ih _ next)
      · exact ih s h

/-- A task of an id the queue does not know and of a key that is not in flight is accepted:
the log tells of it as queued. -/
theorem Given.addCore {P : Task → Prop} {env : QueueEnv} (closed : env.Closed P) {s : QueueState} (h : Given P s)
    (task : Task) (ok : P task) (newId : task.id ∉ s.known) (newKey : task.key ∉ s.inflight) :
    (Contraagent.addCore env s task).2 = true ∧ Keeps P s (Contraagent.addCore env s task).1
      ∧ QueueEvent.queued task ∈ (Contraagent.addCore env s task).1.log := by
  have hk : s.known.contains task.id = false := by simpa using newId
  have hi : s.inflight.contains task.key = false := by simpa using newKey
  let base : QueueState :=
    ({ s with known := task.id :: s.known, nextSeq := s.nextSeq + 1, inflight := task.key :: s.inflight } :
      QueueState).report (.queued task)
  have given : Given P base := by
    refine ⟨h.queued, h.running, h.settling, ?_, ?_, ?_⟩
    · intro event mem
      rcases List.mem_cons.mp mem with rfl | old
      · exact ⟨ok, rfl⟩
      · exact h.log event old
    · intro id mem
      rcases List.mem_cons.mp mem with rfl | old
      · exact ⟨task, ok, rfl⟩
      · exact h.known id old
    · intro key mem
      rcases List.mem_cons.mp mem with rfl | old
      · exact ⟨task, ok, rfl⟩
      · exact h.inflight key old
  have grew : s.log <:+ base.log := List.suffix_cons _ _
  have told : QueueEvent.queued task ∈ base.log := List.mem_cons_self
  unfold Contraagent.addCore
  simp only [hk, hi, Bool.false_eq_true, ↓reduceIte]
  split
  · refine ⟨rfl, ⟨given.push _ 0 ok stops_differ_skipped, grew⟩, told⟩
  · have queued : Given P { base with queued := base.queued ++ [{ task := task, seq := s.nextSeq }] } := by
      refine given.fewer ?_ given.running rfl rfl rfl fun _ mem => mem
      intro e mem
      rcases List.mem_append.mp mem with old | new
      · exact given.queued e old
      · simp only [List.mem_singleton] at new
        rw [new]
        exact ok
    have after := Given.skipStartable closed [task.id] _ queued
    exact ⟨rfl, ⟨after.1, grew.trans after.2⟩, after.2.subset told⟩

theorem Given.markDone {P : Task → Prop} {s : QueueState} (h : Given P s) (result : TaskResult) :
    Given P (Contraagent.markDone s result) := by
  unfold Contraagent.markDone
  split
  · exact h
  · exact h.fewer h.queued h.running rfl rfl rfl fun _ mem => (List.mem_filter.mp mem).1

theorem Given.reportEnd {P : Task → Prop} {s : QueueState} (h : Given P s) (p : Settling) (ok : P p.result.task)
    (plain : p.result.stop ≠ Stop.duplicateKey) : Keeps P s (Contraagent.reportEnd s p) := by
  have unrefused : ∀ attempt, (QueueEvent.ended p.result attempt).refused = false := fun _ => by
    simpa [QueueEvent.refused] using plain
  have fin : (QueueEvent.finished p.result).refused = false := by simpa [QueueEvent.refused] using plain
  unfold Contraagent.reportEnd
  dsimp only
  split
  · exact h.report (.finished p.result) ok fin
  · have ended := h.report (.ended p.result p.attempt) ok (unrefused p.attempt)
    exact ended.trans (ended.1.report (.finished p.result) ok fin)

theorem Given.finishOne {P : Task → Prop} {env : QueueEnv} (closed : env.Closed P) {s : QueueState} (h : Given P s)
    (p : Settling) (ok : P p.result.task) (plain : p.result.stop ≠ Stop.duplicateKey) :
    Keeps P s (Contraagent.finishOne env s p) := by
  have ended := (h.markDone p.result).reportEnd p ok plain
  have marked : (Contraagent.markDone s p.result).log = s.log := by
    unfold Contraagent.markDone
    split <;> rfl
  have first : Keeps P s (Contraagent.reportEnd (Contraagent.markDone s p.result) p) :=
    (Keeps.same (h.markDone p.result) marked).trans ended
  unfold Contraagent.finishOne
  dsimp only
  rw [closed.followUp p.result]
  have none : Contraagent.extendCore env (Contraagent.reportEnd (Contraagent.markDone s p.result) p) []
      = Contraagent.reportEnd (Contraagent.markDone s p.result) p := rfl
  rw [none]
  split
  · exact first
  · exact first.trans (Given.skipStartable closed _ _ first.1)

theorem Given.drain {P : Task → Prop} {env : QueueEnv} (closed : env.Closed P) :
    ∀ (fuel : Nat) (s : QueueState), Given P s → Keeps P s (Contraagent.drain env fuel s) := by
  intro fuel
  induction fuel with
  | zero => intro s h; exact Keeps.same h rfl
  | succ fuel ih =>
    intro s h
    unfold Contraagent.drain
    split
    · exact Keeps.same h rfl
    · rename_i p rest heq
      have head := h.settling p (by rw [heq]; exact List.mem_cons_self)
      have taken : Given P { s with settling := rest } :=
        ⟨h.queued, h.running, fun q mem => h.settling q (by rw [heq]; exact List.mem_cons_of_mem _ mem), h.log,
          h.known, h.inflight⟩
      have first := taken.finishOne closed p head.1 head.2
      exact ⟨(ih _ first.1).1, first.2.trans (ih _ first.1).2⟩

theorem Given.settle {P : Task → Prop} {env : QueueEnv} (closed : env.Closed P) {s : QueueState} (h : Given P s)
    (result : TaskResult) (attempt : Nat) (ok : P result.task) (plain : result.stop ≠ Stop.duplicateKey) :
    Keeps P s (Contraagent.settle env s result attempt) := by
  have pushed := h.push result attempt ok plain
  exact (Keeps.same pushed rfl).trans (Given.drain closed _ _ pushed)

theorem Given.defer {P : Task → Prop} {env : QueueEnv} (closed : env.Closed P) {s : QueueState} (h : Given P s)
    (task : Task) (why : Deferral) (ok : P task) : Keeps P s (Contraagent.defer env s task why) := by
  unfold Contraagent.defer
  have reported := h.report (.deferred task (some why.cause)) ok rfl
  exact reported.trans (reported.1.settle closed _ 0 ok stops_differ_deferred)

theorem Given.deferEach {P : Task → Prop} {env : QueueEnv} (closed : env.Closed P) :
    ∀ (tasks : List (Task × Deferral)) (s : QueueState), Given P s → (∀ tw ∈ tasks, P tw.1) →
      Keeps P s (Contraagent.deferEach env s tasks) := by
  intro tasks
  induction tasks with
  | nil => intro s h _; exact Keeps.same h rfl
  | cons tw rest ih =>
    intro s h ok
    unfold Contraagent.deferEach
    have first := h.defer closed tw.1 tw.2 (ok tw List.mem_cons_self)
    exact first.trans (ih _ first.1 fun other mem => ok other (List.mem_cons_of_mem _ mem))

theorem Given.dequeueEach {P : Task → Prop} :
    ∀ (tasks : List (Task × Deferral)) (s : QueueState), Given P s →
      Given P (tasks.foldl (fun s tw => s.dequeue tw.1.id) s) ∧ (tasks.foldl (fun s tw => s.dequeue tw.1.id) s).log = s.log := by
  intro tasks
  induction tasks with
  | nil => intro s h; exact ⟨h, rfl⟩
  | cons tw rest ih =>
    intro s h
    exact ih _ (h.dequeue tw.1.id)

theorem Given.deferAll {P : Task → Prop} {env : QueueEnv} (closed : env.Closed P) {s : QueueState} (h : Given P s)
    (tasks : List (Task × Deferral)) (ok : ∀ tw ∈ tasks, P tw.1) : Keeps P s (Contraagent.deferAll env s tasks) := by
  unfold Contraagent.deferAll
  obtain ⟨taken, log⟩ := Given.dequeueEach tasks s h
  exact (Keeps.same taken log).trans (Given.deferEach closed tasks _ taken ok)

/-- The tasks a selection of the queue's entries makes are of those entries. -/
theorem Given.selected {P : Task → Prop} {s : QueueState} (h : Given P s) (f : QueueEntry → Option (Task × Deferral))
    (hf : ∀ e tw, f e = some tw → tw.1 = e.task) : ∀ tw ∈ s.queued.filterMap f, P tw.1 := by
  intro tw mem
  obtain ⟨e, held, eq⟩ := List.mem_filterMap.mp mem
  rw [hf e tw eq]
  exact h.queued e held

/-! ## What the queue is told -/

/-- A task of an id the queue does not know and of a key that is not in flight is accepted,
and the log tells of it as queued. -/
theorem Given.add {P : Task → Prop} {env : QueueEnv} (closed : env.Closed P) {s : QueueState} (h : Given P s)
    (task : Task) (ok : P task) (newId : task.id ∉ s.known) (newKey : task.key ∉ s.inflight) :
    (Contraagent.add env s task).2 = true ∧ Keeps P s (Contraagent.add env s task).1
      ∧ QueueEvent.queued task ∈ (Contraagent.add env s task).1.log := by
  have parts : Contraagent.add env s task
      = (Contraagent.drain env env.fuel (Contraagent.addCore env s task).1, (Contraagent.addCore env s task).2) := rfl
  obtain ⟨accepted, core, told⟩ := h.addCore closed task ok newId newKey
  have drained := Given.drain closed env.fuel _ core.1
  rw [parts]
  exact ⟨accepted, core.trans drained, drained.2.subset told⟩

theorem Given.cancel {P : Task → Prop} {env : QueueEnv} (closed : env.Closed P) {s : QueueState} (h : Given P s)
    (key : Key) : Keeps P s (Contraagent.cancel env s key).1 := by
  unfold Contraagent.cancel
  split
  · rename_i e found
    have mem : e ∈ s.queued := List.mem_of_find?_eq_some found
    have ok := h.queued e mem
    have reported := (h.dequeue e.task.id).report
      (.result (TaskResult.cancelled e.task) e.attemptOn) ok
      (refused_result _ _ stops_differ_cancelled)
    exact (Keeps.same (h.dequeue e.task.id) rfl).trans
      (reported.trans (reported.1.settle closed _ e.attempt ok stops_differ_cancelled))
  · split
    · refine Keeps.same (h.fewer h.queued ?_ rfl rfl rfl fun _ mem => mem) rfl
      intro r mem
      obtain ⟨old, was, rfl⟩ := List.mem_map.mp mem
      split
      · exact h.running old was
      · exact h.running old was
    · exact Keeps.same h rfl

/-! ## A pass -/

theorem Given.markReady {P : Task → Prop} {s : QueueState} (h : Given P s) (now : Time) :
    Keeps P s (Contraagent.markReady now s) := by
  refine Keeps.same (h.fewer ?_ h.running rfl rfl rfl fun _ mem => mem) rfl
  intro q mem
  obtain ⟨old, was, rfl⟩ := List.mem_map.mp mem
  split
  · exact h.queued old was
  · exact h.queued old was

theorem Given.deferClosed {P : Task → Prop} {env : QueueEnv} (closed : env.Closed P) {s : QueueState} (h : Given P s)
    (cfg : QueueConfig) (now : Time) : Keeps P s (Contraagent.deferClosed cfg env now s) := by
  unfold Contraagent.deferClosed
  refine h.deferAll closed _ (h.selected _ ?_)
  intro e tw eq
  split at eq
  · simp at eq
  · simp at eq
    obtain ⟨why, _, rfl⟩ := eq
    rfl

theorem Given.sweep {P : Task → Prop} {env : QueueEnv} (closed : env.Closed P) (cfg : QueueConfig) (now : Time)
    (late : List (String × Deferral)) :
    ∀ (order : List QueueEntry) (w : Sweep) (s : QueueState), Given P s →
      Keeps P s (Contraagent.sweep cfg env now late order w s) := by
  intro order
  induction order with
  | nil => intro w s h; exact Keeps.same h rfl
  | cons e rest ih =>
    intro w s h
    unfold Contraagent.sweep
    split
    · split
      · dsimp only
        refine h.deferAll closed _ (h.selected _ ?_)
        intro q tw eq
        split at eq
        · simp at eq
          obtain ⟨why, _, rfl⟩ := eq
          rfl
        · simp at eq
      · exact Keeps.same h rfl
    · split
      · exact ih w s h
      · rename_i _ found isFound
        have mem : found ∈ s.queued := List.mem_of_find?_eq_some isFound
        have ok := h.queued found mem
        repeat' split
        all_goals first
          | exact ih _ s h
          | exact (Keeps.same (h.dequeue found.task.id) rfl).trans
              (((h.dequeue found.task.id).defer closed found.task _ ok).trans
                (ih _ _ ((h.dequeue found.task.id).defer closed found.task _ ok).1))
          | (refine Given.startThen (k := fun t => Contraagent.sweep cfg env now late rest _ t) h found.task.id _ _
                ?_ ?_ ?_ fun t g => ih _ t g
             all_goals first
               | exact closed.started _ ok (by assumption)
               | exact closed.started _ ok (‹_ ∧ _›).1
               | exact ok
               | rfl)

theorem Given.pass {P : Task → Prop} {env : QueueEnv} (closed : env.Closed P) {s : QueueState} (h : Given P s)
    (cfg : QueueConfig) (now : Time) : Keeps P s (Contraagent.pass cfg env now s) := by
  unfold Contraagent.pass
  dsimp only
  have deferred := h.deferClosed closed cfg now
  have marked := deferred.1.markReady now
  exact deferred.trans (marked.trans (Given.sweep closed cfg now _ _ _ _ marked.1))

/-! ## A task ends -/

theorem Given.countThrottle {P : Task → Prop} {s : QueueState} (h : Given P s) (cfg : QueueConfig) (now : Time)
    (task : Task) (stop : Stop) (ok : P task) : Keeps P s (Contraagent.countThrottle cfg now task stop s) := by
  unfold Contraagent.countThrottle
  split
  · dsimp only
    have counted : Given P { s with consecThrottled := s.consecThrottled + 1 } :=
      h.fewer h.queued h.running rfl rfl rfl fun _ mem => mem
    split
    · have slowed : Given P { s with consecThrottled := s.consecThrottled + 1, throttledUntil := some (now + cfg.throttleS) } :=
        h.fewer h.queued h.running rfl rfl rfl fun _ mem => mem
      exact (Keeps.same slowed rfl).trans (slowed.report _ ok rfl)
    · exact Keeps.same counted rfl
  · exact Keeps.same (h.fewer h.queued h.running rfl rfl rfl fun _ mem => mem) rfl

/-- A task's end keeps it, when its runner does not return `duplicate_key`. -/
theorem Given.done {P : Task → Prop} {env : QueueEnv} (closed : env.Closed P) {s : QueueState} (h : Given P s)
    (cfg : QueueConfig) (now : Time) (id : String) (outcome : Outcome) (waitS : Duration)
    (own : outcome.stop ≠ Stop.duplicateKey) : Keeps P s (Contraagent.done cfg env now s id outcome waitS) := by
  unfold Contraagent.done
  split
  · exact Keeps.same h rfl
  · rename_i _ e found
    have mem : e ∈ s.running := List.mem_of_find?_eq_some found
    have ok := h.running e mem
    have out : Given P { s with running := s.running.filter (·.task.id != id) } :=
      h.fewer h.queued (fun r held => h.running r (List.mem_filter.mp held).1) rfl rfl rfl fun _ mem => mem
    dsimp only
    generalize hr : ({
        task := e.task, ok := outcome.ok && outcome.stop != Stop.asked,
        stop := if outcome.stop == Stop.asked then Stop.cancelled else outcome.stop, cause := outcome.cause,
        retryable := outcome.retryable } : TaskResult) = result
    have its : P result.task := by rw [← hr]; exact ok
    have plain : result.stop ≠ Stop.duplicateKey := by
      rw [← hr]
      dsimp only
      split
      · exact stops_differ_cancelled
      · exact own
    split
    · have reported := out.report (.asked e.task outcome.question) ok rfl
      exact (Keeps.same out rfl).trans (reported.trans (Keeps.same (reported.1.requeue _ ok) rfl))
    split
    · have reported := out.report (.deferred e.task outcome.cause) ok rfl
      exact (Keeps.same out rfl).trans (reported.trans (reported.1.settle closed _ _ its plain))
    · have reported := out.report (.result result e.attempt) its (refused_result _ _ plain)
      have counted := reported.1.countThrottle cfg now e.task outcome.stop ok
      split
      · have retried := counted.1.report (.retry e.task outcome.stop waitS) ok rfl
        exact (Keeps.same out rfl).trans (reported.trans (counted.trans (retried.trans
          (Keeps.same (retried.1.requeue _ ok) rfl))))
      · exact (Keeps.same out rfl).trans (reported.trans (counted.trans (counted.1.settle closed _ _ its plain)))

theorem Given.giveUp {P : Task → Prop} {env : QueueEnv} (closed : env.Closed P) {s : QueueState} (h : Given P s) :
    Keeps P s (Contraagent.giveUp env s) := by
  unfold Contraagent.giveUp Contraagent.giveUpList
  dsimp only
  refine h.deferAll closed _ (h.selected _ ?_)
  intro e tw eq
  split at eq
  · cases eq
  · obtain ⟨why, _, rfl⟩ := Option.map_eq_some_iff.mp eq
    rfl

/-- An answer that reaches queued tasks keeps it: it changes no task. -/
theorem Given.wake {P : Task → Prop} {s : QueueState} (h : Given P s) (key : Key) (question : Nat) :
    Keeps P s (Contraagent.wake s key question) := by
  refine Keeps.same (h.fewer ?_ h.running rfl rfl rfl fun _ mem => mem) rfl
  intro q mem
  obtain ⟨old, was, rfl⟩ := List.mem_map.mp mem
  split
  · exact h.queued old was
  · exact h.queued old was

/-- An empty queue holds and reports nothing. -/
theorem given_empty (P : Task → Prop) : Given P {} := by
  constructor <;> intro _ mem <;> cases mem

end QueueState

/-- info: 'Contraagent.QueueState.Given.done' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms QueueState.Given.done

end Contraagent
