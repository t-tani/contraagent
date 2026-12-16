import Contraagent.Dispatch.Flow.Calls

/-!
# A run does not wait for what nothing will answer

The queue's loop ends when no task is queued or running and no flow call runs. A flow call
that waits for what nothing will answer would keep it going for ever.

`settle_ends`: when the driver closes the flow calls that nothing will answer, they have
their turn, and none of their code creates a flow call or a task, no flow call runs after
the settle, whatever their code does with the cancellation: one that ends is ended, and one
that goes on to wait again, on a task, an `EmittedRows` or an `Arrivals`, is ended by the driver
(`endStuck`).

That nothing will answer a flow call once the queue holds no task is a property of the run,
which joins the queue and the driver: `Reachable.none_open` and `Reachable.settles` in
`Pipeline/Pipeline/Settles.lean` prove it from this file's `settle_ends`.
-/

namespace Contraagent

namespace FlowDriverState

/-! ## What ending a flow call leaves as it was -/

/-- The fields that say whether something may still answer a flow call, and the flow calls
the latest `closeStuck` cancelled. -/
def Waiting (s t : FlowDriverState) : Prop :=
  t.«open» = s.«open» ∧ t.results = s.results ∧ t.replayed = s.replayed ∧ t.stuck = s.stuck
    ∧ t.emittedKept = s.emittedKept

theorem Waiting.refl (s : FlowDriverState) : Waiting s s :=
  ⟨rfl, rfl, rfl, rfl, rfl⟩

theorem Waiting.trans {s t u : FlowDriverState} (first : Waiting s t) (second : Waiting t u) : Waiting s u :=
  ⟨second.1.trans first.1, second.2.1.trans first.2.1, second.2.2.1.trans first.2.2.1,
    second.2.2.2.1.trans first.2.2.2.1, second.2.2.2.2.trans first.2.2.2.2⟩

theorem cancelUnwaited_waiting (s : FlowDriverState) (key : Key) : Waiting s (s.cancelUnwaited key) := by
  rcases cancelUnwaited_cases s key with eq | ⟨_, _, _, eq⟩ | ⟨_, _, _, eq⟩ <;> rw [eq] <;> exact ⟨rfl, rfl, rfl, rfl, rfl⟩

theorem cancelEach_waiting (s : FlowDriverState) (keys : List Key) :
    Waiting s (keys.foldl FlowDriverState.cancelUnwaited s) := by
  induction keys generalizing s with
  | nil => exact Waiting.refl s
  | cons key rest ih => exact (cancelUnwaited_waiting s key).trans (ih _)

theorem endCall_waiting (s : FlowDriverState) (call : FlowCallPath) (state : FlowCallState) :
    Waiting s (s.endCall call state) := by
  unfold FlowDriverState.endCall
  split
  · exact Waiting.refl s
  · rename_i found _
    by_cases over : (found.state != FlowCallState.running) = true
    · simp only [over, ↓reduceIte]; exact Waiting.refl s
    · simp only [over, Bool.false_eq_true, ↓reduceIte]
      have base : Waiting s { (s.setCall call fun c => { c with state := state }) with
          running := s.running - 1, emittedRows := closeRowsOf s.emittedRows call,
          arrivalsMade := closeArrivalsOf s.arrivalsMade call, asksMade := closeAsksOf s.asksMade call } :=
        ⟨rfl, rfl, rfl, rfl, rfl⟩
      by_cases closed : (state == FlowCallState.closed) = true
      · simp only [closed, ↓reduceIte]; exact base.trans (cancelEach_waiting _ _)
      · simp only [closed, Bool.false_eq_true, ↓reduceIte]; exact base

theorem ended_waiting (s : FlowDriverState) (call : FlowCallPath) (how : TaskEnd) : Waiting s (s.ended call how).1 := by
  unfold FlowDriverState.ended
  split
  · exact Waiting.refl s
  · rename_i found _
    by_cases over : (found.state != FlowCallState.running) = true
    · simp only [over, ↓reduceIte]; exact Waiting.refl s
    · simp only [over, Bool.false_eq_true, ↓reduceIte]; exact endCall_waiting _ _ _

