import Contraagent.Pipeline.Pipeline.Lives
import Contraagent.Runs.Notices.After
import Contraagent.Dispatch.Queue.Entries

/-!
# A notice of flow code stays in the invocation that sent it

The notices of a task are a file of the run, which stays as it is across invocations. The run
changes a key's notices log only through the description of the notices: it begins a new life as
a task of the key is queued, it ends the life as the task ends, as it is deferred and as a
running task is cancelled (`noticeStep`), takes, asks and hands an answer only while the task
runs, sends an answer as flow code answers or as the run answers with no value, and sends when a
person or flow code sends; a notice of flow code with an id (`Notices.notify`) it writes as flow
code sends it, or, while the task's life has not begun in the invocation, as the task starts or
ends with no life (`place`, `Placed`, `NoticeSteps`), its id taking effect in the current life or
in a life that ended (`noticeLife_side`); and a resume ends every life (`resume`), after it read
the row of a cut append that every byte of reached the disk, of a take of a task that ran, a send,
a notice of flow code with an id, an end of a life, a new life, an answer or a handing of one
(`Reachable.resume_notices`). So a property of a key's log that each of these keeps holds in every
state an invocation reaches, when it held as the invocation began (`Reachable.keeps`).

An invocation of a run is what lies between two resumes: the run's first state, or the state a
resume made, and the steps after it up to the next resume (`Invocations`, which every run has:
`Reachable.invocations`). An invocation that a resume began finds every log closed. So each
`handed` row it writes is of a life that began in it (`Reachable.after`), and a notice that the
log held as the invocation began and that a row of the invocation hands is a person's
(`Reachable.handed_after_began`): a notice of flow code is handed only in the life it was sent
in (`Notices.Reachable.no_stale_flow`).

Of the whole run: no invocation's beginning lies between a notice of flow code and a row that
hands it (`Invocations.flow_same_invocation`). A notice of flow code is handed only in the
invocation in which it was sent: flow code that runs again on a resume sends its notices again.
-/

namespace Contraagent

variable {cause : CancelCause}

namespace PipelineState

/-! ## What the run does to a key's notices -/

/-- What the run does to the notices log of `key` as it handles `event`: a task of the key that
is queued begins a new life, and a task of the key that ends or is deferred ends the life. -/
def noticeStep (key : Key) (log : List NoticeRow) : QueueEvent → List NoticeRow
  | .queued task => if task.key = key then Notices.reopen log else log
  | .ended result _ => if result.task.key = key then Notices.close log else log
  | .deferred task _ => if task.key = key then Notices.close log else log
  | _ => log

theorem withNotices_noticesOf {cfg : PipelineConfig} {s : PipelineState} (ended : s.LogsEnded) (changed key : Key)
    (change : List NoticeRow → List NoticeRow) (grows : ∀ log, log <+: change log) :
    (s.withNotices cfg changed change).noticesOf cfg key = if changed = key then change (s.noticesOf cfg key) else s.noticesOf cfg key := by
  rw [noticesOf_change ended cfg changed key change grows]
  by_cases same : changed = key
  · subst same; simp
  · have other : key ≠ changed := fun eq => same eq.symm
    simp [same, other]

/-- A row a notice of flow code with an id appends (`Notices.notify`): a notice of flow code that
answers no question, sent or refused. -/
def NotifyRow (row : NoticeRow) : Prop :=
  (∃ text id, row = .sent .flow text none id) ∨ ∃ reason text length id, row = .refused reason text length none id

/-- The log `next` is `log` after notices of flow code with ids, any number of them, each under
any caps and with its id taking effect in any life (`Notices.notify`): what the run writes as it
places the notices it holds for a key (`placeAll`). -/
inductive Placed : List NoticeRow → List NoticeRow → Prop
  | refl (log : List NoticeRow) : Placed log log
  | notify {log next : List NoticeRow} (l : Option Nat) (id : Option String) (text : String)
      (maxNotices maxLength : Option Nat) : Placed log next →
      (l = some (Notices.life next) ∨ Notices.closed next = true) → Placed log (Notices.notify l id text maxNotices maxLength next).1

theorem Placed.keeps (Q : List NoticeRow → Prop)
    (step : ∀ log l id text maxNotices maxLength, (l = some (Notices.life log) ∨ Notices.closed log = true) → Q log →
      Q (Notices.notify l id text maxNotices maxLength log).1)
    {log next : List NoticeRow} (h : Placed log next) (held : Q log) : Q next := by
  induction h with
  | refl => exact held
  | notify l id text maxNotices maxLength _ side ih => exact step _ l id text maxNotices maxLength side ih

/-- Notices of flow code with ids append rows to the log, each a notice of flow code that answers
no question, sent or refused. -/
theorem Placed.appends {log next : List NoticeRow} (h : Placed log next) :
    ∃ added, next = log ++ added ∧ ∀ row ∈ added, NotifyRow row := by
  induction h with
  | refl => exact ⟨[], by simp, by simp⟩
  | @notify next l id text maxNotices maxLength _ _ ih =>
    obtain ⟨added, is, rows⟩ := ih
    rcases Notices.notify_shapes l id text maxNotices maxLength next with same | ⟨reason, r, length, more⟩ | ⟨_, more⟩
    · exact ⟨added, by rw [same, is], rows⟩
    · refine ⟨added ++ [.refused reason r length none id], by rw [more, is, List.append_assoc], fun row mem => ?_⟩
      rcases List.mem_append.mp mem with old | new
      · exact rows row old
      · rw [List.mem_singleton.mp new]; exact .inr ⟨_, _, _, _, rfl⟩
    · refine ⟨added ++ [.sent .flow text none id], by rw [more, is, List.append_assoc], fun row mem => ?_⟩
      rcases List.mem_append.mp mem with old | new
      · exact rows row old
      · rw [List.mem_singleton.mp new]; exact .inl ⟨_, _, rfl⟩

theorem Placed.prefix {log next : List NoticeRow} (h : Placed log next) : log <+: next := by
  obtain ⟨added, is, _⟩ := h.appends
  rw [is]
  exact List.prefix_append _ _

theorem placeAll_placed (life : Option Nat) (key : Key) (maxNotices maxLength : Option Nat) (notes : List FlowNotice)
    (log : List NoticeRow) (side : life = some (Notices.life log) ∨ Notices.closed log = true) :
    Placed log (placeAll life key maxNotices maxLength log notes).1 :=
  placeAll_keeps_side (Placed log) life key maxNotices maxLength (fun _ _ _ side placed => .notify _ _ _ _ _ placed side)
    notes log side (.refl log)

