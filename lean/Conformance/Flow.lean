import Lean.Data.Json
import Contraagent.Dispatch.Flow

/-!
# Scenarios of the flow driver

A scenario is the calls a run of flows made on its driver, in order: Tasks created, tasks
created and waited for, results of the queue, results and rows given, Tasks cancelled and
ended, the driver's own steps, and the emitted rows the queue found and flow code read.
`runScenario` plays them on the specification and returns what each call answers, then the
tasks given to the queue, the keys cancelled on it, the state of each flow call and, when
flow code read emitted rows, what each `EmittedRows` got. `tests/lean/flow_scenarios.py`
runs the flows on `FlowDriver`, which makes those calls, and compares.
-/

namespace Conformance.Flow

open Lean (FromJson ToJson Json)
open Contraagent

/-- One call. `op`: `create` (with `parent`), `add` and `wait` (with `call`, `key`,
`cancellable`), `waited` (a wait of `call` got a result that ended in `stop`; `flag`: the
run is past its grace window), `result` (with `key`, `stop`, and `emitted`, how many rows
the task emitted, 0 when it is missing), `give`, `cancelled` and `ended` (with `call`, and
`how`), `closeStuck` and `endStuck` (with `flag`: a callback is ready), `cancelRest`,
`closeRest` or `attach`; `emitted` (a new row of `key`), `iterate` (flow code in `call`
begins to read the rows of `key`), `nextRow` (flow code in `call`, the flow call that
created the `EmittedRows` when it is missing, asks it for its next row) and `closeRows`
(with `rows`, the id of an `EmittedRows`). A flow call is named by its id. -/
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
    (FlowDriverState.followUp sc.replay s { key := op.key, stop := op.stop, emitted := op.emitted.getD 0 }, Json.null)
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
  | _ => (s, "unknown call")

/-- Play a scenario from its JSON: what each call answers, then the tasks given to the
queue and the keys cancelled on it, the first first, the state of each flow call and how
many run; and, when flow code read emitted rows, each `EmittedRows`: its id, key, the
numbers of the rows it got and its state. -/
def runScenario (text : String) : Json :=
  match Json.parse text >>= fun json => (FromJson.fromJson? json : Except String Scenario) with
  | .error message => Json.mkObj [("error", message)]
  | .ok sc =>
    let (s, answers) := sc.ops.foldl
      (fun (acc : FlowDriverState × Array Json) op =>
        let (s, answer) := step sc acc.1 op
        (s, acc.2.push answer))
      ({}, #[])
    let names := fun (keys : List String) => Json.arr (keys.map fun (key : String) => (key : Json)).toArray
    let shown := [("answers", Json.arr answers), ("sent", names s.sent.reverse), ("cancels", names s.cancels.reverse),
      ("states", Json.arr (s.calls.map fun call => Json.arr #[call.path.id, state call.state]).toArray),
      ("running", (s.running : Json))]
    let rows := s.emittedRows.map fun rows =>
      Json.arr #[rows.id, rows.key, Json.arr (rows.numbers.map fun (n : Nat) => (n : Json)).toArray,
        rowsState rows.state]
    Json.mkObj (if rows.isEmpty then shown else shown ++ [("rows", Json.arr rows.toArray)])

end Conformance.Flow
