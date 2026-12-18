import Contraagent.Pipeline.Pipeline.Promises
import Contraagent.Dispatch.Flow.Order

/-!
# What flow code observes of a run, and what it may rely on in those words

Flow code meets a run at a few points: it calls a task, sends a notice, cancels a task, makes a
deadline, is given a row or a result, takes an item of an `Arrivals`, and an invocation ends, cut or
not, and a resume begins the next. Each is a run step (`RunStep`), the step that `RunSteps` of
`contraagent.testing` notes as a row of the same name, with the same fields where the description
holds them. The other steps of `PipelineState.Reachable` are the run's own, which flow code does not
observe: the queue's, the sessions', the spend cap's and the driver's waits.

`PipelineState.Observed cfg done began ids s steps` is `Reachable` with the run steps it made: the
same steps, from the same first state, and each that flow code observes appends its run step to
`steps`, every invocation of the run and of each run that resumes from it in order. It adds no state
and no step: a state is reached exactly when it is observed with some steps (`Observed.reachable`,
`Reachable.observed`). A resume appends the end of the invocation before it, as the code notes it,
and the resume: an end at the flow's end, one an interrupt, a signal or an error cut, or none for an
invocation killed outright (`endSteps`), as the outside answers. The description does not tell these
ends apart: it takes each, and every promise holds after each. The last invocation's own end is not
a step: a state is any point of a run, and the steps are those made before it.

`ObservedRun cfg` is a run up to some point as flow code sees it: the steps it observed (`steps`), with
the run they are of. A theorem of another Lake project takes one, and the assumptions the promises it
uses name, and speaks of the run through the predicates of this file:

- a task's start, in the current invocation (`started`), and its end, as the queue reported it
  (`ended`);
- what flow code gets of a task: a result it is given (`delivered`, a `give` step), and the result it
  gets or got in the current invocation (`gets`), which is the same result (`delivered_gets`);
- a cancel the run holds, with its reason and its cause (`cancelReason`, `cancelled`), and one in
  force as the invocation began (`cancelledAtStart`);
- the keys of the tasks that run (`runningKeys`, `running`);
- a resume after an end other than the flow's (`crashed`), and a resume (`resumed`).

Every promise of `Promises.lean` holds of a `ObservedRun`, for its state is one an invocation reaches
(`ObservedRun.reached`, `ObservedRun.invocations`). This file states some in these words, each from the
promise of `Promises.lean`: a finished result is final (`result_final`), also on a chain of runs that
resume from one another, which a `ObservedRun` spans; one attempt of a key is alive at a time
(`one_live_attempt`); the cancel wins (`cancel_wins`), flow code gets a result only once its task
stopped (`cancel_stopped`), a cancel in force as an invocation began is final (`cancel_final`), and a
cancel of flow code's holds in the next invocation, of the run or of a run that resumes from it
(`cancel_flow_kept`).

A run step holds what the description decides. `RunStep` of `contraagent.testing` holds more: the run
it is of (`run_id`), the flow call of a notice, a cancel and an arrival, the seconds' time as text,
the `Arrivals`' number among its flow call's and the item's place, a given result's `ok` and attempt,
the error of a step that raised other than a refused task call, and what the readers read. The
description holds none of them, so its steps leave them out. A give of the result of a key whose
cancel the run holds is, in the code's row, the stop `cancelled` with the cancel's reason; here it is
the result, whose `reason` is the cancel's (`cancel_wins`). The code notes no start of a task as a
run step: flow code does not observe one, so `started` reads the queue's log, as `ended` does.
-/

namespace Contraagent

/-- One step of a run that flow code observes (`RunStep` of `contraagent.testing`, by its `step`):
- `resume`: a resume, of the same run, or of a run that resumes from another (`resumedFrom`); the
  keys whose attempt the end of the invocation before cut, which it runs again (`unfinished`).
- `call`: a task call of flow code in the flow call `flowCall` (`"0"` outside one): the task's key, or
  the key its call options give when the graph refused it, its kind, its unit and the keys of the
  tasks it comes after; `error`, why the graph refused it.
- `notify`: a notice of flow code to the task of `key`, its text and its id.
- `cancel`: a cancel of flow code of the task of `key` for `reason`, and whether it holds: the run
  recorded it, now or before (`recorded`).
- `deadline`: a deadline flow code makes in the flow call `flowCall`, `seconds` from the clock's
  reading, and its time, none when its row's append failed.
- `give`: the driver gives flow code the next row of the task of `key`, by its number among the rows
  the task emitted (`row`), or its result (`result`).
- `arrival`: an `Arrivals` of the flow call `flowCall` gives flow code an item (`item`).
- `end`: an invocation ends; `cut` when an interrupt, a signal or an error ended it, not its flow.
  An invocation killed outright notes no end. -/
inductive RunStep where
  | resume (resumedFrom : Bool) (unfinished : List Key)
  | call (flowCall : FlowCallId) (key : Option Key) (kind : Kind) (unit : String) (after : List Key)
      (error : Option GraphRefusal)
  | notify (key : Key) (text : String) (noticeId : Option String)
  | cancel (key : Key) (reason : String) (recorded : Bool)
  | deadline (flowCall : FlowCallId) (seconds : Option Duration) (time : Option Time)
  | give (key : Key) (row : Option Nat) (result : Option FlowResult)
  | arrival (flowCall : FlowCallId) (item : ArrivalItem)
  | «end» (cut : Bool)
  deriving Repr

/-- The name of a run step, as the `step` of the code's row holds it. -/
def RunStep.name : RunStep → String
  | .resume .. => "resume"
  | .call .. => "call"
  | .notify .. => "notify"
  | .cancel .. => "cancel"
  | .deadline .. => "deadline"
  | .give .. => "give"
  | .arrival .. => "arrival"
  | .«end» .. => "end"