/-- The run places the notices it holds for a key: of each key's notices log, notices of flow code
with ids after it. -/
theorem place_noticesOf {cfg : PipelineConfig} {s : PipelineState} (ended : s.LogsEnded) (placed key : Key)
    {fails : Bool} : Placed (s.noticesOf cfg key) ((s.place cfg placed fails).noticesOf cfg key) := by
  rcases place_cases cfg s placed fails with ⟨_, is⟩ | ⟨_, is⟩ <;> rw [is]
  · exact .refl _
  show Placed _ ((s.withNotices cfg placed _).noticesOf cfg key)
  rw [withNotices_noticesOf ended _ _ _ (placeAll_grows _ _ _ _ _)]
  split
  · rename_i same
    subst same
    exact placeAll_placed _ _ _ _ _ _ (noticeLife_side s cfg _)
  · exact .refl _

/-- What the run does to the notices log of `key` as it handles `events`, the oldest first: for
each, what `noticeStep` does, then the notices of flow code it placed (`Placed`). -/
inductive NoticeSteps (key : Key) : List QueueEvent → List NoticeRow → List NoticeRow → Prop
  | nil (log : List NoticeRow) : NoticeSteps key [] log log
  | cons {event : QueueEvent} {rest : List QueueEvent} {log mid next : List NoticeRow} :
      Placed (noticeStep key log event) mid → NoticeSteps key rest mid next → NoticeSteps key (event :: rest) log next

/-- A property of the log that each step of `noticeStep` of the events and every notice of flow
code with an id keeps. -/
theorem NoticeSteps.keeps {key : Key} (Q : List NoticeRow → Prop)
    {events : List QueueEvent} {log next : List NoticeRow} (h : NoticeSteps key events log next)
    (step : ∀ event ∈ events, ∀ log, Q log → Q (noticeStep key log event))
    (notify : ∀ log l id text maxNotices maxLength, (l = some (Notices.life log) ∨ Notices.closed log = true) → Q log →
      Q (Notices.notify l id text maxNotices maxLength log).1)
    (held : Q log) : Q next := by
  induction h with
  | nil => exact held
  | @cons event rest log mid next placed _ ih =>
    exact ih (fun e mem => step e (List.mem_cons_of_mem _ mem))
      (placed.keeps Q notify (step event List.mem_cons_self log held))

theorem NoticeSteps.nil_eq {key : Key} {log next : List NoticeRow} (h : NoticeSteps key [] log next) : next = log := by
  cases h
  rfl

/-- Of events none of which tells of a task of the key as queued, a log that ended stays ended. -/
theorem NoticeSteps.closed {key : Key} {events : List QueueEvent} {log next : List NoticeRow}
    (h : NoticeSteps key events log next) (ended : Notices.closed log = true) (none : queuedOf key events = 0) :
    Notices.closed next = true := by
  refine h.keeps (Notices.closed · = true) (fun event mem log over => ?_)
    (fun log l id text maxNotices maxLength _ over => by rw [Notices.notify_closed]; exact over) ended
  cases event with
  | queued task =>
    simp only [noticeStep]
    split
    · rename_i same
      have : 1 ≤ queuedOf key events := List.countP_pos_iff.mpr ⟨_, mem, by simp [same]⟩
      omega
    · exact over
  | ended result attempt =>
    simp only [noticeStep]
    split
    · exact Notices.closed_close _
    · exact over
  | deferred task cause =>
    simp only [noticeStep]
    split
    · exact Notices.closed_close _
    · exact over
  | _ => exact over

