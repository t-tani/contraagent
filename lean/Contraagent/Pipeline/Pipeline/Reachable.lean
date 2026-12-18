import Contraagent.Pipeline.Pipeline

/-!
# The states a run reaches

`Reachable` holds of a run's state after any steps, in any order, from the state of a run
that begins: no file, an empty queue, an empty graph, and a driver not attached to the queue. A
step is the run's attach of the driver to the queue, which gives the queue the tasks the task calls
made before it (`attach`); a task call of flow code, which the graph takes or refuses, followed, when it takes
it, by what the driver and the queue do with it (`taskCall`); a call of the driver that flow
code or the driver's own loop makes, followed by what the run gives the queue of it
(`drive`); a step of the queue, a pass, a task's end or the give-up, followed by what the run
does with the events it reported (`withQueue`); a step of a task while it runs, which takes
notices or emits rows, and the queue's poll of those rows; a question a running task asks
(`question`), the queue's poll of it (`pollAsk`), the tool's handing of an answer to a running task
(`handAnswer`), an answer of flow code (`answer`), and the run's close of the questions the waiting
tasks wait for (`closeAsked`), each answer with no value written or not (`pollAsk`'s `written`,
`closeAsked`'s `lost`); a round of a running task's launch,
which reserves under the run spend cap before the launch (`reserve`) or settles after it
(`settle`); a notice that a person sends, under no cap, or that flow code sends (`notify`); a wait
of flow code for the outcome of a notice it sent (`awaitOutcome`), and the run's read of a notices
log as the queue's poll reads it (`readNotices`); a cancel of flow code, for any reason, of a task the
graph holds, through what its task call returned (`cancelTask`, `Pending.cancel`), of the cause and
whose row's append fails or not as the outside answers (`PipelineEnv.cancelCause`,
`PipelineEnv.cancelFails`); the stop of the run (`stop`), after
which the run records no cancel; a time box flow code enters in a flow call, in a box of any
deadline, whose row's append fails or not as the outside answers (`deadline`, `PipelineEnv.deadlineFails`); a reading of the clock, at
any time the outside answers (`clock`, `PipelineEnv.now`), which gives every deadline whose time
passed; the give of the deadlines the records of the `Arrivals` name at their places, which reads
no clock (`dueRecorded`); or a resume, which begins an invocation that does not stop, of the same run
or, `taken`, of a new run that resumes from it (`resume_from`). The journal row of a result the queue reports reaches the disk whole,
or, when a full disk cuts the write, in part, and the run goes on (`PipelineEnv.written`). A
resume may follow a power loss that cut the appends under way: of the journal, the row of an
attempt of a task that ran; of the notices logs, the emitted rows logs, the spend log and the
arrivals log, at most one row of each, which, when every byte of it reached the disk, is a row a
change the run makes as the invocation ended appends (`CutWrites`); each as the outside answers it,
with the bytes of it that reached the disk.

The driver is called with any arguments and in any order, under the driver's own condition
on `create` (`FlowDriverState.Reachable`), but for four of its calls: only a task call adds a
key (`add`), the queue alone gives the driver results (`followUp`) and rows (`emitted`),
through the run's wiring, and the run attaches it (`attach`), which may come at any time and again,
for a second attach gives the queue nothing. Flow code
waits for a task and reads its rows and its questions only through what a task call returned
(`Pending`), so `wait`, `iterate` and `iterateAsks` name a key of a task the graph holds, and so does each result source of an
`Arrivals` (`arrivals`, `addSource`). Flow code awaits the outcome of a notice through the handle
`Pending.notify` returned, so `awaitOutcome` names a notice flow code sent in the invocation, of a key
of a task the graph holds, and gives the driver whether the run knows its outcome (`knownOutcome`);
and an outcome source of an `Arrivals` names such a notice too, by its key and its place among the
notices flow code sent the task (`Sourced`).
The poll reads any key's notices log at any time. The run gives a new `Arrivals` the record of its flow call
and number that the arrivals log held as the invocation began, with its marks (`recordFor`,
`marksFor`), and a read of an `Arrivals` the mark of each item (`arrivalsEnv`). The run tells the
driver of each task the queue's log tells of as started (`started`). The task a task call gives the
queue is any task the outside answers (`PipelineEnv.task`) of which the graph decides the
kind, the unit, the key, the tasks it waits for and the id (`Task.graphPart`). A runner
returns any outcome but `duplicate_key` and `skipped`, which the queue keeps for a task it
refused and for a task a resume skipped: a runner reports how its task ended, and no launch
ends with either stop (`launchStops_not_own`). And an outcome that is ok, or `cancelled`, has a stop
the queue does not retry (`QueueConfig.retryOn`): the run retries the stops of `RETRY_ON`
(`api_error`, `no_output`, `launch_failed`), and no ok result has one of them, nor is `cancelled` one. The queue retries by the stop
alone, so this is the runner's promise, not the queue's. A runner also settles the reservation of
each round of its task's launches before it returns the task's outcome, so a task that ends holds
no reservation under the run spend cap.

