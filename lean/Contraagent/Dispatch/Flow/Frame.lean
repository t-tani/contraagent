import Contraagent.Dispatch.Flow.Keys
import Contraagent.Dispatch.Flow.Order

/-!
# What each call leaves as it was

What each function of the driver leaves as it was of the results and the rows: the results
given and kept, the keys of the results given, the counts of rows given, the rows kept, and
the ids of the `EmittedRows` (`Frame`). Every function leaves them as they were but
`followUp`, `give`, `emitted` and `iterate`; `iterate` changes only the ids
(`iterate_frame`), and the others say what they change (`followUp_frame`, `emitted_frame`,
`takeNext_cases`, `got_cases`, `giveRow_frame`, `give_ids`). The theorems about the
driver's results and rows go through these.
-/

namespace Contraagent

namespace FlowDriverState

/-! ## What a call leaves as it was -/

/-- `t` gives and keeps the results and the rows that `s` does: the same results given and
kept, the same keys of the results given, the same counts of rows given and the same rows
kept. -/
structure SameRows (s t : FlowDriverState) : Prop where
  done : t.done = s.done
  given : t.given = s.given
  results : t.results = s.results
  replayed : t.replayed = s.replayed
  emittedGiven : t.emittedGiven = s.emittedGiven
  emittedKept : t.emittedKept = s.emittedKept

/-- `t` gives and keeps the results and the rows that `s` does (`SameRows`), and its
`EmittedRows` have the ids of those of `s`, in the same order, with the same id next. -/
structure Frame (s t : FlowDriverState) : Prop extends SameRows s t where
  ids : t.emittedRows.map (·.id) = s.emittedRows.map (·.id)
  emittedIds : t.emittedIds = s.emittedIds

theorem SameRows.rowsGiven {s t : FlowDriverState} (same : SameRows s t) (key : Key) :
    t.rowsGiven key = s.rowsGiven key := by
  simp [FlowDriverState.rowsGiven, same.emittedGiven]

theorem SameRows.isDone {s t : FlowDriverState} (same : SameRows s t) (key : Key) : t.isDone key = s.isDone key := by
  simp [FlowDriverState.isDone, same.done]

theorem Frame.refl (s : FlowDriverState) : Frame s s :=
  ⟨⟨rfl, rfl, rfl, rfl, rfl, rfl⟩, rfl, rfl⟩

theorem Frame.trans {s t u : FlowDriverState} (first : Frame s t) (second : Frame t u) : Frame s u :=
  ⟨⟨second.done.trans first.done, second.given.trans first.given, second.results.trans first.results,
      second.replayed.trans first.replayed, second.emittedGiven.trans first.emittedGiven,
      second.emittedKept.trans first.emittedKept⟩,
    second.ids.trans first.ids, second.emittedIds.trans first.emittedIds⟩

/-- A call about the questions leaves the results and the rows as they were. -/
theorem AsksOnly.frame {s t : FlowDriverState} (only : AsksOnly s t) : Frame s t := by
  rw [only]; exact { Frame.refl s with }

theorem OutcomesOnly.frame {s t : FlowDriverState} (only : OutcomesOnly s t) : Frame s t := by
  rw [only]; exact { Frame.refl s with }

theorem DecidedOnly.frame {s t : FlowDriverState} (only : DecidedOnly s t) : Frame s t := by
  rw [only]; exact { Frame.refl s with }

theorem AskedOnly.frame {s t : FlowDriverState} (only : AskedOnly s t) : Frame s t := by
  rw [only]; exact { Frame.refl s with }

theorem DeadlineOnly.frame {s t : FlowDriverState} (only : DeadlineOnly s t) : Frame s t := by
  rw [only.1]; exact { Frame.refl s with }

/-- Rows changed in what is not their id keep their ids, in their order. -/
theorem ids_map (rows : List EmittedRows) (change : EmittedRows → EmittedRows) (keeps : ∀ r, (change r).id = r.id) :
    (rows.map change).map (·.id) = rows.map (·.id) := by
  rw [List.map_map]
  exact List.map_congr_left fun r _ => keeps r

theorem unwaitRows_ids (rows : List EmittedRows) (affected : FlowCallPath → Bool) :
    (unwaitRows rows affected).map (·.id) = rows.map (·.id) :=
  ids_map rows _ fun r => by (try dsimp only); split <;> rfl

