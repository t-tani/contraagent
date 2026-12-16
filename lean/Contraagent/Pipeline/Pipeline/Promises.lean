import Contraagent.Pipeline.Pipeline.Outcomes
import Contraagent.Pipeline.Pipeline.Unstarted
import Contraagent.Pipeline.Pipeline.Carry
import Contraagent.Backends.Launch.Reported
import Contraagent.Runs.Spend.Total
import Contraagent.Runs.Emitted.Numbered

/-!
# What flow code may rely on

Flow code, and a person who reviews a pipeline, relies on what a run promises it. This file states
each promise as one theorem, in the promise's own words, and proves it from the theorems of the
other files (`Pipeline/Pipeline/`, `Backends/Launch/`, `Runs/`). It adds no state and no step. A
state of a run is one that an invocation reaches (`PipelineState.Reachable cfg began ids s`), after
the earlier invocations of the run (`PipelineState.Invocations cfg done began`).

The promises:

- A finished attempt's result is final (`result_final`), and what flow code sends again to a task
  a resume skipped is handed to no session (`resent_unhanded`).
- A notice of flow code with an id takes effect once in each life of the task's notices
  (`notice_once`); flow code reads whether it was handed or not taken (`notice_outcome_true`); the
  outcome stays once it is read (`notice_outcome_final`), every notice has one once its task ended
  (`notice_decided_at_end`), a notice whose write failed once its task ended gets the outcome the
  write would have given (`notice_failed_decided`), and a resume keeps them
  (`notice_outcomes_resumed`, `notice_resent`).
- A cancel is recorded before the queue is told (`cancel_recorded_first`); flow code gets the
  cancel with its reason in place of the task's result (`cancel_wins`), only once the task's
  processes stopped (`cancel_stopped`); a recorded cancel is final across resumes
  (`cancel_final`); and once the run stops, it records no cancel (`stopped_no_cancel`).
- What an `Arrivals` gives flow code, the rows, the results, the questions, the deadlines and the
  outcomes of notices, is recorded in one order, and a resume that follows the record gives it in
  that order (`arrivals_recorded`): it can always take the record's next item, or waits for the
  item's task (`resume_takes_record`), and the item is of the attempt the resume skipped on
  (`resume_same_attempt`).
- Emitted rows are on disk before flow code gets them (`rows_on_disk`), numbered 0, 1, … in each
  life of each key (`rows_numbered`), and the rows of a life that an end cut are carried into the
  next life at the same numbers (`rows_carried`), which reach flow code again on a resume that
  follows its record (`carried_reread`).
- Every settle of a launch round records its cost, or that its cost is not known
  (`spend_recorded`); a launch's cost counts its subagents (`launch_cost`); and the run spend cap
  bounds what the launches truly cost (`run_spend_bounded`).
- An answer answers one question of the life that asked (`answer_one_question`), and no task stays
  waiting for an answer once the flow is quiescent (`no_wait_left`).

## What the promises assume of the outside

Each assumption is named once, and a theorem takes, besides the state of a run, only these:

- `IdsApart`: the ids `uuid4` makes in one invocation do not collide.
- `RunnerStops` (`Pipeline/Pipeline/Cancels.lean`): a runner returns a task's outcome only once
  every process of the task's launches stopped, and starts none for the task after.
- `ReportsTrue`: a coding agent that reports a cost reports what its session truly cost. Over the
  spend log it is `Spends` (`Runs/Spend/Charges.lean`): each round that reported a cost cost that,
  and each round whose cost was not known cost at most its reservation and `δ`.
- `FlowDecides`: flow code decides by what it read. A flow call that read the same items asks the
  same of the run in the same order, so when it asks an `Arrivals` that follows its record for its
  next item, it has added the source of the record's next item, as the invocation that recorded it
  had. It is an assumption on flow code, which contraagent cannot enforce.

The other promises of the runner are premises of the steps of `PipelineState.Reachable`, so every
state of a run satisfies them: a runner returns no `duplicate_key` and no `skipped`; an ok outcome
has no stop the queue retries (`RETRY_ON`); a task whose life of emitted rows could not begin ends
`launch_failed`; a task ends holding no reservation; the stop `asked` names a question of the
task's life (`StopsAsked`) (all `done`); a round reserves only while its task runs (`Reserves`) and
settles a reservation it holds (`Settles`); and a resume follows a power loss that cut at most the
last append of each log (`CutWrites`).

## What is not stated here

- A settle writes its `charged` row whole (`settle`); a row whose append fails is counted only on
  the rows of the spend log (`lost_counted`), not in a run.
-/

namespace Contraagent

/-! ## What the promises assume of the outside -/

/-- The ids `uuid4` makes for the tasks of one invocation's task calls do not collide. -/
def IdsApart (ids : List Task) : Prop :=
  (ids.map (·.id)).Nodup

/-- A coding agent that reports a cost reports what its session truly cost: `reported`, when it is a
cost, is `truth`. -/
def ReportsTrue (reported : Option Cost) (truth : Cost) : Prop :=
  ∀ cost, reported = some cost → cost = truth

