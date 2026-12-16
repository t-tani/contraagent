import Contraagent.Pipeline.Pipeline.Cancel
import Contraagent.Dispatch.Queue.Queued
import Contraagent.Runs.Notices.Caps

/-!
# A notice of flow code is held for the sessions of its invocation

Flow code may send a task a notice before the task's life begins in the invocation: in the code,
before the driver attaches to the queue, as a resume routes and checks the run, and while the task
waits, queued, to start. A resume closes every notices log, so such a notice would be refused
(`ended`) if the run wrote it then. So the run holds a notice of flow code to a task that neither
started nor ended in the invocation (`holds`): the notice changes no log, and the run keeps it in
`notes` with no ticket (`notify_held`); it reads the key's log as it does, which changes only what it
read and the driver's waits for the outcomes it knows (`readNotices`). As the task starts, its life having begun at its `queued`
event, the run writes every notice it holds for the key into the key's log, in the order flow code
sent them, as one append, and each gets its ticket (`place`, `start_places`); when that append fails
(`PipelineEnv.placeFails`), the run holds them still, and every later notice of the key, until the
task's next start or its end (`Reachable.start_failed`). As a task ends with no life in the
invocation, the run writes them after the end of the life, so that each is refused or gives the
ticket of the notice of its id (`Reachable.ended_notify`).

In every state an invocation reaches, when the ids `uuid4` made in it do not collide, every notice
of flow code sent in the invocation is of the current life of its key's log (`FlowHeld`,
`Reachable.flowsHeld`). A key's log gains a new life in an invocation only at the `queued` event
of its task, the first of its key, for a key is queued once at most in an invocation
(`Reachable.queued_once`), and a notice of flow code is sent only while the life goes on. Nothing
ends the life before its `queued` event: a task's end and its deferral follow its `queued` event in
the queue's log (`Reachable.queued_first`), and a cancel closes the log of a task that runs, which
the queue accepted. So a notice of flow code sent in the invocation is eligible in the life the
task's sessions take in, and a session that takes while that life goes on is handed it
(`Reachable.flow_held`): a notice the run held is written as the task starts, so it is handed to
the task's sessions in the invocation, unless a cap of the task's kind or an id of another text
refuses it.

The theorems assume of the outside what the run's other theorems do: the ids `uuid4` made in the
current invocation do not collide.
-/

namespace Contraagent

namespace PipelineState

/-! ## The rows of an invocation -/

/-- Whether rows hold no notice of flow code, neither a notice nor an answer. -/
def NoFlow (rows : List NoticeRow) : Prop :=
  ∀ text answers id, NoticeRow.sent .flow text answers id ∉ rows

/-- Of the notices log `L` of a key, which was `B` as the invocation began, while the queue's log
tells of `c` tasks of the key as queued: the rows after `B` are rows that hold no notice of flow
code, then rows that begin no new life, so every notice of flow code sent in the invocation is
of the current life (`split`); and while the queue's log tells of no task of the key as queued,
a log whose current life ended holds no notice of flow code sent in the invocation
(`unqueued`). -/
structure FlowHeld (B L : List NoticeRow) (c : Nat) : Prop where
  split : ∃ Y Z, L = B ++ Y ++ Z ∧ NoFlow Y ∧ NoticeRow.reopened ∉ Z
  unqueued : c = 0 → Notices.closed L = true → ∃ Y, L = B ++ Y ∧ NoFlow Y

theorem FlowHeld.start (B : List NoticeRow) (c : Nat) : FlowHeld B B c :=
  ⟨⟨[], [], by simp, fun _ _ _ mem => (by cases mem), by simp⟩, fun _ _ => ⟨[], by simp, fun _ _ _ mem => (by cases mem)⟩⟩

theorem FlowHeld.more {B L : List NoticeRow} {c c' : Nat} (h : FlowHeld B L c) (le : c ≤ c') : FlowHeld B L c' :=
  ⟨h.split, fun zero ended => h.unqueued (by omega) ended⟩

/-- A row that begins no life and is no notice of flow code, and that ends no life unless the
queue's log tells of a task of the key as queued. -/
theorem FlowHeld.quiet {B L : List NoticeRow} {c : Nat} (h : FlowHeld B L c) (row : NoticeRow)
    (notReopened : row ≠ .reopened) (notFlow : ∀ text answers id, row ≠ .sent .flow text answers id)
    (ends : Notices.closed (L ++ [row]) = true → Notices.closed L = true ∨ 1 ≤ c) : FlowHeld B (L ++ [row]) c := by
  obtain ⟨Y, Z, is, noFlow, noLife⟩ := h.split
  refine ⟨⟨Y, Z ++ [row], by rw [is]; simp, noFlow, ?_⟩, fun zero ended => ?_⟩
  · simp only [List.mem_append, List.mem_singleton, not_or]
    exact ⟨noLife, fun same => notReopened same.symm⟩
  · rcases ends ended with was | queued
    · obtain ⟨Y', is', noFlow'⟩ := h.unqueued zero was
      refine ⟨Y' ++ [row], by rw [is']; simp, fun text answers id mem => ?_⟩
      rcases List.mem_append.mp mem with old | new
      · exact noFlow' text answers id old
      · exact notFlow text answers id (List.mem_singleton.mp new).symm
    · omega

/-- A row that neither ends a life nor begins one leaves the log closed or not, as it was. -/
theorem closed_append_other (L : List NoticeRow) (row : NoticeRow) (notClosed : row ≠ .closed)
    (notReopened : row ≠ .reopened) : Notices.closed (L ++ [row]) = Notices.closed L := by
  rw [Notices.closed_append_row]
  cases row <;> simp_all [Notices.ends]

