import Contraagent.Dispatch.Flow.Frame

/-!
# Emitted rows reach the flow code in order, and before their task's result

A task that declares emitted rows emits them one by one while it runs, and the driver
gives them to the flow code one at a time (`give`): a row the queue found while the task
ran, or, before the task's result, each row the result counts that was not given yet. Flow
code reads them through an `EmittedRows`.

`Reachable.numbers_in_order`: every `EmittedRows` got the rows numbered from 0 to below the
count it took (`taken`), each once and in the order they were emitted, and no row that was not given. This
holds whatever the interleaving with other tasks' rows and results, and with other
`EmittedRows` of the same task: each reads the rows of one task, in their order, and none
takes a row from another (the property of a Kahn process at the driver).

`Reachable.kept_not_done`, `Reachable.give_done_rows_stay` and `give_result_after_rows`: no
row of a task is given after its result. A row that waits to be given is of a task whose
result was not given; once a result of a key was given, `give` changes neither that nor how
many rows of the key were given, and every other function leaves the results given and the
counts of rows given as they were (`Tame`, and the frame theorems of `Flow/Frame.lean`); and
when `give` first gives the flow code a key's result, every row that result counts was given
before it. `give_row_keeps_next`: while the next result's key
has rows not given, `give` gives one of them and keeps that result next, so the rows of a
task skipped on a resume come in order right before its result, in the order of
`next_least`.

`Reachable.ended_saw_all`: an `EmittedRows` that ended got every row of its task that was
given, and the task's result was given. `Reachable.waiting_open`: an `EmittedRows` that
waits for a row is of an open key, so `closeStuck` never closes a flow call that waits for
the rows of a task that runs (`Reachable.stuck_reads_nothing`). `Reachable.closeRows_cancels`:
when flow code closes an `EmittedRows` before its end and the driver cancels the task, no
flow call waited for the task any more, and the task was given to the queue.

`nextRow_refused`: flow code reads an `EmittedRows` in the flow call that created it, and
not one that an `Arrivals` reads in its place. A read in another flow call, or of such an
`EmittedRows`, is refused and changes nothing, so a read that waits for a row is one of that flow
call, and that flow call's cancellation (`cancelled`) ends it. Any flow call may close an
`EmittedRows`.

`Reachable.ids_distinct`: each `EmittedRows` has an id below the id of the next, and no two
have the same id. The ids are 0, 1, … in the order flow code created them
(`Reachable.ids_numbered`), so `nextRow` and `closeRows` each act on one `EmittedRows`.
-/

namespace Contraagent

/-- An `EmittedRows` that no longer waits. -/
abbrev EmittedRows.unwaited (rows : EmittedRows) : EmittedRows := { rows with waiting := false }

/-- An `EmittedRows` that is closed. -/
abbrev EmittedRows.shut (rows : EmittedRows) : EmittedRows := { rows with state := .closed, waiting := false }

namespace FlowDriverState

/-! ## What holds of each `EmittedRows` -/

/-- What holds of one `EmittedRows` in a record the driver reaches: it got the rows numbered
below `taken`, in order; no more than were given; while it waits, it is open, got every
row given, and its task's result was not given; once it ended, it got every row given and
the task's result was given; and its task was given to the queue, or its result was
given. -/
structure RowsAgree (s : FlowDriverState) (rows : EmittedRows) : Prop where
  inOrder : rows.numbers = List.range rows.taken
  within : rows.taken ≤ s.rowsGiven rows.key
  waits : rows.waiting = true →
    rows.state = .«open» ∧ rows.taken = s.rowsGiven rows.key ∧ s.isDone rows.key = false
  ended : rows.state = .ended → rows.taken = s.rowsGiven rows.key ∧ s.isDone rows.key = true
  sent : rows.key ∈ s.queuedKeys ∨ s.isDone rows.key = true

/-- The emitted rows of a record agree: each `EmittedRows` does (`RowsAgree`), and each row
that waits to be given is of a task whose result was not given. -/
structure EmittedAgree (s : FlowDriverState) : Prop where
  rows : ∀ rows ∈ s.emittedRows, RowsAgree s rows
  kept : ∀ key ∈ s.emittedKept, s.isDone key = false

theorem RowsAgree.unwaited {s : FlowDriverState} {rows : EmittedRows} (h : RowsAgree s rows) :
    RowsAgree s rows.unwaited :=
  ⟨h.inOrder, h.within, (fun waits => nomatch waits), h.ended, h.sent⟩

theorem RowsAgree.shut {s : FlowDriverState} {rows : EmittedRows} (h : RowsAgree s rows) : RowsAgree s rows.shut :=
  ⟨h.inOrder, h.within, (fun waits => nomatch waits), (fun ended => nomatch ended), h.sent⟩

/-- `t` differs from `s` in nothing that the emitted rows depend on: the same results and the
same counts of rows given, no key queued less, the same rows waiting to be given, and each
`EmittedRows` one of those of `s`, as it was, no longer waiting, or closed. -/
structure Tame (s t : FlowDriverState) : Prop where
  done : t.done = s.done
  given : t.emittedGiven = s.emittedGiven
  queued : ∀ key ∈ s.queuedKeys, key ∈ t.queuedKeys
  kept : t.emittedKept = s.emittedKept
  rows : ∀ rows ∈ t.emittedRows, ∃ old ∈ s.emittedRows, rows = old ∨ rows = old.unwaited ∨ rows = old.shut

theorem Tame.refl (s : FlowDriverState) : Tame s s :=
  ⟨rfl, rfl, fun _ mem => mem, rfl, fun rows mem => ⟨rows, mem, Or.inl rfl⟩⟩

/-- A call about the questions changes nothing the emitted rows depend on. -/
theorem AsksOnly.tame {s t : FlowDriverState} (only : AsksOnly s t) : Tame s t := by
  rw [only]; exact { Tame.refl s with }

/-- A wait for an outcome changes nothing the emitted rows depend on. -/
theorem OutcomesOnly.tame {s t : FlowDriverState} (only : OutcomesOnly s t) : Tame s t := by
  rw [only]; exact { Tame.refl s with }

/-- Nor does the run's word that it knows outcomes. -/
theorem DecidedOnly.tame {s t : FlowDriverState} (only : DecidedOnly s t) : Tame s t := by
  rw [only]; exact { Tame.refl s with }

theorem AskedOnly.tame {s t : FlowDriverState} (only : AskedOnly s t) : Tame s t := by
  rw [only]; exact { Tame.refl s with }

theorem DeadlineOnly.tame {s t : FlowDriverState} (only : DeadlineOnly s t) : Tame s t := by
  rw [only.1]; exact { Tame.refl s with }

/-- A record that differs only in what the emitted rows do not read. -/
theorem Tame.same {s t : FlowDriverState} (done : t.done = s.done) (given : t.emittedGiven = s.emittedGiven)
    (queued : t.queuedKeys = s.queuedKeys) (kept : t.emittedKept = s.emittedKept)
    (rows : t.emittedRows = s.emittedRows) : Tame s t :=
  ⟨done, given, fun _ mem => queued ▸ mem, kept, fun r mem => ⟨r, rows ▸ mem, Or.inl rfl⟩⟩

