import Contraagent.Dispatch.Task

/-!
# The work queue

What `WorkQueue` of `src/contraagent/_internal/dispatch/queue.py` decides: which tasks it
accepts, which start in a pass and in which order, which it defers, retries or cancels,
and how each task finishes once.

A task whose agent ended its turn while a question it asked had no answer ends no attempt: its
runner returns the stop `asked` with the question's number, and the queue queues it again, first,
as it queues a retry, marked as waiting for the answer to that question (`QueueEntry.question`).
While the mark holds, no pass starts it. Its attempt goes on: it keeps what makes a task
exclusive, its claims and its conflicts, which a start counts as a running task's
(`QueueState.holding`); it gives up what only bounds how much runs at once, a slot and a place
under its kind's cap. The run tells the queue as it appends an answer to that question to the
task's notices (`wake`), which clears the mark; a pass then runs the task again, and its attempt
goes on (`continued`): the queue counts no new attempt, and neither a time box, nor the runner's
deferral, nor the endgame defers it, for those decide whether an attempt may begin. A task whose
attempt goes on that the queue cancels or gives up, or whose run stopped `asked` after a cancel,
ends that attempt through the runner, with the stop `cancelled` (`cancel`).

A function here is one method of the code, and takes what the method reads from outside
as arguments: the clock's reading (`now`) and the answers of the callbacks (`QueueEnv`).
The queue's own record is a `QueueState`; what it reports is added to `QueueState.log`.

Left out: the threads tasks run on (a task that ends is the step `done`), the waits of
the loop, the summary, the notes of a callback that raised, and a `ClaimCapacity` whose
answer changes as tasks start within one pass (`QueueEnv.capacity` answers for the step).
The bottom level is the code's on tasks whose `after` has no cycle, and on a task that
names its own key; on a longer cycle the code's value depends on the order it meets the
tasks, and no task of such a cycle ever starts.
-/

namespace Contraagent

/-- Used for a task with no estimate (`DEFAULT_ESTIMATE_S`). -/
def defaultEstimateS : Duration := 300

/-- Below this finish chance, in percent, a task is late (`FINISH_CHANCE`). -/
def finishChancePct : Nat := 35

/-- What a `WorkQueue` is built with. -/
structure QueueConfig where
  maxConcurrent : Nat := 8
  /-- The run's own time box, over every task; `none` without a deadline. -/
  timeBox : Option TimeBox := none
  /-- The end of the run's grace window (`hard_stop_at`): from then on no task of a shield box
  launches either; `none` without a deadline. -/
  hardStopAt : Option Time := none
  retryOn : List Stop := []
  throttleOn : List Stop := []
  throttleS : Duration := 300
  overdueS : Duration := 600
  deriving Repr

/-- How many running tasks may hold a claimed name (an entry of `claim_capacity`): a number,
or what a `ClaimCapacity` answers when it is asked, given how many hold the name now. -/
inductive Capacity where
  | number (n : Nat)
  | asked (allowed : Nat → Nat)

def Capacity.allowed : Capacity → Nat → Nat
  | .number n, _ => n
  | .asked allowed, held => allowed held

/-- The answers of the queue's callbacks, as they are during one step.

`kindCap`: `runner.config(task).max_concurrent`. `capacity name`: the capacity of `name`
(`claim_capacity`; the number 1 when no entry names it). `conflicts task other`: whether
`task` may not start while `other` runs (`runner.conflicts(task, other)`; never, for a
runner that has none). `skip`: whether a resume skips the
task. `starting`: the task the runner gives as a task first starts, its fingerprint completed,
of which the queue takes the fingerprint (`started`). `deferral`: why the
runner cannot launch the task now. `estimate`: the task's expected time, when it carries
none. `finishChance task left after`: the chance, in percent, that the task and the work
after it end within `left`. `followUp`: the tasks a result's follow-up queues. `fuel`: how
many results one drain finishes at most; the code's drain has no bound. -/
structure QueueEnv where
  kindCap : Task → Option Nat
  capacity : String → Capacity
  conflicts : Task → Task → Bool
  skip : Task → Bool
  starting : Task → Task
  deferral : Task → Option Deferral
  estimate : Task → Option Duration
  finishChance : Task → Duration → Duration → Option Nat
  followUp : TaskResult → List Task
  fuel : Nat

/-- The task as it starts (`_starting`): the task the queue holds, with the fingerprint, the
outside state's digest and the fingerprint's parts of the task the runner gives. Nothing
else of what the runner gives is taken. -/
def QueueEnv.started (env : QueueEnv) (task : Task) : Task :=
  { task with
    fingerprint := (env.starting task).fingerprint
    outside := (env.starting task).outside
    fingerprintParts := (env.starting task).fingerprintParts }

/-- A task in the queue or running, with what the queue keeps for it. `seq`: its place in
the order of arrival. `attempt`: the attempts started so far. `asked`: `skip` was asked
about it once its dependencies were done. `notBefore`: the end of its retry wait.
`readySince`: when a pass first found its dependencies done. `cancelled`: `cancel` was
called while it ran. `question`: the question whose answer the task's attempt waits for, from the
end of a run of it with the stop `asked` to its next end; its next start goes on with the attempt.
`answered`: an answer to that question reached the task (`wake`). -/
structure QueueEntry where
  task : Task
  seq : Nat
  attempt : Nat := 0
  asked : Bool := false
  notBefore : Option Time := none
  readySince : Option Time := none
  cancelled : Bool := false
  question : Option Nat := none
  answered : Bool := false
  deriving Repr

