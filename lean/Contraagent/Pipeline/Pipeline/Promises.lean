import Contraagent.Pipeline.Pipeline.Outcomes
import Contraagent.Pipeline.Pipeline.Unstarted
import Contraagent.Pipeline.Pipeline.CancelCauses
import Contraagent.Pipeline.Graph.Keyed
import Contraagent.Pipeline.Pipeline.Carry
import Contraagent.Pipeline.Pipeline.Recorded
import Contraagent.Backends.Launch.Reported
import Contraagent.Runs.Spend.Total
import Contraagent.Runs.Emitted.Numbered
import Contraagent.Pipeline.Pipeline.Workers
import Contraagent.Remote.Worker.Confined
import Contraagent.Remote.Confine.Refusals
import Contraagent.Remote.Confine.Wire
import Contraagent.Backends.Launch.Charged
import Contraagent.Routing.Plan.Money
import Contraagent.Pipeline.Pipeline.Deadlines
import Contraagent.Dispatch.Queue.Grace
import Contraagent.Dispatch.Queue.Caught
import Contraagent.Execution.Run.Starts

/-!
# What flow code may rely on

Flow code, and a person who reviews a pipeline, relies on what a run promises it. This file states
each promise as one theorem, in the promise's own words, and proves it from the theorems of the
other files (`Pipeline/Pipeline/`, `Backends/Launch/`, `Runs/`, `Remote/`). It adds no state and no
step. A state of a run is one that an invocation reaches (`PipelineState.Reachable cfg began ids s`),
after the earlier invocations of the run (`PipelineState.Invocations cfg done began`).

The promises:

- A finished attempt's result is final (`result_final`), and what flow code sends again to a task
  a resume skipped is handed to no session (`resent_unhanded`).
- A run that resumes from another takes over its records, each as a resume of it reads it, the spend
  log among them, so the run spend cap counts what every run of the chain spent (`taken_over`), and
  a result the earlier run recorded is final in the new run too (`taken_result_final`). A resume begins an invocation of the same run or of a new run
  that resumes from it (`Reachable`, `Invocations`, `taken`): every promise holds on a chain of any
  length of runs, each of which resumes from the one before, or is a resume of it.
- A notice of flow code with an id takes effect once in each life of the task's notices
  (`notice_once`); flow code reads whether it was handed or not taken (`notice_outcome_true`); the
  outcome stays once it is read (`notice_outcome_final`), every notice has one once its task ended
  (`notice_decided_at_end`), whether or not the `closed` row of its life reached the file, a Python
  task's reading of its notices ends once its task ended (`python_reading_ends`), a notice whose
  write failed once its task ended gets the outcome the
  write would have given (`notice_failed_decided`), and a resume keeps them
  (`notice_outcomes_resumed`, `notice_resent`).
- A task created in a shield box launches exactly before the end of the run's grace window, a
  grace window after the later of the deadline and the invocation's start, and before the deadlines
  of its own box and the boxes inside it, whatever the deadlines of the boxes outside it; from the
  end of the grace window on no task launches (`shield_launch`). A time box catches the deferral
  of a task that its own deadline deferred, and every other deferral passes it
  (`box_catches_own`). The run's deadline counts from the start of each invocation, the run's own
  first start or the first start of its chain of runs, as `deadline_from` chooses, and a time box of
  flow code takes the deadline it got on an earlier invocation only when `deadline_from` is `run` or
  `chain` (`deadline_counts_from`).
- A cancel is recorded before the queue is told (`cancel_recorded_first`); flow code gets the
  cancel with its reason in place of the task's result (`cancel_wins`), only once the task's
  processes stopped (`cancel_stopped`); a cancel in force as an invocation began is final
  (`cancel_final`); and once the run stops, it records no cancel (`stopped_no_cancel`). Which
  cancels are in force as the next invocation begins, by the rule of a resume, `Steps.lean` states
  over `ObservedRun` (`ObservedRun.cancel_kept`, `ObservedRun.cancel_lifted`), from
  `CancelCauses.lean`.
- What an `Arrivals` gives flow code, the rows, the results, the questions, the deadlines and the
  outcomes of notices, is recorded in one order, and a resume that follows the record gives it in
  that order (`arrivals_recorded`): it can always take the record's next item, or waits for the
  item's task (`resume_takes_record`), and the item is of the attempt the resume skipped on
  (`resume_same_attempt`); the outcome of a notice refused as the record marks it is taken from the
  record at once, and flow code reads that refusal again (`resume_takes_refused`).
- Emitted rows are on disk before flow code gets them (`rows_on_disk`), numbered 0, 1, … in each
  life of each key (`rows_numbered`). A task whose `on_resume` is `keep` goes on from the rows of the
  life an end cut (`keep_goes_on`): they are carried into the next life at the same numbers
  (`rows_carried`), and reach flow code again on a resume that follows its record
  (`carried_reread`). A task whose `on_resume` is `startOver` or `runAgain` starts over, with none of
  them (`not_keep_starts_over`), and a resume never skips a task whose `on_resume` is `runAgain`
  (`run_again_not_skipped`).
- Every settle of a launch round records its cost, or that its cost is not known
  (`spend_recorded`); a launch's cost counts its subagents (`launch_cost`); and the run spend cap
  bounds what the launches truly cost (`run_spend_bounded`).
- A cost is money. A round on a flat-rate login is charged 0, reserves 0 and runs under no cost cap
  (`flat_rate_charged`); a cap of money never refuses a route on flat-rate logins, and refuses a
  metered one exactly when it could not count what the route's launches cost, or the run spend cap
  could not reserve it (`money_caps_refuse`).
- An answer answers one question of the life that asked (`answer_one_question`), and no task stays
  waiting for an answer once the flow is quiescent (`no_wait_left`).
- One attempt of a key is alive at a time, on the run's own host and on workers: no two tasks of one
  key run at once, and no process of the launches of a task that does not run is alive
  (`one_live_attempt`), since the runner's promise holds on both (`runner_stops`); and a resume
  starts no attempt of a key beside a launch that an earlier invocation lost on a worker
  (`resume_waits_lost`).
- A confined launch, and every process it starts, reads and writes only what its confinement
  permits, and connects only to a name the confinement, the worker or the route lists, at a global
  address of that name that is not the host's own (`confined_within`); it cannot reach its worker
  (`confined_apart_worker`); and a run refuses a kind it cannot confine, and sends a confined launch
  only to a worker whose canary passed (`unconfined_refused`).

## What the promises assume of the outside

Each assumption is named once, and a theorem takes, besides the state of a run, only these:

- `IdsApart`: the ids `uuid4` makes in one invocation do not collide.
- `LocalGroupStops`: of the processes of the launches on the run's own host, a runner returns a
  task's outcome only once every one of them stopped, and starts none for the task after
  (`RunnerStops`, `Pipeline/Pipeline/Cancels.lean`). It is code: a launch stops its process group
  and waits until no process of it is alive (`stop_group` and `run_process` of
  `backends/process.py`, `platform/groups.py`), and on Linux a reaper of its own, the first process
  of its group, holds what leaves the group (`platform/reaper.py`); the runner starts a task's next
  attempt only after its launch returned. `tests/test_runtime.py`
  (`test_timeout_kills_the_process_group`, `test_a_command_the_agent_left_running_ends_with_its_launch`,
  `test_a_command_that_ignores_the_stop_is_killed_once_its_agent_has_ended`,
  `test_a_command_in_a_session_of_its_own_ends_with_its_launch`) and `tests/test_platform.py`
  (`test_a_posix_group_stops_with_its_children`) check it.
- Of the processes on a worker's host, `RunnerStops` is proved (`runnerStops_workers`,
  `Pipeline/Pipeline/Workers.lean`), under what that file names: the play of the worker's host is
  one `HostPlay` reaches (the kernel gives no other group the number of a live group, a group the
  worker kills has no process alive after, and the coding agent cannot reach the worker, which
  `confined_apart_worker` proves of a confined worker); a process stays in the group of its launch
  (`InLaunchGroups`); the run's side of a worker returns a launch's outcome only once the launch is
  over, also after the run ends its connections (`WaitsOver`, code of `remote/client.py` that
  `tests/test_remote.py` checks); and, after a lost connection that no hello follows, `LeaseFacts`:
  a frame's delivery, the clocks' drift and the worker's tick are bounded, and the kill grace covers
  them and the worker's kill time. `RunnerStops` is so no assumption of its own: `runner_stops`
  gives it from these, and `cancel_stopped` takes it. `resume_waits_lost` takes the same play of
  the worker's host and `LeaseFacts`; across the two processes of a run, the run's clock is the
  wall clock, which the times of an in-flight marker are of.
