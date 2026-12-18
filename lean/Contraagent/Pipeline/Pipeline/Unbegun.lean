import Contraagent.Pipeline.Pipeline.Unfinished

/-!
# A task whose life could not begin does not run

As a task whose kind emits rows starts with no life of them begun in the current invocation, the
run begins one (`handle`); when that begin fails (`PipelineEnv.beginFails`), its `began` row
written whole or not at all (`PipelineEnv.beganWritten`), the key gets no entry in `polled`, and
the task does not start (`Run._begin_life`, `NotStarted`): the run's runner returns
`launch_failed` before the task's coding agent or its Python function runs (`_Marking`). So,
while a key's life has not begun in the invocation (`unbegun`), no session of its task takes
notices or is handed an answer, the task emits no row and asks no question, and the queue's poll
finds nothing of it (`PipelineState.Reachable`), and its end is the queue's `done` with that outcome.

A key gains an entry in `polled` only as its life begins, and keeps it to the invocation's end.
So a key whose life has not begun in a state of an invocation had none in any earlier state of
it, and of every attempt of its task in the invocation so far, the life could not begin. In
every state an invocation reaches, of such a key (`Reachable.unbegun_unrun`): its emitted rows
log is the one the invocation began with, with only the `began` rows of failed begins after it,
nothing emitted and no life ended; its notices log is the one the invocation began with, with
rows after it none of which hands a notice to a session; and the journal row the run records of
any result of it names no life. A later start of the task, as the queue retries it, tries the
begin again, and the task runs once it begins.
-/

namespace Contraagent

variable {cause : CancelCause}

namespace PipelineState

/-- Rows of a notices log none of which hands a notice to a session. -/
def Quiet (rows : List NoticeRow) : Prop :=
  ∀ session point numbers, NoticeRow.handed session point numbers ∉ rows

theorem quiet_append {a b : List NoticeRow} (first : Quiet a) (second : Quiet b) : Quiet (a ++ b) := by
  intro session point numbers mem
  rcases List.mem_append.mp mem with old | new
  · exact first session point numbers old
  · exact second session point numbers new

/-- A send appends a sent notice, a refused one, or nothing: no row that hands a notice. -/
theorem send_unhanded (sender : NoticeSender) (text : String) (maxNotices maxLength : Option Nat)
    (log : List NoticeRow) :
    ∃ more, (Notices.send sender text maxNotices maxLength log).1 = log ++ more ∧ Quiet more := by
  unfold Notices.send
  split
  · exact ⟨[.sent sender text none none], rfl, by simp [Quiet]⟩
  · unfold Notices.refuse
    cases sender
    · exact ⟨[], by simp, by simp [Quiet]⟩
    · exact ⟨[.refused _ _ _ _ _], rfl, by simp [Quiet]⟩

/-- An answer appends a sent answer, a refused one, or nothing: no row that hands a notice. -/
theorem sendAnswer_quiet (life question : Nat) (text : String) (ended : Bool) (log : List NoticeRow) :
    ∃ more, (Notices.sendAnswer life question text ended log).1 = log ++ more ∧ Quiet more := by
  unfold Notices.sendAnswer
  split
  · exact ⟨[], by simp, by simp [Quiet]⟩
  · split
    · exact ⟨[_], rfl, by simp [Quiet]⟩
    · exact ⟨[_], rfl, by simp [Quiet]⟩

/-- The end of a life appends a `closed` row or nothing. -/
theorem close_quiet (log : List NoticeRow) : ∃ more, Notices.close log = log ++ more ∧ Quiet more :=
  close_shape log

/-- A new life appends a `reopened` row or nothing. -/
theorem reopen_quiet (log : List NoticeRow) : ∃ more, Notices.reopen log = log ++ more ∧ Quiet more := by
  unfold Notices.reopen
  split
  · exact ⟨[.reopened], rfl, by simp [Quiet]⟩
  · exact ⟨[], by simp, by simp [Quiet]⟩