/-- The names of the run steps, in the order `RunStep` declares them (`tests/lean/vocabulary.json`). -/
def RunStep.names : List String :=
  ["resume", "call", "notify", "cancel", "deadline", "give", "arrival", "end"]

/-- Every run step's name is one of `RunStep.names`. -/
theorem RunStep.name_mem (step : RunStep) : step.name ∈ RunStep.names := by
  cases step <;> simp [RunStep.name, RunStep.names]

/-- The run step of the driver's give (`FlowDriverState.give`): the next row of a key, or the next
result; none when it gives nothing. -/
def FlowDriverState.givenSteps (s : FlowDriverState) : List RunStep :=
  match s.emittedKept with
  | key :: _ => [.give key (some (s.rowsGiven key)) none]
  | [] =>
    match s.next with
    | none => []
    | some result =>
      if !s.isDone result.key && s.rowsGiven result.key < result.emitted then
        [.give result.key (some (s.rowsGiven result.key)) none]
      else [.give result.key none (some result)]

/-- The run step of a read of an `Arrivals` of the flow call `call`: the item it gave, none when it
waits, ended or refused the read. -/
def arrivalSteps (call : FlowCallPath) : NextArrival → List RunStep
  | .item item => [.arrival call.id item]
  | _ => []

/-- The end of an invocation as the code notes it: `cut` or not, or nothing for an invocation killed
outright. -/
def endSteps : Option Bool → List RunStep
  | some cut => [.«end» cut]
  | none => []

/-- The time of the deadline flow code makes in the flow call `call` (`PipelineState.deadline`): the
recorded one, or `seconds` after the clock's reading; none outside a flow call and when its row's
append fails. -/
def PipelineState.deadlineMade (s : PipelineState) (cfg : PipelineConfig) (env : PipelineEnv) (call : FlowCallPath)
    (seconds : Option Duration) : Option Time :=
  match s.driver.callOf call with
  | none => none
  | some found =>
    match seconds with
    | none => cfg.runDeadline
    | some seconds =>
      match deadlineOf s.deadlineRecords call.id found.deadlines with
      | some time => some time
      | none => if env.deadlineFails then none else some (env.now + seconds)

namespace PipelineState

