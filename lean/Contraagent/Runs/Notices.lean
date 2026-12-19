/-!
# The notices of a task

What `src/contraagent/_internal/runs/notices.py` decides: the notices sent to one task while
it is queued or runs, which of them each session of its coding agent, or its Python
function, is handed, and when. A task's notices are one log of the run
(`notices/<key>.jsonl`), and every change of it appends one row under the lock of the run's
notices, so the hooks of one launch that run at once (Codex runs the hooks of parallel tool
calls together) and the senders in other processes and on the flow loop change it one after
another.

A notice is sent by a person (`contraagent notice send`) or by flow code (`Pending.notify`),
and numbered from 0 by its place among the notices sent. An answer is a notice of flow code
too: the answer to a question the task's coding agent asked through the tool `ask`
(`Runs/Emitted.lean`), which flow code sends with `Ask.answer` (`sendAnswer`), or which the run
sends with no value, as the text `noReader` or `noAnswer` (`Pipeline/Pipeline.lean`). It names the
question it answers (`answers`) by the life it was asked in and its number, and a life holds one answer of each question at most. A send is refused when the task's
current life ended (`ended`), when the current life holds `maxNotices` notices already
(`full`), or when the text is longer than `maxLength` (`long`); a cap that is `none` refuses
nothing. A refused notice of flow code is recorded (`refused`), so the run shows that it was
not delivered, with no more of its text than `maxLength` characters (`recorded`), since every
hook of the task reads the log; a refused notice of a person is not, since the command tells
the person.

Every notice of flow code has an id (`NoticeId`), which its row records: by default its position,
the flow call that sent it and its number among that flow call's notices to the task, from 0; or
a name that flow code gives it (`Pending.notify(..., id=)`). A person's notice and an answer have
none. An id takes effect once in a life: a second send of the id with the text the log records of the first, in that life, adds no
row and gives the first notice's number or refusal (its ticket); a send of the id with another
text is refused `reused` and recorded. The run names the life an id takes effect in: the current
one, or, of a task a resume skipped, the life of the task's record. What flow code reads of a notice it sent is its outcome (`outcome`): `handed`
once a row hands it to a session, `untaken` once its life ended with no session handed it, or the
refusal it got as it was sent.

A task's life is the task in one invocation of the run: its notices, and the rows and questions
of its emitted rows log (`Runs/Emitted.lean`), belong to it, and this log numbers it. The run closes the task's log
as the task ends (`close`), as it is deferred, and as a running task is cancelled
(`cancelOne` of `Pipeline/Pipeline.lean`); and as a resume of the same run opens it, it
closes every log that the earlier invocation left open (a task deferred, or running when
that invocation was killed), before it queues anything. A resume that queues the task again then begins a new life (`reopen`), as it
queues it, so that a notice sent while the task is queued is held. A row's life is the number of
`reopened` rows before it. The sessions of a life are handed every notice of a person, sent
in any life, and the notices of flow code sent in that life only: flow code that runs again
on a resume sends its notices again, and a person's notice stays in force. As the run writes
a task's journal row, it records whether flow code sent the task's current life a notice
(`notified`), which the monitor shows and no resume reads: a finished attempt's result is final
whatever its life was handed. Once the queue reported that a resume skipped the task, the
notices that flow code sends it again reach a life that ended, and are refused.

The emitted rows log begins its life as the task first starts in the invocation, under the number
of this log's current life (`Emitted.begin`), so a question and its answer belong to the same
life. An answer names the question by that life and the question's number, and is handed only by
the tool `ask`, to a session of the life it was sent in that asks for the answer to that question
(`handAnswer`, an `answered` row), once to each session; no take hands it, at any point, so no
hook does. A new session is told the answers the sessions of its life were handed so far to the
questions of that life (`toldAnswers`), beside the questions themselves (`Emitted.toldAsks`). An answer to a question of a life that ended is refused and recorded, as a
notice of flow code to an ended life is: by the log, once its current life ended, and by the run,
which knows the life that asked the question ended (`ended`), as of a task a resume skipped. A
refused answer names the question it answered.

