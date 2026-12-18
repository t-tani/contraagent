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
poll finds a row or a question of any key (`emitted`, `asked`), flow code or the run answers any
question (`answer`), flow code sends a notice to any key in any flow call (`notify`), awaits the outcome of any handle of any key, which the run knows or not
(`awaitOutcome`), and the run tells the driver of the outcomes of any handles, with any outcomes to
give (`decided`), flow code makes a deadline in any flow call at any time, of which the run wrote
the row or not (`deadline`), the run reads the clock at any reading (`tick`), and the records of
the `Arrivals` give the deadlines they name (`dueRecorded`): the theorems of one call say what they
need of them. -/
inductive Reachable (replay : List (Key × Nat)) : FlowDriverState → Prop
  | start : Reachable replay {}
  | createTop {s} : Reachable replay s → Reachable replay (s.create none).1
  | create {s} (up : FlowCallPath) : Reachable replay s → (s.callOf up).isSome = true →
      Reachable replay (s.create (some up)).1
  | add {s} (call : Option FlowCallPath) (key : Key) (cancelUnawaited : Bool) : Reachable replay s →
      Reachable replay (s.add call key cancelUnawaited)
  | wait {s} (call : Option FlowCallPath) (key : Key) : Reachable replay s → Reachable replay (s.wait call key).1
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
  | read {s} (call : FlowCallPath) (key : Key) : Reachable replay s → Reachable replay (s.read call key).1
  | nextItem {s} (call : FlowCallPath) (id : Nat) : Reachable replay s → Reachable replay (s.nextItem call id).1
  | arrivals {s} (call : FlowCallPath) (oracle : List ArrivalItem) (marks : List (Option ArrivalMark))
      (sources : List ArrivalSource) : Reachable replay s → Reachable replay (s.arrivals call oracle marks sources).1
  | addSource {s} (id : Nat) (source : ArrivalSource) : Reachable replay s → Reachable replay (s.addSource id source)
  | nextArrival {s} (env : ArrivalsEnv) (call : FlowCallPath) (id : Nat) : Reachable replay s →
      Reachable replay (s.nextArrival env call id).1
  | closeArrivals {s} (id : Nat) : Reachable replay s → Reachable replay (s.closeArrivals id)
  | started {s} (key : Key) : Reachable replay s → Reachable replay (s.started key)
  | asked {s} (key : Key) : Reachable replay s → Reachable replay (s.asked key).1
  | answer {s} (key : Key) (number : Nat) : Reachable replay s → Reachable replay (s.answer key number).1
  | notify {s} (call : FlowCallPath) (key : Key) : Reachable replay s → Reachable replay (s.notify call key).1
  | awaitOutcome {s} (call : Option FlowCallPath) (handle : Nat) (key : Key) (known : Bool) : Reachable replay s →
      Reachable replay (s.awaitOutcome call handle key known).1
  | decided {s} (handles : List Nat) (known : List (Key × Nat)) : Reachable replay s →
      Reachable replay (s.decided handles known)
  | deadline {s} (call : FlowCallPath) (time : Time) (fresh : Bool) : Reachable replay s →
      Reachable replay (s.deadline call time fresh).1
  | tick {s} (now : Time) : Reachable replay s → Reachable replay (s.tick now)
  | dueRecorded {s} : Reachable replay s → Reachable replay s.dueRecorded

/-- `t` is the record `s` with nothing changed but what the driver holds of the questions it took from
the poll: how many it took of each key, and the questions answered. An answer changes nothing else
(`answer_only`), and a question the poll finds changes nothing else once it is kept (`asked_only`), so
every property of the record that reads nothing of these holds after them as before. -/
def AsksOnly (s t : FlowDriverState) : Prop :=
  t = { s with asksTaken := t.asksTaken, answered := t.answered }

theorem answer_only (s : FlowDriverState) (key : Key) (number : Nat) : AsksOnly s (s.answer key number).1 := rfl

