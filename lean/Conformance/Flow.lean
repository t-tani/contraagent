import Lean.Data.Json
import Contraagent.Dispatch.Flow
import Conformance.Notices

/-!
# Scenarios of the flow driver

A scenario is the calls a run of flows made on its driver, in order: Tasks created, tasks
created and waited for, results of the queue, results, rows and questions given, Tasks
cancelled and ended, the driver's own steps, the rows and the questions the queue found and
flow code read through a reader, the questions answered, the notices flow code sent, and the
`Arrivals` flow code created, added sources to, read and closed. `runScenario` plays them on
the specification and returns what each call answers, then the tasks given to the queue, the
keys cancelled on it, the state of each flow call and, when flow code read through a reader,
what each gave and the ids of the readers that wait before each call and after the last; when
flow code read through an `Arrivals`, what each gave and the rows the driver recorded; and when
a call was about the questions, the questions that got an answer. `tests/lean/flow_scenarios.py` runs the flows on
`FlowDriver`, which makes those calls, and compares.
-/

namespace Conformance.Flow

open Lean (FromJson ToJson Json)
open Contraagent

/-- A source of an `Arrivals`: the task of `task`, the outcome of the `place`-th notice flow code sent
the task of `outcome`, or the `place`-th deadline the flow call of id `deadline` made. -/
structure SourceSpec where
  task : Option String := none
  outcome : Option String := none
  place : Option Nat := none
  deadline : Option String := none
  deriving FromJson

/-- An item of an `Arrivals`: a row of the task of `key` (`row`), the outcome of the `notice`-th
notice flow code sent it (`notice`), its question of number `ask`, the `deadline`-th deadline the
flow call of id `call` made (with the empty key), or its result (all null); in a record, and in
what the run answers of an item, with its mark (`mark`): a string, the id of the journal row of a
result's attempt; a number, the life of a row or a question; `{"notice": n}`, the number of the
notice of an outcome; `{"deadline": n}`, the number of a deadline. -/
structure ItemSpec where
  key : String
  row : Option Nat := none
  notice : Option Nat := none
  ask : Option Nat := none
  call : Option String := none
  deadline : Option Nat := none
  mark : Option Json := none
  deriving FromJson

/-- The ticket of a notice as a mark writes it: its number, or the name of its refusal. -/
def ticketOfJson (json : Json) : Option NoticeTicket :=
  match json.getNat? with
  | .ok n => some (.ok n)
  | .error _ =>
    match json.getStr? with
    | .ok name =>
      ([NoticeRefusal.ended, .full, .long, .reused].find? (Conformance.Notices.refusalName · == name)).map .error
    | .error _ => none

/-- A mark as a scenario writes it: a string for an attempt, a number for a life, an object with
the notice's ticket for a notice, and one with the deadline's number for a deadline. -/
def markOfJson (json : Json) : Option ArrivalMark :=
  match json.getStr? with
  | .ok id => some (.attempt id)
  | .error _ =>
    match json.getNat? with
    | .ok n => some (.life n)
    | .error _ =>
      match ((json.getObjVal? "notice").toOption).bind ticketOfJson with
      | some t => some (.notice t)
      | none => ((json.getObjValAs? Nat "deadline").toOption).map .deadline

def ItemSpec.markValue (spec : ItemSpec) : Option ArrivalMark :=
  spec.mark.bind markOfJson

def SourceSpec.source (spec : SourceSpec) : ArrivalSource :=
  match spec.outcome, spec.deadline with
  | some key, _ => .outcome key (spec.place.getD 0)
  | none, some call => .deadline call (spec.place.getD 0)
  | none, none => .task (spec.task.getD "")

def ItemSpec.item (spec : ItemSpec) : ArrivalItem :=
  { key := spec.key, row := spec.row, notice := spec.notice, ask := spec.ask,
    deadline := spec.deadline.map fun n => (spec.call.getD "", n) }

/-- An item as JSON: its key and its row, and the notice of an outcome, the number of a question
and the flow call and the number of a deadline, each only for such an item. -/
def itemJson (item : ArrivalItem) : Json :=
  let base := [("key", (item.key : Json)), ("row", match item.row with | some n => (n : Json) | none => Json.null)]
  let notice := match item.notice with | some n => [("notice", (n : Json))] | none => []
  let ask := match item.ask with | some n => [("ask", (n : Json))] | none => []
  let deadline := match item.deadline with
    | some d => [("call", (d.1 : Json)), ("deadline", (d.2 : Json))]
    | none => []
  Json.mkObj (base ++ notice ++ ask ++ deadline)

def markJson : Option ArrivalMark → Json
  | some (.attempt id) => id
  | some (.life n) => n
  | some (.notice (.ok n)) => Json.mkObj [("notice", n)]
  | some (.notice (.error r)) => Json.mkObj [("notice", Conformance.Notices.refusalName r)]
  | some (.deadline n) => Json.mkObj [("deadline", n)]
  | none => Json.null

def arrivalsState : ArrivalsState → String
  | .«open» => "open"
  | .ended => "ended"
  | .closed => "closed"

