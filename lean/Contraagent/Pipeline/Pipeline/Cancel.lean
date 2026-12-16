import Contraagent.Pipeline.Pipeline.Notices

/-!
# A cancel of a running task ends its notices

A Python task's function runs on a thread, which cannot be stopped; it reads its notices with
`contraagent.notices()`, whose iteration ends once the task's current life ended
(`Notices.ask`). When the driver cancels a task that the queue runs, the queue marks it
(`cancel`), and the run closes the task's notices log (`tellCancel`): the life ends
(`tellCancel_running`).

The log then stays closed as long as the marked task runs (`Reachable.cancel_closed`): only a
task of the key that is queued begins a new life, and in an invocation a key is queued once at most
(`Reachable.queued_once`), since the graph holds one task of each key, with the one id
`uuid4` made for it, and the queue accepts a task of an id once. A task the queue marked stays
marked while it runs, and no queued task is marked (`Reachable.unmarked`). So every later take
of its notices hands nothing, and every later round of its function's iteration hands nothing
and ends (`Reachable.cancelled_ask`): the function can return. Once the task ended, no task of
its key runs again in the invocation (`Reachable.ended_not_held`), so no later take or ask of
the key happens in it. The cancel changes no result: as the marked task ends, the queue records
the result its runner returns, the run appends the journal row of that result, of which the
bytes the outside answers reach the disk, and the task is not retried (`Reachable.done_marked`).

The theorems assume of the outside what the run's other theorems do: the ids `uuid4` made in the
current invocation do not collide.
-/

namespace Contraagent

namespace PipelineState

/-! ## A key is queued once in an invocation -/

theorem queuedOf_pos {key : Key} {log : List QueueEvent} {task : Task} (mem : QueueEvent.queued task ∈ log)
    (its : task.key = key) : 1 ≤ queuedOf key log :=
  List.countP_pos_iff.mpr ⟨_, mem, by simp [its]⟩

theorem queuedOf_append (key : Key) (a b : List QueueEvent) : queuedOf key (a ++ b) = queuedOf key a + queuedOf key b :=
  List.countP_append

theorem queuedOf_reverse (key : Key) (log : List QueueEvent) : queuedOf key log.reverse = queuedOf key log :=
  List.countP_reverse

theorem queuedOf_suffix (key : Key) {a b : List QueueEvent} (h : a <:+ b) : queuedOf key a ≤ queuedOf key b := by
  obtain ⟨rest, rfl⟩ := h
  rw [queuedOf_append]
  omega

/-- In every state a run reaches, when the ids `uuid4` made in the current invocation do not
collide, the queue's log tells of a task of each key as queued once at most: every such task is
the one the graph made of its key, with the one id `uuid4` made for it, and the queue accepts a
task of an id once. -/
theorem Reachable.queued_once {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) (key : Key) :
    queuedOf key s.queue.log ≤ 1 := by
  have wired := h.wired apart
  have queue := h.components.queue
  by_cases any : ∃ task, task.key = key ∧ QueueEvent.queued task ∈ s.queue.log
  · obtain ⟨t, tkey, tmem⟩ := any
    have tDrawn : (t.id, t.key) ∈ PipelineState.drawn ids := (wired.given.log _ tmem).1.2.1.drawn
    have le : queuedOf key s.queue.log ≤ acceptedOf t.id s.queue.log := by
      apply List.countP_mono_left
      intro event mem counted
      cases event with
      | queued u =>
        simp only [beq_iff_eq] at counted
        have uDrawn : (u.id, u.key) ∈ PipelineState.drawn ids := (wired.given.log _ mem).1.2.1.drawn
        have same := eq_of_nodup_map (·.2) h.keys_drawn uDrawn tDrawn (by simp [counted, tkey])
        simp only [Prod.mk.injEq] at same
        simp [same.1]
      | _ => simp at counted
    have once := Nat.le_trans (queue.idsOnce t.id).1 (queue.idsOnce t.id).2
    have bound : knownBound s.queue t.id ≤ 1 := by unfold knownBound; split <;> omega
    omega
  · have none : queuedOf key s.queue.log = 0 := by
      apply List.countP_eq_zero.mpr
      intro event mem counted
      cases event with
      | queued u =>
        simp only [beq_iff_eq] at counted
        exact any ⟨u, counted, mem⟩
      | _ => simp at counted
    omega