theorem closeRowsOf_ids (rows : List EmittedRows) (call : FlowCallPath) :
    (closeRowsOf rows call).map (·.id) = rows.map (·.id) :=
  ids_map rows _ fun r => by (try dsimp only); split <;> rfl

theorem next_id (rows : EmittedRows) (count : Nat) (over : Bool) : (rows.next count over).1.id = rows.id := by
  unfold EmittedRows.next
  split
  · rfl
  · split
    · rfl
    · split <;> rfl

theorem enqueue_frame (s : FlowDriverState) (key : Key) : Frame s (s.enqueue key) := by
  rcases enqueue_cases s key with ⟨eq, _⟩ | ⟨_, _, _, eq⟩ | ⟨_, _, _, eq⟩ <;> rw [eq]
  · exact Frame.refl s
  · exact ⟨⟨rfl, rfl, rfl, rfl, rfl, rfl⟩, rfl, rfl⟩
  · exact ⟨⟨rfl, rfl, rfl, rfl, rfl, rfl⟩, rfl, rfl⟩

theorem create_frame (s : FlowDriverState) (parent : Option FlowCallPath) : Frame s (s.create parent).1 := by
  cases parent <;> exact ⟨⟨rfl, rfl, rfl, rfl, rfl, rfl⟩, rfl, rfl⟩

theorem ownWaited_frame (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) :
    Frame s (s.ownWaited call key) := by
  unfold FlowDriverState.ownWaited
  cases call with
  | none => exact Frame.refl s
  | some path => dsimp only; split <;> exact ⟨⟨rfl, rfl, rfl, rfl, rfl, rfl⟩, rfl, rfl⟩

theorem add_frame (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) (cancellable : Bool) :
    Frame s (s.add call key cancellable) := by
  have created : Frame s (s.created call key cancellable) := by
    unfold FlowDriverState.created
    cases call with
    | none => exact Frame.refl s
    | some path => dsimp only; split <;> exact ⟨⟨rfl, rfl, rfl, rfl, rfl, rfl⟩, rfl, rfl⟩
  exact created.trans (enqueue_frame _ key)

theorem wait_frame (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) : Frame s (s.wait call key).1 := by
  unfold FlowDriverState.wait
  have owned := ownWaited_frame s call key
  split
  · exact owned
  · have waits : Frame (s.ownWaited call key) ((s.ownWaited call key).waiting call key) := by
      unfold FlowDriverState.waiting
      cases call <;> exact ⟨⟨rfl, rfl, rfl, rfl, rfl, rfl⟩, rfl, rfl⟩
    exact owned.trans (waits.trans (enqueue_frame _ key))

theorem waited_frame (s : FlowDriverState) (call : Option FlowCallPath) (stop : Stop) (past : Bool) :
    Frame s (s.waited call stop past).1 := by
  unfold FlowDriverState.waited
  cases call with
  | none => exact Frame.refl s
  | some path => dsimp only; split <;> exact ⟨⟨rfl, rfl, rfl, rfl, rfl, rfl⟩, rfl, rfl⟩

theorem cancelled_frame (s : FlowDriverState) (call : FlowCallPath) : Frame s (s.cancelled call) :=
  ⟨⟨rfl, rfl, rfl, rfl, rfl, rfl⟩, unwaitRows_ids s.emittedRows (· == call), rfl⟩

theorem attach_frame (s : FlowDriverState) : Frame s s.attach :=
  ⟨⟨rfl, rfl, rfl, rfl, rfl, rfl⟩, rfl, rfl⟩

theorem started_frame (s : FlowDriverState) (key : Key) : Frame s (s.started key) :=
  ⟨⟨rfl, rfl, rfl, rfl, rfl, rfl⟩, rfl, rfl⟩

theorem cancelUnwaited_frame (s : FlowDriverState) (key : Key) : Frame s (s.cancelUnwaited key) := by
  rcases cancelUnwaited_cases s key with eq | ⟨_, _, _, eq⟩ | ⟨_, _, _, eq⟩ <;> rw [eq]
  · exact Frame.refl s
  · exact ⟨⟨rfl, rfl, rfl, rfl, rfl, rfl⟩, rfl, rfl⟩
  · exact ⟨⟨rfl, rfl, rfl, rfl, rfl, rfl⟩, rfl, rfl⟩

