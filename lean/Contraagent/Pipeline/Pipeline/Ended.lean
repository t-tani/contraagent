import Contraagent.Pipeline.Pipeline.Cancel
import Contraagent.Dispatch.Queue.Queued

/-!
# A task's end ends its notices for the rest of the invocation

The run ends the current life of a task's notices log as the queue reports the task's end
(`ended`, `noticeStep`): of a task that ran, and of a task that a resume skipped, whose `queued`
event began a new life of the log. The log then stays closed for the rest of the invocation
(`Reachable.ended_closed`). Only a task of the key that is queued begins a new life, and a key's
`queued` event comes before its end (`Reachable.queued_first`) and once at most in an invocation
(`Reachable.queued_once`); a notice of flow code begins a new life only while the queue's log
tells of no task of the key as queued; and nothing else opens a log.

So a notice of flow code to a task whose end the queue reported is refused, for a life that
ended, and recorded with what the log keeps of its text (`Reachable.ended_notify_refused`). A
refused notice has no number: the notices the log numbers stay as they were, and every row that
hands a notice hands one the log numbers (`Notices.Reachable.handedBy_sent`), so no session of
any life is ever handed it. While the log is closed, no take, no round of a Python task's
iteration and no handing of an answer hands anything. The notice changes nothing but the task's
notices log: not the driver, the queue, the journal or the emitted rows, so nothing the flow
reads.

The theorems assume of the outside what the run's other theorems do: the ids `uuid4` made in the
current invocation do not collide.
-/

namespace Contraagent

/-- What a log says of the order of its events, the part of it below any events says. -/
theorem QueuedFirst.suffix : ∀ {log : List QueueEvent}, QueuedFirst log → ∀ {part : List QueueEvent}, part <:+ log →
    QueuedFirst part
  | [], _, part, below => by rw [List.suffix_nil.mp below]; trivial
  | _ :: _, h, part, below => by
    rcases List.suffix_cons_iff.mp below with same | lower
    · rw [same]; exact h
    · exact QueuedFirst.suffix h.2 lower

namespace PipelineState

/-- A log that tells of a task's end tells of a task of its key as queued. -/
theorem queued_of_ended {log : List QueueEvent} (first : QueuedFirst log) {r : TaskResult} {a : Nat}
    (mem : QueueEvent.ended r a ∈ log) : 1 ≤ queuedOf r.task.key log := by
  obtain ⟨later, earlier, is⟩ := List.append_of_mem mem
  rw [is] at first
  obtain ⟨task, its, told⟩ := first.of_split r.task.key rfl
  have below : earlier <:+ log := ⟨later ++ [QueueEvent.ended r a], by rw [is]; simp⟩
  have := queuedOf_pos told its
  have := queuedOf_suffix r.task.key below
  omega

/-! ## The notices log of a task that ended -/

/-- Every key whose task's end the queue's log tells of has its notices log closed. -/
def EndedClosed (cfg : PipelineConfig) (s : PipelineState) : Prop :=
  ∀ r a, QueueEvent.ended r a ∈ s.queue.log → Notices.closed (s.noticesOf cfg r.task.key) = true