def readerState : ReaderState → String
  | .«open» => "open"
  | .ended => "ended"
  | .closed => "closed"

/-- What flow code gets from `nextItem` or `nextArrival`: the item, `ended`, `waits` or `refused`. -/
def nextItem : NextItem → Json
  | .item item => itemJson item
  | .ended => "ended"
  | .waits => "waits"
  | .refused => "refused"

/-- One call. `op`: `create` (with `parent`), `add` and `wait` (with `call`, `key`,
`cancelUnawaited`), `result` (with `key`, `stop`, `emitted`, how many rows the task emitted, 0 when
it is missing, and `asks`, the positions of the questions it asked, none when it is missing),
`give`, `cancelled` and `ended` (with `call`, and `how`), `closeStuck` and `endStuck` (with `flag`:
a callback is ready), `cancelRest`, `closeRest` or `attach`; `emitted` (a new row of `key`), `asked`
(a new question of `key`), `read` (flow code in `call` begins to read the rows and the questions of
`key`), `nextItem` (flow code in `call`, the flow call that created the reader when it is missing,
asks the reader of `reader` for its next item), `answer` (flow code or the run answers question
`question` of `key`), `waitsForTasks` (with `flag`: a callback is ready; whether only a task may
answer a flow call), `notify` (flow code in `call` sends a notice to the task of `key`); `arrivals`
(flow code in `call` creates an `Arrivals` of `sources`, given its record, `oracle`), `addSource`
(with `arrivals`, the id of an `Arrivals`, and `source`), `nextArrival` (flow code in `call`, the flow
call that created the `Arrivals` when it is missing, asks it for its next item, and the run marks
the items of `marks` with theirs, any other with none), `closeArrivals` (with `arrivals`) and
`started` (the queue started the task of `key`); `deadline` (flow code in `call` makes a deadline
that passes at `time`; `flag`: the run wrote its row), `tick` (the run reads the clock at `time`)
and `dueRecorded` (the records give the deadlines they name). A flow call is named by its id. -/
structure Op where
  op : String
  parent : Option String
  call : Option String
  key : String
  cancelUnawaited : Bool
  stop : String
  how : String
  flag : Bool
  emitted : Option Nat
  reader : Option Nat := none
  arrivals : Option Nat := none
  sources : Option (List SourceSpec) := none
  source : Option SourceSpec := none
  oracle : Option (List ItemSpec) := none
  marks : Option (List ItemSpec) := none
  asks : Option (List Nat) := none
  question : Option Nat := none
  time : Option Int := none
  deriving FromJson

structure Scenario where
  replay : List (String × Nat)
  ops : List Op
  deriving FromJson

/-- The path of a flow call's id. -/
def path (id : String) : FlowCallPath :=
  (id.splitOn ".").map String.toNat!

def state : FlowCallState → String
  | .running => "running"
  | .returned => "returned"
  | .raised => "raised"
  | .closed => "closed"

def how : String → TaskEnd
  | "cancelled" => .cancelled
  | "raised" => .raised
  | _ => .returned

/-- The flow call that reads the reader of `id`: `call`, or with none, the flow call that created it. -/
def readerCall (s : FlowDriverState) (call : Option FlowCallPath) (id : Nat) : FlowCallPath :=
  call.getD (((s.readers.find? (·.id == id)).map (·.call)).getD [])

/-- Play one call: the record after it, and what it answers. -/
def step (sc : Scenario) (s : FlowDriverState) (op : Op) : FlowDriverState × Json :=
  let call := op.call.map path
  match op.op with
  | "create" =>
    let (s, made) := s.create (op.parent.map path)
    (s, made.id)
  | "add" => (s.add call op.key op.cancelUnawaited, Json.null)
  | "wait" =>
    let (s, atOnce) := s.wait call op.key
    (s, atOnce)
  | "result" =>
    (FlowDriverState.followUp sc.replay s
      { key := op.key, stop := op.stop, emitted := op.emitted.getD 0, asks := op.asks.getD [] }, Json.null)
  | "give" =>
    let (s, key) := s.give
    (s, match key with | some k => (k : Json) | none => Json.null)
  | "cancelled" => (s.cancelled (call.getD []), Json.null)
  | "ended" =>
    let (s, ended) := s.ended (call.getD []) (how op.how)
    (s, match ended with | some st => (state st : Json) | none => Json.null)
  | "closeStuck" =>
    let (s, closed) := s.closeStuck op.flag
    (s, closed)
  | "endStuck" => (s.endStuck op.flag, Json.null)
  | "cancelRest" => (s.cancelRest, Json.null)
  | "closeRest" => (s.closeRest, Json.null)
  | "attach" => (s.attach, Json.null)
  | "emitted" => (s.emitted op.key, Json.null)
  | "read" =>
    let (s, id) := s.read (call.getD []) op.key
    (s, id)
  | "nextItem" =>
    let (s, got) := s.nextItem (readerCall s call (op.reader.getD 0)) (op.reader.getD 0)
    (s, nextItem got)
  | "notify" =>
    let (s, number) := s.notify (call.getD []) op.key
    (s, match number with | some n => (n : Json) | none => Json.null)
  | "arrivals" =>
    let (s, id) := s.arrivals (call.getD []) ((op.oracle.getD []).map ItemSpec.item)
      ((op.oracle.getD []).map (·.markValue)) ((op.sources.getD []).map SourceSpec.source)
    (s, match id with | some i => (i : Json) | none => Json.null)
  | "addSource" =>
    (s.addSource (op.arrivals.getD 0) ((op.source.map SourceSpec.source).getD (.task "")), Json.null)
  | "nextArrival" =>
    let id := op.arrivals.getD 0
    let reader := call.getD (((s.arrivalsOf id).map (·.call)).getD [])
    let marks := op.marks.getD []
    let env : ArrivalsEnv :=
      { markOf := fun item => ((marks.find? fun m => m.key == item.key && m.row == item.row && m.ask == item.ask
          && m.deadline == item.deadline.map (·.2)).bind (·.markValue)) }
    let (s, got) := s.nextArrival env reader id
    (s, nextItem got)
  | "closeArrivals" => (s.closeArrivals (op.arrivals.getD 0), Json.null)
  | "started" => (s.started op.key, Json.null)
  | "asked" =>
    let (s, unread) := s.asked op.key
    (s, unread)
  | "answer" =>
    let (s, taken) := s.answer op.key (op.question.getD 0)
    (s, taken)
  | "waitsForTasks" => (s, s.waitsForTasks op.flag)
  | "deadline" =>
    let (s, number) := s.deadline (call.getD []) (op.time.getD 0) op.flag
    (s, match number with | some n => (n : Json) | none => Json.null)
  | "tick" => (s.tick (op.time.getD 0), Json.null)
  | "dueRecorded" => (s.dueRecorded, Json.null)
  | _ => (s, "unknown call")

