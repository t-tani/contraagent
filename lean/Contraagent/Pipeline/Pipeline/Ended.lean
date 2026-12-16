import Contraagent.Pipeline.Pipeline.Cancel
import Contraagent.Dispatch.Queue.Queued

/-!
# A task's end ends its notices for the rest of the invocation

The run ends the current life of a task's notices log as the queue reports the task's end
(`ended`, `noticeStep`): of a task that ran, and of a task that a resume skipped, whose `queued`
event began a new life of the log; and as the queue reports its deferral (`deferred`). The log then
stays closed for the rest of the invocation (`Reachable.ended_closed`, of each key `endedKey`
tells of). Only a task of the key that is queued begins a new life, and a key's
`queued` event comes before its end (`Reachable.queued_first`) and once at most in an invocation
(`Reachable.queued_once`); nothing else opens a log, and the notices the run writes as it handles
the end of a task, those it held for the task (`place`), keep the log closed.

So a notice of flow code to a task whose end the queue reported adds no notice to its log
(`Reachable.ended_notify`): it is refused for a life that ended, or `reused` for an id whose notice
in the life the id takes effect in has another text, and recorded with its id and what the log
keeps of its text; or, when that life holds a notice of its id with the same text, it changes
nothing and its ticket is that notice's: of a task a resume skipped, the notice of the id that the
life of its record holds. A refused notice has no number: the notices the log numbers stay as they
were, and every row that hands a notice hands one the log numbers
(`Notices.Reachable.handedBy_sent`), so no session of any life is ever handed it. While the log is
closed, no take, no round of a Python task's iteration and no handing of an answer hands anything.
The notice changes nothing but the task's notices log and `notes`, and, as the run reads the log,
what it read and the driver's waits for the outcomes it knows (`readNotices`): not the rest of the
driver, the queue, the journal or the emitted rows.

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

/-- A log that tells of the result, the end, the deferral or the asked end of a task of `key`
tells of a task of the key as queued. -/
theorem queued_of_ends {log : List QueueEvent} (first : QueuedFirst log) {event : QueueEvent} {key : Key}
    (mem : event ∈ log) (ends : event.endsKey = some key) : 1 ≤ queuedOf key log := by
  obtain ⟨later, earlier, is⟩ := List.append_of_mem mem
  rw [is] at first
  obtain ⟨task, its, told⟩ := first.of_split key (QueueEvent.endsKey_follows ends)
  have below : earlier <:+ log := ⟨later ++ [event], by rw [is]; simp⟩
  have := queuedOf_pos told its
  have := queuedOf_suffix key below
  omega

/-- A log that tells of a task's end tells of a task of its key as queued. -/
theorem queued_of_ended {log : List QueueEvent} (first : QueuedFirst log) {r : TaskResult} {a : Nat}
    (mem : QueueEvent.ended r a ∈ log) : 1 ≤ queuedOf r.task.key log :=
  queued_of_ends first mem rfl

/-- Whether a log tells of the end of a task of `key`, as `endedKey` reads the queue's log: it
holds the `ended` or the `deferred` event of a task of the key. -/
theorem endedKey_iff (s : PipelineState) (key : Key) :
    s.endedKey key = true ↔ (∃ r a, QueueEvent.ended r a ∈ s.queue.log ∧ r.task.key = key)
      ∨ ∃ task c, QueueEvent.deferred task c ∈ s.queue.log ∧ task.key = key := by
  unfold endedKey
  constructor
  · intro told
    obtain ⟨event, mem, its⟩ := List.any_eq_true.mp told
    cases event with
    | ended r a => exact .inl ⟨r, a, mem, by simpa using its⟩
    | deferred task c => exact .inr ⟨task, c, mem, by simpa using its⟩
    | _ => simp at its
  · rintro (⟨r, a, mem, its⟩ | ⟨task, c, mem, its⟩)
    · exact List.any_eq_true.mpr ⟨_, mem, by simp [its]⟩
    · exact List.any_eq_true.mpr ⟨_, mem, by simp [its]⟩

/-! ## The notices log of a task that ended -/