/-- A flow call that runs after another ended ran before it. -/
theorem ended_running (s : FlowDriverState) (call : FlowCallPath) (how : TaskEnd) :
    ∀ after ∈ (s.ended call how).1.calls, after.state = .running →
      ∃ before ∈ s.calls, before.path = after.path ∧ before.state = .running := by
  intro after mem runs
  unfold FlowDriverState.ended at mem
  split at mem
  · exact ⟨after, mem, rfl, runs⟩
  · rename_i found _
    by_cases over : (found.state != FlowCallState.running) = true
    · simp only [over, ↓reduceIte] at mem
      exact ⟨after, mem, rfl, runs⟩
    · simp only [over, Bool.false_eq_true, ↓reduceIte] at mem
      rcases endCall_cases s call (FlowDriverState.endState found.closing how) with ⟨eq, _⟩ | ⟨_, _, _, calls, _, _⟩
      · rw [eq] at mem
        exact ⟨after, mem, rfl, runs⟩
      · rw [calls] at mem
        obtain ⟨before, held, rfl⟩ := List.mem_map.mp mem
        by_cases here : (before.path == call) = true
        · simp only [here, ↓reduceIte] at runs
          exact absurd runs (endState_over _ _)
        · simp only [here, Bool.false_eq_true, ↓reduceIte] at runs ⊢
          exact ⟨before, held, rfl, runs⟩

theorem waited_waiting (s : FlowDriverState) (call : Option FlowCallPath) (stop : Stop) (past : Bool) :
    Waiting s (s.waited call stop past).1 := by
  unfold FlowDriverState.waited
  cases call with
  | none => exact Waiting.refl s
  | some path =>
    by_cases closes : (stop == Stop.deferred && past) = true
    · simp only [closes, ↓reduceIte]; exact ⟨rfl, rfl, rfl, rfl, rfl⟩
    · simp only [closes, Bool.false_eq_true, ↓reduceIte]; exact Waiting.refl s

theorem nextRow_waiting (s : FlowDriverState) (call : FlowCallPath) (id : Nat) : Waiting s (s.nextRow call id).1 := by
  rcases nextRow_cases s call id with eq | eq <;> rw [eq]
  · exact Waiting.refl s
  · exact ⟨rfl, rfl, rfl, rfl, rfl⟩

theorem closeRows_waiting (s : FlowDriverState) (id : Nat) : Waiting s (s.closeRows id) := by
  rcases closeRows_cases s id with eq | ⟨_, _, _, _, eq⟩ | ⟨rows, _, _, _, _, _, eq⟩ <;> rw [eq]
  · exact Waiting.refl s
  · exact ⟨rfl, rfl, rfl, rfl, rfl⟩
  · rcases cancelTask_cases (s.closedRows id) rows.key with ⟨_, eq⟩ | ⟨_, eq⟩ <;> rw [eq] <;> exact ⟨rfl, rfl, rfl, rfl, rfl⟩

theorem closeRows_calls (s : FlowDriverState) (id : Nat) :
    (s.closeRows id).calls = s.calls ∧ (s.closeRows id).tops = s.tops ∧ (s.closeRows id).running = s.running := by
  rcases closeRows_cases s id with eq | ⟨_, _, _, _, eq⟩ | ⟨rows, _, _, _, _, _, eq⟩ <;> rw [eq]
  · exact ⟨rfl, rfl, rfl⟩
  · exact ⟨rfl, rfl, rfl⟩
  · rcases cancelTask_cases (s.closedRows id) rows.key with ⟨_, eq⟩ | ⟨_, eq⟩ <;> rw [eq] <;> exact ⟨rfl, rfl, rfl⟩

theorem nextRow_calls (s : FlowDriverState) (call : FlowCallPath) (id : Nat) :
    (s.nextRow call id).1.calls = s.calls ∧ (s.nextRow call id).1.tops = s.tops
      ∧ (s.nextRow call id).1.running = s.running := by
  rcases nextRow_cases s call id with eq | eq <;> rw [eq] <;> exact ⟨rfl, rfl, rfl⟩

theorem Advanced.waiting {s t : FlowDriverState} (step : Advanced s t) :
    Waiting s t ∧ t.calls = s.calls ∧ t.tops = s.tops ∧ t.running = s.running := by
  obtain ⟨_, _, _, _, rfl⟩ := step
  exact ⟨⟨rfl, rfl, rfl, rfl, rfl⟩, rfl, rfl, rfl⟩

theorem letEach_waiting (s : FlowDriverState) (keys : List Key) :
    Waiting s (keys.foldl FlowDriverState.letGo s)
      ∧ (keys.foldl FlowDriverState.letGo s).calls = s.calls ∧ (keys.foldl FlowDriverState.letGo s).tops = s.tops
      ∧ (keys.foldl FlowDriverState.letGo s).running = s.running := by
  induction keys generalizing s with
  | nil => exact ⟨Waiting.refl s, rfl, rfl, rfl⟩
  | cons key rest ih =>
    have step : Waiting s (s.letGo key) ∧ (s.letGo key).calls = s.calls ∧ (s.letGo key).tops = s.tops
        ∧ (s.letGo key).running = s.running := by
      rcases letGo_cases s key with eq | ⟨_, _, eq⟩ <;> rw [eq]
      · exact ⟨Waiting.refl s, rfl, rfl, rfl⟩
      · rcases cancelTask_cases s key with ⟨_, eq⟩ | ⟨_, eq⟩ <;> rw [eq] <;> exact ⟨⟨rfl, rfl, rfl, rfl, rfl⟩, rfl, rfl, rfl⟩
    obtain ⟨wait, calls, tops, running⟩ := ih (s.letGo key)
    exact ⟨step.1.trans wait, calls.trans step.2.1, tops.trans step.2.2.1, running.trans step.2.2.2⟩