theorem Tame.trans {s t u : FlowDriverState} (first : Tame s t) (second : Tame t u) : Tame s u := by
  refine ⟨second.done.trans first.done, second.given.trans first.given,
    fun key mem => second.queued key (first.queued key mem), second.kept.trans first.kept, ?_⟩
  intro rows mem
  obtain ⟨middle, held, how⟩ := second.rows rows mem
  obtain ⟨old, oldHeld, was⟩ := first.rows middle held
  refine ⟨old, oldHeld, ?_⟩
  rcases how with rfl | rfl | rfl <;> rcases was with rfl | rfl | rfl
  all_goals simp [EmittedRows.unwaited, EmittedRows.shut]

theorem Tame.rowsGiven {s t : FlowDriverState} (tame : Tame s t) (key : Key) : t.rowsGiven key = s.rowsGiven key := by
  simp [FlowDriverState.rowsGiven, tame.given]

theorem Tame.isDone {s t : FlowDriverState} (tame : Tame s t) (key : Key) : t.isDone key = s.isDone key := by
  simp [FlowDriverState.isDone, tame.done]

/-- An `EmittedRows` agrees in a record whose results and counts of rows given are those of
`s`, and that queued every key `s` queued. -/
theorem RowsAgree.move {s t : FlowDriverState} {rows : EmittedRows} (agree : RowsAgree s rows)
    (given : ∀ key, t.rowsGiven key = s.rowsGiven key) (done : ∀ key, t.isDone key = s.isDone key)
    (queued : ∀ key ∈ s.queuedKeys, key ∈ t.queuedKeys) : RowsAgree t rows :=
  ⟨agree.inOrder, (given rows.key).symm ▸ agree.within,
    fun waits => by rw [given, done]; exact agree.waits waits,
    fun ended => by rw [given, done]; exact agree.ended ended,
    by rw [done]; exact agree.sent.imp (queued _) id⟩

/-- An `EmittedRows` agrees in a record whose results, counts of rows given and queued keys
are those of `s`. -/
theorem RowsAgree.same {s t : FlowDriverState} {rows : EmittedRows} (agree : RowsAgree s rows)
    (given : t.emittedGiven = s.emittedGiven) (done : t.done = s.done) (queued : t.queuedKeys = s.queuedKeys) :
    RowsAgree t rows :=
  agree.move (fun key => by simp [FlowDriverState.rowsGiven, given]) (fun key => by simp [FlowDriverState.isDone, done])
    (fun _ mem => queued ▸ mem)

/-- The emitted rows agree in a record that differs in nothing they depend on. -/
theorem EmittedAgree.tame {s t : FlowDriverState} (h : EmittedAgree s) (tame : Tame s t) : EmittedAgree t := by
  have moved : ∀ rows, RowsAgree s rows → RowsAgree t rows := fun _ agree =>
    agree.move tame.rowsGiven tame.isDone tame.queued
  refine ⟨?_, fun key mem => by rw [tame.isDone]; exact h.kept key (tame.kept ▸ mem)⟩
  intro rows mem
  obtain ⟨old, held, how⟩ := tame.rows rows mem
  have agree := h.rows old held
  rcases how with rfl | rfl | rfl
  · exact moved _ agree
  · exact moved _ agree.unwaited
  · exact moved _ agree.shut

/-- Rows that each are one of those of `s`, as it was or no longer waiting. -/
theorem unwaitRows_tame (rows : List EmittedRows) (affected : FlowCallPath → Bool) :
    ∀ r ∈ unwaitRows rows affected, ∃ old ∈ rows, r = old ∨ r = old.unwaited ∨ r = old.shut := by
  intro r mem
  obtain ⟨old, held, rfl⟩ := List.mem_map.mp mem
  refine ⟨old, held, ?_⟩
  by_cases its : affected old.call = true
  · rw [ite_eq_left its]; exact Or.inr (Or.inl rfl)
  · rw [ite_eq_right its]; exact Or.inl rfl

theorem closeRowsOf_tame (rows : List EmittedRows) (call : FlowCallPath) :
    ∀ r ∈ closeRowsOf rows call, ∃ old ∈ rows, r = old ∨ r = old.unwaited ∨ r = old.shut := by
  intro r mem
  obtain ⟨old, held, rfl⟩ := List.mem_map.mp mem
  refine ⟨old, held, ?_⟩
  by_cases its : (old.call == call && old.state == .«open») = true
  · rw [ite_eq_left its]; exact Or.inr (Or.inr rfl)
  · rw [ite_eq_right its]; exact Or.inl rfl

/-! ## The calls that leave the emitted rows alone -/

theorem enqueue_tame (s : FlowDriverState) (key : Key) :
    Tame s (s.enqueue key) ∧ (key ∈ (s.enqueue key).queuedKeys ∨ (s.enqueue key).isDone key = true) := by
  rcases enqueue_cases s key with ⟨eq, known⟩ | ⟨_, _, _, eq⟩ | ⟨_, _, _, eq⟩ <;> rw [eq]
  · exact ⟨Tame.refl s, known⟩
  · exact ⟨⟨rfl, rfl, fun _ mem => List.mem_append_left _ mem, rfl, fun r mem => ⟨r, mem, Or.inl rfl⟩⟩,
      Or.inl (List.mem_append_right _ List.mem_cons_self)⟩
  · exact ⟨⟨rfl, rfl, fun _ mem => List.mem_append_left _ mem, rfl, fun r mem => ⟨r, mem, Or.inl rfl⟩⟩,
      Or.inl (List.mem_append_right _ List.mem_cons_self)⟩

theorem enqueue_rows (s : FlowDriverState) (key : Key) : (s.enqueue key).emittedRows = s.emittedRows := by
  rcases enqueue_cases s key with ⟨eq, _⟩ | ⟨_, _, _, eq⟩ | ⟨_, _, _, eq⟩ <;> rw [eq]

theorem setCall_tame (s : FlowDriverState) (path : FlowCallPath) (change : FlowCall → FlowCall) :
    Tame s (s.setCall path change) :=
  Tame.same rfl rfl rfl rfl rfl

theorem create_tame (s : FlowDriverState) (parent : Option FlowCallPath) : Tame s (s.create parent).1 := by
  cases parent <;> exact Tame.same rfl rfl rfl rfl rfl

theorem ownWaited_tame (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) :
    Tame s (s.ownWaited call key) := by
  unfold FlowDriverState.ownWaited
  cases call with
  | none => exact Tame.refl s
  | some path =>
    by_cases created : s.creators.any (·.1 == key) = true
    · simp only [created, ↓reduceIte]; exact Tame.same rfl rfl rfl rfl rfl
    · simp only [created, Bool.false_eq_true, ↓reduceIte]; exact Tame.refl s

theorem add_tame (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) (cancellable : Bool) :
    Tame s (s.add call key cancellable) := by
  have created : Tame s (s.created call key cancellable) := by
    unfold FlowDriverState.created
    cases call with
    | none => exact Tame.refl s
    | some path =>
      by_cases fresh : (cancellable && !s.isDone key && !s.creators.any (·.1 == key)) = true
      · simp only [fresh, ↓reduceIte]; exact Tame.same rfl rfl rfl rfl rfl
      · simp only [fresh, Bool.false_eq_true, ↓reduceIte]; exact Tame.refl s
  exact created.trans (enqueue_tame _ key).1

theorem wait_tame (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) : Tame s (s.wait call key).1 := by
  unfold FlowDriverState.wait
  have owned := ownWaited_tame s call key
  split
  · exact owned
  · have waits : Tame (s.ownWaited call key) ((s.ownWaited call key).waiting call key) := by
      unfold FlowDriverState.waiting
      cases call <;> exact Tame.same rfl rfl rfl rfl rfl
    exact owned.trans (waits.trans (enqueue_tame _ key).1)

