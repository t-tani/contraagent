import Contraagent.Dispatch.Flow
import Contraagent.Runs.Emitted
import Contraagent.Runs.Notices

/-!
# What a resume skips

What `resume_skip` and `rerun_reason` of `src/contraagent/_internal/execution/run.py`
decide: whether a resumed run skips a task, given each key's last journal row, and why it
runs again a task that an earlier attempt finished. And what the run records, through
`record_attempt`, of an attempt that a later resume reads: the journal row of the attempt
(`recordAttempt`), the counts of the emitted rows that the resume reads (`emittedCounts`),
and the result that the resume gives the flow driver for a task it skips
(`skippedResult`).

A finished attempt's result is final: a resume skips a task whose last row is ok and not
`partial`, with the fingerprint the task is judged by, whose output still reads and whose
emitted rows are complete, whatever notices and answers its life was handed, by a person or by
flow code. Those are part of the attempt's record, the
task's notices log, and not inputs that the resume compares with the task's: the fingerprint
taken as the task starts holds its params, its input files and its outside state, and nothing
the task was sent while it ran. Flow code that runs again on the resume sends its notices and
answers again; once the queue reported the skip, they reach a life that ended, so they are
refused and recorded, or given the ticket of the notice of their id that the recorded life holds,
and handed to no session (`Reachable.skipped_sends_unhanded` of
`Pipeline/Pipeline/Asks.lean`), and the flow reads the same results and rows as before.

A task's life is the task in one invocation of the run: its rows, questions and notices belong to
it. Its notices log numbers it (`Notices.life`), and as the task first starts in the invocation, a
task whose kind emits rows or asks questions begins the life of that number in its emitted rows log
(`beginRows`, `Emitted.begin`). The run carries the log's current life into the new one when the
task's `on_resume` is `keep` and that life began with the fingerprint the task starts with
(`carries`): the rows the life holds are copied first into the new life (`Emitted.carry`), so a
session of the task is told them and the flow driver is given them again, and the task goes on from
them as a new attempt goes on in one invocation. How the life ended, and what it was handed, do not
count. A task whose `on_resume` is `startOver` or `runAgain` carries nothing: it starts over.

A task that emits rows writes, as it ends, the `ended` row of its life in its emitted rows
log, before its result reaches the flow driver, and its journal row names that life. A
resume that skips the task gives the flow driver the number of rows of that life, as its
`ended` row holds it (`Emitted.countOf`), so the flow code gets the rows that were
recorded, and where each of its questions came among them (`Emitted.asksAfterOf`), so the flow
code gets the questions that were recorded, in the order the task sent them. A life with no `ended`
row (a write was cut, the disk was full, or the life never began) gives no count, so a task whose
row names such a life is not skipped.

As the run records an attempt's journal row, it reads the task's notices log as it is at that
moment: whether flow code sent the current life of the task a notice (`Notices.notified`), a
fact the row records for the monitor, which no resume reads, and the life (`Notices.life`), which
the row names. A task whose kind emits rows and whose life could not begin does not start
(`Run._begin_life`, `NotStarted`): its row is a `launch_failed`, whose life its emitted rows log
does not hold.

A resume may start a task whose in-flight marker an earlier invocation left with a launch on a
worker whose connection that invocation lost before the worker released it. The marker holds until
when a process of that launch may run on the worker's host (`lost`, `Run._note_lost`), and the
resume starts the task, on whatever route, no earlier (`resumeStart`, `Run._wait_lost`): its runner
waits for that bound, and every other task goes on. `Pipeline/Pipeline/Workers.lean` proves that the
launch is over then (`HostPlay.LaunchOver.resumed`).

Each run start writes the starts the run keeps (`Run._open`, `RunStarts.opened`): the start of this
invocation, the run's first start, kept by every resume of it, and the first start of its chain of
runs, the run and the runs it resumes from, each from the one before (`resume_from`): a run that
resumes from another takes that run's chain start, and its own first start is its own. The run's
deadline counts from one of the three, as `deadline_from` chooses (`DeadlineFrom`,
`RunStarts.countsFrom`); `Execution/Run/Starts.lean` proves which.

Left out: the run itself (its lock, its files, its queue and its records); a start in `run.json`
that does not read, which the run replaces with the start it would write with none; the fields of a
journal row that a resume does not read, but `notified`; the order in which the run records a row and
writes the task's other logs; and the text of a reason, which `RerunReason` holds as data. The
digest of a fingerprint is asked of `ResumeEnv.fingerprintOf`: the specification does not
work out SHA-256.
-/

