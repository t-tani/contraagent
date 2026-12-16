import Contraagent.Dispatch.Flow.Keys

/-!
# A wait for an outcome ends when the run knows the outcome, or when its flow call is cancelled

Flow code awaits the outcome of a notice it sent a task, by the notice's handle (`awaitOutcome`), or
reads it as a source of an `Arrivals` (`Dispatch/Flow/Arrivals.lean`).
The wait ends at once when the run knows the outcome (`awaitOutcome_known`); else the driver marks
it (`awaitOutcome_waits`), as it marks a wait for a result. The mark goes when the run tells the
driver that it knows the outcome (`decided_unwaits`), and when the flow call is cancelled: by its
Task's cancel (`cancelled_unawaits`), by `closeStuck` (`closeStuck_unawaits`), or as the run ends
(`cancelRest_unawaits`). No other call of the driver adds a mark (`Unawaited`, `followUp_unawaited`,
`give_unawaited` and one such theorem for each call), so every mark the driver holds came from an
`awaitOutcome` that the run's word did not end, and the theorems of a run about these waits
(`Pipeline/Pipeline/Known.lean`) rest on that. The calls about the questions and a wait for an
outcome change nothing else (`AsksOnly`, `OutcomesOnly`); the run's word that it knows outcomes also
gives them to the flow code and wakes the `Arrivals` that wait for one (`DecidedOnly`), of which
`Dispatch/Flow/Arrivals.lean` proves what the `Arrivals` keep.
-/

namespace Contraagent

namespace FlowDriverState

/-- `t` holds no wait for an outcome that `s` does not hold. -/
def Unawaited (s t : FlowDriverState) : Prop :=
  ∀ waiter ∈ t.outcomeWaiters, waiter ∈ s.outcomeWaiters

theorem Unawaited.refl (s : FlowDriverState) : Unawaited s s := fun _ mem => mem

theorem Unawaited.trans {s t u : FlowDriverState} (first : Unawaited s t) (second : Unawaited t u) : Unawaited s u :=
  fun waiter mem => first waiter (second waiter mem)

theorem Unawaited.of_eq {s t : FlowDriverState} (same : t.outcomeWaiters = s.outcomeWaiters) : Unawaited s t :=
  fun _ mem => same ▸ mem

theorem Unawaited.foldl {α : Type} (f : FlowDriverState → α → FlowDriverState)
    (each : ∀ s a, Unawaited s (f s a)) : ∀ (items : List α) (s : FlowDriverState), Unawaited s (items.foldl f s)
  | [], _ => Unawaited.refl _
  | a :: rest, s => (each s a).trans (Unawaited.foldl f each rest (f s a))

theorem AskedOnly.unawaited {s t : FlowDriverState} (only : AskedOnly s t) : Unawaited s t := by
  rw [only]; exact Unawaited.refl s

theorem DeadlineOnly.unawaited {s t : FlowDriverState} (only : DeadlineOnly s t) : Unawaited s t := by
  rw [only.1]; exact Unawaited.refl s

theorem AsksOnly.unawaited {s t : FlowDriverState} (only : AsksOnly s t) : Unawaited s t := by
  rw [only]; exact Unawaited.refl s

/-! ## The calls that hold the waits for an outcome as they were -/

theorem enqueue_unawaited (s : FlowDriverState) (key : Key) : Unawaited s (s.enqueue key) := by
  unfold FlowDriverState.enqueue
  split
  · exact Unawaited.refl s
  · dsimp only
    split <;> exact Unawaited.of_eq rfl

theorem created_unawaited (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) (cancellable : Bool) :
    Unawaited s (s.created call key cancellable) := by
  unfold FlowDriverState.created
  split
  · split
    · exact Unawaited.of_eq rfl
    · exact Unawaited.refl s
  · exact Unawaited.refl s

theorem add_unawaited (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) (cancellable : Bool) :
    Unawaited s (s.add call key cancellable) :=
  (created_unawaited s call key cancellable).trans (enqueue_unawaited _ key)

theorem ownWaited_unawaited (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) :
    Unawaited s (s.ownWaited call key) := by
  unfold FlowDriverState.ownWaited
  split
  · split
    · exact Unawaited.of_eq rfl
    · exact Unawaited.refl s
  · exact Unawaited.refl s

