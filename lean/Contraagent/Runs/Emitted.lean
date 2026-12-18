/-!
# The emitted rows of a task

What `src/contraagent/_internal/runs/emitted.py` decides: the rows a task emits one by one
while it runs, the questions its coding agent asks flow code, the life of the task each of them
belongs to, what a new session of the task is told of them, and what a resume reads of them. A
task whose kind declares emitted rows (`emits=`) emits them through contraagent's MCP tool
`emit` (an agent task) or `contraagent.emit` (a Python task). An agent task whose kind declares
questions (`asks=`) asks them through contraagent's MCP tool `ask`, which hands flow code's
answer when the task's notices log holds it, and never waits (`Runs/Notices.lean`). A task's emitted rows and its questions are one log of the run
(`emitted/<key>.jsonl`), and every change of it appends one row under the lock of the run's
emitted rows, as the notices log does, so the tool calls of one launch that run at once and the
run's own writes change it one after another.

A life of a task is the task in one invocation of the run, and the task's notices log numbers it
(`Runs/Notices.lean`). As the task first starts in an invocation, the run begins the life of this
log that the notices log holds then (`begin`): a `began` row names it, and the rows after it belong
to it up to the next `began` row. Numbers may skip, for an invocation may queue the task and never
start it. A begin of the life that is current already writes nothing: the life goes on, so a begin
that the run makes again after one that wrote its row begins nothing twice. A begin of an earlier
life is refused and writes nothing, for the notices log never numbers a life below one it numbered
before. When a begin fails, the task does not run, and a later start of it begins the life
(`Run._begin_life`). The journal row of an attempt records the number of its life. The rows of one
life continue across correction rounds, hops and attempts: a row is final once emitted, and none is
taken back. Each row names its life, and an emitted row its number in that life. The run ends the
current life as the task ends, with any result, before the result reaches the flow driver. A life
that the run's end cut has no `ended` row, so a reader tells a complete life from a cut one.

A question is a row of the log too (`asked`), numbered from 0 among the questions of its life,
apart from the emitted rows: a question changes no number of a row, and no count the `ended` row
holds. Where a question came among the rows of its life is the number of rows the life held before
it (`asksAfter`), so a reader reads the rows and the questions of a life in the order the task sent
them. One cap of the kind (`max_emitted`) bounds the rows and the questions of a life together: the
tool `ask` appends a question into the current life as `emit` appends a row, refused when no life
began, when the life ended, or when the life holds as many rows and questions as the cap allows. A
question equal to one the life holds is not appended again: the tool asks for the answer to that
one, so that an agent that calls `ask` again with the same question, as the tool tells it to when
its session goes on after the answer came, is handed that answer.

A life may begin as a carry of the life before it (`carry`): the new life begins, and the rows
emitted into the life that was current are copied into it first, in order, each with its number,
its attempt and its session, as emits under the cap of the kind (`max_emitted`) append them, and
each copy names the life it came from. A carry into the current life writes nothing, as a begin
does. The life carried from stays as it is. The `began` row of a
life holds the fingerprint of the task as it started that life (`beganWith`), which the run
compares before it carries (`Execution/Run.lean`'s `carries`). The questions of the life carried from are not carried: a question is a request whose
answer, in the task's notices log, names the life that asked it, so a copy would be a question of
the new life with no answer, given to flow code again; a session that still needs the answer asks
again, and the flow code answers it, as it sends its notices again.

A fresh hop or attempt is a new session of the coding agent, which holds none of what the
sessions before it did. As it starts, the runner tells it the rows its task emitted so far
in the current life, so that it does not emit them again, and the questions the life asked,
with the answers handed so far (`Notices.toldAnswers`), so that it does not ask them again.

Left out: the value of a row and its check against the schema of the kind's `emits=` (the
tool refuses a row that does not check before it reaches this module), the value of a question
and its check against the schema of the kind's `asks=`, and how the tool compares two questions'
values (the comparison is the outside's answer, `same`: which questions of the life have the
value of the one asked), the words of the prompt around the rows and the questions a session is
told, when a row was emitted, the stop the task ended with, a write that was cut
(`Runs/Files.lean`), and how a holder that reads the log again and again reads it: by the byte
offset it reached, which reads the rows a read of the whole log does (`EmittedLog`).
-/

