import Contraagent.Pipeline.Pipeline.Carry
import Contraagent.Pipeline.Pipeline.Unfinished
import Contraagent.Dispatch.Queue.Pinned

/-!
# A journal row's life began with the row's fingerprint

A task whose fingerprint is complete only as it starts takes its fingerprint at its first start in
an invocation, and a retry starts with that fingerprint (`sweep`, `QueueState.Pinned`). The life of
its emitted rows begins at a start of the task in the invocation, with the fingerprint the task
starts with (`beginLife`), and stays the key's current life while the invocation goes on
(`BegunOk`). So in every state a run reaches, the current life of the key of each queued or running
task, when it began in the invocation, began with the task's fingerprint (`Reachable.entry_fits`),
and so it does in each state inside a step, where the cancels of a call of the driver run
(`Fitting`).

The row of an attempt names that life (`lifeOf`) and records the fingerprint of the attempt's task.
Every row the journal holds is of a task that was queued or running as its result came: the end of
a running task, the cancel of a queued one, the row the run was appending as an invocation ended,
and the row a resume records of the cut attempt of a cancelled task. So the life every row names
began with the fingerprint the row records, and stays so, in every later state of the run, across
invocations (`Invocations.journalLives`): a resume compares the fingerprint of the rows that sessions
of that fingerprint emitted, and a resume that gives a task from its record as cancelled gives the
rows of a life that began with the fingerprint its row records.
-/

namespace Contraagent

variable {cause : CancelCause}

namespace PipelineState

/-! ## The queue keeps the fingerprint of a task's first start -/

theorem _root_.Contraagent.Woken.pinned {q t : QueueState} (h : Woken q t) (pinned : q.Pinned) : t.Pinned := by
  induction h with
  | refl => exact pinned
  | wake key question _ ih => exact ih.holds (QueueState.Holds.wake _ key question)

theorem pinned_withQueue {cfg : PipelineConfig} (env : PipelineEnv) (s : PipelineState) {q : QueueState}
    (h : q.Pinned) : (s.withQueue cfg env q).queue.Pinned :=
  (withQueue_queue cfg env s q).pinned h

theorem pinned_tellCancel {cfg : PipelineConfig} (env : PipelineEnv) {s : PipelineState} (h : s.queue.Pinned)
    (key : Key) : (s.tellCancel cfg env key).queue.Pinned := by
  have moved := pinned_withQueue (cfg := cfg) env s (h.holds (QueueState.Holds.cancel (s.queueEnv cfg env) s.queue key))
  unfold PipelineState.tellCancel
  dsimp only
  split
  · exact moved
  · exact moved

theorem pinned_cancelTask {cfg : PipelineConfig} (env : PipelineEnv) {s : PipelineState} (h : s.queue.Pinned)
    (key : Key) (reason : String) : (s.cancelTask cfg env key reason cause).1.queue.Pinned :=
  cancelTask_induct (·.queue.Pinned) h fun c => pinned_tellCancel (s := { s with cancels := c }) env h key

theorem pinned_cancelEach {cfg : PipelineConfig} (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), s.queue.Pinned →
      (keys.foldl (PipelineState.cancelOne cfg env) s).queue.Pinned := by
  intro keys
  induction keys with
  | nil => intro s h; exact h
  | cons key rest ih => intro s h; exact ih _ (pinned_cancelTask env h key unawaitedReason)

theorem pinned_drive {cfg : PipelineConfig} (env : PipelineEnv) {s : PipelineState} (h : s.queue.Pinned)
    (driver : FlowDriverState) (made : List Task) : (s.drive cfg env driver made).queue.Pinned := by
  unfold PipelineState.drive
  dsimp only
  exact pinned_cancelEach env _ _ (pinned_withQueue env _ (h.holds (QueueState.Holds.extend _ _ _)))

theorem pinned_taskCall {cfg : PipelineConfig} (env : PipelineEnv) {s : PipelineState} (h : s.queue.Pinned)
    (call : Option FlowCallPath) (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key) (params : String) :
    (s.taskCall cfg env call decl unit asked after params).queue.Pinned := by
  unfold taskCall
  split
  · exact h
  · exact pinned_drive (s := { s with graph := (s.graphCall call decl unit asked after params).1, made := env.task :: s.made }) env h _ _

/-- In every state a run reaches, of every queued or running task that started an attempt, every
start the queue's log tells of with its id carries its fingerprint. -/
theorem Reachable.pinned {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) : s.queue.Pinned := by
  induction h with
  | start => exact QueueState.pinned_empty
  | called env call decl unit asked after params _ _ _ _ ih => exact pinned_taskCall env ih call decl unit asked after params
  | refused env call decl unit asked after params _ _ _ ih => exact pinned_taskCall env ih call decl unit asked after params
  | @pass _ _ s env reached ih =>
    exact pinned_withQueue env s (ih.pass (queueEnv_accepted s env) reached.starts
      reached.components.queue.idsOnce cfg.queue env.now)
  | done env _ _ _ _ _ _ _ _ _ _ ih => exact pinned_withQueue env _ (ih.holds (QueueState.Holds.done _ _ _ _ _ _ _))
  | giveUp env _ ih => exact pinned_withQueue env _ (ih.holds (QueueState.Holds.giveUp _ _))
  | take _ _ _ _ _ _ ih => exact ih
  | ask _ _ _ _ _ ih => exact ih
  | emit _ _ _ _ _ _ ih => exact ih
  | @poll _ _ s key _ _ _ ih =>
    have same : (s.poll cfg key).queue = s.queue := by
      unfold PipelineState.poll; split <;> (try split) <;> rfl
    rw [same]; exact ih
  | reserve _ _ _ _ ih => exact ih
  | stop _ ih => exact ih
  | settle _ _ _ _ ih => exact ih
  | personNotice _ _ _ ih => exact ih
  | notify key id text _ ih => rw [notify_queue]; exact ih
  | question _ _ _ _ _ _ _ ih => exact ih
  | @pollAsk _ _ s key written _ _ _ ih => exact (pollAsk_step cfg s key written).woken.pinned ih
  | handAnswer _ _ _ _ _ _ _ ih => exact ih
  | @answer _ _ s key number text _ ih => exact (answer_step cfg s key number text).woken.pinned ih
  | @closeAsked _ _ s env ready now lost _ ih => exact (closeAsked_step cfg s env ready now lost).woken.pinned ih
  | readNotices _ _ ih => exact ih
  | cancelTask env key reason _ _ ih => exact pinned_cancelTask env ih key reason
  | @deadline _ _ s env call seconds inside _ ih =>
    rcases deadline_cases cfg env s call seconds inside with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih
    · exact pinned_drive env ih _ _
  | resume _ _ _ _ _ _ => exact QueueState.pinned_empty
  | _ => rename_i ih; exact pinned_drive _ ih _ _

/-! ## The life that began in the invocation began at a start -/

