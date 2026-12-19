import Contraagent.Pipeline.Pipeline.Reasons
import Contraagent.Pipeline.Pipeline.Cancel

/-!
# A cancel is a recorded fact

Flow code cancels a task through what its task call returned (`Pending.cancel(reason)`), and the flow
driver cancels a `Task.cancelUnawaited` task that no flow call waits for any more, for the reason
`unawaited`; the run does both alike (`cancelTask`). What holds of it:

- Recorded first. The run tells the queue to cancel a task only in a state whose cancels log holds a
  row of the task's key, and tells it nowhere else (`cancelTask_first`): no row, no cancel. A row that
  cannot be written leaves the run as it was, and the code that asked gets an error
  (`cancelTask_failed`). A cancel of a key the log has no row of, that comes once the driver holds the
  task's result, changes nothing (`cancelTask_late`). A cancel of a key the log has a row of answers
  `recorded`, whatever else holds, so its reply is the same in every invocation (`cancelTask_reply`).
- The cancel wins. Of a key whose cancel the cancels log records, every result the driver keeps or
  gave the flow code is the cancel, with the reason the log records, whatever the queue reported
  after the row: an ok result of an attempt that ended as the cancel came included
  (`Reachable.cancel_wins`). Of any other key, no result is (`Reachable.uncancelled`).
- Stopped. The driver holds a result of a key only once the queue's log tells of the task's end, its
  `finished` event, and from then on the queue holds no task of the key, queued or running. A runner
  returns a task's outcome only once every process of its launch stopped (`RunnerStops`, which the
  promise of one live attempt of a key rests on too, and which `Pipeline/Pipeline/Workers.lean`
  proves of a launch on a worker); so, when flow code gets the cancel, no process of the task runs
  (`Reachable.cancel_stopped`).
- Final. A cancel recorded stays recorded with its reason in every later state of the run, across
  resumes (`Reachable.cancel_kept`, `resume_cancels`), so the flow code of every later invocation
  gets the cancel with the recorded reason. A second cancel of a key appends no row
  (`cancelTask_again`), and the log holds one row of a key at most (`Reachable.cancelsOk`).
- The run's end is no cancel. The cancel of the flow calls as the run is over and the resume that
  begins the next invocation append no row (`cancelRest_cancels`, `resume_cancels`), nor does the
  queue's give-up, a deferral (`giveUp_cancels`): a task that the end of an invocation cut carries no
  reason, and the resume judges it by its journal rows and its marker as before
  (`Pipeline/Pipeline/Unfinished.lean`).

A cancel is one more way a task ends: the queue ends a queued task at once, and a running one, marked,
ends as its runner returns; the run closes its notices then, so a notice or an answer sent to it is
refused `ended`, and every wait for an outcome or a result is woken by that end
(`Pipeline/Pipeline/Known.lean`, `Pipeline/Pipeline/Ended.lean`, whose theorems take the cancel step).

The theorems assume of the outside what the run's other theorems do: the ids `uuid4` made in the
current invocation do not collide.
-/

namespace Contraagent

variable {cause : CancelCause}

namespace PipelineState

/-! ## The step -/

/-- The row of a cancel appended to a cancels log whose last line is ended gives the cancel's reason. -/
theorem cancelOf_appended {cfg : PipelineConfig} (s : PipelineState) (log : CancelsOk cfg s) (key : Key)
    (reason : String) (cause : CancelCause) (none_ : s.cancelOf cfg key = none) :
    ({ s with cancels := s.cancels.add cfg key reason cause } : PipelineState).cancelOf cfg key = some reason := by
  unfold cancelOf
  rw [cancelsOf_add log.ended]
  exact Cancels.reasonOf_add_self log.within key reason cause none_

/-- The rows in force grow as a cancel's row is added: it is appended after them, or nothing is. -/
theorem cancelsOf_add_grows {cfg : PipelineConfig} {s : PipelineState} (log : CancelsOk cfg s) (key : Key)
    (reason : String) (cause : CancelCause) :
    s.cancelsOf cfg <+: ({ s with cancels := s.cancels.add cfg key reason cause } : PipelineState).cancelsOf cfg := by
  rw [cancelsOf_add log.ended]
  unfold Cancels.add
  split
  · exact List.prefix_refl _
  · rw [Cancels.inForce_append log.within]
    exact List.prefix_append _ _