A session is one session of the coding agent: the first round of a hop and the rounds that
resume it. A fresh hop or a fresh attempt is a new session, which holds none of what the
earlier ones were handed, so each session is handed every notice eligible in its life. It
is handed them at four points: as its first round begins (`start`, with the prompt), as a
later round of it begins (`resume`, with that round's prompt), at a turn's end (`turn`, by
the hook of its coding agent that runs after a turn's tool calls and before the next model
call), and when the agent would stop (`final`: a notice handed then keeps the agent
working). A Python task reads its notices with `contraagent.notices()`: the task's attempt
is its session, it is handed them when the function reads them (`read`), and the iteration ends
once the current life ended (`ask`), so a cancel lets the function return. An answer is handed
at none of these points.

Left out: the text's meaning (only its length is read: no decision reads what a refusal
records of it; the text of an answer is its value as JSON, or `noReader` or `noAnswer`, which is
no JSON), what the tool `ask` tells a session whose question has no answer (to end its turn, and
to call it again with the same question when the session goes on), when a notice was sent, the flow
call that sent one and the causes and read positions it records, how each coding agent
shows a notice to its model, and a write that was cut (`Runs/Files.lean`). A notice handed
to a hook counts as handed: whether the model read it is not decided here.
-/

namespace Contraagent

/-- Where in a session a notice is handed (`Point`). -/
inductive NoticePoint where
  | start
  | resume
  | turn
  | final
  | read
  deriving DecidableEq, Repr

/-- Who sent a notice (`Sender`): a person, with `contraagent notice send`, or flow code,
with `Pending.notify`. -/
inductive NoticeSender where
  | person
  | flow
  deriving DecidableEq, Repr

/-- Why a send was refused (`Refusal`): the task's current life ended, it holds the most
notices a life may hold, the text is longer than a notice may be, or flow code sent the life a
notice of the same id with another text (`reused`). -/
inductive NoticeRefusal where
  | ended
  | full
  | long
  | reused
  deriving DecidableEq, Repr

/-- The id of a notice of flow code (`NoticeId`): a name that flow code gave it
(`Pending.notify(..., id=)`), or, by default, its position (`Position`): the flow call that sent it
and its number among that flow call's notices to the task, from 0. -/
inductive NoticeId where
  | named (id : String)
  | position (call : String) (number : Nat)
  deriving DecidableEq, Repr

/-- A row of a task's notices log. `sent`: a notice from `sender`, numbered from 0 by its
place among the sent rows; a row that names no sender is a person's. `answers`: the question
it answers, for an answer of flow code, as the life the question was asked in and its number;
`none` for any other notice. `handed`: the notices of those numbers handed to the session `session` at `point`,
in that order. `id`: the notice's id, for a notice of flow code; `none` for
a person's notice and an answer. `refused`: a notice of flow code that was not
sent, and why, with its id; it is neither numbered nor handed. Its `text` is what `recorded` keeps of the notice's text, and `length` the
whole text's length when that is its first characters only; `answers` the question a refused
answer answered. `closed`: the task's current life ended; no notice is sent or handed after it
in that life. `reopened`: a new life of the task began. `answered`: the tool `ask` handed the
session `session` the answer of number `number`. -/
inductive NoticeRow where
  | sent (sender : NoticeSender) (text : String) (answers : Option (Nat × Nat)) (id : Option NoticeId)
  | handed (session : String) (point : NoticePoint) (numbers : List Nat)
  | refused (reason : NoticeRefusal) (text : String) (length : Option Nat) (answers : Option (Nat × Nat))
      (id : Option NoticeId)
  | closed
  | reopened
  | answered (session : String) (number : Nat)
  deriving DecidableEq, Repr

/-- What became of a notice of flow code (`Outcome`): a session of the task took it
(`handed`); it was sent, and its life ended before any session took it (`untaken`); or it was
refused as it was sent, and why (`refused`). -/
inductive NoticeOutcome where
  | handed
  | untaken
  | refused (reason : NoticeRefusal)
  deriving DecidableEq, Repr

/-- What a send of flow code gives flow code to await: the number of the notice in the log, or why
it was refused. Its outcome is what the log says of it (`Notices.outcome`). -/
abbrev NoticeTicket := Except NoticeRefusal Nat

/-- A notice as the log holds it (`Notice`): who sent it, in which life, and the question it
answers, if it is an answer, as the question's life and its number. Its number is its place
among the notices; its text is left out. -/
structure Notice where
  sender : NoticeSender
  life : Nat
  answers : Option (Nat × Nat) := none
  deriving DecidableEq, Repr

/-- Whether a notice is eligible in life `life`, that is, handed to the sessions of that
life as they take their notices: a person's in every life, flow code's only in the life it was
sent in; never an answer, which the tool `ask` alone hands (`handAnswer`). -/
def Notice.eligible (notice : Notice) (life : Nat) : Bool :=
  notice.answers.isNone &&
    match notice.sender with
    | .person => true
    | .flow => notice.life == life