/-- What the run does with the events a call of the queue added, the oldest first, to the notices
log `L` of `key`, when the log the events are added to is `log` and both are below a log `fin`
that tells of each key as queued once at most, before its end: a log that was closed when `log`
told of the end of a task of the key, or that an end among the events closes, stays closed. -/
theorem endedClosed_fold (key : Key) {fin : List QueueEvent} (first : QueuedFirst fin) (once : queuedOf key fin ≤ 1) :
    ∀ (events log : List QueueEvent) (L : List NoticeRow), events.reverse ++ log <:+ fin →
      ((∃ r a, QueueEvent.ended r a ∈ log ∧ r.task.key = key) → Notices.closed L = true) →
      (∃ r a, QueueEvent.ended r a ∈ events.reverse ++ log ∧ r.task.key = key) →
      Notices.closed (events.foldl (noticeStep key) L) = true := by
  intro events
  induction events with
  | nil =>
    intro log L _ before told
    exact before (by simpa using told)
  | cons e rest ih =>
    intro log L within before told
    simp only [List.foldl_cons]
    have within' : rest.reverse ++ e :: log <:+ fin := by simpa using within
    have below : e :: log <:+ fin := (List.suffix_append _ _).trans within'
    refine ih (e :: log) _ within' (fun ⟨r, a, mem, its⟩ => ?_) (by simpa using told)
    rcases List.mem_cons.mp mem with here | old
    · subst here
      simp only [noticeStep, its, ↓reduceIte]
      exact Notices.closed_close _
    · have closed := before ⟨r, a, old, its⟩
      cases e with
      | queued task =>
        simp only [noticeStep]
        split
        · -- A second event that tells of a task of the key as queued: there is none.
          rename_i same
          have firstLog : QueuedFirst log := first.suffix ((List.suffix_cons _ _).trans below)
          have earlier : 1 ≤ queuedOf key log := its ▸ queued_of_ended firstLog old
          have here : queuedOf key [QueueEvent.queued task] = 1 := by simp [queuedOf, same]
          have split := queuedOf_append key [QueueEvent.queued task] log
          simp only [List.cons_append, List.nil_append] at split
          have := queuedOf_suffix key below
          omega
        · exact closed
      | ended r' a' =>
        simp only [noticeStep]
        split
        · exact Notices.closed_close _
        · exact closed
      | deferred task cause =>
        simp only [noticeStep]
        split
        · exact Notices.closed_close _
        · exact closed
      | _ => exact closed

/-- A call of the queue whose log grows from the run's, below a log that tells of each key as
queued once at most, before its end, with what the run does with the events it added. -/
theorem EndedClosed.withQueue {cfg : PipelineConfig} {s : PipelineState} (h : EndedClosed cfg s)
    (ended : s.LogsEnded) (env : PipelineEnv) {q : QueueState} (grew : s.queue.log <:+ q.log)
    {fin : List QueueEvent} (final : q.log <:+ fin) (first : QueuedFirst fin) (once : ∀ key, queuedOf key fin ≤ 1) :
    EndedClosed cfg (s.withQueue cfg env q) := by
  intro r a mem
  rw [withQueue_log] at mem
  rw [withQueue_noticesOf cfg env s ended]
  have split := addedEvents_suffix grew
  refine endedClosed_fold r.task.key first (once _) _ s.queue.log _ (by rw [← split]; exact final)
    (fun ⟨r', a', old, its⟩ => by rw [← its]; exact h r' a' old) ⟨r, a, by rw [← split]; exact mem, rfl⟩

/-- A change of the notices log of one key that keeps it closed. -/
theorem EndedClosed.withNotices {cfg : PipelineConfig} {s : PipelineState} (h : EndedClosed cfg s)
    (ended : s.LogsEnded) (key : Key) (change : List NoticeRow → List NoticeRow) (grows : ∀ log, log <+: change log)
    (keeps : Notices.closed (s.noticesOf cfg key) = true → Notices.closed (change (s.noticesOf cfg key)) = true) :
    EndedClosed cfg (s.withNotices cfg key change) := by
  intro r a mem
  rw [withNotices_noticesOf ended _ _ _ grows]
  split
  · rename_i same
    subst same
    exact keeps (h r a mem)
  · exact h r a mem

/-- A cancel of the driver, as the run gives it to the queue. -/
theorem EndedClosed.cancelOne {cfg : PipelineConfig} {s : PipelineState} (h : EndedClosed cfg s)
    (ended : s.LogsEnded) (env : PipelineEnv) (key : Key) {fin : List QueueEvent}
    (final : (s.cancelOne cfg env key).queue.log <:+ fin) (first : QueuedFirst fin)
    (once : ∀ key, queuedOf key fin ≤ 1) :
    EndedClosed cfg (s.cancelOne cfg env key) := by
  have grew : s.queue.log <:+ (cancel (s.queueEnv cfg env) s.queue key).1.log := by
    cases found : s.queue.queued.find? (·.task.key == key) with
    | some e => exact (QueueState.cancel_queued _ s.queue key found).1.log
    | none =>
      cases runs : s.queue.running.any (·.task.key == key) with
      | true => rw [QueueState.cancel_running _ s.queue key found runs]; exact List.suffix_refl _
      | false => rw [QueueState.cancel_idle _ s.queue key found runs]; exact List.suffix_refl _
  unfold PipelineState.cancelOne at final ⊢
  dsimp only at final ⊢
  have queued : (cancel (s.queueEnv cfg env) s.queue key).1.log <:+ fin := by
    rw [← withQueue_log cfg env s]
    split at final
    · exact final
    · exact final
  have after := h.withQueue ended env grew queued first once
  split
  · exact after.withNotices (ended.withQueue cfg env _) key _ Notices.close_grows fun _ => Notices.closed_close _
  · exact after