namespace Contraagent

/-- A row of a task's emitted rows log. `began`: the life `life` of the task begins, as the task
starts with the fingerprint `fingerprint` (`Task.fingerprint`, complete as the task starts); it is
the current life up to the next `began` row. `emitted`: one row the task emitted into the
life `life`, numbered `seq` in that life, by the session `session` of the attempt `attempt`;
`carriedFrom`: the life a carry copied it from, `none` for a row a session emitted. `ended`: the life `life` ended, having emitted `count` rows. `asked`: one question the task
asked in the life `life`, numbered `number` among the questions of that life, by the session
`session` of the attempt `attempt`. -/
inductive EmittedRow where
  | began (life : Nat) (fingerprint : String)
  | emitted (life : Nat) (seq : Nat) (attempt : Nat) (session : String) (carriedFrom : Option Nat)
  | ended (life : Nat) (count : Nat)
  | asked (life : Nat) (number : Nat) (attempt : Nat) (session : String)
  deriving DecidableEq, Repr

/-- The life a row names. -/
def EmittedRow.life : EmittedRow → Nat
  | .began life _ => life
  | .emitted life _ _ _ _ => life
  | .ended life _ => life
  | .asked life _ _ _ => life


/-- Why an emit, or a question, is refused. -/
inductive EmitRefusal where
  /-- No life of the task began. -/
  | notBegun
  /-- The current life ended: the task ended. -/
  | ended
  /-- The current life holds as many rows and questions together as the kind allows
  (`max_emitted`). -/
  | full
  deriving DecidableEq, Repr

namespace Emitted

/-- The current life after the rows `log`, when it was `current` before them: the life the
last `began` row names. -/
def lifeAfter (current : Option Nat) : List EmittedRow → Option Nat
  | [] => current
  | .began life _ :: rest => lifeAfter (some life) rest
  | _ :: rest => lifeAfter current rest

/-- The current life: the life the last `began` row names, `none` when no life began. -/
def currentLife (log : List EmittedRow) : Option Nat :=
  lifeAfter none log

/-- The rows emitted into `life` (`rows_of`), in the order of the log: the number, the
attempt and the session of each. -/
def rowsOf (life : Nat) : List EmittedRow → List (Nat × Nat × String)
  | [] => []
  | .emitted l seq attempt session _ :: rest =>
    (if l = life then [(seq, attempt, session)] else []) ++ rowsOf life rest
  | _ :: rest => rowsOf life rest

/-- The questions asked in `life` (`asks_of`), in the order of the log: the number, the attempt
and the session of each. -/
def asksOf (life : Nat) : List EmittedRow → List (Nat × Nat × String)
  | [] => []
  | .asked l number attempt session :: rest =>
    (if l = life then [(number, attempt, session)] else []) ++ asksOf life rest
  | _ :: rest => asksOf life rest

/-- How many rows and questions the life `life` holds: what the cap `max_emitted` counts. -/
def heldOf (life : Nat) (log : List EmittedRow) : Nat :=
  (rowsOf life log).length + (asksOf life log).length

/-- The life a carry copied the row numbered `seq` of `life` from (`carried_from`), as the first
row of that life and number holds it: `none` for a row a session emitted, and for a row the log
does not hold. -/
def carriedFromOf (life seq : Nat) : List EmittedRow → Option Nat
  | [] => none
  | .emitted l n _ _ source :: rest => if l = life ∧ n = seq then source else carriedFromOf life seq rest
  | _ :: rest => carriedFromOf life seq rest

/-- The life the row numbered `seq` of `life` was first emitted in (`first_life`): `life` itself for
a row a session emitted, and for one the log does not hold; for a copy a carry made, the first life
of the row it copied, the row of the same number in the life it came from, an earlier one. Every
invocation names a row by this life, so a carried row keeps its name. -/
def firstLife (log : List EmittedRow) (life seq : Nat) : Nat :=
  match carriedFromOf life seq log with
  | some source => if source < life then firstLife log source seq else life
  | none => life