/-- The attempt whose result a cancel of the queued task records: of a task whose attempt goes on
(`question`), that attempt; of any other, none (0), for its attempts ended. -/
def QueueEntry.attemptOn (e : QueueEntry) : Nat :=
  if e.question.isSome then e.attempt else 0

/-- Whether a queued task waits for the answer to a question: its attempt stopped `asked`, and no
answer to the question reached it yet. -/
def QueueEntry.waits (e : QueueEntry) : Bool :=
  e.question.isSome && !e.answered

/-- A result waiting to finish (`_settling`), with the attempts its task started. -/
structure Settling where
  result : TaskResult
  attempt : Nat
  deriving Repr

/-- What the queue reports. `queued` to `ended` are the events of `on_event` (`ended` is
its `end`); `result` is a call of `on_result`; `finished` is a call of `follow_up`, the one
place where a task finishes. `asked`: a run of the task ended with the stop `asked`, and it
waits, queued, for the answer to `question`. `continued`: a task whose answer came runs again,
its attempt going on. -/
inductive QueueEvent where
  | queued (task : Task)
  | duplicateKeyRefused (task : Task)
  | start (task : Task) (attempt : Nat) (running : Nat) (slots : Nat)
  | retry (task : Task) (stop : Stop) (waitS : Duration)
  | asked (task : Task) (question : Nat)
  | continued (task : Task) (attempt : Nat) (running : Nat) (slots : Nat)
  | throttle (task : Task) (slots : Nat)
  | deferred (task : Task) (cause : Option DeferralCause)
  | result (result : TaskResult) (attempt : Nat)
  | ended (result : TaskResult) (attempt : Nat)
  | finished (result : TaskResult)
  deriving Repr

/-- The queue's record. `queued`: in the order of arrival, a retry first. `known`: the ids
it was given. `inflight`: the keys of the tasks it accepted and has not finished
(`_inflight_keys`): queued, running, taken out of the queue to be deferred, or with a result
that waits to finish. `log`: what it reported, the latest first. -/
structure QueueState where
  queued : List QueueEntry := []
  running : List QueueEntry := []
  known : List String := []
  nextSeq : Nat := 0
  inflight : List Key := []
  doneKeys : List Key := []
  settling : List Settling := []
  throttledUntil : Option Time := none
  consecThrottled : Nat := 0
  log : List QueueEvent := []
  deriving Repr

/-- How a running task ended, as its runner returns it. `question`: of the stop `asked`, the
number of the question whose answer the attempt waits for. -/
structure Outcome where
  ok : Bool
  stop : Stop
  cause : Option DeferralCause := none
  retryable : Bool := true
  question : Nat := 0
  deriving Repr

namespace QueueState

def report (s : QueueState) (event : QueueEvent) : QueueState :=
  { s with log := event :: s.log }

/-- Whether a task with this id is queued. -/
def isQueued (s : QueueState) (id : String) : Bool :=
  s.queued.any (·.task.id == id)

/-- How many results the queue has finished (`_finished`). -/
def finishedCount (s : QueueState) : Nat :=
  s.log.countP fun
    | .finished _ => true
    | _ => false

/-- Put a result among those waiting to finish (`_settle`, while a drain is under way). -/
def push (s : QueueState) (result : TaskResult) (attempt : Nat) : QueueState :=
  { s with settling := s.settling ++ [{ result := result, attempt := attempt }] }

/-- Take the task with this id out of the queue (`_dequeue`). -/
def dequeue (s : QueueState) (id : String) : QueueState :=
  { s with queued := s.queued.filter (·.task.id != id) }

/-- The tasks that hold what makes a task exclusive, their claims and their conflicts
(`_holding`): those that run, then the queued tasks whose attempt goes on
(`QueueEntry.question`), which wait for an answer or were woken and did not run again. -/
def holding (s : QueueState) : List QueueEntry :=
  s.running ++ s.queued.filter (·.question.isSome)

/-- How many tasks that run or whose attempt goes on hold `name` (`_held`). -/
def held (s : QueueState) (name : String) : Nat :=
  s.holding.countP (·.task.claims.contains name)

/-- How many running tasks are of `kind`. -/
def runningOf (s : QueueState) (kind : Kind) : Nat :=
  s.running.countP (·.task.kind == kind)

/-- The queued tasks that name `key` in `after` (`_successors`). -/
def successors (s : QueueState) (key : Key) : List QueueEntry :=
  s.queued.filter (·.task.after.contains key)

end QueueState

/-! ## Launch conditions -/

/-- The run's own time box as a queue is made with it (`WorkQueue.__init__`, `QueueConfig.timeBox`):
its deadline is `deadlineS` after `countsFrom`, the start the run's deadline counts from
(`started_at`). -/
def runBox (countsFrom : Time) (deadlineS slackS : Duration) : TimeBox where
  deadlineAt := countsFrom + deadlineS
  deadlineS := deadlineS
  slackS := slackS

