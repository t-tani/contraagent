import Contraagent.Dispatch.Records

/-!
# The task envelope

What `src/contraagent/_internal/dispatch/task.py` defines, with the fields the schedulers
decide by: a task, its result, a time box and a deferral. A field that only travels with a
task or a result is left out: its params and payload, a launch's record, and the one line
that words a result or a deferral for a reader (`reason`).
-/

namespace Contraagent

/-- A task's stable identity (`Task.key`): what `after` names, and what a resumed run
recognizes as the same work. -/
abbrev Key := String

/-- The class of work (`Task.kind`). The schedulers compare kinds and never interpret one. -/
abbrev Kind := String

/-- A reading of the queue's clock (`time.monotonic()`), in the unit of `Duration`: readings
are compared with each other and moved by a `Duration`, nothing else. -/
abbrev Time := Int

/-- How a task ended (`TaskResult.stop`): one of the values `task.py` names, below, or one
that a domain adds. The schedulers compare stop values and never interpret another one. -/
abbrev Stop := String

namespace Stop

def completed : Stop := "completed"
def error : Stop := "error"
/-- A resume skipped it. -/
def skipped : Stop := "skipped"
def launchFailed : Stop := "launch_failed"
def invalidInput : Stop := "invalid_input"
def invalidOutput : Stop := "invalid_output"
/-- Not launched: past a deadline, its work too long to finish before it, or with no way to
launch. -/
def deferred : Stop := "deferred"
/-- Not queued: a task with the same key was in flight. -/
def duplicateKey : Stop := "duplicate_key"
/-- A task that did part of its work: ok, and a resume runs it again. -/
def «partial» : Stop := "partial"
/-- A `cancelUnawaited` task that no flow call waits for any longer. -/
def cancelled : Stop := "cancelled"
/-- Not an end: the agent ended its turn while a question its session asked had no answer. The
attempt waits, queued, for the answer, and goes on once it comes. -/
def asked : Stop := "asked"

/-- The stop values `task.py` names (its `STOP_*` constants), in its order. -/
def named : List Stop :=
  [completed, error, skipped, launchFailed, invalidInput, invalidOutput, deferred, duplicateKey,
    «partial», cancelled, asked]

end Stop

/-- A time box (`TimeBox`): a deadline over the tasks created in a block of flow code and in the flow
calls it starts. From `deadlineAt` on, its tasks no longer launch; from `deadlineAt - slackS` on, the
queue orders them for the deadline. A `shield` box lets its tasks launch past the deadlines of the
boxes outside it, the run's included, up to its own and the end of the run's grace window. `name`
names the box, `none` for the run's box, the queue's own deadline over the whole run. -/
structure TimeBox where
  deadlineAt : Time
  deadlineS : Duration
  slackS : Duration := 0
  shield : Bool := false
  name : Option String := none
  deriving DecidableEq, Repr

/-- Whether `box` catches a deferral of the cause `cause` (`FlowDriver._catches`), which then ends
the box's block with no exception: the cause names the box, whose own deadline deferred
the task. A deferral by another box, by the run's deadline or its grace window, for a resting
credential or for the run spend cap names no box or another one, and passes the box. The run's
box, which no flow code enters, catches nothing. -/
def TimeBox.catches (box : TimeBox) (cause : DeferralCause) : Bool :=
  box.name.isSome && cause.timeBox == box.name

/-- Why a task is not launched (`Deferral`). -/
structure Deferral where
  cause : DeferralCause
  deriving DecidableEq, Repr

/-- Where a flow created a task (`Origin`): the keys of the results that had reached its
flow call (`createdFrom`), and the keys of the tasks whose outputs it was given in its
params (`givenFrom`). -/
structure Origin where
  createdFrom : List Key := []
  givenFrom : List Key := []
  deriving DecidableEq, Repr

/-- What a resume does with a task (`Task.on_resume`, as its kind declares it: `agent_task(on_resume=)`,
`@python_task(on_resume=)`). `keep`: a resume skips the task when an earlier attempt finished it,
and the task the run's end cut goes on from the rows it emitted. `startOver`: a resume skips it as
for `keep`, and the task the run's end cut starts over, with none of the rows of its cut life; a
kind with `changes` resumes so although it declares `keep`, as the rows its cut attempt emitted
may rest on files that attempt left. `runAgain`: a resume runs it again even when an earlier
attempt finished it. -/
inductive OnResume where
  | keep
  | startOver
  | runAgain
  deriving DecidableEq, Repr

namespace OnResume

/-- The value as the code names it. -/
def name : OnResume → String
  | keep => "keep"
  | startOver => "start_over"
  | runAgain => "run_again"

/-- Every value, in the order the code lists them (`OnResume`). -/
def all : List OnResume := [keep, startOver, runAgain]

end OnResume

/-- One schedulable unit of work (`Task`). `id` is fresh for each task and names it in the
queue's own bookkeeping; `key` is the identity of its work, which `after` names. `key` and
`unit` are as the code leaves them once the task is built: neither is empty. `fingerprint`
is empty for a task whose builder gives none, and `outside`, the digest of its outside
state, for a task that declares none or before it is about to start. `onResume`: what a resume
does with it (`OnResume`). -/
structure Task where
  kind : Kind
  unit : String
  after : List Key := []
  claims : List String := []
  timeBoxes : List TimeBox := []
  onResume : OnResume := .keep
  estimateS : Option Duration := none
  tailS : Option Duration := none
  /-- A tie-breaker in the queue's order, higher first: only compared. -/
  priority : Int := 0
  attempt : Nat := 0
  id : String
  key : Key
  origin : Option Origin := none
  fingerprint : String := ""
  fingerprintAtStart : Bool := false
  outside : String := ""
  /-- A digest of each part of what the fingerprint covers, by the part's name. -/
  fingerprintParts : List (String × String) := []
  cancelUnawaited : Bool := false
  deriving DecidableEq, Repr

/-- A task's final result: how its last attempt ended (`TaskResult`). `cause` is a deferred
result's cause, `none` for any other result. -/
structure TaskResult where
  task : Task
  ok : Bool
  stop : Stop
  cause : Option DeferralCause := none
  retryable : Bool := true
  deriving DecidableEq, Repr

namespace TaskResult

/-- The result of a task that a resume skipped. -/
def skipped (task : Task) : TaskResult :=
  { task := task, ok := true, stop := Stop.skipped }

/-- The result of a task that was not launched. -/
def deferred (task : Task) (deferral : Deferral) : TaskResult :=
  { task := task, ok := false, stop := Stop.deferred, cause := some deferral.cause }

/-- The result of a task cancelled before it launched. -/
def cancelled (task : Task) : TaskResult :=
  { task := task, ok := false, stop := Stop.cancelled }

/-- The result of a task that was not queued: its key was in flight. -/
def duplicateKey (task : Task) : TaskResult :=
  { task := task, ok := false, stop := Stop.duplicateKey }

def launchFailed (task : Task) : TaskResult :=
  { task := task, ok := false, stop := Stop.launchFailed }

end TaskResult

end Contraagent
