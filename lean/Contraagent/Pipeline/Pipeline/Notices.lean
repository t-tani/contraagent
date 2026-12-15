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
person or flow code sends, flow code after a new life while the queue's log tells of no task of
the key as queued (`notifyChange`); and a resume ends every life (`resume`), after it read the
row of a cut append that every byte of reached the disk, of a take of a task that ran, a send,
an end of a life, a new life, an answer or a handing of one (`Reachable.resume_notices`). So a
property of a key's log that each of these keeps holds in every state an invocation reaches,
when it held as the invocation began (`Reachable.keeps`).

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

theorem handle_noticesOf (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (ended : s.LogsEnded)
    (event : QueueEvent) (key : Key) :
    (handle cfg env s event).noticesOf cfg key = noticeStep key (s.noticesOf cfg key) event := by
  cases event with
  | queued task => exact withNotices_noticesOf ended _ _ _ Notices.reopen_grows
  | start task attempt running slots =>
    simp only [handle, noticeStep]
    split <;> (try split) <;> rfl
  | ended result attempt =>
    exact withNotices_noticesOf (s := s.finishLife cfg result.task.key) (ended.finishLife cfg _) _ _ _
      Notices.close_grows
  | deferred task cause =>
    exact withNotices_noticesOf (s := s.finishLife cfg task.key) (ended.finishLife cfg _) _ _ _ Notices.close_grows
  | asked task number =>
    show (s.wakeAnswered cfg task.key number).noticesOf cfg key = _
    rw [wakeAnswered_shape]
    rfl
  | _ => rfl

theorem handleAll_noticesOf (cfg : PipelineConfig) (env : PipelineEnv) (key : Key) :
    ∀ (events : List QueueEvent) (s : PipelineState), s.LogsEnded →
      (events.foldl (handle cfg env) s).noticesOf cfg key = events.foldl (noticeStep key) (s.noticesOf cfg key) := by
  intro events
  induction events with
  | nil => intro s _; rfl
  | cons event rest ih =>
    intro s ended
    simp only [List.foldl_cons]
    rw [ih _ (ended.handle cfg env event), handle_noticesOf cfg env s ended]

theorem withQueue_noticesOf (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (ended : s.LogsEnded)
    (q : QueueState) (key : Key) :
    (s.withQueue cfg env q).noticesOf cfg key = (addedEvents s.queue q).foldl (noticeStep key) (s.noticesOf cfg key) :=
  handleAll_noticesOf cfg env key _ _ (ended.same rfl rfl)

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
notices keeps: a send, a take, the end of a life, a new life, an answer and the tool's handing
of an answer. -/
structure NoticesKeep (Q : Key → List NoticeRow → Prop) : Prop where
  send : ∀ key sender text maxNotices maxLength log, Q key log → Q key (Notices.send sender text maxNotices maxLength log).1
  take : ∀ key session point log, Q key log → Q key (Notices.take session point log).1
  close : ∀ key log, Q key log → Q key (Notices.close log)
  reopen : ∀ key log, Q key log → Q key (Notices.reopen log)
  sendAnswer : ∀ key life question text ended log, Q key log → Q key (Notices.sendAnswer life question text ended log).1
  handAnswer : ∀ key session life question log, Q key log → Q key (Notices.handAnswer session life question log).1

/-- The notices logs of a state, each of which has the property. -/
def Holds (cfg : PipelineConfig) (Q : Key → List NoticeRow → Prop) (s : PipelineState) : Prop :=
  ∀ key, Q key (s.noticesOf cfg key)

theorem NoticesKeep.ask {Q : Key → List NoticeRow → Prop} (h : NoticesKeep Q) (key : Key) (session : String)
    {log : List NoticeRow} (held : Q key log) : Q key (Notices.ask session log).1 := by
  rw [(Notices.ask_take session log).1]
  exact h.take key session .asked log held

/-- A notice of flow code: a new life when the queue's log tells of no task of the key as
queued, then a send. -/
theorem NoticesKeep.notify {Q : Key → List NoticeRow → Prop} (h : NoticesKeep Q) (cfg : PipelineConfig)
    (s : PipelineState) (key : Key) (text : String) {log : List NoticeRow} (held : Q key log) :
    Q key (s.notifyChange cfg key text log) := by
  unfold PipelineState.notifyChange
  refine h.send key _ _ _ _ _ ?_
  split
  · exact h.reopen key log held
  · exact held

theorem NoticesKeep.noticeStep {Q : Key → List NoticeRow → Prop} (h : NoticesKeep Q) (key : Key) :
    ∀ (events : List QueueEvent) (log : List NoticeRow), Q key log → Q key (events.foldl (noticeStep key) log) := by
  intro events
  induction events with
  | nil => intro log held; exact held
  | cons event rest ih =>
    intro log held
    refine ih _ ?_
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
  rw [withQueue_noticesOf cfg env s ended]
  exact keeps.noticeStep key _ _ (h key)

theorem Holds.cancelEach {Q : Key → List NoticeRow → Prop} (keeps : NoticesKeep Q) (cfg : PipelineConfig)
    (env : PipelineEnv) : ∀ (keys : List Key) (s : PipelineState), Holds cfg Q s → s.LogsEnded →
      Holds cfg Q (keys.foldl (PipelineState.cancelOne cfg env) s) := by
  intro keys
  induction keys with
  | nil => intro s h _; exact h
  | cons key rest ih =>
    intro s h ended
    refine ih _ ?_ (ended.cancelOne cfg env key)
    unfold PipelineState.cancelOne
    dsimp only
    have queued := h.withQueue ended keeps env (cancel (s.queueEnv cfg env) s.queue key).1
    split
    · exact queued.withNotices (ended.withQueue cfg env _) key _ Notices.close_grows (keeps.close key _ (queued key))
    · exact queued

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
    (unit : String) (asked : Option Key) (after : List Key) :
    Holds cfg Q (s.taskCall cfg env call decl unit asked after) := by
  unfold PipelineState.taskCall
  split
  · exact h
  · exact Holds.drive (s := { s with graph := (s.graphCall call decl unit asked after).1 }) h (ended.same rfl rfl)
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
  | called env call decl unit asked after _ reached _ _ ih =>
    exact (ih start).taskCall reached.logsEnded keeps env call decl unit asked after
  | refused env call decl unit asked after _ reached _ ih =>
    exact (ih start).taskCall reached.logsEnded keeps env call decl unit asked after
  | createTop env reached ih => exact (ih start).drive reached.logsEnded keeps env _ _
  | create env _ reached _ ih => exact (ih start).drive reached.logsEnded keeps env _ _
  | wait env _ _ reached _ ih => exact (ih start).drive reached.logsEnded keeps env _ _
  | waited env _ _ _ reached ih => exact (ih start).drive reached.logsEnded keeps env _ _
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
  | @notify _ _ s key text reached ih =>
    exact (ih start).withNotices reached.logsEnded key _ (notifyChange_grows cfg s key text)
      (keeps.notify cfg s key text (ih start key))
  | reserve _ _ _ _ ih => exact ih start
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
  | resume _ _ _ _ _ => exact start

/-! ## The invocations of a run -/

/-- The invocation that reached a state began with the run's first state, or with the state a
resume made of a state the run reached. -/
theorem Reachable.began_resumed {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) :
    began = initial cfg ∨ ∃ (earlier : PipelineState) (drawn : List Task) (ended : PipelineState) (env : PipelineEnv)
      (appending : Option TaskResult), Reachable cfg earlier drawn ended
        ∧ (∀ r, appending = some r → ∃ e ∈ ended.queue.running, r.task = e.task)
        ∧ ended.CutWrites cfg env appending
        ∧ began = ended.resume cfg env appending := by
  induction h with
  | start => exact .inl rfl
  | resume env appending reached running cut _ => exact .inr ⟨_, _, _, env, appending, reached, running, cut, rfl⟩
  | _ => assumption

/-- The invocations of a run before the current one, the latest first, each as the state it
began with, the ids `uuid4` made in it and the state it reached as the next one began; and the
state the current invocation began with. The first invocation began with the run's first state,
and each later one with the state a resume made of the state the one before it reached. -/
inductive Invocations (cfg : PipelineConfig) :
    List (PipelineState × List Task × PipelineState) → PipelineState → Prop
  | first : Invocations cfg [] (initial cfg)
  | resumed {earlier : List (PipelineState × List Task × PipelineState)} {began : PipelineState}
      {ids : List Task} {s : PipelineState} (env : PipelineEnv) (appending : Option TaskResult) :
      Invocations cfg earlier began → Reachable cfg began ids s →
      (∀ r, appending = some r → ∃ e ∈ s.queue.running, r.task = e.task) → s.CutWrites cfg env appending →
      Invocations cfg ((began, ids, s) :: earlier) (s.resume cfg env appending)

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

/-- A row that a send, the end of a life, a new life, an answer or the tool's handing of an
answer appends hands no notice. -/
theorem appended_not_handed {L : List NoticeRow} {row : NoticeRow} {P Q : Prop}
    (made : (∃ sender text maxNotices maxLength, L ++ [row] = (Notices.send sender text maxNotices maxLength L).1)
      ∨ L ++ [row] = Notices.close L ∨ L ++ [row] = Notices.reopen L
      ∨ (∃ life question text ended, L ++ [row] = (Notices.sendAnswer life question text ended L).1)
      ∨ (P ∧ Q ∧ ∃ session life question, L ++ [row] = (Notices.handAnswer session life question L).1)) :
    ∀ session point numbers, row ≠ NoticeRow.handed session point numbers := by
  intro session point numbers same
  subst same
  rcases made with ⟨sender, text, _, _, is⟩ | is | is | ⟨life, question, text, ended, is⟩ | ⟨_, _, s', life, question, is⟩
  · unfold Notices.send at is
    split at is
    · simp at is
    · unfold Notices.refuse at is
      cases sender
      · simp at is
      · simp at is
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
    (cut : ended.CutWrites cfg env appending) (key : Key) :
    ∃ t, Reachable cfg began ids t ∧ ∃ mid, (ended.resume cfg env appending).noticesOf cfg key = t.noticesOf cfg key ++ mid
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
        have taken : (ended.withNotices cfg key fun log => (Notices.take session point log).1).noticesOf cfg key
            = ended.noticesOf cfg key ++ [row] := by
          rw [withNotices_noticesOf h.logsEnded _ _ _ (Notices.take_grows session point)]
          simp only [↓reduceIte]
          exact is.symm
        rw [taken]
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
  rcases h.began_resumed with rfl | ⟨_, _, ended, env, appending, reached, _, cut, rfl⟩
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
      fun _ _ _ _ _ held => held.imp id fun after => after.handAnswer _ _ _⟩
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
  | @resumed earlier began₀ ids₀ ended₀ env₀ appending₀ _ reached _ cut ih =>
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
      have prefix₁ : Notices.sentCount (t.noticesOf cfg key) ≤ Notices.sentCount ((ended₀.resume cfg env₀ appending₀).noticesOf cfg key) :=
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
    {answers : Option (Nat × Nat)} (sent : s.noticesOf cfg key = A ++ .sent .flow text answers :: B)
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
