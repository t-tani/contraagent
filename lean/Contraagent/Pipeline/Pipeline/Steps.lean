import Contraagent.Pipeline.Pipeline.Promises
import Contraagent.Dispatch.Flow.Order
import Contraagent.Runs.Checkpoints.Found

/-!
# What flow code observes of a run, and what it may rely on in those words

Flow code meets a run at a few points: it calls a task, sends a notice or an answer, cancels a task,
makes a deadline, is given a row, a question or a result, takes an item of an `Arrivals`, and an
invocation ends, cut or not, and a resume begins the next. Beside these, the run makes a step of the
start and of the finish of each attempt of a task, and a Python task's function makes one of each
call of `contraagent.checkpoint`. Each is a run step (`RunStep`), the step that `RunSteps` of
`contraagent.testing` notes as a row of the same name, with the same fields where the description
holds them. The other steps of `PipelineState.Reachable` are the run's own, which flow code does not
observe: the queue's, the sessions', the spend cap's and the driver's waits.

`PipelineState.ObservedStep` is a step of `Reachable` with the run steps it makes, from one point of a
run (the invocations before the current one, the state the current one began with and the tasks its
task calls made, the state, and the run steps made) to the next, and the checkpoint a Python task
makes while an attempt of it runs, which changes no state: its answer is what the description of the
checkpoints (`Runs/Checkpoints.lean`) gives on the values the `checkpoint` steps before it gave
(`RunStep.checkpointRows`). Flow code's own step comes first; then
come the run steps the run makes as it handles the queue's events the step brought (`handledSteps`):
`started` as it writes an attempt's in-flight marker, `finished` as it appends the attempt's journal
row, and the questions of a task given with its result. A cancel's own step comes after them, as the
code notes it once the queue's cancel returned. `PipelineState.ObservedFrom` is the points a run
reaches from a point, step by step, and `PipelineState.Observed` those it reaches from its start,
whose first run step is `start`. They add no state and no step: a state is reached exactly when it
is observed with some steps (`Observed.reachable`, `Reachable.observed`). A resume appends the end of
the invocation before it, as the code notes it, and the resume: an end at the flow's end, one an
interrupt, a signal or an error cut, or none for an invocation killed outright (`endSteps`), as the
outside answers. The description does not tell these ends apart: it takes each, and every promise
holds after each. The last invocation's own end is not a step: a state is any point of a run, and the
steps are those made before it.

`ObservedRun cfg` is a run up to some point as flow code sees it: the steps it observed (`steps`),
with the run they are of. A theorem of another Lake project takes one, and the assumptions the
promises it uses name, and speaks of the run through the predicates of this file:

- the run steps of the current invocation (`current`);
- the start and the finish of an attempt in the current invocation (`started`, `ended`), and a task a
  resume skipped (`skipped`);
- what flow code gets of a task: a result it is given (`delivered`, a `give` step), and the result it
  gets or got in the current invocation (`gets`), which is the same result (`delivered_gets`);
- a cancel the run holds, with its reason (`cancelReason`, `cancelled`), and one in force as the
  invocation began (`cancelledAtStart`);
- the keys of the tasks that run (`runningKeys`, `running`);
- a resume after an end other than the flow's (`crashed`), and a resume (`resumed`);
- a later point of the run (`Later`), and one of the same invocation (`Within`); the invocation after
  another (`follows`).

Every promise of `Promises.lean` holds of an `ObservedRun`, for its state is one an invocation reaches
(`ObservedRun.reached`, `ObservedRun.invocations`). This file states some in these words, each from
the promise of `Promises.lean`: a finished result is final (`result_final`), also on a chain of runs
that resume from one another, which an `ObservedRun` spans; one attempt of a key is alive at a time
(`one_live_attempt`); the cancel wins (`cancel_wins`), flow code gets a result only once its task
stopped (`cancel_stopped`), a cancel in force as an invocation began is final, and no attempt of its
task starts (`cancel_final`), a kept cancel holds at every later point and is in force as every later
invocation begins (`cancel_kept`), one that is not kept, as a cancel that its flow call made after it
had received a result that a resume redoes, is in force as the next invocation begins no more
(`cancel_lifted`), a time box's deadline is no later than the deadline of the box it is in, and the
run's box has the run's deadline (`box_deadline_step`), the run's deadline counts from the start that
`deadline_from` chooses, as the `start` and the `resume` steps name them (`deadline_counts_from`),
every `started` step comes after
the `call` of its task (`called_before_started`), a key of a task call's options names one task: a
later call with the key and the same params finds the task and changes nothing (`key_one_task`),
within one invocation, once flow code got a
result of a key, it gets no other (`result_once`), and once a `checkpoint` step gave a value, every
later `checkpoint` step of the same task, name and fingerprint gives it from the record
(`checkpoint_from_record`), and one that raised recorded nothing (`checkpoint_raised`); these two come from
`Runs/Checkpoints/Found.lean`, through every step being answered as the checkpoints decide
(`Observed.answered`). `Order.lean` adds the order of the `finished` of
the attempt whose result flow code gets and the `give` of that result (`finished_before_give`).

A run step holds what the description decides. `RunStep` of `contraagent.testing` holds more: the run
it is of (`run_id`); of `start` and `resume`, the config file;
the flow call of a notice, a cancel and an arrival; a task call's params; the seconds' time as text;
the `Arrivals`' number among its flow call's and the item's place; the value of a row, a question or
an answer, and the output and the attempt of a given result; the reason of a
finished attempt; the error of a step that raised other than a refused task call; and what the
readers read. The description holds none of them, so its steps leave them out. A give of the result
of a key whose cancel the run holds is, in the code's row, the stop `cancelled` with the cancel's
reason; here it is the result, whose `reason` is the cancel's (`cancel_wins`). An attempt that a
fresh attempt follows within its task's runner, which the code notes as a `finished` and a `started`,
is no step here: the description's queue sees the attempts of a task's runner as one. The description
makes no checkpoint of its own: the step `checkpoint` may come wherever an attempt of the task runs,
with any name and fingerprint, and what `fn` answers is the outside's. A value of a checkpoint is its
JSON text here.
-/

namespace Contraagent

/-- One step of a run that flow code observes, or that the run makes beside them of a task's attempts
and of a Python task's checkpoints (`RunStep` of `contraagent.testing`, by its `step`):
- `start`: the first invocation of a run that resumes from none begins, and writes the run's starts
  (`starts`, `RunStarts.opened`), each the clock's reading.
- `resume`: a resume, of the same run, or of a run that resumes from another (`resumedFrom`); the
  keys whose attempt the end of the invocation before cut, which it runs again (`unfinished`); the
  starts it writes, which keep the run's first start and its chain's, or, of a run that resumes from
  another, take that run's chain start (`starts`).
- `call`: a task call of flow code in the flow call `flowCall` (`"0"` outside one): the task's key, of
  the task it created or of the task of its key it gave, or the key its call options give when the
  graph refused it, its kind, its unit and the keys of the tasks it comes after; `error`, why the graph
  refused it.
- `notify`: a notice of flow code to the task of `key`, its text and its id; or an answer of flow code
  to the task's question `question`, its text the answer.
- `cancel`: a cancel of flow code of the task of `key` for `reason`, whether it holds: the run
  recorded it, now or before (`recorded`), and whether the cancel in force is kept (`kept`): it holds
  in every later invocation. A cancel that the flow call made after it had received a result that a
  resume redoes holds in its invocation only, and is not kept; so is one that does not hold.
- `deadline`: a time box flow code enters in the flow call `flowCall`, of `seconds` from the clock's
  reading, in a box whose deadline is `within` (none in no box with one), or the run's box (`none`
  seconds), and the box's deadline, none when no box was made.
- `started`: an attempt of the task of `key` starts, numbered as the queue numbers it (`attempt`):
  the run wrote its in-flight marker.
- `checkpoint`: a Python task's function, in the attempt `attempt` of the task of `key` with the
  fingerprint `fingerprint`, calls `contraagent.checkpoint` with the name `name`: what it got, a value
  or an error (`answer`), whether the value came from the record (`fromRecord`), and, of a kind that emits
  rows, how many rows the task's life held then (`emitted`).
- `finished`: an attempt of the task of `key` finished with `stop`, `ok` or not: the run appended
  its journal row, written whole or not.
- `give`: the driver gives flow code the next row of the task of `key`, by its number among the rows
  the task emitted (`row`), its next question, by its number (`question`), or its result (`result`).
- `arrival`: an `Arrivals` of the flow call `flowCall` gives flow code an item (`item`).
- `end`: an invocation ends; `cut` when an interrupt, a signal or an error ended it, not its flow.
  An invocation killed outright notes no end. -/
inductive RunStep where
  | start (starts : RunStarts)
  | resume (resumedFrom : Bool) (unfinished : List Key) (starts : RunStarts)
  | call (flowCall : FlowCallId) (key : Option Key) (kind : Kind) (unit : String) (after : List Key)
      (error : Option GraphRefusal)
  | notify (key : Key) (text : String) (noticeId : Option String) (question : Option Nat)
  | cancel (key : Key) (reason : String) (recorded : Bool) (kept : Bool)
  | deadline (flowCall : FlowCallId) (seconds : Option Duration) (within : Option Time) (time : Option Time)
  | started (key : Key) (attempt : Nat)
  | checkpoint (key : Key) (attempt : Nat) (name : String) (fingerprint : String) (answer : CheckpointAnswer)
      (fromRecord : Bool) (emitted : Option Nat)
  | finished (key : Key) (attempt : Nat) (stop : Stop) (ok : Bool)
  | give (key : Key) (row : Option Nat) (question : Option Nat) (result : Option FlowResult)
  | arrival (flowCall : FlowCallId) (item : ArrivalItem)
  | «end» (cut : Bool)
  deriving Repr

