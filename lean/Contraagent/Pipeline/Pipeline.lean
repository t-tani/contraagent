import Contraagent.Dispatch.Queue
import Contraagent.Dispatch.Flow
import Contraagent.Runs.Notices
import Contraagent.Runs.Emitted
import Contraagent.Runs.Files
import Contraagent.Runs.Spend
import Contraagent.Runs.Arrivals
import Contraagent.Runs.Cancels
import Contraagent.Backends.Launch
import Contraagent.Execution.Run
import Contraagent.Execution.Journal
import Contraagent.Pipeline.Graph

/-!
# A run of a pipeline

What `Pipeline.run_async` of `src/contraagent/_internal/pipeline/pipeline.py` joins: the work
queue (`Dispatch/Queue.lean`), the flow driver (`Dispatch/Flow.lean`), the task graph
(`Pipeline/Graph.lean`), the notices of each task (`Runs/Notices.lean`), the emitted rows of
each task (`Runs/Emitted.lean`), the run spend cap (`Backends/Launch.lean`) with its spend log
(`Runs/Spend.lean`), the arrivals log (`Runs/Arrivals.lean`), the cancels log (`Runs/Cancels.lean`),
and the journal (`Execution/Run.lean`, `Execution/Journal.lean`), with the in-flight markers that a
resume reads beside it. The journal, each task's notices, each task's emitted rows, the spend log, the
arrivals log and the cancels log are logs of the run (`Runs/Files.lean`). The state of a run holds
the state of each of these as its own description defines it, and changes it only through that
description's functions. What the pipeline adds is the wiring between them, and the little state
the wiring keeps.

A log of the run holds rows, each written as a line in the format of its rows (`RowFormat`),
and a reader reads the rows of its complete lines that parse (`Log.rows`, `parse_rows`). The
notices and the emitted rows are lists of rows to their descriptions: the run gives each of
their functions the rows a reader reads of the key's log, and appends the rows the function
adds after them (`Log.changeRows`), every byte of them. Each change of a log is on disk before
it returns, for it flushes the log (`fsync`): the journal's append, and each change of a notices
log or of an emitted rows log. A power loss takes back no change that returned, and may cut
only the change under way (`resume`).

A notices log here is the log as the run knows it: the rows it reads of the file, and the end of each
life of the task that it made (`Notices.close`). The append of a `closed` row may fail while the run
goes on (a full disk): the run knows the life ended all the same and keeps the end in memory
(`Run._unclosed`), so the row is a row of the log here whether or not it reached the file. The run
decides every outcome against it and refuses a later notice as of a closed life; a Python task that
runs in the run's own process reads its notices from it (`Notices.ask`), so its iteration ends
(`Promises.python_reading_ends`); as the key is queued again, the run writes the row before the
`reopened` row of the new life; and a resume writes every missing `closed` row before it queues
anything (`resume`). What this leaves out: until then a reader in another process reads the file, which
says the life goes on, so a person's `notice send` adds its notice to the file, and a hook of a
cancelled agent task, in the moment before its launch stops, may be handed a notice, a handing the
run reads.

Flow code calls a task as one step (`taskCall`): the graph takes the call (`addCall`), and
when it creates a task for it, the driver adds the task's key (`FlowDriver.add`), and the queue
is given the task `task_of` makes of the graph's node. A call whose options give the key of a task
the graph holds, the same call as the one that created it, gives that task and changes nothing
(`addKeyed`): a key names one task in an invocation. Of that task, the graph's description
decides the kind, the unit, the key, the tasks it waits for (`GraphNode.task`), and the id
`uuid4` makes for it; the rest, its fingerprint and the parts of it, its outside state,
whether its fingerprint is complete only as it starts, what a resume does with it (`onResume`), whether
it is `cancelUnawaited`, its claims, its priority and its time boxes, is what the outside answers
(`PipelineEnv.task`). A call the graph refuses changes nothing else: the code raises at the
call.

The queue reports through its callbacks, which run inside the queue's call: `on_event`,
`on_result` and `follow_up`, the events of `QueueState.log`. After every call of the queue,
the run handles the events the call added, the oldest first (`handle`). A task that is queued
reopens its notices, which begins a new life when the earlier one ended: the task's life, the task
in this invocation, numbered by its notices log (`Notices.life`). The first start of a task in an
invocation begins that life in its emitted rows log, when its kind emits rows or asks questions,
and the run notes the key in `polled`. A begin of the life the log's current life is already
writes nothing, and the life goes on; one of an earlier life, which a run does not make, is refused,
and the outside answers it as a begin that fails (`PipelineEnv.beginFails`). The life begins as a carry of the current life of the key's log when
the task's `on_resume` is `keep` (`Task.onResume`) and that life began with the fingerprint the task starts with (`carries`, `beginLife`): the rows of that life are
copied first into the new one, which the poll gives the driver from 0, so the task goes on from them,
and the run notes the life it carried from and how many rows (`carried`), which marks a carried row
for an `Arrivals` by the life it was first emitted in (`markOf`) and tells the driver how many rows it carried of
each key (`arrivalsEnv`). That begin may fail, as the outside answers
(`PipelineEnv.beginFails`), its `began` row written whole or not at all
(`PipelineEnv.beganWritten`): the key gets no entry in `polled`, and the task does not start
(`Run._begin_life`, `NotStarted`). A life whose `began` row a failed begin wrote is one no
attempt emits into; the next begin, of the same life, writes nothing, and the life goes on. It writes no in-flight marker, no session of it runs, it
emits nothing and the poll finds nothing of it; its next step is its end, with the result
`launch_failed` that the run's runner returns (`_Marking`). The next start of the task, as the
queue retries it, tries the begin again. Every other start writes the task's in-flight marker
anew, with the number of rows the journal reads then (`_mark_started`). The row of each result
names the task's life, as its notices log holds it (`rowOf`): the life of emitted rows that began
in the invocation, when one began (`Reachable.one_life`). It is
appended to the journal's log: every byte of it when the append returns, for it flushes first; fewer when a
full disk cuts the write, as the outside answers (`PipelineEnv.written`).
An append cut short raises, the run goes on, and it notes the result (`failed`). A task that
ends finishes its emitted rows, closes its notices and removes its marker, and so does a
deferred task; but the marker of a key a row of whose results could not be written stays at
the task's end and at its deferral, and so does a deferred task's marker of a key whose attempt
the end of the previous invocation cut: the next resume finds no row after it and runs the task
again, or judges it by a row that reached the disk whole after all. Each task that finishes
gives its result to the driver (`follow_up`). An async flow's driver queues follow-up work
itself, so the queue's `follow_up` queues nothing.

A life of a task's emitted rows belongs to one invocation. Only a key whose life began in the
current invocation has an entry in `polled`, and the run ends, polls, counts and records in the
journal the rows of that life only. A task that a cancel took out of the queue, that was
deferred before it started, or whose life could not begin, began no life in the current
invocation: the life its log holds, if any, is one that an earlier invocation began and may
have cut. The run neither ends that life, nor gives the driver its rows, nor names it in a
journal row.

The driver gives the queue what flow code created and cancelled: as it queues a task it
extends the queue with it, and as it cancels a task it cancels it on the queue. Before the run
attaches the driver to the queue (`attach`), after the flow code's first steps, the queue holds
nothing: the driver holds the tasks the task calls made and the cancels for it (`outbox`,
`toCancel`), the run holds the notices of flow code to them, and the attach gives the queue those
tasks, in the order the task calls made them, then the cancels; so the queue reports the skips of a
resume in the attach, and the run decides the notices it held for a skipped task there. After every
call of the driver, the run appends to the arrivals log the row of each item an `Arrivals` gave
that the driver took to record, every byte of it, before the item reaches the flow code
(`withDriver`); then it gives the queue the task of each key the driver added to `sent`, as one
`extend`, then the keys it added to `cancels`, each as one `cancel` (`drive`). A cancel of a task
that runs closes the task's notices, so that a Python task's iteration of its notices ends. The run
gives a new `Arrivals` the record that the arrivals log held for its flow call and number as the
invocation began, with its marks (`recordFor`, `marksFor`), and a read of an `Arrivals` the keys
whose tasks the queue's log tells of as started in the invocation (`startedOf`) and the mark of what
each item is of (`markOf`): of an outcome, the number of its notice in the task's notices log; of a
result or a row of a task the resume skipped, the place of its last journal row as the invocation
began and the life that row names; of any other, the place of the journal row the run appended of it
and the life of its rows that began in the invocation.

While a task runs, its coding agent or its Python function takes notices and emits rows, and
the queue's poll gives the driver the rows the task emitted that it did not give it before
(`poll`). Its coding agent asks questions through the tool `ask` (`Emitted.ask`), under the cap
of its kind on rows and questions together (`max_emitted`), and the queue's poll gives the driver
each question of the task's life that the driver did not take (`pollAsk`). The poll gives the rows
and the questions in the order of the log: a question once the rows that came before it were given
(`askDue`), a row only when no question is due. When no flow call reads the task's questions, the run
answers the question at once with no value (`Notices.noReader`). Flow code answers a question it
was given (`answer`), and the run sends the answer to the task's notices log, naming the question
by the task's life it was asked in (`questionLife`) and its number: to the life that
asked, when that life began in the current invocation, goes on and holds the question; refused
and recorded otherwise (`questionLive`), as of a task a resume skipped. The tool hands the answer
to the session that asks for it, when it names the life and the number the session asks of
(`Notices.handAnswer`): the tool never waits. A session whose question has no answer is told to
end its turn, and the run of the task then ends with the stop `asked` and the question's number:
the queue queues the task again, waiting for that answer, holding no slot and no reservation but
keeping its claims and its conflicts, and its life of emitted rows and of notices goes on
(`QueueEvent.asked`). Its rows and questions are still polled while it waits (`goesOn`). The step
that appends an answer to the question a queued task waits for wakes it (`sendAnswer`,
`wakeAnswered`, `wake`), and a pass then runs it again, its attempt going on
(`QueueEvent.continued`), held back by no time box, no deferral and no run spend cap: those decide
whether an attempt may begin, and the runner checks the spend cap and the route's rest before the
round that goes on. When the flow is quiescent and only a task may answer a flow call
(`FlowDriverState.waitsForTasks`), nothing runs, no retry is waited for, every queued task waits
for an answer, or for a task it comes after, or is kept from beginning an attempt only by what the
waiting tasks hold, or by the starvation guard for such a task, and one waits for an answer
(`waitsForAnswers`), and the poll gave the driver every row and every question of each task that
runs or waits (`polledAll`), the run answers with no value the question each waiting task waits for, in the order of the queue (`closeAsked`,
`Notices.noAnswer`), which wakes each. An answer whose append fails (a full disk) changes nothing:
its task still waits, and a later close answers it. A cancel of a task whose attempt goes on ends
that attempt through the runner, which launches nothing and gives the attempt's launches: the queue
reports its result, `cancelled`, numbered with the attempt, so the journal gets the attempt's row,
then its end, so its emitted rows end and its notices close (`cancel`); so does a run that stopped
`asked` after a cancel marked its task (`done`). A person or flow code may send a task a notice at any time: a person under no cap,
flow code under the caps of the task's kind and with an id or none (`notify`). Flow code's handle
of its notice is the notice's place among those the run keeps for it in the invocation (`notes`).
What the notice's key's log decides of it is its outcome (`outcomeOf`), and what flow code reads of
it is that outcome as the run knows it, from the rows of the log that the run read (`knownOutcome`).
A row that hands the notice is one a hook of the task appends in another process, so the run knows it
only once it reads the log: it reads a key's log to its end as it writes the notices it holds for the
key (`place`), as it sends a notice of flow code to the key's task (`notify`), as it closes the log of
a running task it cancels (`tellCancel`), and as the queue's poll reads it (`readNotices`). Flow code awaits an outcome through the driver
(`FlowDriver.awaitOutcome`): the wait ends at once when the run knows the outcome, and else in the
step that lets the run know it, which tells the driver (`FlowDriver._decided`). Flow code may also add
the outcome as a source of an `Arrivals`, by the notice's handle: the driver names it by its task's
key and its place among the notices flow code sent the task in the invocation (`noticePlace`), and
gives it to the flow code in that same step (`knownOutcomes`). While the queue's log tells of no
start and no end of the task in the current invocation, the run holds the notice (`holds`): it
writes the notices it holds for a key into the key's log, in the order sent and as one append, as
the queue reports the task's start, and, as the task ends with no start (skipped, cancelled while
queued, or deferred), after it closed the log, so that each is decided (`place`). That append may
fail (a full disk, `PipelineEnv.placeFails`), and then the log gains no row of them: at a start, the
run holds them still, and every later notice of the key, and writes them at the task's next start or
after its end; at an end, it decides each in memory as the append would have, against the closed
log. The id of a notice to a
task a resume skipped takes effect in the life of the task's record (`noticeLife`), whose result
flow code gets. A notice whose append fails (a full disk) changes nothing (`notifyFailed`). A
resume drops the run's handles, held ones too: flow code that runs again sends them again.

The launches of a run's tasks share one run spend cap (`max_run_spend_usd`, `RunSpend`). While
a task runs, each round of its launches reserves what the launch may cost before the launch
starts (`reserve`), and settles the reservation with what the launch reported it cost after it
(`settle`): a cost, or none when its cost is not known, which the settle charges at the round's
reservation. A reservation granted under the cap appends a `reserved` row to the spend log, and a
settle a `charged` row with what it charged, marked when the cost was not known; with no cap, a
settle appends its `charged` row only. A task holds one
reservation at most, for it launches one round at a time, and a runner settles every round's
reservation before it returns its task's outcome. Once the run spent its cap, the queue defers
every task as it would start it, with the cause `run_spend` (`queueEnv`), before it asks the
runner's own `deferral`: a deferral writes no journal row, so a later resume runs the task.

