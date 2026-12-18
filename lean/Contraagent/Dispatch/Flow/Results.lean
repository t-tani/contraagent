import Contraagent.Dispatch.Flow.Readers

/-!
# A result comes after its rows, in a run that gives each key's result once

`give_result_after_rows` says that when the flow code is first given a key's result, every
row and every question that result counts was given before it. It does not follow that every result given
counts only rows that were given: a second result of a key that is already done is given at
once, whatever it counts. A run that gives the driver one result of a key with no rows, then
a second with two, ends with the second given and none of its rows.

The keys of the results the queue gave the driver (`resultKeys`) are those of the results
given to the flow code and of those kept. `followUp` adds the key of its result to them, and
every other function moves them at most (`followUp_resultKeys`, `give_resultKeys`,
`resultKeys_same`). So in a record the driver reaches whose `resultKeys` hold no key twice,
every `followUp` before it took a refused duplicate's result, or the result of a key whose
result was not given and of which the driver kept no result of its own. Then every result
given to the flow code counts no row that was not given to it
(`Reachable.results_after_rows`). The proof keeps, of each key, at most one result of its own
kept, and none once the key is done (`Single`); the key of every result given is among the
keys of the results given (`Reachable.done_given`).

The driver alone does not give each key's result once: a queue accepts a task of a key whose
task finished before. A run gives each key's result once in an invocation, for every task in
its queue came from the driver, which gives the queue each key once; `Reachable.results_once`
in `Pipeline/Pipeline/Results.lean` proves it, and with it `results_after_rows` of the run's
driver with no hypothesis on the keys. `OwnResults` is what the run keeps of the results the
driver keeps: none is a refused duplicate's, which a run never has.
-/

namespace Contraagent

