import Contraagent.Dispatch.Flow.Results

/-!
# What the driver gives, counted

A `give` gives the flow code a row, a result, or nothing (the key it returns, or none). The
driver's record keeps what it gave: the key of each result given (`given`) and, of each key,
how many rows were given (`emittedGiven`, one entry for each key: `Reachable.rowKeys_once`).
`gives` adds these up, and a `give` raises it by one exactly when it gives something
(`give_gives`). No other function changes what it counts (`SameRows`, and `followUp`,
`emitted` and `iterate`, which leave the results given and the rows given as they were). So
the `gives` of a record the driver reaches is the number of `give` calls that gave the flow
code a row or a result since the driver began. A run bounds it by the tasks the graph made
and the caps of their rows (`Reachable.work_bounded` in `Pipeline/Pipeline/Work.lean`).
-/

namespace Contraagent

namespace FlowDriverState

/-- How many rows the driver gave the flow code, of all keys. -/
def rowsGivenAll (s : FlowDriverState) : Nat :=
  (s.emittedGiven.map (·.2)).sum

/-- How many rows and results the driver gave the flow code. -/
def gives (s : FlowDriverState) : Nat :=
  s.given.length + s.rowsGivenAll

/-- A key that no entry has has no value. -/
theorem lookup_absent {α : Type} [BEq α] [LawfulBEq α] (key : α) :
    ∀ (entries : List (α × Nat)), key ∉ entries.map (·.1) → entries.lookup key = none := by
  intro entries
  induction entries with
  | nil => intro _; rfl
  | cons entry rest ih =>
    intro absent
    obtain ⟨first, v⟩ := entry
    rw [List.map_cons, List.mem_cons, not_or] at absent
    have miss : (key == first) = false := by simpa using absent.1
    simp only [List.lookup, miss]
    exact ih absent.2

/-- The sum of the values of a list of entries, one for each key, once the entry of `key` is
set to `value`. -/
theorem sum_set {α : Type} [BEq α] [LawfulBEq α] (entries : List (α × Nat)) (key : α) (value : Nat)
    (once : (entries.map (·.1)).Nodup) :
    (((key, value) :: entries.filter (·.1 != key)).map (·.2)).sum + (entries.lookup key).getD 0
      = (entries.map (·.2)).sum + value := by
  induction entries with
  | nil => simp
  | cons entry rest ih =>
    obtain ⟨first, v⟩ := entry
    rw [List.map_cons, List.nodup_cons] at once
    have later := ih once.2
    by_cases same : first = key
    · subst same
      have kept : rest.filter (·.1 != first) = rest := by
        rw [List.filter_eq_self]
        intro other mem
        have differ : other.1 ≠ first := fun eq => once.1 (by
          show first ∈ rest.map (·.1)
          rw [← eq]
          exact List.mem_map_of_mem mem)
        simpa using differ
      have missing := lookup_absent first rest once.1
      simp only [List.map_cons, List.sum_cons, List.filter_cons, bne_self_eq_false, Bool.false_eq_true,
        ↓reduceIte, kept, List.lookup, beq_self_eq_true, Option.getD_some]
      omega
    · have keep : (first != key) = true := by simpa using same
      have miss : (key == first) = false := by simpa using fun eq : key = first => same eq.symm
      simp only [List.map_cons, List.sum_cons, List.filter_cons, keep, ↓reduceIte, List.lookup, miss] at later ⊢
      omega