theorem EndedClosed.cancelEach {cfg : PipelineConfig} (env : PipelineEnv) {fin : List QueueEvent}
    (first : QueuedFirst fin) (once : ∀ key, queuedOf key fin ≤ 1) :
    ∀ (keys : List Key) (s : PipelineState), EndedClosed cfg s → s.LogsEnded →
      (keys.foldl (PipelineState.cancelOne cfg env) s).queue.log <:+ fin →
      EndedClosed cfg (keys.foldl (PipelineState.cancelOne cfg env) s) := by
  intro keys
  induction keys with
  | nil => intro s h _ _; exact h
  | cons key rest ih =>
    intro s h ended final
    simp only [List.foldl_cons] at final ⊢
    have one := h.cancelOne ended env key ((cancelEach_log cfg env rest _).trans final) first once
    exact ih _ one (ended.cancelOne cfg env key) final

theorem EndedClosed.drive {cfg : PipelineConfig} {s : PipelineState} (h : EndedClosed cfg s)
    (ended : s.LogsEnded) (env : PipelineEnv) (driver : FlowDriverState) (made : List Task)
    (first : QueuedFirst (s.drive cfg env driver made).queue.log)
    (once : ∀ key, queuedOf key (s.drive cfg env driver made).queue.log ≤ 1) :
    EndedClosed cfg (s.drive cfg env driver made) := by
  unfold PipelineState.drive at first once ⊢
  dsimp only at first once ⊢
  refine EndedClosed.cancelEach env first once _ _ ?_ (((ended.same (t := (s.withDriver cfg env driver)) rfl rfl).withQueue
    cfg env _)) (List.suffix_refl _)
  refine EndedClosed.withQueue (s := (s.withDriver cfg env driver)) h (ended.same rfl rfl) env
    (QueueState.Arrived.extend _ _ _).toMoved.log ?_ first once
  have grew := cancelEach_log cfg env (newer s.driver.cancels driver.cancels)
    ((s.withDriver cfg env driver : PipelineState).withQueue cfg env
      (extend ((s.withDriver cfg env driver : PipelineState).queueEnv cfg env) s.queue
        (made.filter fun task => (newer s.driver.sent driver.sent).contains task.key)))
  rw [withQueue_log] at grew
  exact grew

theorem EndedClosed.taskCall {cfg : PipelineConfig} {s : PipelineState} (h : EndedClosed cfg s)
    (ended : s.LogsEnded) (env : PipelineEnv) (call : Option FlowCallPath)
    (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key)
    (first : QueuedFirst (s.taskCall cfg env call decl unit asked after).queue.log)
    (once : ∀ key, queuedOf key (s.taskCall cfg env call decl unit asked after).queue.log ≤ 1) :
    EndedClosed cfg (s.taskCall cfg env call decl unit asked after) := by
  unfold PipelineState.taskCall at first once ⊢
  dsimp only at first once ⊢
  revert first once
  split
  · intro _ _; exact h
  · intro first once
    exact EndedClosed.drive (s := { s with graph := (s.graphCall call decl unit asked after).1 }) h
      (ended.same rfl rfl) env _ _ first once

/-- An answer and a change of the driver about the questions keep closed the notices log of every
task that ended. -/
theorem endedClosed_asksKeep (cfg : PipelineConfig) : AsksKeep cfg (EndedClosed cfg) :=
  ⟨fun _ _ _ h => h, fun _ key _ _ ended h =>
    h.withNotices ended key _ (Notices.sendAnswer_grows _ _ _ _) fun c => sendAnswer_closed_stays _ _ _ _ c,
    wakeAnswered_of fun _ _ _ h => h⟩