A round reserves under the run spend cap only while its task runs and has what it needs to start,
as an emit does, and only while the task holds no reservation, for a task launches one round at a
time; its need is not below 0 (`Reserves`). A settle is of a launch round of a running task, which
reported a cost of at least nothing or no cost, and under a cap settles a reservation the task
holds (`Settles`).

A question is asked and its answer handed only while its task runs and has what it needs to
start, as a row is emitted (`question`, `handAnswer`); the tool asks for the answer to a question
of any emitted life. The poll of rows and of questions finds those of a task that runs or whose
attempt goes on while it waits, queued, for an answer (`goesOn`). Flow code answers any question of
any key (`answer`): the driver refuses what it was not given. The run closes the questions with any
answer of whether a callback of the flow loop is ready and at any time (`closeAsked`), as it closes
the flow calls (`closeStuck`). The append of an answer with no value may fail at any poll and for
any question closed. A runner returns the stop `asked` only with the number of a question of the
task's life that began in the invocation and goes on (`StopsAsked`), one it found no answer to as
the agent ended its turn; an answer that came since is the run's to see (`handle`). A runner ends an
attempt that goes on when the queue cancels its task, or when its run stopped `asked` after a cancel:
it launches nothing, settles nothing, for the task holds no reservation, and gives the attempt's
launches to the journal row of the result the queue records, `cancelled` (`cancel`, `done`).

A task whose kind emits rows and whose life of them could not begin as it started (`unbegun`)
does not start: the run's runner (`_Marking`) returns `launch_failed` before the coding agent or
the Python function runs (`NotStarted`). So no session of it takes notices, it emits no row, the
queue's poll finds nothing of it, and its end is the queue's `done` with that outcome.

Besides the state, `Reachable` names two things that the theorems speak of. `began`: the
state the current invocation began with, the run's first state or the state a resume made.
`ids`: the task each task call made in the current invocation (`PipelineEnv.task`), with the
id `uuid4` made for it, the latest first. The tasks and their ids are answers of the outside; a
theorem that needs the ids to differ says so.
-/

namespace Contraagent

namespace PipelineState

/-- What flow code may add as a source of an `Arrivals`: the result or the questions of a task the
graph holds, through what a task call returned (`Pending`, `Pending.asks()`); the outcome of a notice
flow code sent in the invocation, of a key of a task the graph holds, through the handle
`Pending.notify` returned (`notesTo`); or any `EmittedRows` and any deadline, which the driver
checks. -/
def Sourced (s : PipelineState) : ArrivalSource → Prop
  | .rows _ => True
  | .result key => key ∈ s.graph.nodes.map (·.key)
  | .outcome key place => key ∈ s.graph.nodes.map (·.key) ∧ place < (s.notesTo key).length
  | .asks key => key ∈ s.graph.nodes.map (·.key)
  | .deadline _ _ => True

