import Contraagent.Backends.Launch

/-!
# The connection to a worker

What `Connection` of `src/contraagent/_internal/remote/connection.py` decides: the launches
it sends to one worker, which frame of the worker ends which launch, when it ends a launch
without the worker, and when it is cut.

A worker runs on another host, where a task's coding agent has a shell: the agent can stop
the worker or write to the connection in its place. So a frame may say anything, at any
time: the description takes any frame (`receive`), and the theorems hold whatever frames
come. The connection trusts the worker for nothing it decides: a launch ends by its deadline
on the run's own clock, and the connection sends no launch of a task, or in a working
directory, while an earlier launch of the same is not released by the worker's `ended`.

A function here is one method of the code. It takes what the method reads from outside: the
clock's reading and the frame. What the connection writes to the worker and what it tells
the runner is part of the state (`log`).

The worker also relays the requests of a launch's coding agent (`request` frames: contraagent's
MCP server and notice hooks on the worker's host, `Remote/Client.lean`). The connection decides
which task such a request is of (`requestOf`): the task of the launch the worker names, while
that launch runs on an open connection; none once the connection is cut or the launch ended.
Left out: the frames that carry a launch's
transcript lines, its files and the fields of its result, which decide nothing here; the
bytes it carries and their framing; the hello that matches the versions of the two sides;
and the threads that wait on it for a launch's end.
-/

namespace Contraagent

/-- A launch's number on a connection (`launch_id`), from 1 up. -/
abbrev LaunchId := Nat

/-- The frame of the worker that the connection decides by (`Ended`): no process of launch
`id`'s group is alive any longer, and the launch ended with `stop`. -/
structure Ended where
  id : LaunchId
  stop : Stop
  deriving DecidableEq, Repr

/-- A frame the connection writes to the worker: start a launch of task `key` in the working
directory `workspace`, or stop launch `id`'s group. -/
inductive Frame where
  | launch (id : LaunchId) (key : Key) (workspace : String)
  | cancel (id : LaunchId)
  deriving DecidableEq, Repr

/-- Why a connection was cut: it ended from outside (the worker's end of file, a write that
failed), or the worker did not release launch `id` within the kill grace after the
connection ended it. -/
inductive CutCause where
  | lost
  | unresponsive (id : LaunchId)
  deriving DecidableEq, Repr

/-- What the connection reports, the latest first: a frame it wrote, the end of a launch as the
runner gets it, a launch the worker released, a frame it read and ignored, and its cut. -/
inductive ConnectionEvent where
  | sent (frame : Frame)
  | ended (id : LaunchId) (stop : Stop)
  | released (id : LaunchId)
  | ignored (frame : Ended)
  | cut (cause : CutCause)
  deriving DecidableEq, Repr

/-- One launch the connection sent (`_Launch`). `deadline`: when the connection stops waiting for
the worker's end, the launch's `timeout_s` and the connection's timeout grace after it was sent.
`stop`: its end as the runner gets it, `none` while it runs. `released`: the worker said
its group ended. `reported`: the end it has is the worker's, whose `ended` came before the
connection ended the launch itself; the runner takes a launch's outputs and changes only from
such a launch. `cutAt`: when the connection is cut unless the worker releases the launch
first, set when the connection ends the launch itself. -/
structure RemoteLaunch where
  id : LaunchId
  key : Key
  workspace : String
  deadline : Time
  stop : Option Stop := none
  released : Bool := false
  reported : Bool := false
  cutAt : Option Time := none
  deriving DecidableEq, Repr