/-- The end of the run's grace window as a queue is made with it (`hard_stop_at`,
`QueueConfig.hardStopAt`): `graceS` after the later of the run's deadline and `began`, the clock's
reading as the queue is made, as the invocation begins. An invocation that begins past the deadline
has a whole grace window, from its start, for the tasks of its shield boxes. -/
def hardStop (countsFrom began : Time) (deadlineS graceS : Duration) : Time :=
  max (countsFrom + deadlineS) began + graceS

/-- Whether a task was created in a shield box (`_shielded`). -/
def shielded (task : Task) : Bool :=
  task.timeBoxes.any (·.shield)

/-- Of some boxes, outermost first, those from the innermost shield box on (`_boxes`); all of them
when none is a shield box. -/
def fromShield : List TimeBox → List TimeBox
  | [] => []
  | box :: rest => if rest.any (·.shield) then fromShield rest else box :: rest

/-- Every time box whose deadline a task is held to, outermost first (`_boxes`): the run's and its
flow calls'. A task of a shield box is held to that box and the boxes inside it, and to the run's
grace window, not to the run's deadline (`closed`). -/
def boxes (cfg : QueueConfig) (task : Task) : List TimeBox :=
  if shielded task then fromShield task.timeBoxes else cfg.timeBox.toList ++ task.timeBoxes

/-- The first of some boxes, outermost first, whose deadline passed, as the deferral it makes
(`_closed`). -/
def closedBy (now : Time) : List TimeBox → Option Deferral
  | [] => none
  | box :: rest =>
    if now ≥ box.deadlineAt then some { cause := { cause := "deadline", timeBox := box.name } }
    else closedBy now rest

/-- Why a task may no longer launch (`_closed`): a task of a shield box, from the end of the run's
grace window on; any task, past the deadline of a box it is held to (`boxes`), the outermost
first. -/
def closed (cfg : QueueConfig) (now : Time) (task : Task) : Option Deferral :=
  match cfg.hardStopAt with
  | some stop =>
    if shielded task ∧ now ≥ stop then some { cause := { cause := "grace_window" } }
    else closedBy now (boxes cfg task)
  | none => closedBy now (boxes cfg task)

/-- The box, of those in their endgame, with the earliest deadline (`_endgame_box`); the
first of them when two share it. -/
def endgameBox (cfg : QueueConfig) (now : Time) (task : Task) : Option TimeBox :=
  ((boxes cfg task).filter fun box => now ≥ box.deadlineAt - box.slackS).foldl
    (fun best box =>
      match best with
      | none => some box
      | some b => if box.deadlineAt < b.deadlineAt then some box else some b)
    none

/-- Whether the slots are halved now. -/
def throttled (now : Time) (s : QueueState) : Bool :=
  match s.throttledUntil with
  | some till => decide (now < till)
  | none => false

/-- The current concurrency cap (`slots`): halved while throttled. -/
def slots (cfg : QueueConfig) (now : Time) (s : QueueState) : Nat :=
  if throttled now s then max 1 (cfg.maxConcurrent / 2) else cfg.maxConcurrent

/-- Its dependencies are done, it is not waiting for a retry, and it waits for no answer
(`_startable`). -/
def startable (now : Time) (s : QueueState) (e : QueueEntry) : Bool :=
  e.task.after.all (s.doneKeys.contains ·)
    && (match e.notBefore with
      | some t => decide (now ≥ t)
      | none => true)
    && !e.waits

/-- No task that runs or whose attempt goes on conflicts with it (a part of `_free`). -/
def apart (env : QueueEnv) (s : QueueState) (task : Task) : Bool :=
  s.holding.all fun r => ! env.conflicts task r.task

/-- A place under its kind's cap (a part of `_free`): fewer running tasks of its kind than the
cap. A task that waits for an answer holds no place under it. -/
def underCap (env : QueueEnv) (s : QueueState) (task : Task) : Bool :=
  match env.kindCap task with
  | some cap => decide (s.runningOf task.kind < cap)
  | none => true

/-- What a task needs is free (`_free`): a place under its kind's cap, every name it
claims, and no task that runs or whose attempt goes on that it conflicts with. -/
def free (env : QueueEnv) (s : QueueState) (task : Task) : Bool :=
  underCap env s task
    && task.claims.all (fun name => decide (s.held name < (env.capacity name).allowed (s.held name)))
    && apart env s task

/-- What a queued task needs to run is free (`_fits`): for a task whose attempt goes on, a place
under its kind's cap, for it holds its claims and its conflicts; for any other, what it needs
(`free`). -/
def fits (env : QueueEnv) (s : QueueState) (e : QueueEntry) : Bool :=
  if e.question.isSome then underCap env s e.task else free env s e.task

/-- It could start with nothing else running (`_possible`): no cap of 0 and no capacity
that is the number 0 stands in its way. A capacity that is asked is none: what it answers
while other tasks run says nothing of then. A conflict is none: it is with a running task. -/
def possible (env : QueueEnv) (task : Task) : Bool :=
  (match env.kindCap task with
    | some cap => decide (cap > 0)
    | none => true)
    && task.claims.all fun name =>
      match env.capacity name with
      | .number n => decide (n > 0)
      | .asked _ => true

