# The Lean specification

This Lake package describes modules of contraagent's Python package in Lean 4. A
description is a set of definitions that run. Theorems state what holds of the
definitions, and Lean checks every proof each time the package is built.

A proof is about the description, not about the Python code. Tests of the Python
package keep the two in step. They need no Lean: they read the Lean files, and
files that this package writes and the repository keeps.

## What it describes

The modules are those of `src/contraagent/_internal/`.

| Lean file | Describes | Holds |
|---|---|---|
| `Contraagent/Runs/Files.lean` | `runs/files.py` | a run's log: the bytes an append writes, what a write that was cut leaves, how a run ends the line it left as the run opens, the lines a reader reads, the rows a reader parses of them in the format of its rows, and what a reader that rests on it reads of no file or of one it cannot read |
| `Contraagent/Runs/Notices.lean` | `runs/notices.py` | the notices of a task: which a person or flow code sends while it is queued or runs, which a cap refuses, which of them each session of its coding agent or its Python function is handed, at which point and in which of the task's lives, and whether flow code sent the current life a notice; the answers of flow code to the task's questions, one of each question in a life, which only the tool `ask` hands, to a session of the life that asked |
| `Contraagent/Runs/Spend.lean` | `runs/spend.py` | the rows of a run's spend log, a reservation under the run spend cap and the charge of a launch round, marked when the round's cost was not known; what the rows charge, which reservations no charge settles, and what a resume appends of them; what launches cost together when some reported no cost (`CostTotal`) |
| `Contraagent/Runs/Emitted.lean` | `runs/emitted.py` | the rows a task emits while it runs: which life of the task's notices log each life of the log is, the life each row names and its number in that life, when an emit is refused, how a life ends, the fingerprint a life began with, a life that begins as a carry of the one before it and the life each carried row came from, what a new session of the task is told of them, and what a resume reads of a life; the questions its coding agent asks through the tool `ask`, numbered in each life apart from the rows and placed among them, when one is refused or waits for the answer to one the life holds, what a new session is told of them, and what a resume reads of them |
| `Contraagent/Runs/Checkpoints.lean` | `runs/checkpoints.py` | the checkpoints of a Python task (`contraagent.checkpoint`): the value found of a name for the task's fingerprint, when `fn` is called and when it is not, what is recorded when it returns, when it raises and when the row cannot be appended, the value recorded first when another thread of the task recorded the name while `fn` ran, and whether the value came from the record |
| `Contraagent/Runs/Arrivals.lean` | `runs/arrivals.py` | the rows of a run's arrivals log, each an item an `Arrivals` gave at its place, and the record a reader reads of them for the `Arrivals` of a flow call and a number; the rows of the deadlines, each the time of a flow call's deadline, and the time a reader reads of them |
| `Contraagent/Runs/Cancels.lean` | `runs/cancels.py` | the rows of a run's cancels log, a cancel of a task with its reason and its cause, `redone` when its flow call had received a result that a resume redoes and `flow` else, the rows in force in an invocation, those of cause `flow` of the invocations before it and every row it appended, one row of a key in force at most, and the reason a reader reads of a key |
| `Contraagent/Dispatch/Records.lean` | `dispatch/records.py` | the cause of a deferral, a line of `services.jsonl`, a quota reading and why a credential rests |
| `Contraagent/Dispatch/Task.lean` | `dispatch/task.py` | a task, its result, a time box, a deferral and the stop values |
| `Contraagent/Dispatch/Queue.lean` | `dispatch/queue.py` | the work queue: what it accepts, what a pass starts and in which order, what it defers, retries and cancels, how it holds a task that stopped to wait for an answer until the run wakes it, and how each task finishes |
| `Contraagent/Dispatch/Flow.lean` | `dispatch/flow.py` | the flow driver's record: the numbers of each flow call, which task it gives the queue and when, the order in which it gives the flow code results, emitted rows, questions, the outcomes of notices and deadlines, which rows and questions each reader gives, which item each `Arrivals` gives, from its record or in the order the items arrived, and which it records, which questions flow code may answer, how a flow call numbers the notices it sends a task, how a flow call ends, which task it cancels, which question it answers at once because nothing reads it, when nothing but a task may answer a flow call, and when it closes the flow calls that nothing will answer |
| `Contraagent/Backends/Launch.lean` | `backends/launch.py` | the stops a launch of a coding agent ends with; whether a task may launch again under its spend cap, and the cost cap of that launch; the run spend cap: what a launch reserves before it starts, whether it is granted, waits or finds the run spent out, what a settle charges of a round that reported its cost or whose cost is not known, and the cost cap of a launch under its grant; whether a credential is metered, as its table declares or else as its backend says (`is_metered` of `backends/base.py`); what a launch round reports it cost, the money its credential is charged, on a metered credential and on a flat-rate login, what it reserves and the cost cap it runs under; what a launch reports it cost with its subagents; a path of a confinement filled in with a task call's values, and which values may fill it |
| `Contraagent/Routing/Router.lean` | `routing/router.py` | the failover breaker: the route the next task runs on, what a 429 moves, the probe of the primary and what closes the breaker |
| `Contraagent/Routing/Capacity.lean` | `routing/capacity.py` | a claim capacity sized by the host: how many tasks may hold a name, given the memory and cores one needs, what the running tasks hold and what the host reads |
| `Contraagent/Routing/Pool.lean` | `routing/pool.py` | a credential pool: the member the next launch uses, in order or in a round robin, and how long a member rests after a 429 |
| `Contraagent/Routing/Quota.lean` | `routing/quota.py` | the credential rests: which reading of a credential counts, when a cap or the quota rule rests it and until when, when a pool rests, and a credential refused for the rest of the run |
| `Contraagent/Routing/Plan.lean` | `routing/plan.py` | the caps of money that refuse a route before anything launches: on which credential of the route, its own or a pool's member, and why, given the kind's `max_spend_usd` and `max_budget_usd`, the run spend cap, and what the route's backend says of each credential |
| `Contraagent/Execution/Runner.lean` | `execution/runner.py` | one attempt of an agent task on its kind's failover chain: the hops it launches on, the hops it passes over because their credential rests, when it is deferred, which launch's result is its own, when the task's spend cap ends it, and when the run spend cap ends it or defers it before its first launch, as a round begins or at its reservation; when it ends with the stop `asked`; when a cancel of the task or the stop of the run ends it; and whether a fresh attempt follows, or the attempt goes on once its answer came |
| `Contraagent/Execution/Changes.lean` | `execution/changes.py` | whether two tasks' `changes` patterns may cover one file: how the code reads a pattern and folds it, the test of two folded segments and of two folded patterns, and of two working directories one under the other |
| `Contraagent/Execution/Services.lean` | `execution/services.py` | the services of a run: when the service a claim name stands for starts, which tasks a start that raised fails and for how long, what a restart that a Python task asks for does, and what the run's end stops, in which order |
| `Contraagent/Execution/Journal.lean` | `execution/journal.py` | the journal a resume reads: the rows of its log, each key's last row, each key's place in the journal, how an in-flight marker is read, and the tasks an attempt of which the run's end cut |
| `Contraagent/Execution/Run.lean` | `execution/run.py` | what a resume skips, given each key's last journal row and the count of the rows its task emitted, and why it runs a finished task again, as it does a task whose life got an answer; whether a task that starts carries the current life of its emitted rows into the life it begins (`carries`), and the rows the run appends as it begins it; the journal row the run records for an attempt, with its id, from the task's notices as they are then and the life of its emitted rows that began in the invocation, and the result a resume gives the flow driver for a task it skips, with the count of its rows and of its questions; and when a resume starts a task whose in-flight marker holds a launch on a worker that an earlier invocation lost (`resumeStart`) |
| `Contraagent/Pipeline/Graph.lean` | `pipeline/graph.py` | what the graph decides of a task call: its key, its output file and the tasks it waits for, or why the call is refused; of a call whose options give a key, whether it gives the task the flow created under that key; and the task it gives the queue for a task it holds |
| `Contraagent/Pipeline/Pipeline.lean` | `pipeline/pipeline.py` | a run of `Pipeline.run_async`, which joins the queue, the flow driver, the graph, the notices, the emitted rows, the run spend cap, the cancels log and the journal: a cancel of a task, its row before the queue is told, and the cancel the driver gets in place of the task's result; the reservations and settles of the launches of running tasks under the run spend cap, the rows they append to the spend log, and the deferral with cause `run_spend` once the run spent its cap; what a task call of flow code gives the graph, the driver and the queue, what the run does with each event the queue reports, what it gives the queue of each call of the driver, the poll of a running task's rows and questions, the answer it sends at once to a question nothing reads, the answers of flow code, which it sends to the notices log of the life that asked or records as refused, the wake of the task that waits for an answer as the answer is appended, and the answers with no value it sends to the questions the waiting tasks wait for once the flow is quiescent and only answers may let a task start; which life of a task's emitted rows it begins, as a carry of the cut life or not, ends, counts and names in a journal row, what it carried of each key and how it marks a carried row for an `Arrivals`, and a task whose life could not begin, which does not start; the caps of the notices flow code sends a task, its kind's, and the new life a notice of flow code begins before its task is queued; the logs of the run, the journal, each task's notices and emitted rows, and the arrivals log, to which it appends the rows of each change, whole, but for a journal row whose append a full disk cuts short; the item of each `Arrivals` that the driver records, which it appends before the item reaches the flow code, or loses when a full disk refuses the append, with every later row of that `Arrivals` in the invocation, and the record it gives each new `Arrivals`; the in-flight marker each attempt writes, which a deferral leaves for a key whose attempt an earlier end cut, and the end and the deferral of a task leave when a journal row of the task could not be written; and what a resume reads of them after an end that may have cut the last append of each log, once it ends every log's line with no end, the charges of the reservations it finds unsettled in the spend log, and the rows it writes of the attempts of cancelled tasks that the end cut; and the first invocation of a run that resumes from another (`resume_from`), which takes over its records as that resume reads them |
| `Contraagent/Pipeline/Pipeline/Promises.lean` | `pipeline/pipeline.py` | what flow code may rely on: each promise a run makes to flow code as one theorem, proved from the theorems of the other files, and what the promises assume of the outside |
| `Contraagent/Hub/Segments.lean` | `hub/segments.py` | the hub's copies of a log: which lines it holds and which are durable, when an open segment is sealed, the order of a seal's steps, what a start recovers from the files, the objects and the index, and what `sweep` and `drop` delete |
| `Contraagent/Hub/Relay.lean` | `hub/relay.py` | the relay's shipping of a run's logs: the lines of each request, what it takes from the hub's answer as its progress, and when it sends the run again or stops |
| `Contraagent/Hub/Core.lean` | `hub/core.py` | the hub's retention: which runs, transcripts, heartbeats and blobs a prune removes and what it reports; the blobs and the file refs, and what the hub holds under one name, while a prune runs beside the relays; and what the hub answers a request for a run its retention removed |
| `Contraagent/Remote/Connection.lean` | `remote/connection.py` | the connection to a worker: the launches it sends, which frame of the worker ends which, the deadline on the run's own clock, a cancel and a cut, and which task a request the worker relays is of |
| `Contraagent/Remote/Client.lean` | `remote/client.py` | the requests of a launch on a worker, which the worker relays: which ones the run records, in which task's logs, as which session, with which function, and what it replies |
| `Contraagent/Remote/Mirror.lean` | `remote/mirror.py` | which changes of a worker's copy of a working directory are written back, and when |
| `Contraagent/Remote/Worker.lean` | `remote/worker.py` | a worker's file of records on its host: which launch it starts or refuses, when it stops a group, and when it tells its connection that a launch ended |
| `Contraagent/Remote/Confine.lean` | `remote/confine.py` | a kind's confinement: the files the run sends a worker, the plan a worker builds for a launch (what it mounts read-only or writable, the Landlock rules, the directories it may list, the namespaces, the variables, the names its egress lets through), which paths of the host it hides and where a hole shows one entry of them, what the egress answers, the canary's verdict, what the check, the run's start and the worker refuse, which path of the host passes through no link below what the worker offers, and what the worker writes back of a launch's copy of its login |

A description holds the fields that its module decides by. What only travels with
a task or a result is left out, and the first comment of each file says what.

The descriptions take it that only the pipeline's process writes a run's records. A task's
coding agent runs as the same user and can write them too
([What a task's coding agent can reach](../src/contraagent/docs/security.md#what-a-tasks-coding-agent-can-reach));
what it writes there is not described. A write that a full disk or a lost power cut short
is described (`Runs/Files.lean`).

## What is proved

`Contraagent/Dispatch/Queue/Keys.lean` proves that no two tasks of one key are queued
or running at once (`Reachable.keys_distinct`, `Reachable.running_keys_distinct`).
It holds in every state the queue reaches (`Reachable`): from the empty queue, by
any sequence of what the queue is told (`add`, `extend`, `cancel`, `wake`), passes,
ends of tasks and `giveUp`, at any times and with any answers of the callbacks. The proofs
about the queue assume nothing of its runner. Of the task a runner gives as a task
starts, the queue takes only the fingerprint (`QueueEnv.started`), so the task that
starts has the id, the key, the dependencies and the claims the queue held it by
(`Queue/Reachable.lean`, which also holds the reachable states). It takes it only at the
task's first attempt: a task whose fingerprint is complete only as it starts
(`fingerprintAtStart`) has its fingerprint taken once, as it first starts in an invocation, and
a retry starts with that fingerprint (`sweep`), so every attempt of the task in the invocation,
and the life of emitted rows they emit into, has one fingerprint.

`Contraagent/Dispatch/Queue/After.lean` proves that no task starts before the tasks
it comes after have finished (`Reachable.starts_after`): wherever the queue's log
shows a task starting, each key the task names in `after` is of a task that the log
shows finished before, with any result.

`Contraagent/Dispatch/Queue/Conflicts.lean` proves that no task runs or waits beside one it
conflicts with: while the conflict relation is `c` at every pass, and `c` does not depend on the
order of its two tasks, of every two tasks that run or whose attempt goes on (`QueueState.holding`:
a task that waits for an answer, or was woken and did not run again, keeps its conflicts), neither
conflicts with the other (`ReachableApart.apart`, `ReachableApart.apart_both`). The relation is
assumed to read none of what a task's fingerprint completes as it starts
(`ReadsNoFingerprint`): the code's reads each task's working directory and `changes`
patterns by its key, and whether two tasks' patterns may cover one file does not depend on which
is asked first. The starvation guard counts a conflict too (`takes`), so the queue's
other theorems, that no slot idles and that the queue ends, hold of it as they are.

`Contraagent/Execution/Changes/Sound.lean` proves that the test of two tasks' `changes`
patterns misses no file (`mayOverlap_sound`): when it finds no pair, no path is covered by
a pattern of each, a path that both match or one under a directory that one of them
matches, where two paths name one file when they are the same folded. A pattern is read
as the code reads it, a set as any one character; folding loses no name a pattern matches
(`widen_matches`, `widen_covers`), and two folded segments, or patterns, that match one
name, or cover one path, meet (`segMeet_sound`, `meet_sound`).

`Contraagent/Dispatch/Queue/Capacity.lean` proves that a claim capacity is not
passed: while the capacity of a claim name is the number `n` at every pass, at most
`n` tasks that run or whose attempt goes on hold the name (`ReachableWithin.capacity`): a task
that waits for an answer keeps its claims. Only a pass begins an attempt, and it begins one only
while every name the task claims has room; a task whose attempt goes on runs again holding what it
held, and everything else the queue does holds no task more (`HoldsLess`, `sweep_induct`).

`Contraagent/Dispatch/Queue/Slots.lean` proves that the queue's size is not passed: in every
state the queue reaches, at most as many tasks run as `max_concurrent`, or one when that is 0, for
a throttled queue has one slot at least (`Reachable.running_le`). A pass starts a task only while
fewer tasks run than its slots, and keeps the tasks that ran (`pass_running_prefix`); while the
runner defers every task, a pass begins no attempt: only a task whose attempt goes on runs again
(`pass_deferred_running`).

`Contraagent/Dispatch/Queue/Ids.lean` proves that each task finishes once. In every
state the queue reaches, the log shows each task finished once at most
(`Reachable.finished_once`); and once nothing is queued, running or waiting to
finish, every task the queue accepted has finished (`Reachable.accepted_finished`).

`Contraagent/Dispatch/Queue/Starts.lean` proves that the log agrees with the attempts the
queue counts (`QueueState.Starts`): it shows each queued or running task start as many
times as its entry counts (a task that goes on after an answer reports `continued`, no start), so each task start its first attempt once at most, and never a
task whose result is `skipped`, for a resume skips a task only while it has started no
attempt. Every task whose result is `skipped` is one that `skip` accepted. Every function of
the queue keeps this, when no runner returns the stop `skipped` and, for a pass, when the ids
are once (`Starts.pass`, `Starts.done`). Every function also keeps the log as it was below
what it adds at its head, whatever the callbacks answer (`pass_suffix`, `done_suffix`).

`Contraagent/Dispatch/Queue/Pinned.lean` proves that a task starts every attempt with the
fingerprint of its first start (`QueueState.Pinned`): of every queued or running task that
started an attempt, every start the log tells of with its id carries its fingerprint. Every
function of the queue but a pass keeps each task that started as it is and reports no start
(`Holds`); a pass keeps `Pinned` while the log agrees with the attempts the queue counts and the
ids are once (`Pinned.pass`).

`Contraagent/Dispatch/Queue/Entries.lean` proves where the queue's tasks come from. Every
task the queue holds after any of its functions, queued or running, is one it held before,
with the same id, key and mark, or a task of an id it did not know, which its log tells of as
queued; a task that waits for its retry was running and was not marked; and every function
but `done` and `cancel` reports no result (`Moved`, `Arrived`). So the log tells of every task
the queue holds as queued (`Reachable.accepted`), no queued task is marked
(`Reachable.unmarked`), and a task of an id the queue knows and holds no longer is never held
again (`Moved.unheld`). A task's end records the result its runner returned, and a task that
is not retried, as a marked one is not, is held no more (`done_result`).

`Contraagent/Dispatch/Queue/Retried.lean` proves that a result the queue does not retry leaves
it. The queue retries a result by its stop alone: a running task that ends with a stop of
`retryOn` waits again, first in the queue, when the result is retryable, the task started one
attempt, no box of it is past its deadline and no cancel marked it. Every other result of a
task's end waits to finish, and so does the `cancelled` result of a queued task that a cancel
takes out of the queue. So of every `result` event in the log whose stop is not one to retry,
the queue knows the task's id and holds no task of it, queued or running
(`Reachable.unretried_unheld`), and a task it holds after a result of its id is one it retried,
with a stop of `retryOn` (`Reachable.held_retried`). Whether an ok outcome may have such a stop
is not the queue's to decide.

`Contraagent/Dispatch/Queue/Runs.lean` proves that the log shows the key of every running task
running (`Reachable.runs_logged`): of the events of the log that tell of a task of the key
starting, of its result, of its end or of its deferral, the latest is a start or a `continued`,
and a stop `asked` counts as an end (`runsIn`). The
queue reports a start as the task joins those that run, and a result, an end or a deferral only
of a key that no running task has, for it holds one task of each key (`KeysOnce`).

`Contraagent/Dispatch/Queue/Ended.lean` proves that a task's end follows its result
(`Reachable.endsRecorded`): of every `ended` event in the log of a result that is not `skipped`,
the log holds the `result` event of that result before it (`ResultFirst`), and of every `ended`
event, the `finished` event of its result. The queue reports a result as a task ends or as a
cancel takes it out of the queue, before it finishes the result; a result it finishes with no
`result` event is a skip, a deferral or a refused duplicate, and the latter two report no end.

`Contraagent/Dispatch/Queue/Grace.lean` proves when the time boxes let a task launch. The queue
makes the run's own box from the start the deadline counts from (`runBox`), and the end of the run's
grace window a grace after the later of the deadline and the clock's reading as the invocation
begins (`hardStop`, `hardStop_after`). A task launches exactly before the deadline of every box it is
held to (`closedBy_none_iff`, `unshielded_open_iff`). A task of a shield box is held to its innermost
shield box and the boxes inside it (`fromShield_shield`) and to the end of the grace window, not to
the deadlines of the boxes outside it nor to the run's (`shield_open_iff`), so an invocation that
begins past the deadline still launches it; from the end of the grace window on no task launches,
whatever time boxes it is in (`closed_bound`).

`Contraagent/Dispatch/Queue/Caught.lean` proves which box a deferral names and which box catches it:
the queue defers a task past a deadline in the name of the outermost box, of those it is held to,
whose deadline passed (`closedBy_names`); that box catches the deferral, a box named otherwise
passes it (`closedBy_caught`), and a deferral that names no box, by the run's grace window among
others, passes every box (`catches_unnamed`, `closed_caught`).

`Contraagent/Dispatch/Queue/Told.lean` proves the converse for every result but a refused
duplicate's (`Reachable.finished_told`): the log that tells of a result finished tells of its end
(`ended`) or of its task's deferral (`deferred`). The queue reports the end right before it
finishes the result, and reports a deferral before it settles the deferred result (`EndsTold`).

`Contraagent/Dispatch/Queue/Queued.lean` proves that a task's start, result, end and deferral
follow its acceptance (`Reachable.queued_first`): every event of the log that tells of a task's
start, its result, its end or its deferral follows one that tells of a task of the same key as
queued (`QueuedFirst`). A key goes in flight only as the queue reports a task of it queued, and
the queue reports a start only of a queued task, and a result, an end or a deferral only of a task
it holds, whose key is in flight (`KeysOnce`).

`Contraagent/Dispatch/Queue/Started.lean` proves that a task a pass starts runs after the pass
(`Reachable.pass_starts_run`): only a pass reports a start, every other function of the queue adds
no `start` event to its log (`QueueState.Calm`), and a pass moves a queued task to the running
tasks with its mark as it reports its start and takes no running task out after. No queued task is
marked, so each task a pass starts runs after it unmarked (`QueueState.StartsRun`).

`Contraagent/Dispatch/Queue/Idle.lean` proves that no slot idles. The queue's log
only grows, so a pass that reports nothing started and deferred nothing; when a slot
was free at such a pass, every queued task was held back (`Reachable.pass_quiet`):
it is not startable, because a task it comes after has not finished or it waits for
its retry, or what it needs is not free, or starting it would take what a task that
waits for room still needs.

`Contraagent/Dispatch/Queue/Asked.lean` proves what the queue does with a task that stopped to
wait for an answer (the stop `asked`). Its entry is queued again with the question it waits for;
a pass never starts an entry that waits, so every running entry that goes on after a question was
woken first (`Reachable.running_answered`, `pass_started`), and a waiting entry holds no slot and
no place under its kind's cap, which count running entries only (`Reachable.running_le` keeps its
statement), but keeps its claims and its conflicts, which a start counts (`held`, `apart`). As it
runs again it needs only a slot and a place under its kind's cap (`fits`); no time box, deferral
of the runner or endgame stands in its way, for those decide whether an attempt may begin. A waiting
entry waits for no retry and its dependencies are done, so once woken it is startable at any time
(`Reachable.waiting_ready`, `Reachable.startable_of_answered`). `wake` changes nothing but the mark
of the entries that wait for that question (`wake_fields`, `wake_tasks`, `wake_queued_same`), and
after it no entry of the key waits for that question (`wake_waits`). The marks the queue holds come
only from an `asked` end, and every other function keeps or drops them (`marks_pass`, `marks_done`,
`marks_done_asked`, `marks_wake`, ...). The loop waits for answers (`.answers`) only while nothing
runs, no retry is waited for, and every queued task waits for an answer, or for a task it comes
after, or is kept from beginning an attempt only by what the waiting tasks hold (`heldByWaiting`),
or by the starvation guard for such a task (`guardedByWaiting`, from a walk down the pass's order
that begins nothing, `guardHolds`), one of them for an answer (`waitsForAnswers`), or every queued
task's attempt goes on or is so held (`afterPass_answers`); while it waits, no task could begin an
attempt now (`waitsForAnswers_held`), so the run closes no question while a task the flow queued
could start (`PipelineState.closes_none_startable`); it
stops only with nothing queued (`afterPass_stop`), so never while a task waits for an answer. With
nothing running, a task held back only by what a task whose attempt goes on holds has what it needs
free of the running tasks (`free_of_none_running`), so it lets the run close. The give-up defers
only tasks that would begin an attempt and that more than the waiting tasks keeps back: its
`no_capacity` counts the running tasks alone, and its cycle spares a task the waiting tasks block
(`giveUpList_spares`); the loop gives up only when such a task is queued. A task whose attempt goes
on is never given up. A cancel of a queued task whose attempt goes on ends that
attempt once, with the stop `cancelled`: the log showed no result of the key since the attempt
began, and the cancel adds the attempt's result, numbered with the attempt, and no other
(`Reachable.cancel_goesOn_once`, in `GoesOn.lean`); a run that stopped `asked` after a cancel marked
its task ends the same way, never `asked` (`Reachable.done_asked_cancelled_once`).

`Contraagent/Dispatch/Queue/Ends.lean` proves that the queue ends. Every round of
the queue's loop, a pass and then another pass, a task's end, the end of a retry
wait, a give-up or the wake of a task that waited for an answer, takes at least one
from a count of what the held tasks may still do, but for seven for each task the
queue is newly given and three for each time a task stopped to wait for an answer
(`Round.lowers`, `askedCount`). So a run in which the queue is given a bounded number
of tasks, which ask a bounded number of questions, has a bounded number of rounds
(`Rounds.bounded`): from an empty queue, at most seven for each task and three for
each stop `asked` (`Rounds.from_empty`), whatever the tasks' results are and whenever
they end. A wait
that ends with no task ended is no round, so the theorem assumes nothing of how long
a task runs: it bounds what the queue does, not the time it takes.

`Contraagent/Dispatch/Flow/Keys.lean` proves, of the flow driver, that the queue is
given each key once, whatever flow code does with the key: creates its task twice,
waits for it in several flow calls, or names it again after its result was given
(`Reachable.sent_once`). A key the driver cancels on the queue is one it gave the
queue (`Reachable.cancels_sent`). Every function keeps what the driver gave the queue and
cancelled on it, adds to each at its head, and keeps the queue attached once it is (`Grows`:
`give_grows`, and one such theorem for each function). Only `add` gives the queue a key it
was not given before, of a key the driver did not queue and whose result it did not give
(`add_sent`); a wait for a key the driver queued, or a reader of one, gives the queue nothing
(`wait_sent`, `read_sent`), and every other function leaves what it gave as it was
(`give_sent`, `followUp_sent`, and one such theorem for each function). And when the driver
closes the flow calls that nothing will answer, no flow call waits for a task, and every
task the driver queued has given its result (`Reachable.stuck_waits_for_no_task`): what
it closes waits for something that no task answers. These hold of every record the driver reaches
(`Flow/Reachable.lean`): from the empty record, by any calls in any order. A Task
is created under a flow call only when the driver holds that flow call, which the
driver checks as it numbers the Task. A property of every record is proved for each
function, and then by induction on `Reachable`; `Flow/Frame.lean` says what each
function leaves as it was of the results, the rows and the questions (`Frame`).

`Contraagent/Dispatch/Flow/Calls.lean` proves that each flow call has numbers of its
own (`Reachable.calls_distinct`), and its id is those numbers joined by dots; that
the driver says a flow call still runs exactly when one does (`Reachable.alive_iff`);
that once the run is over and the driver has closed the flow calls that still
ran, none runs (`Reachable.none_runs_after_close`); and that giving the flow code a
result, a deferred one too, past the run's grace window as before it, closes no flow
call (`FlowDriverState.give_calls`), so the flow code that waits gets the deferral.
`Contraagent/Dispatch/Flow/Order.lean` proves that the result the flow code gets
next is, of the kept results of skipped tasks, the one whose key has the least place
in the first run (`next_least`). So a resume gives the flow code those results in
the order of the first run, whatever order they come in. With no skipped result kept,
the result given next is the one that came first (`next_oldest`).

`Contraagent/Dispatch/Flow/Readers.lean` proves what a reader (`async for item in pending`)
gives of the rows and the questions that a task sends while it runs. The driver gives them to
the flow code one at a time: those the poll found while the task ran, in the order the poll
found them (`kept`), and, before the task's result, each row and question the result counts
that was not given, in the order of the result's question positions (`owed`,
`FlowResult.asks`). What every reader gave is a first part of the rows and the questions of
its task in the order the driver gave them: each once, from the first, and no item that was
not given (`Reachable.reader_in_order`). The rows of a task are numbered from 0 in that order,
and so are its questions (`Reachable.rows_numbered`, `Reachable.asks_numbered`), so the rows
a reader gave are in their numbers' order, and so are its questions
(`Reachable.numbers_in_order`, `Reachable.asks_in_order`). This holds whatever the order of
other tasks' items and results, and of other readers of the same task: each reader reads the
items of one task in their order, as a process of a Kahn network reads its channel, and none
takes an item from another.