theorem waiting_unawaited (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) :
    Unawaited s (s.waiting call key) := by
  unfold FlowDriverState.waiting
  split <;> exact Unawaited.of_eq rfl

theorem wait_unawaited (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) :
    Unawaited s (s.wait call key).1 := by
  unfold FlowDriverState.wait
  split
  · exact ownWaited_unawaited s call key
  · exact ((ownWaited_unawaited s call key).trans (waiting_unawaited _ call key)).trans (enqueue_unawaited _ key)

theorem waited_unawaited (s : FlowDriverState) (call : Option FlowCallPath) (stop : Stop) (past : Bool) :
    Unawaited s (s.waited call stop past).1 := by
  unfold FlowDriverState.waited
  split
  · split <;> exact Unawaited.of_eq rfl
  · exact Unawaited.refl s

theorem followUp_unawaited (replay : List (Key × Nat)) (s : FlowDriverState) (result : FlowResult) :
    Unawaited s (followUp replay s result) := by
  unfold FlowDriverState.followUp
  split <;> exact Unawaited.of_eq rfl

theorem takeNext_unawaited (s : FlowDriverState) : Unawaited s s.takeNext := by
  unfold FlowDriverState.takeNext
  split <;> exact Unawaited.of_eq rfl

theorem got_unawaited (s : FlowDriverState) (result : FlowResult) : Unawaited s (s.got result) := by
  unfold FlowDriverState.got
  split <;> exact Unawaited.of_eq rfl

theorem give_unawaited (s : FlowDriverState) : Unawaited s s.give.1 := by
  unfold FlowDriverState.give
  split
  · exact Unawaited.of_eq rfl
  · split
    · exact Unawaited.refl s
    · split
      · exact Unawaited.of_eq rfl
      · exact (takeNext_unawaited s).trans (got_unawaited _ _)

theorem cancelTask_unawaited (s : FlowDriverState) (key : Key) : Unawaited s (s.cancelTask key) := by
  unfold FlowDriverState.cancelTask
  split <;> exact Unawaited.of_eq rfl

theorem cancelUnwaited_unawaited (s : FlowDriverState) (key : Key) : Unawaited s (s.cancelUnwaited key) := by
  unfold FlowDriverState.cancelUnwaited
  split
  · exact Unawaited.refl s
  · split
    · exact Unawaited.refl s
    · split
      · exact Unawaited.refl s
      · exact cancelTask_unawaited s key

theorem closeRows_unawaited (s : FlowDriverState) (id : Nat) : Unawaited s (s.closeRows id) := by
  unfold FlowDriverState.closeRows
  split
  · exact Unawaited.refl s
  · split
    · exact Unawaited.refl s
    · split
      · exact (Unawaited.of_eq rfl).trans (cancelTask_unawaited _ _)
      · exact Unawaited.of_eq rfl

theorem endCall_unawaited (s : FlowDriverState) (call : FlowCallPath) (state : FlowCallState) :
    Unawaited s (s.endCall call state) := by
  unfold FlowDriverState.endCall
  split
  · exact Unawaited.refl s
  · split
    · exact Unawaited.refl s
    · dsimp only
      split
      · exact (Unawaited.of_eq rfl).trans (Unawaited.foldl _ cancelUnwaited_unawaited _ _)
      · exact Unawaited.of_eq rfl

theorem ended_unawaited (s : FlowDriverState) (call : FlowCallPath) (how : TaskEnd) : Unawaited s (s.ended call how).1 := by
  unfold FlowDriverState.ended
  split
  · exact Unawaited.refl s
  · split
    · exact Unawaited.refl s
    · exact endCall_unawaited s call _

theorem endStuck_unawaited (s : FlowDriverState) (ready : Bool) : Unawaited s (s.endStuck ready) := by
  unfold FlowDriverState.endStuck
  split
  · exact Unawaited.of_eq rfl
  · exact (Unawaited.of_eq rfl).trans (Unawaited.foldl _ (fun t path => endCall_unawaited t path .closed) _ _)

theorem closeRest_unawaited (s : FlowDriverState) : Unawaited s s.closeRest :=
  Unawaited.foldl _ (fun t path => endCall_unawaited t path .closed) _ _