/-- Two members of a list whose images hold none twice are one when their images are. -/
theorem eq_of_nodup_map {α β : Type} (f : α → β) :
    ∀ {l : List α}, (l.map f).Nodup → ∀ {a b : α}, a ∈ l → b ∈ l → f a = f b → a = b := by
  intro l
  induction l with
  | nil => intro _ _ _ held; cases held
  | cons first rest ih =>
    intro nodup a b ha hb same
    rw [List.map_cons, List.nodup_cons] at nodup
    rcases List.mem_cons.mp ha with rfl | ha' <;> rcases List.mem_cons.mp hb with rfl | hb'
    · rfl
    · exact absurd (same ▸ List.mem_map_of_mem hb') nodup.1
    · exact absurd (same.symm ▸ List.mem_map_of_mem ha') nodup.1
    · exact ih nodup.2 ha' hb' same

namespace FlowDriverState

/-- The driver keeps a result of `key` that is its own, not a duplicate's: it came, and the
flow code is still to be given it. -/
def Kept (s : FlowDriverState) (key : Key) : Prop :=
  (∃ result ∈ s.results, result.key = key ∧ result.stop ≠ Stop.duplicateKey)
    ∨ ∃ entry ∈ s.replayed, entry.2.2.key = key ∧ entry.2.2.stop ≠ Stop.duplicateKey

theorem Kept.same {s t : FlowDriverState} {key : Key} (kept : Kept s key) (results : t.results = s.results)
    (replayed : t.replayed = s.replayed) : Kept t key := by
  unfold Kept at *
  rw [results, replayed]
  exact kept

/-! ## The results of a key the driver keeps -/

/-- Whether a result is the own result of the task of `key`: of that key, and not a refused
duplicate's. -/
def ownOf (key : Key) (result : FlowResult) : Bool :=
  result.key == key && result.stop != Stop.duplicateKey

/-- How many results of `key` the driver keeps that are its task's own, not a refused
duplicate's. -/
def keptOwn (s : FlowDriverState) (key : Key) : Nat :=
  s.results.countP (ownOf key) + s.replayed.countP fun entry => ownOf key entry.2.2

theorem keptOwn_none {s : FlowDriverState} {key : Key} (none : ¬ Kept s key) : s.keptOwn key = 0 := by
  unfold keptOwn
  have results : s.results.countP (ownOf key) = 0 := by
    rw [List.countP_eq_zero]
    intro result mem own
    simp only [ownOf, Bool.and_eq_true, beq_iff_eq, bne_iff_ne, ne_eq] at own
    exact none (Or.inl ⟨result, mem, own.1, own.2⟩)
  have replayed : (s.replayed.countP fun entry => ownOf key entry.2.2) = 0 := by
    rw [List.countP_eq_zero]
    intro entry mem own
    simp only [ownOf, Bool.and_eq_true, beq_iff_eq, bne_iff_ne, ne_eq] at own
    exact none (Or.inr ⟨entry, mem, own.1, own.2⟩)
  rw [results, replayed]

/-- `followUp` keeps one more result of its own of the result's key, unless it is a refused
duplicate's. -/
theorem keptOwn_followUp (replay : List (Key × Nat)) (s : FlowDriverState) (result : FlowResult) (key : Key) :
    (followUp replay s result).keptOwn key = s.keptOwn key + (if ownOf key result then 1 else 0) := by
  obtain ⟨_, _, _, _, _, _, kept⟩ := followUp_frame replay s result
  unfold keptOwn
  rcases kept with ⟨replayed, results⟩ | ⟨results, place, replayed⟩
  · rw [replayed, results, List.countP_append, List.countP_singleton]
    omega
  · rw [replayed, results, List.countP_append, List.countP_singleton]
    dsimp only
    omega

/-- `takeNext` takes the next result out of those kept. -/
theorem keptOwn_takeNext {s : FlowDriverState} {result : FlowResult} (next : s.next = some result) (key : Key) :
    s.takeNext.keptOwn key + (if ownOf key result then 1 else 0) = s.keptOwn key := by
  unfold keptOwn
  rcases takeNext_cases s next with ⟨rest, results, eq⟩ | ⟨entry, mem, its, eq⟩ <;> rw [eq]
  · dsimp only
    rw [results, List.countP_cons]
    omega
  · have moved := (List.perm_cons_erase mem).countP_eq fun entry : Nat × Nat × FlowResult => ownOf key entry.2.2
    rw [List.countP_cons, its] at moved
    dsimp only
    rw [moved]
    omega

/-! ## What holds in a run that gives each key's result once -/

/-- Every result given counts no row that was not given; and of each key, the driver keeps at
most one result of its own, and none once the key's result was given. -/
structure Single (s : FlowDriverState) : Prop where
  rows : ∀ result ∈ s.done, result.emitted ≤ s.rowsGiven result.key
  once : ∀ key, s.keptOwn key + (if s.isDone key then 1 else 0) ≤ 1

theorem Single.move {s t : FlowDriverState} (h : Single s) (done : t.done = s.done)
    (emittedGiven : t.emittedGiven = s.emittedGiven) (results : t.results = s.results)
    (replayed : t.replayed = s.replayed) : Single t := by
  have given : ∀ key, t.rowsGiven key = s.rowsGiven key := fun key => by
    simp [FlowDriverState.rowsGiven, emittedGiven]
  have over : ∀ key, t.isDone key = s.isDone key := fun key => by simp [FlowDriverState.isDone, done]
  have kept : ∀ key, t.keptOwn key = s.keptOwn key := fun key => by simp [keptOwn, results, replayed]
  refine ⟨fun result mem => ?_, fun key => ?_⟩
  · rw [given]; exact h.rows result (done ▸ mem)
  · rw [kept, over]; exact h.once key

theorem Single.same {s t : FlowDriverState} (h : Single s) (same : SameRows s t) : Single t :=
  h.move same.done same.emittedGiven same.results same.replayed

/-- Giving a row keeps every result given counting no row that was not given. -/
theorem Single.giveRow {s : FlowDriverState} (h : Single s) (key : Key) : Single (s.giveRow key) := by
  obtain ⟨done, _, results, replayed, _, _, _⟩ := giveRow_frame s key
  have over : ∀ other, (s.giveRow key).isDone other = s.isDone other := fun other => by
    simp [FlowDriverState.isDone, done]
  have kept : ∀ other, (s.giveRow key).keptOwn other = s.keptOwn other := fun other => by
    simp [keptOwn, results, replayed]
  refine ⟨fun result mem => ?_, fun other => ?_⟩
  · rw [done] at mem
    have before := h.rows result mem
    rw [rowsGiven_giveRow]
    split
    · rename_i same
      rw [← same]
      omega
    · exact before
  · rw [kept, over]; exact h.once other

/-- A row or a question given leaves the results as they were. -/
theorem giveItem_frame (s : FlowDriverState) (key : Key) (what : KeptItem) :
    (s.giveItem key what).done = s.done ∧ (s.giveItem key what).given = s.given
      ∧ (s.giveItem key what).results = s.results ∧ (s.giveItem key what).replayed = s.replayed
      ∧ (s.giveItem key what).kept = s.kept := by
  cases what <;> exact ⟨rfl, rfl, rfl, rfl, rfl⟩

/-- Giving a row or a question keeps every result given counting no row that was not given. -/
theorem Single.giveItem {s : FlowDriverState} (h : Single s) (key : Key) (what : KeptItem) :
    Single (s.giveItem key what) := by
  cases what
  · exact h.giveRow key
  · exact h.same (giveAsk_frame s key).toSameRows

/-- `followUp` of a refused duplicate's result, or of the result of a key whose result was not
given and of which the driver keeps no result of its own. -/
theorem Single.followUp {s : FlowDriverState} (h : Single s) (replay : List (Key × Nat)) (result : FlowResult)
    (fresh : result.stop = Stop.duplicateKey ∨ (s.isDone result.key = false ∧ ¬ Kept s result.key)) :
    Single (FlowDriverState.followUp replay s result) := by
  obtain ⟨done, _, emittedGiven, _, _, _, _⟩ := followUp_frame replay s result
  have given : ∀ key, (FlowDriverState.followUp replay s result).rowsGiven key = s.rowsGiven key := fun key => by
    simp [FlowDriverState.rowsGiven, emittedGiven]
  have over : ∀ key, (FlowDriverState.followUp replay s result).isDone key = s.isDone key := fun key => by
    simp [FlowDriverState.isDone, done]
  refine ⟨fun result mem => ?_, fun key => ?_⟩
  · rw [given]; exact h.rows result (done ▸ mem)
  · rw [keptOwn_followUp, over]
    have before := h.once key
    by_cases own : ownOf key result = true
    · simp only [ownOf, Bool.and_eq_true, beq_iff_eq, bne_iff_ne, ne_eq] at own
      rcases fresh with duplicate | ⟨undone, none⟩
      · exact absurd duplicate own.2
      · rw [← own.1, undone, keptOwn_none none]
        simp only [Bool.false_eq_true, ↓reduceIte]
        split <;> omega
    · simp only [own, Bool.false_eq_true, ↓reduceIte]
      omega

theorem Single.give {s : FlowDriverState} (h : Single s) : Single s.give.1 := by
  rcases give_cases s with ⟨key, what, rest, _, eq⟩ | ⟨_, _, eq⟩ | ⟨result, what, _, _, _, eq⟩
      | ⟨result, _, next, enough, eq⟩ <;> rw [eq]
  · exact (h.move (t := { s with kept := rest }) rfl rfl rfl rfl).giveItem key what
  · exact h
  · exact h.giveItem result.key what
  · obtain ⟨takenDone, _, takenGiven, _, _, _⟩ := takeNext_frame s
    obtain ⟨gotResults, gotReplayed, gotGiven, _, _, _⟩ := got_frame s.takeNext result
    have given : ∀ key, (s.takeNext.got result).rowsGiven key = s.rowsGiven key := fun key => by
      simp [FlowDriverState.rowsGiven, gotGiven, takenGiven]
    have kept : ∀ key, (s.takeNext.got result).keptOwn key + (if ownOf key result then 1 else 0) = s.keptOwn key :=
      fun key => by
        rw [← keptOwn_takeNext next key]
        simp [keptOwn, gotResults, gotReplayed]
    show Single (s.takeNext.got result)
    rcases (got_cases s.takeNext result).2 with ⟨duplicate, done⟩ | ⟨own, done⟩
    · rw [takenDone] at done
      have over : ∀ key, (s.takeNext.got result).isDone key = s.isDone key := fun key => by
        simp [FlowDriverState.isDone, done]
      refine ⟨fun other mem => ?_, fun key => ?_⟩
      · rw [given]; exact h.rows other (done ▸ mem)
      · have fewer := kept key
        have other : ownOf key result = false := by simp [ownOf, duplicate]
        simp only [other, Bool.false_eq_true, ↓reduceIte, Nat.add_zero] at fewer
        have before := h.once key
        rw [over]
        omega
    · rw [takenDone] at done
      have over : ∀ key, (s.takeNext.got result).isDone key = (s.isDone key || key == result.key) := fun key => by
        show (s.takeNext.got result).done.any (·.key == key) = (s.done.any (·.key == key) || key == result.key)
        rw [done]
        exact any_done_got s.done result key
      -- The result given was the key's own result kept, so the key was not done.
      have mine : ownOf result.key result = true := by simp [ownOf, own]
      have undone : s.isDone result.key = false := by
        have before := h.once result.key
        have taken := kept result.key
        simp only [mine, ↓reduceIte] at taken
        cases its : s.isDone result.key
        · rfl
        · simp only [its, ↓reduceIte] at before
          omega
      have counted : result.emitted ≤ s.rowsGiven result.key :=
        ((owed_none enough).resolve_left (by rw [undone]; simp)).1
      refine ⟨fun other mem => ?_, fun key => ?_⟩
      · rw [given]
        rw [done] at mem
        rcases List.mem_append.mp mem with old | new
        · exact h.rows other (List.mem_filter.mp old).1
        · simp only [List.mem_singleton] at new
          rw [new]
          exact counted
      · have fewer := kept key
        have before := h.once key
        rw [over]
        by_cases same : key = result.key
        · subst same
          simp only [mine, ↓reduceIte] at fewer
          simp only [undone, Bool.false_eq_true, ↓reduceIte, Nat.add_zero] at before
          simp only [beq_self_eq_true, Bool.or_true, ↓reduceIte]
          omega
        · have other : ownOf key result = false := by
            simp only [ownOf, Bool.and_eq_false_iff, beq_eq_false_iff_ne]
            exact Or.inl fun eq => same eq.symm
          have differ : (key == result.key) = false := by simpa using same
          rw [other] at fewer
          simp only [differ, Bool.or_false]
          simp only [Bool.false_eq_true, ↓reduceIte, Nat.add_zero] at fewer
          omega

theorem Single.keep {s : FlowDriverState} (h : Single s) (key : Key) (what : KeptItem) : Single (s.keep key what) := by
  have frame := (keep_frame s key what).2
  exact h.move frame.done frame.emittedGiven frame.results frame.replayed

theorem Single.emitted {s : FlowDriverState} (h : Single s) (key : Key) : Single (s.emitted key) :=
  h.keep key .row

theorem Single.asked {s : FlowDriverState} (h : Single s) (key : Key) : Single (s.asked key).1 := by
  rw [show (s.asked key).1 = _ from asked_only s key]
  exact (h.keep key .question).move rfl rfl rfl rfl

/-! ## The keys of the results the queue gave the driver -/

/-- The keys of the results the queue gave the driver: of those given to the flow code, the
latest first, then of those kept. -/
def resultKeys (s : FlowDriverState) : List Key :=
  s.given ++ s.results.map (·.key) ++ s.replayed.map (·.2.2.key)

theorem resultKeys_same {s t : FlowDriverState} (given : t.given = s.given) (results : t.results = s.results)
    (replayed : t.replayed = s.replayed) : t.resultKeys = s.resultKeys := by
  unfold FlowDriverState.resultKeys
  rw [given, results, replayed]

theorem SameRows.resultKeys {s t : FlowDriverState} (same : SameRows s t) : t.resultKeys = s.resultKeys :=
  resultKeys_same same.given same.results same.replayed

/-- `followUp` adds the key of its result. -/
theorem followUp_resultKeys (replay : List (Key × Nat)) (s : FlowDriverState) (result : FlowResult) :
    (FlowDriverState.followUp replay s result).resultKeys.Perm (s.resultKeys ++ [result.key]) := by
  obtain ⟨_, given, _, _, _, _, kept⟩ := FlowDriverState.followUp_frame replay s result
  unfold FlowDriverState.resultKeys
  rcases kept with ⟨replayed, results⟩ | ⟨results, place, replayed⟩ <;> rw [given, results, replayed]
  · simp only [List.map_append, List.map_cons, List.map_nil, List.append_assoc]
    exact List.Perm.append_left _ (List.Perm.append_left _ List.perm_append_comm)
  · simp only [List.map_append, List.map_cons, List.map_nil, List.append_assoc]
    exact List.Perm.refl _

/-- `give` moves the keys of the results at most. -/
theorem give_resultKeys (s : FlowDriverState) : s.give.1.resultKeys.Perm s.resultKeys := by
  rcases FlowDriverState.give_cases s with ⟨key, what, rest, _, eq⟩ | ⟨_, _, eq⟩ | ⟨result, what, _, _, _, eq⟩
      | ⟨result, _, next, _, eq⟩
  · rw [eq]
    obtain ⟨_, given, results, replayed, _⟩ := FlowDriverState.giveItem_frame { s with kept := rest } key what
    exact List.Perm.of_eq (resultKeys_same given results replayed)
  · rw [eq]
  · rw [eq]
    obtain ⟨_, given, results, replayed, _⟩ := FlowDriverState.giveItem_frame s result.key what
    exact List.Perm.of_eq (resultKeys_same given results replayed)
  · rw [eq]
    obtain ⟨gotResults, gotReplayed, _⟩ := FlowDriverState.got_frame s.takeNext result
    have gotGiven := (FlowDriverState.got_cases s.takeNext result).1
    have takenGiven := (FlowDriverState.takeNext_frame s).2.1
    unfold FlowDriverState.resultKeys
    rw [gotResults, gotReplayed, gotGiven, takenGiven]
    rcases FlowDriverState.takeNext_cases s next with ⟨rest, results, taken⟩ | ⟨entry, mem, its, taken⟩ <;> rw [taken]
    · dsimp only
      rw [results]
      simp only [List.map_cons, List.cons_append, List.append_assoc]
      exact (List.perm_middle).symm
    · dsimp only
      have moved := (List.perm_cons_erase mem).map (·.2.2.key)
      rw [List.map_cons, its] at moved
      have middle := @List.perm_middle _ result.key (s.given ++ s.results.map (·.key))
        ((s.replayed.erase entry).map (·.2.2.key))
      simp only [List.append_assoc] at middle
      simp only [List.cons_append, List.append_assoc]
      exact ((List.Perm.append_left _ (List.Perm.append_left _ moved)).trans middle).symm

theorem emitted_resultKeys (s : FlowDriverState) (key : Key) : (s.emitted key).resultKeys = s.resultKeys := by
  have frame := (emitted_frame s key).2
  exact resultKeys_same frame.given frame.results frame.replayed

theorem asked_resultKeys (s : FlowDriverState) (key : Key) : (s.asked key).1.resultKeys = s.resultKeys := by
  rw [show (s.asked key).1 = _ from asked_only s key]
  have frame := (keep_frame s key .question).2
  exact resultKeys_same frame.given frame.results frame.replayed

/-! ## Every record the driver reaches -/

/-- The key of every result given is among the keys of the results given. -/
theorem Reachable.done_given {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) :
    ∀ result ∈ s.done, result.key ∈ s.given := by
  have kept : ∀ {s t : FlowDriverState}, (∀ result ∈ s.done, result.key ∈ s.given) → t.done = s.done →
      t.given = s.given → ∀ result ∈ t.done, result.key ∈ t.given :=
    fun ih done given result mem => given ▸ ih result (done ▸ mem)
  have same : ∀ {s t : FlowDriverState}, (∀ result ∈ s.done, result.key ∈ s.given) → SameRows s t →
      ∀ result ∈ t.done, result.key ∈ t.given := fun ih frame => kept ih frame.done frame.given
  induction h with
  | start => exact fun _ mem => nomatch mem
  | createTop _ ih => exact same ih (create_frame _ none).toSameRows
  | create up _ _ ih => exact same ih (create_frame _ _).toSameRows
  | add call key cancelUnawaited _ ih => exact same ih (add_frame _ call key cancelUnawaited).toSameRows
  | wait call key _ ih => exact same ih (wait_frame _ call key).toSameRows
  | @followUp s result _ ih =>
    obtain ⟨done, given, _⟩ := followUp_frame replay s result
    exact kept ih done given
  | @give s _ ih =>
    rcases give_cases s with ⟨key, what, rest, _, eq⟩ | ⟨_, _, eq⟩ | ⟨result, what, _, _, _, eq⟩ | ⟨result, _, _, _, eq⟩
    · rw [eq]
      exact kept (s := s) ih (giveItem_frame _ key what).1 (giveItem_frame _ key what).2.1
    · rw [eq]
      exact ih
    · rw [eq]
      exact kept ih (giveItem_frame _ _ what).1 (giveItem_frame _ _ what).2.1
    · rw [eq]
      obtain ⟨takenDone, takenGiven, _⟩ := takeNext_frame s
      obtain ⟨given, done⟩ := got_cases s.takeNext result
      rw [given, takenGiven]
      rcases done with ⟨_, done⟩ | ⟨_, done⟩ <;> rw [done, takenDone]
      · exact fun other mem => List.mem_cons_of_mem _ (ih other mem)
      · intro other mem
        rcases List.mem_append.mp mem with old | new
        · exact List.mem_cons_of_mem _ (ih other (List.mem_filter.mp old).1)
        · simp only [List.mem_singleton] at new
          rw [new]
          exact List.mem_cons_self
  | cancelled call _ ih => exact same ih (cancelled_frame _ call).toSameRows
  | ended call how _ ih => exact same ih (ended_frame _ call how).toSameRows
  | attach _ ih => exact ih
  | closeStuck ready _ ih => exact same ih (closeStuck_frame _ ready).toSameRows
  | endStuck ready _ ih => exact same ih (endStuck_frame _ ready).toSameRows
  | cancelRest _ ih => exact ih
  | closeRest _ ih => exact same ih (closeEach_frame _ _).toSameRows
  | @emitted s key _ ih =>
    have frame := (emitted_frame s key).2
    exact kept ih frame.done frame.given
  | @read s call key _ ih => exact same ih (read_frame s call key).1
  | nextItem call id _ ih => exact same ih (nextItem_frame _ call id).toSameRows
  | arrivals call oracle marks sources _ ih => exact same ih (arrivals_frame _ call oracle marks sources).toSameRows
  | addSource id source _ ih => exact same ih (addSource_frame _ id source).toSameRows
  | nextArrival env call id _ ih => exact same ih (nextArrival_frame _ env call id).toSameRows
  | closeArrivals id _ ih => exact same ih (closeArrivals_frame _ id).toSameRows
  | started key _ ih => exact same ih (started_frame _ key).toSameRows
  | @asked s key _ ih =>
    rw [show (s.asked key).1 = _ from asked_only s key]
    exact kept ih (keep_frame s key .question).2.done (keep_frame s key .question).2.given
  | answer key number _ ih => exact same ih (AsksOnly.frame (answer_only _ key number)).toSameRows
  | awaitOutcome call handle key known _ ih => exact same ih (OutcomesOnly.frame (awaitOutcome_only _ call handle key known)).toSameRows
  | decided handles known _ ih => exact same ih (DecidedOnly.frame (decided_only _ handles known)).toSameRows
  | notify call key _ ih => exact same ih (CountsOnly.frame (notify_only _ call key)).toSameRows
  | deadline call time fresh _ ih => exact same ih (CountsOnly.frame (deadline_only _ call time fresh)).toSameRows
  | tick now _ ih => exact same ih (DecidedOnly.frame (due_only _ _ _)).toSameRows
  | dueRecorded _ ih => exact same ih (DecidedOnly.frame (due_only _ _ _)).toSameRows

/-- The driver gave flow code one result of each key at most: the keys of the results it gave hold no
key twice, for a result given takes the place of any of its key (`got`). -/
theorem Reachable.done_once {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) :
    (s.done.map (·.key)).Nodup := by
  have kept : ∀ {s t : FlowDriverState}, (s.done.map (·.key)).Nodup → t.done = s.done → t.given = s.given →
      (t.done.map (·.key)).Nodup :=
    fun ih done _ => done ▸ ih
  have same : ∀ {s t : FlowDriverState}, (s.done.map (·.key)).Nodup → SameRows s t → (t.done.map (·.key)).Nodup :=
    fun ih frame => kept ih frame.done frame.given
  induction h with
  | start => exact List.nodup_nil
  | createTop _ ih => exact same ih (create_frame _ none).toSameRows
  | create up _ _ ih => exact same ih (create_frame _ _).toSameRows
  | add call key cancelUnawaited _ ih => exact same ih (add_frame _ call key cancelUnawaited).toSameRows
  | wait call key _ ih => exact same ih (wait_frame _ call key).toSameRows
  | @followUp s result _ ih =>
    obtain ⟨done, given, _⟩ := followUp_frame replay s result
    exact kept ih done given
  | @give s _ ih =>
    rcases give_cases s with ⟨key, what, rest, _, eq⟩ | ⟨_, _, eq⟩ | ⟨result, what, _, _, _, eq⟩ | ⟨result, _, _, _, eq⟩
    · rw [eq]
      exact kept (s := s) ih (giveItem_frame _ key what).1 (giveItem_frame _ key what).2.1
    · rw [eq]
      exact ih
    · rw [eq]
      exact kept ih (giveItem_frame _ _ what).1 (giveItem_frame _ _ what).2.1
    · rw [eq]
      obtain ⟨takenDone, takenGiven, _⟩ := takeNext_frame s
      obtain ⟨_, done⟩ := got_cases s.takeNext result
      rcases done with ⟨_, done⟩ | ⟨_, done⟩ <;> rw [done, takenDone]
      · exact ih
      · rw [List.map_append, List.nodup_append]
        refine ⟨(List.Sublist.map (fun r : FlowResult => r.key) List.filter_sublist).nodup ih, by simp, fun a mem b other => ?_⟩
        simp only [List.map_cons, List.map_nil, List.mem_singleton] at other
        subst other
        obtain ⟨found, kept, rfl⟩ := List.mem_map.1 mem
        have := (List.mem_filter.1 kept).2
        simpa using this
  | cancelled call _ ih => exact same ih (cancelled_frame _ call).toSameRows
  | ended call how _ ih => exact same ih (ended_frame _ call how).toSameRows
  | attach _ ih => exact ih
  | closeStuck ready _ ih => exact same ih (closeStuck_frame _ ready).toSameRows
  | endStuck ready _ ih => exact same ih (endStuck_frame _ ready).toSameRows
  | cancelRest _ ih => exact ih
  | closeRest _ ih => exact same ih (closeEach_frame _ _).toSameRows
  | @emitted s key _ ih =>
    have frame := (emitted_frame s key).2
    exact kept ih frame.done frame.given
  | @read s call key _ ih => exact same ih (read_frame s call key).1
  | nextItem call id _ ih => exact same ih (nextItem_frame _ call id).toSameRows
  | arrivals call oracle marks sources _ ih => exact same ih (arrivals_frame _ call oracle marks sources).toSameRows
  | addSource id source _ ih => exact same ih (addSource_frame _ id source).toSameRows
  | nextArrival env call id _ ih => exact same ih (nextArrival_frame _ env call id).toSameRows
  | closeArrivals id _ ih => exact same ih (closeArrivals_frame _ id).toSameRows
  | started key _ ih => exact same ih (started_frame _ key).toSameRows
  | @asked s key _ ih =>
    rw [show (s.asked key).1 = _ from asked_only s key]
    exact kept ih (keep_frame s key .question).2.done (keep_frame s key .question).2.given
  | answer key number _ ih => exact same ih (AsksOnly.frame (answer_only _ key number)).toSameRows
  | awaitOutcome call handle key known _ ih => exact same ih (OutcomesOnly.frame (awaitOutcome_only _ call handle key known)).toSameRows
  | decided handles known _ ih => exact same ih (DecidedOnly.frame (decided_only _ handles known)).toSameRows
  | notify call key _ ih => exact same ih (CountsOnly.frame (notify_only _ call key)).toSameRows
  | deadline call time fresh _ ih => exact same ih (CountsOnly.frame (deadline_only _ call time fresh)).toSameRows
  | tick now _ ih => exact same ih (DecidedOnly.frame (due_only _ _ _)).toSameRows
  | dueRecorded _ ih => exact same ih (DecidedOnly.frame (due_only _ _ _)).toSameRows


/-- In every record the driver reaches whose `resultKeys` hold no key twice, every result
given counts no row that was not given, and of each key the driver keeps at most one result
of its own, and none once the key is done. -/
theorem Reachable.single {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s)
    (once : s.resultKeys.Nodup) : Single s := by
  revert once
  have same : ∀ {s t : FlowDriverState}, (s.resultKeys.Nodup → Single s) → SameRows s t →
      t.resultKeys.Nodup → Single t := fun ih frame once =>
    (ih (frame.resultKeys ▸ once)).same frame
  induction h with
  | start => intro _; exact ⟨(fun _ mem => nomatch mem), fun key => by simp [keptOwn, FlowDriverState.isDone]⟩
  | createTop _ ih => exact same ih (create_frame _ none).toSameRows
  | create up _ _ ih => exact same ih (create_frame _ _).toSameRows
  | add call key cancelUnawaited _ ih => exact same ih (add_frame _ call key cancelUnawaited).toSameRows
  | wait call key _ ih => exact same ih (wait_frame _ call key).toSameRows
  | @followUp s result reached ih =>
    intro once
    have both := (followUp_resultKeys replay s result).nodup_iff.mp once
    rw [List.nodup_append] at both
    obtain ⟨before, _, apart⟩ := both
    have fresh : result.key ∉ s.resultKeys := fun mem => apart _ mem _ List.mem_cons_self rfl
    refine (ih before).followUp replay result ?_
    by_cases duplicate : result.stop = Stop.duplicateKey
    · exact Or.inl duplicate
    · refine Or.inr ⟨?_, ?_⟩
      · cases over : s.isDone result.key
        · rfl
        · obtain ⟨other, held, its⟩ := List.any_eq_true.mp over
          have given := reached.done_given other held
          rw [beq_iff_eq.mp its] at given
          exact absurd (List.mem_append_left _ (List.mem_append_left _ given)) fresh
      · rintro (⟨other, held, its, _⟩ | ⟨entry, held, its, _⟩)
        · exact fresh (List.mem_append_left _ (List.mem_append_right _ (its ▸ List.mem_map_of_mem held)))
        · exact fresh (List.mem_append_right _ (its ▸ List.mem_map_of_mem held))
  | @give s _ ih =>
    intro once
    exact (ih ((give_resultKeys s).nodup_iff.mp once)).give
  | cancelled call _ ih => exact same ih (cancelled_frame _ call).toSameRows
  | ended call how _ ih => exact same ih (ended_frame _ call how).toSameRows
  | attach _ ih => exact same ih ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩
  | closeStuck ready _ ih => exact same ih (closeStuck_frame _ ready).toSameRows
  | endStuck ready _ ih => exact same ih (endStuck_frame _ ready).toSameRows
  | cancelRest _ ih => exact same ih ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩
  | closeRest _ ih => exact same ih (closeEach_frame _ _).toSameRows
  | @emitted s key _ ih =>
    intro once
    exact (ih (emitted_resultKeys s key ▸ once)).emitted key
  | @read s call key _ ih => exact same ih (read_frame s call key).1
  | nextItem call id _ ih => exact same ih (nextItem_frame _ call id).toSameRows
  | arrivals call oracle marks sources _ ih => exact same ih (arrivals_frame _ call oracle marks sources).toSameRows
  | addSource id source _ ih => exact same ih (addSource_frame _ id source).toSameRows
  | nextArrival env call id _ ih => exact same ih (nextArrival_frame _ env call id).toSameRows
  | closeArrivals id _ ih => exact same ih (closeArrivals_frame _ id).toSameRows
  | started key _ ih => exact same ih (started_frame _ key).toSameRows
  | @asked s key _ ih =>
    intro once
    exact (ih (asked_resultKeys s key ▸ once)).asked key
  | answer key number _ ih => exact same ih (AsksOnly.frame (answer_only _ key number)).toSameRows
  | awaitOutcome call handle key known _ ih => exact same ih (OutcomesOnly.frame (awaitOutcome_only _ call handle key known)).toSameRows
  | decided handles known _ ih => exact same ih (DecidedOnly.frame (decided_only _ handles known)).toSameRows
  | notify call key _ ih => exact same ih (CountsOnly.frame (notify_only _ call key)).toSameRows
  | deadline call time fresh _ ih => exact same ih (CountsOnly.frame (deadline_only _ call time fresh)).toSameRows
  | tick now _ ih => exact same ih (DecidedOnly.frame (due_only _ _ _)).toSameRows
  | dueRecorded _ ih => exact same ih (DecidedOnly.frame (due_only _ _ _)).toSameRows

/-- In a record the driver reaches whose queue gave it at most one result of each key, every
result given to the flow code counts no row that was not given to it. -/
theorem Reachable.results_after_rows {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s)
    (once : s.resultKeys.Nodup) : ∀ result ∈ s.done, result.emitted ≤ s.rowsGiven result.key :=
  (h.single once).rows

/-! ## Every question a result counts was given before it -/

/-- A give in a record where `Single` holds gives no result of a key whose result was given: each
result of such a key given after it was given before. -/
theorem Single.give_done {s : FlowDriverState} (h : Single s) {key : Key} (over : s.isDone key = true) :
    ∀ r ∈ s.give.1.done, r.key = key → r ∈ s.done := by
  rcases give_cases s with ⟨first, what, rest, _, eq⟩ | ⟨_, _, eq⟩ | ⟨result, what, _, _, _, eq⟩
      | ⟨result, _, next, _, eq⟩ <;> rw [eq]
  · intro r mem _
    rwa [(giveItem_frame _ first what).1] at mem
  · intro r mem _
    exact mem
  · intro r mem _
    rwa [(giveItem_frame _ _ what).1] at mem
  · intro r mem its
    have takenDone := (takeNext_frame s).1
    rcases (got_cases s.takeNext result).2 with ⟨_, done⟩ | ⟨own, done⟩
    · rw [done, takenDone] at mem
      exact mem
    · rw [done, takenDone] at mem
      rcases List.mem_append.mp mem with old | new
      · exact (List.mem_filter.mp old).1
      · simp only [List.mem_singleton] at new
        rw [new] at its
        have kept := keptOwn_takeNext next result.key
        have mine : ownOf result.key result = true := by simp [ownOf, own]
        have before := h.once result.key
        have was : s.isDone result.key = true := its ▸ over
        simp only [mine, ↓reduceIte] at kept
        simp only [was, ↓reduceIte] at before
        omega

/-- Every result given counts no question that was not given. -/
def AsksCounted (s : FlowDriverState) : Prop :=
  ∀ result ∈ s.done, result.asks.length ≤ s.asksGivenOf result.key

theorem AsksCounted.tame {s t : FlowDriverState} (h : AsksCounted s) (tame : Tame s t) : AsksCounted t :=
  fun result mem => by
    rw [tame.asksGivenOf]
    exact h result (tame.done ▸ mem)

theorem AsksCounted.keep {s : FlowDriverState} (h : AsksCounted s) (key : Key) (what : KeptItem) :
    AsksCounted (s.keep key what) := by
  unfold FlowDriverState.keep
  split
  · exact h
  · exact h

theorem AsksCounted.asksOnly {s t : FlowDriverState} (h : AsksCounted s) (only : AsksOnly s t) : AsksCounted t := by
  rw [only]
  exact h

theorem AsksCounted.give {s : FlowDriverState} (h : AsksCounted s) (single : Single s) : AsksCounted s.give.1 := by
  intro result mem
  cases before : s.isDone result.key
  · have after : s.give.1.isDone result.key = true := List.any_eq_true.mpr ⟨result, mem, beq_self_eq_true _⟩
    exact (give_result_after_rows s before after result mem rfl).2
  · exact Nat.le_trans (h result (single.give_done before result mem rfl)) ((give_asks s).2.2 result.key)

theorem read_asks (s : FlowDriverState) (call : FlowCallPath) (key : Key) :
    (s.read call key).1.asksGiven = s.asksGiven ∧ (s.read call key).1.asksTaken = s.asksTaken
      ∧ (s.read call key).1.answered = s.answered := by
  simp only [FlowDriverState.read, FlowDriverState.enqueue, FlowDriverState.ownWaited, FlowDriverState.own,
    FlowDriverState.setCall]
  split <;> split <;> (try split) <;> exact ⟨rfl, rfl, rfl⟩

theorem nextItem_answered (s : FlowDriverState) (call : FlowCallPath) (id : Nat) :
    (s.nextItem call id).1.answered = s.answered := by
  rcases nextItem_cases s call id with eq | eq <;> rw [eq]

theorem emitted_answered (s : FlowDriverState) (key : Key) : (s.emitted key).answered = s.answered := by
  unfold FlowDriverState.emitted FlowDriverState.keep
  split <;> rfl

/-- In a record the driver reaches whose queue gave it at most one result of each key, every
result given to the flow code counts no question that was not given to it. -/
theorem Reachable.results_after_asks {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s)
    (once : s.resultKeys.Nodup) : ∀ result ∈ s.done, result.asks.length ≤ s.asksGivenOf result.key := by
  suffices all : s.resultKeys.Nodup → AsksCounted s from all once
  clear once
  have same : ∀ {s t : FlowDriverState}, (s.resultKeys.Nodup → AsksCounted s) → SameRows s t →
      (AsksCounted s → AsksCounted t) → t.resultKeys.Nodup → AsksCounted t := fun ih frame step once =>
    step (ih (frame.resultKeys ▸ once))
  induction h with
  | start => intro _ _ mem; nomatch mem
  | createTop _ ih => exact same ih (create_frame _ none).toSameRows (·.tame (create_tame _ none))
  | create up _ _ ih => exact same ih (create_frame _ _).toSameRows (·.tame (create_tame _ _))
  | add call key cancelUnawaited _ ih =>
    exact same ih (add_frame _ call key cancelUnawaited).toSameRows (·.tame (add_tame _ call key cancelUnawaited))
  | wait call key _ ih => exact same ih (wait_frame _ call key).toSameRows (·.tame (wait_tame _ call key))
  | @followUp s result _ ih =>
    intro once
    have both := (followUp_resultKeys replay s result).nodup_iff.mp once
    rw [List.nodup_append] at both
    exact (ih both.1).tame (followUp_tame replay _ result)
  | @give s reached ih =>
    intro once
    have before := (give_resultKeys s).nodup_iff.mp once
    exact (ih before).give (reached.single before)
  | cancelled call _ ih => exact same ih (cancelled_frame _ call).toSameRows (·.tame (cancelled_tame _ call))
  | ended call how _ ih => exact same ih (ended_frame _ call how).toSameRows (·.tame (ended_tame _ call how))
  | attach _ ih => exact same ih ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩ (·.tame (attach_tame _))
  | closeStuck ready _ ih => exact same ih (closeStuck_frame _ ready).toSameRows (·.tame (closeStuck_tame _ ready))
  | endStuck ready _ ih => exact same ih (endStuck_frame _ ready).toSameRows (·.tame (endStuck_tame _ ready))
  | cancelRest _ ih => exact same ih ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩ (·.tame (cancelRest_tame _))
  | closeRest _ ih => exact same ih (closeEach_frame _ _).toSameRows (·.tame (closeRest_tame _))
  | @emitted s key _ ih =>
    intro once
    exact (ih (emitted_resultKeys s key ▸ once)).keep key .row
  | @read s call key _ ih =>
    exact same ih (read_frame s call key).1 fun counted result mem => by
      rw [show (s.read call key).1.asksGivenOf result.key = s.asksGivenOf result.key by
        simp [FlowDriverState.asksGivenOf, (read_asks s call key).1]]
      exact counted result ((read_frame s call key).1.done ▸ mem)
  | @nextItem s call id _ ih =>
    exact same ih (nextItem_frame _ call id).toSameRows fun counted => by
      rcases nextItem_cases s call id with eq | eq <;> rw [eq]
      · exact counted
      · exact counted
  | arrivals call oracle marks sources _ ih =>
    exact same ih (arrivals_frame _ call oracle marks sources).toSameRows (·.tame (arrivals_tame _ call oracle marks sources))
  | addSource id source _ ih =>
    exact same ih (addSource_frame _ id source).toSameRows (·.tame (addSource_tame _ id source))
  | nextArrival env call id _ ih =>
    exact same ih (nextArrival_frame _ env call id).toSameRows (·.tame (nextArrival_advanced _ env call id).tame)
  | closeArrivals id _ ih => exact same ih (closeArrivals_frame _ id).toSameRows (·.tame (closeArrivals_tame _ id))
  | started key _ ih => exact same ih (started_frame _ key).toSameRows (·.tame (started_tame _ key))
  | @asked s key _ ih =>
    intro once
    exact ((ih (asked_resultKeys s key ▸ once)).keep key .question).asksOnly (asked_only s key)
  | answer key number _ ih =>
    exact same ih (AsksOnly.frame (answer_only _ key number)).toSameRows (·.asksOnly (answer_only _ key number))
  | awaitOutcome call handle key known _ ih =>
    exact same ih (OutcomesOnly.frame (awaitOutcome_only _ call handle key known)).toSameRows
      (·.tame (OutcomesOnly.tame (awaitOutcome_only _ call handle key known)))
  | decided handles known _ ih =>
    exact same ih (DecidedOnly.frame (decided_only _ handles known)).toSameRows (·.tame (decided_tame _ handles known))
  | notify call key _ ih =>
    exact same ih (CountsOnly.frame (notify_only _ call key)).toSameRows (·.tame (CountsOnly.tame (notify_only _ call key)))
  | deadline call time fresh _ ih =>
    exact same ih (CountsOnly.frame (deadline_only _ call time fresh)).toSameRows
      (·.tame (CountsOnly.tame (deadline_only _ call time fresh)))
  | tick now _ ih => exact same ih (DecidedOnly.frame (due_only _ _ _)).toSameRows (·.tame (due_tame _ _ _))
  | dueRecorded _ ih => exact same ih (DecidedOnly.frame (due_only _ _ _)).toSameRows (·.tame (due_tame _ _ _))

/-! ## Every question the poll took was given or is kept -/

/-- Of each key, the poll took no more questions than the driver gave the flow code and keeps for
it. -/
def TakenKept (s : FlowDriverState) : Prop :=
  ∀ key, s.asksTakenOf key ≤ s.asksGivenOf key + s.kept.count (key, .question)

theorem TakenKept.tame {s t : FlowDriverState} (h : TakenKept s) (tame : Tame s t) : TakenKept t := by
  intro key
  have taken : t.asksTakenOf key = s.asksTakenOf key := by simp [FlowDriverState.asksTakenOf, tame.asksTaken]
  rw [taken, tame.asksGivenOf, tame.kept]
  exact h key

theorem TakenKept.keep {s : FlowDriverState} (h : TakenKept s) (key : Key) (what : KeptItem) :
    TakenKept (s.keep key what) := by
  unfold FlowDriverState.keep
  split
  · exact h
  · intro other
    show s.asksTakenOf other ≤ s.asksGivenOf other + (s.kept ++ [(key, what)]).count (other, .question)
    rw [List.count_append]
    have := h other
    omega

theorem TakenKept.asked {s : FlowDriverState} (h : TakenKept s) (key : Key) : TakenKept (s.asked key).1 := by
  unfold FlowDriverState.asked
  split
  · exact h
  · rename_i undone
    have kept : s.keep key .question = { s with kept := s.kept ++ [(key, .question)] } := by
      simp [FlowDriverState.keep, undone]
    rw [kept]
    intro other
    show (((key, s.asksTakenOf key + 1) :: s.asksTaken.filter (·.1 != key)).lookup other).getD 0
      ≤ s.asksGivenOf other + (s.kept ++ [(key, KeptItem.question)]).count (other, KeptItem.question)
    rw [lookup_bump, List.count_append]
    have := h other
    split
    · rename_i same
      subst same
      simp only [List.count_singleton, beq_self_eq_true, ↓reduceIte]
      omega
    · show s.asksTakenOf other ≤ _
      omega

theorem TakenKept.give {s : FlowDriverState} (h : TakenKept s) : TakenKept s.give.1 := by
  rcases give_cases s with ⟨first, what, rest, kept, eq⟩ | ⟨_, _, eq⟩ | ⟨result, what, _, _, _, eq⟩
      | ⟨result, _, _, _, eq⟩ <;> rw [eq]
  · intro key
    have before := h key
    rw [kept, List.count_cons] at before
    cases what
    · show s.asksTakenOf key ≤ s.asksGivenOf key + rest.count (key, .question)
      have : ((first, KeptItem.row) == (key, KeptItem.question)) = false := by simp
      rw [this] at before
      simpa using before
    · show s.asksTakenOf key ≤ (({ s with kept := rest } : FlowDriverState).giveAsk first).asksGivenOf key
        + rest.count (key, .question)
      rw [asksGivenOf_giveAsk]
      show s.asksTakenOf key ≤ (if key = first then s.asksGivenOf first + 1 else s.asksGivenOf key) + _
      split
      · rename_i same
        subst same
        simp only [beq_self_eq_true, ↓reduceIte] at before
        omega
      · rename_i differ
        have : ((first, KeptItem.question) == (key, KeptItem.question)) = false := by
          simp only [beq_eq_false_iff_ne, ne_eq, Prod.mk.injEq, and_true]
          exact fun eq => differ eq.symm
        rw [this] at before
        simpa using before
  · exact h
  · intro key
    obtain ⟨_, taken, more⟩ := giveItem_asks s result.key what
    have kept := (giveItem_frame s result.key what).2.2.2.2
    have same : (s.giveItem result.key what).asksTakenOf key = s.asksTakenOf key := by
      simp [FlowDriverState.asksTakenOf, taken]
    rw [same, kept]
    exact Nat.le_trans (h key) (Nat.add_le_add_right (more key) _)
  · intro key
    obtain ⟨_, taken, given⟩ := got_asks s.takeNext result
    have tame := takeNext_tame s
    have keptGot := (got_frame s.takeNext result).2.2.2.1
    show (s.takeNext.got result).asksTakenOf key
      ≤ (s.takeNext.got result).asksGivenOf key + (s.takeNext.got result).kept.count (key, .question)
    rw [keptGot, tame.kept]
    have a : (s.takeNext.got result).asksTakenOf key = s.asksTakenOf key := by
      simp [FlowDriverState.asksTakenOf, taken, tame.asksTaken]
    have b : (s.takeNext.got result).asksGivenOf key = s.asksGivenOf key := by
      simp [FlowDriverState.asksGivenOf, given, tame.asksGiven]
    rw [a, b]
    exact h key

/-- In every record the driver reaches, the poll took of each key no more questions than the
driver gave the flow code and keeps for it: with nothing kept, every question taken was given. -/
theorem Reachable.asks_taken_given {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) :
    ∀ key, s.asksTakenOf key ≤ s.asksGivenOf key + s.kept.count (key, .question) := by
  suffices all : TakenKept s from all
  induction h with
  | start => intro _; simp [FlowDriverState.asksTakenOf]
  | createTop _ ih => exact ih.tame (create_tame _ none)
  | create up _ _ ih => exact ih.tame (create_tame _ _)
  | add call key cancelUnawaited _ ih => exact ih.tame (add_tame _ call key cancelUnawaited)
  | wait call key _ ih => exact ih.tame (wait_tame _ call key)
  | followUp result _ ih => exact ih.tame (followUp_tame replay _ result)
  | give _ ih => exact ih.give
  | cancelled call _ ih => exact ih.tame (cancelled_tame _ call)
  | ended call how _ ih => exact ih.tame (ended_tame _ call how)
  | attach _ ih => exact ih.tame (attach_tame _)
  | closeStuck ready _ ih => exact ih.tame (closeStuck_tame _ ready)
  | endStuck ready _ ih => exact ih.tame (endStuck_tame _ ready)
  | cancelRest _ ih => exact ih.tame (cancelRest_tame _)
  | closeRest _ ih => exact ih.tame (closeRest_tame _)
  | emitted key _ ih => exact ih.keep key .row
  | @read s call key _ ih =>
    intro other
    have taken : (s.read call key).1.asksTakenOf other = s.asksTakenOf other := by
      simp [FlowDriverState.asksTakenOf, (read_asks s call key).2.1]
    have given : (s.read call key).1.asksGivenOf other = s.asksGivenOf other := by
      simp [FlowDriverState.asksGivenOf, (read_asks s call key).1]
    rw [taken, given, (read_frame s call key).1.kept]
    exact ih other
  | @nextItem s call id _ ih =>
    rcases nextItem_cases s call id with eq | eq <;> rw [eq]
    · exact ih
    · exact ih
  | arrivals call oracle marks sources _ ih => exact ih.tame (arrivals_tame _ call oracle marks sources)
  | addSource id source _ ih => exact ih.tame (addSource_tame _ id source)
  | nextArrival env call id _ ih => exact ih.tame (nextArrival_advanced _ env call id).tame
  | closeArrivals id _ ih => exact ih.tame (closeArrivals_tame _ id)
  | started key _ ih => exact ih.tame (started_tame _ key)
  | asked key _ ih => exact ih.asked key
  | answer key number _ ih => exact ih
  | notify call key _ ih => exact ih.tame (CountsOnly.tame (notify_only _ call key))
  | awaitOutcome call handle key known _ ih => exact ih.tame (OutcomesOnly.tame (awaitOutcome_only _ call handle key known))
  | decided handles known _ ih => exact ih.tame (decided_tame _ handles known)
  | deadline call time fresh _ ih => exact ih.tame (CountsOnly.tame (deadline_only _ call time fresh))
  | tick now _ ih => exact ih.tame (due_tame _ _ _)
  | dueRecorded _ ih => exact ih.tame (due_tame _ _ _)

/-! ## The results the driver keeps are the tasks' own -/

/-- No result the driver keeps is a refused duplicate's, and every key whose result it gave is
done. A run keeps this (`Wired` in `Pipeline/Pipeline/Results.lean`): its queue refuses no
task as a duplicate. -/
def OwnResults (d : FlowDriverState) : Prop :=
  (∀ result ∈ d.results, result.stop ≠ Stop.duplicateKey)
    ∧ (∀ entry ∈ d.replayed, entry.2.2.stop ≠ Stop.duplicateKey)
    ∧ ∀ key ∈ d.given, d.isDone key = true

theorem ownResults_same {s t : FlowDriverState} (h : s.OwnResults) (done : t.done = s.done) (given : t.given = s.given)
    (results : t.results = s.results) (replayed : t.replayed = s.replayed) : t.OwnResults := by
  have over : ∀ key, t.isDone key = s.isDone key := fun key => by simp [FlowDriverState.isDone, done]
  refine ⟨?_, ?_, ?_⟩
  · rw [results]; exact h.1
  · rw [replayed]; exact h.2.1
  · intro key mem
    rw [over]
    exact h.2.2 key (given ▸ mem)

theorem SameRows.ownResults {s t : FlowDriverState} (same : SameRows s t) (h : s.OwnResults) : t.OwnResults :=
  ownResults_same h same.done same.given same.results same.replayed

theorem ownResults_followUp {s : FlowDriverState} (h : s.OwnResults) (replay : List (Key × Nat)) (result : FlowResult)
    (own : result.stop ≠ Stop.duplicateKey) : (FlowDriverState.followUp replay s result).OwnResults := by
  obtain ⟨done, given, _, _, _, _, kept⟩ := FlowDriverState.followUp_frame replay s result
  have over : ∀ key, (FlowDriverState.followUp replay s result).isDone key = s.isDone key := fun key => by
    simp [FlowDriverState.isDone, done]
  refine ⟨?_, ?_, fun key mem => by rw [over]; exact h.2.2 key (given ▸ mem)⟩
  · rcases kept with ⟨_, results⟩ | ⟨results, _⟩ <;> rw [results]
    · intro other mem
      rcases List.mem_append.mp mem with old | new
      · exact h.1 other old
      · simp only [List.mem_singleton] at new; rw [new]; exact own
    · exact h.1
  · rcases kept with ⟨replayed, _⟩ | ⟨_, place, replayed⟩ <;> rw [replayed]
    · exact h.2.1
    · intro entry mem
      rcases List.mem_append.mp mem with old | new
      · exact h.2.1 entry old
      · simp only [List.mem_singleton] at new; rw [new]; exact own

theorem ownResults_give {s : FlowDriverState} (h : s.OwnResults) : s.give.1.OwnResults := by
  rcases FlowDriverState.give_cases s with ⟨key, what, rest, _, eq⟩ | ⟨_, _, eq⟩ | ⟨result, what, _, _, _, eq⟩
      | ⟨result, _, next, _, eq⟩ <;> rw [eq]
  · obtain ⟨done, given, results, replayed, _⟩ := FlowDriverState.giveItem_frame { s with kept := rest } key what
    exact ownResults_same (s := { s with kept := rest }) h done given results replayed
  · exact h
  · obtain ⟨done, given, results, replayed, _⟩ := FlowDriverState.giveItem_frame s result.key what
    exact ownResults_same h done given results replayed
  · obtain ⟨gotResults, gotReplayed, _⟩ := FlowDriverState.got_frame s.takeNext result
    obtain ⟨gotGiven, gotDone⟩ := FlowDriverState.got_cases s.takeNext result
    obtain ⟨takenDone, takenGiven, _⟩ := FlowDriverState.takeNext_frame s
    have kept : result.stop ≠ Stop.duplicateKey ∧ (∀ r ∈ s.takeNext.results, r ∈ s.results)
        ∧ ∀ entry ∈ s.takeNext.replayed, entry ∈ s.replayed := by
      rcases FlowDriverState.takeNext_cases s next with ⟨rest, results, taken⟩ | ⟨entry, mem, its, taken⟩ <;> rw [taken]
      · refine ⟨h.1 result (by rw [results]; exact List.mem_cons_self), fun r mem => ?_, fun _ mem => mem⟩
        rw [results]; exact List.mem_cons_of_mem _ mem
      · exact ⟨its ▸ h.2.1 entry mem, fun _ mem => mem, fun _ held => List.mem_of_mem_erase held⟩
    rcases gotDone with ⟨dup, _⟩ | ⟨_, done⟩
    · exact absurd dup kept.1
    · rw [takenDone] at done
      refine ⟨?_, ?_, ?_⟩
      · rw [gotResults]; exact fun r mem => h.1 r (kept.2.1 r mem)
      · rw [gotReplayed]; exact fun entry mem => h.2.1 entry (kept.2.2 entry mem)
      · intro key mem
        rw [gotGiven, takenGiven] at mem
        show (s.takeNext.got result).done.any (·.key == key) = true
        rw [done, FlowDriverState.any_done_got]
        rcases List.mem_cons.mp mem with rfl | old
        · simp
        · have was := h.2.2 key old
          unfold FlowDriverState.isDone at was
          rw [was]
          rfl

theorem ownResults_emitted {s : FlowDriverState} (h : s.OwnResults) (key : Key) : (s.emitted key).OwnResults := by
  have frame := (emitted_frame s key).2
  exact ownResults_same h frame.done frame.given frame.results frame.replayed

/-! ## The results of one key -/

/-- The results of `key` the driver keeps or gave. -/
def resultsOf (s : FlowDriverState) (key : Key) : List FlowResult :=
  (s.results ++ s.replayed.map (·.2.2) ++ s.done).filter (·.key == key)

theorem mem_resultsOf {s : FlowDriverState} {key : Key} {result : FlowResult} :
    result ∈ s.resultsOf key ↔ (result ∈ s.results ∨ result ∈ s.replayed.map (·.2.2) ∨ result ∈ s.done)
      ∧ result.key = key := by
  simp only [resultsOf, List.mem_filter, List.mem_append, beq_iff_eq, or_assoc]

theorem resultsOf_same {s t : FlowDriverState} (results : t.results = s.results) (replayed : t.replayed = s.replayed)
    (done : t.done = s.done) (key : Key) : t.resultsOf key = s.resultsOf key := by
  unfold resultsOf
  rw [results, replayed, done]

theorem SameRows.resultsOf {s t : FlowDriverState} (same : SameRows s t) (key : Key) :
    t.resultsOf key = s.resultsOf key :=
  resultsOf_same same.results same.replayed same.done key

theorem emitted_resultsOf (s : FlowDriverState) (other key : Key) : (s.emitted other).resultsOf key = s.resultsOf key := by
  have frame := (emitted_frame s other).2
  exact resultsOf_same frame.results frame.replayed frame.done key

/-- `followUp` adds its result to those of its key. -/
theorem followUp_resultsOf (replay : List (Key × Nat)) (s : FlowDriverState) (result : FlowResult) (key : Key)
    (other : FlowResult) :
    other ∈ (FlowDriverState.followUp replay s result).resultsOf key ↔ other ∈ s.resultsOf key ∨ (other = result ∧ result.key = key) := by
  obtain ⟨done, _, _, _, _, _, kept⟩ := followUp_frame replay s result
  rw [mem_resultsOf, mem_resultsOf, done]
  rcases kept with ⟨replayed, results⟩ | ⟨results, place, replayed⟩ <;> rw [replayed, results]
  · simp only [List.mem_append, List.mem_singleton]
    constructor
    · rintro ⟨((old | new) | old | old), its⟩
      · exact Or.inl ⟨Or.inl old, its⟩
      · exact Or.inr ⟨new, new ▸ its⟩
      · exact Or.inl ⟨Or.inr (Or.inl old), its⟩
      · exact Or.inl ⟨Or.inr (Or.inr old), its⟩
    · rintro (⟨(old | old | old), its⟩ | ⟨rfl, its⟩)
      · exact ⟨Or.inl (Or.inl old), its⟩
      · exact ⟨Or.inr (Or.inl old), its⟩
      · exact ⟨Or.inr (Or.inr old), its⟩
      · exact ⟨Or.inl (Or.inr rfl), its⟩
  · simp only [List.map_append, List.map_cons, List.map_nil, List.mem_append, List.mem_singleton]
    constructor
    · rintro ⟨(old | (old | new) | old), its⟩
      · exact Or.inl ⟨Or.inl old, its⟩
      · exact Or.inl ⟨Or.inr (Or.inl old), its⟩
      · exact Or.inr ⟨new, new ▸ its⟩
      · exact Or.inl ⟨Or.inr (Or.inr old), its⟩
    · rintro (⟨(old | old | old), its⟩ | ⟨rfl, its⟩)
      · exact ⟨Or.inl old, its⟩
      · exact ⟨Or.inr (Or.inl (Or.inl old)), its⟩
      · exact ⟨Or.inr (Or.inr old), its⟩
      · exact ⟨Or.inr (Or.inl (Or.inr rfl)), its⟩

/-- `give` gives the results of each key or keeps them, but those of the key of a result it
gives that were given before, which that result takes the place of: no result comes, and a
key with results keeps one, while no result kept is a refused duplicate's. -/
theorem give_resultsOf (s : FlowDriverState) (own : s.OwnResults) (key : Key) :
    (∀ result ∈ s.give.1.resultsOf key, result ∈ s.resultsOf key)
      ∧ (s.resultsOf key ≠ [] → s.give.1.resultsOf key ≠ []) := by
  rcases give_cases s with ⟨first, what, rest, _, eq⟩ | ⟨_, _, eq⟩ | ⟨result, what, _, _, _, eq⟩ | ⟨result, _, next, _, eq⟩
    <;> rw [eq]
  · obtain ⟨done, _, results, replayed, _⟩ := giveItem_frame { s with kept := rest } first what
    rw [resultsOf_same (s := s) results replayed done]
    exact ⟨fun _ mem => mem, id⟩
  · exact ⟨fun _ mem => mem, id⟩
  · obtain ⟨done, _, results, replayed, _⟩ := giveItem_frame s result.key what
    rw [resultsOf_same results replayed done]
    exact ⟨fun _ mem => mem, id⟩
  · obtain ⟨gotResults, gotReplayed, _⟩ := got_frame s.takeNext result
    obtain ⟨takenDone, _⟩ := takeNext_frame s
    -- What `takeNext` takes: one of the kept results, `result`.
    have taken : (∀ r ∈ s.takeNext.results, r ∈ s.results)
        ∧ (∀ r ∈ s.takeNext.replayed.map (·.2.2), r ∈ s.replayed.map (·.2.2))
        ∧ (∀ r ∈ s.results, r ∈ s.takeNext.results ∨ r = result)
        ∧ (∀ r ∈ s.replayed.map (·.2.2), r ∈ s.takeNext.replayed.map (·.2.2) ∨ r = result)
        ∧ (result ∈ s.results ∨ result ∈ s.replayed.map (·.2.2)) := by
      rcases takeNext_cases s next with ⟨rest, results, taken⟩ | ⟨entry, mem, its, taken⟩ <;> rw [taken]
      · refine ⟨fun r mem => by rw [results]; exact List.mem_cons_of_mem _ mem, fun _ mem => mem, fun r mem => ?_,
          fun _ mem => Or.inl mem, by rw [results]; exact Or.inl List.mem_cons_self⟩
        rw [results] at mem
        rcases List.mem_cons.mp mem with here | later
        · exact Or.inr here
        · exact Or.inl later
      · refine ⟨fun _ mem => mem, fun r mem => ?_, fun _ mem => Or.inl mem, fun r mem => ?_,
          Or.inr (List.mem_map.mpr ⟨entry, mem, its⟩)⟩
        · obtain ⟨e, held, rfl⟩ := List.mem_map.mp mem
          exact List.mem_map_of_mem (List.mem_of_mem_erase held)
        · obtain ⟨e, held, rfl⟩ := List.mem_map.mp mem
          by_cases same : e = entry
          · subst same
            exact Or.inr its
          · exact Or.inl (List.mem_map_of_mem ((List.mem_erase_of_ne same).mpr held))
    obtain ⟨fewer, fewerReplayed, stays, staysReplayed, kept⟩ := taken
    have notDup : result.stop ≠ Stop.duplicateKey := by
      rcases kept with inResults | inReplayed
      · exact own.1 result inResults
      · obtain ⟨e, held, its⟩ := List.mem_map.mp inReplayed
        rw [← its]
        exact own.2.1 e held
    have gotDone : (s.takeNext.got result).done = s.done.filter (·.key != result.key) ++ [result] := by
      rcases (got_cases s.takeNext result).2 with ⟨dup, _⟩ | ⟨_, done⟩
      · exact absurd dup notDup
      · rw [done, takenDone]
    refine ⟨fun r held => ?_, fun nonempty => ?_⟩
    · rw [mem_resultsOf] at held ⊢
      obtain ⟨place, its⟩ := held
      refine ⟨?_, its⟩
      show r ∈ s.results ∨ r ∈ s.replayed.map (·.2.2) ∨ r ∈ s.done
      have place : r ∈ s.takeNext.results ∨ r ∈ s.takeNext.replayed.map (·.2.2)
          ∨ r ∈ s.done.filter (·.key != result.key) ++ [result] := by
        rw [gotResults, gotReplayed, gotDone] at place
        exact place
      rcases place with old | old | old
      · exact Or.inl (fewer r old)
      · exact Or.inr (Or.inl (fewerReplayed r old))
      · rcases List.mem_append.mp old with was | new
        · exact Or.inr (Or.inr (List.mem_filter.mp was).1)
        · simp only [List.mem_singleton] at new
          subst new
          exact kept.elim Or.inl fun r => Or.inr (Or.inl r)
    · obtain ⟨r, held⟩ := List.exists_mem_of_ne_nil _ nonempty
      rw [mem_resultsOf] at held
      obtain ⟨place, its⟩ := held
      -- A member of the results of `key` after the call: `r` itself, or `result`, of the same key.
      have member : ∃ r', r' ∈ (s.takeNext.got result).resultsOf key := by
        have given : result.key = key → result ∈ (s.takeNext.got result).resultsOf key := fun same => by
          rw [mem_resultsOf, gotDone]
          exact ⟨Or.inr (Or.inr (List.mem_append_right _ List.mem_cons_self)), same⟩
        rcases place with old | old | old
        · rcases stays r old with still | same
          · exact ⟨r, mem_resultsOf.mpr ⟨Or.inl (by rw [gotResults]; exact still), its⟩⟩
          · exact ⟨result, given (same ▸ its)⟩
        · rcases staysReplayed r old with still | same
          · exact ⟨r, mem_resultsOf.mpr ⟨Or.inr (Or.inl (by rw [gotReplayed]; exact still)), its⟩⟩
          · exact ⟨result, given (same ▸ its)⟩
        · by_cases same : r.key = result.key
          · exact ⟨result, given (same ▸ its)⟩
          · refine ⟨r, mem_resultsOf.mpr ⟨Or.inr (Or.inr ?_), its⟩⟩
            rw [gotDone]
            exact List.mem_append_left _ (List.mem_filter.mpr ⟨old, by simpa using same⟩)
      obtain ⟨r', held'⟩ := member
      exact List.ne_nil_of_mem held'

/-- The results of a key whose result was not given are one at most, when the keys of the
results hold no key twice. -/
theorem resultsOf_unique {s : FlowDriverState} (once : s.resultKeys.Nodup) {key : Key} (undone : s.isDone key = false) :
    ∀ r ∈ s.resultsOf key, ∀ r' ∈ s.resultsOf key, r = r' := by
  unfold resultKeys at once
  rw [List.nodup_append, List.nodup_append] at once
  obtain ⟨⟨_, resultsOnce, _⟩, replayedOnce, apart⟩ := once
  have kept : ∀ r ∈ s.resultsOf key, r ∈ s.results ∨ r ∈ s.replayed.map (·.2.2) := by
    intro r held
    obtain ⟨place, its⟩ := mem_resultsOf.mp held
    rcases place with old | old | old
    · exact Or.inl old
    · exact Or.inr old
    · have over : s.isDone key = true := List.any_eq_true.mpr ⟨r, old, by simp [its]⟩
      rw [undone] at over
      cases over
  have replayedKeys : ((s.replayed.map (·.2.2)).map (·.key)).Nodup := by
    rw [List.map_map]
    exact replayedOnce
  intro r held r' held'
  have same : r.key = r'.key := by rw [(mem_resultsOf.mp held).2, (mem_resultsOf.mp held').2]
  rcases kept r held with a | a <;> rcases kept r' held' with b | b
  · exact eq_of_nodup_map (·.key) resultsOnce a b same
  · exfalso
    obtain ⟨e, eHeld, rfl⟩ := List.mem_map.mp b
    exact apart _ (List.mem_append_right _ (List.mem_map_of_mem a)) _ (List.mem_map_of_mem (f := (·.2.2.key)) eHeld) same
  · exfalso
    obtain ⟨e, eHeld, rfl⟩ := List.mem_map.mp a
    exact apart _ (List.mem_append_right _ (List.mem_map_of_mem b)) _ (List.mem_map_of_mem (f := (·.2.2.key)) eHeld) same.symm
  · exact eq_of_nodup_map (·.key) replayedKeys a b same

