import Lean.Data.Json
import Contraagent.Dispatch.Flow
import Conformance.Notices

/-!
# Scenarios of the flow driver

A scenario is the calls a run of flows made on its driver, in order: Tasks created, tasks
created and waited for, results of the queue, results and rows given, Tasks cancelled and
ended, the driver's own steps, the emitted rows the queue found and flow code read, the
`Arrivals` flow code created, added sources to, read and closed, and the questions the queue
found, which flow code read through an `Asks` and answered, and those the driver closed.
`runScenario` plays them on the specification and returns what each call answers, then the
tasks given to the queue, the keys cancelled on it, the state of each flow call and, when
flow code read emitted rows, what each `EmittedRows` got; when flow code read through an
`Arrivals`, what each gave and the rows the driver recorded; and when a call was about the
questions, what each `Asks` gave, the questions that got an answer, and the ids of the `Asks`
that wait before each call and after the last. `tests/lean/flow_scenarios.py` runs the flows on
`FlowDriver`, which makes those calls, and compares.
-/

namespace Conformance.Flow

open Lean (FromJson ToJson Json)
open Contraagent

/-- A source of an `Arrivals`: the `EmittedRows` of `rows`, the outcome of the `place`-th notice flow
code sent the task of `outcome`, the questions of the task of `asks`, the `place`-th deadline the flow
call of id `deadline` made, or the result of the task of `result`. -/
structure SourceSpec where
  rows : Option Nat := none
  result : Option String := none
  outcome : Option String := none
  place : Option Nat := none
  asks : Option String := none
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
  match spec.rows, spec.outcome, spec.asks, spec.deadline with
  | some id, _, _, _ => .rows id
  | none, some key, _, _ => .outcome key (spec.place.getD 0)
  | none, none, some key, _ => .asks key
  | none, none, none, some call => .deadline call (spec.place.getD 0)
  | none, none, none, none => .result (spec.result.getD "")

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

/-- What flow code gets from `nextArrival`: the item, `ended`, `waits` or `refused`. -/
def nextArrival : NextArrival → Json
  | .item item => itemJson item
  | .ended => "ended"
  | .waits => "waits"
  | .refused => "refused"

/-- One call. `op`: `create` (with `parent`), `add` and `wait` (with `call`, `key`,
`cancellable`), `waited` (a wait of `call` got a result that ended in `stop`; `flag`: the
run is past its grace window), `result` (with `key`, `stop`, and `emitted`, how many rows
the task emitted, 0 when it is missing, and `asked`, how many questions it asked), `give`, `cancelled` and `ended` (with `call`, and
`how`), `closeStuck` and `endStuck` (with `flag`: a callback is ready), `cancelRest`,
`closeRest` or `attach`; `emitted` (a new row of `key`), `iterate` (flow code in `call`
begins to read the rows of `key`), `asked` (a new question of `key`), `iterateAsks` (flow code in
`call` begins to read the questions of `key`), `nextAsk` (flow code in `call`, the flow call that
created the `Asks` when it is missing, asks the `Asks` of `asks` for its next question),
`closeAsks` (with `asks`), `answer` (flow code or the run answers question `question` of `key`),
`waitsForTasks` (with `flag`: a callback is ready; whether only a task may answer a flow call), `nextRow` (flow code in `call`, the flow call that
created the `EmittedRows` when it is missing, asks it for its next row) and `closeRows`
(with `rows`, the id of an `EmittedRows`); `arrivals` (flow code in `call` creates an `Arrivals` of
`sources`, given its record, `oracle`), `addSource` (with `arrivals`, the id of an `Arrivals`, and
`source`), `nextArrival` (flow code in `call`, the flow call that created the `Arrivals` when it is
missing, asks it for its next item, and the run marks the items of `marks` with theirs, any other
with none), `closeArrivals` (with `arrivals`) and `started` (the queue started the task of `key`);
`deadline` (flow code in `call` makes a deadline that passes at `time`; `flag`: the run wrote its
row), `tick` (the run reads the clock at `time`) and `dueRecorded` (the records give the deadlines
they name). A flow call is named by its id. -/
structure Op where
  op : String
  parent : Option String
  call : Option String
  key : String
  cancellable : Bool
  stop : String
  how : String
  flag : Bool
  emitted : Option Nat
  rows : Option Nat
  arrivals : Option Nat := none
  sources : Option (List SourceSpec) := none
  source : Option SourceSpec := none
  oracle : Option (List ItemSpec) := none
  marks : Option (List ItemSpec) := none
  asked : Option Nat := none
  asks : Option Nat := none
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

def rowsState : EmittedRowsState → String
  | .«open» => "open"
  | .ended => "ended"
  | .closed => "closed"

/-- What flow code gets from `nextRow`: the row's number, `ended`, `waits` or `refused`. -/
def nextRow : NextRow → Json
  | .row number => number
  | .ended => "ended"
  | .waits => "waits"
  | .refused => "refused"

/-- The flow call that reads the `EmittedRows` of `id`: `call`, or with none, the flow call that
created it. -/
def reader (s : FlowDriverState) (call : Option FlowCallPath) (id : Nat) : FlowCallPath :=
  call.getD (((s.emittedRows.find? (·.id == id)).map (·.call)).getD [])

