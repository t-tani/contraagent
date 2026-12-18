import Contraagent.Dispatch.Flow.Calls

/-!
# A flow call that returns lets go of its tasks as one that is closed does

A `cancelUnawaited` task is cancelled once no flow call waits for it any more. The driver decides so as
the flow call that created it, or one that waited for it, ends (`endCall`), and a flow call that returned
counts as ended as one that was closed does (`FlowCallState.letsGo`): the end of a flow call makes the
same cancels, whether it returned or was closed (`endCall_returned`). So flow code need not tell the two
apart: a task that a flow call created and that nothing awaits as the flow call returns is cancelled, as
it is when an `asyncio.TaskGroup` closes the flow call. A flow call that raises cancels none of them.
-/

namespace Contraagent

namespace FlowDriverState

/-- Two records that differ in their flow calls alone, each flow call of one letting go of its tasks
exactly when the one of the same path of the other does, cancel a task that no flow call waits for alike,
and differ in their flow calls alone after. -/
theorem cancelUnwaited_calls (v : FlowDriverState) (cs : List FlowCall) (key : Key)
    (agree : ∀ p, (({ v with calls := cs } : FlowDriverState).callOf p).any (·.state.letsGo)
      = (v.callOf p).any (·.state.letsGo)) :
    ({ v with calls := cs } : FlowDriverState).cancelUnwaited key = { v.cancelUnwaited key with calls := cs } := by
  have task : ({ v with calls := cs } : FlowDriverState).cancelTask key = { v.cancelTask key with calls := cs } := by
    unfold cancelTask
    split <;> rfl
  have creators : ({ v with calls := cs } : FlowDriverState).creators = v.creators := rfl
  have done_ : ({ v with calls := cs } : FlowDriverState).isDone key = v.isDone key := rfl
  have waited : ({ v with calls := cs } : FlowDriverState).waitedFor key = v.waitedFor key := rfl
  unfold cancelUnwaited
  rw [creators]
  rcases found : v.creators.lookup key with _ | creator
  · rfl
  · dsimp only
    rw [agree creator, done_, waited, task]
    by_cases kept : (!((v.callOf creator).any (·.state.letsGo)) || v.isDone key) = true
    · simp only [kept, ↓reduceIte]
    · simp only [kept, Bool.false_eq_true, ↓reduceIte]
      by_cases free : v.waitedFor key = true
      · simp only [free, ↓reduceIte]
      · simp only [free, Bool.false_eq_true, ↓reduceIte]

/-- The same, for the unwaited tasks of `keys`, one by one. -/
theorem cancelEach_calls (keys : List Key) (v : FlowDriverState) (cs : List FlowCall)
    (agree : ∀ p, (({ v with calls := cs } : FlowDriverState).callOf p).any (·.state.letsGo)
      = (v.callOf p).any (·.state.letsGo)) :
    keys.foldl cancelUnwaited ({ v with calls := cs } : FlowDriverState)
      = { keys.foldl cancelUnwaited v with calls := cs } := by
  induction keys generalizing v with
  | nil => rfl
  | cons key rest ih =>
    simp only [List.foldl_cons]
    rw [cancelUnwaited_calls v cs key agree]
    apply ih
    have same : (v.cancelUnwaited key).calls = v.calls := (cancelEach_same v [key]).1
    intro p
    have h := agree p
    unfold callOf at h ⊢
    rw [same]
    exact h

/-- A flow call of the record with one flow call ended in `state` lets go of its tasks as it did, but
the one ended, which lets go of them as `state` does. -/
theorem callOf_ended (s : FlowDriverState) (call : FlowCallPath) (state : FlowCallState) (p : FlowCallPath) :
    ((s.setCall call fun c => { c with state := state }).callOf p).any (·.state.letsGo)
      = ((s.callOf p).map fun c => if c.path == call then state.letsGo else c.state.letsGo).getD false := by
  unfold callOf setCall
  rw [List.find?_map]
  have pathOf : ((·.path == p) ∘ fun c : FlowCall => if c.path == call then { c with state := state } else c)
      = (·.path == p) := by
    funext c
    simp only [Function.comp]
    split <;> rfl
  rw [pathOf]
  cases s.calls.find? (·.path == p) with
  | none => rfl
  | some c =>
    simp only [Option.map_some, Option.any_some, Option.getD_some]
    split <;> rfl

/-- A flow call that returns lets go of its tasks as one that is closed does: the end of a flow call
makes the same cancels of the `cancelUnawaited` tasks it created or waited for, and leaves the same
creators, whether it returned or was closed (`FlowCallState.letsGo`). -/
theorem endCall_returned (s : FlowDriverState) (call : FlowCallPath) :
    (s.endCall call .returned).cancels = (s.endCall call .closed).cancels
      ∧ (s.endCall call .returned).toCancel = (s.endCall call .closed).toCancel
      ∧ (s.endCall call .returned).creators = (s.endCall call .closed).creators := by
  unfold endCall
  split
  · exact ⟨rfl, rfl, rfl⟩
  · rename_i found _
    by_cases over : (found.state != FlowCallState.running) = true
    · simp only [over, ↓reduceIte, and_self]
    · simp only [over, Bool.false_eq_true, ↓reduceIte, FlowCallState.letsGo]
      have agree : ∀ p,
          (({ ({ (s.setCall call fun c => { c with state := FlowCallState.closed }) with
                running := s.running - 1, emittedRows := closeRowsOf s.emittedRows call,
                arrivalsMade := closeArrivalsOf s.arrivalsMade call, asksMade := closeAsksOf s.asksMade call } :
              FlowDriverState) with
              calls := (s.setCall call fun c => { c with state := FlowCallState.returned }).calls } :
            FlowDriverState).callOf p).any (·.state.letsGo)
          = (({ (s.setCall call fun c => { c with state := FlowCallState.closed }) with
                running := s.running - 1, emittedRows := closeRowsOf s.emittedRows call,
                arrivalsMade := closeArrivalsOf s.arrivalsMade call, asksMade := closeAsksOf s.asksMade call } :
              FlowDriverState).callOf p).any (·.state.letsGo) := by
        intro p
        have returned := callOf_ended s call .returned p
        have closed := callOf_ended s call .closed p
        simp only [FlowCallState.letsGo] at returned closed
        exact returned.trans closed.symm
      have each := cancelEach_calls (found.cancelUnawaitedKeys.mergeSort fun a b => decide (a ≤ b))
        { (s.setCall call fun c => { c with state := FlowCallState.closed }) with
          running := s.running - 1, emittedRows := closeRowsOf s.emittedRows call,
          arrivalsMade := closeArrivalsOf s.arrivalsMade call, asksMade := closeAsksOf s.asksMade call }
        (s.setCall call fun c => { c with state := FlowCallState.returned }).calls agree
      exact ⟨congrArg (·.cancels) each, congrArg (·.toCancel) each, congrArg (·.creators) each⟩

end FlowDriverState

/-- info: 'Contraagent.FlowDriverState.endCall_returned' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.endCall_returned

end Contraagent