The driver gives a kept item before any result, the first kept first (`give_kept_first`). Of
the items a result counts that were not given, it gives question `n` once the result's
position of it is at most the rows given, or no row is owed, and a row only while the next
question's position is above the rows given (`give_owed_in_order`). No row or question of a
task is given after its result: one that waits to be given is of a task whose result was not
given (`Reachable.kept_not_done`), and once a key's result was given, `give` leaves it given
and gives no more of its rows and questions (`Reachable.give_done_rows_stay`). When the flow code first gets a
key's result, every row and every question that result counts was given before it
(`give_result_after_rows`, `asked_before_result`). While the next result owes an item, `give`
gives that item and keeps the result next (`give_row_keeps_next`), so the rows and the
questions of a task skipped on a resume come in order right before its result, in the order
of `next_least`.

A reader that ended gave every item of its task that was given, and its task's result was
given (`Reachable.ended_saw_all`). One that waits is open, gave every item given, and its key
is open (`Reachable.waiting_open`), so the driver never closes a flow call that waits for the
items of a task that runs (`Reachable.stuck_reads_nothing`). Flow code reads a reader in the
flow call that created it: a read in another flow call is refused, as the code raises
`RuntimeError`, and changes nothing (`nextItem_refused`), so a read that waits for an item is
one of that flow call and ends when that flow call is cancelled. The readers' ids are 0, 1, …
in the order flow code created them (`Reachable.ids_numbered`, `Reachable.ids_distinct`), so
`nextItem` acts on one reader.

Every question that got an answer was found by the poll or given to the flow code
(`Reachable.answered_given`). Flow code answers a question it was given: an answer to a
question given that got none is taken, once (`answer_taken`), and a second answer, or one to
a question that was not given, raises and changes nothing (`answer_refused`). A question that
comes while no reader of its task is open, and no open `Arrivals` has the task as a source
(`readsAsks`), is answered at once (`asked_unread`). `closeStuck` closes no flow call while a
task the driver queued is still to give its result (`closeStuck_waits_for_open`), as a task
that waits for an answer is: the run answers the questions such tasks wait for before
(`PipelineState.Reachable.no_deadlock`).

`Contraagent/Dispatch/Flow/Outcomes.lean` proves the driver's laws of a wait for the outcome of a
notice (`awaitOutcome`, `await sent`). The wait ends at once when the run knows the
outcome (`awaitOutcome_known`); else the driver marks it (`awaitOutcome_waits`), as it marks a
wait for a result. The mark goes when the run tells the driver that it knows the outcome
(`decided`, `decided_unwaits`), and when the flow call is cancelled: by its Task's cancel, by
`closeStuck` or as the run ends (`cancelled_unawaits`, `closeStuck_unawaits`,
`cancelRest_unawaits`). No other call of the driver adds a mark (`Unawaited`,
`awaitOutcome_marks`, and one such theorem for each call). A wait for an outcome changes nothing
else of the driver (`OutcomesOnly`). An answer, and a question the poll finds once it is kept,
change only what the driver holds of the questions (`AsksOnly`: `answer_only`, `asked_only`).
`notify` numbers a notice flow code sends among the notices its flow call sent the task, from 0,
and changes nothing else (`CountsOnly`, `notify_only`). So every other theorem of the driver holds
with these calls as without them.

`Contraagent/Dispatch/Flow/Results.lean` proves, of every record the driver reaches whose
queue gave it at most one result of each key, that every result given to the flow code counts
no row that was not given to it (`Reachable.results_after_rows`). It does not hold of every
record: a second result of a key whose result was given is given at once, whatever rows it
counts. A queue accepts a task of a key whose task finished before, so the driver alone does
not give each key's result once; a run does (`Pipeline/Pipeline/Results.lean`, below).

`Contraagent/Dispatch/Flow/Settles.lean` proves that a run does not wait for what
nothing will answer. When the driver closes the flow calls that nothing will answer
and they have their turn, no flow call runs after the settle, whatever their code
does with the cancellation: one that goes on to wait again, for a task, a reader or an
`Arrivals`, is ended by the driver (`settle_ends`).

`Contraagent/Dispatch/Flow/Work.lean` proves that the driver counts what it gives: a `give`
that gives the flow code a row, a question or a result raises `gives`, the results, the rows
and the questions given, by one, and one that gives nothing leaves it as it was (`give_gives`);
the driver keeps one count of rows and one of questions for each key
(`Reachable.rowKeys_once`, `Reachable.askKeys_once`), and no other function changes what it
counts. So a bound on `gives` bounds the driver's own work.

`Contraagent/Dispatch/Flow/Arrivals.lean` proves what an `Arrivals` gives, through which flow code
reads the items of several sources in the order they arrive, in every record the driver reaches
(`Reachable.arrivalsHold`). A source is a task, which gives its rows and its questions as the task
sends them and then its result; the outcome of a notice flow code sent a task, which the driver
gives as the run tells it that it knows the outcome (`decided`); or a deadline flow code made
(`ArrivalSource.deadline`), which the driver gives once the clock passes its time or the record of
an `Arrivals` names it (`due`). An item of the record of a shape the driver does not give is no
next item of any source (`ArrivalItem.wellFormed`). While an `Arrivals` follows its record, what it
gave is the record's first items (`Reachable.follows`), so one that followed its record to its end
gave the record, whatever order the driver gave the items in (`Reachable.oracle_determines`,
`oracle_determines`). Every item it gave was given to the flow code and is of one of its sources: a
row, a question or the result of a task it has as a source, or an outcome or a deadline it has as a
source (`Reachable.taken_given`); it gave none twice (`Reachable.taken_once`). The rows of each task
it gave are numbered 0, 1, … in the order it gave them, and so are the questions of each task
(`Reachable.rows_in_order`), so it gave the first of them in the order the driver gave them, as a
reader of the task does.

An item an `Arrivals` gives is, while it follows its record, the record's item at its place,
available from the record: given to the flow code, and of known content. A result, a row or a
question is of known content when its task's result is a skipped one; a row, also when the run
carried it into the life that began in the current invocation; an outcome, when it is of the notice
the record marks. Once the `Arrivals` no longer follows its record, the item it gives is the first
item the driver gave that is the next of one of its sources, which it did not give, and the driver
records it with its place (`Reachable.nextArrival_item`). A read that waits while the `Arrivals`
still follows its record waits for the record's item at its place: a row the run carried that was
not given, or any other result, row or question of a task that did not start in the current
invocation, and either way of a task that gave no result, so the task is open; or an outcome or a
deadline that was not given (`Reachable.waits_undecided`). Every `Arrivals`
that waits has a task source whose task is open, or an outcome or a deadline source that was not
given (`Reachable.arrivals_wait_open`), and a deadline not given keeps the driver from closing any
flow call as stuck (`closeStuck_pending`). So when the driver closes the flow calls that nothing will
answer, and the task of each outcome not given that an `Arrivals` has as a source is open, no
`Arrivals` waits, and those of the flow calls it closed no longer wait (`Reachable.stuck_arrivals`).
The driver does not know that the task of a notice answers its outcome; the run gives that
hypothesis (`Reachable.closeStuck_arrivals`, below). Closing an `Arrivals` cancels the task of each
task source whose result it did not give, that has a creator and that nothing waits for any more,
and nothing else, each once and each a task given to the queue; an outcome or a deadline source
cancels nothing (`Reachable.closeArrivals_cancels`). The end of a flow call cancels nothing by
closing its readers and its `Arrivals` (`endCall_cancels`). `Contraagent/Dispatch/Flow/LetsGo.lean`
proves that a flow call that returns lets go of the `cancelUnawaited` tasks it created or waited for
as one that is closed does: its end makes the same cancels (`endCall_returned`). A flow call's id and
a number name one `Arrivals` (`ArrivalsAgree.distinct`), for two flow calls of one id have one path
(`FlowCallPath.id_inj` in `Flow/Calls.lean`).

`Contraagent/Dispatch/Flow/Deadlines.lean` proves how the deadlines arrive: the clock is an input
the run reads (`tick`); at a reading, each deadline whose time passed and that was not given is
given in that step (`tick_gives`, `tick_given`), and none before its time (`tick_passed`), and each
`Arrivals` that waits with it as a source is woken in the same step (`tick_wakes`); one given is not
given again (`tick_once`). While an `Arrivals` follows its record, the record gives the deadline it
names at its place, with its mark, without the clock (`dueRecorded_named`, `dueRecorded_gives`);
both give through `due`, which notes the reading or its absence (`due_gave`,
`FlowDriverState.dueGiven`); each deadline once (`freshDeadlines`).
`Contraagent/Runs/Arrivals/Record.lean` proves what a reader reads of the arrivals log: rows of
other `Arrivals` change nothing (`recordAfter_none`, `recordAfter_filter`, `recordAfter_own`), the
rows read after others go on from the record they leave (`recordOf_append`), and once the record of
an `Arrivals` ends at a place, for the row there is missing or is a line that is no row, every later
row of it is skipped (`recordAfter_skips`, from `recordAfter_past`).

`Contraagent/Dispatch/Flow/Places.lean` proves where the driver records the items of an `Arrivals`:
the rows it recorded of one `Arrivals` are the items it gave from the place where it left its record,
one at each place and in order, and before that place it gave the record's first items
(`Reachable.rowsLaid`). A row the driver records is past each row it recorded before of the same
`Arrivals` (`RowsLaid.newest`, `Reachable.nextArrival_rowsStep`), and what a reader reads of the
record and of the first rows of an `Arrivals` is what it gave up to the place of the next row
(`RowsLaid.recordAfter_take`).

`Contraagent/Dispatch/Flow/Started.lean` proves what the run's word that a task started does, and
what wakes an `Arrivals`. Only `started` adds a key to those the driver holds as started
(`create_startedKeys`, `give_startedKeys` and one such theorem for each call, `started_keys`). The
next read of an `Arrivals` would not wait, whatever marks the run answers (`goesOn`), when in the
order its items arrive an item given is the next of one of its sources or every source ended
(`liveGoes`), and, while it follows its record at an item the record names, that item is not the
next of one of its sources or the read waits for it no more (`recordDecided`): of a result or a
question, its task started in the current invocation or its result was given; of a row, its task's
result was given, or its task started and the row was given, for a row the run carried waits until
it is given; of an outcome or a deadline, it was given. Such a read does not wait
(`goesOn_not_waits`). In every record the driver reaches, an `Arrivals` that waits is not such an
`Arrivals` (`Reachable.waiting_woken`): what a read of it decides by changes only at a give of an
item of a task it has as a source, at the give of an outcome or a deadline it has as a source, at
the run's word that such a task started, or as a source joins it, and each of these wakes it
(`Reachable.waits_decided`, `Calm`, `Calm.decided`, `Calm.due`).

`Contraagent/Dispatch/Flow/Reads.lean` proves what flow code gets of an `Arrivals`, as
`contraagent.arrivals` tells it. A read in a flow call other than the one that created it is refused
and changes nothing (`nextArrival_refused`). A source it cannot take, for it is not open or the
source may not join it (`fits`), is refused and changes nothing (`addSource_refused`); one it can
take joins it, after its sources, and wakes it (`addSource_joins`). Its iteration ends exactly once
every source of it ended: of each task it has as a source, it gave the result and every row and
every question given, and it gave each outcome and each deadline it has as a source
(`Reachable.nextArrival_ended_iff`). One that gave as many items as its record holds, or was given
no record, gives its next item in the order its items arrive (`nextArrival_past`); one that follows
its record at an item that cannot come from the record chooses anew in that order
(`nextArrival_anew`). The run's word that a task started wakes each `Arrivals` with the task as a
source (`started_unwaits`), and one that follows its record at a result, a row or a question of
that task that the run did not carry chooses anew (`started_leaves`); not at the outcome of a
notice to the task, which the start does not decide.

A run therefore ends when its flow code creates a bounded number of tasks and of flow
calls, and each kind that declares emitted rows caps them (`max_emitted`). A run bounds
the results and rows the driver gave flow code, the queue's poll and the queue's rounds by the
tasks the graph made and the caps (`Reachable.work_bounded` in `Pipeline/Pipeline/Work.lean`,
below), and each settle
after that ends the flow calls or brings new work (`Reachable.settles` in
`Pipeline/Pipeline/Settles.lean`). With no cap, a task may emit rows for as long as it runs,
so its rows are not bounded, and neither are the driver's work and the run.

`Contraagent/Routing/Router/Breaker.lean` proves, of the breaker, that a 429 changes
nothing when it comes from a launch on the primary that is no probe
(`rateLimited_no_probe`) or from a hop that is neither the primary nor the hop in
force (`rateLimited_other_hop`); that after the task picked as the probe, every
task is picked the hop in force until the cool-off has passed again
(`pick_after_probe`); and that an exhausted chain stays exhausted.

`Contraagent/Routing/Capacity/Room.lean` proves that while no running task holds
memory, a name that no task holds admits at least one task, whatever the host reads
(`allowed_one`): a queue with nothing running always finds room for a task whose
capacities the host sizes.

`Contraagent/Routing/Pool/Rest.lean` proves, of a credential pool, that the member
a pick gives does not cool down on the model and is not excluded (`pick_rested`),
and that a member that answered 429 on a model is not picked for that model until
its wait has passed (`pick_after_rateLimited`).

`Contraagent/Routing/Quota/Rests.lean` proves, of the credential rests, that a
credential refused on a coding agent and a model rests there in every state the run
reaches after, for a task of any kind (`Steps.refused_rests`); that a rest the quota
rule gave an end holds to that end, whatever the readings and the rule say meanwhile
(`judge_ruled`); and that a credential with no reading, no rest of the rule in force
and no refused launch does not rest (`memberRest_unread`).

`Contraagent/Routing/Plan/Money.lean` proves each refusal of the caps of money exactly when its
condition holds. No cap of money refuses a route on a flat-rate login (`moneyProblem_flatRate`),
and with no cap of money none is refused (`moneyProblem_uncapped`). On a credential whose table
declares its billing, the caps refuse a route or not whatever its backend says of the credential
(`moneyProblem_declared`). On a metered credential a route
is refused because its coding agent reports no cost exactly under a spend cap, the task's or the
run's (`noCost_iff`); because each call reports a cost of 0, or one the agent's prices do not give,
exactly under any cap of money when the first refusal does not take it (`zeroCost_iff`); and because
its kind has no cost cap to reserve exactly under the run spend cap, with neither `max_spend_usd`
nor `max_budget_usd`, when neither other refusal takes it (`uncapped_iff`). So a route is refused on
a credential exactly when the credential is metered and a cap could not count what a launch costs
(`Uncounted`) or the run spend cap could not reserve it (`Unreserved`) (`refused_iff`). A route is
refused for the first of its credentials, its own or a pool's members in order, that is refused
(`routeMoneyProblem_iff`), so exactly when one of them is (`route_refused_iff`), and a route all of
whose credentials are flat-rate logins never is (`route_flatRate`).

`Contraagent/Execution/Runner/Ends.lean` proves that an attempt ends: on a chain
with no two hops of one identity, its walk gives a result within twice the chain's
hops and one more round, whatever its launches give, whichever credentials rest and
whatever other tasks do to the breaker (`runWithFailover_ends`). Each round launches
once at most, so that bounds the launches of an attempt. The chain of every router
has no two hops of one identity (`chainOf_distinct`).
`Contraagent/Execution/Runner/Deferred.lean` proves that an attempt ends deferred
only when it launched nothing, having passed over every hop it could take, one of
them resting on its quota, or finding the run spent out under its run spend cap, as a round
began or at the round's reservation (`runWithFailover_deferred`); and that `deferral`, which
the queue asks before it starts a task, says what the attempt's first round would
(`choose_deferral`). The first holds of launches that end with a stop of a launch
or as a partial result, and `Contraagent/Backends/Launch/Own.lean` proves that none
of those stops is one of a task that was not launched: `deferred`, `skipped`,
`cancelled` or `duplicate_key` (`launchStops_not_own`).
`Contraagent/Backends/Launch/Spend.lean` proves that a task whose every launch asks its
spend cap first and is settled with what it reported spends at most its cap and one overshoot
(`Launches.spent_le`, `spent_le_cap`). A launch that reported its cost is charged that cost; one
whose cost is not known is charged its cost cap, so it truly cost at most what it was charged and
the overshoot (`settle_truth`). The overshoot is how far one launch may go past the
cost cap it was given, the cost of one API call of its own model, or one subagent it waits for, whose cost comes as that subagent ends, since a coding agent reads its cost after
each call and a launch under a cost cap stops the moment some of its spend's cost is not known. The overshoots of several launches do not add up: a launch is admitted only while
the task spent less than its cap, and its cost cap is what the task may still spend
(`limit_le_remaining`). With no cap, every launch is admitted under its own cost cap, as
before (`uncapped`).
`Contraagent/Execution/Runner/Spend.lean` proves the same of the runner: each launch of an
attempt began while the task had spent less than its cap (`runWithFailover_begun`), the
attempt leaves the task at most one overshoot past its cap (`runWithFailover_spent`), no
fresh attempt follows one after which the task spent its cap (`again_afterSpend`) or the run
its run spend cap (`again_afterRunSpend`), and the attempts of a task together keep to the cap
and one overshoot (`attempts_spent`), whatever their launches give, whatever other tasks do to
the breaker and whatever the run spend cap answers.
`Contraagent/Backends/Launch/RunSpend.lean` proves that the run spend cap holds, but for one
overshoot of each launch that may hold a reservation at once. Whatever the order in which the
launches of a run reserve and settle (`RunSpend.Steps`), each settled round truly costing at
most its reservation and the overshoot `δ` and reporting that cost or none, and at most `m`
reservations held at once, what the run spent stays at most the larger of what it spent as it began
with no reservation held and the cap with `m` overshoots (`Steps.spent_le`, `spent_le_cap`). A
settle charges what the round reported, or, when its cost is not known, the round's reservation
(`charge_known`, `charge_unknown`), so a round's true cost is at most its charge and `δ`, and is its
charge when it reported one (`truth_le_charge`). The proof follows what the run has committed:
what it spent, and each reservation held with `δ` (`Steps.committed_le`). A settle does not raise
it; a grant is at most what is free, and reserves all that is free only while no other launch
holds a reservation (`reserve_le_free`), so a grant raises it to at most the cap and `δ` for each
reservation then held. A grant is at most the launch's need (`granted_le_need`), and a launch's
cost cap under a grant is above none of its own, what the task may still spend and the grant
(`Spend.limitUnder_le_own`, `Spend.limitUnder_le_remaining`, `Spend.limitUnder_le_grant`). Once
the run spent its cap, nothing is granted and nothing changes (`reserve_spentOut`,
`Steps.none_after`); with no cap, every launch is granted with no amount (`reserve_uncapped`).
A round whose launch started no process reports a cost of 0, so its settle charges nothing and
gives its reservation back, a step of `Steps` whatever its reservation (`settle_unstarted`,
`Steps.settle_unstarted`).
`Contraagent/Backends/Launch/Grant.lean` proves each answer of a reservation as the documentation
gives it. A need that fits in what is free, which is above 0, is reserved whole (`reserve_fits`).
A need that does not fit, a need of `none` among them, waits while another round holds a
reservation and changes nothing (`reserve_waits`), and while none does, it reserves all that is
free (`reserve_all`). A round waits exactly then (`reserve_waits_iff`), so it waits only while
another round holds a reservation (`reserve_unheld`), and a reservation finds the run spent out
exactly when the run spent its cap (`reserve_spentOut_iff`). A round that reserves the cost cap
`Spend.limit` gives its launch runs under a cost cap equal to its grant
(`Spend.limitUnder_reserve`). A round with no cost cap is granted only while no other round holds
a reservation, and then holds all that is free, so every other reservation waits until it is
settled: the launches of a kind with neither `max_spend_usd` nor `max_budget_usd` would run one
at a time (`reserve_none_alone`).
`Contraagent/Backends/Launch/Reported.lean` proves that a round whose cost is not known is charged
what it was granted by the run (`RunSpend.unknown_charges_grant`), and the same by its task, for its
cost cap is that grant (`Spend.unknown_charges_task`); with no run spend cap the run charges it 0
(`RunSpend.unknown_uncapped`). What a launch reports it cost with its coding agent's subagents is a
cost exactly when its own session and every subagent reported one, and then their sum
(`withChildren_eq_some`), what they truly cost together (`withChildren_truth`); it is not known when
any of them is not (`withChildren_eq_none`).
`Contraagent/Backends/Launch/Charged.lean` proves what a round is charged. A credential is
metered or a flat-rate login as its table declares, whatever its backend says
(`isMetered_declared`, `isMetered_metered`, `isMetered_flatRate`), and as its backend says when the
table declares nothing (`isMetered_undeclared`). A round on a flat-rate login reports a cost of 0, whatever its coding agent reported (`charged_flatRate`), so its settle
charges the run nothing (`RunSpend.settle_flatRate`) and its task nothing (`Spend.settle_flatRate`);
it reserves 0 of the run spend cap, leaving what the run holds in reservations as it was, and is
granted while the run has something free, as a round whose need fits is (`Spend.reserve_flatRate`);
and it runs under no cost cap (`Spend.costCap_flatRate`). A round on a metered credential reports
what its coding agent reported (`charged_metered`), so its cost is not known exactly when the agent
reported none there (`charged_eq_none_iff`), and it reserves and runs under the cost cap of its own
and its task's spend cap (`Spend.reserve_metered`, `Spend.costCap_metered`).
`Contraagent/Execution/Runner/RunSpend.lean` proves the same of an attempt: every hop it
launched was launched in a round that did not find the run spent out as it began and whose
reservation was granted (`runWithFailover_granted`); an attempt whose first round finds the run
spent out as it begins ends deferred with cause `run_spend` and leaves the breaker as it was, so
a task that launches nothing takes no probe (`runWithFailover_runSpentBegun`); an attempt whose
first reservation finds the run spent out launches nothing (`runWithFailover_spentOut_first`),
and when it reached that reservation it ends deferred with cause `run_spend`
(`runWithFailover_runSpent`); and no fresh attempt follows a deferred one, which the journal does
not get (`again_deferred`, `attemptsFrom_deferred`).
`Contraagent/Execution/Runner/Attempts.lean` proves that the runner journals its kind's
`retries` attempts of a task at most, those a fresh attempt follows (the task's result, its
last attempt's, is the queue's to journal as it ends the task), that it ends with a result, and
that the runner journals no deferred attempt. An attempt whose last launch ended its turn while
the task's life held a question whose answer no session was handed ends with the stop `asked`
(`AttemptResult.waiting`): no fresh attempt follows it, and the runner journals nothing more (`again_asked`,
`attemptsFrom_asked`); once the answer came, that attempt goes on (`RetryConfig.continued`), and
it and the attempts after it keep within `retries`, ending with a result (`continued_journaled`).
The round that goes on is a run of the attempt that `continued` is given: its checks, which the
code makes as of any round of the attempt's walk on its route, are outside the description (below).