/-- Of each key whose life of emitted rows began in the current invocation: the queue's log tells of
a start of a task of the key, and the current life of the key's log began with that task's
fingerprint. -/
def BegunOk (cfg : PipelineConfig) (s : PipelineState) : Prop :=
  ∀ key, (s.polled.lookup key).isSome = true → ∃ task attempt running slots life,
    QueueEvent.start task attempt running slots ∈ s.queue.log ∧ task.key = key
      ∧ Emitted.currentLife (s.emittedOf cfg key) = some life
      ∧ Emitted.fingerprintOf life (s.emittedOf cfg key) = some task.fingerprint

theorem BegunOk.same {cfg : PipelineConfig} {s t : PipelineState} (h : BegunOk cfg s) (emitted : t.emitted = s.emitted)
    (polled : ∀ key, (t.polled.lookup key).isSome = true → (s.polled.lookup key).isSome = true)
    (log : ∀ event ∈ s.queue.log, event ∈ t.queue.log) : BegunOk cfg t := by
  intro key noted
  have logs : t.emittedOf cfg key = s.emittedOf cfg key := by unfold emittedOf emittedLog; rw [emitted]
  obtain ⟨task, attempt, running, slots, life, told, its, current, began⟩ := h key (polled key noted)
  exact ⟨task, attempt, running, slots, life, log _ told, its, by rw [logs]; exact current, by rw [logs]; exact began⟩

theorem BegunOk.grow {cfg : PipelineConfig} {s : PipelineState} (h : BegunOk cfg s) (ended : s.LogsEnded) (key : Key)
    (change : List EmittedRow → List EmittedRow) (grows : ∀ log, log <+: change log) (more : List EmittedRow)
    (appends : change (s.emittedOf cfg key) = s.emittedOf cfg key ++ more)
    (unbegun : ∀ l f, EmittedRow.began l f ∉ more) : BegunOk cfg (s.withEmitted cfg key change) := by
  intro other noted
  obtain ⟨task, attempt, running, slots, life, told, its, current, began⟩ := h other noted
  refine ⟨task, attempt, running, slots, life, told, its, ?_⟩
  rw [emittedOf_change ended cfg key other change grows]
  split
  · rename_i isKey
    subst isKey
    rw [appends]
    refine ⟨?_, Emitted.fingerprintOf_kept more began⟩
    unfold Emitted.currentLife at current ⊢
    rw [Emitted.lifeAfter_append, current, lifeAfter_unbegun more unbegun]
  · exact ⟨current, began⟩

theorem BegunOk.emit {cfg : PipelineConfig} {s : PipelineState} (h : BegunOk cfg s) (ended : s.LogsEnded) (key : Key)
    (cap : Option Nat) (attempt : Nat) (session : String) :
    BegunOk cfg (s.withEmitted cfg key fun log => (Emitted.emit cap attempt session log).1) := by
  rcases Emitted.emit_log cap attempt session (s.emittedOf cfg key) with same | ⟨life, _, _, _, is⟩
  · exact h.grow ended key _ (Emitted.emit_prefix cap attempt session) [] (by rw [same]; simp)
      (fun _ _ mem => nomatch mem)
  · exact h.grow ended key _ (Emitted.emit_prefix cap attempt session)
      [.emitted life (Emitted.rowsOf life (s.emittedOf cfg key)).length attempt session none] (by rw [is])
      (fun _ _ mem => by simp at mem)

theorem BegunOk.question {cfg : PipelineConfig} {s : PipelineState} (h : BegunOk cfg s) (ended : s.LogsEnded)
    (key : Key) (cap : Option Nat) (attempt : Nat) (session : String) (same : Nat → Bool) :
    BegunOk cfg (s.withEmitted cfg key fun log => (Emitted.ask cap attempt session same log).1) := by
  rcases Emitted.ask_log cap attempt session same (s.emittedOf cfg key) with kept | ⟨life, _, _, _, _, is⟩
  · exact h.grow ended key _ (Emitted.ask_prefix cap attempt session same) [] (by rw [kept]; simp)
      (fun _ _ mem => nomatch mem)
  · exact h.grow ended key _ (Emitted.ask_prefix cap attempt session same)
      [.asked life (Emitted.asksOf life (s.emittedOf cfg key)).length attempt session] (by rw [is])
      (fun _ _ mem => by simp at mem)

theorem BegunOk.finishLife {cfg : PipelineConfig} {s : PipelineState} (h : BegunOk cfg s) (ended : s.LogsEnded)
    (key : Key) : BegunOk cfg (s.finishLife cfg key) := by
  unfold PipelineState.finishLife
  by_cases noted : (s.polled.lookup key).isSome = true
  · rcases Emitted.finish_log (s.emittedOf cfg key) with same | ⟨life, _, _, is⟩
    · exact h.grow ended key _ (finishLife_grows s key) [] (by simp [noted, same]) (fun _ _ mem => nomatch mem)
    · exact h.grow ended key _ (finishLife_grows s key) [.ended life (Emitted.rowsOf life (s.emittedOf cfg key)).length]
        (by simp [noted, is]) (fun _ _ mem => by simp at mem)
  · exact h.grow ended key _ (finishLife_grows s key) [] (by simp [noted]) (fun _ _ mem => nomatch mem)

/-- A change of the log of a key whose life has not begun in the invocation keeps it. -/
theorem BegunOk.unpolled {cfg : PipelineConfig} {s : PipelineState} (h : BegunOk cfg s) (ended : s.LogsEnded) (key : Key)
    (unpolled : (s.polled.lookup key).isSome = false) (change : List EmittedRow → List EmittedRow)
    (grows : ∀ log, log <+: change log) : BegunOk cfg (s.withEmitted cfg key change) := by
  intro other noted
  change (s.polled.lookup other).isSome = true at noted
  have differs : other ≠ key := fun same => by rw [same, unpolled] at noted; cases noted
  obtain ⟨task, attempt, running, slots, life, told, its, current, began⟩ := h other noted
  refine ⟨task, attempt, running, slots, life, told, its, ?_⟩
  rw [emittedOf_change ended cfg key other change grows, ite_eq_right differs]
  exact ⟨current, began⟩

/-- The life the run begins as a task starts, the start in the queue's log, of a key whose life has
not begun in the invocation and whose notices log is open: a life the begin opens, with the task's
fingerprint, or the life a begin that failed at a start of the key opened. -/
theorem BegunOk.beginLife {cfg : PipelineConfig} {s : PipelineState} (h : BegunOk cfg s) (ended : s.LogsEnded)
    (reach : EmittedReach cfg s) {task : Task} {attempt running slots : Nat} (named : LifeNamed cfg s task.key)
    (un : s.unbegun cfg task.key = true) (opened : Notices.closed (s.noticesOf cfg task.key) = false)
    (told : QueueEvent.start task attempt running slots ∈ s.queue.log) : BegunOk cfg (s.beginLife cfg task) := by
  intro key noted
  rw [beginLife_polled] at noted
  have logs := beginLife_emittedOf (cfg := cfg) ended task key
  by_cases same : key = task.key
  · subst same
    rw [logs, ite_eq_left rfl]
    cases opens : Emitted.begins (Notices.life (s.noticesOf cfg task.key)) (s.emittedOf cfg task.key)
    · obtain ⟨t, a, r, sl, told', its, current, began⟩ := start_fingerprint named un opened opens
      rw [beginRows_stays _ _ _ _ opens]
      exact ⟨t, a, r, sl, _, told', its, current, began⟩
    · obtain ⟨current, _⟩ := beginRows_shape (reach task.key) (cfg.maxEmitted task.key) task opens
      exact ⟨task, attempt, running, slots, _, told, rfl, current,
        beginRows_fingerprint (reach task.key) (cfg.maxEmitted task.key) task opens⟩
  · rw [ite_eq_right same] at noted
    obtain ⟨t, a, r, sl, life, told', its, current, began⟩ := h key noted
    rw [logs, ite_eq_right same]
    exact ⟨t, a, r, sl, life, told', its, current, began⟩