/-- Flow code decides by what it read: a flow call that read the same items asks the same of the run,
in the same order. So when flow code asks the `Arrivals` `a` for its next item in the state `s`, and
`a` follows its record, the record's next item is the next of one of the sources flow code added to
`a` (`FlowDriverState.offers`), as it was in the invocation that recorded it. -/
def FlowDecides (s : PipelineState) (a : Arrivals) : Prop :=
  a.follows = true → ∀ item, a.oracle[a.taken.length]? = some item → s.driver.offers a item = true

namespace PipelineState

namespace Promises

/-! ## A finished attempt's result is final -/

/-- A finished attempt's result is final: every resume gives flow code the same result, whatever
notices and answers the attempt got. Of a task a resume skipped (a `finished` event of a `skipped`
result of key `k` in the queue's log), the key's last journal row, as the invocation began, is a row
the run recorded of an attempt that ended ok, or, when the run recorded a cancel of `k`
(`cancelReplays`), of the attempt the cancel ended. It names a life of the key's emitted rows that is
complete with `n` rows, numbered 0 to `n − 1`, or none and `n` is 0, and every result of `k` that the
driver keeps or gave flow code is the one that row gives: `skipped`, with the `n` rows, the questions
of that life and the reason of a recorded cancel. What the attempt's sessions were handed is part of
the record (`Invocations.skipped_reuses`), and the resume compares none of it. -/
theorem result_final {cfg : PipelineConfig} {done : List (PipelineState × List Task × PipelineState)}
    {began : PipelineState} (chain : Invocations cfg done began) (before : ∀ inv ∈ done, IdsApart inv.2.1)
    {ids : List Task} {s : PipelineState} (h : Reachable cfg began ids s) (here : IdsApart ids)
    {result : TaskResult} (finished : QueueEvent.finished result ∈ s.queue.log) (skipped : result.stop = Stop.skipped) :
    ∃ row, s.lastRows.find? (·.key == result.task.key) = some row ∧ row ∈ journalRows cfg.format began.journal
      ∧ (row.ok = true ∨ (s.cancelReplays cfg result.task.key = true ∧ row.stop = Stop.cancelled))
      ∧ (∃ r attempt filledAfter filledFile life N, row = recordAttempt r attempt filledAfter filledFile life N)
      ∧ ∃ n, ((row.emittedLife = none ∧ n = 0)
            ∨ ∃ life, row.emittedLife = some life
              ∧ Emitted.countOf life (s.emittedOf cfg result.task.key) = some n
              ∧ Emitted.complete life (s.emittedOf cfg result.task.key) = true
              ∧ (Emitted.rowsOf life (s.emittedOf cfg result.task.key)).map (·.1) = List.range n)
        ∧ ∀ r ∈ s.driver.resultsOf result.task.key,
            r = { key := result.task.key, stop := Stop.skipped, emitted := n, asked := s.skipAsks cfg result.task.key,
                  reason := s.cancelOf cfg result.task.key } := by
  obtain ⟨row, found, read, ⟨recorded, _, mem, _, each⟩, _, _, judged, _, _, _, n, counted, _,
    only, _⟩ := chain.skipped_reuses before h here finished skipped
  refine ⟨row, found, read, ?_, each row mem, n, counted, only⟩
  rcases judged with ⟨_, _, _, _, _, _, ok, _⟩ | ⟨replays, _, ok | cancelled⟩
  · exact .inl ok
  · exact .inl ok
  · exact .inr ⟨replays, cancelled⟩
/-- info: 'Contraagent.PipelineState.Promises.result_final' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms result_final

/-- What flow code sends again to a task a resume skipped is handed to no session. Once the queue's
log tells of the end of a `skipped` result, the task's notices log is closed, and neither a notice
of flow code nor an answer of it adds a notice that a session could be handed
(`Reachable.skipped_sends_unhanded`). -/
theorem resent_unhanded {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (here : IdsApart ids) {result : TaskResult} {attempt : Nat}
    (ended : QueueEvent.ended result attempt ∈ s.queue.log) (skipped : result.stop = Stop.skipped) :
    Notices.closed (s.noticesOf cfg result.task.key) = true
      ∧ (∀ id text, Notices.notices ((s.notify cfg result.task.key id text).noticesOf cfg result.task.key)
          = Notices.notices (s.noticesOf cfg result.task.key))
      ∧ ∀ number text, Notices.notices ((s.answer cfg result.task.key number text).noticesOf cfg result.task.key)
          = Notices.notices (s.noticesOf cfg result.task.key) := by
  obtain ⟨closed, notify, answer, _⟩ := h.skipped_sends_unhanded here ended skipped
  refine ⟨closed, fun id text => ?_, fun number text => ?_⟩
  · obtain ⟨_, _, _, same, _⟩ := notify id text
    exact same
  · obtain ⟨_, _, _, same⟩ := answer number text
    exact same
/-- info: 'Contraagent.PipelineState.Promises.resent_unhanded' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms resent_unhanded

/-! ## A notice of flow code with an id -/

/-- A notice of flow code with an id takes effect once in each life: each life `l` of each key's
notices log holds at most one `sent` row with the id `i` (`Reachable.notices_once`). -/
theorem notice_once {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (key : Key) (l : Nat) (i : String) :
    ((Notices.placed 0 0 (s.noticesOf cfg key)).countP fun p => p.1 == l && Notices.sentWithId i p.2.2) ≤ 1 :=
  h.notices_once key l i
/-- info: 'Contraagent.PipelineState.Promises.notice_once' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms notice_once

/-- Flow code reads whether its notice was handed. Of the `i`-th notice of flow code, whose ticket has
the number `n`: the ticket names a notice of flow code in its key's log, sent in a life `l`; flow
code reads `handed` exactly when a `handed` row of life `l` names `n`, and `untaken` exactly when no
row hands `n` and life `l` ended (`Reachable.outcome_truthful`). -/
theorem notice_outcome_true {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) {i : Nat} {note : FlowNotice} {n : Nat}
    (held : s.notes[i]? = some note) (numbered : note.ticket = some (.ok n)) :
    ∃ l, (Notices.notices (s.noticesOf cfg note.key))[n]? = some ⟨.flow, l, none⟩
      ∧ (s.outcomeOf cfg i = some .handed ↔ ∃ before session point numbers after,
          s.noticesOf cfg note.key = before ++ .handed session point numbers :: after ∧ n ∈ numbers
            ∧ Notices.life before = l)
      ∧ (s.outcomeOf cfg i = some .untaken ↔ (∀ row ∈ s.noticesOf cfg note.key, Notices.handsNotice n row = false)
          ∧ (l < Notices.life (s.noticesOf cfg note.key)
            ∨ (l = Notices.life (s.noticesOf cfg note.key) ∧ Notices.closed (s.noticesOf cfg note.key) = true))) :=
  h.outcome_truthful held numbered
/-- info: 'Contraagent.PipelineState.Promises.notice_outcome_true' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms notice_outcome_true

/-- The outcome of a notice is final. Once flow code reads an outcome of its `i`-th notice, it reads
the same in every later state that keeps what the state decided (`NotesKept`), as every step of the
invocation does (`Reachable.steps_kept`, `Reachable.outcome_kept`). -/
theorem notice_outcome_final {cfg : PipelineConfig} {began began' : PipelineState} {ids ids' : List Task}
    {s t : PipelineState} (hs : Reachable cfg began ids s) (ht : Reachable cfg began' ids' t) (kept : NotesKept cfg s t)
    {i : Nat} {o : NoticeOutcome} (decided : s.outcomeOf cfg i = some o) : t.outcomeOf cfg i = some o :=
  hs.outcome_kept ht kept decided
/-- info: 'Contraagent.PipelineState.Promises.notice_outcome_final' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms notice_outcome_final

/-- Every notice has its outcome once its task ended. Once the queue's log tells of the end or the
deferral of the task of `key`, every notice flow code sent the task has a ticket, and flow code reads
an outcome of it (`Reachable.ended_decided`). -/
theorem notice_decided_at_end {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (here : IdsApart ids) {key : Key}
    (ended : s.endedKey key = true) {i : Nat} {note : FlowNotice} (held : s.notes[i]? = some note)
    (its : note.key = key) : (∃ ticket, note.ticket = some ticket) ∧ ∃ o, s.outcomeOf cfg i = some o :=
  h.ended_decided here ended held its
/-- info: 'Contraagent.PipelineState.Promises.notice_decided_at_end' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms notice_decided_at_end

/-- A notice whose write failed once its task's life ended gets the outcome the write would have given.
When the append of the notices the run holds for `key` fails and the current life of the key's notices
log ended, the run decides each in memory as the append would have, in the order flow code sent them:
it keeps the notices with the tickets that an append that is written gives them
(`place_failed_decides`). -/
theorem notice_failed_decided (cfg : PipelineConfig) (s : PipelineState) (key : Key)
    (ended : Notices.closed (s.noticesOf cfg key) = true) :
    (s.place cfg key true).notes = (s.place cfg key false).notes :=
  place_failed_decides cfg s key ended
/-- info: 'Contraagent.PipelineState.Promises.notice_failed_decided' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms notice_failed_decided

/-- A resume keeps the outcomes of notices. Of a task a resume skipped, the life of the notices log
that the key's last journal row names is the life of the attempt whose result flow code gets: the
current life of the log `N` the run recorded the row from, which the key's log extends. The notice
each id names in that life, and every outcome `N` decided, stay (`Invocations.skipped_life`). -/
theorem notice_outcomes_resumed {cfg : PipelineConfig}
    {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState}
    (chain : Invocations cfg done began) (before : ∀ inv ∈ done, IdsApart inv.2.1)
    {ids : List Task} {s : PipelineState} (h : Reachable cfg began ids s) {result : TaskResult}
    (finished : QueueEvent.finished result ∈ s.queue.log) (skipped : result.stop = Stop.skipped) :
    ∃ row N rest, s.lastRows.find? (·.key == result.task.key) = some row
      ∧ row ∈ journalRows cfg.format began.journal
      ∧ (∃ r attempt filledAfter filledFile life, r.task.key = result.task.key
          ∧ row = recordAttempt r attempt filledAfter filledFile life N)
      ∧ row.noticesLife = some (Notices.life N)
      ∧ s.noticesOf cfg result.task.key = N ++ rest
      ∧ (∀ i entry, Notices.named (Notices.life N) i N = some entry →
          Notices.named (Notices.life N) i (s.noticesOf cfg result.task.key) = some entry)
      ∧ ∀ (ticket : NoticeTicket) (o : NoticeOutcome),
          (∀ n, ticket = .ok n → ∃ l answers, (Notices.notices N)[n]? = some ⟨.flow, l, answers⟩) →
          Notices.outcome N ticket = some o → Notices.outcome (s.noticesOf cfg result.task.key) ticket = some o :=
  chain.skipped_life before h finished skipped
/-- info: 'Contraagent.PipelineState.Promises.notice_outcomes_resumed' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms notice_outcomes_resumed

/-- A notice that flow code sends again on a resume reads what it read before. Of a task a resume
skipped, once the queue reported its end, the id of a notice of flow code takes effect in the life
the task's last journal row names. A notice whose id that life names, with the text the log
records, adds no row to any log and gets that notice's ticket, of which flow code reads an outcome;
any other notice is refused, and no notice is sent (`Reachable.skipped_notify`). -/
theorem notice_resent {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (here : IdsApart ids) {r : TaskResult} {a : Nat}
    (ended : QueueEvent.ended r a ∈ s.queue.log) (skipped : r.stop = Stop.skipped) (id : Option String)
    (text : String) :
    s.noticeLife cfg r.task.key = (s.lastRows.find? (·.key == r.task.key)).bind (·.noticesLife)
      ∧ ((∃ l i ticket, s.noticeLife cfg r.task.key = some l ∧ id = some i
            ∧ Notices.named l i (s.noticesOf cfg r.task.key)
              = some (Notices.recorded text (cfg.maxLength r.task.key), ticket))
          → (∀ other, (s.notify cfg r.task.key id text).noticesOf cfg other = s.noticesOf cfg other)
            ∧ ∃ ticket, (s.notify cfg r.task.key id text).notes = s.notes ++ [⟨r.task.key, id, text, some ticket⟩]
              ∧ (s.notify cfg r.task.key id text).outcomeOf cfg s.notes.length ≠ none)
      ∧ ((¬ ∃ l i ticket, s.noticeLife cfg r.task.key = some l ∧ id = some i
            ∧ Notices.named l i (s.noticesOf cfg r.task.key)
              = some (Notices.recorded text (cfg.maxLength r.task.key), ticket))
          → ∃ reason, (s.notify cfg r.task.key id text).notes
              = s.notes ++ [⟨r.task.key, id, text, some (.error reason)⟩]
            ∧ Notices.notices ((s.notify cfg r.task.key id text).noticesOf cfg r.task.key)
              = Notices.notices (s.noticesOf cfg r.task.key)) :=
  h.skipped_notify here ended skipped id text
/-- info: 'Contraagent.PipelineState.Promises.notice_resent' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms notice_resent

/-! ## A cancel -/

/-- A cancel is recorded before the queue is told. Every running task the queue marked as cancelled
has its key's row in the cancels log (`Reachable.marked_recorded`); and a cancel whose row cannot be
written leaves the run as it was, and the code that asked gets an error (`cancelTask_failed`). -/
theorem cancel_recorded_first {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) :
    (∀ e ∈ s.queue.running, e.cancelled = true → (s.cancelOf cfg e.task.key).isSome = true)
      ∧ ∀ env key reason, s.resultHeld key = false → s.cancelOf cfg key = none → s.stopping = false →
          env.cancelFails key = true → s.cancelTask cfg env key reason = (s, .failed) :=
  ⟨h.marked_recorded, fun env key reason held none_ going fails =>
    cancelTask_failed cfg env s key reason held none_ going fails⟩
/-- info: 'Contraagent.PipelineState.Promises.cancel_recorded_first' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms cancel_recorded_first

/-- The cancel wins. Of a key whose cancel the cancels log records, every result the driver keeps or
gave flow code is the cancel, with the reason the log records, whatever the queue reported after
the row (`Reachable.cancel_wins`). -/
theorem cancel_wins {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (here : IdsApart ids) {key : Key} {reason : String}
    (recorded : s.cancelOf cfg key = some reason) : ∀ r ∈ s.driver.resultsOf key, r.reason = some reason :=
  h.cancel_wins here recorded
/-- info: 'Contraagent.PipelineState.Promises.cancel_wins' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms cancel_wins

/-- Flow code gets a task's result, the cancel included, only once the task stopped. The driver holds
a result of a key only once the queue's log tells of the task's end; from then on the queue holds no
task of the key, and, under the runner's promise (`RunnerStops`), no process of a launch of the task
runs (`Reachable.cancel_stopped`). -/
theorem cancel_stopped {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (here : IdsApart ids) {key : Key} {r : FlowResult}
    (held : r ∈ s.driver.resultsOf key) {processes : Key → Nat} (stops : RunnerStops s processes) :
    (∃ result, QueueEvent.finished result ∈ s.queue.log ∧ result.task.key = key)
      ∧ (∀ e ∈ s.queue.queued ++ s.queue.running, e.task.key ≠ key)
      ∧ processes key = 0 :=
  let ⟨finished, out, stopped⟩ := h.cancel_stopped here held
  ⟨finished, out, stopped processes stops⟩
/-- info: 'Contraagent.PipelineState.Promises.cancel_stopped' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms cancel_stopped

/-- A cancel is final across resumes. Of a key whose cancel the cancels log recorded as the invocation
began, in every state of the invocation: the log records it with the same reason
(`Reachable.cancel_kept`), the queue's log tells of no start of a task of the key, the queue holds no
task of the key (`Reachable.cancelled_unstarted`), and every result of the key that the driver keeps
or gave flow code is the cancel with that reason (`Reachable.cancel_wins`). -/
theorem cancel_final {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (here : IdsApart ids) {key : Key} {reason : String}
    (recorded : began.cancelOf cfg key = some reason) :
    s.cancelOf cfg key = some reason
      ∧ (∀ task attempt running slots, QueueEvent.start task attempt running slots ∈ s.queue.log → task.key ≠ key)
      ∧ (∀ e ∈ s.queue.queued ++ s.queue.running, e.task.key ≠ key)
      ∧ ∀ r ∈ s.driver.resultsOf key, r.reason = some reason := by
  have kept := h.cancel_kept recorded
  obtain ⟨unstarted, out⟩ := h.cancelled_unstarted here (by rw [recorded]; rfl)
  exact ⟨kept, unstarted, out, h.cancel_wins here kept⟩
/-- info: 'Contraagent.PipelineState.Promises.cancel_final' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms cancel_final

/-- Once the run stops, it records no cancel. In every state of an invocation in which the run is
stopping, the cancels log is the log as the step that stopped the run found it
(`Reachable.stopped_cancels`): what the teardown stops is no cancel, and the next resume runs it
again. -/
theorem stopped_no_cancel {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (stopping : s.stopping = true) : s.cancels = s.cancelsAtStop :=
  h.stopped_cancels stopping
/-- info: 'Contraagent.PipelineState.Promises.stopped_no_cancel' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms stopped_no_cancel

/-! ## One recorded order -/

/-- What an `Arrivals` gives flow code arrives in one recorded order. Each `Arrivals` was given the
record that the arrivals log held for its flow call and number as the invocation began. While the run
lost no row of it, what a reader reads of the arrivals log for that flow call and number is what the
`Arrivals` gave, once it gave an item while it did not follow its record, and else the record it was
given, whose first items are those it gave. While it follows its record, it gave only such items: a
resume that follows the record gives the record's items in the record's order
(`Reachable.record_taken`). -/
theorem arrivals_recorded {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) :
    ∀ a ∈ s.driver.arrivalsMade,
      a.oracle = recordOf (began.arrivals.rows cfg.arrivalsFormat) a.call.id a.number
      ∧ ((∀ entry ∈ s.arrivalsLost, ¬(entry.1 = a.call.id ∧ entry.2.1 = a.number)) →
        recordOf (s.arrivals.rows cfg.arrivalsFormat) a.call.id a.number
          = (if s.driver.wrote a then a.taken else a.oracle))
      ∧ (s.driver.wrote a = false → a.taken <+: a.oracle)
      ∧ (a.follows = true → s.driver.wrote a = false) :=
  h.record_taken
/-- info: 'Contraagent.PipelineState.Promises.arrivals_recorded' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms arrivals_recorded

/-- A resume that follows its record can always take the record's next item. Of an `Arrivals` that
follows its record, whose next recorded item is a result or a row of a task the resume skipped, when
flow code decides by what it read (`FlowDecides`): the `Arrivals` was given the record the resume read
for its flow call and number; the run marks the item with the attempt the skip gives; and when flow
code asks for its next item, the `Arrivals` gives that item, still following the record, or waits,
still following it, while the task gave no result, or, once the record's item cannot be had (a row
past those the skipped result counts, or another attempt than the skip gives), gives its next item
in the order its items arrived (`Invocations.arrivals_take_record`). -/
theorem resume_takes_record {cfg : PipelineConfig}
    {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState}
    (chain : Invocations cfg done began) (before : ∀ inv ∈ done, IdsApart inv.2.1)
    {ids : List Task} {s : PipelineState} (h : Reachable cfg began ids s) (here : IdsApart ids)
    {a : Arrivals} (decides : FlowDecides s a) (mem : a ∈ s.driver.arrivalsMade) (opened : a.state = .«open»)
    (follows : a.follows = true) {item : ArrivalItem} (at_ : a.oracle[a.taken.length]? = some item)
    (notice : item.notice = none) (ask : item.ask = none) (deadline : item.deadline = none)
    {result : TaskResult} (finished : QueueEvent.finished result ∈ s.queue.log) (skipped : result.stop = Stop.skipped)
    (its : result.task.key = item.key) :
    a.oracle = recordOf (began.arrivals.rows cfg.arrivalsFormat) a.call.id a.number
      ∧ (∃ row, s.lastRows.find? (·.key == item.key) = some row ∧ row ∈ journalRows cfg.format began.journal
          ∧ s.markOf cfg item = match item.row with
            | some _ => row.emittedLife.map .life
            | none => some (.attempt row.attemptId))
      ∧ (((s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id).2 = .item item
          ∧ (s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id).1.arrivalsOf a.id
            = some { a with taken := a.taken ++ [item], follows := true, waiting := false }
          ∧ a.markAt.isSome ∧ s.markOf cfg item = a.markAt)
        ∨ ((s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id).2 = .waits
          ∧ (s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id).1.arrivalsOf a.id
            = some { a with waiting := true }
          ∧ s.driver.isDone item.key = false)
        ∨ (s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id = s.driver.liveNext (s.arrivalsEnv cfg) a false
          ∧ s.driver.isDone item.key = true
          ∧ ((s.driver.givenItem item = false ∧ ∃ m, item.row = some m ∧ ∀ r ∈ s.driver.resultsOf item.key, r.emitted ≤ m)
            ∨ ¬(a.markAt.isSome ∧ s.markOf cfg item = a.markAt)))) :=
  chain.arrivals_take_record before h here mem opened follows at_ (decides follows item at_) notice ask deadline
    finished skipped its
/-- info: 'Contraagent.PipelineState.Promises.resume_takes_record' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms resume_takes_record

/-- The item a resume takes from its record is of the attempt the resume skipped on. While an
`Arrivals` follows its record, when flow code decides by what it read (`FlowDecides`), an item it gives
from its record, a result or a row of a task the resume skipped, is of the attempt the record marks,
which is the attempt of the key's last journal row as the invocation began: its id, for a result, and
the life of emitted rows it names, for a row (`Invocations.arrivals_same_attempt`). -/
theorem resume_same_attempt {cfg : PipelineConfig}
    {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState}
    (chain : Invocations cfg done began) (before : ∀ inv ∈ done, IdsApart inv.2.1)
    {ids : List Task} {s : PipelineState} (h : Reachable cfg began ids s) (here : IdsApart ids)
    {a : Arrivals} (decides : FlowDecides s a) (mem : a ∈ s.driver.arrivalsMade) (opened : a.state = .«open»)
    (follows : a.follows = true) {item : ArrivalItem} (at_ : a.oracle[a.taken.length]? = some item)
    (notice : item.notice = none) (ask : item.ask = none) (deadline : item.deadline = none)
    {result : TaskResult} (finished : QueueEvent.finished result ∈ s.queue.log) (skipped : result.stop = Stop.skipped)
    (its : result.task.key = item.key)
    (gives : (s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id).2 = .item item)
    (still : ∀ b, (s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id).1.arrivalsOf a.id = some b → b.follows = true) :
    ∃ row, s.lastRows.find? (·.key == item.key) = some row ∧ row ∈ journalRows cfg.format began.journal
      ∧ a.markAt = match item.row with
        | some _ => row.emittedLife.map .life
        | none => some (.attempt row.attemptId) :=
  chain.arrivals_same_attempt before h here mem opened follows at_ (decides follows item at_) notice ask deadline
    finished skipped its gives still
/-- info: 'Contraagent.PipelineState.Promises.resume_same_attempt' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms resume_same_attempt

/-! ## Emitted rows -/

/-- Emitted rows are on disk before flow code gets them. Of every key, the rows the driver gave flow
code are at most the rows of the key's current life that its emitted rows log holds, while the key
has no result; at most what each result counts after; and a result counts at most the rows of the
current life, or, of a skipped task, the rows of the life its journal row names
(`Reachable.rows`). -/
theorem rows_on_disk {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (here : IdsApart ids) (key : Key) :
    (s.driver.resultsOf key = [] → s.driver.rowsGiven key ≤ lifeRows (s.emittedOf cfg key))
      ∧ ∀ r ∈ s.driver.resultsOf key, s.driver.rowsGiven key ≤ r.emitted
        ∧ ((r.stop = Stop.skipped ∧ r.emitted = s.skipCount cfg key)
          ∨ (r.stop ≠ Stop.skipped ∧ r.emitted ≤ lifeRows (s.emittedOf cfg key))) := by
  have ok := h.rows here
  refine ⟨fun none_ => ?_, fun r held => ⟨?_, ?_⟩⟩
  · have given := (ok.given key).1 none_
    cases found : s.polled.lookup key with
    | none =>
      have zero : s.polledOf key = 0 := by simp [polledOf, found]
      omega
    | some _ =>
      have le := ok.polled key (by rw [found]; rfl)
      omega
  · have := (ok.given key).2 r held
    omega
  · rcases ok.counts key r held with ⟨stop, count, _⟩ | ⟨stop, le⟩
    · exact .inl ⟨stop, count⟩
    · refine .inr ⟨stop, ?_⟩
      split at le <;> omega
/-- info: 'Contraagent.PipelineState.Promises.rows_on_disk' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms rows_on_disk

/-- Emitted rows are identified by their key, their life and their number. Of every key and every
life, the rows of that life in the key's emitted rows log are numbered 0, 1, …, in order
(`Emitted.Reachable.seq_numbered`). -/
theorem rows_numbered {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (key : Key) (life : Nat) :
    (Emitted.rowsOf life (s.emittedOf cfg key)).map (·.1) = List.range (Emitted.rowsOf life (s.emittedOf cfg key)).length :=
  (h.components.emitted key).seq_numbered life
/-- info: 'Contraagent.PipelineState.Promises.rows_numbered' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms rows_numbered

/-- The rows of a life an end cut reach flow code again. Of a key the run carried `count` rows of from
the life `source` in the current invocation: the key's life began in the invocation and is the
current one, after `source`; it holds at least `count` rows, so the poll gives each of them; and each
row numbered below `count` is the row of that number of `source`, with its attempt and its session
(`Reachable.carried`). -/
theorem rows_carried {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) {key : Key} {source count : Nat}
    (found : s.carried.lookup key = some (source, count)) :
    ∃ life, s.lifeOf cfg key = some life ∧ source < life
      ∧ count ≤ lifeRows (s.emittedOf cfg key)
      ∧ ∀ n, n < count → (Emitted.rowsOf life (s.emittedOf cfg key))[n]? = (Emitted.rowsOf source (s.emittedOf cfg key))[n]? :=
  h.carried found
/-- info: 'Contraagent.PipelineState.Promises.rows_carried' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms rows_carried

/-- The rows of a cut life reach flow code again on a resume, at the same places. Of an `Arrivals` that
follows its record, at a place where the record names the row numbered `n` of a key the run carried
more than `n` rows of from the life `source`, when flow code decides by what it read (`FlowDecides`):
the read takes the row there, still following its record, and it is the row numbered `n` of `source`,
with its attempt and its session; or it waits for it, still following its record, while the driver
was not given the row and the task's result was not given; or the row or the result was given and the
record marks the row with another life, or none, and the read gives its next item in the order its
items arrived (`Reachable.reads_carried`). -/
theorem carried_reread {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (here : IdsApart ids) {a : Arrivals} (decides : FlowDecides s a)
    (mem : a ∈ s.driver.arrivalsMade) (opened : a.state = .«open») (follows : a.follows = true)
    {item : ArrivalItem} (at_ : a.oracle[a.taken.length]? = some item)
    (notice : item.notice = none) (deadline : item.deadline = none) (ask : item.ask = none) {n source count : Nat}
    (row : item.row = some n) (carried : s.carried.lookup item.key = some (source, count)) (below : n < count) :
    ((s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id).2 = .item item
        ∧ s.driver.givenItem item = true ∧ a.markAt = some (.life source)
        ∧ ∃ life, s.lifeOf cfg item.key = some life
          ∧ (Emitted.rowsOf life (s.emittedOf cfg item.key))[n]? = (Emitted.rowsOf source (s.emittedOf cfg item.key))[n]?)
      ∨ ((s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id).2 = .waits
        ∧ s.driver.givenItem item = false ∧ s.driver.isDone item.key = false)
      ∨ (s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id = s.driver.liveNext (s.arrivalsEnv cfg) a false
        ∧ (s.driver.givenItem item = true ∨ s.driver.isDone item.key = true)
        ∧ ¬(s.driver.givenItem item = true ∧ a.markAt = some (.life source))) :=
  h.reads_carried here mem opened follows at_ (decides follows item at_) notice deadline ask row carried below
/-- info: 'Contraagent.PipelineState.Promises.carried_reread' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms carried_reread

/-! ## Spend -/

/-- Every launch round records its spend. With a run spend cap or without, a settle of a round of the
task of `key` that reported `reported` appends one `charged` row to the spend log: of the cost
reported, or of the task's reservation when the cost is not known, and marked unknown exactly when
no cost was reported (`spendOf_change`, `Reachable.spendSince`). -/
theorem spend_recorded {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (key : Key) (reported : Option Cost) :
    (s.settle cfg key reported).spendOf cfg
      = s.spendOf cfg ++ [.charged key (reported.getD (reservationOf key s.runSpend.held)) reported.isNone] :=
  spendOf_change (h.spendSince 0).kept.ended _
/-- info: 'Contraagent.PipelineState.Promises.spend_recorded' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms spend_recorded

/-- A launch's cost counts its subagents. What a launch reports it cost with its subagents is known
exactly when its own session and every subagent reported a cost, and then it is what they truly cost
together (`CostTotal.sum_known_iff`, `withChildren_truth`). -/
theorem launch_cost (parent : Option Cost) (children : List (Option Cost)) (own : Cost) (truths : List Cost)
    (ownTold : ReportsTrue parent own) (length : children.length = truths.length)
    (told : ∀ i (h₁ : i < children.length) (h₂ : i < truths.length), ReportsTrue children[i] truths[i]) :
    ((withChildren parent children).isSome = true ↔ parent.isSome = true ∧ ∀ c ∈ children, c.isSome = true)
      ∧ ∀ cost, withChildren parent children = some cost → cost = own + truths.sum := by
  refine ⟨?_, fun cost reported => withChildren_truth parent children own truths cost ownTold length
    (fun i h₁ h₂ => told i h₁ h₂) reported⟩
  have known : ∀ t : CostTotal, t.reported.isSome = true ↔ t.unknown = false := by
    intro t
    unfold CostTotal.reported
    cases t.unknown <;> simp
  rw [show withChildren parent children = (CostTotal.sum ((parent :: children).map CostTotal.of)).reported from rfl,
    known, CostTotal.sum_known_iff]
  simp [CostTotal.of_unknown]
/-- info: 'Contraagent.PipelineState.Promises.launch_cost' depends on axioms: [propext, Quot.sound] -/
#guard_msgs in
#print axioms launch_cost

/-- The run spend cap bounds what the launches truly cost. Under a cap `c`, of a state of any
invocation of a run, when the coding agents report as `Spends` says (each round that reported a cost
cost that, and each round whose cost was not known cost at most its reservation and `δ`): what every
round settled in any invocation truly cost together is at most the cap, with `δ` for each task the
queue may run at once and `δ` for each round whose cost was not known
(`Invocations.truthSpent_le`). -/
theorem run_spend_bounded {cfg : PipelineConfig} {done : List (PipelineState × List Task × PipelineState)}
    {began : PipelineState} (chain : Invocations cfg done began) {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (c δ : Cost) (capped : cfg.maxRunSpend = some c) (overshoot : 0 ≤ δ)
    (truth : Nat → Cost) (spends : Spends δ truth (s.spendOf cfg) 0) :
    truthOf truth (s.spendOf cfg) ≤ max 0 (c + δ * cfg.queue.most) + δ * unknownOf (s.spendOf cfg) :=
  chain.truthSpent_le h c δ capped overshoot truth spends
/-- info: 'Contraagent.PipelineState.Promises.run_spend_bounded' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms run_spend_bounded

/-! ## Questions and answers -/

/-- An answer answers one question. Of every key, every answer that the key's notices log gained in
the invocation answers the question it names, which the life of the key's emitted rows that began in
the invocation holds; and the notices log holds one answer of each question at most in each of its
lives (`Reachable.answers_asked`). -/
theorem answer_one_question {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (key : Key) :
    ∃ X, s.noticesOf cfg key = began.noticesOf cfg key ++ X
      ∧ (∀ text life q id, NoticeRow.sent .flow text (some (life, q)) id ∈ X →
          s.lifeOf cfg key = some life ∧ ∃ attempt session,
            (Emitted.asksOf life (s.emittedOf cfg key))[q]? = some (q, attempt, session))
      ∧ ∀ l q, Notices.answersTo (s.noticesOf cfg key) l q ≤ 1 :=
  h.answers_asked key
/-- info: 'Contraagent.PipelineState.Promises.answer_one_question' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms answer_one_question

/-- No task stays waiting for an answer. When the run closes the questions the queued tasks wait for,
the flow being quiescent (`closes`): for each question a queued task waits for whose answer's append
does not fail, the notices log holds an answer to it, no queued task waits for it, and a pass may
start the task now; and no flow call is closed before (`Reachable.no_deadlock`). -/
theorem no_wait_left {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (here : IdsApart ids) {env : PipelineEnv} {ready : Bool} {now : Time}
    {lost : List Key} (closes : s.closes cfg env ready now = true) :
    (∀ q ∈ awaited s.queue, q.1 ∉ lost →
      (∃ life, (s.closeAsked cfg env ready now lost).lifeOf cfg q.1 = some life
          ∧ (Notices.answerOf life q.2 ((s.closeAsked cfg env ready now lost).noticesOf cfg q.1)).isSome = true)
        ∧ ∀ e ∈ (s.closeAsked cfg env ready now lost).queue.queued, e.task.key = q.1 → e.question = some q.2 →
          e.waits = false ∧ startable now (s.closeAsked cfg env ready now lost).queue e = true)
      ∧ s.driver.closeStuck ready = (s.driver, false) :=
  h.no_deadlock here closes
/-- info: 'Contraagent.PipelineState.Promises.no_wait_left' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms no_wait_left

end Promises

end PipelineState

end Contraagent
