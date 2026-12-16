import Contraagent.Remote.Connection
import Contraagent.Runs.Emitted
import Contraagent.Runs.Notices

/-!
# The requests of a launch on a worker

What `_Wire` of `src/contraagent/_internal/remote/client.py` does with a worker's `request`
frames. A launch on a worker has none of the run's files: contraagent's MCP server (`emit`,
`ask`) and the notice hooks of its coding agent send their requests to a socket of the worker,
which relays each one to the run with the number of the launch whose socket it came from. The
run decides by the connection which task the request is of (`ConnectionState.requestOf`), and
records it as the session the launch is a round of, which the run gave the launch as it sent it
(`Caller`). It records it with the function a launch on the run's host goes through
(`Caller.handle`), so the task's emitted rows log and notices log change as they would for that
launch, and the reply is what that function answers. Only then does it write the reply to the
worker. A request that the connection refuses, once the connection is cut or the launch ended,
records nothing, and its reply says that it was refused.

Every other change of the logs is the run's own (the runner, flow code, a person), and every
change of a log appends rows to it (`Runs/Emitted.lean`, `Runs/Notices.lean`): the description
takes any rows appended to a task's logs (`write`).

Left out: the value of a row or of a question and its check (the run's MCP tools check it as
for a launch on its host, before the logs; `Runs/Emitted.lean`), the words of a reply, the
framing of the frames and of the socket, a frame whose fields do not read (it cuts the
connection), a request that is none of these (refused, recording nothing), and the lock: the code decides by the connection under it, then
records and replies outside it, so a cut between the two does not take back a request that
came before the cut.
-/

namespace Contraagent

/-- The session a launch is a round of, as the run sent the launch (`_Waiter.reply`): the
session, the attempt, and the caps of the task's kind on emitted rows (`max_emitted`) and on
questions (`max_asks`). -/
structure Caller where
  session : String := ""
  attempt : Nat := 0
  maxEmitted : Option Nat := none
  maxAsks : Option Nat := none
  deriving DecidableEq, Repr

/-- A request of a launch's coding agent that its worker relays (`request` frame): emit a row
(`emit`, the MCP tool), ask a question (`ask`, the MCP tool; `same`: the numbers of the
questions of the life whose value is the one asked, as the tool compares them), whether a notice
waits for the session (`pending`, the notice hook), or take the notices at a point (`take`,
`contraagent notice take`). -/
inductive Request where
  | emit
  | ask (same : List Nat)
  | pending
  | take (point : NoticePoint)
  deriving DecidableEq, Repr

/-- What the run replies to a request (`reply` frame): what the function a launch on the run's
host goes through answers it, or `refused`. -/
inductive Reply where
  /-- The number of the row emitted, or why it was refused. -/
  | emitted (result : Except EmitRefusal Nat)
  /-- The number of the question asked, or why it was refused, and the number of the answer
  handed with it. -/
  | asked (result : Except EmitRefusal Nat) (answer : Option Nat)
  /-- Whether a notice waits for the session. -/
  | pending (waits : Bool)
  /-- The numbers of the notices handed. -/
  | taken (handed : List Nat)
  /-- The connection refused the request: it was cut, or the launch ended. -/
  | refused
  deriving Repr

/-- What contraagent's MCP server and notice hooks do of a request of the session `c` with its
task's logs `emitted` and `notices`, on the run's host (`Emitter.emit`, `Asker.ask`, the hook's
`pending`, `notices.take`): the logs after it, and what it answers. The run answers a request
relayed by a worker with this function. -/
def Caller.handle (c : Caller) (request : Request) (emitted : List EmittedRow) (notices : List NoticeRow) :
    List EmittedRow × List NoticeRow × Reply :=
  match request with
  | .emit =>
    let (e, r) := Emitted.emit c.maxEmitted c.attempt c.session emitted
    (e, notices, .emitted r)
  | .ask same =>
    let (e, r) := Emitted.ask c.maxAsks c.attempt c.session (fun n => same.contains n) emitted
    match r, Emitted.currentLife e with
    | .ok q, some life =>
      let (ns, a) := Notices.handAnswer c.session life q notices
      (e, ns, .asked (.ok q) a)
    | .ok _, none => (e, notices, .asked (.error .notBegun) none)
    | .error why, _ => (e, notices, .asked (.error why) none)
  | .pending => (emitted, notices, .pending (!Notices.closed notices && !(Notices.pending c.session notices).isEmpty))
  | .take point =>
    let (ns, handed) := Notices.take c.session point notices
    (emitted, ns, .taken handed)

/-- One reply the run wrote to the worker: to request `n` of launch `id`, with the task and the
session it recorded the request as (`none` for a request refused). -/
structure Replied where
  id : LaunchId
  n : Nat
  of : Option (Key × Caller)
  reply : Reply
  deriving Repr

/-- The run's side of one connection to a worker (`_Wire`): the connection, the session each
launch it sent is a round of (by the launch's number, `_Waiter.reply`), each task's emitted rows
log and notices log, and the replies it wrote, the latest first. -/
structure Wire where
  connection : ConnectionState := {}
  callers : List (LaunchId × Caller) := []
  emitted : Key → List EmittedRow := fun _ => []
  notices : Key → List NoticeRow := fun _ => []
  replies : List Replied := []

namespace Wire

/-- A task's log `f` with `key`'s replaced by `v`. -/
def set {α : Type} (f : Key → α) (key : Key) (v : α) : Key → α :=
  fun k => if k = key then v else f k

/-- The session launch `id` is a round of: the one given as the connection sent it. -/
def callerOf (id : LaunchId) (w : Wire) : Option Caller :=
  (w.callers.find? (·.1 == id)).map (·.2)

/-- `launch(...)`: the connection's `launch`, and the session the launch is a round of, kept
by its number when the connection sent it. -/
def launch (c : ConnectionConfig) (now : Time) (key : Key) (workspace : String) (timeout : Duration) (caller : Caller)
    (w : Wire) : LaunchAnswer × Wire :=
  let (a, s) := w.connection.launch c now key workspace timeout
  match a with
  | .sent id => (a, { w with connection := s, callers := (id, caller) :: w.callers })
  | _ => (a, { w with connection := s })

/-- The worker's `request` frame: request `n` of launch `id`. While the connection takes it
(`requestOf`), it is recorded as of the launch's task and session, with the function a launch
on the run's host goes through, and the reply is what that function answers; else it records
nothing, and the reply is `refused`. -/
def request (id : LaunchId) (n : Nat) (req : Request) (w : Wire) : Wire :=
  match w.connection.requestOf id, w.callerOf id with
  | some key, some c =>
    let (e, ns, r) := c.handle req (w.emitted key) (w.notices key)
    { w with
      emitted := set w.emitted key e
      notices := set w.notices key ns
      replies := ⟨id, n, some (key, c), r⟩ :: w.replies }
  | _, _ => { w with replies := ⟨id, n, none, .refused⟩ :: w.replies }

/-- The run's own change of task `key`'s logs: rows appended to each. -/
def write (key : Key) (e : List EmittedRow) (ns : List NoticeRow) (w : Wire) : Wire :=
  { w with emitted := set w.emitted key (w.emitted key ++ e), notices := set w.notices key (w.notices key ++ ns) }

end Wire

end Contraagent
