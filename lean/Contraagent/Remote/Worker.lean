import Contraagent.Remote.Connection

/-!
# A worker

What `Worker` of `src/contraagent/_internal/remote/worker.py` decides: which launch it starts,
which it refuses, when it asks the host's operating system to stop a launch's process group
(`SIGTERM`, then `SIGKILL`), and when it tells its connection that a launch ended.

The workers of one run on one host keep one file (`WorkerState.records`), which a worker reads
and writes under the file's lock: each launch it started, by its worker's number
(`incarnation`, which the file gives each worker that starts: `fresh`), its launch number, its
working directory and its process group. A worker that starts takes the file over
(`current`), and stops every group the file names that is still alive: those of a worker
before it whose connection was cut, or that was killed. A worker starts a launch only for the worker that holds the file, only while its connection is
open, and only in a working directory where the file names no launch; it records the launch
as it starts the launch's group. It removes a launch from the file only once the group has
ended, and only then tells its connection that the launch ended (`ended`): an `ended` says no
process of the launch's group is alive.

A function here is one method of the code. It takes what the method reads from outside: the
clock's reading, whether the operating system shows a group alive, and the number of the
group it starts. What the worker writes to its connection and asks of the operating system is
part of the state (`log`). Left out: how a launch runs (`Backend.run` on the worker's host),
its transcript lines, its files and its result, which the worker sends on; the frames' bytes
and the hello; and the moment between the start of a group and the write of its record, which
the code makes under one lock and the description makes one step. The code's file keeps of
`closed` and `seen` only what a later decision reads (`_File._write`): the code asks `launch`
only of a worker whose connection is open, so it forgets the launches asked of a worker whose
connection ended and each closed worker below `current`, which `launch` refuses as not holding
the file; `fresh` reads `current`, which is above each. Every decision the code makes is the
one the description makes of the whole state.
-/

namespace Contraagent

/-- A process group on the worker's host (`Group`): a number that no other group in the
host's life has (the code knows a group by its number and the start of its leader). -/
abbrev GroupId := Nat

/-- A launch a worker started, as the file of the run's workers on the host keeps it
(`_Record`). `killAt`: when the worker kills the group, once it asked it to stop. -/
structure WorkerRecord where
  incarnation : Nat
  id : LaunchId
  workspace : String
  group : GroupId
  killAt : Option Time := none
  deriving DecidableEq, Repr

/-- What a worker reports, the latest first: a launch it started with its group, one it
refused (the connection gets `ended` with `launch_failed`), a group it asked to stop
(`SIGTERM`) or killed (`SIGKILL`), and a launch whose group ended (`ended` to its connection). -/
inductive WorkerEvent where
  | started (incarnation : Nat) (id : LaunchId) (group : GroupId)
  | refused (incarnation : Nat) (id : LaunchId)
  | term (group : GroupId)
  | kill (group : GroupId)
  | ended (incarnation : Nat) (id : LaunchId)
  deriving DecidableEq, Repr

/-- What `Worker` is built with: how long after it asks a group to stop it kills it
(`kill_after_s`). -/
structure WorkerConfig where
  killAfter : Duration
  deriving Repr

/-- The workers of one run on one host: the worker that holds the file (`current`), the
workers whose connection ended (`closed`), the launches each worker was asked for (`seen`),
the file's records, and what the workers reported, the latest first. -/
structure WorkerState where
  current : Nat := 0
  closed : List Nat := []
  seen : List (Nat × LaunchId) := []
  records : List WorkerRecord := []
  log : List WorkerEvent := []
  deriving Repr

namespace WorkerRecord

/-- A record whose group was asked to stop at `now`: killed `killAfter` later, unless it was
asked before. -/
def terminate (c : WorkerConfig) (now : Time) (r : WorkerRecord) : WorkerRecord :=
  { r with killAt := some (r.killAt.getD (now + c.killAfter)) }

/-- Whether the time to kill a record's group has come at `now`. -/
def due (now : Time) (r : WorkerRecord) : Bool :=
  match r.killAt with
  | some t => decide (t ≤ now)
  | none => false

end WorkerRecord

namespace WorkerState

/-- `fresh()`: the number that a worker takes as it starts: above the number of the worker that
holds the file, of each whose connection ended, of each that was asked for a launch, and of
each that a record names. -/
def fresh (s : WorkerState) : Nat :=
  (s.current :: s.closed ++ s.seen.map (·.1) ++ s.records.map (·.incarnation)).foldr max 0 + 1

/-- `start()` of worker `inc`: it takes the file over and kills every group the file names
that is alive. -/
def start (inc : Nat) (alive : GroupId → Bool) (s : WorkerState) : WorkerState :=
  let killed := (s.records.filter fun r => alive r.group).map fun r => WorkerEvent.kill r.group
  { s with current := inc, log := killed.reverse ++ s.log }

/-- `launch(id, workspace)` of worker `inc`, the operating system giving the new group
`group`: a launch it was asked for before does nothing; one it may not start is refused; else
it is recorded and started. It may start one only while it holds the file, its connection is
open, and the file names no launch in its working directory. -/
def launch (inc : Nat) (id : LaunchId) (workspace : String) (group : GroupId) (s : WorkerState) :
    Bool × WorkerState :=
  if s.seen.contains (inc, id) then (false, s)
  else if inc != s.current || s.closed.contains inc || s.records.any (·.workspace == workspace) then
    (false, { s with seen := (inc, id) :: s.seen, log := .refused inc id :: s.log })
  else
    (true,
      { s with
        seen := (inc, id) :: s.seen
        records := s.records ++ [{ incarnation := inc, id, workspace, group }]
        log := .started inc id group :: s.log })

/-- `cancel(id)` of worker `inc`: the launch's group is asked to stop. -/
def cancel (c : WorkerConfig) (now : Time) (inc : Nat) (id : LaunchId) (s : WorkerState) : WorkerState :=
  let mine := fun (r : WorkerRecord) => r.incarnation == inc && r.id == id
  let asked := (s.records.filter fun r => mine r && r.killAt.isNone).map fun r => WorkerEvent.term r.group
  { s with
    records := s.records.map fun r => if mine r then r.terminate c now else r
    log := asked.reverse ++ s.log }

/-- `eof()` of worker `inc`: its connection ended. It starts no launch from then on, and asks
the group of each launch it started to stop. -/
def eof (c : WorkerConfig) (now : Time) (inc : Nat) (s : WorkerState) : WorkerState :=
  let asked := (s.records.filter fun r => r.incarnation == inc && r.killAt.isNone).map fun r =>
    WorkerEvent.term r.group
  { s with
    closed := inc :: s.closed
    records := s.records.map fun r => if r.incarnation == inc then r.terminate c now else r
    log := asked.reverse ++ s.log }

/-- `tick()`, at `now`: every group whose time to be killed has come and that is alive is
killed. -/
def tick (now : Time) (alive : GroupId → Bool) (s : WorkerState) : WorkerState :=
  let killed := (s.records.filter fun r => r.due now && alive r.group).map fun r => WorkerEvent.kill r.group
  { s with log := killed.reverse ++ s.log }

/-- Whether worker `inc` answers for a record: its own, or one of a worker that no longer holds
the file. -/
def owns (inc : Nat) (s : WorkerState) (r : WorkerRecord) : Bool :=
  r.incarnation == inc || r.incarnation != s.current

/-- `reap()` of worker `inc`: each record it answers for whose group has ended leaves the file,
and for each of its own the worker tells its connection that the launch ended. -/
def reap (inc : Nat) (alive : GroupId → Bool) (s : WorkerState) : WorkerState :=
  let gone := fun (r : WorkerRecord) => s.owns inc r && !alive r.group
  let told := ((s.records.filter fun r => gone r && r.incarnation == inc).map fun r =>
    WorkerEvent.ended r.incarnation r.id)
  { s with
    records := s.records.filter fun r => !gone r
    log := told.reverse ++ s.log }

end WorkerState

end Contraagent
