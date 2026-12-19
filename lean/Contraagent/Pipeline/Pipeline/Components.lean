import Contraagent.Pipeline.Pipeline.Reachable
import Contraagent.Dispatch.Flow.Reachable
import Contraagent.Dispatch.Flow.Arrivals
import Contraagent.Dispatch.Queue.Reachable
import Contraagent.Dispatch.Queue.Asked
import Contraagent.Runs.Notices.Once
import Contraagent.Runs.Notices.Answers
import Contraagent.Runs.Emitted.Asks
import Contraagent.Runs.Emitted.Numbered
import Contraagent.Pipeline.Graph.Order
import Contraagent.Runs.Files.Rows
import Contraagent.Execution.Run.Carry

/-!
# A run is made of states its parts reach

Every state a run reaches holds a queue that the queue's description reaches within the
current invocation (`Contraagent.Reachable`), a driver that the driver's description reaches
with the places of the current invocation (`FlowDriverState.Reachable`), a graph that the
current invocation's flow builds (`Built`), a notices log of each key whose rows the notices
reach (`Notices.Reachable`), and an emitted rows log of each key whose rows the emitted rows
reach under the cap of the key's kind (`Emitted.Reachable`); each of the two logs is one that
appends reached from an empty file (`Log.Reachable`), and its last line is ended
(`Reachable.components`). So every theorem proved of each of them holds of the parts of a run:
no two tasks of the graph have one key (`Built.keys_distinct`), and the tasks of one file come
one after the other (`Built.chained`).

A change of a log's rows appends the rows that the function of its description adds, every byte
of them (`Log.changeRows`), so a reader of a log whose last line is ended reads what the function
made of the rows (`noticesOf_withNotices`, `emittedOf_withEmitted`). A resume ends the line that
a cut append left, and reads the row of that append when every byte of it reached the disk
(`resume_noticesOf`, `resume_emittedOf`); such a row is one a change the run makes appends
(`CutWrites`).

The run changes each part only through that part's own functions: a task call is the input of
the graph, and the task the graph holds for it that of the driver and the queue; what the
queue reports is the input of the driver, the notices, the emitted rows and the journal; and
what the driver gives the queue is the input of the queue.
-/

namespace Contraagent

variable {cause : CancelCause}

/-- The entry of `key` in a list of entries by key, once that entry is set to `value`. -/
theorem lookup_set {α : Type} (entries : List (Key × α)) (key other : Key) (value : α) :
    ((key, value) :: entries.filter (·.1 != key)).lookup other = if other = key then some value else entries.lookup other := by
  by_cases same : other = key
  · subst same
    simp [List.lookup]
  · have miss : (other == key) = false := by simpa using same
    simp only [List.lookup, miss, same, ↓reduceIte]
    induction entries with
    | nil => rfl
    | cons entry rest ih =>
      obtain ⟨first, v⟩ := entry
      by_cases its : first = key
      · subst its
        have skip : (other == first) = false := by simpa using same
        simp [List.lookup, skip, ih]
      · have kept : (first != key) = true := by simpa using its
        simp only [List.filter, kept, List.lookup]
        split
        · rfl
        · exact ih

/-- The entry of a key in a list of entries each changed by `change`. -/
theorem lookup_map_snd {α : Type} (entries : List (Key × α)) (change : α → α) (key : Key) :
    (entries.map fun entry => (entry.1, change entry.2)).lookup key = (entries.lookup key).map change := by
  induction entries with
  | nil => rfl
  | cons entry rest ih =>
    obtain ⟨first, v⟩ := entry
    simp only [List.map, List.lookup]
    split
    · rfl
    · exact ih

/-- The log of a key, once the entry of a key is set. -/
theorem logOf_set (logs : List (Key × Log)) (key other : Key) (log : Log) :
    logOf ((key, log) :: logs.filter (·.1 != key)) other = if other = key then log else logOf logs other := by
  unfold logOf
  rw [lookup_set]
  split <;> rfl

/-! ## A change of the rows of a log -/

namespace Log

variable {Row : Type}

/-- A change of a log's rows leaves a last line that was ended ended. -/
theorem changeRows_ended (format : RowFormat Row) (log : Log) (ended : log.tail = [])
    (change : List Row → List Row) : (log.changeRows format change).tail = [] :=
  (rows_append_whole format log ended _).2

/-- Of a log whose last line is ended, a change of its rows that keeps them and appends rows
after them: a reader reads what the change makes of the rows. -/
theorem changeRows_rows (format : RowFormat Row) (log : Log) (ended : log.tail = [])
    (change : List Row → List Row) (grows : log.rows format <+: change (log.rows format)) :
    (log.changeRows format change).rows format = change (log.rows format) := by
  obtain ⟨added, is⟩ := grows
  unfold changeRows
  rw [← is, List.drop_left]
  rw [(rows_append_whole format log ended added).1]

/-- A change of a log's rows is an append of rows that hold no newline. -/
theorem Reachable.changeRows (format : RowFormat Row) {log : Log} {given : List Row}
    (reached : Reachable log (given.map format.render)) (change : List Row → List Row) :
    ∃ more : List Row, Reachable (log.changeRows format change) ((given ++ more).map format.render) := by
  refine ⟨(change (log.rows format)).drop (log.rows format).length, ?_⟩
  rw [List.map_append]
  exact reached.append _ _ (format.plain_each _)

end Log

/-! ## Each change of the notices and of the emitted rows appends to the rows -/

theorem Notices.take_grows (session : String) (point : NoticePoint) (log : List NoticeRow) :
    log <+: (Notices.take session point log).1 := by
  rcases Notices.take_appends session point log with same | ⟨row, more⟩
  · rw [same]; exact List.prefix_refl _
  · rw [more]; exact List.prefix_append _ _

theorem Notices.ask_grows (session : String) (log : List NoticeRow) : log <+: (Notices.ask session log).1 := by
  rw [(Notices.ask_take session log).1]
  exact Notices.take_grows session .read log

theorem Notices.send_grows (sender : NoticeSender) (text : String) (maxNotices maxLength : Option Nat)
    (log : List NoticeRow) : log <+: (Notices.send sender text maxNotices maxLength log).1 := by
  rcases Notices.send_appends sender text maxNotices maxLength log with same | ⟨row, more⟩
  · rw [same]; exact List.prefix_refl _
  · rw [more]; exact List.prefix_append _ _

theorem Notices.close_grows (log : List NoticeRow) : log <+: Notices.close log := by
  rcases Notices.close_appends log with same | ⟨row, more⟩
  · rw [same]; exact List.prefix_refl _
  · rw [more]; exact List.prefix_append _ _

theorem Notices.reopen_grows (log : List NoticeRow) : log <+: Notices.reopen log := by
  rcases Notices.reopen_appends log with same | ⟨row, more⟩
  · rw [same]; exact List.prefix_refl _
  · rw [more]; exact List.prefix_append _ _

theorem Notices.sendAnswer_grows (life question : Nat) (text : String) (ended : Bool) (log : List NoticeRow) :
    log <+: (Notices.sendAnswer life question text ended log).1 := by
  rcases Notices.sendAnswer_appends life question text ended log with same | ⟨row, more⟩
  · rw [same]; exact List.prefix_refl _
  · rw [more]; exact List.prefix_append _ _

theorem Notices.handAnswer_grows (session : String) (life question : Nat) (log : List NoticeRow) :
    log <+: (Notices.handAnswer session life question log).1 := by
  rcases Notices.handAnswer_appends session life question log with same | ⟨row, more⟩
  · rw [same]; exact List.prefix_refl _
  · rw [more]; exact List.prefix_append _ _

theorem Notices.notify_grows (l : Option Nat) (id : NoticeId) (text : String) (maxNotices maxLength : Option Nat)
    (log : List NoticeRow) : log <+: (Notices.notify l id text maxNotices maxLength log).1 := by
  rcases Notices.notify_appends l id text maxNotices maxLength log with same | ⟨row, more⟩
  · rw [same]; exact List.prefix_refl _
  · rw [more]; exact List.prefix_append _ _

theorem Emitted.Grows.prefix {log next : List EmittedRow} (h : Emitted.Grows log next) : log <+: next := by
  obtain ⟨extra, is⟩ := h.extends
  rw [is]
  exact List.prefix_append _ _

theorem Emitted.begin_prefix (fingerprint : String) (life : Nat) (log : List EmittedRow) :
    log <+: Emitted.begin fingerprint life log :=
  (Emitted.begin_grows fingerprint life log).prefix

theorem Emitted.emit_prefix (maxEmitted : Option Nat) (attempt : Nat) (session : String) (log : List EmittedRow) :
    log <+: (Emitted.emit maxEmitted attempt session log).1 :=
  (Emitted.emit_grows maxEmitted attempt session log).prefix

theorem Emitted.finish_prefix (log : List EmittedRow) : log <+: Emitted.finish log :=
  (Emitted.finish_grows log).prefix

theorem Emitted.ask_prefix (maxEmitted : Option Nat) (attempt : Nat) (session : String) (same : Nat → Bool)
    (log : List EmittedRow) : log <+: (Emitted.ask maxEmitted attempt session same log).1 :=
  (Emitted.ask_grows maxEmitted attempt session same log).prefix

/-- No notices row is written as an empty line. -/
theorem noticeRow_nonempty (format : RowFormat NoticeRow) (row : NoticeRow) : format.render row ≠ [] :=
  format.render_ne_nil (a := .closed) (b := .reopened) (by decide) row

/-- No emitted row is written as an empty line. -/
theorem emittedRow_nonempty (format : RowFormat EmittedRow) (row : EmittedRow) : format.render row ≠ [] :=
  format.render_ne_nil (a := .began 0 "") (b := .began 1 "") (by decide) row

namespace PipelineState

/-- What the run writes as it places the notices it holds for a key (`placeAll`) keeps a property
of the log that every notice of flow code with an id keeps. -/
theorem placeAll_keeps (P : List NoticeRow → Prop) (life : Option Nat) (key : Key) (maxNotices maxLength : Option Nat)
    (step : ∀ log id text, P log → P (Notices.notify life id text maxNotices maxLength log).1) :
    ∀ (notes : List FlowNotice) (log : List NoticeRow), P log → P (placeAll life key maxNotices maxLength log notes).1 := by
  intro notes
  induction notes with
  | nil => intro log h; exact h
  | cons note rest ih =>
    intro log h
    unfold placeAll
    split
    · exact ih _ (step _ _ _ h)
    · exact ih _ h

theorem placeAll_grows (life : Option Nat) (key : Key) (maxNotices maxLength : Option Nat) (notes : List FlowNotice)
    (log : List NoticeRow) : log <+: (placeAll life key maxNotices maxLength log notes).1 :=
  placeAll_keeps (log <+: ·) life key maxNotices maxLength
    (fun next _ _ before => before.trans (Notices.notify_grows _ _ _ _ _ next)) notes log (List.prefix_refl _)