theorem cancelEach_frame (s : FlowDriverState) (keys : List Key) :
    Frame s (keys.foldl FlowDriverState.cancelUnwaited s) := by
  induction keys generalizing s with
  | nil => exact Frame.refl s
  | cons key rest ih => exact (cancelUnwaited_frame s key).trans (ih _)

theorem endCall_frame (s : FlowDriverState) (call : FlowCallPath) (state : FlowCallState) :
    Frame s (s.endCall call state) := by
  unfold FlowDriverState.endCall
  split
  · exact Frame.refl s
  · rename_i found _
    by_cases over : (found.state != FlowCallState.running) = true
    · simp only [over, ↓reduceIte]; exact Frame.refl s
    · simp only [over, Bool.false_eq_true, ↓reduceIte]
      have base : Frame s { (s.setCall call fun c => { c with state := state }) with
          running := s.running - 1, emittedRows := closeRowsOf s.emittedRows call,
          arrivalsMade := closeArrivalsOf s.arrivalsMade call, asksMade := closeAsksOf s.asksMade call } :=
        ⟨⟨rfl, rfl, rfl, rfl, rfl, rfl⟩, closeRowsOf_ids _ _, rfl⟩
      by_cases closed : (state == FlowCallState.closed) = true
      · simp only [closed, ↓reduceIte]; exact base.trans (cancelEach_frame _ _)
      · simp only [closed, Bool.false_eq_true, ↓reduceIte]; exact base

theorem ended_frame (s : FlowDriverState) (call : FlowCallPath) (how : TaskEnd) : Frame s (s.ended call how).1 := by
  unfold FlowDriverState.ended
  split
  · exact Frame.refl s
  · split
    · exact Frame.refl s
    · exact endCall_frame _ _ _

theorem closeStuck_frame (s : FlowDriverState) (ready : Bool) : Frame s (s.closeStuck ready).1 := by
  unfold FlowDriverState.closeStuck
  split
  · exact Frame.refl s
  · exact ⟨⟨rfl, rfl, rfl, rfl, rfl, rfl⟩, unwaitRows_ids _ _, rfl⟩

theorem closeEach_frame (s : FlowDriverState) (paths : List FlowCallPath) :
    Frame s (paths.foldl (fun s path => s.endCall path .closed) s) := by
  induction paths generalizing s with
  | nil => exact Frame.refl s
  | cons path rest ih => exact (endCall_frame s path .closed).trans (ih _)

theorem endStuck_frame (s : FlowDriverState) (ready : Bool) : Frame s (s.endStuck ready) := by
  have cleared : Frame s { s with stuck := [] } := ⟨⟨rfl, rfl, rfl, rfl, rfl, rfl⟩, rfl, rfl⟩
  unfold FlowDriverState.endStuck
  split
  · exact cleared
  · exact cleared.trans (closeEach_frame _ _)

theorem nextRow_frame (s : FlowDriverState) (call : FlowCallPath) (id : Nat) : Frame s (s.nextRow call id).1 := by
  rcases nextRow_cases s call id with eq | eq <;> rw [eq]
  · exact Frame.refl s
  · exact ⟨⟨rfl, rfl, rfl, rfl, rfl, rfl⟩, ids_map _ _ fun r => by (try dsimp only); split <;> simp [next_id], rfl⟩

theorem closeRows_frame (s : FlowDriverState) (id : Nat) : Frame s (s.closeRows id) := by
  have closed : Frame s (s.closedRows id) :=
    ⟨⟨rfl, rfl, rfl, rfl, rfl, rfl⟩, ids_map _ _ fun r => by (try dsimp only); split <;> rfl, rfl⟩
  rcases closeRows_cases s id with eq | ⟨_, _, _, _, eq⟩ | ⟨rows, _, _, _, _, _, eq⟩ <;> rw [eq]
  · exact Frame.refl s
  · exact closed
  · refine closed.trans ?_
    rcases cancelTask_cases (s.closedRows id) rows.key with ⟨_, eq⟩ | ⟨_, eq⟩ <;> rw [eq]
      <;> exact ⟨⟨rfl, rfl, rfl, rfl, rfl, rfl⟩, rfl, rfl⟩