/-! ## A closed log stays closed -/

theorem send_closed_stays (sender : NoticeSender) (text : String) (maxNotices maxLength : Option Nat)
    {log : List NoticeRow} (ended : Notices.closed log = true) :
    Notices.closed (Notices.send sender text maxNotices maxLength log).1 = true := by
  rw [Notices.send_closed sender text maxNotices maxLength log ended]
  unfold Notices.refuse
  cases sender
  · exact ended
  · rw [Notices.closed_append_row, ended]
    rfl

/-- An answer to a log that ended leaves it ended, and so does the tool's handing of one. -/
theorem sendAnswer_closed_stays (life question : Nat) (text : String) (ended : Bool) {log : List NoticeRow}
    (over : Notices.closed log = true) : Notices.closed (Notices.sendAnswer life question text ended log).1 = true := by
  unfold Notices.sendAnswer
  split
  · exact over
  · split
    · rw [Notices.closed_append_row, over]; rfl
    · rename_i open_; simp [over] at open_

theorem handAnswer_closed_stays (session : String) (life question : Nat) {log : List NoticeRow}
    (over : Notices.closed log = true) : Notices.closed (Notices.handAnswer session life question log).1 = true := by
  rw [Notices.handAnswer_closed _ _ _ _ over]; exact over

/-! ## A running task that a cancel marked -/

/-- Every running task that a cancel marked has its key's notices log closed. -/
def CancelClosed (cfg : PipelineConfig) (s : PipelineState) : Prop :=
  ∀ e ∈ s.queue.running, e.cancelled = true → Notices.closed (s.noticesOf cfg e.task.key) = true

/-- A call of the queue that keeps what `Moved` says, after which no event tells of a task as
queued twice. -/
theorem CancelClosed.withQueue {cfg : PipelineConfig} {s : PipelineState} (h : CancelClosed cfg s)
    (reached : Contraagent.Reachable cfg.queue s.queue) (ended : s.LogsEnded) (env : PipelineEnv) {q : QueueState}
    (moved : QueueState.Moved s.queue q) {fin : List QueueEvent} (final : q.log <:+ fin)
    (once : ∀ key, queuedOf key fin ≤ 1) : CancelClosed cfg (s.withQueue cfg env q) := by
  intro e mem mark
  rw [withQueue_running] at mem
  obtain ⟨old, held, _, okey, omark⟩ := moved.marked reached.unmarked mem mark
  have closed := h old held omark
  rw [← okey]
  refine (withQueue_noticesOf cfg env s ended q old.task.key).closed closed ?_
  have grew := addedEvents_suffix moved.log
  have total := queuedOf_suffix old.task.key final
  have before : 1 ≤ queuedOf old.task.key s.queue.log := by
    obtain ⟨task, _, tkey, told⟩ := reached.accepted old (List.mem_append_right _ held)
    exact queuedOf_pos told tkey
  have split := queuedOf_append old.task.key (addedEvents s.queue q).reverse s.queue.log
  rw [← grew, queuedOf_reverse] at split
  have := once old.task.key
  omega

theorem tellCancel_log (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) :
    s.queue.log <:+ (s.tellCancel cfg env key).queue.log := by
  unfold PipelineState.tellCancel
  dsimp only
  have queued : s.queue.log <:+ (s.withQueue cfg env (cancel (s.queueEnv cfg env) s.queue key).1).queue.log := by
    rw [withQueue_log]
    cases found : s.queue.queued.find? (·.task.key == key) with
    | some e => exact (QueueState.cancel_queued _ s.queue key found).1.log
    | none =>
      cases runs : s.queue.running.any (·.task.key == key) with
      | true => rw [QueueState.cancel_running _ s.queue key found runs]; exact List.suffix_refl _
      | false => rw [QueueState.cancel_idle _ s.queue key found runs]; exact List.suffix_refl _
  split
  · exact queued
  · exact queued