/-- A notice of flow code with an id appends a sent notice, a refused one, or nothing. -/
theorem notify_unhanded (l : Option Nat) (id : Option String) (text : String) (maxNotices maxLength : Option Nat)
    (log : List NoticeRow) : ∃ more, (Notices.notify l id text maxNotices maxLength log).1 = log ++ more ∧ Quiet more := by
  rcases Notices.notify_shapes l id text maxNotices maxLength log with same | ⟨_, _, _, more⟩ | ⟨_, more⟩
  · exact ⟨[], by simp [same], by simp [Quiet]⟩
  · exact ⟨[_], more, by simp [Quiet]⟩
  · exact ⟨[_], more, by simp [Quiet]⟩

/-- The notices the run places append no row that hands a notice. -/
theorem placed_quiet {log next : List NoticeRow} (h : Placed log next) : ∃ more, next = log ++ more ∧ Quiet more := by
  obtain ⟨added, is, rows⟩ := h.appends
  exact ⟨added, is, fun session point numbers mem => by
    rcases rows _ mem with ⟨_, _, is⟩ | ⟨_, _, _, _, is⟩ <;> cases is⟩

/-- Rows of an emitted rows log each of which is a `began` row: no row emitted, and no life
ended. -/
def Opened (rows : List EmittedRow) : Prop :=
  ∀ row ∈ rows, ∃ life fingerprint, row = .began life fingerprint

theorem opened_append {a b : List EmittedRow} (first : Opened a) (second : Opened b) : Opened (a ++ b) := by
  intro row mem
  rcases List.mem_append.mp mem with old | new
  · exact first row old
  · exact second row new

/-- What the current invocation, which began with the state `began`, did to the logs of `key` in
`s`: its emitted rows log is the one the invocation began with, with only `began` rows after it,
those of begins that failed after their row reached the file; and its notices log is the one the
invocation began with, with rows after it none of which hands a notice. -/
def Unrun (cfg : PipelineConfig) (began s : PipelineState) (key : Key) : Prop :=
  (∃ opened, s.emittedOf cfg key = began.emittedOf cfg key ++ opened ∧ Opened opened)
    ∧ ∃ added, s.noticesOf cfg key = began.noticesOf cfg key ++ added ∧ Quiet added

/-- `Unrun` of every key whose life could not begin. -/
def UnrunAll (cfg : PipelineConfig) (began s : PipelineState) : Prop :=
  ∀ key, s.unbegun cfg key = true → Unrun cfg began s key

theorem UnrunAll.fresh (cfg : PipelineConfig) (s : PipelineState) : UnrunAll cfg s s :=
  fun _ _ => ⟨⟨[], by simp, fun _ mem => nomatch mem⟩, [], by simp, fun _ _ _ mem => nomatch mem⟩

/-- A state with the same emitted rows, the same notices and the same keys whose life could not
begin. -/
theorem UnrunAll.same {cfg : PipelineConfig} {began s t : PipelineState} (h : UnrunAll cfg began s)
    (unbegun : t.unbegun cfg = s.unbegun cfg) (emitted : t.emitted = s.emitted) (notices : t.notices = s.notices) :
    UnrunAll cfg began t := by
  intro key un
  rw [unbegun] at un
  obtain ⟨em, added, is, quiet⟩ := h key un
  refine ⟨?_, added, ?_, quiet⟩
  · simp only [emittedOf, emittedLog, emitted]
    exact em
  · simp only [noticesOf, noticesLog, notices]
    exact is