namespace Notices

/-- How many notices were sent. -/
def sentCount : List NoticeRow → Nat
  | [] => 0
  | .sent _ _ _ _ :: rest => sentCount rest + 1
  | _ :: rest => sentCount rest

/-- The task's current life: how many `reopened` rows the log holds. -/
def life : List NoticeRow → Nat
  | [] => 0
  | .reopened :: rest => life rest + 1
  | _ :: rest => life rest

/-- The notices of `log`, in the order sent, when its first row is of life `first`. -/
def noticesFrom (first : Nat) : List NoticeRow → List Notice
  | [] => []
  | .sent sender _ answers _ :: rest => ⟨sender, first, answers⟩ :: noticesFrom first rest
  | .reopened :: rest => noticesFrom (first + 1) rest
  | _ :: rest => noticesFrom first rest

/-- The notices sent, in the order sent: notice `n` is at place `n`. -/
def notices (log : List NoticeRow) : List Notice :=
  noticesFrom 0 log

/-- Whether notice `n` of `log` is eligible in life `life`; a number no notice has is not. -/
def eligibleIn (life : Nat) (log : List NoticeRow) (n : Nat) : Bool :=
  match (notices log)[n]? with
  | some notice => notice.eligible life
  | none => false

/-- The numbers of the notices eligible in life `life`, in the order sent. -/
def eligible (life : Nat) (log : List NoticeRow) : List Nat :=
  (List.range (sentCount log)).filter (eligibleIn life log)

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

/-- Whether the current life ended after `row`, given whether it had ended before it. -/
def ends (ended : Bool) : NoticeRow → Bool
  | .closed => true
  | .reopened => false
  | _ => ended

/-- Whether the task's current life ended: the last of the `closed` and `reopened` rows is
`closed`. -/
def closed (log : List NoticeRow) : Bool :=
  log.foldl ends false

/-- How many notices the current life holds after `row`, given how many it held before: an
answer is not counted, for the cap of the kind on rows and questions (`max_emitted`) bounds the
questions, and so the answers. -/
def holds (count : Nat) : NoticeRow → Nat
  | .sent _ _ none _ => count + 1
  | .reopened => 0
  | _ => count

/-- How many notices the current life holds: those sent since the last `reopened` row that
answer no question. -/
def held (log : List NoticeRow) : Nat :=
  log.foldl holds 0

/-- The notices eligible in the current life that `session` was not handed yet, in the
order they were sent (`pending`). -/
def pending (session : String) (log : List NoticeRow) : List Nat :=
  (eligible (life log) log).filter fun n => !(handedTo session log).contains n

/-- Why `send` refuses `text` (`refusal`), in this order: the current life ended, it holds
`maxNotices` notices already, or the text is longer than `maxLength`; `none` when it sends
it. -/
def refusal (text : String) (maxNotices maxLength : Option Nat) (log : List NoticeRow) :
    Option NoticeRefusal :=
  if closed log then some .ended
  else if maxNotices.any (· ≤ held log) then some .full
  else if maxLength.any (· < text.length) then some .long
  else none

/-- What the log records of the text of a refused notice under the cap `maxLength`
(`recorded`): its first `maxLength` characters and its length, when it is longer; else the
text, and no length. -/
def recorded (text : String) (maxLength : Option Nat) : String × Option Nat :=
  match maxLength with
  | some cap => if cap < text.length then (String.ofList (text.toList.take cap), some text.length) else (text, none)
  | none => (text, none)

/-- The log after a send from `sender` under the cap `maxLength` was refused for `reason`: a
refusal of flow code's notice is recorded, with what `recorded` keeps of its text; a person's
is not. -/
def refuse (sender : NoticeSender) (reason : NoticeRefusal) (text : String) (maxLength : Option Nat)
    (log : List NoticeRow) : List NoticeRow :=
  match sender with
  | .person => log
  | .flow => log ++ [.refused reason (recorded text maxLength).1 (recorded text maxLength).2 none none]

/-- Send a notice from `sender` (`send`), under the caps `maxNotices` and `maxLength`: its
number, or `none` when it is refused. -/
def send (sender : NoticeSender) (text : String) (maxNotices maxLength : Option Nat) (log : List NoticeRow) :
    List NoticeRow × Option Nat :=
  match refusal text maxNotices maxLength log with
  | none => (log ++ [.sent sender text none none], some (sentCount log))
  | some reason => (refuse sender reason text maxLength log, none)