namespace Contraagent

/-- What a resume reads of a key's last journal row (`JournalRow`), and `notified`, which the
row records and no resume reads. `outputOfAfter`: for a
task that fills in another task's file, the digest of the file as the attempt left it;
`outputOfFile`: that file. Both are empty for any other task. `notified`: whether flow code
sent at least one notice, an answer included, to the life of the task that the attempt belongs
to; the notices a person sent do not count. The monitor shows it. `attemptId`: the row's own id
(`attempt_id`, a `uuid4` made as the row is made; a row taken over from another run keeps the id of
the row it copies), which names the attempt. `life`: the task's life the attempt belongs to, the
current life of its notices log as the run records the row; `none` for a row of an earlier
release. For a task whose kind emits rows or asks questions, it is also the life of its emitted
rows log that began in the invocation, whose end a resume reads (`emittedKnown`); when that life
could not begin, the log has no life of that number, which a resume reads as rows with no end. The
run reads it of a task a resume skipped, whose notices of flow code take effect in that life
(`PipelineState.noticeLife`). -/
structure JournalRow where
  key : Key
  ok : Bool
  stop : Stop
  fingerprint : String := ""
  fingerprintParts : List (String × String) := []
  outside : String := ""
  outputOfAfter : String := ""
  outputOfFile : String := ""
  notified : Bool := false
  attemptId : String := ""
  life : Option Nat := none
  deriving Repr

/-- What a resume asks outside the journal's last rows. `fingerprintOf kind unit key parts`:
the fingerprint of a task with these parts (`fingerprint_of`). `reads`: whether the task's
output still reads under its output schema. `unfinished`: whether an attempt of the key
began after its last row and did not finish, because the run ended
(`journal.unfinished_keys`). `emits key`: whether the kind of the task of `key` emits rows or
asks questions (`emits`); the default is a run with none. `emittedCount key life`: what the
emitted rows log of the key gives of `life` (`Emitted.countOf`): the number of rows of the life
when it is complete, `none` when it has no `ended` row. The default is a run with no emitted rows
log, in which no life is complete. `asksAfter key life`: what the log gives of the questions of
`life` (`Emitted.asksAfterOf`): where each came among the rows of the life, read as
`emittedCount` is. -/
structure ResumeEnv where
  fingerprintOf : Kind → String → Key → List (String × String) → String
  reads : Task → Bool
  unfinished : Key → Bool := fun _ => false
  emits : Key → Bool := fun _ => false
  emittedCount : Key → Nat → Option Nat := fun _ _ => none
  asksAfter : Key → Nat → Option (List Nat) := fun _ _ => none

/-- Why a resume runs a task again whose last journal row is ok (journal `rerun`). -/
inductive RerunReason where
  /-- An attempt after its last finished one did not finish. -/
  | unfinished
  /-- Its output no longer reads under its output schema. -/
  | unread
  /-- The rows it emitted have no end: their count is not known. -/
  | emittedCut
  /-- The file it fills in is not as the earlier attempts left it. -/
  | refill
  /-- Its kind is declared `on_resume="run_again"`. -/
  | runAgain
  /-- Its last result was `partial`. -/
  | lastPartial
  /-- Its outside state changed, and nothing else of its fingerprint. -/
  | outsideChanged
  /-- Its outside state could not be worked out. -/
  | outsideUnknown
  /-- Its fingerprint changed, and the row or the task holds no parts to name. -/
  | changedUnnamed
  /-- Its fingerprint changed with every part the same: its kind or its unit. -/
  | kindOrUnit
  /-- The flow gave it other params for the same outputs: every task it was given or
  created from was skipped. `parts`: the parts that changed. -/
  | divergence (parts : List String)
  /-- Its fingerprint changed in `parts`. -/
  | changed (parts : List String)
  deriving DecidableEq, Repr

/-- The digest of a part of a fingerprint, by the part's name. -/
def partOf (parts : List (String × String)) (name : String) : Option String :=
  parts.lookup name

/-- A part's place among the parts a reason names: the parts the code knows first, in its
order, then any other, by name. -/
def partRank (name : String) : Nat :=
  (["definition", "params", "input_files", "outside", "output_of"].findIdx? (· == name)).getD 5