/-- Two results of a list whose keys are apart are one when their keys are. -/
theorem eq_of_key {l : List FlowResult} (once : (l.map (·.key)).Nodup) {a b : FlowResult} (ha : a ∈ l)
    (hb : b ∈ l) (same : a.key = b.key) : a = b := by
  induction l with
  | nil => cases ha
  | cons x rest ih =>
    rw [List.map_cons, List.nodup_cons] at once
    rcases List.mem_cons.1 ha with rfl | ha' <;> rcases List.mem_cons.1 hb with rfl | hb'
    · rfl
    · exact absurd (by rw [same]; exact List.mem_map_of_mem hb') once.1
    · exact absurd (by rw [← same]; exact List.mem_map_of_mem ha') once.1
    · exact ih once.2 ha' hb'

/-- The results of a key the driver keeps or gave are one at most, when the keys of the results hold
no key twice, the key of each result given is among the keys given, and no key is given twice. -/
theorem resultsOf_one {s : FlowDriverState} (once : s.resultKeys.Nodup) (doneGiven : ∀ r ∈ s.done, r.key ∈ s.given)
    (doneOnce : (s.done.map (·.key)).Nodup) {key : Key} {r r' : FlowResult} (held : r ∈ s.resultsOf key)
    (held' : r' ∈ s.resultsOf key) : r = r' := by
  cases undone : s.isDone key with
  | false => exact resultsOf_unique once undone r held r' held'
  | true =>
    obtain ⟨first, firstDone, firstKey⟩ := List.any_eq_true.1 undone
    have given : key ∈ s.given := by
      have := doneGiven first firstDone
      simp only [beq_iff_eq] at firstKey
      rwa [firstKey] at this
    have inDone : ∀ x ∈ s.resultsOf key, x ∈ s.done := by
      intro x mem
      obtain ⟨place, its⟩ := mem_resultsOf.mp mem
      unfold resultKeys at once
      rw [List.nodup_append, List.nodup_append] at once
      obtain ⟨⟨_, _, apart₁⟩, _, apart₂⟩ := once
      rcases place with old | old | old
      · exact absurd its.symm (apart₁ key given x.key (List.mem_map_of_mem old))
      · obtain ⟨entry, entryIn, rfl⟩ := List.mem_map.1 old
        exact absurd its.symm (apart₂ key (List.mem_append_left _ given) _ (List.mem_map_of_mem entryIn))
      · exact old
    have k₁ := (mem_resultsOf.mp held).2
    have k₂ := (mem_resultsOf.mp held').2
    exact eq_of_key doneOnce (inDone r held) (inDone r' held') (k₁.trans k₂.symm)

end FlowDriverState

/-- info: 'Contraagent.FlowDriverState.Reachable.results_after_rows' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.Reachable.results_after_rows

end Contraagent