theorem waited_tame (s : FlowDriverState) (call : Option FlowCallPath) (stop : Stop) (past : Bool) :
    Tame s (s.waited call stop past).1 := by
  unfold FlowDriverState.waited
  cases call with
  | none => exact Tame.refl s
  | some path =>
    by_cases closes : (stop == Stop.deferred && past) = true
    · simp only [closes, ↓reduceIte]; exact Tame.same rfl rfl rfl rfl rfl
    · simp only [closes, Bool.false_eq_true, ↓reduceIte]; exact Tame.refl s

theorem followUp_tame (replay : List (Key × Nat)) (s : FlowDriverState) (result : FlowResult) :
    Tame s (followUp replay s result) := by
  unfold FlowDriverState.followUp
  split <;> exact Tame.same rfl rfl rfl rfl rfl

theorem takeNext_tame (s : FlowDriverState) : Tame s s.takeNext := by
  unfold FlowDriverState.takeNext
  split <;> exact Tame.same rfl rfl rfl rfl rfl

theorem cancelled_tame (s : FlowDriverState) (call : FlowCallPath) : Tame s (s.cancelled call) :=
  ⟨rfl, rfl, fun _ mem => mem, rfl, unwaitRows_tame s.emittedRows (· == call)⟩

theorem started_tame (s : FlowDriverState) (key : Key) : Tame s (s.started key) :=
  Tame.same rfl rfl rfl rfl rfl

theorem cancelTask_tame (s : FlowDriverState) (key : Key) : Tame s (s.cancelTask key) := by
  rcases cancelTask_cases s key with ⟨_, eq⟩ | ⟨_, eq⟩ <;> rw [eq] <;> exact Tame.same rfl rfl rfl rfl rfl

theorem cancelUnwaited_tame (s : FlowDriverState) (key : Key) : Tame s (s.cancelUnwaited key) := by
  rcases cancelUnwaited_cases s key with eq | ⟨_, _, _, eq⟩ | ⟨_, _, _, eq⟩ <;> rw [eq]
  · exact Tame.refl s
  · exact Tame.same rfl rfl rfl rfl rfl
  · exact Tame.same rfl rfl rfl rfl rfl

theorem cancelEach_tame (s : FlowDriverState) (keys : List Key) :
    Tame s (keys.foldl FlowDriverState.cancelUnwaited s) := by
  induction keys generalizing s with
  | nil => exact Tame.refl s
  | cons key rest ih => exact (cancelUnwaited_tame s key).trans (ih _)

theorem endCall_tame (s : FlowDriverState) (call : FlowCallPath) (state : FlowCallState) :
    Tame s (s.endCall call state) := by
  unfold FlowDriverState.endCall
  split
  · exact Tame.refl s
  · rename_i found _
    by_cases over : (found.state != FlowCallState.running) = true
    · simp only [over, ↓reduceIte]; exact Tame.refl s
    · simp only [over, Bool.false_eq_true, ↓reduceIte]
      have base : Tame s { (s.setCall call fun c => { c with state := state }) with
          running := s.running - 1, emittedRows := closeRowsOf s.emittedRows call,
          arrivalsMade := closeArrivalsOf s.arrivalsMade call, asksMade := closeAsksOf s.asksMade call } :=
        ⟨rfl, rfl, fun _ mem => mem, rfl, closeRowsOf_tame s.emittedRows call⟩
      by_cases closed : (state == FlowCallState.closed) = true
      · simp only [closed, ↓reduceIte]; exact base.trans (cancelEach_tame _ _)
      · simp only [closed, Bool.false_eq_true, ↓reduceIte]; exact base

theorem ended_tame (s : FlowDriverState) (call : FlowCallPath) (how : TaskEnd) : Tame s (s.ended call how).1 := by
  unfold FlowDriverState.ended
  split
  · exact Tame.refl s
  · split
    · exact Tame.refl s
    · exact endCall_tame _ _ _

theorem attach_tame (s : FlowDriverState) : Tame s s.attach :=
  Tame.same rfl rfl rfl rfl rfl

theorem closeStuck_tame (s : FlowDriverState) (ready : Bool) : Tame s (s.closeStuck ready).1 := by
  unfold FlowDriverState.closeStuck
  split
  · exact Tame.refl s
  · exact ⟨rfl, rfl, fun _ mem => mem, rfl,
      unwaitRows_tame s.emittedRows ((s.calls.filter (·.state == .running)).map (·.path)).contains⟩

theorem closeEach_tame (s : FlowDriverState) (paths : List FlowCallPath) :
    Tame s (paths.foldl (fun s path => s.endCall path .closed) s) := by
  induction paths generalizing s with
  | nil => exact Tame.refl s
  | cons path rest ih => exact (endCall_tame s path .closed).trans (ih _)

theorem endStuck_tame (s : FlowDriverState) (ready : Bool) : Tame s (s.endStuck ready) := by
  have cleared : Tame s { s with stuck := [] } := Tame.same rfl rfl rfl rfl rfl
  unfold FlowDriverState.endStuck
  split
  · exact cleared
  · exact cleared.trans (closeEach_tame _ _)

theorem cancelRest_tame (s : FlowDriverState) : Tame s s.cancelRest :=
  ⟨rfl, rfl, fun _ mem => mem, rfl, unwaitRows_tame s.emittedRows fun _ => true⟩

theorem closeRest_tame (s : FlowDriverState) : Tame s s.closeRest :=
  closeEach_tame _ _

theorem closeRows_tame (s : FlowDriverState) (id : Nat) : Tame s (s.closeRows id) := by
  have closed : Tame s (s.closedRows id) := by
    refine ⟨rfl, rfl, fun _ mem => mem, rfl, ?_⟩
    intro r mem
    obtain ⟨old, held, rfl⟩ := List.mem_map.mp mem
    refine ⟨old, held, ?_⟩
    by_cases its : (old.id == id) = true
    · rw [ite_eq_left its]; exact Or.inr (Or.inr rfl)
    · rw [ite_eq_right its]; exact Or.inl rfl
  rcases closeRows_cases s id with eq | ⟨_, _, _, _, eq⟩ | ⟨rows, _, _, _, _, _, eq⟩ <;> rw [eq]
  · exact Tame.refl s
  · exact closed
  · exact closed.trans (cancelTask_tame _ _)

/-! ## Rows given and results given -/

theorem lookup_filter_ne (entries : List (Key × Nat)) {other key : Key} (differ : other ≠ key) :
    (entries.filter (·.1 != key)).lookup other = entries.lookup other := by
  induction entries with
  | nil => rfl
  | cons entry rest ih =>
    obtain ⟨first, count⟩ := entry
    by_cases same : first = key
    · subst same
      have miss : (other == first) = false := by simpa using differ
      simp [List.lookup_cons, miss, ih]
    · have kept : (first != key) = true := by simpa using same
      simp only [List.filter_cons, kept, ↓reduceIte, List.lookup_cons]
      cases other == first
      · exact ih
      · rfl

/-- Giving a row of `key` gives one more row of `key`, and as many of every other key. -/
theorem rowsGiven_giveRow (s : FlowDriverState) (key other : Key) :
    (s.giveRow key).rowsGiven other = if other = key then s.rowsGiven key + 1 else s.rowsGiven other := by
  unfold FlowDriverState.rowsGiven FlowDriverState.giveRow
  by_cases same : other = key
  · subst same
    simp [FlowDriverState.rowsGiven]
  · have miss : (other == key) = false := by simpa using same
    simp only [List.lookup_cons, miss, same, ↓reduceIte]
    rw [lookup_filter_ne _ same]

