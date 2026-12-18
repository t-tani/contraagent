import Contraagent.Pipeline.Pipeline.Lives
import Contraagent.Pipeline.Pipeline.Reasons
import Contraagent.Dispatch.Queue.Starts
import Contraagent.Execution.Run.Skip
import Contraagent.Runs.Emitted.Ended
import Contraagent.Runs.Emitted.Asks
import Contraagent.Runs.Emitted.Order

/-!
# The rows the driver gives of a key, and those of a skipped task

The driver gives flow code the rows of a key that the queue's poll gave it, and, before the
key's result, the rows that result counts. In a run, the result of a task that a resume did
not skip counts the rows of the life of its emitted rows that began in the invocation, or
none; the result of a task that a resume skipped counts the rows of the life its key's last
journal row names (`skippedResult`). `RowsOk` holds of every state a run reaches
(`Reachable.rows`): of each key, the rows the driver gave and keeps to give are at most what
the poll gave it, until a result of the key came, and at most what that result counts after;
the poll gave the driver at most the rows of the key's current life; and a result counts the
rows of that life, or the rows of the life a skipped task's row names. The run handles the
events of a call of the queue one by one, and `RowsOk` speaks of the events handled so far:
of the queue's log as the run has seen it.

What the queue decides is a hypothesis of no theorem here. Its log shows each task start its
first attempt once at most, and never a task whose result is `skipped`; and `skip` accepted
every task it skipped (`QueueState.Starts` in `Dispatch/Queue/Starts.lean`). In a run, `skip`
is the resume's (`PipelineState.queueEnv`), and a skip it accepts stays accepted as the emitted
rows logs grow (`resumeSkip_counted`). So the queue of every state a run reaches keeps `Starts`
with the resume's skip in that state as what `skip` accepted (`Reachable.starts`): every task
whose result is `skipped` is one the resume's skip accepts (`Reachable.skipped_accepted`), whose
key's last row names no life of its emitted rows, or one whose count the key's log gives
(`resumeSkip_sound`). With the ids `uuid4` made apart, the tasks of one key in the queue have
one id, and the log speaks of one task of each key (`LogOk`).

So, in an invocation whose queue skipped the task of a key (`Reachable.skipped_rows`): the
key's last journal row names no life of its emitted rows, or a life that is complete in the
key's log, whose `n` rows are numbered 0, 1, …, n − 1 in the file; the driver got the result
the resume gives (`skippedResult`), which counts those `n` rows, and no other result of the
key; no row of the key was polled, for its task never started; the flow code was given at
most `n` rows of the key, and all `n` once the key's result was given; and every
`EmittedRows` of the key got the rows numbered from 0 to below what it took, and one that
ended got the rows 0 to `n − 1`. This is the emitted rows' half of the argument that a resume
is sound (`Pipeline/Pipeline/Reuse.lean` joins it with the rest), with no hypothesis on the
driver's calls.
-/

namespace Contraagent

variable {cause : CancelCause}

/-- A count of a life that the log gives stays as it is in a log with more rows. -/
theorem Emitted.countOf_append {life n : Nat} {log : List EmittedRow} (extra : List EmittedRow)
    (counted : Emitted.countOf life log = some n) : Emitted.countOf life (log ++ extra) = some n := by
  unfold Emitted.countOf at counted ⊢
  rw [Emitted.endsOf_append]
  cases ends : Emitted.endsOf life log with
  | nil => rw [ends] at counted; cases counted
  | cons first rest => rw [ends] at counted; simpa using counted

namespace PipelineState

/-! ## What a run reads of a key -/

/-- How many rows of the current life of `key`'s emitted rows the queue's poll gave the
driver: 0 with no `polled` entry. -/
def polledOf (s : PipelineState) (key : Key) : Nat :=
  (s.polled.lookup key).getD 0

/-- The count the result of a skipped task of `key` gives the driver (`skippedResult`): of the
life the key's last journal row names, the rows the key's log gives; 0 with none. -/
def skipCount (s : PipelineState) (cfg : PipelineConfig) (key : Key) : Nat :=
  ((s.lastRows.find? (·.key == key)).bind fun row => row.life.bind fun life =>
    Emitted.countOf life (s.emittedOf cfg key)).getD 0

/-- Where the questions came among the rows, as the result of a skipped task of `key` gives the
driver (`skippedResult`): of the life the key's last journal row names, what the key's log gives
(`Emitted.asksAfterOf`); none with none. -/
def skipAsks (s : PipelineState) (cfg : PipelineConfig) (key : Key) : List Nat :=
  ((s.lastRows.find? (·.key == key)).bind fun row => row.life.bind fun life =>
    Emitted.asksAfterOf life (s.emittedOf cfg key)).getD []

/-- What a resume's skip of a task of `key` keeps true (`resumeSkip_sound`): the key has a last
journal row; of a kind that emits rows or asks questions, it names no life or one whose count the
key's log gives. -/
def Counted (s : PipelineState) (cfg : PipelineConfig) (key : Key) : Prop :=
  ∃ row, s.lastRows.find? (·.key == key) = some row
    ∧ (cfg.emits key = false ∨ ∀ life, row.life = some life → (Emitted.countOf life (s.emittedOf cfg key)).isSome = true)

/-- The result of a skipped task the driver gets counts `skipCount` rows, and its questions came
where `skipAsks` says. -/
theorem skippedResult_count {cfg : PipelineConfig} (s : PipelineState) (env : PipelineEnv) (task : Task) :
    skippedResult (s.resumeEnv cfg env) s.lastRows task
      = { key := task.key, stop := Stop.skipped, emitted := s.skipCount cfg task.key, asks := s.skipAsks cfg task.key } :=
  rfl

theorem resultOf_skipped {cfg : PipelineConfig} (s : PipelineState) (env : PipelineEnv) (result : TaskResult) (skipped : result.stop = Stop.skipped) :
    s.resultOf cfg env result
      = { key := result.task.key, stop := Stop.skipped, emitted := s.skipCount cfg result.task.key,
          asks := s.skipAsks cfg result.task.key } := by
  unfold resultOf
  rw [skipped]
  simp only [beq_self_eq_true, ↓reduceIte]
  exact skippedResult_count (cfg := cfg) s env result.task

theorem resultOf_run {cfg : PipelineConfig} (s : PipelineState) (env : PipelineEnv) (result : TaskResult) (run : result.stop ≠ Stop.skipped) :
    s.resultOf cfg env result = ⟨result.task.key, result.stop,
      if (s.polled.lookup result.task.key).isSome then lifeRows (s.emittedOf cfg result.task.key) else 0,
      if (s.polled.lookup result.task.key).isSome then lifeAsksAfter (s.emittedOf cfg result.task.key) else [], none⟩ := by
  have differs : (result.stop == Stop.skipped) = false := by simpa using run
  simp [resultOf, differs]

/-- The resume's skip accepts only a task whose key is `Counted`. -/
theorem queueEnv_skip {cfg : PipelineConfig} (s : PipelineState) (env : PipelineEnv) :
    ∀ task, (s.queueEnv cfg env).skip task = true → s.Counted cfg task.key := by
  intro task skips
  cases replays : s.cancelReplays cfg task.key
  case true =>
    unfold cancelReplays at replays
    simp only [Bool.and_eq_true] at replays
    have found := replays.2
    revert found
    cases f : s.lastRows.find? (·.key == task.key) with
    | none => simp
    | some row =>
      intro found
      refine ⟨row, f, ?_⟩
      simp only [Option.any_some, Bool.and_eq_true, Bool.or_eq_true, Bool.not_eq_true'] at found
      rcases found.2 with off | all
      · exact .inl off
      · exact .inr fun life names => by simpa [names] using all
  have skips : (resumeSkip (s.resumeEnv cfg env) s.lastRows {} task).2 = true := by
    simpa [queueEnv, replays] using skips
  obtain ⟨row, _, _, found, _, _, _, _, _, _, _, known⟩ :=
    resumeSkip_sound (s.resumeEnv cfg env) s.lastRows {} task skips
  refine ⟨row, found, ?_⟩
  rcases known with off | none_ | ⟨life', n, names', counted⟩
  · exact .inl off
  · exact .inr fun life names => by rw [names] at none_; cases none_
  · refine .inr fun life names => ?_
    have count : Emitted.countOf life (s.emittedOf cfg task.key) = some n := by
      rw [show life = life' from Option.some.inj (names.symm.trans names')]; exact counted
    simp [count]

