import Contraagent.Dispatch.Flow

/-!
# The records a driver reaches

`Reachable` holds of the driver's record after any calls, in any order, from the empty
record. A Task is created under a flow call only when the driver holds that flow call: the
driver numbers a Task under the flow call whose code runs when that is one of its own, and
as a top flow call otherwise (`_make_task`). A property that holds of every record the
driver reaches is proved for each function, and then by induction on `Reachable`.
-/

namespace Contraagent

namespace FlowDriverState

/-- A record the driver reaches from the empty one. `replay`: the place of each key on a
resume. Flow code passes an `Arrivals` any sources and any record with any marks, the run tells
the driver of any key as started (`started`) and answers any marks (`nextArrival`), the queue's
poll finds a question of any key (`asked`), flow code or the run answers any question
(`answer`), flow code awaits the outcome of any handle of any key, which the run knows or not
(`awaitOutcome`), and the run tells the driver of the outcomes of any handles, with any outcomes to
give (`decided`): the theorems of one call say what they need of them. -/
inductive Reachable (replay : List (Key × Nat)) : FlowDriverState → Prop
  | start : Reachable replay {}
  | createTop {s} : Reachable replay s → Reachable replay (s.create none).1
  | create {s} (up : FlowCallPath) : Reachable replay s → (s.callOf up).isSome = true →
      Reachable replay (s.create (some up)).1
  | add {s} (call : Option FlowCallPath) (key : Key) (cancellable : Bool) : Reachable replay s →
      Reachable replay (s.add call key cancellable)
  | wait {s} (call : Option FlowCallPath) (key : Key) : Reachable replay s → Reachable replay (s.wait call key).1
  | waited {s} (call : Option FlowCallPath) (stop : Stop) (past : Bool) : Reachable replay s →
      Reachable replay (s.waited call stop past).1
  | followUp {s} (result : FlowResult) : Reachable replay s → Reachable replay (followUp replay s result)
  | give {s} : Reachable replay s → Reachable replay s.give.1
  | cancelled {s} (call : FlowCallPath) : Reachable replay s → Reachable replay (s.cancelled call)
  | ended {s} (call : FlowCallPath) (how : TaskEnd) : Reachable replay s → Reachable replay (s.ended call how).1
  | attach {s} : Reachable replay s → Reachable replay s.attach
  | closeStuck {s} (ready : Bool) : Reachable replay s → Reachable replay (s.closeStuck ready).1
  | endStuck {s} (ready : Bool) : Reachable replay s → Reachable replay (s.endStuck ready)
  | cancelRest {s} : Reachable replay s → Reachable replay s.cancelRest
  | closeRest {s} : Reachable replay s → Reachable replay s.closeRest
  | emitted {s} (key : Key) : Reachable replay s → Reachable replay (s.emitted key)
  | iterate {s} (call : FlowCallPath) (key : Key) : Reachable replay s → Reachable replay (s.iterate call key).1
  | nextRow {s} (call : FlowCallPath) (id : Nat) : Reachable replay s → Reachable replay (s.nextRow call id).1
  | closeRows {s} (id : Nat) : Reachable replay s → Reachable replay (s.closeRows id)
  | arrivals {s} (call : FlowCallPath) (oracle : List ArrivalItem) (marks : List (Option ArrivalMark))
      (sources : List ArrivalSource) : Reachable replay s → Reachable replay (s.arrivals call oracle marks sources).1
  | addSource {s} (id : Nat) (source : ArrivalSource) : Reachable replay s → Reachable replay (s.addSource id source)
  | nextArrival {s} (env : ArrivalsEnv) (call : FlowCallPath) (id : Nat) : Reachable replay s →
      Reachable replay (s.nextArrival env call id).1
  | closeArrivals {s} (id : Nat) : Reachable replay s → Reachable replay (s.closeArrivals id)
  | started {s} (key : Key) : Reachable replay s → Reachable replay (s.started key)
  | asked {s} (key : Key) : Reachable replay s → Reachable replay (s.asked key).1
  | iterateAsks {s} (call : FlowCallPath) (key : Key) : Reachable replay s → Reachable replay (s.iterateAsks call key).1
  | nextAsk {s} (call : FlowCallPath) (id : Nat) : Reachable replay s → Reachable replay (s.nextAsk call id).1
  | closeAsks {s} (id : Nat) : Reachable replay s → Reachable replay (s.closeAsks id)
  | answer {s} (key : Key) (number : Nat) : Reachable replay s → Reachable replay (s.answer key number).1
  | awaitOutcome {s} (call : Option FlowCallPath) (handle : Nat) (key : Key) (known : Bool) : Reachable replay s →
      Reachable replay (s.awaitOutcome call handle key known).1
  | decided {s} (handles : List Nat) (known : List (Key × Nat)) : Reachable replay s →
      Reachable replay (s.decided handles known)