/-- Of each key, the driver keeps one count of the rows given. -/
theorem Reachable.rowKeys_once {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) :
    (s.emittedGiven.map (·.1)).Nodup := by
  have set : ∀ (entries : List (Key × Nat)) (key : Key) (value : Nat), (entries.map (·.1)).Nodup →
      (((key, value) :: entries.filter (·.1 != key)).map (·.1)).Nodup := by
    intro entries key value once
    rw [List.map_cons, List.nodup_cons]
    refine ⟨fun mem => ?_, ?_⟩
    · obtain ⟨entry, held, its⟩ := List.mem_map.mp mem
      have := (List.mem_filter.mp held).2
      simp [its] at this
    · exact (once.sublist (List.Sublist.map _ List.filter_sublist))
  have same : ∀ {s t : FlowDriverState}, (s.emittedGiven.map (·.1)).Nodup → SameRows s t →
      (t.emittedGiven.map (·.1)).Nodup := fun ih frame => by rw [frame.emittedGiven]; exact ih
  induction h with
  | start => exact List.nodup_nil
  | createTop _ ih => exact same ih (create_frame _ none).toSameRows
  | create up _ _ ih => exact same ih (create_frame _ _).toSameRows
  | add call key cancellable _ ih => exact same ih (add_frame _ call key cancellable).toSameRows
  | wait call key _ ih => exact same ih (wait_frame _ call key).toSameRows
  | waited call stop past _ ih => exact same ih (waited_frame _ call stop past).toSameRows
  | @followUp s result _ ih => rw [(followUp_frame replay s result).2.2.1]; exact ih
  | @give s _ ih =>
    rcases give_cases s with ⟨key, rest, _, eq⟩ | ⟨_, _, eq⟩ | ⟨result, _, _, _, _, eq⟩ | ⟨result, _, _, _, eq⟩ <;> rw [eq]
    · exact set _ _ _ ih
    · exact ih
    · exact set _ _ _ ih
    · show ((s.takeNext.got result).emittedGiven.map (·.1)).Nodup
      rw [(got_frame _ result).2.2.1, (takeNext_frame s).2.2.1]
      exact ih
  | cancelled call _ ih => exact same ih (cancelled_frame _ call).toSameRows
  | ended call how _ ih => exact same ih (ended_frame _ call how).toSameRows
  | attach _ ih => exact ih
  | closeStuck ready _ ih => exact same ih (closeStuck_frame _ ready).toSameRows
  | endStuck ready _ ih => exact same ih (endStuck_frame _ ready).toSameRows
  | cancelRest _ ih => exact ih
  | closeRest _ ih => exact same ih (closeEach_frame _ _).toSameRows
  | @emitted s key _ ih => rw [(emitted_frame s key).2.emittedGiven]; exact ih
  | @iterate s call key _ ih => exact same ih (iterate_frame s call key).1
  | nextRow call id _ ih => exact same ih (nextRow_frame _ call id).toSameRows
  | closeRows id _ ih => exact same ih (closeRows_frame _ id).toSameRows
  | arrivals call oracle marks sources _ ih => exact same ih (arrivals_frame _ call oracle marks sources).toSameRows
  | addSource id source _ ih => exact same ih (addSource_frame _ id source).toSameRows
  | nextArrival env call id _ ih => exact same ih (nextArrival_frame _ env call id).toSameRows
  | closeArrivals id _ ih => exact same ih (closeArrivals_frame _ id).toSameRows
  | started key _ ih => exact same ih (started_frame _ key).toSameRows
  | asked key _ ih => exact same ih (AskedOnly.frame (asked_only _ key)).toSameRows
  | iterateAsks call key _ ih => exact same ih (AsksOnly.frame (iterateAsks_only _ call key)).toSameRows
  | nextAsk call id _ ih => exact same ih (AsksOnly.frame (nextAsk_only _ call id)).toSameRows
  | closeAsks id _ ih => exact same ih (AsksOnly.frame (closeAsks_only _ id)).toSameRows
  | answer key number _ ih => exact same ih (AsksOnly.frame (answer_only _ key number)).toSameRows
  | awaitOutcome call handle key known _ ih => exact same ih (OutcomesOnly.frame (awaitOutcome_only _ call handle key known)).toSameRows
  | decided handles known _ ih => exact same ih (DecidedOnly.frame (decided_only _ handles known)).toSameRows
  | deadline call time fresh _ ih => exact same ih (DeadlineOnly.frame (deadline_only _ call time fresh)).toSameRows
  | tick now _ ih => exact same ih (DecidedOnly.frame (due_only _ _ _)).toSameRows
  | dueRecorded _ ih => exact same ih (DecidedOnly.frame (due_only _ _ _)).toSameRows

/-- Giving a row of `key` counts one more row given. -/
theorem giveRow_gives (s : FlowDriverState) (key : Key) (once : (s.emittedGiven.map (·.1)).Nodup) :
    (s.giveRow key).gives = s.gives + 1 := by
  have summed := sum_set s.emittedGiven key (s.rowsGiven key + 1) once
  have counted : s.rowsGiven key = (s.emittedGiven.lookup key).getD 0 := rfl
  unfold gives rowsGivenAll
  show s.given.length + (((key, s.rowsGiven key + 1) :: s.emittedGiven.filter (·.1 != key)).map (·.2)).sum
    = s.given.length + (s.emittedGiven.map (·.2)).sum + 1
  omega

/-- A `give` counts one more row or result given exactly when it gives the flow code
something. -/
theorem give_gives (s : FlowDriverState) (once : (s.emittedGiven.map (·.1)).Nodup) :
    s.give.1.gives = s.gives + (if s.give.2.isSome then 1 else 0) := by
  rcases give_cases s with ⟨key, rest, _, eq⟩ | ⟨_, _, eq⟩ | ⟨result, _, _, _, _, eq⟩ | ⟨result, _, _, _, eq⟩ <;> rw [eq]
  · exact giveRow_gives { s with emittedKept := rest } key once
  · simp
  · simpa using giveRow_gives s result.key once
  · show (s.takeNext.got result).gives = s.gives + 1
    unfold gives rowsGivenAll
    rw [(got_cases s.takeNext result).1, (got_frame _ result).2.2.1, (takeNext_frame s).2.1,
      (takeNext_frame s).2.2.1, List.length_cons]
    omega

/-- A record that gave what `s` gave counts the same. -/
theorem SameRows.gives {s t : FlowDriverState} (same : SameRows s t) : t.gives = s.gives := by
  unfold FlowDriverState.gives rowsGivenAll
  rw [same.given, same.emittedGiven]

end FlowDriverState

/-- info: 'Contraagent.FlowDriverState.give_gives' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.give_gives

end Contraagent