/-- Every key whose task's end the queue's log tells of, by its `ended` or its `deferred` event
(`endedKey`), has its notices log closed. -/
def EndedClosed (cfg : PipelineConfig) (s : PipelineState) : Prop :=
  ∀ key, s.endedKey key = true → Notices.closed (s.noticesOf cfg key) = true

/-- What the run does with the events a call of the queue added, the oldest first, to the notices
log `L` of `key`, when the log the events are added to is `log` and both are below a log `fin`
that tells of each key as queued once at most, before its end: a log that was closed when `log`
told of the end or the deferral of a task of the key, or that such an event among the events
closes, stays closed. -/
theorem endedClosed_fold (key : Key) {fin : List QueueEvent} (first : QueuedFirst fin) (once : queuedOf key fin ≤ 1)
    {events : List QueueEvent} {L next : List NoticeRow} (steps : NoticeSteps key events L next) :
    ∀ (log : List QueueEvent), events.reverse ++ log <:+ fin →
      (((∃ r a, QueueEvent.ended r a ∈ log ∧ r.task.key = key)
          ∨ ∃ task c, QueueEvent.deferred task c ∈ log ∧ task.key = key) → Notices.closed L = true) →
      ((∃ r a, QueueEvent.ended r a ∈ events.reverse ++ log ∧ r.task.key = key)
          ∨ ∃ task c, QueueEvent.deferred task c ∈ events.reverse ++ log ∧ task.key = key) →
      Notices.closed next = true := by
  induction steps with
  | nil =>
    intro log _ before told
    exact before (by simpa using told)
  | @cons e rest L mid next placed _ ih =>
    intro log within before told
    have within' : rest.reverse ++ e :: log <:+ fin := by simpa using within
    have below : e :: log <:+ fin := (List.suffix_append _ _).trans within'
    have shift : (e :: rest).reverse ++ log = rest.reverse ++ e :: log := by simp
    rw [shift] at told
    refine ih (e :: log) within' (fun ends => ?_) told
    refine placed.keeps (Notices.closed · = true)
      (fun _ _ _ _ _ _ _ over => by rw [Notices.notify_closed]; exact over) ?_
    -- An event of `log` that ends a task of the key keeps the log closed: `e` is no second event
    -- that tells of a task of the key as queued.
    have stays : ∀ old : QueueEvent, old ∈ log → old.endsKey = some key → Notices.closed L = true →
        Notices.closed (noticeStep key L e) = true := by
      intro old held oldKey closed
      cases e with
      | queued task =>
        simp only [noticeStep]
        split
        · rename_i same
          have firstLog : QueuedFirst log := first.suffix ((List.suffix_cons _ _).trans below)
          have earlier : 1 ≤ queuedOf key log := queued_of_ends firstLog held oldKey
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
    rcases ends with ⟨r, a, mem, its⟩ | ⟨task, c, mem, its⟩
    · rcases List.mem_cons.mp mem with here | old
      · subst here
        simp only [noticeStep, its, ↓reduceIte]
        exact Notices.closed_close _
      · exact stays _ old (by simp [QueueEvent.endsKey, its]) (before (.inl ⟨r, a, old, its⟩))
    · rcases List.mem_cons.mp mem with here | old
      · subst here
        simp only [noticeStep, its, ↓reduceIte]
        exact Notices.closed_close _
      · exact stays _ old (by simp [QueueEvent.endsKey, its]) (before (.inr ⟨task, c, old, its⟩))

/-- A call of the queue whose log grows from the run's, below a log that tells of each key as
queued once at most, before its end, with what the run does with the events it added. -/
theorem EndedClosed.withQueue {cfg : PipelineConfig} {s : PipelineState} (h : EndedClosed cfg s)
    (ended : s.LogsEnded) (env : PipelineEnv) {q : QueueState} (grew : s.queue.log <:+ q.log)
    {fin : List QueueEvent} (final : q.log <:+ fin) (first : QueuedFirst fin) (once : ∀ key, queuedOf key fin ≤ 1) :
    EndedClosed cfg (s.withQueue cfg env q) := by
  intro key told
  rw [endedKey_iff, withQueue_log] at told
  have split := addedEvents_suffix grew
  refine endedClosed_fold key first (once _) (withQueue_noticesOf cfg env s ended q key) s.queue.log
    (by rw [← split]; exact final) (fun ends => h key ((endedKey_iff s key).mpr ends)) ?_
  rw [← split]
  exact told