theorem Advanced.frame {s t : FlowDriverState} (step : Advanced s t) : Frame s t := by
  obtain ⟨_, _, f, each, rfl⟩ := step
  refine ⟨⟨rfl, rfl, rfl, rfl, rfl, rfl⟩, ids_map _ _ fun rows => ?_, rfl⟩
  rcases each rows with same | next
  · rw [same]
  · rw [next, next_id]

theorem nextArrival_frame (s : FlowDriverState) (env : ArrivalsEnv) (call : FlowCallPath) (id : Nat) :
    Frame s (s.nextArrival env call id).1 :=
  (nextArrival_advanced s env call id).frame

theorem setArrivals_frame (s : FlowDriverState) (id : Nat) (change : Arrivals → Arrivals) :
    Frame s (s.setArrivals id change) :=
  ⟨⟨rfl, rfl, rfl, rfl, rfl, rfl⟩, rfl, rfl⟩

theorem addSource_frame (s : FlowDriverState) (id : Nat) (source : ArrivalSource) :
    Frame s (s.addSource id source) := by
  rcases addSource_cases s id source with eq | ⟨a, key, _, _, _, _, ⟨_, eq⟩ | ⟨_, eq⟩⟩ <;> rw [eq]
  · exact Frame.refl s
  · exact (setArrivals_frame _ _ _).trans ((ownWaited_frame _ _ _).trans (enqueue_frame _ _))
  · exact setArrivals_frame _ _ _

theorem addEach_frame (s : FlowDriverState) (id : Nat) (sources : List ArrivalSource) :
    Frame s (sources.foldl (fun t source => t.addSource id source) s) := by
  induction sources generalizing s with
  | nil => exact Frame.refl s
  | cons source rest ih => exact (addSource_frame s id source).trans (ih _)

theorem arrivals_frame (s : FlowDriverState) (call : FlowCallPath) (oracle : List ArrivalItem) (marks : List (Option ArrivalMark))
    (sources : List ArrivalSource) : Frame s (s.arrivals call oracle marks sources).1 := by
  rcases arrivals_cases s call oracle marks sources with ⟨eq, _⟩ | ⟨found, _, eq⟩ <;> rw [eq]
  · exact Frame.refl s
  · exact Frame.trans (t := s.openArrivals call oracle marks found.arrivals) ⟨⟨rfl, rfl, rfl, rfl, rfl, rfl⟩, rfl, rfl⟩
      (addEach_frame _ _ _)

theorem letGo_frame (s : FlowDriverState) (key : Key) : Frame s (s.letGo key) := by
  rcases letGo_cases s key with eq | ⟨_, _, eq⟩ <;> rw [eq]
  · exact Frame.refl s
  · rcases cancelTask_cases s key with ⟨_, eq⟩ | ⟨_, eq⟩ <;> rw [eq] <;> exact ⟨⟨rfl, rfl, rfl, rfl, rfl, rfl⟩, rfl, rfl⟩

theorem letEach_frame (s : FlowDriverState) (keys : List Key) : Frame s (keys.foldl FlowDriverState.letGo s) := by
  induction keys generalizing s with
  | nil => exact Frame.refl s
  | cons key rest ih => exact (letGo_frame s key).trans (ih _)

theorem closedArrivals_frame (s : FlowDriverState) (a : Arrivals) : Frame s (s.closedArrivals a) :=
  ⟨⟨rfl, rfl, rfl, rfl, rfl, rfl⟩, ids_map _ _ fun r => by (try dsimp only); split <;> rfl, rfl⟩

theorem closeArrivals_frame (s : FlowDriverState) (id : Nat) : Frame s (s.closeArrivals id) := by
  rcases closeArrivals_cases s id with eq | ⟨a, _, _, eq⟩ <;> rw [eq]
  · exact Frame.refl s
  · exact (closedArrivals_frame s a).trans (letEach_frame _ _)