/-- Whether part `a` is named before part `b`. -/
def partBefore (a b : String) : Bool :=
  partRank a < partRank b || (partRank a == partRank b && a ≤ b)

/-- The names of the parts whose digest differs between a row and a task, a part either of
them lacks included, in the order a reason names them (`_changed`). -/
def changedParts (row : JournalRow) (task : Task) : List String :=
  let names := (row.fingerprintParts.map (·.1) ++ task.fingerprintParts.map (·.1)).eraseDups
  (names.filter fun name => partOf row.fingerprintParts name != partOf task.fingerprintParts name).mergeSort
    partBefore

/-- Whether a key's last row shows the task finished (`finished_before`): ok and not
`partial`, with the fingerprint `fingerprint`; never for a task whose `on_resume` is `runAgain`. -/
def finishedBefore (row : JournalRow) (task : Task) (fingerprint : String) : Bool :=
  task.onResume != .runAgain && row.stop != Stop.«partial» && row.ok && row.fingerprint == fingerprint

/-- The digests a file may hold when it is as `row`'s attempt left it, or as a task after
it that fills the same file in left it: those reached from what the attempt left, each
task taking the file from the digest it found to the one it left (`_as_left`). `rounds`
bounds the search: the number of rows is enough. -/
def leftDigests (rows : List JournalRow) (file : String) : Nat → List String → List String
  | 0, reached => reached
  | rounds + 1, reached =>
    let next := rows.filterMap fun r =>
      match partOf r.fingerprintParts "output_of" with
      | some found =>
        if r.outputOfFile == file && r.outputOfAfter != "" && reached.contains found
            && ! reached.contains r.outputOfAfter then some r.outputOfAfter
        else none
      | none => none
    leftDigests rows file rounds (reached ++ next.eraseDups)

/-- Whether a file whose digest is `now` is as `row`'s attempt left it, or as a task after
it that fills the same file in left it (`_as_left`). -/
def asLeft (rows : List JournalRow) (row : JournalRow) (now : String) : Bool :=
  if row.outputOfAfter == "" then false
  else (leftDigests rows row.outputOfFile rows.length [row.outputOfAfter]).contains now

/-- Why a resume runs `task` again although its last row is ok (`rerun_reason`), given the
keys the resume has skipped so far. -/
def rerunReason (row : JournalRow) (task : Task) (skipped : List Key) : RerunReason :=
  let changed := changedParts row task
  if task.onResume == .runAgain then .runAgain
  else if row.stop == Stop.«partial» then .lastPartial
  else if task.outside != "" && row.outside != "" && task.outside != row.outside
      && (changed == [] || changed == ["outside"]) then .outsideChanged
  else if task.fingerprintAtStart && task.outside == "" && row.outside != "" then .outsideUnknown
  else if row.fingerprintParts.isEmpty || task.fingerprintParts.isEmpty then .changedUnnamed
  else if changed.isEmpty then .kindOrUnit
  else
    let origin := task.origin.getD {}
    if changed.contains "params" && ! changed.contains "input_files"
        && (origin.givenFrom ++ origin.createdFrom).all (skipped.contains ·) then .divergence changed
    else .changed changed

/-- What a resume has decided so far: the keys it skipped, and why it runs again each
task that an earlier attempt finished, the latest first. -/
structure ResumeState where
  skipped : List Key := []
  reruns : List (Key × RerunReason) := []
  deriving Repr

/-- The task a row is compared with, and the fingerprint the row must hold for a skip
(`resume_skip`). A task that fills in another task's file holds the file's digest in its
fingerprint. When the file is as the earlier attempts left it, the row's own digest of that
part takes its place; when it is not, `none`: the task fills the file in again. -/
def judged (env : ResumeEnv) (rows : List JournalRow) (row : JournalRow) (task : Task) :
    Option (Task × String) :=
  match partOf task.fingerprintParts "output_of" with
  | none => some (task, task.fingerprint)
  | some now =>
    match partOf row.fingerprintParts "output_of" with
    | none => none
    | some recorded =>
      if asLeft rows row now then
        let parts := task.fingerprintParts.map fun part =>
          if part.1 == "output_of" then (part.1, recorded) else part
        some ({ task with fingerprintParts := parts }, env.fingerprintOf task.kind task.unit task.key parts)
      else none

