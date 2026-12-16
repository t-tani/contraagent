import Contraagent.Dispatch.Flow.Arrivals

/-!
# The places of the rows the driver records

An `Arrivals` that follows its record writes nothing; once it stops following it, the driver
records each item it gives, at its place (`arrivalRows`). So the rows the driver recorded of one
`Arrivals`, the first first (`recordedOf`), are the items it gave from the place where it left its
record, one at each place, in order, and before that place it gave the record's first items
(`RowsLaid`, `Reachable.rowsLaid`). A row the driver records is at a place past every row it
recorded of the same `Arrivals` before (`RowsLaid.newest`), and what a reader reads of the record it
was given and of the first of its rows is what it gave up to the place of the next one
(`RowsLaid.recordAfter_take`).
-/

namespace Contraagent

namespace FlowDriverState

/-- The rows the driver recorded of the `Arrivals` `a`, the first first. -/
def recordedOf (s : FlowDriverState) (a : Arrivals) : List ArrivalRow :=
  s.arrivalRows.reverse.filter fun row => row.call == a.call.id && row.arrivals == a.number

/-- The rows the driver recorded of each `Arrivals` are the items it gave from the place where it
left its record (`start`), one at each place, in order; and it gave the record's first items before
that place. -/
def RowsLaid (s : FlowDriverState) : Prop :=
  ∀ a ∈ s.arrivalsMade, ∃ start, start + (s.recordedOf a).length = a.taken.length
    ∧ a.taken.take start <+: a.oracle
    ∧ ∀ i row, (s.recordedOf a)[i]? = some row → row.place = start + i ∧ a.taken[start + i]? = some row.item

theorem recordedOf_same {s t : FlowDriverState} (rows : t.arrivalRows = s.arrivalRows) {a b : Arrivals}
    (call : a.call = b.call) (number : a.number = b.number) : t.recordedOf b = s.recordedOf a := by
  unfold recordedOf
  rw [rows, call, number]

/-- An `Arrivals` of which the driver recorded no row has no row recorded. -/
theorem recordedOf_unwritten {s : FlowDriverState} {a : Arrivals} (unwritten : s.wrote a = false) :
    s.recordedOf a = [] := by
  unfold recordedOf
  refine List.filter_eq_nil_iff.mpr fun row mem its => ?_
  have some : s.wrote a = true := List.any_eq_true.mpr ⟨row, List.mem_reverse.mp mem, by simpa using its⟩
  rw [unwritten] at some
  cases some

/-- A call that keeps the rows recorded, and of each `Arrivals` its flow call, its number, what it
gave and its record, keeps them laid. -/
theorem RowsLaid.of {s t : FlowDriverState} (h : RowsLaid s) (rows : t.arrivalRows = s.arrivalRows)
    (each : ∀ b ∈ t.arrivalsMade, ∃ a ∈ s.arrivalsMade,
      a.call = b.call ∧ a.number = b.number ∧ a.taken = b.taken ∧ a.oracle = b.oracle) :
    RowsLaid t := by
  intro b mem
  obtain ⟨a, held, call, number, taken, oracle⟩ := each b mem
  rw [recordedOf_same rows call number, ← taken, ← oracle]
  exact h a held

theorem RowsLaid.keeps {s t : FlowDriverState} (h : RowsLaid s) (keeps : Keeps s t) : RowsLaid t :=
  h.of keeps.records fun b mem => by
    obtain ⟨a, held, same⟩ := core_mem keeps.cores mem
    obtain ⟨_, call, number, _, taken, oracle, _, _⟩ := core_eq same
    exact ⟨a, held, call, number, taken, oracle⟩