/-- Play one call: the record after it, and what it answers. -/
def step (sc : Scenario) (s : FlowDriverState) (op : Op) : FlowDriverState × Json :=
  let call := op.call.map path
  match op.op with
  | "create" =>
    let (s, made) := s.create (op.parent.map path)
    (s, made.id)
  | "add" => (s.add call op.key op.cancellable, Json.null)
  | "wait" =>
    let (s, atOnce) := s.wait call op.key
    (s, atOnce)
  | "waited" =>
    let (s, cancels) := s.waited call op.stop op.flag
    (s, cancels)
  | "result" =>
    (FlowDriverState.followUp sc.replay s
      { key := op.key, stop := op.stop, emitted := op.emitted.getD 0, asked := op.asked.getD 0 }, Json.null)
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
  | "iterate" =>
    let (s, id) := s.iterate (call.getD []) op.key
    (s, id)
  | "nextRow" =>
    let (s, got) := s.nextRow (reader s call (op.rows.getD 0)) (op.rows.getD 0)
    (s, nextRow got)
  | "closeRows" => (s.closeRows (op.rows.getD 0), Json.null)
  | "arrivals" =>
    let (s, id) := s.arrivals (call.getD []) ((op.oracle.getD []).map ItemSpec.item)
      ((op.oracle.getD []).map (·.markValue)) ((op.sources.getD []).map SourceSpec.source)
    (s, match id with | some i => (i : Json) | none => Json.null)
  | "addSource" =>
    (s.addSource (op.arrivals.getD 0) ((op.source.map SourceSpec.source).getD (.result "")), Json.null)
  | "nextArrival" =>
    let id := op.arrivals.getD 0
    let reader := call.getD (((s.arrivalsOf id).map (·.call)).getD [])
    let marks := op.marks.getD []
    let env : ArrivalsEnv :=
      { markOf := fun item => ((marks.find? fun m => m.key == item.key && m.row == item.row && m.ask == item.ask
          && m.deadline == item.deadline.map (·.2)).bind (·.markValue)) }
    let (s, got) := s.nextArrival env reader id
    (s, nextArrival got)
  | "closeArrivals" => (s.closeArrivals (op.arrivals.getD 0), Json.null)
  | "started" => (s.started op.key, Json.null)
  | "asked" =>
    let (s, unread) := s.asked op.key
    (s, unread)
  | "iterateAsks" =>
    let (s, id) := s.iterateAsks (call.getD []) op.key
    (s, id)
  | "nextAsk" =>
    let id := op.asks.getD 0
    let reader := call.getD (((s.asksMade.find? (·.id == id)).map (·.call)).getD [])
    let (s, got) := s.nextAsk reader id
    (s, nextRow got)
  | "closeAsks" => (s.closeAsks (op.asks.getD 0), Json.null)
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
many run; and, when flow code read emitted rows, each `EmittedRows`: its id, key, the
numbers of the rows it got and its state; and, when flow code read through an `Arrivals`, each
`Arrivals`: its id, its flow call's id, its number, the items it gave, whether it follows its
record and its state, then the rows the driver recorded, the first first, with their marks, and the
ids of the `Arrivals` that wait before each call and after the last. -/
def runScenario (text : String) : Json :=
  match Json.parse text >>= fun json => (FromJson.fromJson? json : Except String Scenario) with
  | .error message => Json.mkObj [("error", message)]
  | .ok sc =>
    let waitingOf := fun (s : FlowDriverState) =>
      Json.arr ((s.arrivalsMade.filter (·.waiting)).map fun (a : Arrivals) => (a.id : Json)).toArray
    let asksWaitingOf := fun (s : FlowDriverState) =>
      Json.arr ((s.asksMade.filter (·.waiting)).map fun (a : Asks) => (a.id : Json)).toArray
    let (s, answers, waits, asksWaits) := sc.ops.foldl
      (fun (acc : FlowDriverState × Array Json × Array Json × Array Json) op =>
        let before := waitingOf acc.1
        let asksBefore := asksWaitingOf acc.1
        let (s, answer) := step sc acc.1 op
        (s, acc.2.1.push answer, acc.2.2.1.push before, acc.2.2.2.push asksBefore))
      ({}, #[], #[], #[])
    let names := fun (keys : List String) => Json.arr (keys.map fun (key : String) => (key : Json)).toArray
    let shown := [("answers", Json.arr answers), ("sent", names s.sent.reverse), ("cancels", names s.cancels.reverse),
      ("states", Json.arr (s.calls.map fun call => Json.arr #[call.path.id, state call.state]).toArray),
      ("running", (s.running : Json))]
    let rows := s.emittedRows.map fun rows =>
      Json.arr #[rows.id, rows.key, Json.arr (rows.numbers.map fun (n : Nat) => (n : Json)).toArray,
        rowsState rows.state]
    let shown := if rows.isEmpty then shown else shown ++ [("rows", Json.arr rows.toArray)]
    let made := s.arrivalsMade.map fun a =>
      Json.arr #[a.id, a.call.id, a.number, Json.arr (a.taken.map itemJson).toArray, a.follows, arrivalsState a.state]
    let recorded := s.arrivalRows.reverse.map fun row =>
      Json.arr #[row.call, row.arrivals, row.place, itemJson row.item, markJson row.mark]
    let shown := if made.isEmpty then shown
      else shown ++ [("arrivals", Json.arr made.toArray), ("arrivalRows", Json.arr recorded.toArray),
        ("waits", Json.arr (waits.push (waitingOf s)))]
    let questions := ["asked", "iterateAsks", "nextAsk", "closeAsks", "answer", "waitsForTasks"]
    Json.mkObj (if !sc.ops.any (fun op => questions.contains op.op) then shown
      else shown ++
        [("asks", Json.arr (s.asksMade.map fun a =>
            Json.arr #[a.id, a.key, Json.arr (a.numbers.map fun (n : Nat) => (n : Json)).toArray, rowsState a.state]).toArray),
         ("answered", Json.arr (s.answered.map fun q => Json.arr #[(q.1 : Json), (q.2 : Json)]).toArray),
         ("asksWaits", Json.arr (asksWaits.push (asksWaitingOf s)))])

end Conformance.Flow