/-- A change of one key's notices log that appends rows none of which hands a notice, when the
key's life could not begin. -/
theorem UnrunAll.withNotices {cfg : PipelineConfig} {began s : PipelineState} (h : UnrunAll cfg began s)
    (ended : s.LogsEnded) (changed : Key) (change : List NoticeRow → List NoticeRow) (grows : ∀ log, log <+: change log)
    (quiet : s.unbegun cfg changed = true →
      ∃ more, change (s.noticesOf cfg changed) = s.noticesOf cfg changed ++ more ∧ Quiet more) :
    UnrunAll cfg began (s.withNotices cfg changed change) := by
  intro key un
  obtain ⟨em, added, is, still⟩ := h key un
  refine ⟨em, ?_⟩
  rw [withNotices_noticesOf ended _ _ _ grows]
  split
  · rename_i same
    subst same
    obtain ⟨more, grown, moreQuiet⟩ := quiet un
    exact ⟨added ++ more, by rw [grown, is, List.append_assoc], quiet_append still moreQuiet⟩
  · exact ⟨added, is, still⟩

/-- A change of one key's emitted rows log that appends only `began` rows to it when the key's
life could not begin. -/
theorem UnrunAll.withEmitted {cfg : PipelineConfig} {began s : PipelineState} (h : UnrunAll cfg began s)
    (ended : s.LogsEnded) (changed : Key) (change : List EmittedRow → List EmittedRow) (grows : ∀ log, log <+: change log)
    (kept : s.unbegun cfg changed = true →
      ∃ more, change (s.emittedOf cfg changed) = s.emittedOf cfg changed ++ more ∧ Opened more) :
    UnrunAll cfg began (s.withEmitted cfg changed change) := by
  intro key un
  obtain ⟨⟨opened, em, onlyBegan⟩, rest⟩ := h key un
  refine ⟨?_, rest⟩
  rw [emittedOf_change ended cfg changed key change grows]
  split
  · rename_i same
    subst same
    obtain ⟨more, grown, moreBegan⟩ := kept un
    exact ⟨opened ++ more, by rw [grown, em, List.append_assoc], opened_append onlyBegan moreBegan⟩
  · exact ⟨opened, em, onlyBegan⟩

/-- The run ends a life only of a key with an entry in `polled`. -/
theorem UnrunAll.finishLife {cfg : PipelineConfig} {began s : PipelineState} (h : UnrunAll cfg began s)
    (ended : s.LogsEnded) (key : Key) : UnrunAll cfg began (s.finishLife cfg key) := by
  unfold PipelineState.finishLife
  refine h.withEmitted ended key _ (finishLife_grows s key) fun un => ⟨[], ?_, fun _ mem => nomatch mem⟩
  simp only [unbegun, Bool.and_eq_true, Option.isNone_iff_eq_none] at un
  simp [un.2]

/-- A new life of a key, and its entry in `polled`: its life began. -/
theorem UnrunAll.begin {cfg : PipelineConfig} {began s : PipelineState} (h : UnrunAll cfg began s)
    (ended : s.LogsEnded) (key : Key) (change : List EmittedRow → List EmittedRow) (grows : ∀ log, log <+: change log) :
    UnrunAll cfg began ((s.withEmitted cfg key change).withPolled key 0) := by
  intro other un
  by_cases same : other = key
  · subst same
    simp [unbegun, withPolled] at un
  · have look : ((s.withEmitted cfg key change).withPolled key 0).polled.lookup other
        = s.polled.lookup other := by
      show ((key, 0) :: (s.withEmitted cfg key change).polled.filter (·.1 != key)).lookup other
        = _
      rw [lookup_set, ite_eq_right same]
      rfl
    have before : s.unbegun cfg other = true := by
      have kept : ((s.withEmitted cfg key change).withPolled key 0).unbegun cfg other
          = s.unbegun cfg other := by
        simp only [unbegun, look]
      rw [← kept]
      exact un
    obtain ⟨⟨opened, em, onlyBegan⟩, rest⟩ := h other before
    refine ⟨⟨opened, ?_, onlyBegan⟩, rest⟩
    show (s.withEmitted cfg key change).emittedOf cfg other = _
    rw [emittedOf_change ended cfg key other _ grows, ite_eq_right same]
    exact em