theorem RowsLaid.mapped {s t : FlowDriverState} (h : RowsLaid s) (g : Arrivals → Arrivals)
    (keeps : ∀ b, (g b).call = b.call ∧ (g b).number = b.number ∧ (g b).taken = b.taken ∧ (g b).oracle = b.oracle)
    (madeIs : t.arrivalsMade = s.arrivalsMade.map g) (rows : t.arrivalRows = s.arrivalRows) : RowsLaid t :=
  h.of rows fun b mem => by
    rw [madeIs] at mem
    obtain ⟨a, held, rfl⟩ := List.mem_map.mp mem
    obtain ⟨call, number, taken, oracle⟩ := keeps a
    exact ⟨a, held, call.symm, number.symm, taken.symm, oracle.symm⟩

theorem RowsLaid.setArrivals {s : FlowDriverState} (h : RowsLaid s) (id : Nat) (change : Arrivals → Arrivals)
    (keeps : ∀ b, (change b).call = b.call ∧ (change b).number = b.number ∧ (change b).taken = b.taken
      ∧ (change b).oracle = b.oracle) :
    RowsLaid (s.setArrivals id change) :=
  h.mapped (fun b => if b.id == id then change b else b)
    (fun b => by
      by_cases its : (b.id == id) = true
      · rw [ite_eq_left its]; exact keeps b
      · rw [ite_eq_right its]; exact ⟨rfl, rfl, rfl, rfl⟩) rfl rfl

theorem RowsLaid.addSource {s : FlowDriverState} (h : RowsLaid s) (id : Nat) (source : ArrivalSource) :
    RowsLaid (s.addSource id source) := by
  rcases addSource_cases s id source with eq | ⟨a, key, _, _, _, _, ⟨_, eq⟩ | ⟨_, eq⟩⟩ <;> rw [eq]
  · exact h
  · exact ((h.setArrivals id (fun b => { b with sources := b.sources ++ [source], waiting := false })
      fun _ => ⟨rfl, rfl, rfl, rfl⟩).keeps (ownWaited_quiet _ _ key).toKeeps).keeps (enqueue_quiet _ key).toKeeps
  · exact h.setArrivals id (fun b => { b with sources := b.sources ++ [source], waiting := false })
      fun _ => ⟨rfl, rfl, rfl, rfl⟩

theorem RowsLaid.addEach {s : FlowDriverState} (h : RowsLaid s) (id : Nat) (sources : List ArrivalSource) :
    RowsLaid (sources.foldl (fun t source => t.addSource id source) s) := by
  induction sources generalizing s with
  | nil => exact h
  | cons source rest ih => exact ih (h.addSource id source)

/-- A new `Arrivals` has no row recorded: no row the driver recorded is of its flow call and number. -/
theorem RowsLaid.arrivals {s : FlowDriverState} (h : RowsLaid s) (agree : ArrivalsAgree s) (call : FlowCallPath)
    (oracle : List ArrivalItem) (marks : List (Option ArrivalMark)) (sources : List ArrivalSource) :
    RowsLaid (s.arrivals call oracle marks sources).1 := by
  rcases arrivals_cases s call oracle marks sources with ⟨eq, _⟩ | ⟨found, is, eq⟩ <;> rw [eq]
  · exact h
  · refine RowsLaid.addEach ?_ _ _
    intro b mem
    rcases List.mem_append.mp mem with old | new
    · have same : (s.openArrivals call oracle marks found.arrivals).recordedOf b = s.recordedOf b :=
        recordedOf_same rfl rfl rfl
      rw [same]
      exact h b old
    · simp only [List.mem_singleton] at new
      subst new
      have none : (s.openArrivals call oracle marks found.arrivals).recordedOf
          { id := s.arrivalsIds, call := call, number := found.arrivals, oracle := oracle, marks := marks } = [] := by
        unfold recordedOf
        refine List.filter_eq_nil_iff.mpr fun row mem its => ?_
        simp only [Bool.and_eq_true, beq_iff_eq] at its
        obtain ⟨b, held, bCall, bNumber⟩ := agree.rowsOf row (List.mem_reverse.mp mem)
        have sameCall : b.call = call := FlowCallPath.id_inj (bCall.symm.trans its.1)
        have below := (agree.each b held).number
        rw [sameCall, nextNumber_found is, ← bNumber, its.2] at below
        exact Nat.lt_irrefl _ below
      refine ⟨0, by rw [none]; rfl, List.nil_prefix, fun i row at_ => ?_⟩
      rw [none] at at_
      cases at_