/-- Giving a row of a key whose result was not given keeps the emitted rows agreeing: an
`EmittedRows` that waited for that row gets it, and every other is as it was. -/
theorem EmittedAgree.giveRow {s : FlowDriverState} (h : EmittedAgree s) {key : Key} (undone : s.isDone key = false) :
    EmittedAgree (s.giveRow key) := by
  have given := rowsGiven_giveRow s key
  refine ⟨?_, fun other mem => h.kept other mem⟩
  intro r mem
  obtain ⟨old, held, rfl⟩ := List.mem_map.mp mem
  have agree := h.rows old held
  by_cases takes : (old.key == key && old.state == .«open» && old.waiting && old.taken == s.rowsGiven key) = true
  · rw [ite_eq_left takes]
    simp only [Bool.and_eq_true, beq_iff_eq] at takes
    obtain ⟨⟨⟨its, opened⟩, _⟩, at_⟩ := takes
    refine ⟨?_, ?_, (fun waits => nomatch waits), fun ended => ?_, agree.sent⟩
    · show old.numbers ++ [old.taken] = List.range (old.taken + 1)
      rw [List.range_succ, agree.inOrder]
    · show old.taken + 1 ≤ (s.giveRow key).rowsGiven old.key
      rw [given, its]
      simp only [↓reduceIte]
      omega
    · have shut : old.state = .ended := ended
      rw [opened] at shut
      cases shut
  · rw [ite_eq_right takes]
    refine ⟨agree.inOrder, ?_, fun waits => ?_, fun ended => ?_, agree.sent⟩
    · rw [given]
      split
      · rename_i its; rw [← its]; have := agree.within; omega
      · exact agree.within
    · obtain ⟨opened, at_, fresh⟩ := agree.waits waits
      have other : old.key ≠ key := fun its => takes (by simp [its, opened, waits, at_])
      rw [given, ite_eq_right other]
      exact ⟨opened, at_, fresh⟩
    · obtain ⟨at_, over⟩ := agree.ended ended
      have other : old.key ≠ key := fun its => by rw [its, undone] at over; cases over
      rw [given, ite_eq_right other]
      exact ⟨at_, over⟩

/-- The flow code getting a result keeps the emitted rows agreeing, when no row waits to be
given: an `EmittedRows` of the result's key that waited ends, having got every row given. -/
theorem EmittedAgree.got {s : FlowDriverState} (h : EmittedAgree s) (result : FlowResult)
    (kept : s.emittedKept = []) : EmittedAgree (s.got result) := by
  unfold FlowDriverState.got
  by_cases duplicate : (result.stop == Stop.duplicateKey) = true
  · rw [ite_eq_left duplicate]
    exact h.tame (Tame.same rfl rfl rfl rfl rfl)
  · rw [ite_eq_right duplicate]
    have done : ∀ other, (s.done.filter (·.key != result.key) ++ [result]).any (·.key == other)
        = (s.isDone other || other == result.key) := fun other => any_done_got s.done result other
    refine ⟨?_, fun other mem => by rw [kept] at mem; cases mem⟩
    intro r mem
    obtain ⟨old, held, rfl⟩ := List.mem_map.mp mem
    have agree := h.rows old held
    by_cases ends : (old.key == result.key && old.state == .«open» && old.waiting) = true
    · rw [ite_eq_left ends]
      simp only [Bool.and_eq_true, beq_iff_eq] at ends
      obtain ⟨⟨its, _⟩, waits⟩ := ends
      obtain ⟨_, at_, _⟩ := agree.waits waits
      refine ⟨agree.inOrder, agree.within, (fun waits => nomatch waits), fun _ => ⟨at_, ?_⟩, Or.inr ?_⟩
      · show (s.done.filter (·.key != result.key) ++ [result]).any (·.key == old.key) = true
        rw [done, its]; simp
      · show (s.done.filter (·.key != result.key) ++ [result]).any (·.key == old.key) = true
        rw [done, its]; simp
    · rw [ite_eq_right ends]
      refine ⟨agree.inOrder, agree.within, fun waits => ?_, fun ended => ?_, ?_⟩
      · obtain ⟨opened, at_, fresh⟩ := agree.waits waits
        have other : (old.key == result.key) = false := by
          simpa [opened, waits] using ends
        refine ⟨opened, at_, ?_⟩
        show (s.done.filter (·.key != result.key) ++ [result]).any (·.key == old.key) = false
        rw [done, fresh, other]; rfl
      · obtain ⟨at_, over⟩ := agree.ended ended
        refine ⟨at_, ?_⟩
        show (s.done.filter (·.key != result.key) ++ [result]).any (·.key == old.key) = true
        rw [done, over]; rfl
      · show old.key ∈ s.queuedKeys ∨ (s.done.filter (·.key != result.key) ++ [result]).any (·.key == old.key) = true
        rw [done]
        rcases agree.sent with queued | over
        · exact Or.inl queued
        · exact Or.inr (by rw [over]; rfl)

theorem EmittedAgree.give {s : FlowDriverState} (h : EmittedAgree s) : EmittedAgree s.give.1 := by
  rcases give_cases s with ⟨key, rest, kept, eq⟩ | ⟨_, _, eq⟩ | ⟨result, _, _, undone, _, eq⟩
      | ⟨result, kept, _, _, eq⟩ <;> rw [eq]
  · have taken : EmittedAgree ({ s with emittedKept := rest } : FlowDriverState) :=
      ⟨fun r mem => (h.rows r mem).same rfl rfl rfl,
        fun other mem => h.kept other (by rw [kept]; exact List.mem_cons_of_mem _ mem)⟩
    exact taken.giveRow (h.kept key (by rw [kept]; exact List.mem_cons_self))
  · exact h
  · exact h.giveRow undone
  · exact (h.tame (takeNext_tame s)).got result (by rw [(takeNext_tame s).kept]; exact kept)

/-! ## The new calls -/

theorem EmittedAgree.emitted {s : FlowDriverState} (h : EmittedAgree s) (key : Key) : EmittedAgree (s.emitted key) := by
  unfold FlowDriverState.emitted
  by_cases over : s.isDone key = true
  · rw [ite_eq_left over]; exact h
  · rw [ite_eq_right over]
    refine ⟨fun r mem => (h.rows r mem).same rfl rfl rfl, fun other mem => ?_⟩
    show s.isDone other = false
    rcases List.mem_append.mp mem with old | new
    · exact h.kept other old
    · simp only [List.mem_singleton] at new
      subst new
      simpa using over