theorem closeArrivals_waiting (s : FlowDriverState) (id : Nat) :
    Waiting s (s.closeArrivals id) ∧ (s.closeArrivals id).calls = s.calls ∧ (s.closeArrivals id).tops = s.tops
      ∧ (s.closeArrivals id).running = s.running := by
  rcases closeArrivals_cases s id with eq | ⟨a, _, _, eq⟩ <;> rw [eq]
  · exact ⟨Waiting.refl s, rfl, rfl, rfl⟩
  · obtain ⟨wait, calls, tops, running⟩ := letEach_waiting (s.closedArrivals a) (a.sources.filterMap (s.pendingKey a))
    exact ⟨Waiting.trans (t := s.closedArrivals a) ⟨rfl, rfl, rfl, rfl, rfl⟩ wait, calls, tops, running⟩

/-! ## A settle -/

/-- What the flow calls that `closeStuck` cancelled do in their turn, when none of their
code creates a flow call or a task: a wait is cancelled, a flow call ends, a wait that had
its result goes on, or flow code asks an `EmittedRows` for its next row or closes one, or asks an
`Arrivals` for its next item or closes one. -/
inductive Unwinds : FlowDriverState → FlowDriverState → Prop
  | here (s : FlowDriverState) : Unwinds s s
  | cancelled {s t : FlowDriverState} (call : FlowCallPath) : Unwinds s t → Unwinds s (t.cancelled call)
  | ended {s t : FlowDriverState} (call : FlowCallPath) (how : TaskEnd) : Unwinds s t → Unwinds s (t.ended call how).1
  | waited {s t : FlowDriverState} (call : Option FlowCallPath) (stop : Stop) (past : Bool) : Unwinds s t →
      Unwinds s (t.waited call stop past).1
  | nextRow {s t : FlowDriverState} (call : FlowCallPath) (id : Nat) : Unwinds s t → Unwinds s (t.nextRow call id).1
  | closeRows {s t : FlowDriverState} (id : Nat) : Unwinds s t → Unwinds s (t.closeRows id)
  | nextArrival {s t : FlowDriverState} (env : ArrivalsEnv) (call : FlowCallPath) (id : Nat) : Unwinds s t →
      Unwinds s (t.nextArrival env call id).1
  | closeArrivals {s t : FlowDriverState} (id : Nat) : Unwinds s t → Unwinds s (t.closeArrivals id)

/-- Every flow call that runs is one that `closeStuck` cancelled. -/
def Covered (s : FlowDriverState) : Prop :=
  ∀ call ∈ s.calls, call.state = .running → call.path ∈ s.stuck

theorem Unwinds.keeps {s t : FlowDriverState} (turn : Unwinds s t) (numbered : Numbered s) (covered : Covered s) :
    Numbered t ∧ Covered t ∧ Waiting s t := by
  induction turn with
  | here => exact ⟨numbered, covered, Waiting.refl s⟩
  | cancelled call _ ih =>
    obtain ⟨still, all, same⟩ := ih
    exact ⟨still.same rfl rfl rfl, all, same.trans ⟨rfl, rfl, rfl, rfl, rfl⟩⟩
  | @ended t call how _ ih =>
    obtain ⟨still, all, same⟩ := ih
    have here := ended_waiting t call how
    refine ⟨still.ended call how, ?_, same.trans here⟩
    intro after mem runs
    obtain ⟨before, held, path, ran⟩ := ended_running t call how after mem runs
    rw [here.2.2.2.1, ← path]
    exact all before held ran
  | @waited t call stop past _ ih =>
    obtain ⟨still, all, same⟩ := ih
    refine ⟨still.waited call stop past, ?_, ?_⟩
    · unfold FlowDriverState.waited
      cases call with
      | none => exact all
      | some path =>
        by_cases closes : (stop == Stop.deferred && past) = true
        · simp only [closes, ↓reduceIte]
          intro after mem runs
          obtain ⟨before, held, rfl⟩ := List.mem_map.mp mem
          by_cases its : (before.path == path) = true
          · simp only [its, ↓reduceIte] at runs ⊢
            exact all before held runs
          · simp only [its, Bool.false_eq_true, ↓reduceIte] at runs ⊢
            exact all before held runs
        · simp only [closes, Bool.false_eq_true, ↓reduceIte]
          exact all
    · exact same.trans (waited_waiting t call stop past)
  | @nextRow t call id _ ih =>
    obtain ⟨still, all, same⟩ := ih
    have calls := nextRow_calls t call id
    have here := nextRow_waiting t call id
    refine ⟨still.same calls.1 calls.2.1 calls.2.2, ?_, same.trans here⟩
    intro after mem runs
    rw [calls.1] at mem
    rw [here.2.2.2.1]
    exact all after mem runs
  | @closeRows t id _ ih =>
    obtain ⟨still, all, same⟩ := ih
    have calls := closeRows_calls t id
    have here := closeRows_waiting t id
    refine ⟨still.same calls.1 calls.2.1 calls.2.2, ?_, same.trans here⟩
    intro after mem runs
    rw [calls.1] at mem
    rw [here.2.2.2.1]
    exact all after mem runs
  | @nextArrival t env call id _ ih =>
    obtain ⟨still, all, same⟩ := ih
    obtain ⟨here, calls, tops, running⟩ := (nextArrival_advanced t env call id).waiting
    refine ⟨still.same calls tops running, ?_, same.trans here⟩
    intro after mem runs
    rw [calls] at mem
    rw [here.2.2.2.1]
    exact all after mem runs
  | @closeArrivals t id _ ih =>
    obtain ⟨still, all, same⟩ := ih
    obtain ⟨here, calls, tops, running⟩ := closeArrivals_waiting t id
    refine ⟨still.same calls tops running, ?_, same.trans here⟩
    intro after mem runs
    rw [calls] at mem
    rw [here.2.2.2.1]
    exact all after mem runs