/-- A change of the notices log of one key that keeps it closed. -/
theorem EndedClosed.withNotices {cfg : PipelineConfig} {s : PipelineState} (h : EndedClosed cfg s)
    (ended : s.LogsEnded) (key : Key) (change : List NoticeRow → List NoticeRow) (grows : ∀ log, log <+: change log)
    (keeps : Notices.closed (s.noticesOf cfg key) = true → Notices.closed (change (s.noticesOf cfg key)) = true) :
    EndedClosed cfg (s.withNotices cfg key change) := by
  intro other told
  rw [withNotices_noticesOf ended _ _ _ grows]
  split
  · rename_i same
    subst same
    exact keeps (h _ told)
  · exact h other told

/-- A cancel of the driver, as the run gives it to the queue. -/
theorem EndedClosed.tellCancel {cfg : PipelineConfig} {s : PipelineState} (h : EndedClosed cfg s)
    (ended : s.LogsEnded) (env : PipelineEnv) (key : Key) {fin : List QueueEvent}
    (final : (s.tellCancel cfg env key).queue.log <:+ fin) (first : QueuedFirst fin)
    (once : ∀ key, queuedOf key fin ≤ 1) :
    EndedClosed cfg (s.tellCancel cfg env key) := by
  have grew : s.queue.log <:+ (cancel (s.queueEnv cfg env) s.queue key).1.log := by
    cases found : s.queue.queued.find? (·.task.key == key) with
    | some e => exact (QueueState.cancel_queued _ s.queue key found).1.log
    | none =>
      cases runs : s.queue.running.any (·.task.key == key) with
      | true => rw [QueueState.cancel_running _ s.queue key found runs]; exact List.suffix_refl _
      | false => rw [QueueState.cancel_idle _ s.queue key found runs]; exact List.suffix_refl _
  unfold PipelineState.tellCancel at final ⊢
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

theorem EndedClosed.cancelTask {cfg : PipelineConfig} {s : PipelineState} (h : EndedClosed cfg s)
    (ended : s.LogsEnded) (env : PipelineEnv) (key : Key) (reason : String) {fin : List QueueEvent}
    (final : (s.cancelTask cfg env key reason).1.queue.log <:+ fin) (first : QueuedFirst fin)
    (once : ∀ key, queuedOf key fin ≤ 1) : EndedClosed cfg (s.cancelTask cfg env key reason).1 := by
  revert final
  exact cancelTask_induct (fun t => t.queue.log <:+ fin → EndedClosed cfg t) (fun _ => h) fun c final =>
    EndedClosed.tellCancel (s := { s with cancels := c }) h (ended.same rfl rfl) env key final first once

theorem EndedClosed.cancelOne {cfg : PipelineConfig} {s : PipelineState} (h : EndedClosed cfg s)
    (ended : s.LogsEnded) (env : PipelineEnv) (key : Key) {fin : List QueueEvent}
    (final : (s.cancelOne cfg env key).queue.log <:+ fin) (first : QueuedFirst fin)
    (once : ∀ key, queuedOf key fin ≤ 1) : EndedClosed cfg (s.cancelOne cfg env key) :=
  h.cancelTask ended env key unawaitedReason final first once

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
  have grew := cancelEach_log cfg env
    ((newer s.driver.sent driver.sent).filter (fun key => (s.cancelOf cfg key).isSome) ++ newer s.driver.cancels driver.cancels
      ++ driver.toCancel.drop s.driver.toCancel.length)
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
    exact EndedClosed.drive (s := { s with graph := (s.graphCall call decl unit asked after).1, made := env.task :: s.made }) h
      (ended.same rfl rfl) env _ _ first once