A resume begins a new invocation of the same run (`resume`). The earlier invocation may have
ended in a power loss that cut the last append of a log: of the journal, the row of an attempt
of a task that ran; of a notices log, an emitted rows log or the spend log, one row a change the
run makes appends; the outside answers which rows, and how many of their bytes reached the disk
(`Log.append`). The resume ends the line with no end of every log (`Log.endLine`,
`Run._end_cut_lines`): a row whole but for its newline is read from then on, and the first bytes
of a row are a line that is no row. It reads the rows of the arrivals log once (`records`). It reads
the journal's rows (`journalRows`), and of them
each key's place, which the new driver orders the results of skipped tasks by (`places`), and
each key's last row, read once, as `resume_skip` reads it (`lastRows`). It reads the in-flight
markers, of which the outside answers those that do not read, and from them and the rows the
keys whose attempts the end cut (`unfinishedKeys`); it keeps the markers of those keys and
removes the rest (`_clear_inflight`). It reads the spend log, appends a `charged` row of each
reservation that no `charged` row settles, at its amount (`chargeUnsettled`), and
begins the run spend cap with what the rows then charge and no reservation held: the cap counts
every invocation of the run. It begins a new queue, a new driver and a new graph, which the flow
builds again, and closes every notices log, before anything is queued. A journal that cannot be
read stops the run (`Journal.read`, `foundRows`): no invocation begins.

A resume may begin a new run that resumes from this one instead (`resume_from`, `EarlierRun`): the
same resume, `taken`. The new run takes over the records of this one, each as a resume of it would
read it (`Promises.taken_over`): it copies the journal's rows (`resumed_from.jsonl`), the markers of
the keys whose attempts the end cut, without the process, the notices logs, the emitted rows logs,
the spend log, the arrivals log, the cancels log and the deadlines log, and begins with them as the
resume begins: the run spend cap counts what every run of the chain spent. It differs in one thing:
it records no row of the cut attempts of cancelled tasks (`cutCancels`). Such a task is one whose
attempt the end cut, so it runs again, and the cancels log cancels it as it is queued.
The description holds the copy of the journal's rows as the new run's journal, before the rows the
new run appends, as every reader of it reads them (`journal.resume_rows`); the row the new run
writes of a task it takes over, as the driver gives flow code its result (`resumed_from`), is the
monitor's, which no resume reads, and is left out. A chain of runs, each of which resumes from the
one before, is so a chain of invocations (`Invocations`), and every theorem of an invocation holds
in each run of the chain.

Flow code enters a time box in a flow call (`deadline`, `async with contraagent.time_box(seconds)`):
its deadline is the time the rows of the deadlines read as the invocation began hold for the flow
call and the box's number (`deadlineRecords`, `deadlineOf`), which a resume reads only when
`deadline_from` is `run` or `chain`, else the clock's reading and the seconds, and never later than
the deadline of the box the code is in (`within`); the run appends its row before the box exists
(`withDriver`), or makes none when the append fails (`PipelineEnv.deadlineFails`). The run's box
(`contraagent.time_box()` at the top level, no seconds) is a box of the flow call too, whose deadline
is the run's deadline of the invocation (`runDeadline`), and of which the run writes no row. The run reads the clock at any time the outside answers
(`FlowDriver.tick`), and lets the records give the deadlines they name (`FlowDriver.dueRecorded`).

A cancel is a fact the run records (`cancelTask`). Flow code cancels a task through what its task
call returned (`Pending.cancel(reason)`), and the driver cancels a `Task.cancelUnawaited` task that no
flow call waits for any more, for the reason `unawaited` (`cancelOne`); the run does both alike, each of
the cause the outside answers (`PipelineEnv.cancelCause`), by the rule of a resume. It
appends the cancel's row to the cancels log, every byte of it, before it tells the queue
(`tellCancel`), and tells the queue nothing when the append fails (`PipelineEnv.cancelFails`): the run
is then as it was, and flow code's call raises. A cancel of a task whose result the driver holds is
late and changes nothing, and one of a key the log has a row of appends nothing. As the queue reports
a task's end, the run gives the driver the result with the reason the cancels log records of its key,
when it records one (`withCancel`): the flow code gets the cancel in place of the result, whatever
the queue reported after the row, an ok result of an attempt that ended as the cancel came included;
the attempt's journal row records that result as it is. The cancels log stays across invocations,
and the rows in force in an invocation (`cancelsOf`) are those of cause `flow` the log held as it
began and every row it appended (`Cancels.inForce`, `CancelsLog`): a cancel that a flow call made
after it had received a result that a resume redoes holds in its invocation only. A resume gives a
task whose cancel of cause `flow` an earlier invocation recorded from its record (`cancelReplays`),
when the key's last journal row records an attempt that ended ok or `cancelled`, no cut attempt came
after it, and the rows of the life it names are counted: the queue skips the task as it skips one that
finished before, so the driver gets those rows, in their order, then the result, which the flow code
reads as the recorded cancel. Any other such task is cancelled on the queue in the step that gives it
to the queue (`drive`), before any pass may start it, and the flow code gets the recorded cancel.

The journal, the markers, the notices, the emitted rows, the spend log, the arrivals log and the
cancels log are files of the run directory, and stay as they are across invocations. The notices and the emitted rows are held by
key: a key with no entry has an empty log.

The run stops (`stop`): a signal, `contraagent stop`, or the cut of the run's end begins its teardown,
whose steps follow as the run makes them (the flow calls cancelled and closed, the tasks ending). From
then on to the next resume the run is stopping (`PipelineState.stopping`), and it records no cancel:
what the teardown stops is no cancel, and the next resume runs it again.