- `MeteredTrue`: what a credential's table declares of its billing (`billing`), or else what its
  backend says of it (`Backend.metered`), is true (`isMetered`). A launch on a credential so called
  flat-rate is charged no money for a call. A declaration is the config's word; each built-in coding
  agent tells it from what it finds on the host, as at a launch: code, which the tests of each
  backend check.
- `ReportsTrue`: a cost that a coding agent reports on a metered credential is the true money the
  credential was charged. The cost a round reports (`charged`) is then the money its credential was
  truly charged, 0 on a flat-rate login (`reportsTrue_charged`, from `MeteredTrue`). Over the spend
  log it is `Spends` (`Runs/Spend/Charges.lean`): each round that reported a cost was charged that,
  and each round whose cost was not known was charged at most its reservation and `δ`.
- `FlowDecides`: flow code decides by what it read. A flow call that read the same items asks the
  same of the run in the same order, so when it asks an `Arrivals` that follows its record for its
  next item, it has added the source of the record's next item, as the invocation that recorded it
  had. It is an assumption on flow code. `contraagent check` reports each call of flow code that
  reads what the run does not give it, the clock, a file, the environment or randomness, or that
  sleeps or starts a thread, unless a comment allows it (`pipeline/reads.py`); that check finds
  the calls it recognises, in the code it follows, and proves nothing, so the assumption stays.
- Of a confined launch, H1 to H6 (`Remote/Confine/Assumptions.lean`): the kernel enforces the plan
  and passes it on (`KernelEnforces`, and `KernelEnforcesActs` of the acts on the worker's host);
  what the canary measured is in force for the launch (`MeasuredAsSeen`); no process outside acts
  for it (`NoOutsideActs`); the egress resolves names and tells the host's own addresses right
  (`EgressResolves`); bubblewrap makes the mounts it is given and no other (`BwrapMounts`); and the
  worker runs as installed (`WorkerAsInstalled`, and `h6` of `Remote/Worker/Confined.lean`: each
  launch runs under the plan `prepare` made, which hides the file of records).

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
- How a backend tells a metered credential from a flat-rate login (`Backend.metered`), and a call
  that reports a cost of 0 or one its agent cannot price (`Backend.zero_cost_problem`), is code that
  the tests of each backend check: `money_caps_refuse` speaks of what the credential's table
  declares and the backend answers, and `MeteredTrue` takes the declaration, or else the answer, to
  be true. What a coding agent reports at list prices on a flat-rate
  login, the round's list-price estimate, is no cost: no description holds it, and that the records
  and the monitor show it apart from the cost is code.
- How a launch stops at its cost cap is code: the coding agent, or contraagent for it, stops it past
  the cap, and at spend whose cost is not known, which `Spends` takes as the bound `δ`. A model of
  Claude's that is newer than the price table of the Claude Code CLI that runs it is not refused,
  and Claude Code holds its launch to the cost cap at a price it estimates, so such a launch may go
  past its cost cap by more than `δ`: `Spends` does not hold of its round, and `run_spend_bounded`
  says nothing of a run that has one.
- The other caps of `contraagent docs routing` (Budgets) are not promises of this file. The caps of
  a task's rows, questions and notices are described with them (`Runs/Emitted.lean`,
  `Runs/Notices.lean`), and how many tasks of a kind run at once with the queue
  (`Dispatch/Queue.lean`); the caps of a launch's turns, time and context, its continuations and
  corrections, and the tools it may not use are code that no description holds.
- `LocalGroupStops` is not proved: no description holds a launch on the run's own host. It does not
  hold of a process that leaves its launch's group on macOS, where no reaper runs, nor on Linux of
  one whose reaper was killed before it stopped it, nor of a process the kernel keeps past the
  wait for the group (`REAP_S`).
- `WaitsOver` is not proved: no description holds the wait of `WorkerClient.launch`, which is code
  that `tests/test_remote.py` checks. A launch that waits after a lost connection waits on when the
  run ends its connections (`WorkerClient.close`), so its task does not end before the worker
  killed what was left. That the task's in-flight marker holds the bound of such a launch
  (`Run._note_lost`), and that a resume waits for it (`Run._wait_lost`, `resumeStart`), is code that
  the same file checks
  (`test_a_resume_starts_a_task_whose_lost_launch_may_still_run_once_its_lease_and_kill_grace_have_passed`);
  `resume_waits_lost` proves that the launch is over when the resume starts the task.
- A process of the run that is killed outright while a launch on a worker runs on a connection
  that is up leaves no bound in the task's marker. The worker stops the launch once its connection
  ends or its lease passes, and the next worker of the run kills what is left before its hello
  (`LaunchOver.hello`), but a resume may start the task on another route before then.
- A worker takes the file over only with the number `fresh` gives (`WorkerState.fresh_new`), so
  after a hello the worker that holds the file is never one before it (`LaunchOver.takenOver`).
  The description of the worker lets a worker take it with any number, so this is code, not a
  theorem.
- What a confined launch reads, it can send to the model's provider and to a listed name; what it
  writes is checked by its contract and the write-back, not here. The rest of the confinement's
  promises are theorems of `Remote/Confine/`: two launches share only shared paths, read-only
  (`Plan.copies_apart`, C9), a hidden file is not sent (`copy_within`, `copy_hidden`, C10), a
  launch's variables are listed (`Plan.env_listed`, C11), and the canary covers every rule
  (`canary_covers`, C8).
-/

namespace Contraagent

variable {cause : CancelCause}

/-! ## What the promises assume of the outside -/

/-- The ids `uuid4` makes for the tasks of one invocation's task calls do not collide. -/
def IdsApart (ids : List Task) : Prop :=
  (ids.map (·.id)).Nodup

/-- A cost reported is the true money a credential was charged for a session: `reported`, when it
is a cost, is `truth`. A coding agent's report on a metered credential is so; what a round reports
(`charged`) is so when `MeteredTrue` holds too (`reportsTrue_charged`). -/
def ReportsTrue (reported : Option Cost) (truth : Cost) : Prop :=
  ∀ cost, reported = some cost → cost = truth

/-- What a credential's table declares of its billing (`declared`), or else what its backend says of
it (`judged`, `Backend.metered`), is true: a launch on a credential so called flat-rate
(`isMetered` false) is charged no money for its calls, so what it truly cost, `truth`, is 0. -/
def MeteredTrue (declared : Option Billing) (judged : Bool) (truth : Cost) : Prop :=
  isMetered declared judged = false → truth = 0

/-- A launch on the run's own host stops before the runner returns: of the processes of the launches
on this host (`here key` of the task of `key`, as the outside answers), the runner's promise
(`RunnerStops`) holds. The launch stops its process group and waits until no process of it is alive
(`backends/process.py`, `platform/groups.py`), and on Linux a reaper of its own holds a process
that leaves the group (`platform/reaper.py`). No description holds this: it is code, which
`tests/test_runtime.py` and `tests/test_platform.py` check. -/
def LocalGroupStops (s : PipelineState) (here : Key → Nat) : Prop :=
  PipelineState.RunnerStops s here

/-- Flow code decides by what it read: a flow call that read the same items asks the same of the run,
in the same order. So when flow code asks the `Arrivals` `a` for its next item in the state `s`, and
`a` follows its record, the record's next item is the next of one of the sources flow code added to
`a` (`FlowDriverState.offers`), as it was in the invocation that recorded it. Flow code that reads the
clock, a file, the environment or randomness may break it; `contraagent check` reports each such
call that it recognises (`pipeline/reads.py`), unless a comment allows it. -/
def FlowDecides (s : PipelineState) (a : Arrivals) : Prop :=
  a.follows = true → ∀ item, a.oracle[a.taken.length]? = some item → s.driver.offers a item = true

namespace PipelineState

namespace Promises

/-! ## A finished attempt's result is final -/