`Contraagent/Execution/Services/Once.lean` proves, of a run's services, that in
every state the run reaches, the service a claim name stands for runs once at a time:
`services.jsonl` shows as many stops of the name as starts that went well, and one start
more exactly while the service is up (`Reachable.one_at_a_time`); that a service whose
start raised fails each task that claims its name, and starts nothing, until the cool-off
has passed (`acquire_resting`); that a task starts no service once the run's end closed
them (`hold_closed`); and that the run's end leaves no service up (`close_none_up`), with a
stop for each start that went well, a restart's too (`Reachable.close_stops_each`).
`Contraagent/Execution/Services/Order.lean` proves that the run's end stops the services in
the reverse order of their starts: the stops it writes, the latest first, are the services
the log shows up, the earliest started first, a restart counting as a start
(`Reachable.close_reverse`). `Contraagent/Execution/Services/Restart.lean` proves what a
restart (`restart_service`) does: while the run is not ending, it stops the service when it
is up, before it starts it again as the latest started, and answers the address its start
gave (`restart_gave`), whether the service rested or not; a start that raises fails the
restart and leaves the service down and resting (`restart_raised`); a name that stands for
no service and a run that is ending change nothing (`restart_noService`, `restart_ending`);
and the run's end stops the service a restart started (`Reachable.restart_ends_with_run`). `Contraagent/Execution/Services/Told.lean` proves that the stop of a service reads the cause
that `services.jsonl` records with it (`service_stop_cause`): in every state the run reaches,
the causes the stops were given, with their services' names, are the recorded stops, in the
same order (`Reachable.told_recorded`).

`Contraagent/Execution/Run/Starts.lean` proves where the run's deadline counts from, as
`deadline_from` chooses, over the starts each run start writes (`RunStarts.opened`): fixed on the
chain's first invocation (`chain`), every run of a chain of runs counts from the first start of the
chain's first run (`Chained.chain`); fixed on the run's (`run`), each run counts from its own, through
every resume of it, whatever run it resumes from (`Own.run`); fixed on each invocation
(`invocation`), each invocation counts from its own (`countsFrom_invocation`).

`Contraagent/Execution/Run/Skip.lean` proves, of a resume, that a task is skipped
exactly when its key's last row is ok and not `partial`, holds the fingerprint the task
is judged by, the task's `on_resume` is not `runAgain`, its output reads, no attempt of it was
cut by the run's end, and its row names no life of the task's emitted rows or one whose
count is known (`resumeSkip_sound`, `resumeSkip_finished`). A finished attempt's result
is final: the resume does not read what the row says of the notices and answers the
recorded life was handed, and skips the same tasks and names the same reasons whatever
it says (`resumeSkip_ignores_notified`). A task whose row names a life of its emitted rows that
has no `ended` row, because a write was cut or the disk was full, is never skipped
(`emittedCut_reruns`): the count of its rows is not known. When nothing else
runs it again, it runs again for that reason (`resumeSkip_emittedCut`); an attempt
that the run's end cut and an output that does not read are named before it. A skip
stays a skip when the counts it reads keep each count it read
(`resumeSkip_counted`), as they do while the emitted rows logs grow. The history of a
file that tasks fill in is that file's own: the rows of tasks that fill in another file
change nothing in it (`leftDigests_own_file`). The digest of a fingerprint is asked of
the surroundings, so the first says "the same fingerprint", and what that means for the
task's work rests on SHA-256.

`Contraagent/Runs/Files/Whole.lean` proves, of a run's log, that a complete line stays
as it is (`append_keeps`); that an append that is not cut adds its rows as whole
lines, also after a write that was cut, whose line it ends first (`append_whole`), so
every row of such an append is read after any appends that follow (`whole_read`); and
that every line read is a row an append was given, or the first bytes of one whose
write was cut (`Reachable.read_given`), also after a run ended the line with no end as it
opened. `Contraagent/Runs/Files/Ended.lean` proves what that end does: the log then has no line
with no end (`endLine_tail`), what the run reads then stays the first lines of every later read,
after any appends, cut or not (`endLine_appends`), and appends written whole add their rows after
those lines and nothing else (`endLine_appends_whole`). So a count of the lines read as the run
opened, and one more for each row it appended whole, is the count of the lines a later read
reads. Left to the next append, a line whole but for its newline would become a line only then,
after the lines counted. `Contraagent/Runs/Files/Rows.lean` proves, of the rows a reader parses of a log's complete lines
in a format whose rows' lines hold no newline and whose cut lines parse as none, that every row
read is a row an append was given (`Reachable.rows_given`), every byte of its line in the file
(`Reachable.rows_whole`); that appends written whole to a log whose last line is ended add their
rows after the rows it read (`rows_append_whole`); and that an append of a row, cut or not, then
the end of the line it left, reads the rows the log reads once its own line is ended, and the row
when every byte of the append but its last newline reached the file (`rows_append_endLine`).
A write is cut by a full disk or by a host
that lost power. A reader that rests on a log reads it as empty only when there is no
file or its file has no complete line: a file it cannot read is not empty
(`Found.read_nil`). `Contraagent/Execution/Journal/Recorded.lean` puts this with the
resume: a resume skips a task only on a row the run recorded for the task's key, ok
and not `partial`, never on what a crash left in the file
(`resume_skips_recorded`); and a row appended whole is among the rows a resume reads,
whatever a cut write left before it (`recorded_read`). Both assume of a row's line
that it holds no newline and that its first bytes alone do not parse as a row, as a
JSON object does not. A task whose attempt the run's end cut is not skipped
(`unfinished_not_skipped`): the attempt left its in-flight marker and no row, so the
task's last row is of an earlier attempt, and its output file may hold what the cut
attempt wrote. A marker that does not read counts as placed after every row when a row has its key
(`readMarker`), so its task is one of these (`unfinishedKeys_after_every_row`); one whose key no
row has gives nothing, for a file name does not give its key back, and its task has no row to be
skipped on; and a journal that cannot be read
gives no rows to skip by (`foundRows_nil`).

`Contraagent/Runs/Spend/Read.lean` proves, of the spend log's rows, that a `reserved` row
appended adds its reservation, and a `charged` row appended settles the last reservation of its
key, which is every reservation of its key when no key holds two (`unsettled_reserved`,
`unsettled_charged`, `unsettled_charged_of_nodup`); that of rows no prefix of which leaves two
reservations of one key unsettled (`UnsettledOnce`), a reservation is unsettled exactly when a
`reserved` row holds it and no `charged` row of its key follows that row (`mem_unsettled`); and
that, whatever the rows, what a resume appends, the latest reservation first, charges each
unsettled reservation at its amount, as a round whose cost was not known, and leaves none
unsettled (`spentOf_chargeUnsettled`, `unsettled_chargeUnsettled`). In every state a
run reaches, its rows are such rows (`SpendKept`). A resume that cannot
append its charges does not begin (`Run._open_spend`), so no round settles a reservation it
left unsettled.
`Contraagent/Runs/Spend/Charges.lean` proves that rows whose `charged` rows charge as settles do,
a round whose cost was not known at the reservation of its key, and under a cap each settling a
reservation (`ChargedAsSettled`), stay so as a `reserved` row, such a `charged` row or the charges
of a resume are appended; and that, when each round cost what it reported, if it reported a cost,
and at most its reservation and `δ` (`Spends`), what the rounds of such rows truly cost together
is at most what the rows charge and `δ` for each round whose cost was not known (`truthOf_le`).
`Contraagent/Runs/Spend/Lost.lean` proves what a resume counts after a `charged` row that a full
disk refused while the run went on, which the description of a run leaves out. Of rows that a run
under a cap would have written, the rows without that row leave the round's reservation unsettled,
whatever rows follow, a later round of the same task among them (`lost_unsettled`), so a resume
counts the round at its reservation in place of its charge (`lost_counted`); with no cap it counts
nothing of the round (`lost_uncapped`).
`Contraagent/Runs/Spend/Total.lean` proves, of what launches cost together (`CostTotal`), that a
total is known exactly when every part is (`sum_known_iff`), that its cost is the sum of the costs
reported (`sum_cost`), that totals add up in any grouping and order, over hops, rounds, attempts or
tasks (`add_assoc`, `add_comm`, `sum_flatten`, `sum_perm`), and that the total of rounds that each
reported their cost or none is what they cost when it is known, and else a lower bound of it
(`total_of_reports`).

`Contraagent/Runs/Notices/Once.lean` proves, of a task's notices, in every log they reach
by any sends, takes, closes and reopens, in any order, from any senders and sessions and
under any caps, also from hooks that run at once. The numbers handed to a session increase
(`Reachable.handed_increasing`), so none is handed to it twice (`Reachable.handed_nodup`).
Each was handed in a life it is eligible in (`Reachable.handed_eligible`), so a notice of
flow code is never handed in a life after the one it was sent in (`Reachable.no_stale_flow`).
Of the notices eligible in the current life, a session was handed the first ones, in the
order sent, none passed over for a later one (`Reachable.handed_prefix_life`); in the first
life these are the first notices sent (`Reachable.handed_prefix`). A session first handed
notices in the current life, as a fresh hop or attempt is, was handed only such notices
(`Reachable.handed_prefix_fresh`). Every prefix of a log the notices reach is one they reach
(`Reachable.prefix`), so all of this holds of each earlier life as it ended. A session that
takes holds every notice eligible in the current life (`take_all`), so a fresh hop or
attempt is handed, as its first round begins, the notices of its life that the sessions
before it were handed (`start_holds`). Once the current life ended, no notice is sent or
handed (`send_closed`, `take_closed`) and a Python task's iteration ends (`ask_ends`), so a
cancel lets its function return (`ask_close`); a new life accepts notices again
(`reopen_opens`, `send_reopen`). Notices keep the agent working, when it would stop, at most
once for each notice sent (`Reachable.final_bounded`). In the first life, `closed` is
whether the log holds a `closed` row, and a session's pending notices are all those sent
that it was not handed yet, of either sender (`closed_first_life`, `pending_first_life`).

`Contraagent/Runs/Notices/Caps.lean` proves that a notice that is sent passed every cap it
was sent under (`send_accepted`), that a refused notice is not numbered, so no session is
handed it (`refuse_sentCount`), and that a refusal of flow code's notice is recorded with
its reason (`send_refused`) and with no more of its text than `maxLength` characters
(`recorded_cap`). When every send of a life passes the cap `maxNotices = some m`,
the life holds at most `m` notices (`Capped.held_le`).

`Contraagent/Runs/Notices/Outcome.lean` proves what a notice of flow code (`Notices.notify`), which
always has an id (`NoticeId`: a name, or its position), promises flow code, of every log the
notices reach. An id takes effect once in a life: for each life and id, at most one `sent` row of that life holds the id
(`Reachable.once`). The second send of an id and a text in the life whose notice of the id took
effect adds no row and gives the first send's ticket (`notify_repeat`); a send of the id with
another text is refused `reused` and recorded with the id (`notify_reused`); and a send whose id
the life of a skipped task's record holds, of the same text, gives that notice's ticket and adds
no row (`notify_skipped`). A ticket names a notice of flow code of the life the send named, or a
refusal, which numbers nothing (`notify_ticket`, `notify_unnumbered`). The outcome the log gives a
ticket (`Notices.outcome`) is `handed` exactly when a `handed` row of the notice's life names its
number (`Reachable.outcome_handed`), `untaken` exactly when no row hands it and its life ended
(`outcome_untaken`), and a refusal's own reason for a refused ticket (`outcome_refused`). An
outcome, once decided, stays as the log grows, by any change of the log and by a resume's cut row
and close (`Reachable.outcome_final`, `Reachable.notify_final`). It is decided only by a row that
hands the notice or by the row that ends its life, `closed` or `reopened`, so these are the steps
that wake a reader who waits for it (`Reachable.outcome_decided`); and once its life ended, every
notice of flow code has an outcome (`outcome_ended`, `close_decides`). On a closed log a send
adds no `sent` row (`notify_closed_unsent`).

`Contraagent/Runs/Notices/Notified.lean` proves that `notified`, which the run records in a
task's journal row for the monitor, is whether the log holds a notice of flow code sent in the
current life (`notified_iff`). A take, a close and a refused send leave it as it was, a send of flow code
that is not refused sets it, and a new life clears it (`notified_take`, `notified_close`,
`notified_send`, `notified_reopen`). In every log the notices reach, when `notified` is
false, every number handed to any session at a row of the current life is the number of a
person's notice (`Reachable.handed_person`).

`Contraagent/Runs/Notices/After.lean` proves what the rows that follow a log `G` hand when
`G` ended its life, as every log has as a resume begins. Every change of the log keeps each row
after `G` that hands a session something, notices at a point (`handed`) or an answer through the
tool `ask` (`answered`), and the log's current life unless it ended, of a life that began after
`G` (`After`), so a notice that `G` holds and that a row after `G` hands is a person's
(`HandedAfter.person`).

`Contraagent/Runs/Notices/Answers.lean` proves, of the answers to the questions a task's coding
agent asks, in every log the notices reach, also by answers and the handings of them, that no take
hands an answer, at any point, so no hook hands one and no round of a Python task's iteration does
(`take_plain`, `Reachable.handed_plain`). An answer is handed only by the tool `ask`, as an
`answered` row, and only an answer of flow code sent before that row, in the row's life, while that
life went on: to a session of the life that asked (`Reachable.answered_own`). So every number a
row hands, a notice or an answer, is of a notice sent before the row (`Reachable.handedBy_sent`).
The tool records the
handing of each answer to each session once (`Reachable.answers_handed_once`). An answer names its
question by the life of the emitted rows log it was asked in and its number, since the lives of
the two logs are counted apart. A life holds one answer of each question, one emitted life and
number, at most (`Reachable.answered_once`), for a second answer to a question the life answered
changes nothing (`sendAnswer_again`). An answer to a life that ended is refused and recorded with
its question (`sendAnswer_ended`), and none is handed once the life ended (`handAnswer_closed`). A
life that holds an answer is one that flow code sent a notice (`notified_of_answer`), so the
journal row of an attempt of that life says `notified`, which the monitor shows. While the life goes on and holds an answer
to a question, the tool hands it as it asks (`handAnswer_found`). The tool hands a session only an
answer that names the emitted life and the number it asks for (`handAnswer_names`), so an answer
to a question of an earlier emitted life, which a notices log the run could not close keeps in its
current life, is never handed for a question of a later emitted life with the same number. A new
session is told only answers of its life that a session was handed, to questions of its emitted
life, one of each question (`toldAnswers_own`, `Reachable.toldAnswers_once`).

`Contraagent/Runs/Emitted/Numbered.lean`, `Runs/Emitted/Lives.lean` and
`Runs/Emitted/Ended.lean` prove, of a task's emitted rows, what the file holds in every log
they reach by any begins, emits and finishes, in any order. The numbers that the emitted
rows of a life hold, in the order of the file, are 0, 1, …, n − 1, n the rows of the life
(`Reachable.seq_numbered`). An emit that is not refused answers the number it writes
(`emit_number`), and every change appends to the file, so a reader of any life reads
afterwards the rows it read before, with any new ones after them (`Later.rows_prefix`,
`Later.numbered`). A `began` row names a life after the current one, the life the task's
notices log gives, so lives begin in the order of their numbers and none begins twice
(`Reachable.began_after`, `Reachable.began_once`); a begin that is not refused leaves the life it
names current (`begin_current`). An `emitted`
or an `ended` row names the life of the last `began` row before it
(`Reachable.emitted_current`, `Reachable.ended_current`). A life holds at most the rows and
questions together that its cap allows when every emit and question into it passed that cap
(`Reachable.capped`). A life has at
most one `ended` row, and its count is the number of rows the life holds
(`Reachable.ends`, `Reachable.ended_count`), and no later row of the file names that life
(`Reachable.none_after_ended`). A resume gives the flow driver the number of rows of a
complete life and nothing of a cut one, and that number stays the same afterwards
(`Reachable.countOf_rows`, `countOf_cut`, `Later.countOf_kept`). The current life never goes
back (`Later.current_grows`), so once a life began, the rows and the `ended` row of every earlier
life stay as they were, and a cut life stays cut (`Later.earlier_kept`). `Runs/Emitted/Told.lean` proves what a new session of the task, a
fresh hop or attempt, is told as it starts: the rows of the current life
(`told_current`), numbered 0, 1, …, n − 1 in the order it is told them
(`Reachable.told_numbered`). Each row numbered `k` there is the row of an emit into that
life that answered `k` before the session started (`Reachable.told_answered`), and the
row of every such emit is among them under its number (`Later.told_emitted`). What one
session was told is the first rows of what a later session of the same life is told
(`Later.told_prefix`).

`Runs/Emitted/Asks.lean` proves what the log holds of the questions the tool `ask` appends. A
question is appended into the current life, numbered by the questions that life held
(`ask_number`), and refused when no life began, once the life ended, and past the cap of the kind
on rows and questions together (`ask_notBegun`, `ask_ended`, `ask_full`). A question with the value of one the life holds is not
appended again, and the tool waits for the answer to that one (`ask_same`). A question changes no
row, no `ended` row and no current life, so every theorem above about the rows holds as it is
(`ask_rows_kept`). The numbers the questions of a life hold are 0, 1, …, n − 1 in the order of the
file (`Reachable.asks_numbered`), and the question an ask numbered `n` is the `n`th question of its
life in every later log (`Reachable.asked_numbered`). A life holds at most the questions its cap
allows (`Reachable.asks_capped`), and no question follows its `ended` row
(`Reachable.no_ask_after_ended`). A new session is told the questions of its life, numbered
0, 1, …, n − 1, and what one session was told is the first questions a later session of the same
life is told (`Reachable.toldAsks_numbered`, `Later.toldAsks_prefix`).

`Runs/Emitted/Order.lean` proves where each question came among the rows of its life
(`asksAfter`, the code's `Asked.after`). The question that comes `k`th among the questions of its
life came after exactly the rows of its life that the log holds before it (`asked_after`), every
later log keeps these places (`Later.asksAfter_prefix`), and there is one place for each question
(`asksAfter_length`). A resume gives the places of the questions of a complete life, the same in
every later log, and nothing of a cut one (`asksAfterOf_complete`, `Later.asksAfterOf_kept`,
`asksAfterOf_cut`).

`Contraagent/Hub/Segments/Rows.lean` proves, of the hub's logs, that in every
state the hub reaches, each index row names an object that is in the store
(`Reachable.whole`): whichever seal failed, wherever a process died, and after an
index that lost its rows. A seal puts its object before it commits its row, and
`sweep` deletes only objects that no row names. The description gives a seal four
steps at which it may fail or the process may die, so every order of events a crash
leaves is one of its states.

`Contraagent/Hub/Relay/Prefix.lean` proves, of the relay, that every chunk of a
request holds lines of its log from the chunk's offset on (`chunks_of_file`), so a
hub that keeps every line once, in order, holds only first lines of the log
(`hubTakes_prefix`): never a line the log does not have in that place. The relay
takes as its progress what the hub says it holds (`acceptChunk_exact`), so its next
chunk starts where the hub's copy ends.

`Contraagent/Hub/Core/Pruned.lean` proves, of a run the hub pruned, that a request
that brings no line is answered and stores nothing (`answer_of_probe`), that every
answer names at least the lines of each chunk's offset (`answer_no_loss`), so the
relay finds no line lost and does not send the run again (`acceptChunk_kept`), and
that the hub stores the run again exactly when a chunk brings a line past those it
held (`answer_none_iff`).

`Contraagent/Hub/Core/Kept.lean` proves, of a prune, that it removes a run only when
the run's activity is older than the cutoff and the run is neither live nor
unresponsive (`removes_iff`), so each of those runs stays, as does one with no
activity time (`afterPrune_keeps_run`); that a blob stays when a file ref of a run
kept names it (`afterPrune_keeps_referenced`) or when it was stored within the grace
(`afterPrune_keeps_young`); that a heartbeat stays while it is not old, while its
host is up, and while it reports an unresponsive run the hub holds
(`afterPrune_keeps_heartbeat`); and that a dry run changes nothing and reports the
same (`prune_dry`). `Contraagent/Hub/Core/Settled.lean` proves that a prune is
complete: a second prune at the same time removes no run, no transcripts, no
heartbeat and no blob (`afterPrune_settled`), in a hub that holds one run under each
name. What a prune removes changes nothing in what it decided to keep.

`Contraagent/Hub/Core/Blobs.lean` proves that every file ref names a blob the hub
holds (`Reachable.refs_held`), after any steps of relays and prunes in any order and
however long a prune takes. A relay that asks for a blob renews it, as storing it
does, and a prune removes a blob only when it is still dated before the grace of the
time the prune began. The theorem assumes that each file ref arrives within the
grace of its relay's asking for the blob or storing it, and that the blob store
looks at a blob's date and removes the blob in one step, which the store in memory
does and the stores in a directory and in a bucket do in two calls.

`Contraagent/Hub/Core/Dated.lean` proves that a prune takes no line that arrives
while it runs. A request dates its run before it stores a line, and a prune removes
a run only while the run is dated as the prune read it. So whenever no request is
under way, the lines the relay was last told the hub holds are at most those the hub
holds, or held when it pruned the run (`Reachable.accounted`), after any steps of
requests and prunes in any order. The theorem assumes that a request stores its
lines within the retention of dating the run.

`Contraagent/Pipeline/Graph/Order.lean` proves, of every graph a flow builds
(`Built`), that no two tasks have one key (`Built.keys_distinct`) and that each task
waits for the latest earlier task of its output file, when there is one
(`Built.chained`). With the queue's `Reachable.starts_after`, the tasks of one file
run one after the other. `Contraagent/Pipeline/Graph/Nodes.lean` proves that a task call the
graph takes adds the task it holds for the call to its tasks, and one it refuses adds none
(`addTask_nodes`).

`Contraagent/Pipeline/Graph/Keyed.lean` proves what a call whose options give a key does
(`addCall`, `addKeyed`). A call whose key names a task the graph holds gives that task for the
same call and leaves the graph as it was (`addKeyed_found`), and is refused for another call
(`addKeyed_other`). In a graph a flow builds, each key the graph counts tasks under has its first
task under the key itself (`Built.basesOk`), so a call by its key that finds no task of its key
creates it under the key itself; and a second call by the key of the same call, from any flow
call, gives the task the first one gave and leaves the graph as it was (`Built.addKeyed_again`,
`addCall_again`): two such calls make one task, which the queue is given once. A task call the
graph takes creates a task of a key it did not hold, or gives a task it holds and leaves the graph
as it was (`addCall_ok`). The run's description takes every task call (`taskCall`): one that
creates its task adds it to the driver and the queue, and one that gives a task the graph holds
changes nothing (`taskCall_found`).

`Contraagent/Pipeline/Pipeline/Components.lean` proves that every state a run reaches
(`PipelineState.Reachable`) is made of states its parts reach: a queue that the queue's
description reaches within the current invocation, a driver that the driver's description
reaches with the places of the invocation, a graph that the invocation's flow builds (`Built`),
a notices log of each key whose rows the notices reach, and an emitted rows log of each key
whose rows the emitted rows reach under the cap of the key's kind, each of the two a log that
appends reached from an empty file, with its last line ended (`Reachable.components`). So every
theorem of each part holds of the parts of a run. A run is any sequence of task calls of flow code,
which the graph takes or refuses, each taken one followed by the driver's `add` of its key and
what the run gives the queue of it, the task `task_of` makes: any task the outside answers of
which the graph decides the kind, the unit, the key, the tasks it waits for and the id
(`Task.graphPart`), so that its fingerprint reaches the queue and the resume's skip as
`task_of` made it; other calls of the driver by flow code and by the driver's own loop, each
followed by what the run gives the queue of it; passes, ends of tasks and give-ups of the
queue, each followed by what the run does with the events the queue reported; takes of notices,
emits, the queue's poll, and the reservations and settles of launches under the run spend cap,
while a task runs whose life of emitted rows began or whose kind emits none; notices that a person
or flow code sends; waits of flow code for the outcome of a notice, and the run's reads of a notices
log at the queue's poll; and resumes, each after an end that may have cut the last append of each log:
of the journal, the row of an attempt of a task that ran; of a notices log, an emitted rows log or
the spend log, a row that a change the run makes appends, when every byte of it reached the disk
(`CutWrites`). The journal row of each
result reaches the disk whole, or in part when a full disk cuts the write, as the outside
answers (`PipelineEnv.written`). Only the queue gives the driver results and rows, and flow code waits for a task
and reads its rows only through what a task call returned. A runner keeps the promises that are
premises of a task's end (`PipelineState.Reachable.done`, below).

`Contraagent/Pipeline/Pipeline/Logs.lean` proves that what a run reads of the notices and the
emitted rows is the rows appended whole. In every state a run reaches, each key's notices log and
emitted rows log is a log that appends reached from an empty file, its last line is ended, and
every row a reader reads is a row an append was given, every byte of its line on disk
(`Reachable.noticesRead`, `Reachable.emittedRead`); and within an invocation a reader reads what
the functions of the descriptions made of the rows, so their theorems hold of what the run reads.
A resume ends the line a cut append left, as the run's open does. A cut notices row is never
read: the resume reads the rows the log held before and closes the life, and every state of the
next invocation reads those rows first (`Reachable.cut_notices_unread`). A cut `ended` row of an
emitted life leaves the life incomplete as the resume reads the log, so its resume's skip does
not skip a task whose key's last row names that life, and runs it again (`emittedCut`,
`Reachable.cut_ended_reruns`). That no later state of that invocation ends the life is not
proved: it rests on the notices log, which numbers the lives, as below.

`Contraagent/Dispatch/Queue/Given.lean` proves that a queue whose `follow_up` queues nothing
holds and reports only the tasks it was given (`QueueState.Given`): every function of the queue
keeps that, when the task a runner gives as a task starts is one of those tasks for every task
whose fingerprint is complete only as it starts, and its log only grows at its head. A task of
an id the queue does not know and of a key that is not in flight is accepted, and the log tells
of it as queued (`Given.add`). `Contraagent/Pipeline/Pipeline/Results.lean` joins this with the
driver and the graph. The queue of a run is given a task only at a task call: the task
`task_of` makes of the node the graph holds for the call, whose key the driver adds then, with
the id `uuid4` made for it. So every task the queue holds or reports is the task a task call
made, or, for a task whose fingerprint is complete only as it starts, that task with the
fingerprint, the outside state's digest and their parts a runner gave (`Called`); and what the
graph decides of it is what a node of its key decides (`Reachable.made_by_graph`). The driver
gives the queue each key once and each id is new, so the queue accepts each task it is given,
and the keys of the results the queue gave the driver are those of the tasks its log shows
finished (`Wired.results`). The graph holds one task of a key (`Built.keys_distinct`), so the
tasks of one key have one id. With the queue's `finished_once`, each key's result reached the
driver once in an invocation (`Reachable.results_once`). So every result given to the flow code
counts no row that was not given to it (`Reachable.results_after_rows`). The theorems assume of
the outside only that the ids `uuid4` made for the tasks of one invocation do not collide:
`PipelineState.Reachable` names, beside the state it reaches, the task each task call made,
with its id. `Contraagent/Pipeline/Pipeline/Settles.lean` proves that once a run's queue holds
no task and its driver keeps no result, no key is open (`Reachable.none_open`): every task the
driver gave the queue was accepted, finished and gave its result to the flow code. So once the
driver keeps no row either, one settle ends every flow call, unless flow code creates a task or
a flow call in it (`Reachable.settles`).