/-- What the queue's skip of a task gives of its key's last journal row as the invocation began, of a
task that finished before and of one whose cancel the run recorded (`cancelReplays`) alike: there is
one, no attempt that the end of an earlier invocation cut came after it, and it records an attempt
that ended ok or `cancelled`. -/
theorem queueEnv_skip_row {cfg : PipelineConfig} (s : PipelineState) (env : PipelineEnv) (task : Task)
    (skips : (s.queueEnv cfg env).skip task = true) :
    ∃ row, s.lastRows.find? (·.key == task.key) = some row ∧ s.unfinished.contains task.key = false
      ∧ (row.ok = true ∨ row.stop = Stop.cancelled) := by
  cases replays : s.cancelReplays cfg task.key
  · have skips : (resumeSkip (s.resumeEnv cfg env) s.lastRows {} task).2 = true := by
      simpa [queueEnv, replays] using skips
    obtain ⟨row, _, _, found, _, ok, _, _, _, _, uncut, _⟩ := resumeSkip_sound _ _ _ task skips
    exact ⟨row, found, uncut, .inl ok⟩
  · unfold cancelReplays at replays
    simp only [Bool.and_eq_true, Bool.not_eq_true'] at replays
    obtain ⟨⟨_, uncut⟩, found⟩ := replays
    revert found
    cases f : s.lastRows.find? (·.key == task.key) with
    | none => simp
    | some row =>
      intro found
      simp only [Option.any_some, Bool.and_eq_true, Bool.or_eq_true, beq_iff_eq] at found
      exact ⟨row, rfl, uncut, found.1⟩

/-! ## Each key's log of emitted rows grows -/

/-- `t` reads the journal's last rows `s` reads and the keys whose attempts the end of the
previous invocation cut, and each key's emitted rows log of `t` is that of `s` with rows after
it. -/
structure Extends (cfg : PipelineConfig) (s t : PipelineState) : Prop where
  lastRows : t.lastRows = s.lastRows
  unfinished : t.unfinished = s.unfinished
  emitted : ∀ key, ∃ extra, t.emittedOf cfg key = s.emittedOf cfg key ++ extra
  replays : t.replays = s.replays

theorem Extends.same {cfg : PipelineConfig} {s t : PipelineState} (lastRows : t.lastRows = s.lastRows) (unfinished : t.unfinished = s.unfinished)
    (emitted : t.emitted = s.emitted) (replays : t.replays = s.replays) : Extends cfg s t :=
  ⟨lastRows, unfinished, fun key => ⟨[], by simp [emittedOf, emittedLog, emitted]⟩, replays⟩

theorem Extends.refl {cfg : PipelineConfig} (s : PipelineState) : Extends cfg s s := Extends.same rfl rfl rfl rfl

theorem Extends.trans {cfg : PipelineConfig} {s t u : PipelineState} (first : Extends cfg s t) (second : Extends cfg t u) : Extends cfg s u := by
  refine ⟨second.lastRows.trans first.lastRows, second.unfinished.trans first.unfinished, fun key => ?_,
    second.replays.trans first.replays⟩
  obtain ⟨a, ha⟩ := first.emitted key
  obtain ⟨b, hb⟩ := second.emitted key
  exact ⟨a ++ b, by rw [hb, ha, List.append_assoc]⟩

/-- The resume's skip accepts `task` in `s`, with some answers of the outside: those of the
step in which the queue asked it. -/
def Accepted (s : PipelineState) (cfg : PipelineConfig) (task : Task) : Prop :=
  ∃ env, (s.queueEnv cfg env).skip task = true

/-- A skip the resume accepts stays accepted as the emitted rows logs grow: the counts it read
stay as they were (`resumeSkip_counted`). -/
theorem Extends.accepted {cfg : PipelineConfig} {s t : PipelineState} (ext : Extends cfg s t) {task : Task} (accepted : s.Accepted cfg task) :
    t.Accepted cfg task := by
  obtain ⟨env, skips⟩ := accepted
  refine ⟨env, ?_⟩
  have read : t.resumeEnv cfg env = { { s.resumeEnv cfg env with emittedCount := emittedCounts (t.emittedOf cfg) } with
      asksAfter := asksAfter (t.emittedOf cfg) } := by
    unfold resumeEnv
    rw [ext.unfinished]
  show (t.cancelReplays cfg task.key || (resumeSkip (t.resumeEnv cfg env) t.lastRows {} task).2) = true
  cases replays : s.cancelReplays cfg task.key
  · have skips : (resumeSkip (s.resumeEnv cfg env) s.lastRows {} task).2 = true := by
      simpa [queueEnv, replays] using skips
    refine Bool.or_eq_true_iff.mpr (Or.inr ?_)
    rw [read, ext.lastRows]
    show (resumeSkip { s.resumeEnv cfg env with emittedCount := emittedCounts (t.emittedOf cfg) } s.lastRows {} task).2 = true
    refine resumeSkip_counted _ _ _ _ _ (fun life n counted => ?_) skips
    obtain ⟨extra, is⟩ := ext.emitted task.key
    show Emitted.countOf life (t.emittedOf cfg task.key) = some n
    rw [is]
    exact Emitted.countOf_append extra counted
  · refine Bool.or_eq_true_iff.mpr (Or.inl ?_)
    unfold cancelReplays at replays ⊢
    rw [ext.replays, ext.lastRows, ext.unfinished]
    simp only [Bool.and_eq_true] at replays ⊢
    refine ⟨replays.1, ?_⟩
    obtain ⟨extra, is⟩ := ext.emitted task.key
    rw [is]
    have known := replays.2
    revert known
    cases s.lastRows.find? (·.key == task.key) with
    | none => simp
    | some row =>
      simp only [Option.any_some]
      cases row.life with
      | none => simp
      | some life =>
        simp only [Option.all_some]
        cases c : Emitted.countOf life (s.emittedOf cfg task.key) with
        | none =>
          intro known
          simp only [Option.isSome_none, Bool.or_false, Bool.and_eq_true, Bool.not_eq_true'] at known
          simp [known.1, known.2]
        | some n => intro known; rw [Emitted.countOf_append extra c]; simpa [c] using known

theorem extends_withEmitted {cfg : PipelineConfig} (s : PipelineState) (key : Key)
    (change : List EmittedRow → List EmittedRow) : Extends cfg s (s.withEmitted cfg key change) :=
  ⟨rfl, rfl, fun other => emittedOf_withEmitted_extends s cfg key other change, rfl⟩

theorem extends_withNotices {cfg : PipelineConfig} (s : PipelineState) (key : Key) (change : List NoticeRow → List NoticeRow) :
    Extends cfg s (s.withNotices cfg key change) :=
  Extends.same rfl rfl rfl rfl

/-- A notice of flow code changes no emitted rows. -/
theorem extends_notify {cfg : PipelineConfig} (s : PipelineState) (key : Key) (id : NoticeId) (text : String) :
    Extends cfg s (s.notify cfg key id text) := by
  rcases notify_cases cfg s key id text with is | is <;> rw [is] <;> exact Extends.same rfl rfl rfl rfl

theorem extends_finishLife {cfg : PipelineConfig} (s : PipelineState) (key : Key) : Extends cfg s (s.finishLife cfg key) :=
  extends_withEmitted s key _

theorem Extends.mark {cfg : PipelineConfig} {s t : PipelineState} (h : Extends cfg s t) (key : Key) (rows : Nat) : Extends cfg s (t.mark key rows) :=
  h.trans (Extends.same rfl rfl rfl rfl)

theorem Extends.place {cfg : PipelineConfig} {s t : PipelineState} (h : Extends cfg s t) (key : Key) {fails : Bool} :
    Extends cfg s (t.place cfg key fails) :=
  h.trans (Extends.same rfl rfl rfl rfl)

theorem Extends.unmark {cfg : PipelineConfig} {s t : PipelineState} (h : Extends cfg s t) (key : Key) : Extends cfg s (t.unmark key) :=
  h.trans (Extends.same rfl rfl rfl rfl)

theorem Extends.unmarkEnded {cfg : PipelineConfig} {s t : PipelineState} (h : Extends cfg s t) (key : Key) : Extends cfg s (t.unmarkEnded key) :=
  h.trans (Extends.same rfl rfl rfl rfl)

theorem Extends.unmarkDeferred {cfg : PipelineConfig} {s t : PipelineState} (h : Extends cfg s t) (key : Key) : Extends cfg s (t.unmarkDeferred key) :=
  h.trans (Extends.same rfl rfl rfl rfl)

theorem extends_handle (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (event : QueueEvent) :
    Extends cfg s (handle cfg env s event) := by
  cases event with
  | queued task => exact extends_withNotices _ _ _
  | start task attempt running slots =>
    simp only [handle]
    split
    · split
      · exact (extends_withEmitted s task.key _).place _
      · exact (Extends.refl s).place _
    refine (Extends.mark ?_ _ _).place _
    split
    · exact (extends_withEmitted s task.key _).trans (Extends.same rfl rfl rfl rfl)
    · exact Extends.refl s
  | result result attempt => exact Extends.same rfl rfl rfl rfl
  | ended result attempt => exact (((extends_finishLife s _).trans (extends_withNotices _ _ _)).unmarkEnded _).place _
  | deferred task cause => exact (((extends_finishLife s _).trans (extends_withNotices _ _ _)).unmarkDeferred _).place _
  | finished result => exact Extends.same rfl rfl rfl rfl
  | asked task number =>
    show Extends cfg s (s.wakeAnswered cfg task.key number)
    rw [wakeAnswered_shape]
    exact Extends.same rfl rfl rfl rfl
  | continued => exact Extends.refl s
  | duplicateKeyRefused => exact Extends.refl s
  | retry => exact Extends.refl s
  | throttle => exact Extends.refl s

theorem extends_handleAll (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (events : List QueueEvent) (s : PipelineState), Extends cfg s (events.foldl (handle cfg env) s) := by
  intro events
  induction events with
  | nil => intro s; exact Extends.refl s
  | cons event rest ih => intro s; exact (extends_handle cfg env s event).trans (ih _)

theorem extends_withQueue (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (q : QueueState) :
    Extends cfg s (s.withQueue cfg env q) := by
  unfold withQueue
  exact (Extends.same (s := s) (t := { s with queue := q }) rfl rfl rfl rfl).trans (extends_handleAll cfg env _ _)

theorem extends_tellCancel (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) :
    Extends cfg s (s.tellCancel cfg env key) := by
  unfold tellCancel
  dsimp only
  split
  · exact ((extends_withQueue cfg env s _).trans (extends_withNotices _ key Notices.close)).trans (Extends.same rfl rfl rfl rfl)
  · exact extends_withQueue cfg env s _

theorem extends_cancelTask (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) (reason : String) :
    Extends cfg s (s.cancelTask cfg env key reason cause).1 :=
  cancelTask_induct (Extends cfg s ·) (Extends.refl s) fun c =>
    (Extends.same (s := s) (t := { s with cancels := c }) rfl rfl rfl rfl).trans (extends_tellCancel cfg env _ key)

theorem extends_cancelOne (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) :
    Extends cfg s (s.cancelOne cfg env key) :=
  extends_cancelTask cfg env s key unawaitedReason

theorem extends_cancelEach (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), Extends cfg s (keys.foldl (cancelOne cfg env) s) := by
  intro keys
  induction keys with
  | nil => intro s; exact Extends.refl s
  | cons key rest ih => intro s; exact (extends_cancelOne cfg env s key).trans (ih _)

theorem extends_drive (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (driver : FlowDriverState)
    (made : List Task) : Extends cfg s (s.drive cfg env driver made) := by
  unfold drive
  dsimp only
  refine Extends.trans ?_ (extends_cancelEach cfg env _ _)
  exact (Extends.same (s := s) (t := (s.withDriver cfg env driver)) rfl rfl rfl rfl).trans (extends_withQueue cfg env _ _)

theorem extends_poll {cfg : PipelineConfig} (s : PipelineState) (key : Key) : Extends cfg s (s.poll cfg key) := by
  unfold poll
  split
  · exact Extends.refl s
  · split
    · exact Extends.same rfl rfl rfl rfl
    · exact Extends.refl s

theorem extends_emit {cfg : PipelineConfig} (s : PipelineState) (key : Key) (cap : Option Nat) (attempt : Nat) (session : String) :
    Extends cfg s (s.withEmitted cfg key fun log => (Emitted.emit cap attempt session log).1) :=
  extends_withEmitted s key _

/-! ## The queue of a run keeps `Starts` -/

/-- A step about the questions that changes only the driver's questions, the notices logs and
whether the answers the queued tasks wait for came. -/
theorem AsksStep.extends {cfg : PipelineConfig} {s t : PipelineState} (step : AsksStep s t) : Extends cfg s t := by
  rw [step.shape]; exact Extends.same rfl rfl rfl rfl

/-- `Starts` of the queue of `s`, with the resume's skip in `s` as what `skip` accepted. -/
def QueueStarts (s : PipelineState) (cfg : PipelineConfig) : Prop :=
  s.queue.Starts (s.Accepted cfg)

/-- The queue's skip in a step of the run is the resume's. -/
theorem queueEnv_accepted {cfg : PipelineConfig} (s : PipelineState) (env : PipelineEnv) :
    ∀ task, (s.queueEnv cfg env).skip task = true → s.Accepted cfg task :=
  fun _ skips => ⟨env, skips⟩

theorem queueStarts_withQueue {s : PipelineState} {q : QueueState} (cfg : PipelineConfig)
    (h : q.Starts (s.Accepted cfg)) (env : PipelineEnv) : (s.withQueue cfg env q).QueueStarts cfg := by
  unfold QueueStarts
  exact (withQueue_queue cfg env s q).keeps (fun _ key question starts => starts.wake key question)
    (h.mono fun _ accepted => (extends_withQueue cfg env s q).accepted accepted)

/-- A step that only wakes waiting tasks of the queue keeps it. -/
theorem QueueStarts.woken {cfg : PipelineConfig} {s t : PipelineState} (h : s.QueueStarts cfg) (woken : Woken s.queue t.queue)
    (ext : Extends cfg s t) : t.QueueStarts cfg := by
  unfold QueueStarts
  exact woken.keeps (fun _ key question starts => starts.wake key question)
    (h.mono fun _ accepted => ext.accepted accepted)

theorem QueueStarts.later {cfg : PipelineConfig} {s t : PipelineState} (h : s.QueueStarts cfg) (queue : t.queue = s.queue) (ext : Extends cfg s t) :
    t.QueueStarts cfg := by
  unfold QueueStarts
  rw [queue]
  exact h.mono fun _ accepted => ext.accepted accepted

theorem QueueStarts.tellCancel {cfg : PipelineConfig} {s : PipelineState} (h : s.QueueStarts cfg) (env : PipelineEnv)
    (key : Key) : (s.tellCancel cfg env key).QueueStarts cfg := by
  have moved := queueStarts_withQueue cfg (h.cancel (queueEnv_accepted (cfg := cfg) s env) key) env
  unfold PipelineState.tellCancel
  dsimp only
  split
  · exact moved.later rfl ((extends_withNotices _ key Notices.close).trans (Extends.same rfl rfl rfl rfl))
  · exact moved

theorem QueueStarts.cancelTask {cfg : PipelineConfig} {s : PipelineState} (h : s.QueueStarts cfg) (env : PipelineEnv)
    (key : Key) (reason : String) : (s.cancelTask cfg env key reason cause).1.QueueStarts cfg :=
  cancelTask_induct (·.QueueStarts cfg) h fun c =>
    QueueStarts.tellCancel (s := { s with cancels := c }) (h.later rfl (Extends.same rfl rfl rfl rfl)) env key

theorem QueueStarts.cancelOne {cfg : PipelineConfig} {s : PipelineState} (h : s.QueueStarts cfg) (env : PipelineEnv)
    (key : Key) : (s.cancelOne cfg env key).QueueStarts cfg :=
  h.cancelTask env key unawaitedReason

theorem QueueStarts.cancelEach (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), s.QueueStarts cfg → (keys.foldl (PipelineState.cancelOne cfg env) s).QueueStarts cfg := by
  intro keys
  induction keys with
  | nil => intro s h; exact h
  | cons key rest ih => intro s h; exact ih _ (h.cancelOne env key)

theorem QueueStarts.drive {cfg : PipelineConfig} {s : PipelineState} (h : s.QueueStarts cfg) (env : PipelineEnv)
    (driver : FlowDriverState) (made : List Task) : (PipelineState.drive cfg env s driver made).QueueStarts cfg := by
  unfold PipelineState.drive
  dsimp only
  have moved : (s.withDriver cfg env driver : PipelineState).QueueStarts cfg := h
  exact QueueStarts.cancelEach cfg env _ _
    (queueStarts_withQueue cfg (QueueState.Starts.extend (queueEnv_accepted (cfg := cfg) _ env) _ _ moved) env)

/-- In every state a run reaches, the queue keeps `Starts`, with the resume's skip as what
`skip` accepted: every task whose result is `skipped` is one the resume's skip accepts, with the
answers of the outside of the step in which the queue asked it. -/
theorem Reachable.starts {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) : s.QueueStarts cfg := by
  induction h with
  | start => exact QueueState.starts_empty ((initial cfg).Accepted cfg)
  | @called _ _ s env call decl unit asked after params node _ made _ ih =>
    rw [taskCall_called made]
    exact QueueStarts.drive (s := { s with graph := (s.graphCall call decl unit asked after params).1, made := env.task :: s.made }) ih env _ _
  | @refused _ _ s env call decl unit asked after params why _ refused ih =>
    rw [taskCall_refused refused]
    exact ih
  | createTop env _ ih => exact ih.drive env _ _
  | create env _ _ _ ih => exact ih.drive env _ _
  | wait env _ _ _ _ ih => exact ih.drive env _ _
  | give env _ ih => exact ih.drive env _ _
  | cancelled env _ _ ih => exact ih.drive env _ _
  | ended env _ _ _ ih => exact ih.drive env _ _
  | closeStuck env _ _ ih => exact ih.drive env _ _
  | endStuck env _ _ ih => exact ih.drive env _ _
  | cancelRest env _ ih => exact ih.drive env _ _
  | closeRest env _ ih => exact ih.drive env _ _
  | read env _ _ _ _ ih => exact ih.drive env _ _
  | nextItem env _ _ _ ih => exact ih.drive env _ _
  | arrivals env _ _ _ _ ih => exact ih.drive env _ _
  | addSource env _ _ _ _ ih => exact ih.drive env _ _
  | nextArrival env _ _ _ ih => exact ih.drive env _ _
  | closeArrivals env _ _ ih => exact ih.drive env _ _
  | started env _ _ _ ih => exact ih.drive env _ _
  | @pass _ _ s env reached ih =>
    exact queueStarts_withQueue cfg (ih.pass (queueEnv_accepted s env) reached.components.queue.idsOnce cfg.queue env.now) env
  | @done _ _ s env id outcome waitS _ _ unskipped _ _ _ _ ih =>
    exact queueStarts_withQueue cfg (ih.done (queueEnv_accepted s env) cfg.queue env.now id outcome waitS unskipped) env
  | @giveUp _ _ s env _ ih => exact queueStarts_withQueue cfg (ih.giveUp (queueEnv_accepted s env)) env
  | take key _ _ _ _ _ ih => exact ih.later rfl (extends_withNotices _ _ _)
  | ask key _ _ _ _ ih => exact ih.later rfl (extends_withNotices _ _ _)
  | emit key attempt session _ _ _ ih => exact ih.later rfl (extends_emit _ _ _ _ _)
  | poll key _ _ _ ih => exact ih.later (by unfold PipelineState.poll; split <;> (try split) <;> rfl) (extends_poll _ _)
  | personNotice key text _ ih => exact ih.later rfl (extends_withNotices _ _ _)
  | notify key id text _ ih => exact ih.later (notify_queue _ _ _ _ _) (extends_notify _ _ _ _)
  | reserve _ _ _ _ ih => exact ih
  | stop _ ih => exact ih
  | settle _ _ _ _ ih => exact ih
  | question key _ _ _ _ _ _ ih => exact ih.later rfl (extends_withEmitted _ _ _)
  | @pollAsk _ _ s key written _ _ _ ih =>
    exact ih.woken (pollAsk_step cfg s key written).woken (pollAsk_step cfg s key written).extends
  | handAnswer key _ _ _ _ _ _ ih => exact ih.later rfl (extends_withNotices _ _ _)
  | @answer _ _ s key number text _ ih =>
    exact ih.woken (answer_step cfg s key number text).woken (answer_step cfg s key number text).extends
  | @closeAsked _ _ s env ready now lost _ ih =>
    exact ih.woken (closeAsked_step cfg s env ready now lost).woken (closeAsked_step cfg s env ready now lost).extends
  | awaitOutcome env _ _ _ _ _ _ ih => exact ih.drive env _ _
  | @deadline _ _ s env call seconds inside _ ih =>
    rcases deadline_cases cfg env s call seconds inside with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih
    · exact ih.drive env _ _
  | clock env _ ih => exact ih.drive env _ _
  | attach env _ ih => exact ih.drive env _ _
  | dueRecorded env _ ih => exact ih.drive env _ _
  | readNotices _ _ ih => exact ih.later rfl (Extends.same rfl rfl rfl rfl)
  | cancelTask env key reason _ _ ih => exact ih.cancelTask env key reason
  | resume env appending _ _ _ _ => exact QueueState.starts_empty (Accepted _ cfg)

/-- In every state a run reaches, a task whose result the queue's log shows `skipped` is one the
resume's skip accepts, with the answers of the outside of the step in which the queue asked it:
no runner returns `skipped`, and the queue's skip is the resume's. -/
theorem Reachable.skipped_accepted {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) {result : TaskResult}
    (finished : QueueEvent.finished result ∈ s.queue.log) (skipped : result.stop = Stop.skipped) :
    ∃ env, (s.queueEnv cfg env).skip result.task = true :=
  (h.starts.finished result finished skipped).2

/-! ## The queue's log speaks of one task of each key -/

/-- What the theorems read of a queue's log: the tasks of one key have one id; each task
finished once at most and started its first attempt once at most; and a task whose result is
`skipped` never started. -/
structure LogOk (log : List QueueEvent) : Prop where
  keyed : ∀ e ∈ log, ∀ e' ∈ log, e.task.key = e'.task.key → e.task.id = e'.task.id
  finished : ∀ id, finishedOf id log ≤ 1
  first : ∀ id, firstStartsOf id log ≤ 1
  skipped : ∀ result, QueueEvent.finished result ∈ log → result.stop = Stop.skipped → startsOf result.task.id log = 0

/-- In every state a run reaches, when the ids `uuid4` made in the current invocation do not
collide, the queue's log speaks of one task of each key. -/
theorem Reachable.logOk {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) : LogOk s.queue.log := by
  have wired := h.wired apart
  have starts := h.starts
  refine ⟨fun e held e' held' same => ?_, h.components.queue.finished_once, starts.first,
    fun r held skipped => (starts.finished r held skipped).1⟩
  have a := (wired.given.log e held).1.2.1.drawn
  have b := (wired.given.log e' held').1.2.1.drawn
  rw [same] at a
  have pairs := eq_of_nodup_map (·.2) h.keys_drawn a b rfl
  simp only [Prod.mk.injEq] at pairs
  exact pairs.1

/-- The log shows no task of one key finished twice: once in what was seen, once more now. -/
theorem LogOk.finished_twice {L seen : List QueueEvent} (logOk : LogOk L) {result other : TaskResult}
    (within : QueueEvent.finished result :: seen <:+ L) (held : QueueEvent.finished other ∈ seen)
    (same : other.task.key = result.task.key) : False := by
  have ids : other.task.id = result.task.id := logOk.keyed (.finished other)
    (within.subset (List.mem_cons_of_mem _ held)) (.finished result) (within.subset List.mem_cons_self) same
  have before : 1 ≤ finishedOf result.task.id seen := List.countP_pos_iff.mpr ⟨_, held, by simp [ids]⟩
  have now : finishedOf result.task.id (QueueEvent.finished result :: seen) = finishedOf result.task.id seen + 1 := by
    simp [finishedOf]
  have le : finishedOf result.task.id (QueueEvent.finished result :: seen) ≤ finishedOf result.task.id L :=
    within.sublist.countP_le
  have := logOk.finished result.task.id
  omega

/-- The log shows no task of one key start its first attempt twice. -/
theorem LogOk.first_twice {L seen : List QueueEvent} (logOk : LogOk L) {task other : Task} {running slots running' slots' : Nat}
    (within : QueueEvent.start task 1 running slots :: seen <:+ L) (held : QueueEvent.start other 1 running' slots' ∈ seen)
    (same : other.key = task.key) : False := by
  have ids : other.id = task.id := logOk.keyed (.start other 1 running' slots')
    (within.subset (List.mem_cons_of_mem _ held)) (.start task 1 running slots) (within.subset List.mem_cons_self) same
  have before : 1 ≤ firstStartsOf task.id seen := List.countP_pos_iff.mpr ⟨_, held, by simp [ids]⟩
  have now : firstStartsOf task.id (QueueEvent.start task 1 running slots :: seen) = firstStartsOf task.id seen + 1 := by
    simp [firstStartsOf]
  have le : firstStartsOf task.id (QueueEvent.start task 1 running slots :: seen) ≤ firstStartsOf task.id L :=
    within.sublist.countP_le
  have := logOk.first task.id
  omega

/-- The log shows no start of a task of the key of a task whose result is `skipped`. -/
theorem LogOk.skipped_unstarted {L : List QueueEvent} (logOk : LogOk L) {result : TaskResult} {task : Task}
    {attempt running slots : Nat} (finished : QueueEvent.finished result ∈ L) (skipped : result.stop = Stop.skipped)
    (started : QueueEvent.start task attempt running slots ∈ L) (same : task.key = result.task.key) : False := by
  have ids : task.id = result.task.id := logOk.keyed _ started _ finished same
  have some : 0 < startsOf result.task.id L := List.countP_pos_iff.mpr ⟨_, started, by simp [ids]⟩
  have := logOk.skipped result finished skipped
  omega

/-! ## The rows the driver gives of each key -/

/-- What holds of the rows of each key, with `log` the events of the queue the run handled. The
rows the driver gave and keeps to give are at most what the poll gave it, until a result of the
key came, and at most what each result counts after; the poll gave the driver at most the rows
of the key's current life, and no row of a key with no `polled` entry. A result counts the rows
the life a skipped task's row names holds, for a key with no `polled` entry, or for any other
result, at most the rows of the key's current life with a `polled` entry and none without. Each
result came from a task the log shows finished, with its stop; a key has a `polled` entry only
when the log shows its task start; and `polled` has one entry of each key. -/
structure RowsOk (cfg : PipelineConfig) (log : List QueueEvent) (s : PipelineState) : Prop where
  given : ∀ key, (s.driver.resultsOf key = [] → s.driver.rowsGiven key + s.driver.kept.count (key, .row) ≤ s.polledOf key)
    ∧ ∀ r ∈ s.driver.resultsOf key, s.driver.rowsGiven key + s.driver.kept.count (key, .row) ≤ r.emitted
  polled : ∀ key, (s.polled.lookup key).isSome = true → s.polledOf key ≤ lifeRows (s.emittedOf cfg key)
  quiet : ∀ key, (s.polled.lookup key).isSome = false → ∀ what, (key, what) ∉ s.driver.kept
  counts : ∀ key, ∀ r ∈ s.driver.resultsOf key,
    (r.stop = Stop.skipped ∧ r.emitted = s.skipCount cfg key ∧ (s.polled.lookup key).isSome = false)
      ∨ (r.stop ≠ Stop.skipped
        ∧ r.emitted ≤ if (s.polled.lookup key).isSome then lifeRows (s.emittedOf cfg key) else 0)
  came : ∀ key, ∀ r ∈ s.driver.resultsOf key,
    ∃ result, QueueEvent.finished result ∈ log ∧ result.task.key = key ∧ result.stop = r.stop
  started : ∀ key, (s.polled.lookup key).isSome = true →
    ∃ task attempt running slots, QueueEvent.start task attempt running slots ∈ log ∧ task.key = key
  polledOnce : (s.polled.map (·.1)).Nodup
  ended : s.LogsEnded
  asked : ∀ key, ∀ r ∈ s.driver.resultsOf key,
    (r.stop = Stop.skipped → r.asks = s.skipAsks cfg key)
      ∧ (r.stop ≠ Stop.skipped → r.asks.length ≤ if (s.polled.lookup key).isSome then lifeAsks (s.emittedOf cfg key) else 0)

theorem RowsOk.mono {cfg : PipelineConfig} {log more : List QueueEvent} {s : PipelineState} (h : RowsOk cfg log s) (sub : ∀ e ∈ log, e ∈ more) :
    RowsOk cfg more s :=
  ⟨h.given, h.polled, h.quiet, h.counts,
    fun key r held => (h.came key r held).imp fun _ ⟨mem, its⟩ => ⟨sub _ mem, its⟩,
    fun key has => (h.started key has).imp fun _ ⟨attempt, running, slots, mem, its⟩ => ⟨attempt, running, slots, sub _ mem, its⟩,
    h.polledOnce, h.ended, h.asked⟩

/-- A state with the driver, the `polled` entries, the emitted rows and the journal's last rows
of `s`, whose logs' last lines are ended. -/
theorem RowsOk.same {cfg : PipelineConfig} {log : List QueueEvent} {s t : PipelineState} (h : RowsOk cfg log s) (driver : t.driver = s.driver)
    (polled : t.polled = s.polled) (emitted : t.emitted = s.emitted) (lastRows : t.lastRows = s.lastRows)
    (notices : t.notices = s.notices) : RowsOk cfg log t := by
  have pol : ∀ key, t.polledOf key = s.polledOf key := fun key => by simp [polledOf, polled]
  have em : ∀ key, t.emittedOf cfg key = s.emittedOf cfg key := fun key => by simp [emittedOf, emittedLog, emitted]
  have skip : ∀ key, t.skipCount cfg key = s.skipCount cfg key := fun key => by simp [skipCount, lastRows, em]
  have skipAsk : ∀ key, t.skipAsks cfg key = s.skipAsks cfg key := fun key => by simp [skipAsks, lastRows, em]
  refine ⟨fun key => ?_, fun key has => ?_, fun key has => ?_, fun key r held => ?_, fun key r held => ?_,
    fun key has => ?_, ?_, h.ended.same notices emitted, fun key r held => ?_⟩
  · rw [driver, pol]; exact h.given key
  · rw [pol, em]; rw [polled] at has; exact h.polled key has
  · rw [driver]; rw [polled] at has; exact h.quiet key has
  · rw [driver] at held
    rw [skip, em, polled]
    exact h.counts key r held
  · rw [driver] at held; exact h.came key r held
  · rw [polled] at has; exact h.started key has
  · rw [polled]; exact h.polledOnce
  · rw [driver] at held
    rw [skipAsk, em, polled]
    exact h.asked key r held

/-- A change of one key's emitted rows log that keeps at least the rows of its current life
when the key has a `polled` entry, and changes no count of a life of a key with results and no
`polled` entry. -/
theorem RowsOk.withEmitted {cfg : PipelineConfig} {log : List QueueEvent} {s : PipelineState} (h : RowsOk cfg log s) (key : Key)
    (change : List EmittedRow → List EmittedRow) (prefixes : ∀ log, log <+: change log)
    (grows : (s.polled.lookup key).isSome = true → lifeRows (s.emittedOf cfg key) ≤ lifeRows (change (s.emittedOf cfg key)))
    (kept : (s.polled.lookup key).isSome = false →
      s.driver.resultsOf key = []
        ∨ ∀ life, Emitted.countOf life (change (s.emittedOf cfg key)) = Emitted.countOf life (s.emittedOf cfg key))
    (asksGrow : (s.polled.lookup key).isSome = true → lifeAsks (s.emittedOf cfg key) ≤ lifeAsks (change (s.emittedOf cfg key)))
    (asksKept : (s.polled.lookup key).isSome = false →
      s.driver.resultsOf key = []
        ∨ ∀ life, Emitted.asksAfterOf life (change (s.emittedOf cfg key)) = Emitted.asksAfterOf life (s.emittedOf cfg key)) :
    RowsOk cfg log (s.withEmitted cfg key change) := by
  have em : ∀ other, (s.withEmitted cfg key change).emittedOf cfg other
      = if other = key then change (s.emittedOf cfg key) else s.emittedOf cfg other := fun other =>
    emittedOf_change h.ended cfg key other change prefixes
  have pol : ∀ other, (s.withEmitted cfg key change).polledOf other = s.polledOf other := fun _ => rfl
  refine ⟨fun other => h.given other, fun other has => ?_, h.quiet, fun other r held => ?_, h.came, h.started,
    h.polledOnce, h.ended.withEmitted cfg key change, fun other r held => ?_⟩
  · rw [pol, em]
    split
    · rename_i same
      subst same
      exact Nat.le_trans (h.polled other has) (grows has)
    · exact h.polled other has
  · change r ∈ s.driver.resultsOf other at held
    have before := h.counts other r held
    show (r.stop = Stop.skipped ∧ r.emitted = (s.withEmitted cfg key change).skipCount cfg other
        ∧ (s.polled.lookup other).isSome = false)
      ∨ (r.stop ≠ Stop.skipped ∧ r.emitted ≤ if (s.polled.lookup other).isSome
        then lifeRows ((s.withEmitted cfg key change).emittedOf cfg other) else 0)
    by_cases same : other = key
    · subst same
      cases noted : (s.polled.lookup other).isSome
      · rcases kept noted with none_ | unchanged
        · rw [none_] at held; cases held
        · have skip : (s.withEmitted cfg other change).skipCount cfg other = s.skipCount cfg other := by
            simp only [skipCount, em, ↓reduceIte, unchanged]
            rfl
          rw [skip]
          rw [noted] at before
          exact before
      · rcases before with ⟨_, _, unpolled⟩ | ⟨run, within⟩
        · rw [noted] at unpolled; cases unpolled
        · refine Or.inr ⟨run, ?_⟩
          rw [noted] at within
          simp only [↓reduceIte] at within ⊢
          rw [em, ite_eq_left rfl]
          exact Nat.le_trans within (grows noted)
    · have skip : (s.withEmitted cfg key change).skipCount cfg other = s.skipCount cfg other := by
        simp only [skipCount, em, same, ↓reduceIte]
        rfl
      rw [skip, em, ite_eq_right same]
      exact before
  · change r ∈ s.driver.resultsOf other at held
    have before := h.asked other r held
    show (r.stop = Stop.skipped → r.asks = (s.withEmitted cfg key change).skipAsks cfg other)
      ∧ (r.stop ≠ Stop.skipped → r.asks.length ≤ if (s.polled.lookup other).isSome
        then lifeAsks ((s.withEmitted cfg key change).emittedOf cfg other) else 0)
    by_cases same : other = key
    · subst same
      cases noted : (s.polled.lookup other).isSome
      · rcases asksKept noted with none_ | unchanged
        · rw [none_] at held; cases held
        · have skip : (s.withEmitted cfg other change).skipAsks cfg other = s.skipAsks cfg other := by
            simp only [skipAsks, em, ↓reduceIte, unchanged]
            rfl
          rw [skip]
          rw [noted] at before
          exact before
      · refine ⟨fun skipped => ?_, fun run => ?_⟩
        · exfalso
          rcases h.counts other r held with ⟨_, _, unpolled⟩ | ⟨run, _⟩
          · rw [noted] at unpolled; cases unpolled
          · exact run skipped
        · have within := before.2 run
          rw [noted] at within
          simp only [↓reduceIte] at within ⊢
          rw [em, ite_eq_left rfl]
          exact Nat.le_trans within (asksGrow noted)
    · have skip : (s.withEmitted cfg key change).skipAsks cfg other = s.skipAsks cfg other := by
        simp only [skipAsks, em, same, ↓reduceIte]
        rfl
      rw [skip, em, ite_eq_right same]
      exact before

theorem lifeRows_finish (log : List EmittedRow) : lifeRows (Emitted.finish log) = lifeRows log := by
  rcases Emitted.finish_log log with same | ⟨life, _, _, is⟩
  · rw [same]
  · rw [is]
    unfold lifeRows
    rw [Emitted.currentLife_ended]
    split
    · rfl
    · simp [Emitted.rowsOf]

theorem lifeRows_emit (cap : Option Nat) (attempt : Nat) (session : String) (log : List EmittedRow) :
    lifeRows log ≤ lifeRows (Emitted.emit cap attempt session log).1 := by
  rcases Emitted.emit_log cap attempt session log with same | ⟨life, current, _, _, is⟩
  · rw [same]; exact Nat.le_refl _
  · rw [is]
    unfold lifeRows
    rw [Emitted.currentLife_emitted, current]
    simp [Emitted.rowsOf]

theorem lifeAsks_finish (log : List EmittedRow) : lifeAsks (Emitted.finish log) = lifeAsks log := by
  rcases Emitted.finish_log log with same | ⟨life, _, _, is⟩
  · rw [same]
  · rw [is]
    unfold lifeAsks
    rw [Emitted.currentLife_ended]
    split
    · rfl
    · simp [Emitted.asksOf]

theorem lifeAsks_emit (cap : Option Nat) (attempt : Nat) (session : String) (log : List EmittedRow) :
    lifeAsks (Emitted.emit cap attempt session log).1 = lifeAsks log := by
  rcases Emitted.emit_log cap attempt session log with same | ⟨life, current, _, _, is⟩
  · rw [same]
  · rw [is]
    unfold lifeAsks
    rw [Emitted.currentLife_emitted]
    split
    · rfl
    · simp [Emitted.asksOf]

theorem lifeAsks_ask (cap : Option Nat) (attempt : Nat) (session : String) (same : Nat → Bool) (log : List EmittedRow) :
    lifeAsks log ≤ lifeAsks (Emitted.ask cap attempt session same log).1 := by
  rcases Emitted.ask_log cap attempt session same log with same' | ⟨life, current, _, _, _, is⟩
  · rw [same']; exact Nat.le_refl _
  · rw [is]
    unfold lifeAsks
    rw [Emitted.currentLife_asked, current]
    simp [Emitted.asksOf]

theorem RowsOk.finishLife {cfg : PipelineConfig} {log : List QueueEvent} {s : PipelineState} (h : RowsOk cfg log s) (key : Key) :
    RowsOk cfg log (s.finishLife cfg key) := by
  unfold PipelineState.finishLife
  refine h.withEmitted key _ (finishLife_grows s key) (fun noted => ?_) (fun noted => Or.inr ?_) (fun noted => ?_)
    (fun noted => Or.inr ?_)
  · simp only [noted, ↓reduceIte, lifeRows_finish, Nat.le_refl]
  · simp [noted]
  · simp only [noted, ↓reduceIte, lifeAsks_finish, Nat.le_refl]
  · simp [noted]

/-- Of the current life, the questions' places are as many as its questions. -/
theorem lifeAsksAfter_length (log : List EmittedRow) : (lifeAsksAfter log).length = lifeAsks log := by
  unfold lifeAsksAfter lifeAsks
  cases Emitted.currentLife log <;> simp [Emitted.asksAfter_length]

theorem lifeAsksAfter_length_if (k : Key) (stop : Stop) (e : Nat) (c : Bool) (log : List EmittedRow) :
    (FlowResult.asks { key := k, stop := stop, emitted := e, asks := if c = true then lifeAsksAfter log else [] }).length
      = if c = true then lifeAsks log else 0 := by
  cases c <;> simp [lifeAsksAfter_length]

/-- A `began` row appended to the emitted rows log of a key with no `polled` entry, as a begin that
failed after its row reached the file writes it: no count of a life changes. -/
theorem RowsOk.began {cfg : PipelineConfig} {log : List QueueEvent} {s : PipelineState} (h : RowsOk cfg log s) (key : Key)
    (unpolled : (s.polled.lookup key).isSome = false) (fingerprint : String) (begun : Nat) :
    RowsOk cfg log (s.withEmitted cfg key (Emitted.begin fingerprint begun)) := by
  refine h.withEmitted key _ (Emitted.begin_prefix fingerprint begun) (fun noted => ?_) (fun _ => Or.inr fun life => ?_) (fun noted => ?_)
    fun _ => Or.inr fun life => ?_
  · rw [unpolled] at noted; cases noted
  · rcases Emitted.begin_log fingerprint begun (s.emittedOf cfg key) with same | ⟨_, is⟩
    · rw [same]
    · rw [is]; simp [Emitted.countOf, Emitted.endsOf]
  · rw [unpolled] at noted; cases noted
  · rcases Emitted.begin_log fingerprint begun (s.emittedOf cfg key) with same | ⟨_, is⟩
    · rw [same]
    · rw [is]
      simp [Emitted.asksAfterOf, Emitted.complete, Emitted.endsOf, Emitted.asksAfter_append, Emitted.afterFrom]

theorem RowsOk.withNotices {cfg : PipelineConfig} {log : List QueueEvent} {s : PipelineState} (h : RowsOk cfg log s) (key : Key)
    (change : List NoticeRow → List NoticeRow) : RowsOk cfg log (s.withNotices cfg key change) :=
  ⟨h.given, h.polled, h.quiet, h.counts, h.came, h.started, h.polledOnce, h.ended.withNotices cfg key change, h.asked⟩

/-- The run's read of a notices log changes nothing of the driver but its waits for an outcome, the
outcomes it gives and the `Arrivals` it wakes. -/
theorem RowsOk.readNotices {cfg : PipelineConfig} {log : List QueueEvent} {s : PipelineState} (h : RowsOk cfg log s)
    (key : Key) : RowsOk cfg log (s.readNotices cfg key) :=
  ⟨h.given, h.polled, h.quiet, h.counts, h.came, h.started, h.polledOnce, h.ended.same rfl rfl, h.asked⟩

theorem RowsOk.place {cfg : PipelineConfig} {log : List QueueEvent} {s : PipelineState} (h : RowsOk cfg log s) (key : Key)
    {fails : Bool} : RowsOk cfg log (s.place cfg key fails) := by
  rcases place_cases cfg s key fails with ⟨_, is⟩ | ⟨_, is⟩ <;> rw [is]
  · refine RowsOk.readNotices ?_ key
    exact h.same rfl rfl rfl rfl rfl
  · refine RowsOk.readNotices ?_ key
    exact (h.withNotices key _).same rfl rfl rfl rfl rfl

theorem RowsOk.notify {cfg : PipelineConfig} {log : List QueueEvent} {s : PipelineState} (h : RowsOk cfg log s) (key : Key)
    (id : NoticeId) (text : String) : RowsOk cfg log (s.notify cfg key id text) := by
  rcases notify_cases cfg s key id text with is | is <;> rw [is] <;> refine RowsOk.readNotices ?_ key
  · exact h.same rfl rfl rfl rfl rfl
  · exact (h.withNotices key _).same rfl rfl rfl rfl rfl

/-- The task of `key` starts and begins a new life of its emitted rows, when the key has no
`polled` entry and no result of it is `skipped`. -/
theorem RowsOk.begin {cfg : PipelineConfig} {log : List QueueEvent} {s : PipelineState} (h : RowsOk cfg log s) (key : Key) (event : QueueEvent)
    (told : ∃ task attempt running slots, event = .start task attempt running slots ∧ task.key = key)
    (unpolled : (s.polled.lookup key).isSome = false)
    (unskipped : ∀ r ∈ s.driver.resultsOf key, r.stop ≠ Stop.skipped)
    (change : List EmittedRow → List EmittedRow) (grows : ∀ log, log <+: change log) :
    RowsOk cfg (event :: log) ((s.withEmitted cfg key change).withPolled key 0) := by
  have em : ∀ other, ((s.withEmitted cfg key change).withPolled key 0).emittedOf cfg other
      = if other = key then change (s.emittedOf cfg key) else s.emittedOf cfg other := fun other =>
    emittedOf_change h.ended cfg key other change grows
  have look : ∀ other, (((s.withEmitted cfg key change).withPolled key 0).polled.lookup other)
      = if other = key then some 0 else s.polled.lookup other := fun other => lookup_set _ _ _ _
  have zero : s.polledOf key = 0 := by
    unfold polledOf
    cases found : s.polled.lookup key with
    | none => rfl
    | some _ => rw [found] at unpolled; cases unpolled
  refine ⟨fun other => ?_, fun other has => ?_, fun other has => ?_, fun other r held => ?_, fun other r held => ?_,
    fun other has => ?_, ?_, (h.ended.withEmitted cfg key _).same rfl rfl, fun other r held => ?_⟩
  · have before := h.given other
    unfold polledOf
    rw [look]
    by_cases same : other = key
    · subst same
      simp only [↓reduceIte, Option.getD_some]
      refine ⟨fun none_ => ?_, before.2⟩
      have := before.1 none_
      rw [zero] at this
      exact this
    · simp only [same, ↓reduceIte]
      exact before
  · unfold polledOf
    rw [look]
    rw [look] at has
    by_cases same : other = key
    · subst same; simp
    · simp only [same, ↓reduceIte] at has ⊢
      rw [em, ite_eq_right same]
      exact h.polled other has
  · rw [look] at has
    by_cases same : other = key
    · subst same; simp at has
    · simp only [same, ↓reduceIte] at has
      exact h.quiet other has
  · have before := h.counts other r held
    by_cases same : other = key
    · subst same
      rcases before with ⟨skipped, _, _⟩ | ⟨run, within⟩
      · exact absurd skipped (unskipped r held)
      · refine Or.inr ⟨run, ?_⟩
        rw [unpolled] at within
        simp only [Bool.false_eq_true, ↓reduceIte, Nat.le_zero] at within
        rw [within]
        exact Nat.zero_le _
    · have skip : ((s.withEmitted cfg key change).withPolled key 0).skipCount cfg other
          = s.skipCount cfg other := by
        simp only [skipCount, em, same, ↓reduceIte]
        rfl
      rw [skip, look, em]
      simp only [same, ↓reduceIte]
      exact before
  · exact (h.came other r held).imp fun _ ⟨mem, its⟩ => ⟨List.mem_cons_of_mem _ mem, its⟩
  · rw [look] at has
    by_cases same : other = key
    · subst same
      obtain ⟨task, attempt, running, slots, rfl, its⟩ := told
      exact ⟨task, attempt, running, slots, List.mem_cons_self, its⟩
    · simp only [same, ↓reduceIte] at has
      exact (h.started other has).imp fun _ ⟨attempt, running, slots, mem, its⟩ =>
        ⟨attempt, running, slots, List.mem_cons_of_mem _ mem, its⟩
  · show (((key, 0) :: s.polled.filter (·.1 != key)).map (·.1)).Nodup
    rw [List.map_cons, List.nodup_cons]
    refine ⟨fun mem => ?_, h.polledOnce.sublist (List.Sublist.map _ List.filter_sublist)⟩
    obtain ⟨entry, held, its⟩ := List.mem_map.mp mem
    have := (List.mem_filter.mp held).2
    simp [its] at this
  · have before := h.asked other r held
    by_cases same : other = key
    · subst same
      refine ⟨fun skipped => absurd skipped (unskipped r held), fun run => ?_⟩
      have within := before.2 run
      rw [unpolled] at within
      simp only [Bool.false_eq_true, ↓reduceIte, Nat.le_zero] at within
      rw [within]
      exact Nat.zero_le _
    · have skip : ((s.withEmitted cfg key change).withPolled key 0).skipAsks cfg other
          = s.skipAsks cfg other := by
        simp only [skipAsks, em, same, ↓reduceIte]
        rfl
      rw [skip, look, em]
      simp only [same, ↓reduceIte]
      exact before

/-- The driver keeps the result of a task that finished, the first of its key, and of a key
with no `polled` entry when it is `skipped`. -/
theorem RowsOk.followUp {cfg : PipelineConfig} {log : List QueueEvent} {s : PipelineState} (h : RowsOk cfg log s) (env : PipelineEnv)
    (result : TaskResult) (fresh : s.driver.resultsOf result.task.key = [])
    (unpolled : result.stop = Stop.skipped → (s.polled.lookup result.task.key).isSome = false) :
    RowsOk cfg (.finished result :: log)
      { s with driver := FlowDriverState.followUp s.replay s.driver (s.withCancel cfg (s.resultOf cfg env result)) } := by
  have frame := FlowDriverState.followUp_frame s.replay s.driver (s.withCancel cfg (s.resultOf cfg env result))
  have rowsGiven : ∀ key, (FlowDriverState.followUp s.replay s.driver (s.withCancel cfg (s.resultOf cfg env result))).rowsGiven key
      = s.driver.rowsGiven key := fun key => by simp [FlowDriverState.rowsGiven, frame.2.2.1]
  have kept : (FlowDriverState.followUp s.replay s.driver (s.withCancel cfg (s.resultOf cfg env result))).kept = s.driver.kept :=
    frame.2.2.2.1
  have key : (s.withCancel cfg (s.resultOf cfg env result)).key = result.task.key :=
    (withCancel_key s _).trans (resultOf_key s env result)
  have members : ∀ other r, r ∈ (FlowDriverState.followUp s.replay s.driver (s.withCancel cfg (s.resultOf cfg env result))).resultsOf other ↔
      r ∈ s.driver.resultsOf other ∨ (r = s.withCancel cfg (s.resultOf cfg env result) ∧ result.task.key = other) := by
    intro other r
    rw [FlowDriverState.followUp_resultsOf, key]
  -- What the result counts, by its stop.
  have counted : (result.stop = Stop.skipped ∧ (s.withCancel cfg (s.resultOf cfg env result)).emitted = s.skipCount cfg result.task.key
        ∧ (s.polled.lookup result.task.key).isSome = false)
      ∨ (result.stop ≠ Stop.skipped ∧ (s.withCancel cfg (s.resultOf cfg env result)).emitted
        = if (s.polled.lookup result.task.key).isSome then lifeRows (s.emittedOf cfg result.task.key) else 0) := by
    by_cases skipped : result.stop = Stop.skipped
    · exact Or.inl ⟨skipped, by rw [withCancel_emitted, resultOf_skipped s env result skipped], unpolled skipped⟩
    · exact Or.inr ⟨skipped, by rw [withCancel_emitted, resultOf_run s env result skipped]⟩
  have enough : s.polledOf result.task.key ≤ (s.withCancel cfg (s.resultOf cfg env result)).emitted := by
    rcases counted with ⟨_, _, none_⟩ | ⟨_, is⟩
    · unfold polledOf
      cases found : s.polled.lookup result.task.key with
      | none => exact Nat.zero_le _
      | some _ => rw [found] at none_; cases none_
    · rw [is]
      cases noted : (s.polled.lookup result.task.key).isSome
      · unfold polledOf
        cases found : s.polled.lookup result.task.key with
        | none => exact Nat.zero_le _
        | some _ => rw [found] at noted; cases noted
      · exact h.polled _ noted
  refine ⟨fun other => ?_, h.polled, fun other has => by rw [kept]; exact h.quiet other has, fun other r held => ?_,
    fun other r held => ?_, fun other has => ?_, h.polledOnce, h.ended.same rfl rfl, fun other r held => ?_⟩
  · show ((FlowDriverState.followUp s.replay s.driver (s.withCancel cfg (s.resultOf cfg env result))).resultsOf other = [] → _) ∧ _
    rw [rowsGiven, kept]
    have before := h.given other
    by_cases same : result.task.key = other
    · subst same
      refine ⟨fun empty => ?_, fun r held => ?_⟩
      · exfalso
        have mem := (members result.task.key (s.withCancel cfg (s.resultOf cfg env result))).mpr (Or.inr ⟨rfl, rfl⟩)
        rw [empty] at mem
        cases mem
      · rcases (members _ r).mp held with old | ⟨rfl, _⟩
        · rw [fresh] at old; cases old
        · exact Nat.le_trans (before.1 fresh) enough
    · refine ⟨fun empty => before.1 ?_, fun r held => before.2 r ?_⟩
      · rw [List.eq_nil_iff_forall_not_mem] at empty ⊢
        exact fun r held => empty r ((members other r).mpr (Or.inl held))
      · rcases (members other r).mp held with old | ⟨_, eq⟩
        · exact old
        · exact absurd eq same
  · rcases (members other r).mp held with old | ⟨rfl, its⟩
    · exact h.counts other r old
    · subst its
      rcases counted with ⟨skipped, is, none_⟩ | ⟨run, is⟩
      · exact Or.inl ⟨by rw [withCancel_stop, resultOf_stop]; exact skipped, is, none_⟩
      · exact Or.inr ⟨by rw [withCancel_stop, resultOf_stop]; exact run, Nat.le_of_eq is⟩
  · rcases (members other r).mp held with old | ⟨rfl, its⟩
    · exact (h.came other r old).imp fun _ ⟨mem, same⟩ => ⟨List.mem_cons_of_mem _ mem, same⟩
    · exact ⟨result, List.mem_cons_self, its, ((withCancel_stop s _).trans (resultOf_stop s env result)).symm⟩
  · exact (h.started other has).imp fun _ ⟨attempt, running, slots, mem, its⟩ =>
      ⟨attempt, running, slots, List.mem_cons_of_mem _ mem, its⟩
  · rcases (members other r).mp held with old | ⟨rfl, its⟩
    · exact h.asked other r old
    · subst its
      refine ⟨fun skipped => ?_, fun run => ?_⟩
      · rw [withCancel_stop, resultOf_stop] at skipped
        rw [withCancel_asks, resultOf_skipped s env result skipped]
        rfl
      · rw [withCancel_stop, resultOf_stop] at run
        rw [withCancel_asks, resultOf_run s env result run]
        rw [lifeAsksAfter_length_if]
        exact Nat.le_refl _

/-- What the run does with one event of the queue, whose log, as the run has seen it with that
event, is a part of a log that speaks of one task of each key. -/
theorem RowsOk.handle {cfg : PipelineConfig} {L seen : List QueueEvent} {s : PipelineState} (h : RowsOk cfg seen s)
    (env : PipelineEnv) (logOk : LogOk L) (event : QueueEvent) (within : event :: seen <:+ L) :
    RowsOk cfg (event :: seen) (handle cfg env s event) := by
  have mono := h.mono (more := event :: seen) fun _ mem => List.mem_cons_of_mem _ mem
  cases event with
  | queued task => exact mono.withNotices _ _
  | duplicateKeyRefused => exact mono
  | retry => exact mono
  | throttle => exact mono
  | result result attempt => exact mono.same rfl rfl rfl rfl rfl
  | ended result attempt =>
    exact (RowsOk.same (s := (s.finishLife cfg result.task.key).withNotices cfg result.task.key Notices.close)
      (t := ((s.finishLife cfg result.task.key).withNotices cfg result.task.key Notices.close).unmarkEnded result.task.key)
      ((mono.finishLife _).withNotices _ _) rfl rfl rfl rfl rfl).place _
  | deferred task cause =>
    exact (RowsOk.same (s := (s.finishLife cfg task.key).withNotices cfg task.key Notices.close)
      (t := ((s.finishLife cfg task.key).withNotices cfg task.key Notices.close).unmarkDeferred task.key)
      ((mono.finishLife _).withNotices _ _) rfl rfl rfl rfl rfl).place _
  | start task attempt running slots =>
    simp only [PipelineState.handle]
    split
    · rename_i failed
      split
      · refine (mono.began task.key ?_ task.fingerprint _).place _
        simp only [Bool.and_eq_true, unbegun, Option.isNone_iff_eq_none] at failed
        rw [failed.1.2]
        rfl
      · exact mono.place _
    refine (RowsOk.same (s := if s.unbegun cfg task.key then s.beginLife cfg task else s)
      (t := (if s.unbegun cfg task.key then s.beginLife cfg task else s).mark task.key
        (journalRows cfg.format s.journal).length) ?_ rfl rfl rfl rfl rfl).place _
    split
    · rename_i first
      refine RowsOk.same (h.begin task.key _ ⟨task, attempt, running, slots, rfl, rfl⟩ ?_ ?_ _ (beginRows_prefix _ task _))
        rfl rfl rfl rfl rfl
      · simp only [unbegun, Bool.and_eq_true, Option.isNone_iff_eq_none] at first
        rw [first.2]
        rfl
      · intro r held skipped
        obtain ⟨result, mem, its, stop⟩ := h.came task.key r held
        exact logOk.skipped_unstarted (within.subset (List.mem_cons_of_mem _ mem)) (stop.trans skipped)
          (within.subset List.mem_cons_self) its.symm
    · exact mono
  | asked task number =>
    show RowsOk cfg (.asked task number :: seen) (s.wakeAnswered cfg task.key number)
    rw [wakeAnswered_shape]
    exact mono.same rfl rfl rfl rfl rfl
  | continued => exact mono
  | finished result =>
    refine h.followUp env result ?_ fun skipped => ?_
    · rw [List.eq_nil_iff_forall_not_mem]
      intro r held
      obtain ⟨other, mem, its, _⟩ := h.came _ r held
      exact logOk.finished_twice within mem its
    · cases noted : (s.polled.lookup result.task.key).isSome
      · rfl
      · obtain ⟨task, attempt, running, slots, mem, its⟩ := h.started _ noted
        exact (logOk.skipped_unstarted (within.subset List.mem_cons_self) skipped
          (within.subset (List.mem_cons_of_mem _ mem)) its).elim

theorem RowsOk.handleAll {L : List QueueEvent} (cfg : PipelineConfig) (env : PipelineEnv) (logOk : LogOk L) :
    ∀ (events seen : List QueueEvent) (s : PipelineState), RowsOk cfg seen s → events.reverse ++ seen <:+ L →
      RowsOk cfg (events.reverse ++ seen) (events.foldl (PipelineState.handle cfg env) s) := by
  intro events
  induction events with
  | nil => intro seen s h _; simpa using h
  | cons event rest ih =>
    intro seen s h within
    have order : (event :: rest).reverse ++ seen = rest.reverse ++ (event :: seen) := by simp
    rw [order] at within ⊢
    exact ih _ _ (h.handle env logOk event ((List.suffix_append _ _).trans within)) within

/-- A call of the queue that took it to `q`, whose log is a part of a log that speaks of one
task of each key, then the handling of what it added to its log. -/
theorem RowsOk.withQueue {cfg : PipelineConfig} {L : List QueueEvent} {s : PipelineState} {q : QueueState}
    (h : RowsOk cfg s.queue.log s) (env : PipelineEnv) (grew : s.queue.log <:+ q.log) (logOk : LogOk L)
    (within : (s.withQueue cfg env q).queue.log <:+ L) :
    RowsOk cfg (s.withQueue cfg env q).queue.log (s.withQueue cfg env q) := by
  rw [withQueue_log] at within ⊢
  have log := addedEvents_suffix grew
  unfold PipelineState.withQueue
  rw [log] at within ⊢
  exact RowsOk.handleAll cfg env logOk _ _ _ (h.same (t := { s with queue := q }) rfl rfl rfl rfl rfl) within

/-! ## Each call of the run -/

theorem tellCancel_suffix (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) :
    s.queue.log <:+ (s.tellCancel cfg env key).queue.log := by
  unfold PipelineState.tellCancel
  dsimp only
  have moved : s.queue.log <:+ (s.withQueue cfg env (cancel (s.queueEnv cfg env) s.queue key).1).queue.log := by
    rw [withQueue_log]
    exact cancel_suffix _ _ _
  split
  · exact moved
  · exact moved

theorem cancelTask_suffix (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) (reason : String) :
    s.queue.log <:+ (s.cancelTask cfg env key reason cause).1.queue.log :=
  cancelTask_induct (s.queue.log <:+ ·.queue.log) (List.suffix_refl _) fun c =>
    tellCancel_suffix cfg env { s with cancels := c } key

theorem cancelOne_suffix (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) :
    s.queue.log <:+ (s.cancelOne cfg env key).queue.log :=
  cancelTask_suffix cfg env s key unawaitedReason

theorem cancelEach_suffix (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), s.queue.log <:+ (keys.foldl (PipelineState.cancelOne cfg env) s).queue.log := by
  intro keys
  induction keys with
  | nil => intro s; exact List.suffix_refl _
  | cons key rest ih => intro s; exact (cancelOne_suffix cfg env s key).trans (ih _)

theorem RowsOk.tellCancel {cfg : PipelineConfig} {L : List QueueEvent} {s : PipelineState} (h : RowsOk cfg s.queue.log s)
    (env : PipelineEnv) (key : Key) (logOk : LogOk L) (within : (s.tellCancel cfg env key).queue.log <:+ L) :
    RowsOk cfg (s.tellCancel cfg env key).queue.log (s.tellCancel cfg env key) := by
  unfold PipelineState.tellCancel at within ⊢
  dsimp only at within ⊢
  by_cases marked : s.cancelsRunning key = true
  · simp only [marked, ↓reduceIte] at within ⊢
    exact ((h.withQueue env (cancel_suffix _ _ _) logOk within).withNotices _ _).readNotices _
  · simp only [marked, Bool.false_eq_true, ↓reduceIte] at within ⊢
    exact h.withQueue env (cancel_suffix _ _ _) logOk within

theorem RowsOk.cancelTask {cfg : PipelineConfig} {L : List QueueEvent} {s : PipelineState} (h : RowsOk cfg s.queue.log s)
    (env : PipelineEnv) (key : Key) (reason : String) (logOk : LogOk L)
    (within : (s.cancelTask cfg env key reason cause).1.queue.log <:+ L) :
    RowsOk cfg (s.cancelTask cfg env key reason cause).1.queue.log (s.cancelTask cfg env key reason cause).1 := by
  revert within
  exact cancelTask_induct (fun t => t.queue.log <:+ L → RowsOk cfg t.queue.log t) (fun _ => h) fun c within =>
    RowsOk.tellCancel (s := { s with cancels := c }) (h.same rfl rfl rfl rfl rfl) env key logOk within

theorem RowsOk.cancelOne {cfg : PipelineConfig} {L : List QueueEvent} {s : PipelineState} (h : RowsOk cfg s.queue.log s)
    (env : PipelineEnv) (key : Key) (logOk : LogOk L) (within : (s.cancelOne cfg env key).queue.log <:+ L) :
    RowsOk cfg (s.cancelOne cfg env key).queue.log (s.cancelOne cfg env key) :=
  h.cancelTask env key unawaitedReason logOk within

theorem RowsOk.cancelEach {L : List QueueEvent} (cfg : PipelineConfig) (env : PipelineEnv) (logOk : LogOk L) :
    ∀ (keys : List Key) (s : PipelineState), RowsOk cfg s.queue.log s →
      (keys.foldl (PipelineState.cancelOne cfg env) s).queue.log <:+ L →
      RowsOk cfg (keys.foldl (PipelineState.cancelOne cfg env) s).queue.log (keys.foldl (PipelineState.cancelOne cfg env) s) := by
  intro keys
  induction keys with
  | nil => intro s h _; exact h
  | cons key rest ih =>
    intro s h within
    exact ih _ (h.cancelOne env key logOk ((cancelEach_suffix cfg env rest _).trans within)) within

/-- A call of the driver that took it to `driver`, with what the run gives the queue of it. -/
theorem RowsOk.drive {L : List QueueEvent} {s : PipelineState} (cfg : PipelineConfig) (env : PipelineEnv)
    {driver : FlowDriverState} (made : List Task) (h : RowsOk cfg s.queue.log (s.withDriver cfg env driver))
    (logOk : LogOk L) (within : (PipelineState.drive cfg env s driver made).queue.log <:+ L) :
    RowsOk cfg (PipelineState.drive cfg env s driver made).queue.log (PipelineState.drive cfg env s driver made) := by
  unfold PipelineState.drive at within ⊢
  dsimp only at within ⊢
  refine RowsOk.cancelEach cfg env logOk _ _ ?_ within
  exact RowsOk.withQueue (s := (s.withDriver cfg env driver)) h env (extend_suffix _ _ _) logOk
    ((cancelEach_suffix cfg env _ _).trans within)

/-- A call of the driver that gives and keeps the results and the rows as they were. -/
theorem RowsOk.sameRows {cfg : PipelineConfig} {log : List QueueEvent} {s : PipelineState} (h : RowsOk cfg log s) {env : PipelineEnv} {driver : FlowDriverState}
    (same : FlowDriverState.SameRows s.driver driver) : RowsOk cfg log (s.withDriver cfg env driver) := by
  have resultsOf : ∀ key, driver.resultsOf key = s.driver.resultsOf key := same.resultsOf
  have rows : ∀ key, driver.rowsGiven key = s.driver.rowsGiven key := same.rowsGiven
  refine ⟨fun key => ?_, h.polled, fun key has => ?_, fun key r held => ?_, fun key r held => ?_, h.started,
    h.polledOnce, h.ended, fun key r held => ?_⟩
  · show (driver.resultsOf key = [] → _) ∧ ∀ r ∈ driver.resultsOf key, _
    rw [resultsOf, rows, same.kept]
    exact h.given key
  · intro what
    show (key, what) ∉ driver.kept
    rw [same.kept]
    exact h.quiet key has what
  · rw [show r ∈ driver.resultsOf key ↔ r ∈ s.driver.resultsOf key by rw [resultsOf]] at held
    exact h.counts key r held
  · rw [show r ∈ driver.resultsOf key ↔ r ∈ s.driver.resultsOf key by rw [resultsOf]] at held
    exact h.came key r held
  · rw [show r ∈ driver.resultsOf key ↔ r ∈ s.driver.resultsOf key by rw [resultsOf]] at held
    exact h.asked key r held

/-- The driver owes an item of a result only while the result's key was not given. -/
theorem FlowDriverState.owed_undone {s : FlowDriverState} {result : FlowResult} {what : KeptItem}
    (owes : s.owed result = some what) : s.isDone result.key = false := by
  unfold FlowDriverState.owed at owes
  cases done : s.isDone result.key
  · rfl
  · simp [done] at owes

/-- The driver gives flow code a row or a result: each key keeps its rows given and kept, but
the key of a row given before its result, whose result counts one more. -/
theorem RowsOk.give {cfg : PipelineConfig} {log : List QueueEvent} {s : PipelineState} (h : RowsOk cfg log s) (once : s.driver.resultKeys.Nodup)
    {env : PipelineEnv} (own : s.driver.OwnResults) : RowsOk cfg log (s.withDriver cfg env s.driver.give.1) := by
  have sub := FlowDriverState.give_resultsOf s.driver own
  have giveItemRows : ∀ (t : FlowDriverState) (k : Key) (what : KeptItem) (key : Key),
      (t.giveItem k what).rowsGiven key = t.rowsGiven key + if key = k ∧ what = .row then 1 else 0 := by
    intro t k what key
    cases what
    · show (t.giveRow k).rowsGiven key = _
      rw [FlowDriverState.rowsGiven_giveRow]
      by_cases is : key = k <;> simp [is]
    · show (t.giveAsk k).rowsGiven key = _
      simp only [reduceCtorEq, and_false, ↓reduceIte, Nat.add_zero]
      rfl
  have member : ∀ result, s.driver.next = some result → result ∈ s.driver.resultsOf result.key := by
    intro result next
    refine FlowDriverState.mem_resultsOf.mpr ⟨?_, rfl⟩
    rcases FlowDriverState.takeNext_cases s.driver next with ⟨rest, results, _⟩ | ⟨entry, mem, its, _⟩
    · rw [results]; exact Or.inl List.mem_cons_self
    · exact Or.inr (Or.inl (List.mem_map.mpr ⟨entry, mem, its⟩))
  -- What a `give` does to the rows given and kept of each key.
  have moved : (∀ key, s.driver.give.1.rowsGiven key + s.driver.give.1.kept.count (key, .row)
        = s.driver.rowsGiven key + s.driver.kept.count (key, .row))
      ∨ ∃ result, result ∈ s.driver.resultsOf result.key ∧ s.driver.isDone result.key = false
        ∧ s.driver.rowsGiven result.key < result.emitted ∧ s.driver.kept = []
        ∧ (∀ key, s.driver.give.1.rowsGiven key + s.driver.give.1.kept.count (key, .row)
          = s.driver.rowsGiven key + s.driver.kept.count (key, .row) + if key = result.key then 1 else 0) := by
    rcases FlowDriverState.give_cases s.driver with ⟨first, what, rest, keptEq, eq⟩ | ⟨_, _, eq⟩
        | ⟨result, what, keptNil, next, owes, eq⟩ | ⟨result, _, next, _, eq⟩ <;> rw [eq]
    · refine Or.inl fun key => ?_
      rw [giveItemRows, (FlowDriverState.giveItem_frame _ first what).2.2.2.2, keptEq]
      have same : ({ s.driver with kept := rest } : FlowDriverState).rowsGiven = s.driver.rowsGiven := rfl
      rw [same]
      by_cases is : key = first
      · subst is; cases what <;> simp <;> omega
      · simp [is, Ne.symm is]
    · exact Or.inl fun _ => rfl
    · cases what
      · refine Or.inr ⟨result, member result next, FlowDriverState.owed_undone owes,
          ((FlowDriverState.give_owed_in_order s.driver result).2 owes).1, keptNil, fun key => ?_⟩
        rw [giveItemRows, (FlowDriverState.giveItem_frame _ _ _).2.2.2.2, keptNil]
        by_cases is : key = result.key <;> simp [is]
      · refine Or.inl fun key => ?_
        rw [giveItemRows, (FlowDriverState.giveItem_frame _ _ _).2.2.2.2]
        simp
    · refine Or.inl fun key => ?_
      show (s.driver.takeNext.got result).rowsGiven key + (s.driver.takeNext.got result).kept.count (key, .row) = _
      rw [(FlowDriverState.got_counts _ result key).1, (FlowDriverState.takeNext_tame s.driver).rowsGiven,
        (FlowDriverState.got_frame _ result).2.2.2.1, (FlowDriverState.takeNext_frame s.driver).2.2.2.1]
  have quiet : ∀ item, item ∈ s.driver.give.1.kept → item ∈ s.driver.kept := by
    intro item mem
    rcases FlowDriverState.give_cases s.driver with ⟨first, what, rest, keptEq, eq⟩ | ⟨_, _, eq⟩
        | ⟨result, what, _, _, _, eq⟩ | ⟨result, _, _, _, eq⟩ <;> rw [eq] at mem
    · rw [(FlowDriverState.giveItem_frame _ first what).2.2.2.2] at mem
      rw [keptEq]; exact List.mem_cons_of_mem _ mem
    · exact mem
    · rwa [(FlowDriverState.giveItem_frame s.driver result.key what).2.2.2.2] at mem
    · have kept : (s.driver.takeNext.got result).kept = s.driver.kept := by
        rw [(FlowDriverState.got_frame _ result).2.2.2.1, (FlowDriverState.takeNext_frame s.driver).2.2.2.1]
      exact kept ▸ mem
  refine ⟨fun key => ?_, h.polled, fun key has what mem => h.quiet key has what (quiet _ mem),
    fun key r held => h.counts key r ((sub key).1 r held), fun key r held => h.came key r ((sub key).1 r held),
    h.started, h.polledOnce, h.ended.same rfl rfl, fun key r held => h.asked key r ((sub key).1 r held)⟩
  show (s.driver.give.1.resultsOf key = [] → _) ∧ ∀ r ∈ s.driver.give.1.resultsOf key, _
  have before := h.given key
  have empty : s.driver.give.1.resultsOf key = [] → s.driver.resultsOf key = [] := fun none_ => by
    cases kept : s.driver.resultsOf key with
    | nil => rfl
    | cons first rest => exact absurd none_ ((sub key).2 (by rw [kept]; exact List.cons_ne_nil _ _))
  rcases moved with same | ⟨result, held, undone, fewer, keptNil, more⟩
  · rw [same key]
    exact ⟨fun none_ => before.1 (empty none_), fun r mem => before.2 r ((sub key).1 r mem)⟩
  · rw [more key]
    by_cases is : key = result.key
    · subst is
      refine ⟨fun none_ => absurd held (by rw [empty none_]; exact List.not_mem_nil), fun r mem => ?_⟩
      have only := FlowDriverState.resultsOf_unique once undone r ((sub _).1 r mem) result held
      rw [only, keptNil]
      simp only [List.count_nil, Nat.add_zero, ↓reduceIte]
      omega
    · simp only [is, ↓reduceIte, Nat.add_zero]
      exact ⟨fun none_ => before.1 (empty none_), fun r mem => before.2 r ((sub key).1 r mem)⟩

/-- The queue's poll of a running task's rows, of a key with no result. -/
theorem RowsOk.poll {cfg : PipelineConfig} {log : List QueueEvent} {s : PipelineState} (h : RowsOk cfg log s) (key : Key)
    (fresh : s.driver.resultsOf key = []) : RowsOk cfg log (s.poll cfg key) := by
  unfold PipelineState.poll
  split
  · exact h
  · rename_i count entry
    split
    · rename_i below
      simp only [Bool.and_eq_true, decide_eq_true_eq, Bool.not_eq_true'] at below
      replace below := below.1
      have look : ∀ other, ((s.withPolled key (count + 1)).polled.lookup other)
          = if other = key then some (count + 1) else s.polled.lookup other := fun other => lookup_set _ _ _ _
      have frame := (FlowDriverState.emitted_frame s.driver key)
      have given : (s.driver.emitted key).emittedGiven = s.driver.emittedGiven := frame.2.emittedGiven
      have rows : ∀ other, (s.driver.emitted key).rowsGiven other = s.driver.rowsGiven other := fun other => by
        simp [FlowDriverState.rowsGiven, given]
      have results : ∀ other, (s.driver.emitted key).resultsOf other = s.driver.resultsOf other :=
        FlowDriverState.emitted_resultsOf s.driver key
      have counted : s.polledOf key = count := by simp [polledOf, entry]
      have kept : ∀ other, other ≠ key → (s.driver.emitted key).kept.count (other, .row) = s.driver.kept.count (other, .row) := by
        intro other differ
        rcases frame.1 with same | more
        · rw [same]
        · rw [more, List.count_append]
          simp [Ne.symm differ]
      have keptKey : (s.driver.emitted key).kept.count (key, .row) ≤ s.driver.kept.count (key, .row) + 1 := by
        rcases frame.1 with same | more
        · rw [same]; omega
        · rw [more, List.count_append]; simp
      refine ⟨fun other => ?_, fun other has => ?_, fun other has what mem => ?_, fun other r held => ?_,
        fun other r held => ?_, fun other has => ?_, ?_, h.ended.same rfl rfl, fun other r held => ?_⟩
      · show ((s.driver.emitted key).resultsOf other = [] → _) ∧ ∀ r ∈ (s.driver.emitted key).resultsOf other, _
        rw [results, rows]
        unfold polledOf
        rw [look]
        by_cases same : other = key
        · subst same
          simp only [↓reduceIte, Option.getD_some]
          have before := (h.given other).1 fresh
          rw [counted] at before
          refine ⟨fun _ => by omega, fun r held => ?_⟩
          rw [fresh] at held; cases held
        · simp only [same, ↓reduceIte]
          rw [kept other same]
          exact h.given other
      · unfold polledOf
        rw [look]
        rw [look] at has
        by_cases same : other = key
        · subst same
          simp only [↓reduceIte, Option.getD_some]
          exact below
        · simp only [same, ↓reduceIte] at has ⊢
          exact h.polled other has
      · rw [look] at has
        by_cases same : other = key
        · subst same; simp at has
        · simp only [same, ↓reduceIte] at has
          rcases frame.1 with kept | more
          · rw [kept] at mem; exact h.quiet other has what mem
          · rw [more] at mem
            rcases List.mem_append.mp mem with old | new
            · exact h.quiet other has what old
            · simp only [List.mem_singleton, Prod.mk.injEq] at new; exact same new.1
      · change r ∈ (s.driver.emitted key).resultsOf other at held
        rw [results] at held
        have before := h.counts other r held
        show _ ∨ (r.stop ≠ Stop.skipped ∧ r.emitted ≤ if ((s.withPolled key (count + 1)).polled.lookup other).isSome
          then lifeRows (s.emittedOf cfg other) else 0)
        rw [look]
        by_cases same : other = key
        · subst same; rw [fresh] at held; cases held
        · simp only [same, ↓reduceIte]
          exact before
      · change r ∈ (s.driver.emitted key).resultsOf other at held
        rw [results] at held
        exact h.came other r held
      · rw [look] at has
        by_cases same : other = key
        · subst same
          exact h.started other (by rw [entry]; rfl)
        · simp only [same, ↓reduceIte] at has
          exact h.started other has
      · show (((key, count + 1) :: s.polled.filter (·.1 != key)).map (·.1)).Nodup
        rw [List.map_cons, List.nodup_cons]
        refine ⟨fun mem => ?_, h.polledOnce.sublist (List.Sublist.map _ List.filter_sublist)⟩
        obtain ⟨entry, held, its⟩ := List.mem_map.mp mem
        have := (List.mem_filter.mp held).2
        simp [its] at this
      · change r ∈ (s.driver.emitted key).resultsOf other at held
        rw [results] at held
        have before := h.asked other r held
        show _ ∧ (r.stop ≠ Stop.skipped → r.asks.length ≤ if ((s.withPolled key (count + 1)).polled.lookup other).isSome
          then lifeAsks (s.emittedOf cfg other) else 0)
        rw [look]
        by_cases same : other = key
        · subst same; rw [fresh] at held; cases held
        · simp only [same, ↓reduceIte]
          exact before
    · exact h

/-- No result of a key whose task runs reached the driver: the queue finished no task of its
id, when the tasks of one key have one id. -/
theorem RowsOk.runs_unfinished {cfg : PipelineConfig} {ids : List Task} {s : PipelineState} (h : RowsOk cfg s.queue.log s)
    (wired : Wired ids s) (keys : ((PipelineState.drawn ids).map (·.2)).Nodup) (once : IdsOnce s.queue []) {key : Key}
    (runs : s.runs key = true) : s.driver.resultsOf key = [] := by
  rw [List.eq_nil_iff_forall_not_mem]
  intro r held
  obtain ⟨result, mem, its, _⟩ := h.came key r held
  obtain ⟨e, running, eKey⟩ : ∃ e ∈ s.queue.running, e.task.key = key := by
    unfold PipelineState.runs at runs
    simpa using runs
  have a := (wired.given.running e running).2.1.drawn
  have b := (wired.given.log _ mem).1.2.1.drawn
  change (result.task.id, result.task.key) ∈ PipelineState.drawn ids at b
  rw [eKey] at a
  rw [its] at b
  have pairs := eq_of_nodup_map (·.2) keys a b rfl
  simp only [Prod.mk.injEq] at pairs
  have bound := (once e.task.id).2
  have held : 1 ≤ s.queue.running.countP (·.task.id == e.task.id) := one_le_countP_id e _ running
  have done : 1 ≤ finishedOf e.task.id s.queue.log := List.countP_pos_iff.mpr ⟨_, mem, by simp [pairs.1]⟩
  have atMost : knownBound s.queue e.task.id ≤ 1 := by
    unfold knownBound
    split <;> omega
  simp only [idCount] at bound
  omega

/-- The same of a task whose attempt goes on while it waits, queued, for an answer. -/
theorem RowsOk.goesOn_unfinished {cfg : PipelineConfig} {ids : List Task} {s : PipelineState}
    (h : RowsOk cfg s.queue.log s) (wired : Wired ids s) (keys : ((PipelineState.drawn ids).map (·.2)).Nodup)
    (once : IdsOnce s.queue []) {key : Key} (goes : s.goesOn key = true) : s.driver.resultsOf key = [] := by
  rw [List.eq_nil_iff_forall_not_mem]
  intro r held
  obtain ⟨result, mem, its, _⟩ := h.came key r held
  obtain ⟨e, queued, eKey⟩ : ∃ e ∈ s.queue.queued, e.task.key = key := by
    unfold PipelineState.goesOn at goes
    obtain ⟨e, mem, is⟩ := List.any_eq_true.mp goes
    simp only [Bool.and_eq_true, beq_iff_eq] at is
    exact ⟨e, mem, is.1⟩
  have a := (wired.given.queued e queued).2.1.drawn
  have b := (wired.given.log _ mem).1.2.1.drawn
  change (result.task.id, result.task.key) ∈ PipelineState.drawn ids at b
  rw [eKey] at a
  rw [its] at b
  have pairs := eq_of_nodup_map (·.2) keys a b rfl
  simp only [Prod.mk.injEq] at pairs
  have bound := (once e.task.id).2
  have held : 1 ≤ s.queue.queued.countP (·.task.id == e.task.id) := one_le_countP_id e _ queued
  have done : 1 ≤ finishedOf e.task.id s.queue.log := List.countP_pos_iff.mpr ⟨_, mem, by simp [pairs.1]⟩
  have atMost : knownBound s.queue e.task.id ≤ 1 := by
    unfold knownBound
    split <;> omega
  simp only [idCount] at bound
  omega

/-- The send of an answer leaves the driver as it is. -/
theorem sendAnswer_driver (cfg : PipelineConfig) (s : PipelineState) (key : Key) (number : Nat) (text : String) :
    (s.sendAnswer cfg key number text).driver = s.driver := by
  unfold PipelineState.sendAnswer PipelineState.wakeAnswered
  split <;> rfl

/-- The poll of a question keeps the items the driver keeps, or adds the question of a key with a
`polled` entry after them. -/
theorem pollAsk_kept (cfg : PipelineConfig) (s : PipelineState) (key : Key) (written : Bool) :
    (s.pollAsk cfg key written).driver.kept = s.driver.kept
      ∨ ∃ other, (s.polled.lookup other).isSome = true
        ∧ (s.pollAsk cfg key written).driver.kept = s.driver.kept ++ [(other, .question)] := by
  unfold PipelineState.pollAsk
  split
  · exact Or.inl rfl
  · rename_i count entry
    have has : (s.polled.lookup key).isSome = true := by rw [entry]; rfl
    have askedKept : (s.driver.asked key).1.kept = s.driver.kept
        ∨ (s.driver.asked key).1.kept = s.driver.kept ++ [(key, .question)] := by
      unfold FlowDriverState.asked
      split
      · exact Or.inl rfl
      · exact (FlowDriverState.keep_frame s.driver key .question).1
    split
    · split
      · rw [sendAnswer_driver]; exact askedKept.imp id fun e => ⟨key, has, e⟩
      · exact askedKept.imp id fun e => ⟨key, has, e⟩
    · exact Or.inl rfl

theorem answer_kept (cfg : PipelineConfig) (s : PipelineState) (key : Key) (number : Nat) (text : String) :
    (s.answer cfg key number text).driver.kept = s.driver.kept := by
  unfold PipelineState.answer
  split
  · rw [sendAnswer_driver]; rfl
  · rfl

theorem closeEach_kept (cfg : PipelineConfig) (lost : List Key) :
    ∀ (qs : List (Key × Nat)) (s : PipelineState), (qs.foldl (PipelineState.closeOne cfg lost) s).driver.kept = s.driver.kept := by
  intro qs
  induction qs with
  | nil => intro s; rfl
  | cons q rest ih =>
    intro s
    rw [List.foldl_cons, ih]
    unfold PipelineState.closeOne
    split
    · rfl
    · rw [sendAnswer_driver]; rfl

theorem closeAsked_kept (cfg : PipelineConfig) (s : PipelineState) (env : PipelineEnv) (ready : Bool) (now : Time) (lost : List Key) :
    (s.closeAsked cfg env ready now lost).driver.kept = s.driver.kept := by
  unfold PipelineState.closeAsked
  split
  · exact closeEach_kept cfg lost _ _
  · rfl

/-- A step about the questions: the driver changes only in what it holds of the questions, the
notices logs and whether the answers the queued tasks wait for came; it keeps the items it kept,
or adds a question of a key with a `polled` entry after them. -/
theorem RowsOk.asksStep {cfg : PipelineConfig} {log : List QueueEvent} {s t : PipelineState} (h : RowsOk cfg log s)
    (step : AsksStep s t) (ended : t.LogsEnded)
    (kept : t.driver.kept = s.driver.kept
      ∨ ∃ key, (s.polled.lookup key).isSome = true ∧ t.driver.kept = s.driver.kept ++ [(key, .question)]) :
    RowsOk cfg log t := by
  have rows : ∀ other, t.driver.kept.count (other, .row) = s.driver.kept.count (other, .row) := by
    intro other
    rcases kept with same | ⟨_, _, more⟩
    · rw [same]
    · rw [more, List.count_append]; simp
  have quiet : ∀ other, (s.polled.lookup other).isSome = false → ∀ what, (other, what) ∉ t.driver.kept := by
    intro other has what mem
    rcases kept with same | ⟨key, polled, more⟩
    · rw [same] at mem; exact h.quiet other has what mem
    · rw [more] at mem
      rcases List.mem_append.mp mem with old | new
      · exact h.quiet other has what old
      · simp only [List.mem_singleton, Prod.mk.injEq] at new
        rw [new.1, polled] at has; cases has
  rw [step.shape] at ended ⊢
  refine ⟨fun other => ?_, h.polled, quiet, h.counts, h.came, h.started, h.polledOnce, ended, h.asked⟩
  show (s.driver.resultsOf other = [] → s.driver.rowsGiven other + t.driver.kept.count (other, .row) ≤ s.polledOf other)
    ∧ ∀ r ∈ s.driver.resultsOf other, s.driver.rowsGiven other + t.driver.kept.count (other, .row) ≤ r.emitted
  rw [rows]
  exact h.given other

theorem lifeRows_ask (cap : Option Nat) (attempt : Nat) (session : String) (same : Nat → Bool) (log : List EmittedRow) :
    lifeRows (Emitted.ask cap attempt session same log).1 = lifeRows log := by
  obtain ⟨_, _, _, current⟩ := Emitted.ask_rows_kept cap attempt session same log 0
  unfold lifeRows
  rw [current]
  split
  · rfl
  · exact congrArg List.length (Emitted.ask_rows_kept cap attempt session same log _).1

/-- A state whose driver holds nothing, and in which no key has a `polled` entry. -/
theorem rowsOk_fresh {cfg : PipelineConfig} (log : List QueueEvent) (s : PipelineState) (driver : s.driver = {})
    (polled : s.polled = []) (ended : s.LogsEnded) : RowsOk cfg log s := by
  have none_ : ∀ key, s.driver.resultsOf key = [] := fun key => by
    rw [driver]; rfl
  refine ⟨fun key => ⟨fun _ => ?_, fun r held => ?_⟩, fun key has => ?_, fun key _ _ mem => ?_, fun key r held => ?_,
    fun key r held => ?_, fun key has => ?_, ?_, ended, fun key r held => ?_⟩
  · rw [driver]; simp [FlowDriverState.rowsGiven]
  · rw [none_] at held; cases held
  · rw [polled] at has; cases has
  · rw [driver] at mem; cases mem
  · rw [none_] at held; cases held
  · rw [none_] at held; cases held
  · rw [polled] at has; cases has
  · rw [polled]; exact List.nodup_nil
  · rw [none_] at held; cases held

/-- In every state a run reaches, when the ids `uuid4` made in the current invocation do not
collide, the rows of each key are as `RowsOk` says, with the queue's whole log. -/
theorem Reachable.rows {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) : RowsOk cfg s.queue.log s := by
  have reachedRows := h
  revert apart
  induction h with
  | start => intro _; exact rowsOk_fresh _ _ rfl rfl ⟨fun _ => rfl, fun _ => rfl⟩
  | @called _ ids s env call decl unit asked after params node reached made decided ih =>
    intro apart
    have old := ih reached (List.nodup_cons.mp (by simpa using apart) |>.2)
    have logOk := reachedRows.logOk apart
    rw [taskCall_called made] at logOk ⊢
    exact RowsOk.drive cfg env _ ((old.same (t := { s with graph := (s.graphCall call decl unit asked after params).1, made := env.task :: s.made })
      rfl rfl rfl rfl rfl).sameRows (FlowDriverState.add_frame _ _ _ _).toSameRows) logOk (List.suffix_refl _)
  | @refused _ _ s env call decl unit asked after params why reached refused ih =>
    intro apart
    rw [taskCall_refused refused]
    exact (ih reached apart).same rfl rfl rfl rfl rfl
  | @createTop _ _ s env reached ih =>
    intro apart
    exact RowsOk.drive cfg env _ ((ih reached apart).sameRows (FlowDriverState.create_frame _ _).toSameRows)
      (reachedRows.logOk apart) (List.suffix_refl _)
  | @create _ _ s env up reached _ ih =>
    intro apart
    exact RowsOk.drive cfg env _ ((ih reached apart).sameRows (FlowDriverState.create_frame _ _).toSameRows)
      (reachedRows.logOk apart) (List.suffix_refl _)
  | @wait _ _ s env call key reached _ ih =>
    intro apart
    exact RowsOk.drive cfg env _ ((ih reached apart).sameRows (FlowDriverState.wait_frame _ _ _).toSameRows)
      (reachedRows.logOk apart) (List.suffix_refl _)
  | @give _ _ s env reached ih =>
    intro apart
    exact RowsOk.drive cfg env _ ((ih reached apart).give (reached.results_once apart) (reached.wired apart).own)
      (reachedRows.logOk apart) (List.suffix_refl _)
  | @cancelled _ _ s env call reached ih =>
    intro apart
    exact RowsOk.drive cfg env _ ((ih reached apart).sameRows (FlowDriverState.cancelled_frame _ _).toSameRows)
      (reachedRows.logOk apart) (List.suffix_refl _)
  | @ended _ _ s env call how reached ih =>
    intro apart
    exact RowsOk.drive cfg env _ ((ih reached apart).sameRows (FlowDriverState.ended_frame _ _ _).toSameRows)
      (reachedRows.logOk apart) (List.suffix_refl _)
  | @closeStuck _ _ s env ready reached ih =>
    intro apart
    exact RowsOk.drive cfg env _ ((ih reached apart).sameRows (FlowDriverState.closeStuck_frame _ _).toSameRows)
      (reachedRows.logOk apart) (List.suffix_refl _)
  | @endStuck _ _ s env ready reached ih =>
    intro apart
    exact RowsOk.drive cfg env _ ((ih reached apart).sameRows (FlowDriverState.endStuck_frame _ _).toSameRows)
      (reachedRows.logOk apart) (List.suffix_refl _)
  | @cancelRest _ _ s env reached ih =>
    intro apart
    exact RowsOk.drive cfg env _ ((ih reached apart).sameRows ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩)
      (reachedRows.logOk apart) (List.suffix_refl _)
  | @closeRest _ _ s env reached ih =>
    intro apart
    exact RowsOk.drive cfg env _ ((ih reached apart).sameRows (FlowDriverState.closeEach_frame _ _).toSameRows)
      (reachedRows.logOk apart) (List.suffix_refl _)
  | @read _ _ s env call key reached _ ih =>
    intro apart
    exact RowsOk.drive cfg env _ ((ih reached apart).sameRows (FlowDriverState.read_frame _ _ _).1)
      (reachedRows.logOk apart) (List.suffix_refl _)
  | @nextItem _ _ s env call id reached ih =>
    intro apart
    exact RowsOk.drive cfg env _ ((ih reached apart).sameRows (FlowDriverState.nextItem_frame _ _ _).toSameRows)
      (reachedRows.logOk apart) (List.suffix_refl _)
  | @arrivals _ _ s env call sources reached _ ih =>
    intro apart
    exact RowsOk.drive cfg env _ ((ih reached apart).sameRows (FlowDriverState.arrivals_frame _ _ _ _ _).toSameRows)
      (reachedRows.logOk apart) (List.suffix_refl _)
  | @addSource _ _ s env id source reached _ ih =>
    intro apart
    exact RowsOk.drive cfg env _ ((ih reached apart).sameRows (FlowDriverState.addSource_frame _ _ _).toSameRows)
      (reachedRows.logOk apart) (List.suffix_refl _)
  | @nextArrival _ _ s env call id reached ih =>
    intro apart
    exact RowsOk.drive cfg env _ ((ih reached apart).sameRows (FlowDriverState.nextArrival_frame _ _ _ _).toSameRows)
      (reachedRows.logOk apart) (List.suffix_refl _)
  | @closeArrivals _ _ s env id reached ih =>
    intro apart
    exact RowsOk.drive cfg env _ ((ih reached apart).sameRows (FlowDriverState.closeArrivals_frame _ _).toSameRows)
      (reachedRows.logOk apart) (List.suffix_refl _)
  | @started _ _ s env key reached _ ih =>
    intro apart
    exact RowsOk.drive cfg env _ ((ih reached apart).sameRows (FlowDriverState.started_frame _ _).toSameRows)
      (reachedRows.logOk apart) (List.suffix_refl _)
  | @pass _ _ s env reached ih =>
    intro apart
    exact (ih reached apart).withQueue env (pass_suffix _ _ _ _) (reachedRows.logOk apart) (List.suffix_refl _)
  | @done _ _ s env id outcome waitS reached _ _ _ _ _ _ ih =>
    intro apart
    exact (ih reached apart).withQueue env (done_suffix _ _ _ _ _ _ _) (reachedRows.logOk apart)
      (List.suffix_refl _)
  | @giveUp _ _ s env reached ih =>
    intro apart
    exact (ih reached apart).withQueue env (giveUp_suffix _ _) (reachedRows.logOk apart) (List.suffix_refl _)
  | take key session point reached _ _ ih => intro apart; exact (ih reached apart).withNotices _ _
  | ask key session reached _ _ ih => intro apart; exact (ih reached apart).withNotices _ _
  | @emit _ _ s key attempt session reached runs _ ih =>
    intro apart
    have rows := ih reached apart
    have fresh := rows.runs_unfinished (reached.wired apart) reached.keys_drawn reached.components.queue.idsOnce runs
    exact rows.withEmitted key _ (Emitted.emit_prefix _ attempt session) (fun _ => lifeRows_emit _ _ _ _)
      (fun _ => Or.inl fresh) (fun _ => Nat.le_of_eq (lifeAsks_emit _ _ _ _).symm) fun _ => Or.inl fresh
  | @poll _ _ s key reached runs _ ih =>
    intro apart
    have rows := ih reached apart
    have fresh : s.driver.resultsOf key = [] := by
      rcases runs with runs | goes
      · exact rows.runs_unfinished (reached.wired apart) reached.keys_drawn reached.components.queue.idsOnce runs
      · exact rows.goesOn_unfinished (reached.wired apart) reached.keys_drawn reached.components.queue.idsOnce goes
    have queue : (s.poll cfg key).queue = s.queue := by unfold PipelineState.poll; split <;> (try split) <;> rfl
    rw [queue]
    exact rows.poll key fresh
  | personNotice key text reached ih => intro apart; exact (ih reached apart).withNotices _ _
  | notify key id text reached ih => intro apart; rw [notify_queue]; exact (ih reached apart).notify key id text
  | reserve _ _ reached _ ih => intro apart; exact { ih reached apart with }
  | stop reached ih => intro apart; exact { ih reached apart with }
  | settle _ _ reached _ ih => intro apart; exact { ih reached apart with }
  | @question _ _ s key attempt session same reached runs _ ih =>
    intro apart
    have rows := ih reached apart
    have fresh := rows.runs_unfinished (reached.wired apart) reached.keys_drawn reached.components.queue.idsOnce runs
    refine rows.withEmitted key _ (Emitted.ask_prefix _ attempt session same) (fun _ => ?_) (fun _ => Or.inl fresh)
      (fun _ => lifeAsks_ask _ _ _ _ _) fun _ => Or.inl fresh
    rw [lifeRows_ask]
    exact Nat.le_refl _
  | @pollAsk _ _ s key written reached runs unbegun ih =>
    intro apart
    rw [(pollAsk_step cfg s key written).woken.log]
    exact (ih reached apart).asksStep (pollAsk_step cfg s key written) (reached.pollAsk key written runs unbegun).logsEnded
      (pollAsk_kept cfg s key written)
  | handAnswer key session life number reached _ _ ih => intro apart; exact (ih reached apart).withNotices _ _
  | @answer _ _ s key number text reached ih =>
    intro apart
    rw [(answer_step cfg s key number text).woken.log]
    exact (ih reached apart).asksStep (answer_step cfg s key number text) (reached.answer key number text).logsEnded
      (.inl (answer_kept cfg s key number text))
  | @closeAsked _ _ s env ready now lost reached ih =>
    intro apart
    rw [(closeAsked_step cfg s env ready now lost).woken.log]
    exact (ih reached apart).asksStep (closeAsked_step cfg s env ready now lost) (reached.closeAsked env ready now lost).logsEnded
      (.inl (closeAsked_kept cfg s env ready now lost))
  | @awaitOutcome _ _ s env call i note reached _ _ ih =>
    intro apart
    exact RowsOk.drive cfg env _
      ((ih reached apart).sameRows (FlowDriverState.OutcomesOnly.frame (FlowDriverState.awaitOutcome_only _ _ _ _ _)).toSameRows)
      (reachedRows.logOk apart) (List.suffix_refl _)
  | @deadline _ _ s env call seconds inside reached ih =>
    intro apart
    rcases deadline_cases cfg env s call seconds inside with eq | ⟨time, fresh, eq⟩ <;> rw [eq] at reachedRows ⊢
    · exact ih reached apart
    · exact RowsOk.drive cfg env _
        ((ih reached apart).sameRows (FlowDriverState.CountsOnly.frame (FlowDriverState.deadline_only _ _ _ _)).toSameRows)
        (reachedRows.logOk apart) (List.suffix_refl _)
  | clock env reached ih =>
    intro apart
    exact RowsOk.drive cfg env _
      ((ih reached apart).sameRows (FlowDriverState.DecidedOnly.frame (FlowDriverState.due_only _ _ _)).toSameRows)
      (reachedRows.logOk apart) (List.suffix_refl _)
  | attach env reached ih =>
    intro apart
    exact RowsOk.drive cfg env _
      ((ih reached apart).sameRows (FlowDriverState.attach_frame _).toSameRows)
      (reachedRows.logOk apart) (List.suffix_refl _)
  | dueRecorded env reached ih =>
    intro apart
    exact RowsOk.drive cfg env _
      ((ih reached apart).sameRows (FlowDriverState.DecidedOnly.frame (FlowDriverState.due_only _ _ _)).toSameRows)
      (reachedRows.logOk apart) (List.suffix_refl _)
  | readNotices key reached ih => intro apart; exact (ih reached apart).readNotices key
  | cancelTask env key reason reached _ ih =>
    intro apart
    exact (ih reached apart).cancelTask env key reason (reachedRows.logOk apart) (List.suffix_refl _)
  | resume env appending _ _ _ _ => intro _; exact rowsOk_fresh _ _ rfl rfl (resume_logsEnded cfg env appending _)

/-! ## A skipped task's rows -/

/-- Two members of a list that a predicate accepts and that differ count two. -/
theorem two_le_countP {α : Type} {p : α → Bool} :
    ∀ {l : List α} {a b : α}, a ∈ l → b ∈ l → p a = true → p b = true → a ≠ b → 2 ≤ l.countP p := by
  intro l
  induction l with
  | nil => intro a _ held; cases held
  | cons x rest ih =>
    intro a b ha hb pa pb differ
    rw [List.countP_cons]
    by_cases xa : x = a
    · subst xa
      have later : b ∈ rest := (List.mem_cons.mp hb).resolve_left fun eq => differ eq.symm
      have one : 0 < rest.countP p := List.countP_pos_iff.mpr ⟨b, later, pb⟩
      simp only [pa, ↓reduceIte]
      omega
    · have aRest : a ∈ rest := (List.mem_cons.mp ha).resolve_left fun eq => xa eq.symm
      by_cases xb : x = b
      · subst xb
        have one : 0 < rest.countP p := List.countP_pos_iff.mpr ⟨a, aRest, pa⟩
        simp only [pb, ↓reduceIte]
        omega
      · have bRest : b ∈ rest := (List.mem_cons.mp hb).resolve_left fun eq => xb eq.symm
        have := ih aRest bRest pa pb differ
        split <;> omega

/-- In an invocation whose queue skipped the task of a key, when the ids `uuid4` made in it do
not collide. The key's last journal row names no life, and the count is 0; or, of a kind that
emits rows or asks questions, it names a life that is complete in the key's log, with `n` rows numbered 0, 1, …, n − 1,
`n` the count. The driver got the result the resume gives (`skippedResult`), which counts `n` rows and the questions of that life,
with the reason the cancels log records of the key (`withCancel`, `Reachable.reasons`), and no other result of the key. The log shows no task of the key start, and no row of the key
was polled. The flow code was given at most `n` rows of the key, and all `n` once the key's
result was given; every reader of the key took the rows numbered from 0 to below what it took,
at most `n`, in their order; and one that ended took the rows 0 to `n − 1`. -/
theorem Reachable.skipped_rows {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) {result : TaskResult}
    (finished : QueueEvent.finished result ∈ s.queue.log) (skipped : result.stop = Stop.skipped) :
    (∃ row, s.lastRows.find? (·.key == result.task.key) = some row
      ∧ (row.life = none → s.skipCount cfg result.task.key = 0)
      ∧ (cfg.emits result.task.key = true → ∀ life, row.life = some life →
          Emitted.countOf life (s.emittedOf cfg result.task.key) = some (s.skipCount cfg result.task.key)
            ∧ Emitted.complete life (s.emittedOf cfg result.task.key) = true
            ∧ (Emitted.rowsOf life (s.emittedOf cfg result.task.key)).map (·.1) = List.range (s.skipCount cfg result.task.key)))
    ∧ (∀ env, s.withCancel cfg (skippedResult (s.resumeEnv cfg env) s.lastRows result.task)
        ∈ s.driver.resultsOf result.task.key)
    ∧ (∀ r ∈ s.driver.resultsOf result.task.key,
        r = { key := result.task.key, stop := Stop.skipped, emitted := s.skipCount cfg result.task.key,
              asks := s.skipAsks cfg result.task.key, reason := s.cancelOf cfg result.task.key })
    ∧ (∀ task attempt running slots, QueueEvent.start task attempt running slots ∈ s.queue.log →
        task.key ≠ result.task.key)
    ∧ s.polled.lookup result.task.key = none
    ∧ s.driver.rowsGiven result.task.key ≤ s.skipCount cfg result.task.key
    ∧ (s.driver.isDone result.task.key = true → s.driver.rowsGiven result.task.key = s.skipCount cfg result.task.key)
    ∧ (∀ reader ∈ s.driver.readers, reader.key = result.task.key →
        ∃ n ≤ s.skipCount cfg result.task.key, reader.taken.filter (fun item => item.row.isSome)
          = (List.range n).map fun n => ({ key := reader.key, row := some n } : ArrivalItem))
    ∧ ∀ reader ∈ s.driver.readers, reader.key = result.task.key → reader.state = .ended →
        reader.taken.filter (fun item => item.row.isSome)
          = (List.range (s.skipCount cfg result.task.key)).map fun n => ({ key := reader.key, row := some n } : ArrivalItem) := by
  have rows := h.rows apart
  have logOk := h.logOk apart
  have wired := h.wired apart
  have parts := h.components
  -- The log shows no task of the key start, so no row of the key was polled.
  have unstarted : ∀ task attempt running slots, QueueEvent.start task attempt running slots ∈ s.queue.log →
      task.key ≠ result.task.key := fun task attempt running slots mem same =>
    logOk.skipped_unstarted finished skipped mem same
  have unpolled : s.polled.lookup result.task.key = none := by
    cases found : s.polled.lookup result.task.key with
    | none => rfl
    | some _ =>
      obtain ⟨task, attempt, running, slots, mem, its⟩ := rows.started _ (by rw [found]; rfl)
      exact (unstarted task attempt running slots mem its).elim
  -- Every result of the key the driver keeps or gave is the resume's.
  have each : ∀ r ∈ s.driver.resultsOf result.task.key,
      r = { key := result.task.key, stop := Stop.skipped, emitted := s.skipCount cfg result.task.key,
            asks := s.skipAsks cfg result.task.key, reason := s.cancelOf cfg result.task.key } := by
    intro r held
    have key := (FlowDriverState.mem_resultsOf.mp held).2
    have reason := h.reasons apart _ r held
    rcases rows.counts _ r held with ⟨stop, count, _⟩ | ⟨run, _⟩
    · have asked := (rows.asked _ r held).1 stop
      cases r
      simp only at key stop count asked reason
      rw [key, stop, count, asked, reason]
    · exfalso
      obtain ⟨other, mem, its, stop⟩ := rows.came _ r held
      have differ : other ≠ result := fun same => run (by rw [← stop, same, skipped])
      have ids : other.task.id = result.task.id := logOk.keyed _ mem _ finished its
      have two : 2 ≤ finishedOf result.task.id s.queue.log :=
        two_le_countP mem finished (by simp [ids]) (by simp) fun eq => differ (by injection eq)
      have := logOk.finished result.task.id
      omega
  -- The driver got a result of the key.
  have got : ∃ r, r ∈ s.driver.resultsOf result.task.key := by
    have reported : result.task.key ∈ finishedKeys s.queue.log :=
      mem_finishedKeys.mpr ⟨result, finished, by rw [skipped]; exact QueueState.stops_differ_skipped, rfl⟩
    have kept := wired.results.symm.subset reported
    unfold FlowDriverState.resultKeys at kept
    rcases List.mem_append.mp kept with given | inReplayed
    · rcases List.mem_append.mp given with given | inResults
      · have over := wired.own.2.2 _ given
        obtain ⟨r, mem, its⟩ : ∃ r ∈ s.driver.done, r.key = result.task.key := by
          unfold FlowDriverState.isDone at over
          simpa using over
        exact ⟨r, FlowDriverState.mem_resultsOf.mpr ⟨Or.inr (Or.inr mem), its⟩⟩
      · obtain ⟨r, mem, its⟩ := List.mem_map.mp inResults
        exact ⟨r, FlowDriverState.mem_resultsOf.mpr ⟨Or.inl mem, its⟩⟩
    · obtain ⟨e, mem, its⟩ := List.mem_map.mp inReplayed
      exact ⟨e.2.2, FlowDriverState.mem_resultsOf.mpr ⟨Or.inr (Or.inl (List.mem_map_of_mem mem)), its⟩⟩
  obtain ⟨r, held⟩ := got
  have within : s.driver.rowsGiven result.task.key ≤ s.skipCount cfg result.task.key := by
    have before := (rows.given _).2 r held
    rw [each r held] at before
    exact Nat.le_trans (Nat.le_add_right _ _) before
  have whole : s.driver.isDone result.task.key = true → s.driver.rowsGiven result.task.key = s.skipCount cfg result.task.key := by
    intro over
    obtain ⟨d, mem, its⟩ : ∃ d ∈ s.driver.done, d.key = result.task.key := by
      unfold FlowDriverState.isDone at over
      simpa using over
    have counted := h.results_after_rows apart d mem
    rw [each d (FlowDriverState.mem_resultsOf.mpr ⟨Or.inr (Or.inr mem), its⟩)] at counted
    exact Nat.le_antisymm within counted
  -- The life the key's last row names.
  obtain ⟨env₀, accepted⟩ := (h.starts.finished result finished skipped).2
  obtain ⟨row, found, named⟩ := queueEnv_skip s env₀ _ accepted
  have reach := parts.emitted result.task.key
  refine ⟨⟨row, found, fun none_ => ?_, fun emits life names => ?_⟩, fun env => ?_, each, unstarted, unpolled, within, whole,
    fun rs mem its => ?_, fun rs mem its ended => ?_⟩
  · simp [skipCount, found, none_]
  · obtain ⟨n, count⟩ := Option.isSome_iff_exists.mp (named.resolve_left (by simp [emits]) life names)
    have same : s.skipCount cfg result.task.key = n := by simp [skipCount, found, names, count]
    rw [same]
    obtain ⟨done, length⟩ := reach.countOf_rows life n count
    refine ⟨count, done, ?_⟩
    rw [length]
    exact reach.seq_numbered life
  · rw [withCancel_eq s rfl]
    rw [each r held] at held
    exact held
  · obtain ⟨n, le, eq⟩ := parts.driver.numbers_in_order rs mem
    rw [its] at le
    exact ⟨n, Nat.le_trans le within, eq⟩
  · obtain ⟨taken, over⟩ := parts.driver.ended_saw_all rs mem ended
    rw [its] at over
    rw [taken, parts.driver.rows_numbered, its, whole over]

end PipelineState

/-- info: 'Contraagent.PipelineState.Reachable.starts' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.starts

/-- info: 'Contraagent.PipelineState.Reachable.rows' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.rows

/-- info: 'Contraagent.PipelineState.Reachable.skipped_rows' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.skipped_rows

end Contraagent