/-- A finished attempt's result is final: every resume gives flow code the same result, whatever
notices and answers the attempt got. Of a task a resume skipped (a `finished` event of a `skipped`
result of key `k` in the queue's log), the key's last journal row, as the invocation began, is a row
the run recorded of an attempt that ended ok, or, when the run recorded a cancel of `k`
(`cancelReplays`), of the attempt the cancel ended. Of a key whose kind emits rows, the life the row
names is complete in the key's emitted rows with `n` rows, numbered 0 to `n − 1`; a row that names no
life gives 0 rows; and every result of `k` that the
driver keeps or gave flow code is the one that row gives: `skipped`, with the `n` rows, the questions
of that life and the reason of a recorded cancel. What the attempt's sessions were handed is part of
the record (`Invocations.skipped_reuses`), and the resume compares none of it. -/
theorem result_final {cfg : PipelineConfig} {done : List (PipelineState × List Task × PipelineState)}
    {began : PipelineState} (chain : Invocations cfg done began) (before : ∀ inv ∈ done, IdsApart inv.2.1)
    {ids : List Task} {s : PipelineState} (h : Reachable cfg began ids s) (here : IdsApart ids)
    {result : TaskResult} (finished : QueueEvent.finished result ∈ s.queue.log) (skipped : result.stop = Stop.skipped) :
    ∃ row, s.lastRows.find? (·.key == result.task.key) = some row ∧ row ∈ journalRows cfg.format began.journal
      ∧ (row.ok = true ∨ (s.cancelReplays cfg result.task.key = true ∧ row.stop = Stop.cancelled))
      ∧ (∃ r attempt filledAfter filledFile N, row = recordAttempt r attempt filledAfter filledFile N)
      ∧ ∃ n, ((row.life = none → n = 0)
            ∧ (cfg.emits result.task.key = true → ∀ life, row.life = some life →
              Emitted.countOf life (s.emittedOf cfg result.task.key) = some n
              ∧ Emitted.complete life (s.emittedOf cfg result.task.key) = true
              ∧ (Emitted.rowsOf life (s.emittedOf cfg result.task.key)).map (·.1) = List.range n))
        ∧ ∀ r ∈ s.driver.resultsOf result.task.key,
            r = { key := result.task.key, stop := Stop.skipped, emitted := n, asks := s.skipAsks cfg result.task.key,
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

/-! ## A run that resumes from another -/

/-- A run that resumes from another takes over its records (`resume_from`, `EarlierRun`). Of the
state `ended` that the last invocation of the earlier run reached, the first state of the new run
(`ended.resume cfg env appending true`) holds, as the first state of a resume of the earlier run
would: the rows its journal reads (copied to `resumed_from.jsonl`), the rows the earlier run's
journal reads once its line with no end is ended, and the row the run was appending when every byte
of it reached the disk, and of them each key's last row, its place and the keys whose attempts the
end cut, of which it keeps the markers; each key's notices log, closed; each key's emitted rows log,
its line ended; the spend log, with a charge of each reservation that the earlier run's end left
unsettled, and the run spend cap over it, which counts what the log charges, every run of the chain
included; the arrivals log and the records it gives each `Arrivals`; the cancels log, whole, the rows
in force, and the keys whose cancel it gives from the record (`flow_cancel_kept`,
`redone_cancel_lifted`); and the deadlines log and the deadlines it gives the time boxes
entered again, when `deadline_from` is `chain`. It records no row of the cut attempt of a cancelled task, which the earlier run's resume
would (`cutCancels`): that task is one whose attempt the end cut, which it runs again, and the
cancels log cancels it as it is queued. The run's deadline is the configuration's time box
(`cfg.queue.timeBox`), counted from the start `deadline_from` names: the chain start, which the new
run takes from the earlier run, holds for every run of the chain (`deadline_counts_from`). -/
theorem taken_over {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {ended : PipelineState}
    (h : Reachable cfg began ids ended) (env : PipelineEnv) (appending : Option TaskResult)
    (cut : ended.CutWrites cfg env appending) :
    journalRows cfg.format (ended.resume cfg env appending true).journal
        = journalRows cfg.format ended.journal.endLine ++ appendedRows cfg env ended appending
      ∧ (ended.resume cfg env appending true).lastRows
        = Contraagent.lastRows (journalRows cfg.format (ended.resume cfg env appending true).journal)
      ∧ (ended.resume cfg env appending true).replay = places (journalRows cfg.format (ended.resume cfg env appending true).journal)
      ∧ (ended.resume cfg env appending true).unfinished
        = unfinishedKeys (journalRows cfg.format (ended.resume cfg env appending true).journal)
            (markersRead env (journalRows cfg.format (ended.resume cfg env appending true).journal) ended.inflight)
      ∧ (ended.resume cfg env appending true).inflight
        = ended.inflight.filter (fun m => (ended.resume cfg env appending true).unfinished.contains m.1)
      ∧ (∀ key, (ended.resume cfg env appending true).noticesOf cfg key = (ended.resume cfg env appending).noticesOf cfg key)
      ∧ (∀ key, (ended.resume cfg env appending true).emittedOf cfg key
          = ended.emittedOf cfg key ++ cutRow cfg.emittedFormat env.emittedCut key)
      ∧ (ended.resume cfg env appending true).arrivals = (ended.resume cfg env appending).arrivals
      ∧ (ended.resume cfg env appending true).records = (ended.resume cfg env appending).records
      ∧ (ended.resume cfg env appending true).cancelRows cfg = ended.cancelRows cfg
      ∧ (ended.resume cfg env appending true).cancelsOf cfg = (ended.resume cfg env appending).cancelsOf cfg
      ∧ (ended.resume cfg env appending true).replays = (ended.resume cfg env appending).replays
      ∧ (cfg.deadlineFrom = .chain → (ended.resume cfg env appending true).deadlines = (ended.resume cfg env appending).deadlines
          ∧ (ended.resume cfg env appending true).deadlineRecords = (ended.resume cfg env appending).deadlineRecords)
      ∧ (ended.resume cfg env appending true).spendOf cfg = (ended.resume cfg env appending).spendOf cfg
      ∧ (ended.resume cfg env appending true).runSpend = (ended.resume cfg env appending).runSpend := by
  refine ⟨?_, rfl, rfl, rfl, rfl, fun _ => rfl, fun key => ?_, rfl, rfl, rfl, rfl, rfl,
    fun is => ⟨by simp [resume, deadlinesKept, is], by simp [resume, deadlinesRead, deadlinesKept, is]⟩, rfl, rfl⟩
  · rw [resume_rows cfg env ended appending (taken := true)]
    simp [cutsOf]
  · rw [resume_emittedOf cfg env appending ended key (h.logsEnded.2 key) cut.2.1]
    simp [cutsOf]
/-- info: 'Contraagent.PipelineState.Promises.taken_over' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms taken_over

/-- A finished attempt's result is final across a run that resumes from another. Of the first
invocation of a run that resumes from the run whose last invocation reached `ended`, of a task the
run skipped (a `finished` event of a `skipped` result of key `k`): the key's last journal row, as
the run began, is a row the earlier run's journal reads, of an attempt that ended ok, or, when the
run gives the key's recorded cancel (`cancelReplays`), of the attempt the cancel ended, and a row the
run recorded of an attempt (`result_final`, on the invocations of both runs). -/
theorem taken_result_final {cfg : PipelineConfig} {done : List (PipelineState × List Task × PipelineState)}
    {began : PipelineState} (chain : Invocations cfg done began) {ids : List Task} {ended : PipelineState}
    (h : Reachable cfg began ids ended) (before : ∀ inv ∈ (began, ids, ended) :: done, IdsApart inv.2.1)
    (env : PipelineEnv) (appending : Option TaskResult)
    (running : ∀ r, appending = some r → ∃ e ∈ ended.queue.running, r.task = e.task)
    (cut : ended.CutWrites cfg env appending) {ids' : List Task} {s : PipelineState}
    (h' : Reachable cfg (ended.resume cfg env appending true) ids' s) (here : IdsApart ids')
    {result : TaskResult} (finished : QueueEvent.finished result ∈ s.queue.log) (skipped : result.stop = Stop.skipped) :
    ∃ row, s.lastRows.find? (·.key == result.task.key) = some row
      ∧ row ∈ journalRows cfg.format ended.journal.endLine ++ appendedRows cfg env ended appending
      ∧ (row.ok = true ∨ (s.cancelReplays cfg result.task.key = true ∧ row.stop = Stop.cancelled))
      ∧ ∃ r attempt filledAfter filledFile N, row = recordAttempt r attempt filledAfter filledFile N := by
  obtain ⟨row, found, read, judged, recorded, _⟩ :=
    result_final (Invocations.resumed (taken := true) env appending chain h running cut) before h' here finished skipped
  rw [(taken_over h env appending cut).1] at read
  exact ⟨row, found, read, judged, recorded⟩
/-- info: 'Contraagent.PipelineState.Promises.taken_result_final' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms taken_result_final

/-! ## A notice of flow code with an id -/

/-- A notice of flow code with an id takes effect once in each life: each life `l` of each key's
notices log holds at most one `sent` row with the id `i` (`Reachable.notices_once`). -/
theorem notice_once {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (key : Key) (l : Nat) (i : NoticeId) :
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
an outcome of it (`Reachable.ended_decided`). The log is the log as the run knows it, closed whether or
not its `closed` row reached the file (`Pipeline.lean`): the run decides in memory what the file could
not record. -/
theorem notice_decided_at_end {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (here : IdsApart ids) {key : Key}
    (ended : s.endedKey key = true) {i : Nat} {note : FlowNotice} (held : s.notes[i]? = some note)
    (its : note.key = key) : (∃ ticket, note.ticket = some ticket) ∧ ∃ o, s.outcomeOf cfg i = some o :=
  h.ended_decided here ended held its
/-- info: 'Contraagent.PipelineState.Promises.notice_decided_at_end' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms notice_decided_at_end

/-- A Python task's reading of its notices ends once its task ended. Once the queue's log tells of the
end or the deferral of the task of `key`, a round of the iteration of any session over the task's
notices (`contraagent.notices()`, `Notices.ask`) hands nothing and ends it: the log as the run knows it
is closed (`Reachable.ended_closed`), whether or not its `closed` row reached the file, and the run's
own process reads it so. -/
theorem python_reading_ends {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (here : IdsApart ids) {key : Key}
    (ended : s.endedKey key = true) (session : String) :
    (Notices.ask session (s.noticesOf cfg key)).2 = ([], true) := by
  have closed := h.ended_closed here key ended
  unfold Notices.ask
  simp [closed]
/-- info: 'Contraagent.PipelineState.Promises.python_reading_ends' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms python_reading_ends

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
      ∧ (∃ r attempt filledAfter filledFile, r.task.key = result.task.key
          ∧ row = recordAttempt r attempt filledAfter filledFile N)
      ∧ row.life = some (Notices.life N)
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
skipped, once the queue reported its end, the id of a notice of flow code, named or its position,
takes effect in the life the task's last journal row names. A notice whose id that life names, with
the text the log records, adds no row to any log and gets that notice's ticket, of which flow code
reads an outcome; any other notice is refused, `reused` when that life holds the id's notice of
another text and `ended` otherwise, and no notice is sent (`Reachable.skipped_notify`,
`Reachable.skipped_refusal`). -/
theorem notice_resent {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (here : IdsApart ids) {r : TaskResult} {a : Nat}
    (ended : QueueEvent.ended r a ∈ s.queue.log) (skipped : r.stop = Stop.skipped) (id : NoticeId)
    (text : String) :
    s.noticeLife cfg r.task.key = (s.lastRows.find? (·.key == r.task.key)).bind (·.life)
      ∧ ((∃ l ticket, s.noticeLife cfg r.task.key = some l
            ∧ Notices.named l id (s.noticesOf cfg r.task.key)
              = some (Notices.recorded text (cfg.maxLength r.task.key), ticket))
          → (∀ other, (s.notify cfg r.task.key id text).noticesOf cfg other = s.noticesOf cfg other)
            ∧ ∃ ticket, (s.notify cfg r.task.key id text).notes = s.notes ++ [⟨r.task.key, id, text, some ticket⟩]
              ∧ (s.notify cfg r.task.key id text).outcomeOf cfg s.notes.length ≠ none)
      ∧ ((¬ ∃ l ticket, s.noticeLife cfg r.task.key = some l
            ∧ Notices.named l id (s.noticesOf cfg r.task.key)
              = some (Notices.recorded text (cfg.maxLength r.task.key), ticket))
          → (s.notify cfg r.task.key id text).notes = s.notes ++ [⟨r.task.key, id, text, some (.error
              (match (s.noticeLife cfg r.task.key).bind fun l => Notices.named l id (s.noticesOf cfg r.task.key) with
                | some _ => .reused
                | none => .ended))⟩]
            ∧ Notices.notices ((s.notify cfg r.task.key id text).noticesOf cfg r.task.key)
              = Notices.notices (s.noticesOf cfg r.task.key)) := by
  obtain ⟨life, found, unfound⟩ := h.skipped_notify here ended skipped id text
  refine ⟨life, found, fun none_ => ?_⟩
  obtain ⟨_, _, same⟩ := unfound none_
  exact ⟨h.skipped_refusal here ended id text none_, same⟩
/-- info: 'Contraagent.PipelineState.Promises.notice_resent' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms notice_resent

/-! ## A task's rows and questions, and its one life -/

/-- A task's rows and questions reach flow code in the order the driver gave them, each once. In
every state a run reaches, what every reader of a task gave is a first part of the rows and the
questions of the task given to the flow code, in the order the driver gave them, the order the poll
found them in the task's emitted rows log: each once, from the first, and no item not given
(`FlowDriverState.Reachable.reader_in_order`). The rows it gave are numbered from 0, in order, and
so are its questions (`Reachable.numbers_in_order`, `Reachable.asks_in_order`); and a reader that
ended gave every row and question of its task given, and the task's result was given
(`Reachable.ended_saw_all`). -/
theorem reader_in_order {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) :
    ∀ reader ∈ s.driver.readers, reader.taken <+: s.driver.itemsOf reader.key
      ∧ (∃ n ≤ s.driver.rowsGiven reader.key, reader.taken.filter (fun item => item.row.isSome)
          = (List.range n).map fun n => ({ key := reader.key, row := some n } : ArrivalItem))
      ∧ (∃ n ≤ s.driver.asksGivenOf reader.key,
          reader.taken.filter (fun item => item.ask.isSome) = (List.range n).map (askItem reader.key))
      ∧ (reader.state = .ended → reader.taken = s.driver.itemsOf reader.key ∧ s.driver.isDone reader.key = true) :=
  fun reader mem => ⟨h.components.driver.reader_in_order reader mem, h.components.driver.numbers_in_order reader mem,
    h.components.driver.asks_in_order reader mem, h.components.driver.ended_saw_all reader mem⟩
/-- info: 'Contraagent.PipelineState.Promises.reader_in_order' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms reader_in_order

/-- One life names a task's notices and its rows. The journal row the run records of an attempt
names the life of its key's notices log as the run records it (`rowOf`); and in every state a run
reaches, when the ids `uuid4` made in each invocation do not collide, no life of a key's emitted
rows is after the life its notices log names, the life each start of the key begins its emitted
rows in (`beginLife`, `Reachable.livesNamed`). -/
theorem one_life {cfg : PipelineConfig} {done : List (PipelineState × List Task × PipelineState)}
    {began : PipelineState} (chain : Invocations cfg done began) (before : ∀ inv ∈ done, IdsApart inv.2.1)
    {ids : List Task} {s : PipelineState} (h : Reachable cfg began ids s) (here : IdsApart ids) (key : Key) :
    (∀ env result, result.task.key = key → (s.rowOf cfg env result).life = some (Notices.life (s.noticesOf cfg key)))
      ∧ (Emitted.currentLife (s.emittedOf cfg key)).all (· ≤ Notices.life (s.noticesOf cfg key)) = true :=
  ⟨fun _ _ its => by rw [← its]; rfl, (Reachable.livesNamed chain before h here key).1⟩
/-- info: 'Contraagent.PipelineState.Promises.one_life' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms one_life

/-! ## A cancel -/

/-- A cancel is recorded before the queue is told. Every running task the queue marked as cancelled
has its key's row in the cancels log (`Reachable.marked_recorded`); and a cancel that is not late
(`late`) and whose row cannot be written leaves the run as it was, and the code that asked gets an
error (`cancelTask_failed`). -/
theorem cancel_recorded_first {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) :
    (∀ e ∈ s.queue.running, e.cancelled = true → (s.cancelOf cfg e.task.key).isSome = true)
      ∧ ∀ env key reason, s.late cfg env key = false → s.cancelOf cfg key = none → s.stopping = false →
          env.cancelFails key = true → s.cancelTask cfg env key reason cause = (s, .failed) :=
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

/-- A cancel in force as an invocation began is final. Of a key whose cancel was in force as the
invocation began, of cause `flow` (`flow_cancel_kept`), in every state of the invocation: the log
records it with the same reason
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
            | some n => row.life.map fun life => .life (Emitted.firstLife (s.emittedOf cfg item.key) life n)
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
the life of emitted rows it names, followed back to the life the row was first emitted in
(`Emitted.firstLife`), for a row (`Invocations.arrivals_same_attempt`). -/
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
        | some n => row.life.map fun life => .life (Emitted.firstLife (s.emittedOf cfg item.key) life n)
        | none => some (.attempt row.attemptId) :=
  chain.arrivals_same_attempt before h here mem opened follows at_ (decides follows item at_) notice ask deadline
    finished skipped its gives still
/-- info: 'Contraagent.PipelineState.Promises.resume_same_attempt' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms resume_same_attempt

/-- A resume that follows its record takes the outcome of a refused notice from it, at once, and flow
code reads the same refusal. Of an `Arrivals` that follows its record, whose next recorded item is the
outcome of the `place`-th notice flow code sent the task of `key`, which the record marks with the
refusal `r`, when flow code added that outcome as a source (`offers`, flow code's determinism) and the
notice it sent as the `place`-th got the refusal `r` as it was sent: the `Arrivals` gives that outcome
and still follows its record (`Reachable.arrivals_take_refused`), and the run knows the outcome of that
notice as the refusal `r`, which flow code reads (`noticeMark_refused`). -/
theorem resume_takes_refused {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s)
    {a : Arrivals} (mem : a ∈ s.driver.arrivalsMade) (opened : a.state = .«open») (follows : a.follows = true)
    {key : Key} {place : Nat} (at_ : a.oracle[a.taken.length]? = some (outcomeItem key place))
    (sourced : s.driver.offers a (outcomeItem key place) = true)
    {r : NoticeRefusal} (marked : a.markAt = some (.notice (.error r)))
    {note : FlowNotice} (sent : (s.notesTo key)[place]? = some note) (refused : note.ticket = some (.error r)) :
    (s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id).2 = .item (outcomeItem key place)
      ∧ (s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id).1.arrivalsOf a.id
        = some { a with taken := a.taken ++ [outcomeItem key place], follows := true, waiting := false }
      ∧ ∃ i note, s.notes[i]? = some note ∧ note.key = key ∧ s.noticePlace i = place
        ∧ s.knownOutcome cfg i = some (.refused r) := by
  obtain ⟨gives, after⟩ := h.arrivals_take_refused mem opened follows at_ sourced marked sent refused
  obtain ⟨i, note', held, keyIs, placeIs, _, known⟩ :=
    noticeMark_refused (cfg := cfg) (s := s) (by rw [noticeMark_ticket sent, refused]; rfl)
  exact ⟨gives, after, i, note', held, keyIs, placeIs, known⟩
/-- info: 'Contraagent.PipelineState.Promises.resume_takes_refused' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms resume_takes_refused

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

/-- A task whose `on_resume` is `keep` goes on from the rows of the life an end cut. In a state an
invocation reaches, when the ids `uuid4` made in it and in each earlier one do not collide, as the
task starts and begins its life of emitted rows (its key unbegun, its notices log open, as at every
start the queue makes, `Reachable.start_open`, and the begin not failing), when the current life
`source` of its key's log began with the fingerprint the task starts with: the run carries that life,
noting the key with `source` (what `rows_carried` and `carried_reread` take); the poll gives the
driver the rows of the life the start begins, the one its notices log names, from 0; and that life
holds first the rows of `source`, with their numbers, attempts and sessions, as many as the cap allows
(`Emitted.carryCount`), which the first session of the task is told (`handle_keep_carries`,
`handle_carry_rows`, `Reachable.livesNamed`). -/
theorem keep_goes_on {cfg : PipelineConfig} {done : List (PipelineState × List Task × PipelineState)}
    {began : PipelineState} (chain : Invocations cfg done began) (before : ∀ inv ∈ done, IdsApart inv.2.1)
    {ids : List Task} {s : PipelineState} (h : Reachable cfg began ids s) (here : IdsApart ids)
    {env : PipelineEnv} {task : Task} {attempt running slots : Nat}
    (unbegun : s.unbegun cfg task.key = true) (opened : Notices.closed (s.noticesOf cfg task.key) = false)
    (begins : env.beginFails task.key = false) (keep : task.onResume = .keep)
    (fingerprint : Emitted.beganWith (s.emittedOf cfg task.key) = some task.fingerprint) :
    ∃ source count, Emitted.currentLife (s.emittedOf cfg task.key) = some source
      ∧ (handle cfg env s (.start task attempt running slots)).carried = (task.key, source, count) :: s.carried
      ∧ (handle cfg env s (.start task attempt running slots)).polled.lookup task.key = some 0
      ∧ Emitted.rowsOf (Notices.life (s.noticesOf cfg task.key))
          ((handle cfg env s (.start task attempt running slots)).emittedOf cfg task.key)
        = (Emitted.rowsOf source (s.emittedOf cfg task.key)).take
          (Emitted.carryCount (cfg.maxEmitted task.key) (Emitted.rowsOf source (s.emittedOf cfg task.key)).length)
      ∧ Emitted.told ((handle cfg env s (.start task attempt running slots)).emittedOf cfg task.key)
        = (Emitted.rowsOf source (s.emittedOf cfg task.key)).take
          (Emitted.carryCount (cfg.maxEmitted task.key) (Emitted.rowsOf source (s.emittedOf cfg task.key)).length) := by
  obtain ⟨source, count, current, carried⟩ := handle_keep_carries (attempt := attempt) (running := running)
    (slots := slots) unbegun begins keep fingerprint
  obtain ⟨polled, _, rows, told, _⟩ :=
    handle_carry_rows h.logsEnded h.emittedReach (Reachable.livesNamed chain before h here task.key) opened carried
  exact ⟨source, count, current, carried, polled, rows, told⟩
/-- info: 'Contraagent.PipelineState.Promises.keep_goes_on' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms keep_goes_on

/-- A task whose `on_resume` is `startOver` or `runAgain` starts over. In a state an invocation
reaches, when the ids `uuid4` made in it and in each earlier one do not collide, as the task starts
and begins its life of emitted rows (its key unbegun, its notices log open, as at every start the
queue makes, and the begin not failing), the run carries nothing, and the life the start begins, the
one its notices log names, holds no row: its first session is told none, and flow code gets none of
the rows of the life before it (`handle_starts_over`). -/
theorem not_keep_starts_over {cfg : PipelineConfig} {done : List (PipelineState × List Task × PipelineState)}
    {began : PipelineState} (chain : Invocations cfg done began) (before : ∀ inv ∈ done, IdsApart inv.2.1)
    {ids : List Task} {s : PipelineState} (h : Reachable cfg began ids s) (here : IdsApart ids)
    {env : PipelineEnv} {task : Task} {attempt running slots : Nat}
    (unbegun : s.unbegun cfg task.key = true) (opened : Notices.closed (s.noticesOf cfg task.key) = false)
    (begins : env.beginFails task.key = false) (other : task.onResume ≠ .keep) :
    (handle cfg env s (.start task attempt running slots)).carried = s.carried
      ∧ Emitted.rowsOf (Notices.life (s.noticesOf cfg task.key))
          ((handle cfg env s (.start task attempt running slots)).emittedOf cfg task.key) = []
      ∧ Emitted.told ((handle cfg env s (.start task attempt running slots)).emittedOf cfg task.key) = [] := by
  obtain ⟨carried, _, rows, told⟩ := handle_starts_over (attempt := attempt) (running := running) (slots := slots)
    h.logsEnded h.emittedReach unbegun begins (Reachable.livesNamed chain before h here task.key) opened
    (carries_not_keep other)
  exact ⟨carried, rows, told⟩
/-- info: 'Contraagent.PipelineState.Promises.not_keep_starts_over' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms not_keep_starts_over

/-- A resume never skips a task whose `on_resume` is `runAgain`: whatever the journal holds of its
key, the resume runs it again (`resumeSkip`, `resumeSkip_sound`). -/
theorem run_again_not_skipped (env : ResumeEnv) (rows : List JournalRow) (s : ResumeState) (task : Task)
    (again : task.onResume = .runAgain) : (resumeSkip env rows s task).2 = false := by
  cases skip : (resumeSkip env rows s task).2 with
  | false => rfl
  | true =>
    obtain ⟨_, _, _, _, _, _, _, _, runs, _⟩ := resumeSkip_sound env rows s task skip
    exact absurd again runs
/-- info: 'Contraagent.PipelineState.Promises.run_again_not_skipped' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms run_again_not_skipped

/-- The rows of a life an end cut reach flow code again. Of a key the run carried `count` rows of from
the life `source` in the current invocation, as it does of a task whose `on_resume` is `keep`
(`keep_goes_on`): the key's life began in the invocation and is the
current one, `source` or a later one; it holds at least `count` rows, so the poll gives each of them; and each
row numbered below `count` is the row of that number of `source`, with its attempt and its session
(`Reachable.carried`). -/
theorem rows_carried {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) {key : Key} {source count : Nat}
    (found : s.carried.lookup key = some (source, count)) :
    ∃ life, s.lifeOf cfg key = some life ∧ source ≤ life
      ∧ count ≤ lifeRows (s.emittedOf cfg key)
      ∧ ∀ n, n < count → (Emitted.rowsOf life (s.emittedOf cfg key))[n]? = (Emitted.rowsOf source (s.emittedOf cfg key))[n]? :=
  h.carried found
/-- info: 'Contraagent.PipelineState.Promises.rows_carried' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms rows_carried

/-- The rows of a cut life reach flow code again on a resume, at the same places. Of an `Arrivals` that
follows its record, at a place where the record names the row numbered `n` of a key the run carried
more than `n` rows of from the life `source`, when flow code decides by what it read (`FlowDecides`):
the read takes the row there, still following its record, which marks it with the life the row was
first emitted in, followed back from `source` (`Emitted.firstLife`), as every invocation does, and it
is the row numbered `n` of `source`, with its attempt and its session; or it waits for it, still
following its record, while the driver was not given the row and the task's result was not given; or
the row or the result was given and the record marks the row with another life, or none, and the read
gives its next item in the order its items arrived (`Reachable.reads_carried`). -/
theorem carried_reread {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (here : IdsApart ids) {a : Arrivals} (decides : FlowDecides s a)
    (mem : a ∈ s.driver.arrivalsMade) (opened : a.state = .«open») (follows : a.follows = true)
    {item : ArrivalItem} (at_ : a.oracle[a.taken.length]? = some item)
    (notice : item.notice = none) (deadline : item.deadline = none) (ask : item.ask = none) {n source count : Nat}
    (row : item.row = some n) (carried : s.carried.lookup item.key = some (source, count)) (below : n < count) :
    ((s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id).2 = .item item
        ∧ s.driver.givenItem item = true ∧ a.markAt = some (.life (Emitted.firstLife (s.emittedOf cfg item.key) source n))
        ∧ ∃ life, s.lifeOf cfg item.key = some life
          ∧ (Emitted.rowsOf life (s.emittedOf cfg item.key))[n]? = (Emitted.rowsOf source (s.emittedOf cfg item.key))[n]?)
      ∨ ((s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id).2 = .waits
        ∧ s.driver.givenItem item = false ∧ s.driver.isDone item.key = false)
      ∨ (s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id = s.driver.liveNext (s.arrivalsEnv cfg) a false
        ∧ (s.driver.givenItem item = true ∨ s.driver.isDone item.key = true)
        ∧ ¬(s.driver.givenItem item = true ∧ a.markAt = some (.life (Emitted.firstLife (s.emittedOf cfg item.key) source n)))) :=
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
round settled in any invocation, of the run or of a run of the chain it resumes from, truly cost
together is at most the cap, with `δ` for each task the queue may run at once and `δ` for each round
whose cost was not known (`Invocations.truthSpent_le`). -/
theorem run_spend_bounded {cfg : PipelineConfig} {done : List (PipelineState × List Task × PipelineState)}
    {began : PipelineState} (chain : Invocations cfg done began) {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (c δ : Cost) (capped : cfg.maxRunSpend = some c) (overshoot : 0 ≤ δ)
    (truth : Nat → Cost) (spends : Spends δ truth (s.spendOf cfg) 0) :
    truthOf truth (s.spendOf cfg) ≤ max 0 (c + δ * cfg.queue.most) + δ * unknownOf (s.spendOf cfg) :=
  chain.truthSpent_le h c δ capped overshoot truth spends
/-- info: 'Contraagent.PipelineState.Promises.run_spend_bounded' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms run_spend_bounded

/-! ## A cost is money -/

/-- What a round reports it cost (`charged`) is the money its credential was truly charged, when
what its table declares of its billing, or else what its backend says of it, is true
(`MeteredTrue`) and, on a metered credential, its coding agent reports what the session cost. -/
theorem reportsTrue_charged (declared : Option Billing) (judged : Bool) (agent : Option Cost) (truth : Cost)
    (said : MeteredTrue declared judged truth) (told : isMetered declared judged = true → ReportsTrue agent truth) :
    ReportsTrue (charged (isMetered declared judged) agent) truth := by
  cases metered : isMetered declared judged with
  | false =>
    intro cost is
    simp only [charged_flatRate, Option.some.injEq] at is
    rw [← is, said metered]
  | true => exact told metered
/-- info: 'Contraagent.PipelineState.Promises.reportsTrue_charged' depends on axioms: [propext] -/
#guard_msgs in
#print axioms reportsTrue_charged

/-- A flat-rate round is charged 0. A launch round of the task of `key`, in a state of any
invocation, on a credential its table declares flat-rate, or that its backend calls flat-rate
(`Backend.metered` false) when its table declares nothing (`isMetered` false), reports a cost of 0
whatever its coding agent reported (`charged_flatRate`). Its settle appends a `charged` row of 0,
not marked unknown, charges the run nothing (`spend_recorded`, `RunSpend.settle_flatRate`) and
leaves its task's spend as it was (`Spend.settle_flatRate`). Its reservation under the run spend
cap leaves what the run holds in reservations as it was, and an amount it is granted is 0, granted
exactly while the run has something free, as any round whose need fits is
(`Spend.reserve_flatRate`); it runs under no cost cap (`Spend.costCap_flatRate`). When what the
table declares, or else what the backend says, is true (`MeteredTrue`), 0 is what the round truly
cost. -/
theorem flat_rate_charged {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (key : Key) (agent : Option Cost) (spend : Spend) (own grant cap : Option Cost)
    (declared : Option Billing) (judged : Bool) (flat : isMetered declared judged = false)
    (truth : Cost) (said : MeteredTrue declared judged truth) :
    charged false agent = some 0
      ∧ (s.settle cfg key (charged false agent)).spendOf cfg = s.spendOf cfg ++ [.charged key 0 false]
      ∧ (s.settle cfg key (charged false agent)).runSpend.spent = s.runSpend.spent
      ∧ spend.settle (charged false agent) cap = spend
      ∧ (spend.reserve s.runSpend key own false).1.reserved = s.runSpend.reserved
      ∧ (∀ amount, (spend.reserve s.runSpend key own false).2 = .granted (some amount) → amount = 0)
      ∧ ((spend.reserve s.runSpend key own false).2 = .granted (some 0)
        ↔ ∃ left, s.runSpend.free = some left ∧ 0 < left)
      ∧ spend.costCap own grant false = none
      ∧ ReportsTrue (charged false agent) truth := by
  obtain ⟨reserved, zero, free⟩ := Spend.reserve_flatRate spend s.runSpend key own
  have reports := reportsTrue_charged declared judged agent truth said fun no => by rw [flat] at no; cases no
  rw [flat] at reports
  refine ⟨rfl, ?_, ?_, Spend.settle_flatRate spend agent cap, reserved, zero, free, rfl, reports⟩
  · rw [spend_recorded h key (charged false agent)]
    simp
  · show (s.runSpend.settle key (charged false agent)).spent = s.runSpend.spent
    rw [RunSpend.settle_flatRate]
/-- info: 'Contraagent.PipelineState.Promises.flat_rate_charged' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms flat_rate_charged

/-- A cap of money never refuses a route on flat-rate logins, and refuses a metered one exactly when
it could not count what the route's launches cost, or the run spend cap could not reserve it. Of a
route of a kind `k`, in a run of `cfg` (whose run spend cap is `cfg.maxRunSpend`), whose coding agent
reports a cost or not (`reportsCost`), launching with the credentials of which `members` holds what
their tables declare of their billing and what the backend says (its own, or a pool's members), each
metered or a flat-rate login as its table declares, else as the backend says (`MoneyFacts.metered`,
`isMetered`): when every credential is a flat-rate login, no cap of
money refuses it (`route_flatRate`); and one refuses it exactly when one of them is metered and,
under a spend cap, the agent reports no cost, or, under any cap of money, each call reports a cost
of 0 or one the agent's prices do not give (`Uncounted`), or, under the run spend cap, the kind has
neither `max_spend_usd` nor `max_budget_usd` (`Unreserved`) (`route_refused_iff`). The refusal
names the first such credential (`routeMoneyProblem_iff`). -/
theorem money_caps_refuse (cfg : PipelineConfig) (k : KindConfig) (reportsCost : Bool) (members : List MoneyFacts) :
    ((∀ facts ∈ members, facts.metered = false) → routeMoneyProblem k cfg.maxRunSpend reportsCost members = none)
      ∧ ((routeMoneyProblem k cfg.maxRunSpend reportsCost members).isSome = true
        ↔ ∃ facts ∈ members, facts.metered = true
          ∧ (Uncounted k cfg.maxRunSpend reportsCost facts ∨ Unreserved k cfg.maxRunSpend)) :=
  ⟨route_flatRate k cfg.maxRunSpend reportsCost members, route_refused_iff k cfg.maxRunSpend reportsCost members⟩
/-- info: 'Contraagent.PipelineState.Promises.money_caps_refuse' depends on axioms: [propext, Quot.sound] -/
#guard_msgs in
#print axioms money_caps_refuse

/-! ## One live attempt of a key -/

/-- The runner's promise holds of the processes of a run's tasks: of those on the run's own host by
`LocalGroupStops`, and of those on workers' hosts by the descriptions of the worker and its
connection (`runnerStops_workers`). `cancel_stopped` takes it. -/
theorem runner_stops {s : PipelineState} {here there : Key → Nat} (local_ : LocalGroupStops s here) {W : Type}
    {hosts : W → HostPlay} {wc : W → WorkerConfig} {cc : W → ConnectionConfig}
    {launches : Key → List (W × Nat × LaunchId)} (reach : ∀ w, HostPlay.Reachable (wc w) (hosts w))
    (groups : InLaunchGroups hosts launches there) (waits : WaitsOver s hosts wc cc launches) :
    RunnerStops s fun key => here key + there key :=
  RunnerStops.join local_ (runnerStops_workers reach groups waits)
/-- info: 'Contraagent.PipelineState.Promises.runner_stops' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms runner_stops

/-- One attempt of a key is alive at a time, on the run's own host and on workers. No two tasks of
one key run at once (`Reachable.running_keys_distinct` of the queue), and of a key whose task does
not run, no process of its launches is alive: on this host by `LocalGroupStops`, and on a worker's
host because the run takes a launch there as over only once no process of it is alive
(`HostPlay.LaunchOver.dead`): the worker reports a launch's end only once its group ended
(`Reachable.ended_stopped`); after a lost connection, the next worker takes a number no worker had
(`WorkerState.fresh_new`) and kills what the lost one left before its hello, so a launch it starts
has no other worker's process beside it (`Reachable.launch_alone`); and when no hello comes, the run
waits until the worker, hearing nothing for its lease, killed what was left
(`Reachable.lease_none_alive`). The queue starts a task only while no task of its key runs, so a
key's next attempt starts when no process of an earlier attempt is alive. -/
theorem one_live_attempt {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) {here there : Key → Nat} (local_ : LocalGroupStops s here) {W : Type}
    {hosts : W → HostPlay} {wc : W → WorkerConfig} {cc : W → ConnectionConfig}
    {launches : Key → List (W × Nat × LaunchId)} (reach : ∀ w, HostPlay.Reachable (wc w) (hosts w))
    (groups : InLaunchGroups hosts launches there) (waits : WaitsOver s hosts wc cc launches) :
    (s.queue.running.map (·.task.key)).Nodup ∧ ∀ key, s.runs key = false → here key = 0 ∧ there key = 0 := by
  refine ⟨h.components.queue.running_keys_distinct, fun key idle => ?_⟩
  have stops := runner_stops local_ reach groups waits
  have none : here key + there key = 0 := by
    refine Nat.eq_zero_of_not_pos fun pos => ?_
    rw [stops key pos] at idle
    cases idle
  omega
/-- info: 'Contraagent.PipelineState.Promises.one_live_attempt' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms one_live_attempt

/-- A resume starts no attempt of a key beside a launch that an earlier invocation lost on a worker.
When the run loses the connection of launch `id` of worker `inc` at `lostAt`, before the worker
released it, the launch waits, also after the run ends its connections, and the task's in-flight
marker holds until when a process of it may run on the worker's host: the lease and the kill grace
after the loss (`ConnectionConfig.freeAfter`). When the run's process ends first, a resume, whose
runner takes the task at `now`, starts it, on whatever route, at `resumeStart` of that bound. The
worker, which last heard from the run at `heard`, ended its connection at `t0` once its lease had
passed, and killed what was left at its tick `t1`: that tick came before the task starts, and in the
play `z` of the worker's host from then on, no process of the launch is alive
(`HostPlay.LaunchOver.resumed`, `HostPlay.LaunchOver.dead`). -/
theorem resume_waits_lost {cc : ConnectionConfig} {c : WorkerConfig} (f : HostPlay.LeaseFacts cc c)
    {p q z : HostPlay} (rp : HostPlay.Reachable c p) (rz : HostPlay.Reachable c z) {inc : Nat} {id : LaunchId}
    {lostAt heard t0 t1 now : Time} (delivered : heard ≤ lostAt + f.delay)
    (quiet : t0 ≤ heard + cc.lease + f.drift + f.tick) (late0 : p.clock ≤ t0)
    (between : HostPlay.Follows c (p.eof c t0 inc) q) (waited : t0 + c.killAfter ≤ t1)
    (ticked : t1 ≤ t0 + c.killAfter + f.drift + f.tick)
    (timeline : t1 ≤ resumeStart (some (cc.freeAfter lostAt)) now → HostPlay.Follows c (q.tick t1) z) :
    t1 ≤ resumeStart (some (cc.freeAfter lostAt)) now
      ∧ ∀ g, WorkerEvent.started inc id g ∈ z.state.log → g ∉ z.alive :=
  ⟨f.killed_before delivered quiet ticked (resumeStart_after _ now), fun _ started =>
    (HostPlay.LaunchOver.resumed f rp delivered quiet late0 between waited ticked timeline).dead rz started⟩
/-- info: 'Contraagent.PipelineState.Promises.resume_waits_lost' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms resume_waits_lost

/-! ## A confined launch -/

/-- A confined launch reads, writes and connects only as its confinement permits, and so does every
process it starts: its coding agent's subagents, its shell's commands, its MCP servers and its hooks,
and what a process outside does at their request (C6, `Plan.descendants_within`). An access any of
them makes is one the confinement permits (`ConfineInput.permits`): a path the plan shows, under a
shared path, the copy, the state directory or the new `/tmp`, `/proc` and `/dev`, and a write only
where the plan lets one write (C2 to C4, C7: `Plan.sees_listed`, `Plan.writes_listed`,
`Plan.readOnly_unwritten`, `Plan.sound`). A request any of them sends through the egress passes only
for a name and port that the confinement, the worker or the route lists, and only to an address that
name has, global and not one of the host's own (C5, `Plan.descendants_connect`, `egress_promise`). -/
theorem confined_within {hello : Hello} {i : ConfineInput} {pl : Plan} (ok : prepare hello i = .ok pl)
    {child : List Mechanism} {kernel : Restriction → Access → Bool} {made : List Bind} {procs : List Restriction}
    {relays : Access → Bool} {own hostOwn : List Address} {resolve dns : String → List Address}
    (h1 : KernelEnforces child kernel (pl.root made) procs) (h2 : MeasuredAsSeen hello child)
    (h3 : NoOutsideActs relays) (h4 : EgressResolves resolve dns own hostOwn) (h5 : BwrapMounts pl made) :
    (∀ a, ((∃ r ∈ procs, kernel r a = true) ∨ relays a = true) → i.permits a = true)
      ∧ ∀ r ∈ procs, ∀ ask as, egress r.names own resolve ask = .pass as →
          ∃ name, ask.name? = some name
            ∧ (∃ n, (n ∈ i.network ∨ n ∈ i.workerNetwork ∨ n ∈ i.needs.names) ∧ entryAllows n ask name = true)
            ∧ as ≠ [] ∧ ∀ a ∈ as, a ∈ dns name ∧ a ∉ hostOwn ∧ refusedAddress [] a = false := by
  refine ⟨fun a madeBy => Plan.descendants_within ok h1 h2 h3 h5 madeBy, fun r mem ask as passed => ?_⟩
  obtain ⟨_, compiled⟩ := prepare_ok ok
  have all : ∀ m, m ∈ child := fun m => h2 m ((compile_ok_sound compiled).1 m)
  have names : r.names = pl.names := ((h1 all).1 r mem).allows.2.1
  rw [names] at passed
  obtain ⟨name, asked, listed, some, each⟩ := egress_promise compiled h4 passed
  exact ⟨name, asked, listed, some, fun a m => ⟨(each a m).1, (each a m).2.1, (each a m).2.2.1⟩⟩
/-- info: 'Contraagent.PipelineState.Promises.confined_within' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms confined_within

/-- A confined launch cannot reach its worker (C12). When every launch of a worker runs under the
plan the worker prepared for it, which hides the file of records (`h6`), no process of a launch
writes over the file, signals a group but its own, or stops the worker (`agent_apart`): each step
its coding agent takes on the worker's host, or that a process outside takes for it, is one
`HostPlay` has already. So every play the worker reaches is one `HostPlay` reaches, and the worker's
theorems, those that `one_live_attempt` rests on among them, hold with no assumption on the agent
(`ConfinedReachable.host`). -/
theorem confined_apart_worker {c : WorkerConfig} {recordsFile : HostPath} {kernel relays : GroupId → AgentAct → Bool}
    {hello : Hello} {inputs : GroupId → ConfineInput} {plans : GroupId → Plan} {made : GroupId → List Bind}
    {child : GroupId → List Mechanism} (h1 : KernelEnforcesActs child kernel fun g => (plans g).root (made g))
    (h2 : ∀ g, MeasuredAsSeen hello (child g)) (h3 : ∀ g, NoOutsideActs (relays g))
    (h5 : ∀ g, BwrapMounts (plans g) (made g))
    (h6 : ∀ g, prepare hello (inputs g) = .ok (plans g) ∧ recordsFile ∈ (inputs g).hidden)
    {p : HostPlay} (r : ConfinedReachable c recordsFile kernel relays p) : HostPlay.Reachable c p :=
  ConfinedReachable.host h1 h2 h3 h5 h6 r
/-- info: 'Contraagent.PipelineState.Promises.confined_apart_worker' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms confined_apart_worker

/-- A run refuses what it cannot confine (C1). With no problem at the run's start, each kind with a
confinement has a worker whose hello says it confines, and each of the kind's routes can run confined
with an accepted credential (`start_none_confines`, `problems_none_has_worker`); a problem is refused
exactly when its condition holds (`here_iff`, `unconfinable_iff`, `unaccepted_iff`, `outside_iff`,
`git_iff`, `mixed_iff`, `unverified_iff`). The run sends a confined launch only on a connection whose
hello said the worker confines (`WirePlay.Reachable.confined_after_canary`), and a worker as installed
prepares one only once it runs Linux, found bubblewrap, does not run as root and passed every item of
its canary (`prepare_after_canary`). -/
theorem unconfined_refused {facts : RouteFacts} {ks : List KindSpec} {hello : String → Hello}
    (clean : startProblems facts ks hello = []) {k : KindSpec} (mem : k ∈ ks) (confined : k.confinement.isSome = true) :
    (∃ w, k.worker = some w ∧ (hello w).confines = true)
      ∧ (∀ r ∈ k.routes, facts.confinable r = true ∧ ∀ t ∈ facts.types r, t ∈ acceptedCredentials)
      ∧ (∀ (c : ConnectionConfig) (w : WirePlay), WirePlay.Reachable c w → ∀ id ∈ w.confined, w.hello.confines = true)
      ∧ ∀ (said seen : Hello) (i : ConfineInput) (pl : Plan), WorkerAsInstalled said seen → prepare said i = .ok pl →
          seen.os = "linux" ∧ seen.bwrap = .found ∧ seen.root = false ∧ ∀ pr ∈ probes, pr.passes seen.canary = true := by
  have checked : checkProblems facts ks = [] := by
    simp only [startProblems, List.append_eq_nil_iff] at clean
    exact clean.1
  exact ⟨start_none_confines clean mem confined, (problems_none_has_worker checked mem confined).2,
    fun _ _ r _ m => r.confined_after_canary m, fun _ _ _ _ h6 ok => prepare_after_canary h6 ok⟩
/-- info: 'Contraagent.PipelineState.Promises.unconfined_refused' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms unconfined_refused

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

/-- The tasks of a shield box do a flow's clean-up past the deadlines of the boxes outside it, the
run's included, within the run's grace window. The queue makes the run's time box from the start the
deadline counts from (`runBox`), and the end of its grace window `grace_s` after the later of the
deadline and the clock's reading as the invocation begins (`hardStop`). A task created in a shield
box, its innermost shield box first of the boxes from it on (`fromShield_shield`), launches exactly
before the end of the grace window and before the deadline of each box from its innermost shield box
on; so an invocation that begins past the deadline still launches it, for a whole grace window. From
the end of the grace window on, no task launches, which bounds every clean-up of an invocation. -/
theorem shield_launch {cfg : PipelineConfig} {countsFrom began : Time} {deadlineS graceS slackS : Duration}
    (made : cfg.queue.timeBox = some (runBox countsFrom deadlineS slackS))
    (graced : cfg.queue.hardStopAt = some (hardStop countsFrom began deadlineS graceS)) (nonneg : 0 ≤ graceS) :
    (∀ (task : Task) (now : Time), shielded task = true →
        (closed cfg.queue now task = none ↔ now < max (countsFrom + deadlineS) began + graceS
          ∧ ∀ box ∈ fromShield task.timeBoxes, now < box.deadlineAt))
      ∧ ∀ (task : Task) (now : Time), max (countsFrom + deadlineS) began + graceS ≤ now →
        (closed cfg.queue now task).isSome = true := by
  have after : (runBox countsFrom deadlineS slackS).deadlineAt ≤ hardStop countsFrom began deadlineS graceS := by
    have := (hardStop_after countsFrom began deadlineS graceS slackS).1
    simp only [runBox, hardStop, Time, Duration] at *
    omega
  exact ⟨fun _ now shield => shield_open_iff graced shield now,
    fun task _ past => closed_bound made graced after task past⟩
/-- info: 'Contraagent.PipelineState.Promises.shield_launch' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms shield_launch

/-- A time box catches the deferral of a task that its own deadline deferred, which ends the box's
block with no exception, and every other deferral passes it (`TimeBox.catches`). The
queue defers a task past a deadline in the name of the outermost box, of those it holds the task to,
whose deadline passed: that box catches the deferral, and a box named otherwise passes it. A
deferral that names no box passes every box: by the run's deadline or its
grace window, by the run spend cap (`runSpendCause`), or by the runner, for a resting credential,
whose cause names no box. -/
theorem box_catches_own {cfg : QueueConfig} :
    (∀ (now : Time) (task : Task) (why : Deferral), closed cfg now task = some why →
        (why.cause.timeBox = none ∧ ∀ box : TimeBox, box.catches why.cause = false)
          ∨ ∃ outer box inner, boxes cfg task = outer ++ box :: inner ∧ (∀ b ∈ outer, now < b.deadlineAt)
              ∧ box.deadlineAt ≤ now ∧ box.catches why.cause = box.name.isSome
              ∧ ∀ other : TimeBox, other.catches why.cause = true → other.name = box.name)
      ∧ (∀ (box : TimeBox) (cause : DeferralCause), cause.timeBox = none → box.catches cause = false)
      ∧ ∀ box : TimeBox, box.catches runSpendCause = false := by
  refine ⟨fun now task why closes => ?_, fun box _ unnamed => catches_unnamed box unnamed,
    fun box => catches_unnamed box rfl⟩
  rcases closed_caught closes with unnamed | ⟨outer, box, inner, split_, before, at_, names, only⟩
  · exact Or.inl unnamed
  · refine Or.inr ⟨outer, box, inner, split_, before, at_, ?_, only⟩
    cases named : box.name with
    | none => exact catches_unnamed box (names.trans named)
    | some name => simp [catches_own named (names.trans named)]
/-- info: 'Contraagent.PipelineState.Promises.box_catches_own' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms box_catches_own

/-- How the deadlines are fixed, as `deadline_from` chooses, for the run's box and for every time box of
flow code. The run's deadline: fixed on the chain's first invocation (`chain`), every run of a chain of
runs, each a resume of a run of the chain or a run that resumes from one, counts it from the first start
of the chain's first run; fixed on the run's (`run`), each run counts it from its own first start,
through every resume of it, whatever run it resumes from; fixed on each invocation (`invocation`), each
invocation counts it from its own start. A box of flow code: a resume reads the deadlines the boxes got
before only under `run` and `chain`, and under `run` a run that resumes from another reads none of that
run's (`resume_deadlines`); a box entered again whose deadline the rows read hold takes it, no later
than the box it is in (`deadline_recorded`). -/
theorem deadline_counts_from :
    (∀ (t : Time) (s : RunStarts), RunStarts.Chained t s → s.countsFrom .chain = t)
      ∧ (∀ (t : Time) (s : RunStarts), RunStarts.Own t s → s.countsFrom .run = t)
      ∧ (∀ (previous earlier : Option RunStarts) (now : Time),
        (RunStarts.opened previous earlier now).countsFrom .invocation = now)
      ∧ (∀ (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (appending : Option TaskResult) (taken : Bool),
        (cfg.deadlineFrom = .invocation → (s.resume cfg env appending taken).deadlineRecords = [])
          ∧ (cfg.deadlineFrom = .run → (s.resume cfg env appending taken).deadlineRecords
              = if taken then [] else s.deadlines.endLine.rows cfg.deadlineFormat)
          ∧ (cfg.deadlineFrom = .chain
              → (s.resume cfg env appending taken).deadlineRecords = s.deadlines.endLine.rows cfg.deadlineFormat))
      ∧ ∀ (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (call : FlowCallPath) (found : FlowCall)
          (seconds : Duration) (within : Option Time) (time : Time), s.driver.callOf call = some found →
        deadlineOf s.deadlineRecords call.id found.deadlines = some time →
        s.deadline cfg env call (some seconds) within = s.drive cfg env (s.driver.deadline call (capped within time) false).1 :=
  ⟨fun _ _ h => h.chain, fun _ _ h => h.run, RunStarts.countsFrom_invocation,
    fun cfg env s appending _ =>
      ⟨(resume_deadlines cfg env s appending).1, (resume_deadlines cfg env s appending).2.1,
        fun is => ((resume_deadlines cfg env s appending).2.2 is).2⟩,
    fun cfg env s _ _ seconds within _ is recorded => (deadline_recorded cfg env s is seconds within recorded).1⟩
/-- info: 'Contraagent.PipelineState.Promises.deadline_counts_from' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms deadline_counts_from

end Promises

end PipelineState

end Contraagent