/-- What `closeStuck` leaves when it closes: nothing may answer a flow call, and every flow
call that runs is one it cancelled. -/
theorem closeStuck_covered {s : FlowDriverState} (numbered : Numbered s) (ready : Bool)
    (closes : (s.closeStuck ready).2 = true) :
    Numbered (s.closeStuck ready).1 ∧ Covered (s.closeStuck ready).1
      ∧ (s.closeStuck ready).1.answerable false = false := by
  obtain ⟨_, _, results, replayed, opened, kept, _⟩ := closeStuck_quiet closes
  refine ⟨numbered.closeStuck ready, ?_, ?_⟩
  all_goals unfold FlowDriverState.closeStuck at closes ⊢
  all_goals by_cases quiet : (s.running == 0 || s.answerable ready || s.deadlinePending) = true
  all_goals simp only [quiet, ↓reduceIte, Bool.false_eq_true] at closes ⊢
  · intro after mem runs
    obtain ⟨before, held, rfl⟩ := List.mem_map.mp mem
    have ran : before.state = .running := by
      by_cases its : (before.state == FlowCallState.running) = true
      · simpa using its
      · simpa [its] using runs
    have path : (if (before.state == FlowCallState.running) = true then { before with closing := true } else before).path
        = before.path := by
      by_cases its : (before.state == FlowCallState.running) = true <;> simp [its]
    rw [path]
    exact List.mem_map.mpr ⟨before, List.mem_filter.mpr ⟨held, by simp [ran]⟩, rfl⟩
  · simp [FlowDriverState.answerable, results, replayed, opened, kept]

/-- When the driver closes the flow calls that nothing will answer, they have their turn,
and none of their code creates a flow call or a task, no flow call runs after the settle. -/
theorem settle_ends {replay : List (Key × Nat)} {s t : FlowDriverState} (reached : Reachable replay s) (ready : Bool)
    (closes : (s.closeStuck ready).2 = true) (turn : Unwinds (s.closeStuck ready).1 t) :
    (t.endStuck false).alive = false := by
  obtain ⟨numbered, covered, quiet⟩ := closeStuck_covered reached.numbered ready closes
  obtain ⟨still, all, same⟩ := turn.keeps numbered covered
  have unanswerable : t.answerable false = false := by
    unfold FlowDriverState.answerable at quiet ⊢
    rw [same.1, same.2.1, same.2.2.1, same.2.2.2.2]
    exact quiet
  have cleared : Numbered { t with stuck := [] } := still.same rfl rfl rfl
  have closed := cleared.closeEach t.stuck
  have none_runs := closed.2 all
  unfold FlowDriverState.endStuck
  simp only [unanswerable, Bool.false_eq_true, ↓reduceIte]
  unfold FlowDriverState.alive
  rw [closed.1.count, decide_eq_false_iff_not, Nat.not_lt, Nat.le_zero, List.countP_eq_zero]
  exact fun call mem runs => none_runs call mem (by simpa using runs)

end FlowDriverState

/-- info: 'Contraagent.FlowDriverState.settle_ends' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.settle_ends

end Contraagent