theorem BegunOk.handle {cfg : PipelineConfig} {s : PipelineState} (h : BegunOk cfg s) (ended : s.LogsEnded)
    (reach : EmittedReach cfg s) (lives : LivesNamed cfg s) (env : PipelineEnv) (event : QueueEvent)
    (told : event ∈ s.queue.log) (ready : StartReady cfg s event) :
    BegunOk cfg (PipelineState.handle cfg env s event) := by
  have log : ∀ ev ∈ s.queue.log, ev ∈ (PipelineState.handle cfg env s event).queue.log := fun ev mem => by
    rw [handle_log]; exact mem
  cases event with
  | start task attempt running slots =>
    rcases handle_start_cases cfg env s task attempt running slots with ⟨_, isP, same | began, _⟩ | ⟨_, isP, isE, un, _⟩
    · exact h.same same (fun key noted => by rw [isP] at noted; exact noted) log
    · have unpolled : (s.polled.lookup task.key).isSome = false := by
        have un := began.2
        simp only [unbegun, Bool.and_eq_true, Option.isNone_iff_eq_none] at un
        simp [un.2]
      exact (h.unpolled ended task.key unpolled _ (Emitted.begin_prefix task.fingerprint _)).same
        began.1 (fun key noted => by rw [isP] at noted; exact noted) log
    · exact (h.beginLife ended reach (lives task.key) un (ready task attempt running slots rfl un).2 told).same isE
        (fun key noted => by rw [isP] at noted; exact noted) (fun ev mem => by rw [handle_log]; exact mem)
  | ended result attempt =>
    exact (h.finishLife ended result.task.key).same rfl (fun _ noted => noted) log
  | deferred task cause => exact (h.finishLife ended task.key).same rfl (fun _ noted => noted) log
  | asked task number =>
    exact h.same (by rw [handle_asked]) (fun _ noted => by rw [handle_asked] at noted; exact noted) log
  | _ => exact h.same rfl (fun _ noted => noted) log

/-- `BegunOk`, with what the begin of a life reads: the emitted rows logs reached, every log's last
line ended, and each key's two lives named (`LivesNamed`). -/
def BegunKept (cfg : PipelineConfig) (s : PipelineState) : Prop :=
  BegunOk cfg s ∧ CarriedKept cfg s ∧ LivesNamed cfg s

/-- Each `start` event among `events`, as the run handles it after the events before it, finds its
key ready (`StartReady`). -/
def StartsReady (cfg : PipelineConfig) (env : PipelineEnv) : PipelineState → List QueueEvent → Prop
  | _, [] => True
  | s, event :: rest => StartReady cfg s event ∧ StartsReady cfg env (handle cfg env s event) rest