theorem handle_noticesOf (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (ended : s.LogsEnded)
    (event : QueueEvent) (key : Key) :
    Placed (noticeStep key (s.noticesOf cfg key) event) ((handle cfg env s event).noticesOf cfg key) := by
  cases event with
  | queued task =>
    rw [show (handle cfg env s (.queued task)).noticesOf cfg key = _ from
      withNotices_noticesOf ended _ _ _ Notices.reopen_grows]
    exact .refl _
  | start task attempt running slots =>
    simp only [handle, noticeStep]
    split
    · split
      · exact place_noticesOf (s := s.withEmitted cfg task.key fun log => (Emitted.begin task.fingerprint log).1)
          (ended.withEmitted cfg _ _) _ _
      · exact place_noticesOf ended _ _
    · split
      · exact place_noticesOf (s := (s.beginLife cfg task).mark
          task.key (journalRows cfg.format s.journal).length) (((ended.withEmitted cfg _ _).same rfl rfl).same rfl rfl) _ _
      · exact place_noticesOf (s := s.mark task.key (journalRows cfg.format s.journal).length) (ended.same rfl rfl) _ _
  | ended result attempt =>
    have closed := withNotices_noticesOf (cfg := cfg) (s := s.finishLife cfg result.task.key) (ended.finishLife cfg _)
      result.task.key key _ Notices.close_grows
    have placed := place_noticesOf (cfg := cfg) ((((ended.finishLife cfg _).withNotices cfg _ _).same rfl rfl))
      (s := ((s.finishLife cfg result.task.key).withNotices cfg result.task.key Notices.close).unmarkEnded result.task.key)
      result.task.key key (fails := env.placeFails result.task.key)
    rw [show (((s.finishLife cfg result.task.key).withNotices cfg result.task.key Notices.close).unmarkEnded
      result.task.key).noticesOf cfg key = _ from closed] at placed
    exact placed
  | deferred task cause =>
    have closed := withNotices_noticesOf (cfg := cfg) (s := s.finishLife cfg task.key) (ended.finishLife cfg _)
      task.key key _ Notices.close_grows
    have placed := place_noticesOf (cfg := cfg) ((((ended.finishLife cfg _).withNotices cfg _ _).same rfl rfl))
      (s := ((s.finishLife cfg task.key).withNotices cfg task.key Notices.close).unmarkDeferred task.key)
      task.key key (fails := env.placeFails task.key)
    rw [show (((s.finishLife cfg task.key).withNotices cfg task.key Notices.close).unmarkDeferred
      task.key).noticesOf cfg key = _ from closed] at placed
    exact placed
  | asked task number =>
    show Placed _ ((s.wakeAnswered cfg task.key number).noticesOf cfg key)
    rw [wakeAnswered_shape]
    exact .refl _
  | _ => exact .refl _

theorem handleAll_noticesOf (cfg : PipelineConfig) (env : PipelineEnv) (key : Key) :
    ∀ (events : List QueueEvent) (s : PipelineState), s.LogsEnded →
      NoticeSteps key events (s.noticesOf cfg key) ((events.foldl (handle cfg env) s).noticesOf cfg key) := by
  intro events
  induction events with
  | nil => intro s _; exact .nil _
  | cons event rest ih =>
    intro s ended
    simp only [List.foldl_cons]
    exact .cons (handle_noticesOf cfg env s ended event key) (ih _ (ended.handle cfg env event))

theorem withQueue_noticesOf (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (ended : s.LogsEnded)
    (q : QueueState) (key : Key) :
    NoticeSteps key (addedEvents s.queue q) (s.noticesOf cfg key) ((s.withQueue cfg env q).noticesOf cfg key) :=
  handleAll_noticesOf cfg env key (addedEvents s.queue q) { s with queue := q } (ended.same rfl rfl)

/-- A call of the queue that reported nothing changes no notices log. -/
theorem withQueue_noticesOf_quiet (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (ended : s.LogsEnded)
    (q : QueueState) (same : q.log.length = s.queue.log.length) (key : Key) :
    (s.withQueue cfg env q).noticesOf cfg key = s.noticesOf cfg key := by
  have steps := withQueue_noticesOf cfg env s ended q key
  have none : addedEvents s.queue q = [] := by unfold addedEvents; simp [same]
  rw [none] at steps
  exact steps.nil_eq

/-- A call of the queue that changed only the running tasks reported nothing. -/
theorem withQueue_running_noticesOf (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (ended : s.LogsEnded)
    (running : List QueueEntry) (key : Key) :
    (s.withQueue cfg env { s.queue with running := running }).noticesOf cfg key = s.noticesOf cfg key :=
  withQueue_noticesOf_quiet cfg env s ended { s.queue with running := running } rfl key

/-- A notice of flow code that the run does not hold: what `Notices.notify` makes of the key's
notices log. -/
theorem notify_noticesOf {cfg : PipelineConfig} {s : PipelineState} (ended : s.LogsEnded) (key other : Key)
    (id : Option String) (text : String) (writes : s.holds key = false) :
    (s.notify cfg key id text).noticesOf cfg other
      = if key = other then (Notices.notify (s.noticeLife cfg key) id text (cfg.maxNotices key) (cfg.maxLength key)
          (s.noticesOf cfg key)).1 else s.noticesOf cfg other := by
  unfold PipelineState.notify
  simp only [writes, Bool.false_eq_true, ↓reduceIte]
  show (s.withNotices cfg key _).noticesOf cfg other = _
  rw [withNotices_noticesOf ended key other _ (Notices.notify_grows _ _ _ _ _)]
  split
  · rename_i same
    subst same
    rfl
  · rfl

/-- A notice of flow code that the run does not hold: the run keeps it with its ticket. -/
theorem notify_notes (cfg : PipelineConfig) (s : PipelineState) (key : Key) (id : Option String) (text : String)
    (writes : s.holds key = false) :
    (s.notify cfg key id text).notes = s.notes ++ [⟨key, id, text, some (Notices.notify (s.noticeLife cfg key) id text
      (cfg.maxNotices key) (cfg.maxLength key) (s.noticesOf cfg key)).2⟩] := by
  unfold PipelineState.notify
  simp only [writes, Bool.false_eq_true, ↓reduceIte]
  rfl

/-- The run holds no notice to a task whose end the queue's log tells of. -/
theorem holds_of_ended {s : PipelineState} {r : TaskResult} {a : Nat} (ended : QueueEvent.ended r a ∈ s.queue.log) :
    s.holds r.task.key = false := by
  have told : s.endedKey r.task.key = true := List.any_eq_true.mpr ⟨_, ended, by simp⟩
  simp [holds, told]

theorem handle_journal (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (event : QueueEvent)
    (quiet : event.records = false) : (handle cfg env s event).journal = s.journal := by
  cases event with
  | result => cases quiet
  | start task attempt running slots =>
    simp only [handle]
    split <;> (try split) <;> rfl
  | asked task number =>
    show (s.wakeAnswered cfg task.key number).journal = _
    rw [wakeAnswered_shape]
  | _ => rfl

theorem handleAll_journal (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (events : List QueueEvent) (s : PipelineState), (∀ event ∈ events, event.records = false) →
      (events.foldl (handle cfg env) s).journal = s.journal := by
  intro events
  induction events with
  | nil => intro s _; rfl
  | cons event rest ih =>
    intro s quiet
    simp only [List.foldl_cons]
    rw [ih _ fun other mem => quiet other (List.mem_cons_of_mem _ mem),
      handle_journal cfg env s event (quiet event List.mem_cons_self)]

/-- The events a call of the queue added, when its log is the earlier one with `rest` at its
head: those of `rest`, the oldest first. -/
theorem addedEvents_of {before after : QueueState} {rest : List QueueEvent} (is : after.log = rest ++ before.log) :
    addedEvents before after = rest.reverse := by
  unfold addedEvents
  rw [is, List.length_append, Nat.add_sub_cancel, List.take_left' rfl]

/-! ## A property that every change of the notices keeps -/

/-- A property of the notices log of each key that each change of the description of the
notices keeps: a send, a take, the end of a life, a new life, an answer, the tool's handing of an
answer, and a notice of flow code with an id whose id takes effect in the current life or in a
life that ended. -/
structure NoticesKeep (Q : Key → List NoticeRow → Prop) : Prop where
  send : ∀ key sender text maxNotices maxLength log, Q key log → Q key (Notices.send sender text maxNotices maxLength log).1
  take : ∀ key session point log, Q key log → Q key (Notices.take session point log).1
  close : ∀ key log, Q key log → Q key (Notices.close log)
  reopen : ∀ key log, Q key log → Q key (Notices.reopen log)
  sendAnswer : ∀ key life question text ended log, Q key log → Q key (Notices.sendAnswer life question text ended log).1
  handAnswer : ∀ key session life question log, Q key log → Q key (Notices.handAnswer session life question log).1
  notify : ∀ key l id text maxNotices maxLength log, (l = some (Notices.life log) ∨ Notices.closed log = true) →
    Q key log → Q key (Notices.notify l id text maxNotices maxLength log).1

/-- The notices logs of a state, each of which has the property. -/
def Holds (cfg : PipelineConfig) (Q : Key → List NoticeRow → Prop) (s : PipelineState) : Prop :=
  ∀ key, Q key (s.noticesOf cfg key)

theorem NoticesKeep.ask {Q : Key → List NoticeRow → Prop} (h : NoticesKeep Q) (key : Key) (session : String)
    {log : List NoticeRow} (held : Q key log) : Q key (Notices.ask session log).1 := by
  rw [(Notices.ask_take session log).1]
  exact h.take key session .read log held

theorem NoticesKeep.placed {Q : Key → List NoticeRow → Prop} (h : NoticesKeep Q) (key : Key)
    {log next : List NoticeRow} (placed : Placed log next) (held : Q key log) : Q key next :=
  placed.keeps (Q key) (fun log l id text maxNotices maxLength => h.notify key l id text maxNotices maxLength log) held

theorem NoticesKeep.noticeStep {Q : Key → List NoticeRow → Prop} (h : NoticesKeep Q) (key : Key) (event : QueueEvent)
    (log : List NoticeRow) (held : Q key log) : Q key (noticeStep key log event) := by
  cases event with
  | queued task =>
    simp only [PipelineState.noticeStep]
    split
    · exact h.reopen key log held
    · exact held
  | ended result attempt =>
    simp only [PipelineState.noticeStep]
    split
    · exact h.close key log held
    · exact held
  | deferred task cause =>
    simp only [PipelineState.noticeStep]
    split
    · exact h.close key log held
    · exact held
  | _ => exact held

theorem NoticesKeep.steps {Q : Key → List NoticeRow → Prop} (h : NoticesKeep Q) (key : Key) {events : List QueueEvent}
    {log next : List NoticeRow} (steps : NoticeSteps key events log next) (held : Q key log) : Q key next :=
  steps.keeps (Q key) (fun event _ => h.noticeStep key event)
    (fun log l id text maxNotices maxLength => h.notify key l id text maxNotices maxLength log) held

theorem Holds.withNotices {cfg : PipelineConfig} {Q : Key → List NoticeRow → Prop} {s : PipelineState}
    (h : Holds cfg Q s) (ended : s.LogsEnded) (changed : Key) (change : List NoticeRow → List NoticeRow)
    (grows : ∀ log, log <+: change log) (keeps : Q changed (change (s.noticesOf cfg changed))) :
    Holds cfg Q (s.withNotices cfg changed change) := by
  intro key
  rw [withNotices_noticesOf ended _ _ _ grows]
  split
  · rename_i same
    subst same
    exact keeps
  · exact h key

theorem Holds.withQueue {cfg : PipelineConfig} {Q : Key → List NoticeRow → Prop} {s : PipelineState} (h : Holds cfg Q s)
    (ended : s.LogsEnded) (keeps : NoticesKeep Q) (env : PipelineEnv) (q : QueueState) :
    Holds cfg Q (s.withQueue cfg env q) := by
  intro key
  exact keeps.steps key (withQueue_noticesOf cfg env s ended q key) (h key)

theorem Holds.tellCancel {Q : Key → List NoticeRow → Prop} (keeps : NoticesKeep Q) (cfg : PipelineConfig)
    (env : PipelineEnv) {s : PipelineState} (h : Holds cfg Q s) (ended : s.LogsEnded) (key : Key) :
    Holds cfg Q (s.tellCancel cfg env key) := by
  unfold PipelineState.tellCancel
  dsimp only
  have queued := h.withQueue ended keeps env (cancel (s.queueEnv cfg env) s.queue key).1
  split
  · exact (queued.withNotices (ended.withQueue cfg env _) key _ Notices.close_grows (keeps.close key _ (queued key)) :)
  · exact queued

theorem Holds.cancelTask {Q : Key → List NoticeRow → Prop} (keeps : NoticesKeep Q) (cfg : PipelineConfig)
    (env : PipelineEnv) {s : PipelineState} (h : Holds cfg Q s) (ended : s.LogsEnded) (key : Key) (reason : String) :
    Holds cfg Q (s.cancelTask cfg env key reason cause).1 :=
  cancelTask_induct (Holds cfg Q ·) h fun c =>
    Holds.tellCancel keeps cfg env (s := { s with cancels := c }) h (ended.same rfl rfl) key

theorem Holds.cancelEach {Q : Key → List NoticeRow → Prop} (keeps : NoticesKeep Q) (cfg : PipelineConfig)
    (env : PipelineEnv) : ∀ (keys : List Key) (s : PipelineState), Holds cfg Q s → s.LogsEnded →
      Holds cfg Q (keys.foldl (PipelineState.cancelOne cfg env) s) := by
  intro keys
  induction keys with
  | nil => intro s h _; exact h
  | cons key rest ih =>
    intro s h ended
    exact ih _ (Holds.cancelTask keeps cfg env h ended key unawaitedReason) (ended.cancelOne cfg env key)

theorem Holds.drive {cfg : PipelineConfig} {Q : Key → List NoticeRow → Prop} {s : PipelineState} (h : Holds cfg Q s)
    (ended : s.LogsEnded) (keeps : NoticesKeep Q) (env : PipelineEnv) (driver : FlowDriverState) (made : List Task) :
    Holds cfg Q (s.drive cfg env driver made) := by
  unfold PipelineState.drive
  dsimp only
  have moved : (s.withDriver cfg env driver : PipelineState).LogsEnded := ended.same rfl rfl
  exact Holds.cancelEach keeps cfg env _ _ (Holds.withQueue (s := (s.withDriver cfg env driver)) h moved keeps env _)
    (moved.withQueue cfg env _)

theorem Holds.taskCall {cfg : PipelineConfig} {Q : Key → List NoticeRow → Prop} {s : PipelineState} (h : Holds cfg Q s)
    (ended : s.LogsEnded) (keeps : NoticesKeep Q) (env : PipelineEnv) (call : Option FlowCallPath) (decl : Declaration)
    (unit : String) (asked : Option Key) (after : List Key) (params : String) :
    Holds cfg Q (s.taskCall cfg env call decl unit asked after params) := by
  unfold PipelineState.taskCall
  split
  · exact h
  · exact Holds.drive (s := { s with graph := (s.graphCall call decl unit asked after params).1, made := env.task :: s.made }) h (ended.same rfl rfl)
      keeps env _ _

theorem Holds.wakeAnswered {cfg : PipelineConfig} {Q : Key → List NoticeRow → Prop} {s : PipelineState}
    (h : Holds cfg Q s) (key : Key) (number : Nat) : Holds cfg Q (s.wakeAnswered cfg key number) := by
  rw [wakeAnswered_shape]
  exact h

theorem Holds.sendAnswer {cfg : PipelineConfig} {Q : Key → List NoticeRow → Prop} {s : PipelineState} (h : Holds cfg Q s)
    (ended : s.LogsEnded) (keeps : NoticesKeep Q) (key : Key) (number : Nat) (text : String) :
    Holds cfg Q (s.sendAnswer cfg key number text) := by
  unfold PipelineState.sendAnswer
  exact (h.withNotices ended key _ (Notices.sendAnswer_grows _ _ _ _) (keeps.sendAnswer key _ _ _ _ _ (h key))).wakeAnswered
    key number

theorem Holds.closeEach {cfg : PipelineConfig} {Q : Key → List NoticeRow → Prop} (keeps : NoticesKeep Q)
    (lost : List Key) :
    ∀ (qs : List (Key × Nat)) (s : PipelineState), Holds cfg Q s → s.LogsEnded →
      Holds cfg Q (qs.foldl (PipelineState.closeOne cfg lost) s) := by
  intro qs
  induction qs with
  | nil => intro s h _; exact h
  | cons q rest ih =>
    intro s h ended
    unfold PipelineState.closeOne
    rw [List.foldl_cons]
    split
    · exact ih _ h ended
    · exact ih _ (Holds.sendAnswer (s := { s with driver := (s.driver.answer q.1 q.2).1 }) h (ended.same rfl rfl) keeps q.1 q.2 _)
        ((ended.same (t := { s with driver := (s.driver.answer q.1 q.2).1 }) rfl rfl).sendAnswer cfg q.1 q.2 _)

theorem Holds.pollAsk {cfg : PipelineConfig} {Q : Key → List NoticeRow → Prop} {s : PipelineState} (h : Holds cfg Q s)
    (ended : s.LogsEnded) (keeps : NoticesKeep Q) (key : Key) (written : Bool) :
    Holds cfg Q (s.pollAsk cfg key written) := by
  unfold PipelineState.pollAsk
  split
  · exact h
  · split
    · split
      · exact Holds.sendAnswer (s := { s with driver := (s.driver.asked key).1 }) h (ended.same rfl rfl) keeps _ _ _
      · exact h
    · exact h

theorem Holds.answer {cfg : PipelineConfig} {Q : Key → List NoticeRow → Prop} {s : PipelineState} (h : Holds cfg Q s)
    (ended : s.LogsEnded) (keeps : NoticesKeep Q) (key : Key) (number : Nat) (text : String) :
    Holds cfg Q (s.answer cfg key number text) := by
  unfold PipelineState.answer
  split
  · exact Holds.sendAnswer (s := { s with driver := (s.driver.answer key number).1 }) h (ended.same rfl rfl) keeps _ _ _
  · exact h

theorem Holds.closeAsked {cfg : PipelineConfig} {Q : Key → List NoticeRow → Prop} {s : PipelineState}
    (h : Holds cfg Q s) (ended : s.LogsEnded) (keeps : NoticesKeep Q) (env : PipelineEnv) (ready : Bool) (now : Time) (lost : List Key) :
    Holds cfg Q (s.closeAsked cfg env ready now lost) := by
  unfold PipelineState.closeAsked
  split
  · exact Holds.closeEach (cfg := cfg) keeps lost _ s h ended
  · exact h

theorem poll_noticesOf {cfg : PipelineConfig} (s : PipelineState) (key other : Key) : (s.poll cfg key).noticesOf cfg other = s.noticesOf cfg other := by
  unfold PipelineState.poll
  split
  · rfl
  · split <;> rfl

/-- A property of each key's notices log that every change of the notices keeps holds in every
state an invocation reaches, when it held of the logs the invocation began with. -/
theorem Reachable.keeps {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) {Q : Key → List NoticeRow → Prop} (keeps : NoticesKeep Q)
    (start : Holds cfg Q began) : Holds cfg Q s := by
  induction h with
  | start => exact start
  | called env call decl unit asked after params _ reached _ _ ih =>
    exact (ih start).taskCall reached.logsEnded keeps env call decl unit asked after params
  | refused env call decl unit asked after params _ reached _ ih =>
    exact (ih start).taskCall reached.logsEnded keeps env call decl unit asked after params
  | createTop env reached ih => exact (ih start).drive reached.logsEnded keeps env _ _
  | create env _ reached _ ih => exact (ih start).drive reached.logsEnded keeps env _ _
  | wait env _ _ reached _ ih => exact (ih start).drive reached.logsEnded keeps env _ _
  | give env reached ih => exact (ih start).drive reached.logsEnded keeps env _ _
  | cancelled env _ reached ih => exact (ih start).drive reached.logsEnded keeps env _ _
  | ended env _ _ reached ih => exact (ih start).drive reached.logsEnded keeps env _ _
  | closeStuck env _ reached ih => exact (ih start).drive reached.logsEnded keeps env _ _
  | endStuck env _ reached ih => exact (ih start).drive reached.logsEnded keeps env _ _
  | cancelRest env reached ih => exact (ih start).drive reached.logsEnded keeps env _ _
  | closeRest env reached ih => exact (ih start).drive reached.logsEnded keeps env _ _
  | iterate env _ _ reached _ ih => exact (ih start).drive reached.logsEnded keeps env _ _
  | nextRow env _ _ reached ih => exact (ih start).drive reached.logsEnded keeps env _ _
  | closeRows env _ reached ih => exact (ih start).drive reached.logsEnded keeps env _ _
  | arrivals env _ _ reached _ ih => exact (ih start).drive reached.logsEnded keeps env _ _
  | addSource env _ _ reached _ ih => exact (ih start).drive reached.logsEnded keeps env _ _
  | nextArrival env _ _ reached ih => exact (ih start).drive reached.logsEnded keeps env _ _
  | closeArrivals env _ reached ih => exact (ih start).drive reached.logsEnded keeps env _ _
  | started env _ reached _ ih => exact (ih start).drive reached.logsEnded keeps env _ _
  | pass env reached ih => exact (ih start).withQueue reached.logsEnded keeps env _
  | done env _ _ _ reached _ _ _ _ _ _ ih => exact (ih start).withQueue reached.logsEnded keeps env _
  | giveUp env reached ih => exact (ih start).withQueue reached.logsEnded keeps env _
  | take key session point reached _ _ ih =>
    exact (ih start).withNotices reached.logsEnded key _ (Notices.take_grows session point)
      (keeps.take key session point _ (ih start key))
  | ask key session reached _ _ ih =>
    exact (ih start).withNotices reached.logsEnded key _ (Notices.ask_grows session) (keeps.ask key session (ih start key))
  | emit key attempt session _ _ _ ih => exact ih start
  | @poll _ _ s key _ _ _ ih => exact fun other => by rw [poll_noticesOf]; exact ih start other
  | personNotice key text reached ih =>
    exact (ih start).withNotices reached.logsEnded key _ (Notices.send_grows _ _ _ _) (keeps.send key _ _ _ _ _ (ih start key))
  | @notify _ _ s key id text reached ih =>
    rcases notify_cases cfg s key id text with is | is <;> rw [is]
    · exact ih start
    · exact (ih start).withNotices reached.logsEnded key _ (Notices.notify_grows _ _ _ _ _)
        (keeps.notify key _ _ _ _ _ _ (noticeLife_side s cfg key) (ih start key))
  | reserve _ _ _ _ ih => exact ih start
  | stop _ ih => exact ih start
  | settle _ _ _ _ ih => exact ih start
  | question _ _ _ _ _ _ _ ih => exact ih start
  | pollAsk key written reached _ _ ih => exact (ih start).pollAsk reached.logsEnded keeps key written
  | handAnswer key session life number reached _ _ ih =>
    exact (ih start).withNotices reached.logsEnded key _ (Notices.handAnswer_grows session life number)
      (keeps.handAnswer key session life number _ (ih start key))
  | answer key number text reached ih => exact (ih start).answer reached.logsEnded keeps key number text
  | closeAsked env ready now lost reached ih => exact (ih start).closeAsked reached.logsEnded keeps env ready now lost
  | iterateAsks env _ _ reached _ ih => exact (ih start).drive reached.logsEnded keeps env _ _
  | nextAsk env _ _ reached ih => exact (ih start).drive reached.logsEnded keeps env _ _
  | closeAsks env _ reached ih => exact (ih start).drive reached.logsEnded keeps env _ _
  | awaitOutcome env _ _ _ reached _ _ ih => exact (ih start).drive reached.logsEnded keeps env _ _
  | @deadline _ _ s env call seconds inside reached ih =>
    rcases deadline_cases cfg env s call seconds inside with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih start
    · exact (ih start).drive reached.logsEnded keeps env _ _
  | clock env reached ih => exact (ih start).drive reached.logsEnded keeps env _ _
  | attach env reached ih => exact (ih start).drive reached.logsEnded keeps env _ _
  | dueRecorded env reached ih => exact (ih start).drive reached.logsEnded keeps env _ _
  | readNotices _ _ ih => exact ih start
  | cancelTask env key reason reached _ ih => exact Holds.cancelTask keeps cfg env (ih start) reached.logsEnded key reason
  | resume _ _ _ _ _ => exact start

/-! ## The invocations of a run -/

/-- The invocation that reached a state began with the run's first state, or with the state a
resume made of a state the run reached. -/
theorem Reachable.began_resumed {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) :
    began = initial cfg ∨ ∃ (earlier : PipelineState) (drawn : List Task) (ended : PipelineState) (env : PipelineEnv)
      (appending : Option TaskResult) (taken : Bool), Reachable cfg earlier drawn ended
        ∧ (∀ r, appending = some r → ∃ e ∈ ended.queue.running, r.task = e.task)
        ∧ ended.CutWrites cfg env appending
        ∧ began = ended.resume cfg env appending taken := by
  induction h with
  | start => exact .inl rfl
  | resume env appending reached running cut _ => exact .inr ⟨_, _, _, env, appending, _, reached, running, cut, rfl⟩
  | _ => assumption

/-- The invocations of a run before the current one, the latest first, each as the state it
began with, the ids `uuid4` made in it and the state it reached as the next one began; and the
state the current invocation began with. The first invocation began with the run's first state,
and each later one with the state a resume made of the state the one before it reached: a resume
of the same run, or, `taken`, the first invocation of a new run that resumes from it
(`resume_from`). The invocations of a chain of runs, each of which resumes from the one before,
are so the invocations of its last run. -/
inductive Invocations (cfg : PipelineConfig) :
    List (PipelineState × List Task × PipelineState) → PipelineState → Prop
  | first : Invocations cfg [] (initial cfg)
  | resumed {earlier : List (PipelineState × List Task × PipelineState)} {began : PipelineState}
      {ids : List Task} {s : PipelineState} {taken : Bool} (env : PipelineEnv) (appending : Option TaskResult) :
      Invocations cfg earlier began → Reachable cfg began ids s →
      (∀ r, appending = some r → ∃ e ∈ s.queue.running, r.task = e.task) → s.CutWrites cfg env appending →
      Invocations cfg ((began, ids, s) :: earlier) (s.resume cfg env appending taken)

/-- Every invocation of a run has the invocations before it. -/
theorem Reachable.invocations {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) : ∃ done, Invocations cfg done began := by
  induction h with
  | start => exact ⟨[], .first⟩
  | resume env appending reached running cut ih =>
    obtain ⟨done, chain⟩ := ih
    exact ⟨_, .resumed env appending chain reached running cut⟩
  | _ => assumption

/-- The end of a life appends a `closed` row or nothing. -/
theorem close_shape (L : List NoticeRow) :
    ∃ added, Notices.close L = L ++ added ∧ ∀ session point numbers, NoticeRow.handed session point numbers ∉ added := by
  unfold Notices.close
  split
  · exact ⟨[], by simp, by simp⟩
  · exact ⟨[.closed], rfl, by simp⟩

/-- A row that a send, a notice of flow code with an id, the end of a life, a new life, an answer
or the tool's handing of an answer appends hands no notice. -/
theorem appended_not_handed {L : List NoticeRow} {row : NoticeRow} {P Q : Prop}
    (made : (∃ sender text maxNotices maxLength, L ++ [row] = (Notices.send sender text maxNotices maxLength L).1)
      ∨ (∃ l id text maxNotices maxLength, (l = some (Notices.life L) ∨ Notices.closed L = true)
          ∧ L ++ [row] = (Notices.notify l id text maxNotices maxLength L).1)
      ∨ L ++ [row] = Notices.close L ∨ L ++ [row] = Notices.reopen L
      ∨ (∃ life question text ended, L ++ [row] = (Notices.sendAnswer life question text ended L).1)
      ∨ (P ∧ Q ∧ ∃ session life question, L ++ [row] = (Notices.handAnswer session life question L).1)) :
    ∀ session point numbers, row ≠ NoticeRow.handed session point numbers := by
  intro session point numbers same
  subst same
  rcases made with ⟨sender, text, _, _, is⟩ | ⟨l, id, text, maxNotices, maxLength, _, is⟩ | is | is
    | ⟨life, question, text, ended, is⟩ | ⟨_, _, s', life, question, is⟩
  · unfold Notices.send at is
    split at is
    · simp at is
    · unfold Notices.refuse at is
      cases sender
      · simp at is
      · simp at is
  · rcases Notices.notify_shapes l id text maxNotices maxLength L with same | ⟨_, _, _, more⟩ | ⟨_, more⟩
    · rw [same] at is; simp at is
    · rw [more] at is; simp at is
    · rw [more] at is; simp at is
  · unfold Notices.close at is
    split at is
    · simp at is
    · simp at is
  · unfold Notices.reopen at is
    split at is
    · simp at is
    · simp at is
  · unfold Notices.sendAnswer at is
    split at is
    · simp at is
    · split at is <;> simp at is
  · unfold Notices.handAnswer at is
    split at is
    · simp at is
    · split at is
      · simp at is
      · split at is <;> simp at is

/-- What a resume does to the notices log of `key`, of the state `ended` that an invocation
reached: the rows of `ended`, or of a state one take further, which the invocation reaches too,
then rows none of which hands a notice: the row of the cut append that the resume reads, when it
is no take, and the end of the life. A cut take of a task that ran is a take the invocation
could have made whole. -/
theorem Reachable.resume_notices {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {ended : PipelineState} (h : Reachable cfg began ids ended) (env : PipelineEnv) (appending : Option TaskResult)
    (cut : ended.CutWrites cfg env appending) (key : Key) {taken : Bool} :
    ∃ t, Reachable cfg began ids t ∧ ∃ mid, (ended.resume cfg env appending taken).noticesOf cfg key = t.noticesOf cfg key ++ mid
      ∧ ∀ session point numbers, NoticeRow.handed session point numbers ∉ mid := by
  rcases resume_noticesOf cfg env appending ended key (h.logsEnded.1 key) cut.1 with closed | ⟨none, was, _⟩
  · rw [closed]
    rcases cutRow_cases cfg.noticeFormat env.noticesCut key with zero | ⟨row, one⟩
    · rw [zero, List.append_nil]
      obtain ⟨added, is, quiet⟩ := close_shape (ended.noticesOf cfg key)
      exact ⟨ended, h, added, is, quiet⟩
    · rw [one]
      obtain ⟨written, held, whole⟩ := cutRow_of one
      rcases (cut.2.2.1 key row written held whole).1 with ⟨runs, begun, session, point, is⟩ | other
      · refine ⟨_, .take key session point h runs begun, ?_⟩
        have took : (ended.withNotices cfg key fun log => (Notices.take session point log).1).noticesOf cfg key
            = ended.noticesOf cfg key ++ [row] := by
          rw [withNotices_noticesOf h.logsEnded _ _ _ (Notices.take_grows session point)]
          simp only [↓reduceIte]
          exact is.symm
        rw [took]
        obtain ⟨added, closing, quiet⟩ := close_shape (ended.noticesOf cfg key ++ [row])
        exact ⟨added, closing, quiet⟩
      · have quietRow := appended_not_handed other
        obtain ⟨added, closing, quiet⟩ := close_shape (ended.noticesOf cfg key ++ [row])
        refine ⟨ended, h, row :: added, by rw [closing]; simp, fun session point numbers mem => ?_⟩
        rcases List.mem_cons.mp mem with first | later
        · exact quietRow session point numbers first.symm
        · exact quiet session point numbers later
  · exact ⟨ended, h, [], by rw [none, was]; rfl, by simp⟩

/-- As an invocation begins, every key's notices log is closed, or the key has none. -/
theorem Reachable.began_closed {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (key : Key) :
    began.noticesOf cfg key = [] ∨ Notices.closed (began.noticesOf cfg key) = true := by
  rcases h.began_resumed with rfl | ⟨_, _, ended, env, appending, _, reached, _, cut, rfl⟩
  · exact .inl rfl
  · rcases resume_noticesOf cfg env appending ended key (reached.logsEnded.1 key) cut.1 with closed | ⟨none, _⟩
    · rw [closed]
      exact .inr (Notices.closed_close _)
    · exact .inl none

/-- In every state an invocation reaches, each key's notices log is the log the invocation
began with, with rows after it: each `handed` row among them is of a life that began in the
invocation, and so is the log's current life unless it ended. A key with no log as the
invocation began is left out. -/
theorem Reachable.after {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (key : Key) :
    began.noticesOf cfg key = [] ∨ Notices.After (began.noticesOf cfg key) (s.noticesOf cfg key) := by
  have keeps : NoticesKeep fun key log => began.noticesOf cfg key = [] ∨ Notices.After (began.noticesOf cfg key) log :=
    ⟨fun _ _ _ _ _ _ held => held.imp id fun after => after.send _ _ _ _,
      fun _ _ _ _ held => held.imp id fun after => after.take _ _,
      fun _ _ held => held.imp id fun after => after.close,
      fun _ _ held => held.imp id fun after => after.reopen,
      fun _ _ _ _ _ _ held => held.imp id fun after => after.sendAnswer _ _ _ _,
      fun _ _ _ _ _ held => held.imp id fun after => after.handAnswer _ _ _,
      fun _ _ _ _ _ _ _ _ held => held.imp id fun after => after.notify _ _ _ _ _⟩
  refine h.keeps keeps (fun other => ?_) key
  rcases h.began_closed other with none | closed
  · exact .inl none
  · exact .inr (Notices.After.start _ closed)

/-- In every state an invocation reaches, each key's notices log is the log the invocation
began with, with rows after it; and a notice that the log held as the invocation began, handed
at a row of the invocation, is a person's. -/
theorem Reachable.handed_after_began {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (key : Key) :
    ∃ added, s.noticesOf cfg key = began.noticesOf cfg key ++ added ∧
      ∀ session point numbers, NoticeRow.handed session point numbers ∈ added → ∀ n ∈ numbers,
        n < Notices.sentCount (began.noticesOf cfg key) →
          ∃ sent, (Notices.notices (s.noticesOf cfg key))[n]? = some ⟨.person, sent, none⟩ := by
  rcases h.after key with none | ⟨added, is, _, handed⟩
  · refine ⟨s.noticesOf cfg key, by rw [none]; rfl, fun _ _ _ _ n _ below => ?_⟩
    rw [none] at below
    simp [Notices.sentCount] at below
  · refine ⟨added, is, fun session point numbers mem n held below => ?_⟩
    obtain ⟨A, B, at_⟩ := List.append_of_mem mem
    have reached := h.components.notices key
    rw [is] at reached ⊢
    exact handed.person reached at_ held below

/-! ## Across the invocations of a run -/

theorem sentCount_le_of_prefix {a b : List NoticeRow} (h : ∃ rest, b = a ++ rest) :
    Notices.sentCount a ≤ Notices.sentCount b := by
  obtain ⟨rest, rfl⟩ := h
  simp

/-- Of every invocation of a run, up to a state the current one reaches: each key's notices
log is the log the invocation began with, with rows after it, and a notice that the log held
as the invocation began and that a later row hands is a person's. -/
theorem Invocations.handed_after_began {cfg : PipelineConfig}
    {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState}
    (chain : Invocations cfg done began) :
    ∀ {ids : List Task} {s : PipelineState}, Reachable cfg began ids s → ∀ key,
      ∀ b ∈ began :: done.map (·.1), ∃ rest, s.noticesOf cfg key = b.noticesOf cfg key ++ rest ∧
        ∀ session point numbers, NoticeRow.handed session point numbers ∈ rest → ∀ n ∈ numbers,
          n < Notices.sentCount (b.noticesOf cfg key) →
            ∃ sent, (Notices.notices (s.noticesOf cfg key))[n]? = some ⟨.person, sent, none⟩ := by
  induction chain with
  | first =>
    intro ids s h key b mem
    simp only [List.map_nil, List.mem_singleton] at mem
    subst mem
    exact h.handed_after_began key
  | @resumed earlier began₀ ids₀ ended₀ taken env₀ appending₀ _ reached _ cut ih =>
    intro ids s h key b mem
    rcases List.mem_cons.mp mem with rfl | older
    · exact h.handed_after_began key
    · -- The invocation that began with `b` reached `ended₀`, or a take further, then the resume,
      -- then `s`.
      obtain ⟨t, reachedT, mid, resumed, quiet⟩ := reached.resume_notices env₀ appending₀ cut key
      obtain ⟨rest₀, is₀, handed₀⟩ := ih reachedT key b (by simpa using older)
      obtain ⟨added, is, handed⟩ := h.handed_after_began key
      have whole : s.noticesOf cfg key = t.noticesOf cfg key ++ (mid ++ added) := by rw [is, resumed]; simp
      have prefix₀ : Notices.sentCount (b.noticesOf cfg key) ≤ Notices.sentCount (t.noticesOf cfg key) :=
        sentCount_le_of_prefix ⟨rest₀, is₀⟩
      have prefix₁ : Notices.sentCount (t.noticesOf cfg key) ≤ Notices.sentCount ((ended₀.resume cfg env₀ appending₀ taken).noticesOf cfg key) :=
        sentCount_le_of_prefix ⟨mid, resumed⟩
      refine ⟨rest₀ ++ mid ++ added, by rw [is, resumed, is₀]; simp, fun session point numbers mem n held below => ?_⟩
      rcases List.mem_append.mp mem with early | late
      · rcases List.mem_append.mp early with inRest | inMid
        · obtain ⟨sent, person⟩ := handed₀ session point numbers inRest n held below
          refine ⟨sent, ?_⟩
          rw [whole, Notices.notices_prefix _ _ (by omega)]
          exact person
        · exact absurd inMid (quiet session point numbers)
      · exact handed session point numbers late n held (by omega)

/-- A notice of flow code is handed only in the invocation in which it was sent: of a `sent`
row of flow code, a notice or an answer, and a `handed` row that hands its notice, in the notices log of a key, no
invocation of the run began between the two. Each invocation's beginning is a place in the log,
the length of the log as it began, and the two rows are on the same side of it. -/
theorem Invocations.flow_same_invocation {cfg : PipelineConfig}
    {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState}
    (chain : Invocations cfg done began) {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) {key : Key} {A B C D : List NoticeRow} {text session : String}
    {point : NoticePoint} {numbers : List Nat}
    {answers : Option (Nat × Nat)} {id : Option String} (sent : s.noticesOf cfg key = A ++ .sent .flow text answers id :: B)
    (handed : s.noticesOf cfg key = C ++ .handed session point numbers :: D)
    (held : Notices.sentCount A ∈ numbers) :
    ∀ b ∈ began :: done.map (·.1), A.length < (b.noticesOf cfg key).length ↔ C.length < (b.noticesOf cfg key).length := by
  intro b mem
  obtain ⟨rest, is, person⟩ := chain.handed_after_began h key b mem
  have reached := h.components.notices key
  -- The notice was sent before the row that hands it.
  have before : Notices.sentCount A < Notices.sentCount C := by
    have reached := h.components.notices key
    rw [handed] at reached
    exact reached.handed_sent rfl held
  have sentEarlier : A.length < C.length := by
    rcases List.append_eq_append_iff.mp (sent.symm.trans handed) with ⟨m, atC, tail⟩ | ⟨m, atA, _⟩
    · cases m with
      | nil => simp at tail
      | cons x m => rw [atC]; simp
    · have : Notices.sentCount C ≤ Notices.sentCount A := sentCount_le_of_prefix ⟨m, atA⟩
      omega
  constructor
  · intro early
    rcases Nat.lt_or_ge C.length (b.noticesOf cfg key).length with done_ | late
    · exact done_
    · exfalso
      -- The `handed` row is after the log the invocation began with.
      have inRest : NoticeRow.handed session point numbers ∈ rest := by
        rcases List.append_eq_append_iff.mp (is.symm.trans handed) with ⟨m, _, restIs⟩ | ⟨m, atG, tail⟩
        · rw [restIs]; exact List.mem_append_right _ List.mem_cons_self
        · have : m = [] := by
            have := congrArg List.length atG
            simp at this
            exact List.eq_nil_of_length_eq_zero (by omega)
          subst this
          simp only [List.nil_append] at tail
          rw [← tail]; exact List.mem_cons_self
      -- The `sent` row is in that log.
      have inLog : Notices.sentCount A < Notices.sentCount (b.noticesOf cfg key) := by
        rcases List.append_eq_append_iff.mp (sent.symm.trans is) with ⟨m, atG, tail⟩ | ⟨m, atA, _⟩
        · cases m with
          | nil => simp at atG; rw [atG] at early; omega
          | cons x m =>
            simp only [List.cons_append, List.cons.injEq] at tail
            rw [atG, ← tail.1]
            simp [Notices.sentCount]
        · have := congrArg List.length atA
          simp at this
          omega
      obtain ⟨sent', person⟩ := person session point numbers inRest _ held inLog
      rw [sent, Notices.notices_at_sent] at person
      simp at person
  · intro early
    omega

end PipelineState

/-- info: 'Contraagent.PipelineState.Invocations.flow_same_invocation' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Invocations.flow_same_invocation

end Contraagent