/-- The run places the notices it holds for a key: rows none of which hands a notice. -/
theorem UnrunAll.place {cfg : PipelineConfig} {began s : PipelineState} (h : UnrunAll cfg began s)
    (ended : s.LogsEnded) (key : Key) {fails : Bool} : UnrunAll cfg began (s.place cfg key fails) := by
  rcases place_cases cfg s key fails with ⟨_, is⟩ | ⟨_, is⟩ <;> rw [is]
  · exact h.same rfl rfl rfl
  · exact (h.withNotices ended key _ (placeAll_grows _ _ _ _ _) fun _ =>
      placed_quiet (placeAll_placed _ _ _ _ _ _ (noticeLife_side s cfg key))).same rfl rfl rfl

/-- A notice of flow code: held, or rows none of which hands a notice. -/
theorem UnrunAll.notify {cfg : PipelineConfig} {began s : PipelineState} (h : UnrunAll cfg began s)
    (ended : s.LogsEnded) (key : Key) (id : Option String) (text : String) :
    UnrunAll cfg began (s.notify cfg key id text) := by
  rcases notify_cases cfg s key id text with is | is <;> rw [is]
  · exact h.same rfl rfl rfl
  · exact (h.withNotices ended key _ (Notices.notify_grows _ _ _ _ _) fun _ => notify_unhanded _ _ _ _ _ _).same rfl rfl rfl

/-- The run handles an event of the queue. -/
theorem UnrunAll.handle {cfg : PipelineConfig} {began s : PipelineState} (h : UnrunAll cfg began s)
    (ended : s.LogsEnded) (env : PipelineEnv) (event : QueueEvent) :
    UnrunAll cfg began (PipelineState.handle cfg env s event) := by
  cases event with
  | queued task => exact h.withNotices ended _ _ Notices.reopen_grows fun _ => reopen_quiet _
  | start task attempt running slots =>
    simp only [PipelineState.handle]
    split
    · split
      · exact (h.withEmitted ended task.key _ (Emitted.begin_prefix task.fingerprint) fun _ =>
          ⟨[.began (Emitted.lives (s.emittedOf cfg task.key)) task.fingerprint], rfl,
            fun _ mem => ⟨_, _, List.mem_singleton.mp mem⟩⟩).place
          (ended.withEmitted cfg _ _) task.key
      · exact h.place ended task.key
    · refine UnrunAll.place ?_ ?_ task.key
      · split
        · exact (h.begin ended task.key _ (beginRows_prefix _ task)).same rfl rfl rfl
        · exact h.same rfl rfl rfl
      · split
        · exact ((ended.withEmitted cfg _ _).same rfl rfl).same rfl rfl
        · exact ended.same rfl rfl
  | ended result attempt =>
    exact (((h.finishLife ended _).withNotices (ended.finishLife cfg _) _ _ Notices.close_grows
      fun _ => close_quiet _).same (t := ((s.finishLife cfg result.task.key).withNotices cfg result.task.key
        Notices.close).unmarkEnded result.task.key) rfl rfl rfl).place
      (((ended.finishLife cfg _).withNotices cfg _ _).same rfl rfl) _
  | deferred task cause =>
    exact (((h.finishLife ended _).withNotices (ended.finishLife cfg _) _ _ Notices.close_grows
      fun _ => close_quiet _).same (t := ((s.finishLife cfg task.key).withNotices cfg task.key
        Notices.close).unmarkDeferred task.key) rfl rfl rfl).place
      (((ended.finishLife cfg _).withNotices cfg _ _).same rfl rfl) _
  | result => exact h.same rfl rfl rfl
  | finished => exact h.same rfl rfl rfl
  | asked task number => rw [handle_asked]; exact h.same rfl rfl rfl
  | continued => exact h
  | duplicateKeyRefused => exact h
  | retry => exact h
  | throttle => exact h