/-- The states a run reaches with the run steps flow code observed on the way (`steps`), the
invocations before the current one (`done`, the latest first, as `Invocations` holds them), and, as
`Reachable` names them, the state the current invocation began with and the tasks its task calls made.
Each constructor is the step of `Reachable` of its name. -/
inductive Observed (cfg : PipelineConfig) :
    List (PipelineState × List Task × PipelineState) → PipelineState → List Task → PipelineState → List RunStep → Prop
  | start : Observed cfg [] (initial cfg) [] (initial cfg) []
  | called {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) (call : Option FlowCallPath) (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key) (node : GraphNode) {steps : List RunStep} :
      Observed cfg done began ids s steps → (s.graphCall call decl unit asked after).2 = .ok node → env.task.graphPart = node.task env.task.id →
      Observed cfg done began (env.task :: ids) (s.taskCall cfg env call decl unit asked after) (steps ++ [.call (callIdOf call) (some node.key) decl.kind unit after none])
  | refused {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) (call : Option FlowCallPath) (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key) (why : GraphRefusal) {steps : List RunStep} :
      Observed cfg done began ids s steps → (s.graphCall call decl unit asked after).2 = .error why →
      Observed cfg done began ids (s.taskCall cfg env call decl unit asked after) (steps ++ [.call (callIdOf call) asked decl.kind unit after (some why)])
  | createTop {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) {steps : List RunStep} :
      Observed cfg done began ids s steps →
      Observed cfg done began ids (s.drive cfg env (s.driver.create none).1) steps
  | create {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) (up : FlowCallPath) {steps : List RunStep} :
      Observed cfg done began ids s steps → (s.driver.callOf up).isSome = true →
      Observed cfg done began ids (s.drive cfg env (s.driver.create (some up)).1) steps
  | wait {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) (call : Option FlowCallPath) (key : Key) {steps : List RunStep} :
      Observed cfg done began ids s steps → key ∈ s.graph.nodes.map (·.key) →
      Observed cfg done began ids (s.drive cfg env (s.driver.wait call key).1) steps
  | give {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) {steps : List RunStep} :
      Observed cfg done began ids s steps →
      Observed cfg done began ids (s.drive cfg env s.driver.give.1) (steps ++ s.driver.givenSteps)
  | cancelled {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) (call : FlowCallPath) {steps : List RunStep} :
      Observed cfg done began ids s steps →
      Observed cfg done began ids (s.drive cfg env (s.driver.cancelled call)) steps
  | ended {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) (call : FlowCallPath) (how : TaskEnd) {steps : List RunStep} :
      Observed cfg done began ids s steps →
      Observed cfg done began ids (s.drive cfg env (s.driver.ended call how).1) steps
  | closeStuck {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) (ready : Bool) {steps : List RunStep} :
      Observed cfg done began ids s steps →
      Observed cfg done began ids (s.drive cfg env (s.driver.closeStuck ready).1) steps
  | attach {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) {steps : List RunStep} :
      Observed cfg done began ids s steps →
      Observed cfg done began ids (s.attach cfg env) steps
  | endStuck {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) (ready : Bool) {steps : List RunStep} :
      Observed cfg done began ids s steps →
      Observed cfg done began ids (s.drive cfg env (s.driver.endStuck ready)) steps
  | cancelRest {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) {steps : List RunStep} :
      Observed cfg done began ids s steps →
      Observed cfg done began ids (s.drive cfg env s.driver.cancelRest) steps
  | closeRest {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) {steps : List RunStep} :
      Observed cfg done began ids s steps →
      Observed cfg done began ids (s.drive cfg env s.driver.closeRest) steps
  | iterate {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) (call : FlowCallPath) (key : Key) {steps : List RunStep} :
      Observed cfg done began ids s steps → key ∈ s.graph.nodes.map (·.key) →
      Observed cfg done began ids (s.drive cfg env (s.driver.iterate call key).1) steps
  | nextRow {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) (call : FlowCallPath) (id : Nat) {steps : List RunStep} :
      Observed cfg done began ids s steps →
      Observed cfg done began ids (s.drive cfg env (s.driver.nextRow call id).1) steps
  | closeRows {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) (id : Nat) {steps : List RunStep} :
      Observed cfg done began ids s steps →
      Observed cfg done began ids (s.drive cfg env (s.driver.closeRows id)) steps
  | arrivals {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) (call : FlowCallPath) (sources : List ArrivalSource) {steps : List RunStep} :
      Observed cfg done began ids s steps → (∀ source ∈ sources, s.Sourced source) →
      Observed cfg done began ids (s.drive cfg env (s.driver.arrivals call (s.recordFor call) (s.marksFor call) sources).1) steps
  | addSource {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) (id : Nat) (source : ArrivalSource) {steps : List RunStep} :
      Observed cfg done began ids s steps → s.Sourced source →
      Observed cfg done began ids (s.drive cfg env (s.driver.addSource id source)) steps
  | nextArrival {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) (call : FlowCallPath) (id : Nat) {steps : List RunStep} :
      Observed cfg done began ids s steps →
      Observed cfg done began ids (s.drive cfg env (s.driver.nextArrival (s.arrivalsEnv cfg) call id).1) (steps ++ (arrivalSteps call (s.driver.nextArrival (s.arrivalsEnv cfg) call id).2))
  | closeArrivals {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) (id : Nat) {steps : List RunStep} :
      Observed cfg done began ids s steps →
      Observed cfg done began ids (s.drive cfg env (s.driver.closeArrivals id)) steps
  | started {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) (key : Key) {steps : List RunStep} :
      Observed cfg done began ids s steps → startedOf s.queue.log key = true →
      Observed cfg done began ids (s.drive cfg env (s.driver.started key)) steps
  | pass {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) {steps : List RunStep} :
      Observed cfg done began ids s steps →
      Observed cfg done began ids (s.withQueue cfg env (Contraagent.pass cfg.queue (s.queueEnv cfg env) env.now s.queue)) steps
  | done {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) (id : String) (outcome : Outcome) (waitS : Duration) {steps : List RunStep} :
      Observed cfg done began ids s steps → outcome.stop ≠ Stop.duplicateKey → outcome.stop ≠ Stop.skipped → (outcome.ok = true ∨ outcome.stop = Stop.cancelled → cfg.queue.retryOn.contains outcome.stop = false) → (∀ e ∈ s.queue.running, e.task.id = id → s.unbegun cfg e.task.key = true → outcome = { ok := false, stop := Stop.launchFailed }) → (∀ e ∈ s.queue.running, e.task.id = id → e.task.key ∉ s.runSpend.held.map (·.1)) → (∀ e ∈ s.queue.running, e.task.id = id → outcome.stop = Stop.asked → s.StopsAsked cfg e.task.key outcome.question) →
      Observed cfg done began ids (s.withQueue cfg env (Contraagent.done cfg.queue (s.queueEnv cfg env) env.now s.queue id outcome waitS)) steps
  | giveUp {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) {steps : List RunStep} :
      Observed cfg done began ids s steps →
      Observed cfg done began ids (s.withQueue cfg env (Contraagent.giveUp (s.queueEnv cfg env) s.queue)) steps
  | take {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (key : Key) (session : String) (point : NoticePoint) {steps : List RunStep} :
      Observed cfg done began ids s steps → s.runs key = true → s.unbegun cfg key = false →
      Observed cfg done began ids (s.withNotices cfg key fun log => (Notices.take session point log).1) steps
  | ask {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (key : Key) (session : String) {steps : List RunStep} :
      Observed cfg done began ids s steps → s.runs key = true → s.unbegun cfg key = false →
      Observed cfg done began ids (s.withNotices cfg key fun log => (Notices.ask session log).1) steps
  | emit {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (key : Key) (attempt : Nat) (session : String) {steps : List RunStep} :
      Observed cfg done began ids s steps → s.runs key = true → s.unbegun cfg key = false →
      Observed cfg done began ids (s.withEmitted cfg key fun log => (Emitted.emit (cfg.maxEmitted key) attempt session log).1) steps
  | poll {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (key : Key) {steps : List RunStep} :
      Observed cfg done began ids s steps → (s.runs key = true ∨ s.goesOn key = true) → s.unbegun cfg key = false →
      Observed cfg done began ids (s.poll cfg key) steps
  | reserve {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (key : Key) (need : Option Cost) {steps : List RunStep} :
      Observed cfg done began ids s steps → s.Reserves cfg key need →
      Observed cfg done began ids (s.reserve cfg key need) steps
  | settle {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (key : Key) (reported : Option Cost) {steps : List RunStep} :
      Observed cfg done began ids s steps → s.Settles cfg key reported →
      Observed cfg done began ids (s.settle cfg key reported) steps
  | personNotice {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (key : Key) (text : String) {steps : List RunStep} :
      Observed cfg done began ids s steps →
      Observed cfg done began ids (s.withNotices cfg key fun log => (Notices.send .person text none none log).1) steps
  | notify {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (key : Key) (id : Option String) (text : String) {steps : List RunStep} :
      Observed cfg done began ids s steps →
      Observed cfg done began ids (s.notify cfg key id text) (steps ++ [.notify key text id])
  | question {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (key : Key) (attempt : Nat) (session : String) (same : Nat → Bool) {steps : List RunStep} :
      Observed cfg done began ids s steps → s.runs key = true → s.unbegun cfg key = false →
      Observed cfg done began ids (s.withEmitted cfg key fun log => (Emitted.ask (cfg.maxAsks key) attempt session same log).1) steps
  | pollAsk {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (key : Key) (written : Bool) {steps : List RunStep} :
      Observed cfg done began ids s steps → (s.runs key = true ∨ s.goesOn key = true) → s.unbegun cfg key = false →
      Observed cfg done began ids (s.pollAsk cfg key written) steps
  | handAnswer {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (key : Key) (session : String) (life number : Nat) {steps : List RunStep} :
      Observed cfg done began ids s steps → s.runs key = true → s.unbegun cfg key = false →
      Observed cfg done began ids (s.withNotices cfg key fun log => (Notices.handAnswer session life number log).1) steps
  | answer {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (key : Key) (number : Nat) (text : String) {steps : List RunStep} :
      Observed cfg done began ids s steps →
      Observed cfg done began ids (s.answer cfg key number text) steps
  | closeAsked {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) (ready : Bool) (now : Time) (lost : List Key) {steps : List RunStep} :
      Observed cfg done began ids s steps →
      Observed cfg done began ids (s.closeAsked cfg env ready now lost) steps
  | iterateAsks {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) (call : FlowCallPath) (key : Key) {steps : List RunStep} :
      Observed cfg done began ids s steps → key ∈ s.graph.nodes.map (·.key) →
      Observed cfg done began ids (s.drive cfg env (s.driver.iterateAsks call key).1) steps
  | nextAsk {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) (call : FlowCallPath) (id : Nat) {steps : List RunStep} :
      Observed cfg done began ids s steps →
      Observed cfg done began ids (s.drive cfg env (s.driver.nextAsk call id).1) steps
  | closeAsks {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) (id : Nat) {steps : List RunStep} :
      Observed cfg done began ids s steps →
      Observed cfg done began ids (s.drive cfg env (s.driver.closeAsks id)) steps
  | awaitOutcome {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) (call : Option FlowCallPath) (i : Nat) (note : FlowNotice) {steps : List RunStep} :
      Observed cfg done began ids s steps → s.notes[i]? = some note → note.key ∈ s.graph.nodes.map (·.key) →
      Observed cfg done began ids (s.drive cfg env (s.driver.awaitOutcome call i note.key (s.knownOutcome cfg i).isSome).1) steps
  | readNotices {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (key : Key) {steps : List RunStep} :
      Observed cfg done began ids s steps →
      Observed cfg done began ids (s.readNotices cfg key) steps
  | stop {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} :
      Observed cfg done began ids s steps →
      Observed cfg done began ids s.stop steps
  | cancelTask {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) (key : Key) (reason : String) {steps : List RunStep} :
      Observed cfg done began ids s steps → key ∈ s.graph.nodes.map (·.key) →
      Observed cfg done began ids (s.cancelTask cfg env key reason .flow).1 (steps ++ [.cancel key reason ((s.cancelTask cfg env key reason .flow).2 == .recorded)])
  | deadline {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) (call : FlowCallPath) (seconds : Option Duration) {steps : List RunStep} :
      Observed cfg done began ids s steps →
      Observed cfg done began ids (s.deadline cfg env call seconds) (steps ++ [.deadline call.id seconds (s.deadlineMade cfg env call seconds)])
  | clock {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) {steps : List RunStep} :
      Observed cfg done began ids s steps →
      Observed cfg done began ids (s.drive cfg env (s.driver.tick env.now)) steps
  | dueRecorded {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv) {steps : List RunStep} :
      Observed cfg done began ids s steps →
      Observed cfg done began ids (s.drive cfg env s.driver.dueRecorded) steps
  | resume {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {taken : Bool} (env : PipelineEnv) (appending : Option TaskResult) {steps : List RunStep} (ended : Option Bool) :
      Observed cfg done began ids s steps → (∀ r, appending = some r → ∃ e ∈ s.queue.running, r.task = e.task) → s.CutWrites cfg env appending →
      Observed cfg ((began, ids, s) :: done) (s.resume cfg env appending taken) [] (s.resume cfg env appending taken) (steps ++ endSteps ended ++ [.resume taken (s.resume cfg env appending taken).unfinished])

variable {cfg : PipelineConfig} {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState}
  {ids : List Task} {s : PipelineState} {steps : List RunStep}

/-- A state observed with some steps is one the run reaches. -/
theorem Observed.reachable (h : Observed cfg done began ids s steps) : Reachable cfg began ids s := by
  induction h with
  | start => exact .start
  | called env call decl unit asked after node _ p1 p2 ih => exact .called env call decl unit asked after node ih p1 p2
  | refused env call decl unit asked after why _ p1 ih => exact .refused env call decl unit asked after why ih p1
  | createTop env _  ih => exact .createTop env ih 
  | create env up _ p1 ih => exact .create env up ih p1
  | wait env call key _ p1 ih => exact .wait env call key ih p1
  | give env _  ih => exact .give env ih 
  | cancelled env call _  ih => exact .cancelled env call ih 
  | ended env call how _  ih => exact .ended env call how ih 
  | closeStuck env ready _  ih => exact .closeStuck env ready ih 
  | attach env _  ih => exact .attach env ih 
  | endStuck env ready _  ih => exact .endStuck env ready ih 
  | cancelRest env _  ih => exact .cancelRest env ih 
  | closeRest env _  ih => exact .closeRest env ih 
  | iterate env call key _ p1 ih => exact .iterate env call key ih p1
  | nextRow env call id _  ih => exact .nextRow env call id ih 
  | closeRows env id _  ih => exact .closeRows env id ih 
  | arrivals env call sources _ p1 ih => exact .arrivals env call sources ih p1
  | addSource env id source _ p1 ih => exact .addSource env id source ih p1
  | nextArrival env call id _  ih => exact .nextArrival env call id ih 
  | closeArrivals env id _  ih => exact .closeArrivals env id ih 
  | started env key _ p1 ih => exact .started env key ih p1
  | pass env _  ih => exact .pass env ih 
  | done env id outcome waitS _ p1 p2 p3 p4 p5 p6 ih => exact .done env id outcome waitS ih p1 p2 p3 p4 p5 p6
  | giveUp env _  ih => exact .giveUp env ih 
  | take key session point _ p1 p2 ih => exact .take key session point ih p1 p2
  | ask key session _ p1 p2 ih => exact .ask key session ih p1 p2
  | emit key attempt session _ p1 p2 ih => exact .emit key attempt session ih p1 p2
  | poll key _ p1 p2 ih => exact .poll key ih p1 p2
  | reserve key need _ p1 ih => exact .reserve key need ih p1
  | settle key reported _ p1 ih => exact .settle key reported ih p1
  | personNotice key text _  ih => exact .personNotice key text ih 
  | notify key id text _  ih => exact .notify key id text ih 
  | question key attempt session same _ p1 p2 ih => exact .question key attempt session same ih p1 p2
  | pollAsk key written _ p1 p2 ih => exact .pollAsk key written ih p1 p2
  | handAnswer key session life number _ p1 p2 ih => exact .handAnswer key session life number ih p1 p2
  | answer key number text _  ih => exact .answer key number text ih 
  | closeAsked env ready now lost _  ih => exact .closeAsked env ready now lost ih 
  | iterateAsks env call key _ p1 ih => exact .iterateAsks env call key ih p1
  | nextAsk env call id _  ih => exact .nextAsk env call id ih 
  | closeAsks env id _  ih => exact .closeAsks env id ih 
  | awaitOutcome env call i note _ p1 p2 ih => exact .awaitOutcome env call i note ih p1 p2
  | readNotices key _  ih => exact .readNotices key ih 
  | stop  _  ih => exact .stop  ih 
  | cancelTask env key reason _ p1 ih => exact .cancelTask env key reason ih p1
  | deadline env call seconds _  ih => exact .deadline env call seconds ih 
  | clock env _  ih => exact .clock env ih 
  | dueRecorded env _  ih => exact .dueRecorded env ih 
  | resume env appending cut _ p1 p2 ih => exact .resume env appending ih p1 p2

/-- Every state the run reaches is observed, with the invocations before it and the run steps made on
the way. -/
theorem Reachable.observed (h : Reachable cfg began ids s) : ∃ done steps, Observed cfg done began ids s steps := by
  induction h with
  | start => exact ⟨_, _, .start⟩
  | called env call decl unit asked after node _ p1 p2 ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .called env call decl unit asked after node o p1 p2⟩
  | refused env call decl unit asked after why _ p1 ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .refused env call decl unit asked after why o p1⟩
  | createTop env _  ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .createTop env o ⟩
  | create env up _ p1 ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .create env up o p1⟩
  | wait env call key _ p1 ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .wait env call key o p1⟩
  | give env _  ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .give env o ⟩
  | cancelled env call _  ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .cancelled env call o ⟩
  | ended env call how _  ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .ended env call how o ⟩
  | closeStuck env ready _  ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .closeStuck env ready o ⟩
  | attach env _  ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .attach env o ⟩
  | endStuck env ready _  ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .endStuck env ready o ⟩
  | cancelRest env _  ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .cancelRest env o ⟩
  | closeRest env _  ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .closeRest env o ⟩
  | iterate env call key _ p1 ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .iterate env call key o p1⟩
  | nextRow env call id _  ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .nextRow env call id o ⟩
  | closeRows env id _  ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .closeRows env id o ⟩
  | arrivals env call sources _ p1 ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .arrivals env call sources o p1⟩
  | addSource env id source _ p1 ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .addSource env id source o p1⟩
  | nextArrival env call id _  ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .nextArrival env call id o ⟩
  | closeArrivals env id _  ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .closeArrivals env id o ⟩
  | started env key _ p1 ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .started env key o p1⟩
  | pass env _  ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .pass env o ⟩
  | done env id outcome waitS _ p1 p2 p3 p4 p5 p6 ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .done env id outcome waitS o p1 p2 p3 p4 p5 p6⟩
  | giveUp env _  ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .giveUp env o ⟩
  | take key session point _ p1 p2 ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .take key session point o p1 p2⟩
  | ask key session _ p1 p2 ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .ask key session o p1 p2⟩
  | emit key attempt session _ p1 p2 ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .emit key attempt session o p1 p2⟩
  | poll key _ p1 p2 ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .poll key o p1 p2⟩
  | reserve key need _ p1 ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .reserve key need o p1⟩
  | settle key reported _ p1 ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .settle key reported o p1⟩
  | personNotice key text _  ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .personNotice key text o ⟩
  | notify key id text _  ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .notify key id text o ⟩
  | question key attempt session same _ p1 p2 ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .question key attempt session same o p1 p2⟩
  | pollAsk key written _ p1 p2 ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .pollAsk key written o p1 p2⟩
  | handAnswer key session life number _ p1 p2 ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .handAnswer key session life number o p1 p2⟩
  | answer key number text _  ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .answer key number text o ⟩
  | closeAsked env ready now lost _  ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .closeAsked env ready now lost o ⟩
  | iterateAsks env call key _ p1 ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .iterateAsks env call key o p1⟩
  | nextAsk env call id _  ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .nextAsk env call id o ⟩
  | closeAsks env id _  ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .closeAsks env id o ⟩
  | awaitOutcome env call i note _ p1 p2 ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .awaitOutcome env call i note o p1 p2⟩
  | readNotices key _  ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .readNotices key o ⟩
  | stop  _  ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .stop  o ⟩
  | cancelTask env key reason _ p1 ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .cancelTask env key reason o p1⟩
  | deadline env call seconds _  ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .deadline env call seconds o ⟩
  | clock env _  ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .clock env o ⟩
  | dueRecorded env _  ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .dueRecorded env o ⟩
  | resume env appending _ p1 p2 ih =>
    obtain ⟨_, _, o⟩ := ih
    exact ⟨_, _, .resume env appending none o p1 p2⟩

/-- The invocations an observed state comes after are those of the run. -/
theorem Observed.invocations (h : Observed cfg done began ids s steps) : Invocations cfg done began := by
  induction h with
  | start => exact .first
  | resume env appending _ o running cut ih => exact .resumed env appending ih o.reachable running cut
  | _ => assumption

/-- The state an invocation that comes after another began with is one a resume made of the state the
other reached. -/
theorem Observed.began_resumed (h : Observed cfg done began ids s steps) :
    ∀ b i e rest, done = (b, i, e) :: rest → ∃ env appending taken, began = e.resume cfg env appending taken := by
  induction h with
  | start => intro _ _ _ _ none; cases none
  | @resume _ _ _ _ taken env appending _ _ _ _ _ _ =>
    intro _ _ _ _ same
    cases same
    exact ⟨env, appending, taken, rfl⟩
  | _ => assumption

theorem givenSteps_result {d : FlowDriverState} {key : Key} {result : FlowResult}
    (given : RunStep.give key none (some result) ∈ d.givenSteps) : result ∈ d.resultsOf key := by
  unfold FlowDriverState.givenSteps at given
  split at given
  · simp at given
  · split at given
    · simp at given
    · rename_i next
      split at given
      · simp at given
      · simp only [List.mem_singleton, RunStep.give.injEq, Option.some.injEq, true_and] at given
        obtain ⟨same, rfl⟩ := given
        refine FlowDriverState.mem_resultsOf.2 ⟨?_, same.symm⟩
        by_cases kept : d.replayed = []
        · rw [FlowDriverState.next_oldest d kept] at next
          exact .inl (List.mem_of_mem_head? next)
        · obtain ⟨best, mem, chosen, _⟩ := FlowDriverState.next_least d kept
          rw [chosen] at next
          cases next
          exact .inr (.inl (List.mem_map_of_mem mem))

/-- Flow code is given a result only at a state where the driver holds it: each `give` of a result
was made at an observed state, with steps that come first, whose driver keeps or gave that result. -/
theorem Observed.given_held (h : Observed cfg done began ids s steps) :
    ∀ key result, RunStep.give key none (some result) ∈ steps →
      ∃ done' began' ids' s' steps', Observed cfg done' began' ids' s' steps' ∧ steps' <+: steps
        ∧ (((ids.map (·.id)).Nodup ∧ ∀ inv ∈ done, (inv.2.1.map (·.id)).Nodup) →
            (ids'.map (·.id)).Nodup ∧ ∀ inv ∈ done', (inv.2.1.map (·.id)).Nodup)
        ∧ result ∈ s'.driver.resultsOf key := by
  induction h with
  | start => intro _ _ none; cases none
  | called env call decl unit asked after node o _ _ ih =>
    intro key result mem
    obtain ⟨d, b, i, t, st, o', pre, apart, held⟩ := ih key result (by simpa using mem)
    exact ⟨d, b, i, t, st, o', pre.trans (List.prefix_append _ _),
      fun ⟨now, rest⟩ => apart ⟨(List.nodup_cons.1 (by simpa using now)).2, rest⟩, held⟩
  | refused env call decl unit asked after why o _ ih =>
    intro key result mem
    obtain ⟨d, b, i, t, st, o', pre, apart, held⟩ := ih key result (by simpa using mem)
    exact ⟨d, b, i, t, st, o', pre.trans (List.prefix_append _ _), apart, held⟩
  | notify key id text o ih =>
    intro key' result mem
    obtain ⟨d, b, i, t, st, o', pre, apart, held⟩ := ih key' result (by simpa using mem)
    exact ⟨d, b, i, t, st, o', pre.trans (List.prefix_append _ _), apart, held⟩
  | cancelTask env key reason o _ ih =>
    intro key' result mem
    obtain ⟨d, b, i, t, st, o', pre, apart, held⟩ := ih key' result (by simpa using mem)
    exact ⟨d, b, i, t, st, o', pre.trans (List.prefix_append _ _), apart, held⟩
  | deadline env call seconds o ih =>
    intro key result mem
    obtain ⟨d, b, i, t, st, o', pre, apart, held⟩ := ih key result (by simpa using mem)
    exact ⟨d, b, i, t, st, o', pre.trans (List.prefix_append _ _), apart, held⟩
  | nextArrival env call id o ih =>
    intro key result mem
    rcases List.mem_append.1 mem with old | new
    · obtain ⟨d, b, i, t, st, o', pre, apart, held⟩ := ih key result old
      exact ⟨d, b, i, t, st, o', pre.trans (List.prefix_append _ _), apart, held⟩
    · unfold arrivalSteps at new
      split at new <;> simp at new
  | give env o ih =>
    intro key result mem
    rcases List.mem_append.1 mem with old | new
    · obtain ⟨d, b, i, t, st, o', pre, apart, held⟩ := ih key result old
      exact ⟨d, b, i, t, st, o', pre.trans (List.prefix_append _ _), apart, held⟩
    · exact ⟨_, _, _, _, _, o, List.prefix_append _ _, id, givenSteps_result new⟩
  | resume env appending ended o _ _ ih =>
    intro key result mem
    obtain ⟨d, b, i, t, st, o', pre, apart, held⟩ := ih key result (by cases ended <;> simpa [endSteps] using mem)
    exact ⟨d, b, i, t, st, o', pre.trans ((List.prefix_append _ _).trans (List.prefix_append _ _)),
      fun ⟨_, rest⟩ => apart ⟨by simpa using rest _ List.mem_cons_self, fun inv mem => rest inv (List.mem_cons_of_mem _ mem)⟩,
      held⟩
  | _ => assumption

end PipelineState

/-- A run up to some point, as flow code observed it: the run steps it observed (`steps`), every
invocation of the run and of each run that resumes from it in order, with the run they are of. The
run is a state an invocation reaches (`now`), after the invocations before it (`done`) and with the
state the current one began with and the tasks its task calls made (`began`, `ids`), as
`PipelineState.Reachable` names them; a theorem speaks of it through the predicates below. -/
structure ObservedRun (cfg : PipelineConfig) where
  done : List (PipelineState × List Task × PipelineState)
  began : PipelineState
  ids : List Task
  now : PipelineState
  steps : List RunStep
  observed : PipelineState.Observed cfg done began ids now steps

namespace ObservedRun

variable {cfg : PipelineConfig}

/-- The run's state is one an invocation reaches. -/
theorem reached (run : ObservedRun cfg) : PipelineState.Reachable cfg run.began run.ids run.now :=
  run.observed.reachable

/-- The invocations before the run's current one are the run's. -/
theorem invocations (run : ObservedRun cfg) : PipelineState.Invocations cfg run.done run.began :=
  run.observed.invocations

/-- Every state an invocation reaches is the point of a run that flow code observed. -/
theorem of_reachable {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : PipelineState.Reachable cfg began ids s) : ∃ run : ObservedRun cfg, run.began = began ∧ run.ids = ids ∧ run.now = s :=
  let ⟨done, steps, o⟩ := h.observed
  ⟨⟨done, began, ids, s, steps, o⟩, rfl, rfl, rfl⟩

/-- The ids `uuid4` made in each invocation of the run do not collide (`IdsApart`). -/
def Apart (run : ObservedRun cfg) : Prop :=
  IdsApart run.ids ∧ ∀ inv ∈ run.done, IdsApart inv.2.1

/-- Flow code was given `result` as the result of the task of `key` (a `give` step). -/
def delivered (run : ObservedRun cfg) (key : Key) (result : FlowResult) : Prop :=
  RunStep.give key none (some result) ∈ run.steps

/-- Flow code gets `result` as the result of the task of `key` in the current invocation: the driver
keeps it to give, or gave it (`FlowDriverState.resultsOf`). -/
def gets (run : ObservedRun cfg) (key : Key) (result : FlowResult) : Prop :=
  result ∈ run.now.driver.resultsOf key

/-- The queue ended a task of `key` with `result` in the current invocation: its log tells of the
result as finished. -/
def ended (run : ObservedRun cfg) (key : Key) (result : TaskResult) : Prop :=
  QueueEvent.finished result ∈ run.now.queue.log ∧ result.task.key = key

/-- A task of `key` started in the current invocation: the queue's log tells of its start. -/
def started (run : ObservedRun cfg) (key : Key) : Prop :=
  startedOf run.now.queue.log key = true

/-- The keys of the tasks that run, one for each. -/
def runningKeys (run : ObservedRun cfg) : List Key :=
  run.now.queue.running.map (·.task.key)

/-- A task of `key` runs: it holds a place among the running tasks, or its attempt goes on while it
waits for an answer (`PipelineState.runs`). -/
def running (run : ObservedRun cfg) (key : Key) : Prop :=
  run.now.runs key = true

/-- The reason of the cancel the run holds of the task of `key`, none when it holds none. -/
def cancelReason (run : ObservedRun cfg) (key : Key) : Option String :=
  run.now.cancelOf cfg key

/-- The run holds a cancel of the task of `key`, for `reason`, made of `cause`. -/
def cancelled (run : ObservedRun cfg) (key : Key) (reason : String) (cause : CancelCause) : Prop :=
  run.cancelReason key = some reason ∧ Cancels.causeOf (run.now.cancelsOf cfg) key = some cause

/-- The run held a cancel of the task of `key` for `reason` as the current invocation began. -/
def cancelledAtStart (run : ObservedRun cfg) (key : Key) (reason : String) : Prop :=
  run.began.cancelOf cfg key = some reason

/-- An invocation of the run ended other than at its flow's end, and a resume followed: its end was
cut by an interrupt, a signal or an error, or, killed outright, it noted no end. -/
def crashed (run : ObservedRun cfg) : Prop :=
  ∃ before after resumedFrom unfinished, run.steps = before ++ RunStep.resume resumedFrom unfinished :: after
    ∧ before.getLast? ≠ some (.«end» false)

/-- The current invocation is a resume: of the run, or the first of a run that resumes from another. -/
def resumed (run : ObservedRun cfg) : Prop :=
  run.done ≠ []

/-- The current invocation of `run` is the one after the invocation `earlier` is a point of, and that
one ended at that point: `run` resumes the run, or is a run that resumes from it, from there. -/
def follows (run earlier : ObservedRun cfg) : Prop :=
  run.done = (earlier.began, earlier.ids, earlier.now) :: earlier.done

/-! ## What flow code may rely on, in these words -/

/-- A result flow code was given is one the driver held then: of each `give` of a result, the run had
an earlier point, whose steps are the first of the run's, where flow code gets that result. So each
promise of `gets` holds of it at that point. -/
theorem delivered_gets (run : ObservedRun cfg) {key : Key} {result : FlowResult} (given : run.delivered key result) :
    ∃ at_ : ObservedRun cfg, at_.steps <+: run.steps ∧ (run.Apart → at_.Apart) ∧ at_.gets key result := by
  obtain ⟨d, b, i, t, st, o, pre, apart, held⟩ := run.observed.given_held key result given
  exact ⟨⟨d, b, i, t, st, o⟩, pre, fun ⟨now, rest⟩ => apart ⟨now, rest⟩, held⟩

/-- A finished attempt's result is final (`Promises.result_final`): of a task the run skipped, as a
resume does, of the run or of a run that resumes from another, flow code gets one result, `skipped`,
with the rows and the questions of the attempt the run recorded and the reason of the cancel the run
holds. -/
theorem result_final (run : ObservedRun cfg) (apart : run.Apart) {key : Key} {result : TaskResult}
    (ended : run.ended key result) (skipped : result.stop = Stop.skipped) :
    ∃ emitted asked, ∀ r, run.gets key r →
      r = { key, stop := Stop.skipped, emitted, asked, reason := run.cancelReason key } := by
  obtain ⟨finished, same⟩ := ended
  obtain ⟨_, _, _, _, _, n, _, all⟩ :=
    PipelineState.Promises.result_final run.invocations apart.2 run.reached apart.1 finished skipped
  subst same
  exact ⟨n, _, all⟩

/-- One attempt of a key is alive at a time (`Promises.one_live_attempt`): no two tasks of a key run
at once, and no process of the launches of a task that does not run is alive, on the run's own host
(`here`) or on a worker (`there`). -/
theorem one_live_attempt (run : ObservedRun cfg) {here there : Key → Nat} (local_ : LocalGroupStops run.now here)
    {W : Type} {hosts : W → HostPlay} {wc : W → WorkerConfig} {cc : W → ConnectionConfig}
    {launches : Key → List (W × Nat × LaunchId)} (reach : ∀ w, HostPlay.Reachable (wc w) (hosts w))
    (groups : InLaunchGroups hosts launches there) (waits : PipelineState.WaitsOver run.now hosts wc cc launches) :
    run.runningKeys.Nodup ∧ ∀ key, ¬ run.running key → here key = 0 ∧ there key = 0 := by
  obtain ⟨keys, idle⟩ := PipelineState.Promises.one_live_attempt run.reached local_ reach groups waits
  exact ⟨keys, fun key not => idle key (Bool.eq_false_iff.2 not)⟩

/-- The cancel wins (`Promises.cancel_wins`): of a key whose cancel the run holds, every result flow
code gets carries the cancel's reason, whatever the task's attempt ended with. -/
theorem cancel_wins (run : ObservedRun cfg) (apart : run.Apart) {key : Key} {reason : String}
    (held : run.cancelReason key = some reason) {r : FlowResult} (gets : run.gets key r) : r.reason = some reason :=
  PipelineState.Promises.cancel_wins run.reached apart.1 held r gets

/-- Flow code gets a task's result, the cancel included, only once the task stopped
(`Promises.cancel_stopped`): the queue ended a task of the key, and no process of the task's launches
on the run's own host is alive. -/
theorem cancel_stopped (run : ObservedRun cfg) (apart : run.Apart) {here : Key → Nat} (stops : LocalGroupStops run.now here)
    {key : Key} {r : FlowResult} (gets : run.gets key r) : (∃ result, run.ended key result) ∧ here key = 0 :=
  let ⟨finished, _, stopped⟩ := PipelineState.Promises.cancel_stopped run.reached apart.1 gets stops
  ⟨finished, stopped⟩

/-- A cancel in force as an invocation began is final (`Promises.cancel_final`): the run holds it with
the same reason, no task of the key starts in the invocation, and every result of the key flow code
gets carries that reason. -/
theorem cancel_final (run : ObservedRun cfg) (apart : run.Apart) {key : Key} {reason : String}
    (atStart : run.cancelledAtStart key reason) :
    run.cancelReason key = some reason ∧ ¬ run.started key ∧ ∀ r, run.gets key r → r.reason = some reason := by
  obtain ⟨kept, unstarted, _, wins⟩ := PipelineState.Promises.cancel_final run.reached apart.1 atStart
  refine ⟨kept, fun started => ?_, wins⟩
  obtain ⟨event, mem, made⟩ := List.any_eq_true.1 started
  cases event with
  | start task attempt running slots => exact unstarted task attempt running slots mem (by simpa using made)
  | _ => simp at made

/-- A cancel of flow code's holds in the next invocation (`Promises.cancel_flow_kept`): of the run, or
the first of a run that resumes from it. A cancel the run held of cause `flow` where the invocation
before ended is in force as the next began, with its reason. So
`cancel_final` holds of it there, and the task runs in no later invocation. -/
theorem cancel_flow_kept {run earlier : ObservedRun cfg} (next : run.follows earlier) {key : Key} {reason : String}
    (held : earlier.cancelled key reason .flow) :
    run.cancelledAtStart key reason := by
  obtain ⟨env, appending, taken, began⟩ := run.observed.began_resumed _ _ _ _ next
  obtain ⟨reasonHeld, flow⟩ := held
  obtain ⟨kept, _⟩ := PipelineState.Promises.cancel_flow_kept flow env appending taken
  unfold cancelledAtStart
  rw [began]
  exact kept.trans reasonHeld

end ObservedRun

/-- info: 'Contraagent.ObservedRun.result_final' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms ObservedRun.result_final

/-- info: 'Contraagent.ObservedRun.delivered_gets' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms ObservedRun.delivered_gets

end Contraagent