theorem cancelTask_log (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) (reason : String) :
    s.queue.log <:+ (s.cancelTask cfg env key reason).1.queue.log :=
  cancelTask_induct (s.queue.log <:+ ·.queue.log) (List.suffix_refl _) fun c => tellCancel_log cfg env { s with cancels := c } key

theorem cancelOne_log (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) :
    s.queue.log <:+ (s.cancelOne cfg env key).queue.log :=
  cancelTask_log cfg env s key unawaitedReason

/-- A cancel of the run leaves a queue the queue's description reaches. -/
theorem tellCancel_queue {cfg : PipelineConfig} (env : PipelineEnv) {s : PipelineState}
    (reached : Contraagent.Reachable cfg.queue s.queue) (key : Key) :
    Contraagent.Reachable cfg.queue (s.tellCancel cfg env key).queue := by
  unfold PipelineState.tellCancel
  dsimp only
  split
  · exact (withQueue_queue cfg env _ _).reachable (Contraagent.Reachable.cancelled _ _ _ reached)
  · exact (withQueue_queue cfg env _ _).reachable (Contraagent.Reachable.cancelled _ _ _ reached)

theorem cancelTask_queue {cfg : PipelineConfig} (env : PipelineEnv) {s : PipelineState}
    (reached : Contraagent.Reachable cfg.queue s.queue) (key : Key) (reason : String) :
    Contraagent.Reachable cfg.queue (s.cancelTask cfg env key reason).1.queue :=
  cancelTask_induct (fun t => Contraagent.Reachable cfg.queue t.queue) reached fun c =>
    tellCancel_queue (s := { s with cancels := c }) env reached key

theorem cancelEach_log (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), s.queue.log <:+ (keys.foldl (PipelineState.cancelOne cfg env) s).queue.log := by
  intro keys
  induction keys with
  | nil => intro s; exact List.suffix_refl _
  | cons key rest ih => intro s; exact (cancelOne_log cfg env s key).trans (ih _)

/-- A cancel of the driver, as the run gives it to the queue. -/
theorem CancelClosed.tellCancel {cfg : PipelineConfig} {s : PipelineState} (h : CancelClosed cfg s)
    (reached : Contraagent.Reachable cfg.queue s.queue) (ended : s.LogsEnded) (env : PipelineEnv) (key : Key)
    {fin : List QueueEvent}
    (final : (s.tellCancel cfg env key).queue.log <:+ fin) (once : ∀ key, queuedOf key fin ≤ 1) :
    CancelClosed cfg (s.tellCancel cfg env key) := by
  unfold PipelineState.tellCancel at final ⊢
  dsimp only at final ⊢
  cases found : s.queue.queued.find? (·.task.key == key) with
  | some e =>
    have notRunning : s.cancelsRunning key = false := by simp [cancelsRunning, found]
    rw [notRunning] at final ⊢
    simp only [Bool.false_eq_true, ↓reduceIte] at final ⊢
    exact h.withQueue reached ended env (QueueState.cancel_queued _ s.queue key found).1
      (by rwa [withQueue_log] at final) once
  | none =>
    cases runs : s.queue.running.any (·.task.key == key) with
    | true =>
      have running : s.cancelsRunning key = true := by simp [cancelsRunning, found, runs]
      rw [running]
      simp only [↓reduceIte]
      rw [QueueState.cancel_running _ s.queue key found runs]
      intro e mem mark
      rw [readNotices_noticesOf, withNotices_noticesOf (ended.withQueue cfg env _) _ _ _ Notices.close_grows]
      split
      · exact Notices.closed_close _
      · rename_i other
        rw [withQueue_running_noticesOf cfg env s ended]
        change e ∈ (s.withQueue cfg env _).queue.running at mem
        rw [withQueue_running] at mem
        obtain ⟨r, held, rfl⟩ := List.mem_map.mp mem
        by_cases isKey : (r.task.key == key) = true
        · simp only [isKey, ↓reduceIte] at other
          simp only [beq_iff_eq] at isKey
          exact absurd isKey.symm other
        · simp only [isKey, Bool.false_eq_true, ↓reduceIte] at mark ⊢
          exact h r held mark
    | false =>
      have idle : s.cancelsRunning key = false := by simp [cancelsRunning, runs]
      rw [idle]
      simp only [Bool.false_eq_true, ↓reduceIte]
      rw [QueueState.cancel_idle _ s.queue key found runs]
      intro e mem mark
      rw [withQueue_noticesOf_quiet cfg env s ended s.queue rfl]
      change e ∈ (s.withQueue cfg env _).queue.running at mem
      rw [withQueue_running] at mem
      exact h e mem mark