/-- What `Connection` is built with: how long past a launch's `timeout_s` it waits for the
worker's end (`timeout_grace_s`), how long after it ends a launch itself it waits for the worker's
`ended` before it is cut (`kill_grace_s`), and how long the worker goes on with no frame from
the run before it stops its launches as at the end of its connection (`lease_s`, which the
run's hello tells the worker; the run writes a frame at least four times within it). -/
structure ConnectionConfig where
  timeoutGrace : Duration
  killGrace : Duration
  lease : Duration := 0
  deriving Repr

/-- `free_after(lost_at)`: from when the run starts another attempt of a task whose launch, not
released, was on a connection the run lost at `lostAt`: once the worker, hearing nothing for
`lease`, has asked the launch's group to stop, and `killGrace` has let it kill what was left.
The hello of the next connection to the worker says as much sooner (`Worker/Alone.lean`). -/
def ConnectionConfig.freeAfter (c : ConnectionConfig) (lostAt : Time) : Time :=
  lostAt + c.lease + c.killGrace

/-- A connection: its launches in the order it sent them, the number of the next, whether it
is cut, and what it reported, the latest first. -/
structure ConnectionState where
  launches : List RemoteLaunch := []
  next : LaunchId := 1
  closed : Bool := false
  log : List ConnectionEvent := []
  deriving Repr

/-- What `launch` answers: the launch's number, a cut connection, or the launch it waits for
(the code waits until that one is released or the connection is cut, then asks again). -/
inductive LaunchAnswer where
  | sent (id : LaunchId)
  | closed
  | waits (on : LaunchId)
  deriving DecidableEq, Repr

namespace Stop

/-- The stop of a launch the connection ended at its deadline. -/
def timeout : Stop := "timeout"

end Stop

namespace RemoteLaunch

/-- A launch as the worker's `ended` leaves it: released, and with the worker's stop, then
reported, unless the connection had ended it already. -/
def release (stop : Stop) (l : RemoteLaunch) : RemoteLaunch :=
  { l with stop := some (l.stop.getD stop), released := true, reported := l.reported || l.stop.isNone }

/-- A launch the connection ends itself, at `now`, with `stop`: it then waits `killGrace` for the
worker's `ended`. -/
def endAt (c : ConnectionConfig) (now : Time) (stop : Stop) (l : RemoteLaunch) : RemoteLaunch :=
  { l with stop := some stop, cutAt := some (now + c.killGrace) }

/-- Whether a launch still runs past its deadline at `now`. -/
def overdue (now : Time) (l : RemoteLaunch) : Bool :=
  l.stop.isNone && decide (l.deadline ≤ now)

/-- Whether the worker did not release a launch the connection ended by `now`. -/
def unreleasedAt (now : Time) (l : RemoteLaunch) : Bool :=
  !l.released && match l.cutAt with
    | some t => decide (t ≤ now)
    | none => false

/-- The ends a cut gives: a launch that still runs ends `launch_failed`. -/
def lose (l : RemoteLaunch) : RemoteLaunch :=
  { l with stop := some (l.stop.getD Stop.launchFailed) }

end RemoteLaunch

namespace ConnectionState

/-- The launch numbered `id`. -/
def find (s : ConnectionState) (id : LaunchId) : Option RemoteLaunch :=
  s.launches.find? (·.id == id)

/-- Whether a launch keeps a new launch of task `key` in `workspace` from starting: it shares
one of them and the worker has not released it. -/
def blocks (key : Key) (workspace : String) (l : RemoteLaunch) : Bool :=
  !l.released && (l.key == key || l.workspace == workspace)

/-- `launch(key, workspace, timeout_s)`: a new launch, sent to the worker, unless the
connection is cut or a launch of the same task or in the same working directory is not
released. -/
def launch (c : ConnectionConfig) (now : Time) (key : Key) (workspace : String) (timeout : Duration)
    (s : ConnectionState) : LaunchAnswer × ConnectionState :=
  if s.closed then (.closed, s)
  else
    match s.launches.find? (blocks key workspace) with
    | some l => (.waits l.id, s)
    | none =>
      let l : RemoteLaunch := { id := s.next, key, workspace, deadline := now + timeout + c.timeoutGrace }
      (.sent s.next,
        { s with
          launches := s.launches ++ [l]
          next := s.next + 1
          log := .sent (.launch s.next key workspace) :: s.log })

/-- `receive(frame)`: the worker's `ended`. A cut connection, a launch it never sent and one
already released ignore it; otherwise the launch is released, and ends with the worker's stop
unless the connection ended it already. -/
def receive (f : Ended) (s : ConnectionState) : ConnectionState :=
  match s.find f.id with
  | none => { s with log := .ignored f :: s.log }
  | some l =>
    if s.closed || l.released then { s with log := .ignored f :: s.log }
    else
      let told := if l.stop.isNone then [ConnectionEvent.ended f.id f.stop] else []
      { s with
        launches := s.launches.map fun m => if m.id == f.id && !m.released then m.release f.stop else m
        log := .released f.id :: (told ++ s.log) }

/-- `cancel(id)`: a launch that still runs ends `cancelled`, and the worker is asked to stop
its group. Anything else changes nothing. -/
def cancel (c : ConnectionConfig) (now : Time) (id : LaunchId) (s : ConnectionState) : ConnectionState :=
  match s.find id with
  | some l =>
    if !s.closed && l.stop.isNone then
      { s with
        launches := s.launches.map fun m => if m.id == id && m.stop.isNone then m.endAt c now Stop.cancelled else m
        log := .sent (.cancel id) :: .ended id Stop.cancelled :: s.log }
    else s
  | none => s

/-- `cut(cause)`: the connection is closed. Each launch that still runs ends `launch_failed`;
none is released, since nothing says its group ended. A cut connection stays as it is. -/
def cut (cause : CutCause) (s : ConnectionState) : ConnectionState :=
  if s.closed then s
  else
    let lost := (s.launches.filter (·.stop.isNone)).map fun l => ConnectionEvent.ended l.id Stop.launchFailed
    { s with
      launches := s.launches.map RemoteLaunch.lose
      closed := true
      log := .cut cause :: (lost.reverse ++ s.log) }

/-- The first half of `tick()`, at `now`: each launch past its deadline ends `timeout`, and the
worker is asked to stop its group. -/
def expire (c : ConnectionConfig) (now : Time) (s : ConnectionState) : ConnectionState :=
  let told := (s.launches.filter (RemoteLaunch.overdue now)).flatMap fun l =>
    [ConnectionEvent.ended l.id Stop.timeout, .sent (.cancel l.id)]
  { s with
    launches := s.launches.map fun l => if l.overdue now then l.endAt c now Stop.timeout else l
    log := told.reverse ++ s.log }

/-- `tick()`, at `now`: the launches past their deadline end (`expire`); then, when the worker
has not released a launch the connection ended at least `killGrace` ago, the connection is
cut. A cut connection stays as it is. -/
def tick (c : ConnectionConfig) (now : Time) (s : ConnectionState) : ConnectionState :=
  if s.closed then s
  else
    let s' := s.expire c now
    match s'.launches.find? (RemoteLaunch.unreleasedAt now) with
    | some l => s'.cut (.unresponsive l.id)
    | none => s'

/-- `request(id)`, for the worker's `request` frame of launch `id`: the task the request is
recorded as of, the launch's own, while the launch runs on an open connection; `none` (the
request is refused) once the connection is cut, and for a launch it never sent or one that
ended. -/
def requestOf (id : LaunchId) (s : ConnectionState) : Option Key :=
  if s.closed then none
  else
    match s.find id with
    | some l => if l.stop.isNone then some l.key else none
    | none => none

end ConnectionState

end Contraagent