/-- Whether starting `task` takes what `head` still needs (`_takes`): the last place on a
name both claim, or the last place under their kind's cap; or `head` may not start while
`task` runs. -/
def takes (env : QueueEnv) (s : QueueState) (task head : Task) : Bool :=
  (task.claims.any fun name =>
      head.claims.contains name
        && decide (s.held name + 1 ≥ (env.capacity name).allowed (s.held name)))
    || (match env.kindCap head with
      | some cap => task.kind == head.kind && decide (s.runningOf head.kind + 1 ≥ cap)
      | none => false)
    || env.conflicts head task

/-! ## The order -/

/-- A task's expected time (`_known_est`): its own, else the callback's. -/
def knownEst (env : QueueEnv) (task : Task) : Option Duration :=
  match task.estimateS with
  | some est => some est
  | none => env.estimate task

def est (env : QueueEnv) (task : Task) : Duration :=
  (knownEst env task).getD defaultEstimateS

/-- The largest of `xs`, 0 when there is none. -/
def maxOf (xs : List Duration) : Duration :=
  xs.foldl max 0

/-- Bottom level (`_blevel`): a task's estimate plus the longer of the longest path through
the queued tasks after it and its `tailS`. A task whose key is already on the path (`path`)
adds nothing, so the value is defined when `after` has a cycle too. `depth` bounds the
path: the number of queued tasks is enough. -/
def blevelWithin (env : QueueEnv) (s : QueueState) : Nat → List Key → Task → Duration
  | 0, _, task => est env task + max 0 (task.tailS.getD 0)
  | depth + 1, path, task =>
    let after := (s.successors task.key).filter fun e => ! (task.key :: path).contains e.task.key
    est env task
      + max (maxOf (after.map fun e => blevelWithin env s depth (task.key :: path) e.task))
          (task.tailS.getD 0)

def blevel (env : QueueEnv) (s : QueueState) (task : Task) : Duration :=
  blevelWithin env s s.queued.length [] task

/-- It has waited since its dependencies were done for `overdueS` or longer (`_overdue`). -/
def overdue (cfg : QueueConfig) (now : Time) (e : QueueEntry) : Bool :=
  match e.readySince with
  | some since => decide (now - since ≥ cfg.overdueS)
  | none => false

/-- Whether the first list comes before the second, or is equal to it: the order of the
code's tuples. -/
def lexLe : List Int → List Int → Bool
  | [], _ => true
  | _ :: _, [] => false
  | a :: as, b :: bs => if a < b then true else if b < a then false else lexLe as bs

/-- What a queued task is ordered by (`_order`): first the tasks in a time box's endgame,
the smallest bottom level first; then the overdue tasks, the
longest waiting first; then the highest bottom level. In each, the highest priority breaks
a tie, then arrival. -/
def orderKey (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState)
    (e : QueueEntry) : List Int :=
  let level := blevel env s e.task
  match endgameBox cfg now e.task with
  | some _ =>
    [0, level, -e.task.priority, e.seq]
  | none =>
    if overdue cfg now e then [1, e.readySince.getD 0, -level, -e.task.priority, e.seq]
    else [2, 0, -level, -e.task.priority, e.seq]

/-- The chance, in percent, that a task and the work after it end within `left`
(`_finish_chance`): from the callback when the task carries no estimate, else 100 or 0
from its estimate; `none` when nothing knows the task. -/
def finishChance (env : QueueEnv) (s : QueueState) (task : Task) (left : Duration) : Option Nat :=
  let after := maxOf ((s.successors task.key).map fun e => blevel env s e.task)
  let asked := if task.estimateS.isNone then env.finishChance task left after else none
  match asked with
  | some chance => some chance
  | none =>
    match knownEst env task with
    | none => none
    | some known => some (if known + max after (task.tailS.getD 0) ≤ left then 100 else 0)

/-- Why a task is late under one of its boxes (`_late`): the first box, in whose endgame it
is before the deadline, that its finish chance falls short under. -/
def lateBy (env : QueueEnv) (now : Time) (s : QueueState) (task : Task) :
    List TimeBox → Option Deferral
  | [] => none
  | box :: rest =>
    let left := box.deadlineAt - now
    if left ≤ 0 ∨ now < box.deadlineAt - box.slackS then
      lateBy env now s task rest
    else
      match finishChance env s task left with
      | some chance =>
        if chance < finishChancePct then
          some { cause := { cause := "cannot_finish", needS := some (blevel env s task),
                            leftS := some left, timeBox := box.name } }
        else lateBy env now s task rest
      | none => lateBy env now s task rest

/-- The late tasks, by id, each with its deferral (`_late`): of the tasks that would begin an
attempt, for the endgame does not displace one that goes on. -/
def lateTasks (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState) :
    List (String × Deferral) :=
  s.queued.filterMap fun e =>
    if e.question.isNone && startable now s e then
      (lateBy env now s e.task (boxes cfg e.task)).map fun why => (e.task.id, why)
    else none

/-! ## Finishing -/