/-- Events none of which is a `start`. -/
theorem startsReady_quiet (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (events : List QueueEvent) (s : PipelineState), (∀ event ∈ events, event.isStart = false) →
      StartsReady cfg env s events := by
  intro events
  induction events with
  | nil => intro _ _; trivial
  | cons event rest ih =>
    intro s quiet
    refine ⟨fun task a r sl is => ?_, ih _ fun e mem => quiet e (List.mem_cons_of_mem _ mem)⟩
    have := quiet event List.mem_cons_self
    rw [is] at this
    cases this

/-- Of each `start` event among `events`, what its key is found as the run handles it. -/
theorem startsReady_of_split (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (events : List QueueEvent) (s : PipelineState),
      (∀ before task attempt running slots after, events = before ++ .start task attempt running slots :: after →
        (before.foldl (handle cfg env) s).unbegun cfg task.key = true →
        ((before.foldl (handle cfg env) s).notices.lookup task.key).isSome = true
          ∧ Notices.closed ((before.foldl (handle cfg env) s).noticesOf cfg task.key) = false) →
      StartsReady cfg env s events := by
  intro events
  induction events with
  | nil => intro _ _; trivial
  | cons event rest ih =>
    intro s found
    refine ⟨fun task a r sl is un => found [] task a r sl rest (by rw [is]; rfl) un, ih _ fun before task a r sl after split => ?_⟩
    exact found (event :: before) task a r sl after (by rw [split]; rfl)

theorem BegunKept.handle {cfg : PipelineConfig} {s : PipelineState} (h : BegunKept cfg s) (env : PipelineEnv)
    (event : QueueEvent) (told : event ∈ s.queue.log) (ready : StartReady cfg s event) :
    BegunKept cfg (PipelineState.handle cfg env s event) :=
  ⟨h.1.handle h.2.1.2.2 h.2.1.2.1 h.2.2 env event told ready, h.2.1.handle env event,
    h.2.2.handle h.2.1.2.2 h.2.1.2.1 env event told ready⟩

theorem BegunKept.handleAll {cfg : PipelineConfig} (env : PipelineEnv) :
    ∀ (events : List QueueEvent) (s : PipelineState), BegunKept cfg s → (∀ event ∈ events, event ∈ s.queue.log) →
      StartsReady cfg env s events → BegunKept cfg (events.foldl (PipelineState.handle cfg env) s) := by
  intro events
  induction events with
  | nil => intro s h _ _; exact h
  | cons event rest ih =>
    intro s h told ready
    refine ih _ (h.handle env event (told event List.mem_cons_self) ready.1) (fun ev mem => ?_) ready.2
    rw [handle_log]
    exact told ev (List.mem_cons_of_mem _ mem)

theorem BegunKept.same {cfg : PipelineConfig} {s t : PipelineState} (h : BegunKept cfg s) (emitted : t.emitted = s.emitted)
    (notices : t.notices = s.notices) (polled : t.polled = s.polled) (carried : t.carried = s.carried)
    (queue : t.queue = s.queue) : BegunKept cfg t :=
  ⟨h.1.same emitted (fun _ noted => by rw [polled] at noted; exact noted) (fun _ mem => by rw [queue]; exact mem),
    h.2.1.same emitted notices polled carried, h.2.2.same (fun _ => by rw [polled]) emitted notices (by rw [queue])⟩

/-- The queue `q`, after the queue of `s`, and the events it added, each `start` among them finding
its key ready. -/
theorem BegunKept.withQueue {cfg : PipelineConfig} {s : PipelineState} (h : BegunKept cfg s) (env : PipelineEnv)
    {q : QueueState} (grew : s.queue.log <:+ q.log)
    (ready : StartsReady cfg env { s with queue := q } (addedEvents s.queue q)) : BegunKept cfg (s.withQueue cfg env q) := by
  have moved : BegunKept cfg { s with queue := q } :=
    ⟨h.1.same rfl (fun _ noted => noted) fun _ mem => grew.subset mem, h.2.1.same rfl rfl rfl rfl,
      fun key => ⟨(h.2.2 key).1, fun un opened => ((h.2.2 key).2.1 un opened).mono fun _ mem => grew.subset mem,
        (h.2.2 key).2.2⟩⟩
  refine BegunKept.handleAll env _ _ moved (fun event mem => ?_) ready
  show event ∈ q.log
  rw [addedEvents_suffix grew]
  exact List.mem_append_left _ (List.mem_reverse.mpr mem)

/-- A call of the queue that reports no start. -/
theorem BegunKept.withQueueCalm {cfg : PipelineConfig} {s : PipelineState} (h : BegunKept cfg s) (env : PipelineEnv)
    {q : QueueState} (calm : QueueState.Calm s.queue q) : BegunKept cfg (s.withQueue cfg env q) := by
  obtain ⟨added, is, quiet⟩ := calm
  refine h.withQueue env ⟨added, is.symm⟩ (startsReady_quiet cfg env _ _ fun event mem => ?_)
  rw [addedEvents_of is, List.mem_reverse] at mem
  exact quiet event mem

theorem BegunKept.tellCancel {cfg : PipelineConfig} {s : PipelineState} (h : BegunKept cfg s) (env : PipelineEnv)
    (key : Key) : BegunKept cfg (s.tellCancel cfg env key) := by
  have moved := h.withQueueCalm env (QueueState.Calm.cancel (s.queueEnv cfg env) s.queue key)
  unfold PipelineState.tellCancel
  dsimp only
  split
  · refine ⟨moved.1.same rfl (fun _ noted => noted) (fun _ mem => mem), moved.2.1.withNotices key _ |>.readNotices key, ?_⟩
    exact ((moved.2.2.withNotices moved.2.1.2.2 key _ Notices.close_grows fun _ opened => by
      rw [Notices.closed_close] at opened; cases opened).same (fun _ => rfl) rfl rfl rfl)
  · exact moved

theorem BegunKept.cancelTask {cfg : PipelineConfig} {s : PipelineState} (h : BegunKept cfg s) (env : PipelineEnv)
    (key : Key) (reason : String) : BegunKept cfg (s.cancelTask cfg env key reason cause).1 :=
  cancelTask_induct (BegunKept cfg ·) h fun c =>
    BegunKept.tellCancel (s := { s with cancels := c }) (h.same rfl rfl rfl rfl rfl) env key

theorem BegunKept.cancelEach {cfg : PipelineConfig} (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), BegunKept cfg s →
      BegunKept cfg (keys.foldl (PipelineState.cancelOne cfg env) s) := by
  intro keys
  induction keys with
  | nil => intro s h; exact h
  | cons key rest ih => intro s h; exact ih _ (h.cancelTask env key unawaitedReason)

theorem BegunKept.drive {cfg : PipelineConfig} {s : PipelineState} (h : BegunKept cfg s) (env : PipelineEnv)
    (driver : FlowDriverState) (made : List Task) : BegunKept cfg (s.drive cfg env driver made) := by
  unfold PipelineState.drive
  dsimp only
  exact BegunKept.cancelEach env _ _
    ((h.same (t := s.withDriver cfg env driver) rfl rfl rfl rfl rfl).withQueueCalm env (QueueState.Calm.extend _ _ _))

theorem BegunKept.taskCall {cfg : PipelineConfig} {s : PipelineState} (h : BegunKept cfg s) (env : PipelineEnv)
    (call : Option FlowCallPath) (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key) (params : String) :
    BegunKept cfg (s.taskCall cfg env call decl unit asked after params) := by
  unfold PipelineState.taskCall
  split
  · exact h.same rfl rfl rfl rfl rfl
  · exact (h.same (t := { s with graph := (s.graphCall call decl unit asked after params).1, made := env.task :: s.made }) rfl rfl rfl rfl rfl).drive
      env _ _

theorem calm_suffix {s t : QueueState} (calm : QueueState.Calm s t) : s.log <:+ t.log :=
  let ⟨added, is, _⟩ := calm
  ⟨added, is.symm⟩

theorem QueuedLogged.same' {s t : PipelineState} (h : QueuedLogged s) (notices : t.notices = s.notices)
    (log : t.queue.log = s.queue.log) : QueuedLogged t :=
  fun task mem => by rw [notices]; exact h task (by rw [← log]; exact mem)

theorem QueuedLogged.grew {cfg : PipelineConfig} {env : PipelineEnv} {s : PipelineState} {q : QueueState}
    (h : QueuedLogged s) (grew : s.queue.log <:+ q.log) : QueuedLogged (s.withQueue cfg env q) := by
  obtain ⟨rest, is⟩ := grew
  exact h.withQueue cfg env is.symm

theorem QueuedLogged.tellCancel {cfg : PipelineConfig} {s : PipelineState} (h : QueuedLogged s) (env : PipelineEnv)
    (key : Key) : QueuedLogged (s.tellCancel cfg env key) := by
  have moved : QueuedLogged (s.withQueue cfg env (Contraagent.cancel (s.queueEnv cfg env) s.queue key).1) :=
    h.grew (calm_suffix (QueueState.Calm.cancel (s.queueEnv cfg env) s.queue key))
  unfold PipelineState.tellCancel
  dsimp only
  split
  · exact (moved.withNotices key _).same' rfl rfl
  · exact moved

theorem QueuedLogged.cancelTask {cfg : PipelineConfig} {s : PipelineState} (h : QueuedLogged s) (env : PipelineEnv)
    (key : Key) (reason : String) : QueuedLogged (s.cancelTask cfg env key reason cause).1 :=
  cancelTask_induct (QueuedLogged ·) h fun c =>
    QueuedLogged.tellCancel (s := { s with cancels := c }) (h.same' rfl rfl) env key

theorem QueuedLogged.cancelEach {cfg : PipelineConfig} (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), QueuedLogged s → QueuedLogged (keys.foldl (PipelineState.cancelOne cfg env) s) := by
  intro keys
  induction keys with
  | nil => intro s h; exact h
  | cons key rest ih => intro s h; exact ih _ (h.cancelTask env key unawaitedReason)

theorem QueuedLogged.drive {cfg : PipelineConfig} {s : PipelineState} (h : QueuedLogged s) (env : PipelineEnv)
    (driver : FlowDriverState) (made : List Task) : QueuedLogged (s.drive cfg env driver made) := by
  unfold PipelineState.drive
  dsimp only
  exact QueuedLogged.cancelEach env _ _
    ((h.same' (t := s.withDriver cfg env driver) rfl rfl).grew (calm_suffix (QueueState.Calm.extend _ _ _)))

theorem QueuedLogged.taskCall {cfg : PipelineConfig} {s : PipelineState} (h : QueuedLogged s) (env : PipelineEnv)
    (call : Option FlowCallPath) (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key) (params : String) :
    QueuedLogged (s.taskCall cfg env call decl unit asked after params) := by
  unfold PipelineState.taskCall
  split
  · exact h
  · exact (h.same' (t := { s with graph := (s.graphCall call decl unit asked after params).1, made := env.task :: s.made })
      rfl rfl).drive env _ _

/-- Each `start` event a pass reports finds its key ready, in every state a run reaches, when the ids
`uuid4` made in the current invocation do not collide: the key's notices log is open
(`Reachable.start_open`), and the key has one, for the task's `queued` event came before its start
(`QueuedFirst`), in the pass or before it. -/
theorem Reachable.pass_ready {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) (logged : QueuedLogged s) (env : PipelineEnv) :
    StartsReady cfg env { s with queue := Contraagent.pass cfg.queue (s.queueEnv cfg env) env.now s.queue }
      (addedEvents s.queue (Contraagent.pass cfg.queue (s.queueEnv cfg env) env.now s.queue)) := by
  refine startsReady_of_split cfg env _ _ fun before task a r sl after split _ => ⟨?_, h.start_open apart env split⟩
  have qReached := Contraagent.Reachable.passed (s.queueEnv cfg env) env.now _ h.components.queue
  have moved := (QueueState.Arrived.pass cfg.queue (s.queueEnv cfg env) env.now s.queue).toMoved
  have first := qReached.queued_first
  rw [addedEvents_suffix moved.log, split] at first
  have shape : (before ++ QueueEvent.start task a r sl :: after).reverse ++ s.queue.log
      = after.reverse ++ QueueEvent.start task a r sl :: (before.reverse ++ s.queue.log) := by simp
  rw [shape] at first
  obtain ⟨t', t'Key, t'In⟩ := first.of_split task.key rfl
  refine handleAll_logged cfg env task.key before _ ?_
  rcases List.mem_append.mp t'In with new | old
  · exact .inr ⟨t', List.mem_reverse.mp new, t'Key⟩
  · have := logged t' old
    rw [t'Key] at this
    exact .inl this

/-- What `Reachable.begunNamed` says of a state: `BegunOk`, `LivesNamed` and `QueuedLogged`. -/
def BegunNamed (cfg : PipelineConfig) (s : PipelineState) : Prop :=
  BegunOk cfg s ∧ LivesNamed cfg s ∧ QueuedLogged s

theorem BegunNamed.kept {cfg : PipelineConfig} {s : PipelineState} (h : BegunNamed cfg s) (c : CarriedKept cfg s) :
    BegunKept cfg s :=
  ⟨h.1, c, h.2.1⟩

theorem BegunNamed.drive {cfg : PipelineConfig} {s : PipelineState} (h : BegunNamed cfg s) (c : CarriedKept cfg s)
    (env : PipelineEnv) (driver : FlowDriverState) (made : List Task) : BegunNamed cfg (s.drive cfg env driver made) :=
  let k := (h.kept c).drive env driver made
  ⟨k.1, k.2.2, h.2.2.drive env driver made⟩

theorem BegunNamed.same {cfg : PipelineConfig} {s t : PipelineState} (h : BegunNamed cfg s)
    (polled : t.polled = s.polled) (emitted : t.emitted = s.emitted) (notices : t.notices = s.notices)
    (log : t.queue.log = s.queue.log) : BegunNamed cfg t :=
  ⟨h.1.same emitted (fun _ noted => by rw [polled] at noted; exact noted) (fun _ mem => by rw [log]; exact mem),
    h.2.1.same (fun _ => by rw [polled]) emitted notices log, h.2.2.same' notices log⟩

/-- A change of a key's notices log, of a key whose life began, or one that begins no life. -/
theorem BegunNamed.withCalm {cfg : PipelineConfig} {s : PipelineState} (h : BegunNamed cfg s) (ended : s.LogsEnded)
    (key : Key) (change : List NoticeRow → List NoticeRow) (grows : ∀ log, log <+: change log)
    (calm : s.unbegun cfg key = true → ∃ more, change (s.noticesOf cfg key) = s.noticesOf cfg key ++ more ∧ Notices.life more = 0) :
    BegunNamed cfg (s.withNotices cfg key change) := by
  refine ⟨h.1.same rfl (fun _ noted => noted) fun _ mem => mem, ?_, h.2.2.withNotices key change⟩
  refine h.2.1.withNotices ended key change grows fun un opened => ?_
  obtain ⟨more, is, zero⟩ := calm un
  rw [is] at opened ⊢
  obtain ⟨wasOpen, life⟩ := calm_open zero opened
  exact .inr ⟨life, wasOpen⟩

/-- A change of the emitted rows log of a key whose life began, that keeps its current life. -/
theorem BegunNamed.withRow {cfg : PipelineConfig} {s : PipelineState} (h : BegunNamed cfg s) (ended : s.LogsEnded)
    (key : Key) (change : List EmittedRow → List EmittedRow) (grows : ∀ log, log <+: change log)
    (begun : s.unbegun cfg key = false) (empty : change [] = [])
    (current : Emitted.currentLife (change (s.emittedOf cfg key)) = Emitted.currentLife (s.emittedOf cfg key))
    (ok : BegunOk cfg (s.withEmitted cfg key change)) : BegunNamed cfg (s.withEmitted cfg key change) := by
  refine ⟨ok, h.2.1.withEmitted ended key change grows (fun now => by rw [current]; exact now)
    (fun un => by rw [begun] at un; cases un) (fun none_ => ?_), h.2.2.same' rfl rfl⟩
  rw [((h.2.1 key).2.2 none_).1]
  exact empty

/-- The steps about the questions keep `BegunNamed`. -/
theorem begunNamed_asksKeep (cfg : PipelineConfig) : AsksKeep cfg (BegunNamed cfg) :=
  ⟨fun _ _ _ h => h.same rfl rfl rfl rfl,
    fun _ key number _ ended h => h.withCalm ended key _ (Notices.sendAnswer_grows _ _ _ _) fun _ =>
      sendAnswer_lifeless _ number _ _ _,
    wakeAnswered_of fun s key number h => h.same rfl rfl rfl (wake_fields s.queue key number).2.1⟩

/-- In every state an invocation reaches, when the ids `uuid4` made in it do not collide and its
first state names its keys' lives (`LivesNamed`): of each key whose life of emitted rows began in the
current invocation, the queue's log tells of a start of a task of the key, and the key's current life
began with that task's fingerprint (`BegunOk`); every key's lives are named (`LivesNamed`); and every
key the queue's log tells of as queued has a notices log. -/
theorem Reachable.begunNamed {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup)
    (start : LivesNamed cfg began) : BegunNamed cfg s := by
  revert apart
  induction h with
  | start => intro _; exact ⟨fun key noted => by simp [initial] at noted, start, fun _ mem => by cases mem⟩
  | called env call decl unit asked after params _ reached _ _ ih =>
    intro apart
    have ih := ih start (List.nodup_cons.mp (by simpa using apart) |>.2)
    let k := (ih.kept reached.carriedKept).taskCall env call decl unit asked after params
    exact ⟨k.1, k.2.2, ih.2.2.taskCall env call decl unit asked after params⟩
  | refused env call decl unit asked after params _ reached _ ih =>
    intro apart
    have ih := ih start apart
    let k := (ih.kept reached.carriedKept).taskCall env call decl unit asked after params
    exact ⟨k.1, k.2.2, ih.2.2.taskCall env call decl unit asked after params⟩
  | createTop env reached ih => intro apart; exact (ih start apart).drive reached.carriedKept env _ _
  | create env _ reached _ ih => intro apart; exact (ih start apart).drive reached.carriedKept env _ _
  | wait env _ _ reached _ ih => intro apart; exact (ih start apart).drive reached.carriedKept env _ _
  | give env reached ih => intro apart; exact (ih start apart).drive reached.carriedKept env _ _
  | cancelled env _ reached ih => intro apart; exact (ih start apart).drive reached.carriedKept env _ _
  | ended env _ _ reached ih => intro apart; exact (ih start apart).drive reached.carriedKept env _ _
  | closeStuck env _ reached ih => intro apart; exact (ih start apart).drive reached.carriedKept env _ _
  | endStuck env _ reached ih => intro apart; exact (ih start apart).drive reached.carriedKept env _ _
  | cancelRest env reached ih => intro apart; exact (ih start apart).drive reached.carriedKept env _ _
  | closeRest env reached ih => intro apart; exact (ih start apart).drive reached.carriedKept env _ _
  | read env _ _ reached _ ih => intro apart; exact (ih start apart).drive reached.carriedKept env _ _
  | nextItem env _ _ reached ih => intro apart; exact (ih start apart).drive reached.carriedKept env _ _
  | arrivals env _ _ reached _ ih => intro apart; exact (ih start apart).drive reached.carriedKept env _ _
  | addSource env _ _ reached _ ih => intro apart; exact (ih start apart).drive reached.carriedKept env _ _
  | nextArrival env _ _ reached ih => intro apart; exact (ih start apart).drive reached.carriedKept env _ _
  | closeArrivals env _ reached ih => intro apart; exact (ih start apart).drive reached.carriedKept env _ _
  | started env _ reached _ ih => intro apart; exact (ih start apart).drive reached.carriedKept env _ _
  | awaitOutcome env _ _ _ reached _ _ ih => intro apart; exact (ih start apart).drive reached.carriedKept env _ _
  | clock env reached ih => intro apart; exact (ih start apart).drive reached.carriedKept env _ _
  | attach env reached ih => intro apart; exact (ih start apart).drive reached.carriedKept env _ _
  | dueRecorded env reached ih => intro apart; exact (ih start apart).drive reached.carriedKept env _ _
  | @pass _ _ s env reached ih =>
    intro apart
    have ih := ih start apart
    let k := (ih.kept reached.carriedKept).withQueue env (pass_suffix _ _ _ _) (reached.pass_ready apart ih.2.2 env)
    exact ⟨k.1, k.2.2, ih.2.2.grew (pass_suffix _ _ _ _)⟩
  | @done _ _ s env id outcome waitS reached _ _ _ _ _ _ ih =>
    intro apart
    have ih := ih start apart
    have k := (ih.kept reached.carriedKept).withQueueCalm env
      (QueueState.Calm.done cfg.queue (s.queueEnv cfg env) env.now s.queue id outcome waitS)
    exact ⟨k.1, k.2.2, ih.2.2.grew (done_suffix _ _ _ _ _ _ _)⟩
  | @giveUp _ _ s env reached ih =>
    intro apart
    have ih := ih start apart
    have k := (ih.kept reached.carriedKept).withQueueCalm env (QueueState.Calm.giveUp (s.queueEnv cfg env) s.queue)
    exact ⟨k.1, k.2.2, ih.2.2.grew (giveUp_suffix _ _)⟩
  | take key session point reached _ begun ih =>
    intro apart
    exact (ih start apart).withCalm reached.logsEnded key _ (Notices.take_grows session point) fun un => by
      rw [begun] at un; cases un
  | ask key session reached _ begun ih =>
    intro apart
    exact (ih start apart).withCalm reached.logsEnded key _ (Notices.ask_grows session) fun un => by
      rw [begun] at un; cases un
  | handAnswer key session life number reached _ begun ih =>
    intro apart
    exact (ih start apart).withCalm reached.logsEnded key _ (Notices.handAnswer_grows session life number) fun un => by
      rw [begun] at un; cases un
  | @emit _ _ s key attempt session reached _ begun ih =>
    intro apart
    have ih := ih start apart
    refine ih.withRow reached.logsEnded key _ (Emitted.emit_prefix _ attempt session) begun
      (by simp [Emitted.emit, Emitted.currentLife, Emitted.lifeAfter]) ?_ (ih.1.emit reached.logsEnded key _ attempt session)
    rcases Emitted.emit_log (cfg.maxEmitted key) attempt session (s.emittedOf cfg key) with same | ⟨_, _, _, _, is⟩
    · rw [same]
    · rw [is]; simp
  | @question _ _ s key attempt session same reached _ begun ih =>
    intro apart
    have ih := ih start apart
    refine ih.withRow reached.logsEnded key _ (Emitted.ask_prefix _ attempt session same) begun
      (by simp [Emitted.ask, Emitted.currentLife, Emitted.lifeAfter]) ?_
      (ih.1.question reached.logsEnded key _ attempt session same)
    rcases Emitted.ask_log (cfg.maxEmitted key) attempt session same (s.emittedOf cfg key) with kept | ⟨_, _, _, _, _, is⟩
    · rw [kept]
    · rw [is]; simp
  | @poll _ _ s key _ _ _ ih =>
    intro apart
    have ih := ih start apart
    unfold PipelineState.poll
    split
    · exact ih
    · rename_i count found
      split
      · refine ⟨ih.1.same rfl (fun other noted => ?_) fun _ mem => mem, ih.2.1.same (fun other => ?_) rfl rfl rfl,
          ih.2.2.same' rfl rfl⟩
        · change (((key, count + 1) :: s.polled.filter (·.1 != key)).lookup other).isSome = true at noted
          rw [lookup_set] at noted
          split at noted
          · rename_i same; subst same; rw [found]; rfl
          · exact noted
        · show (((key, count + 1) :: s.polled.filter (·.1 != key)).lookup other).isNone = _
          rw [lookup_set]
          split
          · rename_i same; subst same; rw [found]; rfl
          · rfl
      · exact ih
  | personNotice key text reached ih =>
    intro apart
    exact (ih start apart).withCalm reached.logsEnded key _ (Notices.send_grows .person text none none) fun _ =>
      send_lifeless .person text none none _
  | @notify _ _ s key id text reached ih =>
    intro apart
    have ih := ih start apart
    refine ⟨?_, ih.2.1.notify reached.logsEnded key id text, ?_⟩
    · rcases notify_cases cfg s key id text with is | is <;> rw [is] <;>
        exact ih.1.same rfl (fun _ noted => noted) fun _ mem => mem
    · rcases notify_cases cfg s key id text with is | is <;> rw [is]
      · exact ih.2.2.same' rfl rfl
      · exact (ih.2.2.withNotices key _).same' rfl rfl
  | reserve _ _ _ _ ih => intro apart; exact (ih start apart).same rfl rfl rfl rfl
  | stop _ ih => intro apart; exact (ih start apart).same rfl rfl rfl rfl
  | settle _ _ _ _ ih => intro apart; exact (ih start apart).same rfl rfl rfl rfl
  | pollAsk key written reached _ _ ih =>
    intro apart; exact (begunNamed_asksKeep cfg).pollAsk reached.logsEnded (ih start apart) key written
  | answer key number text reached ih =>
    intro apart; exact (begunNamed_asksKeep cfg).answer reached.logsEnded (ih start apart) key number text
  | closeAsked env ready now lost reached ih =>
    intro apart; exact (begunNamed_asksKeep cfg).closeAsked reached.logsEnded (ih start apart) env ready now lost
  | readNotices _ _ ih => intro apart; exact (ih start apart).same rfl rfl rfl rfl
  | cancelTask env key reason reached _ ih =>
    intro apart
    have ih := ih start apart
    exact ⟨((ih.kept reached.carriedKept).cancelTask env key reason).1,
      ((ih.kept reached.carriedKept).cancelTask env key reason).2.2, ih.2.2.cancelTask env key reason⟩
  | @deadline _ _ s env call seconds inside reached ih =>
    intro apart
    rcases deadline_cases cfg env s call seconds inside with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih start apart
    · exact (ih start apart).drive reached.carriedKept env _ _
  | resume env appending _ _ _ _ =>
    intro _
    exact ⟨fun key noted => by simp [PipelineState.resume] at noted, start, fun _ mem => by
      simp [PipelineState.resume] at mem⟩

/-- In every state a run reaches, of each key whose life of emitted rows began in the current
invocation, the queue's log tells of a start of a task of the key, and the key's current life began
with that task's fingerprint, when the ids `uuid4` made in the invocation do not collide and its
first state names its keys' lives. -/
theorem Reachable.begunOk {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup)
    (start : LivesNamed cfg began) : BegunOk cfg s :=
  (h.begunNamed apart start).1


/-! ## The life of a queued or running task's key -/

/-- The life the run began for the task of `task`'s key in the current invocation, when it began
one, began with the fingerprint of `task`. -/
def Fits (cfg : PipelineConfig) (s : PipelineState) (task : Task) : Prop :=
  ∀ life, s.lifeOf cfg task.key = some life → Emitted.fingerprintOf life (s.emittedOf cfg task.key) = some task.fingerprint

/-- What shows that the life the run began in the invocation for the key of each queued or running
task began with the task's fingerprint, in a state a run reaches and in each state inside one of its
steps: the queue reached (`Contraagent.Reachable`), the fingerprint of each queued or running task
that started an attempt carried by every start of its id (`QueueState.Pinned`), the starts of each
task counted (`QueueStarts`), each life that began in the invocation begun at a start (`BegunKept`),
and the queue's log a part of `fin`, a log that speaks of one task of each key. -/
structure Fitting (cfg : PipelineConfig) (s : PipelineState) (fin : List QueueEvent) : Prop where
  queue : Contraagent.Reachable cfg.queue s.queue
  pinned : s.queue.Pinned
  starts : s.QueueStarts cfg
  begun : BegunKept cfg s
  final : s.queue.log <:+ fin
  keyed : ∀ e ∈ fin, ∀ e' ∈ fin, e.task.key = e'.task.key → e.task.id = e'.task.id

/-- In every state a run reaches, when the ids `uuid4` made in the current invocation do not
collide, `Fitting` holds, with the queue's own log. -/
theorem Reachable.fitting {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (here : (ids.map (·.id)).Nodup)
    (start : LivesNamed cfg began) : Fitting cfg s s.queue.log :=
  ⟨h.components.queue, h.pinned, h.starts, (h.begunNamed here start).kept h.carriedKept, List.suffix_refl _,
    (h.logOk here).keyed⟩

/-- A cancel of the driver keeps `Fitting`, toward a log that the log after it is a part of. -/
theorem Fitting.cancelOne {cfg : PipelineConfig} {s : PipelineState} {fin : List QueueEvent} (h : Fitting cfg s fin)
    (env : PipelineEnv) (key : Key) (final : (s.cancelOne cfg env key).queue.log <:+ fin) :
    Fitting cfg (s.cancelOne cfg env key) fin :=
  ⟨cancelTask_queue env h.queue key unawaitedReason, pinned_cancelTask env h.pinned key unawaitedReason,
    h.starts.cancelOne env key, h.begun.cancelTask env key unawaitedReason, final, h.keyed⟩

/-- Where `Fitting` holds, the life the run began in the invocation for the key of each queued or
running task began with the task's fingerprint. -/
theorem Fitting.entry_fits {cfg : PipelineConfig} {s : PipelineState} {fin : List QueueEvent} (h : Fitting cfg s fin) :
    ∀ e ∈ s.queue.queued ++ s.queue.running, Fits cfg s e.task := by
  intro e held life named
  have noted : (s.polled.lookup e.task.key).isSome = true := by
    unfold lifeOf at named
    cases found : s.polled.lookup e.task.key with
    | none => rw [found] at named; cases named
    | some _ => rfl
  have current : Emitted.currentLife (s.emittedOf cfg e.task.key) = some life := by
    unfold lifeOf at named
    cases found : s.polled.lookup e.task.key with
    | none => rw [found] at named; cases named
    | some _ => rw [found] at named; exact named
  obtain ⟨t, a, r, sl, life', told, its, current', began'⟩ := h.begun.1 e.task.key noted
  rw [current] at current'
  cases current'
  obtain ⟨task0, id0, key0, queued0⟩ := h.queue.accepted e held
  have sameId : t.id = e.task.id := by
    have := h.keyed (.start t a r sl) (h.final.subset told) (.queued task0) (h.final.subset queued0) (by
      show t.key = task0.key; rw [its, key0])
    exact this.trans id0
  have startsAt : startsOf e.task.id s.queue.log = e.attempt := by
    rcases List.mem_append.mp held with q | run
    · exact h.starts.queued e q
    · exact h.starts.running e run
  have started : 1 ≤ e.attempt := by
    have := QueueState.startsOf_pos told
    rw [sameId, startsAt] at this
    omega
  rw [← h.pinned e held started t a r sl told sameId]
  exact began'

/-- In every state a run reaches, when the ids `uuid4` made in the current invocation do not
collide, the life the run began in the invocation for the key of each queued or running task began
with the task's fingerprint. -/
theorem Reachable.entry_fits {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (here : (ids.map (·.id)).Nodup)
    (lives : LivesNamed cfg began) : ∀ e ∈ s.queue.queued ++ s.queue.running, Fits cfg s e.task :=
  (h.fitting here lives).entry_fits

/-! ## Across a resume -/

theorem notices_life_close (log : List NoticeRow) : Notices.life (Notices.close log) = Notices.life log := by
  unfold Notices.close
  split
  · rfl
  · rw [Notices.life_append]; simp [Notices.life]

/-- A run's first state names its keys' lives: it holds no row. -/
theorem livesNamed_initial (cfg : PipelineConfig) : LivesNamed cfg (initial cfg) := by
  intro key
  have empty : (initial cfg).emittedOf cfg key = [] := by
    simp [initial, emittedOf, emittedLog, logOf, Log.rows, Log.read]
  exact ⟨by rw [empty]; rfl, (fun _ _ row mem => by rw [empty] at mem; cases mem), fun _ => ⟨empty, rfl⟩⟩

/-- A resume keeps each key's lives named: it closes every notices log it holds, and the row a cut
append left in an emitted rows log names no life after the one the key's notices log names. -/
theorem LivesNamed.resume {cfg : PipelineConfig} {s : PipelineState} (h : LivesNamed cfg s) (ended : s.LogsEnded)
    (env : PipelineEnv) (appending : Option TaskResult) {taken : Bool} (cut : s.CutWrites cfg env appending) :
    LivesNamed cfg (s.resume cfg env appending taken) := by
  intro key
  obtain ⟨noticesOnce, emittedOnce, _, emittedValid, _⟩ := cut
  obtain ⟨now, _, logged⟩ := h key
  have emittedIs := resume_emittedOf cfg env appending s key (ended.2 key) emittedOnce (taken := taken)
  have finishBelow : ∀ (log : List EmittedRow) (L : Nat), (Emitted.currentLife log).all (· ≤ L) = true →
      (Emitted.currentLife (Emitted.finish log)).all (· ≤ L) = true := by
    intro log L below
    rcases Emitted.finish_log log with same | ⟨_, _, _, is⟩
    · rw [same]; exact below
    · rw [is]; simpa using below
  cases entry : (s.notices.lookup key).isSome with
  | true =>
    have cutBelow : (Emitted.currentLife (s.emittedOf cfg key ++ cutRow cfg.emittedFormat env.emittedCut key)).all
        (· ≤ Notices.life (s.noticesOf cfg key)) = true := by
      rcases cutRow_cases cfg.emittedFormat env.emittedCut key with none | ⟨row, one⟩
      · rw [none, List.append_nil]; exact now
      · rw [one]
        obtain ⟨written, held, whole⟩ := cutRow_of one
        rcases emittedValid key row written held whole with ⟨_, _, fingerprint, is⟩ | ⟨_, _, attempt, session, is⟩
          | ⟨_, is⟩ | ⟨_, _, attempt, session, same, is⟩
        · rw [is]
          rcases Emitted.begin_log fingerprint (Notices.life (s.noticesOf cfg key)) (s.emittedOf cfg key)
            with same | ⟨_, is⟩
          · rw [same]; exact now
          · rw [is]; simp
        · rw [is]
          rcases Emitted.emit_log (cfg.maxEmitted key) attempt session (s.emittedOf cfg key) with same | ⟨_, _, _, _, is⟩
          · rw [same]; exact now
          · rw [is]; simpa using now
        · rw [is]; exact finishBelow _ _ now
        · rw [is]
          rcases Emitted.ask_log (cfg.maxEmitted key) attempt session same (s.emittedOf cfg key)
            with same' | ⟨_, _, _, _, _, is⟩
          · rw [same']; exact now
          · rw [is]; simpa using now
    have N' := resume_noticesOf_logged cfg env appending (taken := taken) s (ended.1 key) noticesOnce entry
    have mono : ∀ log : List EmittedRow, (Emitted.currentLife log).all (· ≤ Notices.life (s.noticesOf cfg key)) = true →
        (Emitted.currentLife log).all (· ≤ Notices.life (s.noticesOf cfg key)
          + Notices.life (cutRow cfg.noticeFormat env.noticesCut key)) = true := by
      intro log below
      cases c : Emitted.currentLife log with
      | none => rfl
      | some l =>
        rw [c] at below
        simp only [Option.all_some, decide_eq_true_eq] at below ⊢
        omega
    refine ⟨?_, fun _ opened => ?_, fun none_ => ?_⟩
    · rw [N', notices_life_close, Notices.life_append, emittedIs]
      split
      · exact mono _ (finishBelow _ _ cutBelow)
      · exact mono _ cutBelow
    · rw [N', Notices.closed_close] at opened; cases opened
    · have := resume_logged cfg env appending (taken := taken) s entry
      rw [Option.isNone_iff_eq_none] at none_
      rw [none_] at this; cases this
  | false =>
    have none_ : (s.notices.lookup key).isNone = true := by
      cases found : s.notices.lookup key with
      | none => rfl
      | some _ => rw [found] at entry; cases entry
    obtain ⟨empty, unpolled⟩ := logged none_
    have noCut : cutRow cfg.emittedFormat env.emittedCut key = [] := by
      rcases cutRow_cases cfg.emittedFormat env.emittedCut key with none | ⟨row, one⟩
      · exact none
      · exfalso
        obtain ⟨written, held, whole⟩ := cutRow_of one
        rcases emittedValid key row written held whole with ⟨_, some_, _⟩ | ⟨_, _, attempt, session, is⟩
          | ⟨polled, _⟩ | ⟨_, _, attempt, session, same, is⟩
        · rw [entry] at some_; cases some_
        · rw [empty] at is
          rcases Emitted.emit_log (cfg.maxEmitted key) attempt session [] with same | ⟨_, c, _⟩
          · rw [same] at is; simp at is
          · simp [Emitted.currentLife, Emitted.lifeAfter] at c
        · rw [Option.isNone_iff_eq_none] at unpolled; rw [unpolled] at polled; cases polled
        · rw [empty] at is
          rcases Emitted.ask_log (cfg.maxEmitted key) attempt session same [] with same' | ⟨_, c, _⟩
          · rw [same'] at is; simp at is
          · simp [Emitted.currentLife, Emitted.lifeAfter] at c
    have E' : (s.resume cfg env appending taken).emittedOf cfg key = [] := by
      rw [emittedIs, empty, noCut]
      split
      · rcases Emitted.finish_log ([] ++ []) with same | ⟨_, c, _⟩
        · rw [same]; rfl
        · simp [Emitted.currentLife, Emitted.lifeAfter] at c
      · rfl
    exact ⟨by rw [E']; rfl, (fun _ _ row mem => by rw [E'] at mem; cases mem), fun _ => ⟨E', rfl⟩⟩

/-- As every invocation of a run begins, when the ids `uuid4` made in each earlier one did not
collide, every key's lives are named (`LivesNamed`). -/
theorem Invocations.livesNamed {cfg : PipelineConfig} {done : List (PipelineState × List Task × PipelineState)}
    {began : PipelineState} (chain : Invocations cfg done began)
    (apart : ∀ inv ∈ done, (inv.2.1.map (·.id)).Nodup) : LivesNamed cfg began := by
  induction chain with
  | first => exact livesNamed_initial cfg
  | @resumed earlier began₀ ids₀ ended₀ taken env₀ appending₀ _ reached _ cut ih =>
    have before := ih fun inv mem => apart inv (List.mem_cons_of_mem _ mem)
    exact ((reached.begunNamed (apart _ List.mem_cons_self) before).2.1).resume reached.logsEnded env₀ appending₀ cut

/-- In every state an invocation reaches, when the ids `uuid4` made in it and in each earlier one do
not collide, every key's lives are named (`LivesNamed`). -/
theorem Reachable.livesNamed {cfg : PipelineConfig} {done : List (PipelineState × List Task × PipelineState)}
    {began : PipelineState} (chain : Invocations cfg done began)
    (apart : ∀ inv ∈ done, (inv.2.1.map (·.id)).Nodup) {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (here : (ids.map (·.id)).Nodup) : LivesNamed cfg s :=
  (h.begunNamed here (chain.livesNamed apart)).2.1

end PipelineState


end Contraagent