/-- In every state a run reaches, when the ids `uuid4` made in the current invocation do not
collide, every key whose task's end the queue's log tells of has its notices log closed. -/
theorem Reachable.ended_closed {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) : EndedClosed cfg s := by
  revert apart
  induction h with
  | start => intro _ r a mem; cases mem
  | @called _ ids s env call decl unit asked after node reached made decided ih =>
    intro apart
    have old := ih (List.nodup_cons.mp (by simpa using apart) |>.2)
    have next := Reachable.called env call decl unit asked after node reached made decided
    exact old.taskCall reached.logsEnded env call decl unit asked after next.components.queue.queued_first
      (next.queued_once apart)
  | @refused _ _ s env call decl unit asked after why reached refused ih =>
    intro apart
    have next := Reachable.refused env call decl unit asked after why reached refused
    exact (ih apart).taskCall reached.logsEnded env call decl unit asked after next.components.queue.queued_first
      (next.queued_once apart)
  | createTop env reached ih =>
    intro apart
    have next := Reachable.createTop env reached
    exact (ih apart).drive reached.logsEnded env _ _ next.components.queue.queued_first (next.queued_once apart)
  | create env up reached held ih =>
    intro apart
    have next := Reachable.create env up reached held
    exact (ih apart).drive reached.logsEnded env _ _ next.components.queue.queued_first (next.queued_once apart)
  | wait env call key reached holds ih =>
    intro apart
    have next := Reachable.wait env call key reached holds
    exact (ih apart).drive reached.logsEnded env _ _ next.components.queue.queued_first (next.queued_once apart)
  | waited env call stop past reached ih =>
    intro apart
    have next := Reachable.waited env call stop past reached
    exact (ih apart).drive reached.logsEnded env _ _ next.components.queue.queued_first (next.queued_once apart)
  | give env reached ih =>
    intro apart
    have next := Reachable.give env reached
    exact (ih apart).drive reached.logsEnded env _ _ next.components.queue.queued_first (next.queued_once apart)
  | cancelled env call reached ih =>
    intro apart
    have next := Reachable.cancelled env call reached
    exact (ih apart).drive reached.logsEnded env _ _ next.components.queue.queued_first (next.queued_once apart)
  | ended env call how reached ih =>
    intro apart
    have next := Reachable.ended env call how reached
    exact (ih apart).drive reached.logsEnded env _ _ next.components.queue.queued_first (next.queued_once apart)
  | closeStuck env ready reached ih =>
    intro apart
    have next := Reachable.closeStuck env ready reached
    exact (ih apart).drive reached.logsEnded env _ _ next.components.queue.queued_first (next.queued_once apart)
  | endStuck env ready reached ih =>
    intro apart
    have next := Reachable.endStuck env ready reached
    exact (ih apart).drive reached.logsEnded env _ _ next.components.queue.queued_first (next.queued_once apart)
  | cancelRest env reached ih =>
    intro apart
    have next := Reachable.cancelRest env reached
    exact (ih apart).drive reached.logsEnded env _ _ next.components.queue.queued_first (next.queued_once apart)
  | closeRest env reached ih =>
    intro apart
    have next := Reachable.closeRest env reached
    exact (ih apart).drive reached.logsEnded env _ _ next.components.queue.queued_first (next.queued_once apart)
  | iterate env call key reached holds ih =>
    intro apart
    have next := Reachable.iterate env call key reached holds
    exact (ih apart).drive reached.logsEnded env _ _ next.components.queue.queued_first (next.queued_once apart)
  | nextRow env call id reached ih =>
    intro apart
    have next := Reachable.nextRow env call id reached
    exact (ih apart).drive reached.logsEnded env _ _ next.components.queue.queued_first (next.queued_once apart)
  | closeRows env id reached ih =>
    intro apart
    have next := Reachable.closeRows env id reached
    exact (ih apart).drive reached.logsEnded env _ _ next.components.queue.queued_first (next.queued_once apart)
  | arrivals env call sources reached holds ih =>
    intro apart
    have next := Reachable.arrivals env call sources reached holds
    exact (ih apart).drive reached.logsEnded env _ _ next.components.queue.queued_first (next.queued_once apart)
  | addSource env id source reached holds ih =>
    intro apart
    have next := Reachable.addSource env id source reached holds
    exact (ih apart).drive reached.logsEnded env _ _ next.components.queue.queued_first (next.queued_once apart)
  | nextArrival env call id reached ih =>
    intro apart
    have next := Reachable.nextArrival env call id reached
    exact (ih apart).drive reached.logsEnded env _ _ next.components.queue.queued_first (next.queued_once apart)
  | closeArrivals env id reached ih =>
    intro apart
    have next := Reachable.closeArrivals env id reached
    exact (ih apart).drive reached.logsEnded env _ _ next.components.queue.queued_first (next.queued_once apart)
  | started env key reached starts ih =>
    intro apart
    have next := Reachable.started env key reached starts
    exact (ih apart).drive reached.logsEnded env _ _ next.components.queue.queued_first (next.queued_once apart)
  | @pass _ _ s env reached ih =>
    intro apart
    have next := Reachable.pass env reached
    have first := next.components.queue.queued_first
    have once := next.queued_once apart
    rw [withQueue_log] at first once
    exact (ih apart).withQueue reached.logsEnded env (QueueState.Arrived.pass _ _ _ _).toMoved.log
      (List.suffix_refl _) first once
  | @done _ _ s env id outcome waitS reached own unskipped plain launch settled asks ih =>
    intro apart
    have next := Reachable.done env id outcome waitS reached own unskipped plain launch settled asks
    have first := next.components.queue.queued_first
    have once := next.queued_once apart
    rw [withQueue_log] at first once
    exact (ih apart).withQueue reached.logsEnded env (QueueState.Moved.done _ _ _ _ _ _ _).log
      (List.suffix_refl _) first once
  | @giveUp _ _ s env reached ih =>
    intro apart
    have next := Reachable.giveUp env reached
    have first := next.components.queue.queued_first
    have once := next.queued_once apart
    rw [withQueue_log] at first once
    exact (ih apart).withQueue reached.logsEnded env (QueueState.Arrived.giveUp _ _).toMoved.log
      (List.suffix_refl _) first once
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
    intro apart r a mem
    rw [poll_noticesOf]
    have same : (s.poll cfg key).queue = s.queue := by
      unfold PipelineState.poll
      split
      · rfl
      · split <;> rfl
    rw [same] at mem
    exact ih apart r a mem
  | personNotice key text reached ih =>
    intro apart
    exact (ih apart).withNotices reached.logsEnded key _ (Notices.send_grows _ _ _ _)
      fun ended => send_closed_stays _ _ _ _ ended
  | @notify _ _ s key text reached ih =>
    -- The queue's log tells of a task that ended as queued: the notice begins no new life.
    intro apart r a mem
    change QueueEvent.ended r a ∈ s.queue.log at mem
    unfold PipelineState.notify
    rw [withNotices_noticesOf reached.logsEnded _ _ _ (notifyChange_grows cfg s key text)]
    split
    · rename_i same
      subst same
      have told := queued_of_ended reached.components.queue.queued_first mem
      unfold PipelineState.notifyChange
      rw [ite_eq_right (show ¬queuedOf r.task.key s.queue.log = 0 by omega)]
      exact send_closed_stays _ _ _ _ (ih apart r a mem)
    · exact ih apart r a mem
  | reserve _ _ _ _ ih => intro apart; exact ih apart
  | settle _ _ _ _ ih => intro apart; exact ih apart
  | question _ _ _ _ _ _ _ ih => intro apart; exact ih apart
  | pollAsk key written reached _ _ ih =>
    intro apart; exact (endedClosed_asksKeep cfg).pollAsk reached.logsEnded (ih apart) key written
  | handAnswer key session life number reached _ _ ih =>
    intro apart
    exact (ih apart).withNotices reached.logsEnded key _ (Notices.handAnswer_grows session life number)
      fun ended => handAnswer_closed_stays _ _ _ ended
  | answer key number text reached ih =>
    intro apart; exact (endedClosed_asksKeep cfg).answer reached.logsEnded (ih apart) key number text
  | closeAsked env ready now lost reached ih =>
    intro apart; exact (endedClosed_asksKeep cfg).closeAsked reached.logsEnded (ih apart) env ready now lost
  | iterateAsks env call key reached holds ih =>
    intro apart
    have next := Reachable.iterateAsks env call key reached holds
    exact (ih apart).drive reached.logsEnded env _ _ next.components.queue.queued_first (next.queued_once apart)
  | nextAsk env call id reached ih =>
    intro apart
    have next := Reachable.nextAsk env call id reached
    exact (ih apart).drive reached.logsEnded env _ _ next.components.queue.queued_first (next.queued_once apart)
  | closeAsks env id reached ih =>
    intro apart
    have next := Reachable.closeAsks env id reached
    exact (ih apart).drive reached.logsEnded env _ _ next.components.queue.queued_first (next.queued_once apart)
  | resume _ _ _ _ _ => intro _ r a mem; simp [PipelineState.resume] at mem