/-- An `Arrivals` that gives an item keeps the rows laid: one that follows its record records
nothing, and gives the record's item at its place; one that does not records the item at its
place. -/
theorem RowsLaid.takeItem {s : FlowDriverState} (h : RowsLaid s) (agree : ArrivalsAgree s) {a : Arrivals}
    (held : a ∈ s.arrivalsMade) (env : ArrivalsEnv) (item : ArrivalItem) (follows : Bool)
    (only : follows = true → a.follows = true ∧ a.oracle[a.taken.length]? = some item) :
    RowsLaid (s.takeItem env a item follows) := by
  let change : Arrivals → Arrivals := fun b =>
    if b.id == a.id then { b with taken := b.taken ++ [item], follows := follows, waiting := false } else b
  let newRow : ArrivalRow :=
    { call := a.call.id, arrivals := a.number, place := a.taken.length, item := item, mark := env.markOf item }
  have madeIs : (s.takeItem env a item follows).arrivalsMade = s.arrivalsMade.map change := rfl
  have rowsIs : (s.takeItem env a item follows).arrivalRows
      = if follows then s.arrivalRows else newRow :: s.arrivalRows := rfl
  /- The rows of another `Arrivals` stay as they were. -/
  have others : ∀ b ∈ s.arrivalsMade, b.id ≠ a.id →
      (s.takeItem env a item follows).recordedOf b = s.recordedOf b := by
    intro b mem differ
    cases follows with
    | true => exact recordedOf_same rowsIs rfl rfl
    | false =>
      unfold recordedOf
      rw [rowsIs]
      simp only [Bool.false_eq_true, ↓reduceIte, List.reverse_cons, List.filter_append]
      have skip : [newRow].filter (fun row => row.call == b.call.id && row.arrivals == b.number) = [] := by
        refine List.filter_eq_nil_iff.mpr fun row mem' its => ?_
        simp only [List.mem_singleton] at mem'
        subst mem'
        simp only [Bool.and_eq_true, beq_iff_eq] at its
        exact agree.row_other held mem differ its
      rw [skip, List.append_nil]
  intro b' mem
  rw [madeIs] at mem
  obtain ⟨b, held', rfl⟩ := List.mem_map.mp mem
  have mem := held'
  by_cases its : (b.id == a.id) = true
  · have same := agree.same_id mem held (beq_iff_eq.mp its)
    subst same
    have changed : change b = { b with taken := b.taken ++ [item], follows := follows, waiting := false } := by
      simp only [change, its, ↓reduceIte]
    rw [changed]
    obtain ⟨start, length, inRecord, each⟩ := h b held
    cases follows with
    | true =>
      obtain ⟨following, at_⟩ := only rfl
      have none : s.recordedOf b = [] := recordedOf_unwritten ((agree.each b held).following following)
      have still : (s.takeItem env b item true).recordedOf
          { b with taken := b.taken ++ [item], follows := true, waiting := false } = [] := by
        have rowsTrue : (s.takeItem env b item true).arrivalRows = s.arrivalRows := rfl
        have same : (s.takeItem env b item true).recordedOf
            { b with taken := b.taken ++ [item], follows := true, waiting := false } = s.recordedOf b :=
          recordedOf_same rowsTrue rfl rfl
        rw [same, none]
      rw [none] at length
      simp only [List.length_nil, Nat.add_zero] at length
      subst length
      refine ⟨b.taken.length + 1, by rw [still]; simp, ?_, fun i row at' => by rw [still] at at'; cases at'⟩
      rw [List.take_of_length_le (by simp)]
      rw [List.take_length] at inRecord
      exact prefix_snoc inRecord at_
    | false =>
      have grown : (s.takeItem env b item false).recordedOf
          { b with taken := b.taken ++ [item], follows := false, waiting := false } = s.recordedOf b ++ [newRow] := by
        unfold recordedOf
        rw [rowsIs]
        simp only [Bool.false_eq_true, ↓reduceIte, List.reverse_cons, List.filter_append]
        congr 1
        simp [newRow]
      have before : start ≤ b.taken.length := by omega
      refine ⟨start, by rw [grown]; simp; omega, ?_, fun i row at' => ?_⟩
      · rw [List.take_append_of_le_length before]
        exact inRecord
      · rw [grown] at at'
        by_cases old : i < (s.recordedOf b).length
        · rw [List.getElem?_append_left old] at at'
          obtain ⟨place, given⟩ := each i row at'
          refine ⟨place, ?_⟩
          rw [List.getElem?_append_left (by omega)]
          exact given
        · have last : i = (s.recordedOf b).length := by
            have := (List.getElem?_eq_some_iff.mp at').1
            simp at this
            omega
          subst last
          rw [List.getElem?_append_right (Nat.le_refl _), Nat.sub_self] at at'
          simp only [List.getElem?_cons_zero, Option.some.injEq] at at'
          subst at'
          refine ⟨by simp [newRow]; omega, ?_⟩
          rw [show start + (s.recordedOf b).length = b.taken.length by omega]
          simp [newRow]
  · have unchanged : change b = b := by simp only [change, its, Bool.false_eq_true, ↓reduceIte]
    rw [unchanged, others b mem (by simpa using its)]
    exact h b mem

/-- A read of an `Arrivals` keeps the rows laid. -/
theorem RowsLaid.nextArrival {s : FlowDriverState} (h : RowsLaid s) (agree : ArrivalsAgree s) (env : ArrivalsEnv)
    (call : FlowCallPath) (id : Nat) : RowsLaid (s.nextArrival env call id).1 := by
  rcases nextArrival_cases s env call id with ⟨eq, _⟩ | ⟨a, found, _, _, record | ⟨follows, onlyTrue, _, eq⟩ | waits⟩
  · rw [eq]; exact h
  · obtain ⟨held, _⟩ := arrivalsOf_mem found
    obtain ⟨item, follows, at_, _, _, eq⟩ := record
    rw [eq]
    exact h.takeItem agree held env item true fun _ => ⟨follows, at_⟩
  · obtain ⟨held, _⟩ := arrivalsOf_mem found
    rw [eq]
    rcases liveNext_cases s env a follows with ⟨item, _, eq'⟩ | ⟨_, _, eq'⟩ | ⟨_, _, eq'⟩ <;> rw [eq']
    · exact h.takeItem agree held env item false nofun
    · exact h.mapped (fun b => if b.id == a.id then { b with state := .ended, follows := follows, waiting := false } else b)
        (fun b => by
          by_cases its : (b.id == a.id) = true
          · rw [ite_eq_left its]; exact ⟨rfl, rfl, rfl, rfl⟩
          · rw [ite_eq_right its]; exact ⟨rfl, rfl, rfl, rfl⟩) rfl rfl
    · exact h.setArrivals a.id _ fun _ => ⟨rfl, rfl, rfl, rfl⟩
  · obtain ⟨_, _, _, _, _, _, eq⟩ := waits
    rw [eq]
    exact h.setArrivals id _ fun _ => ⟨rfl, rfl, rfl, rfl⟩