/-- Whether a resume knows how many rows `row`'s attempt emitted, for the task of the key
`key` (`_emitted_known`): always for a task whose kind emits no rows and asks no questions
(`emits`), and for a row that names no life; else when the life the row names is complete. -/
def emittedKnown (env : ResumeEnv) (key : Key) (row : JournalRow) : Bool :=
  !env.emits key || match row.life with
  | none => true
  | some life => (env.emittedCount key life).isSome

/-- Whether a resume skips `task` (`resume_skip`), given each key's last row (`rows`, one
for each key): its row shows it finished, no attempt of it began after that row and did not
finish, its output still reads, and the count of the rows it emitted is known. The row's
`notified` is not read: what the task was sent while it ran is part of its record. A task that
an earlier attempt finished and that is not skipped is noted with why it runs again: an
attempt that the run's end cut first, then an output that does not read, then emitted rows
with no end. So `emittedCut` is noted only for a task that would be skipped otherwise. -/
def resumeSkip (env : ResumeEnv) (rows : List JournalRow) (s : ResumeState) (task : Task) :
    ResumeState × Bool :=
  match rows.find? (·.key == task.key) with
  | none => (s, false)
  | some row =>
    let same := judged env rows row task
    let finished := match same with
      | some (_, fingerprint) => finishedBefore row task fingerprint
      | none => false
    let cut := finished && env.unfinished task.key
    let unread := finished && ! cut && ! env.reads task
    let emittedCut := finished && ! cut && ! unread && ! emittedKnown env task.key row
    if finished && ! cut && ! unread && ! emittedCut then
      ({ s with skipped := task.key :: s.skipped }, true)
    else if ! row.ok then (s, false)
    else
      let why :=
        if cut then .unfinished
        else if unread then .unread
        else if emittedCut then .emittedCut
        else if same.isNone && task.onResume != .runAgain && row.stop != Stop.«partial» then .refill
        else rerunReason row ((same.map (·.1)).getD task) s.skipped
      ({ s with reruns := (task.key, why) :: s.reruns.filter (·.1 != task.key) }, false)

/-! ## What the run records of an attempt -/

/-- The journal row the run records for an attempt (`record_attempt`, through
`Journal.row`), of what a resume reads. `result`: how the attempt ended. `attemptId`: the row's id,
as the outside makes it (`uuid4`). `outputOfAfter`,
`outputOfFile`: the digest of the file the task fills in as the attempt left it, and that
file (`Journal.filled_after`, `Journal.filled_file`); empty for a task that fills in none.
`notices`: the task's notices log as the row is written. The row says whether flow code sent the
task's current life a notice, for the monitor, and names that life (`Notices.life`). -/
def recordAttempt (result : TaskResult) (attemptId : String) (outputOfAfter outputOfFile : String)
    (notices : List NoticeRow) : JournalRow where
  key := result.task.key
  ok := result.ok
  stop := result.stop
  fingerprint := result.task.fingerprint
  fingerprintParts := result.task.fingerprintParts
  outside := result.task.outside
  outputOfAfter := outputOfAfter
  outputOfFile := outputOfFile
  notified := Notices.notified notices
  attemptId := attemptId
  life := some (Notices.life notices)

/-! ## The life of emitted rows a task begins -/

/-- Whether a task that starts, its life of emitted rows to begin, carries the current life of its
emitted rows log into the new one (`carries`, as `Run._begin_life` decides): its `on_resume` is
`keep`, and the current life of the log began with the fingerprint the task starts with
(`Emitted.beganWith`). How that life ended, cut, deferred,
failed or cancelled, and the notices and answers it was handed do not count: they are part of its
record, and a flow that runs again sends its notices again, to the new life. -/
def carries (task : Task) (log : List EmittedRow) : Bool :=
  task.onResume == .keep && Emitted.beganWith log == some task.fingerprint

/-- The rows the run appends to the emitted rows log of `task` as it begins the life `life` at the
task's start, the life the task's notices log holds then (`Run._begin_life`): a carry under the cap
`maxEmitted` (`max_emitted`) when it carries (`carries`), a begin otherwise; both with the
fingerprint the task starts with. -/
def beginRows (maxEmitted : Option Nat) (task : Task) (life : Nat) (log : List EmittedRow) : List EmittedRow :=
  if carries task log then Emitted.carry maxEmitted task.fingerprint life log
  else Emitted.begin task.fingerprint life log