theorem EmittedAgree.iterate {s : FlowDriverState} (h : EmittedAgree s) (call : FlowCallPath) (key : Key) :
    EmittedAgree (s.iterate call key).1 := by
  have owned := ownWaited_tame s (some call) key
  have agree := h.tame owned
  have queued := enqueue_tame
    { s.ownWaited (some call) key with
      emittedRows := (s.ownWaited (some call) key).emittedRows
        ++ [{ id := (s.ownWaited (some call) key).emittedIds, key := key, call := call }],
      emittedIds := (s.ownWaited (some call) key).emittedIds + 1 } key
  have rows := enqueue_rows
    { s.ownWaited (some call) key with
      emittedRows := (s.ownWaited (some call) key).emittedRows
        ++ [{ id := (s.ownWaited (some call) key).emittedIds, key := key, call := call }],
      emittedIds := (s.ownWaited (some call) key).emittedIds + 1 } key
  refine ⟨?_, fun other mem => ?_⟩
  · intro r mem
    unfold FlowDriverState.iterate at mem ⊢
    rw [rows] at mem
    rcases List.mem_append.mp mem with old | new
    · exact (agree.rows r old).move queued.1.rowsGiven queued.1.isDone queued.1.queued
    · simp only [List.mem_singleton] at new
      subst new
      exact ⟨rfl, Nat.zero_le _, (fun waits => nomatch waits), (fun ended => nomatch ended), queued.2⟩
  · unfold FlowDriverState.iterate at mem ⊢
    rw [queued.1.isDone]
    exact agree.kept other (queued.1.kept ▸ mem)

/-- What asking an `EmittedRows` for its next row leaves of it agrees. -/
theorem RowsAgree.next {s : FlowDriverState} {rows : EmittedRows} (agree : RowsAgree s rows) :
    RowsAgree s (rows.next (s.rowsGiven rows.key) (s.isDone rows.key)).1 := by
  unfold EmittedRows.next
  by_cases shut : (rows.state != .«open») = true
  · rw [ite_eq_left shut]; exact agree
  · rw [ite_eq_right shut]
    have opened : rows.state = .«open» := by simpa using shut
    by_cases fresh : rows.taken < s.rowsGiven rows.key
    · rw [ite_eq_left fresh]
      refine ⟨?_, ?_, (fun waits => nomatch waits), fun ended => ?_, agree.sent⟩
      · show rows.numbers ++ [rows.taken] = List.range (rows.taken + 1)
        rw [List.range_succ, agree.inOrder]
      · show rows.taken + 1 ≤ s.rowsGiven rows.key
        omega
      · have ended : rows.state = .ended := ended
        rw [opened] at ended
        cases ended
    · rw [ite_eq_right fresh]
      have at_ : rows.taken = s.rowsGiven rows.key := by have := agree.within; omega
      by_cases over : s.isDone rows.key = true
      · rw [ite_eq_left over]
        exact ⟨agree.inOrder, agree.within, (fun waits => nomatch waits), fun _ => ⟨at_, over⟩, agree.sent⟩
      · rw [ite_eq_right over]
        have undone : s.isDone rows.key = false := by simpa using over
        refine ⟨agree.inOrder, agree.within, fun _ => ⟨opened, at_, undone⟩, fun ended => ?_, agree.sent⟩
        have ended : rows.state = .ended := ended
        rw [opened] at ended
        cases ended

theorem EmittedAgree.nextRow {s : FlowDriverState} (h : EmittedAgree s) (call : FlowCallPath) (id : Nat) :
    EmittedAgree (s.nextRow call id).1 := by
  rcases nextRow_cases s call id with eq | eq <;> rw [eq]
  · exact h
  · refine ⟨?_, h.kept⟩
    intro r mem
    obtain ⟨old, held, rfl⟩ := List.mem_map.mp mem
    have agree := h.rows old held
    by_cases its : (old.id == id) = true
    · rw [ite_eq_left its]; exact agree.next.same rfl rfl rfl
    · rw [ite_eq_right its]; exact agree.same rfl rfl rfl

/-! ## The calls of an `Arrivals` -/

/-- A read of an `Arrivals` keeps the emitted rows agreeing: each `EmittedRows` it changes, it
changes as `EmittedRows.next` does. -/
theorem EmittedAgree.advanced {s t : FlowDriverState} (h : EmittedAgree s) (step : Advanced s t) : EmittedAgree t := by
  obtain ⟨_, _, f, each, rfl⟩ := step
  refine ⟨?_, h.kept⟩
  intro r mem
  obtain ⟨old, held, rfl⟩ := List.mem_map.mp mem
  have agree := h.rows old held
  rcases each old with same | next
  · rw [same]; exact agree.same rfl rfl rfl
  · rw [next]; exact agree.next.same rfl rfl rfl

theorem setArrivals_tame (s : FlowDriverState) (id : Nat) (change : Arrivals → Arrivals) :
    Tame s (s.setArrivals id change) :=
  Tame.same rfl rfl rfl rfl rfl

theorem addSource_tame (s : FlowDriverState) (id : Nat) (source : ArrivalSource) : Tame s (s.addSource id source) := by
  rcases addSource_cases s id source with eq | ⟨a, key, _, _, _, _, ⟨_, eq⟩ | ⟨_, eq⟩⟩ <;> rw [eq]
  · exact Tame.refl s
  · exact (setArrivals_tame _ _ _).trans ((ownWaited_tame _ _ _).trans (enqueue_tame _ _).1)
  · exact setArrivals_tame _ _ _

theorem addEach_tame (s : FlowDriverState) (id : Nat) (sources : List ArrivalSource) :
    Tame s (sources.foldl (fun t source => t.addSource id source) s) := by
  induction sources generalizing s with
  | nil => exact Tame.refl s
  | cons source rest ih => exact (addSource_tame s id source).trans (ih _)

theorem arrivals_tame (s : FlowDriverState) (call : FlowCallPath) (oracle : List ArrivalItem) (marks : List (Option ArrivalMark))
    (sources : List ArrivalSource) : Tame s (s.arrivals call oracle marks sources).1 := by
  rcases arrivals_cases s call oracle marks sources with ⟨eq, _⟩ | ⟨found, _, eq⟩ <;> rw [eq]
  · exact Tame.refl s
  · exact (Tame.same (s := s) (t := s.openArrivals call oracle marks found.arrivals) rfl rfl rfl rfl rfl).trans
      (addEach_tame _ _ _)

theorem letGo_tame (s : FlowDriverState) (key : Key) : Tame s (s.letGo key) := by
  rcases letGo_cases s key with eq | ⟨_, _, eq⟩ <;> rw [eq]
  · exact Tame.refl s
  · exact cancelTask_tame s key

theorem letEach_tame (s : FlowDriverState) (keys : List Key) : Tame s (keys.foldl FlowDriverState.letGo s) := by
  induction keys generalizing s with
  | nil => exact Tame.refl s
  | cons key rest ih => exact (letGo_tame s key).trans (ih _)

theorem closedArrivals_tame (s : FlowDriverState) (a : Arrivals) : Tame s (s.closedArrivals a) := by
  refine ⟨rfl, rfl, fun _ mem => mem, rfl, ?_⟩
  intro r mem
  obtain ⟨old, held, rfl⟩ := List.mem_map.mp mem
  refine ⟨old, held, ?_⟩
  by_cases its : (a.reads old && old.state == .«open») = true
  · rw [ite_eq_left its]; exact Or.inr (Or.inr rfl)
  · rw [ite_eq_right its]; exact Or.inl rfl

theorem closeArrivals_tame (s : FlowDriverState) (id : Nat) : Tame s (s.closeArrivals id) := by
  rcases closeArrivals_cases s id with eq | ⟨a, _, _, eq⟩ <;> rw [eq]
  · exact Tame.refl s
  · exact (closedArrivals_tame s a).trans (letEach_tame _ _)

/-! ## Every record the driver reaches -/