/-- In every record the driver reaches, the rows it recorded of each `Arrivals` are laid. -/
theorem Reachable.rowsLaid {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) : RowsLaid s := by
  induction h with
  | start => exact nofun
  | createTop _ ih => exact ih.keeps (create_quiet _ none).toKeeps
  | create up _ _ ih => exact ih.keeps (create_quiet _ _).toKeeps
  | add call key cancellable _ ih => exact ih.keeps (add_quiet _ call key cancellable).toKeeps
  | wait call key _ ih => exact ih.keeps (wait_quiet _ call key).toKeeps
  | waited call stop past _ ih => exact ih.keeps (waited_quiet _ call stop past).toKeeps
  | followUp result _ ih => exact ih.keeps (followUp_keeps replay _ result)
  | give _ ih => exact ih.keeps (give_keeps _)
  | cancelled call _ ih => exact ih.keeps (cancelled_quiet _ call).toKeeps
  | ended call how _ ih => exact ih.keeps (ended_quiet _ call how).toKeeps
  | attach _ ih => exact ih.keeps (attach_quiet _).toKeeps
  | closeStuck ready _ ih => exact ih.keeps (stuck_quiet _ ready).toKeeps
  | endStuck ready _ ih => exact ih.keeps (endStuck_quiet _ ready).toKeeps
  | cancelRest _ ih => exact ih.keeps (cancelRest_quiet _).toKeeps
  | closeRest _ ih => exact ih.keeps (closeRest_quiet _).toKeeps
  | emitted key _ ih => exact ih.keeps (emitted_quiet _ key).toKeeps
  | iterate call key _ ih => exact ih.keeps (iterate_quiet _ call key).toKeeps
  | nextRow call id _ ih => exact ih.keeps (nextRow_quiet _ call id).toKeeps
  | closeRows id _ ih => exact ih.keeps (closeRows_quiet _ id).toKeeps
  | arrivals call oracle marks sources reached ih =>
    exact ih.arrivals reached.arrivalsHold.agree call oracle marks sources
  | addSource id source _ ih => exact ih.addSource id source
  | nextArrival env call id reached ih => exact ih.nextArrival reached.arrivalsHold.agree env call id
  | closeArrivals id _ ih => exact ih.keeps (closeArrivals_quiet _ id).toKeeps
  | started key _ ih => exact ih.keeps (started_quiet _ key).toKeeps
  | asked key _ ih => exact ih.keeps (asked_keeps _ key)
  | iterateAsks call key _ ih => exact ih.keeps (AsksOnly.quiet (iterateAsks_only _ call key)).toKeeps
  | nextAsk call id _ ih => exact ih.keeps (AsksOnly.quiet (nextAsk_only _ call id)).toKeeps
  | closeAsks id _ ih => exact ih.keeps (AsksOnly.quiet (closeAsks_only _ id)).toKeeps
  | answer key number _ ih => exact ih.keeps (AsksOnly.quiet (answer_only _ key number)).toKeeps
  | awaitOutcome call handle key known _ ih => exact ih.keeps (OutcomesOnly.quiet (awaitOutcome_only _ call handle key known)).toKeeps
  | decided handles known _ ih => exact ih.keeps (decided_keeps _ handles known)
  | deadline call time fresh _ ih => exact ih.keeps (deadline_quiet _ call time fresh).toKeeps
  | tick now _ ih => exact ih.keeps (due_keeps _ _ _)
  | dueRecorded _ ih => exact ih.keeps (due_keeps _ _ _)