Left out: how `task_of` computes what the graph's description leaves out of a task (its params,
its fingerprint, its claims, its priority and its time boxes), which the outside answers as the
task (`PipelineEnv.task`); the runner's hops and the rows of the attempts before the last of one
running period (a resume reads each key's last row); the monitor's records (`plan.jsonl`,
`deferred.jsonl`, the flow calls) and `launches.jsonl`, the routing plan, the services, threads
and real time; the values of rows and notices, and the JSON of their lines; an append to a
notices log, an emitted rows log, the spend log or the arrivals log that fails while the run
goes on, which leaves a line cut short that no reader reads as a row (of a `charged` row that a
full disk refused, `Runs/Spend/Lost.lean` shows what a resume counts), so a begin of a life that
fails is described as one that writes its `began` row whole or nothing
(`PipelineEnv.beginFails`, `PipelineEnv.beganWritten`), an answer of flow code whose append
fails as a step that changes nothing (`answerFailed`), a carry as one change of the log whose
copies are appended whole (a copy whose append fails is left out as an emit's is), a cancel's row whose append fails as one that
appends nothing (`PipelineEnv.cancelFails`; the code truncates the log back), a power loss that cuts
the write of a cancel's row or of a deadline's row, an answer with no value whose append
fails as one that appends nothing (`pollAsk`'s `written`, `closeAsked`'s `lost`), and the append of
the notices of flow code the run held as one that appends nothing (`PipelineEnv.placeFails`); a
marker that
cannot be written, which
keeps its task from starting, and one that cannot be removed, which stays; a journal row whose
append raised once every byte of it reached the disk, which the code notes as not written; the
marker written in the runner's thread as the task begins to run, after the pass that started it;
of a marker, what it holds but its place (`journal_rows`), such as the process that a marker
written again as a deferral keeps it names no more; a marker that names no place, as one of an
earlier release does; a notice of flow code to a task not queued yet as two appends, the new life and the
send (`notify` makes them one change); the poll of a pass as one call (it is several `poll` and
`pollAsk` steps); the session the runner resumes and the prompt it resumes it with, once the
answer came (`Execution/Runner.lean`'s `RetryConfig.continued`); which round of which
launch a reservation and a settle belong to, and the wait of a reservation that does not fit
(`Execution/Runner.lean` describes the rounds; here a reservation and a settle are steps of a
task that runs, and a wait changes nothing); a resume, or a run that resumes from another, given
another run spend cap (the description holds one cap for a chain of runs); what the run's teardown does beyond its steps, which
closes every notices log; and the journal row of a task a run that resumes from another takes over,
which no resume reads. `lean/README.md` ("What stays outside the proofs") says why none of these
changes a theorem.
-/

namespace Contraagent

/-- What a run is built with, fixed for the run. `queue`: the queue's configuration.
`emits key`: whether the kind of the task of `key` declares emitted rows (`emits=`) or questions
(`asks=`): whether the task has an emitted rows log, whose lives the run begins.
`maxEmitted key`: the most rows and questions together a life of that task may hold
(`max_emitted`). `maxNotices key`,
`maxLength key`: the caps of the notices flow code sends that task, its kind's (`notice_caps`).
`maxRunSpend`: the run spend cap (`max_run_spend_usd`), `none` for none.
`runDeadline`: the run's deadline in the invocation, by the clock of the deadlines flow code makes
(`FlowRun.run_deadline`): `deadline_s` after the start that `deadline_from` names
(`Execution/Run.lean`'s `RunStarts.countsFrom`); `none` for a run with no deadline.
`deadlineFrom`: how the deadlines are fixed (`[run] deadline_from`): on each invocation, a resume
reads no row of the deadlines log; on the run's first invocation, a run that resumes from another
takes none of that run's rows; on the chain's first invocation, it takes them.
`format`, `noticeFormat`, `emittedFormat`, `spendFormat`, `arrivalsFormat`, `cancelFormat`: how a row
of the journal, of a notices log, of an emitted rows log, of the spend log, of the arrivals log and of
the cancels log is written as a line of its log and read back (`RowFormat`). -/
structure PipelineConfig where
  queue : QueueConfig
  format : RowFormat JournalRow
  noticeFormat : RowFormat NoticeRow
  emittedFormat : RowFormat EmittedRow
  spendFormat : RowFormat SpendRow
  arrivalsFormat : RowFormat ArrivalRow
  deadlineFormat : RowFormat DeadlineRow
  cancelFormat : RowFormat CancelRow
  emits : Key → Bool
  maxEmitted : Key → Option Nat
  maxNotices : Key → Option Nat
  maxLength : Key → Option Nat
  maxRunSpend : Option Cost
  runDeadline : Option Time := none
  deadlineFrom : DeadlineFrom := .invocation

/-- What the outside answers during one step. `queue`: the answers of the queue's callbacks;
its `followUp` and `skip` are not read, for the run gives its own (`PipelineState.queueEnv`).
`now`: the queue's clock. `fingerprintOf`, `reads`: what a resume asks (`ResumeEnv`).
`filledAfter`, `filledFile`: what the graph answers of a task that fills in another task's file,
as the journal records its row (`Graph.filled_after`, `Graph.filled_file`); empty for any other
task. `task`: the task `task_of` makes for a task call the graph takes, with the id `uuid4`
makes for it (`Task.id`); a task call takes it only when what the graph decides of it is the
node's (`Task.graphPart`). `written`: how many bytes of the journal row that the step appends
reached the disk: of the row of a result the queue reports in the step, or, as a resume follows
a power loss, of the row the run was appending then. All of them, or fewer: a full disk cuts a
write while the run goes on, and the append raises; a power loss cuts the write under way.
`markerUnread key`: as a resume reads the in-flight markers, whether the marker of `key` does not
read (`unfinished_keys`). `noticesCut`, `emittedCut`: as a resume follows a power loss, the rows
the run was appending to notices logs and to emitted rows logs then, each with its key and how
many bytes of the append reached the disk, one at most of each log; `spendCut`, the row the run
was appending to the spend log then, with how many bytes of the append reached the disk; `arrivalsCut`,
the row the run was appending to the arrivals log then, with how many bytes of it reached the disk.
`arrivalsFail`: the append of the rows of the arrivals log that the step makes fails while the run
goes on (a full disk), so that none of them is a row of the log (`withDriver`).
`attemptId result`: the id of the journal row the run makes of `result` in the step (`uuid4`); the
ids of the rows the run makes do not collide, which a theorem that needs it takes as a hypothesis.
`beginFails key`: of a task of `key` that starts in the step and whose life of emitted rows the
run begins, whether that begin fails (`Run._begin_life`); `beganWritten key`: of a begin that
fails, whether its `began` row reached the file whole before it failed, as when the flush after
the write raises. `placeFails key`: as the task of `key` starts, ends or is deferred in the step,
whether the append of the rows of the notices of flow code the run holds for it fails while the run
goes on (a full disk); the run writes them as one append, so none of them is a row of the log
(`place`). `cancelFails key`: as the run cancels the task of `key` in the step, whether the append of
the cancel's row to the cancels log fails while the run goes on (a full disk); the run then truncates
the log to the length it had, so it gains no line, and tells the queue nothing (`cancelTask`).
`deadlineFails`: as flow code makes a deadline whose time no record holds, whether the append of the
deadline's row fails (a full disk): the run makes no deadline, and flow code's call raises
(`deadline`).
`cutCancelsFail`: as a resume begins, whether the rows it writes of the cut attempts of cancelled
tasks, or the close of their lives, cannot be written (`cutCancels`); the resume then stops with an
error, and no invocation begins (`CutWrites`).
`cancelCause key`: the cause of the cancel the run makes in the step of the task of `key`, flow code's
(`Pending.cancel`) or the driver's of a task no flow call waits for any more (`FlowDriver._cause`), by
the rule of a resume: `redone` when a result that a resume redoes (a deferred, failed or partial result,
the result of a task declared `on_resume="run_again"`, or a cancel of cause `redone`) had reached the
flow call that made it, the flow call whose code called `Pending.cancel` or a flow call that created
the task or waited for it; else `flow`. The description of the driver leaves out what reached a flow
call (`Dispatch/Flow.lean`), so the cause is the outside's answer. -/
structure PipelineEnv where
  queue : QueueEnv
  now : Time
  fingerprintOf : Kind → String → Key → List (String × String) → String
  reads : Task → Bool
  filledAfter : Task → String
  filledFile : Task → String
  task : Task
  written : Nat
  markerUnread : Key → Bool
  noticesCut : List (Key × NoticeRow × Nat) := []
  emittedCut : List (Key × EmittedRow × Nat) := []
  spendCut : Option (SpendRow × Nat) := none
  arrivalsCut : Option (ArrivalRow × Nat) := none
  arrivalsFail : Bool := false
  attemptId : TaskResult → String := fun _ => ""
  beginFails : Key → Bool := fun _ => false
  beganWritten : Key → Bool := fun _ => false
  placeFails : Key → Bool := fun _ => false
  cancelFails : Key → Bool := fun _ => false
  deadlineFails : Bool := false
  cutCancelsFail : Bool := false
  cancelCause : Key → CancelCause := fun _ => .flow

/-- A notice flow code sent the task of `key` in the current invocation, as the run keeps it for
flow code to await (`NoticeHandle`): its id and its text, and `ticket`, its number in the key's
notices log or its refusal; `none` while the run holds it, before the task's life began in the
invocation (`PipelineState.holds`). -/
structure FlowNotice where
  key : Key
  id : NoticeId
  text : String
  ticket : Option NoticeTicket := none
  deriving Repr

/-- The cancels log as the run holds it: the file, `cancels.jsonl` (`log`), and how many rows it held as
the current invocation began (`began`), of which those of cause `flow` are in force in the invocation,
with every row it appended (`Cancels.inForce`, `PipelineState.cancelsOf`). -/
structure CancelsLog where
  log : Log := {}
  began : Nat := 0
  deriving Repr

/-- A run of `Pipeline.run_async`. `queue`, `driver`, `graph`: the queue, the driver and the
graph of the current invocation; the driver is attached to the queue at the run's `attach`, and
before it holds the tasks and the cancels for the queue (`FlowDriverState.attach`). `made`: the task
each task call made in the current invocation, the latest first (`Graph.task_of`), which the driver
gives the queue as the run attaches it (`FlowDriver._outbox`). `notices`, `emitted`: each key's notices log,
`notices/<key>.jsonl`, and emitted rows log (`Log`). `journal`: the journal's log,
`journal.jsonl`, and of a run that resumes from another, the rows of its copy of that run's journal
first (`resumed_from.jsonl`, `resume`). `inflight`: the in-flight markers, `inflight/<key>.json`, each with its key and
how many rows the journal read as its task started (`journal_rows`). The run's own wiring:
`failed`, the results of the current invocation whose journal row could not be written, each
its task's key and the place the task's marker held then, the rows the journal read as the
attempt started; `none` for a task with no marker, such as one the queue cancelled while it was
queued, which did not run;
`polled`, for each key whose life of emitted rows began in the current invocation, how many rows
of that life the queue's poll gave the driver; `unfinished`, the keys whose attempts the end of
the previous invocation cut, as the resume read them (`Run._unfinished`); `replay`, each key's
place in the journal as the current invocation began (`places`), which the driver orders the
results of skipped tasks by; `lastRows`, each key's last journal row as the current invocation
began, which the resume's skip and the result of a skipped task read (`resume_skip`).
`runSpend`: the run spend cap of the current invocation, with what the run spent and the
reservations held. `spend`: the spend log, `spend.jsonl`. `arrivals`: the arrivals log,
`arrivals.jsonl`; `records`, its rows as the current invocation began, which give each new
`Arrivals` its record (`recordOf`); `arrivalsLost`: each `Arrivals` a row of which the run could not
write in the current invocation, by the id of its flow call and its number, with the place of that
row; the run writes no later row of it. `attempted`: of each key, the id of the journal row the run
made of its last attempt in the current invocation, whether or not the append wrote it whole
(`Journal.attempt_of`), the latest first. `notes`: the notices flow code sent in the current
invocation, in the order sent, each as the run keeps it for flow code to await (`FlowNotice`);
flow code's handle of a notice is its place in the list. `noticesRead`: of each key, how many rows of
its notices log the run read in the current invocation, the first ones (`readNotices`). `cancels`: the
cancels log, `cancels.jsonl` (`Runs/Cancels.lean`), with how many rows it held as the current
invocation began (`CancelsLog`); `replays`: the keys whose cancel of cause `flow` the cancels log
recorded as the current invocation began (`cancelReplays`). `stopping`: the run is stopping, from the step that
stops it (`stop`: a signal, `contraagent stop`, or the cut of the run's end) to the end of the
invocation; the run records no cancel while it stops (`cancelTask`), so what its teardown stops is no
cancel. `cancelsAtStop`: the cancels log as the step that stops the run found it (`stop`); no step
decides by it, and it is kept so that a theorem can say that the log stays so while the run stops
(`Reachable.stopped_cancels`). `deadlines`: the deadlines log, `deadlines.jsonl` (`DeadlineRow`); `deadlineRecords`, its
rows as the current invocation began, which give a deadline made again its time (`deadlineOf`).
`carried`: of each key whose life of emitted rows began in the current invocation as a carry
(`beginLife`), the life it carried from and how many rows it carried (`Run._carried`). -/
structure PipelineState where
  queue : QueueState := {}
  driver : FlowDriverState := {}
  graph : GraphState := {}
  made : List Task := []
  notices : List (Key × Log) := []
  emitted : List (Key × Log) := []
  journal : Log := {}
  inflight : List (Key × Nat) := []
  failed : List (Key × Option Nat) := []
  polled : List (Key × Nat) := []
  unfinished : List Key := []
  replay : List (Key × Nat) := []
  lastRows : List JournalRow := []
  runSpend : RunSpend := {}
  spend : Log := {}
  arrivals : Log := {}
  records : List ArrivalRow := []
  arrivalsLost : List (String × Nat × Nat) := []
  attempted : List (Key × String) := []
  notes : List FlowNotice := []
  noticesRead : List (Key × Nat) := []
  cancels : CancelsLog := {}
  stopping : Bool := false
  cancelsAtStop : CancelsLog := {}
  deadlines : Log := {}
  deadlineRecords : List DeadlineRow := []
  replays : List Key := []
  carried : List (Key × Nat × Nat) := []
  deriving Repr

/-- What the graph decides of a task (`GraphNode.task`): its kind, its unit, its key, the tasks
it waits for and its id. The rest is what `task_of` computes from what the graph's
description leaves out, and what the runner gives as the task starts. -/
def Task.graphPart (task : Task) : Task :=
  { kind := task.kind, unit := task.unit, key := task.key, after := task.after, id := task.id }

/-- The number of rows of the current life of an emitted rows log: 0 when no life began. -/
def lifeRows (log : List EmittedRow) : Nat :=
  match Emitted.currentLife log with
  | none => 0
  | some life => (Emitted.rowsOf life log).length

/-- The number of questions of the current life of an emitted rows log: 0 when no life began. -/
def lifeAsks (log : List EmittedRow) : Nat :=
  match Emitted.currentLife log with
  | none => 0
  | some life => (Emitted.asksOf life log).length

/-- Where each question of the current life of an emitted rows log came among the rows of that life
(`Asked.after`, `Emitted.asksAfter`): none when no life began. -/
def lifeAsksAfter (log : List EmittedRow) : List Nat :=
  match Emitted.currentLife log with
  | none => []
  | some life => Emitted.asksAfter life log

/-- The keys a list that grows at its head gained, the oldest first: those of `after` before
the entries of `before`. -/
def newer (before after : List Key) : List Key :=
  (after.take (after.length - before.length)).reverse

/-- The rows a list of rows that grows at its head gained, the oldest first. -/
def newerRows (before after : List ArrivalRow) : List ArrivalRow :=
  (after.take (after.length - before.length)).reverse

/-- Whether the queue's log tells of a task of `key` as started (`start`): in the current invocation,
for a resume begins the queue anew. -/
def startedOf (log : List QueueEvent) (key : Key) : Bool :=
  log.any fun
    | .start task _ _ _ => task.key == key
    | _ => false

/-- The events a call of the queue added to its log, the oldest first: the log holds the
latest event first. -/
def addedEvents (before after : QueueState) : List QueueEvent :=
  (after.log.take (after.log.length - before.log.length)).reverse

/-- The id of the flow call whose code makes a task call (`Graph.add`): `0`, the flow itself,
outside any flow call. -/
def callIdOf (call : Option FlowCallPath) : FlowCallId :=
  (call.map FlowCallPath.id).getD "0"

/-- A log of rows after a change of the rows it holds, a function of the description of those
rows (`Runs/Notices.lean`, `Runs/Emitted.lean`) on the rows a reader reads of it: the rows the
change adds after them are appended (`append_lines`), every byte of them. A change that adds no
row writes nothing. -/
def Log.changeRows {Row : Type} (format : RowFormat Row) (log : Log) (change : List Row → List Row) : Log :=
  let added := ((change (log.rows format)).drop (log.rows format).length).map format.render
  log.append added (log.data added).length

/-- The log of `key` among logs held by key: an empty file for a key with none. -/
def logOf (logs : List (Key × Log)) (key : Key) : Log :=
  (logs.lookup key).getD {}

/-- Logs held by key after a power loss cut the append of a row to each log of `cuts`: of each,
its key, the row, and how many bytes of the append reached the disk (`Log.append`). -/
def cutLogs {Row : Type} (format : RowFormat Row) (logs : List (Key × Log)) (cuts : List (Key × Row × Nat)) :
    List (Key × Log) :=
  cuts.foldl (fun logs cut => (cut.1, (logOf logs cut.1).append [format.render cut.2.1] cut.2.2)
    :: logs.filter (·.1 != cut.1)) logs

/-- The cancels log with the row of a cancel of `key` for `reason`, of `cause`, appended when no row in
force has the key (`Cancels.add`): every byte of it, after the rows the log holds. -/
def CancelsLog.add (c : CancelsLog) (cfg : PipelineConfig) (key : Key) (reason : String) (cause : CancelCause) :
    CancelsLog :=
  { c with log := c.log.changeRows cfg.cancelFormat (Cancels.add c.began key reason cause) }

namespace PipelineState

/-- The notices log of `key`. -/
def noticesLog (s : PipelineState) (key : Key) : Log :=
  logOf s.notices key

/-- The emitted rows log of `key`. -/
def emittedLog (s : PipelineState) (key : Key) : Log :=
  logOf s.emitted key

/-- The rows of the notices log of `key`, as its readers read them (`notices.read`): the
complete lines that parse. -/
def noticesOf (s : PipelineState) (cfg : PipelineConfig) (key : Key) : List NoticeRow :=
  (s.noticesLog key).rows cfg.noticeFormat

/-- The rows of the emitted rows log of `key`, as its readers read them. -/
def emittedOf (s : PipelineState) (cfg : PipelineConfig) (key : Key) : List EmittedRow :=
  (s.emittedLog key).rows cfg.emittedFormat

/-- The run with the notices log of `key` changed by `change`, a function of the notices on its
rows: the rows it adds are appended to the log, every byte of them (`Log.changeRows`). -/
def withNotices (s : PipelineState) (cfg : PipelineConfig) (key : Key) (change : List NoticeRow → List NoticeRow) :
    PipelineState :=
  { s with notices := (key, (s.noticesLog key).changeRows cfg.noticeFormat change) :: s.notices.filter (·.1 != key) }

/-- The run with the emitted rows log of `key` changed by `change`, a function of the emitted
rows on its rows (`Log.changeRows`). -/
def withEmitted (s : PipelineState) (cfg : PipelineConfig) (key : Key) (change : List EmittedRow → List EmittedRow) :
    PipelineState :=
  { s with emitted := (key, (s.emittedLog key).changeRows cfg.emittedFormat change) :: s.emitted.filter (·.1 != key) }

/-- The run with the entry of `key` in `polled` set to `count`. -/
def withPolled (s : PipelineState) (key : Key) (count : Nat) : PipelineState :=
  { s with polled := (key, count) :: s.polled.filter (·.1 != key) }

/-- The run with the in-flight marker of `key` written anew, holding `rows`, how many rows the
journal reads (`_mark_started`): one document for each key, so an older marker of the key is
replaced. The code counts the rows once, after the resume ended the journal's line with no end,
then one more for each row it appends whole, and again after an append that raised, once the
next append ended the line it left (`Journal.count`): the number of rows a read would give then
(`Log.endLine_appends_whole`). -/
def mark (s : PipelineState) (key : Key) (rows : Nat) : PipelineState :=
  { s with inflight := (key, rows) :: s.inflight.filter (·.1 != key) }

/-- The run with the in-flight marker of `key` removed (`_unmark`). -/
def unmark (s : PipelineState) (key : Key) : PipelineState :=
  { s with inflight := s.inflight.filter (·.1 != key) }

/-- Whether the journal row of an attempt of the task of `key` could not be written in the
current invocation (`failed`). -/
def rowFailed (s : PipelineState) (key : Key) : Bool :=
  s.failed.any (·.1 == key)

/-- The run after the end of the task of `key` (`_on_event`'s `end`): its in-flight marker
removed, but for a key the journal row of an attempt of which could not be written in the
current invocation (`rowFailed`), whose marker stays. That attempt left no row after the place
its marker holds, or a row the next append, or the next resume, ends; so the next resume runs
the task again, or judges it by that row. -/
def unmarkEnded (s : PipelineState) (key : Key) : PipelineState :=
  { s with inflight := if s.rowFailed key then s.inflight else s.inflight.filter (·.1 != key) }

/-- The run after the deferral of the task of `key` (`_record_deferral`): its in-flight marker
removed, but for a key whose attempt the end of the previous invocation cut (`unfinished`), or
the journal row of an attempt of which could not be written in the current invocation
(`rowFailed`), whose marker stays, whether the task started in this invocation or not. A marker
its start wrote holds the rows the journal read then, after the place of the marker it replaced,
and no row of the key follows it but the one whose append raised, so the next resume runs the
task again, or judges it by that row. -/
def unmarkDeferred (s : PipelineState) (key : Key) : PipelineState :=
  { s with inflight := if s.unfinished.contains key || s.rowFailed key then s.inflight
      else s.inflight.filter (·.1 != key) }

/-- The results whose journal row could not be written, once the row of a result of the task
of `key` could not be written (`record_attempt`, which catches what the append raises,
`_record_failed`): that result too, with the place the task's marker holds. -/
def failedWith (s : PipelineState) (key : Key) : List (Key × Option Nat) :=
  (key, s.inflight.lookup key) :: s.failed

/-- The life of the emitted rows of `key` that began in the current invocation (`Run._lives`,
which `Journal.life_of` reads): the current life of the key's log, when the key has an entry in
`polled`; `none` when it has none, whatever life the log holds. -/
def lifeOf (s : PipelineState) (cfg : PipelineConfig) (key : Key) : Option Nat :=
  (s.polled.lookup key).bind fun _ => Emitted.currentLife (s.emittedOf cfg key)

/-- Whether the task of `key`, as it runs, has no life of emitted rows to emit into: its kind
emits rows, and no life of them began in the current invocation, for the begin at its start
failed (`Run._unbegun`). Such a task does not start (`NotStarted`). -/
def unbegun (s : PipelineState) (cfg : PipelineConfig) (key : Key) : Bool :=
  cfg.emits key && (s.polled.lookup key).isNone

/-- The run begins the life of the emitted rows of `task` as the task starts, its key unbegun
(`Run._begin_life`): the life its notices log holds then (`Notices.life`, `notices.life_of`). It
appends the rows `beginRows` makes, a carry when `carries` holds and a begin otherwise, and gives the
key an entry in `polled` at 0, so that the poll gives the driver every row of the life from 0, the
carried ones first; of a carry, it notes the life it carried from and how many rows it carried
(`carried`). -/
def beginLife (s : PipelineState) (cfg : PipelineConfig) (task : Task) : PipelineState :=
  let begun := (s.withEmitted cfg task.key
    (beginRows (cfg.maxEmitted task.key) task (Notices.life (s.noticesOf cfg task.key)))).withPolled task.key 0
  { begun with
    carried := if carries task (s.emittedOf cfg task.key) then
        (task.key, (Emitted.currentLife (s.emittedOf cfg task.key)).getD 0, lifeRows (begun.emittedOf cfg task.key))
          :: s.carried
      else s.carried }

/-- How many rows the run carried into the life of the emitted rows of `key` that began in the
current invocation: 0 when it carried none, and when no life of the key began in the invocation. -/
def carriedOf (s : PipelineState) (key : Key) : Nat :=
  match s.polled.lookup key with
  | none => 0
  | some _ => ((s.carried.lookup key).map (·.2)).getD 0

/-- The journal row the run records of the result `result` of an attempt (`record_attempt`): of
the file the task fills in, what the outside answers; and the key's notices log as it is, whose
life the row names. -/
def rowOf (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (result : TaskResult) : JournalRow :=
  recordAttempt result (env.attemptId result) (env.filledAfter result.task) (env.filledFile result.task)
    (s.noticesOf cfg result.task.key)

/-- The run with `row` appended to the journal's log (`Journal.append`), of which `written` bytes
reach the disk: all of them when the append returns, for it flushes the row first. -/
def record (cfg : PipelineConfig) (s : PipelineState) (row : JournalRow) (written : Nat) : PipelineState :=
  { s with journal := s.journal.append [cfg.format.render row] written }

/-- What a resume reads (`resume_skip`): the outside's answers, the keys whose attempts the
end of the previous invocation cut, as the resume read them, the keys whose kind emits rows or asks
questions, and what the emitted rows logs give of their lives. -/
def resumeEnv (s : PipelineState) (cfg : PipelineConfig) (env : PipelineEnv) : ResumeEnv where
  fingerprintOf := env.fingerprintOf
  reads := env.reads
  unfinished := s.unfinished.contains
  emits := cfg.emits
  emittedCount := emittedCounts (s.emittedOf cfg)
  asksAfter := asksAfter (s.emittedOf cfg)

/-- The rows of the cancels log, as a reader reads them. -/
def cancelRows (s : PipelineState) (cfg : PipelineConfig) : List CancelRow :=
  s.cancels.log.rows cfg.cancelFormat

/-- The rows of the cancels log in force in the current invocation (`Cancels.inForce`): those of cause
`flow` it held as the invocation began, and every row the invocation appended. -/
def cancelsOf (s : PipelineState) (cfg : PipelineConfig) : List CancelRow :=
  Cancels.inForce s.cancels.began (s.cancelRows cfg)

/-- The reason of the cancel in force of the task of `key` (`_Wiring.cancel_of`): one the cancels log
records of the current invocation, or of cause `flow` of an earlier one; `none` when it records none. -/
def cancelOf (s : PipelineState) (cfg : PipelineConfig) (key : Key) : Option String :=
  Cancels.reasonOf (s.cancelsOf cfg) key

/-- Whether a resume gives the task of `key` from its record as cancelled (`_Wiring.replays`): the
cancels log recorded its cancel as the invocation began (`replays`), no attempt of the key that the end
of an earlier invocation cut came after its last journal row (`unfinished`), and that row records an
attempt that ended ok or `cancelled`, and, of a kind that emits rows or asks questions, names no life
or one whose count the key's emitted rows log gives. (The code replays too a cancel whose row names a
life the log never began, of a task cancelled before it started; this description runs such a task
again, for a skip it accepts stays accepted as the logs grow, which a life not begun yet does not.) The queue skips its task, as it skips
a task that finished before (`queueEnv`), so the task does not start, no row is journaled, and the
driver gets the result a resume gives a task it skips (`skippedResult`): the rows of the life the row
names, in their order, and then, with the reason the log records (`withCancel`), the cancel. -/
def cancelReplays (s : PipelineState) (cfg : PipelineConfig) (key : Key) : Bool :=
  s.replays.contains key && !s.unfinished.contains key
    && (s.lastRows.find? (·.key == key)).any fun row =>
      (row.ok || row.stop == Stop.cancelled)
        && (!cfg.emits key || row.life.all fun life => (Emitted.countOf life (s.emittedOf cfg key)).isSome)

/-- The queue's callbacks in a call of the queue: the outside's answers, a `follow_up` that
queues nothing, the resume's `skip` over each key's last journal row as the invocation began, and of
each key a resume gives from its record as cancelled (`cancelReplays`), and a `deferral` that defers
every task with the cause `run_spend` once the run spent its run spend cap, before it asks the
runner's own. -/
def queueEnv (s : PipelineState) (cfg : PipelineConfig) (env : PipelineEnv) : QueueEnv :=
  { env.queue with
    followUp := fun _ => []
    skip := fun task => s.cancelReplays cfg task.key || (resumeSkip (s.resumeEnv cfg env) s.lastRows {} task).2
    deferral := fun task =>
      if s.runSpend.spentOut then some { cause := runSpendCause } else env.queue.deferral task }

/-- The result the driver keeps of a task that finished (`FlowDriver.follow_up`): of a task a
resume skipped, the result the resume gives (`skippedResult`); of any other, its key and its
stop, with the rows of the current life of its emitted rows and where each of its questions came
among them when that life began in the current invocation, and none when it did not. -/
def resultOf (s : PipelineState) (cfg : PipelineConfig) (env : PipelineEnv) (result : TaskResult) : FlowResult :=
  if result.stop == Stop.skipped then skippedResult (s.resumeEnv cfg env) s.lastRows result.task
  else
    { key := result.task.key, stop := result.stop,
      emitted := if (s.polled.lookup result.task.key).isSome then lifeRows (s.emittedOf cfg result.task.key) else 0
      asks := if (s.polled.lookup result.task.key).isSome then lifeAsksAfter (s.emittedOf cfg result.task.key) else [] }

/-- The result the driver keeps of a task that finished, as the run gives it (`_Wiring.follow_up`):
of a key whose cancel the cancels log records, the cancel, `result` with the reason the log records,
whatever the queue reported; of any other key, `result`. -/
def withCancel (s : PipelineState) (cfg : PipelineConfig) (result : FlowResult) : FlowResult :=
  match s.cancelOf cfg result.key with
  | some reason => { result with reason := some reason }
  | none => result

/-- Whether the driver holds a result of the task of `key`, kept or given to the flow code
(`FlowDriver.results`, `replayed`, `done`): the task of the key finished, and its result came. -/
def resultHeld (s : PipelineState) (key : Key) : Bool :=
  (s.driver.results ++ s.driver.replayed.map (·.2.2) ++ s.driver.done).any (·.key == key)

/-- Whether the queue's log tells of the task of `key` as finished with stop `skipped`: a resume
skipped it in the current invocation. -/
def skippedKey (s : PipelineState) (key : Key) : Bool :=
  s.queue.log.any fun
    | .finished result => result.task.key == key && result.stop == Stop.skipped
    | _ => false

/-- Whether the queue's log tells of the end of a task of `key` in the current invocation: an
`ended` or a `deferred` event of the key. -/
def endedKey (s : PipelineState) (key : Key) : Bool :=
  s.queue.log.any fun
    | .ended result _ => result.task.key == key
    | .deferred task _ => task.key == key
    | _ => false

/-- Whether the run holds a notice of flow code to the task of `key` rather than write it
(`_Wiring.holds`): the task has not ended, and its life in the current invocation has not begun,
for the queue's log tells of no start of a task of the key, or the run holds a notice of the key
still, whose append as the task started failed (`PipelineEnv.placeFails`): so the run writes the
notices of a key in the order flow code sent them. -/
def holds (s : PipelineState) (key : Key) : Bool :=
  !s.endedKey key && (!startedOf s.queue.log key || s.notes.any fun note => note.key == key && note.ticket.isNone)

/-- The life of the notices log of `key` in which the id of a notice of flow code takes effect
(`_Wiring.notice_life`): of a task a resume skipped, the life its last journal row as the
invocation began names (`JournalRow.life`), whose result flow code gets, `none` for a row
that names none; of any other task, the current life of its log. A task a resume skipped ended
its log's current life as the queue reported its end, and no later life of the log begins in the
invocation, for a key is queued once in it; but should one begin, the id takes effect in it, the
life a notice sent now is sent in, so that a life holds one notice of each id
(`Notices.Reachable.notify`). -/
def noticeLife (s : PipelineState) (cfg : PipelineConfig) (key : Key) : Option Nat :=
  if s.skippedKey key && Notices.closed (s.noticesOf cfg key) then (s.lastRows.find? (·.key == key)).bind (·.life)
  else some (Notices.life (s.noticesOf cfg key))

/-- How many rows of the notices log of `key` the run read in the current invocation. -/
def readOf (s : PipelineState) (key : Key) : Nat :=
  (s.noticesRead.lookup key).getD 0

/-- The rows of the notices log of `key` that the run read: the first `readOf` rows of the log. -/
def knownOf (s : PipelineState) (cfg : PipelineConfig) (key : Key) : List NoticeRow :=
  (s.noticesOf cfg key).take (s.readOf key)

/-- The outcome of the notice flow code sent as the `i`-th of the invocation, as the run knows it
(`NoticeHandle.outcome`): the outcome of its ticket in the rows of its key's notices log that the run
read (`Notices.outcome`, `knownOf`); `none` while the run holds the notice, and while those rows
decide no outcome. A row that hands the notice, which a hook of the task appends in another process,
is one the run knows once it reads it. Flow code reads this outcome. -/
def knownOutcome (s : PipelineState) (cfg : PipelineConfig) (i : Nat) : Option NoticeOutcome :=
  match s.notes[i]? with
  | some note => note.ticket.bind (Notices.outcome (s.knownOf cfg note.key))
  | none => none

/-- The handles of the notices whose outcome the run knows. -/
def knownHandles (s : PipelineState) (cfg : PipelineConfig) : List Nat :=
  (List.range s.notes.length).filter fun i => (s.knownOutcome cfg i).isSome

/-- The notices flow code sent the task of `key` in the invocation, in the order sent. -/
def notesTo (s : PipelineState) (key : Key) : List FlowNotice :=
  s.notes.filter (·.key == key)

/-- The place of the notice of handle `i` among the notices flow code sent its task in the
invocation, from 0 (`NoticeHandle.place`): how many of those it sent before. An `Arrivals` names
the notice's outcome by its task's key and this place (`outcomeItem`). -/
def noticePlace (s : PipelineState) (i : Nat) : Nat :=
  match s.notes[i]? with
  | some note => (s.notes.take i).countP (·.key == note.key)
  | none => 0

/-- The outcomes the run knows, each by the key of its notice's task and the notice's place among
those flow code sent the task (`noticePlace`), in the order of their handles. -/
def knownOutcomes (s : PipelineState) (cfg : PipelineConfig) : List (Key × Nat) :=
  (s.knownHandles cfg).filterMap fun i => s.notes[i]?.map fun note => (note.key, s.noticePlace i)

/-- The run reads the notices log of `key` to its end (`_Wiring.read_notices`), and tells the driver
of each notice whose outcome it knows then (`FlowDriver._decided`), which ends every wait for those
outcomes and gives the flow code each of them it did not give, as the item of an `Arrivals` that has
it as a source (`knownOutcomes`). The run reads it as it writes the notices it holds (`place`), as it
sends a notice of flow code (`notify`), as it closes the log of a running task it cancels
(`tellCancel`), and as the queue's poll reads it. -/
def readNotices (s : PipelineState) (cfg : PipelineConfig) (key : Key) : PipelineState :=
  let read := { s with noticesRead := (key, (s.noticesOf cfg key).length) :: s.noticesRead.filter (·.1 != key) }
  { read with driver := read.driver.decided (read.knownHandles cfg) (read.knownOutcomes cfg) }

/-- Write each notice of `notes` to the task of `key` that the run holds into the notices log
`log`, in the order flow code sent them, as `Notices.notify` writes a notice whose id takes effect
in life `life`, under the caps `maxNotices` and `maxLength`, and give it its ticket: the log after
the writes, and the notes. -/
def placeAll (life : Option Nat) (key : Key) (maxNotices maxLength : Option Nat) :
    List NoticeRow → List FlowNotice → List NoticeRow × List FlowNotice
  | log, [] => (log, [])
  | log, note :: rest =>
    if note.key == key && note.ticket.isNone then
      let written := Notices.notify life note.id note.text maxNotices maxLength log
      let after := placeAll life key maxNotices maxLength written.1 rest
      (after.1, { note with ticket := some written.2 } :: after.2)
    else
      let after := placeAll life key maxNotices maxLength log rest
      (after.1, note :: after.2)

/-- Give each notice of `notes` to the task of `key` that the run holds the ticket `Notices.notify`
gives it, with its id taking effect in life `life`, under the caps `maxNotices` and `maxLength`, and
append nothing (`_Wiring._decided`, `notices.decide`): in the order flow code sent them, each against
the notices log `log` with the rows that the notices before it would have appended. -/
def decideAll (life : Option Nat) (key : Key) (maxNotices maxLength : Option Nat) :
    List NoticeRow → List FlowNotice → List FlowNotice
  | _, [] => []
  | log, note :: rest =>
    if note.key == key && note.ticket.isNone then
      let decided := Notices.notify life note.id note.text maxNotices maxLength log
      { note with ticket := some decided.2 } :: decideAll life key maxNotices maxLength decided.1 rest
    else note :: decideAll life key maxNotices maxLength log rest

/-- The run writes the notices it holds for the task of `key` into the key's notices log
(`_Wiring.place`, `placeAll`), as one append: as the task's life begins in the invocation, at the
queue's `start` event, and as the task ends with no life in the invocation, at its `ended` or
`deferred` event, after the run ended the log's current life, so that each is refused `ended` or,
of a task a resume skipped, gives the notice of its id that the life of the task's record holds.
When the append fails (`fails`, `PipelineEnv.placeFails`), the log gains no row. While its current
life goes on, as at a start, the run holds the notices still, and every later notice of the key
(`holds`): it writes them at the task's next start, as the queue retries it, or after its end. Once
the life ended, as at an end, nothing can reach a session of it, so the run decides each in memory as
the append would have (`decideAll`, `place_failed_decides`), in the order sent, each against the log
and the rows the ones before it would have appended: refused, its refusal a row the log lacks, or the
ticket of the notice of its id in the life the id takes effect in. Then the run reads
the key's log to its end and tells the driver of the outcomes it knows (`readNotices`): so a wait for
the outcome of a notice that a start refused, or of any notice of a task that ended, ends in this
step. -/
def place (cfg : PipelineConfig) (s : PipelineState) (key : Key) (fails : Bool := false) : PipelineState :=
  PipelineState.readNotices { s with
    notices := if fails then s.notices
      else (s.withNotices cfg key fun log =>
        (placeAll (s.noticeLife cfg key) key (cfg.maxNotices key) (cfg.maxLength key) log s.notes).1).notices
    notes :=
      if fails then
        if Notices.closed (s.noticesOf cfg key) then
          decideAll (s.noticeLife cfg key) key (cfg.maxNotices key) (cfg.maxLength key) (s.noticesOf cfg key) s.notes
        else s.notes
      else (placeAll (s.noticeLife cfg key) key (cfg.maxNotices key) (cfg.maxLength key) (s.noticesOf cfg key) s.notes).2 }
    cfg key

/-- The run ends the current life of the emitted rows of `key` (`Emitted.finish`), when that
life began in the current invocation. -/
def finishLife (s : PipelineState) (cfg : PipelineConfig) (key : Key) : PipelineState :=
  s.withEmitted cfg key fun log => if (s.polled.lookup key).isSome then Emitted.finish log else log

/-- The task's life whose questions the driver gives (`_Wiring.question_life`): the life of its
emitted rows that began in the current invocation (`lifeOf`); else, of a task a resume skipped, the
life its last journal row as the invocation began names (`lastRows`); else 0. An answer names its
question by this life and its number. -/
def questionLife (s : PipelineState) (cfg : PipelineConfig) (key : Key) : Nat :=
  match s.lifeOf cfg key with
  | some life => life
  | none => ((s.lastRows.find? (·.key == key)).bind (·.life)).getD 0

/-- The run tells the queue of an answer to question `number` of the task of `key`, once the
task's notices log holds one (`WorkQueue.answered`): a queued task of the key that waits for it
no longer waits (`wake`). -/
def wakeAnswered (s : PipelineState) (cfg : PipelineConfig) (key : Key) (number : Nat) : PipelineState :=
  if (Notices.answerOf (s.questionLife cfg key) number (s.noticesOf cfg key)).isSome then
    { s with queue := wake s.queue key number }
  else s

/-- What the run does with one event of the queue, inside the queue's call. `queued`: a new
life of the task's notices (`Notices.reopen`). `start` of a task whose kind emits rows and whose
key has no entry in `polled` (`unbegun`): a new life of its emitted rows, begun as a carry of the
log's current life when `carries` holds (`beginLife`), of which the poll gave the driver no row, the task's marker (`mark`), and the notices of flow code the run holds for the
task, written in the life that began (`place`); or, when the outside answers that the begin
fails (`PipelineEnv.beginFails`), no entry in `polled` and no marker, and the `began` row when
it reached the file whole, the first row a carry appends too, (`PipelineEnv.beganWritten`): the task does not start (`NotStarted`), and
the run writes the notices it holds for the task all the same, for the life of its notices began
as it was queued. `start` of any other task: its marker and the notices the run holds for it. `asked`: the task waits, queued, for the answer to its
question, its marker, its notices and its life of emitted rows kept; when the notices log already
holds the answer, which flow code may have sent while the run of the task ended, the run wakes it at
once (`wakeAnswered`). `continued`: nothing, for its marker stays. At a `start`, an `ended` and a
`deferred` event the append of the notices the run holds may fail (`PipelineEnv.placeFails`,
`place`). `result`: the journal row of the
attempt, appended as the queue ends the attempt (`on_result`, `Run._journal_queue_result`), of which
`env.written` bytes reach the disk; an append cut short raises, and the run notes the attempt
(`failedWith`). `ended`, `deferred`: its emitted rows end (`finishLife`), then its notices
(`Notices.close`), its marker is removed, and the notices of flow code the run holds for the task
are written after the end of the life (`place`); but the end leaves the marker of a key the row of
an attempt of which could not be written (`unmarkEnded`), and a deferral that of such a key and
that of a key whose attempt the end of the previous invocation cut (`unmarkDeferred`), so that
the next resume runs it again too. `finished`: the driver keeps its result (`follow_up`). -/
def handle (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) : QueueEvent → PipelineState
  | .queued task => s.withNotices cfg task.key Notices.reopen
  | .start task _ _ _ =>
    if s.unbegun cfg task.key && env.beginFails task.key then
      (if env.beganWritten task.key then
        s.withEmitted cfg task.key (Emitted.begin task.fingerprint (Notices.life (s.noticesOf cfg task.key)))
      else s).place cfg task.key (env.placeFails task.key)
    else ((if s.unbegun cfg task.key then s.beginLife cfg task
    else s).mark task.key (journalRows cfg.format s.journal).length).place cfg task.key (env.placeFails task.key)
  | .result result _ =>
    let row := s.rowOf cfg env result
    { s.record cfg row env.written with
      failed := if (s.journal.data [cfg.format.render row]).length ≤ env.written then s.failed
        else s.failedWith result.task.key
      attempted := (result.task.key, row.attemptId) :: s.attempted }
  | .ended result _ =>
    ((((s.finishLife cfg result.task.key).withNotices cfg result.task.key Notices.close)).unmarkEnded
      result.task.key).place cfg result.task.key (env.placeFails result.task.key)
  | .deferred task _ =>
    (((s.finishLife cfg task.key).withNotices cfg task.key Notices.close).unmarkDeferred task.key).place cfg task.key
      (env.placeFails task.key)
  | .finished result =>
    { s with driver := FlowDriverState.followUp s.replay s.driver (s.withCancel cfg (s.resultOf cfg env result)) }
  | .asked task number => s.wakeAnswered cfg task.key number
  | _ => s

/-- The run with the queue `queue`, the result of a call of the queue, once it handled the
events the call added, the oldest first. -/
def withQueue (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (queue : QueueState) : PipelineState :=
  (addedEvents s.queue queue).foldl (handle cfg env) { s with queue := queue }

/-- Whether a cancel of `key` marks a task that runs: no task of the key is queued, and one
runs. -/
def cancelsRunning (s : PipelineState) (key : Key) : Bool :=
  (s.queue.queued.find? (·.task.key == key)).isNone && s.queue.running.any (·.task.key == key)

/-- The run tells the queue to cancel the task of `key` (`queue.cancel`). A cancel of a task
that runs closes its notices (the runner's cancel), and the run reads the key's log to its end and
tells the driver of the outcomes it knows (`readNotices`). Before the run attaches the driver, the
queue holds no task, so nothing changes: the attach cancels the task of each key whose cancel the
cancels log records as it gives the queue the task (`drive`). -/
def tellCancel (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) : PipelineState :=
  let marked := s.cancelsRunning key
  let s := s.withQueue cfg env (cancel (s.queueEnv cfg env) s.queue key).1
  if marked then (s.withNotices cfg key Notices.close).readNotices cfg key else s

/-- Whether the queue skips the task of `key` as the run attaches the driver (`_Wiring.late`, `skips`):
the driver is not attached yet, and the queue's skip (`queueEnv`) accepts the task the task call made
of the key, whose fingerprint is complete before it starts (`addCore`), so the driver holds its result
from the attach on. -/
def skipsAtAttach (s : PipelineState) (cfg : PipelineConfig) (env : PipelineEnv) (key : Key) : Bool :=
  !s.driver.attached && (s.made.find? (·.key == key)).any fun task =>
    !task.fingerprintAtStart && (s.queueEnv cfg env).skip task

/-- Whether a cancel of the task of `key` comes late (`_Wiring.late`): the driver holds the task's
result, or will as the run attaches it (`skipsAtAttach`). -/
def late (s : PipelineState) (cfg : PipelineConfig) (env : PipelineEnv) (key : Key) : Bool :=
  s.resultHeld key || s.skipsAtAttach cfg env key

/-- What a cancel of a task gives the code that asked for it (`Pending.cancel`): `recorded`, the cancel
holds, its row in the cancels log, appended now or before (`True`); `late`, the log holds no row of the
key and the driver holds the task's result, or will as the run attaches it (`skipsAtAttach`), which the
cancel leaves as it is, and no row is appended (`False`); `stopping`, the run is
stopping, and no row is appended and nothing cancelled (`False`); `failed`, the row could not be written,
nothing is cancelled, and the call raises. -/
inductive CancelReply where
  | recorded
  | late
  | stopping
  | failed
  deriving DecidableEq, Repr

/-- The run cancels the task of `key` for `reason` (`_Wiring.cancel`), its row first. When the cancels
log has a row of the key, the cancel holds already: the run tells the queue, appends nothing, and answers
`recorded`, whatever else holds, so a cancel of a key the log records answers the same in every
invocation (`cancelTask_reply`). Else, when the driver holds the task's result, or will as the run
attaches it (`skipsAtAttach`), the cancel is late: nothing changes. While the run is stopping (`stopping`), it appends no row and tells the queue nothing. Else it appends the cancel's row
to the cancels log, every byte of it, and then tells the queue (`tellCancel`); when the append fails
(`PipelineEnv.cancelFails`), the run truncates the log to the length it had and tells the queue nothing:
the run is as it was, and the code that asked for the cancel gets an error. -/
def cancelTask (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) (reason : String)
    (cause : CancelCause := .flow) : PipelineState × CancelReply :=
  if (s.cancelOf cfg key).isSome then (s.tellCancel cfg env key, .recorded)
  else if s.late cfg env key then (s, .late)
  else if s.stopping then (s, .stopping)
  else if env.cancelFails key then (s, .failed)
  else
    ({ s with cancels := s.cancels.add cfg key reason cause }.tellCancel cfg env key, .recorded)

/-- The driver cancels the task of `key` on the queue (`queue.cancel`): a `Task.cancelUnawaited` task that no
flow call waits for any more, which the run cancels for the reason `unawaited`, of the cause the outside
answers (`PipelineEnv.cancelCause`), its row first (`cancelTask`). -/
def cancelOne (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) : PipelineState :=
  (s.cancelTask cfg env key unawaitedReason (env.cancelCause key)).1

/-- The rows of the arrivals log that a call of the driver took it to `driver` to record: the items
`Arrivals` gave that the driver took to record (`arrivalRows`), but those of an `Arrivals` a row of
which the run could not write in the current invocation (`arrivalsLost`). -/
def freshRows (s : PipelineState) (driver : FlowDriverState) : List ArrivalRow :=
  (newerRows s.driver.arrivalRows driver.arrivalRows).filter fun row =>
    !s.arrivalsLost.any fun lost => lost.1 == row.call && lost.2.1 == row.arrivals

/-- The run holds the driver `driver`, the result of a call of the driver: the rows it took to
record (`freshRows`) are appended to the arrivals log, every byte of them, before the item reaches
the flow code; or, when the outside answers that the append fails while the run goes on
(`PipelineEnv.arrivalsFail`, a full disk), none of them is, and the run writes no later row of
their `Arrivals` in the invocation (`arrivalsLost`, with the place of the row it lost). The row of
each deadline the driver took to record (`FlowDriverState.deadlineRows`) is appended to the deadlines
log, every byte of it, before the deadline exists (`deadline` decides whether it may). -/
abbrev withDriver (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (driver : FlowDriverState) :
    PipelineState :=
  { s with
    driver := driver
    deadlines := s.deadlines.changeRows cfg.deadlineFormat fun rows =>
      rows ++ (driver.deadlineRows.take (driver.deadlineRows.length - s.driver.deadlineRows.length)).reverse
    arrivals := if env.arrivalsFail then s.arrivals
      else s.arrivals.changeRows cfg.arrivalsFormat fun rows => rows ++ s.freshRows driver
    arrivalsLost := if env.arrivalsFail then
        s.arrivalsLost ++ (s.freshRows driver).map fun row => (row.call, row.arrivals, row.place)
      else s.arrivalsLost }

/-- A call of the driver took it to `driver`, given the tasks `made` that its step made: the run
records the items the driver took to record (`withDriver`), then the queue is extended with the
task of `made` of each key the driver added to `sent`, then each key it added to `sent` whose cancel
the cancels log records is cancelled on the queue, then each key it added to `cancels`, its row
first (`cancelOne`), and then each key it holds for the queue before the attach (`toCancel`), its row
now, for the queue is told as the run attaches it (`FlowDriver._tell_cancel`): a task whose cancel an
earlier invocation recorded is cancelled on the queue in the step that gives it to the queue, before
any pass may start it, and the driver gets the recorded cancel as its result. Only a task call makes a
task, and the attach gives the queue the tasks the task calls made before it (`attach`). -/
def drive (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (driver : FlowDriverState)
    (made : List Task := []) : PipelineState :=
  let sent := newer s.driver.sent driver.sent
  let cancels := sent.filter (fun key => (s.cancelOf cfg key).isSome) ++ newer s.driver.cancels driver.cancels
    ++ driver.toCancel.drop s.driver.toCancel.length
  let s := s.withDriver cfg env driver
  let s := s.withQueue cfg env (extend (s.queueEnv cfg env) s.queue (made.filter fun task => sent.contains task.key))
  cancels.foldl (cancelOne cfg env) s

/-- A time no later than `within`, when there is one: the deadline of a box in another box. -/
def capped (within : Option Time) (time : Time) : Time :=
  match within with
  | some bound => min time bound
  | none => time

/-- Flow code in the flow call `call` enters a time box of `seconds` (`async with
contraagent.time_box(seconds)`), as the clock reads `env.now`, in a box whose deadline is `within`
(the run's deadline at the top level; `none` in no box with one): the next box of the flow call. When
the rows of the deadlines read as the invocation began hold its time (`deadlineOf`), its deadline is
that time, and the run writes nothing. Else it is `seconds` after `env.now`, and the run appends its
row before the box exists (`withDriver`); when the append fails (`PipelineEnv.deadlineFails`, a full
disk), nothing changes: no box is made, and flow code's block raises. Either way the deadline is no
later than `within` (`capped`). With no seconds (`none`, `contraagent.time_box()` at the top level),
the box is the run's: its deadline is the run's deadline in the invocation (`runDeadline`), whatever
the rows hold, and the run writes nothing; in a run with no deadline nothing changes, and
flow code's call raises. Outside any flow call nothing changes. -/
def deadline (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (call : FlowCallPath)
    (seconds : Option Duration) (within : Option Time) : PipelineState :=
  match s.driver.callOf call with
  | none => s
  | some found =>
    match seconds with
    | none =>
      match cfg.runDeadline with
      | some time => s.drive cfg env (s.driver.deadline call time false).1
      | none => s
    | some seconds =>
    match deadlineOf s.deadlineRecords call.id found.deadlines with
    | some time => s.drive cfg env (s.driver.deadline call (capped within time) false).1
    | none =>
      if env.deadlineFails then s
      else s.drive cfg env (s.driver.deadline call (capped within (env.now + seconds)) true).1

/-- What the graph does with a task call of flow code in the flow call `call` (`Graph.add`):
the graph after it, and the task it holds for the call or why it refuses it. `asked`: the key of its
call options; `params`: what the call gives that the description leaves out (`GraphNode.params`). -/
def graphCall (s : PipelineState) (call : Option FlowCallPath) (decl : Declaration) (unit : String)
    (asked : Option Key) (after : List Key) (params : String) : GraphState × Except GraphRefusal GraphNode :=
  addCall s.graph decl unit asked after (callIdOf call) params

/-- The task a task call of flow code creates: the task the graph takes the call with, when the graph
did not hold its key; none when the graph refuses the call, or gives a task it holds, by the key of the
call's options (`addCall_ok`). -/
def createdBy (s : PipelineState) (call : Option FlowCallPath) (decl : Declaration) (unit : String)
    (asked : Option Key) (after : List Key) (params : String) : Option GraphNode :=
  match (s.graphCall call decl unit asked after params).2 with
  | .ok node => if s.graph.nodes.any (·.key == node.key) then none else some node
  | .error _ => none

/-- A task call of flow code creates the task `node`: the graph takes the call with a task of a key
it did not hold. -/
def Creates (s : PipelineState) (call : Option FlowCallPath) (decl : Declaration) (unit : String)
    (asked : Option Key) (after : List Key) (params : String) (node : GraphNode) : Prop :=
  (s.graphCall call decl unit asked after params).2 = .ok node ∧ node.key ∉ s.graph.nodes.map (·.key)

/-- Flow code calls a task in the flow call `call` (`Graph.add`): the graph takes the call;
when it creates a task for it, the run keeps the task `task_of` makes (`env.task`, `made`), the driver
adds the task's key (`FlowDriver.add`), `cancelUnawaited` as the task is, and the queue is given the task,
when the driver queues it: at once once the run attached the driver, else as it attaches it
(`attach`). A call that gives a task the graph holds, by the key of its call options, changes
nothing: flow code gets the task's `Pending` again. A refused call changes nothing else: the code
raises at the call. -/
def taskCall (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (call : Option FlowCallPath)
    (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key) (params : String) : PipelineState :=
  let graphed := { s with graph := (s.graphCall call decl unit asked after params).1 }
  match s.createdBy call decl unit asked after params with
  | none => graphed
  | some node =>
    { graphed with made := env.task :: s.made }.drive cfg env (s.driver.add call node.key env.task.cancelUnawaited)
      [env.task]

/-- The run attaches the driver to the queue (`_Wiring.attach`, `FlowDriver.attach`), once, after the
flow code's first steps and before the queue's first pass: the driver gives the queue the tasks the
task calls made before it, in the order they made them (`made`), and the run follows the call as it
follows any (`drive`). So the queue reports each task's `queued`, and of a task a resume skips its
end and its result, in this step; the notices of flow code the run held for such a task are decided
here, in the order sent (`place`); and each task whose cancel the cancels log records, and each
cancel the driver held, is cancelled on the queue. -/
def attach (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) : PipelineState :=
  s.drive cfg env s.driver.attach s.made.reverse

/-- Whether the next question of the task of `key` the driver did not take is due, once the poll
gave it `count` rows (`_feed`): the current life of its emitted rows holds it, and no more rows came
before it than `count`. -/
def askDue (s : PipelineState) (cfg : PipelineConfig) (key : Key) (count : Nat) : Bool :=
  match (lifeAsksAfter (s.emittedOf cfg key))[s.driver.asksTakenOf key]? with
  | some after => decide (after ≤ count)
  | none => false

/-- The queue's poll finds the rows of the task of `key` (`_feed`): when the life of its emitted
rows began in the current invocation and holds a row the poll did not give the driver, and no
question is due before it (`askDue`), the driver gets it (`FlowDriver._emitted`). So the driver
takes the rows and the questions of a life in the order of the log. -/
def poll (s : PipelineState) (cfg : PipelineConfig) (key : Key) : PipelineState :=
  match s.polled.lookup key with
  | none => s
  | some count =>
    if count < lifeRows (s.emittedOf cfg key) && !s.askDue cfg key count then
      { s.withPolled key (count + 1) with driver := s.driver.emitted key }
    else s

/-- Whether question `number` of the task of `key` is one an answer reaches (`_Wiring.live`): of
the life of its emitted rows that began in the current invocation, which goes on and holds the
question. An answer to any other is refused and recorded, as of a life that ended: of a task a
resume skipped, whose life an earlier invocation began, or of a task that ended. -/
def questionLive (s : PipelineState) (cfg : PipelineConfig) (key : Key) (number : Nat) : Bool :=
  match s.lifeOf cfg key with
  | none => false
  | some life =>
    !Emitted.complete life (s.emittedOf cfg key) && decide (number < (Emitted.asksOf life (s.emittedOf cfg key)).length)

/-- The run sends the answer `text` to question `number` of the task of `key` to the task's
notices log (`Notices.sendAnswer`), naming the question by its life (`questionLife`) and its
number: to the life that asked, when it is one an answer reaches (`questionLive`); refused and
recorded otherwise. In the same step it wakes the task that waits for that answer
(`wakeAnswered`). -/
def sendAnswer (s : PipelineState) (cfg : PipelineConfig) (key : Key) (number : Nat) (text : String) : PipelineState :=
  (s.withNotices cfg key fun log =>
    (Notices.sendAnswer (s.questionLife cfg key) number text (!s.questionLive cfg key number) log).1).wakeAnswered
      cfg key number

/-- The queue's poll finds a question of the task of `key` (`poll_ask`): when the life of its
emitted rows began in the current invocation and the first question of it the driver did not take
is due (`askDue`), the driver takes it (`FlowDriver._asked`); when no flow call reads the task's
questions, the run answers it at once with no value (`Notices.noReader`). `written`: whether the
append of that answer returned. When it failed (a full disk), the log gains nothing, so the
question has no answer: its task waits for it, and the run's close answers it (`closeAsked`). -/
def pollAsk (s : PipelineState) (cfg : PipelineConfig) (key : Key) (written : Bool) : PipelineState :=
  match s.polled.lookup key with
  | none => s
  | some count =>
    if s.askDue cfg key count then
      if (s.driver.asked key).2 && written then
        { s with driver := (s.driver.asked key).1 }.sendAnswer cfg key (s.driver.asksTakenOf key) Notices.noReader
      else { s with driver := (s.driver.asked key).1 }
    else s

/-- Flow code answers question `number` of the task of `key` with `text` (`Ask.answer`,
`_Wiring.answer`): the driver takes the answer once (`FlowDriver.answer`), and the run sends it
(`sendAnswer`). An answer the driver refuses raises and changes nothing. -/
def answer (s : PipelineState) (cfg : PipelineConfig) (key : Key) (number : Nat) (text : String) : PipelineState :=
  if (s.driver.answer key number).2 then
    { s with driver := (s.driver.answer key number).1 }.sendAnswer cfg key number text
  else s

/-- Flow code answers a question, and the run cannot send the answer (`_Wiring.answer` raises): the
append to the task's notices log failed (a full disk), or the value is not an instance of the
kind's model of an answer. The run appends the answer before the driver notes the question
answered (`FlowDriver._answer_question`), so the driver notes nothing and the log gains no row:
nothing changes, and `Ask.answer` raises to flow code, which may answer again. -/
def answerFailed (s : PipelineState) : PipelineState := s

/-- Whether the poll gave the driver every row and every question of each task that runs or whose
attempt goes on (`goesOn`): no row and no question of such a task is still to reach the driver. -/
def polledAll (s : PipelineState) (cfg : PipelineConfig) : Bool :=
  (s.queue.running ++ s.queue.queued.filter (·.question.isSome)).all fun e =>
    match s.polled.lookup e.task.key with
    | none => true
    | some count =>
      decide (count = lifeRows (s.emittedOf cfg e.task.key))
        && decide (lifeAsks (s.emittedOf cfg e.task.key) ≤ s.driver.asksTakenOf e.task.key)

/-- The questions the queued tasks wait for, by key and number, in the order of the queue. -/
def awaited (q : QueueState) : List (Key × Nat) :=
  q.queued.filterMap fun e => if e.waits then e.question.map (e.task.key, ·) else none

/-- Whether the run closes the questions the queued tasks wait for, at `now`, with the outside's
answers `env` (`_close_asked`): the flow is quiescent and only a task may answer a flow call
(`FlowDriverState.waitsForTasks`), no task runs, no retry is waited for, every queued task waits
for an answer, or for a task it comes after, or is kept from beginning an attempt only by what the
tasks whose attempt goes on hold (`heldByWaiting`), or by the starvation guard for such a task
(`guardedByWaiting`), and one waits for an answer (`waitsForAnswers`), and the poll gave the driver every row and every
question of each task that runs or waits (`polledAll`). -/
def closes (s : PipelineState) (cfg : PipelineConfig) (env : PipelineEnv) (ready : Bool) (now : Time) : Bool :=
  s.driver.waitsForTasks ready && s.queue.running.isEmpty && (nextRetry now s.queue).isNone
    && waitsForAnswers cfg.queue (s.queueEnv cfg env) now s.queue && s.polledAll cfg

/-- The run answers question `q.2` of the task of `q.1` with no value (`_close_one`): the driver notes
it answered, as an answer of flow code (`FlowDriver.answer`), and the run sends the answer
(`sendAnswer`, `Notices.noAnswer`), which wakes the task. When its append fails (`q.1 ∈ lost`, a
full disk), nothing changes: the task still waits, and a later close answers it. -/
def closeOne (cfg : PipelineConfig) (lost : List Key) (s : PipelineState) (q : Key × Nat) : PipelineState :=
  if lost.contains q.1 then s
  else { s with driver := (s.driver.answer q.1 q.2).1 }.sendAnswer cfg q.1 q.2 Notices.noAnswer

/-- The run's close of the questions nothing else will answer (`_close_asked`): when it closes
(`closes`), each question a queued task waits for gets an answer with no value, in the order of the
queue (`closeOne`). `lost`: the keys whose answer's append failed. -/
def closeAsked (s : PipelineState) (cfg : PipelineConfig) (env : PipelineEnv) (ready : Bool) (now : Time)
    (lost : List Key) : PipelineState :=
  if s.closes cfg env ready now then (awaited s.queue).foldl (closeOne cfg lost) s else s

/-- The rows of the spend log, as its readers read them: the complete lines that parse. -/
def spendOf (s : PipelineState) (cfg : PipelineConfig) : List SpendRow :=
  s.spend.rows cfg.spendFormat

/-- The rows a reservation appends to the spend log: a `reserved` row of a grant of an amount,
nothing of a grant with no cap, a wait or a run spent out. -/
def reservedRows (key : Key) : RunGrant → List SpendRow
  | .granted (some amount) => [.reserved key amount]
  | _ => []

/-- A round of a launch of the task of `key` reserves `need` under the run spend cap
(`RunSpend.reserve`): the reservation it is granted is appended to the spend log, every byte of
it, before the launch starts. -/
def reserve (s : PipelineState) (cfg : PipelineConfig) (key : Key) (need : Option Cost) : PipelineState :=
  { s with
    runSpend := (s.runSpend.reserve key need).1
    spend := s.spend.changeRows cfg.spendFormat fun rows =>
      rows ++ reservedRows key (s.runSpend.reserve key need).2 }

/-- The `charged` row of the settle of a launch round of the task of `key` that reported
`reported`: what the settle charges (`RunSpend.charge`), marked `unknown` when the round's cost is
not known. -/
def chargedRow (s : PipelineState) (key : Key) (reported : Option Cost) : SpendRow :=
  .charged key (s.runSpend.charge key reported) reported.isNone

/-- A launch round of the task of `key` that reported `reported`, a cost or `none` when its cost is
not known, settles its reservation (`RunSpend.settle`): its `charged` row is appended to the spend
log, every byte of it (`chargedRow`). -/
def settle (s : PipelineState) (cfg : PipelineConfig) (key : Key) (reported : Option Cost) : PipelineState :=
  { s with
    runSpend := s.runSpend.settle key reported
    spend := s.spend.changeRows cfg.spendFormat fun rows => rows ++ [s.chargedRow key reported] }

/-- The spend log as a resume reads it: the row the run was appending as the earlier invocation
ended, of which the bytes `env.spendCut` names reached the disk, then the end of the line with no
end (`Log.endLine`). -/
def spendRead (s : PipelineState) (cfg : PipelineConfig) (env : PipelineEnv) : Log :=
  (s.spend.append (env.spendCut.map fun cut => cfg.spendFormat.render cut.1).toList
    ((env.spendCut.map (·.2)).getD 0)).endLine

/-- The arrivals log as a resume reads it: the row the run was appending as the earlier invocation
ended, of which the bytes `env.arrivalsCut` names reached the disk, then the end of the line with no
end (`Log.endLine`). -/
def arrivalsRead (s : PipelineState) (cfg : PipelineConfig) (env : PipelineEnv) : Log :=
  (s.arrivals.append (env.arrivalsCut.map fun cut => cfg.arrivalsFormat.render cut.1).toList
    ((env.arrivalsCut.map (·.2)).getD 0)).endLine

/-- The in-flight markers as a resume reads them (`unfinished_keys`, `readMarker`), given the
rows of the journal: a marker that does not read names its task by its file when a row has its
key, and is placed after every row; one whose key no row has gives nothing. -/
def markersRead (env : PipelineEnv) (rows : List JournalRow) (markers : List (Key × Nat)) : List (Key × Nat) :=
  markers.filterMap fun marker => readMarker rows marker (!env.markerUnread marker.1)

/-- The attempts of cancelled tasks that the end of the invocation in `s` cut (`Run._close_cut_cancels`):
of each task the queue ran as the invocation ended whose key `unfinished` names as cut and whose
cancel of cause `flow` the cancels log records (`Cancels.kept`), the entry: a cancel of cause `redone`
holds no more, and the resume runs the task again. The cancel came before the cut, so the attempt's outcome
is the cancel: a resume records it as `cancelled`, naming the life the attempt ran in, and closes
that life with the count of its complete rows, before anything starts. -/
def cutCancels (s : PipelineState) (cfg : PipelineConfig) (unfinished : List Key) : List QueueEntry :=
  s.queue.running.filter fun e =>
    unfinished.contains e.task.key && (Cancels.reasonOf (Cancels.kept (s.cancelRows cfg)) e.task.key).isSome

/-- The cut attempts of cancelled tasks a resume of `s` records (`cutCancels`): of the keys it names
as cut as it reads the journal, once it ended the journal's line with no end. -/
def resumeCut (s : PipelineState) (cfg : PipelineConfig) (env : PipelineEnv) (appending : Option TaskResult) :
    List QueueEntry :=
  let journal :=
    (s.journal.append (appending.map fun r => cfg.format.render (s.rowOf cfg env r)).toList env.written).endLine
  s.cutCancels cfg (unfinishedKeys (journalRows cfg.format journal) (markersRead env (journalRows cfg.format journal) s.inflight))

/-- The cut attempts of cancelled tasks a resume records (`resumeCut`); none, of the first invocation of
a new run that resumes from the run (`taken`): it records no row of them, and runs each again. -/
def cutsOf (s : PipelineState) (cfg : PipelineConfig) (env : PipelineEnv) (appending : Option TaskResult)
    (taken : Bool) : List QueueEntry :=
  if taken then [] else s.resumeCut cfg env appending

/-- The run as a resume reads its notices logs, before it closes them: each log's line with no end
ended. A resume records the cut attempt of a cancelled task from the key's notices log as it reads
it, the row of a cut append of the log included (`cutRowOf`). -/
def cutNoticed (s : PipelineState) (cfg : PipelineConfig) (env : PipelineEnv) : PipelineState :=
  { s with notices := (cutLogs cfg.noticeFormat s.notices env.noticesCut).map fun entry => (entry.1, entry.2.endLine) }

/-- The journal row a resume writes of the cut attempt of a cancelled task of the entry `e`
(`cutCancels`): the attempt's result as the cancel, `cancelled`, naming the life of the task's
emitted rows that began in the invocation, recorded from the key's notices log as the resume reads
it (`cutNoticed`). -/
def cutRowOf (s : PipelineState) (cfg : PipelineConfig) (env : PipelineEnv) (e : QueueEntry) : JournalRow :=
  (s.cutNoticed cfg env).rowOf cfg env (TaskResult.cancelled e.task)

/-- An emitted rows log as a resume leaves it (`resume`): its line with no end ended, and, of a key
`closes` names, the current life closed with the count of its complete rows (`Emitted.finish`). -/
def resumedLog (cfg : PipelineConfig) (closes : Bool) (log : Log) : Log :=
  if closes then log.endLine.changeRows cfg.emittedFormat Emitted.finish else log.endLine

/-- The deadlines log a new invocation begins with: the earlier one's, with its last line ended; empty
for the first invocation of a run that resumes from another (`taken`) unless `deadline_from` is
`chain`, for then the run takes none of that run's rows (`resume_from`). -/
def deadlinesKept (s : PipelineState) (cfg : PipelineConfig) (taken : Bool) : Log :=
  if taken && cfg.deadlineFrom != .chain then {} else s.deadlines.endLine

/-- The rows of the deadlines log a new invocation reads, which give a box entered again the deadline
it got before (`deadlineOf`): none when `deadline_from` is `invocation`, for each invocation fixes the
deadlines anew; else the rows of the log it begins with (`deadlinesKept`). -/
def deadlinesRead (s : PipelineState) (cfg : PipelineConfig) (taken : Bool) : List DeadlineRow :=
  if cfg.deadlineFrom == .invocation then [] else (s.deadlinesKept cfg taken).rows cfg.deadlineFormat

/-- A new invocation of the run (`resume=True`), after the earlier one ended; with `taken`, the first
invocation of a new run that resumes from this one (`resume_from`), which begins as the resume
does but for the cut attempts of cancelled tasks, of which it records no row. `appending`: the
result of an attempt of a running task whose journal row the run was appending as the earlier
invocation ended, of which `env.written` bytes reached the disk; `none` when it ended between two
appends. The run may have been appending a row to notices logs and to emitted rows logs too, of
which the bytes `env.noticesCut` and `env.emittedCut` name reached the disk (`cutLogs`). Before
it reads them, the resume ends the line with no end of every log (`Log.endLine`,
`Run._end_cut_lines`): a row whole but for its newline is read from then on, and the first bytes
of a row are a line that is no row. It reads the journal's rows and the in-flight markers
(`markersRead`), and from them the keys whose attempts the end cut (`unfinishedKeys`); it keeps
the markers of those keys and removes the rest (`_clear_inflight`). It reads the spend log, of
which the bytes `env.spendCut` names of the row under way reached the disk (`spendRead`), appends
a `charged` row of each reservation that no `charged` row settles, at its amount (`chargeUnsettled`),
and begins the run spend cap with what the rows then charge and no reservation held. It reads the
arrivals log, of which the bytes `env.arrivalsCut` names of the row under way reached the disk
(`arrivalsRead`), once, and keeps its rows for the `Arrivals` of the invocation. It begins a
new queue and a new driver, which the run attaches later (`attach`); a new graph and no task made; no attempt whose row could not be written;
each key's place in the journal and each key's last journal row; nothing polled; no notice of flow
code and no row of a notices log read; and every notices log closed, before anything is queued. -/
def resume (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (appending : Option TaskResult)
    (taken : Bool := false) : PipelineState :=
  let journal :=
    (s.journal.append (appending.map fun r => cfg.format.render (s.rowOf cfg env r)).toList env.written).endLine
  let cut := s.cutsOf cfg env appending taken
  let journal := journal.changeRows cfg.format fun rows =>
    rows ++ cut.map (s.cutRowOf cfg env)
  let rows := journalRows cfg.format journal
  let unfinished := unfinishedKeys rows (markersRead env rows s.inflight)
  let spend := (s.spendRead cfg env).changeRows cfg.spendFormat fun rows => rows ++ chargeUnsettled rows
  { s with
    queue := {}
    driver := {}
    graph := {}
    made := []
    journal := journal
    inflight := s.inflight.filter fun marker => unfinished.contains marker.1
    failed := []
    unfinished := unfinished
    replay := places rows
    lastRows := Contraagent.lastRows rows
    polled := []
    notices := (cutLogs cfg.noticeFormat s.notices env.noticesCut).map fun entry =>
      (entry.1, entry.2.endLine.changeRows cfg.noticeFormat Notices.close)
    emitted := (cutLogs cfg.emittedFormat s.emitted env.emittedCut).map fun entry =>
      (entry.1, resumedLog cfg (cut.any (·.task.key == entry.1)) entry.2)
    spend := spend
    runSpend := { cap := cfg.maxRunSpend, spent := spentOf (spend.rows cfg.spendFormat) }
    arrivals := s.arrivalsRead cfg env
    records := (s.arrivalsRead cfg env).rows cfg.arrivalsFormat
    arrivalsLost := []
    attempted := []
    carried := []
    notes := []
    noticesRead := []
    stopping := false
    deadlines := s.deadlinesKept cfg taken
    deadlineRecords := s.deadlinesRead cfg taken
    cancels := { s.cancels with began := (s.cancelRows cfg).length }
    replays := (Cancels.kept (s.cancelRows cfg)).map (·.key) }

/-- The run begins to stop (`_Wiring.stop`): a signal, `contraagent stop`, or the cut of the run's end.
Its teardown follows as the steps the run makes: the flow calls are cancelled and closed
(`FlowDriver.cancelRest`, `closeRest`), and its tasks end; the run records no cancel from then on. -/
def stop (s : PipelineState) : PipelineState := { s with stopping := true, cancelsAtStop := s.cancels }

/-- Whether the task of `key` runs. -/
def runs (s : PipelineState) (key : Key) : Bool :=
  s.queue.running.any (·.task.key == key)

/-- Whether the task of `key` is queued with an attempt that goes on: a run of it ended with the
stop `asked`, and it did not run again (`QueueEntry.question`). -/
def goesOn (s : PipelineState) (key : Key) : Bool :=
  s.queue.queued.any fun e => e.task.key == key && e.question.isSome

/-- Whether a run of the task of `key` may end with the stop `asked` and the question `number` in
`s`, as the runner promises (`StopsAsked`): the task's life of emitted rows began in the current
invocation and goes on, and it holds question `number`. Flow code may have answered it since the
runner read the notices log: the run's handling of the `asked` event wakes the task then
(`handle`). -/
def StopsAsked (s : PipelineState) (cfg : PipelineConfig) (key : Key) (number : Nat) : Prop :=
  ∃ life, s.lifeOf cfg key = some life ∧ Emitted.complete life (s.emittedOf cfg key) = false
    ∧ number < (Emitted.asksOf life (s.emittedOf cfg key)).length

/-- Whether a round of a launch of the task of `key` may reserve `need` in `s`: the task runs and
has what it needs to start (`unbegun`), it holds no reservation, for it launches one round at a
time, and `need` is not below 0, for a round reserves only while the task may still spend
(`Spend.admits`), and a launch's own cost cap is not below 0. -/
def Reserves (s : PipelineState) (cfg : PipelineConfig) (key : Key) (need : Option Cost) : Prop :=
  s.runs key = true ∧ s.unbegun cfg key = false ∧ key ∉ s.runSpend.held.map (·.1)
    ∧ ∀ n, need = some n → 0 ≤ n

/-- Whether a launch round of the task of `key` that reported `reported` may settle in `s`: the
task runs and has what it needs to start, a cost reported is at least nothing, and under a cap
the round was granted a reservation, which the key holds. A round whose cost is not known settles
as any other. -/
def Settles (s : PipelineState) (cfg : PipelineConfig) (key : Key) (reported : Option Cost) : Prop :=
  s.runs key = true ∧ s.unbegun cfg key = false ∧ (∀ cost, reported = some cost → 0 ≤ cost)
    ∧ (s.runSpend.cap = none ∨ key ∈ s.runSpend.held.map (·.1))

/-- Whether `row` is what a change of the spend log that the run makes in `s` appends: the
`reserved` row of a reservation granted to a round that may reserve, or the `charged` row of a
settle that may settle. -/
def SpendNext (cfg : PipelineConfig) (s : PipelineState) (row : SpendRow) : Prop :=
  (∃ key need, s.Reserves cfg key need ∧ reservedRows key (s.runSpend.reserve key need).2 = [row])
    ∨ ∃ key reported, s.Settles cfg key reported ∧ row = s.chargedRow key reported

/-- How many events of `log` tell of a task of `key` as queued. -/
def queuedOf (key : Key) (log : List QueueEvent) : Nat :=
  log.countP fun
    | .queued task => task.key == key
    | _ => false

/-- Flow code sends the task of `key` a notice of the id `id` (`_Wiring.notify`, for
`Pending.notify`): the name flow code gave it, or its position, which the driver gives it
(`FlowDriverState.notify`). While the task's life has not begun in the invocation (`holds`), the run holds
it, with no ticket; otherwise the rows `Notices.notify` adds, under the caps of the task's kind and
with the id taking effect in `noticeLife`, are appended to the key's notices log, and the run
keeps the notice with its ticket. Flow code's handle of the notice is the length of `notes` before
the step. The run reads the key's log to its end as it sends the notice, and tells the driver of the
outcomes it knows then (`readNotices`): so flow code knows at once the outcome of a ticket the send
decided, a refusal or the ticket of a notice of the id whose life ended. -/
def notify (cfg : PipelineConfig) (s : PipelineState) (key : Key) (id : NoticeId) (text : String) :
    PipelineState :=
  PipelineState.readNotices
    (if s.holds key then { s with notes := s.notes ++ [FlowNotice.mk key id text none] }
    else
      let ticket := (Notices.notify (s.noticeLife cfg key) id text (cfg.maxNotices key) (cfg.maxLength key)
        (s.noticesOf cfg key)).2
      { s.withNotices cfg key (fun log =>
          (Notices.notify (s.noticeLife cfg key) id text (cfg.maxNotices key) (cfg.maxLength key) log).1) with
        notes := s.notes ++ [FlowNotice.mk key id text (some ticket)] })
    cfg key

/-- Flow code sends a notice, and the append to the task's notices log fails (a full disk):
`_Wiring.notify` raises to flow code before the run keeps the notice, so nothing changes; the log
gains no row and the id takes no effect, and flow code may send it again. -/
def notifyFailed (s : PipelineState) : PipelineState := s

/-- What the notices log decided of the notice flow code sent as the `i`-th of the invocation: the
outcome of its ticket in the whole of its key's notices log (`Notices.outcome`); `none` while the run
holds it, and while the log decides no outcome. Flow code reads the outcome as the run knows it
(`knownOutcome`), which is this one once the run read the rows that decide it. -/
def outcomeOf (s : PipelineState) (cfg : PipelineConfig) (i : Nat) : Option NoticeOutcome :=
  match s.notes[i]? with
  | some note => note.ticket.bind (Notices.outcome (s.noticesOf cfg note.key))
  | none => none

/-- Whether the rows `next` are what a change of the notices log of `key` that the run makes in
`s` makes of the log's rows: a take of a session's notices, or a round of a Python task's
iteration (`Notices.ask`, a take at `asked`), while a task of the key runs that has what it needs
to start (`unbegun`); a send of a person or of flow code, under some caps; a notice of flow code
with an id, whose id takes effect in the current life or in a life that ended; the end of a life;
a new life; an answer; or the tool's handing of an answer, while a task of the key runs that has
what it needs to start. -/
def NoticesNext (cfg : PipelineConfig) (s : PipelineState) (key : Key) (next : List NoticeRow) : Prop :=
  (s.runs key = true ∧ s.unbegun cfg key = false
      ∧ ∃ session point, next = (Notices.take session point (s.noticesOf cfg key)).1)
  ∨ (∃ sender text maxNotices maxLength, next = (Notices.send sender text maxNotices maxLength (s.noticesOf cfg key)).1)
  ∨ (∃ life id text maxNotices maxLength,
      (life = some (Notices.life (s.noticesOf cfg key)) ∨ Notices.closed (s.noticesOf cfg key) = true)
      ∧ next = (Notices.notify life id text maxNotices maxLength (s.noticesOf cfg key)).1)
  ∨ next = Notices.close (s.noticesOf cfg key)
  ∨ next = Notices.reopen (s.noticesOf cfg key)
  ∨ (∃ life question text ended, next = (Notices.sendAnswer life question text ended (s.noticesOf cfg key)).1)
  ∨ (s.runs key = true ∧ s.unbegun cfg key = false
      ∧ ∃ session life question, next = (Notices.handAnswer session life question (s.noticesOf cfg key)).1)

/-- Whether the rows `next` are what a change of the emitted rows log of `key` that the run
makes in `s` makes of the log's rows: a new life of a key whose kind emits rows and that has a
notices log, the life that log names (`beginLife`); an emit while a
task of the key runs that has what it needs to start (`unbegun`), under the cap of its kind; the
end of a life that began in the current invocation (`finishLife`); or a question while a task of
the key runs that has what it needs to start, under the same cap. -/
def EmittedNext (cfg : PipelineConfig) (s : PipelineState) (key : Key) (next : List EmittedRow) : Prop :=
  (cfg.emits key = true ∧ (s.notices.lookup key).isSome = true
      ∧ ∃ fingerprint, next = Emitted.begin fingerprint (Notices.life (s.noticesOf cfg key)) (s.emittedOf cfg key))
  ∨ (s.runs key = true ∧ s.unbegun cfg key = false
      ∧ ∃ attempt session, next = (Emitted.emit (cfg.maxEmitted key) attempt session (s.emittedOf cfg key)).1)
  ∨ ((s.polled.lookup key).isSome = true ∧ next = Emitted.finish (s.emittedOf cfg key))
  ∨ (s.runs key = true ∧ s.unbegun cfg key = false
      ∧ ∃ attempt session same, next = (Emitted.ask (cfg.maxEmitted key) attempt session same (s.emittedOf cfg key)).1)

/-- The record the run gives a new `Arrivals` of the flow call `call` (`recordOf`): what the arrivals
log read as the invocation began holds for that flow call and the number of its next `Arrivals`. -/
def recordFor (s : PipelineState) (call : FlowCallPath) : List ArrivalItem :=
  recordOf s.records call.id (s.driver.nextNumber call)

/-- The marks of that record (`marksOf`), place by place. -/
def marksFor (s : PipelineState) (call : FlowCallPath) : List (Option ArrivalMark) :=
  marksOf s.records call.id (s.driver.nextNumber call)

/-- The mark of the notice of an outcome, the `place`-th notice flow code sent the task of `key` in
the invocation: its ticket, once the send or the write of the notices the run held gave it one: its
number in the task's notices log, or the refusal it got as it was sent; `none` while the run holds
it, whose outcome the run does not know. -/
def noticeMark (s : PipelineState) (key : Key) (place : Nat) : Option ArrivalMark :=
  ((s.notesTo key)[place]?).bind (·.ticket) |>.map .notice

/-- The mark of what an item of an `Arrivals` is of, as the run knows it (`_Wiring.mark_of`): of an
outcome, the ticket of the notice it is of, its number in the task's notices log or its refusal
(`noticeMark`); of a deadline,
its number among the deadlines its flow call made; of a task the resume skipped, the id of its last
journal row as the invocation began (`lastRows`), for its result, and the life that row names, for
its rows and its questions; of any other, the id of the journal row the run made of its last attempt
in the current invocation, written or not (`attempted`), for its result; the life the run carried a
row from, for a row it carried into the life that began in the current invocation (`carried`); and
the life of its emitted rows that began in the current invocation (`lifeOf`), for its other rows and
its questions. A row of a life a carry copied it into is named by the life it was first emitted in
(`Emitted.firstLife`), following each copy back to the row it copied: so every invocation names a
row by one life, the one that carried it, a later one that carries it again, and one that skips the
task. The ticket of
a notice names its outcome in every invocation: a log keeps its rows, and its number names one
notice, whose outcome the log decides once; a refusal is the outcome. A notice of flow code with an
id, sent again in a resume to a task the resume skipped, takes effect in the life of the task's
record, which holds the notice of that id, so it gets that notice's ticket, its number or its refusal
(`Notices.notify`). Every notice of flow code has an id: the name flow code gave it, or its position,
the flow call that sent it and its number among that call's notices to the task. -/
def markOf (s : PipelineState) (cfg : PipelineConfig) (item : ArrivalItem) : Option ArrivalMark :=
  match item.notice with
  | some place => s.noticeMark item.key place
  | none =>
    match item.deadline with
    | some d => some (.deadline d.2)
    | none =>
      if s.skippedKey item.key then
        match item.row, item.ask with
        | none, none => (s.lastRows.find? (·.key == item.key)).map fun row => .attempt row.attemptId
        | some n, _ => ((s.lastRows.find? (·.key == item.key)).bind (·.life)).map fun life =>
          .life (Emitted.firstLife (s.emittedOf cfg item.key) life n)
        | none, _ => ((s.lastRows.find? (·.key == item.key)).bind (·.life)).map .life
      else
        match item.row, item.ask with
        | none, none => (s.attempted.lookup item.key).map .attempt
        | some n, _ =>
          if carriedBelow s.carriedOf item then
            (s.carried.lookup item.key).map fun entry => .life (Emitted.firstLife (s.emittedOf cfg item.key) entry.1 n)
          else (s.lifeOf cfg item.key).map .life
        | none, _ => (s.lifeOf cfg item.key).map .life

/-- What the run answers a read of an `Arrivals`: the mark of each item (`markOf`). -/
def arrivalsEnv (s : PipelineState) (cfg : PipelineConfig) : ArrivalsEnv :=
  { markOf := s.markOf cfg, carried := s.carriedOf }

/-- Whether `row` is what a change of the arrivals log that the run makes in `s` appends: the row of
an item a read of an `Arrivals` gives while it does not follow its record. -/
def ArrivalsNext (cfg : PipelineConfig) (s : PipelineState) (row : ArrivalRow) : Prop :=
  ∃ call id, newerRows s.driver.arrivalRows (s.driver.nextArrival (s.arrivalsEnv cfg) call id).1.arrivalRows = [row]

/-- What a power loss may have cut as an invocation ended in `s`, of the notices logs, the
emitted rows logs, the spend log and the arrivals log (`PipelineEnv.noticesCut`, `PipelineEnv.emittedCut`,
`PipelineEnv.spendCut`, `PipelineEnv.arrivalsCut`), as the run was appending the journal row of the
result `appending`: an append of one row at most to each log; and a row every byte of which reached the
disk is one a change the run makes in `s` appends (`NoticesNext`, `EmittedNext`, `SpendNext`,
`ArrivalsNext`). No take of the notices of the task whose row the run was appending, and no handing of
an answer to it, is under way: an attempt's sessions end before its row is recorded. And the rows the
resume writes of the cut attempts of cancelled tasks, with the close of their lives, reach the disk
(`cutCancels`): when they cannot, the resume stops with an error before it starts any task or gives
flow code anything, and no invocation begins. -/
def CutWrites (cfg : PipelineConfig) (s : PipelineState) (env : PipelineEnv) (appending : Option TaskResult) : Prop :=
  (env.noticesCut.map (·.1)).Nodup ∧ (env.emittedCut.map (·.1)).Nodup
  ∧ (∀ key row written, (key, row, written) ∈ env.noticesCut → (cfg.noticeFormat.render row).length ≤ written →
      s.NoticesNext cfg key (s.noticesOf cfg key ++ [row])
        ∧ (∀ r, appending = some r → r.task.key = key → ∀ session point numbers, row ≠ .handed session point numbers)
        ∧ ∀ r, appending = some r → r.task.key = key → ∀ session n, row ≠ .answered session n)
  ∧ (∀ key row written, (key, row, written) ∈ env.emittedCut → (cfg.emittedFormat.render row).length ≤ written →
      s.EmittedNext cfg key (s.emittedOf cfg key ++ [row]))
  ∧ (∀ row written, env.spendCut = some (row, written) → (cfg.spendFormat.render row).length ≤ written →
      s.SpendNext cfg row)
  ∧ (∀ row written, env.arrivalsCut = some (row, written) → (cfg.arrivalsFormat.render row).length ≤ written →
      s.ArrivalsNext cfg row)
  ∧ env.cutCancelsFail = false

end PipelineState

end Contraagent