/-- Ask `skip` about each of `tasks` that waits for its fingerprint until it starts, is
queued, was not asked, has started no attempt, and whose dependencies are done
(`_skip_startable`): one that `skip` accepts leaves the queue and waits to finish as
`skipped`. -/
def skipStartable (env : QueueEnv) (s : QueueState) : List String → QueueState
  | [] => s
  | id :: rest =>
    match s.queued.find? (·.task.id == id) with
    | none => skipStartable env s rest
    | some e =>
      if e.task.fingerprintAtStart ∧ ¬ e.asked ∧ e.attempt = 0
          ∧ e.task.after.all (s.doneKeys.contains ·) then
        let started := env.started e.task
        if env.skip started then
          skipStartable env ((s.dequeue id).push (TaskResult.skipped started) 0) rest
        else
          skipStartable env
            { s with queued := s.queued.map fun q => if q.task.id == id then { q with asked := true } else q }
            rest
      else skipStartable env s rest

/-- Queue one task (`add`), while a drain is under way: whether it was accepted. A task
whose id is known is left; one whose key is in flight is refused; one that `skip` accepts
waits to finish as `skipped`. -/
def addCore (env : QueueEnv) (s : QueueState) (task : Task) : QueueState × Bool :=
  if s.known.contains task.id then (s, false)
  else
    let seq := s.nextSeq
    let s := { s with known := task.id :: s.known, nextSeq := seq + 1 }
    if s.inflight.contains task.key then (s.report (.duplicateKeyRefused task), false)
    else
      let s := { s with inflight := task.key :: s.inflight }.report (.queued task)
      if ¬ task.fingerprintAtStart ∧ env.skip task then
        (s.push (TaskResult.skipped task) 0, true)
      else
        let s := { s with queued := s.queued ++ [{ task := task, seq := seq }] }
        (skipStartable env s [task.id], true)

/-- Queue follow-up work (`extend`), while a drain is under way: a task refused for its key
waits to finish as `duplicate_key`. -/
def extendCore (env : QueueEnv) (s : QueueState) : List Task → QueueState
  | [] => s
  | task :: rest =>
    if s.known.contains task.id then extendCore env s rest
    else
      match addCore env s task with
      | (s, true) => extendCore env s rest
      | (s, false) => extendCore env (s.push (TaskResult.duplicateKey task) 0) rest

/-- A finished task's key is done and no longer in flight (a part of `_finish`), unless the
result is a refused duplicate's, whose key is the other task's. -/
def markDone (s : QueueState) (result : TaskResult) : QueueState :=
  if result.stop == Stop.duplicateKey then s
  else
    { s with
      inflight := s.inflight.filter (· != result.task.key)
      doneKeys := if s.doneKeys.contains result.task.key then s.doneKeys else result.task.key :: s.doneKeys }

/-- Report a task's end (a part of `_finish`): `ended` for a task that launched, or was
skipped or cancelled, and `finished`, the call of `follow_up`, for every task. -/
def reportEnd (s : QueueState) (p : Settling) : QueueState :=
  let s := if p.result.stop == Stop.duplicateKey ∨ p.result.stop == Stop.deferred then s
    else s.report (.ended p.result p.attempt)
  s.report (.finished p.result)

/-- Close one task (`_finish`): its key is done (`markDone`), its end is reported
(`reportEnd`), its follow-ups are queued, and the queued tasks after it may be skipped
now. -/
def finishOne (env : QueueEnv) (s : QueueState) (p : Settling) : QueueState :=
  let s := reportEnd (markDone s p.result) p
  let s := extendCore env s (env.followUp p.result)
  if p.result.stop == Stop.duplicateKey then s
  else skipStartable env s ((s.successors p.result.task.key).map (·.task.id))

/-- Finish the results that wait, and those their follow-ups add (`_settle`), at most `fuel`
of them. -/
def drain (env : QueueEnv) : Nat → QueueState → QueueState
  | 0, s => s
  | fuel + 1, s =>
    match s.settling with
    | [] => s
    | p :: rest => drain env fuel (finishOne env { s with settling := rest } p)

/-- Finish a result now (`_settle`, with no drain under way). -/
def settle (env : QueueEnv) (s : QueueState) (result : TaskResult) (attempt : Nat) : QueueState :=
  drain env env.fuel (s.push result attempt)

/-- A queued task is not launched (`_defer`): reported as deferred, then finished as such.
The task has left the queue. -/
def defer (env : QueueEnv) (s : QueueState) (task : Task) (why : Deferral) : QueueState :=
  settle env (s.report (.deferred task (some why.cause))) (TaskResult.deferred task why) 0

def deferEach (env : QueueEnv) (s : QueueState) : List (Task × Deferral) → QueueState
  | [] => s
  | (task, why) :: rest => deferEach env (defer env s task why) rest

/-- Take each of `tasks` out of the queue, then defer them one by one. -/
def deferAll (env : QueueEnv) (s : QueueState) (tasks : List (Task × Deferral)) : QueueState :=
  deferEach env (tasks.foldl (fun s tw => s.dequeue tw.1.id) s) tasks

/-! ## What the queue is told -/

/-- Queue one task (`add`). -/
def add (env : QueueEnv) (s : QueueState) (task : Task) : QueueState × Bool :=
  let (s, accepted) := addCore env s task
  (drain env env.fuel s, accepted)