`Contraagent/Pipeline/Pipeline/Lives.lean` proves that a life of a task's emitted rows belongs
to one invocation of the run. The emitted rows are a file of the run, and an invocation finds
the lives earlier invocations began, the last of them perhaps cut. In every state a run
reaches, each key's log is the log the invocation began with, with rows after it, and a key the
run noted has a current life (`Reachable.since`). The count of rows that the result of a task a
resume did not skip gives the driver is the number of rows of the current life of a key the run
noted, and 0 for a task that did not start in the invocation, such as one a cancel took out of
the queue, or one whose life could not begin (`Reachable.result_rows`); a resume gives the
driver the rows the journal recorded of a task it skips. That the life a task begins in an
invocation is one no earlier invocation began, so that an invocation ends only lives it began
and a journal row never names a life of an earlier invocation, rests on the notices log, which
numbers the lives: a resume closes every life, and the task's first queue in the invocation
begins the next. The description does not prove it of the two logs together.

`Contraagent/Runs/Emitted/Carry.lean` proves what a carry (`carry`) does to a task's emitted rows.
A carry is a begin followed by emits under the cap of the life it begins, so a log a carry reaches is
one the begins and the emits reach (`Later.carry`, `Reachable.carry`), and every theorem above about
the logs reached holds of it as it is. A carry into the current life, or into an earlier one,
writes nothing, as a begin does (`carry_stays`). A life a carry begins is the current life and is
not complete (`carry_current`), and its `began` row holds the fingerprint given
(`carry_beganWith`). Its first rows are the rows of the life carried from, with
their numbers, their attempts and their sessions, in order: as many as the cap of the kind allows
(`carry_rows`), all of them when the cap is no lower than their count (`carry_rows_all`); a new
session of the task is told them (`carry_told`). Every life before the carry keeps its rows and its
end, no question changes, and the carried life asks none (`carry_kept`). A carry of a log in which no
life began is a begin (`carry_unbegun`). `Execution/Run/Carry.lean` proves the same of what the run
appends as a task begins its life (`beginRows`), a carry when `carries` holds and a begin otherwise
(`beginRows_reachable`, `beginRows_shape`, `beginRows_rows`), and that `carries` holds exactly when the
task's `on_resume` is `keep` and the log's current life began with the task's fingerprint
(`carries_holds`, `carries_of_keep`, `carries_not_keep`). The life it begins began with the task's fingerprint
(`beginRows_fingerprint`), and a traced log stays traced (`beginRows_traced`).

`Contraagent/Runs/Emitted/Traced.lean` proves where a carried row comes from. Each copy a carry makes
names the life it came from (`carriedFrom`), and the first `began` row of a life holds the fingerprint
it began with (`fingerprintOf`). A log is traced (`Traced`) when every row that names a life it came
from names an earlier life, which holds a row of that number, attempt and session, and the two lives
began with one fingerprint. A begin, an emit of a session, a finish and a question keep a log traced
(`Traced.begin`, `Traced.emit`, `Traced.finish`, `Traced.ask`), and so does a carry of a log reached
whose current life began with the fingerprint the carry begins the new life with (`Traced.carry`). In
a log reached, the current life began with the fingerprint `beganWith` gives
(`Reachable.fingerprintOf_current`), and every life that began has a fingerprint
(`fingerprintOf_began`). So, by well-founded induction over the lives, every row of a life
of a traced log reached is the row of that number, attempt and session of a life no later than it,
where a session emitted it, and both lives began with one fingerprint (`Traced.origin`,
`Reachable.traced_origin`).

`Contraagent/Runs/Checkpoints/Found.lean` proves what `contraagent.checkpoint` promises a Python
task. The log is only appended to (`checkpoint_extends`, `after_extends`), so a value found stays the
value found (`find_after`). A call that finds a value of its name and fingerprint returns it from the
record, leaves the log as it was and does not call `fn` (`checkpoint_of_found`); the value a call
returns is the one the log holds after it (`checkpoint_value_found`). So after a call returned a
value, every later call with the same name and fingerprint, after any calls between them, returns it
unchanged from the record and does not call `fn` (`checkpoint_returns_recorded`). A call whose `fn`
raised records nothing of its own (`checkpoint_raised`), nor one whose row could not be appended
(`checkpoint_unwritten`), neither gives a value from the record (`checkpoint_raised_not_from_record`), and
the next call with the same name and fingerprint calls `fn` again (`checkpoint_after_nothing`).

`Contraagent/Pipeline/Pipeline/Carry.lean` proves what a run does when a task first starts in an
invocation and its life of emitted rows begins as a carry of the cut life. A carry happens only when
the key's life had not begun in the invocation, the begin did not fail, the task's `on_resume` is
`keep`, and the current life of the key's log began with the fingerprint the task starts with
(`handle_carries`), and then it happens (`handle_keep_carries`). The rows it copies are rows of the log as the invocation began, of a
life an earlier invocation began: a life the current invocation began that a carry could see is one a
failed begin wrote, and it holds no row (`carried_earlier`). The key then has its entry in `polled` at
0, so the poll gives the driver the rows of the life from 0, the carried ones first, each once and in
order (`poll_next`); the life's rows are the carried rows, which the first session of the task is told,
and what the run notes it carried counts them (`handle_carry_rows`). A task whose `on_resume` is
`startOver` or `runAgain`, and one that does not meet the conditions, carries nothing: it starts over
in a life with no row (`handle_starts_over`). In every state a run reaches, each carried row is the
row of that number of the life it came from, which stays in the log, and the life it was carried into
began in the invocation and holds it (`Reachable.carried`, from `Reachable.carriedKept`). The run marks a
carried row by the life it came from (`markOf_carried`) and tells the driver how many rows it carried
of each key (`ArrivalsEnv.carried`); an `Arrivals` takes a carried row from its record as it takes a row
of a skipped task, when the run marks it as the record does (`fromRecord`), and it is lost to the
record once it was given otherwise (`lost`). So an `Arrivals` that follows its record, at a place where
the record names a carried row with the life it came from, takes that row at that place once the
driver was given it, and the row is the one the record's invocation gave (`Reachable.reads_carried`,
`FlowDriverState.nextArrival_carried`); and a read that waits for a carried row waits for a row that
was not given, of a task whose result was not given, whose life began in the invocation and holds the
row, which the poll gives (`Reachable.carried_waits`, `FlowDriverState.carried_unlost`). The give of
that row wakes the `Arrivals`, as the give of any row of a task it reads does, and an `Arrivals` that
holds a waiting mark is one whose read would wait (`Reachable.waiting_woken`), the read of a carried
row being decided once the row was given (`recordDecided`).

`Contraagent/Pipeline/Pipeline/Traced.lean` proves that the rows of a task trace back to the sessions
that emitted them, across invocations. In every state a run reaches, each key's emitted rows log is
traced (`Reachable.traced`): the run carries only when the current life began with the fingerprint
the task starts with, which the new life begins with, and a resume appends at most the row of a cut
change, which copies none. So every row of a life is the row of that number, attempt and session of
a life no later than it, where a session emitted it, and both lives began with one fingerprint
(`Reachable.rows_origin`). For a task a resume skips whose journal row names a life, every row of
that life, carried or not, was emitted by a session in a life that began with the fingerprint that
life began with (`Invocations.skipped_reuses_carried`). When the run did not record the task's
cancel, the resume compared the fingerprint the row records; when it did, the resume gives the task
from its record. That the life began with the fingerprint the row records is not proved here.

`Contraagent/Pipeline/Pipeline/Recorded.lean` proves that each life of a key's emitted rows that
began in an invocation began at a start of the key's task. Every key's lives are named
(`LivesNamed`): no life of its emitted rows is after the life its notices log names; while no life
of it began in the invocation and its notices log is open, every row that names that life is a
`began` row a start of the key's task wrote with its fingerprint; and a key with no notices log has
no emitted rows. A resume keeps this, for it closes every notices log and the row of a cut append
names no later life, so it holds as every invocation begins (`Invocations.livesNamed`) and in every
state an invocation reaches (`Reachable.livesNamed`). The life of a key's emitted rows that began in
an invocation began at a start of the key's task that the queue's log tells of, with that task's
fingerprint, and stays the key's current life (`Reachable.begunOk`); the queue starts every attempt
of the task with that fingerprint (`Reachable.pinned`), so the life of the key of each queued or
running task began with the task's fingerprint (`Reachable.entry_fits`), in each state inside a step
too (`Fitting`).

`Contraagent/Pipeline/Pipeline/Unbegun.lean` proves that a task whose life could not begin was
not run. As a task whose kind emits rows starts with no life of them begun in the invocation,
the run begins one; when that begin fails, as the outside answers (`PipelineEnv.beginFails`),
its `began` row written whole or not at all (`PipelineEnv.beganWritten`), the key gets no entry
in `polled` and the task does not start: it writes no marker, no session of it takes notices,
it emits nothing, the poll finds nothing of it, and its end is `launch_failed`
(`PipelineState.Reachable`). A key keeps its entry in `polled` to the end of the invocation, so
a key with none had none in any earlier state of the invocation. In every state a run reaches,
of such a key (`Reachable.unbegun_unrun`): its emitted rows log is the one the invocation began
with, with only the `began` rows of failed begins after it, nothing emitted and no life ended
in it; its notices log is the one the invocation began with, with rows after it none of which
hands a notice; and the journal row of any result of it names no life. The next start of the
task tries the begin again.

`Contraagent/Pipeline/Pipeline/Rows.lean` proves what the driver gives of a skipped task. The
queue's skip in a run is the resume's, and a skip it accepts stays accepted as the emitted rows
logs grow; so the queue of every state a run reaches keeps `Starts` with the resume's skip as
what `skip` accepted (`Reachable.starts`). Every task whose result is `skipped` is one the
resume's skip accepts, with the answers of the outside of the step in which the queue asked it
(`Reachable.skipped_accepted`), so its key's last journal row names no life of its emitted rows
or one whose count the key's log gives. With the ids apart, the queue's log speaks of one task
of each key (`Reachable.logOk`). In every state a run reaches, of each key, the rows the driver
gave and keeps are at most what the poll gave it until a result of the key came, and at most
what that result counts after; the poll gave at most the rows of the key's current life; and a
result counts the rows of the life that began in the invocation, or the rows the life a skipped
task's row names holds (`Reachable.rows`). So in an invocation whose queue skipped the task of
a key (`Reachable.skipped_rows`): the key's last row names no life and the count is 0, or a
life that is complete in the key's log with its `n` rows numbered 0, 1, …, n − 1; the driver
got the result the resume gives, which counts `n`, with the reason of the cancel the cancels log
records of the key, if any (`Reachable.reasons`), and no other result of the key; the log
shows no task of the key start, so no row of the key was polled; the flow code was given at
most `n` rows of the key, and all `n` once its result was given; and every reader of the
key that ended took the rows 0 to `n − 1`. No hypothesis on the driver's calls is needed.

`Contraagent/Pipeline/Pipeline/Work.lean` proves what bounds an invocation's work. The rows the
driver gave flow code of a key are at most the rows of the life of its emitted rows that began
in the invocation, or the count a resume gives of a skipped task, or none
(`Reachable.rows_bounded`). With a cap of each key's rows (`max_emitted`), they are at most the
cap (`Reachable.rows_capped`). Then the results and rows the driver gave flow code are at most
one result of each task the graph made and the rows of its cap; the questions it gave are not
counted there, though the cap counts them with the rows; the rows the
queue's poll gave the driver are at most the caps; and the queue was given at most the tasks
the graph made, so its loop makes at most seven rounds for each, and three for each time a task
stopped to wait for an answer (`Reachable.work_bounded`).
Flow code bounds the rest itself: it must create a bounded number of tasks, each a task call
the graph takes, and of flow calls; every other step of flow code is a call of one of its flow
calls, or the end of one. With no cap, a task may emit rows for as long as it runs, so neither
its rows nor the driver's gives are bounded.

`Contraagent/Pipeline/Pipeline/Notices.lean` proves that a notice of flow code is handed only
in the invocation in which it was sent. The run changes a key's notices log only through the
description of the notices, so a property that each change of a log keeps holds in every state
an invocation reaches (`Reachable.keeps`). An invocation that a resume began finds every log
closed, so each `handed` row it writes is of a life that began in it (`Reachable.after`), and a
notice that a log held as the invocation began and that the invocation hands is a person's
(`Reachable.handed_after_began`). The invocations of a run are the states each began with, the
run's first state or the state a resume made, with the ids `uuid4` made in each
(`Invocations`); no invocation's beginning lies between a notice of flow code and a row that
hands it (`Invocations.flow_same_invocation`).

`Contraagent/Pipeline/Pipeline/Cancel.lean` proves that a cancel of a running task ends its
notices. The queue marks the task, and the run closes the key's notices log
(`tellCancel_running`). In an invocation a key is queued once at most (`Reachable.queued_once`),
so the log stays closed while the marked task runs (`Reachable.cancel_closed`): every later
take of its notices hands nothing, and every later round of a Python function's iteration hands
nothing and ends (`Reachable.cancelled_ask`). As the marked task ends, the queue records the
result its runner returned, the run appends the journal row of that result to the journal's
log, of which the bytes the outside answers reach the disk, and the task is not retried
(`Reachable.done_marked`). Once a task ended, no task
of its key runs again in the invocation (`Reachable.ended_not_held`), so no take or ask of the
key follows.

`Contraagent/Runs/Cancels/Once.lean` proves that the cancels log holds one row of a key at most
(`Cancels.add_once`), that the row of a cancel gives its reason (`Cancels.reasonOf_add_self`), and
that a reason recorded stays whatever rows come after it (`Cancels.reasonOf_add_some`), so a second
cancel of a key adds nothing (`Cancels.add_cancelled`).

`Contraagent/Pipeline/Pipeline/Reasons.lean` proves that the result of a cancelled task is the
cancel. The run appends a cancel's row only while the driver holds no result of the task, and gives
the driver each result with the reason the cancels log records of its key (`withCancel`), so every
result of a key that the driver keeps or gave the flow code carries the reason the log records of
the key, and none when it records none (`Reachable.reasons`). The cancels log has its last line ended
and one row of a key at most (`Reachable.cancelsOk`). The theorem assumes that the ids `uuid4` made in
the invocation do not collide.

`Contraagent/Pipeline/Pipeline/Cancels.lean` proves that a cancel is a recorded fact, of flow code's
cancels (`Pending.cancel(reason)`) and of the driver's cancels of a `Task.cancelUnawaited` task that no
flow call waits for any more, whose reason is `unawaited`, which the run makes alike (`cancelTask`).
The run tells the queue to cancel a task only in a state whose cancels log holds a row of the task's
key (`cancelTask_first`); a row that cannot be written leaves the run as it was, and the code that
asked gets an error (`cancelTask_failed`); a cancel of a key the log has no row of, that comes once the
driver holds the task's result, changes nothing (`cancelTask_late`); and a cancel of a key the log has a
row of answers `recorded`, whatever else holds, so its reply depends on the log and the key alone and is
the same in every invocation (`cancelTask_reply`). Of a key whose cancel the log records, every result the
driver keeps or gave the flow code is the cancel with the recorded reason, whatever the queue
reported after the row (`Reachable.cancel_wins`), and of any other key none is
(`Reachable.uncancelled`). The driver holds a result of a key only once the queue's log tells of the
task's end, and from then on the queue holds no task of the key; under the runner's promise that it
returns a task's outcome only once every process of its launch stopped (`RunnerStops`, which the
promise of one live attempt of a key rests on too), no process of the task runs then
(`Reachable.cancel_stopped`). A cancel in force stays in force with its reason in every later
state of the invocation (`Reachable.cancel_kept`); the resume keeps the log (`resume_cancels`); a
second cancel of a key in force appends no row (`cancelTask_again`). Every running task the queue marked as cancelled has its
key's row (`Reachable.marked_recorded`). While the run stops (`stop`, until the next resume), a cancel appends
no row and tells the queue nothing new (`cancelTask_stopping`), and so does every call of the driver
the teardown makes, the end and the close of the flow calls included (`drive_stopped`). So in every
state in which the run stops, the cancels log is the log as the step `stop` found it, which that step
keeps in `cancelsAtStop`, a field no step decides by (`Reachable.stopped_cancels`).

A resume gives a task whose cancel an earlier invocation recorded from its record
(`cancelReplays`): when the key's last journal row records an attempt that ended ok or `cancelled`,
no attempt the end of an earlier invocation cut came after it, and the rows of the life it names are
counted, the queue skips the task as it skips one that finished before, writing no row, so what holds
of a skipped task holds of it. `queueEnv_skip_row` gives what both kinds of skip keep of the key's
last row, and `Invocations.skipped_given` what the flow code is given of either: the rows of the life
the row names, numbered 0, 1, …, n − 1, then the skipped result with the reason the cancels log
records, which the flow code reads as the cancel; `Invocations.arrivals_take_record` rests on it, so
an `Arrivals` that follows its record gets the rows of a cancelled task as the record holds them. The
row of an attempt that ended `cancelled` is kept as an ok one is (`KeptRow`): the queue does not run
its task again in its life, for the runner's promise covers a `cancelled` outcome too (the `done`
step), so the notices its life was handed are part of the record (`Invocations.skip_handed_recorded`).
`Contraagent/Pipeline/Pipeline/CancelledUnheld.lean` proves that no `cancelled` result is retried: a
runner returns a `cancelled` outcome with a stop the queue does not retry, the queue ends a task its
cancel marked without retrying it, and a cancel of a queued task takes it out of the queue
(`Reachable.cancelled_unheld`, `Reachable.retried_uncancelled`). So a task that ran as an invocation
ended is not replayed either (`Reachable.running_unreplayable`), and `Reachable.skipped_unrun` and
`Invocations.skipped_reuses` hold of every skip, the latter with the inputs of a task that finished
before, or the cancel of a replayed one, as its first part.

A resume records the attempt of a cancelled task that the end of the earlier invocation cut while
the task ran (`cutCancels`): the cancel came before the cut, so the attempt's outcome is the cancel.
The journal the resume reads holds, after the rows it read, the row of that attempt, `cancelled`,
naming the life of the task's emitted rows that began in that invocation, and that life is closed
with the count of its complete rows (`resume_cut_recorded`). From then on the key is one the resume
gives from its record, its rows and then its cancel. When the row or the close cannot be written,
the resume stops with an error before it starts any task or gives flow code anything: every
invocation a resume began, began after they were written (`Reachable.began_cut_written`).

`Contraagent/Pipeline/Pipeline/CancelCauses.lean` proves what a resume makes of a cancel, by the cause its
row names. Flow code's cancel (`Pending.cancel`) and the driver's cancel of a task no flow call waits for
any more record the cause the outside answers (`cancelTask_cause`): the description of the driver leaves
out what reached a flow call, which decides the cause by the rule of a resume. A cancel that a flow call
made after it had received a result that a resume redoes, a deferral or a failure among them, is
`redone`, and any other is `flow`.
Of a key whose first row in force is of cause `flow`, the next invocation records the same cancel with
the same reason (`flow_cancel_kept`), and an invocation keeps the cause of a cancel in force as it began
(`Reachable.cause_kept`). Of a key whose first row in force is of cause `redone`, the next invocation
records no cancel, and does not give the task from its record as cancelled (`redone_cancel_lifted`):
the resume runs the task again, unless its own rule skips it. `Runs/Cancels/Once.lean` proves the
reader's part: the rows in force as an invocation begins are those of cause `flow` (`inForce_length`), and of the
first row in force of a key, one of cause `flow` stays in force and one of cause `redone` does not
(`reasonOf_kept_flow`, `reasonOf_kept_redone`).

`Contraagent/Pipeline/Pipeline/Unstarted.lean` proves that a cancel is final across resumes. In an
invocation whose cancels log records, as it began, the cancel of a key, the run cancels the key's task
on the queue in the step that gives it to the queue, before any pass, so the task leaves the queue in
that step (`called_out`) and stays out; the queue holds no task of the key from then on, and its log
tells of no start of a task of the key (`Reachable.cancelled_unstarted`). Every step but a pass reports
no start (`StartsNone`), and each start a pass reports is of a task it left running, which the queue cannot
hold once the task left it. The theorem assumes that the ids `uuid4` made in the invocation do not
collide. The cancel of the flow calls as the run is over, the queue's
give-up and a resume append no row (`cancelRest_cancels`, `giveUp_cancels`, `resume_cancels`). The
theorems about the results assume that the ids `uuid4` made in the invocation do not collide.

`Contraagent/Pipeline/Pipeline/Ended.lean` proves that a task's end ends its notices for the rest
of the invocation. The run closes the key's notices log as the queue reports the end, of a task
that ran and of a task a resume skipped, whose `queued` event began a new life. The log stays
closed (`Reachable.ended_closed`): the key's `queued` event comes before its end
(`Reachable.queued_first`) and once at most (`Reachable.queued_once`), and nothing else begins a
new life. So a notice of flow code to a task whose end the queue reported adds no `sent` row: it is
refused, for a life that ended or for an id that the life took with another text, and recorded
with its id and no number, so that no row ever hands it; or it gets the ticket of the notice of its
id, of the same text, that the life the run reads ids in holds (`noticeLife`), and adds no row. No
take hands anything while the log is closed, and the notice changes nothing but the task's notices
log, the run's handles of flow code's notices, and, as the run reads the log, the driver's waits
for the outcomes it knows (`Reachable.ended_notify`). The theorems assume that the ids `uuid4` made in the
invocation do not collide.

`Contraagent/Pipeline/Pipeline/Held.lean` proves that a notice of flow code reaches the life of
its task in the invocation that sent it. While the queue's log tells of no start and no end of a
task of the key, or the run still holds a notice of the key whose append failed (`holds`), the run
holds the notice, with no ticket, and the step changes nothing else but what the run read of the
key's log, with the waits for the outcomes it knows (`notify_held`). As the queue
reports the task's start, whether or not the begin of its life of emitted rows fails, the run
writes every notice it holds for the key into the key's log as one append, in the order flow code
sent them, each as `Notices.notify` writes it, and gives each its ticket, when the append does not
fail (`place`, `start_places`); placing keeps each handle's place, key, id and text, and a ticket
a handle had (`placeAll_notes`). As the task
ends with no start in the invocation, skipped, cancelled while queued or deferred, the run writes
them after it closed the log, so each is refused `ended`, or, of a task a resume skipped, gets the
ticket of the notice of its id that the life of the task's record holds. A resume closes every
notices log, and in an invocation a key's log gains a new life only at the key's `queued` event,
once at most (`Reachable.queued_once`), and nothing ends that life before the task is queued
(`Reachable.queued_first`). So every notice of flow code written while its task's life goes on is
eligible in the current life of its key's log, and a session that takes while that life goes on
is handed it (`Reachable.flow_held`). The theorems assume that the ids `uuid4` made in the
invocation do not collide.

`Contraagent/Pipeline/Pipeline/Handed.lean` proves the notices half of the argument that a
resume is sound, with no hypothesis about sessions: a skipped task's record holds all that its
sessions were handed. The journal's log is one that appends
reached, each written whole or cut, and a resume reads only rows an append was given, whole
(`journalRows_recorded`), also of an append that a full disk cut after every byte of its row but
the newline reached the disk. Of every row an append was given, the run recorded it, at a `result`
event or as the row under way when an invocation ended, from the key's notices log `N`, and,
when the row is ok, every row after `N` that hands a session a notice or an answer is of a later
life (`KeptLife`). A take, an ask and the tool's handing of an answer are made only while a task
of the key runs. After an ok result the queue runs no task of the key
again in that invocation (`Guarded`), for a runner gives an ok outcome only with a stop the
queue does not retry. The row of a cut notices append that a resume reads is a take or a handing
of an answer only of a task that ran, so of a later life, and of no task whose row the run was
appending, whose sessions had ended (`cutRow_handedAfter`, `CutWrites`). A later invocation
begins a new life before any session of the key. So
when the queue's skip accepts a task, the key's row in the invocation's `lastRows` is one the
journal read as the invocation began, recorded from the key's log `N`, and every row that hands a
session of the recorded life a notice or an answer, in any invocation, is a row of `N`, which
holds every notice and answer it hands (`Invocations.skip_handed_recorded`): what the recorded
life was handed, a person's notices and flow code's alike, is part of the record, and the resume
compares none of it. The same holds of the task of every `finished` event of a
`skipped` result in an invocation's queue log, for the queue's skip accepted that task
(`Invocations.skipped_handed_recorded`). Without the runner's promise, a result the queue
retries would run the task again in the same life; when that attempt ends `deferred`, it
records no row, and its sessions may have been handed notices or answers that the earlier row's
log does not hold. The theorems assume that the ids `uuid4` made in each invocation do not
collide.