/-- A question the poll finds is kept as a row is (`keep`), and changes nothing else but what the
driver holds of the questions it took. -/
theorem asked_only (s : FlowDriverState) (key : Key) : AsksOnly (s.keep key .question) (s.asked key).1 := by
  unfold FlowDriverState.asked
  split
  · rename_i done
    simp only [FlowDriverState.keep, done, ite_true]
    rfl
  · rfl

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
flow code, the deadlines given and the `Arrivals`. The run's word that it knows outcomes and a give
of deadlines change nothing else (`decided_only`, `due_only`), so every property of the record that
reads none of these holds after it as before. -/
def DecidedOnly (s t : FlowDriverState) : Prop :=
  t = { s with outcomeWaiters := t.outcomeWaiters, gave := t.gave, arrivalsMade := t.arrivalsMade,
                dueGiven := t.dueGiven }

theorem decided_only (s : FlowDriverState) (handles : List Nat) (known : List (Key × Nat)) :
    DecidedOnly s (s.decided handles known) := rfl

theorem due_only (s : FlowDriverState) (ds : List Deadline) (reading : Option Time) :
    DecidedOnly s (s.due ds reading) := rfl

/-- `t` is the record `s` with nothing changed but the flow calls, the deadlines and the rows of
deadlines to write, and of the flow calls only how many deadlines each made and how many notices each
sent each task: a deadline flow code makes, and a notice it sends, change nothing else
(`deadline_only`, `notify_only`). -/
def CountsOnly (s t : FlowDriverState) : Prop :=
  t = { s with calls := t.calls, deadlines := t.deadlines, deadlineRows := t.deadlineRows }
    ∧ t.calls.map (fun c => { c with deadlines := 0, notices := [] })
      = s.calls.map (fun c => { c with deadlines := 0, notices := [] })

theorem notify_only (s : FlowDriverState) (call : FlowCallPath) (key : Key) : CountsOnly s (s.notify call key).1 := by
  unfold FlowDriverState.notify
  split
  · exact ⟨rfl, rfl⟩
  · refine ⟨rfl, ?_⟩
    simp only [FlowDriverState.setCall, List.map_map]
    apply List.map_congr_left
    intro c _
    simp only [Function.comp]
    split <;> rfl

theorem deadline_only (s : FlowDriverState) (call : FlowCallPath) (time : Time) (fresh : Bool) :
    CountsOnly s (s.deadline call time fresh).1 := by
  unfold FlowDriverState.deadline
  split
  · exact ⟨rfl, rfl⟩
  · refine ⟨rfl, ?_⟩
    simp only [FlowDriverState.setCall, List.map_map]
    apply List.map_congr_left
    intro c _
    simp only [Function.comp]
    split <;> rfl

/-- A record with nothing changed but the waits for an outcome holds what the driver holds of the
questions as `s` does. -/
theorem OutcomesOnly.asks {s t : FlowDriverState} (only : OutcomesOnly s t) :
    t.asksGiven = s.asksGiven ∧ t.asksTaken = s.asksTaken ∧ t.answered = s.answered := by
  rw [only]; exact ⟨rfl, rfl, rfl⟩

/-- So does a record with nothing changed but the waits for an outcome, the items given and the
`Arrivals`. -/
theorem DecidedOnly.asks {s t : FlowDriverState} (only : DecidedOnly s t) :
    t.asksGiven = s.asksGiven ∧ t.asksTaken = s.asksTaken ∧ t.answered = s.answered := by
  rw [only]; exact ⟨rfl, rfl, rfl⟩

/-- So does a record with nothing changed but the flow calls and the deadlines. -/
theorem CountsOnly.asks {s t : FlowDriverState} (only : CountsOnly s t) :
    t.asksGiven = s.asksGiven ∧ t.asksTaken = s.asksTaken ∧ t.answered = s.answered := by
  rw [only.1]; exact ⟨rfl, rfl, rfl⟩

end FlowDriverState

end Contraagent