/-- Queue tasks (`extend`), each finished as far as it goes before the next. -/
def extend (env : QueueEnv) (s : QueueState) : List Task → QueueState
  | [] => s
  | task :: rest =>
    if s.known.contains task.id then extend env s rest
    else
      match add env s task with
      | (s, true) => extend env s rest
      | (s, false) => extend env (settle env s (TaskResult.duplicateKey task) 0) rest

/-- Cancel the task of `key` (`cancel`): whether one was queued or running. One queued
finishes `cancelled` now; one running is marked, and is not retried. A queued task whose attempt
goes on (`QueueEntry.question`) ends that attempt: the runner ends it without a launch and gives
its launches (`runner.end_asked`), and its result, with the stop `cancelled`, is the attempt's
(`result` with its number), as at the end of a run. -/
def cancel (env : QueueEnv) (s : QueueState) (key : Key) : QueueState × Bool :=
  match s.queued.find? (·.task.key == key) with
  | some e =>
    let result := TaskResult.cancelled e.task
    (settle env ((s.dequeue e.task.id).report (.result result e.attemptOn)) result e.attempt, true)
  | none =>
    if s.running.any (·.task.key == key) then
      ({ s with running := s.running.map fun r =>
          if r.task.key == key then { r with cancelled := true } else r }, true)
    else (s, false)

/-! ## A pass -/

/-- Defer every queued task that a time box no longer lets launch (`_defer_closed`), but a task
whose attempt goes on: a box decides whether an attempt may begin. -/
def deferClosed (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState) : QueueState :=
  deferAll env s (s.queued.filterMap fun e =>
    if e.question.isSome then none else (closed cfg now e.task).map fun why => (e.task, why))

/-- Each task's wait starts when a pass first finds its dependencies done. -/
def markReady (now : Time) (s : QueueState) : QueueState :=
  { s with queued := s.queued.map fun e =>
      if e.readySince.isNone ∧ startable now s e then { e with readySince := some now } else e }

/-- The pass's memory as it goes down the order: the first task that could not start for
what it needs, whether the starvation guard holds its place, and how many tasks the pass
started. -/
structure Sweep where
  head : Option Task := none
  guarded : Bool := false
  started : Nat := 0