`Contraagent/Pipeline/Pipeline/Outcomes.lean` proves what `Pending.notify` promises flow code, of
every state a run reaches. An id takes effect once: for each key, life and id, at most one `sent`
row holds it (`Reachable.notices_once`). Every number a handle's ticket names is a notice of flow
code of the key (`Reachable.ticketsSent`). An outcome flow code read stays the same through every
step of an invocation: each step function keeps each key's notices log as a prefix of the next and
each ticket the run gave (`NotesKept`, `Reachable.steps_kept`), and an outcome decided in a state
is the same in every state that keeps what it decided (`Reachable.outcome_kept`); a resume keeps
every log as a prefix and drops the handles (`Reachable.resume_logs`). A handle's outcome is
`handed` exactly when a `handed` row of its notice's life names its number, `untaken` exactly when
no row hands it and that life ended, and a refusal exactly when its ticket is that refusal
(`Reachable.outcome_truthful`, `outcomeOf_refused`, `Reachable.untaken_unhanded`). It changes
from undecided to decided only in a step that gives the handle its ticket, or that appends to its
key's log a row that hands the notice or a `closed` or `reopened` row (`Reachable.outcome_wakes`):
the send itself, the queue's `start`, `ended` and `deferred` events (`handle_notes_quiet`), a take
or a round of a Python task's iteration, and the end of the task's life. When the queue's log
tells of a task's end or deferral, every handle of its key has a ticket and an outcome
(`Reachable.ended_decided`). A handle with no ticket is of a key the run holds, and has no outcome
(`Reachable.unticketed`); a notice sent while the run holds its key changes no log
(`notify_held_rows`); a held notice comes before every later notice of its key that has a ticket
(`Reachable.held_first`, `Reachable.inOrder`). As the run handles a `start` event, which only a
pass reports, the key's log is open (`Reachable.start_open`): the task's `queued` event began the
life before the start, the started task runs after the pass unmarked, so no end, deferral or cancel
of the key came between. So the `start` writes the held notices of the key into the current life
(`Reachable.start_writes`), and every handle of a started key has a ticket
(`Reachable.started_placed`), unless that append fails (`PipelineEnv.placeFails`, a full disk). The
run writes the held notices of a key in one append, so an append that fails records none of them. At a
start the log then gains no row, the notices stay held with no ticket and no outcome, and the run
holds every later notice of the key too, so it writes them in the order sent at the task's next
start or after its end; the attempt runs without them (`Reachable.start_failed`). At an end or a
deferral the life ended, so the run decides each held notice in memory as the append would have
(`decideAll`, `place_failed_decides`): in the order sent, each against the closed log and the rows the
ones before it would have appended, so of two notices with one id and two texts the second is refused
`reused`. Each is refused `ended` or `reused`, a refusal whose row the log lacks, or gets the
ticket of the notice of its id that the life the id takes effect in holds; flow code reads an
outcome at once (`place_failed_closed`, `ended_failed`), and `Reachable.ended_decided` holds as
before.
A second send of an id and a text that took effect adds no row and reads the same outcome; another
text is refused `reused` and recorded (`Reachable.notify_repeat`). Of a task a resume skipped, the
id takes effect in the life the key's last journal row names: a notice of the id there of the same
text gives that notice's ticket, whose outcome is decided, and adds no row; any other send is
refused and numbers nothing (`Reachable.skipped_notify`). That row names the life of the log it was
recorded from, in which that life's notices of each id, and their outcomes, stay
(`Invocations.skipped_life`). A send whose append fails changes nothing, so a later send of its id
is a first send (`notifyFailed_first`); a held handle never had an outcome, and a resume drops it
(`held_unread`), so flow code read nothing of it and sends it again as it runs again. A send of an
id to a task a resume skipped whose record holds no notice of that id is refused `ended` and
recorded each time. These theorems speak of the outcome the key's log decided (`outcomeOf`); flow
code reads it as the run knows it (`Known.lean`, below). The theorems assume that the ids `uuid4`
made in the invocation do not collide where the queue's own theorems do.