theorem UnrunAll.handleAll {cfg : PipelineConfig} {began : PipelineState} (env : PipelineEnv) :
    ∀ (events : List QueueEvent) (s : PipelineState), UnrunAll cfg began s → s.LogsEnded →
      UnrunAll cfg began (events.foldl (PipelineState.handle cfg env) s) := by
  intro events
  induction events with
  | nil => intro s h _; exact h
  | cons event rest ih => intro s h ended; exact ih _ (h.handle ended env event) (ended.handle cfg env event)

theorem UnrunAll.withQueue {cfg : PipelineConfig} {began s : PipelineState} (h : UnrunAll cfg began s)
    (ended : s.LogsEnded) (env : PipelineEnv) (q : QueueState) : UnrunAll cfg began (s.withQueue cfg env q) :=
  UnrunAll.handleAll env _ _ (h.same rfl rfl rfl) (ended.same rfl rfl)

theorem UnrunAll.tellCancel {cfg : PipelineConfig} {began s : PipelineState} (h : UnrunAll cfg began s)
    (ended : s.LogsEnded) (env : PipelineEnv) (key : Key) : UnrunAll cfg began (s.tellCancel cfg env key) := by
  unfold PipelineState.tellCancel
  dsimp only
  split
  · exact (h.withQueue ended env _).withNotices (ended.withQueue cfg env _) key _ Notices.close_grows
      fun _ => close_quiet _
  · exact h.withQueue ended env _

theorem UnrunAll.cancelTask {cfg : PipelineConfig} {began s : PipelineState} (h : UnrunAll cfg began s)
    (ended : s.LogsEnded) (env : PipelineEnv) (key : Key) (reason : String) :
    UnrunAll cfg began (s.cancelTask cfg env key reason cause).1 :=
  cancelTask_induct (UnrunAll cfg began ·) h fun c =>
    UnrunAll.tellCancel (s := { s with cancels := c }) (h.same rfl rfl rfl) (ended.same rfl rfl) env key

theorem UnrunAll.cancelEach {cfg : PipelineConfig} {began : PipelineState} (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), UnrunAll cfg began s → s.LogsEnded →
      UnrunAll cfg began (keys.foldl (PipelineState.cancelOne cfg env) s) := by
  intro keys
  induction keys with
  | nil => intro s h _; exact h
  | cons key rest ih =>
    intro s h ended
    exact ih _ (h.cancelTask ended env key unawaitedReason) (ended.cancelOne cfg env key)

theorem UnrunAll.drive {cfg : PipelineConfig} {began s : PipelineState} (h : UnrunAll cfg began s)
    (ended : s.LogsEnded) (env : PipelineEnv) (driver : FlowDriverState) (made : List Task) :
    UnrunAll cfg began (s.drive cfg env driver made) := by
  unfold PipelineState.drive
  dsimp only
  have moved : (s.withDriver cfg env driver : PipelineState).LogsEnded := ended.same rfl rfl
  exact UnrunAll.cancelEach env _ _ ((h.same (t := (s.withDriver cfg env driver)) rfl rfl rfl).withQueue moved env _)
    (moved.withQueue cfg env _)

theorem UnrunAll.taskCall {cfg : PipelineConfig} {began s : PipelineState} (h : UnrunAll cfg began s)
    (ended : s.LogsEnded) (env : PipelineEnv) (call : Option FlowCallPath) (decl : Declaration) (unit : String)
    (asked : Option Key) (after : List Key) (params : String) : UnrunAll cfg began (s.taskCall cfg env call decl unit asked after params) := by
  unfold PipelineState.taskCall
  split
  · exact h.same rfl rfl rfl
  · exact (h.same (t := { s with graph := (s.graphCall call decl unit asked after params).1, made := env.task :: s.made }) rfl rfl rfl).drive
      (ended.same rfl rfl) env _ _

theorem poll_logs (cfg : PipelineConfig) (s : PipelineState) (key : Key) :
    (s.poll cfg key).emitted = s.emitted ∧ (s.poll cfg key).notices = s.notices := by
  unfold PipelineState.poll
  split
  · exact ⟨rfl, rfl⟩
  · split
    · exact ⟨rfl, rfl⟩
    · exact ⟨rfl, rfl⟩

