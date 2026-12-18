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
  | @deadline _ _ s env call seconds _ ih =>
    rcases deadline_cases cfg env s call seconds with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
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

/-- The life the run begins as a task starts, the start in the queue's log. -/
theorem BegunOk.beginLife {cfg : PipelineConfig} {s : PipelineState} (h : BegunOk cfg s) (ended : s.LogsEnded)
    (reach : EmittedReach cfg s) {task : Task} {attempt running slots : Nat}
    (told : QueueEvent.start task attempt running slots ∈ s.queue.log) : BegunOk cfg (s.beginLife cfg task) := by
  intro key noted
  rw [beginLife_polled] at noted
  have logs := beginLife_emittedOf (cfg := cfg) ended task key
  by_cases same : key = task.key
  · subst same
    rw [logs, ite_eq_left rfl]
    obtain ⟨current, _⟩ := beginRows_shape (reach task.key) (cfg.carryEmitted task.key) (cfg.maxEmitted task.key) task
    exact ⟨task, attempt, running, slots, _, told, rfl, current,
      beginRows_fingerprint (reach task.key) (cfg.carryEmitted task.key) (cfg.maxEmitted task.key) task⟩
  · rw [ite_eq_right same] at noted
    obtain ⟨t, a, r, sl, life, told', its, current, began⟩ := h key noted
    rw [logs, ite_eq_right same]
    exact ⟨t, a, r, sl, life, told', its, current, began⟩

/-- `BegunOk`, with what the begin of a life reads: the emitted rows logs reached and every log's
last line ended. -/
def BegunKept (cfg : PipelineConfig) (s : PipelineState) : Prop :=
  BegunOk cfg s ∧ CarriedKept cfg s