theorem CancelClosed.cancelTask {cfg : PipelineConfig} {s : PipelineState} (h : CancelClosed cfg s)
    (reached : Contraagent.Reachable cfg.queue s.queue) (ended : s.LogsEnded) (env : PipelineEnv) (key : Key)
    (reason : String) {fin : List QueueEvent}
    (final : (s.cancelTask cfg env key reason).1.queue.log <:+ fin) (once : ∀ key, queuedOf key fin ≤ 1) :
    CancelClosed cfg (s.cancelTask cfg env key reason).1 := by
  revert final
  exact cancelTask_induct (fun t => t.queue.log <:+ fin → CancelClosed cfg t) (fun _ => h) fun c final =>
    CancelClosed.tellCancel (s := { s with cancels := c }) h reached (ended.same rfl rfl) env key final once

theorem CancelClosed.cancelOne {cfg : PipelineConfig} {s : PipelineState} (h : CancelClosed cfg s)
    (reached : Contraagent.Reachable cfg.queue s.queue) (ended : s.LogsEnded) (env : PipelineEnv) (key : Key)
    {fin : List QueueEvent}
    (final : (s.cancelOne cfg env key).queue.log <:+ fin) (once : ∀ key, queuedOf key fin ≤ 1) :
    CancelClosed cfg (s.cancelOne cfg env key) :=
  h.cancelTask reached ended env key unawaitedReason final once

theorem CancelClosed.cancelEach {cfg : PipelineConfig} (env : PipelineEnv) {fin : List QueueEvent}
    (once : ∀ key, queuedOf key fin ≤ 1) :
    ∀ (keys : List Key) (s : PipelineState), CancelClosed cfg s → Contraagent.Reachable cfg.queue s.queue →
      s.LogsEnded → (keys.foldl (PipelineState.cancelOne cfg env) s).queue.log <:+ fin →
      CancelClosed cfg (keys.foldl (PipelineState.cancelOne cfg env) s) := by
  intro keys
  induction keys with
  | nil => intro s h _ _ _; exact h
  | cons key rest ih =>
    intro s h reached ended final
    simp only [List.foldl_cons] at final ⊢
    have first := h.cancelOne reached ended env key ((cancelEach_log cfg env rest _).trans final) once
    exact ih _ first (cancelTask_queue env reached key unawaitedReason) (ended.cancelOne cfg env key) final