/-- A time box flow code enters changes nothing, or is a call of the driver (`FlowDriver.deadline`)
that the run follows as it follows any (`drive`). -/
theorem deadline_cases (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (call : FlowCallPath)
    (seconds : Option Duration) (within : Option Time) :
    s.deadline cfg env call seconds within = s
      ∨ ∃ time fresh, s.deadline cfg env call seconds within = s.drive cfg env (s.driver.deadline call time fresh).1 := by
  unfold PipelineState.deadline
  split
  · exact .inl rfl
  · split
    · split
      · exact .inr ⟨_, _, rfl⟩
      · exact .inl rfl
    · split
      · exact .inr ⟨_, _, rfl⟩
      · split
        · exact .inl rfl
        · exact .inr ⟨_, _, rfl⟩

/-- The state of a run that begins: no file, and the run spend cap of the run, nothing spent. -/
def initial (cfg : PipelineConfig) : PipelineState := { runSpend := { cap := cfg.maxRunSpend } }

/-- The states a run reaches under the configuration `cfg`, in an invocation that began with
`began` and whose task calls made the tasks `ids`. -/
inductive Reachable (cfg : PipelineConfig) : PipelineState → List Task → PipelineState → Prop
  | start : Reachable cfg (initial cfg) [] (initial cfg)
  | called {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv)
      (call : Option FlowCallPath) (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key) (params : String)
      (node : GraphNode) : Reachable cfg began ids s →
      s.Creates call decl unit asked after params node → env.task.graphPart = node.task env.task.id →
      Reachable cfg began (env.task :: ids) (s.taskCall cfg env call decl unit asked after params)
  | refused {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv)
      (call : Option FlowCallPath) (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key) (params : String)
      (why : GraphRefusal) : Reachable cfg began ids s →
      (s.graphCall call decl unit asked after params).2 = .error why →
      Reachable cfg began ids (s.taskCall cfg env call decl unit asked after params)
  | createTop {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) :
      Reachable cfg began ids s → Reachable cfg began ids (s.drive cfg env (s.driver.create none).1)
  | create {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv)
      (up : FlowCallPath) : Reachable cfg began ids s → (s.driver.callOf up).isSome = true →
      Reachable cfg began ids (s.drive cfg env (s.driver.create (some up)).1)
  | wait {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv)
      (call : Option FlowCallPath) (key : Key) : Reachable cfg began ids s → key ∈ s.graph.nodes.map (·.key) →
      Reachable cfg began ids (s.drive cfg env (s.driver.wait call key).1)
  | give {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) :
      Reachable cfg began ids s → Reachable cfg began ids (s.drive cfg env s.driver.give.1)
  | cancelled {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv)
      (call : FlowCallPath) : Reachable cfg began ids s →
      Reachable cfg began ids (s.drive cfg env (s.driver.cancelled call))
  | ended {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv)
      (call : FlowCallPath) (how : TaskEnd) : Reachable cfg began ids s →
      Reachable cfg began ids (s.drive cfg env (s.driver.ended call how).1)
  | closeStuck {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv)
      (ready : Bool) : Reachable cfg began ids s →
      Reachable cfg began ids (s.drive cfg env (s.driver.closeStuck ready).1)
  | attach {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) :
      Reachable cfg began ids s → Reachable cfg began ids (s.attach cfg env)
  | endStuck {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv)
      (ready : Bool) : Reachable cfg began ids s → Reachable cfg began ids (s.drive cfg env (s.driver.endStuck ready))
  | cancelRest {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) :
      Reachable cfg began ids s → Reachable cfg began ids (s.drive cfg env s.driver.cancelRest)
  | closeRest {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) :
      Reachable cfg began ids s → Reachable cfg began ids (s.drive cfg env s.driver.closeRest)
  | iterate {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv)
      (call : FlowCallPath) (key : Key) : Reachable cfg began ids s → key ∈ s.graph.nodes.map (·.key) →
      Reachable cfg began ids (s.drive cfg env (s.driver.iterate call key).1)
  | nextRow {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv)
      (call : FlowCallPath) (id : Nat) : Reachable cfg began ids s →
      Reachable cfg began ids (s.drive cfg env (s.driver.nextRow call id).1)
  | closeRows {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv)
      (id : Nat) : Reachable cfg began ids s → Reachable cfg began ids (s.drive cfg env (s.driver.closeRows id))
  | arrivals {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv)
      (call : FlowCallPath) (sources : List ArrivalSource) : Reachable cfg began ids s →
      (∀ source ∈ sources, s.Sourced source) →
      Reachable cfg began ids (s.drive cfg env (s.driver.arrivals call (s.recordFor call) (s.marksFor call) sources).1)
  | addSource {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv)
      (id : Nat) (source : ArrivalSource) : Reachable cfg began ids s →
      s.Sourced source →
      Reachable cfg began ids (s.drive cfg env (s.driver.addSource id source))
  | nextArrival {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv)
      (call : FlowCallPath) (id : Nat) : Reachable cfg began ids s →
      Reachable cfg began ids (s.drive cfg env (s.driver.nextArrival (s.arrivalsEnv cfg) call id).1)
  | closeArrivals {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv)
      (id : Nat) : Reachable cfg began ids s → Reachable cfg began ids (s.drive cfg env (s.driver.closeArrivals id))
  | started {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv)
      (key : Key) : Reachable cfg began ids s → startedOf s.queue.log key = true →
      Reachable cfg began ids (s.drive cfg env (s.driver.started key))
  | pass {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) :
      Reachable cfg began ids s →
      Reachable cfg began ids (s.withQueue cfg env (Contraagent.pass cfg.queue (s.queueEnv cfg env) env.now s.queue))
  | done {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv)
      (id : String) (outcome : Outcome) (waitS : Duration) : Reachable cfg began ids s →
      outcome.stop ≠ Stop.duplicateKey → outcome.stop ≠ Stop.skipped →
      (outcome.ok = true ∨ outcome.stop = Stop.cancelled → cfg.queue.retryOn.contains outcome.stop = false) →
      (∀ e ∈ s.queue.running, e.task.id = id → s.unbegun cfg e.task.key = true →
        outcome = { ok := false, stop := Stop.launchFailed }) →
      (∀ e ∈ s.queue.running, e.task.id = id → e.task.key ∉ s.runSpend.held.map (·.1)) →
      (∀ e ∈ s.queue.running, e.task.id = id → outcome.stop = Stop.asked →
        s.StopsAsked cfg e.task.key outcome.question) →
      Reachable cfg began ids
        (s.withQueue cfg env (Contraagent.done cfg.queue (s.queueEnv cfg env) env.now s.queue id outcome waitS))
  | giveUp {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) :
      Reachable cfg began ids s →
      Reachable cfg began ids (s.withQueue cfg env (Contraagent.giveUp (s.queueEnv cfg env) s.queue))
  | take {began : PipelineState} {ids : List Task} {s : PipelineState} (key : Key) (session : String)
      (point : NoticePoint) : Reachable cfg began ids s → s.runs key = true → s.unbegun cfg key = false →
      Reachable cfg began ids (s.withNotices cfg key fun log => (Notices.take session point log).1)
  | ask {began : PipelineState} {ids : List Task} {s : PipelineState} (key : Key) (session : String) :
      Reachable cfg began ids s → s.runs key = true → s.unbegun cfg key = false →
      Reachable cfg began ids (s.withNotices cfg key fun log => (Notices.ask session log).1)
  | emit {began : PipelineState} {ids : List Task} {s : PipelineState} (key : Key) (attempt : Nat)
      (session : String) : Reachable cfg began ids s → s.runs key = true → s.unbegun cfg key = false →
      Reachable cfg began ids
        (s.withEmitted cfg key fun log => (Emitted.emit (cfg.maxEmitted key) attempt session log).1)
  | poll {began : PipelineState} {ids : List Task} {s : PipelineState} (key : Key) :
      Reachable cfg began ids s → (s.runs key = true ∨ s.goesOn key = true) → s.unbegun cfg key = false →
      Reachable cfg began ids (s.poll cfg key)
  | reserve {began : PipelineState} {ids : List Task} {s : PipelineState} (key : Key) (need : Option Cost) :
      Reachable cfg began ids s → s.Reserves cfg key need → Reachable cfg began ids (s.reserve cfg key need)
  | settle {began : PipelineState} {ids : List Task} {s : PipelineState} (key : Key) (reported : Option Cost) :
      Reachable cfg began ids s → s.Settles cfg key reported → Reachable cfg began ids (s.settle cfg key reported)
  | personNotice {began : PipelineState} {ids : List Task} {s : PipelineState} (key : Key)
      (text : String) : Reachable cfg began ids s →
      Reachable cfg began ids (s.withNotices cfg key fun log => (Notices.send .person text none none log).1)
  | notify {began : PipelineState} {ids : List Task} {s : PipelineState} (key : Key) (id : Option String)
      (text : String) : Reachable cfg began ids s → Reachable cfg began ids (s.notify cfg key id text)
  | question {began : PipelineState} {ids : List Task} {s : PipelineState} (key : Key) (attempt : Nat)
      (session : String) (same : Nat → Bool) : Reachable cfg began ids s → s.runs key = true → s.unbegun cfg key = false →
      Reachable cfg began ids
        (s.withEmitted cfg key fun log => (Emitted.ask (cfg.maxAsks key) attempt session same log).1)
  | pollAsk {began : PipelineState} {ids : List Task} {s : PipelineState} (key : Key) (written : Bool) :
      Reachable cfg began ids s → (s.runs key = true ∨ s.goesOn key = true) → s.unbegun cfg key = false →
      Reachable cfg began ids (s.pollAsk cfg key written)
  | handAnswer {began : PipelineState} {ids : List Task} {s : PipelineState} (key : Key) (session : String)
      (life number : Nat) : Reachable cfg began ids s → s.runs key = true → s.unbegun cfg key = false →
      Reachable cfg began ids (s.withNotices cfg key fun log => (Notices.handAnswer session life number log).1)
  | answer {began : PipelineState} {ids : List Task} {s : PipelineState} (key : Key) (number : Nat) (text : String) :
      Reachable cfg began ids s → Reachable cfg began ids (s.answer cfg key number text)
  | closeAsked {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) (ready : Bool)
      (now : Time) (lost : List Key) : Reachable cfg began ids s →
      Reachable cfg began ids (s.closeAsked cfg env ready now lost)
  | iterateAsks {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv)
      (call : FlowCallPath) (key : Key) : Reachable cfg began ids s → key ∈ s.graph.nodes.map (·.key) →
      Reachable cfg began ids (s.drive cfg env (s.driver.iterateAsks call key).1)
  | nextAsk {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv)
      (call : FlowCallPath) (id : Nat) : Reachable cfg began ids s →
      Reachable cfg began ids (s.drive cfg env (s.driver.nextAsk call id).1)
  | closeAsks {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv)
      (id : Nat) : Reachable cfg began ids s → Reachable cfg began ids (s.drive cfg env (s.driver.closeAsks id))
  | awaitOutcome {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv)
      (call : Option FlowCallPath) (i : Nat) (note : FlowNotice) : Reachable cfg began ids s → s.notes[i]? = some note →
      note.key ∈ s.graph.nodes.map (·.key) →
      Reachable cfg began ids (s.drive cfg env (s.driver.awaitOutcome call i note.key (s.knownOutcome cfg i).isSome).1)
  | readNotices {began : PipelineState} {ids : List Task} {s : PipelineState} (key : Key) :
      Reachable cfg began ids s → Reachable cfg began ids (s.readNotices cfg key)
  | stop {began : PipelineState} {ids : List Task} {s : PipelineState} :
      Reachable cfg began ids s → Reachable cfg began ids s.stop
  | cancelTask {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) (key : Key)
      (reason : String) : Reachable cfg began ids s → key ∈ s.graph.nodes.map (·.key) →
      Reachable cfg began ids (s.cancelTask cfg env key reason (env.cancelCause key)).1
  | deadline {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) (call : FlowCallPath)
      (seconds : Option Duration) (within : Option Time) :
      Reachable cfg began ids s → Reachable cfg began ids (s.deadline cfg env call seconds within)
  | clock {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) :
      Reachable cfg began ids s → Reachable cfg began ids (s.drive cfg env (s.driver.tick env.now))
  | dueRecorded {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) :
      Reachable cfg began ids s → Reachable cfg began ids (s.drive cfg env s.driver.dueRecorded)
  | resume {began : PipelineState} {ids : List Task} {s : PipelineState} {taken : Bool} (env : PipelineEnv)
      (appending : Option TaskResult) : Reachable cfg began ids s →
      (∀ r, appending = some r → ∃ e ∈ s.queue.running, r.task = e.task) → s.CutWrites cfg env appending →
      Reachable cfg (s.resume cfg env appending taken) [] (s.resume cfg env appending taken)

end PipelineState

end Contraagent