/-- `iterate` gives and keeps the results and the rows as they were, and adds an
`EmittedRows` of the next id. -/
theorem iterate_frame (s : FlowDriverState) (call : FlowCallPath) (key : Key) :
    SameRows s (s.iterate call key).1
      ∧ (s.iterate call key).1.emittedRows.map (·.id) = s.emittedRows.map (·.id) ++ [s.emittedIds]
      ∧ (s.iterate call key).1.emittedIds = s.emittedIds + 1 := by
  have owned := ownWaited_frame s (some call) key
  have queued := enqueue_frame
    { s.ownWaited (some call) key with
      emittedRows := (s.ownWaited (some call) key).emittedRows
        ++ [{ id := (s.ownWaited (some call) key).emittedIds, key := key, call := call }],
      emittedIds := (s.ownWaited (some call) key).emittedIds + 1 } key
  refine ⟨⟨queued.done.trans owned.done, queued.given.trans owned.given, queued.results.trans owned.results,
    queued.replayed.trans owned.replayed, queued.emittedGiven.trans owned.emittedGiven,
    queued.emittedKept.trans owned.emittedKept⟩, ?_, ?_⟩
  · show (FlowDriverState.enqueue _ key).emittedRows.map (·.id) = _
    rw [queued.ids]
    simp only [List.map_append, List.map_cons, List.map_nil]
    rw [owned.ids, owned.emittedIds]
  · show (FlowDriverState.enqueue _ key).emittedIds = _
    rw [queued.emittedIds]
    show (s.ownWaited (some call) key).emittedIds + 1 = s.emittedIds + 1
    rw [owned.emittedIds]

/-- `followUp` keeps the result: it gives and keeps the rows as they were, and keeps the
results given and the ids. -/
theorem followUp_frame (replay : List (Key × Nat)) (s : FlowDriverState) (result : FlowResult) :
    (followUp replay s result).done = s.done ∧ (followUp replay s result).given = s.given
      ∧ (followUp replay s result).emittedGiven = s.emittedGiven
      ∧ (followUp replay s result).emittedKept = s.emittedKept
      ∧ (followUp replay s result).emittedRows = s.emittedRows
      ∧ (followUp replay s result).emittedIds = s.emittedIds
      ∧ ((followUp replay s result).replayed = s.replayed ∧ (followUp replay s result).results = s.results ++ [result]
        ∨ (followUp replay s result).results = s.results
          ∧ ∃ place, (followUp replay s result).replayed = s.replayed ++ [(place, s.arrived, result)]) := by
  unfold FlowDriverState.followUp
  split
  · rename_i place _
    exact ⟨rfl, rfl, rfl, rfl, rfl, rfl, Or.inr ⟨rfl, place, rfl⟩⟩
  · exact ⟨rfl, rfl, rfl, rfl, rfl, rfl, Or.inl ⟨rfl, rfl⟩⟩

/-- `emitted` keeps the row, or nothing, and leaves the rest of the frame as it was. -/
theorem emitted_frame (s : FlowDriverState) (key : Key) :
    ((s.emitted key).emittedKept = s.emittedKept ∨ (s.emitted key).emittedKept = s.emittedKept ++ [key])
      ∧ Frame s { s.emitted key with emittedKept := s.emittedKept } := by
  unfold FlowDriverState.emitted
  split
  · exact ⟨Or.inl rfl, ⟨⟨rfl, rfl, rfl, rfl, rfl, rfl⟩, rfl, rfl⟩⟩
  · exact ⟨Or.inr rfl, ⟨⟨rfl, rfl, rfl, rfl, rfl, rfl⟩, rfl, rfl⟩⟩

/-! ## What `give` takes -/

/-- What `takeNext` takes, when the next result is `result`: the first result that came, when
no result of a skipped task is kept, and else the entry of the kept results of skipped tasks
that `next` chose. -/
theorem takeNext_cases (s : FlowDriverState) {result : FlowResult} (next : s.next = some result) :
    (∃ rest, s.results = result :: rest ∧ s.takeNext = { s with results := rest })
      ∨ (∃ entry ∈ s.replayed, entry.2.2 = result ∧ s.takeNext = { s with replayed := s.replayed.erase entry }) := by
  unfold FlowDriverState.next at next
  unfold FlowDriverState.takeNext
  split
  · rename_i first rest replayed
    rw [replayed] at next
    simp only [Option.some.injEq] at next
    refine Or.inr ⟨rest.foldl earlier first, ?_, next, rfl⟩
    rw [replayed]
    exact (foldl_earlier first rest).1
  · rename_i replayed
    rw [replayed] at next
    simp only [] at next
    cases results : s.results with
    | nil => rw [results] at next; cases next
    | cons first rest =>
      rw [results] at next
      simp only [List.head?_cons, Option.some.injEq] at next
      subst next
      exact Or.inl ⟨rest, rfl, rfl⟩