theorem CancelClosed.drive {cfg : PipelineConfig} {s : PipelineState} (h : CancelClosed cfg s)
    (reached : Contraagent.Reachable cfg.queue s.queue) (ended : s.LogsEnded) (env : PipelineEnv) (driver : FlowDriverState)
    (made : List Task) (once : ∀ key, queuedOf key (s.drive cfg env driver made).queue.log ≤ 1) :
    CancelClosed cfg (s.drive cfg env driver made) := by
  unfold PipelineState.drive at once ⊢
  dsimp only at once ⊢
  have extended := Contraagent.Reachable.extended ((s.withDriver cfg env driver : PipelineState).queueEnv cfg env) s.queue
    (made.filter fun task => (newer s.driver.sent driver.sent).contains task.key) reached
  refine CancelClosed.cancelEach env once _ _ ?_ ?_ (((ended.same (t := (s.withDriver cfg env driver)) rfl rfl).withQueue
    cfg env _)) (List.suffix_refl _)
  · refine CancelClosed.withQueue (s := (s.withDriver cfg env driver)) h reached (ended.same rfl rfl) env
      (QueueState.Arrived.extend _ _ _).toMoved ?_ once
    have grew := cancelEach_log cfg env
      ((newer s.driver.sent driver.sent).filter (fun key => (s.cancelOf cfg key).isSome) ++ newer s.driver.cancels driver.cancels
        ++ driver.toCancel.drop s.driver.toCancel.length)
      ((s.withDriver cfg env driver : PipelineState).withQueue cfg env
        (extend ((s.withDriver cfg env driver : PipelineState).queueEnv cfg env) s.queue
          (made.filter fun task => (newer s.driver.sent driver.sent).contains task.key)))
    rw [withQueue_log] at grew
    exact grew
  · exact (withQueue_queue cfg env _ _).reachable extended

theorem CancelClosed.withNotices {cfg : PipelineConfig} {s : PipelineState} (h : CancelClosed cfg s)
    (ended : s.LogsEnded) (key : Key) (change : List NoticeRow → List NoticeRow) (grows : ∀ log, log <+: change log)
    (keeps : Notices.closed (s.noticesOf cfg key) = true → Notices.closed (change (s.noticesOf cfg key)) = true) :
    CancelClosed cfg (s.withNotices cfg key change) := by
  intro e mem mark
  rw [withNotices_noticesOf ended _ _ _ grows]
  split
  · rename_i same
    subst same
    exact keeps (h e mem mark)
  · exact h e mem mark

theorem CancelClosed.taskCall {cfg : PipelineConfig} {s : PipelineState} (h : CancelClosed cfg s)
    (reached : Contraagent.Reachable cfg.queue s.queue) (ended : s.LogsEnded) (env : PipelineEnv) (call : Option FlowCallPath)
    (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key)
    (once : ∀ key, queuedOf key (s.taskCall cfg env call decl unit asked after).queue.log ≤ 1) :
    CancelClosed cfg (s.taskCall cfg env call decl unit asked after) := by
  unfold PipelineState.taskCall at once ⊢
  dsimp only at once ⊢
  revert once
  split
  · intro _; exact h
  · intro once
    exact CancelClosed.drive (s := { s with graph := (s.graphCall call decl unit asked after).1, made := env.task :: s.made }) h reached
      (ended.same rfl rfl) env _ _ once

/-- An answer and a change of the driver about the questions keep every marked task's notices log
closed. -/
theorem cancelClosed_asksKeep (cfg : PipelineConfig) : AsksKeep cfg (CancelClosed cfg) :=
  ⟨fun _ _ _ h => h, fun _ key _ _ ended h =>
    h.withNotices ended key _ (Notices.sendAnswer_grows _ _ _ _) fun c => sendAnswer_closed_stays _ _ _ _ c,
    wakeAnswered_of fun _ _ _ h => h⟩

