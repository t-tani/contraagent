import Contraagent.Pipeline.Pipeline.Asks
import Contraagent.Pipeline.Pipeline.RunSpend
import Contraagent.Pipeline.Pipeline.Held
import Contraagent.Dispatch.Queue.Out

/-!
# A task that waits for an answer

The tool `ask` never waits. A run of a task whose agent ended its turn while a question of its
life had no answer ends with the stop `asked` and the question's number, and the runner promises
that the life began in the invocation, goes on and holds the question (`StopsAsked`). The queue
queues the task again, first, marked as waiting for that answer (`QueueEntry.waits`); no pass
starts it while it waits, and it holds no slot, though it keeps its claims and its conflicts. The run's send of an answer wakes the task in the
same step, once the notices log holds the answer (`sendAnswer`, `wakeAnswered`), and the run's
handling of the asked end wakes it at once when flow code answered meanwhile (`handle`). A pass
then runs it again, its attempt going on. When the flow is quiescent and only answers may let a
queued task start (`closes`), the run answers with no value, in the order of the queue, the
question each waiting task waits for (`closeAsked`); an append that fails changes nothing.

`Reachable.awaits` is the invariant the other theorems rest on (`Awaits`). Of every task the queue
holds, queued or running, its key's notices log is open unless a cancel marked the task; and of a
task whose attempt asked question `n`, the life of its key's emitted rows that began in the
invocation goes on and holds question `n`, and the key's notices log holds an answer to it exactly
when the answer reached the task (`AnswerKept`). An asked end adds such a task, which the run wakes
at once when the answer is there (`Awaits.asked`); a send of an answer appends an answer and wakes,
in the same step, the queued tasks that wait for it, and no running task waits for one
(`Awaits.sendAnswer`); every other change of a notices log appends rows that begin no life, end
none and answer nothing while the queue holds a task of the key (`Awaits.withNotices`): a notice of
flow code begins a new life only of a key the queue's log tells of no task of as queued
(`Awaits.notify`). A call of the queue keeps it (`Awaits.withQueue`): each task the queue holds
after the call comes from a task of its key the run held, or is new, waits for no answer and was
queued in the call (`Came`, from the queue's `Kept`, `Moved` and `done_from`); and the call reports
no event that begins a new life of the key of a task held before and after it, or ends its emitted
life or its notices (`touches_queued`). A key is queued once in an invocation
(`Reachable.queued_once`), and the queue holds no task of the key of a task its log tells of ended
or deferred (`ends_unheld`): the events of a key are of one id (`LogOk.keyed`), and a task the queue
ended or deferred left it for good (`Contraagent.Reachable.ends_out`, from
`Contraagent.Reachable.deferred_out`: every deferral the queue reports finishes the task's result,
`KeepsOut`, and the queue holds or has finished each id once, `IdsOnce`).

`Reachable.waiting_unanswered`: no queued task waits for a question that has an answer.
`Reachable.continued_answered`: a task runs again after a question only once the answer is in its
notices log. `sendAnswer_wakes`, `closeOne_wakes`, `Reachable.answer_wakes`,
`Reachable.pollAsk_wakes`, `Reachable.answered_wakes`: the step that leaves an answer to the
question a queued task waits for in the notices log clears its waiting mark, and a pass may start
the task at any time (`Contraagent.Reachable.startable_of_answered`).

`Reachable.waiting_holds_nothing`: a queued task, and so a task that waits for an answer, does not
run and holds no reservation under the run spend cap, so it holds no slot; the queue's bound on the
tasks that run (`Contraagent.Reachable.running_le`) and the run's bound on what it spent
(`Reachable.runSpent_le`) count only running tasks and reservations held, and keep their
statements. It keeps its claims and its conflicts: no two tasks that run or wait hold one name past
its capacity (`Contraagent.ReachableWithin.capacity`) or conflict (`Contraagent.ReachableApart.apart_both`).

`Reachable.no_deadlock`: when the run closes the questions, each question a waiting task waits for
whose append does not fail gets an answer, the task no longer waits and may start now, and no flow
call is closed first. The close comes also when a queued task cannot start only for a claim or a
conflict a waiting task holds, as when the task whose result a flow call awaits before it answers
conflicts with the waiting one, or the starvation guard holds a task back for such a task
(`waitsForAnswers`, `Contraagent.free_of_none_running`), and never while a task could begin an
attempt now (`closes_none_startable`): the key of a queued task is open in the driver (`Reachable.queued_open`), so
`FlowDriverState.closeStuck` closes nothing (`FlowDriverState.closeStuck_waits_for_open`). A flow
call that awaits the result of the task it must answer gets it after the task reads `no_answer`.
`close_never_stops`, `afterPass_waiting`: then the queue's loop makes another pass or waits for
answers, and it never stops while a queued task waits.

`answerFailed_waits`, `pollAsk_lost_waits`, `Reachable.closeAsked_lost_waits`: an answer whose
append fails changes neither the queue nor the notices logs, so its task still waits, its key's log
holds no answer to the question, and a later close answers it.

A flow call that awaits the outcome of a notice to a waiting task waits for the task too: the close
of the questions reads no such wait, and the task's handing of the notice or its end answers it
(`Pipeline/Pipeline/Known.lean`).

A resume after an invocation that ended while a task waited for an answer runs the task again:
`Reachable.running_unfinished` and `Reachable.running_not_skipped`
(`Pipeline/Pipeline/Unfinished.lean`) speak of the tasks that run or wait for an answer.

The theorems that speak of every state an invocation reaches assume of the outside what the run's
other theorems do: the ids `uuid4` made in the invocation do not collide.
-/

namespace Contraagent

variable {cause : CancelCause}

namespace PipelineState

open QueueState

/-! ## What a notices log holds of an answer -/

/-- Rows that begin no life, end none, and are no answer of flow code sent. -/
def QuietRows (rows : List NoticeRow) : Prop :=
  ∀ row ∈ rows, row ≠ .reopened ∧ row ≠ .closed ∧ ∀ text a id, row ≠ .sent .flow text (some a) id

theorem quietRows_nil : QuietRows [] := fun _ mem => nomatch mem

theorem answerOf_isSome (life n : Nat) (log : List NoticeRow) :
    (Notices.answerOf life n log).isSome = true ↔ (⟨.flow, Notices.life log, some (life, n)⟩ : Notice) ∈ Notices.notices log := by
  constructor
  · intro some_
    obtain ⟨m, found⟩ := Option.isSome_iff_exists.mp some_
    exact List.mem_of_getElem? (Notices.answerOf_some found).2
  · intro mem
    cases found : Notices.answerOf life n log with
    | some _ => rfl
    | none =>
      obtain ⟨i, at_⟩ := List.mem_iff_getElem?.mp mem
      exact absurd at_ (Notices.answerOf_none found i)

theorem mem_noticesFrom (first : Nat) (sender : NoticeSender) (a : Option (Nat × Nat)) :
    ∀ rows : List NoticeRow, NoticeRow.reopened ∉ rows →
      ((⟨sender, first, a⟩ : Notice) ∈ Notices.noticesFrom first rows ↔ ∃ text id, NoticeRow.sent sender text a id ∈ rows)
  | [] => by simp [Notices.noticesFrom]
  | row :: rest => by
    intro noLife
    have restNo : NoticeRow.reopened ∉ rest := fun m => noLife (List.mem_cons_of_mem _ m)
    have ih := mem_noticesFrom first sender a rest restNo
    cases row with
    | sent s t a' i =>
      simp only [Notices.noticesFrom, List.mem_cons, Notice.mk.injEq, true_and, ih, NoticeRow.sent.injEq]
      constructor
      · rintro (⟨rfl, rfl⟩ | ⟨text, id, mem⟩)
        · exact ⟨t, i, .inl ⟨rfl, rfl, rfl, rfl⟩⟩
        · exact ⟨text, id, .inr mem⟩
      · rintro ⟨text, id, ⟨rfl, rfl, rfl, rfl⟩ | mem⟩
        · exact .inl ⟨rfl, rfl⟩
        · exact .inr ⟨text, id, mem⟩
    | reopened => exact absurd List.mem_cons_self noLife
    | handed => simp [Notices.noticesFrom, ih]
    | refused => simp [Notices.noticesFrom, ih]
    | closed => simp [Notices.noticesFrom, ih]
    | answered => simp [Notices.noticesFrom, ih]

/-- Rows that begin no life add an answer to question `n` of the emitted life `life` exactly when
one of them is one. -/
theorem answer_append (life n : Nat) (log rows : List NoticeRow) (noLife : NoticeRow.reopened ∉ rows) :
    (Notices.answerOf life n (log ++ rows)).isSome = true
      ↔ (Notices.answerOf life n log).isSome = true ∨ ∃ text id, NoticeRow.sent .flow text (some (life, n)) id ∈ rows := by
  rw [answerOf_isSome, answerOf_isSome, Notices.notices_append, Notices.life_append, life_one rows noLife,
    Nat.add_zero, List.mem_append, mem_noticesFrom _ _ _ rows noLife]

theorem answer_quiet (life n : Nat) (log rows : List NoticeRow) (quiet : QuietRows rows) :
    (Notices.answerOf life n (log ++ rows)).isSome = (Notices.answerOf life n log).isSome := by
  have noLife : NoticeRow.reopened ∉ rows := fun mem => (quiet _ mem).1 rfl
  apply Bool.eq_iff_iff.mpr
  rw [answer_append life n log rows noLife]
  constructor
  · rintro (old | ⟨text, id, mem⟩)
    · exact old
    · exact absurd rfl ((quiet _ mem).2.2 text _ id)
  · exact .inl

theorem foldl_ends_quiet : ∀ (rows : List NoticeRow) (c : Bool), (∀ row ∈ rows, row ≠ .reopened ∧ row ≠ .closed) →
    rows.foldl Notices.ends c = c
  | [], _, _ => rfl
  | row :: rest, c, quiet => by
    have one : Notices.ends c row = c := by
      have := quiet row List.mem_cons_self
      cases row <;> simp_all [Notices.ends]
    simp only [List.foldl_cons, one]
    exact foldl_ends_quiet rest c fun r mem => quiet r (List.mem_cons_of_mem _ mem)

theorem closed_quiet (log rows : List NoticeRow) (quiet : QuietRows rows) :
    Notices.closed (log ++ rows) = Notices.closed log := by
  unfold Notices.closed
  rw [List.foldl_append]
  exact foldl_ends_quiet rows _ fun row mem => ⟨(quiet row mem).1, (quiet row mem).2.1⟩

theorem take_quiet (session : String) (point : NoticePoint) (log : List NoticeRow) :
    ∃ rows, (Notices.take session point log).1 = log ++ rows ∧ QuietRows rows := by
  unfold Notices.take
  split
  · exact ⟨[], by simp, quietRows_nil⟩
  · dsimp only
    split
    · exact ⟨[], by simp, quietRows_nil⟩
    · exact ⟨[_], rfl, by simp [QuietRows]⟩

theorem ask_quiet (session : String) (log : List NoticeRow) :
    ∃ rows, (Notices.ask session log).1 = log ++ rows ∧ QuietRows rows := by
  rw [(Notices.ask_take session log).1]
  exact take_quiet session .read log

theorem send_quiet (sender : NoticeSender) (text : String) (maxNotices maxLength : Option Nat) (log : List NoticeRow) :
    ∃ rows, (Notices.send sender text maxNotices maxLength log).1 = log ++ rows ∧ QuietRows rows := by
  unfold Notices.send
  split
  · exact ⟨[_], rfl, by simp [QuietRows]⟩
  · unfold Notices.refuse
    cases sender
    · exact ⟨[], by simp, quietRows_nil⟩
    · exact ⟨[_], rfl, by simp [QuietRows]⟩

theorem notify_quiet (l : Option Nat) (id : NoticeId) (text : String) (maxNotices maxLength : Option Nat)
    (log : List NoticeRow) :
    ∃ rows, (Notices.notify l id text maxNotices maxLength log).1 = log ++ rows ∧ QuietRows rows := by
  rcases Notices.notify_shapes l id text maxNotices maxLength log with same | ⟨_, _, _, more⟩ | ⟨_, more⟩
  · exact ⟨[], by simp [same], quietRows_nil⟩
  · exact ⟨[_], more, by simp [QuietRows]⟩
  · exact ⟨[_], more, by simp [QuietRows]⟩

/-- The notices the run places for a key are quiet rows. -/
theorem Placed.quietRows {log next : List NoticeRow} (h : Placed log next) :
    ∃ rows, next = log ++ rows ∧ QuietRows rows := by
  obtain ⟨added, is, rows⟩ := h.appends
  refine ⟨added, is, fun row mem => ?_⟩
  rcases rows row mem with ⟨_, _, rfl⟩ | ⟨_, _, _, _, rfl⟩ <;> simp

theorem handAnswer_quiet (session : String) (life question : Nat) (log : List NoticeRow) :
    ∃ rows, (Notices.handAnswer session life question log).1 = log ++ rows ∧ QuietRows rows := by
  unfold Notices.handAnswer
  split
  · exact ⟨[], by simp, quietRows_nil⟩
  · split
    · exact ⟨[], by simp, quietRows_nil⟩
    · split
      · exact ⟨[], by simp, quietRows_nil⟩
      · exact ⟨[_], rfl, by simp [QuietRows]⟩

/-! ## The events of a key -/

/-- Whether an event of the queue tells of a task of `key` queued, ended or deferred: as the run
handles it, it begins a new life of the key's notices, or ends the key's emitted life and its
notices. -/
def _root_.Contraagent.QueueEvent.touches (key : Key) : QueueEvent → Bool
  | .queued task => task.key == key
  | .ended r _ => r.task.key == key
  | .deferred task _ => task.key == key
  | _ => false

/-- Events none of which touches `key`, with the notices the run placed as it handled them, append
quiet rows to the key's log. -/
theorem NoticeSteps.quiet {key : Key} {events : List QueueEvent} {log next : List NoticeRow}
    (h : NoticeSteps key events log next) (quiet : ∀ event ∈ events, event.touches key = false) :
    ∃ rows, next = log ++ rows ∧ QuietRows rows := by
  induction h with
  | nil => exact ⟨[], by simp, quietRows_nil⟩
  | @cons event rest log mid next placed _ ih =>
    have one : noticeStep key log event = log := by
      have := quiet event List.mem_cons_self
      cases event <;> simp_all [noticeStep, QueueEvent.touches]
    rw [one] at placed
    obtain ⟨first, isFirst, quietFirst⟩ := placed.quietRows
    obtain ⟨later, isLater, quietLater⟩ := ih fun e mem => quiet e (List.mem_cons_of_mem _ mem)
    refine ⟨first ++ later, by rw [isLater, isFirst, List.append_assoc], fun row mem => ?_⟩
    rcases List.mem_append.mp mem with old | new
    · exact quietFirst row old
    · exact quietLater row new

/-- A key's notices log is open after events that end no life of it, with the notices the run
placed as it handled them, when it was open or one of them begins a new life of it. -/
theorem NoticeSteps.opened {key : Key} {events : List QueueEvent} {log next : List NoticeRow}
    (h : NoticeSteps key events log next)
    (only : ∀ event ∈ events, event.touches key = true → ∃ task, event = .queued task)
    (opened : Notices.closed log = false ∨ ∃ task, task.key = key ∧ QueueEvent.queued task ∈ events) :
    Notices.closed next = false := by
  induction h with
  | nil =>
    rcases opened with opened | ⟨_, _, mem⟩
    · exact opened
    · cases mem
  | @cons event rest log mid next placed _ ih =>
    refine ih (fun e mem => only e (List.mem_cons_of_mem _ mem)) ?_
    have keep : Notices.closed (noticeStep key log event) = false ∨
        ∃ task, task.key = key ∧ QueueEvent.queued task ∈ rest := by
      by_cases its : event.touches key = true
      · obtain ⟨task, rfl⟩ := only _ List.mem_cons_self its
        have same : task.key = key := by simpa [QueueEvent.touches] using its
        left
        simp only [noticeStep, same, ↓reduceIte, Notices.reopen]
        split
        · rw [Notices.closed_append_row]; rfl
        · rename_i was; simpa using was
      · have one : noticeStep key log event = log := by
          cases event <;> simp_all [noticeStep, QueueEvent.touches]
        rw [one]
        rcases opened with opened | ⟨task, tkey, mem⟩
        · exact .inl opened
        · rcases List.mem_cons.mp mem with here | there
          · subst here
            simp [QueueEvent.touches, tkey] at its
          · exact .inr ⟨task, tkey, there⟩
    rcases keep with open_ | later
    · left
      exact placed.keeps (Notices.closed · = false)
        (fun _ _ _ _ _ _ _ was => by rw [Notices.notify_closed]; exact was) open_
    · exact .inr later

/-! ## A key the queue holds keeps its logs -/

/-- Of a log: the events of one key are of one task id. -/
def Keyed (log : List QueueEvent) : Prop :=
  ∀ a ∈ log, ∀ b ∈ log, a.task.key = b.task.key → a.task.id = b.task.id

/-- Of a queue its functions reach, whose log is a part of a log whose events of one key are of
one id: no task the queue holds is of the key of a task its log tells of ended or deferred. -/
theorem ends_unheld {cfg : QueueConfig} {q : QueueState} (reached : Contraagent.Reachable cfg q)
    {fin : List QueueEvent} (final : q.log <:+ fin) (keyed : Keyed fin) {event : QueueEvent} (mem : event ∈ q.log)
    (ends : (∃ r a, event = .ended r a) ∨ ∃ task c, event = .deferred task c) :
    ∀ e ∈ q.queued ++ q.running, e.task.key ≠ event.task.key := by
  intro e held same
  obtain ⟨task, tid, tkey, told⟩ := reached.accepted e held
  have ids := keyed _ (final.subset told) _ (final.subset mem) (by show task.key = _; rw [tkey, same])
  exact reached.ends_out mem ends e held (by rw [← tid]; exact ids)

/-- The events a call of the queue adds that touch the key of a task it holds after the call are
the `queued` events of the tasks it was given. -/
theorem touches_queued {cfg : QueueConfig} {q : QueueState} (reached : Contraagent.Reachable cfg q)
    {fin : List QueueEvent} (final : q.log <:+ fin) (keyed : Keyed fin) {e : QueueEntry} (held : e ∈ q.queued ++ q.running)
    {event : QueueEvent} (mem : event ∈ q.log) (touch : event.touches e.task.key = true) : ∃ task, event = .queued task := by
  cases event with
  | queued task => exact ⟨task, rfl⟩
  | ended r a =>
    have apart := ends_unheld reached final keyed mem (.inl ⟨r, a, rfl⟩) e held
    simp only [QueueEvent.touches, beq_iff_eq] at touch
    exact absurd touch.symm apart
  | deferred task c =>
    have apart := ends_unheld reached final keyed mem (.inr ⟨task, c, rfl⟩) e held
    simp only [QueueEvent.touches, beq_iff_eq] at touch
    exact absurd touch.symm apart
  | _ => simp [QueueEvent.touches] at touch

/-- The run's handling of an event changes the queue only by the wake of an answer that an
asked end tells of. -/
theorem handle_queue (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (event : QueueEvent)
    (plain : ∀ task n, event ≠ .asked task n) : (handle cfg env s event).queue = s.queue := by
  cases event with
  | start task attempt running slots =>
    simp only [handle]
    split
    · split <;> rfl
    · split <;> rfl
  | asked task n => exact absurd rfl (plain task n)
  | _ => rfl

/-- The run's handling of an event that does not touch `key` keeps the key's emitted rows and its
`polled` entry, when it has one. -/
theorem handle_keyFrame (cfg : PipelineConfig) (env : PipelineEnv) {s : PipelineState} (ended : s.LogsEnded) (key : Key)
    (polled : (s.polled.lookup key).isSome = true) (event : QueueEvent) (quiet : event.touches key = false) :
    (handle cfg env s event).emittedOf cfg key = s.emittedOf cfg key
      ∧ ((handle cfg env s event).polled.lookup key).isSome = true := by
  have begun : s.unbegun cfg key = false := by simp [unbegun, polled]
  cases event with
  | start task attempt running slots =>
    simp only [handle]
    by_cases same : task.key = key
    · subst same
      simp only [begun, Bool.false_and, Bool.false_eq_true, ↓reduceIte]
      exact ⟨rfl, polled⟩
    · have other : ¬ key = task.key := fun eq => same eq.symm
      split
      · split
        · refine ⟨?_, polled⟩
          show (s.withEmitted cfg task.key (Emitted.begin task.fingerprint _)).emittedOf cfg key = _
          rw [emittedOf_change ended cfg task.key key _ (Emitted.begin_prefix _ _)]
          simp [other]
        · exact ⟨rfl, polled⟩
      · split
        · refine ⟨?_, ?_⟩
          · show (s.withEmitted cfg task.key
              (beginRows (cfg.maxEmitted task.key) task (Notices.life (s.noticesOf cfg task.key)))).emittedOf cfg key = _
            rw [emittedOf_change ended cfg task.key key _ (beginRows_prefix _ task _)]
            simp [other]
          · show ((s.beginLife cfg task).polled.lookup key).isSome = true
            simp only [beginLife, withPolled, lookup_set, other, ↓reduceIte]
            exact polled
        · exact ⟨rfl, polled⟩
  | ended r a =>
    have other : ¬ key = r.task.key := fun eq => by simp [QueueEvent.touches, eq] at quiet
    refine ⟨?_, polled⟩
    show (s.finishLife cfg r.task.key).emittedOf cfg key = _
    unfold finishLife
    rw [emittedOf_change ended cfg _ key _ (finishLife_grows s _)]
    simp [other]
  | deferred task c =>
    have other : ¬ key = task.key := fun eq => by simp [QueueEvent.touches, eq] at quiet
    refine ⟨?_, polled⟩
    show (s.finishLife cfg task.key).emittedOf cfg key = _
    unfold finishLife
    rw [emittedOf_change ended cfg _ key _ (finishLife_grows s _)]
    simp [other]
  | asked task n =>
    refine ⟨?_, ?_⟩
    · show (s.wakeAnswered cfg task.key n).emittedOf cfg key = _
      rw [wakeAnswered_shape]; rfl
    · show ((s.wakeAnswered cfg task.key n).polled.lookup key).isSome = true
      rw [wakeAnswered_shape]; exact polled
  | _ => exact ⟨rfl, polled⟩

theorem lifeOf_same {cfg : PipelineConfig} {s t : PipelineState} {key : Key}
    (polled : (t.polled.lookup key).isSome = (s.polled.lookup key).isSome)
    (emitted : t.emittedOf cfg key = s.emittedOf cfg key) : t.lifeOf cfg key = s.lifeOf cfg key := by
  unfold lifeOf
  rw [emitted]
  cases ht : t.polled.lookup key <;> cases hs : s.polled.lookup key <;> simp_all

/-- The queue `t` is `q` after answers came to questions of `key` that `ans` holds of, and to
questions of other keys: of each queued task of `key`, a queued task of `q` with the same task and
question, and the same answer or one that came to a question `ans` holds of. -/
def WokenFor (key : Key) (ans : Nat → Bool) (q t : QueueState) : Prop :=
  t.running = q.running ∧ ∀ e ∈ t.queued, e.task.key = key → ∃ o ∈ q.queued, o.task = e.task ∧ o.question = e.question
    ∧ (o.answered = e.answered ∨ ∃ n, e.question = some n ∧ ans n = true ∧ e.answered = true)

theorem WokenFor.refl (key : Key) (ans : Nat → Bool) (q : QueueState) : WokenFor key ans q q :=
  ⟨rfl, fun e mem _ => ⟨e, mem, rfl, rfl, .inl rfl⟩⟩

theorem WokenFor.trans {key : Key} {ans : Nat → Bool} {q t u : QueueState} (first : WokenFor key ans q t)
    (second : WokenFor key ans t u) : WokenFor key ans q u := by
  refine ⟨second.1.trans first.1, fun e mem its => ?_⟩
  obtain ⟨o, held, task, question, answered⟩ := second.2 e mem its
  obtain ⟨o', held', task', question', answered'⟩ := first.2 o held (by rw [task]; exact its)
  refine ⟨o', held', task'.trans task, question'.trans question, ?_⟩
  rcases answered with same | woken
  · rcases answered' with same' | ⟨n, q', a, t'⟩
    · exact .inl (same'.trans same)
    · exact .inr ⟨n, by rw [← question]; exact q', a, by rw [← same]; exact t'⟩
  · exact .inr woken

theorem WokenFor.wake {key : Key} {ans : Nat → Bool} (q : QueueState) (key' : Key) (number : Nat)
    (allowed : key' = key → ans number = true) : WokenFor key ans q (Contraagent.wake q key' number) := by
  refine ⟨rfl, fun e mem its => ?_⟩
  rw [wake_queued] at mem
  obtain ⟨o, held, rfl⟩ := List.mem_map.mp mem
  refine ⟨o, held, (QueueEntry.answer_task _ _ o).symm, (QueueEntry.answer_question _ _ o).symm, ?_⟩
  by_cases hit : (o.task.key == key' && o.question == some number) = true
  · simp only [QueueEntry.answer, hit, ↓reduceIte] at its ⊢
    simp only [Bool.and_eq_true, beq_iff_eq] at hit
    exact .inr ⟨number, hit.2, allowed (hit.1.symm.trans its), trivial⟩
  · simp only [QueueEntry.answer, hit, Bool.false_eq_true, ↓reduceIte, true_or]

/-- The run's handling of events none of which touches `key`, a key with a `polled` entry, keeps
the key's notices but for quiet rows after them, the notices of flow code with ids it places, its
emitted rows, its `polled` entry and the rows the invocation began with; the queue changes, of the
key's queued tasks, only by answers that came to questions of the key whose answer its notices log
holds. -/
theorem handleAll_keyFrame (cfg : PipelineConfig) (env : PipelineEnv) (key : Key) :
    ∀ (events : List QueueEvent) (s : PipelineState), s.LogsEnded → (s.polled.lookup key).isSome = true →
      (∀ event ∈ events, event.touches key = false) →
      (∃ rows, (events.foldl (handle cfg env) s).noticesOf cfg key = s.noticesOf cfg key ++ rows ∧ QuietRows rows)
        ∧ (events.foldl (handle cfg env) s).emittedOf cfg key = s.emittedOf cfg key
        ∧ ((events.foldl (handle cfg env) s).polled.lookup key).isSome = true
        ∧ (events.foldl (handle cfg env) s).lastRows = s.lastRows
        ∧ WokenFor key (fun n => (Notices.answerOf (s.questionLife cfg key) n (s.noticesOf cfg key)).isSome)
            s.queue (events.foldl (handle cfg env) s).queue
  | [], _, _, polled, _ => ⟨⟨[], by simp, quietRows_nil⟩, rfl, polled, rfl, WokenFor.refl _ _ _⟩
  | event :: rest, s, ended, polled, quiet => by
    simp only [List.foldl_cons]
    have q1 := quiet event List.mem_cons_self
    obtain ⟨em1, pol1⟩ := handle_keyFrame cfg env ended key polled event q1
    have no1 : ∃ rows, (handle cfg env s event).noticesOf cfg key = s.noticesOf cfg key ++ rows ∧ QuietRows rows := by
      have placed := handle_noticesOf cfg env s ended event key
      have one : noticeStep key (s.noticesOf cfg key) event = s.noticesOf cfg key := by
        cases event <;> simp_all [noticeStep, QueueEvent.touches]
      rw [one] at placed
      exact placed.quietRows
    have rows1 := handle_lastRows cfg env s event
    have life1 : (handle cfg env s event).lifeOf cfg key = s.lifeOf cfg key :=
      lifeOf_same (by rw [pol1, polled]) em1
    have ql1 : (handle cfg env s event).questionLife cfg key = s.questionLife cfg key := by
      unfold questionLife; rw [life1, rows1]
    obtain ⟨no, em, pol, rows, woken⟩ := handleAll_keyFrame cfg env key rest _ (ended.handle cfg env event) pol1
      (fun e mem => quiet e (List.mem_cons_of_mem _ mem))
    obtain ⟨rows₁, is₁, quiet₁⟩ := no1
    obtain ⟨rows₂, is₂, quiet₂⟩ := no
    refine ⟨⟨rows₁ ++ rows₂, by rw [is₂, is₁, List.append_assoc], fun row mem => ?_⟩, em.trans em1, pol,
      rows.trans rows1, ?_⟩
    · rcases List.mem_append.mp mem with old | new
      · exact quiet₁ row old
      · exact quiet₂ row new
    rw [ql1, is₁] at woken
    simp only [answer_quiet _ _ _ _ quiet₁] at woken
    refine WokenFor.trans ?_ woken
    by_cases isAsked : ∃ task n, event = .asked task n
    · obtain ⟨task, n, rfl⟩ := isAsked
      show WokenFor key _ s.queue (s.wakeAnswered cfg task.key n).queue
      unfold wakeAnswered
      split
      · rename_i found
        exact WokenFor.wake _ _ _ fun same => by subst same; exact found
      · exact WokenFor.refl _ _ _
    · rw [handle_queue cfg env s event fun task n eq => isAsked ⟨task, n, eq⟩]
      exact WokenFor.refl _ _ _

/-! ## The invariant -/

/-- Of question `n` of the task of `key`, what the run keeps while a task of the key holds it in
its attempt: the life of the key's emitted rows that began in the invocation goes on and holds the
question, and the key's notices log holds an answer to it in its current life exactly when
`answered`. -/
def AnswerKept (cfg : PipelineConfig) (s : PipelineState) (key : Key) (n : Nat) (answered : Bool) : Prop :=
  ∃ life, s.lifeOf cfg key = some life ∧ Emitted.complete life (s.emittedOf cfg key) = false
    ∧ n < (Emitted.asksOf life (s.emittedOf cfg key)).length
    ∧ (Notices.answerOf life n (s.noticesOf cfg key)).isSome = answered

theorem AnswerKept.frame {cfg : PipelineConfig} {s t : PipelineState} {key : Key} {n : Nat} {answered : Bool}
    (h : AnswerKept cfg s key n answered) (notices : t.noticesOf cfg key = s.noticesOf cfg key)
    (emitted : t.emittedOf cfg key = s.emittedOf cfg key) (life : t.lifeOf cfg key = s.lifeOf cfg key) :
    AnswerKept cfg t key n answered := by
  obtain ⟨l, is, open_, within, ans⟩ := h
  exact ⟨l, by rw [life]; exact is, by rw [emitted]; exact open_, by rw [emitted]; exact within,
    by rw [notices]; exact ans⟩

theorem AnswerKept.polled {cfg : PipelineConfig} {s : PipelineState} {key : Key} {n : Nat} {answered : Bool}
    (h : AnswerKept cfg s key n answered) : (s.polled.lookup key).isSome = true := by
  obtain ⟨l, is, _⟩ := h
  unfold lifeOf at is
  cases found : s.polled.lookup key with
  | none => rw [found] at is; cases is
  | some _ => rfl

theorem questionLife_of {cfg : PipelineConfig} {s : PipelineState} {key : Key} {life : Nat}
    (is : s.lifeOf cfg key = some life) : s.questionLife cfg key = life := by
  simp [PipelineState.questionLife, is]

/-- What the run keeps of every task the queue holds, queued or running: its key's notices log is
open, unless a cancel marked the task; and of a task whose attempt asked question `n` and waits for
its answer or got it (`QueueEntry.question`), what `AnswerKept` says, with whether the answer reached
the task (`QueueEntry.answered`). -/
structure Awaits (cfg : PipelineConfig) (s : PipelineState) : Prop where
  opened : ∀ e ∈ s.queue.queued ++ s.queue.running, e.cancelled = false → Notices.closed (s.noticesOf cfg e.task.key) = false
  asks : ∀ e ∈ s.queue.queued ++ s.queue.running, ∀ n, e.question = some n → AnswerKept cfg s e.task.key n e.answered

theorem AnswerKept.quiet {cfg : PipelineConfig} {s t : PipelineState} {key : Key} {n : Nat} {answered : Bool}
    (h : AnswerKept cfg s key n answered) {rows : List NoticeRow}
    (notices : t.noticesOf cfg key = s.noticesOf cfg key ++ rows) (quiet : QuietRows rows)
    (emitted : t.emittedOf cfg key = s.emittedOf cfg key) (life : t.lifeOf cfg key = s.lifeOf cfg key) :
    AnswerKept cfg t key n answered := by
  obtain ⟨l, is, open_, within, ans⟩ := h
  exact ⟨l, by rw [life]; exact is, by rw [emitted]; exact open_, by rw [emitted]; exact within,
    by rw [notices, answer_quiet _ _ _ _ quiet]; exact ans⟩

/-- Where a task that the queue `q` holds after a call comes from, in the run `s` before it: of the
key of a task the run held, with the same mark, or a task the call was given, unmarked, that waits
for no answer, whose `queued` event the call reported; and, of a task whose attempt asked question
`n`, a task the run held of its key asked it, with the same answer. -/
def Came (s : PipelineState) (q : QueueState) (e : QueueEntry) : Prop :=
  ((∃ o ∈ s.queue.queued ++ s.queue.running, o.task.key = e.task.key ∧ o.cancelled = e.cancelled)
    ∨ (e.question = none ∧ e.cancelled = false
      ∧ ∃ task, task.key = e.task.key ∧ QueueEvent.queued task ∈ addedEvents s.queue q))
  ∧ ∀ n, e.question = some n → ∃ o ∈ s.queue.queued ++ s.queue.running, o.task.key = e.task.key
      ∧ o.question = some n ∧ o.answered = e.answered

/-- A call of the queue whose tasks come from the run as `Came` says keeps `Awaits`, when the log of
the queue after it is part of a log `fin` whose events of one key are of one id and which tells of
each key queued once at most. -/
theorem Awaits.withQueue {cfg : PipelineConfig} {s : PipelineState} (h : Awaits cfg s) (ended : s.LogsEnded)
    (env : PipelineEnv) {q : QueueState} (reached : Contraagent.Reachable cfg.queue s.queue)
    (qReached : Contraagent.Reachable cfg.queue q) (grew : s.queue.log <:+ q.log) {fin : List QueueEvent}
    (final : q.log <:+ fin) (keyed : Keyed fin) (once : ∀ key, queuedOf key fin ≤ 1)
    (came : ∀ e ∈ q.queued ++ q.running, Came s q e) : Awaits cfg (s.withQueue cfg env q) := by
  have logIs := addedEvents_suffix grew
  have tReached : Contraagent.Reachable cfg.queue (s.withQueue cfg env q).queue :=
    (withQueue_queue cfg env s q).reachable qReached
  -- Of a key a task of the run held, the call reports no event that touches it.
  have quietOld : ∀ e ∈ q.queued ++ q.running, ∀ o ∈ s.queue.queued ++ s.queue.running, o.task.key = e.task.key →
      ∀ event ∈ addedEvents s.queue q, event.touches e.task.key = false := by
    intro e held o oheld okey event mem
    cases touch : event.touches e.task.key with
    | false => rfl
    | true =>
      exfalso
      have inLog : event ∈ q.log := by rw [logIs]; exact List.mem_append_left _ (List.mem_reverse.mpr mem)
      obtain ⟨task, rfl⟩ := touches_queued qReached final keyed held inLog touch
      have tkey : task.key = e.task.key := by simpa [QueueEvent.touches] using touch
      obtain ⟨told, _, toldKey, toldIn⟩ := reached.accepted o oheld
      have fresh : 1 ≤ queuedOf e.task.key (addedEvents s.queue q).reverse :=
        queuedOf_pos (List.mem_reverse.mpr mem) tkey
      have old : 1 ≤ queuedOf e.task.key s.queue.log := queuedOf_pos toldIn (toldKey.trans okey)
      have split := queuedOf_append e.task.key (addedEvents s.queue q).reverse s.queue.log
      rw [← logIs] at split
      have := queuedOf_suffix e.task.key final
      have := once e.task.key
      omega
  -- Every event the call reports that touches the key of a task it holds is a `queued` event.
  have onlyQueued : ∀ e ∈ q.queued ++ q.running, ∀ event ∈ addedEvents s.queue q, event.touches e.task.key = true →
      ∃ task, event = .queued task := by
    intro e held event mem touch
    have inLog : event ∈ q.log := by rw [logIs]; exact List.mem_append_left _ (List.mem_reverse.mpr mem)
    exact touches_queued qReached final keyed held inLog touch
  -- Of each task the run holds after the call, the task the queue held after the call.
  have origin : ∀ e ∈ (s.withQueue cfg env q).queue.queued ++ (s.withQueue cfg env q).queue.running,
      ∃ e' ∈ q.queued ++ q.running, e'.task = e.task ∧ e'.question = e.question ∧ e'.cancelled = e.cancelled := by
    intro e mem
    rcases List.mem_append.mp mem with queued | running
    · obtain ⟨old, held, task, question, _⟩ := (withQueue_queue cfg env s q).queued_from e queued
      refine ⟨old, List.mem_append_left _ held, task, question, ?_⟩
      rw [qReached.unmarked old held, tReached.unmarked e queued]
    · rw [withQueue_running] at running
      exact ⟨e, List.mem_append_right _ running, rfl, rfl, rfl⟩
  refine ⟨fun e mem unmarked => ?_, fun e mem n asks => ?_⟩
  · obtain ⟨e', held, task, _, mark⟩ := origin e mem
    rw [← task]
    have steps := withQueue_noticesOf cfg env s ended q e'.task.key
    rcases (came e' held).1 with ⟨o, oheld, okey, omark⟩ | ⟨_, _, task', tkey, told⟩
    · obtain ⟨rows, is, quiet⟩ := steps.quiet (quietOld e' held o oheld okey)
      rw [is, closed_quiet _ _ quiet, ← okey]
      exact h.opened o oheld (by rw [omark, mark]; exact unmarked)
    · exact steps.opened (onlyQueued e' held) (.inr ⟨task', tkey, told⟩)
  · obtain ⟨e', held, task, question, _⟩ := origin e mem
    obtain ⟨o, oheld, okey, oasks, _⟩ := (came e' held).2 n (by rw [question]; exact asks)
    have kept := h.asks o oheld n oasks
    have quiet := quietOld e' held o oheld okey
    rw [okey, task] at kept
    rw [task] at quiet
    obtain ⟨no, em, pol, rows, woken⟩ := handleAll_keyFrame cfg env e.task.key (addedEvents s.queue q)
      { s with queue := q } (ended.same rfl rfl) kept.polled quiet
    have life : (s.withQueue cfg env q).lifeOf cfg e.task.key = s.lifeOf cfg e.task.key :=
      lifeOf_same (pol.trans kept.polled.symm) em
    -- The task's answer, as the queue holds it after the call.
    have answered : ∃ o' ∈ q.queued ++ q.running, o'.task = e.task ∧ o'.question = some n
        ∧ (o'.answered = e.answered ∨ (Notices.answerOf (s.questionLife cfg e.task.key) n
            (s.noticesOf cfg e.task.key)).isSome = true ∧ e.answered = true) := by
      rcases List.mem_append.mp mem with queued | running
      · obtain ⟨o', oheld', otask, oquestion, oanswered⟩ := woken.2 e queued rfl
        refine ⟨o', List.mem_append_left _ oheld', otask, by rw [oquestion]; exact asks, ?_⟩
        rcases oanswered with same | ⟨m, mis, ans, yes⟩
        · exact .inl same
        · rw [asks] at mis
          cases mis
          exact .inr ⟨ans, yes⟩
      · rw [withQueue_running] at running
        exact ⟨e, List.mem_append_right _ running, rfl, asks, .inl rfl⟩
    obtain ⟨o', oheld', otask, oasks', oanswered⟩ := answered
    obtain ⟨o'', oheld'', okey'', oasks'', oanswered''⟩ := (came o' oheld').2 n oasks'
    have kept' := h.asks o'' oheld'' n oasks''
    rw [okey'', otask] at kept'
    obtain ⟨l, is, open_, within, ans⟩ := kept'
    obtain ⟨rowsN, isN, quietN⟩ := no
    refine AnswerKept.quiet ⟨l, is, open_, within, ?_⟩ isN quietN em life
    rcases oanswered with same | ⟨found, yes⟩
    · rw [ans, oanswered'', same]
    · rw [yes]
      rw [questionLife_of is] at found
      exact found

/-- A state with the queue, the notices, the emitted rows and the `polled` entries of `s`. -/
theorem Awaits.same {cfg : PipelineConfig} {s t : PipelineState} (h : Awaits cfg s) (queue : t.queue = s.queue)
    (notices : t.notices = s.notices) (emitted : t.emitted = s.emitted) (polled : t.polled = s.polled) : Awaits cfg t := by
  have no : ∀ key, t.noticesOf cfg key = s.noticesOf cfg key := fun key => by simp [noticesOf, noticesLog, notices]
  have em : ∀ key, t.emittedOf cfg key = s.emittedOf cfg key := fun key => by simp [emittedOf, emittedLog, emitted]
  have life : ∀ key, t.lifeOf cfg key = s.lifeOf cfg key := fun key => lifeOf_same (by rw [polled]) (em key)
  refine ⟨fun e mem unmarked => ?_, fun e mem n asks => ?_⟩
  · rw [queue] at mem
    rw [no]
    exact h.opened e mem unmarked
  · rw [queue] at mem
    exact (h.asks e mem n asks).frame (no _) (em _) (life _)

/-- Where the tasks the queue holds after a call come from, by what the queue's own theorems say of
the call: `Moved`, and of each queued task `CameWaiting` or no question, of each running task
`SameRun` or `StartedFrom`. -/
theorem came_of {cfg : QueueConfig} {s : PipelineState} {q : QueueState} (reached : Contraagent.Reachable cfg s.queue)
    (grew : s.queue.log <:+ q.log) (moved : Moved s.queue q)
    (queued : ∀ e ∈ q.queued, CameWaiting s.queue e ∨ e.question = none)
    (running : ∀ e ∈ q.running, (∃ old ∈ s.queue.running, SameRun old e) ∨ StartedFrom s.queue q e) :
    ∀ e ∈ q.queued ++ q.running, Came s q e := by
  have logIs := addedEvents_suffix grew
  have fresh : ∀ {e : QueueEntry}, e.task.id ∉ s.queue.known → ∀ task : Task, task.id = e.task.id →
      QueueEvent.queued task ∈ q.log → QueueEvent.queued task ∈ addedEvents s.queue q := by
    intro e unknown task tid told
    rw [logIs] at told
    rcases List.mem_append.mp told with new | old
    · exact List.mem_reverse.mp new
    · exact absurd (tid ▸ reached.held_known (.inr ⟨task, rfl, old⟩)) unknown
  have known : ∀ {o : QueueEntry}, o ∈ s.queue.queued ++ s.queue.running → o.task.id ∈ s.queue.known :=
    fun held => reached.held_known (.inl ⟨_, held, rfl⟩)
  intro e mem
  rcases List.mem_append.mp mem with qd | rn
  · have second : ∀ n, e.question = some n → ∃ o ∈ s.queue.queued ++ s.queue.running, o.task.key = e.task.key
        ∧ o.question = some n ∧ o.answered = e.answered := by
      intro n asks
      rcases queued e qd with (⟨old, held, task, question, answered, _⟩ | ⟨none_, _⟩) | none_
      · exact ⟨old, List.mem_append_left _ held, by rw [task], by rw [question]; exact asks, answered⟩
      · rw [none_] at asks; cases asks
      · rw [none_] at asks; cases asks
    refine ⟨?_, second⟩
    rcases moved.queued e qd with ⟨old, held, _, key, mark⟩ | ⟨old, held, _, key, om, em⟩ |
        ⟨unknown, unmarked, task, tid, tkey, told⟩
    · exact .inl ⟨old, List.mem_append_left _ held, key, mark⟩
    · exact .inl ⟨old, List.mem_append_right _ held, key, by rw [om, em]⟩
    · refine .inr ⟨?_, unmarked, task, tkey, fresh unknown task tid told⟩
      cases hq : e.question with
      | none => rfl
      | some n =>
        rcases queued e qd with (⟨old, held, task', _⟩ | ⟨none_, _⟩) | none_
        · exact absurd (by rw [← task']; exact known (List.mem_append_left _ held)) unknown
        · rw [none_] at hq; cases hq
        · rw [none_] at hq; cases hq
  · have second : ∀ n, e.question = some n → ∃ o ∈ s.queue.queued ++ s.queue.running, o.task.key = e.task.key
        ∧ o.question = some n ∧ o.answered = e.answered := by
      intro n asks
      rcases running e rn with ⟨old, held, task, question, answered⟩ |
          ⟨⟨old, held, _, key, _, _, question, answered⟩ | ⟨none_, _⟩, _⟩
      · exact ⟨old, List.mem_append_right _ held, by rw [task], by rw [question]; exact asks, answered⟩
      · exact ⟨old, List.mem_append_left _ held, key, by rw [question]; exact asks, answered⟩
      · rw [none_] at asks; cases asks
    refine ⟨?_, second⟩
    rcases moved.running e rn with ⟨old, held, _, key, mark⟩ | ⟨unknown, unmarked, task, tid, tkey, told⟩
    · exact .inl ⟨old, held, key, mark⟩
    · refine .inr ⟨?_, unmarked, task, tkey, fresh unknown task tid told⟩
      cases hq : e.question with
      | none => rfl
      | some n =>
        rcases running e rn with ⟨old, held, task', _⟩ | ⟨⟨old, held, oid, _⟩ | ⟨none_, _⟩, _⟩
        · exact absurd (by rw [← task']; exact known (List.mem_append_right _ held)) unknown
        · exact absurd (by rw [← oid]; exact known (List.mem_append_left _ held)) unknown
        · rw [none_] at hq; cases hq

/-- A call of the queue that keeps what `Kept` says. -/
theorem Awaits.kept {cfg : PipelineConfig} {s : PipelineState} (h : Awaits cfg s) (ended : s.LogsEnded)
    (env : PipelineEnv) {q : QueueState} (reached : Contraagent.Reachable cfg.queue s.queue)
    (qReached : Contraagent.Reachable cfg.queue q) (moved : Moved s.queue q) (kept : Kept s.queue q)
    {fin : List QueueEvent} (final : (s.withQueue cfg env q).queue.log <:+ fin) (keyed : Keyed fin)
    (once : ∀ key, queuedOf key fin ≤ 1) : Awaits cfg (s.withQueue cfg env q) := by
  rw [withQueue_log] at final
  exact h.withQueue ended env reached qReached moved.log final keyed once
    (came_of reached moved.log moved (fun e mem => .inl (kept.queued e mem)) kept.running)

/-- With no event added, the run's handling of a call of the queue holds its queue. -/
theorem withQueue_quiet (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) {q : QueueState}
    (log : q.log = s.queue.log) : s.withQueue cfg env q = { s with queue := q } := by
  unfold withQueue addedEvents
  rw [log]
  simp

/-- A notices log's end keeps every answer it holds. -/
theorem answer_close (life n : Nat) (log : List NoticeRow) :
    (Notices.answerOf life n (Notices.close log)).isSome = (Notices.answerOf life n log).isSome := by
  unfold Notices.close
  split
  · rfl
  · apply Bool.eq_iff_iff.mpr
    rw [answer_append life n log [.closed] (by simp)]
    simp

theorem AnswerKept.answers {cfg : PipelineConfig} {s t : PipelineState} {key : Key} {n : Nat} {answered : Bool}
    (h : AnswerKept cfg s key n answered)
    (answers : ∀ life, (Notices.answerOf life n (t.noticesOf cfg key)).isSome
      = (Notices.answerOf life n (s.noticesOf cfg key)).isSome)
    (emitted : t.emittedOf cfg key = s.emittedOf cfg key) (life : t.lifeOf cfg key = s.lifeOf cfg key) :
    AnswerKept cfg t key n answered := by
  obtain ⟨l, is, open_, within, ans⟩ := h
  exact ⟨l, by rw [life]; exact is, by rw [emitted]; exact open_, by rw [emitted]; exact within,
    by rw [answers]; exact ans⟩

/-- A cancel of a running task marks the running tasks of its key, of which none is queued, and the
run closes the key's notices log. -/
theorem Awaits.markRunning {cfg : PipelineConfig} {s : PipelineState} (h : Awaits cfg s) (ended : s.LogsEnded)
    (key : Key) (found : s.queue.queued.find? (·.task.key == key) = none) :
    Awaits cfg (({ s with queue := { s.queue with running := s.queue.running.map fun r =>
      if r.task.key == key then { r with cancelled := true } else r } } : PipelineState).withNotices cfg key
        Notices.close) := by
  generalize hq : ({ s.queue with running := s.queue.running.map fun r =>
      if r.task.key == key then { r with cancelled := true } else r } : QueueState) = q
  have notices : ∀ k, (({ s with queue := q } : PipelineState).withNotices cfg key Notices.close).noticesOf cfg k
      = if key = k then Notices.close (s.noticesOf cfg k) else s.noticesOf cfg k := by
    intro k
    rw [withNotices_noticesOf (ended.same (t := { s with queue := q }) rfl rfl) _ _ _ Notices.close_grows]
    split
    · rename_i same; subst same; rfl
    · rfl
  -- The queued tasks are not of the key; a running task of the key is marked.
  have origin : ∀ x ∈ q.queued ++ q.running, ∃ o ∈ s.queue.queued ++ s.queue.running, o.task = x.task
      ∧ o.question = x.question ∧ o.answered = x.answered ∧ (x.cancelled = false → o.cancelled = false ∧ x.task.key ≠ key) := by
    intro x mem
    rw [← hq] at mem
    rcases List.mem_append.mp mem with queued | running
    · refine ⟨x, List.mem_append_left _ queued, rfl, rfl, rfl, fun unmarked => ⟨unmarked, fun same => ?_⟩⟩
      have := List.find?_eq_none.mp found x queued
      simp [same] at this
    · obtain ⟨r, held, rfl⟩ := List.mem_map.mp running
      by_cases its : (r.task.key == key) = true
      · simp only [its, ↓reduceIte]
        exact ⟨r, List.mem_append_right _ held, rfl, rfl, rfl, fun no => by cases no⟩
      · simp only [its, Bool.false_eq_true, ↓reduceIte]
        exact ⟨r, List.mem_append_right _ held, rfl, rfl, rfl,
          fun unmarked => ⟨unmarked, fun same => its (by simp [same])⟩⟩
  refine ⟨fun x mem unmarked => ?_, fun x mem n asks => ?_⟩
  · obtain ⟨o, held, task, _, _, mark⟩ := origin x mem
    obtain ⟨omark, other⟩ := mark unmarked
    rw [notices, ite_eq_right (Ne.symm other), ← task]
    exact h.opened o held omark
  · obtain ⟨o, held, task, question, answered, _⟩ := origin x mem
    have kept := h.asks o held n (by rw [question]; exact asks)
    rw [task, answered] at kept
    refine kept.answers (fun life => ?_) rfl rfl
    rw [notices]
    split
    · rename_i same; subst same; exact answer_close _ _ _
    · rfl

/-- A cancel of the driver, as the run gives it to the queue: a cancel of a queued task takes it out
of the queue; one of a running task marks it, and the run closes its key's notices log. -/
theorem Awaits.tellCancel {cfg : PipelineConfig} {s : PipelineState} (h : Awaits cfg s)
    (reached : Contraagent.Reachable cfg.queue s.queue) (ended : s.LogsEnded) (env : PipelineEnv) (key : Key)
    {fin : List QueueEvent} (final : (s.tellCancel cfg env key).queue.log <:+ fin) (keyed : Keyed fin)
    (once : ∀ key, queuedOf key fin ≤ 1) : Awaits cfg (s.tellCancel cfg env key) := by
  unfold PipelineState.tellCancel at final ⊢
  dsimp only at final ⊢
  cases found : s.queue.queued.find? (·.task.key == key) with
  | some e =>
    have notRunning : s.cancelsRunning key = false := by simp [cancelsRunning, found]
    rw [notRunning] at final ⊢
    simp only [Bool.false_eq_true, ↓reduceIte] at final ⊢
    exact h.kept ended env reached (Contraagent.Reachable.cancelled _ _ _ reached)
      (QueueState.cancel_queued _ s.queue key found).1 (Kept.cancel _ s.queue key) final keyed once
  | none =>
    cases runs : s.queue.running.any (·.task.key == key) with
    | true =>
      have running : s.cancelsRunning key = true := by simp [cancelsRunning, found, runs]
      rw [running]
      simp only [↓reduceIte]
      have quietLog : (cancel (s.queueEnv cfg env) s.queue key).1.log = s.queue.log := by
        rw [QueueState.cancel_running _ s.queue key found runs]
      rw [withQueue_quiet cfg env s quietLog, QueueState.cancel_running _ s.queue key found runs]
      exact Awaits.same (h.markRunning ended key found) rfl rfl rfl rfl
    | false =>
      have idle : s.cancelsRunning key = false := by simp [cancelsRunning, runs]
      rw [idle]
      simp only [Bool.false_eq_true, ↓reduceIte]
      have quietLog : (cancel (s.queueEnv cfg env) s.queue key).1.log = s.queue.log := by
        rw [QueueState.cancel_idle _ s.queue key found runs]
      rw [withQueue_quiet cfg env s quietLog, QueueState.cancel_idle _ s.queue key found runs]
      exact h.same rfl rfl rfl rfl

theorem Awaits.cancelTask {cfg : PipelineConfig} {s : PipelineState} (h : Awaits cfg s)
    (reached : Contraagent.Reachable cfg.queue s.queue) (ended : s.LogsEnded) (env : PipelineEnv) (key : Key)
    (reason : String) {fin : List QueueEvent} (final : (s.cancelTask cfg env key reason cause).1.queue.log <:+ fin)
    (keyed : Keyed fin) (once : ∀ key, queuedOf key fin ≤ 1) : Awaits cfg (s.cancelTask cfg env key reason cause).1 := by
  revert final
  exact cancelTask_induct (fun t => t.queue.log <:+ fin → Awaits cfg t) (fun _ => h) fun c final =>
    Awaits.tellCancel (s := { s with cancels := c }) (h.same rfl rfl rfl rfl) reached (ended.same rfl rfl) env key final
      keyed once

theorem Awaits.cancelOne {cfg : PipelineConfig} {s : PipelineState} (h : Awaits cfg s)
    (reached : Contraagent.Reachable cfg.queue s.queue) (ended : s.LogsEnded) (env : PipelineEnv) (key : Key)
    {fin : List QueueEvent} (final : (s.cancelOne cfg env key).queue.log <:+ fin) (keyed : Keyed fin)
    (once : ∀ key, queuedOf key fin ≤ 1) : Awaits cfg (s.cancelOne cfg env key) :=
  h.cancelTask reached ended env key unawaitedReason final keyed once

theorem Awaits.cancelEach {cfg : PipelineConfig} (env : PipelineEnv) {fin : List QueueEvent} (keyed : Keyed fin)
    (once : ∀ key, queuedOf key fin ≤ 1) :
    ∀ (keys : List Key) (s : PipelineState), Awaits cfg s → Contraagent.Reachable cfg.queue s.queue →
      s.LogsEnded → (keys.foldl (PipelineState.cancelOne cfg env) s).queue.log <:+ fin →
      Awaits cfg (keys.foldl (PipelineState.cancelOne cfg env) s) := by
  intro keys
  induction keys with
  | nil => intro s h _ _ _; exact h
  | cons key rest ih =>
    intro s h reached ended final
    simp only [List.foldl_cons] at final ⊢
    have first := h.cancelOne reached ended env key ((cancelEach_log cfg env rest _).trans final) keyed once
    exact ih _ first (cancelTask_queue env reached key unawaitedReason) (ended.cancelOne cfg env key) final

theorem Awaits.drive {cfg : PipelineConfig} {s : PipelineState} (h : Awaits cfg s)
    (reached : Contraagent.Reachable cfg.queue s.queue) (ended : s.LogsEnded) (env : PipelineEnv) (driver : FlowDriverState)
    (made : List Task) {fin : List QueueEvent} (final : (s.drive cfg env driver made).queue.log <:+ fin)
    (keyed : Keyed fin) (once : ∀ key, queuedOf key fin ≤ 1) : Awaits cfg (s.drive cfg env driver made) := by
  unfold PipelineState.drive at final ⊢
  dsimp only at final ⊢
  have extended := Contraagent.Reachable.extended ((s.withDriver cfg env driver : PipelineState).queueEnv cfg env) s.queue
    (made.filter fun task => (newer s.driver.sent driver.sent).contains task.key) reached
  refine Awaits.cancelEach env keyed once _ _ ?_ ((withQueue_queue cfg env _ _).reachable extended)
    ((ended.same (t := (s.withDriver cfg env driver)) rfl rfl).withQueue cfg env _) final
  refine Awaits.kept (s := (s.withDriver cfg env driver)) (h.same rfl rfl rfl rfl) (ended.same rfl rfl) env reached extended
    (Arrived.extend _ _ _).toMoved (Kept.extend _ _ _) ?_ keyed once
  exact (cancelEach_log cfg env _ _).trans final

theorem Awaits.taskCall {cfg : PipelineConfig} {s : PipelineState} (h : Awaits cfg s)
    (reached : Contraagent.Reachable cfg.queue s.queue) (ended : s.LogsEnded) (env : PipelineEnv) (call : Option FlowCallPath)
    (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key) (params : String) {fin : List QueueEvent}
    (final : (s.taskCall cfg env call decl unit asked after params).queue.log <:+ fin) (keyed : Keyed fin)
    (once : ∀ key, queuedOf key fin ≤ 1) : Awaits cfg (s.taskCall cfg env call decl unit asked after params) := by
  unfold PipelineState.taskCall at final ⊢
  revert final
  split
  · intro _; exact h.same rfl rfl rfl rfl
  · intro final
    exact Awaits.drive (s := { s with graph := (s.graphCall call decl unit asked after params).1, made := env.task :: s.made }) (h.same rfl rfl rfl rfl)
      reached (ended.same rfl rfl) env _ _ final keyed once

theorem QueueEntry.answer_cancelled (key : Key) (question : Nat) (e : QueueEntry) :
    (e.answer key question).cancelled = e.cancelled := by
  unfold QueueEntry.answer
  split <;> rfl

/-- An answer to question `n` of `key` that the notices log holds, reaching the queued tasks that
wait for it, keeps what `AnswerKept` says of each. -/
theorem AnswerKept.answer {cfg : PipelineConfig} {s : PipelineState} {key : Key} {n : Nat}
    (found : (Notices.answerOf (s.questionLife cfg key) n (s.noticesOf cfg key)).isSome = true) {x : QueueEntry}
    {m : Nat} (asks : x.question = some m) (kept : AnswerKept cfg s x.task.key m x.answered) :
    AnswerKept cfg s x.task.key m (x.answer key n).answered := by
  by_cases hit : (x.task.key == key && x.question == some n) = true
  · simp only [QueueEntry.answer, hit, ↓reduceIte]
    simp only [Bool.and_eq_true, beq_iff_eq] at hit
    obtain ⟨kkey, kq⟩ := hit
    have mn : m = n := by rw [asks] at kq; exact Option.some.inj kq
    subst mn
    obtain ⟨l, is, open_, within, _⟩ := kept
    refine ⟨l, is, open_, within, ?_⟩
    rw [← kkey, questionLife_of is] at found
    exact found
  · simp only [QueueEntry.answer, hit, Bool.false_eq_true, ↓reduceIte]
    exact kept

/-- An asked end of a running task no cancel marked: the queue holds the task again, first, waiting
for the answer to question `n` of its key, which the runner promises the key's life holds
(`StopsAsked`); and the run wakes it at once when its notices log holds the answer already. -/
theorem Awaits.asked {cfg : PipelineConfig} {s : PipelineState} (h : Awaits cfg s) (q : QueueState) (e' : QueueEntry)
    (key : Key) (n : Nat) (queued : q.queued = e' :: s.queue.queued) (running : ∀ x ∈ q.running, x ∈ s.queue.running)
    (its : e'.task.key = key) (asks : e'.question = some n) (notYet : e'.answered = false)
    (opened : e'.cancelled = false → Notices.closed (s.noticesOf cfg key) = false) (stops : s.StopsAsked cfg key n) :
    Awaits cfg (({ s with queue := q } : PipelineState).wakeAnswered cfg key n) := by
  obtain ⟨life, is, open_, within⟩ := stops
  have keptNew : AnswerKept cfg s key n (Notices.answerOf life n (s.noticesOf cfg key)).isSome :=
    ⟨life, is, open_, within, rfl⟩
  have lifeIs : s.questionLife cfg key = life := questionLife_of is
  -- Each task the queue holds is the task the end queued, or one the run held.
  have origin : ∀ x ∈ q.queued ++ q.running, x = e' ∨ x ∈ s.queue.queued ++ s.queue.running := by
    intro x mem
    rcases List.mem_append.mp mem with qd | rn
    · rw [queued] at qd
      rcases List.mem_cons.mp qd with same | old
      · exact .inl same
      · exact .inr (List.mem_append_left _ old)
    · exact .inr (List.mem_append_right _ (running x rn))
  have e'Kept : ∀ answered, (Notices.answerOf life n (s.noticesOf cfg key)).isSome = answered →
      ∀ x : QueueEntry, x.task = e'.task → x.question = e'.question → x.answered = answered →
      ∀ m, x.question = some m → AnswerKept cfg s x.task.key m x.answered := by
    intro answered ans x task question xans m xasks
    rw [question, asks] at xasks
    cases xasks
    rw [task, its, xans, ← ans]
    exact keptNew
  unfold wakeAnswered
  split
  · rename_i yes
    change (Notices.answerOf (s.questionLife cfg key) n (s.noticesOf cfg key)).isSome = true at yes
    have origin' : ∀ x ∈ (Contraagent.wake q key n).queued ++ (Contraagent.wake q key n).running,
        (∃ x0 ∈ q.queued, x = x0.answer key n) ∨ x ∈ s.queue.running := by
      intro x mem
      rcases List.mem_append.mp mem with qd | rn
      · rw [wake_queued] at qd
        obtain ⟨x0, held, rfl⟩ := List.mem_map.mp qd
        exact .inl ⟨x0, held, rfl⟩
      · exact .inr (running x rn)
    refine ⟨fun x mem unmarked => ?_, fun x mem m xasks => ?_⟩
    · rcases origin' x mem with ⟨x0, held, rfl⟩ | rn
      · rw [QueueEntry.answer_cancelled] at unmarked
        show Notices.closed (s.noticesOf cfg (x0.answer key n).task.key) = false
        rw [QueueEntry.answer_task]
        rcases origin x0 (List.mem_append_left _ held) with same | old
        · subst same; rw [its]; exact opened unmarked
        · exact h.opened x0 old unmarked
      · exact h.opened x (List.mem_append_right _ rn) unmarked
    · rcases origin' x mem with ⟨x0, held, rfl⟩ | rn
      · rw [QueueEntry.answer_question] at xasks
        show AnswerKept cfg s (x0.answer key n).task.key m (x0.answer key n).answered
        rcases origin x0 (List.mem_append_left _ held) with same | old
        · subst same
          have woke : (x0.answer key n).answered = true := by simp [QueueEntry.answer, its, asks]
          refine e'Kept true (by rw [← lifeIs]; exact yes) _ (QueueEntry.answer_task _ _ _)
            (QueueEntry.answer_question _ _ _) woke m (by rw [QueueEntry.answer_question]; exact xasks)
        · rw [QueueEntry.answer_task]
          exact AnswerKept.answer yes xasks (h.asks x0 old m xasks)
      · exact h.asks x (List.mem_append_right _ rn) m xasks
  · rename_i no
    change ¬ (Notices.answerOf (s.questionLife cfg key) n (s.noticesOf cfg key)).isSome = true at no
    have none_ : (Notices.answerOf life n (s.noticesOf cfg key)).isSome = false := by
      rw [← lifeIs]; simpa using no
    refine ⟨fun x mem unmarked => ?_, fun x mem m xasks => ?_⟩
    · rcases origin x mem with same | old
      · subst same; rw [its]; exact opened unmarked
      · exact h.opened x old unmarked
    · rcases origin x mem with same | old
      · subst same
        exact e'Kept false none_ x rfl rfl notYet m xasks
      · exact h.asks x old m xasks

theorem Awaits.pass {cfg : PipelineConfig} {s : PipelineState} (h : Awaits cfg s) (ended : s.LogsEnded) (env : PipelineEnv)
    (reached : Contraagent.Reachable cfg.queue s.queue) {fin : List QueueEvent}
    (final : (s.withQueue cfg env (Contraagent.pass cfg.queue (s.queueEnv cfg env) env.now s.queue)).queue.log <:+ fin)
    (keyed : Keyed fin) (once : ∀ key, queuedOf key fin ≤ 1) :
    Awaits cfg (s.withQueue cfg env (Contraagent.pass cfg.queue (s.queueEnv cfg env) env.now s.queue)) :=
  h.kept ended env reached (Contraagent.Reachable.passed _ _ _ reached) (Arrived.pass _ _ _ _).toMoved
    (Kept.pass _ _ _ _) final keyed once

theorem Awaits.giveUp {cfg : PipelineConfig} {s : PipelineState} (h : Awaits cfg s) (ended : s.LogsEnded)
    (env : PipelineEnv) (reached : Contraagent.Reachable cfg.queue s.queue) {fin : List QueueEvent}
    (final : (s.withQueue cfg env (Contraagent.giveUp (s.queueEnv cfg env) s.queue)).queue.log <:+ fin)
    (keyed : Keyed fin) (once : ∀ key, queuedOf key fin ≤ 1) :
    Awaits cfg (s.withQueue cfg env (Contraagent.giveUp (s.queueEnv cfg env) s.queue)) :=
  h.kept ended env reached (Contraagent.Reachable.gaveUp _ _ reached) (Arrived.giveUp _ _).toMoved
    (Kept.giveUp _ _) final keyed once

/-- A call of the queue that adds one event: the run handles that event. -/
theorem Awaits.withQueue_one {cfg : PipelineConfig} {env : PipelineEnv} {s : PipelineState} {q : QueueState}
    {event : QueueEvent} (log : q.log = event :: s.queue.log) (h : Awaits cfg (handle cfg env { s with queue := q } event)) :
    Awaits cfg (s.withQueue cfg env q) := by
  unfold PipelineState.withQueue
  rw [addedEvents_of (rest := [event]) (by rw [log]; rfl)]
  exact h

/-- A task's end, of which the runner promises `StopsAsked` when it stops `asked`. -/
theorem Awaits.done {cfg : PipelineConfig} {s : PipelineState} (h : Awaits cfg s) (ended : s.LogsEnded)
    (env : PipelineEnv) (reached : Contraagent.Reachable cfg.queue s.queue) (id : String) (outcome : Outcome)
    (waitS : Duration)
    (stops : ∀ e ∈ s.queue.running, e.task.id = id → outcome.stop = Stop.asked →
      s.StopsAsked cfg e.task.key outcome.question)
    {fin : List QueueEvent}
    (final : (s.withQueue cfg env (Contraagent.done cfg.queue (s.queueEnv cfg env) env.now s.queue id outcome waitS)).queue.log
      <:+ fin)
    (keyed : Keyed fin) (once : ∀ key, queuedOf key fin ≤ 1) :
    Awaits cfg (s.withQueue cfg env (Contraagent.done cfg.queue (s.queueEnv cfg env) env.now s.queue id outcome waitS)) := by
  cases found : s.queue.running.find? (·.task.id == id) with
  | none =>
    rw [QueueState.done_none _ _ _ _ _ _ _ found, withQueue_quiet cfg env s (q := s.queue) rfl]
    exact h.same rfl rfl rfl rfl
  | some e =>
    have held : e ∈ s.queue.running := List.mem_of_find?_eq_some found
    have eid : e.task.id = id := by simpa using List.find?_some found
    by_cases asks : outcome.stop = Stop.asked ∧ e.cancelled = false
    · rw [QueueState.done_asked_eq _ _ _ _ _ _ _ found asks.1 asks.2]
      refine Awaits.withQueue_one (event := .asked e.task outcome.question) (by rfl) ?_
      exact Awaits.asked h _ _ e.task.key outcome.question rfl (fun x mem => (List.mem_filter.mp mem).1) rfl rfl rfl
        (fun _ => h.opened e (List.mem_append_right _ held) asks.2) (stops e held eid asks.1)
    · rw [withQueue_log] at final
      have moved := Moved.done cfg.queue (s.queueEnv cfg env) env.now s.queue id outcome waitS
      refine h.withQueue ended env reached (Contraagent.Reachable.ended _ _ _ _ _ _ reached) moved.log final keyed once
        (came_of reached moved.log moved (fun x mem => ?_)
          (fun x mem => .inl ⟨x, QueueState.done_ran _ _ _ _ _ _ _ x mem, rfl, rfl, rfl⟩))
      rcases (QueueState.done_from _ _ _ _ _ _ _ found).1 x mem with came | none_ | ⟨asked, unmarked, _⟩
      · exact .inl came
      · exact .inr none_
      · exact absurd ⟨asked, unmarked⟩ asks

/-- A change of one key's notices log that appends, while the queue holds a task of the key, only
rows that begin no life, end none and are no answer sent. -/
theorem Awaits.withNotices {cfg : PipelineConfig} {s : PipelineState} (h : Awaits cfg s) (ended : s.LogsEnded)
    (key : Key) (change : List NoticeRow → List NoticeRow) (grows : ∀ log, log <+: change log)
    (quiet : (∃ e ∈ s.queue.queued ++ s.queue.running, e.task.key = key) →
      ∃ rows, change (s.noticesOf cfg key) = s.noticesOf cfg key ++ rows ∧ QuietRows rows) :
    Awaits cfg (s.withNotices cfg key change) := by
  refine ⟨fun e mem unmarked => ?_, fun e mem n asks => ?_⟩
  · rw [withNotices_noticesOf ended _ _ _ grows]
    split
    · rename_i same
      subst same
      obtain ⟨rows, is, q⟩ := quiet ⟨e, mem, rfl⟩
      rw [is, closed_quiet _ _ q]
      exact h.opened e mem unmarked
    · exact h.opened e mem unmarked
  · refine (h.asks e mem n asks).answers (fun life => ?_) rfl rfl
    rw [withNotices_noticesOf ended _ _ _ grows]
    split
    · rename_i same
      subst same
      obtain ⟨rows, is, q⟩ := quiet ⟨e, mem, rfl⟩
      rw [is, answer_quiet _ _ _ _ q]
    · rfl

/-- A change of one key's emitted rows log that keeps the current life, with at least the
questions it held, and ends no life. -/
theorem Awaits.withEmitted {cfg : PipelineConfig} {s : PipelineState} (h : Awaits cfg s) (ended : s.LogsEnded)
    (key : Key) (change : List EmittedRow → List EmittedRow) (grows : ∀ log, log <+: change log)
    (keeps : ∀ life, Emitted.currentLife (s.emittedOf cfg key) = some life →
      Emitted.currentLife (change (s.emittedOf cfg key)) = some life
        ∧ (Emitted.asksOf life (s.emittedOf cfg key)).length ≤ (Emitted.asksOf life (change (s.emittedOf cfg key))).length)
    (ends : ∀ life, Emitted.endsOf life (change (s.emittedOf cfg key)) = Emitted.endsOf life (s.emittedOf cfg key)) :
    Awaits cfg (s.withEmitted cfg key change) := by
  have frame := AnswerFrame.withEmitted (cfg := cfg) ended key change grows fun life is => keeps life (lifeOf_current is)
  refine ⟨fun e mem unmarked => h.opened e mem unmarked, fun e mem n asks => ?_⟩
  obtain ⟨life, is, open_, within, ans⟩ := h.asks e mem n asks
  obtain ⟨isT, more⟩ := frame.lives _ life is
  refine ⟨life, isT, ?_, Nat.lt_of_lt_of_le within more, ans⟩
  rw [emittedOf_change ended cfg key e.task.key change grows]
  split
  · rename_i same
    try rw [same] at open_
    try rw [same]
    unfold Emitted.complete at open_ ⊢
    rw [ends]
    exact open_
  · exact open_

theorem Awaits.poll {cfg : PipelineConfig} {s : PipelineState} (h : Awaits cfg s) (key : Key) :
    Awaits cfg (s.poll cfg key) := by
  unfold PipelineState.poll
  split
  · exact h
  · rename_i count entry
    split
    · refine ⟨fun e mem unmarked => h.opened e mem unmarked, fun e mem n asks => (h.asks e mem n asks).frame rfl rfl ?_⟩
      refine lifeOf_same ?_ rfl
      simp only [withPolled, lookup_set]
      split
      · rename_i same; subst same; rw [entry]; rfl
      · rfl
    · exact h

/-- The rows the run's send of an answer appends: none that begins or ends a life, and answers
only to the question it names. -/
theorem sendAnswer_calm (life question : Nat) (text : String) (ended : Bool) (log : List NoticeRow) :
    ∃ extra, (Notices.sendAnswer life question text ended log).1 = log ++ extra
      ∧ (∀ row ∈ extra, row ≠ .reopened ∧ row ≠ .closed)
      ∧ ∀ text' a id, NoticeRow.sent .flow text' (some a) id ∈ extra → a.2 = question := by
  unfold Notices.sendAnswer
  split
  · exact ⟨[], by simp, by simp, by simp⟩
  · split
    · exact ⟨[_], rfl, by simp, by simp⟩
    · refine ⟨[_], rfl, by simp, fun _ a _ mem => ?_⟩
      have one := List.mem_singleton.mp mem
      injection one with _ _ answers _
      injection answers with is
      rw [is]

theorem closed_calm (log rows : List NoticeRow) (calm : ∀ row ∈ rows, row ≠ .reopened ∧ row ≠ .closed) :
    Notices.closed (log ++ rows) = Notices.closed log := by
  unfold Notices.closed
  rw [List.foldl_append]
  exact foldl_ends_quiet rows _ calm

/-- The run's send of an answer, which wakes the queued tasks that wait for it once the notices log
holds it: no task runs that waits for an answer (`Reachable.running_answered` of the queue). -/
theorem Awaits.sendAnswer {cfg : PipelineConfig} {s : PipelineState} (h : Awaits cfg s) (ended : s.LogsEnded)
    (reached : Contraagent.Reachable cfg.queue s.queue) (key : Key) (number : Nat) (text : String) :
    Awaits cfg (s.sendAnswer cfg key number text) := by
  obtain ⟨extra, isE, calm, only⟩ := sendAnswer_calm (s.questionLife cfg key) number text
    (!s.questionLive cfg key number) (s.noticesOf cfg key)
  have noLife : NoticeRow.reopened ∉ extra := fun mem => (calm _ mem).1 rfl
  -- The notices of each key after the send.
  have notices : ∀ k, (s.withNotices cfg key fun log =>
      (Notices.sendAnswer (s.questionLife cfg key) number text (!s.questionLive cfg key number) log).1).noticesOf cfg k
        = if key = k then s.noticesOf cfg k ++ extra else s.noticesOf cfg k := by
    intro k
    rw [withNotices_noticesOf ended _ _ _ (Notices.sendAnswer_grows _ _ _ _)]
    split
    · rename_i same; subst same; exact isE
    · rfl
  -- An answer stays; one to another question or another key comes with no row.
  have stays : ∀ k life m, (Notices.answerOf life m (s.noticesOf cfg k)).isSome = true →
      (Notices.answerOf life m (if key = k then s.noticesOf cfg k ++ extra else s.noticesOf cfg k)).isSome = true := by
    intro k life m was
    split
    · exact (answer_append life m _ extra noLife).mpr (.inl was)
    · exact was
  have other : ∀ k life m, (key = k → m ≠ number) →
      (Notices.answerOf life m (if key = k then s.noticesOf cfg k ++ extra else s.noticesOf cfg k)).isSome
        = (Notices.answerOf life m (s.noticesOf cfg k)).isSome := by
    intro k life m apart
    split
    · rename_i same
      apply Bool.eq_iff_iff.mpr
      rw [answer_append life m _ extra noLife]
      constructor
      · rintro (was | ⟨text', id, mem⟩)
        · exact was
        · exact absurd (only text' _ id mem) (apart same)
      · exact .inl
    · rfl
  unfold PipelineState.sendAnswer
  generalize hs1 : (s.withNotices cfg key fun log =>
    (Notices.sendAnswer (s.questionLife cfg key) number text (!s.questionLive cfg key number) log).1) = s1 at notices
  have queue1 : s1.queue = s.queue := by rw [← hs1]; rfl
  have life1 : ∀ k, s1.lifeOf cfg k = s.lifeOf cfg k := fun k => by rw [← hs1]; rfl
  have ql1 : s1.questionLife cfg key = s.questionLife cfg key := by rw [← hs1]; rfl
  unfold wakeAnswered
  split
  · rename_i yes
    rw [ql1, notices, ite_eq_left rfl] at yes
    refine ⟨fun x mem unmarked => ?_, fun x mem m xasks => ?_⟩
    · change Notices.closed (s1.noticesOf cfg _) = false
      rw [notices]
      change x ∈ (Contraagent.wake s1.queue key number).queued ++ s1.queue.running at mem
      rw [queue1] at mem
      rcases List.mem_append.mp mem with qd | rn
      · rw [wake_queued] at qd
        obtain ⟨x0, held, rfl⟩ := List.mem_map.mp qd
        rw [QueueEntry.answer_cancelled] at unmarked
        rw [QueueEntry.answer_task]
        have was := h.opened x0 (List.mem_append_left _ held) unmarked
        split
        · rw [closed_calm _ _ calm]; exact was
        · exact was
      · have was := h.opened x (List.mem_append_right _ rn) unmarked
        split
        · rw [closed_calm _ _ calm]; exact was
        · exact was
    · change x ∈ (Contraagent.wake s1.queue key number).queued ++ s1.queue.running at mem
      rw [queue1] at mem
      rcases List.mem_append.mp mem with qd | rn
      · rw [wake_queued] at qd
        obtain ⟨x0, held, rfl⟩ := List.mem_map.mp qd
        rw [QueueEntry.answer_question] at xasks
        obtain ⟨l, is, open_, within, ans⟩ := h.asks x0 (List.mem_append_left _ held) m xasks
        rw [QueueEntry.answer_task]
        refine ⟨l, by rw [← is]; exact life1 _, by rw [← hs1]; exact open_, by rw [← hs1]; exact within, ?_⟩
        change (Notices.answerOf l m (s1.noticesOf cfg _)).isSome = _
        rw [notices]
        by_cases hit : (x0.task.key == key && x0.question == some number) = true
        · simp only [QueueEntry.answer, hit, ↓reduceIte]
          simp only [Bool.and_eq_true, beq_iff_eq] at hit
          have mn : m = number := by rw [xasks] at hit; exact Option.some.inj hit.2
          subst mn
          rw [hit.1, ite_eq_left rfl]
          rw [← hit.1, questionLife_of is, hit.1] at yes
          exact yes
        · simp only [QueueEntry.answer, hit, Bool.false_eq_true, ↓reduceIte]
          rw [other _ _ _ fun same mn => hit (by simp [← same, xasks, mn])]
          exact ans
      · obtain ⟨l, is, open_, within, ans⟩ := h.asks x (List.mem_append_right _ rn) m xasks
        refine ⟨l, by rw [← is]; exact life1 _, by rw [← hs1]; exact open_, by rw [← hs1]; exact within, ?_⟩
        change (Notices.answerOf l m (s1.noticesOf cfg _)).isSome = _
        rw [notices]
        have answered := reached.running_answered x rn (by rw [xasks]; rfl)
        rw [answered] at ans ⊢
        exact stays _ _ _ ans
  · rename_i no
    rw [ql1, notices, ite_eq_left rfl] at no
    refine ⟨fun x mem unmarked => ?_, fun x mem m xasks => ?_⟩
    · change Notices.closed (s1.noticesOf cfg _) = false
      rw [notices]
      rw [queue1] at mem
      have was := h.opened x mem unmarked
      split
      · rw [closed_calm _ _ calm]; exact was
      · exact was
    · rw [queue1] at mem
      obtain ⟨l, is, open_, within, ans⟩ := h.asks x mem m xasks
      refine ⟨l, by rw [← is]; exact life1 _, by rw [← hs1]; exact open_, by rw [← hs1]; exact within, ?_⟩
      change (Notices.answerOf l m (s1.noticesOf cfg _)).isSome = _
      rw [notices]
      by_cases same : key = x.task.key ∧ m = number
      · obtain ⟨same, mn⟩ := same
        subst mn
        subst same
        rw [questionLife_of is] at no
        have none_ : (Notices.answerOf l m (s.noticesOf cfg x.task.key ++ extra)).isSome = false := by simpa using no
        rw [ite_eq_left rfl, none_]
        cases hx : x.answered
        · rfl
        · rw [hx] at ans
          have := (answer_append l m _ extra noLife).mpr (.inl ans)
          rw [none_] at this
          cases this
      · rw [other _ _ _ fun k mn => same ⟨k, mn⟩]
        exact ans

/-- A notice of flow code: held, or quiet rows. -/
theorem Awaits.notify {cfg : PipelineConfig} {s : PipelineState} (h : Awaits cfg s) (ended : s.LogsEnded)
    (key : Key) (id : NoticeId) (text : String) : Awaits cfg (s.notify cfg key id text) := by
  rcases notify_cases cfg s key id text with is | is <;> rw [is]
  · exact h.same rfl rfl rfl rfl
  · exact (h.withNotices ended key _ (Notices.notify_grows _ _ _ _ _) fun _ => notify_quiet _ _ _ _ _ _).same
      rfl rfl rfl rfl

theorem Awaits.pollAsk {cfg : PipelineConfig} {s : PipelineState} (h : Awaits cfg s) (ended : s.LogsEnded)
    (reached : Contraagent.Reachable cfg.queue s.queue) (key : Key) (written : Bool) : Awaits cfg (s.pollAsk cfg key written) := by
  unfold PipelineState.pollAsk
  split
  · exact h
  · split
    · split
      · exact Awaits.sendAnswer (s := { s with driver := (s.driver.asked key).1 }) (h.same rfl rfl rfl rfl)
          (ended.same rfl rfl) reached _ _ _
      · exact h.same rfl rfl rfl rfl
    · exact h

theorem Awaits.answer {cfg : PipelineConfig} {s : PipelineState} (h : Awaits cfg s) (ended : s.LogsEnded)
    (reached : Contraagent.Reachable cfg.queue s.queue) (key : Key) (number : Nat) (text : String) :
    Awaits cfg (s.answer cfg key number text) := by
  unfold PipelineState.answer
  split
  · exact Awaits.sendAnswer (s := { s with driver := (s.driver.answer key number).1 }) (h.same rfl rfl rfl rfl)
      (ended.same rfl rfl) reached _ _ _
  · exact h

theorem Awaits.closeEach {cfg : PipelineConfig} (lost : List Key) :
    ∀ (qs : List (Key × Nat)) (s : PipelineState), Awaits cfg s → s.LogsEnded → Contraagent.Reachable cfg.queue s.queue →
      Awaits cfg (qs.foldl (PipelineState.closeOne cfg lost) s)
  | [], _, h, _, _ => h
  | q :: rest, s, h, ended, reached => by
    simp only [List.foldl_cons]
    refine Awaits.closeEach lost rest _ ?_ ?_ ((closeOne_step cfg lost s q).woken.reachable reached)
    · unfold PipelineState.closeOne
      split
      · exact h
      · exact Awaits.sendAnswer (s := { s with driver := (s.driver.answer q.1 q.2).1 }) (h.same rfl rfl rfl rfl)
          (ended.same rfl rfl) reached _ _ _
    · unfold PipelineState.closeOne
      split
      · exact ended
      · exact (ended.same (t := { s with driver := (s.driver.answer q.1 q.2).1 }) rfl rfl).sendAnswer cfg q.1 q.2 _

theorem Awaits.closeAsked {cfg : PipelineConfig} {s : PipelineState} (h : Awaits cfg s) (ended : s.LogsEnded)
    (reached : Contraagent.Reachable cfg.queue s.queue) (env : PipelineEnv) (ready : Bool) (now : Time) (lost : List Key) :
    Awaits cfg (s.closeAsked cfg env ready now lost) := by
  unfold PipelineState.closeAsked
  split
  · exact Awaits.closeEach lost _ _ h ended reached
  · exact h

theorem emit_ends (cap : Option Nat) (attempt : Nat) (session : String) (log : List EmittedRow) (life : Nat) :
    Emitted.endsOf life (Emitted.emit cap attempt session log).1 = Emitted.endsOf life log := by
  rcases Emitted.emit_log cap attempt session log with same | ⟨_, _, _, _, is⟩
  · rw [same]
  · rw [is]; simp [Emitted.endsOf]

/-- What a run's queue log keeps in every state an invocation whose ids do not collide reaches:
the events of one key are of one task id, and each key is queued once at most. -/
def LogApart (s : PipelineState) : Prop :=
  Keyed s.queue.log ∧ ∀ key, queuedOf key s.queue.log ≤ 1

theorem Reachable.logApart {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) : LogApart s :=
  ⟨(h.logOk apart).keyed, h.queued_once apart⟩

theorem Reachable.awaitsApart {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) : (ids.map (·.id)).Nodup → LogApart s → Awaits cfg s := by
  induction h with
  | start => intro _ _; exact ⟨fun e mem => by simp [initial] at mem, fun e mem => by simp [initial] at mem⟩
  | @called _ ids _ env call decl unit asked after params node reached made decided ih =>
    intro apart post
    have apart' : (ids.map (·.id)).Nodup := (List.nodup_cons.mp (by simpa using apart)).2
    exact (ih apart' (reached.logApart apart')).taskCall reached.components.queue reached.logsEnded env call decl unit
      asked after params (List.suffix_refl _) post.1 post.2
  | refused env call decl unit asked after params why reached refused ih =>
    intro apart post
    exact (ih apart (reached.logApart apart)).taskCall reached.components.queue reached.logsEnded env call decl unit
      asked after params (List.suffix_refl _) post.1 post.2
  | pass env reached ih =>
    intro apart post
    exact (ih apart (reached.logApart apart)).pass reached.logsEnded env reached.components.queue (List.suffix_refl _)
      post.1 post.2
  | done env id outcome waitS reached _ _ _ _ _ stops ih =>
    intro apart post
    exact (ih apart (reached.logApart apart)).done reached.logsEnded env reached.components.queue id outcome waitS stops
      (List.suffix_refl _) post.1 post.2
  | giveUp env reached ih =>
    intro apart post
    exact (ih apart (reached.logApart apart)).giveUp reached.logsEnded env reached.components.queue (List.suffix_refl _)
      post.1 post.2
  | take key session point reached _ _ ih =>
    intro apart _
    exact (ih apart (reached.logApart apart)).withNotices reached.logsEnded key _ (Notices.take_grows session point)
      fun _ => take_quiet session point _
  | ask key session reached _ _ ih =>
    intro apart _
    exact (ih apart (reached.logApart apart)).withNotices reached.logsEnded key _ (Notices.ask_grows session)
      fun _ => ask_quiet session _
  | emit key attempt session reached _ _ ih =>
    intro apart _
    exact (ih apart (reached.logApart apart)).withEmitted reached.logsEnded key _ (Emitted.emit_prefix _ attempt session)
      (fun life cur => emit_keeps _ attempt session _ life cur) fun life => emit_ends _ attempt session _ life
  | poll key reached _ _ ih =>
    intro apart _
    exact (ih apart (reached.logApart apart)).poll key
  | reserve _ _ reached _ ih =>
    intro apart _
    exact (ih apart (reached.logApart apart)).same rfl rfl rfl rfl
  | stop reached ih =>
    intro apart _
    exact (ih apart (reached.logApart apart)).same rfl rfl rfl rfl
  | settle _ _ reached _ ih =>
    intro apart _
    exact (ih apart (reached.logApart apart)).same rfl rfl rfl rfl
  | personNotice key text reached ih =>
    intro apart _
    exact (ih apart (reached.logApart apart)).withNotices reached.logsEnded key _ (Notices.send_grows _ _ _ _)
      fun _ => send_quiet .person text none none _
  | notify key id text reached ih =>
    intro apart _
    exact (ih apart (reached.logApart apart)).notify reached.logsEnded key id text
  | question key attempt session same reached _ _ ih =>
    intro apart _
    exact (ih apart (reached.logApart apart)).withEmitted reached.logsEnded key _
      (Emitted.ask_prefix _ attempt session same) (fun life cur => ask_keeps _ attempt session same _ life cur)
      fun life => (Emitted.ask_rows_kept _ attempt session same _ life).2.1
  | pollAsk key written reached _ _ ih =>
    intro apart _
    exact (ih apart (reached.logApart apart)).pollAsk reached.logsEnded reached.components.queue key written
  | handAnswer key session life number reached _ _ ih =>
    intro apart _
    exact (ih apart (reached.logApart apart)).withNotices reached.logsEnded key _
      (Notices.handAnswer_grows session life number) fun _ => handAnswer_quiet session life number _
  | answer key number text reached ih =>
    intro apart _
    exact (ih apart (reached.logApart apart)).answer reached.logsEnded reached.components.queue key number text
  | closeAsked env ready now lost reached ih =>
    intro apart _
    exact (ih apart (reached.logApart apart)).closeAsked reached.logsEnded reached.components.queue env ready now lost
  | resume _ _ _ _ _ _ =>
    intro _ _
    exact ⟨fun e mem => by simp [PipelineState.resume] at mem, fun e mem => by simp [PipelineState.resume] at mem⟩
  | readNotices _ reached ih => intro apart _; exact Awaits.same (ih apart (reached.logApart apart)) rfl rfl rfl rfl
  | cancelTask env key reason reached _ ih =>
    intro apart post
    exact (ih apart (reached.logApart apart)).cancelTask reached.components.queue reached.logsEnded env key reason
      (List.suffix_refl _) post.1 post.2
  | @deadline _ _ s env call seconds inside reached ih =>
    intro apart post
    rcases deadline_cases cfg env s call seconds inside with eq | ⟨time, fresh, eq⟩ <;> rw [eq] at post ⊢
    · exact ih apart (reached.logApart apart)
    · exact (ih apart (reached.logApart apart)).drive reached.components.queue reached.logsEnded _ _ _
        (List.suffix_refl _) post.1 post.2
  | _ =>
    rename_i ih
    intro apart post
    have reached := ‹Reachable cfg _ _ _›
    exact (ih apart (reached.logApart apart)).drive reached.components.queue reached.logsEnded _ _ _
      (List.suffix_refl _) post.1 post.2

/-! ## What every state a run reaches keeps of a task that waits -/

/-- What `Awaits` says holds in every state an invocation reaches, when the ids `uuid4` made in it
do not collide. -/
theorem Reachable.awaitsKept {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) : Awaits cfg s :=
  h.awaitsApart apart (h.logApart apart)

/-- A task whose attempt asked a question keeps it with its life. In every state an invocation
reaches, when the ids `uuid4` made in it do not collide, of every task the queue holds, queued or
running, whose attempt asked question `n` (`QueueEntry.question`): the life of its key's emitted
rows that began in the invocation goes on and holds question `n`; the key's notices log is open,
unless a cancel marked the task; and the log holds an answer to question `n` of that life exactly
when the answer reached the task (`QueueEntry.answered`): none while the task waits for it. -/
theorem Reachable.awaits {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) :
    ∀ e ∈ s.queue.queued ++ s.queue.running, ∀ n, e.question = some n →
      ∃ life, s.lifeOf cfg e.task.key = some life
        ∧ Emitted.complete life (s.emittedOf cfg e.task.key) = false
        ∧ n < (Emitted.asksOf life (s.emittedOf cfg e.task.key)).length
        ∧ (e.cancelled = false → Notices.closed (s.noticesOf cfg e.task.key) = false)
        ∧ (Notices.answerOf life n (s.noticesOf cfg e.task.key)).isSome = e.answered := by
  intro e mem n asks
  have kept := h.awaitsKept apart
  obtain ⟨life, is, open_, within, ans⟩ := kept.asks e mem n asks
  exact ⟨life, is, open_, within, kept.opened e mem, ans⟩

/-- No queued task waits for a question that has an answer: in every state an invocation reaches,
when the ids `uuid4` made in it do not collide, of every queued task that waits for the answer to
question `n`, its key's notices log holds no answer to question `n` of the key's life. -/
theorem Reachable.waiting_unanswered {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) :
    ∀ e ∈ s.queue.queued, e.waits = true → ∀ n, e.question = some n →
      ∃ life, s.lifeOf cfg e.task.key = some life ∧ Notices.answerOf life n (s.noticesOf cfg e.task.key) = none := by
  intro e mem waits n asks
  obtain ⟨life, is, _, _, _, ans⟩ := h.awaits apart e (List.mem_append_left _ mem) n asks
  have unanswered : e.answered = false := by simpa [QueueEntry.waits, asks] using waits
  rw [unanswered] at ans
  exact ⟨life, is, by simpa using ans⟩

/-- A task runs again after a question only once the answer is in its notices log: in every state
an invocation reaches, when the ids `uuid4` made in it do not collide, of every running task whose
attempt asked question `n`, its key's notices log holds an answer to question `n` of the key's life:
the queue started it only once the answer reached it (`Contraagent.Reachable.running_answered`). -/
theorem Reachable.continued_answered {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) :
    ∀ e ∈ s.queue.running, ∀ n, e.question = some n →
      ∃ life m, s.lifeOf cfg e.task.key = some life ∧ Notices.answerOf life n (s.noticesOf cfg e.task.key) = some m := by
  intro e mem n asks
  obtain ⟨life, is, _, _, _, ans⟩ := h.awaits apart e (List.mem_append_right _ mem) n asks
  rw [h.components.queue.running_answered e mem (by rw [asks]; rfl)] at ans
  obtain ⟨m, found⟩ := Option.isSome_iff_exists.mp ans
  exact ⟨life, m, is, found⟩

/-- An answer in the notices log reaches every queued task that waits for it: in every state an
invocation reaches, when the ids `uuid4` made in it do not collide, once a key's notices log holds
an answer to question `n` of the key's question life (`questionLife`), no queued task of the key
waits for question `n`, and a pass may start each such task at any time. -/
theorem Reachable.answered_wakes {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) (key : Key) (n : Nat)
    (holds : (Notices.answerOf (s.questionLife cfg key) n (s.noticesOf cfg key)).isSome = true) :
    ∀ e ∈ s.queue.queued, e.task.key = key → e.question = some n →
      e.waits = false ∧ ∀ now, startable now s.queue e = true := by
  intro e mem its asks
  obtain ⟨life, is, _, _, _, ans⟩ := h.awaits apart e (List.mem_append_left _ mem) n asks
  rw [its] at is ans
  rw [questionLife_of is, ans] at holds
  refine ⟨by simp [QueueEntry.waits, holds], fun now => ?_⟩
  exact h.components.queue.startable_of_answered now mem (by rw [asks]; rfl) holds

/-- The send of an answer wakes the tasks that wait for it. When the run's send of an answer to
question `number` of the task of `key` leaves the key's notices log holding an answer to it, no
queued task of the key waits for that question after it, and a pass may start each such task at any
time. -/
theorem sendAnswer_wakes {cfg : PipelineConfig} {s : PipelineState} (reached : Contraagent.Reachable cfg.queue s.queue)
    (key : Key) (number : Nat) (text : String)
    (holds : (Notices.answerOf (s.questionLife cfg key) number ((s.sendAnswer cfg key number text).noticesOf cfg key)).isSome
      = true) :
    ∀ e ∈ (s.sendAnswer cfg key number text).queue.queued, e.task.key = key → e.question = some number →
      e.waits = false ∧ ∀ now, startable now (s.sendAnswer cfg key number text).queue e = true := by
  have woken : (s.sendAnswer cfg key number text).queue = Contraagent.wake s.queue key number := by
    unfold PipelineState.sendAnswer wakeAnswered
    rw [ite_eq_left (by rw [noticesOf_sendAnswer] at holds; exact holds)]
    rfl
  have queue : Contraagent.Reachable cfg.queue (s.sendAnswer cfg key number text).queue := by
    rw [woken]; exact .woken _ _ _ reached
  intro e mem its asks
  have waits := wake_waits s.queue key number e (by rw [← woken]; exact mem) its asks
  refine ⟨waits, fun now => queue.startable_of_answered now mem (by rw [asks]; rfl) ?_⟩
  simpa [QueueEntry.waits, asks] using waits

/-- The close's answer with no value to question `q.2` of the task of `q.1`, when its append does not
fail, wakes the tasks that wait for it, as `sendAnswer_wakes` says. -/
theorem closeOne_wakes {cfg : PipelineConfig} {s : PipelineState} (reached : Contraagent.Reachable cfg.queue s.queue)
    (lost : List Key) (q : Key × Nat) (kept : q.1 ∉ lost)
    (holds : (Notices.answerOf (s.questionLife cfg q.1) q.2 ((closeOne cfg lost s q).noticesOf cfg q.1)).isSome = true) :
    ∀ e ∈ (closeOne cfg lost s q).queue.queued, e.task.key = q.1 → e.question = some q.2 →
      e.waits = false ∧ ∀ now, startable now (closeOne cfg lost s q).queue e = true := by
  have sends : closeOne cfg lost s q = ({ s with driver := (s.driver.answer q.1 q.2).1 } : PipelineState).sendAnswer cfg
      q.1 q.2 Notices.noAnswer := by
    unfold closeOne
    simp only [show lost.contains q.1 = false by simpa using kept, Bool.false_eq_true, ↓reduceIte]
  rw [sends] at holds ⊢
  exact sendAnswer_wakes (s := { s with driver := (s.driver.answer q.1 q.2).1 }) reached q.1 q.2 _ holds

/-- An answer of flow code wakes the tasks that wait for it, as `Reachable.answered_wakes` says of
the state it leaves. -/
theorem Reachable.answer_wakes {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) (key : Key) (number : Nat) (text : String)
    (holds : (Notices.answerOf ((s.answer cfg key number text).questionLife cfg key) number
      ((s.answer cfg key number text).noticesOf cfg key)).isSome = true) :
    ∀ e ∈ (s.answer cfg key number text).queue.queued, e.task.key = key → e.question = some number →
      e.waits = false ∧ ∀ now, startable now (s.answer cfg key number text).queue e = true :=
  (Reachable.answer key number text h).answered_wakes apart key number holds

/-- The poll's answer with no value to a question nothing reads, when its append does not fail,
wakes the tasks that wait for it, as `Reachable.answered_wakes` says of the state it leaves. -/
theorem Reachable.pollAsk_wakes {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) (key : Key)
    (goes : s.runs key = true ∨ s.goesOn key = true) (begun : s.unbegun cfg key = false) (number : Nat)
    (holds : (Notices.answerOf ((s.pollAsk cfg key true).questionLife cfg key) number
      ((s.pollAsk cfg key true).noticesOf cfg key)).isSome = true) :
    ∀ e ∈ (s.pollAsk cfg key true).queue.queued, e.task.key = key → e.question = some number →
      e.waits = false ∧ ∀ now, startable now (s.pollAsk cfg key true).queue e = true :=
  (Reachable.pollAsk key true h goes begun).answered_wakes apart key number holds

/-- A task that waits for an answer holds no slot and no reservation under the run spend cap: in
every state a run reaches, no task of the key of a queued task runs, for the queue holds one task of
each key (`KeysOnce`), and every key that holds a reservation runs (`SpendKept.running`). So the
queue's bound on the tasks that run (`Contraagent.Reachable.running_le`) and the run's bound on what
it spent (`Reachable.runSpent_le`) keep their statements, which count only the running tasks and the
reservations held. What makes it exclusive it keeps: the queue counts it with the running tasks for
claims and conflicts (`Contraagent.ReachableWithin.capacity`, `Contraagent.ReachableApart.apart_both`). -/
theorem Reachable.waiting_holds_nothing {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) :
    ∀ e ∈ s.queue.queued, s.runs e.task.key = false ∧ e.task.key ∉ s.runSpend.held.map (·.1) := by
  intro e mem
  have free := h.components.queue.keysOnce.queued_free mem
  have idle : s.runs e.task.key = false := by
    unfold runs
    cases any : s.queue.running.any (·.task.key == e.task.key) with
    | false => rfl
    | true =>
      obtain ⟨r, held, same⟩ := List.any_eq_true.mp any
      exact absurd (by simpa using same) (free r held)
  refine ⟨idle, fun reserved => ?_⟩
  have runs := (h.spendSince 0).kept.running _ reserved
  rw [idle] at runs
  cases runs

/-- Every key the queue holds queued is open in the driver: its task is still to give its result. -/
theorem Reachable.queued_open {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) :
    ∀ e ∈ s.queue.queued, e.task.key ∈ s.driver.«open» := by
  intro e mem
  have wired := h.wired apart
  have parts := h.components
  have sent : e.task.key ∈ s.driver.sent := (wired.given.queued e mem).1
  have queuedKey : e.task.key ∈ s.driver.queuedKeys := sent_queued parts.driver sent
  refine FlowDriverState.open_of_queued parts.driver.keys (.inl queuedKey) ?_
  cases done : s.driver.isDone e.task.key with
  | false => rfl
  | true =>
    exfalso
    obtain ⟨result, held, same⟩ := List.any_eq_true.mp done
    have given := parts.driver.done_given result held
    rw [show result.key = e.task.key by simpa using same] at given
    have resulted : e.task.key ∈ s.driver.resultKeys := by
      unfold FlowDriverState.resultKeys
      exact List.mem_append_left _ (List.mem_append_left _ given)
    obtain ⟨r, told, _, rkey⟩ := mem_finishedKeys.mp (wired.results.subset resulted)
    exact h.ended_not_held apart (.inr told) e (List.mem_append_left _ mem) rkey.symm

/-! ## The close of the questions the waiting tasks wait for -/

/-- An answer the notices log holds stays as the run sends an answer. -/
theorem sendAnswer_stays {cfg : PipelineConfig} {s : PipelineState} (ended : s.LogsEnded) (key k : Key) (number : Nat)
    (text : String) {l m : Nat} (was : (Notices.answerOf l m (s.noticesOf cfg k)).isSome = true) :
    (Notices.answerOf l m ((s.sendAnswer cfg key number text).noticesOf cfg k)).isSome = true := by
  rw [noticesOf_sendAnswer, withNotices_noticesOf ended _ _ _ (Notices.sendAnswer_grows _ _ _ _)]
  split
  · rename_i same
    subst same
    obtain ⟨extra, is, calm, _⟩ := sendAnswer_calm (s.questionLife cfg key) number text (!s.questionLive cfg key number)
      (s.noticesOf cfg key)
    rw [is]
    exact (answer_append l m _ extra fun mem => (calm _ mem).1 rfl).mpr (.inl was)
  · exact was

theorem closeEach_stays {cfg : PipelineConfig} (lost : List Key) (k : Key) {l m : Nat} :
    ∀ (qs : List (Key × Nat)) (s : PipelineState), s.LogsEnded → (Notices.answerOf l m (s.noticesOf cfg k)).isSome = true →
      (Notices.answerOf l m ((qs.foldl (closeOne cfg lost) s).noticesOf cfg k)).isSome = true
  | [], _, _, was => was
  | q :: rest, s, ended, was => by
    simp only [List.foldl_cons]
    unfold closeOne
    split
    · exact closeEach_stays lost k rest s ended was
    · exact closeEach_stays lost k rest _ ((ended.same (t := { s with driver := (s.driver.answer q.1 q.2).1 }) rfl rfl).sendAnswer
        cfg q.1 q.2 _) (sendAnswer_stays (s := { s with driver := (s.driver.answer q.1 q.2).1 }) (ended.same rfl rfl) _ _ _ _ was)

/-- The close's answer with no value to a question a queued task waits for, when its append does not
fail: the task's key's life goes on and holds the question, and the key's notices log is open
(`Awaits`), so the log holds an answer to the question after it. -/
theorem closeOne_answers {cfg : PipelineConfig} {s : PipelineState} (h : Awaits cfg s) (ended : s.LogsEnded)
    (reached : Contraagent.Reachable cfg.queue s.queue) (lost : List Key) (q : Key × Nat) (kept : q.1 ∉ lost)
    {e : QueueEntry} (held : e ∈ s.queue.queued) (its : e.task.key = q.1) (asks : e.question = some q.2) :
    (Notices.answerOf (s.questionLife cfg q.1) q.2 ((closeOne cfg lost s q).noticesOf cfg q.1)).isSome = true := by
  obtain ⟨l, is, open_, within, _⟩ := h.asks e (List.mem_append_left _ held) q.2 asks
  have opened := h.opened e (List.mem_append_left _ held) (reached.unmarked e held)
  rw [its] at is open_ within opened
  have live : s.questionLive cfg q.1 q.2 = true := by
    unfold questionLive
    rw [is]
    simp [open_, within]
  have ql : s.questionLife cfg q.1 = l := questionLife_of is
  unfold closeOne
  simp only [show lost.contains q.1 = false by simpa using kept, Bool.false_eq_true, ↓reduceIte]
  rw [noticesOf_sendAnswer, withNotices_noticesOf (ended.same (t := { s with driver := (s.driver.answer q.1 q.2).1 }) rfl rfl)
    _ _ _ (Notices.sendAnswer_grows _ _ _ _), ite_eq_left rfl]
  change (Notices.answerOf (s.questionLife cfg q.1) q.2 (Notices.sendAnswer (s.questionLife cfg q.1) q.2 Notices.noAnswer
    (!s.questionLive cfg q.1 q.2) (s.noticesOf cfg q.1)).1).isSome = true
  rw [ql, live]
  cases found : Notices.answerOf l q.2 (s.noticesOf cfg q.1) with
  | some n =>
    rw [Notices.sendAnswer_again _ _ _ _ _ found, found]
    rfl
  | none =>
    rw [Bool.not_true, Notices.sendAnswer_sent _ _ _ _ found opened]
    exact (answer_append l q.2 _ _ (by simp)).mpr (.inr ⟨_, _, List.mem_singleton_self _⟩)

/-- The close keeps the life of every key and each queued task, with its question. -/
theorem closeOne_frame {cfg : PipelineConfig} (lost : List Key) (s : PipelineState) (q : Key × Nat) :
    (∀ k, (closeOne cfg lost s q).questionLife cfg k = s.questionLife cfg k)
      ∧ ∀ e ∈ s.queue.queued, ∃ e' ∈ (closeOne cfg lost s q).queue.queued, e'.task = e.task ∧ e'.question = e.question := by
  have step := closeOne_step cfg lost s q
  refine ⟨fun k => by rw [step.shape]; rfl, fun e mem => ?_⟩
  obtain ⟨e', held, task, question, _⟩ := step.woken.queued_to e mem
  exact ⟨e', held, task.symm, question.symm⟩

/-- The close answers each question a queued task waits for, when its append does not fail. -/
theorem closeEach_answers {cfg : PipelineConfig} (lost : List Key) :
    ∀ (qs : List (Key × Nat)) (s : PipelineState), Awaits cfg s → s.LogsEnded → Contraagent.Reachable cfg.queue s.queue →
      ∀ q ∈ qs, q.1 ∉ lost → (∃ e ∈ s.queue.queued, e.task.key = q.1 ∧ e.question = some q.2) →
        (Notices.answerOf (s.questionLife cfg q.1) q.2 ((qs.foldl (closeOne cfg lost) s).noticesOf cfg q.1)).isSome = true
  | [], _, _, _, _, _, mem, _, _ => nomatch mem
  | q' :: rest, s, h, ended, reached, q, mem, kept, ⟨e, held, its, asks⟩ => by
    simp only [List.foldl_cons]
    have endedNext : (closeOne cfg lost s q').LogsEnded := by
      unfold closeOne
      split
      · exact ended
      · exact (ended.same (t := { s with driver := (s.driver.answer q'.1 q'.2).1 }) rfl rfl).sendAnswer cfg q'.1 q'.2 _
    have awaitsNext : Awaits cfg (closeOne cfg lost s q') := Awaits.closeEach lost [q'] s h ended reached
    have reachedNext := (closeOne_step cfg lost s q').woken.reachable reached
    obtain ⟨lives, tasks⟩ := closeOne_frame lost s q'
    rcases List.mem_cons.mp mem with same | later
    · subst same
      exact closeEach_stays lost q.1 rest _ endedNext (closeOne_answers h ended reached lost q kept held its asks)
    · obtain ⟨e', held', task, question⟩ := tasks e held
      have next := closeEach_answers lost rest _ awaitsNext endedNext reachedNext q later kept
        ⟨e', held', by rw [task]; exact its, by rw [question]; exact asks⟩
      rw [lives] at next
      exact next

/-- No deadlock between a task that waits for an answer and the flow call that must answer it. In
a state an invocation reaches, when the ids `uuid4` made in it do not collide and the run closes the
questions the queued tasks wait for (`closes`: the flow is quiescent and only a task may answer a
flow call, nothing runs, no retry is waited for, every queued task waits for an answer, or for a task
it comes after, or is kept from beginning an attempt only by what the waiting tasks hold, or by the
starvation guard for such a task, and one waits for an answer, and the poll gave the driver every
row and question of each task that runs or waits): after the close, for each question `q` a queued task waits for whose
answer's append does not fail (`q.1 ∉ lost`), the notices log of `q.1` holds an answer to question
`q.2` of the key's life, no queued task of `q.1` waits for it, and a pass may start each such task
now; and no flow call is closed before it (`FlowDriverState.closeStuck` closes nothing), for the
key of a waiting task is still to give its result (`FlowDriverState.closeStuck_waits_for_open`). So
a flow call that awaits the result of the task it must answer gets it after the task reads
`no_answer`. -/
theorem Reachable.no_deadlock {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) {env : PipelineEnv} {ready : Bool} {now : Time} {lost : List Key}
    (closes : s.closes cfg env ready now = true) :
    (∀ q ∈ awaited s.queue, q.1 ∉ lost →
      (∃ life, (s.closeAsked cfg env ready now lost).lifeOf cfg q.1 = some life
          ∧ (Notices.answerOf life q.2 ((s.closeAsked cfg env ready now lost).noticesOf cfg q.1)).isSome = true)
        ∧ ∀ e ∈ (s.closeAsked cfg env ready now lost).queue.queued, e.task.key = q.1 → e.question = some q.2 →
          e.waits = false ∧ startable now (s.closeAsked cfg env ready now lost).queue e = true)
      ∧ s.driver.closeStuck ready = (s.driver, false) := by
  have after := Reachable.closeAsked env ready now lost h
  have kept := h.awaitsKept apart
  have folded : s.closeAsked cfg env ready now lost = (awaited s.queue).foldl (closeOne cfg lost) s := by
    unfold PipelineState.closeAsked; rw [ite_eq_left closes]
  refine ⟨fun q mem notLost => ?_, ?_⟩
  · obtain ⟨e, held, found⟩ := List.mem_filterMap.mp mem
    have waits : e.waits = true := by
      cases hw : e.waits
      · simp [hw] at found
      · rfl
    have asks : e.question = some q.2 ∧ e.task.key = q.1 := by
      simp only [waits, ↓reduceIte] at found
      obtain ⟨n, is, pair⟩ := Option.map_eq_some_iff.mp found
      rw [← pair]
      exact ⟨is, rfl⟩
    obtain ⟨life, is, _⟩ := kept.asks e (List.mem_append_left _ held) q.2 asks.1
    rw [asks.2] at is
    have answers := closeEach_answers lost (awaited s.queue) s kept h.logsEnded h.components.queue q mem notLost
      ⟨e, held, asks.2, asks.1⟩
    rw [← folded, questionLife_of is] at answers
    have life' : (s.closeAsked cfg env ready now lost).lifeOf cfg q.1 = some life := by
      rw [(closeAsked_step cfg s env ready now lost).shape]; exact is
    refine ⟨⟨life, life', answers⟩, fun e' held' its' asks' => ?_⟩
    obtain ⟨waits', start⟩ := after.answered_wakes apart q.1 q.2 (by rw [questionLife_of life']; exact answers) e' held'
      its' asks'
    exact ⟨waits', start now⟩
  · unfold PipelineState.closes at closes
    simp only [Bool.and_eq_true] at closes
    obtain ⟨⟨⟨⟨_, _⟩, _⟩, waiting⟩, _⟩ := closes
    unfold waitsForAnswers at waiting
    simp only [Bool.and_eq_true, List.any_eq_true] at waiting
    obtain ⟨⟨e, held, _⟩, _⟩ := waiting
    refine FlowDriverState.closeStuck_waits_for_open s.driver ready fun none_ => ?_
    have opened := h.queued_open apart e held
    rw [none_] at opened
    cases opened

/-- The run closes no question while a task could begin an attempt: when it closes, each queued task
that would begin one is not startable, or what it needs is not free. A task the flow just queued
that could start starts first, and reads no `no_answer` its flow had no turn to prevent. -/
theorem closes_none_startable {cfg : PipelineConfig} {s : PipelineState} {env : PipelineEnv} {ready : Bool}
    {now : Time} (closes : s.closes cfg env ready now = true) :
    ∀ e ∈ s.queue.queued, e.question = none →
      startable now s.queue e = false ∨ free (s.queueEnv cfg env) s.queue e.task = false
        ∨ guardedByWaiting cfg.queue (s.queueEnv cfg env) now s.queue e = true := by
  unfold PipelineState.closes at closes
  simp only [Bool.and_eq_true] at closes
  exact waitsForAnswers_held _ _ now s.queue closes.1.2

/-- When the run closes the questions, the queue's loop does not stop and gives up nothing: nothing
runs, no retry is waited for, and nothing but answers may let a queued task start (`closes`), so after
any pass that leaves the queue as it is, the loop makes another pass or waits for answers
(`Contraagent.afterPass`). And in no state does the loop stop while a queued task waits for an answer
(`Contraagent.afterPass_stop`). -/
theorem close_never_stops {cfg : PipelineConfig} {s : PipelineState} {env : PipelineEnv} {ready : Bool} {now : Time}
    (closes : s.closes cfg env ready now = true) (before : QueueState) :
    afterPass cfg.queue (s.queueEnv cfg env) now before s.queue = .again
      ∨ afterPass cfg.queue (s.queueEnv cfg env) now before s.queue = .answers := by
  unfold PipelineState.closes at closes
  simp only [Bool.and_eq_true] at closes
  obtain ⟨⟨⟨⟨_, idle⟩, retry⟩, waiting⟩, _⟩ := closes
  have some_ : s.queue.queued.isEmpty = false := by
    unfold waitsForAnswers at waiting
    simp only [Bool.and_eq_true, List.any_eq_true] at waiting
    obtain ⟨⟨e, held, _⟩, _⟩ := waiting
    cases hq : s.queue.queued with
    | nil => rw [hq] at held; cases held
    | cons _ _ => rfl
  have noRetry : nextRetry now s.queue = none := by simpa using retry
  unfold afterPass
  split
  · exact .inl rfl
  · right
    simp [some_, noRetry]

theorem afterPass_waiting (cfg : QueueConfig) (env : QueueEnv) (now : Time) (before after : QueueState)
    (waiting : ∃ e ∈ after.queued, e.waits = true) : afterPass cfg env now before after ≠ .stop := by
  intro stops
  obtain ⟨e, held, _⟩ := waiting
  rw [(afterPass_stop cfg env now before after stops).1] at held
  cases held

/-! ## An answer that cannot be appended -/

/-- An answer of flow code that cannot be appended leaves the queue and the notices logs as they
were: the task still waits, and its question is still one the run's close answers (`awaited`). -/
theorem answerFailed_waits (cfg : PipelineConfig) (s : PipelineState) :
    s.answerFailed.queue = s.queue ∧ (∀ key, s.answerFailed.noticesOf cfg key = s.noticesOf cfg key)
      ∧ awaited s.answerFailed.queue = awaited s.queue :=
  ⟨rfl, fun _ => rfl, rfl⟩

/-- The poll's answer with no value whose append fails (`written = false`) leaves the queue and the
notices logs as they were. -/
theorem pollAsk_lost_waits (cfg : PipelineConfig) (s : PipelineState) (key : Key) :
    (s.pollAsk cfg key false).queue = s.queue ∧ ∀ k, (s.pollAsk cfg key false).noticesOf cfg k = s.noticesOf cfg k := by
  unfold PipelineState.pollAsk
  split
  · exact ⟨rfl, fun _ => rfl⟩
  · split
    · split
      · rename_i yes
        simp at yes
      · exact ⟨rfl, fun _ => rfl⟩
    · exact ⟨rfl, fun _ => rfl⟩

/-- The close changes nothing of a key it sends no answer to: its notices log and its queued tasks
stay. -/
theorem closeEach_other {cfg : PipelineConfig} (lost : List Key) (k : Key) :
    ∀ (qs : List (Key × Nat)) (s : PipelineState), s.LogsEnded → (∀ q ∈ qs, q.1 ∉ lost → q.1 ≠ k) →
      (qs.foldl (closeOne cfg lost) s).noticesOf cfg k = s.noticesOf cfg k
        ∧ ∀ e ∈ s.queue.queued, e.task.key = k → e ∈ (qs.foldl (closeOne cfg lost) s).queue.queued
  | [], _, _, _ => ⟨rfl, fun _ mem _ => mem⟩
  | q :: rest, s, ended, apart => by
    simp only [List.foldl_cons]
    have one : (closeOne cfg lost s q).noticesOf cfg k = s.noticesOf cfg k
        ∧ ∀ e ∈ s.queue.queued, e.task.key = k → e ∈ (closeOne cfg lost s q).queue.queued := by
      unfold closeOne
      split
      · exact ⟨rfl, fun _ mem _ => mem⟩
      · rename_i sent
        have other : q.1 ≠ k := apart q List.mem_cons_self (by simpa using sent)
        refine ⟨?_, fun e mem its => ?_⟩
        · rw [noticesOf_sendAnswer, withNotices_noticesOf (ended.same (t := { s with driver := (s.driver.answer q.1 q.2).1 })
            rfl rfl) _ _ _ (Notices.sendAnswer_grows _ _ _ _), ite_eq_right other]
          rfl
        · unfold PipelineState.sendAnswer wakeAnswered
          split
          · show e ∈ (Contraagent.wake s.queue q.1 q.2).queued
            rw [wake_queued]
            refine List.mem_map.mpr ⟨e, mem, ?_⟩
            have : (e.task.key == q.1) = false := by simpa [its] using Ne.symm other
            simp [QueueEntry.answer, this]
          · exact mem
    have endedNext : (closeOne cfg lost s q).LogsEnded := by
      unfold closeOne
      split
      · exact ended
      · exact (ended.same (t := { s with driver := (s.driver.answer q.1 q.2).1 }) rfl rfl).sendAnswer cfg q.1 q.2 _
    obtain ⟨notices, tasks⟩ := closeEach_other lost k rest _ endedNext fun q' mem => apart q' (List.mem_cons_of_mem _ mem)
    exact ⟨notices.trans one.1, fun e mem its => tasks e (one.2 e mem its) its⟩

/-- An answer with no value whose append fails at the close (`q.1 ∈ lost`) changes nothing of its
key: in a state an invocation reaches, when the ids `uuid4` made in it do not collide, of a question
`q` a queued task waits for, the task still waits for it after the close, the key's notices log is
as it was and holds no answer to it, and the question is one a later close answers (`awaited`). -/
theorem Reachable.closeAsked_lost_waits {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) (env : PipelineEnv) (ready : Bool) (now : Time)
    (lost : List Key) {q : Key × Nat} (mem : q ∈ awaited s.queue) (failed : q.1 ∈ lost) :
    (∃ e ∈ (s.closeAsked cfg env ready now lost).queue.queued, e.task.key = q.1 ∧ e.question = some q.2 ∧ e.waits = true)
      ∧ (s.closeAsked cfg env ready now lost).noticesOf cfg q.1 = s.noticesOf cfg q.1
      ∧ (∃ life, s.lifeOf cfg q.1 = some life ∧ Notices.answerOf life q.2 (s.noticesOf cfg q.1) = none)
      ∧ q ∈ awaited (s.closeAsked cfg env ready now lost).queue := by
  obtain ⟨e, held, found⟩ := List.mem_filterMap.mp mem
  have waits : e.waits = true := by
    cases hw : e.waits
    · simp [hw] at found
    · rfl
  have asks : e.question = some q.2 ∧ e.task.key = q.1 := by
    simp only [waits, ↓reduceIte] at found
    obtain ⟨n, is, pair⟩ := Option.map_eq_some_iff.mp found
    rw [← pair]
    exact ⟨is, rfl⟩
  have stays : (s.closeAsked cfg env ready now lost).noticesOf cfg q.1 = s.noticesOf cfg q.1
      ∧ ∀ e ∈ s.queue.queued, e.task.key = q.1 → e ∈ (s.closeAsked cfg env ready now lost).queue.queued := by
    unfold PipelineState.closeAsked
    split
    · exact closeEach_other lost q.1 _ s h.logsEnded fun q' _ kept same => kept (same ▸ failed)
    · exact ⟨rfl, fun _ mem _ => mem⟩
  have still := stays.2 e held asks.2
  obtain ⟨life, is, unanswered⟩ := h.waiting_unanswered apart e held waits q.2 asks.1
  rw [asks.2] at is unanswered
  refine ⟨⟨e, still, asks.2, asks.1, waits⟩, stays.1, ⟨life, is, unanswered⟩, ?_⟩
  exact List.mem_filterMap.mpr ⟨e, still, found⟩

end PipelineState

/-- info: 'Contraagent.PipelineState.Reachable.awaits' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.awaits

/-- info: 'Contraagent.PipelineState.Reachable.waiting_unanswered' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.waiting_unanswered

/-- info: 'Contraagent.PipelineState.Reachable.continued_answered' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.continued_answered

/-- info: 'Contraagent.PipelineState.sendAnswer_wakes' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.sendAnswer_wakes

/-- info: 'Contraagent.PipelineState.Reachable.waiting_holds_nothing' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.waiting_holds_nothing

/-- info: 'Contraagent.PipelineState.Reachable.no_deadlock' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.no_deadlock

/-- info: 'Contraagent.PipelineState.close_never_stops' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.close_never_stops

/-- info: 'Contraagent.PipelineState.closes_none_startable' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.closes_none_startable

/-- info: 'Contraagent.PipelineState.Reachable.closeAsked_lost_waits' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.closeAsked_lost_waits

end Contraagent