theorem Reachable.emittedAgree {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) :
    EmittedAgree s := by
  induction h with
  | start => exact ⟨(fun _ mem => nomatch mem), (fun _ mem => nomatch mem)⟩
  | createTop _ ih => exact ih.tame (create_tame _ none)
  | create up _ _ ih => exact ih.tame (create_tame _ _)
  | add call key cancellable _ ih => exact ih.tame (add_tame _ call key cancellable)
  | wait call key _ ih => exact ih.tame (wait_tame _ call key)
  | waited call stop past _ ih => exact ih.tame (waited_tame _ call stop past)
  | followUp result _ ih => exact ih.tame (followUp_tame replay _ result)
  | give _ ih => exact ih.give
  | cancelled call _ ih => exact ih.tame (cancelled_tame _ call)
  | ended call how _ ih => exact ih.tame (ended_tame _ call how)
  | attach _ ih => exact ih.tame (attach_tame _)
  | closeStuck ready _ ih => exact ih.tame (closeStuck_tame _ ready)
  | endStuck ready _ ih => exact ih.tame (endStuck_tame _ ready)
  | cancelRest _ ih => exact ih.tame (cancelRest_tame _)
  | closeRest _ ih => exact ih.tame (closeRest_tame _)
  | emitted key _ ih => exact ih.emitted key
  | iterate call key _ ih => exact ih.iterate call key
  | nextRow call id _ ih => exact ih.nextRow call id
  | closeRows id _ ih => exact ih.tame (closeRows_tame _ id)
  | arrivals call oracle marks sources _ ih => exact ih.tame (arrivals_tame _ call oracle marks sources)
  | addSource id source _ ih => exact ih.tame (addSource_tame _ id source)
  | nextArrival env call id _ ih => exact ih.advanced (nextArrival_advanced _ env call id)
  | closeArrivals id _ ih => exact ih.tame (closeArrivals_tame _ id)
  | started key _ ih => exact ih.tame (started_tame _ key)
  | asked key _ ih => exact ih.tame (AskedOnly.tame (asked_only _ key))
  | iterateAsks call key _ ih => exact ih.tame (AsksOnly.tame (iterateAsks_only _ call key))
  | nextAsk call id _ ih => exact ih.tame (AsksOnly.tame (nextAsk_only _ call id))
  | closeAsks id _ ih => exact ih.tame (AsksOnly.tame (closeAsks_only _ id))
  | answer key number _ ih => exact ih.tame (AsksOnly.tame (answer_only _ key number))
  | awaitOutcome call handle key known _ ih => exact ih.tame (OutcomesOnly.tame (awaitOutcome_only _ call handle key known))
  | decided handles known _ ih => exact ih.tame (DecidedOnly.tame (decided_only _ handles known))
  | deadline call time fresh _ ih => exact ih.tame (DeadlineOnly.tame (deadline_only _ call time fresh))
  | tick now _ ih => exact ih.tame (DecidedOnly.tame (due_only _ _ _))
  | dueRecorded _ ih => exact ih.tame (DecidedOnly.tame (due_only _ _ _))

/-! ## The rows each `EmittedRows` gets -/

/-- Every `EmittedRows` got the rows of its task numbered from 0 to below `taken`, each once
and in the order they were emitted, and no more rows than were given to the flow code. -/
theorem Reachable.numbers_in_order {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) :
    ∀ rows ∈ s.emittedRows, rows.numbers = List.range rows.taken ∧ rows.taken ≤ s.rowsGiven rows.key :=
  fun rows mem => ⟨(h.emittedAgree.rows rows mem).inOrder, (h.emittedAgree.rows rows mem).within⟩

/-- An `EmittedRows` that ended got every row of its task that was given, and the task's
result was given. -/
theorem Reachable.ended_saw_all {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) :
    ∀ rows ∈ s.emittedRows, rows.state = .ended → rows.taken = s.rowsGiven rows.key ∧ s.isDone rows.key = true :=
  fun rows mem => (h.emittedAgree.rows rows mem).ended

/-- An `EmittedRows` that waits for a row is open, got every row given, and its key is open:
its task was given to the queue and its result was not given. -/
theorem Reachable.waiting_open {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) :
    ∀ rows ∈ s.emittedRows, rows.waiting = true →
      rows.state = .«open» ∧ rows.taken = s.rowsGiven rows.key ∧ rows.key ∈ s.«open» := by
  intro rows mem waits
  have agree := h.emittedAgree.rows rows mem
  obtain ⟨opened, at_, undone⟩ := agree.waits waits
  have queued : rows.key ∈ s.queuedKeys := agree.sent.resolve_right (by rw [undone]; simp)
  refine ⟨opened, at_, ?_⟩
  rw [h.keys.opened, List.mem_filter]
  exact ⟨queued, by simp [undone]⟩

/-- When the driver closes the flow calls that nothing will answer, no row waits to be given
and no `EmittedRows` waits for a row: what it closes waits for something else, which no task
answers. -/
theorem Reachable.stuck_reads_nothing {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s)
    (ready : Bool) (closes : (s.closeStuck ready).2 = true) :
    s.emittedKept = [] ∧ ∀ rows ∈ s.emittedRows, rows.waiting = false := by
  obtain ⟨_, _, _, _, opened, kept, _⟩ := closeStuck_quiet closes
  refine ⟨kept, fun rows mem => ?_⟩
  cases waits : rows.waiting
  · rfl
  · have key := (h.waiting_open rows mem waits).2.2
    rw [opened] at key
    cases key

/-! ## Rows before their result -/

/-- A row that waits to be given is of a task whose result was not given. -/
theorem Reachable.kept_not_done {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) :
    ∀ key ∈ s.emittedKept, s.isDone key = false :=
  h.emittedAgree.kept

/-- A result given to the flow code stays given. -/
theorem got_isDone (s : FlowDriverState) (result : FlowResult) {key : Key} (done : s.isDone key = true) :
    (s.got result).isDone key = true := by
  unfold FlowDriverState.got
  by_cases duplicate : (result.stop == Stop.duplicateKey) = true
  · rw [ite_eq_left duplicate]; exact done
  · rw [ite_eq_right duplicate]
    show (s.done.filter (·.key != result.key) ++ [result]).any (·.key == key) = true
    rw [any_done_got]
    simp only [FlowDriverState.isDone] at done
    simp [done]

/-- Giving the flow code a result gives no row. -/
theorem got_rowsGiven (s : FlowDriverState) (result : FlowResult) (key : Key) :
    (s.got result).rowsGiven key = s.rowsGiven key := by
  unfold FlowDriverState.got
  split <;> rfl

/-- Once the flow code was given a result of `key`, `give` leaves it given and gives no more
rows of `key`. -/
theorem Reachable.give_done_rows_stay {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s)
    {key : Key} (done : s.isDone key = true) :
    s.give.1.isDone key = true ∧ s.give.1.rowsGiven key = s.rowsGiven key := by
  have kept := h.kept_not_done
  rcases give_cases s with ⟨first, rest, keptEq, eq⟩ | ⟨_, _, eq⟩ | ⟨result, _, _, undone, _, eq⟩
      | ⟨result, _, _, _, eq⟩ <;> rw [eq]
  · have other : key ≠ first := fun same => by
      rw [same, kept first (by rw [keptEq]; exact List.mem_cons_self)] at done
      cases done
    refine ⟨done, ?_⟩
    rw [rowsGiven_giveRow, ite_eq_right other]
    rfl
  · exact ⟨done, rfl⟩
  · have other : key ≠ result.key := fun same => by
      rw [same, undone] at done
      cases done
    exact ⟨done, by rw [rowsGiven_giveRow, ite_eq_right other]⟩
  · show (s.takeNext.got result).isDone key = true ∧ (s.takeNext.got result).rowsGiven key = s.rowsGiven key
    refine ⟨got_isDone _ result (by rw [(takeNext_tame s).isDone]; exact done), ?_⟩
    rw [got_rowsGiven, (takeNext_tame s).rowsGiven]