termination_by life

/-- What the runner tells a new session of the task as it starts (`told`), a fresh hop or
attempt: the rows emitted into the current life, in the order of the log, as the runner
puts them in the session's prompt; nothing when no life began. -/
def told (log : List EmittedRow) : List (Nat × Nat × String) :=
  match currentLife log with
  | none => []
  | some life => rowsOf life log

/-- The counts that the `ended` rows of `life` hold. -/
def endsOf (life : Nat) : List EmittedRow → List Nat
  | [] => []
  | .ended l count :: rest => (if l = life then [count] else []) ++ endsOf life rest
  | _ :: rest => endsOf life rest

/-- Whether `life` is complete (`complete`): it has an `ended` row. A life that the run's
end cut has none. -/
def complete (life : Nat) (log : List EmittedRow) : Bool :=
  !(endsOf life log).isEmpty

/-- What a resume gives the flow driver of a task it skips, whose last journal row names
`life` (`count_of`): the number of rows of that life, as its `ended` row holds it; `none`
when the life is not complete. -/
def countOf (life : Nat) (log : List EmittedRow) : Option Nat :=
  (endsOf life log).head?

/-- Whether a begin of the life `life` writes its `began` row: when no life began, or the current
life is before it. -/
def begins (life : Nat) (log : List EmittedRow) : Bool :=
  (currentLife log).all (· < life)

/-- Whether a begin of the life `life` is refused (`ValueError`): the current life is after it,
which a run does not make, for the notices log never numbers a life below one it numbered
before. -/
def beginRefused (life : Nat) (log : List EmittedRow) : Bool :=
  (currentLife log).any (life < ·)

/-- Begin the life `life` (`begin`), the life the task's notices log holds as the task starts
with the fingerprint `fingerprint`: a `began` row that names it, when it `begins`. A begin of the
current life writes nothing, and the life goes on; a begin of an earlier life is refused
(`beginRefused`) and writes nothing. A life that began before and did not end stays cut. -/
def begin (fingerprint : String) (life : Nat) (log : List EmittedRow) : List EmittedRow :=
  if begins life log then log ++ [.began life fingerprint] else log

/-- Whether a life that holds `held` rows and questions has room for one more under the cap
`maxEmitted` (`none`: no cap). -/
def room (maxEmitted : Option Nat) (held : Nat) : Bool :=
  match maxEmitted with
  | none => true
  | some cap => held < cap

/-- Emit a row (`emit`) of the session `session` of the attempt `attempt` into the current
life, under the cap `maxEmitted` on its rows and questions together: its number in that life, the
number of rows the life held, or why it is refused. A carry emits a copy with the life it came
from (`carriedFrom`); a session emits with none. -/
def emit (maxEmitted : Option Nat) (attempt : Nat) (session : String) (log : List EmittedRow)
    (carriedFrom : Option Nat := none) : List EmittedRow × Except EmitRefusal Nat :=
  match currentLife log with
  | none => (log, .error .notBegun)
  | some life =>
    if complete life log then (log, .error .ended)
    else
      let held := (rowsOf life log).length
      if room maxEmitted (heldOf life log) then (log ++ [.emitted life held attempt session carriedFrom], .ok held)
      else (log, .error .full)

/-- End the current life (`finish`), with how many rows it emitted: nothing when no life
began or the current life ended. -/
def finish (log : List EmittedRow) : List EmittedRow :=
  match currentLife log with
  | none => log
  | some life => if complete life log then log else log ++ [.ended life (rowsOf life log).length]

/-- The fingerprint the current life began with, after the rows `log`, when it was `current`
before them: the fingerprint the last `began` row holds. -/
def fingerprintAfter (current : Option String) : List EmittedRow → Option String
  | [] => current
  | .began _ fingerprint :: rest => fingerprintAfter (some fingerprint) rest
  | _ :: rest => fingerprintAfter current rest

/-- The fingerprint the current life began with (`began_with`), as its `began` row holds it; `none`
when no life began. -/
def beganWith (log : List EmittedRow) : Option String :=
  fingerprintAfter none log