/-- In every state a run reaches, when the ids `uuid4` made in the current invocation do not
collide, every running task that a cancel marked has its key's notices log closed. -/
theorem Reachable.cancel_closed {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) : CancelClosed cfg s := by
  revert apart
  induction h with
  | start => intro _ e mem; cases mem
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
    exact (ih apart).withQueue reached.components.queue reached.logsEnded env (QueueState.Arrived.pass _ _ _ _).toMoved
      (List.suffix_refl _) once
  | @done _ _ s env id outcome waitS reached own unskipped plain launch settled asks ih =>
    intro apart
    have once := (Reachable.done env id outcome waitS reached own unskipped plain launch settled asks).queued_once apart
    rw [withQueue_log] at once
    exact (ih apart).withQueue reached.components.queue reached.logsEnded env (QueueState.Moved.done _ _ _ _ _ _ _)
      (List.suffix_refl _) once
  | @giveUp _ _ s env reached ih =>
    intro apart
    have once := (Reachable.giveUp env reached).queued_once apart
    rw [withQueue_log] at once
    exact (ih apart).withQueue reached.components.queue reached.logsEnded env (QueueState.Arrived.giveUp _ _).toMoved
      (List.suffix_refl _) once
  | take key session point reached runs _ ih =>
    intro apart
    exact (ih apart).withNotices reached.logsEnded key _ (Notices.take_grows session point)
      fun ended => by rw [Notices.take_closed _ _ _ ended]; exact ended
  | ask key session reached runs _ ih =>
    intro apart
    refine (ih apart).withNotices reached.logsEnded key _ (Notices.ask_grows session) fun ended => ?_
    simp only [Notices.ask, ended, ↓reduceIte]
  | emit key attempt session reached runs _ ih => intro apart; exact ih apart
  | @poll _ _ s key reached runs _ ih =>
    intro apart e mem mark
    rw [poll_noticesOf]
    have same : (s.poll cfg key).queue = s.queue := by
      unfold PipelineState.poll
      split
      · rfl
      · split <;> rfl
    rw [same] at mem
    exact ih apart e mem mark
  | personNotice key text reached ih =>
    intro apart
    exact (ih apart).withNotices reached.logsEnded key _ (Notices.send_grows _ _ _ _)
      fun ended => send_closed_stays _ _ _ _ ended
  | @notify _ _ s key id text reached ih =>
    intro apart
    rcases notify_cases cfg s key id text with is | is <;> rw [is]
    · exact ih apart
    · exact (ih apart).withNotices reached.logsEnded key _ (Notices.notify_grows _ _ _ _ _)
        fun ended => by rw [Notices.notify_closed]; exact ended
  | reserve _ _ _ _ ih => intro apart; exact ih apart
  | stop _ ih => intro apart; exact ih apart
  | settle _ _ _ _ ih => intro apart; exact ih apart
  | question _ _ _ _ _ _ _ ih => intro apart; exact ih apart
  | pollAsk key written reached _ _ ih => intro apart; exact (cancelClosed_asksKeep cfg).pollAsk reached.logsEnded (ih apart) key written
  | handAnswer key session life number reached _ _ ih =>
    intro apart
    exact (ih apart).withNotices reached.logsEnded key _ (Notices.handAnswer_grows session life number)
      fun ended => handAnswer_closed_stays _ _ _ ended
  | answer key number text reached ih =>
    intro apart; exact (cancelClosed_asksKeep cfg).answer reached.logsEnded (ih apart) key number text
  | closeAsked env ready now lost reached ih =>
    intro apart; exact (cancelClosed_asksKeep cfg).closeAsked reached.logsEnded (ih apart) env ready now lost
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
  | resume _ _ _ _ _ => intro _ e mem; cases mem

/-! ## What a cancel of a running task does -/