`Contraagent/Pipeline/Pipeline/Known.lean` proves what flow code reads of a notice it sent and
what a flow call that awaits it waits for. Flow code reads the outcome as the run knows it
(`knownOutcome`): the outcome its ticket has in the rows of its key's notices log that the run read
(`knownOf`). A handing is a row that a hook of the task appends in another process, so the run
knows it only once it reads the log: it reads a key's log to its end as it writes the notices it
holds (`place`, at the task's start, end or deferral), as it sends a notice of flow code
(`notify`), as it closes the log of a running task it cancels (`cancelOne`), and as the queue's poll
reads it (`readNotices`), and each read tells the driver of every notice whose outcome it knows
then (`FlowDriver._decided`). The run reads at most the rows a log holds, and what it read only grows
in an invocation (`Steps`, `Learns`), so an outcome it knows stays known; it is the outcome the
log decided (`Reachable.known_decided`), which is final. In every state a run reaches, no flow call
waits for an outcome that the run knows (`Reachable.awaits_unknown`): each wait is of a notice flow
code sent in the invocation, of a key of a task the graph holds, whose outcome the run does not know
(`Reachable.outcomeWaits`). The step that handles the end or the deferral of a task closes its log,
writes the notices it held and reads the log, so the run knows the outcome of every notice to the
task and no flow call waits for one after it (`handle_end_wakes`); a notice sent later is decided
as it is sent. So once the queue's log tells of a task's end, the run knows every outcome of its
notices (`Reachable.ended_known`, `Reachable.ended_unawaited`), and a flow call that waits for one
waits for a task that is still to give its result: the notice's key is open in the driver
(`Reachable.awaited_open`), for the task's result comes after its end or its deferral
(`Contraagent.Reachable.finished_told`). The driver's `answerable` then holds, so when
`closeStuck` closes, no flow call waits for an outcome, as none waits for a result
(`Reachable.closeStuck_unawaited`). `waitsForTasks`, the run's close of the questions nothing else
answers (`closeAsked`) and `endStuck` read no wait for an outcome, which a task answers, by a
handing or by its end, as it answers a wait for its result; their theorems keep their statements.
The theorems about the end of a task assume that the ids `uuid4` made in the invocation do not
collide.

`Contraagent/Pipeline/Pipeline/Retried.lean` proves that a result the queue retried is not ok.
A runner returns an ok outcome only with a stop the queue does not retry, a premise of a task's
end, and the `cancelled` result of a cancel is not ok, so every ok result in the queue's log has
a stop the queue does not retry (`Reachable.results_kept`). The queue holds no task of the id of
such a result (`Reachable.unretried_unheld`), and, when the ids `uuid4` made in the invocation do
not collide, the tasks of one key have one id. So the queue holds no task of the key of an ok
result (`Reachable.ok_unheld`), and a result of a key that the queue holds a task of afterwards is
not ok (`Reachable.retried_failed`).

`Contraagent/Pipeline/Pipeline/Unfinished.lean` proves that a resume finds the attempts the end
cut. Each attempt that starts writes its task's in-flight marker with the number of rows the
journal reads then; a task whose life of emitted rows could not begin does not start, and writes
none. The task's end or deferral removes the marker, but a deferral of a key whose attempt the
end of the previous invocation cut leaves it, and the end and the deferral of a key a row of
whose results could not be written leave it (`unmarkEnded`, `unmarkDeferred`). A row
is appended as an attempt ends, flushed before the append returns; a full disk may cut it, and
the run notes the result and goes on (`failed`); a power loss cuts the append under way as an
invocation ends, of the row of an attempt of a task that ran. The rows a journal reads once its
line with no end is ended grow by the row of every append, cut or not, when every byte of it but
the newline reached the disk (`journalRows_endLine_append`), and a resume reads those rows: it
ends the journal's line before it reads the journal, so every invocation begins with a journal
whose last line is ended and with no result whose row could not be written
(`Reachable.began_tail`, `Reachable.began_failed`). In every state a run reaches, the markers
hold one marker of each key (`Reachable.markersOnce`), at places no later than the rows the
journal reads (`Reachable.markers_below`), and of every key of a task that runs or waits, queued,
for an answer, whose life began or whose kind emits no rows, one from which on the journal, once
its line is ended, holds no row of the key, unless a row of the key could not be written in the
invocation (`Reachable.marked_running`): a stop `asked` writes no row and leaves the marker; with no row that could not be written, the journal's
last line is ended too, and no row of a running task's key follows its marker
(`Reachable.marked`). The queue reports a task's start as it starts, and a result, an end or a
deferral only of a key no task runs or waits for an answer (`Reachable.attempts_logged`,
`Dispatch/Queue/GoesOn.lean`). So, of a key no row of which could not be written in the
invocation, the resume that follows names as cut the key of every task that ran or waited for an
answer as the invocation ended, its life begun or its kind one that emits no rows, and does not
skip it (`Reachable.running_unfinished`, `Reachable.running_not_skipped`), and of a row of such a task whose append was cut before every
byte of the row reached the disk (`Reachable.appending_unfinished`), unless its marker does not
read and the journal holds no row of the key. Without the hypothesis on the rows that could not
be written, these two and `Reachable.marked` are false. An attempt of a task ends with a stop the
queue retries, and the append of its row fails after every byte of the row but the newline
reached the disk. The queue starts the task again, and the start marks the rows the journal
reads, which do not count that line. The row of another task is then appended whole, and its
newline ends the line, so the journal reads the earlier attempt's row after the marker. After a
power loss, the resume does not name the key as cut, and the journal holds a row of the key.

That row does not make a resume skip the task. Of every key of a running task whose life began
or whose kind emits no rows, every row that the journal reads after the task's marker, once its
line with no end is ended, is the row of a result of the key that the queue reported in the
invocation, ok as that result is (`Reachable.revived`). The queue ran the task after that result,
so the result is not ok (`Reachable.retried_failed`). The resume's skip goes by the key's last
row, which follows the marker when any row of the key does (`lastRow_after`), and only by an ok
row. So, when the ids `uuid4` made in the invocation do not collide, the resume does not skip a
task of the key of a task that ran as the invocation ended, its life begun or its kind one that
emits no rows, whatever rows of the key could not be written, unless the run was appending the
row of that task's attempt, every byte of it reached the disk, and its marker reads
(`Reachable.running_not_skipped`). When every byte of the row the run was appending reached the
disk, its newline perhaps not, with the newline before it that ended a line with no end, and the
marker reads, the resume does not name the key (`Reachable.whole_row_finished`): the row follows
every marker of its key, and the attempt finished. A task that the next invocation's queue skips
did not run as the earlier invocation ended, its life begun or its kind one that emits no rows,
but for such an attempt (`Reachable.skipped_unrun`). These theorems are false of a task whose
life could not begin, which writes no marker, so the resume may judge it by an earlier row of
its key; that task ran no session (`Reachable.unbegun_unrun`).

`Contraagent/Pipeline/Pipeline/Kept.lean` follows a marker across every later invocation. Each
later invocation keeps the marker of an attempt an end cut, or a marker of the same key at a
later place, until a row of the key follows it: a resume keeps the marker of every key it names
as cut, a start of the task writes it anew at the rows the journal reads then, a deferral leaves
it, and the task's end, which removes it, follows the `result` event of its attempt, whose row
the run appended, or could not write and then leaves the marker (`Reachable.endedRecorded`, from
the queue's `Reachable.endsRecorded`), for a resume does not skip a key it names as cut. A
resume reads every row it read before at the same place, for the one before it ended the
journal's line with no end, so the places the markers hold keep their meaning. So, of every
marker an earlier invocation left as it ended, each later invocation begins with a journal that
holds a row of the marker's key from the marker's place on, or with the key named as cut and its
marker kept, or with no row of the key at all (`Invocations.pending`). A result whose row could
not be written, of a task with a marker, leaves a marker of its key at that place or later for
the rest of its invocation (`Invocations.failed_marked`). A task that the queue of an invocation
skips is of a key the resume did not name as cut and that has a row; so of every marker of its
key that any earlier invocation left, of every attempt of it that ran as an earlier invocation
ended, its life begun or its kind one that emits no rows, and of every attempt of it whose row
could not be written in an earlier invocation, the journal the invocation read holds a row of
the key after the marker's place (`Invocations.skipped_followed`). An attempt whose life could
not begin ran no session (`Reachable.unbegun_unrun`).

`Contraagent/Pipeline/Pipeline/Reuse.lean` joins these into one theorem: a resume reuses only
what a task produced under the same inputs (`Invocations.skipped_reuses`). The run records the
journal row of an attempt from what the attempt reports, from the task's notices log as it is at
that moment, and from the life of the task's emitted rows that the run began in the invocation,
none when none began (`recordAttempt`, `rowOf`). A resume reads the count of a
life from the key's emitted rows log (`emittedCounts`), and gives the flow driver, for a task it
skips, a result that counts the rows of the life the task's row names (`skippedResult`). Take a
`finished` event of a `skipped` result of key `k` in the queue's log of an invocation. The key's
row in the invocation's `lastRows` is one the journal read as the invocation began, and three
things hold of it. First, the row is one an append of the journal's log was given, a row the run
recorded of an attempt, every byte of its line on disk, and not what a cut write left. The task is the task its task
call in the invocation made, with the id `uuid4` made for it there, or, for a task whose
fingerprint is complete only as it starts, that task with the fingerprint, the outside state's
digest and their parts a runner gave. The queue's skip accepted it: the row holds the
fingerprint the task is judged by, the recorded attempt ended ok and not `partial`, the task's
`on_resume` is not `runAgain`, its key is not one whose attempt the end of the previous invocation
cut, so every in-flight marker of the key the resume read is followed by a row of the key, and
its output reads. And no attempt of the task that the end of any earlier invocation cut, and
none whose journal row could not be written, is one the resume goes by: every in-flight marker
of the key that an earlier invocation left as it ended, and so every task of the key that ran as
one ended, its life begun or its kind one that emits no rows, and every attempt of it whose row
could not be written in one, is followed by a row of the key in the journal the invocation read;
a task whose life could not begin did not start (`Reachable.unbegun_unrun`).
Second, the run recorded the row from the key's notices log `N`, and every row that hands a
session of the recorded life a notice or an answer, in any invocation, is a row of `N`, which
holds every notice and answer it hands. Third, for a count `n`, the row names no life and
`n` is 0, or it names a life that is complete in the key's log with its `n` rows numbered 0, 1,
…, n − 1. The driver got the skipped result that counts `n`, and no other result of `k`. The
task never started in the invocation, and no row of `k` was polled. The flow code was given at
most `n` rows of `k`, and all `n` once `k` is done, and every reader of `k` that ended took
the rows 0 to `n − 1`. So the task's inputs were its params, its input files and its outside
state, which the fingerprint compares; what it was sent while it ran, by a person or by flow code,
it was handed from the notices log the record holds, which the resume does not compare. A
finished attempt's result is final on every resume, whatever notices or answers reached it. Flow
code that runs again sends its notices and answers again; once the queue reported the end of the
skipped task, they reach a life that ended, so they get no number and are handed to no session,
and the flow reads the same results and rows (`Reachable.skipped_sends_unhanded`). A notice of
flow code with an id that the life of the task's record holds, of the same text, gets that
notice's ticket and adds no row, so flow code reads the outcome that life gave it; any other is
refused and recorded. A notice that flow code sends a task before the queue reports its skip,
while a task whose fingerprint is complete only as it starts waits for its dependencies or before
the queue reports the task queued, is held by the run and written into no life; the run decides
it by the same rule as the queue reports the skip, so no notice of flow code stays undecided in a
life no session runs in (`Contraagent/Pipeline/Pipeline/Outcomes.lean`).

`Contraagent/Pipeline/Pipeline/RunSpend.lean` proves that the run spend cap holds across the
invocations of a run. In every state an invocation reaches, what the run spent is what the spend
log's rows charge, and the reservations held are the `reserved` rows that no `charged` row of
their key follows (`Reachable.spend_rows`). A task holds one reservation at most, only while it
runs, and none once its runner returned; so the reservations held are at most the tasks that run,
and so at most the queue's size, or one (`Reachable.held_le`, from `Reachable.running_le`). A
settle takes what its round reported, a cost or none, and its `charged` row charges that cost, or
the round's reservation marked `unknown` (`PipelineState.chargedRow`); in every state, every
`charged` row charges so, and under a cap settles a reservation (`SpendKept.settled`): no step
turns a round whose cost was not known into a charge of 0. Within an invocation the run spend cap
moves by the escrow's steps (`Reachable.spendSince`), so when every round the invocation settled
truly cost what it reported, if it reported a cost, and at most the reservation of its key and `δ`
(`Spends`), what the run spent stays at most the larger of what it spent as the invocation began
and the cap with `δ` for each task the queue may run at once (`Reachable.runSpent_le`). A
resume reads the spend log once it ended its line with no end, so a row a power loss cut short is
read only when every byte of it reached the disk (`spendRead_rows`), and that row is one a change
the run makes appends (`CutWrites`). It counts every launch whose settle the end cut at its
reservation (`resume_runSpend`), so every invocation begins having spent at least what the spend
log charged as any earlier invocation ended (`resume_spent_ge`, `Invocations.began_spent_ge`).
Across every invocation, what the spend log charges, with each reservation held and `δ`, is at
most the cap with `δ` for each task that may run at once (`Invocations.committed_le`,
`Invocations.spent_le`): the settled launches of every invocation, each round whose cost was not
known, one a resume counted among them, at its reservation `r`, cost at most the cap and `m`
overshoots; and what every round truly cost together, each such round at most `r + δ`, is at most
that and `δ` for each (`Invocations.truthSpent_le`). Once the run spent its cap,
the queue defers every task as it would begin an attempt, with cause `run_spend`, and begins none
(`queueEnv_spentOut`, `pass_spentOut_running`); a task whose attempt goes on runs again, and its
round reserves nothing (`reserve_spentOut`). No pass writes a journal row, and no end of a task
with a deferred outcome (`pass_journal`, `done_deferred_journal`), so a later resume, which skips a
task only on a row of its key that the run recorded of a finished attempt, does not skip a task
the run spend cap deferred: the task starts when the resume lets it launch. With the same cap the
resume begins spent out (`resume_spent_ge`) and defers it again (`queueEnv_spentOut`); a resume
given a larger cap or none is outside the description (below).

`Contraagent/Pipeline/Pipeline/SpendLog.lean` proves four more things of the spend log, each by
one induction over the states of an invocation that follows the run spend cap and the spend log
alone (`Reachable.spend_induction`). Within an invocation, the run spend cap holds but for `δ` for
each launch that runs at once: when no prefix of the rows, from those the invocation began with
on, leaves more than `m` reservations unsettled, the run spend cap moves by the escrow's steps with
at most `m` reservations held at once (`Reachable.steps_held`), and what the run spent stays at
most the larger of what it spent as the invocation began and the cap with `m` overshoots
(`Reachable.runSpent_le_held`). Once the run spent its cap, it stays so, and no round launches:
when rows of the log, from those the invocation began with on, leave no reservation unsettled and
charge at least the cap, the log holds no row after them, neither the `reserved` row of a grant
nor a `charged` row, and the run is spent out (`Reachable.spentOut_final`). With no cap, every row
of the log is a `charged` row and no reservation is unsettled (`Reachable.uncapped_charged`,
`Reachable.uncapped_unsettled`), so a resume, given a cap or none, counts only the rounds that
ended, and nothing of a launch that the end cut (`resume_uncapped`). When a full disk let only the
first `k` of a resume's charges reach the disk, so that its invocation did not begin, the next
resume finds unsettled the reservations whose charges did not reach the disk, and counts what the
first resume would have begun with (`resume_cut_charges`), whatever the rows: the resume appends
the charges the latest reservation first, and a charge settles the last reservation of its key, so
the first `k` charges settle the last `k` reservations (`unsettled_take_charges`,
`take_charges_counted`), even of a task that holds two after a `charged` row that a full disk
refused while the run went on.

`Contraagent/Pipeline/Pipeline/Arrivals.lean` proves that the arrivals log records what each
`Arrivals` gave. In every state an invocation reaches, the log's rows are those it held as the
invocation began and then the rows the driver recorded that the run wrote, in order: of each
`Arrivals`, all of them, or, once the run lost one of its rows to a failed append (a full disk,
`PipelineEnv.arrivalsFail`), those before that row's place, for the run writes no later row of it
in the invocation (`Reachable.arrivalsKept`). Each `Arrivals` of the invocation was given the record
that the log held for its flow call and number as the invocation began, as the resume read it; and
while the run lost no row of it, what a reader reads of the log for that flow call and number now is
what the `Arrivals` gave, once it gave an item while it did not follow its record, and else the record
it was given, whose first items are those it gave (`Reachable.record_taken`). The run appends the row
of each such item, every byte of it, before the item reaches the flow code. Once the run lost a row
of an `Arrivals` at a place, the `Arrivals` gave the item there all the same, and what a reader reads
begins with the items it gave before that place and holds nothing past them; only when no row of it
reached the log in the invocation is it the record the `Arrivals` was given
(`Reachable.record_lost`). A row the run was appending as the invocation ended is read by the next
resume when every byte of it reached the disk, and else it is a line the reader cannot read, which
changes the record as a lost row does (`Reachable.resume_records`). So the next resume follows the
record up to that place: an `Arrivals` that gave as many items as its record holds is past its end and
chooses anew in the order its items arrive (`FlowDriverState.nextArrival_past`). The queue's log tells
of each key the driver holds as started as started (`Reachable.started_logged`), and an `Arrivals`
that waits is not one whose next read would not wait (`Reachable.arrivals_woken`).

Across invocations, an `Arrivals` takes the record of the earlier invocation in its order while the
record's items can be had from it (`Invocations.arrivals_take_record`). When the record's item at its
place is the next of one of the `Arrivals`'s sources and the resume skipped the item's task, the
`Arrivals` gives that item, or waits for it until it is given, and still follows its record; or,
when the item is a row past those the skipped result counts, which the record cannot give once that
result was given, or the run marks another attempt than the record does, it stops following its
record there and gives its next item in the order its items arrived, as
`Reachable.nextArrival_item` says, which is sound. `Invocations.skipped_reuses` gives the rest: the
task did not start in the invocation, its result is the skipped one, and once it is given, so are
all the rows it counts. The mark of an item names its attempt: of a result, the id of the journal
row of the attempt (`JournalRow.attemptId`, which the outside makes, `PipelineEnv.attemptId`), and of
a row, the life of the rows. In the invocation that records, each row a read of an `Arrivals` has the
run write names the attempt of the item the read gave the flow code then
(`Reachable.arrivals_marked`): of a result, the id of the row the run made of the key's last attempt,
written whole or not (`attempted`, `handle_result_attempted`), or of the row a resume skipped the
task on. In the next invocation, an item the `Arrivals` gives from its record, still following it,
is of the attempt the record marks, which is the attempt the resume skipped the task on: the id of
the key's last journal row as the invocation began, for a result, and the life of emitted rows that
row names, for a row (`Invocations.arrivals_same_attempt`). Joined, while a resume follows the
record, the flow code reads what it read before: the attempt the recording invocation named for the
result it gave is the attempt of the row the resume skipped the task on, and, the ids of the rows
not colliding, that row is the one row of the journal with that id
(`Invocations.arrivals_read_before`). The theorems' only hypotheses besides the ids of the tasks
(`apart`, `here`) and of the journal rows (`apartIds`) are that the item is the next of one of the
`Arrivals`'s sources, which flow code's determinism gives, that it is a result or a row, and that the
resume skipped its task.

The outcome of a notice flow code sent a task is a source of an `Arrivals` too, added by the notice's
handle. Its item names the notice by its task's key and its place among the notices flow code sent
the task in the invocation (`outcomeItem`, `noticePlace`), which flow code that runs again gives
again; its mark is the notice's ticket (`ArrivalMark.notice`, `noticeMark`): its number in the
task's notices log, or the refusal it got as it was sent, which is its outcome; none for a notice
the run holds, whose outcome it does not know. In every state a run reaches, the run
gave the flow code the outcome of each notice whose outcome it knows, in the step that lets it know
it, its read of the notices log, which tells the driver (`Reachable.outcomes_given`,
`FlowDriver._decided`): the outcome arrives as the run knows it, in the order of every item given,
and its row reaches the arrivals log before the flow code reads it, as every row does
(`Reachable.arrivalsKept`). So does a question, given as the poll finds it, and a time box's deadline,
given by the clock step or by the record (`Contraagent/Pipeline/Pipeline/Deadlines.lean`): as flow code
enters a box whose deadline no row read as the invocation began holds, the run appends its row, every
byte of it, to the deadlines log (`deadlines.jsonl`), in the step that enters it
(`Reachable.deadline_written`; the log's last line is ended in every state,
`ArrivalsKept.deadlinesEnded`), and makes none when the append fails (`deadline_fails`); a box entered
again in a resume takes the recorded deadline and writes nothing (`deadline_recorded`), and a resume
reads the rows only when `deadline_from` is `run` or `chain` (`resume_deadlines`). Every box's
deadline is no later than the deadline of the box it is in (`capped`). The clock step at a reading gives only the deadlines whose
time passed (`clock_gives`) and wakes the `Arrivals` that wait for them (`clock_wakes`), and the give
from the records reads no clock and gives only what a record names (`dueRecorded_gives`). In every
state a run reaches, each deadline given in the invocation was given once, by a reading of the clock
at or past its time or by a record the arrivals log held as the invocation began
(`Reachable.deadlines_due`, from the driver's `Reachable.dueHolds`). A run with a
deadline pending does not settle (`Reachable.settles` takes that none is). An `Arrivals` that follows its record at an outcome gives it from the
record once the run gave it and the notice has the ticket the record marks, waits while the run did
not give it, and else chooses anew in the order its items arrive (`Reachable.arrivals_take_outcome`).
An outcome it gives from its record is of a notice with the ticket that the notice of the recording
invocation had as its row was written (`Reachable.outcome_read_before`). A log keeps its rows across
invocations and numbers its notices by their place, so a number names the same notice: of a task the
resume skipped, a notice with an id that flow code sends again takes effect in the life of the task's
record and gets that notice's ticket, its number or its refusal (`Notices.notify`); a notice with no
id is a new notice each time, with a new number or a refusal, and a notice to a task that runs again
is sent in a new life. The log decides one outcome of a notice, final once decided
(`Notices.Reachable.outcome_final`), and a refusal is the outcome itself, so while a resume follows
the record the flow code reads what it read before. The run knows the outcome of a refused notice
once the notice got its refusal, so an `Arrivals` that follows its record takes it at its recorded place at once when the
notice got the refusal the record marks (`Reachable.arrivals_take_refused`, `resume_takes_refused`),
and the flow code reads that refusal, as the recording invocation did
(`Reachable.refusal_read_before`). At the outcome of a notice refused otherwise than the record
marks, the `Arrivals` chooses anew: a notice with no id that the record marks refused `full` or
`long`, for one, is refused `ended` when flow code sends it again to a task the resume skipped. When the driver closes the flow calls that nothing will answer, no `Arrivals` waits, of
an outcome either (`Reachable.closeStuck_arrivals`): each outcome source names a notice flow code
sent in the invocation (`Reachable.outcomesSourced`), the run does not know an outcome it did not
give (`Reachable.ungiven_unknown`), and the task of a notice whose outcome the run does not know is
open (`Reachable.unknown_open`). The read of a notices log thus changes the driver in its waits for
an outcome, the outcomes given and the `Arrivals` it wakes (`FlowDriverState.DecidedOnly`), which
`handle_parts`, `Reachable.ended_notify` and `Reachable.skipped_sends_unhanded` now say in place of
the waits alone.

`Contraagent/Pipeline/Pipeline/Asks.lean` proves what a run does with the questions a task asks
and the answers flow code gives. Each answer that a key's notices log gained in an invocation
names the life of the key's emitted rows that began in the invocation and a question that life
holds, and a life holds one answer of each question at most (`Reachable.answers_asked`). An answer
of flow code to a question the driver gave it that got no answer, of a life that goes on, is
appended to the task's notices log with the text flow code gave, naming the question by its life
(`questionLife`) and its number, and the tool hands that notice, by its number, to any session of
the life that asks for that question (`Reachable.answer_handed`): the run sends an answer only as the driver notes its question
answered (`Reachable.answersDriven`), and the current life of a log that goes on began in the
invocation (`Reachable.after`), so it held no answer to the question before. A question that
comes while no flow call reads its task's questions is answered at once, with no value
(`Reachable.unread_answered`). An answer to a question no life waits for, of a life that ended or
of a task a resume skipped, is recorded as refused, with its question, and sent to no life
(`answer_not_live`, `Reachable.skipped_answers_refused`). An answer of flow code that the run
could not send, its append refused by a full disk or its value not of the kind's model of an
answer, changes nothing (`answerFailed`). An answer is
a notice of flow code, so the journal row of an attempt whose life got one says `notified` (`answered_notified`),
which the monitor shows; a resume does not read it, and skips such a task as any other. Once the
queue reported the end of a task a resume skipped, a notice of flow code to it adds only a
refusal, with its id and no number, an answer of flow code to it is refused and recorded with no
number, and its notices log is closed and gained no answer in the invocation
(`Reachable.skipped_sends_unhanded`). Of a task a resume skipped, the questions its
recorded life asked reach the flow code as that life asked them: the life the key's last row names
is complete, its `m` questions are numbered 0, 1, …, m − 1, every result of the task counts `m`,
the driver gave the flow code all `m` before the result, and every reader of the task gave them in
order from the first (`Reachable.skipped_asks`); across invocations, that row is one the journal
held as the invocation began, which the run recorded of an attempt of the key from its notices
log, which holds every answer the tool handed a session of the recorded life
(`Invocations.skipped_asks`). A reader that waits for an item is open, gave every row and question
of its task given, and its task's result was not given (`Reachable.reader_waiting`).

`Contraagent/Pipeline/Pipeline/Waits.lean` proves what the run does with a task that waits for an
answer. The tool `ask` never waits: a run of a task whose agent ended its turn while a question of
its life had no answer ends with the stop `asked`, the queue holds the task, queued, marked as
waiting, and runs it again, its attempt going on, once the mark is cleared. In every state an
invocation reaches, of every task the queue holds, its key's notices log is open unless a cancel
marked it, and of a task whose attempt asked question `n`, the life of its emitted rows that began
in the invocation goes on and holds question `n`, and the notices log holds an answer to it exactly
when the mark says the answer reached the task (`Reachable.awaits`). So no queued task waits for a
question that has an answer (`Reachable.waiting_unanswered`), and a task runs again after a
question only once the answer is in its notices log (`Reachable.continued_answered`). The step that
leaves an answer to the question a queued task waits for in the log clears its mark, a wake that
is a step of the run: an answer of flow code, an answer with no value at the poll, an answer of
the close, or the handling of the asked end when flow code answered meanwhile; a pass may then
start the task at any time (`sendAnswer_wakes`, `closeOne_wakes`, `Reachable.answer_wakes`,
`Reachable.pollAsk_wakes`, `Reachable.answered_wakes`). A task that waits does not run, so it holds
no slot, and holds no reservation under the run spend cap (`Reachable.waiting_holds_nothing`): the
queue's bound on the tasks that run and the run's bound on what it spent keep their statements
(`Reachable.running_le`, `Reachable.runSpent_le`). When the flow is quiescent and only answers may
let a queued task start, also when a queued task cannot start only for a claim or a conflict that a
waiting task holds, as when the task whose result a flow call awaits before it answers conflicts
with the waiting one, the run answers with no value, in the order of the queue, the question each
waiting task waits for:
each whose append does not fail gets an answer, its task no longer waits and may start now, and no
flow call is closed first, for the key of a queued task is open in the driver
(`Reachable.no_deadlock`, `Reachable.queued_open`); the queue's loop then makes another pass or
waits for answers, and never stops while a task waits (`close_never_stops`, `afterPass_waiting`).
So a flow call that awaits the result of the task it must answer gets it after the task reads
`no_answer`. An answer whose append fails, of flow code, at the poll or at the close, changes
neither the queue nor the notices logs: its task still waits, its question has no answer, and a
later close answers it (`answerFailed_waits`, `pollAsk_lost_waits`,
`Reachable.closeAsked_lost_waits`). The invariant rests on the queue's
`Contraagent/Dispatch/Queue/Out.lean`: a task the queue ended or deferred left it for good, so no
event of an earlier task of a key ends the logs of a task the queue holds
(`Reachable.ends_out`). A flow call that awaits the outcome of a notice to a waiting task waits for
the task too: the close reads no such wait, the task's handing of the notice or its end answers it,
and its key is open in the driver until then (`Pipeline/Pipeline/Known.lean`).

The argument that such a resume is sound has three points. Flow code is deterministic, so the
tasks it creates, their params and the notices and answers it sends follow from the rows and
results it reads. The record of a skipped task is one result the task could give, for it was
recorded under the inputs the fingerprint compares, and what the task was handed while it ran is
part of the record. And a skipped task gives the flow code its recorded rows and its
result, so a flow call that reads only skipped tasks takes the path it took before; the notices
and answers it sends the skipped task again get no number, and change nothing it reads but the
outcomes of its notices, which are those the recorded life gave the notices of their ids. The
theorems prove the second point, and of the third, that the flow code reads the rows and the
result that were recorded, and that what it sends again is handed to no session once the queue
reported the skip (`Reachable.skipped_sends_unhanded`); the driver gives the results of skipped tasks in the
order of the first run (`next_least`), and the rows of a key before its result
(`give_result_after_rows`). The first point stays outside the proofs.

## What flow code may rely on

`Contraagent/Pipeline/Pipeline/Promises.lean` states the promises that flow code, and a person who
reviews a pipeline, relies on. Each is one theorem in the promise's own words, proved from the
theorems above; the file adds no state and no step. A theorem speaks of a state an invocation
reaches (`PipelineState.Reachable`), after the earlier invocations of the run
(`PipelineState.Invocations`), and takes nothing else but the assumptions below. A resume begins an
invocation of the same run, or the first invocation of a new run that resumes from it
(`resume_from`, `PipelineState.resume`'s `taken`), so each promise holds on a chain of any length of
runs, each of which resumes from the one before or is a resume of it. Another Lake project imports
these promises (`import Contraagent`), as
[Compatibility](../src/contraagent/docs/compatibility.md#the-lean-specification) says.

- A task created in a shield box launches exactly before the end of the run's grace window, a grace
  window after the later of the deadline and the start of the invocation, and before the deadlines
  of its own box and the boxes inside it, whatever the deadlines of the boxes outside it; no task
  launches from the end of the grace window on (`shield_launch`). A time box catches the deferral
  of a task that its own deadline deferred, and every other deferral passes it
  (`box_catches_own`). The run's deadline counts from the start of each invocation, the run's own
  first start, or the first start of its chain of runs, as `deadline_from` chooses; a resume reads
  the deadlines the time boxes of flow code got before only when `deadline_from` is `run` or `chain`,
  and a box entered again takes the one it got, no later than the box it is in
  (`deadline_counts_from`).
- A run that resumes from another takes over its records, each as a resume of it reads it: the rows
  its journal reads, with each key's last row, its place and the keys whose attempts the end cut,
  whose markers it keeps; the notices logs, the emitted rows logs, the spend log, so that the run
  spend cap counts what every run of the chain spent, the arrivals log, the cancels log, whole, with
  the rows in force as a resume reads them, and the deadlines log. It records no row of the cut
  attempt of a cancelled task, which it runs again (`taken_over`).
- A task a run that resumes from another skips gets the result the key's last row in the earlier
  run's journal gives, a row of an attempt that ended ok or of the attempt a recorded cancel ended
  (`taken_result_final`).

- The result flow code gets of a task a resume skipped is the one the key's last journal row gives,
  a row the run recorded of an attempt that ended ok, or of the attempt a recorded cancel ended,
  whatever notices and answers the attempt got (`result_final`).
- Once a skipped task ended, a notice or an answer that flow code sends it again adds no notice that a
  session could be handed (`resent_unhanded`).
- Each life of a task's notices holds one notice of flow code with a given id at most (`notice_once`).
- Flow code reads `handed` exactly when a session of the notice's life was handed it, and `untaken`
  exactly when none was and the life ended (`notice_outcome_true`).
- An outcome flow code read stays in every later state of the invocation (`notice_outcome_final`).
- Once a task ended or was deferred, every notice flow code sent it has an outcome
  (`notice_decided_at_end`).
- A notice whose write failed once its task's life ended gets the ticket the write would have given
  it, each such notice decided in the order sent (`notice_failed_decided`).
- A resume keeps every outcome that the life of the recorded attempt decided
  (`notice_outcomes_resumed`).
- A notice that flow code sends a skipped task again with the same id and text gets the ticket of the
  recorded notice, and any other is refused: `reused` when the recorded life holds the id with
  another text, `ended` otherwise (`notice_resent`).
- A running task the queue marked as cancelled has its key's row in the cancels log, and a cancel
  whose row cannot be written changes nothing (`cancel_recorded_first`).
- Of a key whose cancel is recorded, every result flow code gets is the cancel with the recorded
  reason (`cancel_wins`).
- Flow code gets a task's result, the cancel included, only once the queue ended the task and, under
  `RunnerStops`, no process of it runs (`cancel_stopped`).
- A cancel in force as an invocation began keeps its reason, its task never starts, and flow code
  gets the cancel (`cancel_final`). Which cancels are in force as the next invocation begins, by the
  rule of a resume, the promises of an observed run say (`ObservedRun.cancel_kept`,
  `ObservedRun.cancel_lifted`, below).
- While the run stops, the cancels log stays as the stop found it: the teardown records no cancel
  (`stopped_no_cancel`).
- An `Arrivals` gives its items, of every kind, in the order the arrivals log records, and while it
  follows the record of a resume it gives the record's items in that order (`arrivals_recorded`).
- An `Arrivals` that follows its record can always take the record's next item, or waits for its
  task, or goes on in the order its items arrive once the item cannot be had
  (`resume_takes_record`).
- An item a resume takes from its record is of the attempt the resume skipped the task on
  (`resume_same_attempt`).
- The outcome of a notice refused as the record marks it is taken from the record at once, and flow
  code reads that refusal again (`resume_takes_refused`).
- Flow code gets no more rows of a key than the key's emitted rows log holds of the life that counts
  (`rows_on_disk`).
- The rows of each life of each key are numbered 0, 1, … in order (`rows_numbered`).
- A task whose `on_resume` is `keep`, as it starts again with the fingerprint its cut life began
  with, goes on from the rows of that life: the run carries them into the life it begins, which the
  first session is told and the poll gives the driver from 0 (`keep_goes_on`).
- A task whose `on_resume` is `startOver` or `runAgain` starts over, in a life with no row
  (`not_keep_starts_over`).
- A resume never skips a task whose `on_resume` is `runAgain` (`run_again_not_skipped`).
- The rows a start carries from a life an end cut are, in the new life, the rows of the same numbers
  of the cut life (`rows_carried`).
- A reader gives its task's rows and questions in the order the driver gave them, each once, numbered
  from 0, and all of them once it ended (`reader_in_order`).
- The journal row of an attempt names the life of its key's notices log, and no life of the key's
  emitted rows is after that one (`one_life`).
- A resume that follows its record gives flow code each carried row again at its recorded place
  (`carried_reread`).
- A settle appends one `charged` row of the reported cost, or of the reservation and marked unknown
  when no cost was reported, with a run spend cap or without (`spend_recorded`).
- A launch's cost with its subagents is known exactly when each of them reported one, and then it is
  what they truly cost together (`launch_cost`).
- Under a run spend cap, the launches of every invocation truly cost at most the cap, `δ` for each
  task that may run at once and `δ` for each round whose cost was not known (`run_spend_bounded`).
- A round on a flat-rate login reports a cost of 0 whatever its coding agent reported; its settle
  appends a `charged` row of 0, not marked unknown, and charges the run and its task nothing; it
  reserves 0 and runs under no cost cap; and when what its backend says of the credential is true,
  0 is what it truly cost (`flat_rate_charged`).
- No cap of money refuses a route on flat-rate logins, and one refuses a route exactly when one of
  its credentials is metered and a cap could not count what a launch there costs, or the run spend
  cap could not reserve it (`money_caps_refuse`).
- Every answer of flow code answers a question of the life that asked, and each question gets one
  answer at most (`answer_one_question`).
- Once the flow is quiescent and the run closes the questions, every waiting task has its answer and
  may start, and no flow call was closed before (`no_wait_left`).
- No two tasks of one key run at once, and no process of the launches of a task that does not run is
  alive, on the run's own host or on a worker's, so a key's next attempt starts when no process of an
  earlier one is alive (`one_live_attempt`); the runner's promise holds of the processes on both
  (`runner_stops`).
- When the run's process ends while a launch on a worker waits after a lost connection, a resume
  starts the task, on whatever route, only once the worker has killed what was left of the launch,
  and no process of it is alive then or after (`resume_waits_lost`).
- A confined launch, and every process it starts, reads and writes only what its confinement
  permits, and connects only to a name the confinement, the worker or the route lists, at a global
  address of that name that is not one of the host's (`confined_within`).
- A confined launch cannot reach its worker: every play of a worker whose launches are all confined
  is one `HostPlay` reaches, so the worker's theorems hold with no assumption on the coding agent
  (`confined_apart_worker`).
- With no problem at the run's start, each confined kind has a worker that confines and each of its
  routes can run confined with an accepted credential; the run sends a confined launch only to a
  worker whose hello said it confines, and a worker as installed prepares one only once its canary
  passed (`unconfined_refused`).

The promises assume these things of the outside, each under one name. The ids `uuid4` makes in one
invocation do not collide (`IdsApart`). A launch on the run's own host stops its process group and
waits until no process of it is alive, so the runner's promise holds of the processes on this host
(`LocalGroupStops`); this is code that `tests/test_runtime.py` and `tests/test_platform.py` check.
Of the processes on a worker's host, the promise is proved (`runnerStops_workers`), under the
outside assumptions of `Remote/Worker/Alone.lean` and three more: a process stays in the group of
its launch (`InLaunchGroups`); the run's side of a worker returns a launch's outcome only once the
launch is over (`WaitsOver`), which is code that `tests/test_remote.py` checks; and, after a lost
connection that no hello follows, the bounds of `LeaseFacts`. `RunnerStops` is so no assumption of
its own. What a backend says of a credential is true: a credential it calls flat-rate is charged no
money for a call (`MeteredTrue`). A coding agent that reports a cost on a metered credential reports
the money its session truly cost (`ReportsTrue`). From both, the cost a round reports is the money
its credential was truly charged (`reportsTrue_charged`); over the spend log this is `Spends`, which
also bounds each round whose cost was not known by its reservation and `δ`. Flow code decides by what it read: a flow call that read the same items asks
the same of the run in the same order, so when it asks an `Arrivals` that follows its record for
its next item, it has added the source of that item (`FlowDecides`). `contraagent check` reports
each call of flow code that reads the clock, a file, the environment or randomness, sleeps or
starts a thread, unless a comment on its line allows it (`pipeline/reads.py`), but it finds only
the calls it recognises in the code it follows, so this stays an assumption. A confined launch rests on H1 to H7 and H9, listed below; H8 is proved of the worker's check. The runner's other promises are premises of
the steps of `PipelineState.Reachable`, which the file lists.

Some promises are not stated as theorems there. A `charged` row whose append fails is counted only
on the rows of the spend log (`lost_counted`), not in a run. How a backend tells a metered
credential from a flat-rate login, or a call that reports a cost of 0, is code that the tests of
each backend check, and so is the list-price estimate, which no description holds. A model of
Claude's that is newer than the price table of Claude Code may go past its cost cap by more than
`δ`, so `Spends` does not hold of its round. `LocalGroupStops` does not hold of a
process that leaves its launch's group on macOS, where no reaper runs. A launch on a worker waits
as `WaitsOver` says also after the run ends its connections, and the bound that a resume waits for
is in the task's in-flight marker; both are code that `tests/test_remote.py` checks. A process of
the run that is killed outright while a launch on a worker runs on a connection that is up leaves
no such bound, so a resume may start the task on another route before the worker stopped the
launch; the next worker of the run kills what was left before its hello. A worker
takes the file over only with the number `fresh` gives, which the description of the worker does
not require, so that a worker before the hello never holds the file again is code, not a theorem.

## What flow code observes

`Contraagent/Pipeline/Pipeline/Steps.lean` gives another Lake project words for a run that do not
name the state of the description. Flow code meets a run at its run steps (`RunStep`): the start of a
run, a resume, a task call, a notice or an answer, a cancel, a deadline, a row, a question or a
result given, an item of an `Arrivals`, and the end of an invocation, cut or not. Beside them the run
makes a step of the start and of the finish of each attempt, and a Python task one of each call of
`contraagent.checkpoint`. These are the steps that `RunSteps` of `contraagent.testing` notes, under the same names,
which `tests/test_lean.py` compares (`RunStep.names`). A run step holds the fields of the code's row
that the description decides; the run's id, its starts and its config file, the flow call of a
notice, a cancel and an arrival, a task call's params, the value of a row, a question or an answer, a
result's output and attempt, and what the readers read are not among them. A checkpoint's value is
its JSON text.

`PipelineState.ObservedStep` is a step of `Reachable` with the run steps it makes, and the checkpoint
a Python task makes as an attempt of it runs, which changes no state: the description of the
checkpoints answers it on the values the `checkpoint` steps before it gave (`RunStep.checkpointRows`),
and on rows no step shows, a row whose step a kill cut among them, which the call finds as rows other
threads appended. So every run step of a run is answered after those before it (`Observed.answered`).
Flow code's own run step comes
first, then those the run makes as it handles the queue's events that the step brought
(`handledSteps`): `started` as it writes an attempt's in-flight marker, `finished` as it appends the
attempt's journal row, and the questions of a task given with its result; a cancel's own step comes
after them. `PipelineState.ObservedFrom` is the points a run reaches from a point, and
`PipelineState.Observed` those it reaches from its start, across every invocation of a run and of the
runs that resume from it. A state is observed exactly when it is reached (`Observed.reachable`,
`Reachable.observed`). A resume appends the end of the invocation before it as the code notes it, at
the flow's end, cut by an interrupt, a signal or an error, or none for an invocation killed outright,
as the outside answers: the description does not tell these ends apart, and every promise holds after
each. An attempt that a fresh attempt follows within its task's runner is no step here, for the
description's queue sees the attempts of one running period as one.

`ObservedRun cfg` is a run up to some point, as flow code observed it: the run steps, and the run they
are of. A theorem takes one, the assumption that the ids of each invocation do not collide
(`ObservedRun.Apart`), and the assumptions of the promises it uses, and speaks of the run through
predicates: the run steps of the current invocation (`current`), the start and the finish of an
attempt there (`started`, `ended`), a task a resume skipped (`skipped`), a result flow code was given
(`delivered`) and the result it gets (`gets`), the tasks that run (`runningKeys`, `running`), the
cancels the run holds and the one in force as the invocation began (`cancelReason`, `cancelled`,
`cancelledAtStart`), a resume after an end other than the flow's (`crashed`), a resume (`resumed`),
the invocation after another (`follows`), and a later point of the same run (`Later`), of the same
invocation (`Within`).

These promises are stated in those words, each from the promise of `Promises.lean`:

- A result flow code was given is one the run held at an earlier point, from which it reached this
  one, so every promise of what flow code gets holds of it there (`delivered_gets`).
- Within one invocation, once flow code got a result of a key, it gets no other result of that key
  at any later point of the invocation (`result_once`): the driver keeps every result it holds, and
  holds one result of a key at most. Of a task the run skipped, of the run or of a run that resumes
  from another, flow code gets one result, `skipped`, with the reason of the cancel the run holds
  (`result_final`).
- No two tasks of a key run at once, and no process of a task that does not run is alive
  (`one_live_attempt`).
- Every result of a key whose cancel the run holds carries the cancel's reason (`cancel_wins`), and
  flow code gets a result only once no task of the key runs and no process of it is alive on the run's
  own host (`cancel_stopped`).
- A cancel in force as an invocation began stays, with its reason, and no attempt of its key starts in
  that invocation: no `started` step of the key comes in it (`cancel_final`).
- A `cancel` step that holds and is kept (`RunStep.cancel key reason true true`) holds at every later
  point, and every later invocation begins with it in force (`cancel_kept`). One that holds and is not
  kept, as a cancel that its flow call made after it had received a result that a resume redoes, is in
  force no more as the next invocation begins (`cancel_lifted`).
- A time box flow code enters has a deadline no later than the deadline of the box it is in, so a
  nested box takes the earliest deadline, and the run's box, as flow code takes it at the top level,
  has the run's deadline (`box_deadline_step`).
- The `start` and each `resume` step name the run's starts. The run's deadline counts from the chain
  start the first `start` names, from the first start of the current run that its `start`, or the
  `resume` of a run that resumes from another, names, or from the current invocation's own start, as
  `deadline_from` chooses (`deadline_counts_from`). The time box of the queue is not restated in these
  words: the configuration of an `ObservedRun` is one for all its invocations, while the queue makes
  the run's time box from each invocation's start.
- Every `started` step of an invocation comes after a `call` of its key that the graph took, in the
  same invocation (`called_before_started`).
- A key of a task call's options names one task in an invocation: once the graph holds the task a
  call with the key created, a later call with the same key and the same declaration, unit, `after`
  and params, from any flow call, gives that task, changes nothing and makes one `call` step
  (`key_one_task`).
- Once a `checkpoint` step gave a value, every later `checkpoint` step of the same task, name and
  fingerprint gives that value from the record, in a fresh attempt, a resume and a run that resumes
  from the run too (`checkpoint_from_record`); a `checkpoint` step that raised gave no value from the record
  and recorded nothing (`checkpoint_raised`). These two come from `Runs/Checkpoints/Found.lean`, not
  from `Promises.lean`.
- The `finished` of the attempt whose result flow code gets comes before the `give` of that result, in
  the same invocation (`finished_before_give`, `Order.lean`). A result `skipped`, of a task a resume
  skipped, and a result `deferred`, of an attempt deferred before it launched, have no `finished`. The
  proof joins two invariants of a run: every result the flow driver holds is one the queue's log tells
  of as finished, with its key and its stop (`Reachable.results_traced`), and every `result` event of the
  queue's log has its `finished` step among the run steps of the invocation (`Observed.result_stepped`).
  The queue's log holds the `result` event of every result that finished and is not a skip, a deferral
  or a refused duplicate (`Contraagent.Reachable.finished_recorded`).

## What stays outside the proofs

Five things that the proofs of a run rest on are assumed, not proved.

Flow code is deterministic between awaits: given the same rows and results in the same order,
it creates the same tasks with the same params and sends the same notices and answers, and adds the same
sources to each `Arrivals` in the same order. contraagent's flow loop has no clock, no threads and
no I/O of its own, and `contraagent check` reports the calls of flow code that read the clock, a
file, the environment or randomness, but the specification does not run flow code, so a sound
resume needs this of the flow a user writes. Of an `Arrivals`, `Invocations.arrivals_take_record` takes it as a
hypothesis at each place of the record: the record's item there is the next of one of the
`Arrivals`'s sources (`offers`), as it was in the invocation that recorded it. Flow code that adds
a source from another coroutine of the flow call, at a time that depends on when other items
arrive, may add it later than in that invocation; the `Arrivals` then stops following its record
there, and what it gives after is an order in which its items could arrive, which the run
records. That flow code is correct for any order in which the items of an `Arrivals` arrive is a
requirement on the flow a user writes, not something contraagent gives: the record only lets a
resume take the path the run took.

A runner keeps four promises, which are premises of a task's end
(`PipelineState.Reachable.done`). It returns no outcome with the stop `duplicate_key` or
`skipped`, which the queue keeps for a task it refused and for a task a resume skipped; no
launch ends with either stop (`launchStops_not_own`). And an outcome that is ok, or `cancelled`,
has a stop the queue does not retry. The queue retries by the stop alone (`dispatch/queue.py`), the
run retries only the stops of `RETRY_ON` (`api_error`, `no_output`, `launch_failed`), and no ok
result has one of them, nor is `cancelled` one. The run wraps every runner in its own (`_Marking`), which returns
`launch_failed` for a task whose life of emitted rows could not begin, before the coding agent
or the Python function runs (`NotStarted`). That is a premise of the task's end too, and of its
sessions, emits and polls, which `PipelineState.Reachable` allows only of a task whose life
began or whose kind emits no rows. And a runner settles the reservation of each round of its
task's launches under the run spend cap before it returns the task's outcome, so a task that
ends holds no reservation. Of a round's reservation, `PipelineState.Reachable` takes that its
need is not below 0 (`Reserves`): a round reserves only while the task may still spend
(`Spend.admits`), and a launch's own cost cap (`max_budget_usd`) is not below 0. Of a settle, it
takes that the launch cost no less than nothing and, under a cap, settles a reservation its task
holds (`Settles`).

A runner returns a task's outcome only once every process of the task's launches stopped, and
starts none for the task after (`RunnerStops`), so a process of a task runs only while the queue
runs the task. `Reachable.cancel_stopped` takes that as a hypothesis: the flow code gets a cancel
only once the queue's log tells of the task's end, and no process of it runs then. The promise of
one live attempt of a key rests on it too. Of a launch on a worker,
`Contraagent/Pipeline/Pipeline/Workers.lean` proves it from the worker's description
(`runnerStops_workers`); of a launch on the run's own host it stays an assumption
(`LocalGroupStops`).

The ids `uuid4` makes for the tasks of one invocation do not collide. `PipelineState.Reachable`
names the tasks the task calls made, with their ids, beside the state it reaches, and each theorem that needs them apart takes that as a
hypothesis: of the current invocation, and, for a theorem across invocations, of each earlier
one. Nor do the ids `uuid4` makes for the journal rows (`PipelineEnv.attemptId`): a theorem that
names a row by its id takes as a hypothesis that no two rows of the journal have one id
(`apartIds` of `Invocations.arrivals_read_before`).

A launch goes past its cost cap by at most `δ`, the cost of one API call of its own model, or one subagent it waits for, whose cost comes as that subagent ends: its coding agent
reads its cost after each call and stops past its cap, and a launch under a cost cap stops the
moment some of its spend's cost is not known (`LimitsWatch`). A coding agent that reports a
cost reports what the round cost. The theorems about the spend caps take both as hypotheses on
what each round truly cost, which is outside the run, not on what it was charged: of each launch
of a task (`Spend.Launches`), of each settle of the escrow (`RunSpend.Steps`), and of each round
whose `charged` row the spend log holds (`Spends`). The runner's theorems still take the first as a
hypothesis on what each launch was charged (the runner's `costs`). A round whose cost is not known
(no cost reported, a launch killed before it reported, a coding agent that raised) is charged its
reservation, so its true cost is at most its charge and `δ`; a launch that the end of an
invocation cut has no row of its cost, and the next resume counts it at its reservation in the
same way. The theorems across invocations count `δ` for each such round
(`Invocations.truthSpent_le`). No theorem discharges these hypotheses: what a coding agent spends
and reports is its own.

Beyond these, a theorem of one description states what it assumes of that description's
surroundings, such as the digest of a fingerprint, a row's line or the hub's stores, as the
paragraphs above say.

The description of a run (`Pipeline/Pipeline.lean`) also differs from `pipeline/pipeline.py`
in a few places on purpose. None of them changes a theorem:

- A notice of flow code to a task the queue holds no task of yet begins its new life first, as
  `notify` does while the queue's log tells of no task of its key as queued.
- A carry is one change of the key's emitted rows log in the description, its `began` row then its
  copies. The code appends them one by one. A begin that fails is described as it is for a begin
  that carries nothing, its `began` row written whole or not at all (`PipelineEnv.beginFails`,
  `PipelineEnv.beganWritten`); a copy whose append a full disk refuses while the run goes on, or that
  a power loss cuts, is left out, as the failed append of an emit is. Such a log is one a carry under
  a lower cap would leave: the carried life holds the first rows of the life carried from, and every
  theorem of the logs reached holds of it (`Later.carry`).
- A person's `contraagent notice send` to a task while a resume routes and checks the run is
  refused, for the task's log is closed until the task is queued. The description refuses it
  too: the resume closes every log, and a person's notice begins no life. In the code this
  lasts longer, through the routing and the preflight.
- A notice of flow code to a task that is not queued yet is two appends in the code, the new
  life and then the send; the description makes them one step (`notify`). Each property the
  proofs carry of a notices log is kept by each of the two alone (`NoticesKeep`,
  `Guarded.reopen`, `FlowHeld.reopen`), and a power loss between them is read as one that cut
  the new life after all of its bytes reached the disk (`CutWrites`).
- A begin of a life of emitted rows that fails (`PipelineEnv.beginFails`) writes its `began`
  row whole or nothing in the description (`PipelineEnv.beganWritten`). In the code a full disk
  may also leave the first bytes of the row, a line cut short, as it may of any append to a
  notices log or an emitted rows log that fails while the run goes on. No reader reads that line
  as a row, and the next append to the log ends it, so the rows each reader reads are those of a
  begin that wrote nothing. That the log's last line is not ended until then is left out, as it
  is of every append to these logs that fails while the run goes on (`Pipeline/Pipeline.lean`).
- The description's resume knows which tasks ran as the invocation ended, in the order they
  started (`cutCancels`). The code reads it from the in-flight markers: a marker written as its
  task started, or as its attempt went on once its answer came, names the process that ran it and
  the number of that start in the invocation, and a run that opens writes each marker it keeps
  again without the process (`Run._clear_inflight`). So a marker that names a process is of an
  attempt that ran as the latest invocation ended; a marker that a full disk keeps from being
  written again is said and counted, and is left out. A marker of a cancelled key that does not
  read stops the resume with an error, as a row that cannot be written does (`cutCancelsFail`).
- The poll at a pass gives the driver every new row of a running task at once. The
  description's `poll` gives one row, so one poll of the code is several `poll` steps in a row,
  which `Reachable` allows. The same holds of the questions and `pollAsk`.
- The tool `ask` never waits. When the life holds no answer to the question, it tells the coding
  agent to end its turn, and to call it again with the same question when its session goes on.
  What it tells the agent, and the prompt of the round in which the runner resumes the session
  once the answer came, are left out; a call again with the same question appends nothing and
  asks the answer to the same question (`Emitted.ask_same`), which the tool hands while the life
  goes on (`Notices.handAnswer_found`). Whether a session of a fresh hop or attempt is told the
  life's questions and their answers rests on `told` (`Emitted.toldAsks_current`,
  `Notices.toldAnswers_own`).
- How the runner finds, as the agent ends its turn, the question its attempt waits for is left
  out: a runner returns the stop `asked` only of a question of the task's life that began in the
  invocation and goes on (`StopsAsked`, a premise of the task's end). The code returns it of the
  first question of that life, whichever session asked it, whose answer the notices log holds no
  `answered` row of, leaving out the questions whose answer round the attempt already gave, so
  that an agent that does not read an answer does not wait for it again. An answer that the log
  holds already, appended after the tool `ask` told the agent to end its turn, or after the
  runner read the log, is the run's to see: the run wakes the task at the `asked` event then
  (`PipelineState.handle`), and the round that goes on is the answer round.
- How the tool `ask` compares the value of a question with the questions its life holds is left
  out. The description takes the comparison as the outside's answer (`same` of `Emitted.ask`): a
  question with the value of one the life holds is that question, under its number.
- That flow code begins to read a task (`async for item in pending`) before the first question of
  the task comes rests on the
  order of the event loop: the flow code runs until it is quiescent before the queue starts the
  tasks it created. The description lets the queue start a task at any time. Either way, a
  question that comes while no flow call reads its task's questions is answered at once with no
  value (`Reachable.unread_answered`), so the task does not wait for an answer that nothing will
  give.
- An answer of flow code that the run could not write, its append refused by a full disk or its
  value not of the kind's model of an answer, is described: the code appends the answer before the
  driver notes its question answered, so `PipelineState.answerFailed` is a step that changes
  nothing, and `answerFailed_waits` proves that the task still waits and its question stays open
  to the run's close. An answer with no value that the run sends itself (`no_reader`, `no_answer`)
  and that a full disk refuses is described too: the append writes nothing and the task still
  waits (`pollAsk`'s `written`, `closeAsked`'s `lost`; `pollAsk_lost_waits`,
  `Reachable.closeAsked_lost_waits`), so a later close answers it. An append of a question that a full disk refuses while
  the run goes on is left out, as is every other append to the notices logs and the emitted rows
  logs that fails while the run goes on (`Pipeline/Pipeline.lean`): the description does not say
  that the run closes a question whose row could not be written.
- The append of the notices of flow code that the run held for a key, at the task's start, end or
  deferral, is described as one that writes all of their rows or none (`PipelineEnv.placeFails`):
  the code writes them in one append, and a line a full disk cuts short is read as no row. Of the
  other appends to a notices log that fail while the run goes on, the new life at a task's
  `queued` event matters to `Reachable.start_open`: the description's reopen never fails, while a
  reopen that the code could not write leaves the log closed at the task's start, and the run would
  then write the notices it held as refused `ended`.
- A round of a launch reserves under the run spend cap and settles in the runner's thread, and
  a reservation that does not fit waits there for a settle of another launch. The description
  makes each reservation and each settle a step of a task that runs (`PipelineState.reserve`,
  `PipelineState.settle`), of which a wait changes nothing, and does not say which round of
  which launch a step belongs to; `Execution/Runner.lean` describes the rounds, each reading from
  outside whether the run spent its cap as it begins, and its grant.
- An append of a `reserved` row that a full disk refuses while the run goes on is left out: a
  reservation of the description appends its row whole (`PipelineState.reserve`). The code gives
  that reservation back and does not launch the round (`SpendNotRecorded`): the first round of
  a launch ends the attempt `launch_failed`, and a later round ends the launch on the rounds
  that ran, so every round that ran has its reservation on disk.
- An append of a settle's `charged` row that a full disk refuses while the run goes on is left
  out of the description of a run: a settle of the description appends its row whole
  (`PipelineState.settle`). The code settles the round and goes on (`RunSpend.settle`), so the
  run's spend log lacks the round's charge. `Runs/Spend/Lost.lean` proves of the rows what the
  next resume counts of that round: its reservation (`lost_counted`), nothing with no cap
  (`lost_uncapped`).
- Which rounds report no cost is the reader's of each coding agent's output, which the
  description does not hold: a settle takes what the round reported, a cost or none.
- An append of the resume's `charged` rows that a full disk refuses is left out: the
  description's resume appends the charges of the reservations it finds unsettled whole
  (`resume`, `chargeUnsettled`). The code does not begin an invocation whose resume could not
  append them: it raises `ContraagentError` before any task runs (`Run._open_spend`), so no
  round of that invocation charges a reservation that an earlier invocation left unsettled.
- Every invocation of the description has the same run spend cap (`maxRunSpend`). The code lets
  a resume be given another, larger or none, to run the tasks that were deferred because the run
  spent its cap (`run_spend`).
- The checks of the round that goes on once a waiting task's answer came are the runner's and are
  left out: the run spend check before the round, the rest of the route's credential, and what the
  router does with the round's 429 or its success, as of any round on the route the attempt walked.
  `RetryConfig.continued` takes that round as one run of the attempt, and the queue holds the task
  back from no round for them: a time box, a deferral and the endgame decide whether an attempt may
  begin, and this one began. The run's bound on what it spent holds of the round all the same, for
  it reserves under the cap before it launches (`reserve_spentOut`).
- The runner's end of an attempt that goes on, as the queue cancels its task, is an answer of the
  outside: it launches nothing, holds no reservation, and gives the attempt's launches to the
  journal row of the `cancelled` result the queue records (`cancel`).
- The run's end is not described: the signals that stop it, and its teardown, which stops the
  agents and closes every notices log. A task that waits for an answer as the run is stopped keeps
  no row; the next resume runs it again (`Reachable.running_unfinished`). The next invocation's resume closes every log too
  (`resume`), and a close leaves a closed log as it is, so that invocation begins with the logs
  the description gives it. The start of the teardown is described: the step `stop` (a signal,
  `contraagent stop`, or the cut of the run's end) makes the run stopping until the next resume,
  and a stopping run appends no cancel row and tells the queue no new cancel (`cancelTask_stopping`):
  the flow calls the teardown cancels and closes end `closed`, and the driver's cancels of the
  `Task.cancelUnawaited` tasks no flow call then waits for record nothing (`drive_stopped`,
  `taskCall_stopped`, `cancelTask_stopped`), so the next resume runs those tasks again. In every
  state in which the run stops, the cancels log is the one the stop found (`Reachable.stopped_cancels`).
- The append of a cancel's row that a full disk refuses while the run goes on is one that appends
  nothing (`PipelineEnv.cancelFails`): the code truncates the cancels log to the length it had before
  the write, which needs no room, so the log gains no line, and it tells the queue nothing. A power
  loss that cuts the write is left out: the resume reads the row whole but for its newline, a cancel
  that holds from then on, or a line that is no row, no cancel; either is a state the description
  reaches, by a cancel just before the power loss or none.
- Time boxes are left out of the driver's description. A time box ends no flow call at its
  deadline: past it, each task created under it is deferred (`TaskDeferred` at its await) and the
  flow code goes on, so no `Arrivals` is closed by a time box's clock. An `Arrivals` under a time
  box ends as its flow call ends (`closeArrivalsOf`), which cancels nothing by itself.
- The run tells the driver of each task the queue starts, at its `start` event (`started`, a step
  of `PipelineState.Reachable` whose hypothesis is that the queue's log tells of the key as
  started, `startedOf`), and the driver wakes each `Arrivals` that waits with a source of the task.
  The code then has the next pass of the queue let the flow code run, so that it asks the
  `Arrivals` again; the description lets flow code ask again at any time and says nothing of when,
  so this changes no theorem. What it says is that an `Arrivals` that waits is never one whose read
  would go on (`Reachable.waiting_woken`).
- A marker is written in the runner's thread as its task begins to run (`_Marking`), after the
  queue's pass started the task; the description writes it in the pass, with the rows the
  journal held then. A row the run appends between the two, as the queue ends another task,
  is counted by the code's marker and not by the description's. A marker's place tells a resume
  only whether a row of its key follows it, and no row of its key is appended between, so this
  changes no theorem.
- A journal row whose append raised after every byte of it reached the disk, as when its flush
  fails, is left out: the description has no append that writes every byte and fails. The code
  notes the row as one not written and keeps the task's marker, as for a row cut short; the next
  resume reads the row, which follows the marker, and judges the task by it.
- A marker that cannot be removed is left out: the code says and counts it, and it stays
  (`Run._unmark`); the description removes it. A row of the task follows the place it holds, so
  the next resume finds the attempt finished, and removes it.
- A spend log that cannot be read at all, as the resume reads it, is left out: the description
  has no I/O error of a whole read. The code raises `ContraagentError` as the run opens
  (`Run._open_spend`), and no invocation begins.
- A log of arrivals that cannot be read at all, as the resume reads it, is left out: the
  description has no I/O error of a whole read. The code goes on with no record, so each `Arrivals`
  chooses in the order its items arrive, which is what an `Arrivals` given no record does
  (`nextArrival_past`).
- Of a run that resumes from another (`resume_from`), the journal row it writes of each task it
  takes over (`resumed_from`) is left out: it is the monitor's, and every reader of the journal that
  a resume rests on passes over it for the row of the copy (`journal.resume_rows`). The copy of the
  earlier run's journal (`resumed_from.jsonl`) is described as the first rows of the new run's
  journal, which is how every such reader reads the two files. The run's starts are described
  apart (`Execution/Run.lean`'s `RunStarts`): the configuration of each invocation holds the run's
  time box (`cfg.queue.timeBox`), and the run's deadline by the clock of the deadlines flow code
  makes (`runDeadline`), each counted from the start that `deadline_from` names.

`Contraagent/Remote/Connection/Safe.lean` proves, whatever frames the worker sends and
whenever, that each launch number is sent once (`Reachable.ids_distinct`); that no two
launches of one task, and no two in one working directory, are unreleased at once
(`Reachable.keys_apart`, `Reachable.workspaces_apart`); that a launch whose deadline a tick
passed is released, or the connection cut, by the first tick the kill grace later
(`Reachable.settles`); and that a launch the connection ended itself, at its deadline, on a
cancel or at a cut, is never reported, so the runner takes no output and no change of it
(`Reachable.ended_here_unreported`).

`Contraagent/Remote/Client/Requests.lean` proves, whatever frames the worker sends and
whenever, that the run answers a request of a launch on a worker with the function a launch on
its own host goes through, on the logs of the launch's task (`Wire.request_local`); that the
request changes those logs alone, by appending rows that name the session and the attempt the
run sent the launch as (`Wire.request_own`, `Wire.Follows.callerOf_launch`,
`Wire.Follows.requestOf_launch`); that a request once the connection is cut, or of a launch that
ended or was never sent, records nothing and is refused (`Wire.request_refused`,
`Wire.Follows.refused_after_cut`); and that every reply reports only what the logs hold, in the
state it was written in and in every later one (`Wire.Reachable.replied_recorded`).

`Contraagent/Remote/Mirror/WriteBack.lean` proves, whatever the worker reports, that a
write-back changes a path only through a reported change of a path that stays in the
directory and that the task's patterns declare (`writeBack_declared`); that it writes only
over files that hold what they held when the copy was made (`writeBack_checked`); that a
write-back of a kind with a confinement whose changes go into a git directory, in any form a
host reads as `.git`, is refused as a whole, and that one that writes changes no path in a git
directory (`writeBack_intoGit`, `writeBack_never_git`); that a
failed attempt of a kind that does not keep a failed attempt's changes writes nothing
(`MirrorState.finish_dropped`); and that a copy is written back once
(`MirrorState.finish_once`). `Contraagent/Remote/Mirror/Apart.lean` proves that the
write-backs of two tasks whose patterns the test finds apart end, in either order, as each
would alone, and leave the same directory (`writeBacks_commute`), on a file system that takes
two names for one file only when they are the same folded.

`Contraagent/Remote/Worker/Host.lean` proves, beside the host's operating system as
`HostPlay` takes it and while the coding agent cannot reach the worker, that a working
directory has at most one live group (`Reachable.workspace_alone`); that a launch starts once
(`Reachable.started_once`); that a launch the worker told its connection ended has no live
group (`Reachable.ended_dead`); that a worker that starts leaves no group of the run alive
(`start_none_alive`); and that once a worker's connection ended, a tick the kill time later
leaves no group it started alive (`Reachable.eof_none_alive`).
`Contraagent/Remote/Worker/Alone.lean` proves, on the same terms, that a worker reports a
launch's end only once no process of its group is alive, then or later
(`Reachable.ended_stopped`); that every live group is a launch's of the worker that holds the
file (`Reachable.current_only`), so when a worker starts a launch, no process of a launch of a
worker whose connection was cut, or that died, is alive (`Reachable.launch_alone`); and that
the number a worker takes as it starts is new to the file (`WorkerState.fresh_new`). When the run
loses a connection and the worker's host is out of reach, the run starts another attempt of a
task whose launch was on it no earlier than `ConnectionConfig.freeAfter`, the lease and the kill
grace after the loss, and by then the worker, which heard nothing for its lease, has killed
every process of its launches (`Reachable.lease_none_alive`, under `LeaseFacts`: a bound on a
frame's delivery, on the clocks' drift and on the worker's tick, which the kill grace covers).
A launch the worker refused never starts (`Reachable.refused_unstarted`). The run's side of a
worker returns a launch's outcome only once the launch is over (`LaunchOver`): the worker said it
ended or refused it, the next worker took the file over with a new number (`LaunchOver.hello`), or
the lease and the kill grace passed; then no process of the launch is alive (`LaunchOver.dead`).
Its first comment names what it takes of the operating system: process group numbers, a kill
that ends a group before the worker's hello, and a PID namespace around a confined launch.
`Contraagent/Pipeline/Pipeline/Workers.lean` joins this to the run: when every process on a
worker's host is in the group of one of the invocation's launches (`InLaunchGroups`) and the run
takes each launch of a task that does not run as over (`WaitsOver`), a process of a task runs on a
worker only while the queue runs the task (`runnerStops_workers`). When the run's process ends while
a launch waits after a lost connection, the task's in-flight marker holds the lease and the kill
grace after the loss, and a resume starts the task no earlier (`resumeStart`); the launch is over
then (`HostPlay.LaunchOver.resumed`).

A kind's confinement lists what its coding agent may read, write and connect to. The proofs
about it are in `Contraagent/Remote/Confine/` and `Contraagent/Remote/Worker/Confined.lean`,
one or more for each promise of the documentation:

- A confined kind runs on no host but a worker's, and on no worker whose canary did not pass.
  With no problem from the check, each confined kind has a worker and each of its routes can run
  confined with an accepted credential (`problems_none_has_worker`); with none at the run's
  start, its worker confines (`start_none_confines`); the run sends a confined launch only on a
  connection whose hello said the worker confines (`WirePlay.Reachable.confined_after_canary`),
  and the worker, as installed, prepares one only when every item of its canary passed
  (`prepare_after_canary`).
- A launch's processes see nothing but what the confinement shows, what the launch needs and
  what the worker shows every launch, besides what is no path of the worker's host (a new
  `/tmp`, a new `/proc` of the launch's own PID namespace, a new `/dev` with bubblewrap's
  devices, and the names of the links the plan makes, each of which leads under a shared path):
  what a plan shows is under one of them, and any other path does not exist in it, but as a
  directory above a mount (`Plan.sees_listed`, `Plan.unlisted_absent`). Their working
  directory is under the copy (`Plan.cwd_shown`).
- A path of the worker's host that the kind hides is never shown, whatever the values of the
  task call: no mount shows it, a process may neither read nor write it, and the Landlock rules
  alone refuse both (`Plan.hide_never_shown`). The rule is over the declaration's templates: for
  any values, a path the kind shows as it is lies in no hidden path, and each hole is one the
  declaration made, a hidden path and the value of one field (`fill_clear`, `fillHoles_clear`),
  which building a `Confinement` checks (`clearOfHide`). So is any path in a hidden one that no
  hole holds, and any path of the host that names a hidden file by device and inode, with the
  kind's mounts made from the files the worker identified and the worker's check clean (H5, H7,
  H9, `apartByFile_apart`) (`Plan.hide_unread`), and under a hidden path a launch reads only in its holes, each one entry
  of the hidden directory (`Plan.hide_shows_only_holes`). The Landlock layer holds the rules that
  let a process list a directory, beneath it, and they let it read no file there
  (`Plan.lists_beneath`): a hidden path's names are kept out of a listing by the mounts, as a
  directory bubblewrap makes names only what lies on the way to a mount (`listing_leads`), and
  in a hidden one only a hole (`Plan.hide_listing`). That Landlock's listing rule reads no file
  is also the canary's item 18. How the worker shows a path entry
  by entry but what is hidden, finding each hidden path by its device and inode
  (`confined.assemble`), and which directories it lets a launch list (`confined.listable`), is
  the worker's code, tested and not proved: the plan is refused as misplaced when a path it
  shows lies in or above a hidden path but in a hole, or a hole is not one entry below one.
- No file of a confined launch's copy is in a git directory, by its place in the copy or by its
  path on the run's host: every file the run puts there (the working directory's, the call
  file, its input and output files, the files of the plugin directories, the settings and the
  context files) passes one refusal (`frame`), whatever the patterns, the values filled in and
  the files the launch names (`copy_no_git`). Of the runs directory and the config file, a copy
  holds only the launch's own call file and its run's outputs (`leftOut`, `copy_leaves_out`).
- A placeholder's value never names a path outside its declared parent: a value fills a field
  only when it is a name of one segment, so the filled path is the declared parent followed by
  names alone (`fillPath_parent`, `fillPath_named`, `fillPath_within`), and the worker shows it
  only when it passes through no link below the path of its `read` or `offer` that holds it, so
  the path the host resolves it to lies under the declared parent as that path resolves
  (`throughNoLink_resolved`, `fill_resolved_within`). The worker shows it there, where its links
  lead (`HostPath`), not at the path written through a link above the offer.
- The coding agent's add-ons that a kind asks for are shown read-only at their own path, and
  no process writes under one (`Plan.addOn_read_only`). No file that the coding agent's backend
  names as holding a secret (its login, settings or config, `Needs.secrets`) is shown: nothing a
  plan shows of the worker's host is that file, above it or under it, and a plan that would
  show one is refused as misplaced (`Plan.secret_unshown`). Which paths are add-ons, and that a
  link in one is followed only to a path the worker offers, is the worker's code
  (`confined.add_on_paths`), tested and not proved.
- They write only in the `write` directories, the output files' and session directories, the
  state directory, `/tmp` and `/dev` (`Plan.writes_listed`), and never a file shown read-only
  (`Plan.readOnly_unwritten`).
- They connect only to the names of the confinement, the worker and the route, at the port an
  entry names or else 443 for HTTPS and 80 for HTTP, and only to a global address that is not
  one of the host's, whatever name was asked for: never to a loopback, private, shared,
  link-local or unique-local one, a cloud's metadata among them, nor to an IPv6 address that
  carries such an IPv4 one (`egress_listed`, `egress_port`, `egress_only_global`,
  `refused_forms`, `refused_metadata`, `Plan.only_egress`, `Plan.egress_listed`,
  `egress_promise`).
- So do the coding agent's subagents, shell commands, MCP servers and hooks: every process of the
  launch, and what a process outside does at its request (`Plan.descendants_within`,
  `Plan.descendants_connect`).
- A worker makes no weaker plan: a plan that is made rests on every mechanism and allows only
  what the confinement permits (`compile_ok_sound`, `Plan.sound`); it is refused when a
  mechanism was not measured, naming exactly those, or when its paths are misplaced
  (`compile_error_missing`, `compile_error_misplaced`); and it is made otherwise
  (`compile_complete`). A Landlock layer more never allows more (`Restriction.allows_more`,
  `Descends.allows`), and the Landlock rules alone keep writes in the writable directories
  (`Plan.rules_write_within`).
- The canary's plan uses every kind of rule a plan can use, and the canary checks each
  (`canary_covers`); an item with no outcome or an unexpected one fails it
  (`Hello.unknown_fails`).
- Two launches of a worker share only the worker's shared paths, read-only
  (`Plan.copies_apart`).
- A file the confinement hides is not sent, is in no copy, and the run's working directory is
  not shown (`copy_within`, `copy_hidden`, `begin_hidden`, `Plan.hidden_unmounted`), whatever
  the worker does.
- A launch's variables are contraagent's, the backend's, the credential's, `Pipeline(env=)`'s
  and the egress's: none is the worker's (`Plan.env_listed`).
- A confined launch cannot reach its worker: no plan shows the file of records, the launch has
  its own PID namespace, and no shared path is writable (`Plan.apart_worker`,
  `Plan.shared_unwritten`, `agent_apart`). So when a worker's every launch is confined, each
  step its agents take, or a process outside takes for them, is one `HostPlay` has already, and
  every play the worker reaches is one `HostPlay` reaches (`ConfinedReachable.host`). The
  theorems of `Worker/Host.lean` then hold with no assumption on the agent
  (`ConfinedReachable.workspace_alone`, `.started_once`, `.ended_dead`, `.eof_none_alive`,
  `confined_start_none_alive`).
- A launch on a login gets a copy of it, and the worker's login changes only to a login of the
  account it named, newer than it: the decision writes back exactly then
  (`loginWriteBack_written_iff`), a write-back puts the copy's content in place and nothing
  else (`settleLogin_written`), any other outcome leaves the worker's login as it was
  (`settleLogin_kept`), so the login after a launch is one of the two (`settleLogin_only`); a
  copy as the worker placed it writes nothing, and one that is not a regular file the worker
  reads is discarded (`settleLogin_unchanged`, `settleLogin_unfit`).
- Each refusal of the check and the run's start is exactly its condition: a confined kind with no
  worker (`here_iff`), a route that cannot run confined (`unconfinable_iff`), a credential type other than
  `api_key`, `oauth_token`, `gateway`, `bedrock`, `vertex`, `subscription` and `ambient`
  (`unaccepted_iff`), a `changes`
  pattern under no `write` directory (`outside_iff`) or one that may cover `.git` when the
  patterns do not leave it out (`git_iff`), a path of the worker's host whose declared parent its
  worker does not offer (`unoffered_iff`), or that may be the run's working directory or lie
  under it once filled in, which a launch sees only through its copy (`underWorkdir_iff`), a mount over what the kind writes or changes or on a
  git directory (`mountOver_iff`, `mountGit_iff`), a kind without a confinement on a worker of a
  confined kind (`mixed_iff`), and a worker that does not confine, macOS and a worker that runs
  as root among them (`unverified_iff`, `not_linux_refused`, `Hello.root_iff`, `root_refused`).

## What stays outside the proofs

The theorems about a confined launch rest on seven assumptions of its surroundings, each a
hypothesis of the theorems that need it (`Contraagent/Remote/Confine/Assumptions.lean`).

1. The kernel enforces a launch's plan and passes it on to every process of the launch: the
   namespaces, the mounts, seccomp, Landlock and `no_new_privs`. It judges a path once it has
   resolved it (`KernelEnforces`, `KernelEnforcesActs`). The canary of each worker, the e2e and
   live tests support it.
2. What the canary measured is what the launch's child sees, since the canary starts the way a
   launch starts (`MeasuredAsSeen`).
3. No process outside the confinement acts for the launch (`NoOutsideActs`). A plan makes no
   socket mount but the directory of the launch's sockets and passes no descriptor but 0, 1 and
   2 (`Plan.only_egress`), which is proved; what remains is the egress itself, what runs behind
   a name the confinement lists, and a socket under a path of the host a launch is shown (its
   kind's `read` and mounts, the worker's `read`), whose process outside could act for the
   launch. The worker refuses a launch when it finds such a socket before the launch
   (`confined.socket_under`, tested, not proved), but a socket made there while the launch runs
   is reachable, so a kind shows only paths whose content does not change.
4. The egress resolves names and tells the host's own addresses right (`EgressResolves`). Its
   decision is proved; domain fronting, data sent through DNS or through a listed API, and what a
   listed service does are not described.
5. bubblewrap makes the mounts it is given and no other (`BwrapMounts`): `/proc`, `/dev` and
   the links are mounts of the plan, and the worker gives bubblewrap one group of mount
   arguments for each, in the plan's order. A path of the host the kind shows is mounted from
   the descriptor the worker opened as it identified it (`--ro-bind-fd`), never one of a link,
   which bubblewrap would follow, so a rename on the
   host after the walk changes nothing the launch sees; the canary needs bubblewrap to take
   these. The arguments a plan becomes are tested (`tests/test_confined.py`), not proved.
6. The worker that said hello runs the code as it was installed (`WorkerAsInstalled`, and `h6`
   of `Worker/Confined.lean`). A container per run starts from its image each time; an ssh
   worker needs a user that never ran an unconfined agent, or an install that user cannot write.
   A worker whose launches are all confined keeps it, since no plan lets a launch write the
   install (`Plan.shared_unwritten`).
7. Inside a path the plan shows whole, a path names its file and only it (`OnePathPerFile`): a
   hard link or a bind mount below a shown directory that names a hidden file would show it
   again. Nothing checks this; a kind shows only directories that hold no such name.
8. No path the plan shows whole, and no directory above one, is a hidden path itself by its
   device and inode, but a hole's own hidden path (`ShownApartByFile`). This is proved, not
   assumed: the worker compares them before each launch, for the kind's paths through the
   descriptors it mounts from (`apartByFile`, which `confined.apart_by_file` runs on the
   identities it observed: of each path the kind shows and each directory above it, the device
   and inode of the descriptor it opened at that step, entry by entry from the root), and its clean answer gives H8 (`apartByFile_apart`). A bind mount, a
   file system that folds case or a rename after the walk that would show a hidden path refuses
   the launch.
9. No path the plan shows whole, and no directory above one, is the file of a path in a hidden
   one, below it (`NoHiddenAlias`). In a directory it walks, the worker shows no regular file
   with another name and no mount's root (`confined.assemble`, tested); what is assumed is that
   the host made no such alias, a bind mount or a hard link of something in a hidden path,
   outside every walked directory. A limit beside H7.

Outside the promises too, as the documentation says: what a launch can read, it can send to the
model's provider and to a listed name; the credential a launch uses is readable inside it, and
a copy of a login is judged by the account its file names, not by the provider; a
fault of the kernel breaks every namespace; a launch may use all the CPU, memory and disk; the
content of what it writes is the contract's and the write-back's to check; a run's own host
gets nothing from confinement; and a launch sees the system directories, the coding agent's
install and the names of the directories above a mount.

## How it is checked against the code

`tests/test_lean.py` and `tests/test_lean_scenarios.py` run with the other tests of
the Python package:

- Each Lean file is named after a module that exists, and the Lean imports follow
  the layers of `_internal`.
- The names that the specification shares with the code are the same on both
  sides. `lake exe contraagent-lean vocabulary` prints them,
  `tests/lean/vocabulary.json` holds them, and the test compares them with the
  code's: the stop values of `dispatch/task.py`, and the stops of a launch, the
  members of `Stop` in `backends/launch.py`.
- A run's log, the work queue, the flow driver, the failover breaker, a resume, the
  task graph,
  the host's room, a credential pool, the credential rests, a run's services, the
  attempts of agent tasks, the hub's logs, the relay, the hub's retention, the
  test of two tasks' `changes` patterns, the run spend cap with its spend log, the caps of money,
  a connection to a worker, the write-backs of its copies and a run's workers on a host answer what
  their specifications do. A scenario of the breaker is a chain of routes and a list of
  calls of a `Router`, each at a time the scenario gives (`Conformance/Router.lean`,
  `tests/lean/router_scenarios.py`, 100 scenarios in
  `tests/lean/router_scenarios.jsonl`). A scenario of a resume is the rows of a
  journal, some keys with rows of earlier attempts, the in-flight markers the run left,
  some of which do not read, and the tasks the resume is asked about; it is played on
  `resume_skip` over what `Journal` reads from a log of those rows and what
  `unfinished_keys` reads of those markers (`Conformance/Run.lean`,
  `tests/lean/resume_scenarios.py`, 100 scenarios in
  `tests/lean/resume_scenarios.jsonl`). The player also reads whether flow code sent
  a row's attempt notices, which no skip reads, the life of the task's emitted rows that a row names, and
  the emitted rows logs of some keys, each as the changes that made it, some lives begun with a
  fingerprint or as carries; each task says what a resume does with it (`onResume`), and, when the
  scenario asks, it compares, of each task the resume
  does not skip, whether the life the task begins carries the current one and how many rows it holds. A scenario of
  a log is a list of appends,
  some cut after any of their bytes, and of ends of the line with no end, as a run makes
  them when it opens, and how a reader then finds the log: as it is,
  gone, or a folder in its place; it is played on `append_lines` over a file whose
  write fails as on a full disk and on `end_line`, and the complete lines, the line with no end and what
  `read_log` reads of the log as found are compared (`Conformance/Files.lean`,
  `tests/lean/logs_scenarios.py`, 200 scenarios in `tests/lean/logs_scenarios.jsonl`).
  A scenario of the changes patterns is two tasks' patterns, from segments with every
  wildcard, `**`, `.` and letters in either case, and the real path of each task's
  working directory: one, one under another, or apart; the pairs `may_overlap` and
  `overlap` give are compared (`Conformance/Changes.lean`,
  `tests/lean/changes_scenarios.py`, 300 scenarios in
  `tests/lean/changes_scenarios.jsonl`). `tests/test_conflicts.py` holds the reading of
  a pattern to `Path.glob`'s: of random pairs of patterns over a tree of files, every
  pair that covers a file of both, as `scan` finds them, is found to meet. A scenario of a
  connection to a worker is its timeout grace and kill grace and a list of calls, the worker's frames
  among them, for launches sent and never sent (`Conformance/Connection.lean`,
  `tests/lean/connection_scenarios.py`, 120 scenarios in `tests/lean/connection_scenarios.jsonl`).
  A scenario of the write-backs is a set of paths, a file system that tells case apart or not,
  and copies made, writes from outside and attempts that end with the worker's report
  (`Conformance/Mirror.lean`, `tests/lean/mirror_scenarios.py`, 120 scenarios in
  `tests/lean/mirror_scenarios.jsonl`). A scenario of the workers on a host is a list of their
  calls and of groups that end on their own (`Conformance/Worker.lean`,
  `tests/lean/worker_scenarios.py`, 120 scenarios in `tests/lean/worker_scenarios.jsonl`).
  A scenario of a kind's confinement is a launch's input over host paths that may meet and the
  mechanisms a worker measured, an egress's names, addresses and requests, hellos, kinds with
  their routes, workers and `changes` patterns, and the files of a working directory; the plans
  or refusals of the launch and of its canary, the egress's answers, each hello's verdict and
  mechanisms, the problems of the check and of the run's start in order, the files sent, and
  what the worker does with copies of a login, given as logins and as contents, are
  compared (`Conformance/Confine.lean`, `tests/lean/confine_scenarios.py`, 70 scenarios in
  `tests/lean/confine_scenarios.jsonl`).
  A scenario of the graph is some declarations
  and a list of task calls, each by a flow call (`Conformance/Graph.lean`,
  `tests/lean/graph_scenarios.py`, 150 scenarios in
  `tests/lean/graph_scenarios.jsonl`). A scenario of the host's room is some needs
  and a list of calls, each with what the host reads then, and the answer, the
  baseline and the running tasks are compared after every call
  (`Conformance/Capacity.lean`, `tests/lean/capacity_scenarios.py`, 80 scenarios in
  `tests/lean/capacity_scenarios.jsonl`). A scenario of a pool is its members, its
  strategy and its cool-down, and a list of picks and 429s, each at a time the
  scenario gives (`Conformance/Pool.lean`, `tests/lean/pool_scenarios.py`, 100
  scenarios in `tests/lean/pool_scenarios.jsonl`). A scenario of the rests is some
  credentials with their caps and a pool, and a list of readings, refused launches
  and questions, each at a time of day, with what the quota rule and the accounts
  answer then;
  the answers and what `on_change` is told are compared (`Conformance/Quota.lean`,
  `tests/lean/rests_scenarios.py`, 40 scenarios in
  `tests/lean/rests_scenarios.jsonl`). A scenario of the services is
  the claim names that stand for one, the cool-off, and a list of tasks, restarts and
  ends of the run, each with the clock's reading and what the start or the stop of each
  service does then; the answers and the lines of `services.jsonl` are compared
  (`Conformance/Services.lean`, `tests/lean/services_scenarios.py`, 40 scenarios
  in `tests/lean/services_scenarios.jsonl`). A scenario of attempts is a failover
  chain and some tasks that run one after the other on its breaker, each with its
  attempts' rounds: what a launch on each route gives, which routes rest, whether
  the task is cancelled, what other tasks do to the breaker meanwhile, and, under a
  run spend cap, whether the run is spent out as each round begins
  (`HopOutside.runSpent`), what the round's reservation is granted or that it finds the
  run spent out (`HopOutside.grant`), and whether the run is spent out as each attempt
  ends. It is played on `RetryingRunner` and `AgentRunner` with coding agents that
  answer from the script and a run's escrow (`RunSpend`) set to give each answer where
  the code asks it, and the results the runner journals (`on_attempt`, of the attempts a fresh
  attempt follows), each task's result and the breaker's switches are compared (`Conformance/Runner.lean`,
  `tests/lean/attempt_scenarios.py`, 60 scenarios in
  `tests/lean/attempt_scenarios.jsonl`). A scenario of the hub's logs is a list of
  appends, closes, ticks, reads, sweeps, drops and starts on three logs of two runs,
  with seals that fail and processes that die at a step of a seal; the answers, and
  the index rows, the objects and the files after the last step, are compared
  (`Conformance/Segments.lean`, `tests/lean/hub_scenarios.py`, 40 scenarios in
  `tests/lean/hub_scenarios.jsonl`). A scenario of the relay is one run's logs
  that grow, passes of the relay, a hub that loses lines or prunes the run, a relay
  that starts again without its progress, and a new run in the same directory; it
  is played on `Relay` over a run directory and a `Hub` in memory, and the requests
  of each pass, the relay's progress and the hub's lines are compared
  (`Conformance/Relay.lean`, `tests/lean/relay_scenarios.py`, 60 scenarios in
  `tests/lean/relay_scenarios.jsonl`). A scenario of the flow driver is a flow made
  as data: waits, tasks, Tasks awaited or not, Tasks that are cancelled when one of
  them fails, flow code that fails or goes on when it is cancelled, how each task
  ends, the tasks the queue holds from its start, and the order in which the results
  come. The flow is run on `FlowDriver` with a board in the queue's place, and the
  calls that the run makes on the driver are kept with the scenario. The
  specification is played on those calls, and what the driver answers each call,
  the tasks it gives the queue, the keys it cancels and how each flow call ends are
  compared (`Conformance/Flow.lean`, `tests/lean/flow_scenarios.py`, 40 scenarios
  in `tests/lean/flow_scenarios.jsonl`). The player also plays the calls of a flow
  that reads a task's rows and questions (`emitted` and `asked`, the run's word that the task sent
  one; `read` with the flow call that reads, `nextItem` with the reader, `answer`,
  `waitsForTasks`, and the count of rows and questions a result carries), and then reports what
  each reader took and its state, the questions that got an answer, and the readers that wait
  before each call and after the last (`readerWaits`); and the calls of a flow that reads through an `Arrivals` (`arrivals` with its
  sources, its record and the record's marks, `addSource`, `nextArrival` with the marks the run
  answers, `closeArrivals`, and `started`, the run's word that the queue started a task), and then
  reports what each `Arrivals` gave, whether it follows its record and its state, the rows the
  driver recorded with their marks, and the `Arrivals` that wait before each call and after the
  last (`waits`). Which
  call comes when is decided by asyncio and by the flow code, and the specification
  does not describe it. A scenario of
  a prune is what a hub holds: runs with their activity and file refs, transcripts of
  those runs and of run uids the hub no longer holds, heartbeats, blobs, and runs
  pruned before, with times at the edge of the cutoff and of the grace. It is played
  on `Hub.prune` over a hub in memory, and the report and what the hub holds after
  are compared (`Conformance/Core.lean`, `tests/lean/prune_scenarios.py`, 70
  scenarios in `tests/lean/prune_scenarios.jsonl`). A scenario of the blobs is a list
  of steps at times the scenario gives: a relay asks for a blob, stores one or sends
  a file ref, and a prune runs, with steps of relays that come after it read the file
  refs and before it removes a blob; what each step answers, the blobs held with
  their dates and the blobs that file refs name are compared
  (`tests/lean/blobs_scenarios.py`, 150 scenarios in
  `tests/lean/blobs_scenarios.jsonl`). A scenario of the run spend cap is a cap, or
  none, what the run spent before, and the reservations and settles of the launch rounds
  of three tasks in any order, each task's in turn; and some spend logs, each of rows of
  any of the tasks in any order. The steps are played on `RunSpend.try_reserve`, which
  answers what `RunSpend.reserve` of the specification does, and on `RunSpend.settle`;
  the player also checks that `RunSpend.reserve`, which waits, gives what each answer
  says. Each log is written by `runs/spend.py`, read, and then given the charges a run
  appends as it opens. What each step answers, what the escrow holds after it, and what
  each log charges, leaves unsettled and is given by a resume are compared
  (`Conformance/Spend.lean`, `tests/lean/spend_scenarios.py`, 300 scenarios in
  `tests/lean/spend_scenarios.jsonl`). Each amount is a whole number of quarters of a
  USD, which a float holds exactly, as it holds every sum of them that a scenario
  reaches, so the two sides are compared with no rounding. A scenario of the checkpoints of a
  Python task is the calls of `checkpoint` that runs of one task make on one log: each with
  its name, fingerprint and attempt, the value `fn` returns or none when it raises, rows other
  threads append while `fn` runs, and whether the append reaches the log, else `OSError`. What
  each call gives, whether it called `fn`, whether the value came from the record, and the rows
  at the end are compared (`Conformance/Checkpoints.lean`, `tests/lean/checkpoints_scenarios.py`,
  300 scenarios in `tests/lean/checkpoints_scenarios.jsonl`). A scenario of the caps of money
  is a kind's `max_spend_usd` and `max_budget_usd` and the run spend cap, each or none, whether
  the route's coding agent reports a cost, one to three credentials, the route's own or a pool's
  members, each metered or not and reporting a cost of 0 or not, as a backend of the player's
  says, and up to three launch rounds on them. The refusal on each credential
  (`_money_problem`) and of the route (`_route_problem`), and, of each round, what it holds once it
  reserved (`Spend.reserve`), its cost cap, the cost `Backend.run` reports and what its task and
  the run spent once a round of `contracts/contract.py` settled it (`_round`), are compared
  (`Conformance/Plan.lean`, `tests/lean/money_scenarios.py`, 300 scenarios in
  `tests/lean/money_scenarios.jsonl`), in quarters of a USD as above. A scenario of
  the queue scripts everything a queue does not decide: how each attempt ends and
  how long it takes, what a resume skips, what the runner defers, the task the
  runner gives as a task starts (for some tasks another task, of which the queue
  takes the fingerprint only), what a result's follow-up queues and what is
  cancelled, on a clock that only the scenario moves.
  `lake exe contraagent-lean queue` plays scenarios on the specification
  (`Conformance/Queue.lean`), and `tests/lean/queue_scenarios.py` plays the same
  ones on `WorkQueue`. `tests/lean/queue_scenarios.jsonl` holds 150 scenarios with
  what the specification reports for each, and `tests/test_lean_scenarios.py` plays
  them on the code: the two lists of events must be equal.

A scenario plays a module one step at a time, on a clock that the scenario moves.
A run has threads, processes and the real clock. `tests/lean/trace.py` therefore
notes what a `WorkQueue` reports while it runs as it does in a run, and
`lake exe contraagent-lean trace` checks that log against the conclusions of the
theorems about the queue (`Conformance/Trace.lean`): no task starts before the
tasks it comes after finished, no task finishes twice, a queue that ran to its end
finished every task it accepted, and the tasks the log shows running stay within
the queue's size, the capacity of each claim name and one task for each key.
`tests/test_lean_traces.py` does so for queues that run random tasks on threads.
With `CONTRAAGENT_TRACE=<folder>`, a test session notes every queue of its process,
whichever tests it runs, and `uv run python tests/lean/trace.py <folder>` checks
them; a session of every test notes about 1500 queues.

A run joins the queue, the driver, the graph and the logs of its tasks, and no scenario of one
part plays the joins. `tests/lean/run_trace.py` therefore notes, while a run of
`Pipeline.run_async` runs, each step that `PipelineState.Reachable` makes one, in the order the run
made them, with what the outside answered in it: each call of the queue (a pass, a task's end, the
give-up, and the `extend` and the `cancel` the driver makes), with the events it reported and what
its callbacks answered (the cap of each kind, the capacity of each claim name, the conflicts, the
fingerprint as a task starts, the runner's deferral, the estimates), on a clock that stands still
within the step; each task call of flow code, with what the graph and `task_of` made of it; each
call of the driver and each of its own steps, with what it answered; each poll; each notice that a
person or flow code sends, and each take; each emitted row; each reservation and settle under the
run spend cap; each cancel of flow code, with its reason and what it answered; the stop of the run;
and each resume, with the markers that do not read. After each step it reads what
the run's files hold, as the code's readers read them: the rows each log gained, the markers
written and removed, and what the run spent and holds under its cap. The steps flow code observes
(a task call, a notice, a cancel, a deadline, a give, a read of an `Arrivals`, the stop and a
resume) the code makes at points of its own (`dispatch/steps.py`), which the recorder watches as
`contraagent.testing.RunSteps` does; its other hooks wrap methods of the code, do what those do, and
are in place only while a recorder is entered. `lake exe
contraagent-lean pipeline` plays the steps on `PipelineState` through the functions `Reachable`
uses (`Conformance/Pipeline.lean`), and reports after each step the same, with the premises of
`Reachable` that the step does not meet; and as each invocation ends, the rows of every log, the
markers, and the driver's results given, each with the reason the cancels log records of its key,
rows given, flow calls, readers and `Arrivals`
(their items, whether they follow their record, and whether they wait), the questions it gave of
each key, the questions that got an answer, and, when flow code
sent a notice with an id, each notice it sent with its id, its ticket and the outcome its key's log
decided (`outcomeOf`). The player also
plays a question of a running task, its poll, an answer of flow code, the tool's handing of an
answer, the close of the questions, and the calls `iterateAsks`, `nextAsk` and `closeAsks`. The player writes a row
of a log in a format of its own, whose laws it proves (`formatOf`), so the logs are compared by the
rows their readers read. `tests/test_lean_runs.py` compares the two for the runs of the tests of
the run's wiring, about 240 runs and 8700 steps, and for 40 random small flows over a stub agent, each
run and resumed (`tests/lean/run_flows.py`). With `CONTRAAGENT_TRACE=<folder>`, a test session notes
every run of its process too, and `uv run python tests/lean/run_trace.py <folder>` checks them.

Where the code makes a step of the description otherwise, as "What stays outside the proofs"
lists, the noting follows the description. The code's attach of the driver to the queue, after
the run's routing and its preflight, is one `attach` step, as in the description: the queue takes
the tasks flow code created before it, reports their events and the skips of a resume there, and
the run decides there the notices it held for a task the resume skipped; an invocation that ends
before the attach, its routing or its preflight having raised, is played to its end as any other. A notice of flow code is one `notify` step, or
`notifyFailed` when its append raised; a wait of flow code for its outcome is one `awaitOutcome`
step, noted as the wait begins; a read of a notices log at the poll is one `readNotices` step, and
one the run makes inside another step is part of it; an append of the notices the run held that
failed is the outside's answer of the step that made it (`placeFails`). A poll of the code is one
`poll` step for each row it gives the driver. The run tells the driver of a
start inside the queue's pass; `started` is noted as a step of its own after the pass. A
reservation and a settle are steps of the runner's thread; a round that waits is a reservation that
answers `waits`, and the row the code appends of a reservation or of a charge once the escrow
changed is noted in that step. A reservation whose row a full disk refuses is given back and noted
as no step, and a resume that cannot append its charges begins no invocation: what it wrote goes to
the resume that follows. Each invocation is played with its own configuration, its run spend cap
among them. The stub agent
asks through `mcp_server.Asker`, and its question and its reads of the answer are noted from the
calls that code makes: `EmittedLog.ask` as a `question` step and `runs.notices.hand_answer` as a
`handAnswer` step, with the life of the question it asks of; an answer of flow code that the run
could not send is noted as `answerFailed`, and an answer with no value that it could not write as
the outside's answer of the step of the poll (`written`) or of the close (`lost`).
The rows the run's teardown appends as a signal stops it (the notices logs it closes)
are appended in the description by the resume that follows: they are compared there, and not as
the invocation ends. A run that resumes from another (`resume_from`) is not played, as the player
begins each run with no file, though the description begins one so (`resume`'s `taken`); nor one in
which a notices log could not be closed: the description's close always closes it; nor one in
which a copy of a carry could not be appended: the description's carry copies under the kind's
cap, and a carry cut so is one under a lower cap, which the player is not given. Two more steps of the code are made otherwise, of what `Pipeline/Pipeline.lean` leaves out:
the journal rows of the attempts before the last of one running period are noted as left out, and
a marker's place is counted without them, so a marker written again at the place it held so
counted, at a start after a resume kept it, is no change; a marker names the rows of the attempts
that a fresh attempt followed, which a resume passes over as the description has none; a marker, which
the runner's thread writes as the task begins to run, is noted in the step of the pass that started
the task. The journal row of an
attempt that a fresh attempt followed (`RetryingRunner`'s `on_attempt`) marks no result that an
`Arrivals` gives (`Journal.attempt_of`), so a result deferred after a retried attempt is marked with
no attempt, as `markOf` says. When the running period ends in a deferral, that row is the key's
last journal row in the code, which the description leaves out too; it is never ok, so no resume
skips the task on it. A test that changes the
run's files between two invocations, to make a write that a power loss cut, gives the resume files
that no step reaches: the player plays the resume from the files as the code found them (`found`).
A notice that a person sends with `contraagent notice send` from another process is noted as a step
of its own as the next step begins.

Times are given to the player in microseconds. The description's default estimate is 300 of its
unit, the code's 300 seconds, so an estimate that the code's callback does not know is given as the
code's default. A marker's place is compared less the rows the journal gained between the pass
that started its task and the marker's write. A marker that cannot be written, which `Pipeline/Pipeline.lean`
leaves out, one that does not read, one that cannot be removed, and the marker of a task whose
journal row reached the disk whole while its append raised are not compared. `tests/test_lean_runs.py`
fails on any difference.

A description leaves parts of its module out, and a fault in such a part is one
that these comparisons do not see. `tests/test_hub_laws.py` therefore checks the
laws of the hub's logs and of the relay on the code alone, on the same random
scenarios: each log reads as its relay sent it, the durable lines are not lost, and
the hub holds every line of a run that grew once the relay asked what it holds.

The `lean` job of `.github/workflows/ci.yml` builds the package, with every proof.
It fails when a committed file is not what the specification gives now. It also
plays 400 scenarios of each kind, made for that run, on both sides
(`uv run pytest -m lean`).

A scenario's tasks never wait for each other: where `after` has a cycle, the
queue's bottom level depends on the order in which the code meets the tasks, and
the specification's does not.
