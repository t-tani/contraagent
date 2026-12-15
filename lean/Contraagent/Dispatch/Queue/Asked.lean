import Contraagent.Dispatch.Queue.Entries
import Contraagent.Dispatch.Queue.Idle
import Contraagent.Dispatch.Queue.After
import Contraagent.Dispatch.Queue.Capacity

/-!
# A task that waits for an answer

Of the description of the work queue: a task whose run ended with the stop `asked` waits,
queued, for the answer to its question (`QueueEntry.question`), and goes on with its attempt
once an answer reached it (`QueueEntry.answered`, `wake`).

A pass starts no task that waits (`startable`), so every running task whose attempt asked a
question has its answer (`Reachable.running_answered`). A task that waits for an answer waits
for no retry, and the tasks it comes after are done: it ran, and a task that runs had them done
(`Reachable.waiting_ready`). So once its answer came, a pass may start it at any time
(`Reachable.startable_of_answered`).

The marks of the tasks the queue holds (`QueueState.marks`: a task's key, the question its
attempt waits for the answer to, and whether that answer came) change in two ways only. A run
that ends `asked` adds one, of a queued task that waits (`marks_done_asked`); an answer marks
the answer come (`marks_wake`). Every other function keeps only marks of tasks that had them
(`marks_pass`, `marks_add`, `marks_extend`, `marks_cancel`, `marks_giveUp`, `marks_done`). A pass
starts only tasks it held queued and that waited for no answer, or tasks new to the queue
(`pass_started`). When the loop waits for answers (`afterPass` says `answers`), nothing runs, and
every queued task waits for an answer, or for a task it comes after, or only what the tasks whose
attempt goes on hold keeps it from beginning an attempt (`heldByWaiting`), or the starvation guard
holds it back for such a task (`guardedByWaiting`); or every queued task's attempt goes on, or is
so held. The loop never stops while a task is queued (`afterPass_answers`, `afterPass_stop`). While
it waits for answers, no task could begin an attempt now (`waitsForAnswers_held`). The give-up
defers no task that only the tasks whose attempt goes on keep back (`giveUpList_spares`). A task held back only by what the tasks whose attempt goes on hold has,
with nothing running, what it needs free of the running tasks (`free_of_none_running`).
-/

namespace Contraagent

/-- The mark of a task whose attempt asked a question: its key, the number of the question, and
whether an answer to it reached the task. A task whose attempt asked nothing has none. -/
def QueueEntry.mark (e : QueueEntry) : Option (Key × Nat × Bool) :=
  e.question.map fun n => (e.task.key, n, e.answered)

/-- A mark, once an answer to question `question` of the task of `key` came: marked answered
when it is of that key and that question. -/
def answerMark (key : Key) (question : Nat) (m : Key × Nat × Bool) : Key × Nat × Bool :=
  if m.1 = key ∧ m.2.1 = question then (m.1, m.2.1, true) else m

namespace QueueState

/-- The marks of the tasks the queue holds, queued and running. -/
def marks (s : QueueState) : List (Key × Nat × Bool) :=
  (s.queued ++ s.running).filterMap QueueEntry.mark

/-- Of a queued task of a later state, that it is the queued task `old` as far as its answer
goes: the same task, question, answer and retry wait. -/
def SameWait (old e : QueueEntry) : Prop :=
  old.task = e.task ∧ old.question = e.question ∧ old.answered = e.answered ∧ old.notBefore = e.notBefore

/-- Of a running task of a later state, that it is the running task `old` as far as its answer
goes: the same task, question and answer. -/
def SameRun (old e : QueueEntry) : Prop :=
  old.task = e.task ∧ old.question = e.question ∧ old.answered = e.answered

/-- Where a queued task of a later state comes from, in `s`: a queued task of `s`, as far as its
answer goes, or a task new to the queue, which waits for no answer. -/
def CameWaiting (s : QueueState) (e : QueueEntry) : Prop :=
  (∃ old ∈ s.queued, SameWait old e) ∨ (e.question = none ∧ e.task.id ∉ s.known)

/-- Of a running task of `t`, that a pass started it from `s`: from a queued task of `s` of the
same id, key and dependencies that waited for no answer, with its question and its answer; or
from a task new to the queue, which waits for no answer. Its dependencies are done in `t`. -/
def StartedFrom (s t : QueueState) (e : QueueEntry) : Prop :=
  ((∃ old ∈ s.queued, old.task.id = e.task.id ∧ old.task.key = e.task.key ∧ old.task.after = e.task.after
      ∧ old.waits = false ∧ old.question = e.question ∧ old.answered = e.answered)
    ∨ (e.question = none ∧ e.task.id ∉ s.known))
  ∧ ∀ key ∈ e.task.after, key ∈ t.doneKeys

/-- What a function of the queue other than `done` and `wake` keeps from `s` to `t`, as far as
answers go: where each queued and each running task of `t` comes from, the ids `s` knew and the
keys it held as done. -/
structure Kept (s t : QueueState) : Prop where
  queued : ∀ e ∈ t.queued, CameWaiting s e
  running : ∀ e ∈ t.running, (∃ old ∈ s.running, SameRun old e) ∨ StartedFrom s t e
  known : ∀ id ∈ s.known, id ∈ t.known
  done : ∀ key ∈ s.doneKeys, key ∈ t.doneKeys

theorem CameWaiting.earlier {s t : QueueState} (first : Kept s t) {e : QueueEntry} (h : CameWaiting t e) :
    CameWaiting s e := by
  rcases h with ⟨old, held, t2, q2, a2, n2⟩ | ⟨none_, fresh⟩
  · rcases first.queued old held with ⟨older, was, t1, q1, a1, n1⟩ | ⟨oq, ofresh⟩
    · exact .inl ⟨older, was, t1.trans t2, q1.trans q2, a1.trans a2, n1.trans n2⟩
    · exact .inr ⟨by rw [← q2]; exact oq, by rw [← t2]; exact ofresh⟩
  · exact .inr ⟨none_, fun known => fresh (first.known _ known)⟩

theorem StartedFrom.earlier {s t u : QueueState} (first : Kept s t) {e : QueueEntry} (h : StartedFrom t u e) :
    StartedFrom s u e := by
  obtain ⟨came, deps⟩ := h
  refine ⟨?_, deps⟩
  rcases came with ⟨old, held, id, key, after, waits, q, a⟩ | ⟨none_, fresh⟩
  · rcases first.queued old held with ⟨older, was, t1, q1, a1, _⟩ | ⟨oq, ofresh⟩
    · refine .inl ⟨older, was, by rw [t1, id], by rw [t1, key], by rw [t1, after], ?_, q1.trans q, a1.trans a⟩
      unfold QueueEntry.waits at waits ⊢
      rw [q1, a1]
      exact waits
    · exact .inr ⟨by rw [← q]; exact oq, by rw [← id]; exact ofresh⟩
  · exact .inr ⟨none_, fun known => fresh (first.known _ known)⟩

/-- A task started from `s`, that runs on as it was while more keys are done. -/
theorem StartedFrom.later {s t u : QueueState} {old e : QueueEntry} (h : StartedFrom s t old) (same : SameRun old e)
    (grew : ∀ key ∈ t.doneKeys, key ∈ u.doneKeys) : StartedFrom s u e := by
  obtain ⟨task, question, answered⟩ := same
  unfold StartedFrom
  rw [← task, ← question, ← answered]
  exact ⟨h.1, fun key mem => grew key (h.2 key mem)⟩