/-- Hand `session` at `point` the notices it was not handed yet (`take`): none once the
current life ended. -/
def take (session : String) (point : NoticePoint) (log : List NoticeRow) : List NoticeRow × List Nat :=
  if closed log then (log, [])
  else
    let numbers := pending session log
    if numbers.isEmpty then (log, []) else (log ++ [.handed session point numbers], numbers)

/-- One round of `contraagent.notices()` in a Python task (`ask`): hand the task's attempt
`session` the notices it was not handed yet, at `read`, and whether the iteration ends,
which it does once the current life ended. -/
def ask (session : String) (log : List NoticeRow) : List NoticeRow × List Nat × Bool :=
  if closed log then (log, [], true)
  else
    let (log, numbers) := take session .read log
    (log, numbers, false)

/-- The task's current life ended (`close`). -/
def close (log : List NoticeRow) : List NoticeRow :=
  if closed log then log else log ++ [.closed]

/-- A new life of the task begins (`reopen`): when the current one ended; otherwise the
current one goes on. -/
def reopen (log : List NoticeRow) : List NoticeRow :=
  if closed log then log ++ [.reopened] else log

/-- Whether the agent goes on working when it would stop (`final`): when it was handed a
notice then. -/
def continues (handed : List Nat) : Bool :=
  !handed.isEmpty

/-- Whether flow code sent the current life a notice after `row`, given whether it had before
it: a notice of flow code that was refused does not count, and a new life holds none. -/
def notifies (told : Bool) : NoticeRow → Bool
  | .sent .flow _ _ _ => true
  | .reopened => false
  | _ => told

/-- Whether flow code sent the task's current life a notice that the log holds (`notified`):
a `sent` row of flow code after the last `reopened` row, an answer too. The run records it in
the task's journal row as it writes it. The notices of a person and the refused notices of flow
code do not count. -/
def notified (log : List NoticeRow) : Bool :=
  log.foldl notifies false

/-! ## Answers -/

/-- The text of an answer the run sends when no flow call read the task's questions as the
question came (`NO_READER`): no JSON, so no value an answer of flow code holds. -/
def noReader : String := "no_reader"

/-- The text of an answer the run sends when nothing could answer the question any more
(`NO_ANSWER`). -/
def noAnswer : String := "no_answer"

/-- The number of the notice of the current life that answers the question `question` of the
life `life` (`answer_of`): a notice of flow code sent in the current life that names that
life and that number; `none` when there is none. -/
def answerOf (life question : Nat) (log : List NoticeRow) : Option Nat :=
  (List.range (sentCount log)).find? fun n => (notices log)[n]? == some ⟨.flow, Notices.life log, some (life, question)⟩