theorem emitted_unawaited (s : FlowDriverState) (key : Key) : Unawaited s (s.emitted key) := by
  unfold FlowDriverState.emitted
  split
  · exact Unawaited.refl s
  · exact Unawaited.of_eq rfl

theorem iterate_unawaited (s : FlowDriverState) (call : FlowCallPath) (key : Key) : Unawaited s (s.iterate call key).1 :=
  (ownWaited_unawaited s (some call) key).trans ((Unawaited.of_eq rfl).trans (enqueue_unawaited _ key))

theorem nextRow_unawaited (s : FlowDriverState) (call : FlowCallPath) (id : Nat) : Unawaited s (s.nextRow call id).1 := by
  unfold FlowDriverState.nextRow
  split
  · exact Unawaited.refl s
  · split
    · exact Unawaited.refl s
    · exact Unawaited.of_eq rfl

theorem setArrivals_unawaited (s : FlowDriverState) (id : Nat) (change : Arrivals → Arrivals) :
    Unawaited s (s.setArrivals id change) :=
  Unawaited.of_eq rfl

theorem addSource_unawaited (s : FlowDriverState) (id : Nat) (source : ArrivalSource) :
    Unawaited s (s.addSource id source) := by
  unfold FlowDriverState.addSource
  split
  · split
    · split
      · exact ((setArrivals_unawaited s id _).trans (ownWaited_unawaited _ _ _)).trans (enqueue_unawaited _ _)
      · exact setArrivals_unawaited s id _
    · exact Unawaited.refl s
  · exact Unawaited.refl s

theorem arrivals_unawaited (s : FlowDriverState) (call : FlowCallPath) (oracle : List ArrivalItem)
    (marks : List (Option ArrivalMark)) (sources : List ArrivalSource) :
    Unawaited s (s.arrivals call oracle marks sources).1 := by
  unfold FlowDriverState.arrivals
  split
  · exact Unawaited.refl s
  · exact (Unawaited.of_eq rfl).trans
      (Unawaited.foldl _ (fun t source => addSource_unawaited t s.arrivalsIds source) _ _)

theorem liveNext_unawaited (s : FlowDriverState) (env : ArrivalsEnv) (a : Arrivals) (follows : Bool) :
    Unawaited s (s.liveNext env a follows).1 := by
  unfold FlowDriverState.liveNext
  split
  · exact Unawaited.of_eq rfl
  · split
    · exact Unawaited.of_eq rfl
    · exact Unawaited.of_eq rfl

theorem nextArrival_unawaited (s : FlowDriverState) (env : ArrivalsEnv) (call : FlowCallPath) (id : Nat) :
    Unawaited s (s.nextArrival env call id).1 := by
  unfold FlowDriverState.nextArrival
  split
  · exact Unawaited.refl s
  · split
    · exact Unawaited.refl s
    · split
      · exact Unawaited.refl s
      · split
        · exact liveNext_unawaited s env _ false
        · split
          · exact liveNext_unawaited s env _ true
          · split
            · exact Unawaited.of_eq rfl
            · split
              · exact liveNext_unawaited s env _ false
              · exact Unawaited.of_eq rfl

theorem letGo_unawaited (s : FlowDriverState) (key : Key) : Unawaited s (s.letGo key) := by
  unfold FlowDriverState.letGo
  split
  · exact cancelTask_unawaited s key
  · exact Unawaited.refl s

theorem closeArrivals_unawaited (s : FlowDriverState) (id : Nat) : Unawaited s (s.closeArrivals id) := by
  unfold FlowDriverState.closeArrivals
  split
  · exact Unawaited.refl s
  · split
    · exact Unawaited.refl s
    · exact (Unawaited.of_eq rfl).trans (Unawaited.foldl _ letGo_unawaited _ _)

/-! ## The calls that end waits for an outcome -/

/-- When the run knows the outcome, a wait for it ends at once, and nothing changes. -/
theorem awaitOutcome_known (s : FlowDriverState) (call : Option FlowCallPath) (handle : Nat) (key : Key) :
    s.awaitOutcome call handle key true = (s, true) := rfl