/-- The run steps of the questions the driver gave flow code as it went from `d` to `d'`: each
question among the items `d'` gave after those `d` gave (`FlowDriverState.gave`, `raiseAsks`), in
order. -/
def questionsGiven (d d' : FlowDriverState) : List RunStep :=
  (d'.gave.drop d.gave.length).filterMap fun item => item.ask.map fun n => RunStep.give item.key none (some n) none

/-- A run step the run makes as it handles the queue's events: the start of an attempt, its finish, or
a question given with a result. -/
def RunStep.ofQueue (step : RunStep) : Prop :=
  (∃ key attempt, step = .started key attempt) ∨ (∃ key attempt stop ok, step = .finished key attempt stop ok)
    ∨ ∃ key n, step = .give key none (some n) none

/-- The name of a run step, as the `step` of the code's row holds it. -/
def RunStep.name : RunStep → String
  | .start .. => "start"
  | .resume .. => "resume"
  | .call .. => "call"
  | .notify .. => "notify"
  | .cancel .. => "cancel"
  | .deadline .. => "deadline"
  | .started .. => "started"
  | .checkpoint .. => "checkpoint"
  | .finished .. => "finished"
  | .give .. => "give"
  | .arrival .. => "arrival"
  | .«end» .. => "end"

/-- The names of the run steps, in the order `RunStep` declares them (`tests/lean/vocabulary.json`). -/
def RunStep.names : List String :=
  ["start", "resume", "call", "notify", "cancel", "deadline", "started", "checkpoint", "finished", "give", "arrival",
    "end"]

/-- Every run step's name is one of `RunStep.names`. -/
theorem RunStep.name_mem (step : RunStep) : step.name ∈ RunStep.names := by
  cases step <;> simp [RunStep.name, RunStep.names]

/-- The rows of the values the `checkpoint` steps of the task of `key` among `steps` gave, in order:
each value a call got, from `fn` or from the record, under the call's name and fingerprint and by its
attempt; a call that raised gave none. The first of a name and fingerprint is the value the task's
checkpoints log recorded first of them, which every later call finds (`Checkpoints.find`). -/
def RunStep.checkpointRows (key : Key) (steps : List RunStep) : List CheckpointRow :=
  steps.filterMap fun
    | .checkpoint k attempt name fingerprint (.value value) _ _ =>
      if k = key then some { name, fingerprint, value, attempt } else none
    | _ => none

theorem RunStep.checkpointRows_append (key : Key) (steps more : List RunStep) :
    RunStep.checkpointRows key (steps ++ more) = RunStep.checkpointRows key steps ++ RunStep.checkpointRows key more := by
  simp [RunStep.checkpointRows, List.filterMap_append]

/-- Whether the run step `step` is answered after the run steps `pre` as the checkpoints decide
(`Checkpoints.checkpoint`): a `checkpoint` step gives what a call of its name, its fingerprint and its
attempt gives on the rows of the values the `checkpoint` steps of its task among `pre` gave
(`checkpointRows`), whatever `fn` answers and whatever rows no step shows; every other run step is. -/
def RunStep.Answered (pre : List RunStep) : RunStep → Prop
  | .checkpoint key attempt name fingerprint answer fromRecord _ =>
    ∃ c : CheckpointCall, c.name = name ∧ c.fingerprint = fingerprint ∧ c.attempt = attempt
      ∧ (Checkpoints.checkpoint (RunStep.checkpointRows key pre) c).answer = answer
      ∧ (Checkpoints.checkpoint (RunStep.checkpointRows key pre) c).fromRecord = fromRecord
  | _ => True

/-- Every run step among `steps` is answered after those before it (`Answered`). -/
def RunStep.AllAnswered (steps : List RunStep) : Prop :=
  ∀ pre step post, steps = pre ++ step :: post → step.Answered pre

theorem RunStep.AllAnswered.nil : RunStep.AllAnswered [] :=
  fun _ _ _ is => absurd is (by simp)

theorem RunStep.AllAnswered.prefix {steps more : List RunStep} (h : RunStep.AllAnswered (steps ++ more)) :
    RunStep.AllAnswered steps :=
  fun pre step post is => h pre step (post ++ more) (by rw [is]; simp)

theorem RunStep.AllAnswered.append {steps more : List RunStep} (h : RunStep.AllAnswered steps)
    (each : ∀ pre step post, more = pre ++ step :: post → step.Answered (steps ++ pre)) :
    RunStep.AllAnswered (steps ++ more) := by
  intro pre step post is
  rcases List.append_eq_append_iff.1 is with ⟨rest, before, after⟩ | ⟨rest, before, after⟩
  · rw [before]
    exact each rest step post after
  · cases rest with
    | nil =>
      simp only [List.append_nil] at before
      simp only [List.nil_append] at after
      rw [← before]
      simpa using each [] step post after.symm
    | cons first rest =>
      simp only [List.cons_append, List.cons.injEq] at after
      obtain ⟨rfl, _⟩ := after
      exact h pre step rest before

theorem RunStep.AllAnswered.plain {steps more : List RunStep} (h : RunStep.AllAnswered steps)
    (plain : ∀ step ∈ more, ∀ pre, step.Answered pre) : RunStep.AllAnswered (steps ++ more) :=
  h.append fun _ step _ is => plain step (by rw [is]; simp) _

theorem RunStep.ofQueue.answered {step : RunStep} (h : step.ofQueue) (pre : List RunStep) : step.Answered pre := by
  rcases h with ⟨_, _, rfl⟩ | ⟨_, _, _, _, rfl⟩ | ⟨_, _, rfl⟩ <;> exact True.intro

theorem RunStep.AllAnswered.queued {steps more : List RunStep} (h : RunStep.AllAnswered steps)
    (fromQueue : ∀ step ∈ more, step.ofQueue) : RunStep.AllAnswered (steps ++ more) :=
  h.plain fun step mem pre => (fromQueue step mem).answered pre

theorem RunStep.AllAnswered.single {steps : List RunStep} {step : RunStep} (h : RunStep.AllAnswered steps)
    (plain : ∀ pre, step.Answered pre) : RunStep.AllAnswered (steps ++ [step]) :=
  h.plain fun _ mem pre => by rw [List.mem_singleton.1 mem]; exact plain pre

/-- The value a `checkpoint` step gave is the one the values of the steps up to it, its own included,
record first of its name and fingerprint. -/
theorem RunStep.Answered.found {pre : List RunStep} {key : Key} {attempt : Nat} {name fingerprint value : String}
    {fromRecord : Bool} {emitted : Option Nat}
    (h : (RunStep.checkpoint key attempt name fingerprint (.value value) fromRecord emitted).Answered pre) :
    Checkpoints.find (RunStep.checkpointRows key (pre ++ [.checkpoint key attempt name fingerprint (.value value) fromRecord emitted]))
      name fingerprint = some value := by
  obtain ⟨c, rfl, rfl, rfl, answer, _⟩ := h
  rw [RunStep.checkpointRows_append]
  cases found : Checkpoints.find (RunStep.checkpointRows key pre) c.name c.fingerprint with
  | some first =>
    rw [Checkpoints.checkpoint_of_found found] at answer
    cases answer
    exact Checkpoints.find_append_some found _
  | none =>
    rw [Checkpoints.find_append_none found]
    simp [RunStep.checkpointRows, Checkpoints.find, Checkpoints.holds]

/-- Of steps that are all answered, the value a `checkpoint` step among them gave is the one their
values record first of its task, name and fingerprint. -/
theorem RunStep.AllAnswered.found {steps : List RunStep} (h : RunStep.AllAnswered steps) {key : Key} {attempt : Nat}
    {name fingerprint value : String} {fromRecord : Bool} {emitted : Option Nat}
    (gave : RunStep.checkpoint key attempt name fingerprint (.value value) fromRecord emitted ∈ steps) :
    Checkpoints.find (RunStep.checkpointRows key steps) name fingerprint = some value := by
  obtain ⟨pre, post, is⟩ := List.append_of_mem gave
  have answered := h pre _ post is
  rw [is, show pre ++ RunStep.checkpoint key attempt name fingerprint (.value value) fromRecord emitted :: post
      = (pre ++ [.checkpoint key attempt name fingerprint (.value value) fromRecord emitted]) ++ post by simp,
    RunStep.checkpointRows_append]
  exact Checkpoints.find_append_some answered.found _

/-- Whether a run step begins an invocation: `start` or `resume`. -/
def RunStep.begins : RunStep → Bool
  | .start .. => true
  | .resume .. => true
  | _ => false

/-- The run's starts that a run step that begins an invocation names: of `start` and `resume`, the
starts the invocation wrote; none of any other. -/
def RunStep.startsOf : RunStep → Option RunStarts
  | .start starts => some starts
  | .resume _ _ starts => some starts
  | _ => none

/-- The run's starts as the last run step that began an invocation names them (`startsOf`). -/
def RunStep.lastStarts (steps : List RunStep) : Option RunStarts :=
  steps.reverse.findSome? RunStep.startsOf

/-- The first start of the run of the current invocation: the time of the last run step that began a
run, a `start` or the `resume` of a run that resumes from another. -/
def RunStep.runStart (steps : List RunStep) : Option Time :=
  steps.reverse.findSome? fun
    | .start starts => some starts.started
    | .resume true _ starts => some starts.started
    | _ => none

/-- The run steps of the current invocation: those after the last that began one (`begins`). -/
def RunStep.current (steps : List RunStep) : List RunStep :=
  (steps.reverse.takeWhile fun step => !step.begins).reverse

theorem RunStep.current_append (steps more : List RunStep) (none_ : ∀ step ∈ more, step.begins = false) :
    RunStep.current (steps ++ more) = RunStep.current steps ++ more := by
  unfold RunStep.current
  rw [List.reverse_append, List.takeWhile_append_of_pos (fun step mem => by simp [none_ step (List.mem_reverse.1 mem)]),
    List.reverse_append, List.reverse_reverse]

theorem RunStep.current_begins (steps : List RunStep) (step : RunStep) (begins : step.begins = true) :
    RunStep.current (steps ++ [step]) = [] := by
  unfold RunStep.current
  simp [begins]

/-- The run step of the driver's give (`FlowDriverState.give`): the next row of a key, or the next
result; none when it gives nothing. -/
def FlowDriverState.givenSteps (s : FlowDriverState) : List RunStep :=
  match s.emittedKept with
  | key :: _ => [.give key (some (s.rowsGiven key)) none none]
  | [] =>
    match s.next with
    | none => []
    | some result =>
      if !s.isDone result.key && s.rowsGiven result.key < result.emitted then
        [.give result.key (some (s.rowsGiven result.key)) none none]
      else [.give result.key none none (some result)]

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

/-- The deadline of the time box flow code enters in the flow call `call` (`PipelineState.deadline`):
the recorded one, or `seconds` after the clock's reading, no later than `within`; with no seconds, the
run's deadline in the invocation (`PipelineConfig.runDeadline`); none outside a flow call, in a run
with no deadline, and when its row's append fails. -/
def PipelineState.deadlineMade (s : PipelineState) (cfg : PipelineConfig) (env : PipelineEnv) (call : FlowCallPath)
    (seconds : Option Duration) (within : Option Time) : Option Time :=
  match s.driver.callOf call with
  | none => none
  | some found =>
    match seconds with
    | none => cfg.runDeadline
    | some seconds =>
      match deadlineOf s.deadlineRecords call.id found.deadlines with
      | some time => some (capped within time)
      | none => if env.deadlineFails then none else some (capped within (env.now + seconds))

theorem RunStep.ofQueue.begins {step : RunStep} (h : step.ofQueue) : step.begins = false := by
  rcases h with ⟨_, _, rfl⟩ | ⟨_, _, _, _, rfl⟩ | ⟨_, _, rfl⟩ <;> rfl

/-- A run step of flow code's own step: no start of an invocation, and no start of an attempt. -/
def RunStep.own (step : RunStep) : Prop :=
  step.begins = false ∧ ∀ key attempt, step ≠ .started key attempt

theorem single_plain {step : RunStep} (begins : step.begins = false) (started : ∀ key attempt, step ≠ .started key attempt) :
    ∀ x ∈ [step], x.own := by
  intro x mem
  rw [List.mem_singleton] at mem
  subst mem
  exact ⟨begins, started⟩

theorem givenSteps_plain (d : FlowDriverState) : ∀ step ∈ d.givenSteps, step.own := by
  intro step mem
  unfold FlowDriverState.givenSteps at mem
  repeat (first | (split at mem) | (rw [List.mem_singleton] at mem; subst mem; exact ⟨rfl, fun _ _ no => by cases no⟩) | exact absurd mem (by simp))

theorem arrivalSteps_plain (call : FlowCallPath) (next : NextArrival) : ∀ step ∈ arrivalSteps call next, step.own := by
  intro step mem
  unfold arrivalSteps at mem
  split at mem
  · rw [List.mem_singleton] at mem; subst mem; exact ⟨rfl, fun _ _ no => by cases no⟩
  · exact absurd mem (by simp)

theorem givenSteps_answered (d : FlowDriverState) : ∀ step ∈ d.givenSteps, ∀ pre, step.Answered pre := by
  intro step mem pre
  unfold FlowDriverState.givenSteps at mem
  repeat (first | (split at mem) | (rw [List.mem_singleton] at mem; subst mem; exact True.intro) | exact absurd mem (by simp))

theorem arrivalSteps_answered (call : FlowCallPath) (next : NextArrival) :
    ∀ step ∈ arrivalSteps call next, ∀ pre, step.Answered pre := by
  intro step mem pre
  unfold arrivalSteps at mem
  split at mem
  · rw [List.mem_singleton] at mem; subst mem; exact True.intro
  · exact absurd mem (by simp)

theorem endSteps_answered (ended : Option Bool) : ∀ step ∈ endSteps ended, ∀ pre, step.Answered pre := by
  intro step mem pre
  cases ended with
  | none => exact absurd mem (by simp [endSteps])
  | some cut => simp only [endSteps, List.mem_singleton] at mem; subst mem; exact True.intro

namespace PipelineState

/-- How many rows the life of the emitted rows of `key` holds, of a kind that emits rows: what a
checkpoint its task makes names (`emitted`). -/
def emittedHeld (s : PipelineState) (cfg : PipelineConfig) (key : Key) : Option Nat :=
  if cfg.emits key then some (lifeRows (s.emittedOf cfg key)) else none

/-- The run steps the run makes as it handles the event `event` of the queue in `s` (`handle`): of a
`start` whose task's in-flight marker it writes (`_mark_started`), `started`; of a `result`, whose
journal row it appends, written whole or not (`_journal_attempt`), `finished`; of a `finished`, the
questions of the task not given yet, which the driver gives flow code with its result. -/
def handledSteps (s : PipelineState) (cfg : PipelineConfig) (env : PipelineEnv) : QueueEvent → List RunStep
  | .start task attempt _ _ =>
    if s.unbegun cfg task.key && env.beginFails task.key then [] else [.started task.key attempt]
  | .result result attempt => [.finished result.task.key attempt result.stop result.ok]
  | .finished result =>
    questionsGiven s.driver (FlowDriverState.followUp s.replay s.driver (s.withCancel cfg (s.resultOf cfg env result)))
  | _ => []

/-- The run steps the run makes as it handles `events` from `s`, one by one. -/
def handledAll (cfg : PipelineConfig) (env : PipelineEnv) : PipelineState → List QueueEvent → List RunStep
  | _, [] => []
  | s, event :: rest => s.handledSteps cfg env event ++ handledAll cfg env (handle cfg env s event) rest

/-- The run steps the run makes as it takes the queue `q` (`withQueue`). -/
def queueSteps (s : PipelineState) (cfg : PipelineConfig) (env : PipelineEnv) (q : QueueState) : List RunStep :=
  handledAll cfg env { s with queue := q } (addedEvents s.queue q)

/-- The run steps the run makes as it tells the queue to cancel the task of `key` (`tellCancel`). -/
def tellCancelSteps (s : PipelineState) (cfg : PipelineConfig) (env : PipelineEnv) (key : Key) : List RunStep :=
  s.queueSteps cfg env (cancel (s.queueEnv cfg env) s.queue key).1

/-- The run steps the run makes as it cancels the task of `key` (`cancelTask`). -/
def cancelTaskSteps (s : PipelineState) (cfg : PipelineConfig) (env : PipelineEnv) (key : Key) (reason : String)
    (cause : CancelCause) : List RunStep :=
  if (s.cancelOf cfg key).isSome then s.tellCancelSteps cfg env key
  else if s.late cfg env key then []
  else if s.stopping then []
  else if env.cancelFails key then []
  else ({ s with cancels := s.cancels.add cfg key reason cause } : PipelineState).tellCancelSteps cfg env key

/-- The run steps the run makes as it cancels the tasks of `keys` that flow code no longer awaits, one
by one (`cancelOne`). -/
def cancelEachSteps (cfg : PipelineConfig) (env : PipelineEnv) : PipelineState → List Key → List RunStep
  | _, [] => []
  | s, key :: rest =>
    s.cancelTaskSteps cfg env key unawaitedReason (env.cancelCause key) ++ cancelEachSteps cfg env (s.cancelOne cfg env key) rest

/-- The run steps the run makes as it follows a call of the driver (`drive`). -/
def driveSteps (s : PipelineState) (cfg : PipelineConfig) (env : PipelineEnv) (driver : FlowDriverState)
    (made : List Task := []) : List RunStep :=
  let sent := newer s.driver.sent driver.sent
  let cancels := sent.filter (fun key => (s.cancelOf cfg key).isSome) ++ newer s.driver.cancels driver.cancels
    ++ driver.toCancel.drop s.driver.toCancel.length
  let t := s.withDriver cfg env driver
  let q := extend (t.queueEnv cfg env) t.queue (made.filter fun task => sent.contains task.key)
  t.queueSteps cfg env q ++ cancelEachSteps cfg env (t.withQueue cfg env q) cancels

/-- The run steps the run makes as flow code calls a task (`taskCall`). -/
def taskCallSteps (s : PipelineState) (cfg : PipelineConfig) (env : PipelineEnv) (call : Option FlowCallPath)
    (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key) (params : String) : List RunStep :=
  match s.createdBy call decl unit asked after params with
  | none => []
  | some node =>
    ({ s with graph := (s.graphCall call decl unit asked after params).1, made := env.task :: s.made } : PipelineState).driveSteps
      cfg env (s.driver.add call node.key env.task.cancelUnawaited) [env.task]

/-- The run steps the run makes as flow code enters a time box (`deadline`). -/
def deadlineSteps (s : PipelineState) (cfg : PipelineConfig) (env : PipelineEnv) (call : FlowCallPath)
    (seconds : Option Duration) (within : Option Time) : List RunStep :=
  match s.driver.callOf call with
  | none => []
  | some found =>
    match seconds with
    | none =>
      match cfg.runDeadline with
      | some time => s.driveSteps cfg env (s.driver.deadline call time false).1
      | none => []
    | some seconds =>
      match deadlineOf s.deadlineRecords call.id found.deadlines with
      | some time => s.driveSteps cfg env (s.driver.deadline call (capped within time) false).1
      | none => if env.deadlineFails then [] else s.driveSteps cfg env (s.driver.deadline call (capped within (env.now + seconds)) true).1

/-! ### What the run steps of the queue are -/

theorem questionsGiven_give (d d' : FlowDriverState) :
    ∀ step ∈ questionsGiven d d', ∃ key n, step = .give key none (some n) none := by
  intro step mem
  unfold questionsGiven at mem
  obtain ⟨item, _, made⟩ := List.mem_filterMap.1 mem
  obtain ⟨n, _, rfl⟩ := Option.map_eq_some_iff.1 made
  exact ⟨_, _, rfl⟩

theorem questionsGiven_ofQueue (d d' : FlowDriverState) : ∀ step ∈ questionsGiven d d', step.ofQueue :=
  fun step mem => .inr (.inr (questionsGiven_give d d' step mem))

theorem handledSteps_ofQueue (s : PipelineState) (cfg : PipelineConfig) (env : PipelineEnv) (event : QueueEvent) :
    ∀ step ∈ s.handledSteps cfg env event, step.ofQueue := by
  intro step mem
  cases event with
  | start task attempt running slots =>
    simp only [handledSteps] at mem
    split at mem
    · exact absurd mem (by simp)
    · rw [List.mem_singleton] at mem; exact .inl ⟨_, _, mem⟩
  | result result attempt =>
    simp only [handledSteps, List.mem_singleton] at mem; exact .inr (.inl ⟨_, _, _, _, mem⟩)
  | finished result => exact questionsGiven_ofQueue _ _ step mem
  | _ => exact absurd mem (by simp [handledSteps])

theorem handledAll_ofQueue (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (events : List QueueEvent) (s : PipelineState), ∀ step ∈ handledAll cfg env s events, step.ofQueue := by
  intro events
  induction events with
  | nil => intro _ _ mem; exact absurd mem (by simp [handledAll])
  | cons event rest ih =>
    intro s step mem
    rcases List.mem_append.1 mem with here | later
    · exact handledSteps_ofQueue s cfg env event step here
    · exact ih _ step later

theorem queueSteps_ofQueue (s : PipelineState) (cfg : PipelineConfig) (env : PipelineEnv) (q : QueueState) :
    ∀ step ∈ s.queueSteps cfg env q, step.ofQueue :=
  handledAll_ofQueue cfg env _ _

theorem cancelTaskSteps_ofQueue (s : PipelineState) (cfg : PipelineConfig) (env : PipelineEnv) (key : Key)
    (reason : String) (cause : CancelCause) : ∀ step ∈ s.cancelTaskSteps cfg env key reason cause, step.ofQueue := by
  intro step mem
  unfold cancelTaskSteps at mem
  split at mem
  · exact queueSteps_ofQueue _ _ _ _ step mem
  · split at mem
    · exact absurd mem (by simp)
    · split at mem
      · exact absurd mem (by simp)
      · split at mem
        · exact absurd mem (by simp)
        · exact queueSteps_ofQueue _ _ _ _ step mem

theorem cancelEachSteps_ofQueue (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), ∀ step ∈ cancelEachSteps cfg env s keys, step.ofQueue := by
  intro keys
  induction keys with
  | nil => intro _ _ mem; exact absurd mem (by simp [cancelEachSteps])
  | cons key rest ih =>
    intro s step mem
    rcases List.mem_append.1 mem with here | later
    · exact cancelTaskSteps_ofQueue _ _ _ _ _ _ step here
    · exact ih _ step later

theorem driveSteps_ofQueue (s : PipelineState) (cfg : PipelineConfig) (env : PipelineEnv) (driver : FlowDriverState)
    (made : List Task) : ∀ step ∈ s.driveSteps cfg env driver made, step.ofQueue := by
  intro step mem
  unfold driveSteps at mem
  rcases List.mem_append.1 mem with here | later
  · exact queueSteps_ofQueue _ _ _ _ step here
  · exact cancelEachSteps_ofQueue _ _ _ _ step later

theorem taskCallSteps_ofQueue (s : PipelineState) (cfg : PipelineConfig) (env : PipelineEnv) (call : Option FlowCallPath)
    (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key) (params : String) :
    ∀ step ∈ s.taskCallSteps cfg env call decl unit asked after params, step.ofQueue := by
  intro step mem
  unfold taskCallSteps at mem
  split at mem
  · exact absurd mem (by simp)
  · exact driveSteps_ofQueue _ _ _ _ _ step mem

theorem deadlineSteps_ofQueue (s : PipelineState) (cfg : PipelineConfig) (env : PipelineEnv) (call : FlowCallPath)
    (seconds : Option Duration) (within : Option Time) : ∀ step ∈ s.deadlineSteps cfg env call seconds within, step.ofQueue := by
  intro step mem
  unfold deadlineSteps at mem
  repeat (first | (split at mem) | exact driveSteps_ofQueue _ _ _ _ _ step mem | exact absurd mem (by simp))

/-! ### Each start of an attempt among them is one the queue's log tells of -/

/-- The queue's log `log` tells of a start of an attempt `attempt` of the task of `key`. -/
def StartLogged (log : List QueueEvent) (key : Key) (attempt : Nat) : Prop :=
  ∃ task running slots, QueueEvent.start task attempt running slots ∈ log ∧ task.key = key

theorem StartLogged.mono {log log' : List QueueEvent} (grew : log <:+ log') {key : Key} {attempt : Nat}
    (h : StartLogged log key attempt) : StartLogged log' key attempt :=
  let ⟨task, running, slots, mem, its⟩ := h
  ⟨task, running, slots, grew.subset mem, its⟩

theorem handledAll_started (cfg : PipelineConfig) (env : PipelineEnv) {key : Key} {attempt : Nat} :
    ∀ (events : List QueueEvent) (s : PipelineState), RunStep.started key attempt ∈ handledAll cfg env s events →
      StartLogged events key attempt := by
  intro events
  induction events with
  | nil => intro _ mem; exact absurd mem (by simp [handledAll])
  | cons event rest ih =>
    intro s mem
    rcases List.mem_append.1 mem with here | later
    · cases event with
      | start task a running slots =>
        simp only [handledSteps] at here
        split at here
        · cases here
        · simp only [List.mem_singleton, RunStep.started.injEq] at here
          obtain ⟨rfl, rfl⟩ := here
          exact ⟨task, running, slots, List.mem_cons_self, rfl⟩
      | result result a =>
        simp [handledSteps] at here
      | finished result =>
        obtain ⟨_, _, no⟩ := questionsGiven_give _ _ _ here
        cases no
      | _ => cases here
    · obtain ⟨task, running, slots, mem, its⟩ := ih _ later
      exact ⟨task, running, slots, List.mem_cons_of_mem _ mem, its⟩

theorem queueSteps_started (s : PipelineState) (cfg : PipelineConfig) (env : PipelineEnv) (q : QueueState)
    {key : Key} {attempt : Nat} (mem : RunStep.started key attempt ∈ s.queueSteps cfg env q) :
    StartLogged (s.withQueue cfg env q).queue.log key attempt := by
  obtain ⟨task, running, slots, held, its⟩ := handledAll_started cfg env _ _ mem
  rw [withQueue_log]
  exact ⟨task, running, slots, List.mem_of_mem_take (List.mem_reverse.1 held), its⟩

theorem tellCancel_queue_log (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) :
    (s.tellCancel cfg env key).queue.log = (s.withQueue cfg env (cancel (s.queueEnv cfg env) s.queue key).1).queue.log := by
  unfold PipelineState.tellCancel
  dsimp only
  split <;> rfl

theorem cancelTaskSteps_started (s : PipelineState) (cfg : PipelineConfig) (env : PipelineEnv) (key : Key)
    (reason : String) (cause : CancelCause) {k : Key} {attempt : Nat}
    (mem : RunStep.started k attempt ∈ s.cancelTaskSteps cfg env key reason cause) :
    StartLogged (s.cancelTask cfg env key reason cause).1.queue.log k attempt := by
  unfold cancelTaskSteps at mem
  unfold PipelineState.cancelTask
  split
  · rename_i c; rw [ite_eq_left c] at mem
    rw [tellCancel_queue_log]; exact queueSteps_started _ _ _ _ mem
  · rename_i c; rw [ite_eq_right c] at mem
    split
    · rename_i d; rw [ite_eq_left d] at mem; exact absurd mem (by simp)
    · rename_i d; rw [ite_eq_right d] at mem
      split
      · rename_i e; rw [ite_eq_left e] at mem; exact absurd mem (by simp)
      · rename_i e; rw [ite_eq_right e] at mem
        split
        · rename_i f; rw [ite_eq_left f] at mem; exact absurd mem (by simp)
        · rename_i f; rw [ite_eq_right f] at mem
          rw [tellCancel_queue_log]; exact queueSteps_started _ _ _ _ mem

theorem cancelEachSteps_started (cfg : PipelineConfig) (env : PipelineEnv) {k : Key} {attempt : Nat} :
    ∀ (keys : List Key) (s : PipelineState), RunStep.started k attempt ∈ cancelEachSteps cfg env s keys →
      StartLogged (keys.foldl (cancelOne cfg env) s).queue.log k attempt := by
  intro keys
  induction keys with
  | nil => intro _ mem; exact absurd mem (by simp [cancelEachSteps])
  | cons key rest ih =>
    intro s mem
    rcases List.mem_append.1 mem with here | later
    · exact (cancelTaskSteps_started _ _ _ _ _ _ here).mono (cancelEach_suffix cfg env rest _)
    · exact ih _ later

theorem driveSteps_started (s : PipelineState) (cfg : PipelineConfig) (env : PipelineEnv) (driver : FlowDriverState)
    (made : List Task) {k : Key} {attempt : Nat} (mem : RunStep.started k attempt ∈ s.driveSteps cfg env driver made) :
    StartLogged (s.drive cfg env driver made).queue.log k attempt := by
  unfold driveSteps at mem
  unfold PipelineState.drive
  dsimp only at mem ⊢
  rcases List.mem_append.1 mem with here | later
  · exact (queueSteps_started _ _ _ _ here).mono (cancelEach_suffix cfg env _ _)
  · exact cancelEachSteps_started cfg env _ _ later

theorem taskCallSteps_started (s : PipelineState) (cfg : PipelineConfig) (env : PipelineEnv) (call : Option FlowCallPath)
    (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key) (params : String) {k : Key} {attempt : Nat}
    (mem : RunStep.started k attempt ∈ s.taskCallSteps cfg env call decl unit asked after params) :
    StartLogged (s.taskCall cfg env call decl unit asked after params).queue.log k attempt := by
  unfold taskCallSteps at mem
  split at mem
  · exact absurd mem (by simp)
  · rename_i node made
    rw [taskCall_called (createdBy_eq.mp made)]
    exact driveSteps_started _ _ _ _ _ mem

theorem deadlineSteps_started (s : PipelineState) (cfg : PipelineConfig) (env : PipelineEnv) (call : FlowCallPath)
    (seconds : Option Duration) (within : Option Time) {k : Key} {attempt : Nat} (mem : RunStep.started k attempt ∈ s.deadlineSteps cfg env call seconds within) :
    StartLogged (s.deadline cfg env call seconds within).queue.log k attempt := by
  unfold deadlineSteps at mem
  unfold PipelineState.deadline
  cases h : s.driver.callOf call with
  | none => simp only [h] at mem; exact absurd mem (by simp)
  | some found =>
    simp only [h] at mem ⊢
    cases seconds with
    | none =>
      cases r : cfg.runDeadline with
      | none => simp only [r] at mem; exact absurd mem (by simp)
      | some time => simp only [r] at mem ⊢; exact driveSteps_started _ _ _ _ _ mem
    | some seconds =>
      simp only at mem ⊢
      cases d : deadlineOf s.deadlineRecords call.id found.deadlines with
      | some time => simp only [d] at mem ⊢; exact driveSteps_started _ _ _ _ _ mem
      | none =>
        simp only [d] at mem ⊢
        split
        · rw [ite_eq_left ‹_›] at mem; exact absurd mem (by simp)
        · rw [ite_eq_right ‹_›] at mem; exact driveSteps_started _ _ _ _ _ mem

/-- One step of a run, from a point (the invocations before the current one, the state the current
one began with and the tasks its task calls made, the state, and the run steps made) to the next:
each step of `Reachable` of its name, with the run steps it makes appended; a task call that gives a
task the graph holds, by the key of its options, which changes no state and makes its `call` step
(`found`, `taskCall_found`); and the checkpoint a Python task makes as an attempt of it runs, which
changes no state: the description of the checkpoints answers it (`Checkpoints.checkpoint`), on the rows of the values the `checkpoint` steps
before it gave (`RunStep.checkpointRows`) and the rows no step shows, which the call finds as rows
other threads appended (`between`): a row whose step a kill cut. Within a step, the run steps
flow code's own step makes come first, and then those the run noted as it handled the queue's events
(`handledSteps`); but a cancel's own step comes after them, as the code notes it once the queue's cancel
returned. A resume appends the end of the invocation before it, as the code notes it (`endSteps`), and
itself. -/
inductive ObservedStep (cfg : PipelineConfig) :
    List (PipelineState × List Task × PipelineState) → PipelineState → List Task → PipelineState → List RunStep →
      List (PipelineState × List Task × PipelineState) → PipelineState → List Task → PipelineState → List RunStep →
        Prop
  | called {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (env : PipelineEnv) (call : Option FlowCallPath) (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key) (params : String) (node : GraphNode) :
      s.Creates call decl unit asked after params node → env.task.graphPart = node.task env.task.id → ObservedStep cfg done began ids s steps done began (env.task :: ids) (s.taskCall cfg env call decl unit asked after params) (steps ++ [.call (callIdOf call) (some node.key) decl.kind unit after none] ++ (s.taskCallSteps cfg env call decl unit asked after params))
  | refused {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (env : PipelineEnv) (call : Option FlowCallPath) (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key) (params : String) (why : GraphRefusal) :
      (s.graphCall call decl unit asked after params).2 = .error why → ObservedStep cfg done began ids s steps done began ids (s.taskCall cfg env call decl unit asked after params) (steps ++ [.call (callIdOf call) asked decl.kind unit after (some why)] ++ (s.taskCallSteps cfg env call decl unit asked after params))
  | found {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (call : Option FlowCallPath) (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key) (params : String) (node : GraphNode) :
      (s.graphCall call decl unit asked after params).2 = .ok node → node.key ∈ s.graph.nodes.map (·.key) → ObservedStep cfg done began ids s steps done began ids s (steps ++ [.call (callIdOf call) (some node.key) decl.kind unit after none])
  | createTop {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (env : PipelineEnv) :
      ObservedStep cfg done began ids s steps done began ids (s.drive cfg env (s.driver.create none).1) (steps ++ (s.driveSteps cfg env (s.driver.create none).1))
  | create {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (env : PipelineEnv) (up : FlowCallPath) :
      (s.driver.callOf up).isSome = true → ObservedStep cfg done began ids s steps done began ids (s.drive cfg env (s.driver.create (some up)).1) (steps ++ (s.driveSteps cfg env (s.driver.create (some up)).1))
  | wait {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (env : PipelineEnv) (call : Option FlowCallPath) (key : Key) :
      key ∈ s.graph.nodes.map (·.key) → ObservedStep cfg done began ids s steps done began ids (s.drive cfg env (s.driver.wait call key).1) (steps ++ (s.driveSteps cfg env (s.driver.wait call key).1))
  | give {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (env : PipelineEnv) :
      ObservedStep cfg done began ids s steps done began ids (s.drive cfg env s.driver.give.1) (steps ++ s.driver.givenSteps ++ (s.driveSteps cfg env s.driver.give.1))
  | cancelled {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (env : PipelineEnv) (call : FlowCallPath) :
      ObservedStep cfg done began ids s steps done began ids (s.drive cfg env (s.driver.cancelled call)) (steps ++ (s.driveSteps cfg env (s.driver.cancelled call)))
  | ended {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (env : PipelineEnv) (call : FlowCallPath) (how : TaskEnd) :
      ObservedStep cfg done began ids s steps done began ids (s.drive cfg env (s.driver.ended call how).1) (steps ++ (s.driveSteps cfg env (s.driver.ended call how).1))
  | closeStuck {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (env : PipelineEnv) (ready : Bool) :
      ObservedStep cfg done began ids s steps done began ids (s.drive cfg env (s.driver.closeStuck ready).1) (steps ++ (s.driveSteps cfg env (s.driver.closeStuck ready).1))
  | attach {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (env : PipelineEnv) :
      ObservedStep cfg done began ids s steps done began ids (s.attach cfg env) (steps ++ (s.driveSteps cfg env s.driver.attach s.made.reverse))
  | endStuck {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (env : PipelineEnv) (ready : Bool) :
      ObservedStep cfg done began ids s steps done began ids (s.drive cfg env (s.driver.endStuck ready)) (steps ++ (s.driveSteps cfg env (s.driver.endStuck ready)))
  | cancelRest {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (env : PipelineEnv) :
      ObservedStep cfg done began ids s steps done began ids (s.drive cfg env s.driver.cancelRest) (steps ++ (s.driveSteps cfg env s.driver.cancelRest))
  | closeRest {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (env : PipelineEnv) :
      ObservedStep cfg done began ids s steps done began ids (s.drive cfg env s.driver.closeRest) (steps ++ (s.driveSteps cfg env s.driver.closeRest))
  | iterate {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (env : PipelineEnv) (call : FlowCallPath) (key : Key) :
      key ∈ s.graph.nodes.map (·.key) → ObservedStep cfg done began ids s steps done began ids (s.drive cfg env (s.driver.iterate call key).1) (steps ++ (s.driveSteps cfg env (s.driver.iterate call key).1))
  | nextRow {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (env : PipelineEnv) (call : FlowCallPath) (id : Nat) :
      ObservedStep cfg done began ids s steps done began ids (s.drive cfg env (s.driver.nextRow call id).1) (steps ++ (s.driveSteps cfg env (s.driver.nextRow call id).1))
  | closeRows {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (env : PipelineEnv) (id : Nat) :
      ObservedStep cfg done began ids s steps done began ids (s.drive cfg env (s.driver.closeRows id)) (steps ++ (s.driveSteps cfg env (s.driver.closeRows id)))
  | arrivals {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (env : PipelineEnv) (call : FlowCallPath) (sources : List ArrivalSource) :
      (∀ source ∈ sources, s.Sourced source) → ObservedStep cfg done began ids s steps done began ids (s.drive cfg env (s.driver.arrivals call (s.recordFor call) (s.marksFor call) sources).1) (steps ++ (s.driveSteps cfg env (s.driver.arrivals call (s.recordFor call) (s.marksFor call) sources).1))
  | addSource {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (env : PipelineEnv) (id : Nat) (source : ArrivalSource) :
      s.Sourced source → ObservedStep cfg done began ids s steps done began ids (s.drive cfg env (s.driver.addSource id source)) (steps ++ (s.driveSteps cfg env (s.driver.addSource id source)))
  | nextArrival {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (env : PipelineEnv) (call : FlowCallPath) (id : Nat) :
      ObservedStep cfg done began ids s steps done began ids (s.drive cfg env (s.driver.nextArrival (s.arrivalsEnv cfg) call id).1) (steps ++ arrivalSteps call (s.driver.nextArrival (s.arrivalsEnv cfg) call id).2 ++ (s.driveSteps cfg env (s.driver.nextArrival (s.arrivalsEnv cfg) call id).1))
  | closeArrivals {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (env : PipelineEnv) (id : Nat) :
      ObservedStep cfg done began ids s steps done began ids (s.drive cfg env (s.driver.closeArrivals id)) (steps ++ (s.driveSteps cfg env (s.driver.closeArrivals id)))
  | started {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (env : PipelineEnv) (key : Key) :
      startedOf s.queue.log key = true → ObservedStep cfg done began ids s steps done began ids (s.drive cfg env (s.driver.started key)) (steps ++ (s.driveSteps cfg env (s.driver.started key)))
  | pass {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (env : PipelineEnv) :
      ObservedStep cfg done began ids s steps done began ids (s.withQueue cfg env (Contraagent.pass cfg.queue (s.queueEnv cfg env) env.now s.queue)) (steps ++ (s.queueSteps cfg env (Contraagent.pass cfg.queue (s.queueEnv cfg env) env.now s.queue)))
  | done {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (env : PipelineEnv) (id : String) (outcome : Outcome) (waitS : Duration) :
      outcome.stop ≠ Stop.duplicateKey → outcome.stop ≠ Stop.skipped → (outcome.ok = true ∨ outcome.stop = Stop.cancelled → cfg.queue.retryOn.contains outcome.stop = false) → (∀ e ∈ s.queue.running, e.task.id = id → s.unbegun cfg e.task.key = true → outcome = { ok := false, stop := Stop.launchFailed }) → (∀ e ∈ s.queue.running, e.task.id = id → e.task.key ∉ s.runSpend.held.map (·.1)) → (∀ e ∈ s.queue.running, e.task.id = id → outcome.stop = Stop.asked → s.StopsAsked cfg e.task.key outcome.question) → ObservedStep cfg done began ids s steps done began ids (s.withQueue cfg env (Contraagent.done cfg.queue (s.queueEnv cfg env) env.now s.queue id outcome waitS)) (steps ++ (s.queueSteps cfg env (Contraagent.done cfg.queue (s.queueEnv cfg env) env.now s.queue id outcome waitS)))
  | giveUp {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (env : PipelineEnv) :
      ObservedStep cfg done began ids s steps done began ids (s.withQueue cfg env (Contraagent.giveUp (s.queueEnv cfg env) s.queue)) (steps ++ (s.queueSteps cfg env (Contraagent.giveUp (s.queueEnv cfg env) s.queue)))
  | take {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (key : Key) (session : String) (point : NoticePoint) :
      s.runs key = true → s.unbegun cfg key = false → ObservedStep cfg done began ids s steps done began ids (s.withNotices cfg key fun log => (Notices.take session point log).1) steps
  | ask {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (key : Key) (session : String) :
      s.runs key = true → s.unbegun cfg key = false → ObservedStep cfg done began ids s steps done began ids (s.withNotices cfg key fun log => (Notices.ask session log).1) steps
  | emit {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (key : Key) (attempt : Nat) (session : String) :
      s.runs key = true → s.unbegun cfg key = false → ObservedStep cfg done began ids s steps done began ids (s.withEmitted cfg key fun log => (Emitted.emit (cfg.maxEmitted key) attempt session log).1) steps
  | poll {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (key : Key) :
      (s.runs key = true ∨ s.goesOn key = true) → s.unbegun cfg key = false → ObservedStep cfg done began ids s steps done began ids (s.poll cfg key) steps
  | reserve {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (key : Key) (need : Option Cost) :
      s.Reserves cfg key need → ObservedStep cfg done began ids s steps done began ids (s.reserve cfg key need) steps
  | settle {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (key : Key) (reported : Option Cost) :
      s.Settles cfg key reported → ObservedStep cfg done began ids s steps done began ids (s.settle cfg key reported) steps
  | personNotice {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (key : Key) (text : String) :
      ObservedStep cfg done began ids s steps done began ids (s.withNotices cfg key fun log => (Notices.send .person text none none log).1) steps
  | notify {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (key : Key) (id : Option String) (text : String) :
      ObservedStep cfg done began ids s steps done began ids (s.notify cfg key id text) (steps ++ [.notify key text id none])
  | question {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (key : Key) (attempt : Nat) (session : String) (same : Nat → Bool) :
      s.runs key = true → s.unbegun cfg key = false → ObservedStep cfg done began ids s steps done began ids (s.withEmitted cfg key fun log => (Emitted.ask (cfg.maxAsks key) attempt session same log).1) steps
  | pollAsk {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (key : Key) (written : Bool) :
      (s.runs key = true ∨ s.goesOn key = true) → s.unbegun cfg key = false → ObservedStep cfg done began ids s steps done began ids (s.pollAsk cfg key written) (steps ++ questionsGiven s.driver (s.pollAsk cfg key written).driver)
  | handAnswer {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (key : Key) (session : String) (life number : Nat) :
      s.runs key = true → s.unbegun cfg key = false → ObservedStep cfg done began ids s steps done began ids (s.withNotices cfg key fun log => (Notices.handAnswer session life number log).1) steps
  | answer {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (key : Key) (number : Nat) (text : String) :
      ObservedStep cfg done began ids s steps done began ids (s.answer cfg key number text) (steps ++ [.notify key text none (some number)])
  | closeAsked {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (env : PipelineEnv) (ready : Bool) (now : Time) (lost : List Key) :
      ObservedStep cfg done began ids s steps done began ids (s.closeAsked cfg env ready now lost) steps
  | iterateAsks {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (env : PipelineEnv) (call : FlowCallPath) (key : Key) :
      key ∈ s.graph.nodes.map (·.key) → ObservedStep cfg done began ids s steps done began ids (s.drive cfg env (s.driver.iterateAsks call key).1) (steps ++ (s.driveSteps cfg env (s.driver.iterateAsks call key).1))
  | nextAsk {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (env : PipelineEnv) (call : FlowCallPath) (id : Nat) :
      ObservedStep cfg done began ids s steps done began ids (s.drive cfg env (s.driver.nextAsk call id).1) (steps ++ (s.driveSteps cfg env (s.driver.nextAsk call id).1))
  | closeAsks {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (env : PipelineEnv) (id : Nat) :
      ObservedStep cfg done began ids s steps done began ids (s.drive cfg env (s.driver.closeAsks id)) (steps ++ (s.driveSteps cfg env (s.driver.closeAsks id)))
  | awaitOutcome {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (env : PipelineEnv) (call : Option FlowCallPath) (i : Nat) (note : FlowNotice) :
      s.notes[i]? = some note → note.key ∈ s.graph.nodes.map (·.key) → ObservedStep cfg done began ids s steps done began ids (s.drive cfg env (s.driver.awaitOutcome call i note.key (s.knownOutcome cfg i).isSome).1) (steps ++ (s.driveSteps cfg env (s.driver.awaitOutcome call i note.key (s.knownOutcome cfg i).isSome).1))
  | readNotices {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (key : Key) :
      ObservedStep cfg done began ids s steps done began ids (s.readNotices cfg key) steps
  | stop {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} :
      ObservedStep cfg done began ids s steps done began ids s.stop steps
  | cancelTask {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (env : PipelineEnv) (key : Key) (reason : String) :
      key ∈ s.graph.nodes.map (·.key) → ObservedStep cfg done began ids s steps done began ids (s.cancelTask cfg env key reason (env.cancelCause key)).1 (steps ++ (s.cancelTaskSteps cfg env key reason (env.cancelCause key)) ++ [.cancel key reason ((s.cancelTask cfg env key reason (env.cancelCause key)).2 == .recorded) ((s.cancelTask cfg env key reason (env.cancelCause key)).1.cancelKept cfg key)])
  | deadline {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (env : PipelineEnv) (call : FlowCallPath) (seconds : Option Duration) (within : Option Time) :
      ObservedStep cfg done began ids s steps done began ids (s.deadline cfg env call seconds within) (steps ++ [.deadline call.id seconds within (s.deadlineMade cfg env call seconds within)] ++ (s.deadlineSteps cfg env call seconds within))
  | clock {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (env : PipelineEnv) :
      ObservedStep cfg done began ids s steps done began ids (s.drive cfg env (s.driver.tick env.now)) (steps ++ (s.driveSteps cfg env (s.driver.tick env.now)))
  | dueRecorded {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (env : PipelineEnv) :
      ObservedStep cfg done began ids s steps done began ids (s.drive cfg env s.driver.dueRecorded) (steps ++ (s.driveSteps cfg env s.driver.dueRecorded))
  | resume {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} {taken : Bool} {now : Time} (env : PipelineEnv) (appending : Option TaskResult) (ended : Option Bool) :
      (∀ r, appending = some r → ∃ e ∈ s.queue.running, r.task = e.task) → s.CutWrites cfg env appending → ObservedStep cfg done began ids s steps ((began, ids, s) :: done) (s.resume cfg env appending taken) [] (s.resume cfg env appending taken) (steps ++ endSteps ended ++ [.resume taken (s.resume cfg env appending taken).unfinished
        (RunStarts.opened (if taken then none else RunStep.lastStarts steps) (if taken then RunStep.lastStarts steps else none)
          now)])
  | checkpoint {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task} {s : PipelineState} {steps : List RunStep} (key : Key) (c : CheckpointCall) :
      (∃ e ∈ s.queue.running, e.task.key = key ∧ e.attempt = c.attempt) → s.unbegun cfg key = false →
      ObservedStep cfg done began ids s steps done began ids s (steps ++ [.checkpoint key c.attempt c.name c.fingerprint
        (Checkpoints.checkpoint (RunStep.checkpointRows key steps) c).answer
        (Checkpoints.checkpoint (RunStep.checkpointRows key steps) c).fromRecord (s.emittedHeld cfg key)])

/-- The points a run reaches from a point, step by step (`ObservedStep`). -/
inductive ObservedFrom (cfg : PipelineConfig) (done₀ : List (PipelineState × List Task × PipelineState))
    (began₀ : PipelineState) (ids₀ : List Task) (s₀ : PipelineState) (steps₀ : List RunStep) :
    List (PipelineState × List Task × PipelineState) → PipelineState → List Task → PipelineState → List RunStep → Prop
  | refl : ObservedFrom cfg done₀ began₀ ids₀ s₀ steps₀ done₀ began₀ ids₀ s₀ steps₀
  | step {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState} {ids : List Task}
      {s : PipelineState} {steps : List RunStep} {done' : List (PipelineState × List Task × PipelineState)}
      {began' : PipelineState} {ids' : List Task} {s' : PipelineState} {steps' : List RunStep} :
      ObservedFrom cfg done₀ began₀ ids₀ s₀ steps₀ done began ids s steps →
      ObservedStep cfg done began ids s steps done' began' ids' s' steps' →
      ObservedFrom cfg done₀ began₀ ids₀ s₀ steps₀ done' began' ids' s' steps'

/-- The points a run reaches with the run steps flow code observed on the way (`steps`), the
invocations before the current one (`done`, the latest first, as `Invocations` holds them), and, as
`Reachable` names them, the state the current invocation began with and the tasks its task calls made:
from the run's start, whose first run step is `start`, every invocation of the run and of each run
that resumes from it in order. -/
def Observed (cfg : PipelineConfig) (done : List (PipelineState × List Task × PipelineState)) (began : PipelineState)
    (ids : List Task) (s : PipelineState) (steps : List RunStep) : Prop :=
  ∃ now, ObservedFrom cfg [] (initial cfg) [] (initial cfg) [.start (RunStarts.opened none none now)] done began ids s
    steps

variable {cfg : PipelineConfig} {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState}
  {ids : List Task} {s : PipelineState} {steps : List RunStep}
  {done' : List (PipelineState × List Task × PipelineState)} {began' : PipelineState} {ids' : List Task}
  {s' : PipelineState} {steps' : List RunStep}
  {done₀ : List (PipelineState × List Task × PipelineState)} {began₀ : PipelineState} {ids₀ : List Task}
  {s₀ : PipelineState} {steps₀ : List RunStep}

/-- Points reached from a point reached from another are reached from that other. -/
theorem ObservedFrom.trans {done₁ : List (PipelineState × List Task × PipelineState)} {began₁ : PipelineState}
    {ids₁ : List Task} {s₁ : PipelineState} {steps₁ : List RunStep}
    (first : ObservedFrom cfg done₀ began₀ ids₀ s₀ steps₀ done₁ began₁ ids₁ s₁ steps₁)
    (second : ObservedFrom cfg done₁ began₁ ids₁ s₁ steps₁ done began ids s steps) :
    ObservedFrom cfg done₀ began₀ ids₀ s₀ steps₀ done began ids s steps := by
  induction second with
  | refl => exact first
  | step _ step ih => exact .step ih step

/-- A step leads from a state the run reaches to one it reaches. -/
theorem ObservedStep.reachable (step : ObservedStep cfg done began ids s steps done' began' ids' s' steps')
    (h : Reachable cfg began ids s) : Reachable cfg began' ids' s' := by
  cases step with
  | called env call decl unit asked after params node p1 p2 => exact .called env call decl unit asked after params node h p1 p2
  | refused env call decl unit asked after params why p1 => exact .refused env call decl unit asked after params why h p1
  | found => exact h
  | createTop env  => exact .createTop env h 
  | create env up p1 => exact .create env up h p1
  | wait env call key p1 => exact .wait env call key h p1
  | give env  => exact .give env h 
  | cancelled env call  => exact .cancelled env call h 
  | ended env call how  => exact .ended env call how h 
  | closeStuck env ready  => exact .closeStuck env ready h 
  | attach env  => exact .attach env h 
  | endStuck env ready  => exact .endStuck env ready h 
  | cancelRest env  => exact .cancelRest env h 
  | closeRest env  => exact .closeRest env h 
  | iterate env call key p1 => exact .iterate env call key h p1
  | nextRow env call id  => exact .nextRow env call id h 
  | closeRows env id  => exact .closeRows env id h 
  | arrivals env call sources p1 => exact .arrivals env call sources h p1
  | addSource env id source p1 => exact .addSource env id source h p1
  | nextArrival env call id  => exact .nextArrival env call id h 
  | closeArrivals env id  => exact .closeArrivals env id h 
  | started env key p1 => exact .started env key h p1
  | pass env  => exact .pass env h 
  | done env id outcome waitS p1 p2 p3 p4 p5 p6 => exact .done env id outcome waitS h p1 p2 p3 p4 p5 p6
  | giveUp env  => exact .giveUp env h 
  | take key session point p1 p2 => exact .take key session point h p1 p2
  | ask key session p1 p2 => exact .ask key session h p1 p2
  | emit key attempt session p1 p2 => exact .emit key attempt session h p1 p2
  | poll key p1 p2 => exact .poll key h p1 p2
  | reserve key need p1 => exact .reserve key need h p1
  | settle key reported p1 => exact .settle key reported h p1
  | personNotice key text  => exact .personNotice key text h 
  | notify key id text  => exact .notify key id text h 
  | question key attempt session same p1 p2 => exact .question key attempt session same h p1 p2
  | pollAsk key written p1 p2 => exact .pollAsk key written h p1 p2
  | handAnswer key session life number p1 p2 => exact .handAnswer key session life number h p1 p2
  | answer key number text  => exact .answer key number text h 
  | closeAsked env ready now lost  => exact .closeAsked env ready now lost h 
  | iterateAsks env call key p1 => exact .iterateAsks env call key h p1
  | nextAsk env call id  => exact .nextAsk env call id h 
  | closeAsks env id  => exact .closeAsks env id h 
  | awaitOutcome env call i note p1 p2 => exact .awaitOutcome env call i note h p1 p2
  | readNotices key  => exact .readNotices key h 
  | stop   => exact .stop  h 
  | cancelTask env key reason p1 => exact .cancelTask env key reason h p1
  | deadline env call seconds inside  => exact .deadline env call seconds inside h 
  | clock env  => exact .clock env h 
  | dueRecorded env  => exact .dueRecorded env h 
  | resume env appending ended p1 p2 => exact .resume env appending h p1 p2
  | checkpoint => exact h

theorem ObservedFrom.reachable (h : ObservedFrom cfg done₀ began₀ ids₀ s₀ steps₀ done began ids s steps)
    (base : Reachable cfg began₀ ids₀ s₀) : Reachable cfg began ids s := by
  induction h with
  | refl => exact base
  | step _ step ih => exact step.reachable ih

/-- A state observed with some steps is one the run reaches. -/
theorem Observed.reachable (h : Observed cfg done began ids s steps) : Reachable cfg began ids s :=
  let ⟨_, h⟩ := h
  ObservedFrom.reachable h .start

/-- Every state the run reaches is observed, with the invocations before it and the run steps made on
the way. -/
theorem Reachable.observed (h : Reachable cfg began ids s) : ∃ done steps, Observed cfg done began ids s steps := by
  induction h with
  | start => exact ⟨_, _, 0, .refl⟩
  | called env call decl unit asked after params node _ p1 p2 ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.called env call decl unit asked after params node p1 p2)⟩
  | refused env call decl unit asked after params why _ p1 ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.refused env call decl unit asked after params why p1)⟩
  | createTop env _  ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.createTop env )⟩
  | create env up _ p1 ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.create env up p1)⟩
  | wait env call key _ p1 ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.wait env call key p1)⟩
  | give env _  ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.give env )⟩
  | cancelled env call _  ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.cancelled env call )⟩
  | ended env call how _  ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.ended env call how )⟩
  | closeStuck env ready _  ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.closeStuck env ready )⟩
  | attach env _  ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.attach env )⟩
  | endStuck env ready _  ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.endStuck env ready )⟩
  | cancelRest env _  ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.cancelRest env )⟩
  | closeRest env _  ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.closeRest env )⟩
  | iterate env call key _ p1 ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.iterate env call key p1)⟩
  | nextRow env call id _  ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.nextRow env call id )⟩
  | closeRows env id _  ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.closeRows env id )⟩
  | arrivals env call sources _ p1 ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.arrivals env call sources p1)⟩
  | addSource env id source _ p1 ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.addSource env id source p1)⟩
  | nextArrival env call id _  ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.nextArrival env call id )⟩
  | closeArrivals env id _  ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.closeArrivals env id )⟩
  | started env key _ p1 ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.started env key p1)⟩
  | pass env _  ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.pass env )⟩
  | done env id outcome waitS _ p1 p2 p3 p4 p5 p6 ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.done env id outcome waitS p1 p2 p3 p4 p5 p6)⟩
  | giveUp env _  ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.giveUp env )⟩
  | take key session point _ p1 p2 ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.take key session point p1 p2)⟩
  | ask key session _ p1 p2 ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.ask key session p1 p2)⟩
  | emit key attempt session _ p1 p2 ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.emit key attempt session p1 p2)⟩
  | poll key _ p1 p2 ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.poll key p1 p2)⟩
  | reserve key need _ p1 ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.reserve key need p1)⟩
  | settle key reported _ p1 ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.settle key reported p1)⟩
  | personNotice key text _  ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.personNotice key text )⟩
  | notify key id text _  ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.notify key id text )⟩
  | question key attempt session same _ p1 p2 ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.question key attempt session same p1 p2)⟩
  | pollAsk key written _ p1 p2 ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.pollAsk key written p1 p2)⟩
  | handAnswer key session life number _ p1 p2 ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.handAnswer key session life number p1 p2)⟩
  | answer key number text _  ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.answer key number text )⟩
  | closeAsked env ready now lost _  ih =>
    obtain ⟨_, _, first, o⟩ := ih
    exact ⟨_, _, first, o.step (.closeAsked env ready now lost )⟩
  | iterateAsks env call key _ p1 ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.iterateAsks env call key p1)⟩
  | nextAsk env call id _  ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.nextAsk env call id )⟩
  | closeAsks env id _  ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.closeAsks env id )⟩
  | awaitOutcome env call i note _ p1 p2 ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.awaitOutcome env call i note p1 p2)⟩
  | readNotices key _  ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.readNotices key )⟩
  | stop  _  ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.stop  )⟩
  | cancelTask env key reason _ p1 ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.cancelTask env key reason p1)⟩
  | deadline env call seconds inside _  ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.deadline env call seconds inside )⟩
  | clock env _  ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.clock env )⟩
  | dueRecorded env _  ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.dueRecorded env )⟩
  | resume env appending _ p1 p2 ih =>
    obtain ⟨_, _, now, o⟩ := ih
    exact ⟨_, _, now, o.step (.resume (now := 0) env appending none p1 p2)⟩

/-- A step after the invocations of a run leads to a point after the invocations of the run. -/
theorem ObservedStep.invocations (step : ObservedStep cfg done began ids s steps done' began' ids' s' steps')
    (inv : Invocations cfg done began) (h : Reachable cfg began ids s) : Invocations cfg done' began' := by
  cases step with
  | resume env appending _ running cut => exact .resumed env appending inv h running cut
  | _ => exact inv

theorem ObservedFrom.invocations (h : ObservedFrom cfg done₀ began₀ ids₀ s₀ steps₀ done began ids s steps)
    (inv : Invocations cfg done₀ began₀) (base : Reachable cfg began₀ ids₀ s₀) : Invocations cfg done began := by
  induction h with
  | refl => exact inv
  | step o step ih => exact step.invocations ih (o.reachable base)

/-- The invocations an observed state comes after are those of the run. -/
theorem Observed.invocations (h : Observed cfg done began ids s steps) : Invocations cfg done began :=
  let ⟨_, h⟩ := h
  ObservedFrom.invocations h .first .start

/-- The state an invocation that comes after another began with is one a resume made of the state the
other reached. -/
theorem ObservedStep.began_resumed (step : ObservedStep cfg done began ids s steps done' began' ids' s' steps')
    (ih : ∀ b i e rest, done = (b, i, e) :: rest → ∃ env appending taken, began = e.resume cfg env appending taken) :
    ∀ b i e rest, done' = (b, i, e) :: rest → ∃ env appending taken, began' = e.resume cfg env appending taken := by
  cases step with
  | @resume taken _ env appending _ _ _ =>
    intro _ _ _ _ same
    cases same
    exact ⟨env, appending, taken, rfl⟩
  | _ => exact ih

theorem Observed.began_resumed (h : Observed cfg done began ids s steps) :
    ∀ b i e rest, done = (b, i, e) :: rest → ∃ env appending taken, began = e.resume cfg env appending taken := by
  obtain ⟨_, h⟩ := h
  induction h with
  | refl => intro _ _ _ _ none; cases none
  | step _ step ih => exact step.began_resumed ih

/-- The ids `uuid4` made in each invocation do not collide at a point when they do not at a later one. -/
theorem ObservedStep.apart (step : ObservedStep cfg done began ids s steps done' began' ids' s' steps')
    (later : IdsApart ids' ∧ ∀ inv ∈ done', IdsApart inv.2.1) : IdsApart ids ∧ ∀ inv ∈ done, IdsApart inv.2.1 := by
  cases step with
  | called =>
    obtain ⟨now, rest⟩ := later
    exact ⟨(List.nodup_cons.1 (by simpa [IdsApart] using now)).2, rest⟩
  | resume =>
    obtain ⟨_, rest⟩ := later
    exact ⟨rest _ List.mem_cons_self, fun inv mem => rest inv (List.mem_cons_of_mem _ mem)⟩
  | _ => exact later

theorem ObservedFrom.apart (h : ObservedFrom cfg done₀ began₀ ids₀ s₀ steps₀ done began ids s steps)
    (later : IdsApart ids ∧ ∀ inv ∈ done, IdsApart inv.2.1) : IdsApart ids₀ ∧ ∀ inv ∈ done₀, IdsApart inv.2.1 := by
  induction h with
  | refl => exact later
  | step _ step ih => exact ih (step.apart later)

/-- The run steps of a point are the first of those of every point reached from it. -/
theorem ObservedStep.prefix (step : ObservedStep cfg done began ids s steps done' began' ids' s' steps') :
    steps <+: steps' := by
  cases step <;> first | exact List.prefix_refl _ | exact List.prefix_append _ _ | exact ⟨_, (List.append_assoc _ _ _).symm⟩

theorem ObservedFrom.prefix (h : ObservedFrom cfg done₀ began₀ ids₀ s₀ steps₀ done began ids s steps) :
    steps₀ <+: steps := by
  induction h with
  | refl => exact List.prefix_refl _
  | step _ step ih => exact ih.trans step.prefix

/-- A step keeps the invocations before the current one, or is a resume, which adds the one that ended. -/
theorem ObservedStep.done_cases (step : ObservedStep cfg done began ids s steps done' began' ids' s' steps') :
    done' = done ∨ done' = (began, ids, s) :: done := by
  cases step with
  | resume => exact .inr rfl
  | _ => exact .inl rfl

theorem ObservedFrom.done_suffix (h : ObservedFrom cfg done₀ began₀ ids₀ s₀ steps₀ done began ids s steps) :
    done₀ <:+ done := by
  induction h with
  | refl => exact List.suffix_refl _
  | step _ step ih =>
    rcases step.done_cases with same | more
    · rw [same]; exact ih
    · rw [more]; exact ih.trans (List.suffix_cons _ _)

/-- Within one invocation, a point's state began with the state the invocation began with: a step
that keeps the invocations before keeps that state, and the tasks the task calls made grow. -/
theorem ObservedStep.within (step : ObservedStep cfg done began ids s steps done' began' ids' s' steps')
    (same : done' = done) : began' = began := by
  cases step with
  | resume => exact absurd same (by simp)
  | _ => rfl

/-! ### What a step within an invocation appends -/

theorem givenSteps_result {d : FlowDriverState} {key : Key} {result : FlowResult}
    (given : RunStep.give key none none (some result) ∈ d.givenSteps) : result ∈ d.resultsOf key := by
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

/-- What the deadline of a time box is, by the `deadline` step that made it: the run's box (no seconds)
has the run's deadline (`PipelineConfig.runDeadline`); a box flow code enters with seconds has a
deadline no later than the deadline of the box it is in (`within`). -/
def BoxDeadline (cfg : PipelineConfig) : Option Duration → Option Time → Time → Prop
  | none, _, time => cfg.runDeadline = some time
  | some _, within, time => ∀ bound, within = some bound → time ≤ bound

/-- What a step from `s` appends, the queue's log then `log`: no start of an invocation, a start of an
attempt only of one the log tells of, a result given only of one the driver of `s` holds, and a
time box only with the deadline `BoxDeadline` says. -/
def Appended (cfg : PipelineConfig) (s : PipelineState) (log : List QueueEvent) (step : RunStep) : Prop :=
  step.begins = false ∧ (∀ key attempt, step = .started key attempt → StartLogged log key attempt)
    ∧ (∀ key r, step = .give key none none (some r) → r ∈ s.driver.resultsOf key)
    ∧ ∀ call seconds within time, step = .deadline call seconds within (some time) → BoxDeadline cfg seconds within time

theorem own_only {cfg : PipelineConfig} {s : PipelineState} {own : List RunStep} {log : List QueueEvent}
    (plain : ∀ step ∈ own, step.own)
    (given : ∀ key r, RunStep.give key none none (some r) ∈ own → r ∈ s.driver.resultsOf key)
    (made : ∀ call seconds within time, RunStep.deadline call seconds within (some time) ∈ own → BoxDeadline cfg seconds within time) :
    ∀ step ∈ own, Appended cfg s log step :=
  fun step mem => ⟨(plain step mem).1, fun key attempt is => absurd is ((plain step mem).2 key attempt),
    fun key r is => given key r (is ▸ mem), fun call seconds within time is => made call seconds within time (is ▸ mem)⟩

theorem appendedQ {cfg : PipelineConfig} {s : PipelineState} {queued : List RunStep} {log : List QueueEvent}
    (fromQueue : ∀ step ∈ queued, step.ofQueue)
    (started : ∀ key attempt, RunStep.started key attempt ∈ queued → StartLogged log key attempt) :
    ∀ step ∈ queued, Appended cfg s log step := by
  intro step mem
  refine ⟨(fromQueue step mem).begins, fun key attempt is => started key attempt (is ▸ mem), fun key r is => ?_,
    fun call seconds within time is => ?_⟩
  · rcases fromQueue step mem with ⟨_, _, no⟩ | ⟨_, _, _, _, no⟩ | ⟨_, _, no⟩ <;> rw [is] at no <;> cases no
  · rcases fromQueue step mem with ⟨_, _, no⟩ | ⟨_, _, _, _, no⟩ | ⟨_, _, no⟩ <;> rw [is] at no <;> cases no

theorem appended {cfg : PipelineConfig} {s : PipelineState} {own queued : List RunStep} {log : List QueueEvent}
    (plain : ∀ step ∈ own, step.own)
    (given : ∀ key r, RunStep.give key none none (some r) ∈ own → r ∈ s.driver.resultsOf key)
    (made : ∀ call seconds within time, RunStep.deadline call seconds within (some time) ∈ own → BoxDeadline cfg seconds within time)
    (fromQueue : ∀ step ∈ queued, step.ofQueue)
    (started : ∀ key attempt, RunStep.started key attempt ∈ queued → StartLogged log key attempt) :
    ∀ step ∈ own ++ queued, Appended cfg s log step :=
  fun step mem => (List.mem_append.1 mem).elim (own_only plain given made step) (appendedQ fromQueue started step)

theorem appendedFirst {cfg : PipelineConfig} {s : PipelineState} {own queued : List RunStep} {log : List QueueEvent}
    (plain : ∀ step ∈ own, step.own)
    (given : ∀ key r, RunStep.give key none none (some r) ∈ own → r ∈ s.driver.resultsOf key)
    (made : ∀ call seconds within time, RunStep.deadline call seconds within (some time) ∈ own → BoxDeadline cfg seconds within time)
    (fromQueue : ∀ step ∈ queued, step.ofQueue)
    (started : ∀ key attempt, RunStep.started key attempt ∈ queued → StartLogged log key attempt) :
    ∀ step ∈ queued ++ own, Appended cfg s log step :=
  fun step mem => (List.mem_append.1 mem).elim (appendedQ fromQueue started step) (own_only plain given made step)

theorem capped_le (within : Option Time) (time : Time) : ∀ bound, within = some bound → capped within time ≤ bound := by
  intro bound is
  subst is
  exact Int.min_le_right _ _

/-- The run's box is made at the run's deadline, or not at all; a box entered with seconds is made no
later than the box it is in. -/
theorem deadlineMade_box (s : PipelineState) (cfg : PipelineConfig) (env : PipelineEnv) (call : FlowCallPath)
    {seconds : Option Duration} {within : Option Time} {time : Time}
    (made : s.deadlineMade cfg env call seconds within = some time) : BoxDeadline cfg seconds within time := by
  unfold deadlineMade at made
  split at made
  · cases made
  · cases seconds with
    | none => exact made
    | some seconds =>
      dsimp only at made
      split at made
      · cases made; exact capped_le _ _
      · split at made
        · cases made
        · cases made; exact capped_le _ _

/-- A step within an invocation: the queue's log grows, and the run steps it appends begin no
invocation, each start of an attempt among them is one the queue's log tells of, and each result
given one the driver held (`Appended`). -/
theorem ObservedStep.within_steps (step : ObservedStep cfg done began ids s steps done' began' ids' s' steps')
    (same : done' = done) :
    s.queue.log <:+ s'.queue.log ∧ ∃ more, steps' = steps ++ more ∧ ∀ st ∈ more, Appended cfg s s'.queue.log st := by
  cases step with
  | createTop => exact ⟨drive_log cfg _ _ _ _, _, rfl, appendedQ (driveSteps_ofQueue _ _ _ _ _) fun _ _ m => driveSteps_started _ _ _ _ _ m⟩
  | create => exact ⟨drive_log cfg _ _ _ _, _, rfl, appendedQ (driveSteps_ofQueue _ _ _ _ _) fun _ _ m => driveSteps_started _ _ _ _ _ m⟩
  | wait => exact ⟨drive_log cfg _ _ _ _, _, rfl, appendedQ (driveSteps_ofQueue _ _ _ _ _) fun _ _ m => driveSteps_started _ _ _ _ _ m⟩
  | cancelled => exact ⟨drive_log cfg _ _ _ _, _, rfl, appendedQ (driveSteps_ofQueue _ _ _ _ _) fun _ _ m => driveSteps_started _ _ _ _ _ m⟩
  | ended => exact ⟨drive_log cfg _ _ _ _, _, rfl, appendedQ (driveSteps_ofQueue _ _ _ _ _) fun _ _ m => driveSteps_started _ _ _ _ _ m⟩
  | closeStuck => exact ⟨drive_log cfg _ _ _ _, _, rfl, appendedQ (driveSteps_ofQueue _ _ _ _ _) fun _ _ m => driveSteps_started _ _ _ _ _ m⟩
  | endStuck => exact ⟨drive_log cfg _ _ _ _, _, rfl, appendedQ (driveSteps_ofQueue _ _ _ _ _) fun _ _ m => driveSteps_started _ _ _ _ _ m⟩
  | cancelRest => exact ⟨drive_log cfg _ _ _ _, _, rfl, appendedQ (driveSteps_ofQueue _ _ _ _ _) fun _ _ m => driveSteps_started _ _ _ _ _ m⟩
  | closeRest => exact ⟨drive_log cfg _ _ _ _, _, rfl, appendedQ (driveSteps_ofQueue _ _ _ _ _) fun _ _ m => driveSteps_started _ _ _ _ _ m⟩
  | iterate => exact ⟨drive_log cfg _ _ _ _, _, rfl, appendedQ (driveSteps_ofQueue _ _ _ _ _) fun _ _ m => driveSteps_started _ _ _ _ _ m⟩
  | nextRow => exact ⟨drive_log cfg _ _ _ _, _, rfl, appendedQ (driveSteps_ofQueue _ _ _ _ _) fun _ _ m => driveSteps_started _ _ _ _ _ m⟩
  | closeRows => exact ⟨drive_log cfg _ _ _ _, _, rfl, appendedQ (driveSteps_ofQueue _ _ _ _ _) fun _ _ m => driveSteps_started _ _ _ _ _ m⟩
  | arrivals => exact ⟨drive_log cfg _ _ _ _, _, rfl, appendedQ (driveSteps_ofQueue _ _ _ _ _) fun _ _ m => driveSteps_started _ _ _ _ _ m⟩
  | addSource => exact ⟨drive_log cfg _ _ _ _, _, rfl, appendedQ (driveSteps_ofQueue _ _ _ _ _) fun _ _ m => driveSteps_started _ _ _ _ _ m⟩
  | closeArrivals => exact ⟨drive_log cfg _ _ _ _, _, rfl, appendedQ (driveSteps_ofQueue _ _ _ _ _) fun _ _ m => driveSteps_started _ _ _ _ _ m⟩
  | started => exact ⟨drive_log cfg _ _ _ _, _, rfl, appendedQ (driveSteps_ofQueue _ _ _ _ _) fun _ _ m => driveSteps_started _ _ _ _ _ m⟩
  | iterateAsks => exact ⟨drive_log cfg _ _ _ _, _, rfl, appendedQ (driveSteps_ofQueue _ _ _ _ _) fun _ _ m => driveSteps_started _ _ _ _ _ m⟩
  | nextAsk => exact ⟨drive_log cfg _ _ _ _, _, rfl, appendedQ (driveSteps_ofQueue _ _ _ _ _) fun _ _ m => driveSteps_started _ _ _ _ _ m⟩
  | closeAsks => exact ⟨drive_log cfg _ _ _ _, _, rfl, appendedQ (driveSteps_ofQueue _ _ _ _ _) fun _ _ m => driveSteps_started _ _ _ _ _ m⟩
  | awaitOutcome => exact ⟨drive_log cfg _ _ _ _, _, rfl, appendedQ (driveSteps_ofQueue _ _ _ _ _) fun _ _ m => driveSteps_started _ _ _ _ _ m⟩
  | clock => exact ⟨drive_log cfg _ _ _ _, _, rfl, appendedQ (driveSteps_ofQueue _ _ _ _ _) fun _ _ m => driveSteps_started _ _ _ _ _ m⟩
  | dueRecorded => exact ⟨drive_log cfg _ _ _ _, _, rfl, appendedQ (driveSteps_ofQueue _ _ _ _ _) fun _ _ m => driveSteps_started _ _ _ _ _ m⟩
  | attach => exact ⟨drive_log cfg _ _ _ _, _, rfl, appendedQ (driveSteps_ofQueue _ _ _ _ _) fun _ _ m => driveSteps_started _ _ _ _ _ m⟩
  | give => exact ⟨drive_log cfg _ _ _ _, _, List.append_assoc _ _ _, appended (givenSteps_plain _) (fun _ _ m => givenSteps_result m) (fun _ _ _ _ m => by unfold FlowDriverState.givenSteps at m; repeat (first | (split at m) | simp at m)) (driveSteps_ofQueue _ _ _ _ _) fun _ _ m => driveSteps_started _ _ _ _ _ m⟩
  | nextArrival => exact ⟨drive_log cfg _ _ _ _, _, List.append_assoc _ _ _, appended (arrivalSteps_plain _ _) (fun _ _ m => by unfold arrivalSteps at m; split at m <;> simp at m) (fun _ _ _ _ m => by unfold arrivalSteps at m; split at m <;> simp at m) (driveSteps_ofQueue _ _ _ _ _) fun _ _ m => driveSteps_started _ _ _ _ _ m⟩
  | called env call decl unit asked after params node made _ => exact ⟨by rw [taskCall_called made]; exact drive_log cfg env { s with graph := (s.graphCall call decl unit asked after params).1, made := env.task :: s.made } _ _, _, List.append_assoc _ _ _, appended (single_plain rfl fun _ _ no => by cases no) (fun _ _ m => by simp at m) (fun _ _ _ _ m => by simp at m) (taskCallSteps_ofQueue _ _ _ _ _ _ _ _ _) fun _ _ m => taskCallSteps_started _ _ _ _ _ _ _ _ _ m⟩
  | refused env call decl unit asked after params why refused => exact ⟨by rw [taskCall_refused refused]; exact List.suffix_refl _, _, List.append_assoc _ _ _, appended (single_plain rfl fun _ _ no => by cases no) (fun _ _ m => by simp at m) (fun _ _ _ _ m => by simp at m) (taskCallSteps_ofQueue _ _ _ _ _ _ _ _ _) fun _ _ m => taskCallSteps_started _ _ _ _ _ _ _ _ _ m⟩
  | pass => exact ⟨by rw [withQueue_log]; exact pass_suffix _ _ _ _, _, rfl, appendedQ (queueSteps_ofQueue _ _ _ _) fun _ _ m => queueSteps_started _ _ _ _ m⟩
  | done => exact ⟨by rw [withQueue_log]; exact done_suffix _ _ _ _ _ _ _, _, rfl, appendedQ (queueSteps_ofQueue _ _ _ _) fun _ _ m => queueSteps_started _ _ _ _ m⟩
  | giveUp => exact ⟨by rw [withQueue_log]; exact giveUp_suffix _ _, _, rfl, appendedQ (queueSteps_ofQueue _ _ _ _) fun _ _ m => queueSteps_started _ _ _ _ m⟩
  | take => exact ⟨List.suffix_refl _, [], (List.append_nil _).symm, fun _ no => by cases no⟩
  | ask => exact ⟨List.suffix_refl _, [], (List.append_nil _).symm, fun _ no => by cases no⟩
  | emit => exact ⟨List.suffix_refl _, [], (List.append_nil _).symm, fun _ no => by cases no⟩
  | reserve => exact ⟨List.suffix_refl _, [], (List.append_nil _).symm, fun _ no => by cases no⟩
  | settle => exact ⟨List.suffix_refl _, [], (List.append_nil _).symm, fun _ no => by cases no⟩
  | personNotice => exact ⟨List.suffix_refl _, [], (List.append_nil _).symm, fun _ no => by cases no⟩
  | question => exact ⟨List.suffix_refl _, [], (List.append_nil _).symm, fun _ no => by cases no⟩
  | handAnswer => exact ⟨List.suffix_refl _, [], (List.append_nil _).symm, fun _ no => by cases no⟩
  | readNotices => exact ⟨List.suffix_refl _, [], (List.append_nil _).symm, fun _ no => by cases no⟩
  | stop => exact ⟨List.suffix_refl _, [], (List.append_nil _).symm, fun _ no => by cases no⟩
  | poll key _ _ => exact ⟨by unfold PipelineState.poll; split <;> (try split) <;> exact List.suffix_refl _, [], (List.append_nil _).symm, fun _ no => by cases no⟩
  | closeAsked env ready now lost => exact ⟨by rw [(closeAsked_step cfg s env ready now lost).shape]; exact List.suffix_refl _, [], (List.append_nil _).symm, fun _ no => by cases no⟩
  | notify key id text => exact ⟨by rcases notify_cases cfg s key id text with is | is <;> rw [is] <;> exact List.suffix_refl _, _, rfl, own_only (single_plain rfl fun _ _ no => by cases no) (fun _ _ m => by simp at m) fun _ _ _ _ m => by simp at m⟩
  | answer key number text => exact ⟨by rw [(answer_step cfg s key number text).shape]; exact List.suffix_refl _, _, rfl, own_only (single_plain rfl fun _ _ no => by cases no) (fun _ _ m => by simp at m) fun _ _ _ _ m => by simp at m⟩
  | pollAsk key written _ _ => exact ⟨by rw [(pollAsk_step cfg s key written).shape]; exact List.suffix_refl _, _, rfl, appendedQ (questionsGiven_ofQueue _ _) fun _ _ m => by obtain ⟨_, _, no⟩ := questionsGiven_give _ _ _ m; cases no⟩
  | cancelTask env key reason _ => exact ⟨cancelTask_suffix cfg env s key reason, _, List.append_assoc _ _ _, appendedFirst (single_plain rfl fun _ _ no => by cases no) (fun _ _ m => by simp at m) (fun _ _ _ _ m => by simp at m) (cancelTaskSteps_ofQueue _ _ _ _ _ _) fun _ _ m => cancelTaskSteps_started _ _ _ _ _ _ m⟩
  | deadline env call seconds inside => exact ⟨by rcases deadline_cases cfg env s call seconds inside with eq | ⟨time, fresh, eq⟩ <;> rw [eq] <;> first | exact List.suffix_refl _ | exact drive_log cfg _ _ _ _, _, List.append_assoc _ _ _, appended (single_plain rfl fun _ _ no => by cases no) (fun _ _ m => by simp at m) (fun _ _ _ _ m => by simp only [List.mem_singleton, RunStep.deadline.injEq] at m; obtain ⟨_, rfl, rfl, made⟩ := m; exact deadlineMade_box s cfg env call made.symm) (deadlineSteps_ofQueue _ _ _ _ _ _) fun _ _ m => deadlineSteps_started _ _ _ _ _ _ m⟩
  | found => exact ⟨List.suffix_refl _, _, rfl, own_only (single_plain rfl fun _ _ no => by cases no) (fun _ _ m => by simp at m) fun _ _ _ _ m => by simp at m⟩
  | checkpoint => exact ⟨List.suffix_refl _, _, rfl, own_only (single_plain rfl fun _ _ no => by cases no) (fun _ _ m => by simp at m) fun _ _ _ _ m => by simp at m⟩
  | resume => exact absurd same (by simp)

/-- A resume leaves no run step of the current invocation: its own begins it. -/
theorem ObservedStep.current_resumed (step : ObservedStep cfg done began ids s steps done' began' ids' s' steps')
    (other : done' ≠ done) : RunStep.current steps' = [] := by
  cases step with
  | resume => exact RunStep.current_begins _ _ rfl
  | _ => exact absurd rfl other

/-- At every point of a run, each start of an attempt among the run steps of the current invocation is
one the queue's log tells of. -/
theorem Observed.started_logged (h : Observed cfg done began ids s steps) :
    ∀ key attempt, RunStep.started key attempt ∈ RunStep.current steps → StartLogged s.queue.log key attempt := by
  obtain ⟨_, h⟩ := h
  induction h with
  | refl => intro _ _ mem; simp [RunStep.current, RunStep.begins] at mem
  | @step done began ids s steps done' began' ids' s' steps' _ step ih =>
    by_cases same : done' = done
    · obtain ⟨grew, more, is, fresh⟩ := step.within_steps same
      intro key attempt mem
      rw [is, RunStep.current_append _ _ fun st m => (fresh st m).1] at mem
      rcases List.mem_append.1 mem with old | new
      · exact (ih key attempt old).mono grew
      · exact (fresh _ new).2.1 key attempt rfl
    · intro _ _ mem
      rw [step.current_resumed same] at mem
      cases mem

/-- Flow code is given a result only at a point where the driver holds it: each `give` of a result
was made at an earlier point, from which the run reached this one, whose driver keeps or gave it; when
the `give` is one of the current invocation, so is that point. -/
theorem Observed.given_held (h : Observed cfg done began ids s steps) :
    ∀ key result, RunStep.give key none none (some result) ∈ steps →
      ∃ done' began' ids' s' steps', Observed cfg done' began' ids' s' steps'
        ∧ ObservedFrom cfg done' began' ids' s' steps' done began ids s steps ∧ steps' <+: steps
        ∧ result ∈ s'.driver.resultsOf key
        ∧ (RunStep.give key none none (some result) ∈ RunStep.current steps → done' = done) := by
  obtain ⟨_, h⟩ := h
  induction h with
  | refl => intro _ _ mem; simp at mem
  | @step done began ids s steps done' began' ids' s' steps' o step ih =>
    intro key result mem
    by_cases same : done' = done
    · obtain ⟨_, more, is, fresh⟩ := step.within_steps same
      by_cases new : RunStep.give key none none (some result) ∈ more
      · exact ⟨done, began, ids, s, steps, ⟨_, o⟩, .step .refl step, step.prefix, (fresh _ new).2.2.1 key result rfl,
          fun _ => same.symm⟩
      · have old : RunStep.give key none none (some result) ∈ steps := by
          rw [is] at mem; exact (List.mem_append.1 mem).resolve_right new
        obtain ⟨d, b, i, t, st, o', from_, pre, held, current⟩ := ih key result old
        refine ⟨d, b, i, t, st, o', from_.step step, pre.trans step.prefix, held, fun now => ?_⟩
        rw [is, RunStep.current_append _ _ fun st m => (fresh st m).1] at now
        exact (current ((List.mem_append.1 now).resolve_right new)).trans same.symm
    · rcases ih key result (by
          cases step with
          | resume =>
            simp only [List.mem_append] at mem
            rcases mem with (old | ended) | resumed
            · exact old
            · unfold endSteps at ended; split at ended <;> simp at ended
            · simp at resumed
          | _ => exact absurd rfl same) with ⟨d, b, i, t, st, o', from_, pre, held, _⟩
      exact ⟨d, b, i, t, st, o', from_.step step, pre.trans step.prefix, held, fun now => by
        rw [step.current_resumed same] at now; cases now⟩

/-- A step within an invocation only appends to the cancels log's rows in force (`Reachable.cancels_grow`). -/
theorem ObservedStep.cancels_grow (step : ObservedStep cfg done began ids s steps done' began' ids' s' steps')
    (same : done' = done) (h : Reachable cfg began ids s) : s.cancelsOf cfg <+: s'.cancelsOf cfg := by
  cases step with
  | called env call decl unit asked after params node made _ =>
    rw [taskCall_called made]
    exact drive_grows (s := { s with graph := (s.graphCall call decl unit asked after params).1, made := env.task :: s.made }) env
      (h.cancelsOk.same rfl) _ _
  | refused env call decl unit asked after params why refused => rw [taskCall_refused refused]; exact grown_same (List.prefix_refl _) rfl
  | pass => exact grown_same (List.prefix_refl _) (withQueue_cancels cfg _ _ _)
  | done => exact grown_same (List.prefix_refl _) (withQueue_cancels cfg _ _ _)
  | giveUp => exact grown_same (List.prefix_refl _) (withQueue_cancels cfg _ _ _)
  | take => exact List.prefix_refl _
  | ask => exact List.prefix_refl _
  | emit => exact List.prefix_refl _
  | poll key => exact grown_same (List.prefix_refl _) (poll_cancels s key)
  | reserve => exact List.prefix_refl _
  | settle => exact List.prefix_refl _
  | stop => exact List.prefix_refl _
  | personNotice => exact List.prefix_refl _
  | notify key id text => exact grown_same (List.prefix_refl _) (notify_cancels cfg s key id text)
  | question => exact List.prefix_refl _
  | pollAsk key written => exact grown_same (List.prefix_refl _) (by rw [(pollAsk_step cfg s key written).shape])
  | handAnswer => exact List.prefix_refl _
  | answer key number text => exact grown_same (List.prefix_refl _) (by rw [(answer_step cfg s key number text).shape])
  | closeAsked env ready now lost =>
    exact grown_same (List.prefix_refl _) (by rw [(closeAsked_step cfg s env ready now lost).shape])
  | readNotices => exact grown_same (List.prefix_refl _) rfl
  | cancelTask env key reason _ => exact cancelTask_grows env h.cancelsOk key reason
  | deadline env call seconds inside =>
    rcases deadline_cases cfg env s call seconds inside with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact List.prefix_refl _
    · exact drive_grows _ h.cancelsOk _ _
  | found => exact List.prefix_refl _
  | checkpoint => exact List.prefix_refl _
  | resume => exact absurd same (by simp)
  | _ => exact drive_grows _ h.cancelsOk _ _

/-- A run step that the run makes as it handles the queue's events is no `cancel`. -/
theorem RunStep.not_cancel_of_ofQueue {step : RunStep} (h : step.ofQueue) (key : Key) (reason : String)
    (recorded kept : Bool) : step ≠ .cancel key reason recorded kept := by
  rcases h with ⟨_, _, rfl⟩ | ⟨_, _, _, _, rfl⟩ | ⟨_, _, rfl⟩ <;> intro no <;> cases no

/-- The `cancel` run steps a step within an invocation makes are flow code's cancel's (`cancelTask`):
whether the cancel is kept is what the state the step reaches holds of the key (`cancelKept`), and a
cancel that holds has its row in force there. -/
theorem ObservedStep.cancels_made (step : ObservedStep cfg done began ids s steps done' began' ids' s' steps')
    (same : done' = done) (h : Reachable cfg began ids s) :
    ∃ more, steps' = steps ++ more ∧ ∀ key reason recorded kept, RunStep.cancel key reason recorded kept ∈ more →
      kept = s'.cancelKept cfg key ∧ (recorded = true → (s'.cancelOf cfg key).isSome = true) := by
  cases step with
  | cancelTask env key reason _ =>
    refine ⟨_, List.append_assoc _ _ _, fun k r recorded kept mem => ?_⟩
    rcases List.mem_append.1 mem with queued | own
    · exact absurd rfl (RunStep.not_cancel_of_ofQueue (cancelTaskSteps_ofQueue _ _ _ _ _ _ _ queued) k r recorded kept)
    · simp only [List.mem_singleton, RunStep.cancel.injEq] at own
      obtain ⟨rfl, rfl, rfl, rfl⟩ := own
      exact ⟨rfl, fun recorded => cancelTask_recorded cfg env s _ _ h.cancelsOk (beq_iff_eq.mp recorded)⟩
  | resume => exact absurd same (by simp)
  | _ =>
    first
    | exact ⟨[], (List.append_nil _).symm, fun _ _ _ _ no => by cases no⟩
    | exact ⟨_, rfl, fun k r recorded kept mem => absurd rfl (RunStep.not_cancel_of_ofQueue (driveSteps_ofQueue _ _ _ _ _ _ mem) k r recorded kept)⟩
    | exact ⟨_, rfl, fun k r recorded kept mem => absurd rfl (RunStep.not_cancel_of_ofQueue (queueSteps_ofQueue _ _ _ _ _ mem) k r recorded kept)⟩
    | exact ⟨_, rfl, fun k r recorded kept mem => absurd rfl (RunStep.not_cancel_of_ofQueue (questionsGiven_ofQueue _ _ _ mem) k r recorded kept)⟩
    | exact ⟨_, rfl, fun _ _ _ _ mem => by simp at mem⟩
    | refine ⟨_, List.append_assoc _ _ _, fun k r recorded kept mem => ?_⟩
      rcases List.mem_append.1 mem with own | queued
      · first
        | simp at own
        | (unfold FlowDriverState.givenSteps at own; repeat (first | (split at own) | simp at own))
        | (unfold arrivalSteps at own; split at own <;> simp at own)
      · first
        | exact absurd rfl (RunStep.not_cancel_of_ofQueue (driveSteps_ofQueue _ _ _ _ _ _ queued) k r recorded kept)
        | exact absurd rfl (RunStep.not_cancel_of_ofQueue (taskCallSteps_ofQueue _ _ _ _ _ _ _ _ _ _ queued) k r recorded kept)
        | exact absurd rfl (RunStep.not_cancel_of_ofQueue (deadlineSteps_ofQueue _ _ _ _ _ _ _ queued) k r recorded kept)

theorem ObservedStep.began_same (step : ObservedStep cfg done began ids s steps done' began' ids' s' steps')
    (same : done' = done) : began' = began := by
  cases step <;> first | rfl | exact absurd same (by simp)

/-- A cancel of cause `flow` that the run holds at a point it holds at every point reached from it, and
each invocation that began after the point began with it in force: within an invocation the run only
appends to its cancels log, and a resume, of the run or the first invocation of a run that resumes from
it, keeps such a cancel in force (`flow_cancel_kept`). -/
theorem ObservedFrom.flow_kept (h : ObservedFrom cfg done₀ began₀ ids₀ s₀ steps₀ done began ids s steps)
    (base : Reachable cfg began₀ ids₀ s₀) {key : Key} {reason : String} (held : s₀.cancelOf cfg key = some reason)
    (flow : Cancels.causeOf (s₀.cancelsOf cfg) key = some .flow) :
    s.cancelOf cfg key = some reason ∧ Cancels.causeOf (s.cancelsOf cfg) key = some .flow
      ∧ (done ≠ done₀ → began.cancelOf cfg key = some reason) := by
  induction h with
  | refl => exact ⟨held, flow, fun no => absurd rfl no⟩
  | @step done began ids s steps done' began' ids' s' steps' o step ih =>
    obtain ⟨reason', flow', atStart⟩ := ih
    by_cases same : done' = done
    · obtain ⟨more, is⟩ := step.cancels_grow same (o.reachable base)
      refine ⟨?_, ?_, fun other => ?_⟩
      · unfold cancelOf at reason' ⊢
        rw [← is]
        exact Cancels.reasonOf_append_some reason' more
      · rw [← is]
        exact Cancels.causeOf_append_some flow' more
      · rw [step.began_same same]
        exact atStart (same ▸ other)
    · cases step with
      | @resume taken _ env appending _ _ _ =>
        have kept := flow_cancel_kept _ flow' env appending taken
        exact ⟨kept.trans reason', flow_cause_kept _ flow' env appending taken, fun _ => kept.trans reason'⟩
      | _ => exact absurd rfl same

/-- At every point of a run, the run holds the cancel of each `cancel` run step that holds and is kept,
of cause `flow`. -/
theorem Observed.kept_held (h : Observed cfg done began ids s steps) :
    ∀ key reason, RunStep.cancel key reason true true ∈ steps →
      ∃ held, s.cancelOf cfg key = some held ∧ Cancels.causeOf (s.cancelsOf cfg) key = some .flow := by
  obtain ⟨_, h⟩ := h
  induction h with
  | refl => intro _ _ mem; simp at mem
  | @step done began ids s steps done' began' ids' s' steps' o step ih =>
    intro key reason mem
    have reached := o.reachable .start
    by_cases same : done' = done
    · obtain ⟨more, is, made⟩ := step.cancels_made same reached
      rw [is] at mem
      rcases List.mem_append.1 mem with old | new
      · obtain ⟨held, isHeld, flow⟩ := ih key reason old
        obtain ⟨now, cause, _⟩ := ObservedFrom.flow_kept (.step .refl step) reached isHeld flow
        exact ⟨held, now, cause⟩
      · obtain ⟨kept, recorded⟩ := made key reason true true new
        obtain ⟨held, isHeld⟩ := Option.isSome_iff_exists.mp (recorded rfl)
        refine ⟨held, isHeld, ?_⟩
        unfold cancelKept at kept
        simpa using kept.symm
    · cases step with
      | resume env appending _ _ _ =>
        simp only [List.mem_append] at mem
        rcases mem with (old | ended) | resumed
        · obtain ⟨held, isHeld, flow⟩ := ih key reason old
          exact ⟨held, (flow_cancel_kept _ flow env appending _).trans isHeld, flow_cause_kept _ flow env appending _⟩
        · unfold endSteps at ended; split at ended <;> simp at ended
        · simp at resumed
      | _ => exact absurd rfl same

/-- At every point of a run, of each `cancel` run step of the current invocation that holds and is not
kept, the first row in force of the key is of cause `redone`. -/
theorem Observed.lifted_redone (h : Observed cfg done began ids s steps) :
    ∀ key reason, RunStep.cancel key reason true false ∈ RunStep.current steps →
      Cancels.causeOf (s.cancelsOf cfg) key = some .redone := by
  obtain ⟨_, h⟩ := h
  induction h with
  | refl => intro _ _ mem; simp [RunStep.current, RunStep.begins] at mem
  | @step done began ids s steps done' began' ids' s' steps' o step ih =>
    intro key reason mem
    have reached := o.reachable .start
    by_cases same : done' = done
    · obtain ⟨_, more, is, fresh⟩ := step.within_steps same
      obtain ⟨more', is', made⟩ := step.cancels_made same reached
      have one : more' = more := List.append_cancel_left (is'.symm.trans is)
      subst one
      rw [is, RunStep.current_append _ _ fun st m => (fresh st m).1] at mem
      rcases List.mem_append.1 mem with old | new
      · obtain ⟨grown, grew⟩ := step.cancels_grow same reached
        rw [← grew]
        exact Cancels.causeOf_append_some (ih key reason old) grown
      · obtain ⟨kept, recorded⟩ := made key reason true false new
        have some_ : (Cancels.causeOf (s'.cancelsOf cfg) key).isSome = true := by
          have held := recorded rfl
          unfold cancelOf Cancels.reasonOf at held
          unfold Cancels.causeOf
          simpa using held
        unfold cancelKept at kept
        cases cause : Cancels.causeOf (s'.cancelsOf cfg) key with
        | none => rw [cause] at some_; cases some_
        | some c =>
          cases c with
          | flow => rw [cause] at kept; cases kept
          | redone => rfl
    · rw [step.current_resumed same] at mem
      cases mem

/-- Every time box flow code made, at any point of the run, has the deadline `BoxDeadline` says: the
run's box the run's deadline, and a box entered with seconds one no later than the box it is in. -/
theorem Observed.box_deadline (h : Observed cfg done began ids s steps) :
    ∀ call seconds within time, RunStep.deadline call seconds within (some time) ∈ steps → BoxDeadline cfg seconds within time := by
  obtain ⟨_, h⟩ := h
  induction h with
  | refl => intro _ _ _ _ mem; simp at mem
  | @step done began ids s steps done' began' ids' s' steps' _ step ih =>
    intro call seconds within time mem
    by_cases same : done' = done
    · obtain ⟨_, more, is, fresh⟩ := step.within_steps same
      rw [is] at mem
      rcases List.mem_append.1 mem with old | new
      · exact ih call seconds within time old
      · exact (fresh _ new).2.2.2 call seconds within time rfl
    · cases step with
      | resume =>
        simp only [List.mem_append] at mem
        rcases mem with (old | ended) | resumed
        · exact ih call seconds within time old
        · unfold endSteps at ended; split at ended <;> simp at ended
        · simp at resumed
      | _ => exact absurd rfl same

/-! ### A task call comes before every start of an attempt of its task -/

theorem resume_graph (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (appending : Option TaskResult)
    (taken : Bool) : (s.resume cfg env appending taken).graph = {} :=
  rfl

/-- A step within an invocation keeps the graph's tasks, or is a task call the graph took, which adds
its task and appends its `call` first. -/
theorem ObservedStep.graph_kept (step : ObservedStep cfg done began ids s steps done' began' ids' s' steps')
    (same : done' = done) :
    s'.graph.nodes = s.graph.nodes
      ∨ ∃ c kind unit after node more, steps' = steps ++ RunStep.call c (some node.key) kind unit after none :: more
        ∧ s'.graph.nodes = s.graph.nodes ++ [node] := by
  cases step with
  | called env call decl unit asked after params node made _ =>
    refine .inr ⟨_, _, _, _, node, _, List.append_assoc _ _ _, ?_⟩
    rw [taskCall_called made, drive_graph]
    exact graphCall_ok made
  | refused env call decl unit asked after params why refused =>
    exact .inl (by rw [taskCall_refused refused]; exact graphCall_error refused)
  | found => exact .inl rfl
  | pass => exact .inl (by rw [withQueue_graph])
  | done => exact .inl (by rw [withQueue_graph])
  | giveUp => exact .inl (by rw [withQueue_graph])
  | poll key => exact .inl (by unfold PipelineState.poll; split <;> (try split) <;> rfl)
  | notify key id text => exact .inl (by rcases notify_cases cfg s key id text with is | is <;> rw [is] <;> rfl)
  | pollAsk key written => exact .inl (by rw [(pollAsk_step cfg s key written).shape])
  | answer key number text => exact .inl (by rw [(answer_step cfg s key number text).shape])
  | closeAsked env ready now lost => exact .inl (by rw [(closeAsked_step cfg s env ready now lost).shape])
  | cancelTask env key reason _ => exact .inl (by rw [cancelTask_graph])
  | deadline env call seconds inside =>
    exact .inl (by rcases deadline_cases cfg env s call seconds inside with eq | ⟨time, fresh, eq⟩ <;> rw [eq]; rw [drive_graph])
  | resume => exact absurd same (by simp)
  | attach => exact .inl (by unfold PipelineState.attach; rw [drive_graph])
  | take => exact .inl rfl
  | ask => exact .inl rfl
  | emit => exact .inl rfl
  | reserve => exact .inl rfl
  | settle => exact .inl rfl
  | personNotice => exact .inl rfl
  | question => exact .inl rfl
  | handAnswer => exact .inl rfl
  | readNotices => exact .inl rfl
  | stop => exact .inl rfl
  | checkpoint => exact .inl rfl
  | createTop => exact .inl (by rw [drive_graph])
  | create => exact .inl (by rw [drive_graph])
  | wait => exact .inl (by rw [drive_graph])
  | give => exact .inl (by rw [drive_graph])
  | cancelled => exact .inl (by rw [drive_graph])
  | ended => exact .inl (by rw [drive_graph])
  | closeStuck => exact .inl (by rw [drive_graph])
  | endStuck => exact .inl (by rw [drive_graph])
  | cancelRest => exact .inl (by rw [drive_graph])
  | closeRest => exact .inl (by rw [drive_graph])
  | iterate => exact .inl (by rw [drive_graph])
  | nextRow => exact .inl (by rw [drive_graph])
  | closeRows => exact .inl (by rw [drive_graph])
  | arrivals => exact .inl (by rw [drive_graph])
  | addSource => exact .inl (by rw [drive_graph])
  | nextArrival => exact .inl (by rw [drive_graph])
  | closeArrivals => exact .inl (by rw [drive_graph])
  | started => exact .inl (by rw [drive_graph])
  | iterateAsks => exact .inl (by rw [drive_graph])
  | nextAsk => exact .inl (by rw [drive_graph])
  | closeAsks => exact .inl (by rw [drive_graph])
  | awaitOutcome => exact .inl (by rw [drive_graph])
  | clock => exact .inl (by rw [drive_graph])
  | dueRecorded => exact .inl (by rw [drive_graph])

/-- The tasks of the graph at every point of a run are those flow code called in the current
invocation: each one's key is that of a `call` run step of the invocation that the graph took. -/
theorem Observed.calls (h : Observed cfg done began ids s steps) :
    ∀ node ∈ s.graph.nodes, ∃ c kind unit after, RunStep.call c (some node.key) kind unit after none ∈ RunStep.current steps := by
  obtain ⟨_, h⟩ := h
  induction h with
  | refl => intro _ mem; cases mem
  | @step done began ids s steps done' began' ids' s' steps' _ step ih =>
    intro node mem
    by_cases same : done' = done
    · obtain ⟨_, more, is, fresh⟩ := step.within_steps same
      have current : RunStep.current steps' = RunStep.current steps ++ more := by
        rw [is, RunStep.current_append _ _ fun st m => (fresh st m).1]
      rw [current]
      rcases step.graph_kept same with kept | ⟨c, kind, unit, after, new, rest, is', added⟩
      · rw [kept] at mem
        obtain ⟨c, kind, unit, after, called⟩ := ih node mem
        exact ⟨c, kind, unit, after, List.mem_append_left _ called⟩
      · rw [added] at mem
        rcases List.mem_append.1 mem with old | now
        · obtain ⟨c, kind, unit, after, called⟩ := ih node old
          exact ⟨c, kind, unit, after, List.mem_append_left _ called⟩
        · rw [List.mem_singleton] at now
          subst now
          rw [is] at is'
          have more_is := List.append_cancel_left is'
          exact ⟨c, kind, unit, after, List.mem_append_right _ (more_is ▸ List.mem_cons_self)⟩
    · cases step with
      | resume => rw [resume_graph] at mem; cases mem
      | _ => exact absurd rfl same

/-- At every point of a run, every start of an attempt among the run steps of the current invocation
comes after a \`call\` of its task's key that the graph took, in the same invocation: the task was
created by flow code's task call before any attempt of it started. -/
theorem Observed.called_first (h : Observed cfg done began ids s steps) (apart : IdsApart ids ∧ ∀ inv ∈ done, IdsApart inv.2.1) :
    ∀ pre post key attempt, RunStep.current steps = pre ++ RunStep.started key attempt :: post →
      ∃ c kind unit after, RunStep.call c (some key) kind unit after none ∈ pre := by
  obtain ⟨_, h⟩ := h
  induction h with
  | refl => intro pre post _ _ is; simp [RunStep.current, RunStep.begins] at is
  | @step done began ids s steps done' began' ids' s' steps' o step ih =>
    intro pre post key attempt split_
    by_cases same : done' = done
    · obtain ⟨_, more, is, fresh⟩ := step.within_steps same
      rw [is, RunStep.current_append _ _ fun st m => (fresh st m).1] at split_
      -- The start is one of the invocation before the step, or one the step appends.
      have cases_ : (∃ before, pre = RunStep.current steps ++ before ∧ more = before ++ RunStep.started key attempt :: post)
          ∨ ∃ post', RunStep.current steps = pre ++ RunStep.started key attempt :: post' := by
        rcases List.append_eq_append_iff.1 split_ with ⟨before, h1, h2⟩ | ⟨bs, h1, h2⟩
        · exact .inl ⟨before, h1, h2⟩
        · rcases List.append_eq_cons_iff.1 h2.symm with ⟨rfl, h3⟩ | ⟨bs', rfl, _⟩
          · exact .inl ⟨[], by simpa using h1.symm, h3⟩
          · exact .inr ⟨bs', h1⟩
      rcases cases_ with ⟨before, pre_is, more_is⟩ | ⟨post', old⟩
      · have new : RunStep.started key attempt ∈ more := by rw [more_is]; simp
        obtain ⟨task, running, slots, logged, its⟩ := (fresh _ new).2.1 key attempt rfl
        have reached := step.reachable (PipelineState.ObservedFrom.reachable o .start)
        obtain ⟨node, held, keyIs, _⟩ := ((reached.made_by_graph apart.1).2.log _ logged).1
        have keyIs : node.key = task.key := keyIs
        rw [← its, ← keyIs]
        rcases step.graph_kept same with kept | ⟨c, kind, unit, after, added, rest, is', grown⟩
        · rw [kept] at held
          obtain ⟨c, kind, unit, after, called⟩ := Observed.calls ⟨_, o⟩ node held
          exact ⟨c, kind, unit, after, pre_is ▸ List.mem_append_left _ called⟩
        · rw [grown] at held
          rcases List.mem_append.1 held with old | now
          · obtain ⟨c, kind, unit, after, called⟩ := Observed.calls ⟨_, o⟩ node old
            exact ⟨c, kind, unit, after, pre_is ▸ List.mem_append_left _ called⟩
          · rw [List.mem_singleton] at now
            subst now
            rw [is] at is'
            have call_first := (List.append_cancel_left is').symm.trans more_is
            refine ⟨c, kind, unit, after, pre_is ▸ List.mem_append_right _ ?_⟩
            cases before with
            | nil => simp at call_first
            | cons first _ =>
              simp only [List.cons_append, List.cons.injEq] at call_first
              rw [← call_first.1]
              exact List.mem_cons_self
      · exact ih (step.apart apart) pre post' key attempt old
    · rw [step.current_resumed same] at split_
      simp at split_

/-! ### Flow code gets one result of a key in an invocation -/

theorem keeps_of_same {d d' : FlowDriverState} (same : FlowDriverState.SameRows d d') {key : Key} {r : FlowResult}
    (held : r ∈ d.resultsOf key) : r ∈ d'.resultsOf key := by
  rw [FlowDriverState.SameRows.resultsOf same]; exact held

theorem drive_keeps_result (env : PipelineEnv) (s : PipelineState) (driver : FlowDriverState) (made : List Task)
    {key : Key} {r : FlowResult} (held : r ∈ driver.resultsOf key) : r ∈ (s.drive cfg env driver made).driver.resultsOf key := by
  unfold PipelineState.drive
  dsimp only
  exact cancelEach_keeps_result cfg env _ _ (withQueue_keeps_result cfg env _ _ held)

/-- In every state a run reaches, when the ids of the invocation do not collide, the results of a key
the driver keeps or gave are one at most. -/
theorem Reachable.result_one (h : Reachable cfg began ids s) (apart : IdsApart ids) {key : Key} {r r' : FlowResult}
    (held : r ∈ s.driver.resultsOf key) (held' : r' ∈ s.driver.resultsOf key) : r = r' :=
  FlowDriverState.resultsOf_one (h.results_once apart) h.components.driver.done_given h.components.driver.done_once held held'

/-- The driver's give keeps a result it holds: of its key it gives the one result it holds, or keeps it. -/
theorem give_keeps (h : Reachable cfg began ids s) (apart : IdsApart ids) {key : Key} {r : FlowResult}
    (held : r ∈ s.driver.resultsOf key) : r ∈ s.driver.give.1.resultsOf key := by
  obtain ⟨sub, kept⟩ := FlowDriverState.give_resultsOf s.driver (h.wired apart).own key
  obtain ⟨first, rest, is⟩ := List.exists_cons_of_ne_nil (kept (List.ne_nil_of_mem held))
  have mem : first ∈ s.driver.give.1.resultsOf key := by rw [is]; exact List.mem_cons_self
  have same := h.result_one apart (sub first mem) held
  exact same ▸ mem

/-- A step within an invocation keeps every result the driver keeps or gave. -/
theorem ObservedStep.keeps_result (step : ObservedStep cfg done began ids s steps done' began' ids' s' steps')
    (same : done' = done) (h : Reachable cfg began ids s) (apart : IdsApart ids) {key : Key} {r : FlowResult}
    (held : r ∈ s.driver.resultsOf key) : r ∈ s'.driver.resultsOf key := by
  cases step with
  | called env call decl unit asked after params node made _ => rw [taskCall_called made]; exact drive_keeps_result env _ _ _ (keeps_of_same (FlowDriverState.add_frame _ call node.key env.task.cancelUnawaited).toSameRows held)
  | refused env call decl unit asked after params why refused => rw [taskCall_refused refused]; exact held
  | found => exact held
  | createTop env => exact drive_keeps_result env _ _ _ (keeps_of_same (FlowDriverState.create_frame _ none).toSameRows held)
  | create env up _ => exact drive_keeps_result env _ _ _ (keeps_of_same (FlowDriverState.create_frame _ _).toSameRows held)
  | wait env call key _ => exact drive_keeps_result env _ _ _ (keeps_of_same (FlowDriverState.wait_frame _ call key).toSameRows held)
  | cancelled env call => exact drive_keeps_result env _ _ _ (keeps_of_same (FlowDriverState.cancelled_frame _ call).toSameRows held)
  | ended env call how => exact drive_keeps_result env _ _ _ (keeps_of_same (FlowDriverState.ended_frame _ call how).toSameRows held)
  | closeStuck env ready => exact drive_keeps_result env _ _ _ (keeps_of_same (FlowDriverState.closeStuck_frame _ ready).toSameRows held)
  | endStuck env ready => exact drive_keeps_result env _ _ _ (keeps_of_same (FlowDriverState.endStuck_frame _ ready).toSameRows held)
  | closeRest env => exact drive_keeps_result env _ _ _ (keeps_of_same (FlowDriverState.closeEach_frame _ _).toSameRows held)
  | iterate env call key _ => exact drive_keeps_result env _ _ _ (keeps_of_same (FlowDriverState.iterate_frame _ call key).1 held)
  | nextRow env call id => exact drive_keeps_result env _ _ _ (keeps_of_same (FlowDriverState.nextRow_frame _ call id).toSameRows held)
  | closeRows env id => exact drive_keeps_result env _ _ _ (keeps_of_same (FlowDriverState.closeRows_frame _ id).toSameRows held)
  | arrivals env call sources _ => exact drive_keeps_result env _ _ _ (keeps_of_same (FlowDriverState.arrivals_frame _ _ _ _ _).toSameRows held)
  | addSource env id source _ => exact drive_keeps_result env _ _ _ (keeps_of_same (FlowDriverState.addSource_frame _ id source).toSameRows held)
  | nextArrival env call id => exact drive_keeps_result env _ _ _ (keeps_of_same (FlowDriverState.nextArrival_frame _ _ call id).toSameRows held)
  | closeArrivals env id => exact drive_keeps_result env _ _ _ (keeps_of_same (FlowDriverState.closeArrivals_frame _ id).toSameRows held)
  | started env key _ => exact drive_keeps_result env _ _ _ (keeps_of_same (FlowDriverState.started_frame _ key).toSameRows held)
  | iterateAsks env call key _ => exact drive_keeps_result env _ _ _ (keeps_of_same (FlowDriverState.AsksOnly.frame (FlowDriverState.iterateAsks_only _ call key)).toSameRows held)
  | nextAsk env call id => exact drive_keeps_result env _ _ _ (keeps_of_same (FlowDriverState.AsksOnly.frame (FlowDriverState.nextAsk_only _ call id)).toSameRows held)
  | closeAsks env id => exact drive_keeps_result env _ _ _ (keeps_of_same (FlowDriverState.AsksOnly.frame (FlowDriverState.closeAsks_only _ id)).toSameRows held)
  | awaitOutcome env call i note _ _ => exact drive_keeps_result env _ _ _ (keeps_of_same (FlowDriverState.OutcomesOnly.frame (FlowDriverState.awaitOutcome_only _ _ _ _ _)).toSameRows held)
  | clock env => exact drive_keeps_result env _ _ _ (keeps_of_same (FlowDriverState.DecidedOnly.frame (FlowDriverState.due_only _ _ _)).toSameRows held)
  | dueRecorded env => exact drive_keeps_result env _ _ _ (keeps_of_same (FlowDriverState.DecidedOnly.frame (FlowDriverState.due_only _ _ _)).toSameRows held)
  | attach env => exact drive_keeps_result env _ _ _ held
  | cancelRest env => exact drive_keeps_result env _ _ _ held
  | give env => exact drive_keeps_result env _ _ _ (give_keeps h apart held)
  | pass => exact withQueue_keeps_result cfg _ _ _ held
  | done => exact withQueue_keeps_result cfg _ _ _ held
  | giveUp => exact withQueue_keeps_result cfg _ _ _ held
  | take => exact held
  | ask => exact held
  | emit => exact held
  | reserve => exact held
  | settle => exact held
  | personNotice => exact held
  | question => exact held
  | handAnswer => exact held
  | stop => exact held
  | checkpoint => exact held
  | poll key _ _ => unfold PipelineState.poll; split <;> (try split) <;> first | exact held | (rw [FlowDriverState.emitted_resultsOf]; exact held)
  | readNotices key => unfold PipelineState.readNotices; rw [decidedOnly_resultsOf (FlowDriverState.decided_only _ _ _)]; exact held
  | notify key id text => rcases notify_cases cfg s key id text with is | is <;> rw [is] <;> unfold PipelineState.readNotices <;> rw [decidedOnly_resultsOf (FlowDriverState.decided_only _ _ _)] <;> exact held
  | pollAsk key written _ _ => rw [(pollAsk_step cfg s key written).shape]; exact held
  | answer key number text => rw [(answer_step cfg s key number text).shape]; exact held
  | closeAsked env ready now lost => rw [(closeAsked_step cfg s env ready now lost).shape]; exact held
  | cancelTask env key reason _ => exact cancelTask_keeps_result cfg env s key reason held
  | deadline env call seconds inside => rcases deadline_cases cfg env s call seconds inside with eq | ⟨time, fresh, eq⟩ <;> rw [eq] <;> first | exact held | exact drive_keeps_result env _ _ _ (keeps_of_same (FlowDriverState.DeadlineOnly.frame (FlowDriverState.deadline_only _ call time fresh)).toSameRows held)
  | resume => exact absurd same (by simp)

/-- Along the steps of one invocation, the driver keeps every result it keeps or gave. -/
theorem ObservedFrom.keeps_result (h : ObservedFrom cfg done₀ began₀ ids₀ s₀ steps₀ done began ids s steps)
    (base : Reachable cfg began₀ ids₀ s₀) (same : done = done₀) (apart : IdsApart ids ∧ ∀ inv ∈ done, IdsApart inv.2.1)
    {key : Key} {r : FlowResult} (held : r ∈ s₀.driver.resultsOf key) : r ∈ s.driver.resultsOf key := by
  induction h with
  | refl => exact held
  | @step done began ids s steps done' began' ids' s' steps' o step ih =>
    have mid : done = done₀ := by
      rcases step.done_cases with eq | more
      · exact eq ▸ same
      · exfalso
        have below := o.done_suffix.length_le
        rw [← same, more] at below
        simp only [List.length_cons] at below
        omega
    exact step.keeps_result (same.trans mid.symm) (o.reachable base) (step.apart apart).1
      (ih mid (step.apart apart))


/-! ### The run's starts that the run steps name -/

theorem startsOf_plain {step : RunStep} (plain : step.begins = false) : step.startsOf = none := by
  cases step <;> simp_all [RunStep.startsOf, RunStep.begins]

theorem lastStarts_append (steps more : List RunStep) (none_ : ∀ step ∈ more, step.begins = false) :
    RunStep.lastStarts (steps ++ more) = RunStep.lastStarts steps := by
  unfold RunStep.lastStarts
  rw [List.reverse_append, List.findSome?_append,
    List.findSome?_eq_none_iff.2 fun step mem => startsOf_plain (none_ step (List.mem_reverse.1 mem))]
  rfl

theorem runStart_append (steps more : List RunStep) (none_ : ∀ step ∈ more, step.begins = false) :
    RunStep.runStart (steps ++ more) = RunStep.runStart steps := by
  unfold RunStep.runStart
  rw [List.reverse_append, List.findSome?_append, List.findSome?_eq_none_iff.2 fun step mem => by
    have plain := none_ step (List.mem_reverse.1 mem)
    cases step <;> simp_all [RunStep.begins]]
  rfl

theorem endSteps_plain (ended : Option Bool) : ∀ step ∈ endSteps ended, step.begins = false := by
  intro step mem
  cases ended <;> simp_all [endSteps, RunStep.begins]

/-- At every point of a run, the last run step that began an invocation names the starts the run
wrote: those of a run of the chain whose first run first started at the time of the first `start`
(`RunStarts.Chained`), and those of a run that first started at the time of the last run step that began
a run (`RunStarts.Own`, `RunStep.runStart`). -/
theorem ObservedFrom.starts {now : Time}
    (h : ObservedFrom cfg [] (initial cfg) [] (initial cfg) [.start (RunStarts.opened none none now)] done began ids s
      steps) :
    ∃ st t, RunStep.lastStarts steps = some st ∧ RunStep.runStart steps = some t ∧ RunStarts.Chained now st
      ∧ RunStarts.Own t st := by
  induction h with
  | refl =>
    exact ⟨_, now, by simp [RunStep.lastStarts, RunStep.startsOf], by simp [RunStep.runStart, RunStarts.opened],
      .first now, .began none now⟩
  | @step done began ids s steps done' began' ids' s' steps' _ step ih =>
    obtain ⟨st, t, last, run, chained, own⟩ := ih
    by_cases same : done' = done
    · obtain ⟨_, more, is, fresh⟩ := step.within_steps same
      rw [is, lastStarts_append _ _ fun st m => (fresh st m).1, runStart_append _ _ fun st m => (fresh st m).1]
      exact ⟨st, t, last, run, chained, own⟩
    · cases step with
      | @resume taken now' env appending ended _ _ =>
        rw [List.append_assoc, last]
        cases taken with
        | false =>
          refine ⟨_, t, by cases ended <;> simp [RunStep.lastStarts, RunStep.startsOf, endSteps, List.findSome?_cons],
            ?_, .resume none now' chained, .resume none now' own⟩
          rw [← run]
          cases ended <;> simp [RunStep.runStart, endSteps]
        | true =>
          exact ⟨_, now', by cases ended <;> simp [RunStep.lastStarts, RunStep.startsOf, endSteps, List.findSome?_cons],
            by cases ended <;> simp [RunStep.runStart, endSteps, RunStarts.opened],
            .resumeFrom now' chained, .began (some st) now'⟩
      | _ => exact absurd rfl same

/-! ### Every checkpoint is answered as the checkpoints decide -/

/-- A step keeps every run step answered (`RunStep.AllAnswered`): a checkpoint is answered by the
description of the checkpoints on the steps before it, and every other step makes no `checkpoint`
step. -/
theorem ObservedStep.answered (step : ObservedStep cfg done began ids s steps done' began' ids' s' steps')
    (h : RunStep.AllAnswered steps) : RunStep.AllAnswered steps' := by
  cases step with
  | checkpoint key c =>
    refine h.append fun pre step post is => ?_
    cases pre with
    | nil =>
      simp only [List.nil_append, List.cons.injEq] at is
      obtain ⟨rfl, -⟩ := is
      rw [List.append_nil]
      exact ⟨c, rfl, rfl, rfl, rfl, rfl⟩
    | cons first rest => simp at is
  | called => exact (h.single fun _ => by exact True.intro).queued (taskCallSteps_ofQueue _ _ _ _ _ _ _ _ _)
  | refused => exact (h.single fun _ => by exact True.intro).queued (taskCallSteps_ofQueue _ _ _ _ _ _ _ _ _)
  | found => exact h.single fun _ => True.intro
  | give => exact (h.plain (givenSteps_answered _)).queued (driveSteps_ofQueue _ _ _ _ _)
  | nextArrival => exact (h.plain (arrivalSteps_answered _ _)).queued (driveSteps_ofQueue _ _ _ _ _)
  | pass => exact h.queued (queueSteps_ofQueue _ _ _ _)
  | done => exact h.queued (queueSteps_ofQueue _ _ _ _)
  | giveUp => exact h.queued (queueSteps_ofQueue _ _ _ _)
  | notify => exact h.single fun _ => True.intro
  | answer => exact h.single fun _ => True.intro
  | pollAsk => exact h.queued (questionsGiven_ofQueue _ _)
  | cancelTask => exact (h.queued (cancelTaskSteps_ofQueue _ _ _ _ _ _)).single fun _ => True.intro
  | deadline => exact (h.single fun _ => by exact True.intro).queued (deadlineSteps_ofQueue _ _ _ _ _ _)
  | resume => exact (h.plain (endSteps_answered _)).single fun _ => True.intro
  | take => exact h
  | ask => exact h
  | emit => exact h
  | poll => exact h
  | reserve => exact h
  | settle => exact h
  | personNotice => exact h
  | question => exact h
  | handAnswer => exact h
  | closeAsked => exact h
  | readNotices => exact h
  | stop => exact h
  | _ => exact h.queued (driveSteps_ofQueue _ _ _ _ _)

theorem ObservedFrom.answered (h : ObservedFrom cfg done₀ began₀ ids₀ s₀ steps₀ done began ids s steps)
    (base : RunStep.AllAnswered steps₀) : RunStep.AllAnswered steps := by
  induction h with
  | refl => exact base
  | step _ step ih => exact step.answered ih

/-- Every run step of a run is answered after those before it: each `checkpoint` step as the
checkpoints decide on the values the `checkpoint` steps before it gave. -/
theorem Observed.answered (h : Observed cfg done began ids s steps) : RunStep.AllAnswered steps :=
  let ⟨_, h⟩ := h
  h.answered (RunStep.AllAnswered.nil.single fun _ => True.intro)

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

/-- `later` is the run `run` at a later point, or at the same: the run reached it from `run`'s, step
by step, in the same invocation or in a later one, of the run or of a run that resumes from it. -/
def Later (run later : ObservedRun cfg) : Prop :=
  PipelineState.ObservedFrom cfg run.done run.began run.ids run.now run.steps later.done later.began later.ids later.now
    later.steps

/-- `later` is a point of the current invocation of `run`, at it or after it. -/
def Within (run later : ObservedRun cfg) : Prop :=
  run.Later later ∧ later.done = run.done

/-- The run steps of the current invocation: those after the last `start` or `resume`. -/
def current (run : ObservedRun cfg) : List RunStep :=
  RunStep.current run.steps

/-- The ids `uuid4` made in each invocation of the run do not collide (`IdsApart`). -/
def Apart (run : ObservedRun cfg) : Prop :=
  IdsApart run.ids ∧ ∀ inv ∈ run.done, IdsApart inv.2.1

/-- Flow code was given `result` as the result of the task of `key` (a `give` step). -/
def delivered (run : ObservedRun cfg) (key : Key) (result : FlowResult) : Prop :=
  RunStep.give key none none (some result) ∈ run.steps

/-- Flow code gets `result` as the result of the task of `key` in the current invocation: the driver
keeps it to give, or gave it (`FlowDriverState.resultsOf`). -/
def gets (run : ObservedRun cfg) (key : Key) (result : FlowResult) : Prop :=
  result ∈ run.now.driver.resultsOf key

/-- An attempt of the task of `key` started in the current invocation (a `started` step). -/
def started (run : ObservedRun cfg) (key : Key) : Prop :=
  ∃ attempt, RunStep.started key attempt ∈ run.current

/-- An attempt of the task of `key` finished with `stop` in the current invocation (a `finished`
step). -/
def ended (run : ObservedRun cfg) (key : Key) (stop : Stop) : Prop :=
  ∃ attempt ok, RunStep.finished key attempt stop ok ∈ run.current

/-- A resume skipped the task of `key` in the current invocation, as the queue reported it: flow code
is given the result the run recorded, and no attempt starts or finishes, so the run makes no run step
of the skip but the `give`. -/
def skipped (run : ObservedRun cfg) (key : Key) : Prop :=
  ∃ result, QueueEvent.finished result ∈ run.now.queue.log ∧ result.task.key = key ∧ result.stop = Stop.skipped

/-- The keys of the tasks that run, one for each. -/
def runningKeys (run : ObservedRun cfg) : List Key :=
  run.now.queue.running.map (·.task.key)

/-- A task of `key` runs: it holds a place among the running tasks (`PipelineState.runs`). -/
def running (run : ObservedRun cfg) (key : Key) : Prop :=
  run.now.runs key = true

/-- The reason of the cancel the run holds of the task of `key`, none when it holds none. -/
def cancelReason (run : ObservedRun cfg) (key : Key) : Option String :=
  run.now.cancelOf cfg key

/-- The run holds a cancel of the task of `key`, for `reason`. -/
def cancelled (run : ObservedRun cfg) (key : Key) (reason : String) : Prop :=
  run.cancelReason key = some reason

/-- The run held a cancel of the task of `key` for `reason` as the current invocation began. -/
def cancelledAtStart (run : ObservedRun cfg) (key : Key) (reason : String) : Prop :=
  run.began.cancelOf cfg key = some reason

/-- An invocation of the run ended other than at its flow's end, and a resume followed: its end was
cut by an interrupt, a signal or an error, or, killed outright, it noted no end. -/
def crashed (run : ObservedRun cfg) : Prop :=
  ∃ before after resumedFrom unfinished starts,
    run.steps = before ++ RunStep.resume resumedFrom unfinished starts :: after
    ∧ before.getLast? ≠ some (.«end» false)

/-- The run's starts as the current invocation wrote them (`run.json`'s `started_at`,
`first_started_at` and `chain_started_at`): those its `start` or `resume` names. -/
def starts (run : ObservedRun cfg) : Option RunStarts :=
  RunStep.lastStarts run.steps

/-- The current invocation is a resume: of the run, or the first of a run that resumes from another. -/
def resumed (run : ObservedRun cfg) : Prop :=
  run.done ≠ []

/-- The current invocation of `run` is the one after the invocation `earlier` is a point of, and that
one ended at that point: `run` resumes the run, or is a run that resumes from it, from there. -/
def follows (run earlier : ObservedRun cfg) : Prop :=
  run.done = (earlier.began, earlier.ids, earlier.now) :: earlier.done

/-! ## What flow code may rely on, in these words -/

/-- The ids of a point do not collide when they do not at a later point. -/
theorem Later.apart {run later : ObservedRun cfg} (h : run.Later later) (apart : later.Apart) : run.Apart :=
  PipelineState.ObservedFrom.apart h apart

/-- The run steps of a point are the first of those of every later point. -/
theorem Later.prefix {run later : ObservedRun cfg} (h : run.Later later) : run.steps <+: later.steps :=
  PipelineState.ObservedFrom.prefix h

/-- A result flow code was given is one the driver held then: of each `give` of a result, the run had
an earlier point, from which it reached this one, where flow code gets that result; of a `give` of
the current invocation, a point of that invocation. -/
theorem delivered_gets (run : ObservedRun cfg) {key : Key} {result : FlowResult} (given : run.delivered key result) :
    ∃ at_ : ObservedRun cfg, at_.Later run ∧ at_.gets key result
      ∧ (RunStep.give key none none (some result) ∈ run.current → at_.done = run.done) := by
  obtain ⟨d, b, i, t, st, o, from_, _, held, current⟩ := run.observed.given_held key result given
  exact ⟨⟨d, b, i, t, st, o⟩, from_, held, current⟩

/-- At every point, each attempt that started in the current invocation is one whose start the queue
reported: the run notes `started` as it writes the attempt's in-flight marker. -/
theorem started_logged (run : ObservedRun cfg) {key : Key} {attempt : Nat}
    (started : RunStep.started key attempt ∈ run.current) :
    ∃ task running slots, QueueEvent.start task attempt running slots ∈ run.now.queue.log ∧ task.key = key :=
  run.observed.started_logged key attempt started

/-- A finished attempt's result is final (`Promises.result_final`): of a task the run skipped, as a
resume does, of the run or of a run that resumes from another, flow code gets one result, `skipped`,
with the rows and the questions of the attempt the run recorded and the reason of the cancel the run
holds. -/
theorem result_final (run : ObservedRun cfg) (apart : run.Apart) {key : Key} (skipped : run.skipped key) :
    ∃ emitted asked, ∀ r, run.gets key r →
      r = { key, stop := Stop.skipped, emitted, asked, reason := run.cancelReason key } := by
  obtain ⟨result, finished, same, stop⟩ := skipped
  obtain ⟨_, _, _, _, _, n, _, all⟩ :=
    PipelineState.Promises.result_final run.invocations apart.2 run.reached apart.1 finished stop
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
(`Promises.cancel_stopped`): no task of the key runs, and no process of the task's launches on the
run's own host is alive. -/
theorem cancel_stopped (run : ObservedRun cfg) (apart : run.Apart) {here : Key → Nat} (stops : LocalGroupStops run.now here)
    {key : Key} {r : FlowResult} (gets : run.gets key r) : ¬ run.running key ∧ here key = 0 := by
  obtain ⟨_, out, stopped⟩ := PipelineState.Promises.cancel_stopped run.reached apart.1 gets stops
  refine ⟨fun runs => ?_, stopped⟩
  obtain ⟨e, mem, its⟩ := List.any_eq_true.1 runs
  exact out e (List.mem_append_right _ mem) (by simpa using its)

/-- A cancel in force as an invocation began is final (`Promises.cancel_final`): the run holds it with
the same reason, no attempt of the key starts in the invocation, and every result of the key flow code
gets carries that reason. -/
theorem cancel_final (run : ObservedRun cfg) (apart : run.Apart) {key : Key} {reason : String}
    (atStart : run.cancelledAtStart key reason) :
    run.cancelReason key = some reason ∧ ¬ run.started key ∧ ∀ r, run.gets key r → r.reason = some reason := by
  obtain ⟨kept, unstarted, _, wins⟩ := PipelineState.Promises.cancel_final run.reached apart.1 atStart
  refine ⟨kept, fun ⟨attempt, started⟩ => ?_, wins⟩
  obtain ⟨task, running, slots, mem, its⟩ := run.started_logged started
  exact unstarted task attempt running slots mem its

/-- A kept cancel holds in every later invocation. Of a `cancel` run step that holds and is kept
(`RunStep.cancel key reason true true`), as every cancel is that its flow call made with no result that
a resume redoes received before it: the run holds the cancel there, and with the same reason at every
later point, in the same invocation or in a later one, of the run or of a run that resumes from it; and
each later invocation begins with it in force (`flow_cancel_kept`), so `cancel_final` holds of it
there, and the task starts in none of them. -/
theorem cancel_kept {run later : ObservedRun cfg} (after : run.Later later) {key : Key} {reason : String}
    (kept : RunStep.cancel key reason true true ∈ run.steps) :
    ∃ held, run.cancelled key held ∧ later.cancelled key held
      ∧ (later.done ≠ run.done → later.cancelledAtStart key held) := by
  obtain ⟨held, isHeld, flow⟩ := run.observed.kept_held key reason kept
  obtain ⟨now, _, atStart⟩ := PipelineState.ObservedFrom.flow_kept after run.reached isHeld flow
  exact ⟨held, isHeld, now, atStart⟩

/-- A cancel that is not kept holds in its invocation only. Of a `cancel` run step of the invocation
that `earlier` is a point of, that holds and is not kept (`RunStep.cancel key reason true false`), as a
cancel is that its flow call made after it had received a deferred, failed or partial result, the result
of a task declared `on_resume="run_again"` or a cancel that is not kept: the next invocation, of the run
or of a run that resumes from it, begins with no cancel of the key in force (`redone_cancel_lifted`),
and does not give the task from its record as cancelled, so a resume runs the task again, unless its
own rule skips it. -/
theorem cancel_lifted {run earlier : ObservedRun cfg} (next : run.follows earlier) {key : Key} {reason : String}
    (lifted : RunStep.cancel key reason true false ∈ earlier.current) : ∀ held, ¬ run.cancelledAtStart key held := by
  obtain ⟨env, appending, taken, began⟩ := run.observed.began_resumed _ _ _ _ next
  have redone := earlier.observed.lifted_redone key reason lifted
  have none_ := (PipelineState.redone_cancel_lifted earlier.reached redone env appending taken).1
  intro held atStart
  unfold cancelledAtStart at atStart
  rw [began, none_] at atStart
  cases atStart

/-- The deadline of a time box, by the `deadline` step that made it. A box flow code enters with
seconds (`async with contraagent.time_box(seconds)`) has a deadline no later than the deadline of the
box the code is in (`within`), so a nested box takes the earliest deadline; the run's box, as flow code
takes it at the top level (`contraagent.time_box()`, no seconds), has the run's deadline in the
invocation (`PipelineConfig.runDeadline`). Whether its deadline is the one a box got on an earlier
invocation is `deadline_from`'s choice (`Promises.deadline_counts_from`). -/
theorem box_deadline_step (run : ObservedRun cfg) {call : FlowCallId} {seconds : Option Duration}
    {within : Option Time} {time : Time} (made : RunStep.deadline call seconds within (some time) ∈ run.steps) :
    (seconds = none → cfg.runDeadline = some time) ∧ (seconds.isSome → ∀ bound, within = some bound → time ≤ bound) := by
  have box := PipelineState.Observed.box_deadline run.observed call seconds within time made
  cases seconds with
  | none => exact ⟨fun _ => box, fun no => (by cases no)⟩
  | some _ => exact ⟨fun no => (by cases no), fun _ => box⟩

/-- The order of a task's run steps that `contraagent.testing` promises, as far as the description
decides it: every `started` step of the task of `key` in the current invocation comes after a `call`
of the key that the graph took, in the same invocation (`Observed.called_first`). -/
theorem called_before_started (run : ObservedRun cfg) (apart : run.Apart) {pre post : List RunStep} {key : Key}
    {attempt : Nat} (split_ : run.current = pre ++ RunStep.started key attempt :: post) :
    ∃ call kind unit after, RunStep.call call (some key) kind unit after none ∈ pre :=
  run.observed.called_first apart pre post key attempt split_

/-- Within one invocation, once flow code got a result of a key, it gets no other result of that key:
at every later point of the invocation, every result of the key flow code gets is the one it got
(`PipelineState.Reachable.result_one`, `PipelineState.ObservedFrom.keeps_result`). With
`result_final`, which holds across resumes and on a chain of runs, flow code gets one result of a
finished task. -/
theorem result_once {run later : ObservedRun cfg} (within : run.Within later) (apart : later.Apart) {key : Key}
    {r r' : FlowResult} (got : run.gets key r) (gets : later.gets key r') : r' = r :=
  later.reached.result_one apart.1 gets (PipelineState.ObservedFrom.keeps_result within.1 run.reached within.2 apart got)


/-- A key names one task within an invocation (`addKeyed`, `Built.addKeyed_again`). Once the graph holds
the task `node` that a task call created with the key `key` in its call options, a later call with the
same key and the same declaration, unit, `after` and params (`GraphNode.sameCall`), from any flow call,
finds it: the graph gives that task, the call creates none and changes nothing (`taskCall_found`), and
the run steps on to a point of the same invocation with the same state and the same tasks made, and one
more run step, a `call` of the key. So two such calls give one task, and one `call` step created it: a
step adds a task to the graph only with its `call` (`ObservedStep.graph_kept`). -/
theorem key_one_task (run : ObservedRun cfg) (env : PipelineEnv) {call : Option FlowCallPath} {decl : Declaration}
    {unit key : String} {after : List Key} {params : String} {node : GraphNode} (keyed : key ≠ "")
    (held : node ∈ run.now.graph.nodes) (named : node.key = key) (same : node.sameCall decl unit (some key) after params = true) :
    run.now.graphCall call decl unit (some key) after params = (run.now.graph, .ok node)
      ∧ run.now.taskCall cfg env call decl unit (some key) after params = run.now
      ∧ ∃ again : ObservedRun cfg, run.Within again ∧ again.now = run.now ∧ again.ids = run.ids
          ∧ again.steps = run.steps ++ [.call (callIdOf call) (some key) decl.kind unit after none] := by
  have isKeyed : keyGiven (some key) = true := by simp [keyGiven, keyed]
  have gives : run.now.graphCall call decl unit (some key) after params = (run.now.graph, .ok node) :=
    addCall_again isKeyed held named run.reached.components.graph.keys_distinct same (callIdOf call)
  have answer : (run.now.graphCall call decl unit (some key) after params).2 = .ok node := by rw [gives]
  have holds : node.key ∈ run.now.graph.nodes.map (·.key) := List.mem_map_of_mem held
  have step : PipelineState.ObservedStep cfg run.done run.began run.ids run.now run.steps run.done run.began run.ids run.now
      (run.steps ++ [.call (callIdOf call) (some key) decl.kind unit after none]) := by
    rw [← named]
    exact .found call decl unit (some key) after params node answer holds
  obtain ⟨now, o⟩ := run.observed
  refine ⟨gives, PipelineState.taskCall_found answer holds, ⟨run.done, run.began, run.ids, run.now, _, now, o.step step⟩, ?_, rfl, rfl, rfl⟩
  exact ⟨.step .refl step, rfl⟩

/-- info: 'Contraagent.ObservedRun.key_one_task' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms ObservedRun.key_one_task

/-- A checkpoint's value is recorded once (`Checkpoints.checkpoint_returns_recorded`): once a `checkpoint`
step of the task of `key` gave the value `value` of the name `name` for the fingerprint `fingerprint`,
every later `checkpoint` step of the same key, name and fingerprint gives that value, from the record
(`fromRecord`), so its call did not do the work of `fn` again: in the same attempt, a fresh attempt, a
resume that runs the task again, or a run that resumes from the run. -/
theorem checkpoint_from_record (run : ObservedRun cfg) {pre post : List RunStep} {key : Key} {attempt later : Nat}
    {name fingerprint value : String} {fromRecord : Bool} {emitted : Option Nat} {answer : CheckpointAnswer} {fromRecord' : Bool}
    {emitted' : Option Nat}
    (split_ : run.steps = pre ++ RunStep.checkpoint key later name fingerprint answer fromRecord' emitted' :: post)
    (gave : RunStep.checkpoint key attempt name fingerprint (.value value) fromRecord emitted ∈ pre) :
    answer = .value value ∧ fromRecord' = true := by
  have all : RunStep.AllAnswered (pre ++ _ :: post) := split_ ▸ run.observed.answered
  have found := (RunStep.AllAnswered.prefix all).found gave
  obtain ⟨c, rfl, rfl, _, got, from_⟩ := all pre _ post rfl
  rw [Checkpoints.checkpoint_of_found found] at got from_
  exact ⟨got.symm, from_.symm⟩

/-- A call of `contraagent.checkpoint` that raised (`fn` raised, or its row could not be appended)
records nothing: its `checkpoint` step gave no value from the record, and the values the steps give
to later calls are those of the other steps (`RunStep.checkpointRows`). -/
theorem checkpoint_raised (run : ObservedRun cfg) {pre post : List RunStep} {key : Key} {attempt : Nat}
    {name fingerprint : String} {fromRecord : Bool} {emitted : Option Nat}
    (split_ : run.steps = pre ++ RunStep.checkpoint key attempt name fingerprint .raised fromRecord emitted :: post) :
    fromRecord = false ∧ RunStep.checkpointRows key run.steps = RunStep.checkpointRows key pre ++ RunStep.checkpointRows key post := by
  have all : RunStep.AllAnswered (pre ++ _ :: post) := split_ ▸ run.observed.answered
  obtain ⟨c, _, _, _, got, from_⟩ := all pre _ post rfl
  refine ⟨from_ ▸ (Checkpoints.checkpoint_raised_not_from_record got), ?_⟩
  rw [split_, show pre ++ RunStep.checkpoint key attempt name fingerprint .raised fromRecord emitted :: post
      = pre ++ ([.checkpoint key attempt name fingerprint .raised fromRecord emitted] ++ post) by simp,
    RunStep.checkpointRows_append, RunStep.checkpointRows_append]
  simp [RunStep.checkpointRows]

/-- Where the run's deadline counts from, as `deadline_from` chooses (`Promises.deadline_counts_from`), in
the words of the run steps: the current invocation's `start` or `resume` names the run's starts. Fixed on
the chain's first invocation (`chain`), it is the start the run's first step names, the `start` of the
first run of the chain, through every resume and every run that resumes from another; fixed on the run's
(`run`), it is the start the last `start` or `resume` of a run that resumes from another names, the first
start of the current run, through every resume of it; fixed on each invocation (`invocation`), it is the
current invocation's own. -/
theorem deadline_counts_from (run : ObservedRun cfg) :
    ∃ starts, run.starts = some starts
      ∧ (∃ first, run.steps.head? = some (.start first) ∧ starts.countsFrom .chain = first.started)
      ∧ (∃ t, RunStep.runStart run.steps = some t ∧ starts.countsFrom .run = t)
      ∧ starts.countsFrom .invocation = starts.started := by
  obtain ⟨now, h⟩ := run.observed
  obtain ⟨st, t, last, first, chained, own⟩ := PipelineState.ObservedFrom.starts h
  obtain ⟨rest, is⟩ := PipelineState.ObservedFrom.prefix h
  exact ⟨st, last, ⟨_, by rw [← is]; rfl, chained.chain⟩, ⟨t, first, own.run⟩, rfl⟩

end ObservedRun

/-- info: 'Contraagent.ObservedRun.delivered_gets' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms ObservedRun.delivered_gets

/-- info: 'Contraagent.ObservedRun.result_final' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms ObservedRun.result_final

/-- info: 'Contraagent.ObservedRun.cancel_final' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms ObservedRun.cancel_final

/-- info: 'Contraagent.ObservedRun.cancel_kept' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms ObservedRun.cancel_kept

/-- info: 'Contraagent.ObservedRun.cancel_lifted' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms ObservedRun.cancel_lifted

/-- info: 'Contraagent.ObservedRun.box_deadline_step' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms ObservedRun.box_deadline_step

/-- info: 'Contraagent.ObservedRun.called_before_started' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms ObservedRun.called_before_started

/-- info: 'Contraagent.ObservedRun.result_once' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms ObservedRun.result_once

/-- info: 'Contraagent.ObservedRun.checkpoint_from_record' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms ObservedRun.checkpoint_from_record

/-- info: 'Contraagent.ObservedRun.checkpoint_raised' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms ObservedRun.checkpoint_raised

/-- info: 'Contraagent.ObservedRun.deadline_counts_from' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms ObservedRun.deadline_counts_from

end Contraagent