/-- What the run writes as it places the notices it holds for a key, with their ids taking effect
in the life `life`, keeps a property of the log that every such notice keeps while `life` is the
current life of the log or its current life ended. -/
theorem placeAll_keeps_side (P : List NoticeRow → Prop) (life : Option Nat) (key : Key) (maxNotices maxLength : Option Nat)
    (step : ∀ log id text, (life = some (Notices.life log) ∨ Notices.closed log = true) → P log →
      P (Notices.notify life id text maxNotices maxLength log).1)
    (notes : List FlowNotice) (log : List NoticeRow) (side : life = some (Notices.life log) ∨ Notices.closed log = true)
    (held : P log) : P (placeAll life key maxNotices maxLength log notes).1 :=
  (placeAll_keeps (fun log => P log ∧ (life = some (Notices.life log) ∨ Notices.closed log = true)) life key
    maxNotices maxLength
    (fun log id text kept => ⟨step log id text kept.2 kept.1, by
      rw [Notices.notify_life, Notices.notify_closed]; exact kept.2⟩) notes log ⟨held, side⟩).1

/-- The rows the run writes as it places the notices it holds for a key are rows the notices
reach. -/
theorem placeAll_reaches (life : Option Nat) (key : Key) (maxNotices maxLength : Option Nat) (notes : List FlowNotice)
    {log : List NoticeRow} (h : Notices.Reachable log) (side : life = some (Notices.life log) ∨ Notices.closed log = true) :
    Notices.Reachable (placeAll life key maxNotices maxLength log notes).1 :=
  placeAll_keeps_side Notices.Reachable life key maxNotices maxLength
    (fun _ _ _ side reached => .notify _ _ _ _ _ _ reached side) notes log side h

/-- The id of a notice of flow code takes effect in the current life of the key's log, or that
life ended. -/
theorem noticeLife_side (s : PipelineState) (cfg : PipelineConfig) (key : Key) :
    s.noticeLife cfg key = some (Notices.life (s.noticesOf cfg key)) ∨ Notices.closed (s.noticesOf cfg key) = true := by
  unfold noticeLife
  split
  · rename_i skipped
    simp only [Bool.and_eq_true] at skipped
    exact .inr skipped.2
  · exact .inl rfl

theorem noticesLog_withNotices (s : PipelineState) (cfg : PipelineConfig) (key other : Key)
    (change : List NoticeRow → List NoticeRow) :
    (s.withNotices cfg key change).noticesLog other
      = if other = key then (s.noticesLog key).changeRows cfg.noticeFormat change else s.noticesLog other :=
  logOf_set _ _ _ _

theorem emittedLog_withEmitted (s : PipelineState) (cfg : PipelineConfig) (key other : Key)
    (change : List EmittedRow → List EmittedRow) :
    (s.withEmitted cfg key change).emittedLog other
      = if other = key then (s.emittedLog key).changeRows cfg.emittedFormat change else s.emittedLog other :=
  logOf_set _ _ _ _

/-- A change of a notices log whose last line is ended, by a function of the notices that
appends to its rows: the reader reads what the function makes of the rows. -/
theorem noticesOf_withNotices (s : PipelineState) (cfg : PipelineConfig) (key other : Key)
    (change : List NoticeRow → List NoticeRow) (ended : (s.noticesLog key).tail = [])
    (grows : ∀ log, log <+: change log) :
    (s.withNotices cfg key change).noticesOf cfg other
      = if other = key then change (s.noticesOf cfg key) else s.noticesOf cfg other := by
  unfold noticesOf
  rw [noticesLog_withNotices]
  split
  · exact Log.changeRows_rows _ _ ended change (grows _)
  · rfl

/-- A change of an emitted rows log whose last line is ended, by a function of the emitted rows
that appends to its rows: the reader reads what the function makes of the rows. -/
theorem emittedOf_withEmitted (s : PipelineState) (cfg : PipelineConfig) (key other : Key)
    (change : List EmittedRow → List EmittedRow) (ended : (s.emittedLog key).tail = [])
    (grows : ∀ log, log <+: change log) :
    (s.withEmitted cfg key change).emittedOf cfg other
      = if other = key then change (s.emittedOf cfg key) else s.emittedOf cfg other := by
  unfold emittedOf
  rw [emittedLog_withEmitted]
  split
  · exact Log.changeRows_rows _ _ ended change (grows _)
  · rfl

/-- Every key's emitted rows log of a change of one is the log it was, with rows after it,
whatever its last line held. -/
theorem emittedOf_withEmitted_extends (s : PipelineState) (cfg : PipelineConfig) (key other : Key)
    (change : List EmittedRow → List EmittedRow) :
    ∃ extra, (s.withEmitted cfg key change).emittedOf cfg other = s.emittedOf cfg other ++ extra := by
  unfold emittedOf
  rw [emittedLog_withEmitted]
  split
  · rename_i same
    subst same
    obtain ⟨extra, is⟩ := Log.rows_prefix cfg.emittedFormat (s.emittedLog other) _
      (cfg.emittedFormat.plain_each _) _
    exact ⟨extra, is.symm⟩
  · exact ⟨[], by simp⟩

/-- Every notices log and every emitted rows log of the run has its last line ended. -/
def LogsEnded (s : PipelineState) : Prop :=
  (∀ key, (s.noticesLog key).tail = []) ∧ ∀ key, (s.emittedLog key).tail = []

theorem LogsEnded.same {s t : PipelineState} (h : s.LogsEnded) (notices : t.notices = s.notices)
    (emitted : t.emitted = s.emitted) : t.LogsEnded :=
  ⟨fun key => by unfold noticesLog; rw [notices]; exact h.1 key,
    fun key => by unfold emittedLog; rw [emitted]; exact h.2 key⟩

theorem LogsEnded.withNotices {s : PipelineState} (h : s.LogsEnded) (cfg : PipelineConfig) (key : Key)
    (change : List NoticeRow → List NoticeRow) : (s.withNotices cfg key change).LogsEnded := by
  refine ⟨fun other => ?_, h.2⟩
  rw [noticesLog_withNotices]
  split
  · exact Log.changeRows_ended _ _ (h.1 key) _
  · exact h.1 other

theorem LogsEnded.withEmitted {s : PipelineState} (h : s.LogsEnded) (cfg : PipelineConfig) (key : Key)
    (change : List EmittedRow → List EmittedRow) : (s.withEmitted cfg key change).LogsEnded := by
  refine ⟨h.1, fun other => ?_⟩
  rw [emittedLog_withEmitted]
  split
  · exact Log.changeRows_ended _ _ (h.2 key) _
  · exact h.2 other

/-- What the run does to one key's notices log while an invocation runs. -/
theorem noticesOf_change {s : PipelineState} (h : s.LogsEnded) (cfg : PipelineConfig) (key other : Key)
    (change : List NoticeRow → List NoticeRow) (grows : ∀ log, log <+: change log) :
    (s.withNotices cfg key change).noticesOf cfg other
      = if other = key then change (s.noticesOf cfg key) else s.noticesOf cfg other :=
  noticesOf_withNotices s cfg key other change (h.1 key) grows

/-- What the run does to one key's emitted rows log while an invocation runs. -/
theorem emittedOf_change {s : PipelineState} (h : s.LogsEnded) (cfg : PipelineConfig) (key other : Key)
    (change : List EmittedRow → List EmittedRow) (grows : ∀ log, log <+: change log) :
    (s.withEmitted cfg key change).emittedOf cfg other
      = if other = key then change (s.emittedOf cfg key) else s.emittedOf cfg other :=
  emittedOf_withEmitted s cfg key other change (h.2 key) grows

theorem finishLife_grows (s : PipelineState) (key : Key) :
    ∀ log, log <+: (fun log => if (s.polled.lookup key).isSome then Emitted.finish log else log) log := by
  intro log
  dsimp only
  split
  · exact Emitted.finish_prefix log
  · exact List.prefix_refl _

/-- The run's read of a notices log changes nothing but what it read and the driver's waits for an
outcome. -/
theorem readNotices_noticesOf (s : PipelineState) (cfg : PipelineConfig) (key other : Key) :
    (s.readNotices cfg key).noticesOf cfg other = s.noticesOf cfg other := rfl

theorem readNotices_queue (s : PipelineState) (cfg : PipelineConfig) (key : Key) :
    (s.readNotices cfg key).queue = s.queue := rfl

theorem readNotices_notes (s : PipelineState) (cfg : PipelineConfig) (key : Key) :
    (s.readNotices cfg key).notes = s.notes := rfl

theorem LogsEnded.readNotices {s : PipelineState} (h : s.LogsEnded) (cfg : PipelineConfig) (key : Key) :
    (s.readNotices cfg key).LogsEnded :=
  h.same rfl rfl

/-- The run's place of the notices it holds for `key`: when the append fails, the read of the key's
log in a state with the logs of `s` and other notes; otherwise the place that writes them. -/
theorem place_cases (cfg : PipelineConfig) (s : PipelineState) (key : Key) (fails : Bool) :
    (fails = true ∧ s.place cfg key fails = ({ s with notes := (s.place cfg key fails).notes }).readNotices cfg key)
      ∨ (fails = false ∧ s.place cfg key fails = s.place cfg key) := by
  cases fails
  · exact .inr ⟨rfl, rfl⟩
  · exact .inl ⟨rfl, rfl⟩

theorem LogsEnded.place {s : PipelineState} (h : s.LogsEnded) (cfg : PipelineConfig) (key : Key) {fails : Bool} :
    (s.place cfg key fails).LogsEnded := by
  rcases place_cases cfg s key fails with ⟨_, is⟩ | ⟨_, is⟩ <;> rw [is]
  · exact h.same rfl rfl
  · exact (h.withNotices cfg key _).same rfl rfl

theorem LogsEnded.finishLife {s : PipelineState} (h : s.LogsEnded) (cfg : PipelineConfig) (key : Key) :
    (s.finishLife cfg key).LogsEnded :=
  h.withEmitted cfg key _

theorem LogsEnded.wakeAnswered {s : PipelineState} (h : s.LogsEnded) (cfg : PipelineConfig) (key : Key) (number : Nat) :
    (s.wakeAnswered cfg key number).LogsEnded := by
  unfold PipelineState.wakeAnswered
  split
  · exact h.same rfl rfl
  · exact h

theorem LogsEnded.sendAnswer {s : PipelineState} (h : s.LogsEnded) (cfg : PipelineConfig) (key : Key) (number : Nat)
    (text : String) : (s.sendAnswer cfg key number text).LogsEnded :=
  (h.withNotices cfg key _).wakeAnswered cfg key number