/-- When `give` first gives the flow code a result of `key`, every row that result counts was
given before it. -/
theorem give_result_after_rows (s : FlowDriverState) {key : Key} (before : s.isDone key = false)
    (after : s.give.1.isDone key = true) :
    ∀ result ∈ s.give.1.done, result.key = key → result.emitted ≤ s.give.1.rowsGiven key := by
  rcases give_cases s with ⟨first, rest, _, eq⟩ | ⟨_, _, eq⟩ | ⟨given, _, _, _, _, eq⟩
      | ⟨given, _, _, enough, eq⟩ <;> rw [eq] at after ⊢
  · have same : s.isDone key = true := after
    rw [before] at same
    cases same
  · have same : s.isDone key = true := after
    rw [before] at same
    cases same
  · have same : s.isDone key = true := after
    rw [before] at same
    cases same
  · dsimp only at after ⊢
    have taken : s.takeNext.isDone key = false := by
      rw [(takeNext_tame s).isDone]; exact before
    unfold FlowDriverState.got at after ⊢
    by_cases duplicate : (given.stop == Stop.duplicateKey) = true
    · rw [ite_eq_left duplicate] at after
      have same : s.takeNext.isDone key = true := after
      rw [taken] at same
      cases same
    · rw [ite_eq_right duplicate] at after ⊢
      intro result mem its
      have after : (s.takeNext.done.filter (·.key != given.key) ++ [given]).any (·.key == key) = true := after
      rw [any_done_got] at after
      have its' : key = given.key := by
        have : s.takeNext.isDone key = false := taken
        simp only [FlowDriverState.isDone] at this
        simpa [this] using after
      have mem : result ∈ s.takeNext.done.filter (·.key != given.key) ++ [given] := mem
      rcases List.mem_append.mp mem with old | new
      · have differ := (List.mem_filter.mp old).2
        rw [its, its'] at differ
        simp at differ
      · simp only [List.mem_singleton] at new
        subst new
        have undone : s.isDone result.key = false := by rw [its]; exact before
        show result.emitted ≤ s.takeNext.rowsGiven key
        rw [(takeNext_tame s).rowsGiven, ← its]
        rcases enough with over | fewer
        · rw [undone] at over; cases over
        · exact fewer

/-- While no row waits to be given and the next result's key has rows not given and its
result was not given before, `give` gives a row of that key and keeps the result next: a
task's rows come one at a time right before its result. -/
theorem give_row_keeps_next (s : FlowDriverState) {result : FlowResult} (kept : s.emittedKept = [])
    (next : s.next = some result) (undone : s.isDone result.key = false)
    (fewer : s.rowsGiven result.key < result.emitted) :
    s.give = (s.giveRow result.key, some result.key) ∧ (s.giveRow result.key).next = some result
      ∧ (s.giveRow result.key).rowsGiven result.key = s.rowsGiven result.key + 1
      ∧ (s.giveRow result.key).emittedKept = [] := by
  refine ⟨?_, next, by rw [rowsGiven_giveRow]; simp, kept⟩
  rcases give_cases s with ⟨_, _, first, _⟩ | ⟨_, none, _⟩ | ⟨given, _, chosen, _, _, eq⟩ | ⟨given, _, chosen, enough, _⟩
  · rw [kept] at first; cases first
  · rw [next] at none; cases none
  · rw [next] at chosen; cases chosen; exact eq
  · rw [next] at chosen
    cases chosen
    rcases enough with over | more
    · rw [undone] at over; cases over
    · omega

/-! ## What closing an `EmittedRows` cancels -/

/-- When flow code closes an `EmittedRows`, the driver cancels no task, or one task: no wait
for it goes on, no `EmittedRows` of it is still open, and the driver gave it to the queue
(`Reachable.cancels_sent`: a key cancelled on the queue is one the queue was given). -/
theorem Reachable.closeRows_cancels {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s)
    (id : Nat) :
    ((s.closeRows id).cancels = s.cancels ∧ (s.closeRows id).toCancel = s.toCancel)
      ∨ ∃ key, (∀ waiter ∈ s.waiters, waiter.1 ≠ key)
          ∧ (∀ rows ∈ (s.closeRows id).emittedRows, rows.key = key → rows.state ≠ .«open»)
          ∧ key ∈ s.queuedKeys
          ∧ (((s.closeRows id).cancels = key :: s.cancels ∧ (s.closeRows id).toCancel = s.toCancel)
            ∨ ((s.closeRows id).cancels = s.cancels ∧ (s.closeRows id).toCancel = s.toCancel ++ [key])) := by
  rcases closeRows_cases s id with eq | ⟨_, _, _, _, eq⟩ | ⟨rows, _, _, _, creator, unwaited, eq⟩
  · rw [eq]; exact Or.inl ⟨rfl, rfl⟩
  · rw [eq]; exact Or.inl ⟨rfl, rfl⟩
  · right
    simp only [FlowDriverState.waitedFor, FlowDriverState.readsRows, Bool.or_eq_false_iff] at unwaited
    obtain ⟨⟨noWaiter, noRows⟩, _⟩ := unwaited
    have queued : rows.key ∈ s.queuedKeys := by
      obtain ⟨value, found⟩ := Option.isSome_iff_exists.mp creator
      exact (open_queued h.keys (h.keys.creators _ (lookup_mem rows.key value s.creators found))).1
    refine ⟨rows.key, ?_, ?_, queued, ?_⟩
    · intro waiter mem same
      have none := List.any_eq_false.mp noWaiter waiter mem
      simp [same] at none
    · rcases cancelTask_cases (s.closedRows id) rows.key with ⟨_, cancelled⟩ | ⟨_, cancelled⟩ <;> rw [eq, cancelled]
      all_goals
        intro other mem same opened
        have none := List.any_eq_false.mp noRows other mem
        simp [same, opened] at none
    · rcases cancelTask_cases (s.closedRows id) rows.key with ⟨_, cancelled⟩ | ⟨_, cancelled⟩ <;> rw [eq, cancelled]
      · exact Or.inl ⟨rfl, rfl⟩
      · exact Or.inr ⟨rfl, rfl⟩

/-! ## A read in another flow call -/

/-- What asking an `EmittedRows` for its next row gives is never a refusal. -/
theorem next_not_refused (rows : EmittedRows) (count : Nat) (over : Bool) : (rows.next count over).2 ≠ .refused := by
  unfold EmittedRows.next
  split
  · nofun
  · split
    · nofun
    · split <;> nofun

/-- Flow code that asks an `EmittedRows` for its next row in a flow call other than the one
that created it, or of an `EmittedRows` that an `Arrivals` reads in its place, is refused
(`RuntimeError`), and only such a read is; a refused read changes nothing. So a read of an
`EmittedRows` that gets a row, ends or waits is one of the flow call that created it, and
`cancelled` of that flow call ends the wait. -/
theorem nextRow_refused (s : FlowDriverState) (call : FlowCallPath) (id : Nat) :
    ((s.nextRow call id).2 = .refused ↔ ∃ rows, s.emittedRows.find? (·.id == id) = some rows
        ∧ (rows.call ≠ call ∨ s.inArrivals id = true))
      ∧ ((s.nextRow call id).2 = .refused → (s.nextRow call id).1 = s) := by
  unfold FlowDriverState.nextRow
  split
  · rename_i none
    refine ⟨⟨nofun, fun ⟨_, found, _⟩ => ?_⟩, nofun⟩
    rw [none] at found
    cases found
  · rename_i rows found
    by_cases other : rows.call = call ∧ s.inArrivals id = false
    · rw [ite_eq_right (by simp [other.1, other.2])]
      refine ⟨⟨fun refused => absurd refused (next_not_refused _ _ _), fun ⟨r, held, differs⟩ => ?_⟩,
        fun refused => absurd refused (next_not_refused _ _ _)⟩
      rw [found] at held
      cases held
      rcases differs with differs | read
      · exact absurd other.1 differs
      · rw [other.2] at read; cases read
    · have refused : (rows.call != call || s.inArrivals id) = true := by
        by_cases same : rows.call = call
        · have read : s.inArrivals id = true := by simpa [same] using other
          simp [read]
        · simp [same]
      rw [ite_eq_left refused]
      refine ⟨⟨fun _ => ⟨rows, found, ?_⟩, fun _ => rfl⟩, fun _ => rfl⟩
      by_cases same : rows.call = call
      · exact Or.inr (by simpa [same] using other)
      · exact Or.inl same

/-! ## Each `EmittedRows` has an id of its own -/

/-- The ids of the `EmittedRows` are 0, 1, … up to the id of the next, in the order flow
code created them. -/
theorem Reachable.ids_numbered {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) :
    s.emittedRows.map (·.id) = List.range s.emittedIds := by
  have framed : ∀ {s t : FlowDriverState}, Frame s t → s.emittedRows.map (·.id) = List.range s.emittedIds →
      t.emittedRows.map (·.id) = List.range t.emittedIds := fun frame ih => by
    rw [frame.ids, frame.emittedIds]; exact ih
  induction h with
  | start => rfl
  | createTop _ ih => exact framed (create_frame _ none) ih
  | create up _ _ ih => exact framed (create_frame _ _) ih
  | add call key cancellable _ ih => exact framed (add_frame _ call key cancellable) ih
  | wait call key _ ih => exact framed (wait_frame _ call key) ih
  | waited call stop past _ ih => exact framed (waited_frame _ call stop past) ih
  | @followUp s result _ ih =>
    obtain ⟨_, _, _, _, rows, ids, _⟩ := followUp_frame replay s result
    rw [rows, ids]
    exact ih
  | @give s _ ih =>
    rw [(give_ids s).1, (give_ids s).2]
    exact ih
  | cancelled call _ ih => exact framed (cancelled_frame _ call) ih
  | ended call how _ ih => exact framed (ended_frame _ call how) ih
  | attach _ ih => exact ih
  | closeStuck ready _ ih => exact framed (closeStuck_frame _ ready) ih
  | endStuck ready _ ih => exact framed (endStuck_frame _ ready) ih
  | @cancelRest s _ ih =>
    exact framed (s := s) ⟨⟨rfl, rfl, rfl, rfl, rfl, rfl⟩, unwaitRows_ids s.emittedRows fun _ => true, rfl⟩ ih
  | closeRest _ ih => exact framed (closeEach_frame _ _) ih
  | @emitted s key _ ih =>
    have frame := (emitted_frame s key).2
    show (s.emitted key).emittedRows.map (·.id) = List.range (s.emitted key).emittedIds
    exact frame.ids.trans (ih.trans (congrArg List.range frame.emittedIds.symm))
  | @iterate s call key _ ih =>
    obtain ⟨_, ids, count⟩ := iterate_frame s call key
    rw [ids, count, List.range_succ, ih]
  | nextRow call id _ ih => exact framed (nextRow_frame _ call id) ih
  | closeRows id _ ih => exact framed (closeRows_frame _ id) ih
  | arrivals call oracle marks sources _ ih => exact framed (arrivals_frame _ call oracle marks sources) ih
  | addSource id source _ ih => exact framed (addSource_frame _ id source) ih
  | nextArrival env call id _ ih => exact framed (nextArrival_frame _ env call id) ih
  | closeArrivals id _ ih => exact framed (closeArrivals_frame _ id) ih
  | started key _ ih => exact framed (started_frame _ key) ih
  | asked key _ ih => exact framed (AskedOnly.frame (asked_only _ key)) ih
  | iterateAsks call key _ ih => exact framed (AsksOnly.frame (iterateAsks_only _ call key)) ih
  | nextAsk call id _ ih => exact framed (AsksOnly.frame (nextAsk_only _ call id)) ih
  | closeAsks id _ ih => exact framed (AsksOnly.frame (closeAsks_only _ id)) ih
  | answer key number _ ih => exact framed (AsksOnly.frame (answer_only _ key number)) ih
  | awaitOutcome call handle key known _ ih => exact framed (OutcomesOnly.frame (awaitOutcome_only _ call handle key known)) ih
  | decided handles known _ ih => exact framed (DecidedOnly.frame (decided_only _ handles known)) ih
  | deadline call time fresh _ ih => exact framed (DeadlineOnly.frame (deadline_only _ call time fresh)) ih
  | tick now _ ih => exact framed (DecidedOnly.frame (due_only _ _ _)) ih
  | dueRecorded _ ih => exact framed (DecidedOnly.frame (due_only _ _ _)) ih

/-- Each `EmittedRows` has an id below the id of the next, and no two have the same id. -/
theorem Reachable.ids_distinct {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) :
    (∀ rows ∈ s.emittedRows, rows.id < s.emittedIds) ∧ s.emittedRows.Pairwise fun a b => a.id ≠ b.id := by
  have numbered := h.ids_numbered
  refine ⟨fun rows mem => ?_, ?_⟩
  · have listed : rows.id ∈ s.emittedRows.map (·.id) := List.mem_map_of_mem mem
    rw [numbered, List.mem_range] at listed
    exact listed
  · have distinct : (s.emittedRows.map (·.id)).Nodup := by
      rw [numbered]
      exact List.nodup_range
    exact List.pairwise_map.mp distinct

end FlowDriverState

/-- info: 'Contraagent.FlowDriverState.Reachable.numbers_in_order' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.Reachable.numbers_in_order

/-- info: 'Contraagent.FlowDriverState.Reachable.ended_saw_all' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.Reachable.ended_saw_all

/-- info: 'Contraagent.FlowDriverState.Reachable.waiting_open' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.Reachable.waiting_open

/-- info: 'Contraagent.FlowDriverState.Reachable.stuck_reads_nothing' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.Reachable.stuck_reads_nothing

/-- info: 'Contraagent.FlowDriverState.Reachable.kept_not_done' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.Reachable.kept_not_done

/-- info: 'Contraagent.FlowDriverState.Reachable.give_done_rows_stay' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.Reachable.give_done_rows_stay

/-- info: 'Contraagent.FlowDriverState.give_result_after_rows' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.give_result_after_rows

/-- info: 'Contraagent.FlowDriverState.give_row_keeps_next' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.give_row_keeps_next

/-- info: 'Contraagent.FlowDriverState.Reachable.closeRows_cancels' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.Reachable.closeRows_cancels

/-- info: 'Contraagent.FlowDriverState.Reachable.ids_distinct' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.Reachable.ids_distinct

/-- info: 'Contraagent.FlowDriverState.nextRow_refused' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.nextRow_refused

end Contraagent