/-- The fingerprint the life `life` began with, as its first `began` row holds it (no life begins
twice); `none` when no life of that number began. -/
def fingerprintOf (life : Nat) : List EmittedRow → Option String
  | [] => none
  | .began l fingerprint :: rest => if l = life then some fingerprint else fingerprintOf life rest
  | _ :: rest => fingerprintOf life rest

/-- Begin the life `life` as a carry of the current life (`carry`), as a task that starts with the
fingerprint `fingerprint` begins it: when the new life `begins`, it begins (`begin`), then, in it, a
copy of each row emitted into the life that was current (`told`), in order, appended as an emit of
the row's attempt and session appends a row under the cap `maxEmitted` (`max_emitted`), with the
life it came from, the life that was current (`carriedFrom`). So the cap counts the rows carried,
and a row past it is not carried; and each copy is numbered as an emit numbers a row, by the rows
the new life holds, which is the number it had, for the rows of a life are numbered 0, 1, … in
order (`Reachable.seq_numbered`). The life carried from stays as it is, ended or cut; its questions
are not carried. A carry into the current life, or into an earlier one, writes nothing, as a begin
does. -/
def carry (maxEmitted : Option Nat) (fingerprint : String) (life : Nat) (log : List EmittedRow) :
    List EmittedRow :=
  if begins life log then
    (told log).foldl (fun acc row => (emit maxEmitted row.2.1 row.2.2 acc (currentLife log)).1)
      (begin fingerprint life log)
  else log

/-! ## Questions -/

/-- Where each question of `life` came among the rows of that life, when `rows` rows of it came
before the rows `log`: for each question of the life, in the order of the log, how many rows of
the life came before it. -/
def afterFrom (life rows : Nat) : List EmittedRow → List Nat
  | [] => []
  | .emitted l _ _ _ _ :: rest => afterFrom life (if l = life then rows + 1 else rows) rest
  | .asked l _ _ _ :: rest => (if l = life then [rows] else []) ++ afterFrom life rows rest
  | _ :: rest => afterFrom life rows rest

/-- Where each question of `life` came among the rows of that life (`Asked.after`): for each
question of the life, in the order of the log, how many rows of the life the log held before
it. -/
def asksAfter (life : Nat) (log : List EmittedRow) : List Nat :=
  afterFrom life 0 log

/-- Ask a question (`ask`, the MCP tool `ask`) of the session `session` of the attempt
`attempt` into the current life, under the cap `maxEmitted` (`max_emitted`; `none`: no cap) on
its rows and questions together: the number of the question the tool asks the answer to, or why
it is refused, as an emit is. `same n`: whether the question of number `n` of the life has the
value of the one asked, as the tool compares them. When one has, the tool asks the answer to the
first such, and appends nothing; else the question is numbered by the questions the life held. -/
def ask (maxEmitted : Option Nat) (attempt : Nat) (session : String) (same : Nat → Bool) (log : List EmittedRow) :
    List EmittedRow × Except EmitRefusal Nat :=
  match currentLife log with
  | none => (log, .error .notBegun)
  | some life =>
    if complete life log then (log, .error .ended)
    else
      let held := (asksOf life log).length
      match (List.range held).find? same with
      | some number => (log, .ok number)
      | none =>
        if room maxEmitted (heldOf life log) then (log ++ [.asked life held attempt session], .ok held)
        else (log, .error .full)

/-- What a resume gives the flow driver of the questions of a task it skips, whose last journal
row names `life` (`asks_after_of`): where each question of that life came among its rows
(`asksAfter`), when the life is complete; `none` when it is not. -/
def asksAfterOf (life : Nat) (log : List EmittedRow) : Option (List Nat) :=
  if complete life log then some (asksAfter life log) else none

/-- The questions the runner tells a new session of the task as it starts, a fresh hop or
attempt, beside the rows (`told`): the questions of the current life, in the order of the log;
nothing when no life began. -/
def toldAsks (log : List EmittedRow) : List (Nat × Nat × String) :=
  match currentLife log with
  | none => []
  | some life => asksOf life log

end Emitted

end Contraagent