/-- The counts a resume reads of the run's emitted rows logs (`ResumeEnv.emittedCount`): of
the life `life` of the key `key`, what the key's log gives (`Emitted.countOf`). `logOf key`:
the emitted rows log of the key as the resume reads it; empty for a key that has none. -/
def emittedCounts (logOf : Key → List EmittedRow) (key : Key) (life : Nat) : Option Nat :=
  Emitted.countOf life (logOf key)

/-- Where the questions came among the rows, as a resume reads the run's emitted rows logs
(`ResumeEnv.asksAfter`, `asks_after`): of the life `life` of the key `key`, what the key's log
gives (`Emitted.asksAfterOf`). -/
def asksAfter (logOf : Key → List EmittedRow) (key : Key) (life : Nat) : Option (List Nat) :=
  Emitted.asksAfterOf life (logOf key)

/-- The result a resume gives the flow driver for a task it skips (`resume_skip`), given each
key's last row (`rows`): of the task's key, `skipped`, with the count of the rows of the life
that the key's last row names (`ResumeEnv.emittedCount`, `skipped_emitted`), and where each of its
questions came among them (`ResumeEnv.asksAfter`, `skipped_asks`). A task whose row names no
life, or a life its log does not hold complete, as of a kind that emits no rows and asks no
questions, has none. -/
def skippedResult (env : ResumeEnv) (rows : List JournalRow) (task : Task) : FlowResult :=
  { key := task.key, stop := Stop.skipped,
    emitted := ((rows.find? (·.key == task.key)).bind fun row =>
      row.life.bind (env.emittedCount task.key)).getD 0
    asks := ((rows.find? (·.key == task.key)).bind fun row =>
      row.life.bind (env.asksAfter task.key)).getD [] }

/-- How the deadlines of a run are fixed (`[run] deadline_from`, `DEADLINE_FROM`): the run's deadline,
and the deadline of every time box of its flow code. `invocation`: on each invocation, the run's
counted from the start of the invocation, and a box's from when the invocation enters it; `run`: on
the run's first invocation, which every resume of it keeps; `chain`: on the first invocation of its
chain of runs, which a run that resumes from another takes from that run. -/
inductive DeadlineFrom where
  | invocation
  | run
  | chain
  deriving DecidableEq, Repr

namespace DeadlineFrom

/-- The value as the code names it. -/
def name : DeadlineFrom → String
  | invocation => "invocation"
  | run => "run"
  | chain => "chain"

/-- Every value, in the order the code lists them (`DEADLINE_FROM`). -/
def all : List DeadlineFrom := [invocation, run, chain]

end DeadlineFrom

/-- The starts of a run that `run.json` keeps: `started` (`started_at`), the start of the current
invocation; `firstStarted` (`first_started_at`), the run's first start; `chainStarted`
(`chain_started_at`), the first start of the first run of its chain of runs. -/
structure RunStarts where
  started : Time
  firstStarted : Time
  chainStarted : Time
  deriving DecidableEq, Repr

namespace RunStarts

/-- The starts a run start writes at the clock's reading `now` (`Run._open`): with the starts the
run's earlier invocations wrote (`previous`), a resume, it keeps its first start and its chain
start; else, beginning a run that resumes from another whose starts are `earlier`, it takes that
run's chain start, and its first start is `now`; else every start is `now`. -/
def opened (previous earlier : Option RunStarts) (now : Time) : RunStarts :=
  match previous, earlier with
  | some p, _ => { p with started := now }
  | none, some e => { started := now, firstStarted := now, chainStarted := e.chainStarted }
  | none, none => { started := now, firstStarted := now, chainStarted := now }

/-- The start the run's deadline counts from, as `deadline_from` chooses: the start of the
invocation, the run's first start, or the first start of its chain of runs. -/
def countsFrom (s : RunStarts) : DeadlineFrom → Time
  | .invocation => s.started
  | .run => s.firstStarted
  | .chain => s.chainStarted

end RunStarts

/-- When a resume starts a task that its runner takes at `now`, the clock's reading
(`Run._wait_lost`): when the in-flight marker an earlier invocation left of the task holds until
when a process of a launch on a worker whose connection that invocation lost may run
(`lostUntil`, the `until` of its `lost`), not before then; else at once. The clock is the wall
clock, which the marker's times are of, for the resume is another process. -/
def resumeStart (lostUntil : Option Time) (now : Time) : Time :=
  match lostUntil with
  | some bound => max now bound
  | none => now

end Contraagent