/-- An answer and a change of the driver about the questions keep `Unrun` of every key whose
life could not begin. -/
theorem unrunAll_asksKeep (cfg : PipelineConfig) (began : PipelineState) : AsksKeep cfg (UnrunAll cfg began) :=
  ⟨fun _ _ _ h => h.same rfl rfl rfl, fun _ key number _ ended h =>
    h.withNotices ended key _ (Notices.sendAnswer_grows _ _ _ _) fun _ => sendAnswer_quiet _ number _ _ _,
    wakeAnswered_of fun _ _ _ h => h.same rfl rfl rfl⟩

/-- In every state a run reaches, `Unrun` of every key whose life could not begin in the current
invocation. -/
theorem Reachable.unrunAll {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) : UnrunAll cfg began s := by
  induction h with
  | start => exact UnrunAll.fresh cfg _
  | called env call decl unit asked after params _ reached _ _ ih =>
    exact ih.taskCall reached.logsEnded env call decl unit asked after params
  | refused env call decl unit asked after params _ reached _ ih =>
    exact ih.taskCall reached.logsEnded env call decl unit asked after params
  | createTop env reached ih => exact ih.drive reached.logsEnded env _ _
  | create env _ reached _ ih => exact ih.drive reached.logsEnded env _ _
  | wait env _ _ reached _ ih => exact ih.drive reached.logsEnded env _ _
  | give env reached ih => exact ih.drive reached.logsEnded env _ _
  | cancelled env _ reached ih => exact ih.drive reached.logsEnded env _ _
  | ended env _ _ reached ih => exact ih.drive reached.logsEnded env _ _
  | closeStuck env _ reached ih => exact ih.drive reached.logsEnded env _ _
  | endStuck env _ reached ih => exact ih.drive reached.logsEnded env _ _
  | cancelRest env reached ih => exact ih.drive reached.logsEnded env _ _
  | closeRest env reached ih => exact ih.drive reached.logsEnded env _ _
  | iterate env _ _ reached _ ih => exact ih.drive reached.logsEnded env _ _
  | nextRow env _ _ reached ih => exact ih.drive reached.logsEnded env _ _
  | closeRows env _ reached ih => exact ih.drive reached.logsEnded env _ _
  | arrivals env _ _ reached _ ih => exact ih.drive reached.logsEnded env _ _
  | addSource env _ _ reached _ ih => exact ih.drive reached.logsEnded env _ _
  | nextArrival env _ _ reached ih => exact ih.drive reached.logsEnded env _ _
  | closeArrivals env _ reached ih => exact ih.drive reached.logsEnded env _ _
  | started env _ reached _ ih => exact ih.drive reached.logsEnded env _ _
  | pass env reached ih => exact ih.withQueue reached.logsEnded env _
  | done env _ _ _ reached _ _ _ _ _ _ ih => exact ih.withQueue reached.logsEnded env _
  | giveUp env reached ih => exact ih.withQueue reached.logsEnded env _
  | take key session point reached _ begun ih =>
    exact ih.withNotices reached.logsEnded key _ (Notices.take_grows session point) fun un => by
      rw [begun] at un; cases un
  | ask key session reached _ begun ih =>
    exact ih.withNotices reached.logsEnded key _ (Notices.ask_grows session) fun un => by
      rw [begun] at un; cases un
  | emit key attempt session reached _ begun ih =>
    exact ih.withEmitted reached.logsEnded key _ (Emitted.emit_prefix _ attempt session) fun un => by
      rw [begun] at un; cases un
  | @poll _ _ s key _ _ _ ih =>
    exact ih.same (poll_unbegun cfg s key) (poll_logs cfg s key).1 (poll_logs cfg s key).2
  | personNotice key text reached ih =>
    exact ih.withNotices reached.logsEnded key _ (Notices.send_grows .person text none none) fun _ =>
      send_unhanded .person text none none _
  | @notify _ _ s key id text reached ih => exact ih.notify reached.logsEnded key id text
  | reserve _ _ _ _ ih => exact ih.same rfl rfl rfl
  | stop _ ih => exact ih.same rfl rfl rfl
  | settle _ _ _ _ ih => exact ih.same rfl rfl rfl
  | question key attempt session same reached _ begun ih =>
    exact ih.withEmitted reached.logsEnded key _ (Emitted.ask_prefix _ attempt session same) fun un => by
      rw [begun] at un; cases un
  | pollAsk key written reached _ _ ih => exact (unrunAll_asksKeep cfg _).pollAsk reached.logsEnded ih key written
  | handAnswer key session life number reached _ begun ih =>
    exact ih.withNotices reached.logsEnded key _ (Notices.handAnswer_grows session life number) fun un => by
      rw [begun] at un; cases un
  | answer key number text reached ih => exact (unrunAll_asksKeep cfg _).answer reached.logsEnded ih key number text
  | closeAsked env ready now lost reached ih => exact (unrunAll_asksKeep cfg _).closeAsked reached.logsEnded ih env ready now lost
  | iterateAsks env _ _ reached _ ih => exact ih.drive reached.logsEnded env _ _
  | nextAsk env _ _ reached ih => exact ih.drive reached.logsEnded env _ _
  | closeAsks env _ reached ih => exact ih.drive reached.logsEnded env _ _
  | awaitOutcome env _ _ _ reached _ _ ih => exact ih.drive reached.logsEnded env _ _
  | @deadline _ _ s env call seconds inside reached ih =>
    rcases deadline_cases cfg env s call seconds inside with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih
    · exact ih.drive reached.logsEnded env _ _
  | clock env reached ih => exact ih.drive reached.logsEnded env _ _
  | attach env reached ih => exact ih.drive reached.logsEnded env _ _
  | dueRecorded env reached ih => exact ih.drive reached.logsEnded env _ _
  | readNotices _ _ ih => exact ih
  | cancelTask env key reason reached _ ih => exact ih.cancelTask reached.logsEnded env key reason
  | resume env appending _ _ _ _ => exact UnrunAll.fresh cfg _