/-- Recorded first: a cancel changes nothing, or tells the queue (`tellCancel`, the one place the run
calls the queue's `cancel`) in a state with the queue, the driver and the notices of the state it
began in, whose cancels log holds a row of the key: the row that was there, or the one the cancel
appended. -/
theorem cancelTask_first (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) (reason : String)
    (log : CancelsOk cfg s) :
    (s.cancelTask cfg env key reason cause).1 = s
      ∨ ∃ t : PipelineState, (t.cancelOf cfg key).isSome = true ∧ t.queue = s.queue ∧ t.driver = s.driver
        ∧ t.notices = s.notices ∧ (s.cancelTask cfg env key reason cause).1 = t.tellCancel cfg env key := by
  unfold cancelTask
  split
  · rename_i recorded
    exact Or.inr ⟨s, recorded, rfl, rfl, rfl, rfl⟩
  split
  · exact Or.inl rfl
  split
  · exact Or.inl rfl
  split
  · exact Or.inl rfl
  · rename_i recorded _ _ _
    refine Or.inr ⟨{ s with cancels := s.cancels.add cfg key reason cause }, ?_, rfl, rfl,
      rfl, rfl⟩
    rw [cancelOf_appended s log key reason cause (by simpa using recorded)]
    rfl

/-- A cancel that is not late, and whose row cannot be written, leaves the run as it was, and the code
that asked for it gets an error. -/
theorem cancelTask_failed (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) (reason : String)
    (timely : s.late cfg env key = false) (none_ : s.cancelOf cfg key = none) (going : s.stopping = false)
    (fails : env.cancelFails key = true) : s.cancelTask cfg env key reason cause = (s, .failed) := by
  unfold cancelTask
  simp [timely, none_, going, fails]

/-- While the run stops, a cancel appends no row and tells the queue nothing, but of a key whose row the
log holds already, which it tells the queue of. -/
theorem cancelTask_stopping (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) (reason : String)
    (stopping : s.stopping = true) :
    (s.cancelTask cfg env key reason cause).1.cancels = s.cancels
      ∧ ((s.cancelOf cfg key).isSome = false → (s.cancelTask cfg env key reason cause).1 = s) := by
  unfold cancelTask
  cases recorded : (s.cancelOf cfg key).isSome
  · cases held : s.late cfg env key
    · simp only [Bool.false_eq_true, ↓reduceIte, stopping]
      exact ⟨trivial, fun _ => trivial⟩
    · simp only [Bool.false_eq_true, ↓reduceIte]
      exact ⟨trivial, fun _ => trivial⟩
  · simp only [↓reduceIte]
    exact ⟨tellCancel_cancels cfg env s key, fun no => nomatch no⟩

/-- A cancel of a key the cancels log has no row of, that comes once the driver holds the task's result,
changes nothing, and appends no row. -/
theorem cancelTask_late (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) (reason : String)
    (unrecorded : s.cancelOf cfg key = none) (held : s.resultHeld key = true) :
    s.cancelTask cfg env key reason cause = (s, .late) := by
  unfold cancelTask
  simp [unrecorded, late, held]

/-- The reply to a cancel of a key the cancels log has a row of depends on that alone: it is `recorded`,
and the run tells the queue, whatever the driver holds, whether the run stops, and whatever the outside
answers. So a cancel of a key whose cancel an earlier invocation recorded answers as it did there. -/
theorem cancelTask_reply (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) (reason : String)
    (recorded : (s.cancelOf cfg key).isSome = true) :
    s.cancelTask cfg env key reason cause = (s.tellCancel cfg env key, .recorded) := by
  unfold cancelTask
  simp [recorded]

/-- A second cancel of a key appends no row: the cancels log stays as it was. -/
theorem cancelTask_again (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) (reason : String)
    (recorded : (s.cancelOf cfg key).isSome = true) : (s.cancelTask cfg env key reason cause).1.cancels = s.cancels := by
  rcases cancelTask_cancels cfg env s key reason with same | ⟨_, _, none_, _⟩
  · exact same
  · rw [none_] at recorded; cases recorded

/-- What a cancel answers the code that asked: `recorded` once the cancels log holds the key's row. -/
theorem cancelTask_recorded (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) (reason : String)
    (log : CancelsOk cfg s) (recorded : (s.cancelTask cfg env key reason cause).2 = .recorded) :
    ((s.cancelTask cfg env key reason cause).1.cancelOf cfg key).isSome = true := by
  revert recorded
  unfold cancelTask
  split
  · rename_i found
    intro _
    rw [cancelOf_same (tellCancel_cancels cfg env s key)]
    exact found
  split
  · intro no; cases no
  split
  · intro no; cases no
  split
  · intro no; cases no
  · rename_i recorded _ _ _
    intro _
    rw [cancelOf_same (tellCancel_cancels cfg env _ key),
      cancelOf_appended s log key reason cause (by simpa using recorded)]
    rfl

/-! ## The cancel wins -/

/-- In every state a run reaches, when the ids `uuid4` made in the current invocation do not collide:
of a key whose cancel the cancels log records, every result the driver keeps or gave the flow code is
the cancel, with the reason the log records. -/
theorem Reachable.cancel_wins {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) {key : Key} {reason : String}
    (recorded : s.cancelOf cfg key = some reason) : ∀ r ∈ s.driver.resultsOf key, r.reason = some reason := by
  intro r held
  rw [h.reasons apart key r held, recorded]

/-- In every state a run reaches, when the ids `uuid4` made in the current invocation do not collide:
of a key whose cancel the cancels log does not record, no result the driver keeps or gave is a cancel. -/
theorem Reachable.uncancelled {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) {key : Key}
    (none_ : s.cancelOf cfg key = none) : ∀ r ∈ s.driver.resultsOf key, r.reason = none := by
  intro r held
  rw [h.reasons apart key r held, none_]

/-! ## Stopped -/

/-- What a runner promises of the processes of a task's launches: it returns the task's outcome, which
the queue's `done` takes, only once every process of the launch stopped, and starts none for the task
after; so a process of a launch of the task of a key runs only while the queue runs a task of the key.
`processes key`: how many processes of the launches of the task of `key` run, as the outside answers.
The promise of one live attempt of a key (`Promises.one_live_attempt`) rests on it too. Of the
processes on a worker's host, `runnerStops_workers` proves it from the worker's description; of
those on the run's own host, it is `LocalGroupStops`. -/
def RunnerStops (s : PipelineState) (processes : Key → Nat) : Prop :=
  ∀ key, 0 < processes key → s.runs key = true

/-- In every state a run reaches, when the ids `uuid4` made in the current invocation do not collide:
the driver holds a result of a key, the cancel of a cancelled task included, only once the queue's log
tells of the task's end (`finished`); from then on the queue holds no task of the key, queued or
running; and, under the runner's promise, no process of a launch of the task runs. -/
theorem Reachable.cancel_stopped {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) {key : Key} {r : FlowResult}
    (held : r ∈ s.driver.resultsOf key) :
    (∃ result, QueueEvent.finished result ∈ s.queue.log ∧ result.task.key = key)
      ∧ (∀ e ∈ s.queue.queued ++ s.queue.running, e.task.key ≠ key)
      ∧ ∀ processes, RunnerStops s processes → processes key = 0 := by
  have wired := h.wired apart
  have inKeys : key ∈ s.driver.resultKeys := by
    obtain ⟨mem, its⟩ := FlowDriverState.mem_resultsOf.mp held
    unfold FlowDriverState.resultKeys
    rcases mem with kept | replayed | given
    · exact List.mem_append_left _ (List.mem_append_right _ (List.mem_map.mpr ⟨r, kept, its⟩))
    · obtain ⟨entry, entryMem, is⟩ := List.mem_map.mp replayed
      exact List.mem_append_right _ (List.mem_map.mpr ⟨entry, entryMem, by rw [is]; exact its⟩)
    · exact List.mem_append_left _ (List.mem_append_left _
        (its ▸ h.components.driver.done_given r given))
  obtain ⟨result, finished, _, its⟩ := mem_finishedKeys.mp (wired.results.subset inKeys)
  have unheld := h.ended_not_held apart (.inr finished)
  rw [its] at unheld
  refine ⟨⟨result, finished, its⟩, unheld, fun processes promise => ?_⟩
  refine Nat.eq_zero_of_not_pos fun runs => ?_
  have running := promise key runs
  unfold PipelineState.runs at running
  obtain ⟨e, mem, same⟩ := List.any_eq_true.mp running
  exact unheld e (List.mem_append_right _ mem) (by simpa using same)

/-! ## Final across resumes -/

theorem resume_cancels (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (appending : Option TaskResult) {taken : Bool} :
    (s.resume cfg env appending taken).cancels.log = s.cancels.log := rfl

/-- The rows of the cancels log grow: a step appends rows after them, or none. -/
theorem cancelTask_grows {cfg : PipelineConfig} (env : PipelineEnv) {s : PipelineState} (log : CancelsOk cfg s)
    (key : Key) (reason : String) : s.cancelsOf cfg <+: (s.cancelTask cfg env key reason cause).1.cancelsOf cfg := by
  rcases cancelTask_cancels cfg env s key reason with same | ⟨added, _⟩
  · unfold cancelsOf cancelRows; rw [same]; exact List.prefix_refl _
  · have eq : (s.cancelTask cfg env key reason cause).1.cancelsOf cfg
        = ({ s with cancels := s.cancels.add cfg key reason cause } : PipelineState).cancelsOf cfg := by
      unfold cancelsOf cancelRows; rw [added]
    rw [eq]
    exact cancelsOf_add_grows log key reason cause

theorem cancelEach_grows {cfg : PipelineConfig} (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), CancelsOk cfg s →
      s.cancelsOf cfg <+: (keys.foldl (PipelineState.cancelOne cfg env) s).cancelsOf cfg := by
  intro keys
  induction keys with
  | nil => intro s _; exact List.prefix_refl _
  | cons key rest ih =>
    intro s log
    exact (cancelTask_grows env log key unawaitedReason).trans (ih _ (log.cancelTask env key unawaitedReason))

theorem drive_grows {cfg : PipelineConfig} (env : PipelineEnv) {s : PipelineState} (log : CancelsOk cfg s)
    (driver : FlowDriverState) (made : List Task) : s.cancelsOf cfg <+: (s.drive cfg env driver made).cancelsOf cfg := by
  unfold PipelineState.drive
  dsimp only
  have moved : (s.withDriver cfg env driver).cancels = s.cancels := rfl
  have queued := withQueue_cancels cfg env (s.withDriver cfg env driver)
    (extend ((s.withDriver cfg env driver).queueEnv cfg env) s.queue
      (made.filter fun task => (newer s.driver.sent driver.sent).contains task.key))
  have start : s.cancelsOf cfg = ((s.withDriver cfg env driver).withQueue cfg env
      (extend ((s.withDriver cfg env driver).queueEnv cfg env) s.queue
        (made.filter fun task => (newer s.driver.sent driver.sent).contains task.key))).cancelsOf cfg := by
    unfold cancelsOf cancelRows; rw [queued, moved]
  rw [start]
  exact cancelEach_grows env _ _ ((log.same moved).same queued)

theorem grown_same {cfg : PipelineConfig} {began s t : PipelineState} (grown : began.cancelsOf cfg <+: s.cancelsOf cfg)
    (eq : t.cancels = s.cancels) : began.cancelsOf cfg <+: t.cancelsOf cfg := by
  unfold cancelsOf cancelRows at *; rw [eq]; exact grown

/-- In every state an invocation reaches, the rows of the cancels log the invocation began with are the
first rows of the log: a cancel recorded stays recorded. -/
theorem Reachable.cancels_grow {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) : began.cancelsOf cfg <+: s.cancelsOf cfg := by
  induction h with
  | start => exact List.prefix_refl _
  | @called _ _ s env call decl unit asked after params node reached made _ ih =>
    rw [taskCall_called made]
    exact ih.trans (drive_grows (s := { s with graph := (s.graphCall call decl unit asked after params).1, made := env.task :: s.made }) env
      (reached.cancelsOk.same rfl) _ _)
  | @refused _ _ s env call decl unit asked after params why _ refused ih =>
    rw [taskCall_refused refused]; exact grown_same ih rfl
  | pass env _ ih => exact grown_same ih (withQueue_cancels cfg env _ _)
  | done env _ _ _ _ _ _ _ _ _ _ ih => exact grown_same ih (withQueue_cancels cfg env _ _)
  | giveUp env _ ih => exact grown_same ih (withQueue_cancels cfg env _ _)
  | take _ _ _ _ _ _ ih => exact grown_same ih rfl
  | ask _ _ _ _ _ ih => exact grown_same ih rfl
  | emit _ _ _ _ _ _ ih => exact grown_same ih rfl
  | @poll _ _ s key _ _ _ ih => exact grown_same ih (poll_cancels s key)
  | reserve _ _ _ _ ih => exact grown_same ih rfl
  | stop _ ih => exact grown_same ih rfl
  | settle _ _ _ _ ih => exact grown_same ih rfl
  | personNotice _ _ _ ih => exact grown_same ih rfl
  | @notify _ _ s key id text _ ih => exact grown_same ih (notify_cancels cfg s key id text)
  | question _ _ _ _ _ _ _ ih => exact grown_same ih rfl
  | @pollAsk _ _ s key written _ _ _ ih => exact grown_same ih (by rw [(pollAsk_step cfg s key written).shape])
  | handAnswer _ _ _ _ _ _ _ ih => exact grown_same ih rfl
  | @answer _ _ s key number text _ ih => exact grown_same ih (by rw [(answer_step cfg s key number text).shape])
  | @closeAsked _ _ s env ready now lost _ ih => exact grown_same ih (by rw [(closeAsked_step cfg s env ready now lost).shape])
  | readNotices _ _ ih => exact grown_same ih rfl
  | @cancelTask _ _ s env key reason reached _ ih => exact ih.trans (cancelTask_grows env reached.cancelsOk key reason)
  | resume _ _ _ _ _ _ => exact List.prefix_refl _
  | @deadline _ _ s env call seconds inside reached ih =>
    rcases deadline_cases cfg env s call seconds inside with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih
    · exact ih.trans (drive_grows _ reached.cancelsOk _ _)
  | _ => rename_i ih; exact ih.trans (drive_grows _ (‹Reachable cfg _ _ _›).cancelsOk _ _)

/-- In every state an invocation reaches, a cancel that the cancels log recorded as the invocation began
is recorded with the same reason: the resume keeps the log (`resume_cancels`), and a step only appends
to it. With `Reachable.cancel_wins`, the flow code of every later invocation gets that cancel. -/
theorem Reachable.cancel_kept {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) {key : Key} {reason : String} (recorded : began.cancelOf cfg key = some reason) :
    s.cancelOf cfg key = some reason := by
  obtain ⟨more, is⟩ := h.cancels_grow
  unfold cancelOf at *
  rw [← is]
  exact Cancels.reasonOf_append_some recorded more

/-! ## The run's end is no cancel -/

theorem giveUp_cancels (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) :
    (s.withQueue cfg env (Contraagent.giveUp (s.queueEnv cfg env) s.queue)).cancels = s.cancels :=
  withQueue_cancels cfg env _ _

/-- A call of the driver that gives the queue no task and cancels none appends no row. -/
theorem drive_quiet_cancels (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (driver : FlowDriverState)
    (made : List Task) (sent : driver.sent = s.driver.sent) (cancels : driver.cancels = s.driver.cancels)
    (toCancel : driver.toCancel = s.driver.toCancel) :
    (s.drive cfg env driver made).cancels = s.cancels := by
  unfold PipelineState.drive
  dsimp only
  rw [sent, cancels, toCancel, newer_same, newer_same, List.drop_length]
  exact withQueue_cancels cfg env _ _

/-- The cancel of every flow call as the run is over (`_cancel_rest`) appends no row. -/
theorem cancelRest_cancels (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) :
    (s.drive cfg env s.driver.cancelRest).cancels = s.cancels :=
  drive_quiet_cancels cfg env s _ [] rfl rfl rfl

/-! ## The queue's cancel of a key: what it marks -/

theorem tellCancel_queue_eq (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) :
    (s.tellCancel cfg env key).queue = (s.withQueue cfg env (cancel (s.queueEnv cfg env) s.queue key).1).queue := by
  unfold tellCancel
  dsimp only
  split <;> rfl

/-- A running task the queue's cancel of `key` leaves marked was running and marked, or is of `key`. -/
theorem cancel_marks (env : QueueEnv) (q : QueueState) (key : Key) (unmarked : ∀ e ∈ q.queued, e.cancelled = false)
    {e : QueueEntry} (mem : e ∈ (cancel env q key).1.running) (mark : e.cancelled = true) :
    (∃ old ∈ q.running, old.task.key = e.task.key ∧ old.cancelled = true) ∨ e.task.key = key := by
  cases found : q.queued.find? (·.task.key == key) with
  | some f =>
    obtain ⟨old, held, _, okey, omark⟩ := (QueueState.cancel_queued env q key found).1.marked unmarked mem mark
    exact .inl ⟨old, held, okey, omark⟩
  | none =>
    cases runs : q.running.any (·.task.key == key) with
    | true =>
      rw [QueueState.cancel_running env q key found runs] at mem
      obtain ⟨r, held, rfl⟩ := List.mem_map.mp mem
      by_cases isKey : (r.task.key == key) = true
      · simp only [isKey, ↓reduceIte] at mark ⊢
        exact .inr (by simpa using isKey)
      · simp only [isKey, Bool.false_eq_true, ↓reduceIte] at mark ⊢
        exact .inl ⟨r, held, rfl, mark⟩
    | false =>
      rw [QueueState.cancel_idle env q key found runs] at mem
      exact .inl ⟨e, mem, rfl, mark⟩

/-! ## Every task the queue marked has its row -/

/-- Every running task the queue marked as cancelled has its key's row in the cancels log. -/
def Marked (cfg : PipelineConfig) (s : PipelineState) : Prop :=
  ∀ e ∈ s.queue.running, e.cancelled = true → (s.cancelOf cfg e.task.key).isSome = true

/-- A state whose running tasks are those of `s` with their marks, and whose cancels log holds the rows of
that of `s`. -/
theorem Marked.grown {cfg : PipelineConfig} {s t : PipelineState} (h : Marked cfg s) (running : t.queue.running = s.queue.running)
    (grown : s.cancelsOf cfg <+: t.cancelsOf cfg) : Marked cfg t := by
  intro e mem mark
  rw [running] at mem
  obtain ⟨found, is⟩ := Option.isSome_iff_exists.mp (h e mem mark)
  obtain ⟨more, rows⟩ := grown
  unfold cancelOf at is ⊢
  rw [← rows, Cancels.reasonOf_append_some is]
  rfl

theorem Marked.same {cfg : PipelineConfig} {s t : PipelineState} (h : Marked cfg s) (running : t.queue.running = s.queue.running)
    (cancels : t.cancels = s.cancels) : Marked cfg t :=
  h.grown running (by unfold cancelsOf cancelRows; rw [cancels]; exact List.prefix_refl _)

/-- A call of the queue that moves its tasks (`Moved`), from a queue that holds no queued task marked. -/
theorem Marked.withQueue {cfg : PipelineConfig} {s : PipelineState} (h : Marked cfg s) (env : PipelineEnv) {q : QueueState}
    (moved : QueueState.Moved s.queue q) (unmarked : ∀ e ∈ s.queue.queued, e.cancelled = false) :
    Marked cfg (s.withQueue cfg env q) := by
  intro e mem mark
  rw [(withQueue_queue cfg env s q).running] at mem
  obtain ⟨old, held, _, key, omark⟩ := moved.marked unmarked mem mark
  rw [cancelOf_same (withQueue_cancels cfg env s q), ← key]
  exact h old held omark

/-- The run tells the queue to cancel `key`, whose row the cancels log holds. -/
theorem Marked.tellCancel {cfg : PipelineConfig} {s : PipelineState} (h : Marked cfg s) (env : PipelineEnv)
    (reached : Contraagent.Reachable cfg.queue s.queue) {key : Key} (recorded : (s.cancelOf cfg key).isSome = true) :
    Marked cfg (s.tellCancel cfg env key) := by
  intro e mem mark
  rw [tellCancel_queue_eq, (withQueue_queue cfg env _ _).running] at mem
  rw [cancelOf_same (tellCancel_cancels cfg env s key)]
  rcases cancel_marks _ s.queue key reached.unmarked mem mark with ⟨old, held, okey, omark⟩ | isKey
  · rw [← okey]; exact h old held omark
  · rw [isKey]; exact recorded

/-- A cancel of the run: the queue is told only of a key whose row the cancels log holds. -/
theorem Marked.cancelTask {cfg : PipelineConfig} {s : PipelineState} (h : Marked cfg s) (log : CancelsOk cfg s)
    (reached : Contraagent.Reachable cfg.queue s.queue) (env : PipelineEnv) (key : Key) (reason : String) :
    Marked cfg (s.cancelTask cfg env key reason cause).1 := by
  unfold PipelineState.cancelTask
  split
  · rename_i recorded
    exact h.tellCancel env reached recorded
  split
  · exact h
  split
  · exact h
  split
  · exact h
  · rename_i recorded _ _ _
    have grown := cancelsOf_add_grows log key reason cause
    have appended : Marked cfg ({ s with cancels := s.cancels.add cfg key reason cause }
        : PipelineState) := h.grown (t := { s with cancels := s.cancels.add cfg key reason cause })
      rfl grown
    have row : (({ s with cancels := s.cancels.add cfg key reason cause } : PipelineState).cancelOf
        cfg key).isSome = true := by
      rw [cancelOf_appended s log key reason cause (by simpa using recorded)]; rfl
    exact appended.tellCancel env reached row

theorem Marked.cancelEach {cfg : PipelineConfig} (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), Marked cfg s → CancelsOk cfg s → Contraagent.Reachable cfg.queue s.queue →
      Marked cfg (keys.foldl (PipelineState.cancelOne cfg env) s) := by
  intro keys
  induction keys with
  | nil => intro s h _ _; exact h
  | cons key rest ih =>
    intro s h log reached
    exact ih _ (h.cancelTask log reached env key unawaitedReason) (log.cancelTask env key unawaitedReason)
      (cancelTask_queue env reached key unawaitedReason)

theorem Marked.drive {cfg : PipelineConfig} {s : PipelineState} (h : Marked cfg s) (log : CancelsOk cfg s)
    (reached : Contraagent.Reachable cfg.queue s.queue) (env : PipelineEnv) (driver : FlowDriverState) (made : List Task) :
    Marked cfg (s.drive cfg env driver made) := by
  unfold PipelineState.drive
  dsimp only
  have moved : Marked cfg (s.withDriver cfg env driver) := h.same rfl rfl
  exact Marked.cancelEach env _ _ (moved.withQueue env (QueueState.Arrived.extend _ _ _).toMoved reached.unmarked)
    ((log.same (t := s.withDriver cfg env driver) rfl).same (withQueue_cancels cfg env _ _))
    ((withQueue_queue cfg env _ _).reachable (Contraagent.Reachable.extended _ _ _ reached))

theorem Marked.asksStep {cfg : PipelineConfig} {s t : PipelineState} (h : Marked cfg s) (step : AsksStep s t) :
    Marked cfg t :=
  h.same step.woken.running (by rw [step.shape])

/-- In every state a run reaches, every running task the queue marked as cancelled has its key's row in
the cancels log: the run tells the queue to cancel a key only once the row is there, and a row stays. -/
theorem Reachable.marked_recorded {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) : Marked cfg s := by
  induction h with
  | start => intro e mem; cases mem
  | @called _ _ s env call decl unit asked after params node reached made _ ih =>
    rw [taskCall_called made]
    exact Marked.drive (s := { s with graph := (s.graphCall call decl unit asked after params).1, made := env.task :: s.made }) ih
      (reached.cancelsOk.same rfl) reached.components.queue env _ _
  | @refused _ _ s env call decl unit asked after params why _ refused ih =>
    rw [taskCall_refused refused]; exact ih.same rfl rfl
  | @pass _ _ s env reached ih =>
    exact ih.withQueue env (QueueState.Arrived.pass _ _ _ _).toMoved reached.components.queue.unmarked
  | @done _ _ s env id outcome waitS reached _ _ _ _ _ _ ih =>
    exact ih.withQueue env (QueueState.Moved.done _ _ _ _ _ _ _) reached.components.queue.unmarked
  | @giveUp _ _ s env reached ih =>
    exact ih.withQueue env (QueueState.Arrived.giveUp _ _).toMoved reached.components.queue.unmarked
  | take _ _ _ _ _ _ ih => exact ih.same rfl rfl
  | ask _ _ _ _ _ ih => exact ih.same rfl rfl
  | emit _ _ _ _ _ _ ih => exact ih.same rfl rfl
  | @poll _ _ s key _ _ _ ih =>
    exact ih.same (by unfold PipelineState.poll; split <;> (try split) <;> rfl) (poll_cancels s key)
  | reserve _ _ _ _ ih => exact ih.same rfl rfl
  | settle _ _ _ _ ih => exact ih.same rfl rfl
  | personNotice _ _ _ ih => exact ih.same rfl rfl
  | @notify _ _ s key id text _ ih =>
    exact ih.same (by rw [notify_queue]) (notify_cancels cfg s key id text)
  | question _ _ _ _ _ _ _ ih => exact ih.same rfl rfl
  | @pollAsk _ _ s key written _ _ _ ih => exact ih.asksStep (pollAsk_step cfg s key written)
  | handAnswer _ _ _ _ _ _ _ ih => exact ih.same rfl rfl
  | @answer _ _ s key number text _ ih => exact ih.asksStep (answer_step cfg s key number text)
  | @closeAsked _ _ s env ready now lost _ ih => exact ih.asksStep (closeAsked_step cfg s env ready now lost)
  | readNotices _ _ ih => exact ih.same rfl rfl
  | stop _ ih => exact ih.same rfl rfl
  | cancelTask env key reason reached _ ih => exact ih.cancelTask reached.cancelsOk reached.components.queue env key reason
  | resume _ _ _ _ _ _ => intro e mem; cases mem
  | @deadline _ _ s env call seconds inside reached ih =>
    rcases deadline_cases cfg env s call seconds inside with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih
    · exact ih.drive reached.cancelsOk reached.components.queue _ _ _
  | _ =>
    rename_i ih
    exact ih.drive (‹Reachable cfg _ _ _›).cancelsOk (‹Reachable cfg _ _ _›).components.queue _ _ _

/-! ## The run's stop: no cancel is recorded -/

theorem tellCancel_stopping (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) :
    (s.tellCancel cfg env key).stopping = s.stopping := by
  have each : ∀ (events : List QueueEvent) (t : PipelineState), (events.foldl (handle cfg env) t).stopping = t.stopping := by
    intro events
    induction events with
    | nil => intro t; rfl
    | cons event rest ih =>
      intro t
      refine (ih _).trans ?_
      cases event with
      | start => simp only [handle]; split <;> (try split) <;> rfl
      | asked task number => show (t.wakeAnswered cfg task.key number).stopping = _; rw [wakeAnswered_shape]
      | _ => rfl
  unfold tellCancel withQueue
  dsimp only
  split
  · exact each _ _
  · exact each _ _

/-- A cancel while the run stops appends no row, and the run stays stopping. -/
theorem cancelTask_stopped (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) (reason : String)
    (stopping : s.stopping = true) :
    (s.cancelTask cfg env key reason cause).1.cancels = s.cancels ∧ (s.cancelTask cfg env key reason cause).1.stopping = true := by
  refine ⟨(cancelTask_stopping cfg env s key reason stopping).1, ?_⟩
  rw [← stopping]
  exact cancelTask_induct (·.stopping = s.stopping) rfl fun c => tellCancel_stopping cfg env _ key

theorem cancelEach_stopped (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), s.stopping = true →
      (keys.foldl (PipelineState.cancelOne cfg env) s).cancels = s.cancels
        ∧ (keys.foldl (PipelineState.cancelOne cfg env) s).stopping = true := by
  intro keys
  induction keys with
  | nil => intro s stopping; exact ⟨rfl, stopping⟩
  | cons key rest ih =>
    intro s stopping
    obtain ⟨cancels, still⟩ := cancelTask_stopped cfg env s key unawaitedReason stopping
    obtain ⟨cancels', still'⟩ := ih _ still
    exact ⟨cancels'.trans cancels, still'⟩

/-- After the run's stop, a call of the driver appends no cancel row and the run stays stopping: the
cancel of the flow calls (`cancelRest`), their close (`closeRest`) and the end of each of them (`ended`),
whose cancels of the `Task.cancelUnawaited` tasks no flow call waits for any more record nothing. -/
theorem drive_stopped (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (driver : FlowDriverState)
    (made : List Task) (stopping : s.stopping = true) :
    (s.drive cfg env driver made).cancels = s.cancels ∧ (s.drive cfg env driver made).stopping = true := by
  unfold PipelineState.drive
  dsimp only
  have queued := withQueue_cancels cfg env (s.withDriver cfg env driver)
    (extend ((s.withDriver cfg env driver).queueEnv cfg env) s.queue
      (made.filter fun task => (newer s.driver.sent driver.sent).contains task.key))
  have still : ((s.withDriver cfg env driver).withQueue cfg env
      (extend ((s.withDriver cfg env driver).queueEnv cfg env) s.queue
        (made.filter fun task => (newer s.driver.sent driver.sent).contains task.key))).stopping = true := by
    unfold withQueue
    have each : ∀ (events : List QueueEvent) (t : PipelineState), (events.foldl (handle cfg env) t).stopping = t.stopping := by
      intro events
      induction events with
      | nil => intro t; rfl
      | cons event rest ih =>
        intro t
        refine (ih _).trans ?_
        cases event with
        | start => simp only [handle]; split <;> (try split) <;> rfl
        | asked task number => show (t.wakeAnswered cfg task.key number).stopping = _; rw [wakeAnswered_shape]
        | _ => rfl
    rw [each]
    exact stopping
  obtain ⟨cancels, still'⟩ := cancelEach_stopped cfg env _ _ still
  exact ⟨cancels.trans queued, still'⟩

/-- A task call after the run's stop appends no cancel row. -/
theorem taskCall_stopped (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (call : Option FlowCallPath)
    (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key) (params : String) (stopping : s.stopping = true) :
    (s.taskCall cfg env call decl unit asked after params).cancels = s.cancels
      ∧ (s.taskCall cfg env call decl unit asked after params).stopping = true := by
  unfold taskCall
  split
  · exact ⟨rfl, stopping⟩
  · exact drive_stopped cfg env { s with graph := (s.graphCall call decl unit asked after params).1, made := env.task :: s.made } _ _ stopping

/-- `t` stops when `s` does, and holds the cancels log that the run's stop found as `s` does. -/
def SameStop (s t : PipelineState) : Prop :=
  t.stopping = s.stopping ∧ t.cancelsAtStop = s.cancelsAtStop

theorem SameStop.refl (s : PipelineState) : SameStop s s := ⟨rfl, rfl⟩

theorem SameStop.trans {s t u : PipelineState} (first : SameStop s t) (second : SameStop t u) : SameStop s u :=
  ⟨second.1.trans first.1, second.2.trans first.2⟩

theorem handleAll_sameStop (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (events : List QueueEvent) (s : PipelineState), SameStop s (events.foldl (handle cfg env) s) := by
  intro events
  induction events with
  | nil => intro s; exact .refl s
  | cons event rest ih =>
    intro s
    refine SameStop.trans ?_ (ih _)
    cases event with
    | start => simp only [handle]; split <;> (try split) <;> exact ⟨rfl, rfl⟩
    | asked task number =>
      show SameStop s (s.wakeAnswered cfg task.key number)
      rw [wakeAnswered_shape]; exact ⟨rfl, rfl⟩
    | _ => exact ⟨rfl, rfl⟩

theorem withQueue_sameStop (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (q : QueueState) :
    SameStop s (s.withQueue cfg env q) :=
  handleAll_sameStop cfg env _ { s with queue := q }

theorem tellCancel_sameStop (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) :
    SameStop s (s.tellCancel cfg env key) := by
  unfold tellCancel
  dsimp only
  split
  · exact withQueue_sameStop cfg env _ _
  · exact withQueue_sameStop cfg env _ _

theorem cancelTask_sameStop (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) (reason : String) :
    SameStop s (s.cancelTask cfg env key reason cause).1 :=
  cancelTask_induct (SameStop s) (.refl s) fun c => tellCancel_sameStop cfg env { s with cancels := c } key

theorem cancelEach_sameStop (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), SameStop s (keys.foldl (PipelineState.cancelOne cfg env) s) := by
  intro keys
  induction keys with
  | nil => intro s; exact .refl s
  | cons key rest ih => intro s; exact (cancelTask_sameStop cfg env s key unawaitedReason).trans (ih _)

theorem drive_sameStop (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (driver : FlowDriverState)
    (made : List Task) : SameStop s (s.drive cfg env driver made) := by
  unfold PipelineState.drive
  dsimp only
  exact (withQueue_sameStop cfg env (s.withDriver cfg env driver) _).trans (cancelEach_sameStop cfg env _ _)

theorem taskCall_sameStop (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (call : Option FlowCallPath)
    (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key) (params : String) :
    SameStop s (s.taskCall cfg env call decl unit asked after params) := by
  unfold taskCall
  split
  · exact ⟨rfl, rfl⟩
  · exact drive_sameStop cfg env { s with graph := (s.graphCall call decl unit asked after params).1, made := env.task :: s.made } _ _

/-- A step from `s` to `t` that keeps whether the run stops and the log its stop found, and that
appends no cancel row while the run stops, keeps the cancels log as the stop found it. -/
theorem stopped_step {s t : PipelineState} (ih : s.stopping = true → s.cancels = s.cancelsAtStop)
    (same : SameStop s t) (kept : s.stopping = true → t.cancels = s.cancels) :
    t.stopping = true → t.cancels = t.cancelsAtStop := by
  intro stopping
  have was : s.stopping = true := same.1 ▸ stopping
  rw [kept was, ih was, same.2]

/-- Once the run stops, no cancel is recorded. In every state an invocation reaches, while the run
stops, the cancels log is the log as the step that stopped the run found it: no step after the stop
appends a cancel row, until the next resume, from which the run does not stop. -/
theorem Reachable.stopped_cancels {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) : s.stopping = true → s.cancels = s.cancelsAtStop := by
  induction h with
  | start => intro stopping; cases stopping
  | stop _ _ => intro _; rfl
  | resume _ _ _ _ _ _ => intro stopping; cases stopping
  | @called _ _ s env call decl unit asked after params node _ _ _ ih =>
    exact stopped_step ih (taskCall_sameStop cfg env s call decl unit asked after params)
      fun was => (taskCall_stopped cfg env s call decl unit asked after params was).1
  | @refused _ _ s env call decl unit asked after params why _ _ ih =>
    exact stopped_step ih (taskCall_sameStop cfg env s call decl unit asked after params)
      fun was => (taskCall_stopped cfg env s call decl unit asked after params was).1
  | pass env _ ih => exact stopped_step ih (withQueue_sameStop cfg env _ _) fun _ => withQueue_cancels cfg env _ _
  | done env _ _ _ _ _ _ _ _ _ _ ih =>
    exact stopped_step ih (withQueue_sameStop cfg env _ _) fun _ => withQueue_cancels cfg env _ _
  | giveUp env _ ih => exact stopped_step ih (withQueue_sameStop cfg env _ _) fun _ => withQueue_cancels cfg env _ _
  | take _ _ _ _ _ _ ih => exact stopped_step ih ⟨rfl, rfl⟩ fun _ => rfl
  | ask _ _ _ _ _ ih => exact stopped_step ih ⟨rfl, rfl⟩ fun _ => rfl
  | emit _ _ _ _ _ _ ih => exact stopped_step ih ⟨rfl, rfl⟩ fun _ => rfl
  | @poll _ _ s key _ _ _ ih =>
    refine stopped_step ih ?_ fun _ => poll_cancels s key
    unfold PipelineState.poll
    split
    · exact ⟨rfl, rfl⟩
    · split <;> exact ⟨rfl, rfl⟩
  | reserve _ _ _ _ ih => exact stopped_step ih ⟨rfl, rfl⟩ fun _ => rfl
  | settle _ _ _ _ ih => exact stopped_step ih ⟨rfl, rfl⟩ fun _ => rfl
  | personNotice _ _ _ ih => exact stopped_step ih ⟨rfl, rfl⟩ fun _ => rfl
  | @notify _ _ s key id text _ ih =>
    refine stopped_step ih ?_ fun _ => notify_cancels cfg s key id text
    rcases notify_cases cfg s key id text with is | is <;> rw [is] <;> exact ⟨rfl, rfl⟩
  | question _ _ _ _ _ _ _ ih => exact stopped_step ih ⟨rfl, rfl⟩ fun _ => rfl
  | @pollAsk _ _ s key written _ _ _ ih =>
    have shape := (pollAsk_step cfg s key written).shape
    exact stopped_step ih (by rw [shape]; exact ⟨rfl, rfl⟩) fun _ => by rw [shape]
  | handAnswer _ _ _ _ _ _ _ ih => exact stopped_step ih ⟨rfl, rfl⟩ fun _ => rfl
  | @answer _ _ s key number text _ ih =>
    have shape := (answer_step cfg s key number text).shape
    exact stopped_step ih (by rw [shape]; exact ⟨rfl, rfl⟩) fun _ => by rw [shape]
  | @closeAsked _ _ s env ready now lost _ ih =>
    have shape := (closeAsked_step cfg s env ready now lost).shape
    exact stopped_step ih (by rw [shape]; exact ⟨rfl, rfl⟩) fun _ => by rw [shape]
  | readNotices _ _ ih => exact stopped_step ih ⟨rfl, rfl⟩ fun _ => rfl
  | @cancelTask _ _ s env key reason _ _ ih =>
    exact stopped_step ih (cancelTask_sameStop cfg env s key reason)
      fun was => (cancelTask_stopped cfg env s key reason was).1
  | @deadline _ _ s env call seconds inside _ ih =>
    rcases deadline_cases cfg env s call seconds inside with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih
    · exact stopped_step ih (drive_sameStop cfg env s _ _) fun was => (drive_stopped cfg env s _ _ was).1
  | _ =>
    rename_i ih
    exact stopped_step ih (drive_sameStop cfg _ _ _ _) fun was => (drive_stopped cfg _ _ _ _ was).1

end PipelineState

/-- info: 'Contraagent.PipelineState.Reachable.cancel_wins' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.cancel_wins

/-- info: 'Contraagent.PipelineState.Reachable.cancel_stopped' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.cancel_stopped

/-- info: 'Contraagent.PipelineState.Reachable.cancel_kept' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.cancel_kept

/-- info: 'Contraagent.PipelineState.Reachable.marked_recorded' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.marked_recorded

/-- info: 'Contraagent.PipelineState.Reachable.stopped_cancels' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.stopped_cancels

end Contraagent