/-- Go down the order (`_start_ready`'s loop). Each task still queued starts when a slot is
free, no box closed it, its dependencies are done, what it needs is free, the starvation
guard does not hold it back and the runner does not defer it. A task whose attempt goes on runs
again when a slot is free, its answer came and its kind's cap has room (`fits`): it goes on with
its attempt (`continued`), the task it was, and no box, guard or deferral stands in its way. Any
other starts a new attempt. A task whose fingerprint is complete only as it starts takes the
fingerprint the runner gives (`started`) at its first attempt only: a retry starts with the
fingerprint of that first start, so every attempt of the task in the invocation has one fingerprint.
When every slot is taken and the pass started a task, the late tasks it did not reach are deferred. -/
def sweep (cfg : QueueConfig) (env : QueueEnv) (now : Time) (late : List (String × Deferral)) :
    List QueueEntry → Sweep → QueueState → QueueState
  | [], _, s => s
  | e :: rest, w, s =>
    if s.running.length ≥ slots cfg now s then
      if w.started > 0 then
        let ids := (e :: rest).map (·.task.id)
        deferAll env s (s.queued.filterMap fun q =>
          if ids.contains q.task.id then (late.lookup q.task.id).map fun why => (q.task, why) else none)
      else s
    else
      match s.queued.find? (·.task.id == e.task.id) with
      | none => sweep cfg env now late rest w s
      | some e =>
        if e.question.isNone ∧ (closed cfg now e.task).isSome then sweep cfg env now late rest w s
        else if ¬ startable now s e then sweep cfg env now late rest w s
        else if ¬ fits env s e then
          match w.head with
          | none =>
            sweep cfg env now late rest
              { w with head := some e.task, guarded := overdue cfg now e && possible env e.task } s
          | some _ => sweep cfg env now late rest w s
        else if e.question.isNone ∧ w.guarded ∧ (w.head.map (takes env s e.task)).getD false then
          sweep cfg env now late rest w s
        else
          match (if e.question.isSome then none else env.deferral e.task) with
          | some why => sweep cfg env now late rest w (defer env (s.dequeue e.task.id) e.task why)
          | none =>
            let task := if e.task.fingerprintAtStart ∧ e.question.isNone ∧ e.attempt = 0 then env.started e.task
              else e.task
            let attempt := if e.question.isSome then e.attempt else e.attempt + 1
            let s := s.dequeue e.task.id
            let s := s.report (if e.question.isSome then .continued task attempt (s.running.length + 1) (slots cfg now s)
              else .start task attempt (s.running.length + 1) (slots cfg now s))
            let s := { s with running := s.running ++
              [{ e with task := task, attempt := attempt, readySince := none, notBefore := none }] }
            sweep cfg env now late rest { w with started := w.started + 1 } s

/-- Whether `a` comes before `b` in the order, or with it. -/
def orderLe (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState)
    (a b : QueueEntry) : Bool :=
  lexLe (orderKey cfg env now s a) (orderKey cfg env now s b)

/-- One pass (`_start_ready`) at `now`: defer what a time box closed, then go down the
order, the late tasks last. -/
def pass (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState) : QueueState :=
  let s := markReady now (deferClosed cfg env now s)
  let late := lateTasks cfg env now s
  let order := s.queued.mergeSort (orderLe cfg env now s)
  let isLate := fun (e : QueueEntry) => (late.lookup e.task.id).isSome
  sweep cfg env now late (order.filter (! isLate ·) ++ order.filter isLate) {} s

/-! ## A task ends -/

/-- Count a result toward the throttle (a part of `_on_done`): the second result in a row
whose stop is one to throttle on halves the slots for `throttleS`, unless they are halved
already; a result with any other stop ends the row. -/
def countThrottle (cfg : QueueConfig) (now : Time) (task : Task) (stop : Stop) (s : QueueState) :
    QueueState :=
  if cfg.throttleOn.contains stop then
    let s := { s with consecThrottled := s.consecThrottled + 1 }
    if s.consecThrottled ≥ 2 ∧ ¬ throttled now s then
      let s := { s with throttledUntil := some (now + cfg.throttleS) }
      s.report (.throttle task (slots cfg now s))
    else s
  else { s with consecThrottled := 0 }

/-- A running task ends with `outcome` (`_on_done`), at `now`. An `asked` outcome of a task
that was not cancelled ends no attempt: the task is queued again, first, waiting for the answer
to the outcome's question. An `asked` outcome of a task cancelled while it ran ends the attempt
through the runner, as `cancel` ends one that waits: its result has the stop `cancelled`. A
`deferred` outcome
finishes as a deferral. Else the result is recorded, two throttled results in a row halve
the slots for `throttleS`, and the task is queued again, first, after `waitS`, when its
stop is one to retry, the result is retryable, it started one attempt, no box of its is
past its deadline, and it was not cancelled; its next start is of a new attempt. Else it
finishes. -/
def done (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState) (id : String)
    (outcome : Outcome) (waitS : Duration) : QueueState :=
  match s.running.find? (·.task.id == id) with
  | none => s
  | some e =>
    let s := { s with running := s.running.filter (·.task.id != id) }
    if outcome.stop == Stop.asked ∧ ¬ e.cancelled then
      let s := s.report (.asked e.task outcome.question)
      { s with
        queued := { e with question := some outcome.question, answered := false, notBefore := none, readySince := none }
          :: s.queued }
    else
    let result : TaskResult :=
      { task := e.task, ok := outcome.ok && outcome.stop != Stop.asked,
        stop := if outcome.stop == Stop.asked then Stop.cancelled else outcome.stop, cause := outcome.cause,
        retryable := outcome.retryable }
    if outcome.stop == Stop.deferred then
      settle env (s.report (.deferred e.task outcome.cause)) result e.attempt
    else
      let s := countThrottle cfg now e.task outcome.stop (s.report (.result result e.attempt))
      let pastADeadline := (boxes cfg e.task).any fun box => decide (now ≥ box.deadlineAt)
      if cfg.retryOn.contains outcome.stop ∧ outcome.retryable ∧ e.attempt < 2 ∧ ¬ pastADeadline
          ∧ ¬ e.cancelled then
        let s := s.report (.retry e.task outcome.stop waitS)
        { s with
          queued := { e with notBefore := some (now + waitS), readySince := none, question := none, answered := false }
            :: s.queued }
      else settle env s result e.attempt

/-- The run appended an answer to question `question` of the task of `key` to the task's notices
(`answered`): a queued task of the key that waits for that answer no longer waits. -/
def wake (s : QueueState) (key : Key) (question : Nat) : QueueState :=
  { s with queued := s.queued.map fun e =>
      if e.task.key == key && e.question == some question then { e with answered := true } else e }

/-! ## The loop -/

/-- Whether only what the tasks whose attempt goes on hold keeps a queued task from beginning an
attempt (`_held_by_waiting`): its dependencies are done, and what it needs is free of the running
tasks alone, but not of the tasks whose attempt goes on, which hold a claim it needs or conflict
with it. -/
def heldByWaiting (env : QueueEnv) (s : QueueState) (e : QueueEntry) : Bool :=
  e.question.isNone && e.task.after.all (s.doneKeys.contains ·)
    && free env { s with queued := [] } e.task && !free env s e.task

/-- Go down the order as a pass would, beginning nothing, and list each task the starvation guard
holds back, by id, with the task it holds a place for (`sweep`'s guard). -/
def guardWalk (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState) :
    List QueueEntry → Sweep → List (String × Task)
  | [], _ => []
  | e :: rest, w =>
    if e.question.isNone ∧ (closed cfg now e.task).isSome then guardWalk cfg env now s rest w
    else if ¬ startable now s e then guardWalk cfg env now s rest w
    else if ¬ fits env s e then
      match w.head with
      | none =>
        guardWalk cfg env now s rest { w with head := some e.task, guarded := overdue cfg now e && possible env e.task }
      | some _ => guardWalk cfg env now s rest w
    else
      match w.head with
      | some head =>
        if e.question.isNone ∧ w.guarded ∧ takes env s e.task head then
          (e.task.id, head) :: guardWalk cfg env now s rest w
        else guardWalk cfg env now s rest w
      | none => guardWalk cfg env now s rest w

/-- The tasks the starvation guard would hold back in a pass at `now`, each with the task it holds
a place for (`_guard_holds`): of the queue the pass marks, in the pass's order. -/
def guardHolds (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState) : List (String × Task) :=
  let s := markReady now s
  let late := lateTasks cfg env now s
  let order := s.queued.mergeSort (orderLe cfg env now s)
  let isLate := fun (e : QueueEntry) => (late.lookup e.task.id).isSome
  guardWalk cfg env now s (order.filter (! isLate ·) ++ order.filter isLate) {}

/-- Whether the starvation guard holds a queued task back for a task that only what the tasks
whose attempt goes on hold keeps back (`heldByWaiting`). -/
def guardedByWaiting (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState) (e : QueueEntry) : Bool :=
  (guardHolds cfg env now s).any fun held =>
    held.1 == e.task.id && s.queued.any fun h => h.task.id == held.2.id && heldByWaiting env s h

/-- Whether nothing but answers may let a queued task start (`_waits_for_answers`): a queued task
waits for an answer, and each queued task waits for an answer, or for a task it comes after, or
only what the tasks whose attempt goes on hold keeps it from beginning an attempt
(`heldByWaiting`), or the starvation guard holds it back for such a task (`guardedByWaiting`). A
task that could begin an attempt now keeps the queue from waiting for answers. -/
def waitsForAnswers (cfg : QueueConfig) (env : QueueEnv) (now : Time) (s : QueueState) : Bool :=
  s.queued.any (·.waits) && s.queued.all fun e =>
    e.waits || !e.task.after.all (s.doneKeys.contains ·) || heldByWaiting env s e
      || guardedByWaiting cfg env now s e

/-- When the next retry wait ends, if a queued task waits for one (`_sleep_until_retry`). -/
def nextRetry (now : Time) (s : QueueState) : Option Time :=
  (s.queued.filterMap fun e => e.notBefore.filter fun t => decide (t > now)).foldl
    (fun best t =>
      match best with
      | none => some t
      | some b => some (min b t))
    none

/-- Nothing runs and a pass could start nothing (`_give_up`): the queued tasks that nothing
can launch are deferred, each with its cause (`giveUpList`). One names a key in `after` that is
neither done nor in flight (`dependency_not_queued`); one whose dependencies are done finds no room
with nothing running, counting no task whose attempt goes on (`no_capacity`). A task that only
waits for one of them stays queued. With no such task, every queued task waits for another, and all
are deferred (`dependency_cycle`), but those only the tasks whose attempt goes on keep back
(`heldByWaiting`). A task whose attempt goes on is never given up: the loop waits for its answer,
and the run's close answers it (`waitsForAnswers`). -/
def giveUpList (env : QueueEnv) (s : QueueState) : List (Task × Deferral) :=
  let stuck := fun (e : QueueEntry) =>
    let waitsFor := e.task.after.filter fun key => ! s.doneKeys.contains key
    if waitsFor.any fun key => ! s.inflight.contains key then
      some ({ cause := { cause := "dependency_not_queued" } } : Deferral)
    else if waitsFor.isEmpty && ! free env { s with queued := [] } e.task then
      some { cause := { cause := "no_capacity" } }
    else none
  let why := fun (e : QueueEntry) =>
    if s.queued.all fun q => q.question.isSome || (stuck q).isNone then
      if heldByWaiting env s e then none else some ({ cause := { cause := "dependency_cycle" } } : Deferral)
    else stuck e
  s.queued.filterMap fun e => if e.question.isSome then none else (why e).map (e.task, ·)

def giveUp (env : QueueEnv) (s : QueueState) : QueueState :=
  deferAll env s (giveUpList env s)

/-- What the loop of `run_async` does once a pass took the queue from `before` to `after`, with
the callbacks' answers `env`.
`again`: the pass finished a task, so it makes another pass. `wait`: tasks run. `retryAt`:
nothing runs and a queued task waits for its retry. `answers`: nothing runs, no retry is waited for, and nothing but answers may let a queued task
start (`waitsForAnswers`), or every queued task's attempt goes on: it waits for the run to tell
it of an answer (`wake`). `giveUp`: nothing runs, the pass started and finished nothing, no retry
is waited for, more than answers keeps the queued tasks from starting, and a queued task would
begin an attempt that more than the tasks whose attempt goes on keeps back: it defers what nothing
can launch (`giveUp`), and makes another pass. `stop`:
nothing is queued or running. -/
inductive AfterPass where
  | again
  | wait
  | retryAt (t : Time)
  | answers
  | giveUp
  | stop
  deriving Repr

def afterPass (cfg : QueueConfig) (env : QueueEnv) (now : Time) (before after : QueueState) : AfterPass :=
  if after.finishedCount ≠ before.finishedCount then .again
  else if ¬ after.running.isEmpty then .wait
  else if after.queued.isEmpty then .stop
  else
    match nextRetry now after with
    | some t => .retryAt t
    | none =>
      if waitsForAnswers cfg env now after then .answers
      else if after.queued.any (fun e => e.question.isNone && !heldByWaiting env after e) then .giveUp
      else .answers

end Contraagent