/-- A task whose life could not begin was not run. In every state a run reaches, of a key whose
kind emits rows and no life of which began in the current invocation (`unbegun`), as of a task
whose begin failed as it started, at every attempt of the invocation so far: the key's emitted
rows log is the one the invocation began with, with only `began` rows after it, those of begins
that failed after their row reached the file, so its task emitted no row and no life of it
ended; the key's notices log is the one the invocation began with, with rows after it none of
which hands a notice, so no session of its task was handed a notice; and the journal row the run
records of any result of it names no life. -/
theorem Reachable.unbegun_unrun {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (key : Key) (notBegun : s.unbegun cfg key = true) :
    (∃ opened, s.emittedOf cfg key = began.emittedOf cfg key ++ opened
        ∧ ∀ row ∈ opened, ∃ life fingerprint, row = .began life fingerprint)
      ∧ (∃ added, s.noticesOf cfg key = began.noticesOf cfg key ++ added
          ∧ ∀ session point numbers, NoticeRow.handed session point numbers ∉ added)
      ∧ ∀ env result, result.task.key = key → (s.rowOf cfg env result).emittedLife = none := by
  obtain ⟨⟨opened, em, onlyBegan⟩, added, is, quiet⟩ := h.unrunAll key notBegun
  refine ⟨⟨opened, em, onlyBegan⟩, ⟨added, is, quiet⟩, fun env result same => ?_⟩
  simp only [PipelineState.unbegun, Bool.and_eq_true, Option.isNone_iff_eq_none] at notBegun
  show s.lifeOf cfg result.task.key = none
  simp [lifeOf, same, notBegun.2]

end PipelineState

/-- info: 'Contraagent.PipelineState.Reachable.unbegun_unrun' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.unbegun_unrun

end Contraagent