/-- A cancel of a key whose task runs: the queue marks each running task of the key, and the
run ends the current life of the key's notices. -/
theorem tellCancel_running (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (ended : s.LogsEnded)
    (key : Key) (runs : s.cancelsRunning key = true) :
    (∀ e ∈ (s.tellCancel cfg env key).queue.running, e.task.key = key → e.cancelled = true)
      ∧ Notices.closed ((s.tellCancel cfg env key).noticesOf cfg key) = true := by
  have found : s.queue.queued.find? (·.task.key == key) = none := by
    simp only [cancelsRunning, Bool.and_eq_true, Option.isNone_iff_eq_none] at runs
    exact runs.1
  have running : s.queue.running.any (·.task.key == key) = true := by
    simp only [cancelsRunning, Bool.and_eq_true] at runs
    exact runs.2
  unfold PipelineState.tellCancel
  dsimp only
  rw [runs]
  simp only [↓reduceIte]
  refine ⟨fun e mem its => ?_, ?_⟩
  · change e ∈ (s.withQueue cfg env (cancel (s.queueEnv cfg env) s.queue key).1).queue.running at mem
    rw [withQueue_running, QueueState.cancel_running _ s.queue key found running] at mem
    obtain ⟨r, _, rfl⟩ := List.mem_map.mp mem
    by_cases isKey : (r.task.key == key) = true
    · simp [isKey]
    · simp only [isKey, Bool.false_eq_true, ↓reduceIte] at its ⊢
      simp at isKey
      exact absurd its isKey
  · rw [readNotices_noticesOf, withNotices_noticesOf (ended.withQueue cfg env _) _ _ _ Notices.close_grows]
    simp only [↓reduceIte]
    exact Notices.closed_close _

/-- After a cancel marked a running task, in every later state of the invocation in which it
runs, when the ids `uuid4` made in the invocation do not collide: a take of the task's notices
hands nothing, and a round of its function's iteration hands nothing and ends. -/
theorem Reachable.cancelled_ask {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) {e : QueueEntry}
    (mem : e ∈ s.queue.running) (mark : e.cancelled = true) (session : String) (point : NoticePoint) :
    Notices.ask session (s.noticesOf cfg e.task.key) = (s.noticesOf cfg e.task.key, [], true)
      ∧ Notices.take session point (s.noticesOf cfg e.task.key) = (s.noticesOf cfg e.task.key, []) := by
  have ended := h.cancel_closed apart e mem mark
  exact ⟨by simp [Notices.ask, ended], Notices.take_closed _ _ _ ended⟩

/-- A marked task's end: the queue records the result its runner returned, as the runner
returned it, and the run appends the journal row of that result to the journal's log, of which
the bytes the outside answers reach the disk (`PipelineEnv.written`), all of them when the
append returns, from the task's notices log as it is and the life of its emitted rows that began
in the invocation (`rowOf`); and the
queue holds no task of its id afterwards, for a marked task is not retried. A task that ends
`deferred` has no result recorded. -/
theorem Reachable.done_marked {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (env : PipelineEnv) {id : String} {outcome : Outcome}
    (waitS : Duration) {e : QueueEntry} (found : s.queue.running.find? (·.task.id == id) = some e)
    (mark : e.cancelled = true) (plain : outcome.stop ≠ Stop.deferred) :
    (s.withQueue cfg env (Contraagent.done cfg.queue (s.queueEnv cfg env) env.now s.queue id outcome waitS)).journal
        = s.journal.append [cfg.format.render (s.rowOf cfg env (QueueState.doneResult e outcome))] env.written
      ∧ ∀ other ∈ (s.withQueue cfg env (Contraagent.done cfg.queue (s.queueEnv cfg env) env.now s.queue id outcome waitS)).queue.queued
          ++ (s.withQueue cfg env (Contraagent.done cfg.queue (s.queueEnv cfg env) env.now s.queue id outcome waitS)).queue.running,
          other.task.id ≠ e.task.id := by
  have queue := h.components.queue
  have mem : e ∈ s.queue.running := List.mem_of_find?_eq_some found
  obtain ⟨_, ⟨rest, log, quiet⟩, none⟩ :=
    QueueState.done_result cfg.queue (s.queueEnv cfg env) env.now s.queue id outcome waitS found plain (.inr mark)
  refine ⟨?_, ?_⟩
  · unfold PipelineState.withQueue
    rw [addedEvents_of (rest := rest ++ [.result (QueueState.doneResult e outcome) e.attempt]) (by rw [log]; simp)]
    simp only [List.reverse_append, List.reverse_cons, List.reverse_nil, List.nil_append, List.singleton_append,
      List.foldl_cons]
    rw [handleAll_journal cfg env _ _ fun event mem => quiet event (List.mem_reverse.mp mem)]
    rfl
  · have alone := none (.inr mark) (queue.held_known (.inl ⟨e, List.mem_append_right _ mem, rfl⟩))
      (queue.running_alone mem)
    have woken := withQueue_queue cfg env s
      (Contraagent.done cfg.queue (s.queueEnv cfg env) env.now s.queue id outcome waitS)
    intro other held
    rcases List.mem_append.mp held with queued | running
    · obtain ⟨old, kept, task, _, _⟩ := woken.queued_from other queued
      rw [← task]
      exact alone old (List.mem_append_left _ kept)
    · rw [woken.running] at running
      exact alone other (List.mem_append_right _ running)

/-- Once the queue holds a task's result, waiting to finish or finished, it holds no task of
the task's key, queued or running, for the rest of the invocation, when the ids `uuid4` made in
it do not collide: every task of the key it holds is the one the graph made, of one id, and the
queue holds a task of an id in one place at most. So no take or ask of the key's notices happens
after a task's end in the invocation that ran it: each is made only while a task of the key
runs. -/
theorem Reachable.ended_not_held {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) {r : TaskResult}
    (ended : (∃ p ∈ s.queue.settling, p.result = r) ∨ QueueEvent.finished r ∈ s.queue.log) :
    ∀ e ∈ s.queue.queued ++ s.queue.running, e.task.key ≠ r.task.key := by
  intro e mem same
  have wired := h.wired apart
  have queue := h.components.queue
  have rDrawn : (r.task.id, r.task.key) ∈ PipelineState.drawn ids := by
    rcases ended with ⟨p, held, rfl⟩ | told
    · exact (wired.given.settling p held).1.2.1.drawn
    · exact (wired.given.log _ told).1.2.1.drawn
  have eDrawn : (e.task.id, e.task.key) ∈ PipelineState.drawn ids := by
    rcases List.mem_append.mp mem with queued | running
    · exact (wired.given.queued e queued).2.1.drawn
    · exact (wired.given.running e running).2.1.drawn
  have pairs := eq_of_nodup_map (·.2) h.keys_drawn eDrawn rDrawn same
  simp only [Prod.mk.injEq] at pairs
  have bound := (queue.idsOnce r.task.id).2
  have atMost : knownBound s.queue r.task.id ≤ 1 := by unfold knownBound; split <;> omega
  have heldHere : 1 ≤ s.queue.queued.countP (·.task.id == r.task.id) + s.queue.running.countP (·.task.id == r.task.id) := by
    rcases List.mem_append.mp mem with queued | running
    · have : 0 < s.queue.queued.countP (·.task.id == r.task.id) :=
        List.countP_pos_iff.mpr ⟨e, queued, by simp [pairs.1]⟩
      omega
    · have : 0 < s.queue.running.countP (·.task.id == r.task.id) :=
        List.countP_pos_iff.mpr ⟨e, running, by simp [pairs.1]⟩
      omega
  have endedHere : 1 ≤ s.queue.settling.countP (·.result.task.id == r.task.id) + finishedOf r.task.id s.queue.log := by
    rcases ended with ⟨p, held, rfl⟩ | told
    · have : 0 < s.queue.settling.countP (·.result.task.id == p.result.task.id) :=
        List.countP_pos_iff.mpr ⟨p, held, by simp⟩
      omega
    · have : 0 < finishedOf r.task.id s.queue.log := List.countP_pos_iff.mpr ⟨_, told, by simp⟩
      omega
  unfold idCount at bound
  simp only [List.countP_nil, Nat.add_zero] at bound
  omega

end PipelineState

/-- info: 'Contraagent.PipelineState.Reachable.cancel_closed' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.cancel_closed

end Contraagent
