/-!
# The notices of a task

What `src/contraagent/_internal/runs/notices.py` decides: the notices sent to one task while
it is queued or runs, and which of them each session of its coding agent is handed, and
when. A task's notices are one log of the run (`notices/<key>.jsonl`), and every change of
it appends one row under the lock of the run's notices, so the hooks of one launch that run at once
(Codex runs the hooks of parallel tool calls together) and a sender in another process
change it one after another.

A session is one session of the coding agent: the first round of a hop and the rounds that
resume it. A fresh hop or a fresh attempt is a new session, which holds none of what the
earlier ones were handed, so each session is handed every notice of the task. It is handed
them at four points: as its first round begins (`start`, with the prompt), as a later round
of it begins (`resume`, with that round's prompt), at a turn's end (`turn`, by the hook of
its coding agent that runs after a turn's tool calls and before the next model call), and
when the agent would stop (`final`: a notice handed then keeps the agent working).

Left out: the text of a notice, who sent it and when, how each coding agent shows it to its
model, and a write that was cut (`Runs/Files.lean`). A notice handed to a hook counts as
handed: whether the model read it is not decided here.
-/

namespace Contraagent

/-- Where in a session a notice is handed (`Point`). -/
inductive NoticePoint where
  | start
  | resume
  | turn
  | final
  deriving DecidableEq, Repr

/-- A row of a task's notices log. `sent`: a notice, numbered from 0 by its place among the
sent rows. `handed`: the notices of those numbers handed to the session `session` at
`point`, in that order. `closed`: the task ended; no notice is sent or handed after it. -/
inductive NoticeRow where
  | sent (text : String)
  | handed (session : String) (point : NoticePoint) (numbers : List Nat)
  | closed
  deriving DecidableEq, Repr

namespace Notices

/-- How many notices were sent. -/
def sentCount : List NoticeRow → Nat
  | [] => 0
  | .sent _ :: rest => sentCount rest + 1
  | _ :: rest => sentCount rest

/-- The numbers of the notices handed to `session`, in the order they were handed. -/
def handedTo (session : String) : List NoticeRow → List Nat
  | [] => []
  | .handed s _ numbers :: rest => (if s == session then numbers else []) ++ handedTo session rest
  | _ :: rest => handedTo session rest

/-- The rows that handed `session` a notice at `point`. -/
def handings (session : String) (point : NoticePoint) : List NoticeRow → Nat
  | [] => 0
  | .handed s p _ :: rest => (if s == session && p == point then 1 else 0) + handings session point rest
  | _ :: rest => handings session point rest

/-- Whether the task ended. -/
def closed (log : List NoticeRow) : Bool :=
  log.contains .closed

/-- The notices `session` was not handed yet, in the order they were sent (`pending`). -/
def pending (session : String) (log : List NoticeRow) : List Nat :=
  (List.range (sentCount log)).filter fun n => !(handedTo session log).contains n

/-- Send a notice (`send`): its number, or `none` when the task ended. -/
def send (text : String) (log : List NoticeRow) : List NoticeRow × Option Nat :=
  if closed log then (log, none) else (log ++ [.sent text], some (sentCount log))

/-- Hand `session` at `point` the notices it was not handed yet (`take`): none once the
task ended. -/
def take (session : String) (point : NoticePoint) (log : List NoticeRow) : List NoticeRow × List Nat :=
  if closed log then (log, [])
  else
    let numbers := pending session log
    if numbers.isEmpty then (log, []) else (log ++ [.handed session point numbers], numbers)

/-- The task ended (`close`). -/
def close (log : List NoticeRow) : List NoticeRow :=
  if closed log then log else log ++ [.closed]

/-- Whether the agent goes on working when it would stop (`final`): when it was handed a
notice then. -/
def continues (handed : List Nat) : Bool :=
  !handed.isEmpty

end Notices

end Contraagent