/-- `takeNext` leaves the rest of the frame as it was. -/
theorem takeNext_frame (s : FlowDriverState) :
    s.takeNext.done = s.done ∧ s.takeNext.given = s.given ∧ s.takeNext.emittedGiven = s.emittedGiven
      ∧ s.takeNext.emittedKept = s.emittedKept ∧ s.takeNext.emittedRows = s.emittedRows
      ∧ s.takeNext.emittedIds = s.emittedIds := by
  unfold FlowDriverState.takeNext
  split <;> exact ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩

/-- `got` leaves the results kept, the counts of rows given, the rows kept and the ids as they
were. -/
theorem got_frame (s : FlowDriverState) (result : FlowResult) :
    (s.got result).results = s.results ∧ (s.got result).replayed = s.replayed
      ∧ (s.got result).emittedGiven = s.emittedGiven ∧ (s.got result).emittedKept = s.emittedKept
      ∧ (s.got result).emittedRows.map (·.id) = s.emittedRows.map (·.id)
      ∧ (s.got result).emittedIds = s.emittedIds := by
  unfold FlowDriverState.got
  split
  · exact ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩
  · exact ⟨rfl, rfl, rfl, rfl, ids_map _ _ fun r => by (try dsimp only); split <;> rfl, rfl⟩

/-- What `got` gives and keeps: a refused duplicate's result leaves the results given as they
were, and any other makes its key done. -/
theorem got_cases (s : FlowDriverState) (result : FlowResult) :
    (s.got result).given = result.key :: s.given
      ∧ ((result.stop = Stop.duplicateKey ∧ (s.got result).done = s.done)
        ∨ (result.stop ≠ Stop.duplicateKey ∧ (s.got result).done = s.done.filter (·.key != result.key) ++ [result])) := by
  unfold FlowDriverState.got
  by_cases duplicate : (result.stop == Stop.duplicateKey) = true
  · rw [ite_eq_left duplicate]
    exact ⟨rfl, Or.inl ⟨by simpa using duplicate, rfl⟩⟩
  · rw [ite_eq_right duplicate]
    exact ⟨rfl, Or.inr ⟨by simpa using duplicate, rfl⟩⟩

theorem giveRow_frame (s : FlowDriverState) (key : Key) :
    (s.giveRow key).done = s.done ∧ (s.giveRow key).given = s.given ∧ (s.giveRow key).results = s.results
      ∧ (s.giveRow key).replayed = s.replayed ∧ (s.giveRow key).emittedKept = s.emittedKept
      ∧ (s.giveRow key).emittedRows.map (·.id) = s.emittedRows.map (·.id)
      ∧ (s.giveRow key).emittedIds = s.emittedIds :=
  ⟨rfl, rfl, rfl, rfl, rfl, ids_map _ _ fun r => by (try dsimp only); split <;> rfl, rfl⟩

/-- `give` leaves the ids of the `EmittedRows` as they were. -/
theorem give_ids (s : FlowDriverState) :
    s.give.1.emittedRows.map (·.id) = s.emittedRows.map (·.id) ∧ s.give.1.emittedIds = s.emittedIds := by
  rcases give_cases s with ⟨key, rest, _, eq⟩ | ⟨_, _, eq⟩ | ⟨result, _, _, _, _, eq⟩ | ⟨result, _, _, _, eq⟩
    <;> rw [eq]
  · exact ⟨(giveRow_frame { s with emittedKept := rest } key).2.2.2.2.2.1,
      (giveRow_frame { s with emittedKept := rest } key).2.2.2.2.2.2⟩
  · exact ⟨rfl, rfl⟩
  · exact ⟨(giveRow_frame s result.key).2.2.2.2.2.1, (giveRow_frame s result.key).2.2.2.2.2.2⟩
  · have taken := takeNext_frame s
    have got := got_frame s.takeNext result
    refine ⟨?_, ?_⟩
    · show (s.takeNext.got result).emittedRows.map (·.id) = _
      rw [got.2.2.2.2.1, taken.2.2.2.2.1]
    · show (s.takeNext.got result).emittedIds = _
      rw [got.2.2.2.2.2, taken.2.2.2.2.2]

end FlowDriverState

/-- info: 'Contraagent.FlowDriverState.give_ids' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.give_ids

end Contraagent