/-- The run's handling of an event of the queue leaves every last line ended. -/
theorem LogsEnded.handle {s : PipelineState} (h : s.LogsEnded) (cfg : PipelineConfig) (env : PipelineEnv)
    (event : QueueEvent) : (handle cfg env s event).LogsEnded := by
  cases event with
  | queued task => exact h.withNotices cfg _ _
  | start task attempt running slots =>
    simp only [PipelineState.handle]
    split
    · split
      · exact (h.withEmitted cfg _ _).place cfg _
      · exact h.place cfg _
    · refine LogsEnded.place ?_ cfg _
      split
      · exact (h.withEmitted cfg _ _).same rfl rfl
      · exact h.same rfl rfl
  | ended result attempt => exact (((h.finishLife cfg _).withNotices cfg _ _).same rfl rfl).place cfg _
  | deferred task cause => exact (((h.finishLife cfg _).withNotices cfg _ _).same rfl rfl).place cfg _
  | result => exact h.same rfl rfl
  | finished => exact h.same rfl rfl
  | asked task number => exact h.wakeAnswered cfg task.key number
  | continued => exact h
  | duplicateKeyRefused => exact h
  | retry => exact h
  | throttle => exact h

theorem LogsEnded.handleAll (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (events : List QueueEvent) (s : PipelineState), s.LogsEnded →
      (events.foldl (PipelineState.handle cfg env) s).LogsEnded := by
  intro events
  induction events with
  | nil => intro s h; exact h
  | cons event rest ih => intro s h; exact ih _ (h.handle cfg env event)

theorem LogsEnded.withQueue {s : PipelineState} (h : s.LogsEnded) (cfg : PipelineConfig) (env : PipelineEnv)
    (q : QueueState) : (s.withQueue cfg env q).LogsEnded :=
  LogsEnded.handleAll cfg env _ _ (h.same rfl rfl)

theorem LogsEnded.tellCancel {s : PipelineState} (h : s.LogsEnded) (cfg : PipelineConfig) (env : PipelineEnv)
    (key : Key) : (s.tellCancel cfg env key).LogsEnded := by
  unfold PipelineState.tellCancel
  dsimp only
  split
  · exact (h.withQueue cfg env _).withNotices cfg _ _
  · exact h.withQueue cfg env _

/-- What a cancel of the run does, in its three ways: nothing; the queue told; or the cancel's row
appended to the cancels log, and then the queue told. -/
theorem cancelTask_cases (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) (reason : String) :
    (s.cancelTask cfg env key reason cause).1 = s ∨ (s.cancelTask cfg env key reason cause).1 = s.tellCancel cfg env key
      ∨ (s.cancelTask cfg env key reason cause).1 =
        PipelineState.tellCancel cfg env { s with cancels := s.cancels.add cfg key reason cause } key := by
  unfold PipelineState.cancelTask
  split
  · exact Or.inr (Or.inl rfl)
  split
  · exact Or.inl rfl
  split
  · exact Or.inl rfl
  split
  · exact Or.inl rfl
  · exact Or.inr (Or.inr rfl)

/-- A property that holds of a run holds once it cancelled a task when it holds as the run tells the
queue, whatever the cancels log then holds. -/
theorem cancelTask_induct {cfg : PipelineConfig} {env : PipelineEnv} {s : PipelineState} {key : Key} {reason : String}
    (P : PipelineState → Prop) (kept : P s)
    (logged : ∀ c : CancelsLog, P (PipelineState.tellCancel cfg env { s with cancels := c } key)) :
    P (s.cancelTask cfg env key reason cause).1 := by
  rcases cancelTask_cases cfg env s key reason with e | e | e <;> rw [e]
  · exact kept
  · exact logged s.cancels
  · exact logged _

theorem LogsEnded.cancelTask {s : PipelineState} (h : s.LogsEnded) (cfg : PipelineConfig) (env : PipelineEnv)
    (key : Key) (reason : String) : (s.cancelTask cfg env key reason cause).1.LogsEnded :=
  cancelTask_induct (·.LogsEnded) h fun c => (h.same (t := { s with cancels := c }) rfl rfl).tellCancel cfg env key

theorem LogsEnded.cancelOne {s : PipelineState} (h : s.LogsEnded) (cfg : PipelineConfig) (env : PipelineEnv)
    (key : Key) : (s.cancelOne cfg env key).LogsEnded :=
  h.cancelTask cfg env key unawaitedReason

theorem LogsEnded.cancelEach (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), s.LogsEnded → (keys.foldl (PipelineState.cancelOne cfg env) s).LogsEnded := by
  intro keys
  induction keys with
  | nil => intro s h; exact h
  | cons key rest ih => intro s h; exact ih _ (h.cancelOne cfg env key)

theorem LogsEnded.drive {s : PipelineState} (h : s.LogsEnded) (cfg : PipelineConfig) (env : PipelineEnv)
    (driver : FlowDriverState) (made : List Task) : (s.drive cfg env driver made).LogsEnded := by
  unfold PipelineState.drive
  dsimp only
  exact LogsEnded.cancelEach cfg env _ _ ((h.same (t := (s.withDriver cfg env driver)) rfl rfl).withQueue cfg env _)

theorem LogsEnded.taskCall {s : PipelineState} (h : s.LogsEnded) (cfg : PipelineConfig) (env : PipelineEnv)
    (call : Option FlowCallPath) (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key) (params : String) :
    (s.taskCall cfg env call decl unit asked after params).LogsEnded := by
  unfold PipelineState.taskCall
  split
  · exact h.same rfl rfl
  · exact (h.same (t := { s with graph := (s.graphCall call decl unit asked after params).1, made := env.task :: s.made }) rfl rfl).drive
      cfg env _ _

theorem LogsEnded.poll {s : PipelineState} (h : s.LogsEnded) (cfg : PipelineConfig) (key : Key) :
    (s.poll cfg key).LogsEnded := by
  unfold PipelineState.poll
  split
  · exact h
  · split
    · exact h.same rfl rfl
    · exact h

/-! ## The logs a resume reads -/

/-- The log of a key after cut appends to logs of keys that differ: its own cut append, when it
has one. -/
theorem logOf_cutLogs {Row : Type} (format : RowFormat Row) :
    ∀ (cuts : List (Key × Row × Nat)) (logs : List (Key × Log)), (cuts.map (·.1)).Nodup → ∀ key,
      logOf (cutLogs format logs cuts) key
        = match cuts.find? (·.1 == key) with
          | some cut => (logOf logs key).append [format.render cut.2.1] cut.2.2
          | none => logOf logs key := by
  intro cuts
  induction cuts with
  | nil => intro logs _ key; rfl
  | cons cut rest ih =>
    intro logs nodup key
    obtain ⟨notLater, restNodup⟩ := List.nodup_cons.mp nodup
    show logOf (cutLogs format ((cut.1, (logOf logs cut.1).append [format.render cut.2.1] cut.2.2)
      :: logs.filter (·.1 != cut.1)) rest) key = _
    rw [ih _ restNodup key, List.find?_cons]
    by_cases same : cut.1 = key
    · subst same
      have none : rest.find? (·.1 == cut.1) = none := by
        rw [List.find?_eq_none]
        intro other held its
        exact notLater (List.mem_map.mpr ⟨other, held, by simpa using its⟩)
      simp [none, logOf_set]
    · have differ : (cut.1 == key) = false := by simpa using same
      simp only [differ]
      cases rest.find? (·.1 == key) <;> simp [logOf_set, Ne.symm same]

/-- Logs held by key that cut appends left hold an entry of a key only when the logs had one,
or a cut append was of its log. -/
theorem lookup_cutLogs {Row : Type} (format : RowFormat Row) :
    ∀ (cuts : List (Key × Row × Nat)) (logs : List (Key × Log)) (key : Key),
      (cutLogs format logs cuts).lookup key = none → logs.lookup key = none ∧ cuts.find? (·.1 == key) = none := by
  intro cuts
  induction cuts with
  | nil => intro logs key none; exact ⟨none, rfl⟩
  | cons cut rest ih =>
    intro logs key none
    obtain ⟨inner, later⟩ := ih _ key none
    rw [lookup_set] at inner
    by_cases same : key = cut.1
    · simp [same] at inner
    · simp only [same, ↓reduceIte] at inner
      refine ⟨inner, ?_⟩
      rw [List.find?_cons]
      have differ : (cut.1 == key) = false := by simpa using Ne.symm same
      simp [differ, later]

/-- The row a resume reads of the append that a power loss cut on the log of `key`: the row,
when every byte of it reached the disk, its newline perhaps not; nothing else. -/
def cutRow {Row : Type} (format : RowFormat Row) (cuts : List (Key × Row × Nat)) (key : Key) : List Row :=
  match cuts.find? (·.1 == key) with
  | some cut => if (format.render cut.2.1).length ≤ cut.2.2 then [cut.2.1] else []
  | none => []

/-- Of a log whose last line is ended, the rows a resume reads once it ends the line that the cut
appends left: the rows the log read, and the row of its own cut append when every byte of it
reached the disk. -/
theorem cutLogs_rows {Row : Type} (format : RowFormat Row) (nonempty : ∀ row, format.render row ≠ [])
    (cuts : List (Key × Row × Nat)) (logs : List (Key × Log)) (nodup : (cuts.map (·.1)).Nodup) (key : Key)
    (ended : (logOf logs key).tail = []) :
    (logOf (cutLogs format logs cuts) key).endLine.rows format = (logOf logs key).rows format ++ cutRow format cuts key := by
  rw [logOf_cutLogs format cuts logs nodup key]
  unfold cutRow
  cases cuts.find? (·.1 == key) with
  | none => simp [Log.endLine_ended ended]
  | some cut => exact Log.rows_cut_ended format _ ended _ (nonempty _) _

/-- The log of `key` among logs each changed by `change`: the changed log, or an empty file. -/
theorem logOf_map (logs : List (Key × Log)) (change : Log → Log) (key : Key) :
    logOf (logs.map fun entry => (entry.1, change entry.2)) key
      = match logs.lookup key with
        | some log => change log
        | none => {} := by
  unfold logOf
  rw [lookup_map_snd]
  cases logs.lookup key <;> rfl

theorem logOf_mapKey (logs : List (Key × Log)) (change : Key → Log → Log) (key : Key) :
    logOf (logs.map fun entry => (entry.1, change entry.1 entry.2)) key
      = match logs.lookup key with
        | some log => change key log
        | none => {} := by
  unfold logOf
  induction logs with
  | nil => rfl
  | cons entry rest ih =>
    obtain ⟨k, log⟩ := entry
    by_cases same : key = k
    · subst same
      simp only [List.map_cons, List.lookup, beq_self_eq_true, Option.getD_some]
    · have differs : (key == k) = false := by simpa using same
      simp only [List.map_cons, List.lookup, differs]
      exact ih

/-- Of the cut attempts of cancelled tasks a resume records, each is one `resumeCut` names: a run that
resumes from another records none (`cutsOf`). -/
theorem mem_cutsOf {cfg : PipelineConfig} {env : PipelineEnv} {s : PipelineState} {appending : Option TaskResult}
    {taken : Bool} {e : QueueEntry} (mem : e ∈ s.cutsOf cfg env appending taken) : e ∈ s.resumeCut cfg env appending := by
  unfold cutsOf at mem
  split at mem
  · cases mem
  · exact mem

/-- A resume closes the notices log of every key, once it ended the line that the cut appends
left: the rows it reads are those of the log, and the row of the cut append of the key's log,
when every byte of it reached the disk, with the life closed. A key with no log keeps none, and
had no cut append. -/
theorem resume_noticesOf (cfg : PipelineConfig) (env : PipelineEnv) (appending : Option TaskResult)
    (s : PipelineState) (key : Key) (ended : (s.noticesLog key).tail = []) (nodup : (env.noticesCut.map (·.1)).Nodup)
    {taken : Bool} :
    (s.resume cfg env appending taken).noticesOf cfg key
        = Notices.close (s.noticesOf cfg key ++ cutRow cfg.noticeFormat env.noticesCut key)
      ∨ ((s.resume cfg env appending taken).noticesOf cfg key = [] ∧ s.noticesOf cfg key = []
          ∧ cutRow cfg.noticeFormat env.noticesCut key = []) := by
  have log : (s.resume cfg env appending taken).noticesLog key
      = match (cutLogs cfg.noticeFormat s.notices env.noticesCut).lookup key with
        | some log => log.endLine.changeRows cfg.noticeFormat Notices.close
        | none => {} := by
    show logOf ((cutLogs cfg.noticeFormat s.notices env.noticesCut).map fun entry =>
      (entry.1, entry.2.endLine.changeRows cfg.noticeFormat Notices.close)) key = _
    exact logOf_map _ (fun log => log.endLine.changeRows cfg.noticeFormat Notices.close) key
  unfold noticesOf
  rw [log]
  cases found : (cutLogs cfg.noticeFormat s.notices env.noticesCut).lookup key with
  | some cutLog =>
    left
    have is : cutLog = logOf (cutLogs cfg.noticeFormat s.notices env.noticesCut) key := by
      unfold logOf; rw [found]; rfl
    dsimp only
    rw [Log.changeRows_rows _ _ (Log.endLine_tail _) _ (Notices.close_grows _), is,
      cutLogs_rows cfg.noticeFormat (noticeRow_nonempty cfg.noticeFormat) _ _ nodup key ended]
    rfl
  | none =>
    right
    obtain ⟨none, uncut⟩ := lookup_cutLogs cfg.noticeFormat _ _ key found
    refine ⟨rfl, ?_, by simp [cutRow, uncut]⟩
    show (logOf s.notices key).rows cfg.noticeFormat = []
    unfold logOf
    rw [none]
    rfl

/-- The notices log of `key` as a resume reads it, before it closes it (`cutNoticed`): the rows of the
log, and the row of the cut append of the log, when every byte of it reached the disk. -/
theorem cutNoticed_noticesOf (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key)
    (ended : (s.noticesLog key).tail = []) (nodup : (env.noticesCut.map (·.1)).Nodup) :
    (s.cutNoticed cfg env).noticesOf cfg key = s.noticesOf cfg key ++ cutRow cfg.noticeFormat env.noticesCut key := by
  have log : (s.cutNoticed cfg env).noticesLog key
      = match (cutLogs cfg.noticeFormat s.notices env.noticesCut).lookup key with
        | some log => log.endLine
        | none => {} := by
    show logOf ((cutLogs cfg.noticeFormat s.notices env.noticesCut).map fun entry => (entry.1, entry.2.endLine)) key = _
    exact logOf_map _ (fun log => log.endLine) key
  unfold noticesOf
  rw [log]
  cases found : (cutLogs cfg.noticeFormat s.notices env.noticesCut).lookup key with
  | some cutLog =>
    have is : cutLog = logOf (cutLogs cfg.noticeFormat s.notices env.noticesCut) key := by
      unfold logOf; rw [found]; rfl
    dsimp only
    rw [is]
    exact cutLogs_rows cfg.noticeFormat (noticeRow_nonempty cfg.noticeFormat) _ _ nodup key ended
  | none =>
    obtain ⟨none, uncut⟩ := lookup_cutLogs cfg.noticeFormat _ _ key found
    have empty : s.noticesLog key = {} := by
      unfold noticesLog logOf
      rw [none]
      rfl
    rw [empty]
    simp [cutRow, uncut]

/-- A resume ends the line of every emitted rows log that the cut appends left: the rows it reads
are those of the log, and the row of the cut append of the key's log, when every byte of it
reached the disk. -/
theorem resume_emittedOf (cfg : PipelineConfig) (env : PipelineEnv) (appending : Option TaskResult)
    (s : PipelineState) (key : Key) (ended : (s.emittedLog key).tail = []) (nodup : (env.emittedCut.map (·.1)).Nodup)
    {taken : Bool} :
    (s.resume cfg env appending taken).emittedOf cfg key
      = if (s.cutsOf cfg env appending taken).any (·.task.key == key) then
          Emitted.finish (s.emittedOf cfg key ++ cutRow cfg.emittedFormat env.emittedCut key)
        else s.emittedOf cfg key ++ cutRow cfg.emittedFormat env.emittedCut key := by
  have log : (s.resume cfg env appending taken).emittedLog key
      = match (cutLogs cfg.emittedFormat s.emitted env.emittedCut).lookup key with
        | some log => resumedLog cfg ((s.cutsOf cfg env appending taken).any (·.task.key == key)) log
        | none => {} := by
    show logOf ((cutLogs cfg.emittedFormat s.emitted env.emittedCut).map fun entry =>
      (entry.1, resumedLog cfg ((s.cutsOf cfg env appending taken).any (·.task.key == entry.1)) entry.2)) key = _
    exact logOf_mapKey _ (fun k log => resumedLog cfg ((s.cutsOf cfg env appending taken).any (·.task.key == k)) log) key
  unfold emittedOf
  rw [log]
  cases found : (cutLogs cfg.emittedFormat s.emitted env.emittedCut).lookup key with
  | some cutLog =>
    have is : cutLog = logOf (cutLogs cfg.emittedFormat s.emitted env.emittedCut) key := by
      unfold logOf; rw [found]; rfl
    have plain := cutLogs_rows cfg.emittedFormat (emittedRow_nonempty cfg.emittedFormat) _ _ nodup key ended
    rw [← is] at plain
    dsimp only
    unfold resumedLog
    split
    · have grows : cutLog.endLine.rows cfg.emittedFormat <+: Emitted.finish (cutLog.endLine.rows cfg.emittedFormat) := by
        rcases Emitted.finish_log (cutLog.endLine.rows cfg.emittedFormat) with same | ⟨_, _, _, is⟩
        · rw [same]; exact List.prefix_refl _
        · rw [is]; exact List.prefix_append _ _
      rw [Log.changeRows_rows cfg.emittedFormat _ (Log.endLine_tail _) _ grows, plain]
      rfl
    · exact plain
  | none =>
    obtain ⟨none, uncut⟩ := lookup_cutLogs cfg.emittedFormat _ _ key found
    have empty : s.emittedLog key = {} := by
      unfold emittedLog logOf
      rw [none]
      rfl
    rw [empty]
    have noRow : cutRow cfg.emittedFormat env.emittedCut key = [] := by simp [cutRow, uncut]
    rw [noRow]
    try rw [found]
    dsimp only
    split <;> rfl

/-- After a resume, every notices log and every emitted rows log has its last line ended. -/
theorem resume_logsEnded (cfg : PipelineConfig) (env : PipelineEnv) (appending : Option TaskResult)
    (s : PipelineState) {taken : Bool} : (s.resume cfg env appending taken).LogsEnded := by
  refine ⟨fun key => ?_, fun key => ?_⟩
  · show (logOf ((cutLogs cfg.noticeFormat s.notices env.noticesCut).map fun entry =>
      (entry.1, entry.2.endLine.changeRows cfg.noticeFormat Notices.close)) key).tail = []
    rw [logOf_map _ (fun log => log.endLine.changeRows cfg.noticeFormat Notices.close)]
    split
    · exact Log.changeRows_ended _ _ (Log.endLine_tail _) _
    · rfl
  · show (logOf ((cutLogs cfg.emittedFormat s.emitted env.emittedCut).map fun entry =>
      (entry.1, resumedLog cfg ((s.cutsOf cfg env appending taken).any (·.task.key == entry.1)) entry.2)) key).tail = []
    rw [logOf_mapKey _ (fun k log => resumedLog cfg ((s.cutsOf cfg env appending taken).any (·.task.key == k)) log)]
    split
    · unfold resumedLog
      split
      · exact Log.changeRows_ended _ _ (Log.endLine_tail _) _
      · exact Log.endLine_tail _
    · rfl

/-! ## The parts of a run -/

/-- The parts of a run, each a state its own description reaches; and each notices log and each
emitted rows log a log that appends of rows reached from an empty file, and whose last line is
ended. -/
structure Components (cfg : PipelineConfig) (s : PipelineState) : Prop where
  queue : Contraagent.Reachable cfg.queue s.queue
  driver : FlowDriverState.Reachable s.replay s.driver
  graph : Built s.graph
  notices : ∀ key, Notices.Reachable (s.noticesOf cfg key)
  emitted : ∀ key, Emitted.Reachable (fun _ => cfg.maxEmitted key) (s.emittedOf cfg key)
  noticesLogs : ∀ key, ((s.noticesLog key).tail = []
    ∧ ∃ given : List NoticeRow, Log.Reachable (s.noticesLog key) (given.map cfg.noticeFormat.render))
  emittedLogs : ∀ key, ((s.emittedLog key).tail = []
    ∧ ∃ given : List EmittedRow, Log.Reachable (s.emittedLog key) (given.map cfg.emittedFormat.render))

theorem Components.ended {cfg : PipelineConfig} {s : PipelineState} (h : Components cfg s) : s.LogsEnded :=
  ⟨fun key => (h.noticesLogs key).1, fun key => (h.emittedLogs key).1⟩

/-- A state that holds the same parts and the same logs. -/
theorem Components.same {cfg : PipelineConfig} {s t : PipelineState} (h : Components cfg s)
    (queue : t.queue = s.queue) (driver : t.driver = s.driver) (replay : t.replay = s.replay) (graph : t.graph = s.graph)
    (notices : t.notices = s.notices) (emitted : t.emitted = s.emitted) : Components cfg t := by
  have nlog : ∀ key, t.noticesLog key = s.noticesLog key := fun key => by unfold noticesLog; rw [notices]
  have elog : ∀ key, t.emittedLog key = s.emittedLog key := fun key => by unfold emittedLog; rw [emitted]
  refine ⟨by rw [queue]; exact h.queue, by rw [driver, replay]; exact h.driver, by rw [graph]; exact h.graph,
    fun key => ?_, fun key => ?_, fun key => ?_, fun key => ?_⟩
  · unfold noticesOf; rw [nlog]; exact h.notices key
  · unfold emittedOf; rw [elog]; exact h.emitted key
  · rw [nlog]; exact h.noticesLogs key
  · rw [elog]; exact h.emittedLogs key

/-- A change of one key's notices log, by a function of the notices that appends to its rows
and that the notices reach. -/
theorem Components.withNotices {cfg : PipelineConfig} {s : PipelineState} (h : Components cfg s) (key : Key)
    (change : List NoticeRow → List NoticeRow) (grows : ∀ log, log <+: change log)
    (reaches : Notices.Reachable (change (s.noticesOf cfg key))) :
    Components cfg (s.withNotices cfg key change) := by
  refine ⟨h.queue, h.driver, h.graph, fun other => ?_, h.emitted, fun other => ?_, h.emittedLogs⟩
  · rw [noticesOf_change h.ended]
    · split
      · exact reaches
      · exact h.notices other
    · exact grows
  · rw [noticesLog_withNotices]
    split
    · obtain ⟨ended, given, reached⟩ := h.noticesLogs key
      obtain ⟨more, next⟩ := Log.Reachable.changeRows cfg.noticeFormat reached change
      exact ⟨Log.changeRows_ended _ _ ended _, _, next⟩
    · exact h.noticesLogs other

/-- A change of one key's emitted rows log, by a function of the emitted rows that appends to
its rows and that the emitted rows reach. -/
theorem Components.withEmitted {cfg : PipelineConfig} {s : PipelineState} (h : Components cfg s) (key : Key)
    (change : List EmittedRow → List EmittedRow) (grows : ∀ log, log <+: change log)
    (reaches : Emitted.Reachable (fun _ => cfg.maxEmitted key) (change (s.emittedOf cfg key))) :
    Components cfg (s.withEmitted cfg key change) := by
  refine ⟨h.queue, h.driver, h.graph, h.notices, fun other => ?_, h.noticesLogs, fun other => ?_⟩
  · rw [emittedOf_change h.ended]
    · split
      · rename_i same
        subst same
        exact reaches
      · exact h.emitted other
    · exact grows
  · rw [emittedLog_withEmitted]
    split
    · obtain ⟨ended, given, reached⟩ := h.emittedLogs key
      obtain ⟨more, next⟩ := Log.Reachable.changeRows cfg.emittedFormat reached change
      exact ⟨Log.changeRows_ended _ _ ended _, _, next⟩
    · exact h.emittedLogs other

/-- The run reads a notices log, and tells the driver of the outcomes it knows: a call the driver's
description takes. -/
theorem Components.readNotices {cfg : PipelineConfig} {s : PipelineState} (h : Components cfg s) (key : Key) :
    Components cfg (s.readNotices cfg key) :=
  ⟨h.queue, .decided _ _ h.driver, h.graph, h.notices, h.emitted, h.noticesLogs, h.emittedLogs⟩

/-- The run places the notices it holds for a key: rows the notices reach. -/
theorem Components.place {cfg : PipelineConfig} {s : PipelineState} (h : Components cfg s) (key : Key) {fails : Bool} :
    Components cfg (s.place cfg key fails) := by
  rcases place_cases cfg s key fails with ⟨_, is⟩ | ⟨_, is⟩ <;> rw [is]
  · refine Components.readNotices ?_ key
    exact h.same rfl rfl rfl rfl rfl rfl
  · refine Components.readNotices ?_ key
    exact (h.withNotices key _ (placeAll_grows _ _ _ _ _)
      (placeAll_reaches _ _ _ _ _ (h.notices key) (noticeLife_side s cfg key))).same rfl rfl rfl rfl rfl rfl

/-- A notice of flow code changes `notes` and, unless the run holds it, the notices log of its
key by `Notices.notify`; then the run reads the key's log (`readNotices`); nothing else. -/
theorem notify_cases (cfg : PipelineConfig) (s : PipelineState) (key : Key) (id : NoticeId) (text : String) :
    s.notify cfg key id text = ({ s with notes := (s.notify cfg key id text).notes }).readNotices cfg key
    ∨ s.notify cfg key id text
      = ({ s.withNotices cfg key (fun log =>
            (Notices.notify (s.noticeLife cfg key) id text (cfg.maxNotices key) (cfg.maxLength key) log).1) with
          notes := (s.notify cfg key id text).notes }).readNotices cfg key := by
  unfold PipelineState.notify
  split
  · exact .inl rfl
  · exact .inr rfl

theorem notify_queue (cfg : PipelineConfig) (s : PipelineState) (key : Key) (id : NoticeId) (text : String) :
    (s.notify cfg key id text).queue = s.queue := by
  rcases notify_cases cfg s key id text with is | is <;> rw [is] <;> rfl

/-- A notice of flow code: held, or rows the notices reach. -/
theorem Components.notify {cfg : PipelineConfig} {s : PipelineState} (h : Components cfg s) (key : Key)
    (id : NoticeId) (text : String) : Components cfg (s.notify cfg key id text) := by
  unfold PipelineState.notify
  refine Components.readNotices ?_ key
  split
  · exact h.same rfl rfl rfl rfl rfl rfl
  · exact (h.withNotices key _ (Notices.notify_grows _ _ _ _ _)
      (.notify _ _ _ _ _ _ (h.notices key) (noticeLife_side s cfg key))).same rfl rfl rfl rfl rfl rfl

theorem Components.withPolled {cfg : PipelineConfig} {s : PipelineState} (h : Components cfg s) (key : Key)
    (count : Nat) : Components cfg (s.withPolled key count) :=
  h.same rfl rfl rfl rfl rfl rfl

theorem Components.finishLife {cfg : PipelineConfig} {s : PipelineState} (h : Components cfg s) (key : Key) :
    Components cfg (s.finishLife cfg key) := by
  refine h.withEmitted key _ (finishLife_grows s key) ?_
  split
  · exact .finish (h.emitted _)
  · exact h.emitted _

/-- The in-flight markers, the journal and the attempts whose row could not be written are no
part of the descriptions a run joins. -/
theorem Components.mark {cfg : PipelineConfig} {s : PipelineState} (h : Components cfg s) (key : Key) (rows : Nat) :
    Components cfg (s.mark key rows) :=
  h.same rfl rfl rfl rfl rfl rfl

theorem Components.unmark {cfg : PipelineConfig} {s : PipelineState} (h : Components cfg s) (key : Key) :
    Components cfg (s.unmark key) :=
  h.same rfl rfl rfl rfl rfl rfl

theorem Components.unmarkEnded {cfg : PipelineConfig} {s : PipelineState} (h : Components cfg s) (key : Key) :
    Components cfg (s.unmarkEnded key) :=
  h.same rfl rfl rfl rfl rfl rfl

theorem Components.unmarkDeferred {cfg : PipelineConfig} {s : PipelineState} (h : Components cfg s) (key : Key) :
    Components cfg (s.unmarkDeferred key) :=
  h.same rfl rfl rfl rfl rfl rfl

theorem Components.record {cfg : PipelineConfig} {s : PipelineState} (h : Components cfg s) (row : JournalRow)
    (written : Nat) : Components cfg (s.record cfg row written) :=
  h.same rfl rfl rfl rfl rfl rfl

/-- The run wakes a queued task whose answer its notices log holds: the queue takes the answer
(`woken`). -/
theorem Components.wakeAnswered {cfg : PipelineConfig} {s : PipelineState} (h : Components cfg s) (key : Key)
    (number : Nat) : Components cfg (s.wakeAnswered cfg key number) := by
  unfold PipelineState.wakeAnswered
  split
  · exact ⟨.woken _ _ _ h.queue, h.driver, h.graph, h.notices, h.emitted, h.noticesLogs, h.emittedLogs⟩
  · exact h

/-- The wake of a waiting task changes nothing but the queue. -/
theorem wakeAnswered_shape (s : PipelineState) (cfg : PipelineConfig) (key : Key) (number : Nat) :
    s.wakeAnswered cfg key number = { s with queue := (s.wakeAnswered cfg key number).queue } := by
  unfold PipelineState.wakeAnswered
  split <;> rfl

/-- The send of an answer changes the notices log of its key, and the queue only by the wake of
the task that waits for the answer. -/
theorem sendAnswer_shape (s : PipelineState) (cfg : PipelineConfig) (key : Key) (number : Nat) (text : String) :
    s.sendAnswer cfg key number text
      = { s.withNotices cfg key (fun log =>
            (Notices.sendAnswer (s.questionLife cfg key) number text (!s.questionLive cfg key number) log).1) with
          queue := (s.sendAnswer cfg key number text).queue } :=
  wakeAnswered_shape _ cfg key number

theorem noticesOf_sendAnswer (s : PipelineState) (cfg : PipelineConfig) (key other : Key) (number : Nat) (text : String) :
    (s.sendAnswer cfg key number text).noticesOf cfg other
      = (s.withNotices cfg key (fun log =>
          (Notices.sendAnswer (s.questionLife cfg key) number text (!s.questionLive cfg key number) log).1)).noticesOf
          cfg other := by
  rw [sendAnswer_shape]
  rfl

/-- The run handles an event of the queue. -/
theorem Components.handle {cfg : PipelineConfig} {s : PipelineState} (h : Components cfg s) (env : PipelineEnv)
    (event : QueueEvent) : Components cfg (handle cfg env s event) := by
  cases event with
  | queued task => exact h.withNotices _ _ Notices.reopen_grows (.reopen _ (h.notices _))
  | duplicateKeyRefused => exact h
  | start task attempt running slots =>
    simp only [PipelineState.handle]
    split
    · split
      · exact (h.withEmitted task.key _ (Emitted.begin_prefix _ _) (.begin _ _ (h.emitted _))).place _
      · exact h.place _
    · refine (Components.mark ?_ _ _).place _
      split
      · exact ((h.withEmitted task.key _ (beginRows_prefix _ task _)
          (beginRows_reachable (h.emitted _) _ task _ rfl)).withPolled task.key 0).same rfl rfl rfl rfl rfl rfl
      · exact h
  | retry => exact h
  | throttle => exact h
  | deferred task cause =>
    have finished := h.finishLife task.key
    exact ((finished.withNotices _ _ Notices.close_grows (.close _ (finished.notices _))).unmarkDeferred _).place _
  | result result attempt => exact h.same rfl rfl rfl rfl rfl rfl
  | ended result attempt =>
    have finished := h.finishLife result.task.key
    exact ((finished.withNotices _ _ Notices.close_grows (.close _ (finished.notices _))).unmarkEnded _).place _
  | finished result => exact ⟨h.queue, h.driver.followUp _, h.graph, h.notices, h.emitted, h.noticesLogs, h.emittedLogs⟩
  | asked task number => exact h.wakeAnswered task.key number
  | continued => exact h

theorem Components.handleAll {cfg : PipelineConfig} (env : PipelineEnv) :
    ∀ (events : List QueueEvent) (s : PipelineState), Components cfg s →
      Components cfg (events.foldl (PipelineState.handle cfg env) s) := by
  intro events
  induction events with
  | nil => intro s h; exact h
  | cons event rest ih => intro s h; exact ih _ (h.handle env event)

/-- A call of the queue that the queue's description takes. -/
theorem Components.withQueue {cfg : PipelineConfig} {s : PipelineState} (h : Components cfg s) (env : PipelineEnv)
    {queue : QueueState} (reached : Contraagent.Reachable cfg.queue queue) : Components cfg (s.withQueue cfg env queue) :=
  Components.handleAll env _ _ ⟨reached, h.driver, h.graph, h.notices, h.emitted, h.noticesLogs, h.emittedLogs⟩

theorem Components.tellCancel {cfg : PipelineConfig} {s : PipelineState} (h : Components cfg s) (env : PipelineEnv)
    (key : Key) : Components cfg (s.tellCancel cfg env key) := by
  unfold PipelineState.tellCancel
  dsimp only
  have cancelled := h.withQueue env (Contraagent.Reachable.cancelled (s.queueEnv cfg env) s.queue key h.queue)
  split
  · refine Components.readNotices ?_ key
    exact cancelled.withNotices _ _ Notices.close_grows (.close _ (cancelled.notices _))
  · exact cancelled

theorem Components.cancelTask {cfg : PipelineConfig} {s : PipelineState} (h : Components cfg s) (env : PipelineEnv)
    (key : Key) (reason : String) : Components cfg (s.cancelTask cfg env key reason cause).1 :=
  cancelTask_induct (Components cfg ·) h fun c => (h.same (t := { s with cancels := c }) rfl rfl rfl rfl rfl rfl).tellCancel env key

theorem Components.cancelOne {cfg : PipelineConfig} {s : PipelineState} (h : Components cfg s) (env : PipelineEnv)
    (key : Key) : Components cfg (s.cancelOne cfg env key) :=
  h.cancelTask env key unawaitedReason

theorem Components.cancelEach {cfg : PipelineConfig} (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), Components cfg s →
      Components cfg (keys.foldl (PipelineState.cancelOne cfg env) s) := by
  intro keys
  induction keys with
  | nil => intro s h; exact h
  | cons key rest ih => intro s h; exact ih _ (h.cancelOne env key)

/-- A call of the driver that the driver's description takes, with what the run gives the
queue of it. -/
theorem Components.drive {cfg : PipelineConfig} {s : PipelineState} (h : Components cfg s) (env : PipelineEnv)
    {driver : FlowDriverState} (reached : FlowDriverState.Reachable s.replay driver) (made : List Task) :
    Components cfg (s.drive cfg env driver made) := by
  unfold PipelineState.drive
  dsimp only
  have moved : Components cfg (s.withDriver cfg env driver) :=
    ⟨h.queue, reached, h.graph, h.notices, h.emitted, h.noticesLogs, h.emittedLogs⟩
  exact Components.cancelEach env _ _ (moved.withQueue env (Contraagent.Reachable.extended _ _ _ moved.queue))

/-- A task call: the graph takes the call, and the driver and the queue what the graph holds
for it. -/
theorem Components.taskCall {cfg : PipelineConfig} {s : PipelineState} (h : Components cfg s) (env : PipelineEnv)
    (call : Option FlowCallPath) (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key) (params : String) :
    Components cfg (s.taskCall cfg env call decl unit asked after params) := by
  have graphed : Components cfg { s with graph := (s.graphCall call decl unit asked after params).1 } :=
    ⟨h.queue, h.driver, .called _ _ _ _ _ _ _ h.graph, h.notices, h.emitted, h.noticesLogs, h.emittedLogs⟩
  unfold PipelineState.taskCall
  split
  · exact graphed
  · exact (show Components cfg { s with graph := (s.graphCall call decl unit asked after params).1, made := env.task :: s.made } from
      ⟨h.queue, h.driver, .called _ _ _ _ _ _ _ h.graph, h.notices, h.emitted, h.noticesLogs, h.emittedLogs⟩).drive env
      (h.driver.add _ _ _) _

/-- The emit of a row under the cap of the key's kind is one the emitted rows reach under that
cap. -/
theorem emit_capped (cap : Option Nat) (attempt : Nat) (session : String) (log : List EmittedRow) :
    (Emitted.emit cap attempt session log).1
      = (Emitted.emit ((Emitted.currentLife log).bind fun _ => cap) attempt session log).1 := by
  unfold Emitted.emit
  cases Emitted.currentLife log <;> rfl

/-- A question under the cap of the key's kind is one the emitted rows reach under that cap. -/
theorem ask_capped (cap : Option Nat) (attempt : Nat) (session : String) (same : Nat → Bool) (log : List EmittedRow) :
    (Emitted.ask cap attempt session same log).1
      = (Emitted.ask ((Emitted.currentLife log).bind fun _ => cap) attempt session same log).1 := by
  unfold Emitted.ask
  cases Emitted.currentLife log <;> rfl

/-- The run sends an answer: a change of one key's notices log the notices reach, then the wake
of the task that waits for it, which the queue takes. -/
theorem Components.sendAnswer {cfg : PipelineConfig} {s : PipelineState} (h : Components cfg s) (key : Key)
    (number : Nat) (text : String) : Components cfg (s.sendAnswer cfg key number text) :=
  (h.withNotices _ _ (Notices.sendAnswer_grows _ _ _ _) (.sendAnswer _ _ _ _ _ (h.notices key))).wakeAnswered key number

/-- A driver the driver's description reaches, with nothing else changed. -/
theorem Components.withDriverOnly {cfg : PipelineConfig} {s : PipelineState} (h : Components cfg s)
    {driver : FlowDriverState} (reached : FlowDriverState.Reachable s.replay driver) :
    Components cfg { s with driver := driver } :=
  ⟨h.queue, reached, h.graph, h.notices, h.emitted, h.noticesLogs, h.emittedLogs⟩

theorem Components.closeEach {cfg : PipelineConfig} (lost : List Key) :
    ∀ (qs : List (Key × Nat)) (s : PipelineState), Components cfg s →
      Components cfg (qs.foldl (PipelineState.closeOne cfg lost) s) := by
  intro qs
  induction qs with
  | nil => intro s h; exact h
  | cons q rest ih =>
    intro s h
    refine ih _ ?_
    unfold PipelineState.closeOne
    split
    · exact h
    · exact (h.withDriverOnly (h.driver.answer q.1 q.2)).sendAnswer _ _ _

theorem Components.pollAsk {cfg : PipelineConfig} {s : PipelineState} (h : Components cfg s) (key : Key)
    (written : Bool) : Components cfg (s.pollAsk cfg key written) := by
  unfold PipelineState.pollAsk
  split
  · exact h
  · split
    · split
      · exact (h.withDriverOnly (h.driver.asked key)).sendAnswer _ _ _
      · exact h.withDriverOnly (h.driver.asked key)
    · exact h

theorem Components.answer {cfg : PipelineConfig} {s : PipelineState} (h : Components cfg s) (key : Key)
    (number : Nat) (text : String) : Components cfg (s.answer cfg key number text) := by
  unfold PipelineState.answer
  split
  · exact (h.withDriverOnly (h.driver.answer key number)).sendAnswer _ _ _
  · exact h

theorem Components.closeAsked {cfg : PipelineConfig} {s : PipelineState} (h : Components cfg s) (env : PipelineEnv) (ready : Bool)
    (now : Time) (lost : List Key) : Components cfg (s.closeAsked cfg env ready now lost) := by
  unfold PipelineState.closeAsked
  split
  · exact Components.closeEach _ _ _ h
  · exact h

/-! ## What the steps about questions change -/

/-- Whether the driver `d` is `s` with nothing changed but what it holds of the questions: the
questions it took, those answered, and the items it keeps for flow code, a question it took among
them. -/
def FlowDriverState.AsksKept (s d : FlowDriverState) : Prop :=
  d = { s with asksTaken := d.asksTaken, answered := d.answered, kept := d.kept }

/-- A question the poll finds changes nothing of the driver but what it holds of the questions. -/
theorem FlowDriverState.asked_kept (s : FlowDriverState) (key : Key) : FlowDriverState.AsksKept s (s.asked key).1 := by
  unfold FlowDriverState.AsksKept FlowDriverState.asked FlowDriverState.keep
  split
  · rfl
  · rfl

/-- What changes of the questions only, the items kept as they were. -/
theorem FlowDriverState.AsksOnly.kept {s t : FlowDriverState} (only : FlowDriverState.AsksOnly s t) :
    FlowDriverState.AsksKept s t := by
  unfold FlowDriverState.AsksKept
  rw [only]

/-- `t` is `s` with nothing changed but what the driver holds of the questions (the questions
it took, those answered, and the items it keeps for flow code), the notices logs, and whether the
answers the queued tasks wait for came (`wake`): what the poll of a question, an answer of flow
code and the close of the asked questions change. The queue keeps its running tasks, its events,
its keys done and in flight, the ids it knows and the results that wait, and of each queued task
all but whether its answer came. -/
structure AsksStep (s t : PipelineState) : Prop where
  shape : t = { s with
    driver := { s.driver with asksTaken := t.driver.asksTaken, answered := t.driver.answered, kept := t.driver.kept }
    notices := t.notices
    queue := { s.queue with queued := t.queue.queued } }
  woken : Woken s.queue t.queue
  keeps : FlowDriverState.Keeps s.driver t.driver

theorem AsksStep.refl (s : PipelineState) : AsksStep s s := ⟨rfl, .refl, .refl _⟩

theorem AsksStep.trans {s t u : PipelineState} (first : AsksStep s t) (second : AsksStep t u) : AsksStep s u := by
  refine ⟨?_, first.woken.trans second.woken, first.keeps.trans second.keeps⟩
  rw [second.shape, first.shape]

theorem AsksStep.driver {s t : PipelineState} (step : AsksStep s t) : FlowDriverState.AsksKept s.driver t.driver := by
  rw [step.shape]; rfl

theorem asksStep_of {s : PipelineState} {d : FlowDriverState} (only : FlowDriverState.AsksKept s.driver d)
    (keeps : FlowDriverState.Keeps s.driver d) (n : List (Key × Log)) : AsksStep s { s with driver := d, notices := n } := by
  refine ⟨?_, .refl, keeps⟩
  show _ = { s with driver := _, notices := n, queue := { s.queue with queued := s.queue.queued } }
  rw [only]

theorem wakeAnswered_step (cfg : PipelineConfig) (s : PipelineState) (key : Key) (number : Nat) :
    AsksStep s (s.wakeAnswered cfg key number) := by
  unfold PipelineState.wakeAnswered
  split
  · exact ⟨rfl, .one _ _ _, .refl _⟩
  · exact AsksStep.refl s

/-- The send of an answer changes the notices log and wakes the task that waits for it. -/
theorem sendAnswer_step (cfg : PipelineConfig) (s : PipelineState) (key : Key) (number : Nat) (text : String) :
    AsksStep s (s.sendAnswer cfg key number text) :=
  (asksStep_of (d := s.driver) rfl (.refl _) _).trans (wakeAnswered_step cfg _ key number)

theorem pollAsk_step (cfg : PipelineConfig) (s : PipelineState) (key : Key) (written : Bool) :
    AsksStep s (s.pollAsk cfg key written) := by
  unfold PipelineState.pollAsk
  split
  · exact AsksStep.refl s
  · split
    · split
      · exact (asksStep_of (FlowDriverState.asked_kept _ key) (FlowDriverState.asked_keeps _ key) s.notices).trans (sendAnswer_step _ _ _ _ _)
      · exact asksStep_of (FlowDriverState.asked_kept _ key) (FlowDriverState.asked_keeps _ key) s.notices
    · exact AsksStep.refl s

theorem answer_step (cfg : PipelineConfig) (s : PipelineState) (key : Key) (number : Nat) (text : String) :
    AsksStep s (s.answer cfg key number text) := by
  unfold PipelineState.answer
  split
  · exact (asksStep_of (FlowDriverState.AsksOnly.kept (FlowDriverState.answer_only _ key number)) (FlowDriverState.AsksOnly.quiet (FlowDriverState.answer_only _ key number)).toKeeps s.notices).trans (sendAnswer_step _ _ _ _ _)
  · exact AsksStep.refl s

/-- The run answers a waiting task's question with no value, or nothing changes. -/
theorem closeOne_step (cfg : PipelineConfig) (lost : List Key) (s : PipelineState) (q : Key × Nat) :
    AsksStep s (PipelineState.closeOne cfg lost s q) := by
  unfold PipelineState.closeOne
  split
  · exact AsksStep.refl s
  · exact (asksStep_of (FlowDriverState.AsksOnly.kept (FlowDriverState.answer_only _ q.1 q.2)) (FlowDriverState.AsksOnly.quiet (FlowDriverState.answer_only _ q.1 q.2)).toKeeps s.notices).trans (sendAnswer_step _ _ _ _ _)

theorem closeEach_step (cfg : PipelineConfig) (lost : List Key) :
    ∀ (qs : List (Key × Nat)) (s : PipelineState), AsksStep s (qs.foldl (PipelineState.closeOne cfg lost) s) := by
  intro qs
  induction qs with
  | nil => intro s; exact AsksStep.refl s
  | cons q rest ih => intro s; exact (closeOne_step cfg lost s q).trans (ih _)

theorem closeAsked_step (cfg : PipelineConfig) (s : PipelineState) (env : PipelineEnv) (ready : Bool) (now : Time) (lost : List Key) :
    AsksStep s (s.closeAsked cfg env ready now lost) := by
  unfold PipelineState.closeAsked
  split
  · exact closeEach_step cfg lost _ _
  · exact AsksStep.refl s

/-- A property that a change of the driver in what it holds of the questions keeps, that the
append of an answer to a notices log keeps, and that the wake of the task that waits for the
answer keeps, holds after the poll of a question, an answer of flow code and the close of the
asked questions. -/
structure AsksKeep (cfg : PipelineConfig) (P : PipelineState → Prop) : Prop where
  driver : ∀ s d, FlowDriverState.AsksKept s.driver d → P s → P { s with driver := d }
  notices : ∀ s key number text, s.LogsEnded → P s → P (s.withNotices cfg key fun log =>
    (Notices.sendAnswer (s.questionLife cfg key) number text (!s.questionLive cfg key number) log).1)
  wake : ∀ s key number, P s → P (s.wakeAnswered cfg key number)

theorem AsksKeep.send {cfg : PipelineConfig} {P : PipelineState → Prop} (keeps : AsksKeep cfg P) {s : PipelineState}
    (ended : s.LogsEnded) (h : P s) (key : Key) (number : Nat) (text : String) : P (s.sendAnswer cfg key number text) :=
  keeps.wake _ key number (keeps.notices _ key number text ended h)

/-- A property that holds of `s` and of `{ s with queue := wake s.queue key number }` whenever it
holds of `s` is kept by the wake of the task that waits for an answer. -/
theorem wakeAnswered_of {cfg : PipelineConfig} {P : PipelineState → Prop}
    (woken : ∀ s key number, P s → P { s with queue := wake s.queue key number }) :
    ∀ s key number, P s → P (s.wakeAnswered cfg key number) := by
  intro s key number h
  unfold PipelineState.wakeAnswered
  split
  · exact woken s key number h
  · exact h

theorem AsksKeep.pollAsk {cfg : PipelineConfig} {P : PipelineState → Prop} (keeps : AsksKeep cfg P) {s : PipelineState}
    (ended : s.LogsEnded) (h : P s) (key : Key) (written : Bool) : P (s.pollAsk cfg key written) := by
  unfold PipelineState.pollAsk
  split
  · exact h
  · split
    · split
      · exact keeps.send (s := { s with driver := (s.driver.asked key).1 }) (ended.same rfl rfl)
          (keeps.driver _ _ (FlowDriverState.asked_kept _ key) h) _ _ _
      · exact keeps.driver _ _ (FlowDriverState.asked_kept _ key) h
    · exact h

theorem AsksKeep.answer {cfg : PipelineConfig} {P : PipelineState → Prop} (keeps : AsksKeep cfg P) {s : PipelineState}
    (ended : s.LogsEnded) (h : P s) (key : Key) (number : Nat) (text : String) : P (s.answer cfg key number text) := by
  unfold PipelineState.answer
  split
  · exact keeps.send (s := { s with driver := (s.driver.answer key number).1 }) (ended.same rfl rfl)
      (keeps.driver _ _ (FlowDriverState.AsksOnly.kept (FlowDriverState.answer_only _ key number)) h) _ _ _
  · exact h

theorem AsksKeep.closeEach {cfg : PipelineConfig} {P : PipelineState → Prop} (keeps : AsksKeep cfg P)
    (lost : List Key) :
    ∀ (qs : List (Key × Nat)) (s : PipelineState), s.LogsEnded → P s →
      P (qs.foldl (PipelineState.closeOne cfg lost) s) := by
  intro qs
  induction qs with
  | nil => intro s _ h; exact h
  | cons q rest ih =>
    intro s ended h
    rw [List.foldl_cons]
    refine ih _ ?_ ?_
    · unfold PipelineState.closeOne
      split
      · exact ended
      · exact (ended.same (t := { s with driver := (s.driver.answer q.1 q.2).1 }) rfl rfl).sendAnswer cfg q.1 q.2 _
    · unfold PipelineState.closeOne
      split
      · exact h
      · exact keeps.send (s := { s with driver := (s.driver.answer q.1 q.2).1 }) (ended.same rfl rfl)
          (keeps.driver _ _ (FlowDriverState.AsksOnly.kept (FlowDriverState.answer_only _ q.1 q.2)) h) _ _ _

theorem AsksKeep.closeAsked {cfg : PipelineConfig} {P : PipelineState → Prop} (keeps : AsksKeep cfg P)
    {s : PipelineState} (ended : s.LogsEnded) (h : P s) (env : PipelineEnv) (ready : Bool) (now : Time) (lost : List Key) :
    P (s.closeAsked cfg env ready now lost) := by
  unfold PipelineState.closeAsked
  split
  · exact keeps.closeEach lost _ _ ended h
  · exact h

theorem ask_reaches {log : List NoticeRow} (h : Notices.Reachable log) (session : String) :
    Notices.Reachable (Notices.ask session log).1 := by
  unfold Notices.ask
  split
  · exact h
  · exact .take _ _ _ h

/-- The row a resume reads of a cut append is the row of an append of `cuts`, every byte of
which reached the disk. -/
theorem cutRow_of {Row : Type} {format : RowFormat Row} {cuts : List (Key × Row × Nat)} {key : Key} {row : Row}
    (is : cutRow format cuts key = [row]) :
    ∃ written, (key, row, written) ∈ cuts ∧ (format.render row).length ≤ written := by
  unfold cutRow at is
  split at is
  · rename_i cut found
    split at is
    · rename_i whole
      cases is
      have its : cut.1 = key := by simpa using List.find?_some found
      refine ⟨cut.2.2, ?_, whole⟩
      have held := List.mem_of_find?_eq_some found
      rw [← its]
      exact held
    · cases is
  · cases is

theorem cutRow_cases {Row : Type} (format : RowFormat Row) (cuts : List (Key × Row × Nat)) (key : Key) :
    cutRow format cuts key = [] ∨ ∃ row, cutRow format cuts key = [row] := by
  unfold cutRow
  split
  · split
    · exact .inr ⟨_, rfl⟩
    · exact .inl rfl
  · exact .inl rfl

/-- The log of a key after cut appends is one that appends reached, when the log was. -/
theorem cutLogs_reachable {Row : Type} (format : RowFormat Row) (cuts : List (Key × Row × Nat))
    (logs : List (Key × Log)) (nodup : (cuts.map (·.1)).Nodup) (key : Key) {given : List Row}
    (reached : Log.Reachable (logOf logs key) (given.map format.render)) :
    ∃ more : List Row, Log.Reachable (logOf (cutLogs format logs cuts) key) ((given ++ more).map format.render) := by
  rw [logOf_cutLogs format cuts logs nodup key]
  split
  · rename_i cut _
    refine ⟨[cut.2.1], ?_⟩
    rw [List.map_append]
    exact reached.append _ _ (format.plain_each [cut.2.1])
  · exact ⟨[], by simpa using reached⟩

/-- A resume begins a queue, a driver and a graph anew; it closes each notices log, once it
ended the line that the cut appends left, and of each emitted rows log it ends that line. A row
of a cut append that the resume reads is one a change the run makes appends. -/
theorem Components.resume {cfg : PipelineConfig} {s : PipelineState} (h : Components cfg s) (env : PipelineEnv)
    (appending : Option TaskResult) (cut : s.CutWrites cfg env appending) {taken : Bool} :
    Components cfg (s.resume cfg env appending taken) := by
  obtain ⟨noticesOnce, emittedOnce, noticesValid, emittedValid, _⟩ := cut
  refine ⟨.start, .start, .empty, fun key => ?_, fun key => ?_, fun key => ?_, fun key => ?_⟩
  · have before : Notices.Reachable (s.noticesOf cfg key ++ cutRow cfg.noticeFormat env.noticesCut key) := by
      rcases cutRow_cases cfg.noticeFormat env.noticesCut key with none | ⟨row, one⟩
      · rw [none, List.append_nil]; exact h.notices key
      · rw [one]
        obtain ⟨written, held, whole⟩ := cutRow_of one
        rcases (noticesValid key row written held whole).1 with ⟨_, _, session, point, is⟩ | ⟨sender, text, _, _, is⟩
          | ⟨l, id, text, _, _, side, is⟩ | is | is | ⟨life, question, text, ended, is⟩ | ⟨_, _, session, life, question, is⟩
        · rw [is]; exact .take _ _ _ (h.notices key)
        · rw [is]; exact .send _ _ _ _ _ (h.notices key)
        · rw [is]; exact .notify _ _ _ _ _ _ (h.notices key) side
        · rw [is]; exact .close _ (h.notices key)
        · rw [is]; exact .reopen _ (h.notices key)
        · rw [is]; exact .sendAnswer _ _ _ _ _ (h.notices key)
        · rw [is]; exact .handAnswer _ _ _ _ (h.notices key)
    rcases resume_noticesOf cfg env appending s key (h.noticesLogs key).1 noticesOnce with closed | ⟨none, _⟩
    · rw [closed]; exact .close _ before
    · rw [none]; exact .empty
  · rw [resume_emittedOf cfg env appending s key (h.emittedLogs key).1 emittedOnce]
    have cutReached : Emitted.Reachable (fun _ => cfg.maxEmitted key)
        (s.emittedOf cfg key ++ cutRow cfg.emittedFormat env.emittedCut key) := by
      rcases cutRow_cases cfg.emittedFormat env.emittedCut key with none | ⟨row, one⟩
      · rw [none, List.append_nil]; exact h.emitted key
      · rw [one]
        obtain ⟨written, held, whole⟩ := cutRow_of one
        rcases emittedValid key row written held whole with ⟨_, is⟩ | ⟨_, _, attempt, session, is⟩ | ⟨_, is⟩
          | ⟨_, _, attempt, session, same, is⟩
        · obtain ⟨_, _, is⟩ := is; rw [is]; exact .begin _ _ (h.emitted key)
        · rw [is, emit_capped]; exact .emit attempt session (h.emitted key)
        · rw [is]; exact .finish (h.emitted key)
        · rw [is, ask_capped]; exact .ask attempt session same (h.emitted key)
    split
    · exact .finish cutReached
    · exact cutReached
  · refine ⟨(resume_logsEnded cfg env appending s).1 key, ?_⟩
    show ∃ given : List NoticeRow, Log.Reachable (logOf ((cutLogs cfg.noticeFormat s.notices env.noticesCut).map
      fun entry => (entry.1, entry.2.endLine.changeRows cfg.noticeFormat Notices.close)) key) _
    rw [logOf_map _ (fun log => log.endLine.changeRows cfg.noticeFormat Notices.close)]
    cases found : (cutLogs cfg.noticeFormat s.notices env.noticesCut).lookup key with
    | none => exact ⟨[], .start⟩
    | some cutLog =>
      have is : cutLog = logOf (cutLogs cfg.noticeFormat s.notices env.noticesCut) key := by
        unfold logOf; rw [found]; rfl
      obtain ⟨given, reached⟩ := (h.noticesLogs key).2
      obtain ⟨more, cutReached⟩ := cutLogs_reachable cfg.noticeFormat env.noticesCut s.notices noticesOnce key reached
      rw [← is] at cutReached
      obtain ⟨closing, closed⟩ := Log.Reachable.changeRows cfg.noticeFormat cutReached.ended Notices.close
      exact ⟨_, closed⟩
  · refine ⟨(resume_logsEnded cfg env appending s).2 key, ?_⟩
    show ∃ given : List EmittedRow, Log.Reachable (logOf ((cutLogs cfg.emittedFormat s.emitted env.emittedCut).map
      fun entry => (entry.1, resumedLog cfg ((s.cutsOf cfg env appending taken).any (·.task.key == entry.1)) entry.2)) key) _
    rw [logOf_mapKey _ (fun k log => resumedLog cfg ((s.cutsOf cfg env appending taken).any (·.task.key == k)) log)]
    cases found : (cutLogs cfg.emittedFormat s.emitted env.emittedCut).lookup key with
    | none => exact ⟨[], .start⟩
    | some cutLog =>
      have is : cutLog = logOf (cutLogs cfg.emittedFormat s.emitted env.emittedCut) key := by
        unfold logOf; rw [found]; rfl
      obtain ⟨given, reached⟩ := (h.emittedLogs key).2
      obtain ⟨more, cutReached⟩ := cutLogs_reachable cfg.emittedFormat env.emittedCut s.emitted emittedOnce key reached
      rw [← is] at cutReached
      dsimp only
      unfold resumedLog
      split
      · obtain ⟨_, closed⟩ := Log.Reachable.changeRows cfg.emittedFormat cutReached.ended Emitted.finish
        exact ⟨_, closed⟩
      · exact ⟨_, cutReached.ended⟩

/-- Every state a run reaches is made of states its parts reach. -/
theorem Reachable.components {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) : Components cfg s := by
  induction h with
  | start =>
    exact ⟨.start, .start, .empty, fun _ => .empty, fun _ => .now, fun _ => ⟨rfl, [], .start⟩,
      fun _ => ⟨rfl, [], .start⟩⟩
  | called env call decl unit asked after params _ _ _ _ ih => exact ih.taskCall env call decl unit asked after params
  | refused env call decl unit asked after params _ _ _ ih => exact ih.taskCall env call decl unit asked after params
  | createTop env _ ih => exact ih.drive env ih.driver.createTop _
  | create env up _ held ih => exact ih.drive env (ih.driver.create up held) _
  | wait env call key _ _ ih => exact ih.drive env (ih.driver.wait call key) _
  | give env _ ih => exact ih.drive env ih.driver.give _
  | cancelled env call _ ih => exact ih.drive env (ih.driver.cancelled call) _
  | ended env call how _ ih => exact ih.drive env (ih.driver.ended call how) _
  | closeStuck env ready _ ih => exact ih.drive env (ih.driver.closeStuck ready) _
  | attach env _ ih => exact ih.drive env ih.driver.attach _
  | endStuck env ready _ ih => exact ih.drive env (ih.driver.endStuck ready) _
  | cancelRest env _ ih => exact ih.drive env ih.driver.cancelRest _
  | closeRest env _ ih => exact ih.drive env ih.driver.closeRest _
  | read env call key _ _ ih => exact ih.drive env (ih.driver.read call key) _
  | nextItem env call id _ ih => exact ih.drive env (ih.driver.nextItem call id) _
  | arrivals env call sources _ _ ih => exact ih.drive env (ih.driver.arrivals call _ _ sources) _
  | addSource env id source _ _ ih => exact ih.drive env (ih.driver.addSource id source) _
  | nextArrival env call id _ ih => exact ih.drive env (ih.driver.nextArrival _ call id) _
  | closeArrivals env id _ ih => exact ih.drive env (ih.driver.closeArrivals id) _
  | started env key _ _ ih => exact ih.drive env (ih.driver.started key) _
  | @deadline _ _ s env call seconds inside _ ih =>
    rcases deadline_cases cfg env s call seconds inside with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih
    · exact ih.drive env (ih.driver.deadline call time fresh) _
  | clock env _ ih => exact ih.drive env (ih.driver.tick env.now) _
  | dueRecorded env _ ih => exact ih.drive env ih.driver.dueRecorded _
  | pass env _ ih => exact ih.withQueue env (.passed _ _ _ ih.queue)
  | done env id outcome waitS _ _ _ _ _ _ _ ih => exact ih.withQueue env (.ended _ _ _ _ _ _ ih.queue)
  | giveUp env _ ih => exact ih.withQueue env (.gaveUp _ _ ih.queue)
  | take key session point _ _ _ ih =>
    exact ih.withNotices _ _ (Notices.take_grows session point) (.take _ _ _ (ih.notices key))
  | ask key session _ _ _ ih => exact ih.withNotices _ _ (Notices.ask_grows session) (ask_reaches (ih.notices key) session)
  | emit key attempt session _ _ _ ih =>
    refine ih.withEmitted _ _ (Emitted.emit_prefix _ attempt session) ?_
    rw [emit_capped]
    exact .emit attempt session (ih.emitted key)
  | poll key _ _ _ ih =>
    unfold PipelineState.poll
    split
    · exact ih
    · split
      · exact ⟨ih.queue, ih.driver.emitted key, ih.graph, ih.notices, ih.emitted, ih.noticesLogs, ih.emittedLogs⟩
      · exact ih
  | reserve _ _ _ _ ih => exact ih.same rfl rfl rfl rfl rfl rfl
  | stop _ ih => exact ih.same rfl rfl rfl rfl rfl rfl
  | settle _ _ _ _ ih => exact ih.same rfl rfl rfl rfl rfl rfl
  | personNotice key text _ ih => exact ih.withNotices _ _ (Notices.send_grows _ _ _ _) (.send _ _ _ _ _ (ih.notices key))
  | notify key id text _ ih => exact ih.notify key id text
  | question key attempt session same _ _ _ ih =>
    refine ih.withEmitted _ _ (Emitted.ask_prefix _ attempt session same) ?_
    rw [ask_capped]
    exact .ask attempt session same (ih.emitted key)
  | pollAsk key written _ _ _ ih => exact ih.pollAsk key written
  | handAnswer key session life number _ _ _ ih =>
    exact ih.withNotices _ _ (Notices.handAnswer_grows session life number) (.handAnswer _ _ _ _ (ih.notices key))
  | answer key number text _ ih => exact ih.answer key number text
  | closeAsked env ready now lost _ ih => exact ih.closeAsked env ready now lost
  | awaitOutcome env call i note _ _ _ ih => exact ih.drive env (ih.driver.awaitOutcome call i note.key _) _
  | readNotices key _ ih => exact ih.readNotices key
  | cancelTask env key reason _ _ ih => exact ih.cancelTask env key reason
  | resume env appending _ _ cut ih => exact ih.resume env appending cut

/-- In every state a run reaches, every notices log and every emitted rows log has its last
line ended. -/
theorem Reachable.logsEnded {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) : s.LogsEnded :=
  h.components.ended

end PipelineState

/-- info: 'Contraagent.PipelineState.Reachable.components' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.components

end Contraagent