theorem Kept.refl (s : QueueState) : Kept s s :=
  ⟨fun e mem => .inl ⟨e, mem, rfl, rfl, rfl, rfl⟩, fun e mem => .inl ⟨e, mem, rfl, rfl, rfl⟩,
    fun _ mem => mem, fun _ mem => mem⟩

theorem Kept.trans {s t u : QueueState} (first : Kept s t) (second : Kept t u) : Kept s u := by
  refine ⟨fun e mem => (second.queued e mem).earlier first, fun e mem => ?_,
    fun id mem => second.known id (first.known id mem), fun key mem => second.done key (first.done key mem)⟩
  rcases second.running e mem with ⟨old, held, t2, q2, a2⟩ | started
  · rcases first.running old held with ⟨older, was, t1, q1, a1⟩ | started
    · exact .inl ⟨older, was, t1.trans t2, q1.trans q2, a1.trans a2⟩
    · exact .inr (started.later ⟨t2, q2, a2⟩ second.done)
  · exact .inr (started.earlier first)

/-- A state whose queued and running tasks are those of `s`, as far as answers go, and that
knows what `s` knew and holds as done what `s` held. -/
theorem Kept.keep {s t : QueueState} (queued : ∀ e ∈ t.queued, ∃ old ∈ s.queued, SameWait old e)
    (running : ∀ e ∈ t.running, ∃ old ∈ s.running, SameRun old e) (known : ∀ id ∈ s.known, id ∈ t.known)
    (done : ∀ key ∈ s.doneKeys, key ∈ t.doneKeys) : Kept s t :=
  ⟨fun e mem => .inl (queued e mem), fun e mem => .inl (running e mem), known, done⟩

/-- A state with the tasks, the ids and the keys done of `s`. -/
theorem Kept.same {s t : QueueState} (queued : t.queued = s.queued) (running : t.running = s.running)
    (known : t.known = s.known) (done : t.doneKeys = s.doneKeys) : Kept s t :=
  Kept.keep (fun e mem => ⟨e, by rw [← queued]; exact mem, rfl, rfl, rfl, rfl⟩)
    (fun e mem => ⟨e, by rw [← running]; exact mem, rfl, rfl, rfl⟩)
    (fun _ mem => by rw [known]; exact mem) (fun _ mem => by rw [done]; exact mem)

theorem Kept.report (s : QueueState) (event : QueueEvent) : Kept s (s.report event) :=
  Kept.same rfl rfl rfl rfl

theorem Kept.push (s : QueueState) (result : TaskResult) (attempt : Nat) : Kept s (s.push result attempt) :=
  Kept.same rfl rfl rfl rfl

theorem Kept.dequeue (s : QueueState) (id : String) : Kept s (s.dequeue id) :=
  Kept.keep (fun e mem => ⟨e, (List.mem_filter.mp mem).1, rfl, rfl, rfl, rfl⟩)
    (fun e mem => ⟨e, mem, rfl, rfl, rfl⟩) (fun _ mem => mem) (fun _ mem => mem)

/-- A change of the queued tasks that keeps each, as far as answers go. -/
theorem Kept.mapQueued (s : QueueState) (f : QueueEntry → QueueEntry) (same : ∀ e, SameWait e (f e)) :
    Kept s { s with queued := s.queued.map f } := by
  refine Kept.keep (fun e mem => ?_) (fun e mem => ⟨e, mem, rfl, rfl, rfl⟩) (fun _ mem => mem) (fun _ mem => mem)
  obtain ⟨old, held, rfl⟩ := List.mem_map.mp mem
  exact ⟨old, held, same old⟩

/-! ## Finishing -/

theorem Kept.skipStartable (env : QueueEnv) :
    ∀ (ids : List String) (s : QueueState), Kept s (Contraagent.skipStartable env s ids) := by
  intro ids
  induction ids with
  | nil => intro s; exact Kept.refl s
  | cons id rest ih =>
    intro s
    unfold Contraagent.skipStartable
    split
    · exact ih s
    · split
      · dsimp only
        split
        · exact ((Kept.dequeue s id).trans (Kept.push _ _ _)).trans (ih _)
        · exact (Kept.mapQueued s _ fun q => by split <;> exact ⟨rfl, rfl, rfl, rfl⟩).trans (ih _)
      · exact ih s

theorem Kept.addCore (env : QueueEnv) (s : QueueState) (task : Task) : Kept s (Contraagent.addCore env s task).1 := by
  unfold Contraagent.addCore
  split
  · exact Kept.refl s
  · rename_i unknown
    have fresh : task.id ∉ s.known := by simpa using unknown
    dsimp only
    split
    · exact Kept.keep (fun e mem => ⟨e, mem, rfl, rfl, rfl, rfl⟩) (fun e mem => ⟨e, mem, rfl, rfl, rfl⟩)
        (fun _ mem => List.mem_cons_of_mem _ mem) (fun _ mem => mem)
    · split
      · exact Kept.keep (fun e mem => ⟨e, mem, rfl, rfl, rfl, rfl⟩) (fun e mem => ⟨e, mem, rfl, rfl, rfl⟩)
          (fun _ mem => List.mem_cons_of_mem _ mem) (fun _ mem => mem)
      · refine Kept.trans ?_ (Kept.skipStartable env _ _)
        refine ⟨fun e mem => ?_, fun e mem => .inl ⟨e, mem, rfl, rfl, rfl⟩,
          fun _ mem => List.mem_cons_of_mem _ mem, fun _ mem => mem⟩
        rcases List.mem_append.mp mem with old | new
        · exact .inl ⟨e, old, rfl, rfl, rfl, rfl⟩
        · simp only [List.mem_singleton] at new
          subst new
          exact .inr ⟨rfl, fresh⟩