/-- Send the answer `text` to the question `question` of the life `life` (`send_answer`,
for `Ask.answer`, and the run's answers with no value): with its number, a notice of flow code that
names the life and the number. A second answer to a question the current life answered, the same
life and number, changes nothing. An answer to a life
that ended is refused and recorded as a notice of flow code to an ended life is: once the
current life ended, or when the run knows the life that asked the question ended (`ended`). An
answer is under no cap of the notices: the cap on rows and questions (`max_emitted`) bounds the
questions, and so the answers. -/
def sendAnswer (life question : Nat) (text : String) (ended : Bool) (log : List NoticeRow) :
    List NoticeRow × Option Nat :=
  if (answerOf life question log).isSome then (log, none)
  else if ended || closed log then (log ++ [.refused .ended text none (some (life, question)) none], none)
  else (log ++ [.sent .flow text (some (life, question)) none], some (sentCount log))

/-- The numbers of the answers the tool `ask` handed to `session`, in the order it handed
them. -/
def answersHandedTo (session : String) : List NoticeRow → List Nat
  | [] => []
  | .answered s n :: rest => (if s == session then [n] else []) ++ answersHandedTo session rest
  | _ :: rest => answersHandedTo session rest

/-- The tool `ask` of the session `session` asks for the answer to the question `question` of the
life `life` (`hand_answer`): the number of the answer of the current life that names that
life and that number, which it hands the session, recording the handing the first time; `none`
while there is none, and once the current life ended. -/
def handAnswer (session : String) (life question : Nat) (log : List NoticeRow) : List NoticeRow × Option Nat :=
  if closed log then (log, none)
  else
    match answerOf life question log with
    | none => (log, none)
    | some n => if (answersHandedTo session log).contains n then (log, some n) else (log ++ [.answered session n], some n)

/-- Whether the tool `ask` handed any session the answer of number `n`. -/
def answerHanded (log : List NoticeRow) (n : Nat) : Bool :=
  log.any fun
    | .answered _ m => m == n
    | _ => false

/-- What the runner tells a new session of the task as it starts, beside the questions of its
life `life` (`Emitted.toldAsks`): each answer of the current life that a session was
handed, to a question of the life `life`, as the question's number and the answer's, in
the order sent. -/
def toldAnswers (life : Nat) (log : List NoticeRow) : List (Nat × Nat) :=
  (List.range (sentCount log)).filterMap fun n =>
    match ((notices log)[n]? : Option Notice) with
    | some { sender := .flow, life := l, answers := some (asked, q) } =>
      if l == Notices.life log && asked == life && answerHanded log n then some (q, n) else none
    | _ => none

/-! ## The ids of the notices of flow code, and their outcome -/

/-- Each row of `log` with its life and the number of notices sent before it, when its first
row is of life `life` and `count` notices were sent before it. -/
def placed (life count : Nat) : List NoticeRow → List (Nat × Nat × NoticeRow)
  | [] => []
  | row :: rest =>
    (life, count, row) :: placed (match row with | .reopened => life + 1 | _ => life)
      (match row with | .sent .. => count + 1 | _ => count) rest

/-- What a row of life `l`, after `n` notices were sent, says of a notice of flow code with the
id `id` in life `life`: of a `sent` row, what it records of its text and its number; of a
`refused` row for any reason but `reused`, what it records of its text and its refusal. -/
def namedAt (life : Nat) (id : NoticeId) : Nat × Nat × NoticeRow → Option ((String × Option Nat) × NoticeTicket)
  | (l, n, .sent .flow text none (some i)) => if l = life ∧ i = id then some ((text, none), .ok n) else none
  | (l, _, .refused reason text length none (some i)) =>
    if l = life ∧ i = id ∧ reason ≠ .reused then some ((text, length), .error reason) else none
  | _ => none

/-- The first notice of flow code with the id `id` in life `life` (`named`): what the log
records of its text (`recorded`) and its ticket; `none` when the life holds none. A notice
refused `reused` is not the id's notice: it names the id's notice of another text. -/
def named (life : Nat) (id : NoticeId) (log : List NoticeRow) : Option ((String × Option Nat) × NoticeTicket) :=
  (placed 0 0 log).findSome? (namedAt life id)

/-- Send a notice of flow code with the id `id` (`notify`), under the caps `maxNotices` and
`maxLength`, whose id takes effect in life `life`, the current life or, of a task a resume
skipped, the life of its record: when that life holds a notice of the id, of the same text as
the log records it, nothing changes and the send gives that notice's ticket; of another text,
it is refused `reused` and recorded. Otherwise it is sent as `send` sends it, with its id on its
row, or refused and recorded with its id. -/
def notify (life : Option Nat) (id : NoticeId) (text : String) (maxNotices maxLength : Option Nat)
    (log : List NoticeRow) : List NoticeRow × NoticeTicket :=
  match (match life with | some l => named l id log | none => none) with
  | some (record, ticket) =>
    if record = recorded text maxLength then (log, ticket)
    else (log ++ [.refused .reused (recorded text maxLength).1 (recorded text maxLength).2 none (some id)], .error .reused)
  | none =>
    match refusal text maxNotices maxLength log with
    | none => (log ++ [.sent .flow text none (some id)], .ok (sentCount log))
    | some reason =>
      (log ++ [.refused reason (recorded text maxLength).1 (recorded text maxLength).2 none (some id)], .error reason)

/-- Whether `row` hands a session the notice `n` at a point (`handed`). -/
def handsNotice (n : Nat) : NoticeRow → Bool
  | .handed _ _ numbers => numbers.contains n
  | _ => false

/-- Whether the life `life` ended in `log`: a later life began, or it is the current life and
it ended. -/
def lifeEnded (life : Nat) (log : List NoticeRow) : Bool :=
  decide (life < Notices.life log) || (life == Notices.life log && closed log)

/-- What became of the notice of `ticket` (`outcome`): its refusal; `handed` once a row hands
it to a session; `untaken` once its life ended with no row handing it; `none` while its life
goes on and no session took it. -/
def outcome (log : List NoticeRow) : NoticeTicket → Option NoticeOutcome
  | .error reason => some (.refused reason)
  | .ok n =>
    if log.any (handsNotice n) then some .handed
    else
      match (notices log)[n]? with
      | some notice => if lifeEnded notice.life log then some .untaken else none
      | none => none

end Notices

end Contraagent