/-- An answer and a change of the driver about the questions keep closed the notices log of every
task that ended. -/
theorem endedClosed_asksKeep (cfg : PipelineConfig) : AsksKeep cfg (EndedClosed cfg) :=
  ⟨fun _ _ _ h => h, fun _ key _ _ ended h =>
    h.withNotices ended key _ (Notices.sendAnswer_grows _ _ _ _) fun c => sendAnswer_closed_stays _ _ _ _ c,
    wakeAnswered_of fun _ _ _ h => h⟩

/-- In every state a run reaches, when the ids `uuid4` made in the current invocation do not
collide, every key whose task's end or deferral the queue's log tells of has its notices log
closed. -/
theorem Reachable.ended_closed {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) : EndedClosed cfg s := by
  revert apart
  induction h with
  | start => intro _ key told; simp [PipelineState.endedKey, initial] at told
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
    intro apart other told
    rw [poll_noticesOf]
    have same : (s.poll cfg key).queue = s.queue := by
      unfold PipelineState.poll
      split
      · rfl
      · split <;> rfl
    unfold PipelineState.endedKey at told
    rw [same] at told
    exact ih apart other told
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
  | awaitOutcome env call i note reached held holds ih =>
    intro apart
    have next := Reachable.awaitOutcome env call i note reached held holds
    exact (ih apart).drive reached.logsEnded env _ _ next.components.queue.queued_first (next.queued_once apart)
  | @deadline _ _ s env call seconds reached ih =>
    intro apart
    have next := Reachable.deadline env call seconds reached
    rcases deadline_cases cfg env s call seconds with eq | ⟨time, fresh, eq⟩ <;> rw [eq] at next ⊢
    · exact ih apart
    · exact (ih apart).drive reached.logsEnded env _ _ next.components.queue.queued_first (next.queued_once apart)
  | clock env reached ih =>
    intro apart
    have next := Reachable.clock env reached
    exact (ih apart).drive reached.logsEnded env _ _ next.components.queue.queued_first (next.queued_once apart)
  | attach env reached ih =>
    intro apart
    have next := Reachable.attach env reached
    exact (ih apart).drive reached.logsEnded env _ _ next.components.queue.queued_first (next.queued_once apart)
  | dueRecorded env reached ih =>
    intro apart
    have next := Reachable.dueRecorded env reached
    exact (ih apart).drive reached.logsEnded env _ _ next.components.queue.queued_first (next.queued_once apart)
  | readNotices key reached ih => intro apart; exact ih apart
  | cancelTask env key reason reached held ih =>
    intro apart
    have next := Reachable.cancelTask env key reason reached held
    exact (ih apart).cancelTask reached.logsEnded env key reason (List.suffix_refl _) next.components.queue.queued_first
      (next.queued_once apart)
  | resume _ _ _ _ _ => intro _ key told; simp [PipelineState.resume, PipelineState.endedKey] at told

/-! ## A notice to a task that ended -/