/-- A row that hands notices, a notice of a person or a refusal. -/
theorem FlowHeld.calm {B L : List NoticeRow} {c : Nat} (h : FlowHeld B L c) (row : NoticeRow)
    (notClosed : row ≠ .closed) (notReopened : row ≠ .reopened) (notFlow : ∀ text answers id, row ≠ .sent .flow text answers id) :
    FlowHeld B (L ++ [row]) c :=
  h.quiet row notReopened notFlow fun ended => .inl (by rwa [closed_append_other L row notClosed notReopened] at ended)

/-- A notice of flow code, or an answer, sent while the current life goes on. -/
theorem FlowHeld.flow {B L : List NoticeRow} {c : Nat} (h : FlowHeld B L c) (text : String) (answers : Option (Nat × Nat))
    (id : Option String) (open_ : Notices.closed L = false) : FlowHeld B (L ++ [.sent .flow text answers id]) c := by
  obtain ⟨Y, Z, is, noFlow, noLife⟩ := h.split
  refine ⟨⟨Y, Z ++ [.sent .flow text answers id], by rw [is]; simp, noFlow, by simpa using noLife⟩, fun _ ended => ?_⟩
  simp [Notices.closed_append_row, open_, Notices.ends] at ended

/-- A new life, while the queue's log tells of no task of the key as queued. -/
theorem FlowHeld.reopened {B L : List NoticeRow} (h : FlowHeld B L 0) (ended : Notices.closed L = true) (c' : Nat) :
    FlowHeld B (L ++ [.reopened]) c' := by
  obtain ⟨Y, is, noFlow⟩ := h.unqueued rfl ended
  refine ⟨⟨Y ++ [.reopened], [], by rw [is]; simp, fun text answers id mem => ?_, by simp⟩, fun _ ended' => ?_⟩
  · rcases List.mem_append.mp mem with old | new
    · exact noFlow text answers id old
    · simp at new
  · simp [Notices.closed_append_row, Notices.ends] at ended'

/-! ## Each change of the notices -/

theorem FlowHeld.take {B L : List NoticeRow} {c : Nat} (h : FlowHeld B L c) (session : String) (point : NoticePoint) :
    FlowHeld B (Notices.take session point L).1 c := by
  unfold Notices.take
  split
  · exact h
  · dsimp only
    split
    · exact h
    · exact h.calm _ (by simp) (by simp) (by simp)

theorem FlowHeld.ask {B L : List NoticeRow} {c : Nat} (h : FlowHeld B L c) (session : String) :
    FlowHeld B (Notices.ask session L).1 c := by
  rw [(Notices.ask_take session L).1]
  exact h.take session .asked

theorem FlowHeld.send {B L : List NoticeRow} {c : Nat} (h : FlowHeld B L c) (sender : NoticeSender) (text : String)
    (maxNotices maxLength : Option Nat) : FlowHeld B (Notices.send sender text maxNotices maxLength L).1 c := by
  unfold Notices.send
  split
  · rename_i accepted
    have open_ := (Notices.refusal_none accepted).1
    cases sender
    · exact h.calm _ (by simp) (by simp) (by simp)
    · exact h.flow text none none open_
  · unfold Notices.refuse
    cases sender
    · exact h
    · exact h.calm _ (by simp) (by simp) (by simp)

/-- An answer: sent while the current life goes on, or refused and recorded. -/
theorem FlowHeld.sendAnswer {B L : List NoticeRow} {c : Nat} (h : FlowHeld B L c) (life question : Nat) (text : String)
    (ended : Bool) : FlowHeld B (Notices.sendAnswer life question text ended L).1 c := by
  unfold Notices.sendAnswer
  split
  · exact h
  · split
    · exact h.calm _ (by simp) (by simp) (by simp)
    · rename_i open_
      simp only [Bool.or_eq_true, not_or, Bool.not_eq_true] at open_
      exact h.flow text (some (life, question)) none open_.2

/-- The tool's handing of an answer. -/
theorem FlowHeld.handAnswer {B L : List NoticeRow} {c : Nat} (h : FlowHeld B L c) (session : String)
    (life question : Nat) : FlowHeld B (Notices.handAnswer session life question L).1 c := by
  unfold Notices.handAnswer
  split
  · exact h
  · split
    · exact h
    · split
      · exact h
      · exact h.calm _ (by simp) (by simp) (by simp)

/-- The end of a life, once the queue's log tells of a task of the key as queued. -/
theorem FlowHeld.close {B L : List NoticeRow} {c : Nat} (h : FlowHeld B L c) (queued : 1 ≤ c) :
    FlowHeld B (Notices.close L) c := by
  unfold Notices.close
  split
  · exact h
  · exact h.quiet _ (by simp) (by simp) fun _ => .inr queued

/-- A new life, while the queue's log tells of no task of the key as queued. -/
theorem FlowHeld.reopen {B L : List NoticeRow} (h : FlowHeld B L 0) (c' : Nat) : FlowHeld B (Notices.reopen L) c' := by
  unfold Notices.reopen
  split
  · rename_i ended
    exact h.reopened ended c'
  · rename_i open_
    exact ⟨h.split, fun _ ended => absurd ended open_⟩

/-- A notice of flow code with an id: refused and recorded, or sent while the current life goes
on. -/
theorem FlowHeld.notify {B L : List NoticeRow} {c : Nat} (h : FlowHeld B L c) (l : Option Nat) (id : Option String)
    (text : String) (maxNotices maxLength : Option Nat) : FlowHeld B (Notices.notify l id text maxNotices maxLength L).1 c := by
  rcases Notices.notify_shapes l id text maxNotices maxLength L with same | ⟨_, _, _, more⟩ | ⟨accepted, more⟩
  · rw [same]; exact h
  · rw [more]; exact h.calm _ (by simp) (by simp) (by simp)
  · rw [more]; exact h.flow text none id (Notices.refusal_none accepted).1

/-! ## What the run does with the events of the queue -/

/-- The events a call of the queue added, the oldest first, from the log `older` it had, with the
notices the run placed as it handled them: each `queued` event of the key is the first of the key,
for the log tells of one at most, and each end and deferral of the key follows a `queued` event of
the key. -/
theorem FlowHeld.noticeSteps (key : Key) (B : List NoticeRow) {events : List QueueEvent} {L next : List NoticeRow}
    (steps : NoticeSteps key events L next) :
    ∀ (older : List QueueEvent), QueuedFirst (events.reverse ++ older) → queuedOf key (events.reverse ++ older) ≤ 1 →
      FlowHeld B L (queuedOf key older) → FlowHeld B next (queuedOf key (events.reverse ++ older)) := by
  induction steps with
  | nil => intro older _ _ h; simpa using h
  | @cons event rest L mid next placed _ ih =>
    intro older first once h
    have shape : (event :: rest).reverse ++ older = rest.reverse ++ event :: older := by simp
    rw [shape] at first once ⊢
    refine ih (event :: older) first once ?_
    refine placed.keeps (FlowHeld B · (queuedOf key (event :: older)))
      (fun _ _ _ _ _ _ _ held => held.notify _ _ _ _ _) ?_
    have before := QueuedFirst.of_split first
    have total := queuedOf_append key rest.reverse (event :: older)
    have grows : queuedOf key older ≤ queuedOf key (event :: older) := queuedOf_suffix key (List.suffix_cons _ _)
    cases event with
    | queued task =>
      simp only [PipelineState.noticeStep]
      split
      · rename_i its
        have one : queuedOf key (QueueEvent.queued task :: older) = queuedOf key older + 1 := by
          simp [queuedOf, its]
        have zero : queuedOf key older = 0 := by omega
        rw [zero] at h
        exact h.reopen _
      · exact h.more grows
    | ended result attempt =>
      simp only [PipelineState.noticeStep]
      split
      · rename_i its
        obtain ⟨task, tkey, told⟩ := before key (by simp [QueueEvent.followsKey, its])
        exact (h.close (queuedOf_pos told tkey)).more grows
      · exact h.more grows
    | deferred task cause =>
      simp only [PipelineState.noticeStep]
      split
      · rename_i its
        obtain ⟨task', tkey, told⟩ := before key (by simp [QueueEvent.followsKey, its])
        exact (h.close (queuedOf_pos told tkey)).more grows
      · exact h.more grows
    | _ => exact h.more grows

/-! ## Every key of a run -/

/-- Of every key of a state of an invocation that began with `began`: `FlowHeld`. -/
def FlowsHeld (cfg : PipelineConfig) (began s : PipelineState) : Prop :=
  ∀ key, FlowHeld (began.noticesOf cfg key) (s.noticesOf cfg key) (queuedOf key s.queue.log)

theorem FlowsHeld.withNotices {cfg : PipelineConfig} {began s : PipelineState} (h : FlowsHeld cfg began s)
    (ended : s.LogsEnded) (changed : Key) (change : List NoticeRow → List NoticeRow) (grows : ∀ log, log <+: change log)
    (keeps : FlowHeld (began.noticesOf cfg changed) (change (s.noticesOf cfg changed)) (queuedOf changed s.queue.log)) :
    FlowsHeld cfg began (s.withNotices cfg changed change) := by
  intro key
  show FlowHeld _ _ (queuedOf key s.queue.log)
  rw [withNotices_noticesOf ended _ _ _ grows]
  split
  · rename_i same
    subst same
    exact keeps
  · exact h key

/-- A call of the queue to a queue it reaches, whose log tells of a task of each key as queued
once at most. -/
theorem FlowsHeld.withQueue {cfg : PipelineConfig} {began s : PipelineState} (h : FlowsHeld cfg began s)
    (ended : s.LogsEnded) (env : PipelineEnv) {q : QueueState} (reached : Contraagent.Reachable cfg.queue q)
    (grew : s.queue.log <:+ q.log) (once : ∀ key, queuedOf key q.log ≤ 1) :
    FlowsHeld cfg began (s.withQueue cfg env q) := by
  intro key
  rw [withQueue_log]
  have steps := withQueue_noticesOf cfg env s ended q key
  obtain ⟨rest, is⟩ := grew
  rw [addedEvents_of is.symm] at steps
  have whole : rest.reverse.reverse ++ s.queue.log = q.log := by simp [is]
  have step := FlowHeld.noticeSteps key (began.noticesOf cfg key) steps s.queue.log
    (by rw [whole]; exact reached.queued_first) (by rw [whole]; exact once key) (h key)
  rw [whole] at step
  exact step

theorem withQueue_cancel_reached {cfg : PipelineConfig} {s : PipelineState} (env : PipelineEnv) (key : Key)
    (reached : Contraagent.Reachable cfg.queue s.queue) :
    Contraagent.Reachable cfg.queue (s.withQueue cfg env (cancel (s.queueEnv cfg env) s.queue key).1).queue := by
  exact (withQueue_queue cfg env _ _).reachable (Contraagent.Reachable.cancelled _ _ _ reached)

/-- A cancel of the driver, as the run gives it to the queue. -/
theorem FlowsHeld.tellCancel {cfg : PipelineConfig} {began s : PipelineState} (h : FlowsHeld cfg began s)
    (reached : Contraagent.Reachable cfg.queue s.queue) (ended : s.LogsEnded) (env : PipelineEnv) (key : Key)
    {fin : List QueueEvent} (final : (s.tellCancel cfg env key).queue.log <:+ fin) (once : ∀ key, queuedOf key fin ≤ 1) :
    FlowsHeld cfg began (s.tellCancel cfg env key) := by
  have queued : (s.withQueue cfg env (cancel (s.queueEnv cfg env) s.queue key).1).queue.log
      <:+ (s.tellCancel cfg env key).queue.log := by
    unfold PipelineState.tellCancel
    dsimp only
    split
    · exact List.suffix_refl _
    · exact List.suffix_refl _
  have grew : s.queue.log <:+ (cancel (s.queueEnv cfg env) s.queue key).1.log := by
    cases found : s.queue.queued.find? (·.task.key == key) with
    | some e => exact (QueueState.cancel_queued _ s.queue key found).1.log
    | none =>
      cases runs : s.queue.running.any (·.task.key == key) with
      | true => rw [QueueState.cancel_running _ s.queue key found runs]; exact List.suffix_refl _
      | false => rw [QueueState.cancel_idle _ s.queue key found runs]; exact List.suffix_refl _
  have moved := h.withQueue ended env (Contraagent.Reachable.cancelled _ _ _ reached) grew fun key =>
    Nat.le_trans (queuedOf_suffix key (by rw [withQueue_log] at queued; exact queued.trans final)) (once key)
  unfold PipelineState.tellCancel
  dsimp only
  split
  · rename_i marked
    -- A task of the key runs, so the queue's log tells of a task of the key as queued.
    obtain ⟨e, running, its⟩ : ∃ e ∈ s.queue.running, e.task.key = key := by
      simp only [cancelsRunning, Bool.and_eq_true] at marked
      simpa using marked.2
    obtain ⟨task, _, tkey, told⟩ := reached.accepted e (List.mem_append_right _ running)
    have pos : 1 ≤ queuedOf key s.queue.log := queuedOf_pos told (tkey.trans its)
    refine moved.withNotices (ended.withQueue cfg env _) key _ Notices.close_grows ((moved key).close ?_)
    rw [withQueue_log]
    exact Nat.le_trans pos (queuedOf_suffix key grew)
  · exact moved

theorem FlowsHeld.cancelTask {cfg : PipelineConfig} {began s : PipelineState} (h : FlowsHeld cfg began s)
    (reached : Contraagent.Reachable cfg.queue s.queue) (ended : s.LogsEnded) (env : PipelineEnv) (key : Key)
    (reason : String) {fin : List QueueEvent} (final : (s.cancelTask cfg env key reason).1.queue.log <:+ fin)
    (once : ∀ key, queuedOf key fin ≤ 1) : FlowsHeld cfg began (s.cancelTask cfg env key reason).1 := by
  revert final
  exact cancelTask_induct (fun t => t.queue.log <:+ fin → FlowsHeld cfg began t) (fun _ => h) fun c final =>
    FlowsHeld.tellCancel (s := { s with cancels := c }) h reached (ended.same rfl rfl) env key final once

theorem FlowsHeld.cancelOne {cfg : PipelineConfig} {began s : PipelineState} (h : FlowsHeld cfg began s)
    (reached : Contraagent.Reachable cfg.queue s.queue) (ended : s.LogsEnded) (env : PipelineEnv) (key : Key)
    {fin : List QueueEvent} (final : (s.cancelOne cfg env key).queue.log <:+ fin) (once : ∀ key, queuedOf key fin ≤ 1) :
    FlowsHeld cfg began (s.cancelOne cfg env key) :=
  h.cancelTask reached ended env key unawaitedReason final once

theorem FlowsHeld.cancelEach {cfg : PipelineConfig} {began : PipelineState} (env : PipelineEnv) {fin : List QueueEvent}
    (once : ∀ key, queuedOf key fin ≤ 1) :
    ∀ (keys : List Key) (s : PipelineState), FlowsHeld cfg began s → Contraagent.Reachable cfg.queue s.queue →
      s.LogsEnded → (keys.foldl (PipelineState.cancelOne cfg env) s).queue.log <:+ fin →
      FlowsHeld cfg began (keys.foldl (PipelineState.cancelOne cfg env) s) := by
  intro keys
  induction keys with
  | nil => intro s h _ _ _; exact h
  | cons key rest ih =>
    intro s h reached ended final
    simp only [List.foldl_cons] at final ⊢
    have first := h.cancelOne reached ended env key ((cancelEach_log cfg env rest _).trans final) once
    exact ih _ first (cancelTask_queue env reached key unawaitedReason) (ended.cancelOne cfg env key) final

theorem FlowsHeld.drive {cfg : PipelineConfig} {began s : PipelineState} (h : FlowsHeld cfg began s)
    (reached : Contraagent.Reachable cfg.queue s.queue) (ended : s.LogsEnded) (env : PipelineEnv) (driver : FlowDriverState)
    (made : List Task) (once : ∀ key, queuedOf key (s.drive cfg env driver made).queue.log ≤ 1) :
    FlowsHeld cfg began (s.drive cfg env driver made) := by
  unfold PipelineState.drive at once ⊢
  dsimp only at once ⊢
  have extended := Contraagent.Reachable.extended ((s.withDriver cfg env driver : PipelineState).queueEnv cfg env) s.queue
    (made.filter fun task => (newer s.driver.sent driver.sent).contains task.key) reached
  have grew := cancelEach_log cfg env
    ((newer s.driver.sent driver.sent).filter (fun key => (s.cancelOf cfg key).isSome) ++ newer s.driver.cancels driver.cancels
      ++ driver.toCancel.drop s.driver.toCancel.length)
    ((s.withDriver cfg env driver : PipelineState).withQueue cfg env
      (extend ((s.withDriver cfg env driver : PipelineState).queueEnv cfg env) s.queue
        (made.filter fun task => (newer s.driver.sent driver.sent).contains task.key)))
  rw [withQueue_log] at grew
  refine FlowsHeld.cancelEach env once _ _ ?_ ?_ ((ended.same (t := (s.withDriver cfg env driver)) rfl rfl).withQueue
    cfg env _) (List.suffix_refl _)
  · refine FlowsHeld.withQueue (s := (s.withDriver cfg env driver)) h (ended.same rfl rfl) env extended
      (QueueState.Arrived.extend _ _ _).log fun key => Nat.le_trans (queuedOf_suffix key grew) (once key)
  · exact (withQueue_queue cfg env _ _).reachable extended

theorem FlowsHeld.taskCall {cfg : PipelineConfig} {began s : PipelineState} (h : FlowsHeld cfg began s)
    (reached : Contraagent.Reachable cfg.queue s.queue) (ended : s.LogsEnded) (env : PipelineEnv)
    (call : Option FlowCallPath) (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key)
    (once : ∀ key, queuedOf key (s.taskCall cfg env call decl unit asked after).queue.log ≤ 1) :
    FlowsHeld cfg began (s.taskCall cfg env call decl unit asked after) := by
  unfold PipelineState.taskCall at once ⊢
  dsimp only at once ⊢
  revert once
  split
  · intro _; exact h
  · intro once
    exact FlowsHeld.drive (s := { s with graph := (s.graphCall call decl unit asked after).1, made := env.task :: s.made }) h reached
      (ended.same rfl rfl) env _ _ once

/-- An answer and a change of the driver about the questions keep what `FlowHeld` says. -/
theorem flowsHeld_asksKeep (cfg : PipelineConfig) (began : PipelineState) : AsksKeep cfg (FlowsHeld cfg began) :=
  ⟨fun _ _ _ h => h, fun _ key number text ended h =>
    h.withNotices ended key _ (Notices.sendAnswer_grows _ _ _ _) ((h key).sendAnswer _ number text _),
    wakeAnswered_of fun _ _ _ h => h⟩

/-- In every state an invocation reaches, when the ids `uuid4` made in it do not collide, every
key's notices log holds what `FlowHeld` says, of the log the invocation began with and of the
tasks of the key the queue's log tells of as queued. -/
theorem Reachable.flowsHeld {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) : FlowsHeld cfg began s := by
  revert apart
  induction h with
  | start => intro _ key; exact FlowHeld.start _ _
  | @called _ ids s env call decl unit asked after node reached made decided ih =>
    intro apart
    have old := ih (List.nodup_cons.mp (by simpa using apart) |>.2)
    exact old.taskCall reached.components.queue reached.logsEnded env call decl unit asked after
      ((Reachable.called env call decl unit asked after node reached made decided).queued_once apart)
  | @refused _ _ s env call decl unit asked after why reached refused ih =>
    intro apart
    exact (ih apart).taskCall reached.components.queue reached.logsEnded env call decl unit asked after
      ((Reachable.refused env call decl unit asked after why reached refused).queued_once apart)
  | createTop env reached ih =>
    intro apart
    exact (ih apart).drive reached.components.queue reached.logsEnded env _ _ ((Reachable.createTop env reached).queued_once apart)
  | create env up reached held ih =>
    intro apart
    exact (ih apart).drive reached.components.queue reached.logsEnded env _ _ ((Reachable.create env up reached held).queued_once apart)
  | wait env call key reached holds ih =>
    intro apart
    exact (ih apart).drive reached.components.queue reached.logsEnded env _ _ ((Reachable.wait env call key reached holds).queued_once apart)
  | waited env call stop past reached ih =>
    intro apart
    exact (ih apart).drive reached.components.queue reached.logsEnded env _ _ ((Reachable.waited env call stop past reached).queued_once apart)
  | give env reached ih =>
    intro apart
    exact (ih apart).drive reached.components.queue reached.logsEnded env _ _ ((Reachable.give env reached).queued_once apart)
  | cancelled env call reached ih =>
    intro apart
    exact (ih apart).drive reached.components.queue reached.logsEnded env _ _ ((Reachable.cancelled env call reached).queued_once apart)
  | ended env call how reached ih =>
    intro apart
    exact (ih apart).drive reached.components.queue reached.logsEnded env _ _ ((Reachable.ended env call how reached).queued_once apart)
  | closeStuck env ready reached ih =>
    intro apart
    exact (ih apart).drive reached.components.queue reached.logsEnded env _ _ ((Reachable.closeStuck env ready reached).queued_once apart)
  | endStuck env ready reached ih =>
    intro apart
    exact (ih apart).drive reached.components.queue reached.logsEnded env _ _ ((Reachable.endStuck env ready reached).queued_once apart)
  | cancelRest env reached ih =>
    intro apart
    exact (ih apart).drive reached.components.queue reached.logsEnded env _ _ ((Reachable.cancelRest env reached).queued_once apart)
  | closeRest env reached ih =>
    intro apart
    exact (ih apart).drive reached.components.queue reached.logsEnded env _ _ ((Reachable.closeRest env reached).queued_once apart)
  | iterate env call key reached holds ih =>
    intro apart
    exact (ih apart).drive reached.components.queue reached.logsEnded env _ _ ((Reachable.iterate env call key reached holds).queued_once apart)
  | nextRow env call id reached ih =>
    intro apart
    exact (ih apart).drive reached.components.queue reached.logsEnded env _ _ ((Reachable.nextRow env call id reached).queued_once apart)
  | closeRows env id reached ih =>
    intro apart
    exact (ih apart).drive reached.components.queue reached.logsEnded env _ _ ((Reachable.closeRows env id reached).queued_once apart)
  | arrivals env call sources reached holds ih =>
    intro apart
    exact (ih apart).drive reached.components.queue reached.logsEnded env _ _
      ((Reachable.arrivals env call sources reached holds).queued_once apart)
  | addSource env id source reached holds ih =>
    intro apart
    exact (ih apart).drive reached.components.queue reached.logsEnded env _ _
      ((Reachable.addSource env id source reached holds).queued_once apart)
  | nextArrival env call id reached ih =>
    intro apart
    exact (ih apart).drive reached.components.queue reached.logsEnded env _ _
      ((Reachable.nextArrival env call id reached).queued_once apart)
  | closeArrivals env id reached ih =>
    intro apart
    exact (ih apart).drive reached.components.queue reached.logsEnded env _ _
      ((Reachable.closeArrivals env id reached).queued_once apart)
  | started env key reached starts ih =>
    intro apart
    exact (ih apart).drive reached.components.queue reached.logsEnded env _ _
      ((Reachable.started env key reached starts).queued_once apart)
  | @pass _ _ s env reached ih =>
    intro apart
    have once := (Reachable.pass env reached).queued_once apart
    rw [withQueue_log] at once
    exact (ih apart).withQueue reached.logsEnded env (.passed _ _ _ reached.components.queue)
      (QueueState.Arrived.pass _ _ _ _).log once
  | @done _ _ s env id outcome waitS reached own unskipped plain launch settled asks ih =>
    intro apart
    have once := (Reachable.done env id outcome waitS reached own unskipped plain launch settled asks).queued_once apart
    rw [withQueue_log] at once
    exact (ih apart).withQueue reached.logsEnded env (.ended _ _ _ _ _ _ reached.components.queue)
      (QueueState.Moved.done _ _ _ _ _ _ _).log once
  | @giveUp _ _ s env reached ih =>
    intro apart
    have once := (Reachable.giveUp env reached).queued_once apart
    rw [withQueue_log] at once
    exact (ih apart).withQueue reached.logsEnded env (.gaveUp _ _ reached.components.queue)
      (QueueState.Arrived.giveUp _ _).log once
  | take key session point reached runs _ ih =>
    intro apart
    exact (ih apart).withNotices reached.logsEnded key _ (Notices.take_grows session point)
      ((ih apart key).take session point)
  | ask key session reached runs _ ih =>
    intro apart
    exact (ih apart).withNotices reached.logsEnded key _ (Notices.ask_grows session) ((ih apart key).ask session)
  | emit key attempt session reached runs _ ih => intro apart; exact ih apart
  | @poll _ _ s key reached runs _ ih =>
    intro apart other
    have same : (s.poll cfg key).queue = s.queue := by
      unfold PipelineState.poll
      split
      · rfl
      · split <;> rfl
    rw [poll_noticesOf, same]
    exact ih apart other
  | personNotice key text reached ih =>
    intro apart
    exact (ih apart).withNotices reached.logsEnded key _ (Notices.send_grows _ _ _ _) ((ih apart key).send _ _ _ _)
  | @notify _ _ s key id text reached ih =>
    intro apart
    rcases notify_cases cfg s key id text with is | is <;> rw [is]
    · exact ih apart
    · exact (ih apart).withNotices reached.logsEnded key _ (Notices.notify_grows _ _ _ _ _)
        ((ih apart key).notify _ _ _ _ _)
  | reserve _ _ _ _ ih => intro apart; exact ih apart
  | stop _ ih => intro apart; exact ih apart
  | settle _ _ _ _ ih => intro apart; exact ih apart
  | question _ _ _ _ _ _ _ ih => intro apart; exact ih apart
  | pollAsk key written reached _ _ ih => intro apart; exact (flowsHeld_asksKeep cfg _).pollAsk reached.logsEnded (ih apart) key written
  | handAnswer key session life number reached _ _ ih =>
    intro apart
    exact (ih apart).withNotices reached.logsEnded key _ (Notices.handAnswer_grows session life number)
      ((ih apart key).handAnswer session life number)
  | answer key number text reached ih =>
    intro apart; exact (flowsHeld_asksKeep cfg _).answer reached.logsEnded (ih apart) key number text
  | closeAsked env ready now lost reached ih =>
    intro apart; exact (flowsHeld_asksKeep cfg _).closeAsked reached.logsEnded (ih apart) env ready now lost
  | iterateAsks env call key reached holds ih =>
    intro apart
    exact (ih apart).drive reached.components.queue reached.logsEnded env _ _
      ((Reachable.iterateAsks env call key reached holds).queued_once apart)
  | nextAsk env call id reached ih =>
    intro apart
    exact (ih apart).drive reached.components.queue reached.logsEnded env _ _
      ((Reachable.nextAsk env call id reached).queued_once apart)
  | closeAsks env id reached ih =>
    intro apart
    exact (ih apart).drive reached.components.queue reached.logsEnded env _ _
      ((Reachable.closeAsks env id reached).queued_once apart)
  | awaitOutcome env call i note reached held holds ih =>
    intro apart
    exact (ih apart).drive reached.components.queue reached.logsEnded env _ _
      ((Reachable.awaitOutcome env call i note reached held holds).queued_once apart)
  | @deadline _ _ s env call seconds reached ih =>
    intro apart
    have next := Reachable.deadline env call seconds reached
    rcases deadline_cases cfg env s call seconds with eq | ⟨time, fresh, eq⟩ <;> rw [eq] at next ⊢
    · exact ih apart
    · exact (ih apart).drive reached.components.queue reached.logsEnded env _ _ (next.queued_once apart)
  | clock env reached ih =>
    intro apart
    exact (ih apart).drive reached.components.queue reached.logsEnded env _ _
      ((Reachable.clock env reached).queued_once apart)
  | attach env reached ih =>
    intro apart
    exact (ih apart).drive reached.components.queue reached.logsEnded env _ _
      ((Reachable.attach env reached).queued_once apart)
  | dueRecorded env reached ih =>
    intro apart
    exact (ih apart).drive reached.components.queue reached.logsEnded env _ _
      ((Reachable.dueRecorded env reached).queued_once apart)
  | readNotices key reached ih => intro apart; exact ih apart
  | cancelTask env key reason reached held ih =>
    intro apart
    exact (ih apart).cancelTask reached.components.queue reached.logsEnded env key reason (List.suffix_refl _)
      ((Reachable.cancelTask env key reason reached held).queued_once apart)
  | resume _ _ _ _ _ => intro _ key; exact FlowHeld.start _ _

/-! ## The notices of flow code of an invocation are handed in it -/

/-- The notices of rows that hold no notice of flow code are a person's. -/
theorem noticesFrom_person (first : Nat) (rows : List NoticeRow) (noFlow : NoFlow rows) :
    ∀ notice ∈ Notices.noticesFrom first rows, notice.sender = .person := by
  induction rows generalizing first with
  | nil => intro notice mem; cases mem
  | cons row rest ih =>
    have restNoFlow : NoFlow rest := fun text answers id mem => noFlow text answers id (List.mem_cons_of_mem _ mem)
    intro notice mem
    cases row with
    | sent sender text answers id =>
      simp only [Notices.noticesFrom, List.mem_cons] at mem
      rcases mem with is | later
      · subst is
        cases sender
        · rfl
        · exact absurd List.mem_cons_self (noFlow text answers id)
      · exact ih first restNoFlow notice later
    | reopened => exact ih (first + 1) restNoFlow notice mem
    | _ => exact ih first restNoFlow notice mem

/-- The notices of rows that begin no new life are of the life of the first row. -/
theorem noticesFrom_one_life (first : Nat) (rows : List NoticeRow) (noLife : NoticeRow.reopened ∉ rows) :
    ∀ notice ∈ Notices.noticesFrom first rows, notice.life = first := by
  induction rows generalizing first with
  | nil => intro notice mem; cases mem
  | cons row rest ih =>
    have restNoLife : NoticeRow.reopened ∉ rest := fun mem => noLife (List.mem_cons_of_mem _ mem)
    intro notice mem
    cases row with
    | sent sender text answers =>
      simp only [Notices.noticesFrom, List.mem_cons] at mem
      rcases mem with is | later
      · subst is; rfl
      · exact ih first restNoLife notice later
    | reopened => exact absurd List.mem_cons_self noLife
    | _ => exact ih first restNoLife notice mem

theorem life_one (rows : List NoticeRow) (noLife : NoticeRow.reopened ∉ rows) : Notices.life rows = 0 := by
  induction rows with
  | nil => rfl
  | cons row rest ih =>
    have restNoLife : NoticeRow.reopened ∉ rest := fun mem => noLife (List.mem_cons_of_mem _ mem)
    cases row with
    | reopened => exact absurd List.mem_cons_self noLife
    | _ => simpa [Notices.life] using ih restNoLife

/-- Every notice of flow code sent in the invocation that answers no question is eligible in the
current life. -/
theorem FlowHeld.eligible {B L : List NoticeRow} {c : Nat} (h : FlowHeld B L c) {n l : Nat}
    (sent : Notices.sentCount B ≤ n) (flow : (Notices.notices L)[n]? = some ⟨.flow, l, none⟩) :
    Notices.eligibleIn (Notices.life L) L n = true := by
  obtain ⟨Y, Z, is, noFlow, noLife⟩ := h.split
  have life : l = Notices.life L := by
    have lenBY : (Notices.notices (B ++ Y)).length = Notices.sentCount (B ++ Y) := Notices.length_noticesFrom 0 _
    have lenB : (Notices.notices B).length = Notices.sentCount B := Notices.length_noticesFrom 0 _
    have flow' := flow
    rw [is, Notices.notices_append (B ++ Y) Z] at flow'
    by_cases inBY : n < Notices.sentCount (B ++ Y)
    · exfalso
      rw [List.getElem?_append_left (by omega), Notices.notices_append B Y,
        List.getElem?_append_right (by omega)] at flow'
      have := noticesFrom_person _ Y noFlow _ (List.mem_of_getElem? flow')
      cases this
    · rw [List.getElem?_append_right (by omega)] at flow'
      have := noticesFrom_one_life _ Z noLife _ (List.mem_of_getElem? flow')
      rw [is, Notices.life_append, life_one Z noLife, Nat.add_zero]
      exact this
  unfold Notices.eligibleIn
  rw [flow]
  simp [Notice.eligible, life]

/-- In every state an invocation reaches, when the ids `uuid4` made in it do not collide, every
notice of flow code sent in the invocation, of a number the log did not hold as the invocation
began, is eligible in the current life of its key's log; so a session that takes while that life
goes on is handed it, at that take or before. -/
theorem Reachable.flow_held {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) (key : Key) {n l : Nat}
    (sent : Notices.sentCount (began.noticesOf cfg key) ≤ n)
    (flow : (Notices.notices (s.noticesOf cfg key))[n]? = some ⟨.flow, l, none⟩) :
    Notices.eligibleIn (Notices.life (s.noticesOf cfg key)) (s.noticesOf cfg key) n = true
      ∧ ∀ session point, Notices.closed (s.noticesOf cfg key) = false →
          n ∈ Notices.handedTo session (Notices.take session point (s.noticesOf cfg key)).1 := by
  have eligible := (h.flowsHeld apart key).eligible sent flow
  exact ⟨eligible, fun session point open_ => Notices.take_all _ session point open_ eligible⟩

/-! ## A notice of flow code to a task whose life has not begun -/

/-- A notice of flow code to a task whose life has not begun in the invocation, a task that
neither started nor ended in it (`holds`), is held, not written: the step changes no notices log,
nor anything but `notes`, which gains the notice with no ticket, and what the run read of the key's
log, with the waits for the outcomes it knows then (`readNotices`). Flow code's handle of the notice
is its place in `notes`. -/
theorem notify_held (cfg : PipelineConfig) (s : PipelineState) (key : Key) (id : Option String) (text : String)
    (holding : s.holds key = true) :
    s.notify cfg key id text = PipelineState.readNotices { s with notes := s.notes ++ [⟨key, id, text, none⟩] } cfg key := by
  unfold PipelineState.notify
  simp [holding]

/-- The run writes the notices it holds for `key` (`placeAll`): each notice keeps its place in
`notes`, its key, its id and its text; one that had a ticket keeps it, and each of `key` has one
after. -/
theorem placeAll_notes (life : Option Nat) (key : Key) (maxNotices maxLength : Option Nat) :
    ∀ (notes : List FlowNotice) (log : List NoticeRow),
      (placeAll life key maxNotices maxLength log notes).2.length = notes.length
      ∧ ∀ (i : Nat) (note : FlowNotice), notes[i]? = some note → ∃ placed,
          (placeAll life key maxNotices maxLength log notes).2[i]? = some placed
          ∧ placed.key = note.key ∧ placed.id = note.id ∧ placed.text = note.text
          ∧ (note.ticket.isSome = true → placed.ticket = note.ticket) ∧ (note.key = key → placed.ticket.isSome = true) := by
  intro notes
  induction notes with
  | nil => intro log; exact ⟨rfl, fun i note held => by simp at held⟩
  | cons first rest ih =>
    intro log
    unfold placeAll
    split
    · rename_i fresh
      simp only [Bool.and_eq_true, beq_iff_eq, Option.isNone_iff_eq_none] at fresh
      obtain ⟨length, each⟩ := ih (Notices.notify life first.id first.text maxNotices maxLength log).1
      refine ⟨by simp [length], fun i note held => ?_⟩
      cases i with
      | zero =>
        simp only [List.getElem?_cons_zero, Option.some.injEq] at held
        subst held
        exact ⟨_, rfl, rfl, rfl, rfl, by simp [fresh.2], by simp⟩
      | succ i => simpa using each i note (by simpa using held)
    · rename_i kept
      obtain ⟨length, each⟩ := ih log
      refine ⟨by simp [length], fun i note held => ?_⟩
      cases i with
      | zero =>
        simp only [List.getElem?_cons_zero, Option.some.injEq] at held
        subst held
        refine ⟨_, rfl, rfl, rfl, rfl, fun _ => rfl, fun its => ?_⟩
        simp only [Bool.and_eq_true, beq_iff_eq, its, true_and, Option.isNone_iff_eq_none] at kept
        cases ticket : first.ticket with
        | none => exact absurd ticket kept
        | some _ => rfl
      | succ i => simpa using each i note (by simpa using held)

/-- As the task of `key` starts, whether or not the begin of its life of emitted rows fails, and when
the append of their rows does not fail, the run writes every notice it holds for the key into the
key's notices log, in the order flow code sent them (`place`): each notice keeps its place in
`notes`, and each of the key has its ticket after. The life it writes them in is the current life of
the log, which is open (`Reachable.start_writes`, `Reachable.start_open`), and a notice so written
that is sent is a notice of flow code of the invocation, eligible in the current life and handed to a
session that takes while that life goes on (`Reachable.flow_held`). When the append fails, the run
holds them still (`Reachable.start_failed`). -/
theorem start_places (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (task : Task)
    (attempt running slots : Nat) (writes : env.placeFails task.key = false)
    {i : Nat} {note : FlowNotice} (held : s.notes[i]? = some note) (its : note.key = task.key) :
    ∃ placed, (handle cfg env s (.start task attempt running slots)).notes[i]? = some placed
      ∧ placed.id = note.id ∧ placed.text = note.text ∧ placed.ticket.isSome = true := by
  have places : ∀ t : PipelineState, t.notes = s.notes → ∃ placed, (t.place cfg task.key).notes[i]? = some placed
      ∧ placed.id = note.id ∧ placed.text = note.text ∧ placed.ticket.isSome = true := by
    intro t same
    obtain ⟨placed, at_, _, id, text, _, ticket⟩ :=
      (placeAll_notes (t.noticeLife cfg task.key) task.key (cfg.maxNotices task.key) (cfg.maxLength task.key) t.notes
        (t.noticesOf cfg task.key)).2 i note (by rw [same]; exact held)
    exact ⟨placed, at_, id, text, ticket its⟩
  simp only [handle, writes]
  split
  · exact places _ (by split <;> rfl)
  · exact places _ (by split <;> rfl)

end PipelineState

/-- info: 'Contraagent.PipelineState.Reachable.flow_held' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.flow_held

/-- info: 'Contraagent.PipelineState.start_places' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.start_places

end Contraagent