/-! ## What the rows laid give -/

/-- A row the driver recorded is at a place before the number of items its `Arrivals` gave. -/
theorem RowsLaid.place_below {s : FlowDriverState} (h : RowsLaid s) {a : Arrivals} (held : a ∈ s.arrivalsMade)
    {row : ArrivalRow} (mem : row ∈ s.recordedOf a) : row.place < a.taken.length := by
  obtain ⟨start, length, _, each⟩ := h a held
  obtain ⟨i, at_⟩ := List.mem_iff_getElem?.mp mem
  have below := (List.getElem?_eq_some_iff.mp at_).1
  rw [(each i row at_).1]
  omega

/-- A row the driver recorded last is at a place past every row it recorded before of the same
`Arrivals`. -/
theorem RowsLaid.newest {s : FlowDriverState} (h : RowsLaid s) (agree : ArrivalsAgree s) {row : ArrivalRow}
    {rest : List ArrivalRow} (rows : s.arrivalRows = row :: rest) :
    ∀ old ∈ rest, old.call = row.call → old.arrivals = row.arrivals → old.place < row.place := by
  intro old mem call number
  obtain ⟨a, held, aCall, aNumber⟩ := agree.rowsOf row (by rw [rows]; exact List.mem_cons_self)
  obtain ⟨start, _, _, each⟩ := h a held
  have split : s.recordedOf a
      = rest.reverse.filter (fun r => r.call == a.call.id && r.arrivals == a.number) ++ [row] := by
    unfold recordedOf
    rw [rows, List.reverse_cons, List.filter_append]
    simp [aCall, aNumber]
  have oldIn : old ∈ rest.reverse.filter (fun r => r.call == a.call.id && r.arrivals == a.number) :=
    List.mem_filter.mpr ⟨List.mem_reverse.mpr mem, by simp [call, number, aCall, aNumber]⟩
  obtain ⟨i, at_⟩ := List.mem_iff_getElem?.mp oldIn
  have below := (List.getElem?_eq_some_iff.mp at_).1
  have oldAt : (s.recordedOf a)[i]? = some old := by rw [split, List.getElem?_append_left below]; exact at_
  have rowAt : (s.recordedOf a)[(rest.reverse.filter (fun r => r.call == a.call.id && r.arrivals == a.number)).length]?
      = some row := by
    rw [split, List.getElem?_append_right (Nat.le_refl _), Nat.sub_self]
    rfl
  rw [(each i old oldAt).1, (each _ row rowAt).1]
  omega