/-! ## A notice to a task that ended -/

/-- A notice of flow code to a task whose end the queue's log tells of, in a state a run reaches
when the ids `uuid4` made in the current invocation do not collide, is refused for a life that
ended: the task's notices log is closed, the send appends the refused notice, with what the log
keeps of its text under the cap of the task's kind, and the log stays closed. The refused notice
has no number, so the notices the log numbers stay as they were, and no row ever hands it; while
the log is closed, a take hands nothing. The send changes nothing but the task's notices log: not
the driver, the queue, the journal or the emitted rows. -/
theorem Reachable.ended_notify_refused {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) {r : TaskResult} {a : Nat}
    (ended : QueueEvent.ended r a ∈ s.queue.log) (text : String) :
    Notices.closed (s.noticesOf cfg r.task.key) = true
      ∧ (s.notify cfg r.task.key text).noticesOf cfg r.task.key = s.noticesOf cfg r.task.key
          ++ [.refused .ended (Notices.recorded text (cfg.maxLength r.task.key)).1
            (Notices.recorded text (cfg.maxLength r.task.key)).2 none]
      ∧ Notices.notices ((s.notify cfg r.task.key text).noticesOf cfg r.task.key)
          = Notices.notices (s.noticesOf cfg r.task.key)
      ∧ Notices.closed ((s.notify cfg r.task.key text).noticesOf cfg r.task.key) = true
      ∧ (∀ session point, (Notices.take session point ((s.notify cfg r.task.key text).noticesOf cfg r.task.key)).2 = [])
      ∧ (s.notify cfg r.task.key text).driver = s.driver ∧ (s.notify cfg r.task.key text).queue = s.queue
      ∧ (s.notify cfg r.task.key text).journal = s.journal ∧ (s.notify cfg r.task.key text).emitted = s.emitted := by
  have closed := h.ended_closed apart r a ended
  have told := queued_of_ended h.components.queue.queued_first ended
  have sent : (s.notify cfg r.task.key text).noticesOf cfg r.task.key = s.noticesOf cfg r.task.key
      ++ [.refused .ended (Notices.recorded text (cfg.maxLength r.task.key)).1
        (Notices.recorded text (cfg.maxLength r.task.key)).2 none] := by
    unfold PipelineState.notify
    rw [withNotices_noticesOf h.logsEnded _ _ _ (notifyChange_grows cfg s r.task.key text)]
    simp only [↓reduceIte]
    unfold PipelineState.notifyChange
    rw [ite_eq_right (show ¬queuedOf r.task.key s.queue.log = 0 by omega)]
    simp [Notices.send, Notices.refusal, closed, Notices.refuse]
  have stays : Notices.closed ((s.notify cfg r.task.key text).noticesOf cfg r.task.key) = true := by
    rw [sent, Notices.closed_append_row, closed]
    rfl
  refine ⟨closed, sent, ?_, stays, fun session point => by rw [Notices.take_closed _ _ _ stays], rfl, rfl, rfl, rfl⟩
  rw [sent, Notices.notices_append]
  simp [Notices.noticesFrom]

end PipelineState

/-- info: 'Contraagent.PipelineState.Reachable.ended_notify_refused' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.ended_notify_refused

end Contraagent