/-- When the run does not know the outcome, the wait goes on, and in a flow call the driver marks
it, after the marks it held. -/
theorem awaitOutcome_waits (s : FlowDriverState) (path : FlowCallPath) (handle : Nat) (key : Key) :
    s.awaitOutcome (some path) handle key false
      = ({ s with outcomeWaiters := s.outcomeWaiters ++ [(handle, key, path)] }, false) := rfl

/-- Every mark of a wait for an outcome that `awaitOutcome` holds is one it held before, or the mark
of that wait, of its handle and its key, when the run does not know the outcome. -/
theorem awaitOutcome_marks (s : FlowDriverState) (call : Option FlowCallPath) (handle : Nat) (key : Key)
    (known : Bool) : ∀ waiter ∈ (s.awaitOutcome call handle key known).1.outcomeWaiters,
      waiter ∈ s.outcomeWaiters ∨ (known = false ∧ waiter.1 = handle ∧ waiter.2.1 = key) := by
  intro waiter mem
  unfold FlowDriverState.awaitOutcome at mem
  split at mem
  · exact .inl mem
  · rename_i unknown
    split at mem
    · rcases List.mem_append.mp mem with old | new
      · exact .inl old
      · simp only [List.mem_singleton] at new
        exact .inr ⟨by simpa using unknown, by rw [new], by rw [new]⟩
    · exact .inl mem

/-- The run's word that it knows the outcome of the notices of `handles` ends every wait for one of
them, and no other. -/
theorem decided_unwaits (s : FlowDriverState) (handles : List Nat) (known : List (Key × Nat))
    (waiter : Nat × Key × FlowCallPath) :
    waiter ∈ (s.decided handles known).outcomeWaiters ↔ waiter ∈ s.outcomeWaiters ∧ waiter.1 ∉ handles := by
  simp [FlowDriverState.decided]

theorem decided_unawaited (s : FlowDriverState) (handles : List Nat) (known : List (Key × Nat)) :
    Unawaited s (s.decided handles known) :=
  fun waiter mem => ((decided_unwaits s handles known waiter).mp mem).1

/-- A cancel of a flow call's Task ends its waits for an outcome. -/
theorem cancelled_unawaits (s : FlowDriverState) (call : FlowCallPath) :
    Unawaited s (s.cancelled call) ∧ ∀ waiter ∈ (s.cancelled call).outcomeWaiters, waiter.2.2 ≠ call := by
  refine ⟨fun waiter mem => (List.mem_filter.mp mem).1, fun waiter mem => ?_⟩
  simpa using (List.mem_filter.mp mem).2

theorem closeStuck_unawaited (s : FlowDriverState) (ready : Bool) : Unawaited s (s.closeStuck ready).1 := by
  unfold FlowDriverState.closeStuck
  split
  · exact Unawaited.refl s
  · exact fun waiter mem => (List.mem_filter.mp mem).1

/-- When `closeStuck` closes, no flow call it cancelled waits for an outcome. -/
theorem closeStuck_unawaits {s : FlowDriverState} {ready : Bool} (closes : (s.closeStuck ready).2 = true) :
    ∀ waiter ∈ (s.closeStuck ready).1.outcomeWaiters, waiter.2.2 ∉ (s.closeStuck ready).1.stuck := by
  unfold FlowDriverState.closeStuck at closes ⊢
  split
  · rename_i quiet
    simp only [quiet, ↓reduceIte] at closes
    cases closes
  · intro waiter mem
    simpa using (List.mem_filter.mp mem).2

/-- As the run ends, no flow call waits for an outcome. -/
theorem cancelRest_unawaits (s : FlowDriverState) : s.cancelRest.outcomeWaiters = [] := rfl

theorem cancelRest_unawaited (s : FlowDriverState) : Unawaited s s.cancelRest :=
  fun _ mem => by rw [cancelRest_unawaits] at mem; cases mem

end FlowDriverState

/-- info: 'Contraagent.FlowDriverState.decided_unwaits' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.decided_unwaits

/-- info: 'Contraagent.FlowDriverState.awaitOutcome_marks' depends on axioms: [propext] -/
#guard_msgs in
#print axioms FlowDriverState.awaitOutcome_marks

end Contraagent