theorem Kept.extendCore (env : QueueEnv) :
    ∀ (tasks : List Task) (s : QueueState), Kept s (Contraagent.extendCore env s tasks) := by
  intro tasks
  induction tasks with
  | nil => intro s; exact Kept.refl s
  | cons task rest ih =>
    intro s
    unfold Contraagent.extendCore
    split
    · exact ih s
    · split
      · rename_i s' heq
        have one := Kept.addCore env s task
        rw [heq] at one
        exact one.trans (ih s')
      · rename_i s' heq
        have one := Kept.addCore env s task
        rw [heq] at one
        exact (one.trans (Kept.push _ _ _)).trans (ih _)

theorem Kept.markDone (s : QueueState) (result : TaskResult) : Kept s (Contraagent.markDone s result) := by
  unfold Contraagent.markDone
  split
  · exact Kept.refl s
  · refine Kept.keep (fun e mem => ⟨e, mem, rfl, rfl, rfl, rfl⟩) (fun e mem => ⟨e, mem, rfl, rfl, rfl⟩)
      (fun _ mem => mem) (fun key mem => ?_)
    dsimp only
    split
    · exact mem
    · exact List.mem_cons_of_mem _ mem

theorem Kept.reportEnd (s : QueueState) (p : Settling) : Kept s (Contraagent.reportEnd s p) := by
  unfold Contraagent.reportEnd
  dsimp only
  split
  · exact Kept.report _ _
  · exact (Kept.report _ _).trans (Kept.report _ _)

theorem Kept.finishOne (env : QueueEnv) (s : QueueState) (p : Settling) :
    Kept s (Contraagent.finishOne env s p) := by
  have first := ((Kept.markDone s p.result).trans (Kept.reportEnd _ p)).trans
    (Kept.extendCore env (env.followUp p.result) _)
  unfold Contraagent.finishOne
  dsimp only
  split
  · exact first
  · exact first.trans (Kept.skipStartable env _ _)

theorem Kept.drain (env : QueueEnv) : ∀ (fuel : Nat) (s : QueueState), Kept s (Contraagent.drain env fuel s) := by
  intro fuel
  induction fuel with
  | zero => intro s; exact Kept.refl s
  | succ fuel ih =>
    intro s
    unfold Contraagent.drain
    split
    · exact Kept.refl s
    · rename_i p rest _
      exact ((Kept.same (s := s) (t := { s with settling := rest }) rfl rfl rfl rfl).trans
        (Kept.finishOne env _ p)).trans (ih _)

theorem Kept.settle (env : QueueEnv) (s : QueueState) (result : TaskResult) (attempt : Nat) :
    Kept s (Contraagent.settle env s result attempt) :=
  (Kept.push s result attempt).trans (Kept.drain env _ _)

theorem Kept.defer (env : QueueEnv) (s : QueueState) (task : Task) (why : Deferral) :
    Kept s (Contraagent.defer env s task why) :=
  (Kept.report _ _).trans (Kept.settle env _ _ _)

theorem Kept.deferEach (env : QueueEnv) :
    ∀ (tasks : List (Task × Deferral)) (s : QueueState), Kept s (Contraagent.deferEach env s tasks) := by
  intro tasks
  induction tasks with
  | nil => intro s; exact Kept.refl s
  | cons tw rest ih =>
    intro s
    unfold Contraagent.deferEach
    exact (Kept.defer env s tw.1 tw.2).trans (ih _)

theorem Kept.dequeueEach :
    ∀ (tasks : List (Task × Deferral)) (s : QueueState), Kept s (tasks.foldl (fun s tw => s.dequeue tw.1.id) s) := by
  intro tasks
  induction tasks with
  | nil => intro s; exact Kept.refl s
  | cons tw rest ih => intro s; exact (Kept.dequeue s tw.1.id).trans (ih _)

theorem Kept.deferAll (env : QueueEnv) (s : QueueState) (tasks : List (Task × Deferral)) :
    Kept s (Contraagent.deferAll env s tasks) :=
  (Kept.dequeueEach tasks s).trans (Kept.deferEach env tasks _)

/-! ## What the queue is told -/

theorem Kept.add (env : QueueEnv) (s : QueueState) (task : Task) : Kept s (Contraagent.add env s task).1 :=
  (Kept.addCore env s task).trans (Kept.drain env _ _)

theorem Kept.extend (env : QueueEnv) :
    ∀ (tasks : List Task) (s : QueueState), Kept s (Contraagent.extend env s tasks) := by
  intro tasks
  induction tasks with
  | nil => intro s; exact Kept.refl s
  | cons task rest ih =>
    intro s
    unfold Contraagent.extend
    split
    · exact ih s
    · split
      · rename_i s' heq
        have one := Kept.add env s task
        rw [heq] at one
        exact one.trans (ih s')
      · rename_i s' heq
        have one := Kept.add env s task
        rw [heq] at one
        exact (one.trans (Kept.settle env _ _ _)).trans (ih _)

theorem Kept.cancel (env : QueueEnv) (s : QueueState) (key : Key) : Kept s (Contraagent.cancel env s key).1 := by
  unfold Contraagent.cancel
  split
  · exact ((Kept.dequeue s _).trans (Kept.report _ _)).trans (Kept.settle env _ _ _)
  · split
    · refine Kept.keep (fun e mem => ⟨e, mem, rfl, rfl, rfl, rfl⟩) (fun r mem => ?_) (fun _ mem => mem)
        (fun _ mem => mem)
      obtain ⟨old, held, rfl⟩ := List.mem_map.mp mem
      exact ⟨old, held, by split <;> exact ⟨rfl, rfl, rfl⟩⟩
    · exact Kept.refl s

/-! ## A pass -/

theorem Kept.markReady (now : Time) (s : QueueState) : Kept s (Contraagent.markReady now s) :=
  Kept.mapQueued s _ fun q => by split <;> exact ⟨rfl, rfl, rfl, rfl⟩

theorem Kept.deferClosed (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState) :
    Kept s (Contraagent.deferClosed cfg env now s) :=
  Kept.deferAll env s _

/-- A queued task that a pass may start starts, or goes on with its attempt: it waited for no
answer, and its dependencies are done. -/
theorem Kept.start (now : Time) (s : QueueState) (q : QueueEntry) (held : q ∈ s.queued)
    (ready : startable now s q = true) (event : QueueEvent) (entry : QueueEntry) (id : entry.task.id = q.task.id)
    (key : entry.task.key = q.task.key) (after : entry.task.after = q.task.after)
    (question : entry.question = q.question) (answered : entry.answered = q.answered) :
    Kept s { (s.dequeue q.task.id).report event with
      running := ((s.dequeue q.task.id).report event).running ++ [entry] } := by
  refine ⟨fun e mem => .inl ⟨e, (List.mem_filter.mp mem).1, rfl, rfl, rfl, rfl⟩, fun e mem => ?_,
    fun _ mem => mem, fun _ mem => mem⟩
  rcases List.mem_append.mp mem with old | new
  · exact .inl ⟨e, old, rfl, rfl, rfl⟩
  · simp only [List.mem_singleton] at new
    subst new
    have waits : q.waits = false := by
      simp only [startable, Bool.and_eq_true, Bool.not_eq_true'] at ready
      exact ready.2
    refine .inr ⟨.inl ⟨q, held, id.symm, key.symm, after.symm, waits, question.symm, answered.symm⟩, ?_⟩
    rw [after]
    exact deps_done_of_startable now s q ready

theorem Kept.sweep (cfg : QueueConfig) (env : QueueEnv) (now : Time) (late : List (String × Deferral)) :
    ∀ (order : List QueueEntry) (w : Sweep) (s : QueueState), Kept s (Contraagent.sweep cfg env now late order w s) := by
  intro order
  induction order with
  | nil => intro w s; exact Kept.refl s
  | cons e rest ih =>
    intro w s
    unfold Contraagent.sweep
    split
    · split
      · exact Kept.deferAll env s _
      · exact Kept.refl s
    · split
      · exact ih w s
      · rename_i _ found isFound
        have mem : found ∈ s.queued := List.mem_of_find?_eq_some isFound
        split
        · exact ih w s
        · split
          · exact ih w s
          · rename_i ready
            have ready : startable now s found = true := by simpa using ready
            split
            · split <;> exact ih _ s
            · split
              · exact ih w s
              · split
                · exact ((Kept.dequeue s _).trans (Kept.defer env _ _ _)).trans (ih _ _)
                · refine Kept.trans (Kept.start now s found mem ready _ _ ?_ ?_ ?_ ?_ ?_) (ih _ _)
                  all_goals first | rfl | (split <;> rfl)

theorem Kept.pass (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState) :
    Kept s (Contraagent.pass cfg env now s) := by
  unfold Contraagent.pass
  dsimp only
  exact ((Kept.deferClosed cfg env now s).trans (Kept.markReady now _)).trans (Kept.sweep cfg env now _ _ _ _)

theorem Kept.giveUp (env : QueueEnv) (s : QueueState) : Kept s (Contraagent.giveUp env s) := by
  unfold Contraagent.giveUp Contraagent.giveUpList
  exact Kept.deferAll env s _

/-- A pass starts only tasks it held queued that waited for no answer, and tasks new to the
queue: every running task after it is a running task of `s`, with the same task, question and
answer; or comes from a queued task of `s` of the same id and key that waited for no answer,
with its question and its answer; or is a task new to the queue (`s` did not know its id),
which waits for no answer. A task new to the queue starts in a pass when a deferral the pass
made finished a task whose follow-up queued it. -/
theorem pass_started (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState) :
    ∀ r ∈ (Contraagent.pass cfg env now s).running,
      (∃ old ∈ s.running, SameRun old r)
      ∨ (∃ q ∈ s.queued, q.task.id = r.task.id ∧ q.task.key = r.task.key ∧ q.waits = false
          ∧ q.question = r.question ∧ q.answered = r.answered)
      ∨ (r.question = none ∧ r.task.id ∉ s.known) := by
  intro r mem
  rcases (Kept.pass cfg env now s).running r mem with kept | ⟨came, _⟩
  · exact .inl kept
  · rcases came with ⟨q, held, id, key, _, waits, question, answered⟩ | fresh
    · exact .inr (.inl ⟨q, held, id, key, waits, question, answered⟩)
    · exact .inr (.inr fresh)

theorem Kept.countThrottle (cfg : QueueConfig) (now : Time) (task : Task) (stop : Stop) (s : QueueState) :
    Kept s (Contraagent.countThrottle cfg now task stop s) := by
  unfold Contraagent.countThrottle
  split
  · dsimp only
    split
    · exact Kept.same rfl rfl rfl rfl
    · exact Kept.same rfl rfl rfl rfl
  · exact Kept.same rfl rfl rfl rfl

/-! ## A task's end and an answer -/

/-- The state an asked end leaves: the task out of those that run, its asked end reported, and
the task queued again, first, waiting for the answer to the question. -/
theorem done_asked_eq (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState) (id : String)
    (outcome : Outcome) (waitS : Duration) {e : QueueEntry} (found : s.running.find? (·.task.id == id) = some e)
    (asked : outcome.stop = Stop.asked) (unmarked : e.cancelled = false) :
    Contraagent.done cfg env now s id outcome waitS =
      { ({ s with running := s.running.filter (·.task.id != id) } : QueueState).report (.asked e.task outcome.question)
        with queued :=
          { e with question := some outcome.question, answered := false, notBefore := none, readySince := none }
            :: s.queued } := by
  have is := (done_asks_iff outcome e).mpr ⟨asked, unmarked⟩
  unfold Contraagent.done
  rw [found]
  dsimp only
  rw [ite_eq_left is]
  rfl

/-- Where the queued tasks after a task's end come from: from `s` as `Kept` says; a task that
waits for no answer, as one queued again for its retry; or, of an asked end of a task no cancel
marked, the task, queued again with the question. And the keys done stay done. -/
theorem done_from (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState) (id : String)
    (outcome : Outcome) (waitS : Duration) {e : QueueEntry} (found : s.running.find? (·.task.id == id) = some e) :
    (∀ q ∈ (Contraagent.done cfg env now s id outcome waitS).queued, CameWaiting s q ∨ q.question = none
        ∨ (outcome.stop = Stop.asked ∧ e.cancelled = false
          ∧ q = { e with question := some outcome.question, answered := false, notBefore := none, readySince := none }))
      ∧ ∀ key ∈ s.doneKeys, key ∈ (Contraagent.done cfg env now s id outcome waitS).doneKeys := by
  have out : Kept s { s with running := s.running.filter (·.task.id != id) } :=
    Kept.keep (fun q mem => ⟨q, mem, rfl, rfl, rfl, rfl⟩)
      (fun r mem => ⟨r, (List.mem_filter.mp mem).1, rfl, rfl, rfl⟩) (fun _ mem => mem) (fun _ mem => mem)
  unfold Contraagent.done
  rw [found]
  dsimp only
  split
  · rename_i asks
    have asks := (done_asks_iff outcome e).mp asks
    refine ⟨fun q mem => ?_, fun _ mem => mem⟩
    rcases List.mem_cons.mp mem with rfl | old
    · exact .inr (.inr ⟨asks.1, asks.2, rfl⟩)
    · exact .inl (.inl ⟨q, old, rfl, rfl, rfl, rfl⟩)
  have kept : ∀ {u : QueueState}, Kept s u →
      (∀ q ∈ u.queued, CameWaiting s q ∨ q.question = none
        ∨ (outcome.stop = Stop.asked ∧ e.cancelled = false
          ∧ q = { e with question := some outcome.question, answered := false, notBefore := none, readySince := none }))
      ∧ ∀ key ∈ s.doneKeys, key ∈ u.doneKeys :=
    fun k => ⟨fun q mem => .inl (k.queued q mem), k.done⟩
  split
  · exact kept ((out.trans (Kept.report _ _)).trans (Kept.settle env _ _ _))
  · split
    · have k : Kept s _ := ((out.trans (Kept.report _ (.result (doneResult e outcome) e.attempt))).trans
        (Kept.countThrottle cfg now e.task outcome.stop _)).trans (Kept.report _ (.retry e.task outcome.stop waitS))
      refine ⟨fun q mem => ?_, k.done⟩
      rcases List.mem_cons.mp mem with rfl | old
      · exact .inr (.inl rfl)
      · exact .inl (k.queued q old)
    · exact kept (((out.trans (Kept.report _ _)).trans (Kept.countThrottle cfg now _ _ _)).trans
        (Kept.settle env _ _ _))

/-- A task's end leaves running only tasks that ran. -/
theorem done_ran (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState) (id : String)
    (outcome : Outcome) (waitS : Duration) : ∀ r ∈ (Contraagent.done cfg env now s id outcome waitS).running, r ∈ s.running := by
  intro r mem
  rcases done_running cfg env now s id outcome waitS with same | fewer
  · rw [same] at mem
    exact mem
  · rw [fewer] at mem
    exact (List.mem_filter.mp mem).1

end QueueState

/-- A queued task, once an answer to question `question` of the task of `key` came: the answer
reached it when it waits for that question's answer and is of that key (`wake`). -/
def QueueEntry.answer (key : Key) (question : Nat) (e : QueueEntry) : QueueEntry :=
  if e.task.key == key && e.question == some question then { e with answered := true } else e

theorem wake_queued (s : QueueState) (key : Key) (question : Nat) :
    (wake s key question).queued = s.queued.map (QueueEntry.answer key question) := rfl

/-- An answer changes nothing of a queued task but whether its answer came. -/
theorem QueueEntry.answer_same (key : Key) (question : Nat) (e : QueueEntry) :
    { e.answer key question with answered := false } = { e with answered := false } := by
  unfold QueueEntry.answer
  split <;> rfl

theorem QueueEntry.answer_task (key : Key) (question : Nat) (e : QueueEntry) : (e.answer key question).task = e.task := by
  unfold QueueEntry.answer
  split <;> rfl

theorem QueueEntry.answer_question (key : Key) (question : Nat) (e : QueueEntry) :
    (e.answer key question).question = e.question := by
  unfold QueueEntry.answer
  split <;> rfl

theorem QueueEntry.answer_notBefore (key : Key) (question : Nat) (e : QueueEntry) :
    (e.answer key question).notBefore = e.notBefore := by
  unfold QueueEntry.answer
  split <;> rfl

/-- An answer changes no running task, no event of the log, no key done or in flight, no id
known and no result that waits. -/
theorem wake_fields (s : QueueState) (key : Key) (question : Nat) :
    (wake s key question).running = s.running ∧ (wake s key question).log = s.log
      ∧ (wake s key question).doneKeys = s.doneKeys ∧ (wake s key question).inflight = s.inflight
      ∧ (wake s key question).known = s.known ∧ (wake s key question).settling = s.settling :=
  ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩

/-- An answer changes nothing of the queued tasks but whether their answer came: their tasks,
so their ids and keys, their attempts and their order are those of `s`. -/
theorem wake_queued_same (s : QueueState) (key : Key) (question : Nat) :
    (wake s key question).queued.map (fun e => { e with answered := false })
      = s.queued.map (fun e => { e with answered := false }) := by
  rw [wake_queued, List.map_map]
  apply List.map_congr_left
  intro e _
  exact QueueEntry.answer_same key question e

/-- The tasks of the queued entries, so their ids and keys, are those of `s` after an answer. -/
theorem wake_tasks (s : QueueState) (key : Key) (question : Nat) :
    (wake s key question).queued.map (·.task) = s.queued.map (·.task) := by
  rw [wake_queued, List.map_map]
  apply List.map_congr_left
  intro e _
  exact QueueEntry.answer_task key question e

/-- After an answer to question `question` of the task of `key`, no queued task of the key
waits for the answer to that question. -/
theorem wake_waits (s : QueueState) (key : Key) (question : Nat) :
    ∀ e ∈ (wake s key question).queued, e.task.key = key → e.question = some question → e.waits = false := by
  intro e mem its asks
  rw [wake_queued] at mem
  obtain ⟨old, _, rfl⟩ := List.mem_map.mp mem
  rw [QueueEntry.answer_task] at its
  rw [QueueEntry.answer_question] at asks
  have hit : (old.task.key == key && old.question == some question) = true := by simp [its, asks]
  simp [QueueEntry.answer, hit, QueueEntry.waits]

/-! ## Every state the queue reaches -/

namespace QueueState

theorem runningAnswered_kept {s t : QueueState} (k : Kept s t)
    (h : ∀ e ∈ s.running, e.question.isSome = true → e.answered = true) :
    ∀ e ∈ t.running, e.question.isSome = true → e.answered = true := by
  intro e mem asks
  rcases k.running e mem with ⟨old, held, _, q, a⟩ | ⟨came, _⟩
  · rw [← a]
    exact h old held (by rw [q]; exact asks)
  · rcases came with ⟨old, _, _, _, _, waits, q, a⟩ | ⟨none_, _⟩
    · rw [← a]
      unfold QueueEntry.waits at waits
      rw [q, asks] at waits
      simpa using waits
    · rw [none_] at asks
      cases asks

/-- What the queue keeps of the tasks that wait for an answer: the tasks a running task comes
after are done, and a queued task whose attempt asked a question waits for no retry and the
tasks it comes after are done. -/
def Ready (s : QueueState) : Prop :=
  (∀ e ∈ s.running, ∀ key ∈ e.task.after, key ∈ s.doneKeys)
    ∧ ∀ e ∈ s.queued, e.question.isSome = true → e.notBefore = none ∧ ∀ key ∈ e.task.after, key ∈ s.doneKeys

theorem ready_came {s t : QueueState} (h : Ready s) (grew : ∀ key ∈ s.doneKeys, key ∈ t.doneKeys)
    {e : QueueEntry} (came : CameWaiting s e) (asks : e.question.isSome = true) :
    e.notBefore = none ∧ ∀ key ∈ e.task.after, key ∈ t.doneKeys := by
  rcases came with ⟨old, held, task, q, _, n⟩ | ⟨none_, _⟩
  · have was := h.2 old held (by rw [q]; exact asks)
    refine ⟨by rw [← n]; exact was.1, fun key dep => ?_⟩
    rw [← task] at dep
    exact grew key (was.2 key dep)
  · rw [none_] at asks
    cases asks

theorem ready_kept {s t : QueueState} (k : Kept s t) (h : Ready s) : Ready t := by
  refine ⟨fun e mem key dep => ?_, fun e mem asks => ready_came h k.done (k.queued e mem) asks⟩
  rcases k.running e mem with ⟨old, held, task, _, _⟩ | ⟨_, deps⟩
  · rw [← task] at dep
    exact k.done key (h.1 old held key dep)
  · exact deps key dep

theorem ready_done (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState) (id : String)
    (outcome : Outcome) (waitS : Duration) (h : Ready s) : Ready (Contraagent.done cfg env now s id outcome waitS) := by
  cases found : s.running.find? (·.task.id == id) with
  | none =>
    rw [done_none cfg env now s id outcome waitS found]
    exact h
  | some e =>
    obtain ⟨queued, grew⟩ := done_from cfg env now s id outcome waitS found
    refine ⟨fun r mem key dep => grew key (h.1 r (done_ran cfg env now s id outcome waitS r mem) key dep),
      fun q mem asks => ?_⟩
    rcases queued q mem with came | none_ | ⟨_, _, rfl⟩
    · exact ready_came h grew came asks
    · rw [none_] at asks
      cases asks
    · exact ⟨rfl, fun key dep => grew key (h.1 e (List.mem_of_find?_eq_some found) key dep)⟩

theorem ready_wake (s : QueueState) (key : Key) (question : Nat) (h : Ready s) : Ready (wake s key question) := by
  refine ⟨h.1, fun e mem asks => ?_⟩
  rw [wake_queued] at mem
  obtain ⟨old, held, rfl⟩ := List.mem_map.mp mem
  rw [QueueEntry.answer_question] at asks
  rw [QueueEntry.answer_notBefore, QueueEntry.answer_task]
  exact h.2 old held asks

end QueueState

open QueueState

/-- In every state the queue reaches, every running task whose attempt asked a question has its
answer: a pass starts no task that waits for one, and nothing else makes a task run. -/
theorem Reachable.running_answered {cfg : QueueConfig} {s : QueueState} (reached : Reachable cfg s) :
    ∀ e ∈ s.running, e.question.isSome = true → e.answered = true := by
  induction reached with
  | start => intro e mem; cases mem
  | added env s task _ ih => exact runningAnswered_kept (Kept.add env s task) ih
  | extended env s tasks _ ih => exact runningAnswered_kept (Kept.extend env tasks s) ih
  | cancelled env s key _ ih => exact runningAnswered_kept (Kept.cancel env s key) ih
  | passed env now s _ ih => exact runningAnswered_kept (Kept.pass _ env now s) ih
  | ended env now s id outcome waitS _ ih =>
    exact fun e mem => ih e (done_ran _ env now s id outcome waitS e mem)
  | gaveUp env s _ ih => exact runningAnswered_kept (Kept.giveUp env s) ih
  | woken s key question _ ih => exact ih

/-- In every state the queue reaches, the tasks a running task comes after are done, and every
queued task whose attempt asked a question waits for no retry and the tasks it comes after are
done: it ran, and an asked end queues it with no retry wait. -/
theorem Reachable.ready {cfg : QueueConfig} {s : QueueState} (reached : Reachable cfg s) : Ready s := by
  induction reached with
  | start => exact ⟨fun e mem => (by cases mem), fun e mem => (by cases mem)⟩
  | added env s task _ ih => exact ready_kept (Kept.add env s task) ih
  | extended env s tasks _ ih => exact ready_kept (Kept.extend env tasks s) ih
  | cancelled env s key _ ih => exact ready_kept (Kept.cancel env s key) ih
  | passed env now s _ ih => exact ready_kept (Kept.pass _ env now s) ih
  | ended env now s id outcome waitS _ ih => exact ready_done _ env now s id outcome waitS ih
  | gaveUp env s _ ih => exact ready_kept (Kept.giveUp env s) ih
  | woken s key question _ ih => exact ready_wake s key question ih

/-- In every state the queue reaches, a queued task whose attempt asked a question waits for no
retry, and the tasks it comes after are done. -/
theorem Reachable.waiting_ready {cfg : QueueConfig} {s : QueueState} (reached : Reachable cfg s) :
    ∀ e ∈ s.queued, e.question.isSome = true →
      e.notBefore = none ∧ e.task.after.all (s.doneKeys.contains ·) = true := by
  intro e mem asks
  obtain ⟨none_, deps⟩ := reached.ready.2 e mem asks
  refine ⟨none_, ?_⟩
  simp only [List.all_eq_true]
  intro key dep
  simpa using deps key dep

/-- In every state the queue reaches, a queued task whose answer came may start at any time:
it waits for no retry, the tasks it comes after are done, and it waits for no answer. -/
theorem Reachable.startable_of_answered {cfg : QueueConfig} {s : QueueState} (reached : Reachable cfg s)
    (now : Time) {e : QueueEntry} (mem : e ∈ s.queued) (asks : e.question.isSome = true)
    (answered : e.answered = true) : startable now s e = true := by
  obtain ⟨none_, deps⟩ := reached.waiting_ready e mem asks
  unfold startable
  rw [deps, none_]
  simp [QueueEntry.waits, answered]

/-! ## The marks -/

namespace QueueState

theorem mark_same {old e : QueueEntry} (key : old.task.key = e.task.key) (question : old.question = e.question)
    (answered : old.answered = e.answered) : old.mark = e.mark := by
  unfold QueueEntry.mark
  rw [key, question, answered]

theorem mark_none {e : QueueEntry} (none_ : e.question = none) : e.mark = none := by
  unfold QueueEntry.mark
  rw [none_]
  rfl

/-- The marks of `t` are marks of `s` when each task of `t` with a mark has one of `s`. -/
theorem marks_sub {s t : QueueState}
    (came : ∀ e ∈ t.queued ++ t.running, ∀ m, e.mark = some m → ∃ old ∈ s.queued ++ s.running, old.mark = some m) :
    ∀ m ∈ t.marks, m ∈ s.marks := by
  intro m mem
  obtain ⟨e, held, is⟩ := List.mem_filterMap.mp mem
  obtain ⟨old, was, its⟩ := came e held m is
  exact List.mem_filterMap.mpr ⟨old, was, its⟩

theorem marks_kept {s t : QueueState} (k : Kept s t) : ∀ m ∈ t.marks, m ∈ s.marks := by
  refine marks_sub fun e held m is => ?_
  rcases List.mem_append.mp held with queued | running
  · rcases k.queued e queued with ⟨old, was, task, q, a, _⟩ | ⟨none_, _⟩
    · exact ⟨old, List.mem_append_left _ was, by rw [mark_same (by rw [task]) q a]; exact is⟩
    · rw [mark_none none_] at is
      cases is
  · rcases k.running e running with ⟨old, was, task, q, a⟩ | ⟨came, _⟩
    · exact ⟨old, List.mem_append_right _ was, by rw [mark_same (by rw [task]) q a]; exact is⟩
    · rcases came with ⟨old, was, _, key, _, _, q, a⟩ | ⟨none_, _⟩
      · exact ⟨old, List.mem_append_left _ was, by rw [mark_same key q a]; exact is⟩
      · rw [mark_none none_] at is
        cases is

/-- A pass keeps only marks of tasks that had them. -/
theorem marks_pass (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState) :
    ∀ m ∈ (Contraagent.pass cfg env now s).marks, m ∈ s.marks :=
  marks_kept (Kept.pass cfg env now s)

/-- A task given to the queue keeps only marks of tasks that had them. -/
theorem marks_add (env : QueueEnv) (s : QueueState) (task : Task) :
    ∀ m ∈ (Contraagent.add env s task).1.marks, m ∈ s.marks :=
  marks_kept (Kept.add env s task)

/-- Tasks given to the queue keep only marks of tasks that had them. -/
theorem marks_extend (env : QueueEnv) (s : QueueState) (tasks : List Task) :
    ∀ m ∈ (Contraagent.extend env s tasks).marks, m ∈ s.marks :=
  marks_kept (Kept.extend env tasks s)

/-- A cancel keeps only marks of tasks that had them. -/
theorem marks_cancel (env : QueueEnv) (s : QueueState) (key : Key) :
    ∀ m ∈ (Contraagent.cancel env s key).1.marks, m ∈ s.marks :=
  marks_kept (Kept.cancel env s key)

/-- Giving up what nothing can launch keeps only marks of tasks that had them. -/
theorem marks_giveUp (env : QueueEnv) (s : QueueState) :
    ∀ m ∈ (Contraagent.giveUp env s).marks, m ∈ s.marks :=
  marks_kept (Kept.giveUp env s)

/-- A task's end that is not an asked end (its stop is not `asked`, or a cancel marked the task)
keeps only marks of tasks that had them. -/
theorem marks_done (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState) (id : String)
    (outcome : Outcome) (waitS : Duration)
    (ends : ∀ e, s.running.find? (·.task.id == id) = some e → outcome.stop ≠ Stop.asked ∨ e.cancelled = true) :
    ∀ m ∈ (Contraagent.done cfg env now s id outcome waitS).marks, m ∈ s.marks := by
  cases found : s.running.find? (·.task.id == id) with
  | none =>
    rw [done_none cfg env now s id outcome waitS found]
    exact fun _ mem => mem
  | some e =>
    obtain ⟨queued, _⟩ := done_from cfg env now s id outcome waitS found
    refine marks_sub fun q held m is => ?_
    rcases List.mem_append.mp held with waiting | running
    · rcases queued q waiting with came | none_ | ⟨asked, unmarked, _⟩
      · rcases came with ⟨old, was, task, qq, a, _⟩ | ⟨none_, _⟩
        · exact ⟨old, List.mem_append_left _ was, by rw [mark_same (by rw [task]) qq a]; exact is⟩
        · rw [mark_none none_] at is
          cases is
      · rw [mark_none none_] at is
        cases is
      · rcases ends e found with other | marked
        · exact absurd asked other
        · rw [unmarked] at marked
          cases marked
    · exact ⟨q, List.mem_append_right _ (done_ran cfg env now s id outcome waitS q running), is⟩

/-- An asked end of a task no cancel marked adds one mark: the task's key, the question, and
no answer yet; that mark is of a queued task. Every other mark is one of `s`. -/
theorem marks_done_asked (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState) (id : String)
    (outcome : Outcome) (waitS : Duration) {e : QueueEntry} (found : s.running.find? (·.task.id == id) = some e)
    (asked : outcome.stop = Stop.asked) (unmarked : e.cancelled = false) :
    (∀ m ∈ (Contraagent.done cfg env now s id outcome waitS).marks,
        m ∈ s.marks ∨ m = (e.task.key, outcome.question, false))
      ∧ ∃ q ∈ (Contraagent.done cfg env now s id outcome waitS).queued,
        q.mark = some (e.task.key, outcome.question, false) := by
  rw [done_asked_eq cfg env now s id outcome waitS found asked unmarked]
  refine ⟨fun m mem => ?_, ⟨_, List.mem_cons_self, rfl⟩⟩
  obtain ⟨q, held, is⟩ := List.mem_filterMap.mp mem
  rcases List.mem_append.mp held with waiting | running
  · rcases List.mem_cons.mp waiting with rfl | old
    · right
      simp only [QueueEntry.mark, Option.map_some, Option.some.injEq] at is
      exact is.symm
    · exact .inl (List.mem_filterMap.mpr ⟨q, List.mem_append_left _ old, is⟩)
  · exact .inl (List.mem_filterMap.mpr ⟨q, List.mem_append_right _ (List.mem_filter.mp running).1, is⟩)

theorem mark_answer (key : Key) (question : Nat) (e : QueueEntry) :
    (e.answer key question).mark = e.mark.map (answerMark key question) := by
  unfold QueueEntry.answer QueueEntry.mark answerMark
  cases asks : e.question with
  | none => split <;> simp [asks]
  | some n =>
    by_cases its : e.task.key = key <;> by_cases same : n = question <;> simp [asks, its, same]

/-- An answer to question `question` of the task of `key` marks that answer come on the queued
tasks of the key whose attempt waits for it, and changes no other mark: the queued tasks' marks
`(key, question, false)` become `(key, question, true)`; the running tasks' marks stay. -/
theorem marks_wake (s : QueueState) (key : Key) (question : Nat) :
    (wake s key question).marks
      = (s.queued.filterMap QueueEntry.mark).map (answerMark key question) ++ s.running.filterMap QueueEntry.mark := by
  unfold marks
  rw [wake_queued, List.filterMap_append, List.filterMap_map, List.map_filterMap]
  congr 2
  funext e
  exact mark_answer key question e

end QueueState

/-- In every state the queue reaches, an answer turns the marks `(key, question, false)` into
`(key, question, true)`, and changes no other: no running task waits for an answer. -/
theorem Reachable.marks_wake {cfg : QueueConfig} {s : QueueState} (reached : Reachable cfg s) (key : Key)
    (question : Nat) : (wake s key question).marks = s.marks.map (answerMark key question) := by
  rw [QueueState.marks_wake]
  unfold QueueState.marks
  rw [List.filterMap_append, List.map_append]
  congr 1
  have fixed : ∀ m ∈ s.running.filterMap QueueEntry.mark, answerMark key question m = m := by
    intro m mem
    obtain ⟨e, held, is⟩ := List.mem_filterMap.mp mem
    unfold QueueEntry.mark at is
    cases asks : e.question with
    | none =>
      rw [asks] at is
      cases is
    | some n =>
      rw [asks] at is
      simp only [Option.map_some, Option.some.injEq] at is
      have answered := reached.running_answered e held (by rw [asks]; rfl)
      rw [← is, answered]
      unfold answerMark
      split <;> rfl
  rw [List.map_congr_left fixed]
  simp

/-! ## The loop waits for answers -/

/-- When the loop waits for answers, nothing runs, no retry is waited for, and a task is queued;
every queued task waits for an answer, or for a task it comes after, or would begin an attempt with
what it needs free of the running tasks alone, and one waits for an answer
(`waitsForAnswers`); or every queued task's attempt goes on. -/
theorem afterPass_answers (cfg : QueueConfig) (env : QueueEnv) (now : Time) (before after : QueueState)
    (says : afterPass cfg env now before after = .answers) :
    after.running = [] ∧ nextRetry now after = none ∧ after.queued ≠ []
      ∧ (waitsForAnswers cfg env now after = true
        ∨ ∀ e ∈ after.queued, e.question.isSome = true ∨ heldByWaiting env after e = true) := by
  unfold afterPass at says
  split at says
  · cases says
  split at says
  · cases says
  rename_i _ running
  split at says
  · cases says
  rename_i queued
  split at says
  · cases says
  rename_i none_
  refine ⟨by simpa using running, none_, by simpa using queued, ?_⟩
  split at says
  · exact .inl ‹_›
  · split at says
    · cases says
    · rename_i begins
      right
      intro e mem
      cases h : e.question.isSome
      · cases g : heldByWaiting env after e
        · exact absurd (List.any_eq_true.mpr ⟨e, mem, by
            simp only [Bool.and_eq_true, Bool.not_eq_true']
            exact ⟨by simpa [Option.isNone_iff_eq_none, Option.isSome_iff_ne_none] using h, g⟩⟩) begins
        · exact .inr rfl
      · exact .inl rfl

/-- The loop never stops while a task is queued, or while one runs: `afterPass` says `stop`
only of a queue that holds nothing queued or running. -/
theorem afterPass_stop (cfg : QueueConfig) (env : QueueEnv) (now : Time) (before after : QueueState)
    (says : afterPass cfg env now before after = .stop) :
    after.queued = [] ∧ after.running = [] := by
  unfold afterPass at says
  split at says
  · cases says
  split at says
  · cases says
  rename_i _ running
  split at says
  · rename_i empty
    exact ⟨by simpa using empty, by simpa using running⟩
  · split at says
    · cases says
    · split at says
      · cases says
      · repeat' split at says
        all_goals cases says

/-- While the queue waits for answers, no queued task could begin an attempt now: each task that
would begin one is not startable, for a task it comes after has not finished, or what it needs is
not free, or the starvation guard holds it back for a task that only what the tasks whose attempt
goes on hold keeps back (`guardedByWaiting`). -/
theorem waitsForAnswers_held (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState)
    (waits : waitsForAnswers cfg env now s = true) :
    ∀ e ∈ s.queued, e.question = none →
      startable now s e = false ∨ free env s e.task = false ∨ guardedByWaiting cfg env now s e = true := by
  intro e mem none_
  unfold waitsForAnswers at waits
  simp only [Bool.and_eq_true, List.all_eq_true] at waits
  have one := waits.2 e mem
  simp only [Bool.or_eq_true, Bool.not_eq_true'] at one
  rcases one with ((wait | after) | held) | guarded
  · exfalso
    simp [QueueEntry.waits, none_] at wait
  · left
    unfold startable
    rw [after]
    rfl
  · right; left
    unfold heldByWaiting at held
    simp only [Bool.and_eq_true, Bool.not_eq_true'] at held
    exact held.2
  · exact .inr (.inr guarded)

/-- The give-up defers no task that only what the tasks whose attempt goes on hold keeps back, and
none whose attempt goes on: each task it defers is of a queued task that would begin an attempt and
is not `heldByWaiting`. A task a waiting task's claim or conflict blocks is never deferred
`no_capacity` or for a cycle: the loop waits for answers instead, and the run closes
(`waitsForAnswers`), also for the tasks the starvation guard holds back for it. -/
theorem giveUpList_spares (env : QueueEnv) (s : QueueState) :
    ∀ tw ∈ giveUpList env s, ∃ e ∈ s.queued, e.task = tw.1 ∧ e.question = none ∧ heldByWaiting env s e = false := by
  intro tw mem
  unfold giveUpList at mem
  obtain ⟨e, held, eq⟩ := List.mem_filterMap.mp mem
  refine ⟨e, held, ?_⟩
  split at eq
  · cases eq
  · rename_i cont
    obtain ⟨why, isWhy, rfl⟩ := Option.map_eq_some_iff.mp eq
    refine ⟨rfl, by simpa using cont, ?_⟩
    split at isWhy
    · dsimp only at isWhy
      split at isWhy
      · cases isWhy
      · rename_i notHeld
        simpa using notHeld
    · dsimp only at isWhy
      split at isWhy
      · rename_i notQueued
        obtain ⟨key, kmem, _⟩ := List.any_eq_true.mp notQueued
        have undone := List.mem_filter.mp kmem
        have notAll : e.task.after.all (s.doneKeys.contains ·) = false :=
          List.all_eq_false.mpr ⟨key, undone.1, by simpa using undone.2⟩
        unfold heldByWaiting
        rw [notAll]
        simp
      · split at isWhy
        · rename_i noRoom
          simp only [Bool.and_eq_true, Bool.not_eq_true'] at noRoom
          unfold heldByWaiting
          simp [noRoom.2]
        · cases isWhy

/-- With nothing running, what a task needs is free of the running tasks whenever its kind's cap
and the capacity of each name it claims have room for one task. So a task that cannot start only for
what the tasks whose attempt goes on hold, a claim or a conflict, keeps no run from closing the
questions they wait for (`waitsForAnswers`): the close answers them, they go on and end, and the
task starts after them. -/
theorem free_of_none_running (env : QueueEnv) (s : QueueState) (task : Task) (none_ : s.running = [])
    (cap : ∀ n, env.kindCap task = some n → 0 < n) (room : ∀ name ∈ task.claims, 0 < (env.capacity name).allowed 0) :
    free env { s with queued := [] } task = true := by
  unfold free underCap apart QueueState.held QueueState.holding QueueState.runningOf
  simp only [none_, List.filter_nil, List.append_nil, List.countP_nil, List.all_nil, Bool.and_true]
  simp only [Bool.and_eq_true, List.all_eq_true, decide_eq_true_eq]
  refine ⟨?_, fun name mem => room name mem⟩
  split
  · rename_i n is
    exact decide_eq_true (cap n is)
  · rfl

/-! ## What the wake of a waiting task changes of the queue -/

/-- The queue `t` is `q` after answers came, one after another, to questions its queued tasks
wait for (`wake`). -/
inductive Woken (q : QueueState) : QueueState → Prop where
  | refl : Woken q q
  | wake {t : QueueState} (key : Key) (question : Nat) : Woken q t → Woken q (Contraagent.wake t key question)

namespace Woken

theorem trans {q t u : QueueState} (first : Woken q t) (second : Woken t u) : Woken q u := by
  induction second with
  | refl => exact first
  | wake key question _ ih => exact .wake key question ih

theorem one (q : QueueState) (key : Key) (question : Nat) : Woken q (Contraagent.wake q key question) :=
  .wake key question .refl

/-- A property of the queue that every wake keeps holds of `t` when it holds of `q`. -/
theorem keeps {P : QueueState → Prop} (step : ∀ q key question, P q → P (Contraagent.wake q key question))
    {q t : QueueState} (h : Woken q t) (holds : P q) : P t := by
  induction h with
  | refl => exact holds
  | wake key question _ ih => exact step _ key question ih

/-- The queue reaches `t` when it reaches `q`. -/
theorem reachable {cfg : QueueConfig} {q t : QueueState} (h : Woken q t) (reached : Contraagent.Reachable cfg q) :
    Contraagent.Reachable cfg t :=
  h.keeps (fun _ key question r => .woken _ key question r) reached

/-- `t` holds the running tasks, the events, the keys done and in flight, the ids known and the
results that wait of `q`. -/
theorem fields {q t : QueueState} (h : Woken q t) :
    t.running = q.running ∧ t.log = q.log ∧ t.doneKeys = q.doneKeys ∧ t.inflight = q.inflight
      ∧ t.known = q.known ∧ t.settling = q.settling := by
  induction h with
  | refl => exact ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩
  | wake key question _ ih =>
    obtain ⟨r, l, d, i, k, s⟩ := ih
    exact ⟨r, l, d, i, k, s⟩

theorem running {q t : QueueState} (h : Woken q t) : t.running = q.running := h.fields.1
theorem log {q t : QueueState} (h : Woken q t) : t.log = q.log := h.fields.2.1
theorem doneKeys {q t : QueueState} (h : Woken q t) : t.doneKeys = q.doneKeys := h.fields.2.2.1
theorem inflight {q t : QueueState} (h : Woken q t) : t.inflight = q.inflight := h.fields.2.2.2.1
theorem known {q t : QueueState} (h : Woken q t) : t.known = q.known := h.fields.2.2.2.2.1
theorem settling {q t : QueueState} (h : Woken q t) : t.settling = q.settling := h.fields.2.2.2.2.2

/-- `t` is `q` with other queued tasks. -/
theorem shape {q t : QueueState} (h : Woken q t) : t = { q with queued := t.queued } := by
  induction h with
  | refl => rfl
  | wake key question _ ih =>
    unfold Contraagent.wake
    rw [ih]

/-- The queued tasks of `t` are those of `q` but for whether their answer came. -/
theorem queued {q t : QueueState} (h : Woken q t) :
    t.queued.map (fun e => { e with answered := false }) = q.queued.map (fun e => { e with answered := false }) := by
  induction h with
  | refl => rfl
  | wake key question _ ih => exact (wake_queued_same _ key question).trans ih

/-- Of each queued task of `t`, a queued task of `q` with the same task, question and attempt. -/
theorem queued_from {q t : QueueState} (h : Woken q t) :
    ∀ e ∈ t.queued, ∃ old ∈ q.queued, old.task = e.task ∧ old.question = e.question ∧ old.attempt = e.attempt := by
  intro e mem
  have shown : { e with answered := false } ∈ q.queued.map (fun e => { e with answered := false }) := by
    rw [← h.queued]
    exact List.mem_map_of_mem mem
  obtain ⟨old, held, same⟩ := List.mem_map.mp shown
  have task := congrArg QueueEntry.task same
  have question := congrArg QueueEntry.question same
  have attempt := congrArg QueueEntry.attempt same
  exact ⟨old, held, task, question, attempt⟩

/-- Of each queued task of `q`, a queued task of `t` with the same task, question and attempt. -/
theorem queued_to {q t : QueueState} (h : Woken q t) :
    ∀ old ∈ q.queued, ∃ e ∈ t.queued, old.task = e.task ∧ old.question = e.question ∧ old.attempt = e.attempt := by
  intro old mem
  have shown : { old with answered := false } ∈ t.queued.map (fun e => { e with answered := false }) := by
    rw [h.queued]
    exact List.mem_map_of_mem mem
  obtain ⟨e, held, same⟩ := List.mem_map.mp shown
  have task := congrArg QueueEntry.task same
  have question := congrArg QueueEntry.question same
  have attempt := congrArg QueueEntry.attempt same
  exact ⟨e, held, task.symm, question.symm, attempt.symm⟩

/-- The tasks of the queued entries, in their order. -/
theorem tasks {q t : QueueState} (h : Woken q t) : t.queued.map (·.task) = q.queued.map (·.task) := by
  have same := congrArg (List.map QueueEntry.task) h.queued
  simpa [List.map_map, Function.comp_def] using same

end Woken

/-- info: 'Contraagent.giveUpList_spares' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms giveUpList_spares

/-- info: 'Contraagent.Reachable.waiting_ready' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Reachable.waiting_ready

end Contraagent