/-- A notice of flow code to a task whose end the queue's log tells of, in a state a run reaches
when the ids `uuid4` made in the current invocation do not collide, adds no notice to the task's
notices log, whose life ended: the log is closed, and the send appends the notice refused for a
life that ended, or refused `reused` for an id whose notice in the life the id takes effect in
(`noticeLife`) has another text, each with its id and with what the log keeps of its text under the
cap of the task's kind; or, when that life holds a notice of the id with the same text, it changes
nothing and its ticket is that notice's (`Notices.named`): of a task a resume skipped, the notice
of the id that the life of its record holds. The run keeps the notice with its ticket for flow code
(`notes`). The notices the log numbers stay as they were, the log stays closed, and while it is
closed a take hands nothing. The send changes nothing but the task's notices log and `notes`, and
of the driver only its waits for an outcome, which the run's read of the log ends (`readNotices`),
and the outcomes that read gives the flow code, with the `Arrivals` it wakes
(`FlowDriverState.DecidedOnly`): not another key's notices log, the queue, the journal or the emitted
rows. -/
theorem Reachable.ended_notify {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) {r : TaskResult} {a : Nat}
    (ended : QueueEvent.ended r a ∈ s.queue.log) (id : Option String) (text : String) :
    Notices.closed (s.noticesOf cfg r.task.key) = true
      ∧ ((∃ reason, (reason = .ended ∨ reason = .reused)
            ∧ (s.notify cfg r.task.key id text).noticesOf cfg r.task.key = s.noticesOf cfg r.task.key
              ++ [.refused reason (Notices.recorded text (cfg.maxLength r.task.key)).1
                (Notices.recorded text (cfg.maxLength r.task.key)).2 none id]
            ∧ (s.notify cfg r.task.key id text).notes = s.notes ++ [⟨r.task.key, id, text, some (.error reason)⟩])
        ∨ ((s.notify cfg r.task.key id text).noticesOf cfg r.task.key = s.noticesOf cfg r.task.key
            ∧ ∃ l i record ticket, s.noticeLife cfg r.task.key = some l ∧ id = some i
              ∧ Notices.named l i (s.noticesOf cfg r.task.key) = some (record, ticket)
              ∧ (s.notify cfg r.task.key id text).notes = s.notes ++ [⟨r.task.key, id, text, some ticket⟩]))
      ∧ Notices.notices ((s.notify cfg r.task.key id text).noticesOf cfg r.task.key)
          = Notices.notices (s.noticesOf cfg r.task.key)
      ∧ Notices.closed ((s.notify cfg r.task.key id text).noticesOf cfg r.task.key) = true
      ∧ (∀ session point, (Notices.take session point ((s.notify cfg r.task.key id text).noticesOf cfg r.task.key)).2 = [])
      ∧ (∀ other, other ≠ r.task.key → (s.notify cfg r.task.key id text).noticesOf cfg other = s.noticesOf cfg other)
      ∧ FlowDriverState.DecidedOnly s.driver (s.notify cfg r.task.key id text).driver
      ∧ (s.notify cfg r.task.key id text).queue = s.queue
      ∧ (s.notify cfg r.task.key id text).journal = s.journal ∧ (s.notify cfg r.task.key id text).emitted = s.emitted := by
  have closed := h.ended_closed apart r.task.key ((endedKey_iff s _).mpr (.inl ⟨r, a, ended, rfl⟩))
  have writes := holds_of_ended ended
  have log := notify_noticesOf (cfg := cfg) h.logsEnded r.task.key r.task.key id text writes
  have notes := notify_notes cfg s r.task.key id text writes
  simp only [↓reduceIte] at log
  have parts : FlowDriverState.DecidedOnly s.driver (s.notify cfg r.task.key id text).driver
      ∧ (s.notify cfg r.task.key id text).queue = s.queue
      ∧ (s.notify cfg r.task.key id text).journal = s.journal ∧ (s.notify cfg r.task.key id text).emitted = s.emitted := by
    rcases notify_cases cfg s r.task.key id text with is | is <;> rw [is] <;> exact ⟨rfl, rfl, rfl, rfl⟩
  have others : ∀ other, other ≠ r.task.key → (s.notify cfg r.task.key id text).noticesOf cfg other = s.noticesOf cfg other :=
    fun other differ => by
      simp [notify_noticesOf h.logsEnded r.task.key other id text writes, Ne.symm differ]
  rcases Notices.notify_ended (s.noticeLife cfg r.task.key) id text (cfg.maxNotices r.task.key) (cfg.maxLength r.task.key)
      (s.noticesOf cfg r.task.key) closed with ⟨reason, which, is⟩ | ⟨same, l, i, record, hl, hi, found⟩
  · rw [is] at log notes
    have stays : Notices.closed ((s.notify cfg r.task.key id text).noticesOf cfg r.task.key) = true := by
      rw [log, Notices.closed_append_row, closed]
      rfl
    refine ⟨closed, .inl ⟨reason, which, log, notes⟩, ?_, stays,
      fun session point => by rw [Notices.take_closed _ _ _ stays], others, parts⟩
    rw [log, Notices.notices_append]
    simp [Notices.noticesFrom]
  · rw [same] at log
    refine ⟨closed, .inr ⟨log, l, i, record, _, hl, hi, found, notes⟩, by rw [log], by rw [log]; exact closed,
      fun session point => by rw [log, Notices.take_closed _ _ _ closed], others, parts⟩

end PipelineState

/-- info: 'Contraagent.PipelineState.Reachable.ended_notify' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.ended_notify

end Contraagent