theorem handle_log (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (event : QueueEvent) :
    (handle cfg env s event).queue.log = s.queue.log :=
  (handle_parts cfg env s event).1.log

theorem BegunOk.handle {cfg : PipelineConfig} {s : PipelineState} (h : BegunOk cfg s) (ended : s.LogsEnded)
    (reach : EmittedReach cfg s) (env : PipelineEnv) (event : QueueEvent) (told : event ∈ s.queue.log) :
    BegunOk cfg (PipelineState.handle cfg env s event) := by
  have log : ∀ ev ∈ s.queue.log, ev ∈ (PipelineState.handle cfg env s event).queue.log := fun ev mem => by
    rw [handle_log]; exact mem
  cases event with
  | start task attempt running slots =>
    rcases handle_start_cases cfg env s task attempt running slots with ⟨_, isP, same | began, _⟩ | ⟨_, isP, isE, _, _⟩
    · exact h.same same (fun key noted => by rw [isP] at noted; exact noted) log
    · have unpolled : (s.polled.lookup task.key).isSome = false := by
        have un := began.2
        simp only [unbegun, Bool.and_eq_true, Option.isNone_iff_eq_none] at un
        simp [un.2]
      exact (h.unpolled ended task.key unpolled _ fun log => (Emitted.begin_prefix task.fingerprint log)).same
        began.1 (fun key noted => by rw [isP] at noted; exact noted) log
    · exact (h.beginLife ended reach told).same isE (fun key noted => by rw [isP] at noted; exact noted)
        (fun ev mem => by rw [handle_log]; exact mem)
  | ended result attempt =>
    exact (h.finishLife ended result.task.key).same rfl (fun _ noted => noted) log
  | deferred task cause => exact (h.finishLife ended task.key).same rfl (fun _ noted => noted) log
  | asked task number =>
    exact h.same (by rw [handle_asked]) (fun _ noted => by rw [handle_asked] at noted; exact noted) log
  | _ => exact h.same rfl (fun _ noted => noted) log

theorem BegunKept.handle {cfg : PipelineConfig} {s : PipelineState} (h : BegunKept cfg s) (env : PipelineEnv)
    (event : QueueEvent) (told : event ∈ s.queue.log) : BegunKept cfg (PipelineState.handle cfg env s event) :=
  ⟨h.1.handle h.2.2.2 h.2.2.1 env event told, h.2.handle env event⟩

theorem BegunKept.handleAll {cfg : PipelineConfig} (env : PipelineEnv) :
    ∀ (events : List QueueEvent) (s : PipelineState), BegunKept cfg s → (∀ event ∈ events, event ∈ s.queue.log) →
      BegunKept cfg (events.foldl (PipelineState.handle cfg env) s) := by
  intro events
  induction events with
  | nil => intro s h _; exact h
  | cons event rest ih =>
    intro s h told
    refine ih _ (h.handle env event (told event List.mem_cons_self)) fun ev mem => ?_
    rw [handle_log]
    exact told ev (List.mem_cons_of_mem _ mem)

theorem BegunKept.withQueue {cfg : PipelineConfig} {s : PipelineState} (h : BegunKept cfg s) (env : PipelineEnv)
    {q : QueueState} (grew : s.queue.log <:+ q.log) : BegunKept cfg (s.withQueue cfg env q) := by
  have moved : BegunKept cfg { s with queue := q } :=
    ⟨h.1.same rfl (fun _ noted => noted) fun _ mem => grew.subset mem, h.2.same rfl rfl rfl rfl⟩
  refine BegunKept.handleAll env _ _ moved fun event mem => ?_
  show event ∈ q.log
  rw [addedEvents_suffix grew]
  exact List.mem_append_left _ (List.mem_reverse.mpr mem)

theorem BegunKept.same {cfg : PipelineConfig} {s t : PipelineState} (h : BegunKept cfg s) (emitted : t.emitted = s.emitted)
    (notices : t.notices = s.notices) (polled : t.polled = s.polled) (carried : t.carried = s.carried)
    (queue : t.queue = s.queue) : BegunKept cfg t :=
  ⟨h.1.same emitted (fun _ noted => by rw [polled] at noted; exact noted) (fun _ mem => by rw [queue]; exact mem),
    h.2.same emitted notices polled carried⟩

theorem BegunKept.tellCancel {cfg : PipelineConfig} {s : PipelineState} (h : BegunKept cfg s) (env : PipelineEnv)
    (key : Key) : BegunKept cfg (s.tellCancel cfg env key) := by
  have moved := h.withQueue env (cancel_suffix (s.queueEnv cfg env) s.queue key)
  unfold PipelineState.tellCancel
  dsimp only
  split
  · exact ⟨moved.1.same rfl (fun _ noted => noted) (fun _ mem => mem), moved.2.withNotices key _ |>.readNotices key⟩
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
    ((h.same (t := s.withDriver cfg env driver) rfl rfl rfl rfl rfl).withQueue env (extend_suffix _ _ _))

theorem BegunKept.taskCall {cfg : PipelineConfig} {s : PipelineState} (h : BegunKept cfg s) (env : PipelineEnv)
    (call : Option FlowCallPath) (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key) (params : String) :
    BegunKept cfg (s.taskCall cfg env call decl unit asked after params) := by
  unfold PipelineState.taskCall
  split
  · exact h.same rfl rfl rfl rfl rfl
  · exact (h.same (t := { s with graph := (s.graphCall call decl unit asked after params).1, made := env.task :: s.made }) rfl rfl rfl rfl rfl).drive
      env _ _

/-- In every state a run reaches, of each key whose life of emitted rows began in the current
invocation, the queue's log tells of a start of a task of the key, and the key's current life began
with that task's fingerprint. -/
theorem Reachable.begunOk {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) : BegunOk cfg s := by
  have kept : ∀ {began ids s}, Reachable cfg began ids s → BegunOk cfg s → BegunKept cfg s :=
    fun reached ok => ⟨ok, reached.carriedKept⟩
  induction h with
  | start => intro key noted; simp [initial] at noted
  | called env call decl unit asked after params _ reached _ _ ih =>
    exact ((kept reached ih).taskCall env call decl unit asked after params).1
  | refused env call decl unit asked after params _ reached _ ih =>
    exact ((kept reached ih).taskCall env call decl unit asked after params).1
  | @pass _ _ s env reached ih =>
    exact ((kept reached ih).withQueue env (pass_suffix _ _ _ _)).1
  | @done _ _ s env id outcome waitS reached _ _ _ _ _ _ ih =>
    exact ((kept reached ih).withQueue env (done_suffix _ _ _ _ _ _ _)).1
  | @giveUp _ _ s env reached ih =>
    exact ((kept reached ih).withQueue env (giveUp_suffix _ _)).1
  | take _ _ _ _ _ _ ih => exact ih.same rfl (fun _ noted => noted) fun _ mem => mem
  | ask _ _ _ _ _ ih => exact ih.same rfl (fun _ noted => noted) fun _ mem => mem
  | emit key attempt session reached _ _ ih => exact ih.emit reached.logsEnded key _ attempt session
  | @poll _ _ s key _ _ _ ih =>
    unfold PipelineState.poll
    split
    · exact ih
    · rename_i count found
      split
      · refine ih.same rfl (fun other noted => ?_) fun _ mem => mem
        change (((key, count + 1) :: s.polled.filter (·.1 != key)).lookup other).isSome = true at noted
        rw [lookup_set] at noted
        split at noted
        · rename_i same; subst same; rw [found]; rfl
        · exact noted
      · exact ih
  | reserve _ _ _ _ ih => exact ih
  | stop _ ih => exact ih
  | settle _ _ _ _ ih => exact ih
  | personNotice _ _ _ ih => exact ih.same rfl (fun _ noted => noted) fun _ mem => mem
  | @notify _ _ s key id text _ ih =>
    rcases notify_cases cfg s key id text with is | is <;> rw [is] <;>
      exact ih.same rfl (fun _ noted => noted) fun _ mem => mem
  | question key attempt session same reached _ _ ih => exact ih.question reached.logsEnded key _ attempt session same
  | @pollAsk _ _ s key written _ _ _ ih =>
    have step := pollAsk_step cfg s key written
    exact ih.same (by rw [step.shape]) (fun _ noted => by rw [step.shape] at noted; exact noted)
      fun _ mem => by rw [step.woken.log]; exact mem
  | handAnswer _ _ _ _ _ _ _ ih => exact ih.same rfl (fun _ noted => noted) fun _ mem => mem
  | @answer _ _ s key number text _ ih =>
    have step := answer_step cfg s key number text
    exact ih.same (by rw [step.shape]) (fun _ noted => by rw [step.shape] at noted; exact noted)
      fun _ mem => by rw [step.woken.log]; exact mem
  | @closeAsked _ _ s env ready now lost _ ih =>
    have step := closeAsked_step cfg s env ready now lost
    exact ih.same (by rw [step.shape]) (fun _ noted => by rw [step.shape] at noted; exact noted)
      fun _ mem => by rw [step.woken.log]; exact mem
  | readNotices _ _ ih => exact ih
  | cancelTask env key reason reached _ ih => exact ((kept reached ih).cancelTask env key reason).1
  | @deadline _ _ s env call seconds reached ih =>
    rcases deadline_cases cfg env s call seconds with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih
    · exact ((kept reached ih).drive env _ _).1
  | resume _ _ _ _ _ _ => intro key noted; simp [PipelineState.resume] at noted
  | _ =>
    rename_i ih
    exact ((kept ‹Reachable cfg _ _ _› ih).drive _ _ _).1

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
    {s : PipelineState} (h : Reachable cfg began ids s) (here : (ids.map (·.id)).Nodup) :
    Fitting cfg s s.queue.log :=
  ⟨h.components.queue, h.pinned, h.starts, ⟨h.begunOk, h.carriedKept⟩, List.suffix_refl _, (h.logOk here).keyed⟩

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
    {s : PipelineState} (h : Reachable cfg began ids s) (here : (ids.map (·.id)).Nodup) :
    ∀ e ∈ s.queue.queued ++ s.queue.running, Fits cfg s e.task :=
  (h.fitting here).entry_fits

/-! ## The rows of the journal -/

/-- Of every row that the journal reads once its line with no end is ended, the life of the key's
emitted rows that the row names began with the fingerprint the row records. -/
def JournalLives (cfg : PipelineConfig) (s : PipelineState) : Prop :=
  ∀ R ∈ journalRows cfg.format s.journal.endLine, ∀ life, R.emittedLife = some life →
    Emitted.fingerprintOf life (s.emittedOf cfg R.key) = some R.fingerprint

theorem JournalLives.grow {cfg : PipelineConfig} {s t : PipelineState} (h : JournalLives cfg s)
    (journal : t.journal = s.journal) (emitted : ∀ key, ∃ extra, t.emittedOf cfg key = s.emittedOf cfg key ++ extra) :
    JournalLives cfg t := by
  intro R held life names
  rw [journal] at held
  obtain ⟨extra, is⟩ := emitted R.key
  rw [is]
  exact Emitted.fingerprintOf_kept extra (h R held life names)

theorem JournalLives.same {cfg : PipelineConfig} {s t : PipelineState} (h : JournalLives cfg s)
    (journal : t.journal = s.journal) (emitted : t.emitted = s.emitted) : JournalLives cfg t :=
  h.grow journal fun key => ⟨[], by rw [List.append_nil]; unfold emittedOf emittedLog; rw [emitted]⟩

theorem JournalLives.extended {cfg : PipelineConfig} {s t : PipelineState} (h : JournalLives cfg s)
    (journal : t.journal = s.journal) (ext : Extends cfg s t) : JournalLives cfg t :=
  h.grow journal ext.emitted

theorem handle_journal_unrecorded (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (event : QueueEvent)
    (plain : event.records = false) : (PipelineState.handle cfg env s event).journal = s.journal := by
  cases event with
  | start => simp only [PipelineState.handle]; split <;> (try split) <;> rfl
  | asked task number => rw [handle_asked]
  | result => cases plain
  | _ => rfl

/-- The row of a result the run handles names the life that began in the invocation for the key of
the result's task, and records the task's fingerprint. -/
theorem JournalLives.handle {cfg : PipelineConfig} {s : PipelineState} (h : JournalLives cfg s) (env : PipelineEnv)
    (event : QueueEvent) (fits : ∀ r a, event = .result r a → Fits cfg s r.task) :
    JournalLives cfg (PipelineState.handle cfg env s event) := by
  cases event with
  | result r a =>
    intro R held life names
    have journal : (PipelineState.handle cfg env s (.result r a)).journal
        = s.journal.append [cfg.format.render (s.rowOf cfg env r)] env.written := rfl
    have logs : (PipelineState.handle cfg env s (.result r a)).emittedOf cfg R.key = s.emittedOf cfg R.key := rfl
    rw [logs]
    rw [journal, journalRows_endLine_append] at held
    rcases List.mem_append.mp held with old | new
    · exact h R old life names
    · unfold reachedRow at new
      split at new
      · simp only [List.mem_singleton] at new
        subst new
        exact fits r a rfl life names
      · cases new
  | _ => exact h.extended (handle_journal_unrecorded cfg env s _ rfl) (extends_handle cfg env s _)

theorem JournalLives.handleAll {cfg : PipelineConfig} (env : PipelineEnv) :
    ∀ (events : List QueueEvent) (s : PipelineState), JournalLives cfg s → (∀ event ∈ events, event.records = false) →
      JournalLives cfg (events.foldl (PipelineState.handle cfg env) s) := by
  intro events
  induction events with
  | nil => intro s h _; exact h
  | cons event rest ih =>
    intro s h quiet
    refine ih _ (h.handle env event fun r a is => ?_) fun ev mem => quiet ev (List.mem_cons_of_mem _ mem)
    have plain := quiet event List.mem_cons_self
    rw [is] at plain
    cases plain

theorem JournalLives.withQueue {cfg : PipelineConfig} {s : PipelineState} (h : JournalLives cfg s) (env : PipelineEnv)
    {q : QueueState} (added : List QueueEvent) (log : q.log = added ++ s.queue.log)
    (quiet : ∀ event ∈ added, event.records = false) : JournalLives cfg (s.withQueue cfg env q) := by
  unfold PipelineState.withQueue
  rw [addedEvents_of log]
  exact JournalLives.handleAll env _ _ (h.same rfl rfl) fun ev mem => quiet ev (List.mem_reverse.mp mem)

theorem JournalLives.arrived {cfg : PipelineConfig} {s : PipelineState} (h : JournalLives cfg s) (env : PipelineEnv)
    {q : QueueState} (arrived : QueueState.Arrived s.queue q) : JournalLives cfg (s.withQueue cfg env q) := by
  obtain ⟨added, log, plain⟩ := arrived.quiet
  exact h.withQueue env added log plain

/-- A cancel of a queued task reports the task's result, `cancelled`, first, of a task whose key's
life began, when it began in the invocation, with the task's fingerprint; it reports no other
result. -/
theorem JournalLives.tellCancel {cfg : PipelineConfig} {s : PipelineState} (h : JournalLives cfg s) (env : PipelineEnv)
    (key : Key) (fits : ∀ e ∈ s.queue.queued, Fits cfg s e.task) : JournalLives cfg (s.tellCancel cfg env key) := by
  have moved : JournalLives cfg (s.withQueue cfg env (cancel (s.queueEnv cfg env) s.queue key).1) := by
    cases found : s.queue.queued.find? (·.task.key == key) with
    | some e =>
      obtain ⟨_, ⟨rest, is, plain⟩, _⟩ := QueueState.cancel_queued (s.queueEnv cfg env) s.queue key found
      have log : (cancel (s.queueEnv cfg env) s.queue key).1.log
          = (rest ++ [.result (TaskResult.cancelled e.task) e.attemptOn]) ++ s.queue.log := by
        rw [is]; simp
      unfold PipelineState.withQueue
      rw [addedEvents_of log, List.reverse_append, List.reverse_singleton, List.singleton_append, List.foldl_cons]
      refine JournalLives.handleAll env _ _ ?_ fun ev held => plain ev (List.mem_reverse.mp held)
      refine (h.same (t := { s with queue := (cancel (s.queueEnv cfg env) s.queue key).1 }) rfl rfl).handle env _ ?_
      intro r a eq
      cases eq
      exact fits e (List.mem_of_find?_eq_some found)
    | none =>
      by_cases runs : s.queue.running.any (·.task.key == key) = true
      · rw [QueueState.cancel_running _ s.queue key found runs]
        exact h.withQueue env [] rfl fun _ no => nomatch no
      · rw [QueueState.cancel_idle _ s.queue key found (by simpa using runs)]
        exact h.withQueue env [] rfl fun _ no => nomatch no
  unfold PipelineState.tellCancel
  dsimp only
  split
  · exact moved.same rfl rfl
  · exact moved

theorem JournalLives.cancelTask {cfg : PipelineConfig} {s : PipelineState} (h : JournalLives cfg s) (env : PipelineEnv)
    (key : Key) (reason : String) (fits : ∀ e ∈ s.queue.queued, Fits cfg s e.task) :
    JournalLives cfg (s.cancelTask cfg env key reason cause).1 :=
  cancelTask_induct (JournalLives cfg ·) h fun c =>
    JournalLives.tellCancel (s := { s with cancels := c }) (h.same rfl rfl) env key fits

theorem JournalLives.cancelEach {cfg : PipelineConfig} (env : PipelineEnv) {fin : List QueueEvent} :
    ∀ (keys : List Key) (s : PipelineState), JournalLives cfg s → Fitting cfg s fin →
      (keys.foldl (PipelineState.cancelOne cfg env) s).queue.log <:+ fin →
      JournalLives cfg (keys.foldl (PipelineState.cancelOne cfg env) s) := by
  intro keys
  induction keys with
  | nil => intro s h _ _; exact h
  | cons key rest ih =>
    intro s h fitting final
    simp only [List.foldl_cons] at final ⊢
    exact ih _ (h.cancelTask env key unawaitedReason fun e mem => fitting.entry_fits e (List.mem_append_left _ mem))
      (fitting.cancelOne env key ((cancelEach_log cfg env rest _).trans final)) final

/-- A call of the driver, given `Fitting` before it and a log after it that speaks of one task of
each key. -/
theorem JournalLives.drive {cfg : PipelineConfig} {s : PipelineState} (h : JournalLives cfg s) {fin : List QueueEvent}
    (fitting : Fitting cfg s fin) (env : PipelineEnv) (driver : FlowDriverState) (made : List Task)
    (keyed : ∀ e ∈ (s.drive cfg env driver made).queue.log, ∀ e' ∈ (s.drive cfg env driver made).queue.log,
      e.task.key = e'.task.key → e.task.id = e'.task.id) :
    JournalLives cfg (s.drive cfg env driver made) := by
  unfold PipelineState.drive at keyed ⊢
  dsimp only at keyed ⊢
  have moved : (s.withDriver cfg env driver : PipelineState).QueueStarts cfg := fitting.starts
  refine JournalLives.cancelEach env _ _
    ((h.same (t := s.withDriver cfg env driver) rfl rfl).arrived env (QueueState.Arrived.extend _ _ _))
    ⟨(withQueue_queue cfg env _ _).reachable (Contraagent.Reachable.extended _ s.queue _ fitting.queue),
      pinned_withQueue env _ (fitting.pinned.holds (QueueState.Holds.extend _ _ _)),
      queueStarts_withQueue cfg (QueueState.Starts.extend (queueEnv_accepted (cfg := cfg) _ env) _ _ moved) env,
      (fitting.begun.same (t := s.withDriver cfg env driver) rfl rfl rfl rfl rfl).withQueue env (extend_suffix _ _ _),
      cancelEach_log cfg env _ _, keyed⟩
    (List.suffix_refl _)

/-- The end of a running task: its result, the first event the end reports, is of a task whose
key's life began, when it began in the invocation, with the task's fingerprint. -/
theorem JournalLives.done {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (reached : Reachable cfg began ids s) (here : (ids.map (·.id)).Nodup) (h : JournalLives cfg s)
    (env : PipelineEnv) (id : String) (outcome : Outcome) (waitS : Duration) :
    JournalLives cfg (s.withQueue cfg env (Contraagent.done cfg.queue (s.queueEnv cfg env) env.now s.queue id outcome waitS)) := by
  cases found : s.queue.running.find? (·.task.id == id) with
  | none =>
    rw [QueueState.done_none _ _ _ _ _ _ _ found]
    exact h.withQueue env [] rfl fun _ no => nomatch no
  | some e =>
    have mem : e ∈ s.queue.running := List.mem_of_find?_eq_some found
    by_cases deferred : outcome.stop = Stop.deferred
    · exact h.arrived env (QueueState.Arrived.done_deferred _ _ _ _ _ _ _ found deferred)
    by_cases asked : outcome.stop = Stop.asked ∧ e.cancelled = false
    · exact h.arrived env (QueueState.Arrived.done_asked _ _ _ _ _ _ _ found asked.1 asked.2)
    have ends : outcome.stop ≠ Stop.asked ∨ e.cancelled = true := by
      by_cases a : outcome.stop = Stop.asked
      · right
        cases c : e.cancelled
        · exact absurd ⟨a, c⟩ asked
        · rfl
      · exact .inl a
    obtain ⟨_, ⟨rest, is, plain⟩, _⟩ :=
      QueueState.done_result cfg.queue (s.queueEnv cfg env) env.now s.queue id outcome waitS found deferred ends
    have log : (Contraagent.done cfg.queue (s.queueEnv cfg env) env.now s.queue id outcome waitS).log
        = (rest ++ [.result (QueueState.doneResult e outcome) e.attempt]) ++ s.queue.log := by
      rw [is]; simp
    unfold PipelineState.withQueue
    rw [addedEvents_of log, List.reverse_append, List.reverse_singleton, List.singleton_append, List.foldl_cons]
    refine JournalLives.handleAll env _ _ ?_ fun ev held => plain ev (List.mem_reverse.mp held)
    refine (h.same (t := { s with queue := Contraagent.done cfg.queue (s.queueEnv cfg env) env.now s.queue id outcome waitS })
      rfl rfl).handle env _ ?_
    intro r a eq
    cases eq
    exact reached.entry_fits here e (List.mem_append_right _ mem)

/-- In every state an invocation reaches, when the ids `uuid4` made in it do not collide and the
journal's rows as the invocation began hold it: of every row that the journal reads once its line
with no end is ended, the life of the key's emitted rows that the row names began with the
fingerprint the row records. -/
theorem Reachable.journalLives {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) : (ids.map (·.id)).Nodup → JournalLives cfg began → JournalLives cfg s := by
  suffices all : Reachable cfg began ids s → (ids.map (·.id)).Nodup → JournalLives cfg began → JournalLives cfg s from
    all h
  induction h with
  | start => intro _ _ start; exact start
  | @called _ ids s env call decl unit asked after params _ reached made _ ih =>
    intro whole here start
    have tail : (ids.map (·.id)).Nodup := by
      simp only [List.map_cons, List.nodup_cons] at here
      exact here.2
    have fitting := reached.fitting tail
    rw [taskCall_called made] at whole ⊢
    exact ((ih reached tail start).same (t := { s with graph := (s.graphCall call decl unit asked after params).1, made := env.task :: s.made }) rfl rfl).drive
      ⟨fitting.queue, fitting.pinned, fitting.starts, fitting.begun.same rfl rfl rfl rfl rfl, fitting.final,
        fitting.keyed⟩ env _ _ (whole.logOk here).keyed
  | refused env call decl unit asked after params _ reached refused ih =>
    intro _ here start
    rw [taskCall_refused refused]
    exact (ih reached here start).same rfl rfl
  | pass env reached ih =>
    intro _ here start; exact (ih reached here start).arrived env (QueueState.Arrived.pass _ _ _ _)
  | done env id outcome waitS reached _ _ _ _ _ _ ih =>
    intro _ here start; exact JournalLives.done reached here (ih reached here start) env id outcome waitS
  | giveUp env reached ih => intro _ here start; exact (ih reached here start).arrived env (QueueState.Arrived.giveUp _ _)
  | take _ _ _ reached _ _ ih => intro _ here start; exact (ih reached here start).same rfl rfl
  | ask _ _ reached _ _ ih => intro _ here start; exact (ih reached here start).same rfl rfl
  | emit key attempt session reached _ _ ih =>
    intro _ here start; exact (ih reached here start).extended rfl (extends_emit _ key _ attempt session)
  | @poll _ _ s key reached _ _ ih =>
    intro _ here start
    exact (ih reached here start).extended (by unfold PipelineState.poll; split <;> (try split) <;> rfl) (extends_poll _ _)
  | reserve _ _ reached _ ih => intro _ here start; exact (ih reached here start).same rfl rfl
  | stop reached ih => intro _ here start; exact (ih reached here start).same rfl rfl
  | settle _ _ reached _ ih => intro _ here start; exact (ih reached here start).same rfl rfl
  | personNotice _ _ reached ih => intro _ here start; exact (ih reached here start).same rfl rfl
  | @notify _ _ s key id text reached ih =>
    intro _ here start
    rcases notify_cases cfg s key id text with is | is <;> rw [is] <;> exact (ih reached here start).same rfl rfl
  | question key attempt session same reached _ _ ih =>
    intro _ here start; exact (ih reached here start).extended rfl (extends_withEmitted _ key _)
  | @pollAsk _ _ s key written reached _ _ ih =>
    intro _ here start
    have step := pollAsk_step cfg s key written
    exact (ih reached here start).extended (by rw [step.shape]) step.extends
  | handAnswer _ _ _ _ reached _ _ ih => intro _ here start; exact (ih reached here start).same rfl rfl
  | @answer _ _ s key number text reached ih =>
    intro _ here start
    have step := answer_step cfg s key number text
    exact (ih reached here start).extended (by rw [step.shape]) step.extends
  | @closeAsked _ _ s env ready now lost reached ih =>
    intro _ here start
    have step := closeAsked_step cfg s env ready now lost
    exact (ih reached here start).extended (by rw [step.shape]) step.extends
  | readNotices _ reached ih => intro _ here start; exact (ih reached here start).same rfl rfl
  | cancelTask env key reason reached _ ih =>
    intro _ here start
    exact (ih reached here start).cancelTask env key reason fun e mem =>
      reached.entry_fits here e (List.mem_append_left _ mem)
  | @deadline _ _ s env call seconds reached ih =>
    intro whole here start
    rcases deadline_cases cfg env s call seconds with eq | ⟨time, fresh, eq⟩ <;> rw [eq] at whole ⊢
    · exact ih reached here start
    · exact (ih reached here start).drive (reached.fitting here) env _ _ (whole.logOk here).keyed
  | resume _ _ _ _ _ _ => intro _ _ start; exact start
  | _ =>
    rename_i ih
    have reached := ‹Reachable cfg _ _ _›
    intro whole here start
    exact (ih reached here start).drive (reached.fitting here) _ _ _ (whole.logOk here).keyed

/-- A resume keeps it: the row the run was appending as the invocation ended is of a running task,
and so is the row it records of each cut attempt of a cancelled task (`cutCancels`). -/
theorem JournalLives.resume {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (reached : Reachable cfg began ids s) (here : (ids.map (·.id)).Nodup) (h : JournalLives cfg s)
    (env : PipelineEnv) (appending : Option TaskResult) {taken : Bool} (running : ∀ r, appending = some r → ∃ e ∈ s.queue.running, r.task = e.task)
    (cut : s.CutWrites cfg env appending) : JournalLives cfg (s.resume cfg env appending taken) := by
  intro R held life names
  have tail : (s.resume cfg env appending taken).journal.tail = [] := Log.changeRows_ended _ _ (Log.endLine_tail _) _
  rw [Log.endLine_ended tail, resume_rows] at held
  have kept : Emitted.fingerprintOf life (s.emittedOf cfg R.key ++ cutRow cfg.emittedFormat env.emittedCut R.key)
      = some R.fingerprint := by
    apply Emitted.fingerprintOf_kept
    rcases List.mem_append.mp held with held | cutRows
    · rcases List.mem_append.mp held with old | new
      · exact h R old life names
      · cases appending with
        | none => cases new
        | some r =>
          simp only [appendedRows, reachedRow] at new
          split at new
          · simp only [List.mem_singleton] at new
            subst new
            obtain ⟨e, mem, is⟩ := running r rfl
            have fits := reached.entry_fits here e (List.mem_append_right _ mem)
            rw [← is] at fits
            exact fits life names
          · cases new
    · -- the row of a cut attempt of a cancelled task, which was running
      obtain ⟨c, cut, rfl⟩ := List.mem_map.mp cutRows
      have runs : c ∈ s.queue.running := by
        have listed := mem_cutsOf cut
        unfold resumeCut cutCancels at listed
        exact (List.mem_filter.mp listed).1
      exact reached.entry_fits here c (List.mem_append_right _ runs) life names
  rw [resume_emittedOf cfg env appending s R.key (reached.logsEnded.2 R.key) cut.2.1]
  split
  · rcases Emitted.finish_quiet (s.emittedOf cfg R.key ++ cutRow cfg.emittedFormat env.emittedCut R.key)
      with same | ⟨_, is, _⟩
    · rw [same]; exact kept
    · rw [is]; exact Emitted.fingerprintOf_kept _ kept
  · exact kept

/-- As every invocation of a run begins, when the ids `uuid4` made in each earlier one did not
collide: of every row that the journal reads, the life of the key's emitted rows that the row names
began with the fingerprint the row records. -/
theorem Invocations.journalLives {cfg : PipelineConfig} {done : List (PipelineState × List Task × PipelineState)}
    {began : PipelineState} (chain : Invocations cfg done began)
    (apart : ∀ inv ∈ done, (inv.2.1.map (·.id)).Nodup) : JournalLives cfg began := by
  induction chain with
  | first =>
    intro R held
    have none : journalRows cfg.format (initial cfg).journal.endLine = [] := by
      simp [initial, journalRows, Log.endLine, Log.rows, Log.read]
    rw [none] at held
    cases held
  | @resumed earlier began₀ ids₀ ended₀ taken env₀ appending₀ _ reached running cut ih =>
    have before := ih fun inv mem => apart inv (List.mem_cons_of_mem _ mem)
    have here := apart _ List.mem_cons_self
    exact (reached.journalLives here before).resume reached here env₀ appending₀ running cut

end PipelineState

/-- info: 'Contraagent.PipelineState.Invocations.journalLives' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Invocations.journalLives

end Contraagent