/-- Play a scenario from its JSON: what each call answers, then the tasks given to the
queue and the keys cancelled on it, the first first, the state of each flow call and how
many run; and, when flow code read through a reader, each reader: its id, key, the items it gave
and its state, and the ids of the readers that wait before each call and after the last; and, when
flow code read through an `Arrivals`, each `Arrivals`: its id, its flow call's id, its number, the
items it gave, whether it follows its record and its state, then the rows the driver recorded, the
first first, with their marks, and the ids of the `Arrivals` that wait before each call and after
the last; and, when a call was about the questions, the questions that got an answer, each by its
key and number, in the order they got it. -/
def runScenario (text : String) : Json :=
  match Json.parse text >>= fun json => (FromJson.fromJson? json : Except String Scenario) with
  | .error message => Json.mkObj [("error", message)]
  | .ok sc =>
    let waitingOf := fun (s : FlowDriverState) =>
      Json.arr ((s.arrivalsMade.filter (·.waiting)).map fun (a : Arrivals) => (a.id : Json)).toArray
    let readersWaitingOf := fun (s : FlowDriverState) =>
      Json.arr ((s.readers.filter (·.waiting)).map fun (r : Reader) => (r.id : Json)).toArray
    let (s, answers, waits, readerWaits) := sc.ops.foldl
      (fun (acc : FlowDriverState × Array Json × Array Json × Array Json) op =>
        let before := waitingOf acc.1
        let readersBefore := readersWaitingOf acc.1
        let (s, answer) := step sc acc.1 op
        (s, acc.2.1.push answer, acc.2.2.1.push before, acc.2.2.2.push readersBefore))
      ({}, #[], #[], #[])
    let names := fun (keys : List String) => Json.arr (keys.map fun (key : String) => (key : Json)).toArray
    let shown := [("answers", Json.arr answers), ("sent", names s.sent.reverse), ("cancels", names s.cancels.reverse),
      ("states", Json.arr (s.calls.map fun call => Json.arr #[call.path.id, state call.state]).toArray),
      ("running", (s.running : Json))]
    let readers := s.readers.map fun r =>
      Json.arr #[r.id, r.key, Json.arr (r.taken.map itemJson).toArray, readerState r.state]
    let shown := if readers.isEmpty then shown
      else shown ++ [("readers", Json.arr readers.toArray), ("readerWaits", Json.arr (readerWaits.push (readersWaitingOf s)))]
    let made := s.arrivalsMade.map fun a =>
      Json.arr #[a.id, a.call.id, a.number, Json.arr (a.taken.map itemJson).toArray, a.follows, arrivalsState a.state]
    let recorded := s.arrivalRows.reverse.map fun row =>
      Json.arr #[row.call, row.arrivals, row.place, itemJson row.item, markJson row.mark]
    let shown := if made.isEmpty then shown
      else shown ++ [("arrivals", Json.arr made.toArray), ("arrivalRows", Json.arr recorded.toArray),
        ("waits", Json.arr (waits.push (waitingOf s)))]
    let questions := ["asked", "answer", "waitsForTasks"]
    Json.mkObj (if !sc.ops.any (fun op => questions.contains op.op) then shown
      else shown ++
        [("answered", Json.arr (s.answered.map fun q => Json.arr #[(q.1 : Json), (q.2 : Json)]).toArray)])

end Conformance.Flow