/-- What a reader reads of the record an `Arrivals` was given and of the first `n` rows the driver
recorded of it: its record, with no row; else the items it gave up to the place past the last of
them. -/
theorem RowsLaid.recordAfter_take {s : FlowDriverState} (h : RowsLaid s) {a : Arrivals} (held : a ∈ s.arrivalsMade) :
    ∃ start, start + (s.recordedOf a).length = a.taken.length ∧ a.taken.take start <+: a.oracle
      ∧ (∀ i row, (s.recordedOf a)[i]? = some row → row.place = start + i)
      ∧ ∀ n, n ≤ (s.recordedOf a).length →
        recordAfter a.oracle ((s.recordedOf a).take n) a.call.id a.number
          = if n = 0 then a.oracle else a.taken.take (start + n) := by
  obtain ⟨start, length, inRecord, each⟩ := h a held
  refine ⟨start, length, inRecord, fun i row at_ => (each i row at_).1, fun n within => ?_⟩
  induction n with
  | zero => rfl
  | succ n ih =>
    have below : n < (s.recordedOf a).length := by omega
    obtain ⟨row, at_⟩ : ∃ row, (s.recordedOf a)[n]? = some row :=
      ⟨_, List.getElem?_eq_getElem below⟩
    obtain ⟨place, given⟩ := each n row at_
    have ofA : row.call = a.call.id ∧ row.arrivals = a.number := by
      have mem := List.mem_of_getElem? at_
      unfold recordedOf at mem
      simpa using (List.mem_filter.mp mem).2
    have taken : (s.recordedOf a).take (n + 1) = (s.recordedOf a).take n ++ [row] := by
      rw [List.take_add_one, at_]
      rfl
    have startWithin : start ≤ a.oracle.length := by
      have := inRecord.length_le
      simp only [List.length_take] at this
      omega
    have prev := ih (by omega)
    unfold recordAfter at prev
    have nextAt : a.taken[start + n]? = some row.item := given
    have stepTake : a.taken.take (start + n) ++ [row.item] = a.taken.take (start + (n + 1)) := by
      rw [← Nat.add_assoc, List.take_add_one, nextAt]
      rfl
    have cond : (row.call == a.call.id && row.arrivals == a.number
        && decide (row.place ≤ (List.foldl (ArrivalRow.apply a.call.id a.number) a.oracle
          ((s.recordedOf a).take n)).length)) = true := by
      rw [prev, place]
      by_cases zero : n = 0
      · subst zero
        simp [ofA.1, ofA.2, startWithin]
      · rw [ite_eq_right zero]
        simp only [ofA.1, ofA.2, beq_self_eq_true, Bool.true_and, decide_eq_true_eq, List.length_take]
        omega
    rw [taken]
    unfold recordAfter
    rw [List.foldl_append, List.foldl_cons, List.foldl_nil, ArrivalRow.apply]
    rw [ite_eq_left cond, prev, place, ite_eq_right (Nat.add_one_ne_zero n)]
    by_cases zero : n = 0
    · subst zero
      rw [ite_eq_left rfl]
      have same : a.oracle.take start = a.taken.take start := by
        obtain ⟨rest, is⟩ := inRecord
        rw [← is, List.take_left' (by simp; omega)]
      simp only [Nat.add_zero, Nat.zero_add] at stepTake ⊢
      rw [same, stepTake]
    · rw [ite_eq_right zero]
      have lengthIs : (a.taken.take (start + n)).length = start + n := by simp; omega
      rw [List.take_of_length_le (by omega), stepTake]

/-! ## What each call adds to the rows the driver records -/

/-- What a call adds to the rows the driver records: nothing, or one row, at a place past each row
it recorded before of the same `Arrivals`. -/
def RowsStep (s t : FlowDriverState) : Prop :=
  t.arrivalRows = s.arrivalRows ∨ ∃ row, t.arrivalRows = row :: s.arrivalRows
    ∧ ∀ old ∈ s.arrivalRows, old.call = row.call → old.arrivals = row.arrivals → old.place < row.place

theorem Keeps.rowsStep {s t : FlowDriverState} (keeps : Keeps s t) : RowsStep s t := Or.inl keeps.records

theorem addSource_arrivalRows (s : FlowDriverState) (id : Nat) (source : ArrivalSource) :
    (s.addSource id source).arrivalRows = s.arrivalRows := by
  rcases addSource_cases s id source with eq | ⟨a, key, _, _, _, _, ⟨_, eq⟩ | ⟨_, eq⟩⟩ <;> rw [eq]
  · rw [(enqueue_quiet _ key).records, (ownWaited_quiet _ _ key).records]
    rfl
  · rfl

theorem addEach_arrivalRows (s : FlowDriverState) (id : Nat) (sources : List ArrivalSource) :
    (sources.foldl (fun t source => t.addSource id source) s).arrivalRows = s.arrivalRows := by
  induction sources generalizing s with
  | nil => rfl
  | cons source rest ih => exact (ih _).trans (addSource_arrivalRows s id source)

theorem arrivals_arrivalRows (s : FlowDriverState) (call : FlowCallPath) (oracle : List ArrivalItem)
    (marks : List (Option ArrivalMark)) (sources : List ArrivalSource) :
    (s.arrivals call oracle marks sources).1.arrivalRows = s.arrivalRows := by
  rcases arrivals_cases s call oracle marks sources with ⟨eq, _⟩ | ⟨found, _, eq⟩ <;> rw [eq]
  exact addEach_arrivalRows _ _ _

/-- A read of an `Arrivals` in a record the driver reaches records nothing, or the item it gives, at
a place past each row it recorded before of that `Arrivals`. -/
theorem Reachable.nextArrival_rowsStep {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s)
    (env : ArrivalsEnv) (call : FlowCallPath) (id : Nat) : RowsStep s (s.nextArrival env call id).1 := by
  rcases nextArrival_rows s env call id with same | ⟨row, grown⟩
  · exact Or.inl same
  · have after := h.nextArrival env call id
    exact Or.inr ⟨row, grown, after.rowsLaid.newest after.arrivalsHold.agree grown⟩

end FlowDriverState

/-- info: 'Contraagent.FlowDriverState.Reachable.rowsLaid' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.Reachable.rowsLaid

/-- info: 'Contraagent.FlowDriverState.RowsLaid.recordAfter_take' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.RowsLaid.recordAfter_take

end Contraagent