/-- `t` is the record `s` with nothing changed but what the driver holds of the questions: the
questions given, the `Asks`, the id of the next, and the questions answered. A call about the
questions changes nothing else (`asked_only` and the like), so every property of the record that
reads nothing of the questions holds after it as before. -/
def AsksOnly (s t : FlowDriverState) : Prop :=
  t = { s with asksGiven := t.asksGiven, asksMade := t.asksMade, asksIds := t.asksIds, answered := t.answered }

theorem asked_only (s : FlowDriverState) (key : Key) : AsksOnly s (s.asked key).1 := rfl

theorem iterateAsks_only (s : FlowDriverState) (call : FlowCallPath) (key : Key) :
    AsksOnly s (s.iterateAsks call key).1 := rfl

theorem nextAsk_only (s : FlowDriverState) (call : FlowCallPath) (id : Nat) : AsksOnly s (s.nextAsk call id).1 := rfl

theorem closeAsks_only (s : FlowDriverState) (id : Nat) : AsksOnly s (s.closeAsks id) := rfl

theorem answer_only (s : FlowDriverState) (key : Key) (number : Nat) : AsksOnly s (s.answer key number).1 := rfl

theorem raiseAsks_only (s : FlowDriverState) (key : Key) (count : Nat) : AsksOnly s (s.raiseAsks key count) := rfl

/-- `t` is the record `s` with nothing changed but the waits for an outcome. A wait for an outcome
changes nothing else (`awaitOutcome_only`), so every property of the record that reads nothing of
those waits holds after it as before. -/
def OutcomesOnly (s t : FlowDriverState) : Prop :=
  t = { s with outcomeWaiters := t.outcomeWaiters }

theorem awaitOutcome_only (s : FlowDriverState) (call : Option FlowCallPath) (handle : Nat) (key : Key)
    (known : Bool) : OutcomesOnly s (s.awaitOutcome call handle key known).1 := by
  unfold FlowDriverState.awaitOutcome
  split
  · rfl
  · split <;> rfl

/-- `t` is the record `s` with nothing changed but the waits for an outcome, the items given to the
flow code and the `Arrivals`. The run's word that it knows outcomes changes nothing else
(`decided_only`), so every property of the record that reads none of these holds after it as
before. -/
def DecidedOnly (s t : FlowDriverState) : Prop :=
  t = { s with outcomeWaiters := t.outcomeWaiters, gave := t.gave, arrivalsMade := t.arrivalsMade }

theorem decided_only (s : FlowDriverState) (handles : List Nat) (known : List (Key × Nat)) :
    DecidedOnly s (s.decided handles known) := rfl

/-- A record with nothing changed but the waits for an outcome holds what the driver holds of the
questions as `s` does. -/
theorem OutcomesOnly.asks {s t : FlowDriverState} (only : OutcomesOnly s t) :
    t.asksGiven = s.asksGiven ∧ t.asksMade = s.asksMade ∧ t.asksIds = s.asksIds ∧ t.answered = s.answered := by
  rw [only]; exact ⟨rfl, rfl, rfl, rfl⟩

/-- So does a record with nothing changed but the waits for an outcome, the items given and the
`Arrivals`. -/
theorem DecidedOnly.asks {s t : FlowDriverState} (only : DecidedOnly s t) :
    t.asksGiven = s.asksGiven ∧ t.asksMade = s.asksMade ∧ t.asksIds = s.asksIds ∧ t.answered = s.answered := by
  rw [only]; exact ⟨rfl, rfl, rfl, rfl⟩

end FlowDriverState

end Contraagent
